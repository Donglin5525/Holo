//
//  GoalInertiaEvaluator.swift
//  Holo
//
//  目标惯性检测器（纯确定性本地规则，不调 AI、零额度消耗）：
//  - 判断进行中的目标是否已长期停滞（≥ 30 天无推进），同时用户在其他领域依然保持活跃
//  - 避免在用户整体没打开 App 的情况下误报「重心转移」
//

import CoreData
import Foundation

struct GoalInertiaSnapshot: Equatable, Sendable {
    let stagnantDays: Int
    let otherCompletedTasksCount: Int
    let otherThoughtsCount: Int
    let otherTopDomainLabel: String?
    let shouldShowCalibrationCard: Bool
}

enum GoalInertiaEvaluator {

    static let minimumStagnantDays = 30
    static let minimumOtherActivityCount = 3

    /// 纯计算入口（便于单元测试注入时间与活跃度事实）
    static func evaluatePure(
        isActive: Bool,
        lastProgressDate: Date,
        otherCompletedTasksCount: Int,
        otherThoughtsCount: Int,
        otherTopDomainLabel: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> GoalInertiaSnapshot {
        let startDay = calendar.startOfDay(for: lastProgressDate)
        let today = calendar.startOfDay(for: now)
        let stagnantDays = max(0, calendar.dateComponents([.day], from: startDay, to: today).day ?? 0)
        let hasOtherActivity = otherCompletedTasksCount >= minimumOtherActivityCount
            || otherThoughtsCount >= minimumOtherActivityCount
        let shouldShow = isActive && stagnantDays >= minimumStagnantDays && hasOtherActivity

        return GoalInertiaSnapshot(
            stagnantDays: stagnantDays,
            otherCompletedTasksCount: otherCompletedTasksCount,
            otherThoughtsCount: otherThoughtsCount,
            otherTopDomainLabel: otherTopDomainLabel,
            shouldShowCalibrationCard: shouldShow
        )
    }

    @MainActor
    static func evaluate(
        goal: Goal,
        in context: NSManagedObjectContext? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> GoalInertiaSnapshot? {
        guard goal.managedObjectContext != nil, !goal.isDeleted, goal.deletedAt == nil else {
            return nil
        }
        guard goal.goalStatus == .active else {
            return nil
        }
        let resolvedContext = context ?? goal.managedObjectContext ?? CoreDataStack.shared.viewContext

        let lastProgress = latestProgressDate(for: goal, in: resolvedContext, through: now)
        let startDay = calendar.startOfDay(for: lastProgress)
        let today = calendar.startOfDay(for: now)
        let stagnantDays = max(0, calendar.dateComponents([.day], from: startDay, to: today).day ?? 0)

        // 未满 30 天提前短路，避免无谓跨表查询
        guard stagnantDays >= minimumStagnantDays else {
            return GoalInertiaSnapshot(
                stagnantDays: stagnantDays,
                otherCompletedTasksCount: 0,
                otherThoughtsCount: 0,
                otherTopDomainLabel: nil,
                shouldShowCalibrationCard: false
            )
        }

        let windowStart = lastProgress
        let linkedTaskIDs = Set(goal.sortedTasks.map(\.id))
        let otherTasksCount = countOtherCompletedTasks(
            excluding: linkedTaskIDs,
            since: windowStart,
            through: now,
            in: resolvedContext
        )
        let thoughtsCount = countThoughts(since: windowStart, through: now, in: resolvedContext)
        let topLabel = dominantOtherActivityLabel(
            excludingGoal: goal,
            since: windowStart,
            through: now,
            in: resolvedContext
        )

        return evaluatePure(
            isActive: true,
            lastProgressDate: lastProgress,
            otherCompletedTasksCount: otherTasksCount,
            otherThoughtsCount: thoughtsCount,
            otherTopDomainLabel: topLabel,
            now: now,
            calendar: calendar
        )
    }

    // MARK: - 私有查询

    @MainActor
    private static func latestProgressDate(for goal: Goal, in context: NSManagedObjectContext, through now: Date) -> Date {
        var latest = goal.createdAt

        // 1. 关联任务完成时刻
        for task in goal.sortedTasks where task.completed {
            if let doneAt = task.completedAt, doneAt <= now, doneAt > latest {
                latest = doneAt
            }
        }

        // 2. 关联习惯与数据源习惯最新记录
        var habitIDs = Set(goal.sortedHabits.map(\.id))
        if goal.metricSourceEnum == .habit, let sourceHabitID = goal.sourceHabitId {
            habitIDs.insert(sourceHabitID)
        }
        if !habitIDs.isEmpty {
            let req = HabitRecord.fetchRequest()
            req.predicate = NSPredicate(
                format: "habitId IN %@ AND deletedAt == nil AND date <= %@ AND (isCompleted == YES OR value != nil)",
                habitIDs as CVarArg,
                now as NSDate
            )
            req.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            req.fetchLimit = 1
            if let recent = (try? context.fetch(req))?.first, recent.date > latest {
                latest = recent.date
            }
        }

        // 3. 手动指标记录
        if goal.metricSourceEnum == .manual {
            let req = GoalMetricLog.fetchRequest()
            req.predicate = NSPredicate(
                format: "goalId == %@ AND date <= %@",
                goal.id as CVarArg,
                now as NSDate
            )
            req.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            req.fetchLimit = 1
            if let recent = (try? context.fetch(req))?.first, recent.date > latest {
                latest = recent.date
            }
        }

        return min(latest, now)
    }

    private static func countOtherCompletedTasks(
        excluding linkedTaskIDs: Set<UUID>,
        since start: Date,
        through end: Date,
        in context: NSManagedObjectContext
    ) -> Int {
        let req = TodoTask.fetchRequest()
        req.predicate = NSPredicate(
            format: "deletedFlag == NO AND archived == NO AND completed == YES AND completedAt >= %@ AND completedAt <= %@",
            start as NSDate,
            end as NSDate
        )
        let rows = (try? context.fetch(req)) ?? []
        return rows.filter { !linkedTaskIDs.contains($0.id) }.count
    }

    private static func countThoughts(
        since start: Date,
        through end: Date,
        in context: NSManagedObjectContext
    ) -> Int {
        let req = Thought.fetchRequest()
        req.predicate = NSPredicate(
            format: "isSoftDeleted == NO AND isArchived == NO AND createdAt >= %@ AND createdAt <= %@",
            start as NSDate,
            end as NSDate
        )
        return (try? context.count(for: req)) ?? 0
    }

    private static func dominantOtherActivityLabel(
        excludingGoal: Goal,
        since start: Date,
        through end: Date,
        in context: NSManagedObjectContext
    ) -> String? {
        // 优先找同一段时间内高频消费分类或活跃习惯名称（本地安全截断）
        let txReq = Transaction.fetchRequest()
        txReq.predicate = NSPredicate(
            format: "deletedAt == nil AND isReconciliationAdjustment == NO AND type == %@ AND date >= %@ AND date <= %@",
            TransactionType.expense.rawValue,
            start as NSDate,
            end as NSDate
        )
        txReq.relationshipKeyPathsForPrefetching = ["category"]
        let txs = DuplicateRowFilter.deduplicatingCopies((try? context.fetch(txReq)) ?? [])
        var spendByCategory: [String: Decimal] = [:]
        for tx in txs {
            guard let catName = tx.category?.name, !catName.isEmpty, tx.category?.isSystem != true else { continue }
            spendByCategory[catName, default: .zero] += tx.statisticsAmount
        }
        let topCat = spendByCategory
            .filter { $0.value > .zero }
            .max(by: { $0.value < $1.value })?
            .key

        // 同时查看停滞窗口内完成数最多的其他活跃习惯
        var excludedHabitIDs = Set(excludingGoal.sortedHabits.map(\.id))
        if excludingGoal.metricSourceEnum == .habit, let sourceID = excludingGoal.sourceHabitId {
            excludedHabitIDs.insert(sourceID)
        }
        let habitReq = HabitRecord.fetchRequest()
        habitReq.predicate = NSPredicate(
            format: "deletedAt == nil AND date >= %@ AND date <= %@ AND (isCompleted == YES OR value != nil)",
            start as NSDate,
            end as NSDate
        )
        habitReq.relationshipKeyPathsForPrefetching = ["habit"]
        let habitRows = (try? context.fetch(habitReq)) ?? []
        var countByHabit: [String: Int] = [:]
        for row in habitRows {
            guard let habit = row.habit,
                  habit.deletedAt == nil,
                  !habit.isArchived,
                  !excludedHabitIDs.contains(habit.id),
                  habit.goal?.id != excludingGoal.id else { continue }
            countByHabit[habit.name, default: 0] += 1
        }
        let topHabit = countByHabit.max(by: { $0.value < $1.value })?.key

        let candidates = [topHabit, topCat].compactMap { name -> String? in
            guard let name, !name.isEmpty else { return nil }
            return String(name.prefix(12))
        }
        guard !candidates.isEmpty else { return nil }
        return candidates.joined(separator: "、")
    }
}
