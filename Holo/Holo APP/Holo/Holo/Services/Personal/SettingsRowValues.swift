//
//  SettingsRowValues.swift
//  Holo
//
//  设置主页各属性行右侧当前值、iCloud 同步状态大字与上次同步时间格式化纯函数。
//  全部日期格式使用 DateFormatter + zh_CN，不调用 Date.formatted()。
//

import Foundation

nonisolated enum SettingsRowValues {
    enum SyncAccount: Equatable {
        case available
        case noAccount
        case other
    }

    struct SyncInput: Equatable {
        var isCloudKitAvailable: Bool
        var hasError: Bool
        var isSyncing: Bool
        var isInitialSyncPending: Bool
        var account: SyncAccount
    }

    enum HeadlineTone: Equatable {
        case normal
        case muted
        case problem
    }

    static func notificationValue(
        authorized: Bool,
        dailyEnabled: Bool,
        dailyTime: (hour: Int, minute: Int),
        enabledCount: Int
    ) -> String {
        guard authorized else { return String(localized: "未开启") }
        if dailyEnabled {
            let hh = String(format: "%02d", dailyTime.hour)
            let mm = String(format: "%02d", dailyTime.minute)
            return String(localized: "每天 \(hh):\(mm)")
        }
        if enabledCount > 0 {
            return String(localized: "\(enabledCount) 项已开启")
        }
        return String(localized: "已关闭")
    }

    static func iCloudValue(_ input: SyncInput) -> String {
        guard input.isCloudKitAvailable else { return String(localized: "未启用") }
        if input.hasError { return String(localized: "有问题") }
        if input.isSyncing { return String(localized: "同步中") }
        if input.isInitialSyncPending { return String(localized: "等待首次同步") }
        switch input.account {
        case .available: return String(localized: "已同步")
        case .noAccount: return String(localized: "未登录")
        case .other: return String(localized: "检查中")
        }
    }

    static func syncHeadline(_ input: SyncInput) -> (title: String, tone: HeadlineTone) {
        guard input.isCloudKitAvailable else {
            return (String(localized: "当前构建未启用 iCloud 同步"), .muted)
        }
        if input.hasError { return (String(localized: "同步遇到问题"), .problem) }
        if input.isSyncing { return (String(localized: "正在同步"), .normal) }
        if input.isInitialSyncPending { return (String(localized: "正在等待首次同步"), .normal) }
        switch input.account {
        case .available: return (String(localized: "已同步"), .normal)
        case .noAccount: return (String(localized: "未登录 iCloud"), .muted)
        case .other: return (String(localized: "正在检查 iCloud 状态"), .muted)
        }
    }

    static func syncLastTimeText(last: Date?, now: Date, calendar: Calendar) -> String? {
        guard let last else { return nil }
        let timeFormatter = makeFormatter("HH:mm", timeZone: calendar.timeZone)
        let timeString = timeFormatter.string(from: last)

        if calendar.isDate(last, inSameDayAs: now) || last > now {
            return String(localized: "今天 \(timeString)")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(last, inSameDayAs: yesterday) {
            return String(localized: "昨天 \(timeString)")
        }
        let lastYear = calendar.component(.year, from: last)
        let nowYear = calendar.component(.year, from: now)
        if lastYear == nowYear {
            let formatter = makeFormatter("M月d日 HH:mm", timeZone: calendar.timeZone)
            return formatter.string(from: last)
        }
        let formatter = makeFormatter("yyyy年M月d日 HH:mm", timeZone: calendar.timeZone)
        return formatter.string(from: last)
    }

    static func appLockValue(enabled: Bool) -> String {
        enabled ? String(localized: "已开启") : String(localized: "未开启")
    }

    static func aiConsentValue(granted: Bool) -> String {
        granted ? String(localized: "已授权") : String(localized: "未授权")
    }

    static func thoughtScopeValue(tagCount: Int?) -> String? {
        guard let tagCount else { return nil }
        guard tagCount > 0 else { return String(localized: "还没有") }
        return String(localized: "\(tagCount) 个标签")
    }

    static func stickerValue(count: Int) -> String? {
        guard count > 0 else { return nil }
        return String(localized: "\(count) 个")
    }

    static func dataRecordsValue(total: Int?) -> String? {
        guard let total else { return nil }
        return String(localized: "\(total) 条记录")
    }

    static func calendarValue(sourceCount: Int?) -> String? {
        guard let sourceCount else { return nil }
        guard sourceCount > 0 else { return String(localized: "未接入") }
        return String(localized: "已接入 \(sourceCount) 个")
    }

    static func versionValue(short: String?) -> String {
        guard let short, !short.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "-"
        }
        return short
    }

    static func appearanceSwatchTitle(_ setting: DarkModeSetting) -> String {
        switch setting {
        case .system: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }

    private static func makeFormatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}
