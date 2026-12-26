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

nonisolated struct ChatAgentFinanceDataset: Sendable, Equatable {
    let transactions: [ChatAgentTransactionSnapshot]
    let accounts: [ChatAgentAccountSnapshot]
    let projects: [ChatAgentFinanceProjectSnapshot]
    let objectTagNames: Set<String>
    let budgetSummary: ChatAgentBudgetSnapshot?
    let categoryNamesByID: [UUID: String]
    let itemAliases: [String: String]
    let excludedReceiptCount: Int

    init(
        transactions: [ChatAgentTransactionSnapshot],
        accounts: [ChatAgentAccountSnapshot],
        projects: [ChatAgentFinanceProjectSnapshot],
        objectTagNames: Set<String>,
        budgetSummary: ChatAgentBudgetSnapshot?,
        categoryNamesByID: [UUID: String] = [:],
        itemAliases: [String: String] = [:],
        excludedReceiptCount: Int = 0
    ) {
        self.transactions = transactions
        self.accounts = accounts
        self.projects = projects
        self.objectTagNames = objectTagNames
        self.budgetSummary = budgetSummary
        self.categoryNamesByID = categoryNamesByID
        self.itemAliases = itemAliases
        self.excludedReceiptCount = excludedReceiptCount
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

    var hasAnyData: Bool {
        totalSteps != nil
            || avgActiveMinutes != nil
            || avgStandHours != nil
            || latestWeightKg != nil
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
    private let injectedPreferenceStore: ReceiptAIUserPreferenceStore?
    @MainActor private var injectedFinanceRepository: FinanceRepository?

    init(
        financeContext: NSManagedObjectContext? = nil,
        preferenceStore: ReceiptAIUserPreferenceStore? = nil
    ) {
        self.injectedFinanceContext = financeContext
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
                recentRecords: recentRecords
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
                if !tasks.isEmpty || !habits.isEmpty {
                    let completedTasks = tasks.filter(\.completed).count
                    let taskRatio = tasks.isEmpty ? nil : Double(completedTasks) / Double(tasks.count)
                    let ratio = taskRatio ?? 0.0
                    progressPercent = Int((min(1.0, max(0.0, ratio)) * 100).rounded())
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
    func fetchFinance(
        startDate: Date?,
        endDate: Date,
        asOf: Date,
        budgetKeyword: String?
    ) async throws -> ChatAgentFinanceDataset {
        let isInjected = (injectedFinanceContext != nil)
        let financeRepo: FinanceRepository
        if let ctx = injectedFinanceContext {
            if let cached = injectedFinanceRepository {
                financeRepo = cached
            } else {
                let created = FinanceRepository(context: ctx)
                injectedFinanceRepository = created
                financeRepo = created
            }
        } else {
            financeRepo = FinanceRepository.shared
            financeRepo.setup()
        }
        let targetContext = injectedFinanceContext ?? financeRepo.context

        // 严格遵守截至当前（asOf）历史事实边界，不纳入未来计划或未到期分期
        let allTransactions = try await financeRepo.getAllTransactions(asOf: asOf, from: startDate)
        let cappedEnd = min(endDate, asOf)
        let eligibleTransactions = allTransactions
            // 严格排除转账两条腿与对账调整（与全 App 收支统计口径一致，不虚增收支）
            .filter { $0.date <= cappedEnd && !$0.isReconciliationAdjustment && !$0.isTransfer }

        // 批量读取购物小账明细、元数据、退款汇总与用户隐私排除/别名偏好（零逐条 N+1，重启后直读 CoreData）
        let prefStore: ReceiptAIUserPreferenceStore? = injectedPreferenceStore ?? (isInjected ? nil : ReceiptAIUserPreferenceStore.shared)
        let excludedTxIDs = prefStore?.excludedTransactionIDs() ?? []
        let itemAliases = prefStore?.allAliases() ?? [:]

        let refundedTotals = (try? await financeRepo.refundedTotalsByOriginal()) ?? [:]
        let expenseTxIDs = eligibleTransactions
            .filter { $0.transactionType == .expense && $0.refundOfTransactionId == nil && !excludedTxIDs.contains($0.id) }
            .map(\.id)
        let lineItemsByTx = TransactionLineItemRepository.fetchItemsByTransaction(for: expenseTxIDs, in: targetContext)
        let receiptMetasByTx = TransactionLineItemRepository.fetchMetasByTransaction(for: expenseTxIDs, in: targetContext)

        let liveCategories = financeRepo.getAllCategoriesSync()
        var categoryNamesByID: [UUID: String] = [:]
        for cat in liveCategories where cat.deletedAt == nil {
            categoryNamesByID[cat.id] = cat.name
        }

        let rawProjects: [FinanceProject] = isInjected ? [] : FinanceProjectRepository.shared.allProjects()
        let projectNameByID: [UUID: String] = Dictionary(rawProjects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })

        var excludedReceiptCount = 0
        let txSnapshots: [ChatAgentTransactionSnapshot] = eligibleTransactions.map { tx in
            let catName = tx.category?.name ?? "其他"
            let parentName = tx.category.flatMap { financeRepo.parentCategoryName(for: $0) }
            let projectName = tx.financeProjectId.flatMap { projectNameByID[$0] }
            let isRefund = tx.refundOfTransactionId != nil
            let isExcludedFromAI = !isRefund && excludedTxIDs.contains(tx.id)
            if isExcludedFromAI { excludedReceiptCount += 1 }
            let refundedAmt = (tx.transactionType == .expense && !isRefund)
                ? NSDecimalNumber(decimal: refundedTotals[tx.id] ?? 0).doubleValue
                : 0
            return ChatAgentTransactionSnapshot(
                id: tx.id,
                date: tx.date,
                isExpense: tx.transactionType == .expense && !isRefund,
                isIncome: tx.transactionType == .income && !isRefund,
                isRefund: isRefund,
                amount: tx.amount.doubleValue,
                categoryName: catName,
                parentCategoryName: parentName,
                note: tx.note,
                remark: tx.remark,
                accountName: tx.account?.name,
                projectName: projectName,
                tags: tx.tags ?? [],
                refundOfTransactionId: tx.refundOfTransactionId,
                refundedAmount: refundedAmt,
                receiptMeta: (isRefund || isExcludedFromAI) ? nil : receiptMetasByTx[tx.id],
                lineItems: (isRefund || isExcludedFromAI) ? [] : (lineItemsByTx[tx.id] ?? []),
                isReceiptExcludedFromAI: isExcludedFromAI
            )
        }

        let accounts = financeRepo.getAccounts(includeArchived: false)
        let accountSnapshots: [ChatAgentAccountSnapshot] = accounts.map { acc in
            let balance = NSDecimalNumber(decimal: financeRepo.getAccountBalance(acc)).doubleValue
            return ChatAgentAccountSnapshot(
                id: acc.id,
                name: acc.name,
                typeLabel: acc.accountType.displayName,
                balance: balance,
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

        let budgetSummary: ChatAgentBudgetSnapshot? = isInjected
            ? nil
            : await Self.resolveBudgetSummary(accounts: accounts, keyword: budgetKeyword)

        return ChatAgentFinanceDataset(
            transactions: txSnapshots,
            accounts: accountSnapshots,
            projects: projectSnapshots,
            objectTagNames: objectTagNames,
            budgetSummary: budgetSummary,
            categoryNamesByID: categoryNamesByID,
            itemAliases: itemAliases,
            excludedReceiptCount: excludedReceiptCount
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

        // macOS 或不支持 HealthKit 的设备优雅降级，仍返回本地情绪记录
        #if os(macOS)
        return ChatAgentHealthSnapshot(
            availability: .unavailableOnPlatform,
            message: "当前设备为 macOS，不支持读取 Apple 健康数据；已为你附带本地记录的情绪数据。",
            totalSteps: nil,
            avgDailySteps: nil,
            avgActiveMinutes: nil,
            avgStandHours: nil,
            latestWeightKg: nil,
            latestBodyFatPercent: nil,
            avgRestingHeartRate: nil,
            avgHrvMs: nil,
            bodyLoadSummary: nil,
            bodyLoadPeakWindow: nil,
            bodyLoadCalibration: nil,
            sleepNights: [],
            workouts: [],
            moodDistribution: moodDist,
            recentMoodRecords: recentMoods
        )
        #else
        guard HKHealthStore.isHealthDataAvailable() else {
            return ChatAgentHealthSnapshot(
                availability: .unavailableOnPlatform,
                message: "当前设备不支持 Apple 健康数据。",
                totalSteps: nil,
                avgDailySteps: nil,
                avgActiveMinutes: nil,
                avgStandHours: nil,
                latestWeightKg: nil,
                latestBodyFatPercent: nil,
                avgRestingHeartRate: nil,
                avgHrvMs: nil,
                bodyLoadSummary: nil,
                bodyLoadPeakWindow: nil,
                bodyLoadCalibration: nil,
                sleepNights: [],
                workouts: [],
                moodDistribution: moodDist,
                recentMoodRecords: recentMoods
            )
        }

        let healthRepo = HealthRepository.shared
        // 先做一次只读授权状态同步（不弹系统权限窗），避免冷启动直接进对话页时误判未授权
        await healthRepo.checkAuthorizationStatus()
        // 零新增权限：仅读取现有已授权的健康数据，不主动弹权限申请
        if !healthRepo.isAuthorized && !healthRepo.hasRequestedPermission {
            return ChatAgentHealthSnapshot(
                availability: .unauthorized,
                message: "尚未开启 Apple 健康读取授权，暂无法查看步数、睡眠、运动与心率数据；可在健康页开启授权。",
                totalSteps: nil,
                avgDailySteps: nil,
                avgActiveMinutes: nil,
                avgStandHours: nil,
                latestWeightKg: nil,
                latestBodyFatPercent: nil,
                avgRestingHeartRate: nil,
                avgHrvMs: nil,
                bodyLoadSummary: nil,
                bodyLoadPeakWindow: nil,
                bodyLoadCalibration: nil,
                sleepNights: [],
                workouts: [],
                moodDistribution: moodDist,
                recentMoodRecords: recentMoods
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

        let latestWeight = bodyVitals.reversed().compactMap(\.weightKg).first.map { round($0 * 10) / 10 }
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
            recentMoodRecords: recentMoods
        )
        #endif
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
