//
//  MemoryGalleryViewModel.swift
//  Holo
//
//  记忆长廊 ViewModel
//  三层叙事时间线：日摘要 → 高亮 → 里程碑
//  复用已有的 MemoryItem 数据获取、缓存、通知骨架
//

import Foundation
import SwiftUI
import CoreData
import Combine

// MARK: - MemoryGalleryViewModel

@MainActor
class MemoryGalleryViewModel: ObservableObject {

    // MARK: - Published Properties

    /// 时间线 section（按日期分组，每个 section 含多种节点）
    @Published var timelineSections: [TimelineSection] = []

    /// 加载状态
    @Published var isLoading: Bool = false

    /// 是否正在加载更多
    @Published var isLoadingMore: Bool = false

    /// 是否还有更多数据
    @Published var hasMoreData: Bool = true

    /// 错误信息
    @Published var errorMessage: String?

    /// 全量记忆数（不受分页与筛选影响）
    @Published var totalMemoryCount: Int = 0

    /// 全量记录天数（不受分页与筛选影响）
    @Published var totalRecordedDays: Int = 0

    /// 洞察数（预留字段）
    @Published var totalInsights: Int = 0

    // MARK: - AI Insight Properties

    /// 周/月洞察状态
    @Published var insightGenerationState: InsightGenerationState = .idle

    /// 当前周期的 AI 洞察
    @Published var weeklyInsight: MemoryInsight?

    /// 月度洞察
    @Published var monthlyInsight: MemoryInsight?
    @Published var quarterlyInsight: MemoryInsight?
    @Published var customInsight: MemoryInsight?
    @Published var dailyInsight: MemoryInsight?

    /// 当前选择的洞察周期
    @Published var selectedInsightPeriod: MemoryInsightPeriodType = .weekly

    /// 自定义洞察周期
    @Published var customInsightStartDate: Date = Date().startOfDay.addingDays(-6)
    @Published var customInsightEndDate: Date = Date().startOfDay

    /// 云端洞察首次启用前的隐私说明（复用聊天里的同一个弹窗）
    @Published var showCloudPrivacySheet = false
    private struct PendingCloudGeneration {
        let periodType: MemoryInsightPeriodType
        let start: Date
        let end: Date
        let forceRefresh: Bool
    }
    private var pendingCloudGeneration: PendingCloudGeneration?
    /// 正在等云端结果的周期（失败通知据此匹配，避免别处的失败误伤当前页）
    private var awaitingCloudPeriod: (type: MemoryInsightPeriodType, start: Date)?

    /// 当前周期是否已回退到上一周期
    @Published var weeklyIsFallback: Bool = false
    @Published var monthlyIsFallback: Bool = false

    /// 每日状态快照
    @Published var dailySenseSnapshot: DailySenseSnapshot?

    /// 最新一份报告（报告门卡数据源）：与 Holo AI 报告 Tab 档案同一条查询，
    /// 门卡永远显示档案第一行，一个家两个门、数据同源。
    @Published private(set) var latestReportEntry: ChatMessageRepository.ReportArchiveDTO?

    /// AI 洞察刷新今日剩余次数（AI 回放「重新生成」配额）。
    @Published var insightRefreshRemaining: Int = MemoryInsightRefreshQuota.maxPerDay

    // MARK: - Private Properties

    /// 分页按天计算（每页加载 N 天的数据）
    private let pageDayCount: Int = 7

    /// 当前已加载到的最早日期偏移（天）
    private var currentDayOffset: Int = 0

    /// 原始记忆条目缓存（按模块聚合用）
    private var cachedItems: [MemoryItem] = []

    /// 缓存的高亮数据 [Date: [HighlightData]]
    private var cachedHighlights: [Date: [HighlightData]] = [:]

    /// 缓存的里程碑数据
    private var cachedMilestones: [(date: Date, data: MilestoneData)] = []

    /// 缓存时间戳
    private var cacheTimestamp: Date?

    /// 缓存有效期（5分钟）
    private let cacheValidityDuration: TimeInterval = 300

    /// Core Data 上下文
    private var context: NSManagedObjectContext {
        CoreDataStack.shared.viewContext
    }

    // MARK: - Initialization

    init() {
        setupNotifications()
        registerCloudSyncRefreshIfNeeded()
    }

    deinit {
        if let cloudSyncObserver {
            NotificationCenter.default.removeObserver(cloudSyncObserver)
        }
    }

    // MARK: - Notifications

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDataChange), name: .holoGrowthDidChange, object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDataChange),
            name: .financeDataDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDataChange),
            name: .habitDataDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDataChange),
            name: .todoDataDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDataChange),
            name: .thoughtDataDidChange,
            object: nil
        )
        // 云端生成的洞察落档后刷新（本地轨道由 generateInsight 自己回写）
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInsightDidGenerate), name: .memoryInsightDidGenerate, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleReplayDidFail(_:)), name: .periodReplayDidFail, object: nil
        )
    }

    @objc private func handleInsightDidGenerate() {
        awaitingCloudPeriod = nil
        Task { @MainActor in
            await loadInsights()
            updateInsightGenerationStateForCurrentSelection()
        }
    }

    @objc private func handleReplayDidFail(_ notification: Notification) {
        guard let awaiting = awaitingCloudPeriod,
              let raw = notification.userInfo?["periodType"] as? String,
              raw == awaiting.type.rawValue,
              let start = notification.userInfo?["periodStart"] as? Date,
              start == awaiting.start else { return }
        awaitingCloudPeriod = nil
        let message = (notification.userInfo?["message"] as? String) ?? "云端生成没有成功，可以再试一次。"
        if (notification.userInfo?["category"] as? String) == "QUOTA_EXHAUSTED" {
            insightGenerationState = .quotaExhausted(message)
        } else {
            insightGenerationState = .failed(message)
        }
    }

    private var presentationIsVisible = false
    private var needsPresentationRefresh = true
    private var isRefreshing = false

    /// 隐藏页只记脏；再次可见补一次，不让日历滚动与洞察全量准备竞争。
    func setPresentationVisible(_ visible: Bool) async {
        presentationIsVisible = visible
        guard visible, needsPresentationRefresh else { return }
        await refresh()
    }

    /// 多模块广播常在同一窗口内连发（批量写入、云端导入后的模块级联刷新），合并成一次刷新
    private var dataChangeRefreshTask: Task<Void, Never>?

    @objc private func handleDataChange() {
        cacheTimestamp = nil
        DailySenseSnapshotStore.shared.invalidateToday()
        dailySenseSnapshot = nil
        needsPresentationRefresh = true
        dataChangeRefreshTask?.cancel()
        guard presentationIsVisible else { return }
        dataChangeRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    // MARK: - iCloud 远程变更刷新

    /// 新设备上 CloudKit 后台导入晚于首载：长廊的记忆记录（HoloMemory）没有本地写入通知，
    /// 列表为空时收到云端数据到达广播后重拉；已有内容时不整体刷新，防止时间线滚动位置被打断。
    private var cloudSyncObserver: NSObjectProtocol?

    private func registerCloudSyncRefreshIfNeeded() {
        guard cloudSyncObserver == nil else { return }
        cloudSyncObserver = CloudImportRelay.shared.addObserver { [weak self] in
            guard let self else { return }
            Task { @MainActor in await self.refreshAfterCloudSyncIfEmpty() }
        }
    }

    private func refreshAfterCloudSyncIfEmpty() async {
        guard timelineSections.isEmpty, !isLoading else { return }
        invalidateCache()
        await refresh()
    }

    // MARK: - Cache Management

    func invalidateCache() {
        cachedItems = []
        cachedHighlights = [:]
        cachedMilestones = []
        cacheTimestamp = nil
        DailySenseSnapshotStore.shared.invalidateToday()
        dailySenseSnapshot = nil
    }

    private func isCacheValid() -> Bool {
        guard let timestamp = cacheTimestamp else { return false }
        return Date().timeIntervalSince(timestamp) < cacheValidityDuration
    }

    // MARK: - Data Loading

    /// 刷新数据（重新加载第一页）
    ///
    /// 本地数据（Core Data）始终刷新；若 AI 洞察刷新配额未满，顺带重新生成。
    /// 统计/热力图随 loadData 的缓存重建在后台一并计算（见 computeSnapshotInBackground）。
    func refresh() async {
        guard presentationIsVisible, !isRefreshing else {
            needsPresentationRefresh = true
            return
        }
        isRefreshing = true
        needsPresentationRefresh = false
        defer {
            isRefreshing = false
            if needsPresentationRefresh && presentationIsVisible {
                Task { await self.refresh() }
            }
        }
        currentDayOffset = 0
        hasMoreData = true
        await loadData()
        guard presentationIsVisible, !Task.isCancelled else { needsPresentationRefresh = true; return }
        await loadInsights()
        await loadLatestReportEntry()
        if quota.canRefresh() {
            await refreshInsight(force: true)
        }
        insightRefreshRemaining = quota.remainingToday
    }

    /// 加载更多数据
    func loadMore() async {
        guard !isLoadingMore && hasMoreData && !isLoading else { return }
        await loadData(isLoadMore: true)
    }

    /// 后台重计算快照：全部列查询/预取，不物化无关对象，不占主线程。
    /// 高光与里程碑也复用后台批量习惯投影，不再在展示发布时逐日查库。
    private struct GallerySnapshot {
        let items: [MemoryItem]
        let batchHighlights: [Date: [HighlightData]]
        let milestones: [(date: Date, data: MilestoneData)]
        let totalMemoryCount: Int
        let totalRecordedDays: Int
    }

    private func computeSnapshot() async throws -> GallerySnapshot {
        try await CoreDataStack.shared.performBackgroundTask { context in
            let items = try Self.fetchAllMemoryItems(context: context)
            let dates = Self.collectUniqueDates(from: items)
            let achievements = MemoryAchievementSnapshot(context: context)
            let highlights = HighlightDetector.detect(for: dates, context: context, achievements: achievements)
            let milestones = try MilestoneDetector.detect(context: context, achievements: achievements)
            let stats = Self.computeAggregateStats(context: context)
            return GallerySnapshot(
                items: items,
                batchHighlights: highlights,
                milestones: milestones,
                totalMemoryCount: stats.memoryCount,
                totalRecordedDays: stats.recordedDays
            )
        }
    }

    /// 加载数据
    private func loadData(isLoadMore: Bool = false) async {
        if isLoadMore {
            isLoadingMore = true
        } else {
            isLoading = true
        }
        errorMessage = nil

        do {
            // 缓存无效时重新获取（后台重计算，主线程只做轻量组装）
            if !isCacheValid() || cachedItems.isEmpty {
                let snapshot = try await computeSnapshot()
                cachedItems = snapshot.items
                cacheTimestamp = Date()

                cachedHighlights = snapshot.batchHighlights
                cachedMilestones = snapshot.milestones

                totalMemoryCount = snapshot.totalMemoryCount
                totalRecordedDays = snapshot.totalRecordedDays
                totalInsights = 0
            }

            // 计算日期范围
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())

            let startOffset = currentDayOffset
            let endOffset = startOffset + pageDayCount

            // 生成时间范围内的 section
            var newSections: [TimelineSection] = []
            for dayIndex in startOffset..<endOffset {
                guard let sectionDate = calendar.date(byAdding: .day, value: -dayIndex, to: today) else { continue }
                let dayStart = calendar.startOfDay(for: sectionDate)
                let section = TimelineSectionBuilder.buildSection(
                    date: sectionDate,
                    items: items(on: sectionDate),
                    highlights: cachedHighlights[dayStart] ?? [],
                    milestones: filteredMilestones(for: sectionDate)
                )

                // 只添加有节点的 section（至少有日摘要或有高亮/里程碑）
                if !section.nodes.isEmpty {
                    newSections.append(section)
                }
            }

            if isLoadMore {
                timelineSections.append(contentsOf: newSections)
            } else {
                timelineSections = newSections
            }

            currentDayOffset = endOffset
            hasMoreData = currentDayOffset < 365 // 最多加载一年

        } catch {
            errorMessage = String(localized: "加载失败：\(error.localizedDescription)")
        }

        isLoading = false
        isLoadingMore = false
    }

    // MARK: - Data Fetching（复用原有逻辑；static + 任意 context，供后台快照调用）

    /// 从所有模块获取记忆条目
    private static func fetchAllMemoryItems(context: NSManagedObjectContext) throws -> [MemoryItem] {
        var items: [MemoryItem] = []

        items.append(contentsOf: try fetchTransactions(context: context))
        items.append(contentsOf: try fetchHabitRecords(context: context))
        items.append(contentsOf: try fetchTasks(context: context))
        items.append(contentsOf: try fetchThoughts(context: context))
        items.append(contentsOf: GoalClosureService.galleryClosureRecords(in: context).map { MemoryItem.from(closure: $0) })

        return items.sorted { $0.date > $1.date }
    }

    private static func fetchTransactions(context: NSManagedObjectContext) throws -> [MemoryItem] {
        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = 500
        // MemoryItem 标题/副题读分类与账户名：预取关系，避免逐笔惰性加载
        request.relationshipKeyPathsForPrefetching = ["category", "account"]
        let transactions = try context.fetch(request)
        return transactions.map { MemoryItem.from(transaction: $0) }
    }

    private static func fetchHabitRecords(context: NSManagedObjectContext) throws -> [MemoryItem] {
        var items: [MemoryItem] = []

        let habitRequest = Habit.fetchRequest()
        habitRequest.predicate = NSPredicate(format: "isArchived == NO AND deletedAt == nil")
        let habits = try context.fetch(habitRequest)

        let recordRequest = HabitRecord.fetchRequest()
        recordRequest.predicate = NSPredicate(format: "deletedAt == nil")
        recordRequest.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        recordRequest.fetchLimit = 500
        let records = try context.fetch(recordRequest)

        var habitMap: [UUID: Habit] = [:]
        for habit in habits {
            habitMap[habit.id] = habit
        }

        for record in records {
            if let habit = habitMap[record.habitId] {
                // 取消打卡 = 保留记录行翻 isCompleted=NO（为保备注），用户已撤回，不算一条记忆
                if habit.isCheckInType, !record.isCompleted { continue }
                items.append(MemoryItem.from(habitRecord: record, habit: habit))
            }
        }

        return items
    }

    private static func fetchTasks(context: NSManagedObjectContext) throws -> [MemoryItem] {
        let request = TodoTask.fetchRequest()
        let now = Date()
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND archived == NO AND (completed == YES OR dueDate < %@)",
            now as NSDate
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "completedAt", ascending: false),
            NSSortDescriptor(key: "dueDate", ascending: false)
        ]
        request.fetchLimit = 200
        let tasks = try context.fetch(request)
        return tasks.map { MemoryItem.from(task: $0) }
    }

    private static func fetchThoughts(context: NSManagedObjectContext) throws -> [MemoryItem] {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        request.fetchLimit = 500
        let thoughts = try context.fetch(request)
        return thoughts.map { MemoryItem.from(thought: $0) }
    }

    // MARK: - Filtering

    /// 获取指定日期的记忆条目（无筛选——模块筛选已随明细 tab 收敛至日历 tab）
    private func items(on date: Date) -> [MemoryItem] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return [] }

        return cachedItems.filter { item in
            item.date >= dayStart && item.date < dayEnd
        }
    }

    /// 获取指定日期的筛选后里程碑
    private func filteredMilestones(for date: Date) -> [MilestoneData] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)

        return cachedMilestones
            .filter { calendar.isDate($0.date, inSameDayAs: dayStart) }
            .map { $0.data }
    }

    // MARK: - Helpers

    /// 从缓存中提取所有唯一起始日日期
    private static func collectUniqueDates(from items: [MemoryItem]) -> [Date] {
        let calendar = Calendar.current
        let uniqueDays = Set(items.map { calendar.startOfDay(for: $0.date) })
        return Array(uniqueDays).sorted(by: >)
    }

    // MARK: - Overview Aggregates（static + 列查询：只取日期列，不物化全对象）

    private struct AggregateStats {
        var memoryCount: Int = 0
        var recordedDays: Int = 0
    }

    private static func computeAggregateStats(context: NSManagedObjectContext) -> AggregateStats {
        let transactionRequest = Transaction.fetchRequest()
        transactionRequest.predicate = NSPredicate(format: "deletedAt == nil")
        let txCount = (try? context.count(for: transactionRequest)) ?? 0

        let activeHabitIds = MemoryDayCountQuery.activeHabitIds(context: context)
        let habitRecordCount = countHabitRecords(for: activeHabitIds, context: context)

        let taskRequest = TodoTask.fetchRequest()
        taskRequest.predicate = NSPredicate(
            format: "deletedAt == nil AND archived == NO AND (completed == YES OR dueDate < %@)",
            Date() as NSDate
        )
        let taskCount = (try? context.count(for: taskRequest)) ?? 0

        let thoughtRequest = Thought.fetchRequest()
        thoughtRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "deletedAt == nil AND isArchived == NO"),
            WelcomeNoteSeed.exclusionPredicate
        ])
        let thoughtCount = (try? context.count(for: thoughtRequest)) ?? 0

        var allDates = Set<Date>()
        allDates.formUnion(fetchUniqueDates(
            entityName: "Transaction",
            key: "date",
            predicate: NSPredicate(format: "deletedAt == nil"),
            context: context
        ))
        allDates.formUnion(fetchHabitRecordDates(for: activeHabitIds, context: context))
        allDates.formUnion(fetchUniqueDates(
            entityName: "TodoTask",
            key: "completedAt",
            predicate: NSPredicate(format: "deletedAt == nil AND archived == NO AND completed == YES"),
            context: context
        ))
        allDates.formUnion(fetchUniqueDates(
            entityName: "TodoTask",
            key: "dueDate",
            predicate: NSPredicate(format: "deletedAt == nil AND archived == NO AND completed == NO AND dueDate < %@", Date() as NSDate),
            context: context
        ))
        allDates.formUnion(fetchUniqueDates(
            entityName: "Thought",
            key: "createdAt",
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "deletedAt == nil AND isArchived == NO"),
                WelcomeNoteSeed.exclusionPredicate
            ]),
            context: context
        ))

        return AggregateStats(
            memoryCount: txCount + habitRecordCount + taskCount + thoughtCount,
            recordedDays: allDates.count
        )
    }

    private static func countHabitRecords(for activeHabitIds: [UUID], context: NSManagedObjectContext) -> Int {
        guard !activeHabitIds.isEmpty else { return 0 }
        let request = HabitRecord.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "habitId IN %@ AND deletedAt == nil", activeHabitIds),
            MemoryDayCountQuery.excludeCancelledCheckInPredicate
        ])
        return (try? context.count(for: request)) ?? 0
    }

    private static func fetchHabitRecordDates(for activeHabitIds: [UUID], context: NSManagedObjectContext) -> Set<Date> {
        guard !activeHabitIds.isEmpty else { return [] }
        let request = NSFetchRequest<NSDictionary>(entityName: "HabitRecord")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "habitId IN %@ AND deletedAt == nil", activeHabitIds),
            MemoryDayCountQuery.excludeCancelledCheckInPredicate
        ])
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["date"]
        request.returnsDistinctResults = true
        let rows = (try? context.fetch(request)) ?? []
        return Set(rows.compactMap { ($0["date"] as? Date)?.startOfDay })
    }

    private static func fetchUniqueDates(
        entityName: String,
        key: String,
        predicate: NSPredicate?,
        context: NSManagedObjectContext
    ) -> Set<Date> {
        let request = NSFetchRequest<NSDictionary>(entityName: entityName)
        request.predicate = predicate
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = [key]
        request.returnsDistinctResults = true
        let rows = (try? context.fetch(request)) ?? []
        return Set(rows.compactMap { ($0[key] as? Date)?.startOfDay })
    }

    // MARK: - Today Summary

    /// 今日数据摘要（供 TodayMemoryCabinetCard 使用）
    var todaySummary: DailySummaryData? {
        let today = Calendar.current.startOfDay(for: Date())
        let section = timelineSections.first { Calendar.current.isDate($0.date, inSameDayAs: today) }

        if let section = section {
            return section.nodes.compactMap { node -> DailySummaryData? in
                if case .summary(let data) = node.data { return data }
                return nil
            }.first
        }

        // 如果 timeline 还没加载到今天的数据，从 cachedItems 直接算（复用聚合 helper）
        return Self.dailySummary(for: today, in: cachedItems)
    }

    // MARK: - Featured Narrative（"可回看的片段"用，featuredStoriesSection 消费）

    func featuredNarrativeNodes(limit: Int = 2) -> [FeaturedMemoryNode] {
        var stories: [FeaturedMemoryNode] = []
        let range = selectedInsightDateRange

        for section in timelineSections {
            guard section.date >= range.start && section.date <= range.end else {
                continue
            }

            for node in section.nodes where node.type == .milestone || node.type == .highlight {
                stories.append(FeaturedMemoryNode(section: section, node: node))
            }
        }

        return Array(stories.prefix(limit))
    }

    /// 纯函数：按日期范围从给定 items 聚合每日摘要。
    /// 提取为 static 便于单测，且不依赖实例分页状态（timelineSections）。
    static func dailySummaries(
        items: [MemoryItem],
        in range: (start: Date, end: Date)
    ) -> [DailySummaryData] {
        let calendar = Calendar.current
        let startDay = calendar.startOfDay(for: range.start)
        let endDay = calendar.startOfDay(for: range.end)

        var summaries: [DailySummaryData] = []
        var current = startDay
        while current <= endDay {
            if let summary = dailySummary(for: current, in: items) {
                summaries.append(summary)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return summaries
    }

    /// 聚合单日摘要（复用于 dailySummaries 与 todaySummary 的 fallback）。
    private static func dailySummary(
        for date: Date,
        in items: [MemoryItem]
    ) -> DailySummaryData? {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }

        let dayItems = items.filter { $0.date >= dayStart && $0.date < dayEnd }
        guard !dayItems.isEmpty else { return nil }

        let transactions = dayItems.filter { $0.type == .transaction }
        let totalExpense = transactions.isEmpty ? nil : transactions.reduce(Decimal(0)) { sum, item in
            guard let amount = item.amount else { return sum }
            return sum + amount
        }

        let habits = dayItems.filter { $0.type == .habitRecord }
        let tasks = dayItems.filter { $0.type == .task }

        return DailySummaryData(
            totalExpense: totalExpense,
            habitsCompleted: habits.filter { $0.subtitle != "未完成" }.count,
            habitsTotal: habits.count,
            tasksCompleted: tasks.filter { $0.subtitle == "已完成" }.count,
            thoughtCount: dayItems.filter { $0.type == .thought }.count
        )
    }

    private static func average(_ values: [Double]) -> Double? {
        let positive = values.filter { $0 > 0 }
        guard !positive.isEmpty else { return nil }
        return positive.reduce(0, +) / Double(positive.count)
    }

    // MARK: - AI Insight Methods

    /// 洞察 Repository
    private let insightRepository = MemoryInsightRepository()

    /// AI 洞察刷新每日配额（一天最多 2 次，按自然日重置）。
    private let quota = MemoryInsightRefreshQuota.shared

    /// 加载本地洞察（不触发 AI 生成）
    private func loadInsights() async {
        let service = MemoryInsightService.shared

        // 检查 AI 配置状态
        if !service.isAIConfigured {
            insightGenerationState = .notConfigured
            return
        }

        // 周洞察固定读取上一完整自然周。
        let weeklyPeriod = WeeklyObservationPeriod.previousCompletedWeek(containing: Date())
        let weekStart = weeklyPeriod.start
        let weekEnd = weeklyPeriod.end
        weeklyIsFallback = true

        if let insight = try? insightRepository.fetchInsight(
            periodType: .weekly, start: weekStart, end: weekEnd
        ) {
            weeklyInsight = insight

            // 检查是否过期
            await service.markStaleIfNeeded(periodType: .weekly, start: weekStart, end: weekEnd)
            if let updated = try? insightRepository.fetchInsight(
                periodType: .weekly, start: weekStart, end: weekEnd
            ) {
                weeklyInsight = updated
            }
        }

        // 加载月洞察（智能回退）
        let (monthStart, monthEnd, monthFallback) = MemoryInsightContextBuilder.effectivePeriodRange(
            periodType: .monthly, referenceDate: Date()
        )
        monthlyIsFallback = monthFallback

        monthlyInsight = try? insightRepository.fetchInsight(
            periodType: .monthly, start: monthStart, end: monthEnd
        )

        let (quarterStart, quarterEnd, _) = MemoryInsightContextBuilder.effectivePeriodRange(
            periodType: .quarterly, referenceDate: Date()
        )
        quarterlyInsight = try? insightRepository.fetchInsight(
            periodType: .quarterly, start: quarterStart, end: quarterEnd
        )

        let customRange = normalizedCustomInsightRange()
        customInsight = try? insightRepository.fetchInsight(
            periodType: .custom, start: customRange.start, end: customRange.end
        )

        // 加载日洞察
        let (dayStart, dayEnd, _) = MemoryInsightContextBuilder.effectivePeriodRange(
            periodType: .daily, referenceDate: Date()
        )
        dailyInsight = try? insightRepository.fetchInsight(
            periodType: .daily, start: dayStart, end: dayEnd
        )

        updateInsightGenerationStateForCurrentSelection()

        // 加载或生成 Daily Sense
        if InsightFeatureFlags.dailySenseEnabled {
            let cached = DailySenseSnapshotStore.shared.todaySnapshot()
            if let cached, cached.isCurrentSchema, !cached.signals.isEmpty {
                dailySenseSnapshot = cached
            } else if let snapshot = await DailySenseStateBuilder.buildToday() {
                DailySenseSnapshotStore.shared.saveToday(snapshot)
                dailySenseSnapshot = snapshot
            }
        }
    }

    /// 报告门卡：取报告档案的最新一条（与 Holo AI 报告 Tab 同源）。
    /// 无报告时门卡不展示——新用户的能力教育由报告 Tab 的空态橱窗承担。
    private func loadLatestReportEntry() async {
        latestReportEntry = await ChatMessageRepository.shared
            .loadReportArchiveAsync(limit: 1)
            .first
    }

    /// 生成上一完整周 AI 回放
    func generateWeeklyInsight() async {
        let period = WeeklyObservationPeriod.previousCompletedWeek(containing: Date())
        await generateInsight(
            periodType: .weekly,
            start: period.start,
            end: period.end
        )
    }

    /// 从首页胶囊精准打开周洞察；目标失效时回退到上一完整周可用结果。
    func focusWeeklyInsight(id: UUID) async {
        selectedInsightPeriod = .weekly
        weeklyIsFallback = true
        let period = WeeklyObservationPeriod.previousCompletedWeek(containing: Date())
        if let exact = insightRepository.fetchAvailableInsight(id: id),
           Calendar.current.isDate(exact.periodStart, inSameDayAs: period.start) {
            weeklyInsight = exact
        } else {
            weeklyInsight = try? insightRepository.fetchInsight(
                periodType: .weekly,
                start: period.start,
                end: period.end
            )
        }
        updateInsightGenerationStateForCurrentSelection()
    }

    /// 生成本月 AI 回放
    func generateMonthlyInsight() async {
        let (start, end, _) = MemoryInsightContextBuilder.effectivePeriodRange(
            periodType: .monthly, referenceDate: Date()
        )
        await generateInsight(periodType: .monthly, start: start, end: end)
    }

    /// 刷新洞察（星图「更新」与 AI 回放「重新生成」两处入口汇聚于此）
    ///
    /// 配额守卫：AI 洞察生成每天最多 2 次。耗尽时静默返回，不改 insightGenerationState
    /// （保持已显示的洞察），由 UI 层据 insightRefreshRemaining 提示。
    /// 正在生成时不消耗配额，避免连点重扣。
    func refreshInsight(force: Bool = true) async {
        guard quota.canRefresh() else {
            insightRefreshRemaining = 0
            return
        }
        guard insightGenerationState != .generating else { return }
        quota.consume()
        insightRefreshRemaining = quota.remainingToday

        let period = selectedInsightPeriod
        let (start, end) = insightRange(for: period)
        await generateInsight(periodType: period, start: start, end: end, forceRefresh: force)
    }

    /// 通用洞察生成
    private func generateInsight(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date,
        forceRefresh: Bool = false
    ) async {
        guard insightGenerationState != .generating else { return }
        // 洞察额度预检（免费 1 次/周）：为 0 时直接落额度终态，不进转圈。
        // 余量缺失或过期时放行，由后端拦截 + quotaExhausted catch 兜底。
        if let remaining = HoloEntitlementState.shared.quotas["memoryInsight"]?.remaining,
           remaining <= 0 {
            insightGenerationState = .quotaExhausted(
                HoloQuotaError.memoryInsightExhaustedMessage(
                    isPlusActive: HoloEntitlementState.shared.isPlusActive
                )
            )
            return
        }
        // 云端优先（灰度开关 + 云端隐私 v2）：用户点完可以离开，完成后推送。
        // 全局 AI 数据处理授权未开时仍走本地分支，由 service 抛出 needConsent 引导（既有流程）。
        let route = HoloInsightCloudRoutePolicy.decide(HoloInsightRouteInput(
            trigger: .manual,
            periodType: periodType,
            cloudRolloutEnabled: HoloAIFeatureFlags.galleryInsightCloudEnabled
                && HoloAIDataProcessingConsent.shared.isGranted,
            cloudConsentGranted: HoloCloudAnalysisService.privacyConsented,
            quotaRemaining: HoloEntitlementState.shared.quotas["memoryInsight"]?.remaining,
            isPlus: HoloEntitlementState.shared.hasSettledStatus ? HoloEntitlementState.shared.isPlusActive : nil,
            cloudSlotFree: !HoloCloudAnalysisService.shared.hasActiveTask
        ))
        switch route {
        case .cloud:
            await generateViaCloud(periodType: periodType, start: start, end: end)
            return
        case .needsCloudConsent:
            pendingCloudGeneration = PendingCloudGeneration(
                periodType: periodType, start: start, end: end, forceRefresh: forceRefresh
            )
            showCloudPrivacySheet = true
            return
        case .skip(let reason):
            if reason == .quotaExhausted {
                insightGenerationState = .quotaExhausted(
                    HoloQuotaError.memoryInsightExhaustedMessage(isPlusActive: HoloEntitlementState.shared.isPlusActive)
                )
            } else {
                insightGenerationState = .failed("已有一个云端任务在进行中，等它完成后再试。")
            }
            return
        case .local:
            break
        }

        insightGenerationState = .generating
        await Task.yield()

        do {
            let service = MemoryInsightService.shared
            let insight = try await service.generateInsight(
                periodType: periodType,
                start: start,
                end: end,
                forceRefresh: forceRefresh
            )

            switch periodType {
            case .weekly:
                weeklyInsight = insight
            case .monthly:
                monthlyInsight = insight
            case .quarterly:
                quarterlyInsight = insight
            case .custom:
                customInsight = insight
            case .daily:
                dailyInsight = insight
            }
            insightGenerationState = .ready
        } catch let error as MemoryInsightError {
            switch error {
            case .aiNotConfigured:
                insightGenerationState = .notConfigured
            case .aiDataProcessingConsentRequired:
                // 未授权：跳过 .failed，引导用户去开启 AI 数据处理授权（方案 §4.1.3）
                insightGenerationState = .needConsent
            case .generationInProgress:
                updateInsightGenerationStateForCurrentSelection()
            default:
                insightGenerationState = .failed(error.localizedDescription)
            }
        } catch let error as HoloQuotaError {
            // 洞察额度耗尽：档位终态非故障，柔和样式展示额度文案，不提供重试。
            insightGenerationState = .quotaExhausted(error.userMessage)
        } catch {
            insightGenerationState = .failed(error.localizedDescription)
        }
    }

    /// 交给云端生成：只发起、不等待。结果经 .memoryInsightDidGenerate 回到本页；
    /// 失败经 .periodReplayDidFail。同周期已有可复用洞察时 start 会直接落卡（见下方刷新）。
    private func generateViaCloud(periodType: MemoryInsightPeriodType, start: Date, end: Date) async {
        insightGenerationState = .generating
        awaitingCloudPeriod = (periodType, start)
        // 云端轨道启动即请求通知授权（「回放已生成」推送）；拒绝不影响生成，回来打开照常领取
        #if canImport(UIKit)
        HoloCloudPushTokenService.shared.requestAuthorizationAndRegister()
        #endif
        await HoloPeriodReplayCoordinator.shared.start(periodType: periodType, start: start, end: end)
        // start 命中同周期已生成且数据未变的洞察时不会再有生成事件：这里对账一次
        await loadInsights()
        if currentInsight?.insightStatus == .ready {
            awaitingCloudPeriod = nil
            updateInsightGenerationStateForCurrentSelection()
        } else if !HoloCloudAnalysisService.shared.hasActiveTask {
            awaitingCloudPeriod = nil
            updateInsightGenerationStateForCurrentSelection()
        }
    }

    /// 隐私说明点「知道了」：登记同意并把挂起中的生成送上云端。
    func confirmCloudPrivacyAndGenerate() {
        showCloudPrivacySheet = false
        HoloCloudAnalysisService.markPrivacyConsented()
        guard let pending = pendingCloudGeneration else { return }
        pendingCloudGeneration = nil
        Task { @MainActor in
            await generateInsight(
                periodType: pending.periodType,
                start: pending.start,
                end: pending.end,
                forceRefresh: pending.forceRefresh
            )
        }
    }

    /// 隐私说明被直接关闭：本次不生成（不静默回落本地让用户干等）。
    func abandonPendingCloudGeneration() {
        pendingCloudGeneration = nil
    }

    /// 构建"继续问AI"的预填提示文本
    func buildContinueInChatPrompt() -> String? {
        guard let insight = currentInsight else { return nil }
        let periodLabel: String
        switch selectedInsightPeriod {
        case .daily: periodLabel = String(localized: "日")
        case .weekly: periodLabel = String(localized: "周")
        case .monthly: periodLabel = String(localized: "月")
        case .quarterly: periodLabel = String(localized: "季度")
        case .custom: periodLabel = String(localized: "自定义周期")
        }
        return String(localized: "基于这份\(periodLabel)回放继续分析：\n\(insight.title)\n\(insight.summary)")
    }

    /// 当前选中周期的洞察
    var currentInsight: MemoryInsight? {
        switch selectedInsightPeriod {
        case .weekly: return weeklyInsight
        case .monthly: return monthlyInsight
        case .quarterly: return quarterlyInsight
        case .custom: return customInsight
        case .daily: return dailyInsight
        }
    }

    /// 切换洞察周期
    func switchInsightPeriod(to period: MemoryInsightPeriodType) async {
        selectedInsightPeriod = period
        await loadInsights()
    }

    func updateCustomInsightRange(start: Date, end: Date) async {
        let normalizedStart = min(start.startOfDay, end.startOfDay)
        let normalizedEnd = max(start.startOfDay, end.startOfDay)
        customInsightStartDate = normalizedStart
        customInsightEndDate = normalizedEnd
        selectedInsightPeriod = .custom
        await loadInsights()
    }

    private func normalizedCustomInsightRange() -> (start: Date, end: Date) {
        let start = customInsightStartDate.startOfDay
        let end = customInsightEndDate.startOfDay
        return (min(start, end), max(start, end))
    }

    private func insightRange(for period: MemoryInsightPeriodType) -> (start: Date, end: Date) {
        switch period {
        case .weekly:
            let range = WeeklyObservationPeriod.previousCompletedWeek(containing: Date())
            return (range.start, range.end)
        case .custom:
            return normalizedCustomInsightRange()
        default:
            let range = MemoryInsightContextBuilder.effectivePeriodRange(
                periodType: period,
                referenceDate: Date()
            )
            return (range.start, range.end)
        }
    }

    var selectedInsightDateRange: (start: Date, end: Date) {
        insightRange(for: selectedInsightPeriod)
    }

    private func updateInsightGenerationStateForCurrentSelection() {
        guard MemoryInsightService.shared.isAIConfigured else {
            insightGenerationState = .notConfigured
            return
        }

        if let insight = currentInsight {
            insightGenerationState = insight.insightStatus == .stale ? .stale : .ready
        } else {
            insightGenerationState = .idle
        }
    }

    /// 生成当前选中周期的洞察
    func generateCurrentInsight() async {
        switch selectedInsightPeriod {
        case .weekly:
            await generateWeeklyInsight()
        case .monthly:
            await generateMonthlyInsight()
        case .quarterly, .custom:
            let (start, end) = insightRange(for: selectedInsightPeriod)
            await generateInsight(periodType: selectedInsightPeriod, start: start, end: end)
        case .daily:
            let (start, end, _) = MemoryInsightContextBuilder.effectivePeriodRange(
                periodType: .daily, referenceDate: Date()
            )
            await generateInsight(periodType: .daily, start: start, end: end)
        }
    }

    /// 规则兜底回放数据
    var fallbackReplayTitle: String {
        let (effectiveStart, _) = insightRange(for: selectedInsightPeriod)
        let weekIndex = effectiveStart.hashValue

        // 简化：基于现有数据推断趋势
        let habitTrend: Trend = inferHabitTrend()
        let expenseTrend: Trend = inferExpenseTrend()
        let hasThoughts = totalInsights > 0 || cachedItems.filter { $0.type == .thought }.count > 0

        return MemoryReplayFallback.weeklyTitle(
            habitTrend: habitTrend,
            expenseTrend: expenseTrend,
            hasThoughts: hasThoughts,
            weekIndex: weekIndex
        )
    }

    var fallbackReplaySummary: String {
        let (effectiveStart, effectiveEnd) = insightRange(for: selectedInsightPeriod)
        let weekIndex = effectiveStart.hashValue

        let habitTrend: Trend = inferHabitTrend()
        let expenseTrend: Trend = inferExpenseTrend()
        let hasThoughts = cachedItems.filter { $0.type == .thought }.count > 0

        let habitCount = cachedItems.filter {
            $0.type == .habitRecord && $0.date >= effectiveStart && $0.date <= effectiveEnd.addingDays(1)
        }.count

        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = Locale(identifier: "zh_CN")

        let expenseItems = cachedItems.filter {
            $0.type == .transaction && $0.date >= effectiveStart && $0.date <= effectiveEnd.addingDays(1)
        }
        let totalExpense = expenseItems.compactMap { $0.amount }.reduce(Decimal(0), +)
        let expenseStr = formatter.string(from: totalExpense as NSDecimalNumber) ?? "¥0"

        let thoughtCount = cachedItems.filter {
            $0.type == .thought && $0.date >= effectiveStart && $0.date <= effectiveEnd.addingDays(1)
        }.count

        return MemoryReplayFallback.weeklySummary(
            habitTrend: habitTrend,
            expenseTrend: expenseTrend,
            hasThoughts: hasThoughts,
            weekIndex: weekIndex,
            habitCompletedCount: habitCount,
            totalExpense: expenseStr,
            thoughtCount: thoughtCount
        )
    }

    private func inferHabitTrend() -> Trend {
        // 简化：根据最近习惯记录数量推断
        let weekStart = Date().startOfWeek
        let currentWeekCount = cachedItems.filter {
            $0.type == .habitRecord && $0.date >= weekStart
        }.count
        let prevWeekStart = weekStart.addingDays(-7)
        let prevWeekCount = cachedItems.filter {
            $0.type == .habitRecord && $0.date >= prevWeekStart && $0.date < weekStart
        }.count

        if currentWeekCount > prevWeekCount + 2 { return .up }
        if currentWeekCount < prevWeekCount - 2 { return .down }
        return .stable
    }

    private func inferExpenseTrend() -> Trend {
        let weekStart = Date().startOfWeek
        let currentExpense = cachedItems.filter {
            $0.type == .transaction && $0.date >= weekStart
        }.compactMap { $0.amount }.reduce(Decimal(0), +)

        let prevWeekStart = weekStart.addingDays(-7)
        let prevExpense = cachedItems.filter {
            $0.type == .transaction && $0.date >= prevWeekStart && $0.date < weekStart
        }.compactMap { $0.amount }.reduce(Decimal(0), +)

        let diff = currentExpense - prevExpense
        if diff > 50 { return .up }
        if diff < -50 { return .down }
        return .stable
    }
}
