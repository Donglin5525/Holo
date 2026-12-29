//
//  HoloLifeFeatureDataSource.swift
//  Holo
//
//  Phase 1：七域真实数据源 → HoloLifeFeatureDistiller 适配层。
//
//  铁律：
//  - 只读，不修改任何业务库、不进 CloudKit。
//  - 严格遵守 AI 数据处理授权门（HoloAIDataProcessingConsent.shared.isGranted）。
//  - 金额与原始逐日明细留在本机，只输出脱敏特征包 CrossDomainFeaturePacket。
//

import Foundation
import CoreData

@MainActor
enum HoloLifeFeatureDataSource {

    /// 采集七域近 30~180 天只读数据并蒸馏为紧凑的跨模块特征包（与睡眠/身体负荷/财务标签/任务延期全量同源）。
    /// 未获 AI 数据处理授权时返回 nil。
    static func buildPacket(now: Date = Date()) async -> CrossDomainFeaturePacket? {
        guard HoloAIDataProcessingConsent.shared.isGranted else { return nil }
        let calendar = Calendar.current

        let (finance, financeMacro) = await loadFinanceInputsWithMacro(now: now, calendar: calendar)
        let (sleep, steps, activeMinutes) = await loadHealthInputs(now: now, calendar: calendar)
        let sleepRoutineReview = await loadSleepRoutineReview(now: now, calendar: calendar)
        let bodyLoad = await loadBodyLoadSummary(now: now, calendar: calendar)
        let habits = loadHabitInputs(now: now, calendar: calendar)
        let thoughts = loadThoughtInputs(now: now, calendar: calendar)
        let tasks = loadTaskInputs(now: now, calendar: calendar)
        let goals = loadGoalInputs(now: now)
        let profile = HoloProfileService.shared.loadProfile()
        let confirmedLegacy = await loadConfirmedLegacyMemories(now: now)

        return HoloLifeFeatureDistiller.distill(
            now: now,
            calendar: calendar,
            finance: finance,
            sleep: sleep,
            steps: steps,
            activeMinutes: activeMinutes,
            habits: habits,
            thoughts: thoughts,
            tasks: tasks,
            goals: goals,
            profileMarkdown: profile,
            confirmedLegacyMemories: confirmedLegacy,
            financeMacro: financeMacro,
            sleepRoutineReview: sleepRoutineReview,
            bodyLoad: bodyLoad
        )
    }

    /// 构建供「今天」及跨消费面共用的每日确定性理解快照（含可控消费/习惯节律/活跃短期事件/画像黑名单）。
    /// 仅在本地计算与落盘时不需要远端 AI 授权；云端模型调用仍由调用方严格检查 HoloAIDataProcessingConsent。
    static func buildSharedSnapshot(
        now: Date = Date(),
        storageDirectory: URL? = nil
    ) async -> HoloSharedUnderstandingSnapshot? {
        let calendar = Calendar.current
        let dir = storageDirectory ?? UnderstandingShadowRunner.storageDirectory()

        let finance = await loadFinanceInputs(now: now, calendar: calendar)
        let (sleep, _, _) = await loadHealthInputs(now: now, calendar: calendar)
        let habits = loadHabitInputs(now: now, calendar: calendar)
        let thoughts = loadThoughtInputs(now: now, calendar: calendar)
        let todayTasks = loadOpenTodayTaskPromptItems()
        let portraitStore = PortraitStore.load(directory: dir)
        var ledger = HoloShortTermEventLedger.load(directory: dir, now: now)
        HoloShortTermEventIngestor.syncRecentThoughts(thoughts, into: &ledger, now: now)
        try? ledger.save(to: dir)

        return HoloSharedUnderstandingSnapshotBuilder.build(
            now: now,
            calendar: calendar,
            finance: finance,
            sleep: sleep,
            habits: habits,
            ledger: ledger,
            portraitStore: portraitStore,
            tasks: todayTasks
        )
    }

    private static func loadOpenTodayTaskPromptItems() -> [TodayTaskPromptItem] {
        let todoRepo = TodoRepository.shared
        let overdue = todoRepo.getOverdueTasks()
        let dueToday = todoRepo.getDueTodayTasks()
        var seen = Set<UUID>()
        var items: [TodayTaskPromptItem] = []

        func appendTasks(_ list: [TodoTask], isOverdue: Bool) {
            for task in DuplicateRowFilter.deduplicatingCopies(list) {
                guard !task.completed, task.deletedAt == nil, !task.archived else { continue }
                guard seen.insert(task.id).inserted else { continue }
                let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                items.append(TodayTaskPromptItem(
                    taskID: task.id.uuidString,
                    title: String(title.prefix(40)),
                    isOverdue: isOverdue
                ))
                if items.count >= 5 { break }
            }
        }

        appendTasks(overdue, isOverdue: true)
        if items.count < 5 {
            appendTasks(dueToday, isOverdue: false)
        }
        return items
    }

    /// 导出特征包 JSON（供调试或 Phase 2 盲测核验使用），并落盘到本机影子目录。
    static func exportLatestPacketJSON(now: Date = Date()) async -> String? {
        guard let packet = await buildPacket(now: now),
              let json = packet.encodeCompactJSON() else {
            return nil
        }
        let dir = UnderstandingShadowRunner.storageDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("feature_packet_latest.json")
        try? json.data(using: .utf8)?.write(to: fileURL, options: .atomic)
        NSLog("[HoloLifeFeatureDataSource] 特征包已蒸馏: ~%d tokens, 财务概念=%d, 异常=%d",
              packet.estimatedTokens,
              packet.finance.recurringConcepts.count,
              packet.anomalies.count)
        return json
    }

    // MARK: - 1. 财务（近 180 天，覆盖低频周期消费如猫粮）

    private static func loadFinanceInputs(now: Date, calendar: Calendar) async -> [FinanceFeatureInput] {
        await loadFinanceInputsWithMacro(now: now, calendar: calendar).0
    }

    private static func loadFinanceInputsWithMacro(
        now: Date,
        calendar: Calendar
    ) async -> ([FinanceFeatureInput], FinanceMacroInput) {
        guard let windowStart = calendar.date(
            byAdding: .day,
            value: -HoloLifeFeatureDistiller.financeWindowDays,
            to: now
        ) else { return ([], FinanceMacroInput()) }

        let repository = FinanceRepository.shared
        // 退款读不到就不给财务特征输入：全额退掉的支出会被当成消费行为，宁可这一轮没有财务特征
        guard let transactions = try? await repository.getStatisticsTransactions(from: windowStart, to: now),
              let refundedTotals = try? await repository.refundedTotalsByOriginal() else {
            return ([], FinanceMacroInput())
        }

        let context = CoreDataStack.shared.viewContext
        var recurringProjectIDs = Set<UUID>()
        context.performAndWait {
            let req = NSFetchRequest<SpendingProject>(entityName: "SpendingProject")
            if let projects = try? context.fetch(req) {
                recurringProjectIDs = Set(projects.filter(\.isRecurring).map(\.id))
            }
        }

        let items: [FinanceFeatureInput] = transactions.compactMap { tx in
            if tx.transactionType == .income {
                return FinanceFeatureInput(
                    id: tx.id.uuidString,
                    note: tx.note?.trimmingCharacters(in: .whitespacesAndNewlines),
                    categoryName: tx.category.map { repository.resolveCategoryNames(from: $0).primary },
                    occurredAt: tx.date,
                    isMidnightDefault: false,
                    amount: NSDecimalNumber(decimal: tx.amountAsDecimal).doubleValue,
                    isFixedOrRecurring: false,
                    tags: tx.tags ?? [],
                    isIncome: true
                )
            }
            guard tx.transactionType == .expense, !tx.isRefund,
                  // 全额退掉的支出不算消费行为
                  RefundNetting.isStillConsumption(gross: tx.amountAsDecimal, refunded: refundedTotals[tx.id] ?? 0)
            else { return nil }
            let note = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines)
            let categoryName: String? = tx.category.map { cat in
                let names = repository.resolveCategoryNames(from: cat)
                return names.sub ?? names.primary
            }
            let comps = calendar.dateComponents([.hour, .minute, .second], from: tx.date)
            let isMidnight = (comps.hour == 0 && comps.minute == 0 && comps.second == 0)
            let isRecurringProject = tx.spendingProjectId.map { recurringProjectIDs.contains($0) } ?? false
            let isFixed = tx.isInstallment
                || tx.remark == FinanceTransactionOccurrencePolicy.recurringRemark
                || isRecurringProject
            return FinanceFeatureInput(
                id: tx.id.uuidString,
                note: (note?.isEmpty == true) ? nil : note,
                categoryName: categoryName,
                occurredAt: tx.date,
                isMidnightDefault: isMidnight,
                amount: NSDecimalNumber(decimal: tx.amountAsDecimal).doubleValue,
                isFixedOrRecurring: isFixed,
                tags: tx.tags ?? [],
                isIncome: false
            )
        }

        // 近 30 天 vs 前 30 天可控支出变化率
        let cutoff30 = now.addingTimeInterval(-30 * 86_400)
        let cutoff60 = now.addingTimeInterval(-60 * 86_400)
        let expenses = items.filter { !$0.isIncome }
        let rigidity = HoloExpenseRigidityClassifier.classify(expenses, now: now, calendar: calendar)
        var recent30Sum = 0.0
        var prior30Sum = 0.0
        for item in expenses where rigidity[item.id] == .discretionary {
            let amt = item.amount ?? 0
            if item.occurredAt >= cutoff30 {
                recent30Sum += amt
            } else if item.occurredAt >= cutoff60 {
                prior30Sum += amt
            }
        }
        let changePct: Int? = prior30Sum >= 100
            ? Int((((recent30Sum - prior30Sum) / prior30Sum) * 100).rounded())
            : nil

        let overBudgetCategories = BudgetRepository.shared
            .computeMonthlyCategoryBudgetOverviews(accountId: nil)
            .filter { $0.progress >= 1.0 && !$0.categoryName.isEmpty && $0.categoryName != "未知分类" }
            .prefix(5)
            .map(\.categoryName)

        return (items, FinanceMacroInput(
            overBudgetCategories: Array(overBudgetCategories),
            recent30dExpenseChangePct: changePct
        ))
    }

    // MARK: - 2. 健康（近 60 天：睡眠明细 + 步数 + 活动分钟数）

    private static func loadHealthInputs(
        now: Date,
        calendar: Calendar
    ) async -> ([HealthSleepFeatureInput], [HealthDailyMetricInput], [HealthDailyMetricInput]) {
        guard let windowStart = calendar.date(
            byAdding: .day,
            value: -HoloLifeFeatureDistiller.healthBaselineDays,
            to: now
        ) else { return ([], [], []) }

        let repo = HealthRepository.shared
        async let sleepDetails = repo.fetchSleepDetailRange(from: windowStart, to: now)
        async let stepsRange = repo.fetchStepsRange(from: windowStart, to: now)
        async let activeRange = repo.fetchActiveMinutesRange(from: windowStart, to: now)

        let (rawSleep, rawSteps, rawActive) = await (sleepDetails, stepsRange, activeRange)

        let sleepInputs = rawSleep.map { detail in
            HealthSleepFeatureInput(
                wakeDate: detail.date,
                totalHours: detail.totalHours,
                bedtime: detail.bedtime,
                wakeTime: detail.wakeTime
            )
        }
        let stepInputs = rawSteps.map { HealthDailyMetricInput(date: $0.date, value: $0.value) }
        let activeInputs = rawActive.map { HealthDailyMetricInput(date: $0.date, value: $0.value) }

        return (sleepInputs, stepInputs, activeInputs)
    }

    /// 与健康/睡眠模块 100% 同源的作息回顾（按晚主睡眠 + 14 天中位数 vs 28 天个人基线 + 适应性阈值 + 区分工作日/周末）。
    private static func loadSleepRoutineReview(
        now: Date,
        calendar: Calendar
    ) async -> SleepRoutineReviewInput? {
        #if targetEnvironment(simulator)
        return nil
        #else
        let repo = HealthRepository.shared
        guard repo.hasRequestedPermission || repo.isAuthorized else { return nil }
        let today = calendar.startOfDay(for: now)
        let span = HealthRoutineReviewAnalyzer.referenceDays + HealthRoutineReviewAnalyzer.recentDays - 1
        guard let windowStart = calendar.date(byAdding: .day, value: -span, to: today) else { return nil }
        switch await repo.fetchNightSleepRangeStrict(from: windowStart, to: today) {
        case .value(let records):
            let nights = records.compactMap { record -> (Date, HealthNightSession)? in
                guard let main = record.mainSession else { return nil }
                return (record.endDate, main)
            }
            guard !nights.isEmpty else { return nil }
            let review = HealthRoutineReviewAnalyzer.analyze(nights: nights, today: today, calendar: calendar)
            func formatClock(_ clock: HealthClockMinute?) -> String? {
                guard let c = clock else { return nil }
                return String(format: "%02d:%02d", c.minutes / 60, c.minutes % 60)
            }
            return SleepRoutineReviewInput(
                recentNightsTotal: review.recentNightsTotal,
                durationMedianHours: review.durationMedianHours,
                typicalOnsetHHMM: formatClock(review.onsetSummary.typical),
                typicalWakeHHMM: formatClock(review.recordEndSummary.typical),
                changes: review.changes.map { change in
                    SleepRoutineReviewInput.Change(
                        metric: change.metric.rawValue,
                        deltaMinutes: Int(change.deltaMinutes.rounded()),
                        recentMedian: change.recentMedian,
                        referenceMedian: change.referenceMedian,
                        sustained: change.sustained
                    )
                }
            )
        case .noData, .waitingForUnlock, .unavailable:
            return nil
        }
        #endif
    }

    /// 身体负荷 2.0 摘要 + 近 7 天用户体感校准标签。
    private static func loadBodyLoadSummary(
        now: Date,
        calendar: Calendar
    ) async -> BodyLoadFeatureSummary? {
        #if targetEnvironment(simulator)
        return nil
        #else
        let repo = HealthRepository.shared
        guard repo.hasRequestedPermission || repo.isAuthorized else { return nil }
        let dayStart = calendar.startOfDay(for: now)
        let vitalsStart = calendar.date(byAdding: .day, value: -(HealthThresholds.vitalsWindowDays + 14), to: dayStart) ?? dayStart
        async let vitals = repo.fetchVitalsRange(from: vitalsStart, to: dayStart)
        async let dayData = repo.fetchDayData(for: now)
        async let nightOutcome = repo.fetchNightSleepStrict(forEndDay: now)

        let (v, d, n) = await (vitals, dayData, nightOutcome)
        let resolvedNight: HealthNightSleepRecord? = {
            if case .value(let r) = n { return r }
            return nil
        }()
        let snapshot = await repo.fetchBodyLoadSnapshot(
            for: now,
            nightRecord: resolvedNight,
            workouts: d.workoutSessions,
            vitals30Days: v
        )
        guard let tier = snapshot.phase.readyTier else { return nil }

        // 收集近 7 天用户的体感校准标签
        var calibrations: [String] = []
        for offset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: dayStart),
                  let rec = BodyLoadContextService.loadCalibration(for: day),
                  let tag = rec.tag else { continue }
            if !calibrations.contains(tag.title) {
                calibrations.append(tag.title)
            }
        }
        return BodyLoadFeatureSummary(
            tier: tier.rawValue,
            morningRecovery: snapshot.morningRecovery.rawValue,
            recentCalibrations: Array(calibrations.prefix(3))
        )
        #endif
    }

    // MARK: - 3. 习惯（近 90 天，含数值型习惯 valueDouble 与 unit）

    private static func loadHabitInputs(now: Date, calendar: Calendar) -> [HabitFeatureInput] {
        guard let windowStart = calendar.date(byAdding: .day, value: -90, to: now) else { return [] }
        let context = CoreDataStack.shared.viewContext
        var result: [HabitFeatureInput] = []
        context.performAndWait {
            let habitsReq = Habit.fetchRequest()
            habitsReq.predicate = NSPredicate(format: "isArchived == NO AND deletedAt == nil")
            let habits = (try? context.fetch(habitsReq)) ?? []
            var habitByID: [UUID: Habit] = [:]
            for habit in habits {
                habitByID[habit.id] = habit
            }

            let recordsReq = HabitRecord.fetchRequest()
            recordsReq.predicate = NSPredicate(format: "date >= %@", windowStart as NSDate)
            // 按时间倒序取最新 2500 条，避免重度用户截断掉最近几天的记录
            recordsReq.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            recordsReq.fetchLimit = 2500

            var seenHabitIDs = Set<UUID>()
            for record in ((try? context.fetch(recordsReq)) ?? []).reversed() {
                guard let habit = habitByID[record.habitId] else { continue }
                let name = habit.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                seenHabitIDs.insert(record.habitId)
                result.append(HabitFeatureInput(
                    habitID: record.habitId.uuidString,
                    habitName: name,
                    isNumeric: habit.type == HabitType.numeric.rawValue,
                    unit: habit.unit,
                    isPaused: habit.isPaused,
                    date: record.date,
                    isCompleted: record.isCompleted,
                    numericValue: record.valueDouble,
                    createdAt: record.createdAt,
                    isRetroactive: record.isRetroactive,
                    isBadHabit: habit.isBadHabit,
                    frequencyRaw: habit.frequency,
                    targetValue: habit.targetValue?.doubleValue,
                    targetCount: habit.targetCount?.intValue,
                    aggregationTypeRaw: habit.aggregationType
                ))
            }

            // 第 1 天尚无任何打卡记录的活跃习惯也须保留元数据进入今天节律，避免新用户空白
            for habit in habits where !habit.isPaused && !seenHabitIDs.contains(habit.id) {
                let name = habit.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                result.append(HabitFeatureInput(
                    habitID: habit.id.uuidString,
                    habitName: name,
                    isNumeric: habit.type == HabitType.numeric.rawValue,
                    unit: habit.unit,
                    isPaused: habit.isPaused,
                    date: .distantPast,
                    isCompleted: false,
                    numericValue: nil,
                    createdAt: nil,
                    isRetroactive: false,
                    isBadHabit: habit.isBadHabit,
                    frequencyRaw: habit.frequency,
                    targetValue: habit.targetValue?.doubleValue,
                    targetCount: habit.targetCount?.intValue,
                    aggregationTypeRaw: habit.aggregationType
                ))
            }
        }
        return result
    }

    // MARK: - 4. 想法（近 30 天，过滤「不参与 AI」标签）

    private static func loadThoughtInputs(now: Date, calendar: Calendar) -> [ThoughtFeatureInput] {
        guard let windowStart = calendar.date(byAdding: .day, value: -30, to: now) else { return [] }
        let all = (try? ThoughtRepository().fetchAll(limit: 200)) ?? []
        let visible = ThoughtAIAudience.aiVisibleOnly(all)
        return visible.compactMap { thought in
            let created = thought.createdAt
            guard created >= windowStart else { return nil }
            let text = thought.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return ThoughtFeatureInput(id: thought.id.uuidString, text: text, createdAt: created)
        }
    }

    // MARK: - 5. 任务（近 30 天未删待办标题）

    private static func loadTaskInputs(now: Date, calendar: Calendar) -> [TaskFeatureInput] {
        guard let windowStart = calendar.date(byAdding: .day, value: -30, to: now) else { return [] }
        let context = CoreDataStack.shared.viewContext
        var result: [TaskFeatureInput] = []
        context.performAndWait {
            let req = TodoTask.fetchRequest()
            req.predicate = NSPredicate(
                format: "deletedFlag == NO AND deletedAt == nil AND updatedAt >= %@",
                windowStart as NSDate
            )
            req.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
            req.fetchLimit = 100
            for task in (try? context.fetch(req)) ?? [] {
                result.append(TaskFeatureInput(
                    title: task.title,
                    isCompleted: task.completed,
                    updatedAt: task.updatedAt,
                    dueDate: task.dueDate,
                    completedAt: task.completedAt,
                    postponedCount: Int(task.postponedCount),
                    listName: task.list?.name
                ))
            }
        }
        return result
    }

    // MARK: - 6. 目标（活跃且允许 AI 上下文的目标，附带推进进度与截止时间）

    private static func loadGoalInputs(now: Date) -> [GoalFeatureInput] {
        let context = CoreDataStack.shared.viewContext
        var result: [GoalFeatureInput] = []
        context.performAndWait {
            let req = NSFetchRequest<Goal>(entityName: "Goal")
            req.predicate = NSPredicate(format: "status == %@ AND allowAIContext == YES", "active")
            req.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
            req.fetchLimit = 12
            for goal in (try? context.fetch(req)) ?? [] {
                let daysSinceUpdate = max(0, Int(now.timeIntervalSince(goal.updatedAt) / 86_400))
                let deadlineDaysLeft: Int? = goal.deadline.map {
                    Int($0.timeIntervalSince(now) / 86_400)
                }
                var progressPercent: Int? = nil
                if let taskSet = goal.tasks as? Set<TodoTask> {
                    let validTasks = taskSet.filter { !$0.deletedFlag && $0.deletedAt == nil }
                    if !validTasks.isEmpty {
                        let done = validTasks.filter(\.completed).count
                        progressPercent = Int((Double(done) / Double(validTasks.count) * 100).rounded())
                    }
                }
                result.append(GoalFeatureInput(
                    title: goal.title,
                    status: goal.status,
                    desiredOutcome: goal.desiredOutcome,
                    progressPercent: progressPercent,
                    daysSinceUpdate: daysSinceUpdate,
                    deadlineDaysLeft: deadlineDaysLeft
                ))
            }
        }
        return result
    }

    // MARK: - 7. 既有用户已确认旧记忆（B 方案：保留并作为原料融入新版五维度画像，自动排除浅层算术模板）

    private static func loadConfirmedLegacyMemories(now: Date) async -> [String] {
        guard let repository = try? await HoloMemoryRuntime.shared.repository(),
              let resolved = try? await repository.resolvedKnowledgeAll(now: now) else {
            return []
        }
        return resolved
            .filter { $0.decision == .confirmedValid }
            .sorted { $0.lastUpdatedAt > $1.lastUpdatedAt }
            .map(\.displayText)
            .filter { !HoloLifeFeatureDistiller.isLegacyShallowTemplate($0) }
    }
}
