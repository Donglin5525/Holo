//
//  BudgetCategoryDetailSheet.swift
//  Holo
//
//  科目预算明细弹层 — 预算详情页「分类预算」区点行进入
//  头部 = 该科目预算进度卡（全部账户视角下同科目多账户合并口径），
//  列表 = 预算口径明细（fetchBudgetExpense/RefundTransactions 与已花金额同源同谓词）：
//  支出笔与退款笔都展示，日汇总与合计按净额（支出 − 退款），保证明细加起来 = 已花，一笔不差。
//

import SwiftUI

struct BudgetCategoryDetailSheet: View {

    let categoryId: UUID
    /// 视角账户；nil = 全部账户（同科目跨账户合并展示）
    let accountId: UUID?

    @Environment(\.dismiss) private var dismiss

    @State private var overview: CategoryBudgetOverview?
    @State private var transactions: [Transaction] = []
    @State private var cachedDayGroups: [(date: Date, label: String, net: Decimal, items: [Transaction])] = []
    @State private var cachedRefundTotals: [UUID: Decimal] = [:]
    @State private var cachedTransferRecords: [UUID: FinanceRepository.TransferRecord] = [:]
    @State private var accounts: [Account] = []
    @State private var editingTransaction: Transaction?
    @State private var editingStatus: BudgetStatus?
    @State private var showEditPicker = false

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: HoloSpacing.lg) {
                    if let overview {
                        progressCard(overview)
                        editBudgetButton(overview)
                        transactionList
                    } else {
                        emptyBudgetState
                    }
                }
                .padding(HoloSpacing.lg)
                // 弹层高度跟内容走：预算明细多时不再卡在半屏
                .holoContentFittedSheet(navigationBar: true)
            }
            .background(Color.holoBackground)
            .navigationTitle(overview?.categoryName ?? String(localized: "分类预算"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（「完成」只是关闭，由 ✕ / Esc 承担）
            .holoMacSheetHeader(overview?.categoryName ?? String(localized: "分类预算"))
            #else
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                    Button(String(localized: "完成")) { dismiss() }
                        .foregroundColor(.holoTextSecondary)
                }
            }
            #endif
        }
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionSheet(editingTransaction: transaction) { _ in }
        }
        .sheet(item: $editingStatus) { status in
            Group {
                if let account = accounts.first(where: { $0.id == status.budget.accountId }) {
                    BudgetSettingsSheet(
                        account: account,
                        existingBudget: status.budget,
                        initialMode: .category
                    ) { }
                }
            }
        }
        .holoBottomActionSheet(
            isPresented: $showEditPicker,
            title: String(localized: "编辑哪个预算？")
        ) {
            (overview?.statuses ?? []).map { status in
                HoloBottomAction(editPickerLabel(status)) {
                    editingStatus = status
                }
            }
        }
        .presentationDragIndicator(.visible)
        .onAppear { loadData() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
            loadData()
        }
    }

    // MARK: - 进度卡（合并口径，视觉语言与预算详情页主舞台一致）

    private func progressCard(_ overview: CategoryBudgetOverview) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: HoloSpacing.md) {
                CategoryIconBadge(
                    iconName: overview.categoryIcon,
                    color: HoloEntityPalette.color(forHex: overview.categoryColor),
                    diameter: 40
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(overview.categoryName)
                        .font(.holoHeading)
                        .foregroundColor(.holoTextPrimary)
                    if overview.statuses.count > 1 {
                        Text(String(localized: "已合并 \(overview.statuses.count) 个账户的预算"))
                            .font(.system(size: 11))
                            .foregroundColor(.holoTextPlaceholder)
                    }
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(overview.isOverBudget ? String(localized: "已超支") : String(localized: "本月剩余"))
                    .font(.holoLabel)
                    .foregroundColor(overview.isOverBudget ? .holoError : .holoTextSecondary)
                HStack(spacing: 4) {
                    if overview.isOverBudget {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(.holoToolError)
                    }
                    Text(NumberFormatter.currency.string(from: NSDecimalNumber(decimal: overview.isOverBudget ? max(0, -overview.totalRemainingAmount) : overview.totalRemainingAmount)) ?? "¥0")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundColor(overview.isOverBudget ? .holoError : .holoTextPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("/ \(NumberFormatter.currency.string(from: NSDecimalNumber(decimal: overview.totalBudgetAmount)) ?? "¥0")")
                        .font(.holoLabel)
                        .foregroundColor(.holoTextSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                HoloProgress(value: overview.progress, color: budgetProgressColor(overview.progress), lineWidth: 6)
                if overview.isOverBudget {
                    Text(String(localized: "超支 \(max(1, Int(ceil((overview.progress - 1.0) * 100))))%"))
                        .font(.holoTinyLabel)
                        .foregroundColor(.holoToolError)
                }
            }
        }
        .padding(16)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: HoloRadius.lg).stroke(Color.holoBorder, lineWidth: 1))
        .shadow(color: HoloShadow.card, radius: 4, y: 1)
    }

    private func editBudgetButton(_ overview: CategoryBudgetOverview) -> some View {
        Button {
            gateCategoryBudget {
                if overview.statuses.count > 1 {
                    showEditPicker = true
                } else if let status = overview.statuses.first {
                    editingStatus = status
                }
            }
        } label: {
            HStack {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14))
                Text(String(localized: "编辑预算"))
                    .font(.system(size: 15, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Color.holoPrimary)
            .foregroundColor(.white)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
        }
        .buttonStyle(.plain)
    }

    private func gateCategoryBudget(_ open: @escaping () -> Void) {
        guard HoloEntitlementState.shared.isPlusActive else {
            HoloPlusActionCoordinator.shared.requirePlus(context: .budget, resume: open)
            return
        }
        open()
    }

    private func editPickerLabel(_ status: BudgetStatus) -> String {
        let accountName = accounts.first(where: { $0.id == status.budget.accountId })?.name ?? String(localized: "未知账户")
        let amount = NumberFormatter.currency.string(from: NSDecimalNumber(decimal: status.budgetAmount)) ?? "¥0"
        return "\(accountName) · \(amount)"
    }

    // MARK: - 明细列表（按天分组，日汇总按净额）

    private var transactionList: some View {
        Group {
            if transactions.isEmpty {
                emptyTransactionState
            } else {
                groupedTransactionView
                totalFooter
            }
        }
    }

    private static let dayHeaderFormatter: DateFormatter = {
        let df = DateFormatter()
        df.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        return df
    }()

    private var groupedTransactionView: some View {
        LazyVStack(spacing: HoloSpacing.lg) {
            ForEach(cachedDayGroups, id: \.date) { group in
                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    dateHeader(dateString: group.label, net: group.net)

                    VStack(spacing: 0) {
                        ForEach(group.items.renderable) { tx in
                            TransactionRowView(
                                transaction: tx,
                                preloadedRefundTotal: .some(cachedRefundTotals[tx.id]),
                                preloadedTransferRecord: .some(tx.transferGroupId.flatMap { cachedTransferRecords[$0] })
                            ) {
                                editingTransaction = tx
                            }
                            if tx.id != group.items.last?.id {
                                Divider().padding(.leading, 72)
                            }
                        }
                    }
                    .background(Color.holoCardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
                }
            }
        }
    }

    private func dateHeader(dateString: String, net: Decimal) -> some View {
        HStack {
            Text(dateString)
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
            Spacer()
            if net > 0 {
                Text("-\(NumberFormatter.currency.string(from: NSDecimalNumber(decimal: net)) ?? "")")
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolError)
            } else if net < 0 {
                Text(String(localized: "退 \(NumberFormatter.currency.string(from: NSDecimalNumber(decimal: -net)) ?? "")"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoSuccess)
            }
        }
        .padding(.horizontal, HoloSpacing.xs)
    }

    /// 对账行：列表净额合计 = 头部已花，用户可逐日对账
    private var totalFooter: some View {
        HStack {
            Text(String(localized: "本月合计 · \(transactions.filter { $0.statisticsType == .expense }.count) 笔"))
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
            Spacer()
            if let overview {
                Text(String(localized: "已花 \(NumberFormatter.currency.string(from: NSDecimalNumber(decimal: overview.totalSpentAmount)) ?? "¥0")"))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(.holoTextPrimary)
            }
        }
        .padding(.horizontal, HoloSpacing.xs)
    }

    // MARK: - 空态

    private var emptyTransactionState: some View {
        VStack(spacing: HoloSpacing.sm) {
            Image(systemName: "tray")
                .font(.system(size: 28, weight: .light))
                .foregroundColor(.holoTextSecondary.opacity(0.5))
            Text(String(localized: "本月该科目还没有支出"))
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, HoloSpacing.xl)
    }

    private var emptyBudgetState: some View {
        VStack(spacing: HoloSpacing.sm) {
            Image(systemName: "chart.pie")
                .font(.system(size: 28, weight: .light))
                .foregroundColor(.holoTextSecondary.opacity(0.5))
            Text(String(localized: "该科目的预算已删除"))
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, HoloSpacing.xl)
    }

    // MARK: - 数据（明细与已花同源：同款预算口径查询）

    private func loadData() {
        accounts = FinanceRepository.shared.getAccounts(includeArchived: false)
        guard let current = BudgetRepository.shared.computeCategoryBudgetOverview(categoryId: categoryId, accountId: accountId) else {
            overview = nil
            transactions = []
            cachedDayGroups = []
            cachedRefundTotals = [:]
            cachedTransferRecords = [:]
            return
        }
        overview = current

        var all: [Transaction] = []
        for status in current.statuses {
            let range = (start: status.periodStartDate, end: status.periodEndDate)
            let budgetAccountId = status.budget.accountId
            all += BudgetRepository.shared.fetchBudgetExpenseTransactions(
                range: range, accountId: budgetAccountId, categoryId: categoryId
            )
            all += BudgetRepository.shared.fetchBudgetRefundTransactions(
                range: range, accountId: budgetAccountId, categoryId: categoryId
            )
        }
        let sorted = all.sorted { $0.date > $1.date }
        transactions = sorted
        let cal = Calendar.current
        let grouped = Dictionary(grouping: sorted.renderable) { cal.startOfDay(for: $0.date) }
        cachedDayGroups = grouped.keys.sorted(by: >).compactMap { date in
            guard let dayTxns = grouped[date], !dayTxns.isEmpty else { return nil }
            // 统计口径：退款笔按负支出冲减当日净额（与头部「已花」对齐，避免收入侧双倍减）
            let net = dayTxns.reduce(Decimal(0)) { sum, tx in
                tx.statisticsType == .expense
                    ? sum + tx.statisticsAmount
                    : sum - tx.statisticsAmount
            }
            return (date: date, label: Self.dayHeaderFormatter.string(from: date), net: net, items: dayTxns)
        }
        let expenseIDs = sorted.compactMap { ($0.transactionType == .expense && !$0.isRefund && !$0.isTransfer) ? $0.id : nil }
        cachedRefundTotals = FinanceRepository.shared.fetchRefundTotalsByOriginalID(expenseIDs)
        let transferGroupIDs = sorted.compactMap(\.transferGroupId)
        cachedTransferRecords = FinanceRepository.shared.fetchTransferRecordsByGroupId(transferGroupIDs)
    }
}
