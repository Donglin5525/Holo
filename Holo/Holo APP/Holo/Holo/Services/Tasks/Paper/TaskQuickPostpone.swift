//
//  TaskQuickPostpone.swift
//  Holo
//
//  左滑「明天」快捷改期纯逻辑：无截止 → 明天全天；有截止 → 复用 TaskPostponePolicy
//  「明天」档（定时保留原时刻、落点锚今天 + 1 天）。
//

import Foundation

nonisolated enum TaskQuickPostpone {

    struct Target: Equatable, Sendable {
        let dueDate: Date
        let isAllDay: Bool
    }

    static func tomorrow(
        dueDate: Date?,
        isAllDay: Bool,
        now: Date,
        calendar: Calendar
    ) -> Target {
        let tomorrowStart = calendar.date(
            byAdding: .day,
            value: 1,
            to: calendar.startOfDay(for: now)
        ) ?? now.addingTimeInterval(86400)

        guard let dueDate else {
            return Target(dueDate: tomorrowStart, isAllDay: true)
        }

        if isAllDay {
            return Target(dueDate: tomorrowStart, isAllDay: true)
        }

        // 定时任务：保留原时刻（时/分），日期落到明天
        let comps = calendar.dateComponents([.hour, .minute], from: dueDate)
        let targetDate = calendar.date(
            bySettingHour: comps.hour ?? 9,
            minute: comps.minute ?? 0,
            second: 0,
            of: tomorrowStart
        ) ?? tomorrowStart
        return Target(dueDate: targetDate, isAllDay: false)
    }

    static func isAlreadyTomorrow(
        dueDate: Date?,
        now: Date,
        calendar: Calendar
    ) -> Bool {
        guard let dueDate,
              let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else {
            return false
        }
        return calendar.isDate(dueDate, inSameDayAs: tomorrowStart)
    }
}
