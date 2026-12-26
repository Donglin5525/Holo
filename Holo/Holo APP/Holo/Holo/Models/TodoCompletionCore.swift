//
//  TodoCompletionCore.swift
//  Holo
//
//  待办完成语义的纯 Core Data 核心：只做数据库读写，不含通知调度等设备侧副作用。
//  App 内 TodoRepository 与桌面小组件的交互意图共用同一份语义，防止两套规则漂移。
//  副作用（提醒重排、列表刷新、变更广播）由调用方（App 侧仓库）负责；
//  完成与取消完成会把「需要取消提醒的那一条任务」交出去，调用方不接就会出现
//  「到点提醒照响、点进去提示任务不存在」。
//  「是不是重复任务」的分流只写在这里（2026-12-22 审计 H-007）：调用方只管调
//  complete / uncomplete / toggle，不各自判断 repeatRule——此前判断散在调用方，
//  对话卡片、目标详情、语音等 7 个入口漏判，重复任务完成一次就断掉。
//

import Foundation
import CoreData

enum TodoCompletionCore {

    /// 切换完成状态的结果：方向，以及需要调用方取消提醒的那一条任务
    enum ToggleOutcome {
        /// 已完成。被完成的那条任务自己的提醒要取消；`next` 是生成的下一期
        /// （非重复任务 / 已达结束条件时为 nil）
        case completed(next: TodoTask?)
        /// 已取消完成。`removedNext` 是被收回的下一期（它的提醒要取消）；没有可收回的下一期时为 nil
        case uncompleted(removedNext: UUID?)
    }

    // MARK: - 写操作（统一入口）

    /// 切换任务完成状态：未完成 → 完成（重复任务生成下一期）；已完成 → 取消完成（重复任务收回下一期）
    /// - Returns: 切换结果，带着需要取消提醒的任务
    static func toggle(
        _ task: TodoTask,
        in context: NSManagedObjectContext,
        sourceSurface: String = "unspecified"
    ) throws -> ToggleOutcome {
        if task.completed {
            let removedNext = try uncomplete(task, in: context)
            return .uncompleted(removedNext: removedNext)
        }
        let next = try complete(task, in: context, sourceSurface: sourceSurface)
        return .completed(next: next)
    }

    /// 完成任务（统一入口）。重复任务生成下一期，普通任务直接完成；已完成的任务不重复动作。
    /// - Parameter sourceSurface: 完成来源（App/Widget/通知各自传值）
    /// - Returns: 生成的下一期；非重复任务 / 已达结束条件 / 任务本已完成时为 nil
    @discardableResult
    static func complete(
        _ task: TodoTask,
        in context: NSManagedObjectContext,
        sourceSurface: String = "unspecified",
        now: Date = Date()
    ) throws -> TodoTask? {
        guard !task.completed else { return nil }
        guard let rule = task.repeatRule else {
            try markCompleted(task, in: context, now: now)
            return nil
        }
        return try completeRepeating(task, rule: rule, in: context, now: now)
    }

    /// 取消完成任务（统一入口）。重复任务把规则收回本期，并删除完成时生成、此后没被动过的下一期，
    /// 回到完成之前的状态——否则列表里会多出一条同名任务（2026-12-22 审计 H-028）。
    /// - Returns: 被删除的下一期的 id（供调用方取消其提醒）；没有可收回的下一期时为 nil
    @discardableResult
    static func uncomplete(_ task: TodoTask, in context: NSManagedObjectContext, now: Date = Date()) throws -> UUID? {
        let removedNextID = try reclaimNextOccurrence(of: task, in: context)
        task.completed = false
        task.completedAt = nil
        task.updatedAt = now
        try context.save()
        return removedNextID
    }

    // MARK: - 完成落库

    /// 普通完成
    private static func markCompleted(_ task: TodoTask, in context: NSManagedObjectContext, now: Date) throws {
        task.completed = true
        task.completedAt = now
        task.updatedAt = now
        checkOffAllItems(of: task)
        try context.save()
    }

    /// 重复任务完成：生成下一期 → 规则接力 → 本期完成
    /// - Returns: 生成的下一个任务实例；已达结束条件（指定日期 / 重复次数）时为 nil
    private static func completeRepeating(
        _ task: TodoTask,
        rule: RepeatRule,
        in context: NSManagedObjectContext,
        now: Date
    ) throws -> TodoTask? {
        guard let nextDate = rule.nextOccurrence(from: task.dueDate ?? now, now: now) else {
            // 已达到结束条件，直接完成（不再生成新任务）
            try markCompleted(task, in: context, now: now)
            return nil
        }

        let nextTask = makeNextOccurrence(of: task, dueDate: nextDate, now: now, in: context)

        // 规则接力到下一期：同一时刻只挂在当前期上（to-one 关系，换绑即自动与本期脱钩）
        nextTask.repeatRule = rule
        // 「重复 N 次」的剩余期数随规则递减
        rule.untilCount = max(0, rule.untilCount - 1)

        task.completed = true
        task.completedAt = now
        task.updatedAt = now
        checkOffAllItems(of: task)

        try context.save()
        return nextTask
    }

    /// 生成下一期：克隆当前期「该带走」的内容，重置完成态与延期计数，截止日换成下一期。
    /// 继承轻重缓急两轴：自动方式依新截止重新计算，手动方式保持——方案 §6.5/§8.3，不因调用默认值丢失分类。
    /// 不继承：附件、实际用时、AI 来源幂等键、纪念日来源、分步执行版本指针——它们描述的是「这一期」。
    /// 完成与「跳过这一次」（skipCurrentOccurrence，同目录扩展）共用，下一期只在这里生成一份。
    static func makeNextOccurrence(
        of task: TodoTask,
        dueDate: Date,
        now: Date,
        in context: NSManagedObjectContext
    ) -> TodoTask {
        let calendar = Calendar.current
        // 计划时间段跟着截止日整体平移，保持「周几的几点到几点」
        var dayShift = 0
        if let oldDue = task.dueDate {
            dayShift = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: oldDue),
                to: calendar.startOfDay(for: dueDate)
            ).day ?? 0
        }
        func shifted(_ date: Date?) -> Date? {
            date.flatMap { calendar.date(byAdding: .day, value: dayShift, to: $0) }
        }

        let next = TodoTask.create(
            in: context,
            title: task.title,
            desc: task.desc,
            list: task.list,
            priority: task.taskPriority,
            importance: task.importance,
            urgencyMode: task.urgencyMode,
            dueDate: dueDate,
            isAllDay: task.isAllDay,
            reminders: task.remindersSet,
            isDailyRitual: task.isDailyRitual,
            plannedStart: shifted(task.plannedStart),
            plannedEnd: shifted(task.plannedEnd)
        )
        // 与当前期的 completedAt 同刻落库——取消完成时据此认回「这一期生成的下一期」
        next.createdAt = now
        next.updatedAt = now
        next.timeWindowRaw = task.timeWindowRaw
        if let tags = task.tags as? Set<TodoTag> {
            next.addToTags(tags)
        }
        next.goal = task.goal
        next.sourceThought = task.sourceThought
        next.sourceTextSnippet = task.sourceTextSnippet
        next.hasDailyReminder = task.hasDailyReminder
        next.smartReminderEnabled = task.smartReminderEnabled
        next.smartReminderSchedule = task.smartReminderSchedule
        // 子任务整份带过去，重建为待办
        let items = (task.checkItems?.allObjects as? [CheckItem] ?? []).sorted { $0.order < $1.order }
        for item in items {
            _ = CheckItem.create(in: context, title: item.title, task: next, order: item.order, waitHints: item.waitHints)
        }
        return next
    }

    /// 勾掉任务全部未勾选的子项（完成主任务时随动）
    private static func checkOffAllItems(of task: TodoTask) {
        let items = task.checkItems?.allObjects as? [CheckItem] ?? []
        for item in items where !item.isChecked {
            item.isChecked = true
        }
    }

    // MARK: - 取消完成时收回下一期

    /// 下一期与当前期的完成时刻在同一事务里落库，两个时间戳只差亚秒
    private static let nextOccurrenceTimeTolerance: TimeInterval = 2

    /// 找到并移除「完成本期时生成、此后没被动过」的下一期，把规则收回本期。
    /// 下一期已被动过（完成、改期、加内容……）或无法唯一认定时不收回，保持原状。
    /// 这里是物理删除（物理删除守门登记表已登记）：删的是系统本次完成时自动生成、
    /// 且与生成时完全一致的一条，用户没有在上面留下过任何东西；动过就不删。
    /// 已知边界：下一期若已被排进「今日计划」，这里不检测，收回后那条计划项随之失效。
    /// - Returns: 被移除的下一期的 id
    private static func reclaimNextOccurrence(of task: TodoTask, in context: NSManagedObjectContext) throws -> UUID? {
        guard let completedAt = task.completedAt else { return nil }
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: "title == %@ AND repeatRule != nil AND completed == NO AND deletedAt == nil AND archived == NO AND createdAt >= %@ AND createdAt <= %@",
            task.title,
            completedAt.addingTimeInterval(-nextOccurrenceTimeTolerance) as NSDate,
            completedAt.addingTimeInterval(nextOccurrenceTimeTolerance) as NSDate
        )
        let untouched = try context.fetch(request).filter { isUntouchedNextOccurrence($0, of: task) }
        guard untouched.count == 1, let next = untouched.first,
              isSuccessor(next, of: task, completedAt: completedAt),
              let rule = next.repeatRule else { return nil }

        let nextID = next.id
        // 规则收回本期：to-one 关系，下一期随之脱钩，删除它不会连带删掉规则
        task.repeatRule = rule
        rule.untilCount += 1
        context.delete(next)
        return nextID
    }

    /// next 的截止日正是「从 task 的截止日按规则推进出的下一期」。
    /// 同名任务接连完成时，后一期生成的下一期日期更晚，不会与 task 的下一期混淆。
    private static func isSuccessor(_ next: TodoTask, of task: TodoTask, completedAt: Date) -> Bool {
        guard let rule = next.repeatRule else { return false }
        let expected = rule.nextOccurrenceIgnoringEndCondition(
            from: task.dueDate ?? completedAt,
            notBefore: Calendar.current.startOfDay(for: completedAt)
        )
        return expected == next.dueDate
    }

    /// 「没被动过」：生成后没有任何改动——更新时间仍停在生成那一刻，内容与生成时一致。
    /// 更新时间兜住所有经仓库写入的改动；备注、附件、子任务逐条比对，兜的是
    /// 那几条不更新任务更新时间的改动（子任务改名、拖动排序、新增子任务）。
    private static func isUntouchedNextOccurrence(_ candidate: TodoTask, of task: TodoTask) -> Bool {
        guard abs(candidate.updatedAt.timeIntervalSince(candidate.createdAt)) < nextOccurrenceTimeTolerance,
              candidate.desc == task.desc,
              (candidate.attachments?.count ?? 0) == 0 else { return false }
        let items = sortedCheckItems(of: candidate)
        // 生成时子任务全部重建为未勾选、不等待；这里勾过或设过等待都算动过
        let untouchedItems = items.allSatisfy { !$0.isChecked && !$0.isWaiting && $0.waitNote == nil && $0.reviewRemindAt == nil }
        if !untouchedItems { return false }
        return items.elementsEqual(sortedCheckItems(of: task)) { $0.order == $1.order && $0.title == $1.title }
    }

    /// 子任务按顺序排列。上一期的子任务在完成时只是被勾上，序号与标题不变，
    /// 下一期生成时原样照搬——条数、顺序、标题逐一相同即「与生成时一致」
    private static func sortedCheckItems(of task: TodoTask) -> [CheckItem] {
        (task.checkItems?.allObjects as? [CheckItem] ?? []).sorted { $0.order < $1.order }
    }

    // MARK: - 读操作（今日口径，自 TodoRepository 原样搬移）

    /// 获取今天的任务
    static func getTodayTasks(in context: NSManagedObjectContext) -> [TodoTask] {
        let today = Calendar.current.startOfDay(for: Date())
        guard let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today) else {
            return []
        }

        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND archived == NO AND completed == NO AND dueDate >= %@ AND dueDate < %@",
            today as NSDate,
            tomorrow as NSDate
        )
        return (try? context.fetch(request)) ?? []
    }

    /// 获取已过期的任务
    static func getOverdueTasks(in context: NSManagedObjectContext) -> [TodoTask] {
        let now = Date()

        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND archived == NO AND completed == NO AND dueDate < %@",
            now as NSDate
        )
        // Core Data 只能按存储的原始日期筛选；全天任务存的是当天 00:00，
        // 因此这里必须再按统一的有效截止时间过滤，避免今天的全天任务被误判为过期。
        return (try? context.fetch(request))?.filter {
            TodoTaskDatePolicy.isOverdue(
                dueDate: $0.dueDate,
                isAllDay: $0.isAllDay,
                completed: $0.completed,
                now: now
            )
        } ?? []
    }

    /// 获取今日任务完成进度
    /// 注意：已完成任务必须计入分母（并计入分子），否则任务一完成就退出统计，
    /// 进度条会从 100% 跳回 0%。getTodayTasks() 只含未完成任务，不能在这里复用。
    static func getTodayTaskProgress(in context: NSManagedObjectContext) -> (completed: Int, total: Int) {
        let today = Calendar.current.startOfDay(for: Date())
        guard let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today) else {
            return (0, 0)
        }

        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND archived == NO AND dueDate >= %@ AND dueDate < %@",
            today as NSDate,
            tomorrow as NSDate
        )
        let todayTasks = (try? context.fetch(request)) ?? []
        let completed = todayTasks.filter { $0.completed }.count
        return (completed, todayTasks.count)
    }

    /// 全量活跃任务（未删未归档；与仓库 loadActiveTasks 同口径）
    static func fetchActiveTasks(in context: NSManagedObjectContext) -> [TodoTask] {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND archived == NO"
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "completed", ascending: true),
            NSSortDescriptor(key: "createdAt", ascending: false)
        ]
        return (try? context.fetch(request)) ?? []
    }
}
