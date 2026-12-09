//
//  HomeMoonPhaseCoachSettings.swift
//  Holo
//
//  1.2.2 首页默认皮肤切换为「盈亏月相」后的首次引导蒙版判定与状态落盘。
//  仅面向「升级到 1.2.2 且此前从未改过首页皮肤的老用户」，新用户与手动选过皮肤的老用户不打扰。
//

import Foundation

enum HomeMoonPhaseCoachSettings {

    static let stateKey = "holo_home_moonphase_122_coach_state"
    private static let launchArgumentFlag = "-holo_home_moonphase_122_coach_state"

    enum State: String, Equatable {
        case pending
        case dismissed
        case ineligible
    }

    static var defaultIsMacOS: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    static func currentState(defaults: UserDefaults = .standard) -> State? {
        guard let raw = defaults.string(forKey: stateKey) else { return nil }
        return State(rawValue: raw)
    }

    static func hasExplicitLaunchState(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        arguments.contains(launchArgumentFlag)
    }

    static func isSuppressedByLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard !hasExplicitLaunchState(arguments) else { return false }
        if arguments.contains("-\(LightweightOnboardingSettings.completedKey)") {
            return true
        }
        return arguments.contains { $0.hasPrefix("UITEST_") }
    }

    /// 首次启动或回首页时确定资格（幂等，只判定一次并落盘）：
    /// - 曾手动选择过首页皮肤（含主动切回经典光球）：`ineligible`
    /// - 已完成过任意版本新手引导的老用户且从未改过皮肤：`pending`
    /// - 全新安装 1.2.2 新用户：在首启引导写完成标记之前立即锁定为 `ineligible`
    @discardableResult
    static func resolveEligibilityIfNeeded(
        defaults: UserDefaults = .standard,
        screenshotModeActive: Bool = LightweightOnboardingSettings.defaultScreenshotModeActive,
        simulatorValidationActive: Bool = LightweightOnboardingSettings.defaultSimulatorValidationActive,
        isHostedByXCTest: Bool = TestHostEnvironment.isHostedByXCTest,
        processArguments: [String] = ProcessInfo.processInfo.arguments,
        isMacOS: Bool = defaultIsMacOS
    ) -> State? {
        if isMacOS {
            return .ineligible
        }

        if let existing = currentState(defaults: defaults) {
            return existing
        }

        if screenshotModeActive
            || simulatorValidationActive
            || isHostedByXCTest
            || isSuppressedByLaunchArguments(processArguments) {
            return nil
        }

        if defaults.string(forKey: HomeTemplateManager.storageKey) != nil {
            defaults.set(State.ineligible.rawValue, forKey: stateKey)
            return .ineligible
        }

        let isExistingUser = defaults.bool(forKey: LightweightOnboardingSettings.completedKey)
            || UserDisplayNameSettings(userDefaults: defaults).hasCompletedOnboarding

        let resolved: State = isExistingUser ? .pending : .ineligible
        defaults.set(resolved.rawValue, forKey: stateKey)
        return resolved
    }

    static func shouldPresent(
        isHomeVisibleOnTop: Bool,
        deepLinkPending: Bool,
        defaults: UserDefaults = .standard,
        screenshotModeActive: Bool = LightweightOnboardingSettings.defaultScreenshotModeActive,
        simulatorValidationActive: Bool = LightweightOnboardingSettings.defaultSimulatorValidationActive,
        isHostedByXCTest: Bool = TestHostEnvironment.isHostedByXCTest,
        processArguments: [String] = ProcessInfo.processInfo.arguments,
        isMacOS: Bool = defaultIsMacOS
    ) -> Bool {
        guard !isMacOS else { return false }

        if !hasExplicitLaunchState(processArguments) {
            if screenshotModeActive
                || simulatorValidationActive
                || isHostedByXCTest
                || isSuppressedByLaunchArguments(processArguments) {
                return false
            }
        }

        guard let state = resolveEligibilityIfNeeded(
            defaults: defaults,
            screenshotModeActive: screenshotModeActive,
            simulatorValidationActive: simulatorValidationActive,
            isHostedByXCTest: isHostedByXCTest,
            processArguments: processArguments,
            isMacOS: isMacOS
        ) else {
            return false
        }

        guard state == .pending else { return false }
        guard isHomeVisibleOnTop && !deepLinkPending else { return false }
        return true
    }

    static func markDismissed(defaults: UserDefaults = .standard) {
        defaults.set(State.dismissed.rawValue, forKey: stateKey)
    }
}
