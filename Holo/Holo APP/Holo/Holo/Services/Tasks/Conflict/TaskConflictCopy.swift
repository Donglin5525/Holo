//
//  TaskConflictCopy.swift
//  Holo
//
//  冲突提示与改期选项的文案（纯函数，可单测）。
//  例：「和「打球」（下午）可能撞车」「打球挪到周六下午」「复查改到 16:00」
//

import Foundation

nonisolated enum TaskConflictCopy {

    /// 提示行：两边都确定说「时间撞了」，否则说「可能撞车」
    static func conflictLine(_ conflict: TaskConflict, calendar: Calendar = .current) -> String {
        let other = conflict.other
        let when = other.window != .unspecified
            ? other.window.label
            : "\(clock(other.interval.start, calendar))-\(clock(other.interval.end, calendar))"
        let verdict = conflict.certainty == .sure ? String(localized: "时间撞了") : String(localized: "可能撞车")
        return String(localized: "和「\(other.title)」（\(when)）\(verdict)")
    }

    /// 完整改期文案（用于待生效说明等独立语境）：同一天只说时段/钟点，换天才带日子
    static func suggestionLabel(_ suggestion: TaskRescheduleSuggestion, now: Date, calendar: Calendar) -> String {
        let timeText = formattedTargetTime(suggestion, now: now, calendar: calendar)
        return String(localized: "\(suggestion.targetTitle)改到\(timeText)")
    }

    /// 紧凑按钮文案：提示行已点名冲突对象时不重复任务名，避免按钮过长裁字
    static func compactSuggestionLabel(
        _ suggestion: TaskRescheduleSuggestion,
        conflictOther: FootprintSource,
        now: Date,
        calendar: Calendar
    ) -> String {
        let timeText = formattedTargetTime(suggestion, now: now, calendar: calendar)
        if suggestion.target == conflictOther {
            return String(localized: "挪到\(timeText)")
        }
        return String(localized: "改到\(timeText)")
    }

    private static func formattedTargetTime(_ suggestion: TaskRescheduleSuggestion, now: Date, calendar: Calendar) -> String {
        let sameDay = calendar.isDate(suggestion.newDueDate, inSameDayAs: suggestion.originalDay)
        let day = sameDay ? "" : dayText(suggestion.newDueDate, now: now, calendar: calendar)
        let time = suggestion.window != .unspecified
            ? suggestion.window.label
            : clock(suggestion.newDueDate, calendar)
        let separator = (!day.isEmpty && suggestion.window == .unspecified) ? " " : ""
        return "\(day)\(separator)\(time)"
    }

    /// 选「挪另一个任务」后的待生效说明
    static func pendingMoveLine(label: String) -> String {
        String(localized: "确认创建时一起调整：\(label)")
    }

    // MARK: - 日期

    static func dayText(_ date: Date, now: Date, calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: now)
        let target = calendar.startOfDay(for: date)
        let diff = calendar.dateComponents([.day], from: today, to: target).day ?? 0
        switch diff {
        case 0: return String(localized: "今天")
        case 1: return String(localized: "明天")
        case 2: return String(localized: "后天")
        case 3...6: return weekdayFormatter(calendar).string(from: date)
        default: return monthDayFormatter(calendar).string(from: date)
        }
    }

    private static func clock(_ date: Date, _ calendar: Calendar) -> String {
        makeFormatter("HH:mm", calendar: calendar).string(from: date)
    }

    private static func weekdayFormatter(_ calendar: Calendar) -> DateFormatter {
        makeFormatter("EEE", calendar: calendar)
    }

    private static func monthDayFormatter(_ calendar: Calendar) -> DateFormatter {
        makeFormatter("M月d日", calendar: calendar)
    }

    private static func makeFormatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }
}
