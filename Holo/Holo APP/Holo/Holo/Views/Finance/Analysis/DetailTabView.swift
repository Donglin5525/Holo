//
//  DetailTabView.swift
//  Holo
//
//  明细 Tab 视图
//  收支趋势柱状卡（与总览/项目/账户同款）固定在顶部 + 交易明细独立滚动
//  支持按粒度下钻显示数据
//

import SwiftUI

/// 缓存的日期格式器：图表逐日取标签、列表分组头/时段标题逐行取文案，
/// 内联新建是每次渲染的持续开销（体检 R0-5）
private enum DetailTabFormatters {
    static let dayLabel: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M.d"
        return df
    }()

    static let weekLabel: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M/d"
        return df
    }()

    static let monthLabel: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M月"
        return df
    }()

    static let dayWeekday: DateFormatter = {
        let df = DateFormatter()
        df.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        return df
    }()
}

// MARK: - DetailTabView

/// 明细 Tab 视图：
/// 紧凑无卡趋势图与「交易明细」头常驻固定在顶部（2026-10-30 东林拍板交互：
/// 图表不动、下方明细独立滚动，横滑/点柱实时定位下方列表；
/// 2026-11-26 去掉白卡外壳与冗余读数后压缩图表区高度，首屏即可直出 5-6 条明细）
struct DetailTabView: View {
    @ObservedObject var state: FinanceAnalysisState
    /// push 覆盖层模式：外层已带返回栏与分类标题，分类筛选横幅不在本页重复出现
    var isPushed: Bool = false
    @State private var editingTransaction: Transaction?
    @State private var sortOrder: FinanceDetailSortOrder = .timeDescending
    @State private var listScrollTarget: Date?
    @State private var listScrollRequestID = 0
    /// 缓存派生的分组/图表/退款汇总：避免横滑趋势图改变 selectedChartDate 时每帧重算几百笔账单
    @State private var cachedFilteredTransactions: [Transaction] = []
    @State private var cachedTotals: (expense: Decimal, income: Decimal) = (0, 0)
    @State private var cachedChartPoints: [ChartDataPoint] = []
    @State private var cachedDayGroups: [DayGroup] = []
    @State private var cachedAmountSorted: [Transaction] = []
    @State private var cachedRefundTotals: [UUID: Decimal] = [:]
    @State private var cachedChartGranularity: ChartGranularity = .day

    private struct DayGroup: Identifiable {
        let date: Date
        let transactions: [Transaction]
        let expense: Decimal
        let income: Decimal
        var id: Date { date }
    }

    private struct DerivationKey: Equatable {
        let txCount: Int
        let firstID: UUID?
        let lastID: UUID?
        let categoryID: UUID?
        let sortOrder: FinanceDetailSortOrder
        let rangeStart: Date
        let rangeEnd: Date
    }

    private var derivationKey: DerivationKey {
        let range = state.currentDateRange
        return DerivationKey(
            txCount: state.transactions.count,
            firstID: state.transactions.first?.id,
            lastID: state.transactions.last?.id,
            categoryID: state.selectedDetailCategory?.id,
            sortOrder: sortOrder,
            rangeStart: range.start,
            rangeEnd: range.end
        )
    }

    private func rebuildDerivedData() {
        let filtered: [Transaction]
        if let category = state.selectedDetailCategory {
            filtered = state.transactions.filter {
                state.transaction($0, matchesDetailCategory: category)
            }
        } else {
            filtered = state.transactions
        }

        let stats = filtered.filter { !$0.isReconciliationAdjustment }
        let exp = stats.filter { $0.statisticsType == .expense }.reduce(Decimal(0)) { $0 + $1.statisticsAmount }
        let inc = stats.filter { $0.statisticsType == .income }.reduce(Decimal(0)) { $0 + $1.statisticsAmount }

        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filtered) { tx in
            calendar.startOfDay(for: tx.date)
        }
        let range = state.currentDateRange
        let rangeDayCount = max(calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 1, 1)
        let rawGranularity = ChartGranularity.from(dayCount: rangeDayCount)
        let chartGranularity: ChartGranularity = rawGranularity == .hour ? .day : rawGranularity
        var current = calendar.startOfDay(for: range.start)
        let effectiveEnd = FinanceAnalysisState.effectiveChartEnd(
            start: range.start,
            end: range.end,
            transactions: filtered,
            calendar: calendar
        )
        let end = calendar.startOfDay(for: effectiveEnd)
        var points: [ChartDataPoint] = []
        while current < end {
            let next: Date?
            let label: String
            switch chartGranularity {
            case .hour, .day:
                next = calendar.date(byAdding: .day, value: 1, to: current)
                label = DetailTabFormatters.dayLabel.string(from: current)
            case .week:
                next = calendar.date(byAdding: .weekOfYear, value: 1, to: current)
                label = DetailTabFormatters.weekLabel.string(from: current)
            case .month:
                next = calendar.date(byAdding: .month, value: 1, to: current)
                label = DetailTabFormatters.monthLabel.string(from: current)
            }
            guard let nextDate = next else { break }

            let bucketTxns: [Transaction]
            if chartGranularity == .day {
                bucketTxns = grouped[current] ?? []
            } else {
                bucketTxns = filtered.filter { tx in
                    tx.date >= current && tx.date < nextDate
                }
            }
            let bucketStats = bucketTxns.filter { !$0.isReconciliationAdjustment }
            let bucketExp = bucketStats
                .filter { $0.statisticsType == .expense }
                .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
            let bucketInc = bucketStats
                .filter { $0.statisticsType == .income }
                .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
            points.append(ChartDataPoint(
                date: current,
                label: label,
                expense: bucketExp,
                income: bucketInc,
                transactionCount: bucketTxns.count
            ))
            current = nextDate
        }

        let dates = grouped.keys.sorted {
            sortOrder == .timeAscending ? $0 < $1 : $0 > $1
        }
        let groups: [DayGroup] = dates.map { date in
            let dayTx = sortedTransactions(grouped[date] ?? [])
            let dayExp = dayTx.filter { $0.statisticsType == .expense }.reduce(Decimal(0)) { $0 + $1.statisticsAmount }
            let dayInc = dayTx.filter { $0.statisticsType == .income }.reduce(Decimal(0)) { $0 + $1.statisticsAmount }
            return DayGroup(date: date, transactions: dayTx, expense: dayExp, income: dayInc)
        }

        // 一次遍历按原交易 ID 汇总当期退款总额，消除百行 TransactionRowView 各自跑 .task N+1 查库
        var refundMap: [UUID: Decimal] = [:]
        for tx in state.transactions where tx.isRefund {
            if let origID = tx.refundOfTransactionId {
                refundMap[origID, default: 0] += tx.amountAsDecimal
            }
        }

        cachedFilteredTransactions = filtered
        cachedTotals = (exp, inc)
        cachedChartPoints = points
        cachedDayGroups = groups
        cachedAmountSorted = sortOrder.groupsByDay ? [] : sortedTransactions(filtered)
        cachedRefundTotals = refundMap
        cachedChartGranularity = chartGranularity
    }

    private var filteredTransactions: [Transaction] { cachedFilteredTransactions }
    private var filteredTotals: (expense: Decimal, income: Decimal) { cachedTotals }
    private var sortedFilteredTransactions: [Transaction] { cachedAmountSorted }
    private var dailyChartDataPoints: [ChartDataPoint] { cachedChartPoints }

    var body: some View {
        // 趋势图与列表头常驻固定在顶部，滚动的只有下方交易明细；
        // 图表在滚动容器之外，横滑/点按选日实时联动列表定位，且不存在双层滚动顶牛。
        VStack(spacing: 0) {
            trendSection
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 10)
                .padding(.bottom, 10)

            HoloHairlineDivider()

            transactionListHeader
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 10)
                .padding(.bottom, 6)

            ScrollViewReader { listProxy in
                ScrollView {
                    transactionListContent
                        .padding(.horizontal, HoloSpacing.page)
                        .padding(.bottom, HoloSpacing.xxl)
                }
                .scrollIndicators(.hidden)
                .onChange(of: listScrollRequestID) { _, _ in
                    guard let target = listScrollTarget else { return }
                    // 排序模式切换与列表重建发生在同一轮更新，下一帧再定位可确保锚点已存在。
                    DispatchQueue.main.async {
                        withAnimation(HoloAnimation.standard) {
                            listProxy.scrollTo(target, anchor: .top)
                        }
                    }
                }
            }
        }
        .background(Color.holoToolBackground)
        .onAppear { rebuildDerivedData() }
        .onChange(of: derivationKey) { _, _ in rebuildDerivedData() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
            DispatchQueue.main.async { rebuildDerivedData() }
        }
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionSheet(editingTransaction: transaction) { _ in
                state.refresh()
                rebuildDerivedData()
            }
        }
    }

    private var trendSection: some View {
        let totals = filteredTotals
        let expText = NumberFormatter.compactCurrency(totals.expense)
        let incText = NumberFormatter.compactCurrency(totals.income)
        return VStack(spacing: HoloSpacing.sm) {
            if !isPushed, let category = state.selectedDetailCategory {
                categoryFilterBanner(category)
            }

            TrendChartView(
                dataPoints: dailyChartDataPoints,
                showsBalanceLine: false,
                selectedDate: state.selectedChartDate,
                onScrubDate: selectChartDateAndScroll,
                usesDayTickAnchors: cachedChartGranularity == .day,
                isCardless: true,
                compactMode: true,
                compactSummary: (expense: expText, income: incText)
            )
        }
    }

    /// 趋势图负责选择日期，明细仍保留全量数据，只改变列表当前可见位置。
    /// 时间定位与金额排序语义冲突时自动回到“时间从新到旧”，避免日期锚点失真。
    private func selectChartDateAndScroll(_ date: Date) {
        let calendar = Calendar.current
        let bucketStart = calendar.startOfDay(for: date)
        let targetDay: Date?
        if cachedChartGranularity == .day {
            let hasDay = dailyChartDataPoints.contains {
                $0.hasTransactions && calendar.isDate($0.date, inSameDayAs: bucketStart)
            }
            targetDay = hasDay ? bucketStart : nil
        } else {
            let bucketEnd: Date
            switch cachedChartGranularity {
            case .week:
                bucketEnd = calendar.date(byAdding: .weekOfYear, value: 1, to: bucketStart) ?? bucketStart
            case .month:
                bucketEnd = calendar.date(byAdding: .month, value: 1, to: bucketStart) ?? bucketStart
            case .hour, .day:
                bucketEnd = calendar.date(byAdding: .day, value: 1, to: bucketStart) ?? bucketStart
            }
            targetDay = cachedDayGroups.first { group in
                group.date >= bucketStart && group.date < bucketEnd
            }?.date
        }
        guard let targetDay else { return }

        sortOrder = sortOrder.orderForChartNavigation

        state.selectChartDate(targetDay)
        listScrollTarget = targetDay
        listScrollRequestID &+= 1
    }

    private func sortValue(for transaction: Transaction) -> FinanceDetailSortValue {
        FinanceDetailSortValue(
            id: transaction.id,
            date: transaction.date,
            amount: transaction.amount.decimalValue
        )
    }

    // MARK: - 分类筛选

    private func categoryFilterBanner(_ category: Category) -> some View {
        HStack(spacing: HoloSpacing.sm) {
            transactionCategoryIcon(category, size: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(category.name)明细")
                    .holoText(.body)
                    .fontWeight(.semibold)
                    .foregroundColor(.holoToolText)

                Text("\(filteredTransactions.count) 笔 · 当前日期范围")
                    .holoText(.supporting)
                    .foregroundColor(.holoToolTextSecondary)
            }

            Spacer()

            Button {
                state.selectDetailCategory(nil)
            } label: {
                Text("清除")
                    .holoText(.supporting)
                    .foregroundColor(.holoPrimary)
                    .padding(.horizontal, HoloSpacing.sm)
                    .padding(.vertical, HoloSpacing.xs)
                    .background(Color.holoPrimary.opacity(0.08))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    // MARK: - 全部交易列表

    private var transactionListHeader: some View {
        HStack(spacing: HoloSpacing.sm) {
            Text("交易明细")
                .holoText(.sectionTitle)
                .foregroundColor(.holoToolText)

            Text("\(filteredTransactions.count) 笔")
                .font(.holoTinyLabel)
                .foregroundColor(.holoToolTextSecondary)

            Spacer()

            sortMenu
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(FinanceDetailSortOrder.allCases) { order in
                Button {
                    sortOrder = order
                } label: {
                    if sortOrder == order {
                        Label(order.menuTitle, systemImage: "checkmark")
                    } else {
                        Text(order.menuTitle)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: sortOrder.systemImage)
                    .font(.system(size: 9, weight: .semibold))
                Text(sortOrder.compactTitle)
                    .font(.holoTinyLabel)
                    .fontWeight(.semibold)
            }
            .foregroundColor(.holoPrimary)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.holoPrimary.opacity(0.1))
            .clipShape(Capsule())
        }
        .accessibilityLabel(String(localized: "切换交易明细排序"))
        .accessibilityValue(sortOrder.menuTitle)
    }

    @ViewBuilder
    private var transactionListContent: some View {
        if filteredTransactions.isEmpty {
            emptyTransactionState
        } else if sortOrder.groupsByDay {
            groupedTransactionsView
        } else {
            amountSortedTransactionsView
        }
    }

    // MARK: - 分组交易列表

    private var groupedTransactionsView: some View {
        // 真懒加载 LazyVStack：避免一次实例化整月/整年几百笔 TransactionRowView 导致进页与滚动卡顿
        LazyVStack(alignment: .leading, spacing: HoloSpacing.md) {
            ForEach(cachedDayGroups) { group in
                VStack(alignment: .leading, spacing: 2) {
                    dateHeader(date: group.date, expense: group.expense, income: group.income)
                    compactTransactionRows(group.transactions, showsDate: false)
                }
            }
        }
    }

    private var amountSortedTransactionsView: some View {
        LazyVStack(spacing: 0) {
            ForEach(sortedFilteredTransactions.renderable) { transaction in
                TransactionRowView(
                    transaction: transaction,
                    isCompact: true,
                    showsDate: true,
                    preloadedRefundTotal: .some(cachedRefundTotals[transaction.id])
                ) {
                    editingTransaction = transaction
                }

                if transaction.id != sortedFilteredTransactions.last?.id {
                    Divider()
                        .background(Color.holoDivider.opacity(0.55))
                        .padding(.leading, 56)
                }
            }
        }
    }

    private func dateHeader(date: Date, expense: Decimal, income: Decimal) -> some View {
        return HStack(spacing: HoloSpacing.sm) {
            Text(DetailTabFormatters.dayWeekday.string(from: date))
                .holoText(.supporting)
                .foregroundColor(.holoToolTextSecondary)

            Spacer(minLength: 4)

            if expense > 0 {
                Text("-\(NumberFormatter.compactCurrency(expense))")
                    .font(.holoLabel)
                    .monospacedDigit()
                    .foregroundColor(.holoToolError)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            if income > 0 {
                Text("+\(NumberFormatter.compactCurrency(income))")
                    .font(.holoLabel)
                    .monospacedDigit()
                    .foregroundColor(.holoSuccess)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        // 水平与行内图标左缘同列（6pt，修旧版 xs 的顶格错位）；上下补一档呼吸
        .padding(.horizontal, 6)
        .padding(.vertical, HoloSpacing.xs)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.sm)
                .fill(isSelectedDay(date) ? Color.holoPrimary.opacity(0.08) : Color.clear)
        )
        .id(date)
    }

    private func compactTransactionRows(
        _ transactions: [Transaction],
        showsDate: Bool
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(transactions.renderable) { transaction in
                TransactionRowView(
                    transaction: transaction,
                    isCompact: true,
                    showsDate: showsDate,
                    preloadedRefundTotal: .some(cachedRefundTotals[transaction.id])
                ) {
                    editingTransaction = transaction
                }

                if transaction.id != transactions.last?.id {
                    Divider()
                        .background(Color.holoDivider.opacity(0.55))
                        .padding(.leading, 56)
                }
            }
        }
    }

    private func sortedTransactions(_ transactions: [Transaction]) -> [Transaction] {
        transactions.sorted {
            sortOrder.areInIncreasingOrder(sortValue(for: $0), sortValue(for: $1))
        }
    }

    private func isSelectedDay(_ date: Date) -> Bool {
        guard let selectedDate = state.selectedChartDate else { return false }
        return Calendar.current.isDate(date, inSameDayAs: selectedDate)
    }

    // MARK: - 空状态

    private var emptyTransactionState: some View {
        VStack(spacing: HoloSpacing.md) {
            Image(systemName: "tray")
                .font(.system(size: 40, weight: .light))
                .foregroundColor(.holoToolTextSecondary.opacity(0.5))

            Text("暂无交易记录")
                .holoText(.supporting)
                .foregroundColor(.holoToolTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, HoloSpacing.xxl)
    }
}

// MARK: - Preview

#Preview {
    DetailTabView(state: FinanceAnalysisState())
}
