//
//  TaskPaperRowMeta.swift
//  Holo
//
//  纸感任务行的副标题纯逻辑：时间片段 + 完整清单名（不硬截断，由布局按可用宽度自然省略）+ 步骤进度，
//  全部使用注入的 now / calendar 与固定格式 DateFormatter。
//

import Foundation

nonisolated enum TaskPaperRowContext: Equatable, Sendable {
    case todayGroup
    case general
    case tomorrowPreview
    case history
}

nonisolated struct TaskPaperRowMeta: Equatable, Sendable {
    let text: String
    let isOverdue: Bool
    /// 结构化分段：便于视图在清单名前渲染专属色点，不硬截断清单名
    let timeText: String?
    let listName: String?
    let stepsText: String?

    init(
        text: String,
        isOverdue: Bool,
        timeText: String? = nil,
        listName: String? = nil,
        stepsText: String? = nil
    ) {
        self.text = text
        self.isOverdue = isOverdue
        self.timeText = timeText
        self.listName = listName
        self.stepsText = stepsText
    }

    static func make(
        for task: TaskRecordSnapshot,
        context: TaskPaperRowContext,
        compactSingle: Bool = false,
        isJustCompleted: Bool = false,
        now: Date,
        calendar: Calendar
    ) -> TaskPaperRowMeta? {
        if isJustCompleted {
            let text = String(localized: "刚刚完成")
            return TaskPaperRowMeta(text: text, isOverdue: false, timeText: text)
        }

        if context == .history {
            guard let completedAt = task.completedAt else { return nil }
            let stamp = formatCompletedAt(completedAt, now: now, calendar: calendar)
            let text = String(localized: "完成于 \(stamp)")
            return TaskPaperRowMeta(text: text, isOverdue: false, timeText: text)
        }

        if context == .tomorrowPreview {
            let text: String
            if let due = task.dueDate {
                text = task.isAllDay ? String(localized: "全天") : formatClock(due, calendar: calendar)
            } else {
                text = String(localized: "全天")
            }
            return TaskPaperRowMeta(text: text, isOverdue: false, timeText: text)
        }

        let overdue = task.isOverdue(asOf: now, calendar: calendar)
        let timePart = timeSegment(
            for: task,
            context: context,
            compactSingle: compactSingle,
            overdue: overdue,
            now: now,
            calendar: calendar
        )
        let listPart: String? = (!overdue && task.listAvailable)
            ? task.listName.flatMap { $0.isEmpty ? nil : $0 }
            : nil
        let stepsPart: String? = (!overdue && !task.checkItems.isEmpty)
            ? String(localized: "\(task.checkItems.filter(\.isChecked).count)/\(task.checkItems.count) 步")
            : nil

        let parts = [timePart, listPart, stepsPart].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return TaskPaperRowMeta(
            text: parts.joined(separator: " · "),
            isOverdue: overdue,
            timeText: timePart,
            listName: listPart,
            stepsText: stepsPart
        )
    }

    private static func timeSegment(
        for task: TaskRecordSnapshot,
        context: TaskPaperRowContext,
        compactSingle: Bool,
        overdue: Bool,
        now: Date,
        calendar: Calendar
    ) -> String? {
        if overdue {
            guard let due = task.dueDate else { return String(localized: "已过期") }
            if calendar.isDate(due, inSameDayAs: now) {
                let clock = formatClock(due, calendar: calendar)
                return String(localized: "今天 \(clock) · 已过期")
            }
            let dueStart = calendar.startOfDay(for: due)
            let nowStart = calendar.startOfDay(for: now)
            let days = max(1, calendar.dateComponents([.day], from: dueStart, to: nowStart).day ?? 1)
            let dayText = formatMonthDay(due, calendar: calendar)
            return String(localized: "\(dayText) · 过期 \(days) 天")
        }

        if context == .todayGroup {
            if task.hasValidPlannedRange, let plannedStart = task.plannedStart {
                return formatClock(plannedStart, calendar: calendar)
            }
            guard let due = task.dueDate else { return nil }
            if task.isAllDay {
                return compactSingle ? String(localized: "今天") : nil
            }
            return formatClock(due, calendar: calendar)
        }

        // .general
        guard let due = task.dueDate else { return nil }
        let dayLabel = relativeDayLabel(due, now: now, calendar: calendar)
        if task.isAllDay {
            return dayLabel
        }
        let clock = formatClock(due, calendar: calendar)
        return "\(dayLabel) \(clock)"
    }

    private static func relativeDayLabel(_ date: Date, now: Date, calendar: Calendar) -> String {
        let nowStart = calendar.startOfDay(for: now)
        if calendar.isDate(date, inSameDayAs: nowStart) {
            return String(localized: "今天")
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: nowStart),
           calendar.isDate(date, inSameDayAs: tomorrow) {
            return String(localized: "明天")
        }
        if let dayAfter = calendar.date(byAdding: .day, value: 2, to: nowStart),
           calendar.isDate(date, inSameDayAs: dayAfter) {
            return String(localized: "后天")
        }
        return formatMonthDay(date, calendar: calendar)
    }

    private static func formatCompletedAt(_ date: Date, now: Date, calendar: Calendar) -> String {
        let clock = formatClock(date, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) {
            return String(localized: "今天 \(clock)")
        }
        return "\(formatMonthDay(date, calendar: calendar)) \(clock)"
    }

    private static func formatMonthDay(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "M 月 d 日"
        return formatter.string(from: date)
    }

    private static func formatClock(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
