//
//  LightweightOnboardingSettings.swift
//  Holo
//
//  轻量新人引导 V1 本地状态
//  仅维护一个 UserDefaults Bool 与新老用户迁移判断，不引入状态机/Core Data/CloudKit。
//

import Foundation

/// 轻量新人引导状态封装。
///
/// 维护完成标记（`completedKey`）、跳过标记（`skippedViaBrowseKey`）与新老用户迁移判断，
/// 不引入状态机 / Core Data / CloudKit。
enum LightweightOnboardingSettings {

    /// 是否已完成轻量 onboarding（含跳过）。
    static let completedKey = "holo_onboarding_lightweight_v1_completed"

    /// V6 首屏是否通过「先逛逛，之后再说」跳过（用于首页轻提示条语义，不进 Core Data / CloudKit）。
    static let skippedViaBrowseKey = "holo_onboarding_v6_skipped_browse_v1"

    /// 当前是否已完成轻量 onboarding。
    static var isCompleted: Bool {
        UserDefaults.standard.bool(forKey: completedKey)
    }

    /// 标记轻量 onboarding 已完成。
    static func markCompleted(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedKey)
    }

    /// 标记是否通过「先逛逛」跳过首屏。
    static func setSkippedViaBrowse(_ skipped: Bool, defaults: UserDefaults = .standard) {
        defaults.set(skipped, forKey: skippedViaBrowseKey)
    }

    static func didSkipViaBrowse(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: skippedViaBrowseKey)
    }

    /// 判断本次进入首页是否需要展示轻量 onboarding。
    ///
    /// 按方案 10.3 节优先级判定，并在命中「旧昵称 onboarding 已完成」时顺带写入新 key
    /// （老用户迁移），避免下次启动重复判定。
    ///
    /// - Parameters:
    ///   - deepLinkPending: 本次进入首页前是否存在待处理 Deep Link。
    ///   - defaults: 注入的 UserDefaults，便于测试。
    ///   - screenshotModeActive: DEBUG 截图模式是否激活（最高优先级跳过）。
    ///   - simulatorValidationActive: 模拟器验收模式是否激活（最高优先级跳过）。
    /// - Returns: 是否需要展示 onboarding。返回 `false` 时可能是已完成、已迁移、
    ///   DEBUG 模式或因 Deep Link 延后。
    static func shouldPresent(
        deepLinkPending: Bool,
        defaults: UserDefaults = .standard,
        screenshotModeActive: Bool = defaultScreenshotModeActive,
        simulatorValidationActive: Bool = defaultSimulatorValidationActive
    ) -> Bool {
        // 1. DEBUG 截图或模拟器验收模式：最高优先级显式跳过。
        if screenshotModeActive || simulatorValidationActive {
            return false
        }
        // 2. 已完成轻量 onboarding：不展示。
        if defaults.bool(forKey: completedKey) {
            return false
        }
        // 3. 旧昵称 onboarding 已完成：视为老用户，写入新 completed key 并跳过。
        if UserDisplayNameSettings(userDefaults: defaults).hasCompletedOnboarding {
            markCompleted(defaults: defaults)
            return false
        }
        // 4. 本次存在待处理 Deep Link：本次不展示，也不写 completed key。
        if deepLinkPending {
            return false
        }
        // 5. 其他情况：展示轻量 onboarding。
        return true
    }
}

// MARK: - DEBUG 验收模式默认值

extension LightweightOnboardingSettings {

    /// DEBUG 截图模式默认读取真实环境标志；Release 恒为 false。
    static var defaultScreenshotModeActive: Bool {
        #if DEBUG
        return HoloAppStoreScreenshotSeeder.isRequested
        #else
        return false
        #endif
    }

    /// 模拟器记忆验收模式默认读取真实环境标志；Release 恒为 false。
    static var defaultSimulatorValidationActive: Bool {
        #if DEBUG
        return HoloMemorySimulatorValidationEnvironment.current != nil
        #else
        return false
        #endif
    }
}
