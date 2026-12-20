//
//  ScopeInsightSections.swift
//  Holo
//
//  「项目」「账户」页签子视图的共用区段：
//  - ScopeSubHeaderView：子视图顶栏（返回 + 实体名）
//  - ScopeCategoryBars：分类构成横条区（可交互，点入下钻）
//  - ScopeCategoryDrillDownView：分类明细下钻 push 页（头卡 + 二级构成 + 按日分组流水）
//  - ScopeTxnRow：交易流水行
//
//  2026-10-16 交互改版（东林需求）：原「点分类横条 → 原位展开二级 + 页底流水联动筛选」
//  退役——看明细要滚到页底、换分类再滚回顶部，来回跋涉。现改为点分类直接 push
//  下钻页，二级构成与交易明细都在下钻页内，返回即回原位（底层子树不销毁）。
//

import SwiftUI
import Combine

// MARK: - 子视图顶栏

/// 页签内子视图顶栏：‹ 返回 + 实体名（长名整行可用，超出截尾）
struct ScopeSubHeaderView: View {
    let title: String
    var onBack: () -> Void

    var body: some View {
        HStack {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoTextPrimary)
                    .frame(width: 36, height: 36)
                    .background(Color.holoCardBackground)
                    .clipShape(Circle())
                    .shadow(color: Color.black.opacity(0.05), radius: 4, x: 0, y: 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(String(localized: "返回")))

            Spacer()

            Text(title)
                .font(.holoTitle3)
                .foregroundColor(.holoTextPrimary)
                .lineLimit(1)

            Spacer()

            // 占位保持对称
            Color.clear.frame(width: 36, height: 36)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.bottom, HoloSpacing.xs)
    }
}

// MARK: - 分类下钻页数据

/// 分类下钻 push 页的数据包：目标分类 + 该分类（含二级归并）的交易明细
struct CategoryDrillDownPayload {
    let category: Category
    let transactions: [Transaction]

    /// 一级分类入口：交易含直挂一级与全部二级（统计口径：退款笔按负支出归入原分类，排除对账调整）
    static func top(_ category: Category, transactions: [Transaction]) -> CategoryDrillDownPayload {
        let txns = transactions.filter { $0.matchesStatisticsCategory(category) }
        return CategoryDrillDownPayload(category: category, transactions: txns)
    }
}

/// 下钻请求：payload + 统计范围（账户/项目子视图上报给分析页统一渲染 push 层；
/// push 层必须盖住整个分析页，放在子视图内会露出统计分析头部形成双返回）
struct ScopeDrillDownRequest {
    let payload: CategoryDrillDownPayload
    let scope: StatisticsScope
}

// MARK: - 分类明细下钻页

/// 点分类横条推入的明细页：头卡（金额/笔数）+ 二级科目构成 + 按日分组交易列表。
/// 二级构成走仓储统计口径（退款负冲、排除对账调整），与「分类构成」卡同源。
struct ScopeCategoryDrillDownView: View {
    let payload: CategoryDrillDownPayload
    let scope: StatisticsScope
    /// 时间范围取值闭包：跟随顶部时间档（push 期间换档不常见，但保持同源取数）
    let dateRange: () -> (start: Date, end: Date)
    let onBack: () -> Void

    @State private var editingTransaction: Transaction?
    @State private var subAggregations: [CategoryAggregation] = []
    @State private var cachedDayGroups: [(date: Date, label: String, expense: Decimal, income: Decimal, items: [Transaction])] = []
    @State private var cachedRefundTotals: [UUID: Decimal] = [:]
    @State private var cachedTransferRecords: [UUID: FinanceRepository.TransferRecord] = [:]

    private var category: Category { payload.category }

    /// 二级构成只在「确有细分」时展示：只有一行且是直挂一级本身（无二级科目）时无信息量
    private var showsSubBreakdown: Bool {
        if subAggregations.count == 1, let only = subAggregations.first {
            return only.category.id != category.id
        }
        return !subAggregations.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            ScopeSubHeaderView(title: category.name, onBack: onBack)

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: HoloSpacing.lg) {
                    headerCard

                    if showsSubBreakdown {
                        subBreakdownSection
                    }

                    transactionList
                }
                .padding(HoloSpacing.lg)
            }
        }
        .background(Color.holoToolBackground)
        .onAppear { rebuildTransactionCache() }
        .task {
            let range = dateRange()
            subAggregations = (try? await FinanceRepository.shared.getSubCategoryAggregations(
                parentId: category.id,
                from: range.start,
                to: range.end,
                scope: scope
            )) ?? []
        }
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionSheet(editingTransaction: transaction) { _ in }
        }
    }

    // MARK: 头卡

    private var headerCard: some View {
        HStack(spacing: HoloSpacing.md) {
            transactionCategoryIcon(category, size: 44)

            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text(category.name)
                    .font(.holoHeading)
                    .foregroundColor(.holoTextPrimary)

                HStack(spacing: HoloSpacing.md) {
                    Label {
                        Text(NumberFormatter.compactCurrency(totalAmount))
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)
                    } icon: {
                        Image(systemName: "yensign.circle")
                            .font(.system(size: 12))
                            .foregroundColor(.holoTextSecondary)
                    }

                    Label {
                        Text(String(localized: "\(payload.transactions.count) 笔"))
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)
                    } icon: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 12))
                            .foregroundColor(.holoTextSecondary)
                    }
                }
            }

            Spacer()
        }
        .padding(HoloSpacing.md)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    private var totalAmount: Decimal {
        payload.transactions.categoryStatisticsTotal()
    }

    // MARK: 二级科目构成（静态展示）

    private var subBreakdownSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            Text(String(localized: "科目构成"))
                .font(.holoLabel)
                .fontWeight(.semibold)
                .foregroundColor(.holoToolText)

            let maxAmount = subAggregations.first?.amount ?? 1
            VStack(spacing: HoloSpacing.sm) {
                ForEach(subAggregations) { item in
                    subRow(item, maxAmount: maxAmount)
                }
            }
        }
        .padding(HoloSpacing.md)
        .holoSurface()
    }

    /// 二级行：直挂一级的交易以「其他」名义成行（与仓储下钻口径一致）
    private func subRow(_ item: CategoryAggregation, maxAmount: Decimal) -> some View {
        let name = item.category.id == category.id
            ? String(localized: "其他")
            : item.category.name

        return HStack(spacing: HoloSpacing.sm) {
            Text(name)
                .font(.system(size: 10.5))
                .foregroundColor(.holoTextSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 72, alignment: .leading)

            HoloProgress(value: maxAmount > 0 ? Double(truncating: (item.amount / maxAmount) as NSDecimalNumber) : 0, color: .holoPrimary, lineWidth: 4)

            Text("\(item.formattedCompactAmount) · \(item.formattedPercentage)")
                .font(.system(size: 9.5, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.holoTextPlaceholder)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .frame(height: 14)
    }

    // MARK: 交易列表（按日分组）

    private var transactionList: some View {
        Group {
            if payload.transactions.isEmpty {
                emptyState
            } else {
                groupedTransactions
            }
        }
    }

    private static let dayHeaderFormatter: DateFormatter = {
        let df = DateFormatter()
        df.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        return df
    }()

    private func rebuildTransactionCache() {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: payload.transactions.renderable) { tx in
            cal.startOfDay(for: tx.date)
        }
        cachedDayGroups = grouped.keys.sorted(by: >).compactMap { date in
            guard let dayTxns = grouped[date], !dayTxns.isEmpty else { return nil }
            let totals = dayTxns.statisticsTotals()
            return (date: date, label: Self.dayHeaderFormatter.string(from: date), expense: totals.expense, income: totals.income, items: dayTxns)
        }
        let expenseIDs = payload.transactions.compactMap { ($0.transactionType == .expense && !$0.isRefund && !$0.isTransfer) ? $0.id : nil }
        cachedRefundTotals = FinanceRepository.shared.fetchRefundTotalsByOriginalID(expenseIDs)
        let transferGroupIDs = payload.transactions.compactMap(\.transferGroupId)
        cachedTransferRecords = FinanceRepository.shared.fetchTransferRecordsByGroupId(transferGroupIDs)
    }

    private var groupedTransactions: some View {
        LazyVStack(spacing: HoloSpacing.lg) {
            ForEach(cachedDayGroups, id: \.date) { group in
                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    dayHeader(dateString: group.label, expense: group.expense, income: group.income)

                    VStack(spacing: 0) {
                        ForEach(group.items.renderable) { tx in
                            TransactionRowView(
                                transaction: tx,
                                isCompact: true,
                                showsDate: false,
                                preloadedRefundTotal: .some(cachedRefundTotals[tx.id]),
                                preloadedTransferRecord: .some(tx.transferGroupId.flatMap { cachedTransferRecords[$0] })
                            ) {
                                editingTransaction = tx
                            }
                            if tx.id != group.items.last?.id {
                                Divider()
                                    .background(Color.holoDivider.opacity(0.55))
                                    .padding(.leading, 56)
                            }
                        }
                    }
                    .padding(.horizontal, HoloSpacing.xs)
                    .padding(.vertical, HoloSpacing.xs)
                    .background(Color.holoToolSurface)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
                }
            }
        }
    }

    private func dayHeader(dateString: String, expense: Decimal, income: Decimal) -> some View {
        HStack {
            Text(dateString)
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if expense > 0 {
                Text("-\(NumberFormatter.compactCurrency(expense))")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundColor(.holoToolError)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else if expense < 0 {
                Text(String(localized: "退 \(NumberFormatter.compactCurrency(-expense))"))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundColor(.holoSuccess)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            if income > 0 {
                Text("+\(NumberFormatter.compactCurrency(income))")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundColor(.holoSuccess)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, HoloSpacing.xs)
    }

    private var emptyState: some View {
        VStack(spacing: HoloSpacing.sm) {
            Image(systemName: "tray")
                .font(.system(size: 28, weight: .light))
                .foregroundColor(.holoTextSecondary.opacity(0.5))
            Text("暂无交易记录")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, HoloSpacing.xl)
    }


}

// MARK: - 分类构成横条区

/// 分类构成（一级口径）横条列表：名称 + 金额占比 + 比例条。
/// 传入 onSelect 时横条可点（点入该分类的明细下钻页）；不传回调则纯静态展示。
struct ScopeCategoryBars: View {
    let aggregations: [CategoryAggregation]
    var onSelect: ((CategoryAggregation) -> Void)? = nil

    var body: some View {
        if aggregations.isEmpty {
            Text(String(localized: "该时间范围内无支出"))
                .font(.system(size: 12))
                .foregroundColor(.holoTextSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, HoloSpacing.md)
        } else {
            let maxAmount = aggregations.first?.amount ?? 1
            VStack(spacing: HoloSpacing.md) {
                ForEach(aggregations) { item in
                    topRow(item, maxAmount: maxAmount)
                }
            }
        }
    }

    @ViewBuilder
    private func topRow(_ item: CategoryAggregation, maxAmount: Decimal) -> some View {
        let content = HStack(spacing: HoloSpacing.sm) {
            Text(item.category.name)
                .font(.holoCaption)
                .foregroundColor(.holoTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 72, alignment: .leading)

            HoloProgress(value: maxAmount > 0 ? Double(truncating: (item.amount / maxAmount) as NSDecimalNumber) : 0, color: .holoPrimary, lineWidth: 6)

            Text("\(item.formattedCompactAmount) · \(item.formattedPercentage)")
                .font(.system(size: 10, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.holoTextSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .frame(height: 16)
        .contentShape(Rectangle())

        if let onSelect {
            Button {
                onSelect(item)
            } label: {
                content
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }


}

// MARK: - 交易流水行

/// 维度子视图的交易流水行（icon + 备注 + 日期 + 金额）
struct ScopeTxnRow: View {
    let transaction: Transaction

    var body: some View {
        HStack(spacing: HoloSpacing.sm) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.holoBackground)
                // 分类 icon 字段存的是图标键名（cat_transport 等），必须走统一渲染器
                // 解析成资产图/emoji/兜底图形；直接当 SF Symbol 或文本渲染会露出键名截断
                if let category = transaction.category {
                    transactionCategoryIcon(category, size: 24)
                } else {
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.holoTextSecondary)
                }
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 1) {
                Text(transaction.note?.isEmpty == false ? transaction.note! : (transaction.category?.name ?? "-"))
                    .font(.holoCaption)
                    .foregroundColor(.holoTextPrimary)
                    .lineLimit(1)

                Text(Self.dateText(transaction.date))
                    .font(.system(size: 10))
                    .foregroundColor(.holoTextPlaceholder)
            }

            Spacer(minLength: HoloSpacing.sm)

            let isExpense = transaction.transactionType == .expense
            Text("\(isExpense ? "-" : "+")\(NumberFormatter.currency.string(from: transaction.amount.decimalValue as NSDecimalNumber) ?? "")")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(isExpense ? .holoError : .holoSuccess)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .layoutPriority(1)
        }
        .padding(.vertical, 5)
    }

    private static func dateText(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M/d"
        return df.string(from: date)
    }
}
