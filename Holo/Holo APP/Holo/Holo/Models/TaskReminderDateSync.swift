//
//  TaskReminderDateSync.swift
//  Holo
//
//  任务「统一时间与提醒」纯规则层：
//  - 统一时间形态解析（全天 / 具体时刻 / 时间段）
//  - 改期或延期时同步平移绝对提醒与计划时间段（保持时分、不跨天）
//  - 锚定任务日的自定义提醒时刻生成（消除第二套年月日选择）
//  - 开启强提醒时的默认提醒自动补全
//

import Foundation

/// 任务统一时间形态（全天 / 具体时刻 / 时间段）
nonisolated enum TaskUnifiedTimeMode: String, CaseIterable, Equatable, Sendable {
    case allDay
    case exactTime
    case timeRange

    var displayTitle: String {
        switch self {
        case .allDay: return String(localized: "全天")
        case .exactTime: return String(localized: "具体时刻")
        case .timeRange: return String(localized: "时间段")
        }
    }
}

nonisolated enum TaskReminderDateSync {

    /// 根据现有字段解析统一时间形态（时间段优先于全天/具体时刻）
    static func resolveMode(
        hasDueDate: Bool,
        isAllDay: Bool,
        hasPlannedRange: Bool
    ) -> TaskUnifiedTimeMode {
        if hasPlannedRange { return .timeRange }
        guard hasDueDate else { return .allDay }
        return isAllDay ? .allDay : .exactTime
    }

    /// 改期或延期时按日历天数差平移所有绝对提醒（保留原 id 与时:分）；相对提醒原样保留
    static func shiftAbsoluteReminders(
        _ reminders: Set<TaskReminder>,
        from oldDay: Date,
        to newDay: Date,
        calendar: Calendar = .current
    ) -> Set<TaskReminder> {
        let dayDelta = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: oldDay),
            to: calendar.startOfDay(for: newDay)
        ).day ?? 0
        guard dayDelta != 0 else { return reminders }

        return Set(reminders.map { reminder in
            guard let triggerDate = reminder.triggerDate,
                  let shifted = calendar.date(byAdding: .day, value: dayDelta, to: triggerDate) else {
                return reminder
            }
            return TaskReminder(id: reminder.id, triggerDate: shifted)
        })
    }

    /// 改期或延期时按日历天数差平移计划时间段，并夹紧结束时刻保证同一天内
    static func shiftPlannedRange(
        start: Date,
        end: Date,
        from oldDay: Date,
        to newDay: Date,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        let dayDelta = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: oldDay),
            to: calendar.startOfDay(for: newDay)
        ).day ?? 0
        guard dayDelta != 0 else {
            return (start, end)
        }
        let shiftedStart = calendar.date(byAdding: .day, value: dayDelta, to: start) ?? start
        let duration = max(end.timeIntervalSince(start), 15 * 60)
        let rawEnd = shiftedStart.addingTimeInterval(duration)
        let dayEnd = PlannedRangeContract.dayEnd(from: shiftedStart, calendar: calendar)
        return (shiftedStart, min(rawEnd, dayEnd))
    }

    /// 将计划时间段的起止时刻对齐到指定日期（保留原时分，若结束越过当天则夹紧到当天 23:59）
    static func alignPlannedRange(
        start: Date,
        end: Date,
        to targetDay: Date,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        let startComps = calendar.dateComponents([.hour, .minute], from: start)
        let alignedStart = calendar.date(
            bySettingHour: startComps.hour ?? 9,
            minute: startComps.minute ?? 0,
            second: 0,
            of: targetDay
        ) ?? targetDay
        let duration = max(end.timeIntervalSince(start), 15 * 60)
        let rawEnd = alignedStart.addingTimeInterval(duration)
        let dayEnd = PlannedRangeContract.dayEnd(from: alignedStart, calendar: calendar)
        return (alignedStart, min(rawEnd, dayEnd))
    }

    /// 根据任务锚定日 + 天偏移（0=当天, -1=前一天）+ 时:分生成自定义提醒时刻
    static func anchoredCustomTriggerDate(
        anchorDay: Date,
        dayDelta: Int,
        hour: Int,
        minute: Int,
        calendar: Calendar = .current
    ) -> Date {
        let baseDay = calendar.date(
            byAdding: .day,
            value: dayDelta,
            to: calendar.startOfDay(for: anchorDay)
        ) ?? calendar.startOfDay(for: anchorDay)
        return calendar.date(
            bySettingHour: max(0, min(23, hour)),
            minute: max(0, min(59, minute)),
            second: 0,
            of: baseDay
        ) ?? baseDay
    }

    /// 直接开启强提醒且当前无提醒时，自动补全最合理的默认提醒
    static func defaultReminderForStrongReminder(
        mode: TaskUnifiedTimeMode,
        anchorDay: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskReminder {
        switch mode {
        case .exactTime, .timeRange:
            return TaskReminder(offsetMinutes: 0)
        case .allDay:
            let targetDayStart = calendar.startOfDay(for: anchorDay)
            let nineAM = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: targetDayStart) ?? targetDayStart
            if nineAM > now {
                return TaskReminder(triggerDate: nineAM)
            }
            if calendar.isDate(anchorDay, inSameDayAs: now) {
                let currentHour = calendar.component(.hour, from: now)
                let nextHour = min(currentHour + 1, 23)
                let minute = currentHour >= 23 ? 59 : 0
                let fallback = calendar.date(bySettingHour: nextHour, minute: minute, second: 0, of: targetDayStart) ?? nineAM
                return TaskReminder(triggerDate: fallback)
            }
            return TaskReminder(triggerDate: nineAM)
        }
    }

    /// 合并具体日期与时:分（秒清零）
    static func combining(
        day: Date,
        time: Date,
        calendar: Calendar = .current
    ) -> Date {
        let comps = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.date(
            bySettingHour: comps.hour ?? 9,
            minute: comps.minute ?? 0,
            second: 0,
            of: day
        ) ?? day
    }
}
