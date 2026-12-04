//
//  SettingsTimeStepping.swift
//  Holo
//
//  通知详情页时间步进器的 30 分钟吸附步进算术。
//  对滚轮选出的任意非整点分钟（如 08:15），「+」吸附到下一 30 分（08:30），「-」吸附到上一 30 分（08:00）。
//

import Foundation

nonisolated enum SettingsTimeStepping {
    static let step = 30
    static let maxMinutes = 23 * 60 + 30        // 1410 -> 23:30

    static func minutes(hour: Int, minute: Int) -> Int {
        let clampedHour = min(max(hour, 0), 23)
        let clampedMinute = min(max(minute, 0), 59)
        return clampedHour * 60 + clampedMinute
    }

    static func components(minutes: Int) -> (hour: Int, minute: Int) {
        let clamped = min(max(minutes, 0), 23 * 60 + 59)
        return (clamped / 60, clamped % 60)
    }

    static func format(minutes: Int) -> String {
        let comps = components(minutes: minutes)
        return String(format: "%02d:%02d", comps.hour, comps.minute)
    }

    /// 严格向上吸附到下一个 30 分钟整点，封顶 maxMinutes（23:30）。
    static func next(from minutes: Int) -> Int {
        guard minutes < maxMinutes else { return maxMinutes }
        let clamped = max(minutes, 0)
        let candidate = ((clamped / step) + 1) * step
        return min(candidate, maxMinutes)
    }

    /// 严格向下吸附到上一个 30 分钟整点，封底 0（00:00）。
    static func previous(from minutes: Int) -> Int {
        guard minutes > 0 else { return 0 }
        let clamped = min(minutes, 23 * 60 + 59)
        let remainder = clamped % step
        let candidate = remainder == 0 ? (clamped - step) : (clamped - remainder)
        return max(candidate, 0)
    }
}
