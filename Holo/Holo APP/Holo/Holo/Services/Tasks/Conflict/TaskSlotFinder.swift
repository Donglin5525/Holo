//
//  TaskSlotFinder.swift
//  Holo
//
//  冲突后的改期建议（纯本地规则，纯函数）：
//  - 挪哪个：模糊时段的更灵活优先挪；系统日历不挪；都精确/都模糊挪当前这条
//  - 挪到哪：当天冲突之后 → 次日同一时段 → 当天冲突之前；08:00-22:00；不早于当前+1 小时
//  方案：docs/todo/plans/2026-11-27-任务日程冲突提示.md §3
//

import Foundation

nonisolated struct TaskRescheduleSuggestion: Equatable, Sendable {
    /// 要挪的任务
    let target: FootprintSource
    let targetTitle: String
    /// 新的 dueDate（模糊时段取代表钟点）
    let newDueDate: Date
    /// 新的模糊时段；.unspecified 表示精确钟点
    let window: TaskTimeWindow
    /// 被挪任务原来所在的日子（文案判断「当天挪」还是「换一天」）
    var originalDay: Date = .distantPast
}

nonisolated enum TaskSlotFinder {

    static let dayStartHour = 8
    static let dayEndHour = 22
    static let fuzzyDuration: TimeInterval = 2 * 60 * 60
    static let minLeadTime: TimeInterval = 60 * 60
    static let step: TimeInterval = 30 * 60

    /// 只挪 Holo 任务；两边都是日历时返回 nil；已有重复任务不主动挪（会带歪后续系列）
    static func moveTarget(candidate: TaskTimeFootprint, other: TaskTimeFootprint) -> TaskTimeFootprint? {
        guard candidate.source.isTask else { return (other.source.isTask && !other.isRepeating) ? other : nil }
        guard other.source.isTask else { return candidate }
        if other.isRepeating { return candidate }
        let candidateFuzzy = candidate.window != .unspecified
        let otherFuzzy = other.window != .unspecified
        if otherFuzzy && !candidateFuzzy { return other }
        return candidate
    }

    static func suggestions(
        candidate: TaskTimeFootprint,
        other: TaskTimeFootprint,
        busy: [TaskTimeFootprint],
        now: Date,
        calendar: Calendar,
        maxCount: Int = 2
    ) -> [TaskRescheduleSuggestion] {
        guard let target = moveTarget(candidate: candidate, other: other) else { return [] }
        let anchor = target.source == candidate.source ? other : candidate
        let context = SearchContext(
            target: target, anchor: anchor,
            busy: busy.filter { $0.source != target.source }.map(\.interval),
            earliest: now.addingTimeInterval(minLeadTime), calendar: calendar
        )
        let found = target.window == .unspecified ? context.exactSlots() : context.fuzzySlots()
        return Array(found.prefix(maxCount))
    }
}

// MARK: - 搜索

private nonisolated struct SearchContext {
    let target: TaskTimeFootprint
    let anchor: TaskTimeFootprint
    let busy: [DateInterval]
    let earliest: Date
    let calendar: Calendar

    private var day: Date { calendar.startOfDay(for: target.interval.start) }
    private var nextDay: Date { calendar.date(byAdding: .day, value: 1, to: day) ?? day }

    // MARK: 模糊时段：整段挪到另一个有 2 小时空档的时段

    func fuzzySlots() -> [TaskRescheduleSuggestion] {
        let windows: [TaskTimeWindow] = [.morning, .afternoon, .evening]
        let sameDay = windows.filter { $0 != target.window }
        let after = sameDay.filter { w in interval(w, day).map { $0.start >= anchor.interval.end } ?? false }
        let before = sameDay.filter { w in interval(w, day).map { $0.end <= anchor.interval.start } ?? false }
        let ordered = after.map { ($0, day) } + [(target.window, nextDay)] + before.map { ($0, day) }
        return ordered.compactMap { window, onDay in
            guard let range = interval(window, onDay), hasGap(in: range, length: TaskSlotFinder.fuzzyDuration),
                  let hour = window.representativeHour,
                  let due = calendar.date(byAdding: .hour, value: hour, to: onDay) else { return nil }
            return suggestion(due: due, window: window)
        }
    }

    private func interval(_ window: TaskTimeWindow, _ onDay: Date) -> DateInterval? {
        window.interval(on: onDay, calendar: calendar)
    }

    private func hasGap(in range: DateInterval, length: TimeInterval) -> Bool {
        var cursor = max(range.start, earliest)
        while cursor.addingTimeInterval(length) <= range.end {
            let slot = DateInterval(start: cursor, duration: length)
            guard let blocker = busy.first(where: { TaskConflictDetector.overlaps($0, slot) }) else { return true }
            cursor = max(blocker.end, cursor.addingTimeInterval(TaskSlotFinder.step))
        }
        return false
    }

    // MARK: 精确钟点：同时长，按半点挪

    func exactSlots() -> [TaskRescheduleSuggestion] {
        let length = target.interval.duration
        let afterStart = roundUp(anchor.interval.end)
        let beforeStart = roundDown(anchor.interval.start.addingTimeInterval(-length))
        let nextDayStart = calendar.date(byAdding: .day, value: 1, to: target.interval.start)
        let candidates = [
            firstFree(from: afterStart, length: length, forward: true),
            nextDayStart.flatMap { isFree($0, length: length) ? $0 : nil },
            firstFree(from: beforeStart, length: length, forward: false)
        ]
        return candidates.compactMap { $0 }.map { suggestion(due: $0, window: .unspecified) }
    }

    private func firstFree(from start: Date, length: TimeInterval, forward: Bool) -> Date? {
        var cursor = start
        let delta = forward ? TaskSlotFinder.step : -TaskSlotFinder.step
        while withinDay(cursor, length: length, ofDay: day) {
            if isFree(cursor, length: length) { return cursor }
            cursor = cursor.addingTimeInterval(delta)
        }
        return nil
    }

    private func isFree(_ start: Date, length: TimeInterval) -> Bool {
        let slot = DateInterval(start: start, duration: length)
        let onDay = calendar.startOfDay(for: start)
        return start >= earliest && withinDay(start, length: length, ofDay: onDay)
            && !busy.contains { TaskConflictDetector.overlaps($0, slot) }
    }

    private func withinDay(_ start: Date, length: TimeInterval, ofDay onDay: Date) -> Bool {
        guard let open = calendar.date(byAdding: .hour, value: TaskSlotFinder.dayStartHour, to: onDay),
              let close = calendar.date(byAdding: .hour, value: TaskSlotFinder.dayEndHour, to: onDay) else { return false }
        return start >= open && start.addingTimeInterval(length) <= close
    }

    private func roundUp(_ date: Date) -> Date {
        let step = TaskSlotFinder.step
        return Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / step).rounded(.up) * step)
    }

    private func roundDown(_ date: Date) -> Date {
        let step = TaskSlotFinder.step
        return Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / step).rounded(.down) * step)
    }

    private func suggestion(due: Date, window: TaskTimeWindow) -> TaskRescheduleSuggestion {
        TaskRescheduleSuggestion(target: target.source, targetTitle: target.title,
                                 newDueDate: due, window: window, originalDay: day)
    }
}
