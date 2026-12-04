//
//  ScreenshotCaptureSettings.swift
//  Holo
//
//  全能截图捕捉 · 用户偏好设置（默认全开 + 任务/想法默认附原图）
//

import Foundation

enum ScreenshotCaptureSettings {

    private enum Keys {
        static let billEnabled = "screenshotCapture.billEnabled"
        static let taskEnabled = "screenshotCapture.taskEnabled"
        static let thoughtEnabled = "screenshotCapture.thoughtEnabled"
        static let attachOriginalImage = "screenshotCapture.attachOriginalImage"
        static let notificationsEnabled = "screenshotCapture.notificationsEnabled"
    }

    static var billEnabled: Bool {
        get { readBool(Keys.billEnabled, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.billEnabled) }
    }

    static var taskEnabled: Bool {
        get { readBool(Keys.taskEnabled, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.taskEnabled) }
    }

    static var thoughtEnabled: Bool {
        get { readBool(Keys.thoughtEnabled, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.thoughtEnabled) }
    }

    /// 任务与想法默认附原图（压缩后入库，随 iCloud 同步）
    static var attachOriginalImageEnabled: Bool {
        get { readBool(Keys.attachOriginalImage, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.attachOriginalImage) }
    }

    static var notificationsEnabled: Bool {
        get { readBool(Keys.notificationsEnabled, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.notificationsEnabled) }
    }

    /// 供服务端请求使用的启用域列表，结合快捷指令显式范围取交集
    static func enabledDomains(for scope: ScreenshotCaptureScope) -> [String] {
        switch scope {
        case .auto:
            var domains: [String] = []
            if billEnabled { domains.append("bill") }
            if taskEnabled { domains.append("task") }
            if thoughtEnabled { domains.append("thought") }
            return domains.isEmpty ? ["bill", "task", "thought"] : domains
        case .billOnly:
            return ["bill"]
        case .taskOnly:
            return ["task"]
        case .thoughtOnly:
            return ["thought"]
        }
    }

    private static func readBool(_ key: String, default fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil
            ? fallback
            : UserDefaults.standard.bool(forKey: key)
    }
}
