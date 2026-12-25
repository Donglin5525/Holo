//
//  TaskCreationSubmitter.swift
//  Holo
//
//  新建任务的统一保存流程（可单测）：
//  主任务 + 计划时段一次原子保存，支持重试续跑（existing 非 nil 不重建主任务），
//  支持备注写入、重复规则创建与冲突移动应用。
//

import Foundation

@MainActor
struct TaskCreationSubmitter {

    struct RepeatConfig: Equatable {
        var type: RepeatType
        var weekdays: Set<Weekday>
        var endCondition: EndConditionType
        var endDate: Date?
        var endCount: Int
        var monthlyMode: MonthlyRepeatMode
        var monthDay: Int
        var monthWeekOrdinal: Int
        var monthWeekday: Weekday?
    }

    let repository: TodoRepository

    /// existing 非 nil 表示重试续跑，不重建主任务（防重复任务）
    func submit(
        draft: TaskCreationDraft,
        title: String,
        reminders: Set<TaskReminder>,
        repeat repeatConfig: RepeatConfig?,
        timeWindow: TaskTimeWindow,
        pendingMove: PendingTaskConflictMove?,
        existing: TodoTask?,
        checkItemTitles: [String]? = nil,
        strongReminder: Bool = false
    ) throws -> TodoTask {
        let trimmedNote = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteValue: String? = trimmedNote.isEmpty ? nil : trimmedNote

        let task: TodoTask
        if let existing {
            task = existing
        } else {
            task = try repository.createTask(
                title: title,
                description: noteValue,
                list: draft.listID.flatMap { repository.findList(by: $0) },
                importance: draft.importance,
                urgencyMode: draft.urgencyMode,
                dueDate: draft.hasDueDate ? draft.dueDate : nil,
                isAllDay: draft.hasDueDate && draft.dueIsAllDay,
                reminders: reminders.isEmpty ? nil : reminders,
                checkItemTitles: checkItemTitles,
                plannedStart: draft.hasPlannedRange ? draft.plannedStart : nil,
                plannedEnd: draft.hasPlannedRange ? draft.plannedEnd : nil,
                timeWindow: timeWindow,
                strongReminder: strongReminder && !reminders.isEmpty
            )
            pendingMove?.apply(using: repository)
        }

        if let repeatConfig, draft.hasDueDate {
            _ = try repository.createRepeatRule(
                type: repeatConfig.type,
                for: task,
                weekdays: repeatConfig.type == .custom ? Array(repeatConfig.weekdays) : nil,
                untilDate: repeatConfig.endCondition == .onDate ? repeatConfig.endDate : nil
            )
            if repeatConfig.type == .monthly, let rule = task.repeatRule {
                try repository.updateRepeatRuleMonthlyParams(
                    rule,
                    monthDay: repeatConfig.monthlyMode == .dayOfMonth ? repeatConfig.monthDay : nil,
                    monthWeekOrdinal: repeatConfig.monthlyMode == .nthWeekday ? repeatConfig.monthWeekOrdinal : nil,
                    monthWeekday: repeatConfig.monthlyMode == .nthWeekday ? repeatConfig.monthWeekday : nil,
                    untilCount: repeatConfig.endCondition == .afterCount ? repeatConfig.endCount : nil
                )
            }
        }

        return task
    }
}
