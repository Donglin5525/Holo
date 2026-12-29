//
//  ChatAgentLifeDataProvider.swift
//  Holo
//
//  Holo AI 对话本地全模块只读数据抽象层（iOS + Mac 共享核心）。
//  职责：
//  1. 统一收口任务、财务（含账户/项目/标签/预算）、习惯、目标、想法、纪念日、专注、健康与今日重点安排的只读快照。
//  2. 严格落实隐私与事实边界：
//     - 想法一律经 ThoughtAIAudience.aiVisibleOnly 过滤，严禁泄露私密想法；
//     - 财务一律按 asOf: now 截断历史事实，不纳入未来计划/分期；
//     - 健康复用现有 HealthRepository 只读能力，零新增 HealthKit 权限，macOS 下优雅降级。
//  3. 协议化封装便于单元测试注入纯内存数据，覆盖全模块、备注检索、隐私过滤与跨模块搜索。
//

import Foundation
import CoreData
import HealthKit

// MARK: - 轻量只读快照模型（解耦 CoreData 与 HealthKit）

nonisolated struct ChatAgentSubtaskSnapshot: Sendable, Equatable {
    let title: String
    let isChecked: Bool
}

nonisolated struct ChatAgentTaskSnapshot: Sendable, Equatable {
    let id: UUID
    let title: String
    let desc: String?
    let dueDate: Date?
    let isAllDay: Bool
    let completed: Bool
    let completedAt: Date?
    let priorityLabel: String
    let isHighPriority: Bool
    let listName: String?
    let goalTitle: String?
    let tags: [String]
    let subtasks: [ChatAgentSubtaskSnapshot]
    let reminderSummary: String?
    /// 计划时间段（带时间块的任务即「Holo 日历」上的镜像事件）
    var plannedStart: Date? = nil
    var plannedEnd: Date? = nil
    /// 有计划时间段时才有值：该任务的变化是否会同步到日历事件（nil = 没有时间段，与日历无关）
    var calendarSynced: Bool? = nil
}

nonisolated struct ChatAgentHabitCheckInSnapshot: Sendable, Equatable {
    let date: Date
    let isCompleted: Bool
    let value: Double?
    let note: String?
}

nonisolated struct ChatAgentHabitSnapshot: Sendable, Equatable {
    let id: UUID
    let name: String
    let descriptionText: String?
    let isNumeric: Bool
    let frequencyLabel: String
    let targetSummary: String?
    let unit: String?
    let isPaused: Bool
    let isCompletedToday: Bool
    let streakDays: Int
    let completionRate7d: Double
    let completionRate30d: Double
    let recentRecords: [ChatAgentHabitCheckInSnapshot]
    /// 2026-12-27 全局改造：程序确定的查询窗口聚合指标（避免模型用截断记录自己加总）
    var isMeasureType: Bool = false
    var windowTotalValue: Double? = nil
    var windowDailyAverage: Double? = nil
    var windowCompletedDays: Int = 0
    var windowRecordedDays: Int = 0
    var windowDaysCount: Int = 0
    var totalRecordCountInWindow: Int = 0
}

nonisolated struct ChatAgentGoalSnapshot: Sendable, Equatable {
    let id: UUID
    let title: String
    let status: String
    let summary: String?
    let desiredOutcome: String?
    let motivation: String?
    let deadline: Date?
    let progressPercent: Int?
    let progressStateLabel: String
    let metricSummary: String?
    let linkedTaskSummaries: [String]
    let linkedHabitSummaries: [String]
}

nonisolated struct ChatAgentTransactionSnapshot: Sendable, Equatable {
    let id: UUID
    let date: Date
    let isExpense: Bool
    let isIncome: Bool
    let isRefund: Bool
    let amount: Double
    let categoryName: String
    let parentCategoryName: String?
    let note: String?
    let remark: String?
    let accountName: String?
    let projectName: String?
    let tags: [String]
    let refundOfTransactionId: UUID?
    let refundedAmount: Double
    let receiptMeta: TransactionReceiptMetaSnapshot?
    let lineItems: [TransactionLineItemSnapshot]
    let isReceiptExcludedFromAI: Bool

    init(
        id: UUID,
        date: Date,
        isExpense: Bool,
        isIncome: Bool,
        isRefund: Bool = false,
        amount: Double,
        categoryName: String,
        parentCategoryName: String?,
        note: String?,
        remark: String?,
        accountName: String?,
        projectName: String?,
        tags: [String],
        refundOfTransactionId: UUID? = nil,
        refundedAmount: Double = 0,
        receiptMeta: TransactionReceiptMetaSnapshot? = nil,
        lineItems: [TransactionLineItemSnapshot] = [],
        isReceiptExcludedFromAI: Bool = false
    ) {
        self.id = id
        self.date = date
        self.isExpense = isExpense
        self.isIncome = isIncome
        self.isRefund = isRefund
        self.amount = amount
        self.categoryName = categoryName
        self.parentCategoryName = parentCategoryName
        self.note = note
        self.remark = remark
        self.accountName = accountName
        self.projectName = projectName
        self.tags = tags
        self.refundOfTransactionId = refundOfTransactionId
        self.refundedAmount = refundedAmount
        self.receiptMeta = receiptMeta
        self.lineItems = lineItems
        self.isReceiptExcludedFromAI = isReceiptExcludedFromAI
    }
}

nonisolated struct ChatAgentAccountSnapshot: Sendable, Equatable {
    let id: UUID
    let name: String
    let typeLabel: String
    let balance: Double
    let notes: String?
    let isDefault: Bool
}

nonisolated struct ChatAgentFinanceProjectSnapshot: Sendable, Equatable {
    let id: UUID
    let name: String
    let statusLabel: String
    let note: String?
    let budgetAmount: Double?
    let totalExpense: Double
    let totalIncome: Double
}

nonisolated struct ChatAgentBudgetSnapshot: Sendable, Equatable {
    let limit: Double
    let remaining: Double
    let progressRatio: Double
    let label: String
}

/// 对话财务查询的一次只读数据集。
/// `transactions` 是供关键词筛选与购物小账分析用的快照；`financeFacts` 是金额的唯一事实来源
/// （Decimal、退款按原单归集），所有总额/分类/占比/笔数只能从 financeFacts 派生。
nonisolated struct ChatAgentFinanceDataset: Sendable, Equatable {
    let transactions: [ChatAgentTransactionSnapshot]
    let accounts: [ChatAgentAccountSnapshot]
    let projects: [ChatAgentFinanceProjectSnapshot]
    let objectTagNames: Set<String>
    let budgetSummary: ChatAgentBudgetSnapshot?
    let categoryNamesByID: [UUID: String]
    let itemAliases: [String: String]
    let excludedReceiptCount: Int
    let financeFacts: FinanceFactSnapshot

    /// - financeFacts: 线上路径必须传入仓库一次性读取的事实快照；
    ///   单测直接构造数据集时可不传，此时按快照里的 amount/refundedAmount 派生（仅供合成数据）
    init(
        transactions: [ChatAgentTransactionSnapshot],
        accounts: [ChatAgentAccountSnapshot],
        projects: [ChatAgentFinanceProjectSnapshot],
        objectTagNames: Set<String>,
        budgetSummary: ChatAgentBudgetSnapshot?,
        categoryNamesByID: [UUID: String] = [:],
        itemAliases: [String: String] = [:],
        excludedReceiptCount: Int = 0,
        financeFacts: FinanceFactSnapshot? = nil
    ) {
        self.transactions = transactions
        self.accounts = accounts
        self.projects = projects
        self.objectTagNames = objectTagNames
        self.budgetSummary = budgetSummary
        self.categoryNamesByID = categoryNamesByID
        self.itemAliases = itemAliases
        self.excludedReceiptCount = excludedReceiptCount
        self.financeFacts = financeFacts ?? Self.factsDerivedFromSnapshots(transactions)
    }

    /// 复用上一次读取的结果时，把「截至时刻」换成这一次的——两次之间没有新到期的流水，内容相同
    func restampingAsOf(_ asOf: Date) -> ChatAgentFinanceDataset {
        let facts = FinanceFactSnapshot(
            expenses: financeFacts.expenses, incomes: financeFacts.incomes,
            orphanRefunds: financeFacts.orphanRefunds, asOf: asOf, generatedAt: asOf
        )
        return ChatAgentFinanceDataset(
            transactions: transactions, accounts: accounts, projects: projects, objectTagNames: objectTagNames,
            budgetSummary: nil, categoryNamesByID: categoryNamesByID, itemAliases: itemAliases,
            excludedReceiptCount: excludedReceiptCount, financeFacts: facts
        )
    }

    /// 预算摘要随关键词与日期变化，不进缓存，每次查询单独算好后合入
    func withBudgetSummary(_ summary: ChatAgentBudgetSnapshot?) -> ChatAgentFinanceDataset {
        ChatAgentFinanceDataset(
            transactions: transactions, accounts: accounts, projects: projects, objectTagNames: objectTagNames,
            budgetSummary: summary, categoryNamesByID: categoryNamesByID, itemAliases: itemAliases,
            excludedReceiptCount: excludedReceiptCount, financeFacts: financeFacts
        )
    }
}

nonisolated struct ChatAgentThoughtSnapshot: Sendable, Equatable {
    let id: UUID
    let createdAt: Date
    let content: String
    let mood: String?
    let tags: [String]
    let topics: [String]
}

nonisolated struct ChatAgentAnniversarySnapshot: Sendable, Equatable {
    let id: UUID
    let title: String
    let typeLabel: String
    let originalDate: Date
    let originalYear: Int
    let anniversaryNumber: Int
    let nextOccurrenceDate: Date
    let daysFromToday: Int
    let repeatYearly: Bool
    let isLunar: Bool
    let note: String?
    let reminderEnabled: Bool
    /// 按农历记的纪念日的农历月日文案（「八月初五」），其余为 nil；文案在主线程算好，序列化时直接取用
    var lunarDateText: String? = nil
}

nonisolated struct ChatAgentFocusSnapshot: Sendable, Equatable {
    let id: UUID
    let startedAt: Date
    let plannedMinutes: Int
    let spentMinutes: Int
    let completed: Bool
    let bindingKind: String
    let bindingTitle: String?
    let themeLabel: String
}

nonisolated struct ChatAgentTodayPlanEntrySnapshot: Sendable, Equatable {
    let taskTitle: String
    let stepTitle: String?
    let isCompleted: Bool
    let isMust: Bool
}

nonisolated struct ChatAgentTodayPlanSnapshot: Sendable, Equatable {
    let stateLabel: String
    let hasActivePlan: Bool
    let focusEntries: [ChatAgentTodayPlanEntrySnapshot]
    let deferredTaskTitles: [String]
}

nonisolated struct ChatAgentSleepNightSnapshot: Sendable, Equatable {
    let dateText: String
    let asleepHours: Double
    let bedTimeText: String?
    let wakeTimeText: String?
    let deepHours: Double?
    let remHours: Double?
    let awakeInterruptions: Int?
}

nonisolated struct ChatAgentWorkoutSnapshot: Sendable, Equatable {
    let dateText: String
    let typeName: String
    let durationMinutes: Int
    let distanceKm: Double?
    let kilocalories: Int?
    let averageHeartRate: Int?
    let sourceName: String
}

nonisolated struct ChatAgentMoodRecordSnapshot: Sendable, Equatable {
    let dateText: String
    let mood: String
    let snippet: String
}

nonisolated enum ChatAgentHealthAvailability: String, Sendable, Equatable {
    case available
    case unavailableOnPlatform = "unavailable_on_platform"
    case unauthorized
    case waitingForUnlock = "waiting_for_unlock"
}

nonisolated struct ChatAgentWeightSampleSnapshot: Sendable, Equatable {
    let dateText: String
    let weightKg: Double
    let source: String
}

nonisolated struct ChatAgentHealthSnapshot: Sendable, Equatable {
    let availability: ChatAgentHealthAvailability
    let message: String?
    let totalSteps: Int?
    let avgDailySteps: Int?
    let avgActiveMinutes: Int?
    let avgStandHours: Double?
    let latestWeightKg: Double?
    let latestBodyFatPercent: Double?
    let avgRestingHeartRate: Double?
    let avgHrvMs: Double?
    let bodyLoadSummary: String?
    let bodyLoadPeakWindow: String?
    let bodyLoadCalibration: String?
    let sleepNights: [ChatAgentSleepNightSnapshot]
    let workouts: [ChatAgentWorkoutSnapshot]
    let moodDistribution: [String: Int]
    let recentMoodRecords: [ChatAgentMoodRecordSnapshot]
    /// 2026-12-27 全局改造：合并 HealthKit + 体重习惯的历史体重序列、变化量与窗口覆盖天数
    var weightHistory: [ChatAgentWeightSampleSnapshot] = []
    var weightChangeKg: Double? = nil
    var sleepTotalCountInWindow: Int = 0
    var workoutTotalCountInWindow: Int = 0
    var windowDaysCount: Int = 0
    var stepsRecordedDays: Int = 0

    var hasAnyData: Bool {
        totalSteps != nil
            || avgActiveMinutes != nil
            || avgStandHours != nil
            || latestWeightKg != nil
            || !weightHistory.isEmpty
            || latestBodyFatPercent != nil
            || avgRestingHeartRate != nil
            || avgHrvMs != nil
            || (bodyLoadSummary?.isEmpty == false)
            || !sleepNights.isEmpty
            || !workouts.isEmpty
            || !moodDistribution.isEmpty
    }
}

nonisolated struct ChatAgentMatterOpenLoopSnapshot: Sendable, Equatable {
    let id: UUID
    let title: String
    let stateLabel: String
    let isLinkedToTask: Bool
}

nonisolated struct ChatAgentMatterSnapshot: Sendable, Equatable {
    let id: UUID
    let title: String
    let lifecycleLabel: String
    let targetDate: Date?
    let typeLabel: String?
    let activeOpenLoops: [ChatAgentMatterOpenLoopSnapshot]
}

// MARK: - 协议定义

protocol ChatAgentLifeDataProviding: Sendable {
    func fetchTasks(includeArchived: Bool, now: Date) async -> [ChatAgentTaskSnapshot]
    func fetchHabits(windowStart: Date, windowEnd: Date, now: Date) async -> [ChatAgentHabitSnapshot]
    func fetchGoals() async -> [ChatAgentGoalSnapshot]
    func fetchFinance(
        startDate: Date?,
        endDate: Date,
        asOf: Date,
        budgetKeyword: String?
    ) async throws -> ChatAgentFinanceDataset
    /// 指定单笔：只读这一笔（及其退款、小票明细），不扫描全账本
    func fetchFinanceTransaction(id: UUID, asOf: Date) async throws -> ChatAgentFinanceDataset
    func fetchAIVisibleThoughts() async -> [ChatAgentThoughtSnapshot]
    func fetchAnniversaries(now: Date) async -> [ChatAgentAnniversarySnapshot]
    func fetchFocusSessions(startDate: Date?, endDate: Date) async -> [ChatAgentFocusSnapshot]
    func fetchTodayPlan(now: Date, calendar: Calendar) async -> ChatAgentTodayPlanSnapshot
    func fetchHealth(startDate: Date, endDate: Date, now: Date) async -> ChatAgentHealthSnapshot
    func fetchMatters() async -> [ChatAgentMatterSnapshot]
    /// 系统日历事件（只读）；生产实现见 ChatAgentCalendarSupport
    func fetchCalendarEvents(windowStart: Date, windowEnd: Date) async -> ChatAgentCalendarFetchResult
}

extension ChatAgentLifeDataProviding {
    /// 没有定向读取能力的提供者（测试桩）：沿用「全历史读取后按 ID 过滤」的既有行为
    func fetchFinanceTransaction(id: UUID, asOf: Date) async throws -> ChatAgentFinanceDataset {
        try await fetchFinance(startDate: nil, endDate: asOf, asOf: asOf, budgetKeyword: nil)
    }

    func fetchMatters() async -> [ChatAgentMatterSnapshot] { [] }
    /// 默认「日历未接入」：测试桩与无日历的环境拿不到任何事件
    func fetchCalendarEvents(windowStart: Date, windowEnd: Date) async -> ChatAgentCalendarFetchResult {
        ChatAgentCalendarFetchResult(availability: .disabled, events: [])
    }
}

// MARK: - 真实本地数据提供者（连接全部 Holo Repository）

final class LiveChatAgentLifeDataProvider: ChatAgentLifeDataProviding, @unchecked Sendable {
    static let shared = LiveChatAgentLifeDataProvider()

    private let injectedFinanceContext: NSManagedObjectContext?
    /// 注入的后台账本上下文（性能基准用）：与正式环境一样在后台队列上读流水，不占主线程
    private let injectedBackgroundContext: NSManagedObjectContext?
    private let injectedPreferenceStore: ReceiptAIUserPreferenceStore?
    @MainActor private var injectedFinanceRepository: FinanceRepository?

    init(
        financeContext: NSManagedObjectContext? = nil,
        backgroundFinanceContext: NSManagedObjectContext? = nil,
        preferenceStore: ReceiptAIUserPreferenceStore? = nil
    ) {
        self.injectedFinanceContext = financeContext
        self.injectedBackgroundContext = backgroundFinanceContext
        self.injectedPreferenceStore = preferenceStore
    }

    @MainActor
    func fetchTasks(includeArchived: Bool, now: Date) async -> [ChatAgentTaskSnapshot] {
        let repo = TodoRepository.shared
        repo.setup()
        repo.loadActiveTasks()

        var allTasks: [TodoTask] = repo.activeTasks.filter { !$0.deletedFlag }
        if includeArchived {
            let archived = repo.loadArchivedTasks().filter { !$0.deletedFlag }
            var seen = Set(allTasks.map(\.id))
            for task in archived where seen.insert(task.id).inserted {
                allTasks.append(task)
            }
        }

        // 日历镜像状态一次取齐；只有带计划时间段的任务才与日历有关
        let mirrorContext = allTasks.contains { $0.plannedStart != nil }
            ? ChatAgentCalendarTaskLookup.mirrorContext()
            : nil

        return allTasks.map { task in
            let subtasks: [ChatAgentSubtaskSnapshot] = ((task.checkItems as? Set<CheckItem>) ?? [])
                .sorted { $0.order < $1.order }
                .map { ChatAgentSubtaskSnapshot(title: $0.title, isChecked: $0.isChecked) }
            let tagNames: [String] = ((task.tags as? Set<TodoTag>) ?? [])
                .map(\.name)
                .filter { !$0.isEmpty }
                .sorted()
            let priorityLabel: String = {
                if task.importance == .p1 || task.taskPriority == .high { return "高" }
                if task.importance == .p2 || task.taskPriority == .medium { return "中" }
                if task.importance == .p3 || task.taskPriority == .low { return "低" }
                return "普通"
            }()

            let calendarSynced: Bool?
            if task.hasPlannedTimeRange, let mirrorContext {
                calendarSynced = mirrorContext.isMirrored(
                    taskID: task.id,
                    isCompleted: task.completed,
                    isRemoved: task.archived
                )
            } else {
                calendarSynced = nil
            }

            return ChatAgentTaskSnapshot(
                id: task.id,
                title: task.title,
                desc: task.desc,
                dueDate: task.dueDate,
                isAllDay: task.isAllDay,
                completed: task.completed,
                completedAt: task.completedAt,
                priorityLabel: priorityLabel,
                isHighPriority: task.taskPriority == .high || task.importance == .p1,
                listName: task.list?.name,
                goalTitle: task.goal?.title,
                tags: tagNames,
                subtasks: subtasks,
                reminderSummary: task.remindersArray.first?.displayTitle,
                plannedStart: task.plannedStart,
                plannedEnd: task.plannedEnd,
                calendarSynced: calendarSynced
            )
        }
    }

    @MainActor
    func fetchHabits(windowStart: Date, windowEnd: Date, now: Date) async -> [ChatAgentHabitSnapshot] {
        let repo = HabitRepository.shared
        repo.loadActiveHabits()
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)
        let last7Start = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
        let last30Start = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart

        let combinedHabits = (repo.activeHabits + repo.pausedHabits).filter { !$0.isArchived }
        var seen = Set<UUID>()
        let uniqueHabits = combinedHabits.filter { seen.insert($0.id).inserted }

        return uniqueHabits.map { habit in
            let doneToday = repo.isTodayCompleted(for: habit)
            let streak = repo.calculateStreakInfo(for: habit).value
            let rate7d: Double
            let rate30d: Double
            if habit.habitType == .numeric {
                rate7d = repo.calculateNumericCompletionRate(for: habit, in: last7Start...now)
                rate30d = repo.calculateNumericCompletionRate(for: habit, in: last30Start...now)
            } else {
                rate7d = repo.calculateCheckInCompletionRate(for: habit, in: last7Start...now)
                rate30d = repo.calculateCheckInCompletionRate(for: habit, in: last30Start...now)
            }

            let rangeEnd = max(windowStart, windowEnd)
            let cappedRangeEnd = min(rangeEnd, now)
            let rawRecords = repo.records(for: habit, from: windowStart, through: rangeEnd)
                .sorted { $0.date > $1.date }
            let recentRecords: [ChatAgentHabitCheckInSnapshot] = rawRecords.prefix(12).map { rec in
                ChatAgentHabitCheckInSnapshot(
                    date: rec.date,
                    isCompleted: rec.isCompleted,
                    value: rec.valueDouble,
                    note: rec.note
                )
            }

            // 确定性窗口聚合（区分测量型取每日最新 vs 累计型累加；窗口天数截至 now）
            let startDay = calendar.startOfDay(for: windowStart)
            let endDay = calendar.startOfDay(for: max(windowStart, cappedRangeEnd))
            let windowDaysCount = max(1, (calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0) + 1)
            let dayEndMinutes = habit.dayEndMinutes
            var completedDaySet = Set<Date>()
            var recordedDaySet = Set<Date>()
            var dailySumByDay: [Date: Double] = [:]
            var latestMeasureByDay: [Date: (createdAt: Date, value: Double)] = [:]
            for rec in rawRecords {
                let day = rec.attributedDay(dayEndMinutes: dayEndMinutes, calendar: calendar)
                recordedDaySet.insert(day)
                if rec.isCompleted { completedDaySet.insert(day) }
                if let val = rec.valueDouble {
                    if habit.isMeasureType {
                        if let existing = latestMeasureByDay[day], existing.createdAt >= rec.createdAt { continue }
                        latestMeasureByDay[day] = (rec.createdAt, val)
                    } else {
                        dailySumByDay[day, default: 0] += val
                    }
                }
            }
            let windowTotalValue: Double?
            let windowDailyAverage: Double?
            if habit.habitType == .numeric {
                if habit.isMeasureType {
                    let vals = latestMeasureByDay.values.map(\.value)
                    windowTotalValue = nil
                    windowDailyAverage = vals.isEmpty ? nil : (vals.reduce(0, +) / Double(vals.count))
                } else {
                    let totalVal = dailySumByDay.values.reduce(0, +)
                    windowTotalValue = totalVal
                    windowDailyAverage = totalVal / Double(windowDaysCount)
                }
            } else {
                windowTotalValue = nil
                windowDailyAverage = nil
            }

            let freqLabel: String = {
                switch habit.habitFrequency {
                case .daily: return "每日"
                case .weekly: return "每周"
                case .monthly: return "每月"
                }
            }()

            let targetSummary: String? = {
                if habit.habitType == .numeric, let tv = habit.targetValueDouble {
                    let unitText = habit.unit ?? ""
                    return "\(Self.formatCleanNumber(tv))\(unitText)"
                }
                if let count = habit.targetCountValue, count > 0 {
                    return "\(freqLabel)\(count)次"
                }
                return nil
            }()

            return ChatAgentHabitSnapshot(
                id: habit.id,
                name: habit.name,
                descriptionText: habit.habitDescription,
                isNumeric: habit.habitType == .numeric,
                frequencyLabel: freqLabel,
                targetSummary: targetSummary,
                unit: habit.unit,
                isPaused: habit.isPaused,
                isCompletedToday: doneToday,
                streakDays: streak,
                completionRate7d: rate7d,
                completionRate30d: rate30d,
                recentRecords: recentRecords,
                isMeasureType: habit.isMeasureType,
                windowTotalValue: windowTotalValue,
                windowDailyAverage: windowDailyAverage,
                windowCompletedDays: completedDaySet.count,
                windowRecordedDays: recordedDaySet.count,
                windowDaysCount: windowDaysCount,
                totalRecordCountInWindow: rawRecords.count
            )
        }
    }

    @MainActor
    func fetchGoals() async -> [ChatAgentGoalSnapshot] {
        let repo = GoalRepository.shared
        repo.loadGoals()

        return repo.goals.filter { $0.deletedAt == nil && $0.allowAIContext }.map { goal in
            let processSummary = GoalProgressEvaluator.evaluate(goal: goal)
            let metricProgress = GoalMetricEvaluator.evaluate(goal: goal)

            let progressPercent: Int?
            let metricSummary: String?
            if let mp = metricProgress {
                progressPercent = Int((min(1.0, max(0.0, mp.progress)) * 100).rounded())
                let unit = goal.metricUnit ?? ""
                let currentText = Self.formatMetricValue(mp.currentValue, unit: unit)
                if let target = goal.metricTargetValueDouble {
                    let targetText = Self.formatMetricValue(target, unit: unit)
                    metricSummary = "\(currentText) / 目标 \(targetText)"
                } else {
                    metricSummary = "当前 \(currentText)"
                }
            } else {
                let tasks = goal.sortedTasks
                let habits = goal.sortedHabits
                if !tasks.isEmpty {
                    let completedTasks = tasks.filter(\.completed).count
                    let ratio = Double(completedTasks) / Double(tasks.count)
                    progressPercent = Int((min(1.0, max(0.0, ratio)) * 100).rounded())
                } else if !habits.isEmpty {
                    // 纯习惯关联目标：不再硬算 0%，改按关联习惯近 30 天平均完成率估算
                    let habitRepo = HabitRepository.shared
                    let todayStart = Calendar.current.startOfDay(for: Date())
                    let start30 = Calendar.current.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
                    let rates = habits.map { h -> Double in
                        h.habitType == .numeric
                            ? habitRepo.calculateNumericCompletionRate(for: h, in: start30...Date())
                            : habitRepo.calculateCheckInCompletionRate(for: h, in: start30...Date())
                    }
                    let avgRate = rates.reduce(0, +) / Double(rates.count)
                    progressPercent = Int(min(100, max(0, avgRate.rounded())))
                } else {
                    progressPercent = nil
                }
                metricSummary = nil
            }

            let stateLabel = processSummary.state.displayName

            let linkedTasks = goal.sortedTasks.prefix(8).map { task in
                task.completed ? "✓ \(task.title)" : task.title
            }
            let linkedHabits = goal.sortedHabits.prefix(6).map { habit in
                let streak = HabitRepository.shared.calculateStreakInfo(for: habit).value
                return streak > 0 ? "\(habit.name)(连击\(streak)天)" : habit.name
            }

            return ChatAgentGoalSnapshot(
                id: goal.id,
                title: goal.title,
                status: goal.status,
                summary: goal.summary,
                desiredOutcome: goal.desiredOutcome,
                motivation: goal.motivation,
                deadline: goal.deadline,
                progressPercent: progressPercent,
                progressStateLabel: stateLabel,
                metricSummary: metricSummary,
                linkedTaskSummaries: linkedTasks,
                linkedHabitSummaries: linkedHabits
            )
        }
    }

    @MainActor
    // MARK: 账本读取（2026-12-27 财务可信度专项：单次读取、按窗口取退款、后台读取、结果复用）

    /// 最近一次窗口读取的结果：同一轮对话里多次查账、以及账本没变时的连续追问共用一份。
    /// 账本一有变化（版本号 +1）或两次查询之间有新到期的流水，立即作废。
    private struct FinanceDatasetCache {
        let startDate: Date?
        let endDate: Date
        let asOf: Date
        let excludedTransactionIDs: Set<UUID>
        let itemAliases: [String: String]
        let revision: UInt64
        /// 不含预算摘要（预算随关键词与日期变化，每次单独算）
        let dataset: ChatAgentFinanceDataset
    }

    /// 超过这个行数的窗口不缓存（「全部时间」的大账本），避免长期占着大块内存
    private static let financeDatasetCacheRowLimit = 5_000

    private var financeDatasetCache: FinanceDatasetCache?
    /// 复用命中的次数（回归测试用：证明第二次查询确实没有重新读账）
    private(set) var financeDatasetCacheHits = 0

    /// 与查询窗口无关的参考数据：分类、账户（含余额）、项目、对象标签
    private struct FinanceReferenceData {
        let categoryNamesByID: [UUID: String]
        let parentCategoryNames: [UUID: String]
        let projectNameByID: [UUID: String]
        let accounts: [Account]
        let accountSnapshots: [ChatAgentAccountSnapshot]
        let projectSnapshots: [ChatAgentFinanceProjectSnapshot]
        let objectTagNames: Set<String>
    }

    private func resolveFinanceRepository() -> FinanceRepository {
        if let ctx = injectedFinanceContext {
            if let cached = injectedFinanceRepository {
                return cached
            }
            let created = FinanceRepository(context: ctx)
            injectedFinanceRepository = created
            return created
        }
        let financeRepo = FinanceRepository.shared
        financeRepo.setup()
        return financeRepo
    }

    /// 参考数据缓存：账本版本号没变、两次之间没有新到期的流水 → 直接复用（账户余额、项目合计都不重算）
    private var financeReferenceCache: (revision: UInt64, asOf: Date, data: FinanceReferenceData)?

    /// 与查询窗口无关的参考数据：分类、账户（含余额）、项目、对象标签。
    /// 账户余额是全账本口径，放在账本上下文的队列上算（正式环境在后台，不占主线程）。
    private func loadFinanceReferenceData(
        isInjected: Bool, financeRepo: FinanceRepository, asOf: Date
    ) async throws -> FinanceReferenceData {
        if let cached = financeReferenceCache,
           cached.revision == FinanceLedgerRevisionTracker.shared.current,
           (try? financeRepo.hasTransactionsDated(after: cached.asOf, through: asOf)) == false {
            return cached.data
        }

        let maps = financeRepo.financeCategoryNameMaps()

        let rawProjects: [FinanceProject] = isInjected ? [] : FinanceProjectRepository.shared.allProjects()
        let projectNameByID = Dictionary(rawProjects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })

        let accounts = financeRepo.getAccounts(includeArchived: false)
        // 账户净流入：与账户余额同口径（已发生、未软删；退款笔按收入侧加回），一次读完按账户累加
        let nets: [NSManagedObjectID: Decimal]
        if let background = injectedBackgroundContext {
            nets = try await background.perform(schedule: .immediate) {
                try FinanceFactReader.netByAccount(context: background, asOf: asOf)
            }
        } else if let injected = injectedFinanceContext {
            nets = try FinanceFactReader.netByAccount(context: injected, asOf: asOf)
        } else {
            nets = try await CoreDataStack.shared.performBackgroundTask { context in
                try FinanceFactReader.netByAccount(context: context, asOf: asOf)
            }
        }
        let accountSnapshots: [ChatAgentAccountSnapshot] = accounts.map { acc in
            let balance = acc.initialBalance.decimalValue + (nets[acc.objectID] ?? 0)
            return ChatAgentAccountSnapshot(
                id: acc.id,
                name: acc.name,
                typeLabel: acc.accountType.displayName,
                balance: NSDecimalNumber(decimal: balance).doubleValue,
                notes: acc.notes,
                isDefault: acc.isDefault
            )
        }

        let projectSnapshots: [ChatAgentFinanceProjectSnapshot] = isInjected ? [] : rawProjects.map { proj in
            let projectRepo = FinanceProjectRepository.shared
            let exp = NSDecimalNumber(decimal: projectRepo.totalExpense(forProject: proj.id, asOf: asOf)).doubleValue
            let inc = NSDecimalNumber(decimal: projectRepo.totalIncome(forProject: proj.id, asOf: asOf)).doubleValue
            let statusLabel: String = {
                switch proj.statusEnum {
                case .active: return "进行中"
                case .completed: return "已完成"
                case .archived: return "已归档"
                }
            }()
            return ChatAgentFinanceProjectSnapshot(
                id: proj.id,
                name: proj.name,
                statusLabel: statusLabel,
                note: proj.note,
                budgetAmount: proj.budgetAmount?.doubleValue,
                totalExpense: exp,
                totalIncome: inc
            )
        }

        let objectTagNames: Set<String>
        if isInjected {
            objectTagNames = []
        } else {
            let tagRepo = FinanceTagRepository.shared
            objectTagNames = Set(
                tagRepo.allActiveTags
                    .filter { tagRepo.isObjectTagName($0.name) }
                    .map(\.name)
            )
        }

        let data = FinanceReferenceData(
            categoryNamesByID: maps.namesByID,
            parentCategoryNames: maps.parentNamesByCategoryID,
            projectNameByID: projectNameByID,
            accounts: accounts,
            accountSnapshots: accountSnapshots,
            projectSnapshots: projectSnapshots,
            objectTagNames: objectTagNames
        )
        financeReferenceCache = (FinanceLedgerRevisionTracker.shared.current, asOf, data)
        return data
    }

    /// 上一次读到的结果能不能直接给这一次用：同一窗口、同一隐私偏好、账本版本没变，
    /// 并且两次查询之间没有新到期的流水（含退款）——满足这四条，两次读到的账本内容完全相同。
    private func reusableDataset(
        from cache: FinanceDatasetCache,
        startDate: Date?,
        endDate: Date,
        asOf: Date,
        excludedTransactionIDs: Set<UUID>,
        itemAliases: [String: String],
        repo: FinanceRepository
    ) -> ChatAgentFinanceDataset? {
        guard cache.startDate == startDate,
              cache.excludedTransactionIDs == excludedTransactionIDs,
              cache.itemAliases == itemAliases,
              cache.revision == FinanceLedgerRevisionTracker.shared.current else { return nil }
        let coveredThen = min(cache.endDate, cache.asOf)
        let coveredNow = min(endDate, asOf)
        guard coveredNow >= coveredThen else { return nil }
        let hasNewRows = (try? repo.hasTransactionsDated(after: coveredThen, through: coveredNow)) ?? true
        guard !hasNewRows else { return nil }
        return cache.dataset.restampingAsOf(asOf)
    }

    /// 流水读取：正式环境在账本的后台上下文上做（不占主线程）；
    /// 注入了后台上下文时同样走后台（性能基准用），否则在注入的测试上下文上同步读
    private func readFinanceRows(
        _ read: @escaping (NSManagedObjectContext) throws -> ChatAgentFinanceRows
    ) async throws -> ChatAgentFinanceRows {
        if let background = injectedBackgroundContext {
            return try await background.perform(schedule: .immediate) { try read(background) }
        }
        if let injected = injectedFinanceContext {
            return try read(injected)
        }
        return try await CoreDataStack.shared.performBackgroundTask { context in
            try read(context)
        }
    }

    func fetchFinance(
        startDate: Date?,
        endDate: Date,
        asOf: Date,
        budgetKeyword: String?
    ) async throws -> ChatAgentFinanceDataset {
        let isInjected = (injectedFinanceContext != nil)
        let financeRepo = resolveFinanceRepository()
        let prefStore: ReceiptAIUserPreferenceStore? = injectedPreferenceStore ?? (isInjected ? nil : ReceiptAIUserPreferenceStore.shared)
        let excludedTransactionIDs = Set(prefStore?.excludedTransactionIDs() ?? [])
        let itemAliases = prefStore?.allAliases() ?? [:]

        // ① 同一窗口、账本没变：直接复用上一次读到的结果（同一轮里多次查账、连续追问都走这里）
        if let cached = financeDatasetCache,
           let reused = reusableDataset(
            from: cached, startDate: startDate, endDate: endDate, asOf: asOf,
            excludedTransactionIDs: excludedTransactionIDs, itemAliases: itemAliases, repo: financeRepo
           ) {
            financeDatasetCacheHits += 1
            let accounts = financeRepo.getAccounts(includeArchived: false)
            let budget = isInjected ? nil : await Self.resolveBudgetSummary(accounts: accounts, keyword: budgetKeyword)
            return reused.withBudgetSummary(budget)
        }

        // ② 参考数据：与窗口无关的轻量读取
        let reference = try await loadFinanceReferenceData(isInjected: isInjected, financeRepo: financeRepo, asOf: asOf)

        // ③ 流水读取：明细快照与金额核算的事实快照出自同一次读取；退款按窗口内的原单走索引，不扫描全账本
        let projectNames = reference.projectNameByID
        let parentNames = reference.parentCategoryNames
        let rows = try await readFinanceRows { context in
            try ChatAgentFinanceRowReader.readWindow(
                context: context, startDate: startDate, endDate: endDate, asOf: asOf,
                excludedTransactionIDs: excludedTransactionIDs, projectNameByID: projectNames, parentCategoryNames: parentNames
            )
        }

        var dataset = ChatAgentFinanceDataset(
            transactions: rows.transactions,
            accounts: reference.accountSnapshots,
            projects: reference.projectSnapshots,
            objectTagNames: reference.objectTagNames,
            budgetSummary: nil,
            categoryNamesByID: reference.categoryNamesByID,
            itemAliases: itemAliases,
            excludedReceiptCount: rows.excludedReceiptCount,
            financeFacts: rows.financeFacts
        )
        if rows.transactions.count <= Self.financeDatasetCacheRowLimit {
            financeDatasetCache = FinanceDatasetCache(
                startDate: startDate, endDate: endDate, asOf: asOf,
                excludedTransactionIDs: excludedTransactionIDs, itemAliases: itemAliases,
                revision: FinanceLedgerRevisionTracker.shared.current, dataset: dataset
            )
        } else {
            financeDatasetCache = nil
        }

        let budget = isInjected ? nil : await Self.resolveBudgetSummary(accounts: reference.accounts, keyword: budgetKeyword)
        dataset = dataset.withBudgetSummary(budget)
        return dataset
    }

    /// 指定单笔：只读这一笔（及其退款、小票明细），不扫描全账本
    func fetchFinanceTransaction(id: UUID, asOf: Date) async throws -> ChatAgentFinanceDataset {
        let isInjected = (injectedFinanceContext != nil)
        let financeRepo = resolveFinanceRepository()
        let prefStore: ReceiptAIUserPreferenceStore? = injectedPreferenceStore ?? (isInjected ? nil : ReceiptAIUserPreferenceStore.shared)
        let excludedTransactionIDs = Set(prefStore?.excludedTransactionIDs() ?? [])
        let itemAliases = prefStore?.allAliases() ?? [:]
        let reference = try await loadFinanceReferenceData(isInjected: isInjected, financeRepo: financeRepo, asOf: asOf)

        let projectNames = reference.projectNameByID
        let parentNames = reference.parentCategoryNames
        let rows = try await readFinanceRows { context in
            try ChatAgentFinanceRowReader.readTransaction(
                context: context, id: id, asOf: asOf,
                excludedTransactionIDs: excludedTransactionIDs, projectNameByID: projectNames, parentCategoryNames: parentNames
            )
        }
        return ChatAgentFinanceDataset(
            transactions: rows.transactions,
            accounts: reference.accountSnapshots,
            projects: reference.projectSnapshots,
            objectTagNames: reference.objectTagNames,
            budgetSummary: nil,
            categoryNamesByID: reference.categoryNamesByID,
            itemAliases: itemAliases,
            excludedReceiptCount: rows.excludedReceiptCount,
            financeFacts: rows.financeFacts
        )
    }

    @MainActor
    func fetchAIVisibleThoughts() async -> [ChatAgentThoughtSnapshot] {
        let thoughtRepo = ThoughtRepository()
        let allThoughts = (try? thoughtRepo.fetchAll()) ?? []
        // 严守隐私边界：双重守卫（tagAssignments 排除标签 + organizedStatus 排除态），严禁泄露私密想法
        let visibleThoughts = ThoughtAIAudience.aiVisibleOnly(allThoughts).filter {
            $0.organizedStatus != ThoughtAIClassificationPolicy.excludedStatus
        }

        return visibleThoughts.map { thought in
            let activeTagNames: [String] = ((thought.tagAssignments as? Set<ThoughtTagAssignment>) ?? [])
                .filter { $0.rejectedAt == nil && $0.tag?.excludeFromAI != true }
                .compactMap { $0.tag?.name }
            let mirrorTagNames: [String] = ((thought.tags as? Set<ThoughtTag>) ?? [])
                .filter { !$0.excludeFromAI }
                .map(\.name)
            let mergedTags = Array(Set(activeTagNames + mirrorTagNames)).sorted()

            let linkedTopics: [String] = ((thought.topicLinks as? Set<ThoughtTopicLink>) ?? [])
                .compactMap { $0.topic?.title }
            let directTopics: [String] = ((thought.topics as? Set<Topic>) ?? [])
                .map(\.title)
            let mergedTopics = Array(Set(linkedTopics + directTopics)).sorted()

            return ChatAgentThoughtSnapshot(
                id: thought.id,
                createdAt: thought.createdAt,
                content: thought.content,
                mood: thought.mood,
                tags: mergedTags,
                topics: mergedTopics
            )
        }
    }

    @MainActor
    func fetchAnniversaries(now: Date) async -> [ChatAgentAnniversarySnapshot] {
        let repo = AnniversaryRepository.shared
        repo.loadActiveAnniversaries()
        let calendar = Calendar.current

        return repo.allAnniversaries(includeArchived: false, includeDeleted: false).map { ann in
            let typeLabel: String = {
                switch ann.anniversaryType {
                case .birthday: return "生日"
                case .anniversary: return "纪念日"
                case .countdown: return "倒数日"
                case .milestone: return "里程碑"
                }
            }()
            return ChatAgentAnniversarySnapshot(
                id: ann.id,
                title: ann.title,
                typeLabel: typeLabel,
                originalDate: ann.date,
                originalYear: calendar.component(.year, from: ann.date),
                anniversaryNumber: ann.anniversaryNumber,
                nextOccurrenceDate: ann.nextOccurrenceDate(reference: now),
                daysFromToday: ann.daysFromToday(reference: now),
                repeatYearly: ann.repeatYearly,
                isLunar: ann.isLunar,
                note: ann.note,
                reminderEnabled: ann.reminderEnabled,
                lunarDateText: ann.isLunar ? ChineseLunarCalendar.lunarDateText(of: ann.date) : nil
            )
        }
    }

    @MainActor
    func fetchFocusSessions(startDate: Date?, endDate: Date) async -> [ChatAgentFocusSnapshot] {
        let snapshots = (try? FocusSessionRepository.shared.allSnapshots()) ?? []
        return snapshots
            .filter { snap in
                if let startDate, snap.startedAt < startDate { return false }
                return snap.startedAt <= endDate
            }
            .sorted { $0.startedAt > $1.startedAt }
            .map { snap in
                let kindLabel: String = {
                    switch snap.binding.kind {
                    case .task: return "任务"
                    case .habit: return "习惯"
                    case .none: return "自由专注"
                    }
                }()
                return ChatAgentFocusSnapshot(
                    id: snap.id,
                    startedAt: snap.startedAt,
                    plannedMinutes: max(1, snap.plannedSeconds / 60),
                    spentMinutes: max(0, (snap.spentSeconds + 30) / 60),
                    completed: snap.completed,
                    bindingKind: kindLabel,
                    bindingTitle: snap.binding.title,
                    themeLabel: snap.theme.rawValue
                )
            }
    }

    @MainActor
    func fetchTodayPlan(now: Date, calendar: Calendar) async -> ChatAgentTodayPlanSnapshot {
        let scope = HoloTodayDayScope(referenceTime: now, calendar: calendar, timeZone: calendar.timeZone)
        let repo = HoloTodayPlanRepository(context: CoreDataStack.shared.viewContext)
        let read = repo.currentPlan(scope: scope)

        switch read.state {
        case .active(let payload, _):
            let taskIDs = Set(payload.entries.map(\.taskID) + payload.deferredTaskIDs)
            let stepIDs: Set<UUID> = Set(payload.entries.compactMap { entry in
                if case .existingStep(let stepID, _, _) = entry.goal {
                    return stepID
                }
                return nil
            })
            let facts = repo.facts(taskIDs: taskIDs, stepIDs: stepIDs)
            let mustSet = Set(payload.confirmedMustTaskIDs)

            let focusEntries: [ChatAgentTodayPlanEntrySnapshot] = payload.entries.compactMap { entry in
                guard let taskFact = facts.tasks[entry.taskID], taskFact.visible else { return nil }
                var stepTitle: String? = nil
                var isStepCompleted = taskFact.completed
                if case .existingStep(let stepID, _, _) = entry.goal,
                   let stepFact = facts.steps[stepID] {
                    stepTitle = stepFact.actionText ?? stepFact.doneWhen
                    let stepDone = stepFact.stateRaw.lowercased() == "done" || stepFact.stateRaw.lowercased() == "completed"
                    isStepCompleted = stepDone || taskFact.completed
                }
                return ChatAgentTodayPlanEntrySnapshot(
                    taskTitle: taskFact.title,
                    stepTitle: stepTitle,
                    isCompleted: isStepCompleted,
                    isMust: mustSet.contains(entry.taskID)
                )
            }
            let deferredTitles = payload.deferredTaskIDs.compactMap { facts.tasks[$0]?.title }
            return ChatAgentTodayPlanSnapshot(
                stateLabel: "已规划",
                hasActivePlan: true,
                focusEntries: focusEntries,
                deferredTaskTitles: deferredTitles
            )
        case .noPlan:
            return ChatAgentTodayPlanSnapshot(stateLabel: "今日未单独编排重点清单", hasActivePlan: false, focusEntries: [], deferredTaskTitles: [])
        case .conflict:
            return ChatAgentTodayPlanSnapshot(stateLabel: "今日安排存在多端版本待合并", hasActivePlan: false, focusEntries: [], deferredTaskTitles: [])
        case .syncing:
            return ChatAgentTodayPlanSnapshot(stateLabel: "今日安排同步中", hasActivePlan: false, focusEntries: [], deferredTaskTitles: [])
        case .unavailable:
            return ChatAgentTodayPlanSnapshot(stateLabel: "今日安排暂不可用", hasActivePlan: false, focusEntries: [], deferredTaskTitles: [])
        }
    }

    @MainActor
    func fetchHealth(startDate: Date, endDate: Date, now: Date) async -> ChatAgentHealthSnapshot {
        let calendar = Calendar.current
        let cappedEnd = min(endDate, now)
        let queryStart = min(startDate, cappedEnd)

        // 先拉取本地 AI 可见想法里的情绪记录（iOS 与 macOS 均可用）
        let visibleThoughts = await fetchAIVisibleThoughts()
        let moodThoughts = visibleThoughts.filter {
            $0.createdAt >= queryStart && $0.createdAt <= cappedEnd && ($0.mood?.isEmpty == false)
        }
        var moodDist: [String: Int] = [:]
        for t in moodThoughts {
            if let mood = t.mood {
                moodDist[mood, default: 0] += 1
            }
        }
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "M/d"
        let recentMoods = moodThoughts.prefix(8).map { t in
            ChatAgentMoodRecordSnapshot(
                dateText: dateFmt.string(from: t.createdAt),
                mood: t.mood ?? "",
                snippet: String(t.content.prefix(80))
            )
        }

        // 本地体重习惯历史（写读同源：对话中「记录体重 83kg」写入体重习惯，iOS/macOS 均能读到）
        let manualWeightSamples = Self.fetchLocalWeightHabitSamples(from: queryStart, to: cappedEnd, calendar: calendar)
        let manualLatestWeight = manualWeightSamples.last?.weightKg
        let manualWeightChange: Double? = manualWeightSamples.count >= 2
            ? round((manualWeightSamples.last!.weightKg - manualWeightSamples.first!.weightKg) * 10) / 10
            : nil
        let windowDays = max(1, (calendar.dateComponents([.day], from: calendar.startOfDay(for: queryStart), to: calendar.startOfDay(for: cappedEnd)).day ?? 0) + 1)

        // macOS 或不支持 HealthKit 的设备优雅降级，仍返回本地情绪与体重习惯记录
        #if os(macOS)
        return ChatAgentHealthSnapshot(
            availability: .unavailableOnPlatform,
            message: "当前设备为 macOS，不支持读取 Apple 健康数据；已为你附带本地记录的体重与情绪数据。",
            totalSteps: nil,
            avgDailySteps: nil,
            avgActiveMinutes: nil,
            avgStandHours: nil,
            latestWeightKg: manualLatestWeight,
            latestBodyFatPercent: nil,
            avgRestingHeartRate: nil,
            avgHrvMs: nil,
            bodyLoadSummary: nil,
            bodyLoadPeakWindow: nil,
            bodyLoadCalibration: nil,
            sleepNights: [],
            workouts: [],
            moodDistribution: moodDist,
            recentMoodRecords: recentMoods,
            weightHistory: manualWeightSamples,
            weightChangeKg: manualWeightChange,
            windowDaysCount: windowDays
        )
        #else
        guard HKHealthStore.isHealthDataAvailable() else {
            return ChatAgentHealthSnapshot(
                availability: .unavailableOnPlatform,
                message: "当前设备不支持 Apple 健康数据；已为你附带本地记录的体重与情绪数据。",
                totalSteps: nil,
                avgDailySteps: nil,
                avgActiveMinutes: nil,
                avgStandHours: nil,
                latestWeightKg: manualLatestWeight,
                latestBodyFatPercent: nil,
                avgRestingHeartRate: nil,
                avgHrvMs: nil,
                bodyLoadSummary: nil,
                bodyLoadPeakWindow: nil,
                bodyLoadCalibration: nil,
                sleepNights: [],
                workouts: [],
                moodDistribution: moodDist,
                recentMoodRecords: recentMoods,
                weightHistory: manualWeightSamples,
                weightChangeKg: manualWeightChange,
                windowDaysCount: windowDays
            )
        }

        let healthRepo = HealthRepository.shared
        // 先做一次只读授权状态同步（不弹系统权限窗），避免冷启动直接进对话页时误判未授权
        await healthRepo.checkAuthorizationStatus()
        // 零新增权限：只要当前未获 Apple 健康读取授权（含首次未开启或事后在系统设置撤回），
        // 必须明确返回 .unauthorized，绝不伪装成 status="ok", has_data=false！
        if !healthRepo.isAuthorized {
            let authMsg = healthRepo.hasRequestedPermission
                ? "Apple 健康读取权限当前未开启（可能已在系统设置中关闭），暂无法读取步数、睡眠、运动与心率数据；请在「设置 → 健康」中重新开启授权。"
                : "尚未开启 Apple 健康读取授权，暂无法查看步数、睡眠、运动与心率数据；可在健康页开启授权。"
            return ChatAgentHealthSnapshot(
                availability: .unauthorized,
                message: authMsg,
                totalSteps: nil,
                avgDailySteps: nil,
                avgActiveMinutes: nil,
                avgStandHours: nil,
                latestWeightKg: manualLatestWeight,
                latestBodyFatPercent: nil,
                avgRestingHeartRate: nil,
                avgHrvMs: nil,
                bodyLoadSummary: nil,
                bodyLoadPeakWindow: nil,
                bodyLoadCalibration: nil,
                sleepNights: [],
                workouts: [],
                moodDistribution: moodDist,
                recentMoodRecords: recentMoods,
                weightHistory: manualWeightSamples,
                weightChangeKg: manualWeightChange,
                windowDaysCount: windowDays
            )
        }

        async let stepsTask = healthRepo.fetchStepsRange(from: queryStart, to: cappedEnd)
        async let activeTask = healthRepo.fetchActiveMinutesRange(from: queryStart, to: cappedEnd)
        async let standTask = healthRepo.fetchStandTimeRange(from: queryStart, to: cappedEnd)
        async let sleepOutcomeTask = healthRepo.fetchNightSleepRangeStrict(from: queryStart, to: cappedEnd)
        async let workoutsTask = healthRepo.fetchWorkoutSessionsRange(from: queryStart, to: cappedEnd)
        async let bodyVitalsTask = healthRepo.fetchDailyBodyAndVitalsRange(from: queryStart, to: cappedEnd)

        let steps = await stepsTask.filter { $0.value > 0 }
        let activeMins = await activeTask.filter { $0.value > 0 }
        let standHours = await standTask.filter { $0.value > 0 }
        let sleepOutcome = await sleepOutcomeTask
        let workouts = await workoutsTask
        let bodyVitals = await bodyVitalsTask

        var availability: ChatAgentHealthAvailability = .available
        var boundaryMessage: String? = nil
        var sleepRecords: [HealthNightSleepRecord] = []
        switch sleepOutcome {
        case .value(let records):
            sleepRecords = records
        case .waitingForUnlock:
            availability = .waitingForUnlock
            boundaryMessage = "设备锁屏期间健康数据暂被系统保护，解锁后可读取完整健康记录。"
        case .noData, .unavailable:
            break
        }

        let totalSteps: Int? = steps.isEmpty ? nil : Int(steps.reduce(0.0) { $0 + $1.value }.rounded())
        let avgSteps: Int? = DailyHealthData.averageValue(in: steps).map { Int($0.rounded()) }
        let avgActive: Int? = DailyHealthData.averageValue(in: activeMins).map { Int($0.rounded()) }
        let avgStand: Double? = DailyHealthData.averageValue(in: standHours).map { round($0 * 10) / 10 }

        let isoDayFmt = DateFormatter()
        isoDayFmt.locale = Locale(identifier: "en_US_POSIX")
        isoDayFmt.dateFormat = "yyyy-MM-dd"
        let hkWeightSamples: [ChatAgentWeightSampleSnapshot] = bodyVitals.compactMap { v in
            guard let kg = v.weightKg else { return nil }
            return ChatAgentWeightSampleSnapshot(
                dateText: isoDayFmt.string(from: v.date),
                weightKg: round(kg * 10) / 10,
                source: "Apple 健康"
            )
        }
        // 合并 Apple 健康与本地体重习惯（同日优先保留最新手动/设备值）
        var weightByDay: [String: ChatAgentWeightSampleSnapshot] = [:]
        for sample in hkWeightSamples { weightByDay[sample.dateText] = sample }
        for sample in manualWeightSamples { weightByDay[sample.dateText] = sample }
        let mergedWeights = weightByDay.values.sorted { $0.dateText < $1.dateText }
        let latestWeight = mergedWeights.last?.weightKg
        let weightChange: Double? = mergedWeights.count >= 2
            ? round((mergedWeights.last!.weightKg - mergedWeights.first!.weightKg) * 10) / 10
            : nil
        let latestBodyFat = bodyVitals.reversed().compactMap(\.bodyFatPercent).first.map { round($0 * 10) / 10 }
        let rhrValues = bodyVitals.compactMap(\.restingHeartRate)
        let avgRhr = rhrValues.isEmpty ? nil : round((rhrValues.reduce(0, +) / Double(rhrValues.count)) * 10) / 10
        let hrvValues = bodyVitals.compactMap(\.hrvMs)
        let avgHrv = hrvValues.isEmpty ? nil : round((hrvValues.reduce(0, +) / Double(hrvValues.count)) * 10) / 10

        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm"
        let sleepNights: [ChatAgentSleepNightSnapshot] = sleepRecords
            .sorted { $0.endDate > $1.endDate }
            .compactMap { record in
                guard let main = record.mainSession else { return nil }
                return ChatAgentSleepNightSnapshot(
                    dateText: dateFmt.string(from: record.endDate),
                    asleepHours: round(main.asleepHours * 10) / 10,
                    bedTimeText: timeFmt.string(from: main.start),
                    wakeTimeText: timeFmt.string(from: main.asleepEnd),
                    deepHours: main.stageHours.map { round($0.deep * 10) / 10 },
                    remHours: main.stageHours.map { round($0.rem * 10) / 10 },
                    awakeInterruptions: main.awakeInterruptions
                )
            }
            .prefix(7)
            .map { $0 }

        let workoutSnapshots: [ChatAgentWorkoutSnapshot] = workouts
            .sorted { $0.start > $1.start }
            .prefix(10)
            .map { w in
                let mins = max(1, Int((w.end.timeIntervalSince(w.start) / 60.0).rounded()))
                let distKm = w.distanceMeters.map { round(($0 / 1000.0) * 100) / 100 }
                return ChatAgentWorkoutSnapshot(
                    dateText: dateFmt.string(from: w.start),
                    typeName: w.typeName,
                    durationMinutes: mins,
                    distanceKm: distKm,
                    kilocalories: w.kilocalories.map { Int($0.rounded()) },
                    averageHeartRate: w.averageHeartRate.map { Int($0.rounded()) },
                    sourceName: w.sourceName
                )
            }

        // 身体负荷摘要（锚定查询末日）
        let targetLoadDay = calendar.startOfDay(for: cappedEnd)
        let latestNight = sleepRecords.first { calendar.isDate($0.endDate, inSameDayAs: targetLoadDay) } ?? sleepRecords.last
        let dayWorkouts = workouts.filter { calendar.isDate($0.start, inSameDayAs: targetLoadDay) }
        let vitalsStart = calendar.date(byAdding: .day, value: -29, to: targetLoadDay) ?? targetLoadDay
        let vitals30 = await healthRepo.fetchVitalsRange(from: vitalsStart, to: targetLoadDay)
        let bodyLoad = await healthRepo.fetchBodyLoadSnapshot(
            for: targetLoadDay,
            nightRecord: latestNight,
            workouts: dayWorkouts,
            vitals30Days: vitals30
        )
        let calibration = BodyLoadContextService.loadCalibration(for: targetLoadDay)?.tagRaw

        return ChatAgentHealthSnapshot(
            availability: availability,
            message: boundaryMessage,
            totalSteps: totalSteps,
            avgDailySteps: avgSteps,
            avgActiveMinutes: avgActive,
            avgStandHours: avgStand,
            latestWeightKg: latestWeight,
            latestBodyFatPercent: latestBodyFat,
            avgRestingHeartRate: avgRhr,
            avgHrvMs: avgHrv,
            bodyLoadSummary: bodyLoad.summaryText.isEmpty ? nil : bodyLoad.summaryText,
            bodyLoadPeakWindow: bodyLoad.peakWindowText,
            bodyLoadCalibration: calibration,
            sleepNights: sleepNights,
            workouts: workoutSnapshots,
            moodDistribution: moodDist,
            recentMoodRecords: recentMoods,
            weightHistory: Array(mergedWeights.suffix(14)),
            weightChangeKg: weightChange,
            sleepTotalCountInWindow: sleepRecords.compactMap(\.mainSession).count,
            workoutTotalCountInWindow: workouts.count,
            windowDaysCount: windowDays,
            stepsRecordedDays: steps.count
        )
        #endif
    }

    /// 读取本地体重习惯的历史记录（换算为 kg），实现「对话记体重 → 查健康」写读同源
    @MainActor
    private static func fetchLocalWeightHabitSamples(
        from startDate: Date,
        to endDate: Date,
        calendar: Calendar
    ) -> [ChatAgentWeightSampleSnapshot] {
        let repo = HabitRepository.shared
        repo.setup()
        repo.loadActiveHabits()
        let weightKeywords = ["体重", "體重", "称重", "秤重", "weight"]
        let weightHabits = (repo.activeHabits + repo.pausedHabits).filter { habit in
            guard habit.isNumericType, !habit.isArchived else { return false }
            let lower = habit.name.lowercased()
            return weightKeywords.contains { lower.contains($0) }
        }
        guard !weightHabits.isEmpty else { return [] }
        let isoDayFmt = DateFormatter()
        isoDayFmt.locale = Locale(identifier: "en_US_POSIX")
        isoDayFmt.dateFormat = "yyyy-MM-dd"

        var byDay: [String: (createdAt: Date, kg: Double)] = [:]
        for habit in weightHabits {
            let unitLower = (habit.unit ?? "kg").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let records = repo.records(for: habit, from: startDate, through: endDate)
            for rec in records {
                guard let rawVal = rec.valueDouble, rawVal > 0 else { continue }
                let kg: Double
                if unitLower == "斤" {
                    kg = rawVal / 2.0
                } else if unitLower == "lb" || unitLower == "lbs" || unitLower == "磅" {
                    kg = rawVal * 0.45359237
                } else {
                    kg = rawVal
                }
                let dayKey = isoDayFmt.string(from: rec.attributedDay(dayEndMinutes: habit.dayEndMinutes, calendar: calendar))
                if let existing = byDay[dayKey], existing.createdAt >= rec.createdAt { continue }
                byDay[dayKey] = (rec.createdAt, round(kg * 10) / 10)
            }
        }
        return byDay.keys.sorted().compactMap { key in
            guard let item = byDay[key] else { return nil }
            return ChatAgentWeightSampleSnapshot(dateText: key, weightKg: item.kg, source: "体重记录")
        }
    }

    // MARK: - Helpers

    @MainActor
    private static func resolveBudgetSummary(
        accounts: [Account],
        keyword: String?
    ) async -> ChatAgentBudgetSnapshot? {
        let allBudgets = accounts.flatMap { BudgetRepository.shared.getBudgets(forAccount: $0.id) }
        guard !allBudgets.isEmpty else { return nil }

        let lowerKw = keyword?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let matched: [Budget]
        if !lowerKw.isEmpty {
            let categories = (try? await FinanceRepository.shared.getCategories(by: .expense)) ?? []
            let matchingCatIDs = Set(
                categories
                    .filter { cat in
                        let name = cat.name.lowercased()
                        return name.contains(lowerKw) || lowerKw.contains(name)
                    }
                    .map(\.id)
            )
            matched = allBudgets.filter { budget in
                guard let catId = budget.categoryId else { return false }
                return matchingCatIDs.contains(catId)
            }
        } else {
            matched = allBudgets.filter { $0.categoryId == nil }
        }

        // 复用 BudgetRepository 真实周期口径（含严格结转扣减与当前预算周期已用/剩余），不拿查询窗口支出错减月预算
        let statuses = matched.compactMap { BudgetRepository.shared.computeBudgetStatus(budget: $0) }
        guard !statuses.isEmpty else { return nil }
        let totalLimit = statuses.reduce(0.0) { $0 + NSDecimalNumber(decimal: $1.effectiveAmount).doubleValue }
        let totalSpent = statuses.reduce(0.0) { $0 + NSDecimalNumber(decimal: $1.spentAmount).doubleValue }
        guard totalLimit > 0 else { return nil }
        let remaining = totalLimit - totalSpent
        let ratio = min(1.0, max(0.0, totalSpent / totalLimit))
        let label = !lowerKw.isEmpty ? "「\(keyword!)」分类预算" : "总预算"
        return ChatAgentBudgetSnapshot(limit: totalLimit, remaining: remaining, progressRatio: ratio, label: label)
    }

    @MainActor
    func fetchMatters() async -> [ChatAgentMatterSnapshot] {
        let repo = HoloMatterRepository.shared
        let items = repo.matters(lifecycles: [.active, .completed, .archived])
        return items.map { matter in
            let loops = repo.openLoops(matterID: matter.id, activeOnly: true).map { loop in
                let stateLabel: String
                switch loop.state {
                case .open: stateLabel = "待处理"
                case .waiting: stateLabel = "等待中"
                case .resolved: stateLabel = "已解决"
                case .dismissed: stateLabel = "已忽略"
                }
                return ChatAgentMatterOpenLoopSnapshot(
                    id: loop.id,
                    title: loop.title,
                    stateLabel: stateLabel,
                    isLinkedToTask: loop.linkedTaskID != nil
                )
            }
            let lifecycleLabel: String
            switch matter.lifecycle {
            case .active: lifecycleLabel = "进行中"
            case .completed: lifecycleLabel = "已完成"
            case .archived: lifecycleLabel = "已归档"
            case .candidate: lifecycleLabel = "待确认"
            case .dismissed: lifecycleLabel = "已忽略"
            }
            return ChatAgentMatterSnapshot(
                id: matter.id,
                title: matter.title,
                lifecycleLabel: lifecycleLabel,
                targetDate: matter.targetDate,
                typeLabel: matter.typeLabel,
                activeOpenLoops: loops
            )
        }
    }

    private static func formatCleanNumber(_ value: Double) -> String {
        if value.truncatingRemainder(dividingBy: 1) == 0 {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }

    private static func formatMetricValue(_ value: Double, unit: String) -> String {
        let trimmedUnit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCurrency = trimmedUnit == "¥" || trimmedUnit == "￥" || trimmedUnit == "元"
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = (value.truncatingRemainder(dividingBy: 1) == 0 || (isCurrency && abs(value) >= 1000)) ? 0 : 1
        let numText = formatter.string(from: NSNumber(value: value)) ?? formatCleanNumber(value)
        if isCurrency {
            return "¥\(numText)"
        }
        if trimmedUnit.isEmpty {
            return numText
        }
        let normalizedUnit = trimmedUnit.lowercased() == "kg" ? "kg" : trimmedUnit
        return "\(numText) \(normalizedUnit)"
    }
}

// MARK: - 合成数据的事实派生（仅供单测）

extension ChatAgentFinanceDataset {
    /// 单测/合成数据专用：由快照行的 amount、refundedAmount 与带 refundOfTransactionId 的退款行反推事实行。
    /// 线上路径不走这里——真实账本的金额只能来自 FinanceRepository 的事实读取。
    static func factsDerivedFromSnapshots(_ transactions: [ChatAgentTransactionSnapshot]) -> FinanceFactSnapshot {
        let epoch = Date(timeIntervalSince1970: 0)
        let expensesByID = Dictionary(
            transactions.filter(\.isExpense).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var linkedRefunds: [UUID: [FinanceFactRefund]] = [:]
        for tx in transactions where tx.isRefund {
            guard let originalID = tx.refundOfTransactionId, expensesByID[originalID] != nil else { continue }
            let amount = Decimal(string: String(format: "%.2f", tx.amount)) ?? 0
            // 退款 ID 由原单 ID 确定性派生，保证同一份数据集相等性稳定
            let index = linkedRefunds[originalID]?.count ?? 0
            let suffix = String(format: "%012d", index + 1)
            let syntheticID = UUID(uuidString: String(originalID.uuidString.prefix(19)) + "0000-" + suffix) ?? originalID
            linkedRefunds[originalID, default: []].append(FinanceFactRefund(id: syntheticID, originalID: originalID, amount: amount, date: tx.date))
        }
        var expenses: [FinanceFactExpense] = []
        var incomes: [FinanceFactIncome] = []
        // 快照没有分类 ID，按分类名派生一个确定性 UUID，保证「同分类候选」等按分类的判断能工作
        func syntheticCategoryID(_ name: String) -> UUID {
            var bytes = [UInt8](repeating: 0, count: 16)
            for (index, byte) in Array(name.utf8).enumerated() {
                bytes[index % 16] ^= byte &+ UInt8(index % 251)
            }
            let hex = bytes.map { String(format: "%02x", $0) }.joined()
            let a = hex.prefix(8), b = hex.dropFirst(8).prefix(4), c = hex.dropFirst(12).prefix(4), d = hex.dropFirst(16).prefix(4), e = hex.dropFirst(20)
            return UUID(uuidString: "\(a)-\(b)-\(c)-\(d)-\(e)") ?? UUID()
        }
        for tx in transactions {
            let amount = Decimal(string: String(format: "%.2f", tx.amount)) ?? 0
            if tx.isExpense {
                var refunds = linkedRefunds[tx.id] ?? []
                if refunds.isEmpty, tx.refundedAmount > 0 {
                    let refunded = Decimal(string: String(format: "%.2f", tx.refundedAmount)) ?? 0
                    let syntheticID = UUID(uuidString: String(tx.id.uuidString.prefix(19)) + "0000-000000000001") ?? tx.id
                    refunds = [FinanceFactRefund(id: syntheticID, originalID: tx.id, amount: refunded, date: tx.date)]
                }
                expenses.append(FinanceFactExpense(
                    id: tx.id,
                    date: tx.date,
                    amount: amount,
                    categoryID: syntheticCategoryID(tx.categoryName),
                    categoryName: tx.categoryName,
                    parentCategoryName: tx.parentCategoryName,
                    note: tx.note,
                    remark: tx.remark,
                    accountName: tx.accountName,
                    projectName: tx.projectName,
                    tags: tx.tags,
                    refunds: refunds
                ))
            } else if tx.isIncome {
                incomes.append(FinanceFactIncome(id: tx.id, date: tx.date, amount: amount, categoryID: syntheticCategoryID(tx.categoryName), categoryName: tx.categoryName, note: tx.note, remark: tx.remark, accountName: tx.accountName))
            }
        }
        return FinanceFactSnapshot(expenses: expenses, incomes: incomes, asOf: epoch, generatedAt: epoch)
    }
}

