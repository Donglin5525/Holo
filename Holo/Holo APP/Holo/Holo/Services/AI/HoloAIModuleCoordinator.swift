//
//  HoloAIModuleCoordinator.swift
//  Holo
//
//  HoloAI 8 大模块统一开关协调器：
//  - 聚合 4 个新增模块开关 + 4 个既有子开关（长期记忆 2 合 1 / 一个发现 / 想法整理 3 合 1 / 周期回顾 2 合 1）
//  - 处理「开启 HoloAI 总开关时默认全开」的一次性安全迁移，不覆盖用户显式关闭决定
//

import Foundation
import Combine

@MainActor
final class HoloAIModuleCoordinator: ObservableObject {

    static let shared = HoloAIModuleCoordinator()

    nonisolated enum Keys {
        static let defaultsMigratedV1 = "holo_ai_module_defaults_migrated_v1"
        static let discoveryUserDisabled = "holo.discovery.userExplicitlyDisabled"
        static let memoryDecisionVersion = "holo_memory_userDecisionVersion_v2"
        static let replayBackgroundAutoGen = "memoryInsight_backgroundAutoGenerationEnabled"
    }

    private let defaults: UserDefaults
    private let moduleSettings: HoloAIModuleSettings
    private let memorySettings: HoloMemorySettings
    private let discoverySettings: DiscoverySettings
    private let insightSettings: MemoryInsightScheduleSettings
    private let consent: HoloAIDataProcessingConsent

    /// 「一个发现」状态 UI 镜像（避免异步 enable/disable 完成前开关回弹闪烁）
    @Published private(set) var discoveryEnabledMirror: Bool
    private var cancellables = Set<AnyCancellable>()

    init(
        defaults: UserDefaults = .standard,
        moduleSettings: HoloAIModuleSettings? = nil,
        memorySettings: HoloMemorySettings? = nil,
        discoverySettings: DiscoverySettings? = nil,
        insightSettings: MemoryInsightScheduleSettings? = nil,
        consent: HoloAIDataProcessingConsent? = nil
    ) {
        self.defaults = defaults
        let resolvedModule = moduleSettings ?? .shared
        let resolvedMemory = memorySettings ?? .shared
        let resolvedDiscovery = discoverySettings ?? .shared
        let resolvedInsight = insightSettings ?? .shared
        let resolvedConsent = consent ?? .shared

        self.moduleSettings = resolvedModule
        self.memorySettings = resolvedMemory
        self.discoverySettings = resolvedDiscovery
        self.insightSettings = resolvedInsight
        self.consent = resolvedConsent
        self.discoveryEnabledMirror = resolvedDiscovery.snapshot().isEnabled

        // 转发底层变化，确保观察 coordinator 的界面（如设置首页行数、HoloAI 设置页）实时刷新
        resolvedModule.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        resolvedMemory.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        resolvedInsight.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        resolvedConsent.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .holoDiscoverySettingsDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.discoveryEnabledMirror = self.discoverySettings.snapshot().isEnabled
                self.objectWillChange.send()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: ThoughtSemanticFeatureFlags.settingsDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .holoAIDataProcessingConsentDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                guard let self else { return }
                if (note.userInfo?["granted"] as? Bool) == true {
                    self.applyDefaultEnablementOnConsentIfNeeded(discoveryService: DiscoveryLocalService.shared)
                }
                self.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    // MARK: - 统一读取

    var isMasterEnabled: Bool {
        consent.isGranted
    }

    func isModuleEnabled(_ module: HoloAIModuleID) -> Bool {
        switch module {
        case .memory:
            return memorySettings.automaticMemoryEnabled || memorySettings.memoryAssistedAnsweringEnabled
        case .discovery:
            return discoveryEnabledMirror
        case .today:
            return moduleSettings.todayBriefEnabled
        case .thoughts:
            return ThoughtSemanticFeatureFlags.enabled(ThoughtSemanticFeatureFlags.automaticKey, in: defaults)
        case .replay:
            return insightSettings.weeklyAutoGenerationEnabled || insightSettings.backgroundAutoGenerationEnabled
        case .finance:
            return moduleSettings.financeAIEnabled
        case .goals:
            return moduleSettings.goalAIEnabled
        case .capture:
            return moduleSettings.captureAndVoiceAIEnabled
        }
    }

    var enabledModuleCount: Int {
        HoloAIModuleID.allCases.filter { isModuleEnabled($0) }.count
    }

    var settingsSummaryText: String {
        guard isMasterEnabled else {
            return String(localized: "已关闭")
        }
        return String(localized: "已开 \(enabledModuleCount)/\(HoloAIModuleID.allCases.count)")
    }

    // MARK: - 统一写入

    func setModule(
        _ module: HoloAIModuleID,
        enabled: Bool,
        discoveryService: (any DiscoveryService)? = nil
    ) {
        switch module {
        case .memory:
            // 2 合 1：同步开启/关闭自动形成记忆与记忆辅助回答
            memorySettings.automaticMemoryEnabled = enabled
            memorySettings.memoryAssistedAnsweringEnabled = enabled

        case .discovery:
            discoveryEnabledMirror = enabled
            if enabled {
                defaults.removeObject(forKey: Keys.discoveryUserDisabled)
            } else {
                defaults.set(true, forKey: Keys.discoveryUserDisabled)
            }
            if let service = discoveryService {
                Task { @MainActor in
                    if enabled {
                        _ = await service.enable(
                            selectedDomains: Set(DiscoverySourceDomain.allCases),
                            confirmTakeoverIfOwnedByOtherDevice: true
                        )
                    } else {
                        await service.disable()
                    }
                    self.discoveryEnabledMirror = self.discoverySettings.snapshot().isEnabled
                    self.objectWillChange.send()
                }
            } else {
                if enabled {
                    try? discoverySettings.enable(domains: Set(DiscoverySourceDomain.allCases))
                } else {
                    discoverySettings.disable()
                }
                discoveryEnabledMirror = discoverySettings.snapshot().isEnabled
            }

        case .today:
            moduleSettings.todayBriefEnabled = enabled

        case .thoughts:
            // 3 合 1：开启时同步开启智能整理、自动形成新主题、显示相关想法；关闭时关总闸
            defaults.set(enabled, forKey: ThoughtSemanticFeatureFlags.automaticKey)
            if enabled {
                defaults.set(true, forKey: ThoughtSemanticFeatureFlags.newTopicsKey)
                defaults.set(true, forKey: ThoughtSemanticFeatureFlags.relatedKey)
            }
            ThoughtSemanticFeatureFlags.settingsChanged()

        case .replay:
            // 2 合 1：同步开启/关闭每周观察与日/月回放自动生成
            insightSettings.weeklyAutoGenerationEnabled = enabled
            insightSettings.backgroundAutoGenerationEnabled = enabled

        case .finance:
            moduleSettings.financeAIEnabled = enabled

        case .goals:
            moduleSettings.goalAIEnabled = enabled
            GoalNotificationService.shared.rescheduleAll()

        case .capture:
            moduleSettings.captureAndVoiceAIEnabled = enabled
        }

        objectWillChange.send()
    }

    func setMasterEnabled(
        _ enabled: Bool,
        discoveryService: (any DiscoveryService)? = nil
    ) {
        if enabled {
            consent.grant()
            applyDefaultEnablementOnConsentIfNeeded(discoveryService: discoveryService)
        } else {
            consent.revoke()
        }
        objectWillChange.send()
    }

    // MARK: - 总开关开启时默认全开（一次性安全迁移，尊重用户显式关闭）

    func applyDefaultEnablementOnConsentIfNeeded(discoveryService: (any DiscoveryService)? = nil) {
        guard consent.isGranted else { return }
        guard !defaults.bool(forKey: Keys.defaultsMigratedV1) else { return }

        // 长期记忆：用户从未主动决策过才默认开启
        if defaults.object(forKey: Keys.memoryDecisionVersion) == nil {
            memorySettings.automaticMemoryEnabled = true
            memorySettings.memoryAssistedAnsweringEnabled = true
        }

        // 一个发现：未被用户显式关闭过才默认开启
        if !discoverySettings.snapshot().isEnabled,
           !defaults.bool(forKey: Keys.discoveryUserDisabled) {
            discoveryEnabledMirror = true
            if let service = discoveryService {
                Task { @MainActor in
                    _ = await service.enable(
                        selectedDomains: Set(DiscoverySourceDomain.allCases),
                        confirmTakeoverIfOwnedByOtherDevice: true
                    )
                    self.discoveryEnabledMirror = self.discoverySettings.snapshot().isEnabled
                    self.objectWillChange.send()
                }
            } else {
                try? discoverySettings.enable(domains: Set(DiscoverySourceDomain.allCases))
                discoveryEnabledMirror = discoverySettings.snapshot().isEnabled
            }
        }

        // 日/月回放自动生成：从未显式设置过则默认开启
        if defaults.object(forKey: Keys.replayBackgroundAutoGen) == nil {
            insightSettings.backgroundAutoGenerationEnabled = true
        }

        defaults.set(true, forKey: Keys.defaultsMigratedV1)
        objectWillChange.send()
    }
}
