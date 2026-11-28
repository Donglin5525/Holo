#if DEBUG && targetEnvironment(simulator)
import CoreData
import Foundation

/// 目标「用起来」首批走查数据（2026-11-27）。仅模拟器 DEBUG + 启动参数 UITEST_SEED_GOAL_PACE 时写入虚构数据。
/// - 验收·体重趋势：24 天 9 条（75.0 → 72.8），不挂任何目标 → 习惯单项页出现「要不要定个目标」
/// - 验收·阅读 + 验收·本月读书 600 分钟：本月日均约 18 分钟，月底读不满 → Today 卡「调整一下」
/// - 验收·交付作品集：只剩一条未完成任务 → 完成时撤回条提示「还没有下一步」
/// 幂等：按名称判重，重复启动不重复写。
@MainActor
enum GoalPaceUITestSeeder {

    static func seedIfNeeded(now: Date = Date()) {
        guard ProcessInfo.processInfo.arguments.contains("UITEST_SEED_GOAL_PACE") else { return }
        let context = HabitRepository.shared.context
        let calendar = Calendar.current
        let day: TimeInterval = 86_400

        if habit(named: "验收·体重趋势", in: context) == nil {
            let weight = Habit.create(in: context, name: "验收·体重趋势", icon: "scalemass", color: "#EA580C",
                                      type: .numeric, unit: "kg", aggregationType: .latest)
            let values = [75.0, 74.8, 74.5, 74.2, 74.0, 73.6, 73.3, 73.0, 72.8]
            for (index, value) in values.enumerated() {
                let row = HabitRecord.createNumeric(in: context, habit: weight, value: value)
                row.date = now.addingTimeInterval(-Double(24 - index * 3) * day - 3_600)
            }
        }

        let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? now
        let reading = habit(named: "验收·阅读", in: context) ?? {
            let item = Habit.create(in: context, name: "验收·阅读", icon: "book", color: "#3B82F6",
                                    type: .numeric, unit: "分钟", aggregationType: .sum)
            var cursor = monthStart.addingTimeInterval(20 * 3_600)
            while cursor < now.addingTimeInterval(-day) {
                let row = HabitRecord.createNumeric(in: context, habit: item, value: 18)
                row.date = cursor
                cursor = cursor.addingTimeInterval(day)
            }
            return item
        }()

        let portfolioTask: TodoTask? = task(titled: "验收·写项目二复盘", in: context) ?? TodoTask.create(in: context, title: "验收·写项目二复盘")
        do {
            try context.save()
            HabitRepository.shared.loadActiveHabits()
        } catch {
            assertionFailure("走查种子保存失败：\(error)")
            return
        }

        let repository = GoalRepository.shared
        repository.loadGoals()
        if !repository.goals.contains(where: { $0.title == "验收·本月读书 600 分钟" }) {
            var draft = GoalQuickDraft.empty(title: "验收·本月读书 600 分钟", domain: .learning,
                                             deadline: calendar.date(byAdding: DateComponents(month: 1, day: -1), to: monthStart))
            draft.goalKind = .cumulative
            draft.metricSource = .habit
            draft.sourceHabitId = reading.id
            draft.metricUnit = "分钟"
            draft.metricTargetValue = 600
            draft.metricStartDate = monthStart
            draft.metricComparison = .reach   // 与新建表单累积型一致（GoalEditForm:237），否则按近 14 天窗口累计
            if let result = try? repository.saveDraft(draft, allowAIContext: false, source: "manual") {
                UserDefaults.standard.set(result.goal.id.uuidString, forKey: "holo.today.focusGoalID")
            }
        }
        if !repository.goals.contains(where: { $0.title == "验收·交付作品集" }),
           let result = try? repository.saveDraft(GoalQuickDraft.empty(title: "验收·交付作品集", domain: .project, deadline: nil),
                                                  allowAIContext: false, source: "manual"),
           let portfolioTask {
            try? repository.linkTask(portfolioTask, to: result.goal)
        }
        TodoRepository.shared.loadActiveTasks()
        GoalNotificationService.broadcastGoalDataChange()
    }

    private static func habit(named name: String, in context: NSManagedObjectContext) -> Habit? {
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "name == %@ AND deletedAt == nil", name)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    private static func task(titled title: String, in context: NSManagedObjectContext) -> TodoTask? {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(format: "title == %@ AND deletedAt == nil", title)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }
}
#endif
