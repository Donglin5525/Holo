//
//  HomeMoonPhaseCoachSettingsTests.swift
//  HoloTests
//
//  1.2.2 首页默认切换月相皮肤 + 首次引导蒙版资格判定与默认排序测试。
//

import XCTest
@testable import Holo

final class HomeMoonPhaseCoachSettingsTests: XCTestCase {

    private func makeSuite(_ name: String) -> UserDefaults {
        let suiteName = "HomeMoonPhaseCoachSettingsTests.\(name)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    func testHomeTemplateStyleOrderStartsWithMoonPhase() {
        XCTAssertEqual(HomeTemplateStyle.allCases, [.moonPhase, .classic, .sundial])
    }

    func testExistingUserWithDefaultSkinIsPendingAndPresentsOnHome() {
        let defaults = makeSuite(#function)
        LightweightOnboardingSettings.markCompleted(defaults: defaults)

        let state = HomeMoonPhaseCoachSettings.resolveEligibilityIfNeeded(
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        )
        XCTAssertEqual(state, .pending)

        XCTAssertTrue(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        ))
    }

    func testLegacyDisplayNameOnboardingUserAlsoTriggersCoach() {
        let defaults = makeSuite(#function)
        UserDisplayNameSettings(userDefaults: defaults).markOnboardingCompleted()

        XCTAssertTrue(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        ))
        XCTAssertEqual(HomeMoonPhaseCoachSettings.currentState(defaults: defaults), .pending)
    }

    func testExistingUserWhoManuallyPickedClassicIsIneligible() {
        let defaults = makeSuite(#function)
        LightweightOnboardingSettings.markCompleted(defaults: defaults)
        defaults.set(HomeTemplateStyle.classic.rawValue, forKey: HomeTemplateManager.storageKey)

        XCTAssertFalse(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        ))
        XCTAssertEqual(HomeMoonPhaseCoachSettings.currentState(defaults: defaults), .ineligible)
    }

    func testExistingUserWhoAlreadyPickedMoonPhaseOrSundialIsIneligible() {
        for style in [HomeTemplateStyle.moonPhase, .sundial] {
            let defaults = makeSuite("\(#function).\(style.rawValue)")
            LightweightOnboardingSettings.markCompleted(defaults: defaults)
            defaults.set(style.rawValue, forKey: HomeTemplateManager.storageKey)

            XCTAssertFalse(HomeMoonPhaseCoachSettings.shouldPresent(
                isHomeVisibleOnTop: true,
                deepLinkPending: false,
                defaults: defaults,
                screenshotModeActive: false,
                simulatorValidationActive: false,
                isHostedByXCTest: false,
                processArguments: [],
                isMacOS: false
            ))
            XCTAssertEqual(HomeMoonPhaseCoachSettings.currentState(defaults: defaults), .ineligible)
        }
    }

    func testFreshInstallNewUserLocksIneligibleEvenAfterCompletingOnboarding() {
        let defaults = makeSuite(#function)

        let initial = HomeMoonPhaseCoachSettings.resolveEligibilityIfNeeded(
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        )
        XCTAssertEqual(initial, .ineligible)

        // 用户完成 1.2.2 新手引导后，依然不可触发老用户改版蒙版
        LightweightOnboardingSettings.markCompleted(defaults: defaults)
        UserDisplayNameSettings(userDefaults: defaults).markOnboardingCompleted()

        XCTAssertFalse(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        ))
        XCTAssertEqual(HomeMoonPhaseCoachSettings.currentState(defaults: defaults), .ineligible)
    }

    func testDeepLinkOrNonHomeViewDefersWithoutLosingPendingState() {
        let defaults = makeSuite(#function)
        LightweightOnboardingSettings.markCompleted(defaults: defaults)

        XCTAssertFalse(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: false,
            deepLinkPending: true,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        ))
        XCTAssertEqual(HomeMoonPhaseCoachSettings.currentState(defaults: defaults), .pending)

        // 真正回到首页且无待处理深链时补弹
        XCTAssertTrue(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        ))
    }

    func testDismissedPersistsAcrossLaunches() {
        let defaults = makeSuite(#function)
        LightweightOnboardingSettings.markCompleted(defaults: defaults)

        XCTAssertTrue(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        ))

        HomeMoonPhaseCoachSettings.markDismissed(defaults: defaults)
        XCTAssertEqual(HomeMoonPhaseCoachSettings.currentState(defaults: defaults), .dismissed)

        XCTAssertFalse(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        ))
    }

    func testAutomationModesAndLaunchArgumentsSuppressUnlessExplicitlyPending() {
        let defaults = makeSuite(#function)
        LightweightOnboardingSettings.markCompleted(defaults: defaults)

        XCTAssertFalse(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: true,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: false
        ))
        XCTAssertFalse(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: ["-holo_onboarding_lightweight_v1_completed", "YES"],
            isMacOS: false
        ))

        // 显式传参时用于验收放行
        defaults.set(HomeMoonPhaseCoachSettings.State.pending.rawValue, forKey: HomeMoonPhaseCoachSettings.stateKey)
        XCTAssertTrue(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: ["-holo_onboarding_lightweight_v1_completed", "YES", "-holo_home_moonphase_122_coach_state", "pending"],
            isMacOS: false
        ))
    }

    func testMacOSNeverPresentsCoach() {
        let defaults = makeSuite(#function)
        LightweightOnboardingSettings.markCompleted(defaults: defaults)

        XCTAssertFalse(HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: true,
            deepLinkPending: false,
            defaults: defaults,
            screenshotModeActive: false,
            simulatorValidationActive: false,
            isHostedByXCTest: false,
            processArguments: [],
            isMacOS: true
        ))
    }
}
