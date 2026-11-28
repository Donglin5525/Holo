//
//  TaskPendingDefaults+Conflict.swift
//  Holo
//
//  待确认任务卡的冲突提示相关 renderData 键与生效值（2026-11-27）。
//  与 TaskPendingDefaults 其余 userX 键同一套机制：卡片写 patch → 确认时路由原样读取。
//  方案：docs/todo/plans/2026-11-27-任务日程冲突提示.md §3.3
//

import Foundation

nonisolated extension TaskPendingDefaults {

    // MARK: renderData 键

    /// 原话识别出的模糊时段（Coordinator 写入；一句话建多个任务时不写）
    static let timeWindowKey = "timeWindow"
    /// 用户在卡上选了改期建议后的时段；"0" = 精确钟点（手动改时间时写回）
    static let userTimeWindowKey = "userTimeWindow"
    /// 用户选了「都保留」
    static let conflictDismissedKey = "conflictDismissed"
    /// 选了「挪另一个任务」：确认创建时一起提交；空串 = 已撤销
    static let conflictMoveTaskIdKey = "conflictMoveTaskId"
    static let conflictMoveDueKey = "conflictMoveDue"
    static let conflictMoveWindowKey = "conflictMoveWindow"
    static let conflictMoveLabelKey = "conflictMoveLabel"

    /// 生效时段：用户选过建议 > 用户手动改过时间（精确） > 原话识别
    static func effectiveTimeWindow(data: [String: String]) -> TaskTimeWindow {
        if let raw = data[userTimeWindowKey].flatMap(Int16.init) {
            return TaskTimeWindow(rawValue: raw) ?? .unspecified
        }
        if data[userDueDateKey] != nil { return .unspecified }
        return data[timeWindowKey].flatMap(Int16.init).flatMap(TaskTimeWindow.init(rawValue:)) ?? .unspecified
    }

    // MARK: 待生效的「挪另一个任务」

    struct PendingConflictMove: Equatable {
        let taskId: UUID
        let dueDate: Date
        let window: TaskTimeWindow
        let label: String
    }

    static func pendingConflictMove(data: [String: String]) -> PendingConflictMove? {
        guard let id = data[conflictMoveTaskIdKey].flatMap(UUID.init(uuidString:)),
              let due = parseUserDueDate(data[conflictMoveDueKey])?.date else { return nil }
        let window = data[conflictMoveWindowKey].flatMap(Int16.init).flatMap(TaskTimeWindow.init(rawValue:)) ?? .unspecified
        return PendingConflictMove(taskId: id, dueDate: due, window: window, label: data[conflictMoveLabelKey] ?? "")
    }

    // MARK: 卡片操作 → patch

    /// 选中某个改期建议；candidateId 为卡片检查时用的临时任务 ID
    static func conflictPatch(for suggestion: TaskRescheduleSuggestion, candidateId: UUID, label: String) -> [String: String] {
        switch suggestion.target {
        case .task(let id) where id == candidateId:
            return [
                userDueDateKey: formatUserDueDate(suggestion.newDueDate, hasTime: true),
                userTimeWindowKey: String(suggestion.window.rawValue)
            ]
        case .task(let id):
            return [
                conflictMoveTaskIdKey: id.uuidString,
                conflictMoveDueKey: formatUserDueDate(suggestion.newDueDate, hasTime: true),
                conflictMoveWindowKey: String(suggestion.window.rawValue),
                conflictMoveLabelKey: label
            ]
        case .calendar:
            return [:]
        }
    }

    static var keepBothPatch: [String: String] { [conflictDismissedKey: "1"] }

    static var undoConflictMovePatch: [String: String] {
        [conflictMoveTaskIdKey: "", conflictMoveDueKey: "", conflictMoveWindowKey: "", conflictMoveLabelKey: ""]
    }
}
