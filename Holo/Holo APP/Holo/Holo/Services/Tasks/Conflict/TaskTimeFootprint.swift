//
//  TaskTimeFootprint.swift
//  Holo
//
//  任务 / 系统日程「占用哪段时间」与重叠判定（纯函数，可单测）。
//  方案：docs/todo/plans/2026-11-27-任务日程冲突提示.md §2.1 / §2.3
//

import Foundation

/// 占用区间的把握度：模糊时段为「可能」，其余为「确定」
nonisolated enum FootprintCertainty: Equatable, Sendable {
    case sure
    case maybe
}

nonisolated enum FootprintSource: Hashable, Sendable {
    case task(UUID)
    case calendar(String)

    var isTask: Bool {
        if case .task = self { return true }
        return false
    }
}

nonisolated struct TaskTimeFootprint: Equatable, Sendable {
    let source: FootprintSource
    let title: String
    let interval: DateInterval
    let certainty: FootprintCertainty
    /// 非 .unspecified 表示模糊时段（改期时整段挪）
    let window: TaskTimeWindow
    /// 是否带重复规则（重复任务挪一次会带歪后续系列，不主动作为「被挪对象」）
    var isRepeating: Bool = false
}

/// 任务的值快照（与 NSManagedObject 解耦，便于跨线程与单测）
nonisolated struct TaskTimeInput: Equatable, Sendable {
    let id: UUID
    let title: String
    let dueDate: Date?
    let isAllDay: Bool
    let plannedStart: Date?
    let plannedEnd: Date?
    let timeWindow: TaskTimeWindow
    var hasRepeatRule: Bool = false
}

/// 系统日程的值快照
nonisolated struct CalendarEventInput: Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    /// 由 Holo 任务同步过去的镜像事件（url 埋 holo-task://<id>）
    let holoTaskId: UUID?
}

nonisolated enum TaskTimeFootprintBuilder {

    /// 只有具体钟点、没有计划时段的任务，默认按 1 小时占用
    static let defaultExactDuration: TimeInterval = 60 * 60

    static func footprint(for task: TaskTimeInput, now: Date, calendar: Calendar) -> TaskTimeFootprint? {
        let source = FootprintSource.task(task.id)
        if let start = task.plannedStart, let end = task.plannedEnd, end > start {
            return TaskTimeFootprint(source: source, title: task.title,
                                     interval: DateInterval(start: start, end: end),
                                     certainty: .sure, window: .unspecified,
                                     isRepeating: task.hasRepeatRule)
        }
        guard let due = task.dueDate, !task.isAllDay else { return nil }

        guard task.timeWindow != .unspecified,
              let window = task.timeWindow.interval(on: due, calendar: calendar) else {
            return TaskTimeFootprint(source: source, title: task.title,
                                     interval: DateInterval(start: due, duration: defaultExactDuration),
                                     certainty: .sure, window: .unspecified,
                                     isRepeating: task.hasRepeatRule)
        }
        // 今天的时段已过去一部分：只算剩下的；整段过去则不再占用
        let start = max(window.start, now)
        guard start < window.end else { return nil }
        return TaskTimeFootprint(source: source, title: task.title,
                                 interval: DateInterval(start: start, end: window.end),
                                 certainty: .maybe, window: task.timeWindow,
                                 isRepeating: task.hasRepeatRule)
    }

    static func footprint(for event: CalendarEventInput, now: Date) -> TaskTimeFootprint? {
        guard !event.isAllDay, event.holoTaskId == nil, event.end > event.start else { return nil }
        return TaskTimeFootprint(source: .calendar(event.id), title: event.title,
                                 interval: DateInterval(start: event.start, end: event.end),
                                 certainty: .sure, window: .unspecified)
    }
}

// MARK: - 重叠判定

nonisolated struct TaskConflict: Equatable, Sendable {
    let other: TaskTimeFootprint
    /// 两边都确定才是「时间撞了」，任一边模糊为「可能撞车」
    let certainty: FootprintCertainty
}

nonisolated enum TaskConflictDetector {

    static func conflicts(for candidate: TaskTimeFootprint,
                          among others: [TaskTimeFootprint]) -> [TaskConflict] {
        others
            .filter { $0.source != candidate.source && overlaps($0.interval, candidate.interval) }
            .sorted { $0.interval.start < $1.interval.start }
            .map { other in
                let sure = other.certainty == .sure && candidate.certainty == .sure
                return TaskConflict(other: other, certainty: sure ? .sure : .maybe)
            }
    }

    /// 首尾相接（15-16 与 16-17）不算重叠
    static func overlaps(_ a: DateInterval, _ b: DateInterval) -> Bool {
        a.start < b.end && b.start < a.end
    }
}
