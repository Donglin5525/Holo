//
//  HoloWidgetSnapshotService.swift
//  Holo
//
//  生成桌面小组件使用的轻量数据快照。
//

import CoreData
import Foundation
import WidgetKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

@MainActor
final class HoloWidgetSnapshotService {
    static let shared = HoloWidgetSnapshotService()

    private let store: HoloWidgetSnapshotStore
    private var observers: [NSObjectProtocol] = []

    private init(store: HoloWidgetSnapshotStore = HoloWidgetSnapshotStore()) {
        self.store = store
    }

    func startObserving() {
        guard observers.isEmpty else { return }

        observers.append(
            NotificationCenter.default.addObserver(
                forName: .financeDataDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let owner = self
                Task { @MainActor in
                    owner?.scheduleRefresh(.finance)
                }
            }
        )

        observers.append(
            NotificationCenter.default.addObserver(
                forName: .thoughtDataDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let owner = self
                Task { @MainActor in
                    owner?.scheduleRefresh(.thought)
                }
            }
        )

        for name in [Notification.Name.habitDataDidChange, .habitWeekStartDidChange] {
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    let owner = self
                    Task { @MainActor in
                        owner?.scheduleRefresh(.habit)
                    }
                }
            )
        }

        observers.append(
            NotificationCenter.default.addObserver(
                forName: .todoDataDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let owner = self
                Task { @MainActor in
                    owner?.scheduleRefresh(.todo)
                }
            }
        )

        observers.append(
            NotificationCenter.default.addObserver(
                forName: .goalDataDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let owner = self
                Task { @MainActor in
                    owner?.scheduleRefresh(.goal)
                }
            }
        )

        observers.append(
            NotificationCenter.default.addObserver(
                forName: .anniversaryDataDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let owner = self
                Task { @MainActor in
                    owner?.scheduleRefresh(.anniversary)
                }
            }
        )

        observers.append(
            NotificationCenter.default.addObserver(
                forName: .focusDataDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let owner = self
                Task { @MainActor in
                    owner?.scheduleRefresh(.focus)
                }
            }
        )

        observers.append(
            NotificationCenter.default.addObserver(
                forName: .healthDataDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let owner = self
                Task { @MainActor in
                    owner?.scheduleRefresh(.health)
                }
            }
        )

        // App 退后台前立即落盘待刷新的小组件快照，避免避让动画窗口期间切回桌面看到旧状态
        #if canImport(UIKit)
        let willResignActive = UIApplication.willResignActiveNotification
        #else
        let willResignActive = NSApplication.willResignActiveNotification
        #endif
        observers.append(
            NotificationCenter.default.addObserver(
                forName: willResignActive,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let owner = self
                Task { @MainActor in
                    owner?.flushImmediatelyIfPending()
                }
            }
        )
    }

    // MARK: - 密集刷新合并（R12，2026-10-04 体检）
    //
    // 单一监听下短时间多条记录/一批同步会逐次重做全部快照查询与 reload。这里把同 kind
    // 的密集请求合并进一个短窗任务：窗口内新到的变更并入下一轮；正在跑的轮次结束后
    // 若又有脏标记则再跑一轮——最后一次变更永远会被执行，不丢更新。
    // refreshAllSnapshots（启动/手动全量刷新）不走合并，保持即时。

    private enum RefreshKind {
        case finance, thought, habit, todo, goal, anniversary, focus, health
    }

    private var pendingKinds: Set<RefreshKind> = []
    private var flushTask: Task<Void, Never>?
    private var memoryRefreshTask: Task<Void, Never>?
    /// 财务刷新代数：异步轮次结束时若已有更新的请求，过期轮次不得覆盖新结果
    private var financeGeneration = 0
    /// 健康/睡眠刷新代数：异步轮次结束时若已有更新的请求，过期轮次不得覆盖新结果
    private var healthGeneration = 0
    /// 记忆长廊热力图增量刷新节流（避免高频记账/打卡反复全扫 80 天表）
    private var lastMemoryRefreshAt: Date?
    private static let memoryThrottleInterval: TimeInterval = 10

    /// 合并窗口：避让前台 1.6s 动效窗，密集变更在此时间内折叠为一轮刷新
    private static let coalesceWindow: TimeInterval = 2.0

    private func scheduleRefresh(_ kind: RefreshKind) {
        pendingKinds.insert(kind)
        guard flushTask == nil else { return }
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.coalesceWindow))
            // 主线程治理（2026-12-06）：固定延时之后还要等用户手停下来，且各刷新步骤之间让出主线程，
            // 避免小组件快照（含想法正文解析、热力图重算）撞进动画/滑动里造成 60~250ms 连续占用
            await HoloInteractionGate.shared.waitUntilIdle()
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            await self.flushPendingRefreshesStaged()
        }
    }

    private func flushImmediatelyIfPending() {
        guard !pendingKinds.isEmpty else { return }
        flushTask?.cancel()
        flushTask = nil
        flushPendingRefreshes()
    }

    /// 分步版：每个刷新步骤之间让出主线程并重新确认用户仍然安静（退后台走下面的同步版立即落盘）
    private func flushPendingRefreshesStaged() async {
        let kinds = pendingKinds
        pendingKinds.removeAll()
        var steps: [() -> Void] = []
        if kinds.contains(.thought) {
            steps.append { self.refreshThoughtMemorySnapshot() }
            steps.append { self.refreshMemorySnapshot() }
        }
        if kinds.contains(.habit) {
            steps.append { self.refreshHabitSnapshot() }
            steps.append { self.refreshMemorySnapshot() }
        }
        if kinds.contains(.todo) {
            steps.append { self.refreshTodoSnapshot() }
            steps.append { self.refreshMemorySnapshot() }
        }
        if kinds.contains(.goal) { steps.append { self.refreshGoalSnapshot() } }
        if kinds.contains(.anniversary) { steps.append { self.refreshAnniversarySnapshot() } }
        if kinds.contains(.focus) { steps.append { self.refreshFocusSnapshot() } }
        for step in steps {
            guard !Task.isCancelled else { return }
            await HoloInteractionGate.shared.waitUntilIdle()
            step()
            await Task.yield()
        }
        if kinds.contains(.finance) {
            await HoloInteractionGate.shared.waitUntilIdle()
            await refreshFinanceSnapshot()
            await Task.yield()
            refreshMemorySnapshot()
        }
        if kinds.contains(.health) {
            await HoloInteractionGate.shared.waitUntilIdle()
            await refreshHealthSnapshot(fetchTodayIfNeeded: false)
        }
    }

    private func flushPendingRefreshes() {
        let kinds = pendingKinds
        pendingKinds.removeAll()
        if kinds.contains(.thought) {
            refreshThoughtMemorySnapshot()
            refreshMemorySnapshot()
        }
        if kinds.contains(.habit) {
            refreshHabitSnapshot()
            refreshMemorySnapshot()
        }
        if kinds.contains(.todo) {
            refreshTodoSnapshot()
            refreshMemorySnapshot()
        }
        if kinds.contains(.goal) { refreshGoalSnapshot() }
        if kinds.contains(.anniversary) { refreshAnniversarySnapshot() }
        if kinds.contains(.focus) { refreshFocusSnapshot() }
        if kinds.contains(.finance) {
            Task { @MainActor in
                await self.refreshFinanceSnapshot()
                self.refreshMemorySnapshot()
            }
        }
        if kinds.contains(.health) {
            Task { @MainActor in
                await self.refreshHealthSnapshot(fetchTodayIfNeeded: false)
            }
        }
    }

    func refreshAllSnapshots() async {
        // 主线程治理（2026-12-06）：全量刷新由一整段同步计算组成（冷启动实测连续占用主线程 400ms），
        // 拆成一步一让：步间等用户安静并让出主线程，任何一步都不会连着下一步堵住触摸
        let gate = HoloInteractionGate.shared
        refreshEntitlementSnapshot(
            isPlusActive: HoloEntitlementState.shared.isPlusActive,
            source: HoloEntitlementState.shared.source == .acceptance ? "acceptance" : "backend"
        )
        writeQuickActionsSnapshot()
        await gate.waitUntilIdle()
        await refreshFinanceSnapshot()
        await gate.waitUntilIdle()
        refreshThoughtMemorySnapshot()
        await Task.yield()
        await gate.waitUntilIdle()
        refreshHabitSnapshot()
        await Task.yield()
        refreshTodoSnapshot()
        await Task.yield()
        refreshGoalSnapshot()
        refreshAnniversarySnapshot()
        await gate.waitUntilIdle()
        await refreshHealthSnapshot()
        refreshFocusSnapshot()
        refreshInsightSnapshot()
        await gate.waitUntilIdle()
        await refreshMemorySnapshotAsync(force: true)
        WidgetCenter.shared.reloadAllTimelines()
    }

    func refreshEntitlementSnapshot(
        isPlusActive: Bool,
        source: String,
        date: Date = Date()
    ) {
        try? store.writeEntitlement(HoloWidgetEntitlementSnapshot(
            isPlusActive: isPlusActive,
            source: source,
            updatedAt: date
        ))
        WidgetCenter.shared.reloadAllTimelines()
    }

    func writeQuickActionsSnapshot(date: Date = Date()) {
        try? store.writeQuickActions(.defaultSnapshot(date: date))
    }

    func refreshFinanceSnapshot(date: Date = Date()) async {
        // R12：代数守卫——期间来了新请求时，过期轮次直接作废，由新一轮负责写入
        financeGeneration += 1
        let myGeneration = financeGeneration

        FinanceRepository.shared.setup()

        let calendar = Calendar.current
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
        let monthTransactions = (try? await FinanceRepository.shared.getStatisticsTransactions(for: monthStart)) ?? []
        let budgetSummary = BudgetRepository.shared.computeGlobalTotalBudgetStatus(period: .month)
        let dayRange = calendar.range(of: .day, in: .month, for: date)

        let monthExpense = budgetSummary?.totalSpentAmount.doubleValue
            ?? monthTransactions.amountSum(for: .expense)
        let monthIncome = monthTransactions.amountSum(for: .income)
        let monthBudget = budgetSummary?.totalBudgetAmount.doubleValue

        let weekExpense = await buildWeekExpense(calendar: calendar, date: date, monthStart: monthStart, monthTransactions: monthTransactions)
        let topCategories = buildTopCategories(monthTransactions: monthTransactions)

        let snapshot = HoloWidgetFinanceSnapshot(
            monthExpense: monthExpense,
            monthIncome: monthIncome,
            monthBudget: monthBudget,
            dayOfMonth: calendar.component(.day, from: date),
            daysInMonth: dayRange?.count ?? 30,
            weekExpense: weekExpense,
            topCategories: topCategories,
            updatedAt: date
        )

        guard myGeneration == financeGeneration else { return }
        try? store.writeFinance(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.finance.rawValue)
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
    }

    /// 大号收支组件：最近 7 天（含今天）逐日支出；跨月时补拉上一个月账目
    private func buildWeekExpense(
        calendar: Calendar,
        date: Date,
        monthStart: Date,
        monthTransactions: [Transaction]
    ) async -> [HoloWidgetDailyExpense] {
        let today = calendar.startOfDay(for: date)
        guard let weekStart = calendar.date(byAdding: .day, value: -6, to: today),
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return [] }

        var transactions = monthTransactions
        let weekStartMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: weekStart)) ?? weekStart
        if weekStartMonth < monthStart {
            let previousMonthTransactions = (try? await FinanceRepository.shared.getStatisticsTransactions(for: weekStartMonth)) ?? []
            transactions += previousMonthTransactions
        }

        let expenses = transactions.filter {
            $0.statisticsType == .expense && $0.date >= weekStart && $0.date < tomorrow
        }

        return (0..<7).map { offset -> HoloWidgetDailyExpense in
            guard let day = calendar.date(byAdding: .day, value: offset, to: weekStart),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) else {
                return HoloWidgetDailyExpense(weekdayText: "", amount: 0, isToday: false)
            }
            let sum = expenses
                .filter { $0.date >= day && $0.date < dayEnd }
                .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
            let isToday = offset == 6
            let weekdayName = isToday ? "今" : Self.weekdayShortNames[calendar.component(.weekday, from: day) - 1]
            return HoloWidgetDailyExpense(weekdayText: weekdayName, amount: sum.doubleValue, isToday: isToday)
        }
    }

    /// 大号收支组件：本月支出前三分类
    private func buildTopCategories(monthTransactions: [Transaction]) -> [HoloWidgetCategorySpend] {
        struct Bucket {
            var name: String
            var colorHex: String
            var sum: Decimal
        }

        var buckets: [String: Bucket] = [:]
        for transaction in monthTransactions where transaction.statisticsType == .expense {
            let name = transaction.category?.name ?? "未分类"
            let colorHex = transaction.category?.resolvedColorHex ?? HoloEntityPalette.terracotta.lightHex
            buckets[name, default: Bucket(name: name, colorHex: colorHex, sum: 0)]
                .sum += transaction.statisticsAmount
        }

        return buckets.values
            .sorted { $0.sum > $1.sum }
            .prefix(3)
            .map { HoloWidgetCategorySpend(name: $0.name, amount: $0.sum.doubleValue, colorHex: $0.colorHex) }
    }

    func refreshThoughtMemorySnapshot(date: Date = Date()) {
        let pool = buildThoughtWalkPool(date: date) ?? HoloWidgetThoughtWalkSnapshot(
            items: [],
            featuredIndex: 0,
            updatedAt: date
        )
        try? store.writeThoughtWalkPool(pool)
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.thoughtMemory.rawValue)
    }

    /// 候选池：合格想法全部入池（摘要/标签/来源逐条解析好），小组件「换一条」只在此池内轮换；
    /// featuredIndex 延续旧版按日期轮换口径，未手选时桌面显示与旧版完全一致。
    private func buildThoughtWalkPool(date: Date) -> HoloWidgetThoughtWalkSnapshot? {
        let repository = ThoughtRepository()
        let thoughts = (try? repository.fetchAll(limit: 120, sortBy: .createdAtDescending)) ?? []
        let candidates = thoughts
            .filter { $0.deletedAt == nil && !$0.isArchived }
            .filter { $0.plainContent.count >= 8 }

        guard !candidates.isEmpty else { return nil }

        let sorted = candidates.sorted { lhs, rhs in
            let lhsScore = thoughtWalkScore(lhs)
            let rhsScore = thoughtWalkScore(rhs)
            if lhsScore == rhsScore {
                return lhs.createdAt > rhs.createdAt
            }
            return lhsScore > rhsScore
        }

        let dayOfYear = Calendar.current.ordinality(of: .day, in: .year, for: date) ?? 1
        let items = sorted.map { makeThoughtWalkItem(for: $0) }
        return HoloWidgetThoughtWalkSnapshot(
            items: items,
            featuredIndex: (dayOfYear - 1) % items.count,
            updatedAt: date
        )
    }

    private func makeThoughtWalkItem(for selected: Thought) -> HoloWidgetThoughtMemorySnapshot {
        let tags = Array(selected.tagArray.map(\.name).prefix(2))
        // 摘要剥掉内联标签：纯文本正文剥 # 后只剩裸标签词，与底部标签行重复；
        // 标签一律由快照 tags 字段（标签行胶囊）统一展示
        let excerpt = InlineTagDetector.removingInlineTags(from: selected.plainContent)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            // 上限需覆盖 iOS 26 拉大后的大尺寸卡片：正文区可容纳 100+ 字
            .truncatedForWidget(maxLength: 220)

        return HoloWidgetThoughtMemorySnapshot(
            thoughtId: selected.id,
            createdAt: selected.createdAt,
            tags: tags,
            excerpt: excerpt,
            sourceHint: sourceHint(for: selected),
            showsOriginalExcerpt: HoloWidgetPrivacySettings.showsThoughtExcerpt
        )
    }

    private func thoughtWalkScore(_ thought: Thought) -> Int {
        let tagScore = min(thought.tagArray.count, 3) * 3
        let referencesScore = min(((thought.references?.count ?? 0) + (thought.referencedBy?.count ?? 0)), 3) * 4
        let lengthScore = thought.plainContent.count <= 180 ? 2 : 0
        return tagScore + referencesScore + lengthScore
    }

    private func sourceHint(for thought: Thought) -> String {
        let hour = Calendar.current.component(.hour, from: thought.createdAt)
        switch hour {
        case 0..<6: return "来自一次深夜记录"
        case 18..<24: return "来自一次夜间记录"
        default: return "来自一条过往想法"
        }
    }

    // MARK: - 今日习惯

    func refreshHabitSnapshot(date: Date = Date()) {
        let repository = HabitRepository.shared
        repository.setup()
        HoloWidgetHabitTodoSnapshotWriter.refreshHabitSnapshot(repository: repository, store: store, date: date)
    }

    // MARK: - 今日待办

    func refreshTodoSnapshot(date: Date = Date()) {
        HoloWidgetHabitTodoSnapshotWriter.refreshTodoSnapshot(context: CoreDataStack.shared.viewContext, store: store, date: date)
    }

    // MARK: - 目标进度

    func refreshGoalSnapshot(date: Date = Date()) {
        let activeGoals = Array(GoalRepository.shared.activeGoals().prefix(4))
        guard !activeGoals.isEmpty else {
            try? store.writeGoal(.empty(date: date))
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.goal.rawValue)
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
            return
        }

        let items: [HoloWidgetGoalItem] = activeGoals.map { goal in
            if
                let metric = GoalMetricEvaluator.evaluate(goal: goal),
                let target = goal.metricTargetValueDouble
            {
                let unitSuffix = goal.metricUnitText.isEmpty ? "" : " \(goal.metricUnitText)"
                let remaining = goal.goalKindEnum == .target
                    ? abs(target - metric.currentValue)
                    : max(0, target - metric.currentValue)
                return HoloWidgetGoalItem(
                    goalId: goal.id,
                    title: goal.title,
                    icon: goal.displayIcon,
                    progress: metric.progress,
                    percentText: "\(Int((metric.progress * 100).rounded()))%",
                    currentText: GoalMetricEvaluator.formatValue(metric.currentValue) + unitSuffix,
                    targetText: GoalMetricEvaluator.formatValue(target) + unitSuffix,
                    remainingText: remaining > 0 ? GoalMetricEvaluator.formatValue(remaining) + unitSuffix : nil,
                    forecastText: goalForecastText(metric),
                    kindText: nil
                )
            } else {
                return HoloWidgetGoalItem(
                    goalId: goal.id,
                    title: goal.title,
                    icon: goal.displayIcon,
                    progress: nil,
                    percentText: nil,
                    currentText: nil,
                    targetText: nil,
                    remainingText: nil,
                    forecastText: nil,
                    kindText: "过程型目标 · 拆成任务与习惯推进"
                )
            }
        }

        try? store.writeGoal(HoloWidgetGoalSnapshot(goal: items.first, updatedAt: date, goals: items))
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.goal.rawValue)
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
    }

    private func goalForecastText(_ metric: GoalMetricProgress) -> String? {
        if metric.isAchieved { return "已达成" }
        guard let forecast = metric.forecast else { return nil }
        var text = "按当前节奏 · 预计 \(Self.monthDayText(forecast.predictedDate)) 达成"
        if forecast.meetsDeadline == false {
            text += " · 晚于截止日"
        }
        return text
    }

    // MARK: - 纪念日倒数

    func refreshAnniversarySnapshot(date: Date = Date()) {
        let repository = AnniversaryRepository.shared
        repository.setup()

        let items = repository.sortedForDisplay.prefix(3).map { anniversary -> HoloWidgetAnniversaryItem in
            let occurrence = anniversary.repeatYearly ? anniversary.nextOccurrenceDate() : anniversary.date
            let month = Calendar.current.component(.month, from: occurrence)
            let day = Calendar.current.component(.day, from: occurrence)
            var subtitle: String? = nil
            if anniversary.repeatYearly {
                let n = anniversary.anniversaryNumber + 1
                subtitle = String(localized: "第 \(n) 个周年")
            }
            return HoloWidgetAnniversaryItem(
                id: anniversary.id,
                title: anniversary.title,
                icon: anniversary.icon,
                monthText: "\(month)月",
                dayText: String(format: "%02d", day),
                dateText: Self.anniversaryDateText(occurrence),
                days: anniversary.daysFromToday(),
                themeColorHex: anniversary.color,
                subtitleText: subtitle,
                cycleProgress: anniversary.yearlyCycleProgress,
                lunarDateText: anniversary.lunarPrimaryText,
                shortDateText: Self.monthDayText(occurrence)
            )
        }

        try? store.writeAnniversary(HoloWidgetAnniversarySnapshot(items: Array(items), updatedAt: date))
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.anniversary.rawValue)
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
    }

    // MARK: - 今日健康快照

    func refreshHealthSnapshot(
        date: Date = Date(),
        forceFetch: Bool = false,
        fetchTodayIfNeeded: Bool = true
    ) async {
        healthGeneration += 1
        let generation = healthGeneration

        let repo = HealthRepository.shared
        // 冷启动时 HealthRepository 的异步授权检查可能尚未结束，先等一次确认，避免抢跑误判为未授权
        if !repo.isAuthorized {
            await repo.checkAuthorizationStatus()
        }
        guard generation == healthGeneration else { return }

        guard repo.isAuthorized else {
            try? store.writeHealth(.unauthorized(date: date))
            try? store.writeSleep(.empty(isAuthorized: false, date: date))
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.health.rawValue)
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.sleep.rawValue)
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
            return
        }

        let calendar = Calendar.current
        let hasTodaySleep = repo.lastNightSleep.map { calendar.isDate($0.endDate, inSameDayAs: date) } ?? false
        if fetchTodayIfNeeded && (forceFetch || !hasTodaySleep || (repo.todaySteps == 0 && repo.todaySleep == 0)) {
            await repo.fetchTodayData()
            // 主动拉取本身会广播 .healthDataDidChange，清掉本次刚排入的重复项，避免紧接着再跑一轮
            pendingKinds.remove(.health)
        }
        guard generation == healthGeneration else { return }

        let steps = Int(repo.todaySteps.rounded())
        let stepsGoal = 8_000
        let sleepHours = repo.todaySleep
        let sleepGoalHours = 8.0
        let activeMinutes = Int(repo.todayActiveMinutes.rounded())

        let stepsScore = min(1.0, Double(steps) / Double(stepsGoal))
        let sleepScore = sleepHours > 0 ? min(1.0, sleepHours / sleepGoalHours) : 0.6
        let vitality = Int(((stepsScore * 0.45 + sleepScore * 0.55) * 100).rounded())

        let statusLabel: String
        if vitality >= 80 {
            statusLabel = String(localized: "状态佳")
        } else if vitality >= 60 {
            statusLabel = String(localized: "平稳")
        } else {
            statusLabel = String(localized: "需休息")
        }

        let cachedInsight = HealthInsightCache.shared.loadLatestSnapshot(now: date)
        let insightSummary = cachedInsight?.coreInsight?.summary.truncatedForWidget(maxLength: 52)
            ?? cachedInsight?.coreInsight?.title.truncatedForWidget(maxLength: 40)

        let existingHealth = store.readHealth()
        if !Self.shouldPreserveExistingHealthSnapshot(
            existing: existingHealth,
            steps: steps,
            sleepHours: sleepHours,
            activeMinutes: activeMinutes,
            date: date,
            calendar: calendar
        ) {
            let snapshot = HoloWidgetHealthSnapshot(
                steps: steps,
                stepsGoal: stepsGoal,
                sleepHours: sleepHours,
                sleepGoalHours: sleepGoalHours,
                activeMinutes: activeMinutes,
                vitalityScore: max(0, min(100, vitality)),
                statusLabel: statusLabel,
                insightSummary: insightSummary,
                isAuthorized: true,
                updatedAt: date
            )
            try? store.writeHealth(snapshot)
        }

        let existingSleep = store.readSleep()
        if let sleepSnapshot = await buildSleepSnapshot(repo: repo, date: date, existing: existingSleep) {
            guard generation == healthGeneration else { return }
            try? store.writeSleep(sleepSnapshot)
        }
        guard generation == healthGeneration else { return }

        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.health.rawValue)
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.sleep.rawValue)
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
    }

    /// 锁屏或临时读取失败导致当日健康指标全零时，不覆盖同一天已同步好的有效健康快照。
    nonisolated static func shouldPreserveExistingHealthSnapshot(
        existing: HoloWidgetHealthSnapshot?,
        steps: Int,
        sleepHours: Double,
        activeMinutes: Int,
        date: Date,
        calendar: Calendar = .current
    ) -> Bool {
        guard let existing,
              existing.isAuthorized,
              calendar.isDate(existing.updatedAt, inSameDayAs: date) else {
            return false
        }
        let incomingEmpty = steps == 0 && sleepHours <= 0 && activeMinutes == 0
        let existingHasData = existing.steps > 0 || existing.sleepHours > 0 || existing.activeMinutes > 0
        return incomingEmpty && existingHasData
    }

    /// 锁屏或 HealthKit 临时不可用时，不把同一天已同步好的昨晚睡眠快照降级覆盖为「待同步」。
    nonisolated static func shouldPreserveExistingSleepSnapshot(
        existing: HoloWidgetSleepSnapshot?,
        isTemporarilyUnavailable: Bool,
        date: Date,
        calendar: Calendar = .current
    ) -> Bool {
        guard isTemporarilyUnavailable,
              let existing,
              existing.isAuthorized,
              existing.hasLastNight,
              calendar.isDate(existing.updatedAt, inSameDayAs: date) else {
            return false
        }
        return true
    }

    /// 合并相邻与极短毛刺的睡眠分期段，完整覆盖 0→100% 整夜时间轴，不截断后半夜。
    nonisolated static func compactSleepStageSegments(
        _ raw: [HoloWidgetSleepStageSegment],
        maxSegments: Int = 12
    ) -> [HoloWidgetSleepStageSegment] {
        func mergeAdjacent(_ list: [HoloWidgetSleepStageSegment]) -> [HoloWidgetSleepStageSegment] {
            var out: [HoloWidgetSleepStageSegment] = []
            for seg in list where seg.fraction > 0 {
                if let last = out.last, last.stage == seg.stage {
                    out[out.count - 1] = HoloWidgetSleepStageSegment(
                        stage: last.stage,
                        fraction: last.fraction + seg.fraction
                    )
                } else {
                    out.append(seg)
                }
            }
            return out
        }

        var items = mergeAdjacent(raw)
        let cap = max(3, maxSegments)
        while items.count > cap {
            // 找到最短的碎片并入较长邻段，保持总时长恒定且不截断后半夜
            guard let minIndex = items.indices.min(by: { items[$0].fraction < items[$1].fraction }) else { break }
            let removed = items.remove(at: minIndex)
            if minIndex == 0 {
                items[0] = HoloWidgetSleepStageSegment(stage: items[0].stage, fraction: items[0].fraction + removed.fraction)
            } else if minIndex >= items.count {
                let lastIdx = items.count - 1
                items[lastIdx] = HoloWidgetSleepStageSegment(stage: items[lastIdx].stage, fraction: items[lastIdx].fraction + removed.fraction)
            } else {
                let leftIdx = minIndex - 1
                let rightIdx = minIndex
                let targetIdx = items[leftIdx].fraction >= items[rightIdx].fraction ? leftIdx : rightIdx
                items[targetIdx] = HoloWidgetSleepStageSegment(
                    stage: items[targetIdx].stage,
                    fraction: items[targetIdx].fraction + removed.fraction
                )
            }
            items = mergeAdjacent(items)
        }
        return items
    }

    // MARK: - 昨晚睡眠与身体负荷快照（纸匣仪轨 · 严格跟随浅/深色）

    private func buildSleepSnapshot(
        repo: HealthRepository,
        date: Date,
        existing: HoloWidgetSleepSnapshot?
    ) async -> HoloWidgetSleepSnapshot? {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: date)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart

        let rangeOutcome = await repo.fetchNightSleepRangeStrict(from: weekStart, to: todayStart)
        let isTemporarilyUnavailable: Bool = {
            switch rangeOutcome {
            case .waitingForUnlock, .unavailable:
                return true
            case .value, .noData:
                return false
            }
        }()
        if Self.shouldPreserveExistingSleepSnapshot(
            existing: existing,
            isTemporarilyUnavailable: isTemporarilyUnavailable,
            date: date,
            calendar: calendar
        ) {
            return nil
        }

        let weekRecords: [HealthNightSleepRecord] = {
            if case .value(let items) = rangeOutcome { return items }
            return []
        }()

        let todayRecord: HealthNightSleepRecord? = weekRecords.first(where: { calendar.isDate($0.endDate, inSameDayAs: todayStart) })
            ?? repo.lastNightSleep.flatMap { calendar.isDate($0.endDate, inSameDayAs: todayStart) ? $0 : nil }

        let clockFmt = DateFormatter()
        clockFmt.dateFormat = "HH:mm"

        // 7 日浮动条映射到 21:00 -> 次日 11:00（共 14 小时窗口）
        func clockFraction(_ moment: Date, relativeToWakeDay wakeDay: Date) -> Double {
            guard let windowStart = calendar.date(byAdding: .hour, value: -3, to: calendar.startOfDay(for: wakeDay)) else { return 0.5 }
            let elapsed = moment.timeIntervalSince(windowStart) / (14.0 * 3600.0)
            return min(0.98, max(0.02, elapsed))
        }

        let weekBars: [HoloWidgetSleepDayBar] = (0..<7).map { offset in
            let day = calendar.date(byAdding: .day, value: offset, to: weekStart) ?? todayStart
            let isToday = offset == 6
            let label = isToday ? String(localized: "今") : Self.weekdayShortNames[calendar.component(.weekday, from: day) - 1].replacingOccurrences(of: "周", with: "")
            guard let record = weekRecords.first(where: { calendar.isDate($0.endDate, inSameDayAs: day) }),
                  let main = record.mainSession else {
                return HoloWidgetSleepDayBar(weekdayText: label, startFraction: 0.25, endFraction: 0.78, hours: 0, isToday: isToday, hasData: false)
            }
            let startF = clockFraction(main.start, relativeToWakeDay: day)
            let endF = max(startF + 0.08, clockFraction(main.asleepEnd, relativeToWakeDay: day))
            return HoloWidgetSleepDayBar(
                weekdayText: label,
                startFraction: startF,
                endFraction: endF,
                hours: main.asleepHours,
                isToday: isToday,
                hasData: true
            )
        }

        let validHours = weekBars.filter(\.hasData).map(\.hours)
        let avgHours = validHours.isEmpty ? 0 : validHours.reduce(0, +) / Double(validHours.count)

        guard let main = todayRecord?.mainSession else {
            var emptySnap = HoloWidgetSleepSnapshot.empty(isAuthorized: true, date: date)
            emptySnap = HoloWidgetSleepSnapshot(
                isAuthorized: true,
                hasLastNight: false,
                hasStageData: false,
                sleepHours: 0,
                sleepGoalHours: 8.0,
                bedtimeText: "",
                wakeTimeText: "",
                deepPercent: 0,
                corePercent: 0,
                remPercent: 0,
                awakePercent: 0,
                segments: [],
                recoveryTitle: String(localized: "待同步"),
                isRecoveryPositive: false,
                avgHours7Days: avgHours,
                weekBars: weekBars,
                nightHeartRateText: nil,
                nightHeartRateNote: nil,
                nightRespiratoryText: nil,
                nightRespiratoryNote: nil,
                nightHRVText: nil,
                nightHRVNote: nil,
                bodyLoadStatus: nil,
                sleepBandEndFraction: 0.29,
                bodyLoadNeedles: [],
                bodyLoadNote: nil,
                updatedAt: date
            )
            return emptySnap
        }

        let hasStages = main.stageStatus == .staged && main.stageHours != nil
        let stages = main.stageHours
        let totalHours = max(0.1, main.asleepHours)
        let deepPct = hasStages ? Int((((stages?.deep ?? 0) / totalHours) * 100).rounded()) : 0
        let remPct = hasStages ? Int((((stages?.rem ?? 0) / totalHours) * 100).rounded()) : 0
        let corePct = hasStages ? max(0, 100 - deepPct - remPct) : 0
        let awakePct: Int = {
            guard hasStages else { return 0 }
            let awakeSeconds = main.timeline.filter { $0.stage == .awake }.reduce(0.0) { $0 + $1.duration }
            return min(25, max(0, Int(((awakeSeconds / max(1, main.asleepSeconds + awakeSeconds)) * 100).rounded())))
        }()

        // 平滑合并整夜时间轴段（完整保留入睡到醒来全夜节奏，滤除过密毛刺）
        let timelineTotal = max(1.0, main.timeline.reduce(0.0) { $0 + $1.duration })
        let rawSegments: [HoloWidgetSleepStageSegment] = main.timeline.compactMap { seg in
            let code: String?
            switch seg.stage {
            case .asleepDeep: code = "deep"
            case .asleepCore, .asleepUnspecified: code = "core"
            case .asleepREM: code = "rem"
            case .awake: code = "awake"
            case .inBedAwake, .conflict: code = nil
            }
            guard let code else { return nil }
            return HoloWidgetSleepStageSegment(stage: code, fraction: seg.duration / timelineTotal)
        }
        let stageSegments = Self.compactSleepStageSegments(rawSegments, maxSegments: 12)

        // 夜间体征 + 24h 身体负荷刻度针（绝不让采样针落入睡眠恢复带）
        let wakeComps = calendar.dateComponents([.hour, .minute], from: main.asleepEnd)
        let sleepEndFrac = min(0.42, max(0.18, (Double(wakeComps.hour ?? 7) + Double(wakeComps.minute ?? 0) / 60.0) / 24.0))

        var nightHRText: String? = nil
        var nightRRText: String? = nil
        var nightHRVText: String? = nil
        var bodyLoadStatus: String? = nil
        var bodyLoadNote: String? = nil
        var needles: [HoloWidgetBodyLoadNeedle] = []
        var recoveryTitle = main.asleepHours >= 7.0 ? String(localized: "时长充足") : String(localized: "略偏短")
        var recoveryPositive = main.asleepHours >= 7.0

        if hasStages {
            let vitalsOutcome = await repo.fetchNightVitals(for: main)
            if case .value(let nv) = vitalsOutcome {
                if let hr = nv.heartRate.median { nightHRText = String(format: "%.0f bpm", hr) }
                if let rr = nv.respiratory.median { nightRRText = String(format: "%.1f/分", rr) }
                if let hrv = nv.heartRateVariability.median { nightHRVText = String(format: "%.0f ms", hrv) }
            }
            let baselineStart = calendar.date(byAdding: .day, value: -30, to: todayStart) ?? todayStart
            let vitals30 = await repo.fetchVitalsRange(from: baselineStart, to: todayStart)
            let loadSnap = await repo.fetchBodyLoadSnapshot(
                for: todayStart,
                nightRecord: todayRecord,
                workouts: [],
                vitals30Days: vitals30
            )
            bodyLoadStatus = loadSnap.phase.heroTitle
            bodyLoadNote = loadSnap.summaryText.truncatedForWidget(maxLength: 32)
            switch loadSnap.morningRecovery {
            case .abundant:
                recoveryTitle = String(localized: "恢复充沛")
                recoveryPositive = true
            case .steady:
                recoveryTitle = String(localized: "恢复平稳")
                recoveryPositive = true
            case .weak:
                recoveryTitle = String(localized: "恢复偏弱")
                recoveryPositive = false
            case .unavailable:
                break
            }
            let wakeHourThreshold = sleepEndFrac * 24.0
            needles = loadSnap.daytimeSamples
                .filter { $0.hourFraction > wakeHourThreshold }
                .suffix(18)
                .map { sample in
                    HoloWidgetBodyLoadNeedle(
                        hourFraction: sample.hourFraction,
                        heightFraction: min(0.95, max(0.18, sample.normalizedHeight)),
                        tierRaw: sample.tier.rawValue
                    )
                }
        }

        return HoloWidgetSleepSnapshot(
            isAuthorized: true,
            hasLastNight: true,
            hasStageData: hasStages,
            sleepHours: main.asleepHours,
            sleepGoalHours: 8.0,
            bedtimeText: clockFmt.string(from: main.start),
            wakeTimeText: clockFmt.string(from: main.asleepEnd),
            deepPercent: deepPct,
            corePercent: corePct,
            remPercent: remPct,
            awakePercent: awakePct,
            segments: stageSegments,
            recoveryTitle: recoveryTitle,
            isRecoveryPositive: recoveryPositive,
            avgHours7Days: avgHours,
            weekBars: weekBars,
            nightHeartRateText: nightHRText,
            nightHeartRateNote: nightHRText == nil ? String(localized: "需手表") : String(localized: "睡眠中位"),
            nightRespiratoryText: nightRRText,
            nightRespiratoryNote: nightRRText == nil ? String(localized: "需手表") : String(localized: "睡眠中位"),
            nightHRVText: nightHRVText,
            nightHRVNote: nightHRVText == nil ? String(localized: "需手表") : String(localized: "睡眠中位"),
            bodyLoadStatus: bodyLoadStatus,
            sleepBandEndFraction: sleepEndFrac,
            bodyLoadNeedles: needles,
            bodyLoadNote: bodyLoadNote,
            updatedAt: date
        )
    }

    // MARK: - 专注快照

    func refreshFocusSnapshot(date: Date = Date()) {
        let calendar = Calendar.current
        let snapshots = (try? FocusSessionRepository.shared.allSnapshots()) ?? []
        let todayDone = snapshots.filter { $0.completed && calendar.isDate($0.startedAt, inSameDayAs: date) }
        let minutes = todayDone.reduce(0) { $0 + $1.countedMinutes }
        let engine = FocusEngine.shared
        let activeLabel: String? = {
            guard let running = engine.timerState else { return nil }
            let remaining = max(1, Int((engine.remainingSeconds(now: date) / 60.0).rounded(.up)))
            return running.kind == .rest ? String(localized: "休息 \(remaining)m") : String(localized: "专注 \(remaining)m")
        }()
        let snap = HoloWidgetFocusSnapshot(
            todayMinutes: minutes,
            completedSessionsToday: todayDone.count,
            themeRaw: engine.theme.rawValue,
            isRunning: engine.isActive,
            activeLabel: activeLabel,
            updatedAt: date
        )
        try? store.writeFocus(snap)
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.focus.rawValue)
    }

    // MARK: - 每日洞察 / 一个发现快照

    func refreshInsightSnapshot(date: Date = Date()) {
        let context = CoreDataStack.shared.viewContext
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "status IN %@",
                [MemoryInsightStatus.ready.rawValue, MemoryInsightStatus.stale.rawValue]
            ),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "generatedAt", ascending: false)]
        request.fetchLimit = 6

        let fetched = (try? context.fetch(request)) ?? []
        let items: [HoloWidgetInsightItem] = fetched.map { insight in
            let firstCard = insight.parsedCards.first
            let tag: String
            switch insight.insightPeriodType {
            case .daily: tag = String(localized: "每日观察")
            case .weekly: tag = String(localized: "本周观察")
            case .monthly: tag = String(localized: "月度洞察")
            default: tag = String(localized: "生活观察")
            }

            let isWarning = (firstCard?.type == .anomaly)
            let badgeText = isWarning ? String(localized: "值得留意") : String(localized: "正向信号")
            let bodyText = (firstCard?.body.isEmpty == false ? firstCard?.body : nil) ?? insight.summary
            let titleText = (firstCard?.title.isEmpty == false ? firstCard?.title : nil) ?? insight.title

            return HoloWidgetInsightItem(
                id: insight.id,
                tag: tag,
                badgeText: badgeText,
                isWarning: isWarning,
                title: titleText.truncatedForWidget(maxLength: 28),
                body: bodyText.truncatedForWidget(maxLength: 82),
                metaText: "\(insight.formattedPeriodRange) · \(String(localized: "记忆长廊"))",
                comparison: nil,
                generatedAt: insight.generatedAt
            )
        }

        try? store.writeInsightPool(HoloWidgetInsightPoolSnapshot(items: items, updatedAt: date))
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyInsight.rawValue)
    }

    // MARK: - 记忆长廊快照（生活热力图 & 历史上的今天）

    func refreshMemorySnapshot(date: Date = Date(), force: Bool = false) {
        if !force, let last = lastMemoryRefreshAt, date.timeIntervalSince(last) < Self.memoryThrottleInterval {
            return
        }
        lastMemoryRefreshAt = date
        memoryRefreshTask?.cancel()
        memoryRefreshTask = Task { [weak self] in
            await self?.performRefreshMemorySnapshot(date: date)
        }
    }

    func refreshMemorySnapshotAsync(date: Date = Date(), force: Bool = false) async {
        if !force, let last = lastMemoryRefreshAt, date.timeIntervalSince(last) < Self.memoryThrottleInterval {
            return
        }
        lastMemoryRefreshAt = date
        memoryRefreshTask?.cancel()
        memoryRefreshTask = nil
        await performRefreshMemorySnapshot(date: date)
    }

    private func performRefreshMemorySnapshot(date: Date) async {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: date)
        let totalDays = 80
        guard let windowStart = calendar.date(byAdding: .day, value: -(totalDays - 1), to: todayStart),
              let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart),
              let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) else {
            return
        }

        // 80 天三表扫描搬入后台 CoreData 上下文（轻量字典查询，仅取日期列，零阻塞主线程）
        let aggregated: (heatmapLevels: [Int], streak: Int, monthCount: Int)? = try? await CoreDataStack.shared.performBackgroundTask { context in
            let bgCalendar = Calendar.current
            var heatScoreByDay: [Date: Int] = [:]
            var rawCountByDay: [Date: Int] = [:]

            // 1. 交易记录
            let txReq = NSFetchRequest<NSDictionary>(entityName: "Transaction")
            txReq.resultType = .dictionaryResultType
            txReq.propertiesToFetch = ["date"]
            txReq.predicate = NSPredicate(
                format: "date >= %@ AND date < %@ AND deletedAt == nil",
                windowStart as CVarArg,
                tomorrowStart as CVarArg
            )
            if let rows = try? context.fetch(txReq) {
                for row in rows {
                    guard let d = row["date"] as? Date else { continue }
                    let day = bgCalendar.startOfDay(for: d)
                    heatScoreByDay[day, default: 0] += 1
                    rawCountByDay[day, default: 0] += 1
                }
            }

            // 2. 想法记录（热力图权重 ×2，真实条数 +1）
            let thoughtReq = NSFetchRequest<NSDictionary>(entityName: "Thought")
            thoughtReq.resultType = .dictionaryResultType
            thoughtReq.propertiesToFetch = ["createdAt"]
            thoughtReq.predicate = NSPredicate(
                format: "createdAt >= %@ AND createdAt < %@ AND deletedAt == nil",
                windowStart as CVarArg,
                tomorrowStart as CVarArg
            )
            if let rows = try? context.fetch(thoughtReq) {
                for row in rows {
                    guard let d = row["createdAt"] as? Date else { continue }
                    let day = bgCalendar.startOfDay(for: d)
                    heatScoreByDay[day, default: 0] += 2
                    rawCountByDay[day, default: 0] += 1
                }
            }

            // 3. 习惯打卡记录
            let habitReq = NSFetchRequest<NSDictionary>(entityName: "HabitRecord")
            habitReq.resultType = .dictionaryResultType
            habitReq.propertiesToFetch = ["date"]
            habitReq.predicate = NSPredicate(
                format: "date >= %@ AND date < %@ AND isCompleted == YES AND deletedAt == nil",
                windowStart as CVarArg,
                tomorrowStart as CVarArg
            )
            if let rows = try? context.fetch(habitReq) {
                for row in rows {
                    guard let d = row["date"] as? Date else { continue }
                    let day = bgCalendar.startOfDay(for: d)
                    heatScoreByDay[day, default: 0] += 1
                    rawCountByDay[day, default: 0] += 1
                }
            }

            let heatmapLevels: [Int] = (0..<totalDays).map { offset in
                guard let day = bgCalendar.date(byAdding: .day, value: offset, to: windowStart) else { return 0 }
                let score = heatScoreByDay[day, default: 0]
                switch score {
                case 0: return 0
                case 1: return 1
                case 2...3: return 2
                case 4...6: return 3
                default: return 4
                }
            }

            // 连续活跃天数（从今天或昨天往回数）
            var streak = 0
            var cursor = todayStart
            if rawCountByDay[cursor, default: 0] == 0,
               let yesterday = bgCalendar.date(byAdding: .day, value: -1, to: todayStart) {
                cursor = yesterday
            }
            while rawCountByDay[cursor, default: 0] > 0 {
                streak += 1
                guard let prev = bgCalendar.date(byAdding: .day, value: -1, to: cursor) else { break }
                cursor = prev
            }

            let monthCount = rawCountByDay.reduce(0) { acc, pair in
                pair.key >= monthStart ? acc + pair.value : acc
            }

            return (heatmapLevels, streak, monthCount)
        }

        guard !Task.isCancelled, let aggregated else { return }

        let onThisDay = buildOnThisDaySnapshot(date: date, calendar: calendar)

        let snapshot = HoloWidgetMemorySnapshot(
            streakDays: aggregated.streak,
            monthRecordCount: aggregated.monthCount,
            heatmapLevels: aggregated.heatmapLevels,
            onThisDay: onThisDay,
            updatedAt: date
        )
        try? store.writeMemory(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.memoryGallery.rawValue)
    }

    private func buildOnThisDaySnapshot(date: Date, calendar: Calendar) -> HoloWidgetOnThisDaySnapshot? {
        let repository = ThoughtRepository()
        let allThoughts = (try? repository.fetchAll(limit: 200, sortBy: .createdAtDescending)) ?? []
        let validThoughts = allThoughts.filter { $0.deletedAt == nil && !$0.isArchived && $0.plainContent.count >= 6 }
        guard !validThoughts.isEmpty else { return nil }

        let targetMonth = calendar.component(.month, from: date)
        let targetDay = calendar.component(.day, from: date)
        let currentYear = calendar.component(.year, from: date)

        // 优先匹配往年同月同日
        let sameMonthDay = validThoughts.first {
            let comps = calendar.dateComponents([.year, .month, .day], from: $0.createdAt)
            return comps.month == targetMonth && comps.day == targetDay && (comps.year ?? currentYear) < currentYear
        }
        // 回退：至少 30 天前的一条记录
        let fallbackCutoff = calendar.date(byAdding: .day, value: -30, to: date) ?? date
        let chosen = sameMonthDay ?? validThoughts.first(where: { $0.createdAt < fallbackCutoff }) ?? validThoughts.last
        guard let thought = chosen else { return nil }

        let yearsAgo = max(0, currentYear - calendar.component(.year, from: thought.createdAt))
        let labelText: String
        if sameMonthDay != nil && yearsAgo > 0 {
            labelText = String(localized: "\(yearsAgo) 年前的今天")
        } else {
            let daysAgo = max(1, calendar.dateComponents([.day], from: thought.createdAt, to: date).day ?? 1)
            labelText = String(localized: "\(daysAgo) 天前的回忆")
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy.MM.dd"
        let excerpt = InlineTagDetector.removingInlineTags(from: thought.plainContent)
            .truncatedForWidget(maxLength: 56)

        return HoloWidgetOnThisDaySnapshot(
            labelText: labelText,
            dateText: formatter.string(from: thought.createdAt),
            excerpt: excerpt,
            spendText: nil,
            habitText: nil,
            milestoneText: thought.tagArray.first.map { "#\($0.name)" },
            thoughtId: thought.id
        )
    }

    // MARK: - 日期文案

    private static let weekdayShortNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    /// "8.20 周三"
    static func shortDateText(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.month, .day, .weekday], from: date)
        guard let month = components.month, let day = components.day, let weekday = components.weekday else {
            return ""
        }
        return "\(month).\(day) \(weekdayShortNames[weekday - 1])"
    }

    /// "8.20"
    static func monthDayText(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.month, .day], from: date)
        guard let month = components.month, let day = components.day else { return "" }
        return "\(month).\(day)"
    }

    /// "9.1 · 周二"
    static func anniversaryDateText(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.month, .day, .weekday], from: date)
        guard let month = components.month, let day = components.day, let weekday = components.weekday else {
            return ""
        }
        return "\(month).\(day) · \(weekdayShortNames[weekday - 1])"
    }
}

enum HoloWidgetPrivacySettings {
    static let thoughtExcerptKey = "holoWidgetShowsThoughtExcerpt"

    /// 默认在桌面小组件显示想法原文；用户显式关闭过才隐藏
    static var showsThoughtExcerpt: Bool {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: thoughtExcerptKey) != nil else { return true }
        return defaults.bool(forKey: thoughtExcerptKey)
    }

    static func setShowsThoughtExcerpt(_ visible: Bool) {
        UserDefaults.standard.set(visible, forKey: thoughtExcerptKey)
    }
}

private extension Array where Element == Transaction {
    /// 统计口径金额合计：退款笔按负支出冲减，与收支统计/日历同口径
    func amountSum(for type: TransactionType) -> Double {
        filter { $0.statisticsType == type }
            .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
            .doubleValue
    }
}

private extension Decimal {
    var doubleValue: Double {
        NSDecimalNumber(decimal: self).doubleValue
    }
}

private extension String {
    func truncatedForWidget(maxLength: Int) -> String {
        guard count > maxLength else { return self }
        return String(prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }
}
