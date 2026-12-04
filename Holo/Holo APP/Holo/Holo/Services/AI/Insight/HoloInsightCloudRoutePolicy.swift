//
//  HoloInsightCloudRoutePolicy.swift
//  Holo
//
//  记忆洞察「走云端还是本地」的纯决策 + 自动尝试的失败账本。
//  背景（2026-12-04 洞察可信度方案 §3.2/§3.4）：本地生成要 ~40s，后台任务只有 ~30s，
//  离开 App 即被系统挂起，生产 60% 的洞察请求因此中止。云端生成不依赖 App 存活。
//
//  只依赖 Foundation，输入全部由调用方传入，便于独立测试。
//

import Foundation

// MARK: - 决策

nonisolated enum HoloInsightTrigger: Equatable, Sendable {
    /// 用户在记忆长廊点了生成
    case manual
    /// 系统自动补生成（用户没点按钮）
    case automatic
}

nonisolated enum HoloInsightSkipReason: Equatable, Sendable {
    /// 云端任务位被占（深度分析等在途），不抢占
    case cloudSlotBusy
    /// 洞察额度为 0：静默跳过，避免每次打开 App 都发起必败任务
    case quotaExhausted
    /// 自动尝试本周期失败已达上限，或离上次失败太近
    case autoAttemptLimited
    /// 自动路径不得替用户弹隐私说明，未同意就不自动上传
    case cloudConsentMissing
    /// 免费版不自动生成日/月回放，名额留给周观察
    case freeTierAutoDisallowed
    /// 冷启动权益未落定，不冒险自动消耗名额
    case entitlementUnknown
}

nonisolated enum HoloInsightRoute: Equatable, Sendable {
    /// 交给云端生成，用户可以离开
    case cloud
    /// 本地流式生成（需要停留；仅作云端灰度关闭时的既有行为与未同意云端隐私时的手动兜底）
    case local
    /// 手动触发但还没同意云端隐私 v2：弹说明
    case needsCloudConsent
    case skip(HoloInsightSkipReason)
}

nonisolated struct HoloInsightRouteInput: Equatable, Sendable {
    var trigger: HoloInsightTrigger
    var periodType: MemoryInsightPeriodType
    /// 云端回放接入记忆长廊的灰度开关
    var cloudRolloutEnabled: Bool
    /// 云端隐私 v2（含全局 AI 数据处理同意）
    var cloudConsentGranted: Bool
    /// 洞察额度余量；nil = 未知（放行，由后端兜底）
    var quotaRemaining: Int?
    /// nil = 权益未落定
    var isPlus: Bool?
    var cloudSlotFree: Bool
    /// 自动尝试在本周期的失败次数与最近一次失败时间
    var autoFailureCount: Int = 0
    var lastAutoFailureAt: Date?
    var now: Date = Date()
}

nonisolated enum HoloInsightCloudRoutePolicy {

    static let maxAutoFailuresPerPeriod = 3
    static let autoRetryCooldown: TimeInterval = 10 * 60

    static func decide(_ input: HoloInsightRouteInput) -> HoloInsightRoute {
        switch input.trigger {
        case .manual: return decideManual(input)
        case .automatic: return decideAutomatic(input)
        }
    }

    private static func decideManual(_ input: HoloInsightRouteInput) -> HoloInsightRoute {
        guard input.cloudRolloutEnabled else { return .local }
        guard input.cloudConsentGranted else { return .needsCloudConsent }
        if let remaining = input.quotaRemaining, remaining <= 0 { return .skip(.quotaExhausted) }
        guard input.cloudSlotFree else { return .skip(.cloudSlotBusy) }
        return .cloud
    }

    private static func decideAutomatic(_ input: HoloInsightRouteInput) -> HoloInsightRoute {
        // 免费版只自动生成周观察；日/月回放自动生成是 Plus 能力（免费每周仅 1 个洞察名额）
        if input.periodType != .weekly {
            switch input.isPlus {
            case nil: return .skip(.entitlementUnknown)
            case false?: return .skip(.freeTierAutoDisallowed)
            case true?: break
            }
        }
        // 灰度未开：保持既有的前台自动补偿（本地），但后台任务已不再生成
        guard input.cloudRolloutEnabled else { return .local }

        guard input.cloudConsentGranted else { return .skip(.cloudConsentMissing) }
        if let remaining = input.quotaRemaining, remaining <= 0 { return .skip(.quotaExhausted) }
        guard input.cloudSlotFree else { return .skip(.cloudSlotBusy) }
        if input.autoFailureCount >= maxAutoFailuresPerPeriod { return .skip(.autoAttemptLimited) }
        if let last = input.lastAutoFailureAt,
           input.now.timeIntervalSince(last) < autoRetryCooldown {
            return .skip(.autoAttemptLimited)
        }
        return .cloud
    }
}

// MARK: - 自动尝试的失败账本

/// 云端自动尝试的失败计数（按周期）。用户取消 / 系统中断不算失败，只有服务端判定失败才计入。
nonisolated struct HoloInsightAutoAttemptLedger {

    struct Record: Equatable, Sendable {
        var failureCount: Int
        var lastFailureAt: Date?
    }

    private let defaults: UserDefaults
    private let keyPrefix = "holo.insight.autoAttempt."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func periodKey(_ periodType: MemoryInsightPeriodType, start: Date) -> String {
        "\(periodType.rawValue)|\(Int(start.timeIntervalSince1970))"
    }

    func record(for periodKey: String) -> Record {
        let count = defaults.integer(forKey: keyPrefix + periodKey + ".count")
        let last = defaults.object(forKey: keyPrefix + periodKey + ".last") as? Date
        return Record(failureCount: count, lastFailureAt: last)
    }

    func recordFailure(periodKey: String, at date: Date = Date()) {
        let current = record(for: periodKey)
        defaults.set(current.failureCount + 1, forKey: keyPrefix + periodKey + ".count")
        defaults.set(date, forKey: keyPrefix + periodKey + ".last")
    }

    func reset(periodKey: String) {
        defaults.removeObject(forKey: keyPrefix + periodKey + ".count")
        defaults.removeObject(forKey: keyPrefix + periodKey + ".last")
    }
}
