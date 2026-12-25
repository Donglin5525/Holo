//
//  HoloAIModuleSettingsTests.swift
//  HoloTests
//
//  HoloAI 8 大模块统一开关、默认开启策略与一次性迁移单元测试。
//

import XCTest
@testable import Holo

@MainActor
final class HoloAIModuleSettingsTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.holo.tests.aiModuleSettings.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testAllEightModulesDefinedWithUniqueIDs() {
        let ids = HoloAIModuleID.allCases
        XCTAssertEqual(ids.count, 8)
        XCTAssertEqual(Set(ids.map(\.rawValue)).count, 8)
        XCTAssertEqual(HoloAIModuleID.coreModules.count, 2)
        XCTAssertEqual(HoloAIModuleID.featureModules.count, 6)
    }

    func testNewModuleSettingsDefaultToTrue() async {
        let settings = HoloAIModuleSettings(defaults: defaults)
        XCTAssertTrue(settings.todayBriefEnabled)
        XCTAssertTrue(settings.financeAIEnabled)
        XCTAssertTrue(settings.goalAIEnabled)
        XCTAssertTrue(settings.captureAndVoiceAIEnabled)

        XCTAssertTrue(HoloAIModuleSettings.isTodayBriefEnabled(in: defaults))
        XCTAssertTrue(HoloAIModuleSettings.isFinanceAIEnabled(in: defaults))
        XCTAssertTrue(HoloAIModuleSettings.isGoalAIEnabled(in: defaults))
        XCTAssertTrue(HoloAIModuleSettings.isCaptureAndVoiceAIEnabled(in: defaults))
    }

    func testNewModuleSettingsPersistIndependently() async {
        let settings = HoloAIModuleSettings(defaults: defaults)
        settings.todayBriefEnabled = false
        settings.financeAIEnabled = false

        let reloaded = HoloAIModuleSettings(defaults: defaults)
        XCTAssertFalse(reloaded.todayBriefEnabled)
        XCTAssertFalse(reloaded.financeAIEnabled)
        XCTAssertTrue(reloaded.goalAIEnabled)
        XCTAssertTrue(reloaded.captureAndVoiceAIEnabled)
    }

    func testMasterOffPreservesIndividualChoices() async {
        let moduleSettings = HoloAIModuleSettings(defaults: defaults)
        let memorySettings = HoloMemorySettings(defaults: defaults)
        let discoverySettings = DiscoverySettings(defaults: defaults)
        let consent = HoloAIDataProcessingConsent(defaults: defaults)
        let coordinator = HoloAIModuleCoordinator(
            defaults: defaults,
            moduleSettings: moduleSettings,
            memorySettings: memorySettings,
            discoverySettings: discoverySettings,
            consent: consent
        )

        coordinator.setMasterEnabled(true)
        coordinator.setModule(.finance, enabled: false)
        XCTAssertFalse(coordinator.isModuleEnabled(.finance))
        XCTAssertTrue(coordinator.isModuleEnabled(.today))

        coordinator.setMasterEnabled(false)
        XCTAssertFalse(coordinator.isMasterEnabled)
        XCTAssertEqual(coordinator.settingsSummaryText, "已关闭")
        // 单独偏好保持不变
        XCTAssertFalse(coordinator.isModuleEnabled(.finance))
        XCTAssertTrue(coordinator.isModuleEnabled(.today))
    }

    func testDefaultEnablementOnConsentEnablesMemoryAndDiscoveryOnce() async {
        let moduleSettings = HoloAIModuleSettings(defaults: defaults)
        let memorySettings = HoloMemorySettings(defaults: defaults)
        let discoverySettings = DiscoverySettings(defaults: defaults)
        let consent = HoloAIDataProcessingConsent(defaults: defaults)
        let coordinator = HoloAIModuleCoordinator(
            defaults: defaults,
            moduleSettings: moduleSettings,
            memorySettings: memorySettings,
            discoverySettings: discoverySettings,
            consent: consent
        )

        // 模拟老用户从未动过记忆与发现开关
        XCTAssertFalse(memorySettings.automaticMemoryEnabled)
        XCTAssertFalse(discoverySettings.snapshot().isEnabled)

        coordinator.setMasterEnabled(true)
        XCTAssertTrue(memorySettings.automaticMemoryEnabled)
        XCTAssertTrue(memorySettings.memoryAssistedAnsweringEnabled)
        XCTAssertTrue(discoverySettings.snapshot().isEnabled)
        XCTAssertTrue(defaults.bool(forKey: HoloAIModuleCoordinator.Keys.defaultsMigratedV1))

        // 之后用户显式关闭「一个发现」，再次触发默认迁移不应覆盖
        coordinator.setModule(.discovery, enabled: false)
        coordinator.applyDefaultEnablementOnConsentIfNeeded()
        XCTAssertFalse(discoverySettings.snapshot().isEnabled)
        XCTAssertTrue(defaults.bool(forKey: HoloAIModuleCoordinator.Keys.discoveryUserDisabled))
    }

    func testReceiptReadinessRespectsFinanceAIModuleFlag() {
        let failure = ReceiptBookingFeaturePolicy.evaluateReadiness(
            consentGranted: true,
            storeReady: true,
            hasActiveAccount: true,
            financeAIEnabled: false
        )
        XCTAssertNotNil(failure)
        XCTAssertEqual(failure?.reason, .failureNotConfigured)
        XCTAssertTrue(failure?.userMessage.contains("财务 AI") ?? false)
    }

    func testResetDiscoveryFeedbackPreservesEnabledState() async {
        let discoverySettings = DiscoverySettings(defaults: defaults)
        try? discoverySettings.enable(domains: Set(DiscoverySourceDomain.allCases))
        XCTAssertTrue(discoverySettings.snapshot().isEnabled)

        let topicStore = DiscoveryTopicStore(defaults: defaults)
        topicStore.markRejected("topic-a")
        topicStore.markDeferred("topic-b")
        XCTAssertTrue(topicStore.rejectedTopics.contains("topic-a"))

        topicStore.resetFeedbackSuppression()
        XCTAssertTrue(topicStore.rejectedTopics.isEmpty)
        XCTAssertTrue(discoverySettings.snapshot().isEnabled)
    }
}
