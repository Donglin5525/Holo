//
//  PriorityCalibrationSnapshotBuilder.swift
//  Holo
//
//  言行偏差校准快照聚合器（切入点 1）：
//  - 纯确定性本地计算：汇总进行中目标的停滞天数/推进度，与同期真实花销/财务项目/任务/想法分布
//  - 随云端分析快照上行，供后端 deepReport/factComputator 编入带 F 编号的事实清单
//

import CoreData
import Foundation

struct PriorityCalibrationSnapshot: Encodable, Equatable, Sendable {
    struct GoalActivityRow: Encodable, Equatable, Sendable {
        let title: String
        let domain: String
        let createdDaysAgo: Int
        let stagnantDays: Int
        let progressPercent: Int?
        let linkedTasksDoneInWindow: Int
        let linkedHabitsDaysInWindow: Int
    }

    struct CategorySpendRow: Encodable, Equatable, Sendable {
        let name: String
        let amount: Double
        let count: Int
        let sharePercent: Int
    }

    struct ProjectSpendRow: Encodable, Equatable, Sendable {
        let name: String
        let amount: Double
        let count: Int
    }

    let windowDays: Int
    let activeRecordDays: Int
    let activeGoals: [GoalActivityRow]
    let topExpenseCategories: [CategorySpendRow]
    let topExpenseProjects: [ProjectSpendRow]
    let topCompletedTaskContexts: [String]
    let thoughtCountInWindow: Int
}

enum PriorityCalibrationSnapshotBuilder {

    static func build(
        now: Date = Date(),
        windowDays: Int = 90,
        datasets: [String: HoloCloudAnalysisSnapshotBuilder.Snapshot.Dataset]
    ) async -> PriorityCalibrationSnapshot {
        let activeDays = countActiveRecordDays(datasets: datasets, now: now, windowDays: windowDays)
        return await MainActor.run {
            buildOnMainActor(
                now: now,
                windowDays: windowDays,
                activeRecordDays: activeDays,
                in: CoreDataStack.shared.viewContext
            )
        }
    }

    @MainActor
    static func buildOnMainActor(
        now: Date = Date(),
        windowDays: Int = 90,
        activeRecordDays: Int,
        in context: NSManagedObjectContext,
        calendar: Calendar = .current
    ) -> PriorityCalibrationSnapshot {
        let windowStart = calendar.date(byAdding: .day, value: -windowDays, to: calendar.startOfDay(for: now)) ?? now
        let today = calendar.startOfDay(for: now)

        // 1. 进行中目标 + 停滞天数 + 窗口内推进
        let goalReq = Goal.fetchRequest()
        goalReq.predicate = NSPredicate(
            format: "status == %@ AND deletedAt == nil",
            GoalStatus.active.rawValue
        )
        goalReq.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
        goalReq.fetchLimit = 12
        let goals = DuplicateRowFilter.deduplicatingCopies((try? context.fetch(goalReq)) ?? [])

        let goalRows: [PriorityCalibrationSnapshot.GoalActivityRow] = goals.map { goal in
            let createdDays = max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: goal.createdAt), to: today).day ?? 0)
            let inertia = GoalInertiaEvaluator.evaluate(goal: goal, in: context, now: now, calendar: calendar)
            let stagnantDays = inertia?.stagnantDays ?? createdDays

            let linkedTasksDone = goal.sortedTasks.filter { task in
                guard task.completed, let doneAt = task.completedAt else { return false }
                return doneAt >= windowStart && doneAt <= now
            }.count

            var habitIDs = Set(goal.sortedHabits.map(\.id))
            if goal.metricSourceEnum == .habit, let sourceID = goal.sourceHabitId {
                habitIDs.insert(sourceID)
            }
            let linkedHabitDays: Int = {
                guard !habitIDs.isEmpty else { return 0 }
                let hReq = HabitRecord.fetchRequest()
                hReq.predicate = NSPredicate(
                    format: "habitId IN %@ AND deletedAt == nil AND date >= %@ AND date <= %@ AND (isCompleted == YES OR value != nil)",
                    habitIDs as CVarArg,
                    windowStart as NSDate,
                    now as NSDate
                )
                let rows = (try? context.fetch(hReq)) ?? []
                return Set(rows.map { calendar.startOfDay(for: $0.date) }).count
            }()

            let progressPct: Int? = {
                if goal.isQuantitative, let eval = GoalMetricEvaluator.evaluate(goal: goal) {
                    return Int((min(max(eval.progress, 0), 1) * 100).rounded())
                }
                let tasks = goal.sortedTasks
                guard !tasks.isEmpty else { return nil }
                let done = tasks.filter(\.completed).count
                return Int((Double(done) / Double(tasks.count) * 100).rounded())
            }()

            return PriorityCalibrationSnapshot.GoalActivityRow(
                title: String(goal.title.prefix(40)),
                domain: goal.goalDomain.displayName,
                createdDaysAgo: createdDays,
                stagnantDays: stagnantDays,
                progressPercent: progressPct,
                linkedTasksDoneInWindow: linkedTasksDone,
                linkedHabitsDaysInWindow: linkedHabitDays
            )
        }

        // 2. 窗口内支出分布（按一级/显示分类 + 财务项目）
        let txReq = Transaction.fetchRequest()
        txReq.predicate = NSPredicate(
            format: "deletedAt == nil AND isReconciliationAdjustment == NO AND date >= %@ AND date <= %@",
            windowStart as NSDate,
            now as NSDate
        )
        txReq.relationshipKeyPathsForPrefetching = ["category"]
        let txs = DuplicateRowFilter.deduplicatingCopies((try? context.fetch(txReq)) ?? [])
            .filter { $0.statisticsType == .expense }

        var catAgg: [String: (amount: Double, count: Int)] = [:]
        var projAgg: [UUID: (amount: Double, count: Int)] = [:]
        var totalExpense = 0.0
        for tx in txs {
            let amt = NSDecimalNumber(decimal: tx.statisticsAmount).doubleValue
            guard amt > 0 else { continue }
            totalExpense += amt
            let catName = (tx.category?.isSystem == true ? nil : tx.category?.name) ?? String(localized: "未分类")
            var curCat = catAgg[catName] ?? (0, 0)
            curCat.amount += amt
            curCat.count += 1
            catAgg[catName] = curCat

            if let pid = tx.financeProjectId {
                var curProj = projAgg[pid] ?? (0, 0)
                curProj.amount += amt
                curProj.count += 1
                projAgg[pid] = curProj
            }
        }

        let topCategories: [PriorityCalibrationSnapshot.CategorySpendRow] = catAgg
            .map { key, val in
                let pct = totalExpense > 0 ? Int((val.amount / totalExpense * 100).rounded()) : 0
                return PriorityCalibrationSnapshot.CategorySpendRow(
                    name: String(key.prefix(24)),
                    amount: (val.amount * 100).rounded() / 100,
                    count: val.count,
                    sharePercent: pct
                )
            }
            .sorted { $0.amount > $1.amount }
            .prefix(5)
            .map { $0 }

        var projectNames: [UUID: String] = [:]
        if !projAgg.isEmpty {
            let projReq = FinanceProject.fetchRequest()
            projReq.predicate = NSPredicate(format: "id IN %@", Array(projAgg.keys) as CVarArg)
            for p in (try? context.fetch(projReq)) ?? [] {
                projectNames[p.id] = p.name
            }
        }
        let topProjects: [PriorityCalibrationSnapshot.ProjectSpendRow] = projAgg
            .compactMap { pid, val -> PriorityCalibrationSnapshot.ProjectSpendRow? in
                guard let name = projectNames[pid], !name.isEmpty else { return nil }
                return PriorityCalibrationSnapshot.ProjectSpendRow(
                    name: String(name.prefix(24)),
                    amount: (val.amount * 100).rounded() / 100,
                    count: val.count
                )
            }
            .sorted { $0.amount > $1.amount }
            .prefix(3)
            .map { $0 }

        // 3. 窗口内已完成任务高频归属（清单名/目标名）
        let taskReq = TodoTask.fetchRequest()
        taskReq.predicate = NSPredicate(
            format: "deletedFlag == NO AND archived == NO AND completed == YES AND completedAt >= %@ AND completedAt <= %@",
            windowStart as NSDate,
            now as NSDate
        )
        taskReq.relationshipKeyPathsForPrefetching = ["list", "goal"]
        let completedTasks = (try? context.fetch(taskReq)) ?? []
        var contextCount: [String: Int] = [:]
        for task in completedTasks {
            let label = task.goal?.title ?? task.list?.name ?? String(localized: "日常待办")
            let clean = String(label.prefix(20))
            contextCount[clean, default: 0] += 1
        }
        let topTaskContexts = contextCount
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map { "\($0.key)（\($0.value) 项）" }

        // 4. 窗口内想法条数
        let thoughtReq = Thought.fetchRequest()
        thoughtReq.predicate = NSPredicate(
            format: "isSoftDeleted == NO AND isArchived == NO AND createdAt >= %@ AND createdAt <= %@",
            windowStart as NSDate,
            now as NSDate
        )
        let thoughtCount = (try? context.count(for: thoughtReq)) ?? 0

        return PriorityCalibrationSnapshot(
            windowDays: windowDays,
            activeRecordDays: activeRecordDays,
            activeGoals: goalRows,
            topExpenseCategories: topCategories,
            topExpenseProjects: topProjects,
            topCompletedTaskContexts: topTaskContexts,
            thoughtCountInWindow: thoughtCount
        )
    }

    /// 统计窗口内任一数据域有真实记录的自然日去重数（用于 <14 天稀疏态诚实降级护栏）
    static func countActiveRecordDays(
        datasets: [String: HoloCloudAnalysisSnapshotBuilder.Snapshot.Dataset],
        now: Date,
        windowDays: Int
    ) -> Int {
        let cutoff = Calendar.current.date(byAdding: .day, value: -windowDays, to: now) ?? now
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        var activeDays = Set<String>()
        for (datasetName, dataset) in datasets {
            let requiresPositiveValue = datasetName != "finance.transactions"
            for row in dataset.rows {
                guard case .text(let occurredStr)? = row["occurredAt"], occurredStr.count >= 10 else { continue }
                if let date = isoPlain.date(from: occurredStr) ?? isoFrac.date(from: occurredStr), date < cutoff {
                    continue
                }
                if requiresPositiveValue {
                    guard case .number(let v)? = row["value"], v > 0 else { continue }
                }
                activeDays.insert(String(occurredStr.prefix(10)))
            }
        }
        return activeDays.count
    }
}
