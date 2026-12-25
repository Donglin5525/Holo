//
//  FinanceAnalysisState.swift
//  Holo
//
//  财务分析模块的状态管理
//  参考 CalendarState 模式实现
//

import SwiftUI
import Combine
import os.log

// MARK: - 构成趋势数据

/// 类别页「构成趋势」档：近 6 个整月的一级分类构成（顶层 4 类 + 其他）
struct HoloCategoryTrendData: Equatable {
    let buckets: [HoloStackedAreaBucket]
    let series: [HoloStackedAreaSeries]
}

// MARK: - FinanceAnalysisState

/// 财务分析模块状态管理器
@MainActor
class FinanceAnalysisState: ObservableObject {

    private let logger = Logger(subsystem: "com.holo.app", category: "FinanceAnalysisState")

    // MARK: - 发布属性

    /// 当前选中的时间范围
    @Published var timeRange: TimeRange = .month

    /// 原始时间范围类型（用于导航时保持类型）
    @Published var originalTimeRange: TimeRange = .month

    /// 年档口径（自然年/记账年），选择记忆到下次进入；仅年档生效
    @Published var yearBasis: FinanceYearBasis = FinanceYearBasis.loadDefault()

    /// 自定义时间范围（仅当 timeRange == .custom 时使用）
    @Published var customDateRange: (start: Date, end: Date)?

    /// 时间范围内的所有交易
    @Published var transactions: [Transaction] = []

    /// 图表数据点（按粒度聚合）
    @Published var chartDataPoints: [ChartDataPoint] = []

    /// 上一个同口径年的汇总（年档同比对照；非年档为空汇总）
    @Published var previousPeriodSummary: PeriodSummary = .empty()

    /// 年档同比对照点（今年 vs 上一个同口径年，按月/账期逐桶；非年档为空）
    @Published var yearComparisonPoints: [YearComparisonPoint] = []

    /// 支出分类聚合
    @Published var expenseCategoryAggregations: [CategoryAggregation] = []

    /// 收入分类聚合
    @Published var incomeCategoryAggregations: [CategoryAggregation] = []

    /// 周期汇总数据
    @Published var periodSummary: PeriodSummary = .empty()

    /// 下钻选中的一级分类（用于类别 Tab 下钻）
    @Published var selectedTopCategory: Category?

    /// 一期 M3：分类统计是否按购物小账拆类（默认开；仅当本期存在小账时露出切换）
    @Published var useLineItemCategorySplit: Bool = {
        if UserDefaults.standard.object(forKey: "finance.analysis.useLineItemSplit") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "finance.analysis.useLineItemSplit")
    }() {
        didSet {
            UserDefaults.standard.set(useLineItemCategorySplit, forKey: "finance.analysis.useLineItemSplit")
        }
    }

    /// 一期 M3：当前周期内是否存在挂购物小账的支出记录
    @Published var hasLineItemTransactionsInPeriod: Bool = false

    /// 下钻后的二级分类聚合
    @Published var drillDownAggregations: [CategoryAggregation] = []

    /// 收支卡「现金流」档（趋势 ⇄ 现金流分段切换）：期初→收入→支出分类→期末；空 = 无现金流可讲
    @Published var cashflowItems: [HoloWaterfallItem] = []

    /// 类别页「构成趋势」档数据（随类别页类型/项目过滤口径加载）
    @Published var categoryTrend: HoloCategoryTrendData? = nil

    /// 是否正在加载
    @Published var isLoading: Bool = false

    /// 图表选中的数据点日期（用于明细 Tab 点击交互）
    @Published var selectedChartDate: Date?

    /// 明细 Tab 当前分类筛选（从 TOP3 等入口跳转时使用）
    @Published var selectedDetailCategory: Category?

    // MARK: - 维度页签数据（项目/账户 Tab）

    /// 账户页签列表（活账户在前、归档在后，loadData 刷新）
    @Published private(set) var availableAccounts: [Account] = []

    /// 项目页签列表（本期有支出的按支出降序在前，其余按创建时间倒序在后）
    @Published private(set) var availableFinanceProjects: [FinanceProject] = []

    /// 本期各账户收支聚合（账户页签列表；支出口径含退款负冲）
    @Published private(set) var accountAggregations: [AccountAggregation] = []

    /// 本期各项目支出聚合（项目页签列表，受全局筛选约束）
    @Published private(set) var financeProjectAggregations: [FinanceProjectAggregation] = []

    /// 本期全量各项目支出聚合（不受项目筛选影响，供全局筛选面板展示各项目本期花费）
    @Published private(set) var allPeriodProjectAggregations: [FinanceProjectAggregation] = []

    // MARK: - 统计页推入页

    /// 「标签」页签点行推入的明细（某个对象 / 标签，或「没有标」的那批账）。
    @Published var pushedTagDetail: FinanceTagDetailTarget?

    /// 分类明细 / 分类下钻这两个推入页是否在场。它们的状态类型属于界面层，放不进状态层
    ///（非界面层不得依赖功能界面），由 FinanceAnalysisView 在推入 / 收起时同步过来
    @Published var hasCategoryPushedPage = false

    /// 是否有推入页在场。财务模块根视图的模块级右滑手势据此整层让位——推入页自带右滑返回，
    /// 外层不让的话左缘触摸会被它截留，右滑越过推入页直接关掉整个财务模块（见 FinanceView）
    var hasPushedPage: Bool {
        hasCategoryPushedPage || pushedTagDetail != nil
    }

    // MARK: - 统计页全局筛选（2026-12-16 东林拍板：升级为全页可扩展全局筛选，联动全部页签）

    /// 全局筛选条件（在统计页内切页签、滑月份保持生效；离开统计页或重启自动回到默认全部）
    @Published var globalFilter: FinanceAnalysisFilter = .empty

    /// 按当前全局筛选过滤后的项目列表（供项目页签渲染）
    var filteredFinanceProjects: [FinanceProject] {
        guard !globalFilter.projectFilter.isEmpty else { return availableFinanceProjects }
        return availableFinanceProjects.filter { globalFilter.projectFilter.matches(projectId: $0.id) }
    }

    // MARK: - 私有属性

    private let repository = FinanceRepository.shared
    private var loadGate = FinanceAnalysisLoadGate()

    // MARK: - 计算属性

    /// 当前时间范围的实际起止日期
    var currentDateRange: (start: Date, end: Date) {
        // 优先使用自定义范围（包括导航后的范围）
        if let custom = customDateRange {
            return custom
        }
        // 年档按口径取区间（自然年/记账年）
        if timeRange == .year {
            return timeRange.yearDateRange(basis: yearBasis)
        }
        return timeRange.dateRange()
    }

    /// 是否处于年档（同比卡/月均口径/年预算卡的启用条件）
    var isYearView: Bool { timeRange == .year }

    /// 是否允许右翻到下一个周期：窗口末端已越过「现在」即视为当前/未来周期，禁用
    var canNavigateToNext: Bool {
        FinanceAnalysisNextGate.canNavigateNext(rangeEnd: currentDateRange.end, now: Date())
    }

    /// 年档同比标签：看当前周期（含今天）沿用「今年/上一个记账年」既有文案；
    /// 直选或翻到历史年改用年份数字——看 2025 年不应再自称「今年」。
    /// 记账年命名跟随「起始年」规则，上一年即起始年 - 1（12 个账期前）。
    var yearComparisonLabels: (current: String, previous: String) {
        let (start, end) = currentDateRange
        let now = Date()
        if start <= now && now < end {
            return (String(localized: "今年"), yearBasis.previousYearLabel)
        }
        let year = Calendar.current.component(.year, from: start)
        return ("\(year)年", "\(year - 1)年")
    }

    /// 年口径切换是否可用：记账起始日为 1 号时两种口径等价，不提供切换
    var yearBasisSwitchAvailable: Bool {
        !FinancePeriodSettings.shared.isNaturalMonth
    }

    /// 当前时间范围的天数
    var dayCount: Int {
        let (start, end) = currentDateRange
        let calendar = Calendar.current
        let components = calendar.dateComponents([.day], from: start, to: end)
        return max(components.day ?? 1, 1)
    }

    /// 是否处于下钻模式
    var isDrillingDown: Bool {
        selectedTopCategory != nil
    }

    /// 当前显示的分类聚合（根据下钻状态返回一级或二级）
    var currentCategoryAggregations: [CategoryAggregation] {
        if selectedTopCategory != nil {
            // 返回该一级分类下的二级分类聚合
            return drillDownAggregations
        }
        return expenseCategoryAggregations
    }

    // MARK: - 初始化

    init() {
        Task { await loadData() }
    }

    // MARK: - 时间范围操作

    /// 切换时间范围
    func setTimeRange(_ range: TimeRange) {
        guard timeRange != range else { return }
        timeRange = range
        originalTimeRange = range
        if range != .custom {
            customDateRange = nil
        }
        selectedChartDate = nil // 旧范围的选中点在新范围无对应数据点，留着只会高亮丢失
        scheduleLoad()
    }

    /// 切换年档口径：持久化选择；年档在位时回到新口径的「当前年」并重算
    ///（口径变更后「今年」的定义变了，回跳当前年比平移历史年更符合预期）
    func setYearBasis(_ basis: FinanceYearBasis) {
        guard yearBasis != basis else { return }
        yearBasis = basis
        basis.persist()
        guard isYearView else { return }
        customDateRange = nil
        selectedChartDate = nil // 口径变更后「今年」的定义变了，旧选中点失效
        scheduleLoad()
    }

    /// 设置自定义时间范围
    func setCustomDateRange(start: Date, end: Date) {
        timeRange = .custom
        originalTimeRange = .custom
        customDateRange = (start, end)
        selectedChartDate = nil
        scheduleLoad()
    }

    /// 从 Agent 深度分析等外部入口设置时间范围。
    func applyDeepLink(_ link: FinanceAnalysisDeepLink) {
        timeRange = .custom
        originalTimeRange = .custom
        customDateRange = (link.start, link.end)
        selectedChartDate = nil
        selectedDetailCategory = nil
        scheduleLoad()
    }

    /// 导航到指定时间范围（保持原始类型）
    func navigateToRange(start: Date, end: Date) {
        customDateRange = (start, end)
        // 保持原始的 timeRange 类型，不设置为 .custom
        selectedChartDate = nil // 平移后的范围不含旧选中点
        scheduleLoad()
    }

    /// 切换到相邻时间段。日期计算和页面加载统一由状态层处理，避免按钮连续点击时旧请求覆盖新选择。
    func navigate(_ direction: FinanceDateRangeNavigationDirection) {
        let range = currentDateRange
        guard let shifted = FinanceDateRangeNavigator.shiftedRange(
            start: range.start,
            end: range.end,
            timeRange: timeRange,
            direction: direction,
            yearBasis: yearBasis
        ) else { return }

        navigateToRange(start: shifted.start, end: shifted.end)
    }

    // MARK: - 数据加载

    /// 加载所有数据
    func loadData() async {
        let generation = loadGate.begin()
        isLoading = true
        let (start, end) = currentDateRange
        await loadData(generation: generation, start: start, end: end)
    }

    /// 在用户操作发生的当下就让旧请求失效，避免旧请求抢在新 Task 启动前回写页面。
    /// showsLoading=false 用于后台静默刷新：每条数据变更通知都切加载态的话，
    /// 整页会随同步节奏反复「内容→转圈→内容」规律闪烁（2026-09-08 真机实报）。
    private func scheduleLoad(showsLoading: Bool = true) {
        let generation = loadGate.begin()
        if showsLoading {
            isLoading = true
        }
        let (start, end) = currentDateRange
        Task {
            await loadData(generation: generation, start: start, end: end)
        }
    }

    private func loadData(generation: Int, start: Date, end: Date) async {
        do {
            let scope = globalFilter.statisticsScope

            // 加载交易数据（按全局筛选口径；项目/账户页签子视图另走 loadScopeInsight 局部取数）
            let txns = try await repository.getTransactions(from: start, to: end, scope: scope)

            // 年档同比：拉上一个同口径年（同全局筛选口径）
            var previousSummary = PeriodSummary.empty()
            var comparisonPoints: [YearComparisonPoint] = []
            if isYearView {
                let previousRange = BillingCycleCalculator.shiftedYearRange(
                    start: start,
                    end: end,
                    offset: -1,
                    basis: yearBasis,
                    startDay: FinancePeriodSettings.shared.billingCycleStartDay
                )
                if let prevTxns = try? await repository.getTransactions(
                    from: previousRange.start,
                    to: previousRange.end,
                    scope: scope
                ) {
                    previousSummary = computePeriodSummary(from: prevTxns, range: previousRange)
                    comparisonPoints = buildYearComparisonPoints(
                        currentTxns: txns,
                        previousTxns: prevTxns,
                        currentStart: start,
                        previousStart: previousRange.start,
                        end: end
                    )
                }
            }

            // 计算截止到时间范围起点的累计余额
            let balanceAtStart = repository.getCumulativeBalance(before: start)

            // 计算图表数据点（以累计余额为初始值）
            let points = computeChartDataPoints(
                from: txns,
                start: start,
                end: end,
                initialBalance: balanceAtStart
            )

            // 计算分类聚合（同全局筛选口径；一期 M3：支出侧支持按购物小账拆类）
            let hasLineItems = await repository.hasLineItemTransactions(from: start, to: end, scope: scope)
            let expenseAggregations = try await repository.getTopLevelCategoryAggregations(
                from: start, to: end, type: .expense, scope: scope, useLineItems: useLineItemCategorySplit
            )
            let incomeAggregations = try await repository.getTopLevelCategoryAggregations(
                from: start, to: end, type: .income, scope: scope, useLineItems: false
            )

            // 项目/账户页签列表数据（受全局筛选约束）
            let accountRankings = try await repository.getAccountAggregations(
                from: start, to: end, scope: scope
            )
            let projectRankings = try await repository.getFinanceProjectAggregations(
                from: start, to: end, scope: scope
            )
            // 筛选面板始终需要展示本期全部项目及其真实支出（避免排除后看不到原项目金额）
            let unfilteredProjectRankings: [FinanceProjectAggregation]
            if scope.isUnfiltered {
                unfilteredProjectRankings = projectRankings
            } else {
                unfilteredProjectRankings = try await repository.getFinanceProjectAggregations(
                    from: start, to: end, scope: .all
                )
            }

            // 页签列表：账户活在前归档在后；项目按全量本期支出降序在前（保证筛选面板顺序稳定）
            let accounts = repository.getAccounts(includeArchived: true)
            let allProjects = FinanceProjectRepository.shared.allProjects()
            let rankedProjectIds = Set(unfilteredProjectRankings.map { $0.project.id })
            let sortedProjects = unfilteredProjectRankings.map { $0.project }
                + allProjects.filter { !rankedProjectIds.contains($0.id) }

            // 计算周期汇总（年档带已过周期数，供月均口径）
            let summary = computePeriodSummary(from: txns, range: (start, end))

            // 用户可能在等待期间继续切换月份；只允许最后一次选择更新界面。
            guard loadGate.accepts(generation) else { return }
            transactions = txns
            chartDataPoints = points
            previousPeriodSummary = previousSummary
            yearComparisonPoints = comparisonPoints
            expenseCategoryAggregations = expenseAggregations
            incomeCategoryAggregations = incomeAggregations
            hasLineItemTransactionsInPeriod = hasLineItems
            periodSummary = summary
            accountAggregations = accountRankings
            financeProjectAggregations = projectRankings
            allPeriodProjectAggregations = unfilteredProjectRankings
            cashflowItems = FinanceAnalysisState.cashflowItems(
                points: points,
                expenseAggregations: expenseAggregations,
                incomeAggregations: incomeAggregations)
            availableAccounts = accounts
            availableFinanceProjects = sortedProjects

            // 清除下钻状态
            selectedTopCategory = nil
            drillDownAggregations = []

        } catch {
            if loadGate.accepts(generation) {
                logger.error("加载数据失败: \(error)")
            }
        }

        if loadGate.accepts(generation) {
            isLoading = false
        }
    }

    /// 刷新数据（数据变更后调用）：静默重载，只在数据变化时原位换新值，不切加载态
    func refresh() {
        scheduleLoad(showsLoading: false)
    }

    // MARK: - 维度页签子视图取数（项目/账户 Tab 下钻）

    /// 单个维度（某项目/某账户）在当前时间范围内的完整取数包
    struct ScopeInsight {
        var transactions: [Transaction] = []
        var chartPoints: [ChartDataPoint] = []
        var expenseAggregations: [CategoryAggregation] = []
        var summary: PeriodSummary = .empty()
    }

    /// 装载某维度的本期数据（跟随顶部时间档变化；「看项目/账户全程」由子视图
    /// 把自定义时间一键设为对应期间实现，走既有自定义时间机制，不另做口径）
    func loadScopeInsight(scope: StatisticsScope) async -> ScopeInsight {
        let (start, end) = currentDateRange
        let txns = (try? await repository.getTransactions(from: start, to: end, scope: scope)) ?? []
        // 账户维度：余额线起点 = 该账户累计余额；项目维度无余额语义（子视图隐藏余额线，起点 0）
        let balanceAtStart: Decimal = scope.accountId.map {
            repository.getAccountCumulativeBalance(accountId: $0, before: start)
        } ?? 0
        let points = computeChartDataPoints(from: txns, start: start, end: end, initialBalance: balanceAtStart)
        let aggs = (try? await repository.getTopLevelCategoryAggregations(
            from: start, to: end, type: .expense, scope: scope
        )) ?? []
        let summary = computePeriodSummary(from: txns, range: (start, end))
        return ScopeInsight(
            transactions: txns,
            chartPoints: points,
            expenseAggregations: aggs,
            summary: summary
        )
    }

    /// 「看项目全程」：把自定义时间一键设为项目全程区间（startDate/endDate 缺失时
    /// 由仓储按首末笔支出日期补齐）；无任何交易且无期间信息的项目无全程可言，不动作
    func applyProjectSpan(_ project: FinanceProject) {
        guard let span = FinanceProjectRepository.shared.projectSpan(of: project) else { return }
        setCustomDateRange(start: span.start, end: span.end)
    }

    // MARK: - 全局筛选操作

    /// 应用新的全局筛选条件，清除下钻与图表选中点并重新加载全页数据
    func applyGlobalFilter(_ filter: FinanceAnalysisFilter) {
        guard globalFilter != filter else { return }
        globalFilter = filter
        selectedTopCategory = nil
        drillDownAggregations = []
        selectedChartDate = nil
        scheduleLoad()
    }

    /// 清除项目维度筛选
    func clearProjectFilter() {
        var next = globalFilter
        next.projectFilter.projectIds = []
        applyGlobalFilter(next)
    }

    /// 清除对象维度筛选
    func clearObjectFilter() {
        var next = globalFilter
        next.objectFilter.names = []
        applyGlobalFilter(next)
    }

    /// 清除标签维度筛选
    func clearTagFilter() {
        var next = globalFilter
        next.tagFilter.names = []
        applyGlobalFilter(next)
    }

    /// 把全局对象 / 标签条件并入任意维度 scope（项目、账户页签子视图用：
    /// 保留调用方自己的账户 / 项目限定，只叠加对象 / 标签条件）
    func applyingGlobalTagFilters(to scope: StatisticsScope) -> StatisticsScope {
        StatisticsScope(
            accountId: scope.accountId,
            projectFilter: scope.projectFilter,
            objectFilter: globalFilter.objectFilter,
            tagFilter: globalFilter.tagFilter
        )
    }

    /// 清空全部全局筛选条件
    func clearGlobalFilter() {
        applyGlobalFilter(.empty)
    }

    /// 类别页签下钻/弹窗取数应带的筛选范围（跟随全局筛选）
    var categoryScope: StatisticsScope {
        globalFilter.statisticsScope
    }

    // MARK: - 现金流瀑布（收支卡「现金流」档）

    /// 现金流瀑布推导（纯函数，单测锁定）：
    /// 期初 = 首桶余额回推（balance − income + expense，统计口径；首桶含对账调整时有微小偏差）；
    /// 收入取最大一类命名，其余并入「其他收入」；支出取前三大类，其余并入「其余 N 类」；
    /// 期末 = 末桶余额（含对账调整，与余额线同口径）。
    nonisolated static func cashflowItems(opening: Decimal, closing: Decimal,
                                          income: [(name: String, amount: Decimal)],
                                          expense: [(name: String, amount: Decimal)]) -> [HoloWaterfallItem] {
        var items: [HoloWaterfallItem] = [.init(id: "open", label: "期初", total: Double(truncating: opening as NSDecimalNumber))]
        let sortedIncome = income.filter { $0.amount > 0 }.sorted { $0.amount > $1.amount }
        if let top = sortedIncome.first {
            items.append(.init(id: "income-top", label: top.name,
                               delta: Double(truncating: top.amount as NSDecimalNumber)))
            let rest = sortedIncome.dropFirst().reduce(Decimal(0)) { $0 + $1.amount }
            if rest > 0 {
                items.append(.init(id: "income-rest", label: "其他收入",
                                   delta: Double(truncating: rest as NSDecimalNumber)))
            }
        }
        let sortedExpense = expense.filter { $0.amount > 0 }.sorted { $0.amount > $1.amount }
        for agg in sortedExpense.prefix(3) {
            items.append(.init(id: "exp-\(agg.name)", label: agg.name,
                               delta: -Double(truncating: agg.amount as NSDecimalNumber)))
        }
        let restExpense = sortedExpense.dropFirst(3)
        let expenseRest = restExpense.reduce(Decimal(0)) { $0 + $1.amount }
        if expenseRest > 0 {
            // 合并项叫「其余 N 类」：旧名「支出·其他」与真实分类「其他」并排撞名（11-15 东林真机截图）
            items.append(.init(id: "exp-rest", label: "其余 \(restExpense.count) 类",
                               delta: -Double(truncating: expenseRest as NSDecimalNumber)))
        }
        items.append(.init(id: "close", label: "期末", total: Double(truncating: closing as NSDecimalNumber)))
        return items
    }

    /// 从周期桶与分类聚合映射成瀑布项（薄封装：字段搬运 + 期初回推）
    static func cashflowItems(points: [ChartDataPoint],
                              expenseAggregations: [CategoryAggregation],
                              incomeAggregations: [CategoryAggregation]) -> [HoloWaterfallItem] {
        guard let first = points.first, let last = points.last else { return [] }
        let opening = first.balance - first.income + first.expense
        return cashflowItems(
            opening: opening,
            closing: last.balance,
            income: incomeAggregations.map { ($0.category.name, $0.amount) },
            expense: expenseAggregations.map { ($0.category.name, $0.amount) })
    }

    // MARK: - 构成趋势（类别页「趋势」档）

    /// 近 6 个整月的一级分类构成（顶层 4 类按全期总量排序 + 其他）；类型与项目范围随类别页口径
    func loadCategoryTrend(type: TransactionType) async {
        let calendar = Calendar.current
        let now = Date()
        let thisMonthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        guard let firstMonth = calendar.date(byAdding: .month, value: -5, to: thisMonthStart) else { return }
        let scope = categoryScope
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("y年M月")

        var byMonth: [[(name: String, amount: Decimal)]] = []
        var buckets: [HoloStackedAreaBucket] = []
        for offset in 0..<6 {
            guard let start = calendar.date(byAdding: .month, value: offset, to: firstMonth),
                  let end = calendar.date(byAdding: .month, value: offset + 1, to: firstMonth) else { continue }
            let aggregations = (try? await repository.getTopLevelCategoryAggregations(
                from: start, to: end, type: type, scope: scope)) ?? []
            byMonth.append(aggregations.map { ($0.category.name, $0.amount) })
            buckets.append(HoloStackedAreaBucket(id: "m\(offset)",
                                                 label: HoloChartFormat.date(start, template: "M月"),
                                                 detail: formatter.string(from: start)))
        }
        guard categoryScope == scope else { return }   // 筛选中途变了，丢弃旧口径
        guard buckets.count == byMonth.count, !byMonth.isEmpty else { return }

        // 顶层 4 类按全期总量排序；其余并入「其他」
        var totals: [String: Decimal] = [:]
        for month in byMonth {
            for item in month where item.amount > 0 {
                totals[item.name, default: 0] += item.amount
            }
        }
        let topNames = totals.sorted { $0.value > $1.value }.prefix(4).map(\.key)
        let palette = Color.holoChartCategoryPalette   // 视觉 V4 分类色板；「其他」恒用石灰
        var series: [HoloStackedAreaSeries] = topNames.enumerated().map { index, name in
            HoloStackedAreaSeries(id: name, title: name, color: palette.indices.contains(index) ? palette[index] : .holoChartStone,
                                  values: byMonth.map { month in
                                      Double(truncating: (month.first { $0.name == name }?.amount ?? 0) as NSDecimalNumber)
                                  })
        }
        let topSet = Set(topNames)
        let other = byMonth.map { month in
            month.filter { !topSet.contains($0.name) && $0.amount > 0 }.reduce(Decimal(0)) { $0 + $1.amount }
        }
        if other.contains(where: { $0 > 0 }) {
            series.append(HoloStackedAreaSeries(id: "other", title: "其他", color: .holoChartStone,
                                                values: other.map { Double(truncating: $0 as NSDecimalNumber) }))
        }
        categoryTrend = HoloCategoryTrendData(buckets: buckets, series: series)
    }

    // MARK: - 下钻操作

    /// 进入下钻模式（查看一级分类下的二级分类；选了项目时下钻数据同范围）
    func drillDown(category: Category) {
        guard category.isTopLevel else { return }
        selectedTopCategory = category

        let (start, end) = currentDateRange
        let scope = categoryScope
        Task {
            do {
                drillDownAggregations = try await repository.getSubCategoryAggregations(
                    parentId: category.id,
                    from: start,
                    to: end,
                    scope: scope,
                    useLineItems: useLineItemCategorySplit
                )
            } catch {
                    logger.error("下钻加载失败: \(error)")
                drillDownAggregations = []
            }
        }
    }

    /// 退出下钻模式
    func exitDrillDown() {
        selectedTopCategory = nil
        drillDownAggregations = []
    }

    /// 加载子科目聚合数据（不修改下钻状态，用于弹窗展示；选了项目时同范围）
    func loadSubCategoryAggregations(for category: Category) async -> [CategoryAggregation] {
        let (start, end) = currentDateRange
        return (try? await repository.getSubCategoryAggregations(
            parentId: category.id,
            from: start,
            to: end,
            scope: categoryScope,
            useLineItems: useLineItemCategorySplit
        )) ?? []
    }

    // MARK: - 图表交互

    /// 选中图表数据点
    func selectChartDate(_ date: Date?) {
        selectedChartDate = date
    }

    /// 选中明细分类筛选
    func selectDetailCategory(_ category: Category?) {
        selectedDetailCategory = category
        selectedChartDate = nil
    }

    /// 判断交易是否命中当前分类筛选（退款笔按负支出归入原消费分类，排除对账调整）
    func transaction(_ transaction: Transaction, matchesDetailCategory category: Category) -> Bool {
        transaction.matchesStatisticsCategory(category)
    }

    // MARK: - 私有方法

    /// 趋势图截止上界（排他）：进行中的周期截断到「明天零点」（只画到今天，不再右侧留未来空槽）；
    /// 若用户提前记了未来日期的账，则延至最后一笔账的次日零点；历史/未来完整周期保持原 end。
    static func effectiveChartEnd(
        start: Date,
        end: Date,
        transactions: [Transaction],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        let startDay = calendar.startOfDay(for: start)
        let todayStart = calendar.startOfDay(for: now)
        guard startDay <= todayStart, end > todayStart else { return end }
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? end
        let latestTxNextDay = transactions
            .map { calendar.startOfDay(for: $0.date) }
            .max()
            .flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
        let cap = max(tomorrowStart, latestTxNextDay ?? tomorrowStart)
        return min(end, cap)
    }

    /// 周期内已过天数（用于进行中周期的真实日均口径；历史完整周期等于总天数）。
    static func elapsedDayCount(
        start: Date,
        end: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (elapsed: Int, total: Int) {
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        let total = max(calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 1, 1)
        let todayStart = calendar.startOfDay(for: now)
        guard startDay <= todayStart, endDay > todayStart else {
            return (total, total)
        }
        let elapsed = max((calendar.dateComponents([.day], from: startDay, to: todayStart).day ?? 0) + 1, 1)
        return (min(elapsed, total), total)
    }

    /// 计算图表数据点（含累计余额，以 initialBalance 为起始值）
    private func computeChartDataPoints(
        from transactions: [Transaction],
        start: Date,
        end: Date,
        initialBalance: Decimal = 0
    ) -> [ChartDataPoint] {
        let calendar = Calendar.current
        let effectiveEnd = Self.effectiveChartEnd(start: start, end: end, transactions: transactions, calendar: calendar)
        let rangeDayCount = max(calendar.dateComponents([.day], from: start, to: end).day ?? 1, 1)
        let granularity = ChartGranularity.from(dayCount: rangeDayCount)

        var points: [ChartDataPoint] = []
        var current = start
        var runningBalance: Decimal = initialBalance

        while current < effectiveEnd {
            let next: Date?
            let label: String
            let df = DateFormatter()
            df.locale = Locale(identifier: "zh_CN")

            switch granularity {
            case .hour:
                next = calendar.date(byAdding: .hour, value: 1, to: current)
                df.dateFormat = "HH"
                label = df.string(from: current)

            case .day:
                next = calendar.date(byAdding: .day, value: 1, to: current)
                df.dateFormat = "M/d"
                label = df.string(from: current)

            case .week:
                next = calendar.date(byAdding: .weekOfYear, value: 1, to: current)
                df.dateFormat = "M/d"
                label = df.string(from: current)

            case .month:
                next = calendar.date(byAdding: .month, value: 1, to: current)
                df.dateFormat = "M月"
                label = df.string(from: current)
            }

            guard let nextDate = next else { break }

            let periodTxns = transactions.filter { tx in
                tx.date >= current && tx.date < nextDate
            }

            // 收支轴：统计口径，排除对账调整流水（它不是真实消费）
            // 退款笔按负支出并入支出侧：余额轴 net 同步少减，等价于钱退回来了，口径自洽
            let statisticsTxns = periodTxns.filter { !$0.isReconciliationAdjustment }
            let expense = statisticsTxns
                .filter { $0.statisticsType == .expense }
                .reduce(Decimal(0)) { $0 + $1.statisticsAmount }

            let income = statisticsTxns
                .filter { $0.statisticsType == .income }
                .reduce(Decimal(0)) { $0 + $1.statisticsAmount }

            // 余额轴：含对账调整流水（补差是真实余额变化，漏掉会导致余额曲线与真实余额断裂）
            var net = income - expense
            for tx in periodTxns where tx.isReconciliationAdjustment {
                net += tx.transactionType == .income
                    ? tx.amount.decimalValue
                    : -tx.amount.decimalValue
            }
            runningBalance += net

            points.append(ChartDataPoint(
                date: current,
                label: label,
                expense: expense,
                income: income,
                transactionCount: statisticsTxns.count,
                balance: runningBalance
            ))

            current = nextDate
        }

        return points
    }

    /// 计算周期汇总（收支统计口径，排除对账调整流水；退款笔按负支出冲减）。
    /// range 非空时附带已过周期数（年视图月均口径；非年档传 nil 走日均）。
    private func computePeriodSummary(
        from transactions: [Transaction],
        range: (start: Date, end: Date)? = nil
    ) -> PeriodSummary {
        let statisticsTxns = transactions.filter { !$0.isReconciliationAdjustment }
        let totalExpense = statisticsTxns
            .filter { $0.statisticsType == .expense }
            .reduce(Decimal(0)) { $0 + $1.statisticsAmount }

        let totalIncome = statisticsTxns
            .filter { $0.statisticsType == .income }
            .reduce(Decimal(0)) { $0 + $1.statisticsAmount }

        let days: Int
        if let range {
            days = Self.elapsedDayCount(start: range.start, end: range.end).elapsed
        } else {
            days = max(dayCount, 1)
        }
        let elapsedPeriods = range.map {
            BillingCycleCalculator.elapsedPeriodCount(from: $0.start, to: $0.end)
        } ?? 0

        return PeriodSummary(
            totalExpense: totalExpense,
            totalIncome: totalIncome,
            transactionCount: statisticsTxns.count,
            averageDailyExpense: totalExpense / Decimal(days),
            averageDailyIncome: totalIncome / Decimal(days),
            dayCount: days,
            elapsedPeriodCount: elapsedPeriods
        )
    }

    /// 年档同比双柱数据：今年与上一个同口径年逐桶（月/账期）配对，支出侧口径
    ///（排除对账调整；退款按负支出冲减，与汇总卡同口径）。
    private func buildYearComparisonPoints(
        currentTxns: [Transaction],
        previousTxns: [Transaction],
        currentStart: Date,
        previousStart: Date,
        end: Date
    ) -> [YearComparisonPoint] {
        let calendar = Calendar.current
        let now = Date()
        let startDay = FinancePeriodSettings.shared.billingCycleStartDay
        let isBilling = yearBasis == .billing

        let labelFormatter = DateFormatter()
        labelFormatter.dateFormat = "M月"

        let rangeFormatter = DateFormatter()
        rangeFormatter.dateFormat = "M/d"

        func bucketExpense(_ txns: [Transaction], from: Date, to: Date) -> Decimal {
            txns.filter {
                !$0.isReconciliationAdjustment && $0.date >= from && $0.date < to
                    && $0.statisticsType == .expense
            }
            .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
        }

        var points: [YearComparisonPoint] = []
        var cCursor = currentStart
        var pCursor = previousStart

        while cCursor < end, points.count < 12 {
            let cNext = BillingCycleCalculator.shiftedCycleStart(cCursor, startDay: startDay, offset: 1, calendar: calendar)
            let pNext = BillingCycleCalculator.shiftedCycleStart(pCursor, startDay: startDay, offset: 1, calendar: calendar)

            let rangeText: String? = isBilling
                ? "\(rangeFormatter.string(from: cCursor))–\(rangeFormatter.string(from: cNext.addingTimeInterval(-1)))"
                : nil

            points.append(YearComparisonPoint(
                label: labelFormatter.string(from: cCursor),
                rangeText: rangeText,
                current: bucketExpense(currentTxns, from: cCursor, to: cNext),
                previous: bucketExpense(previousTxns, from: pCursor, to: pNext),
                isFuture: calendar.startOfDay(for: cCursor) > now,
                isOngoing: now >= cCursor && now < cNext
            ))

            cCursor = cNext
            pCursor = pNext
        }
        return points
    }
}
