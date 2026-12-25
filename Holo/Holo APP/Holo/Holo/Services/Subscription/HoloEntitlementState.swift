//
//  HoloEntitlementState.swift
//  Holo
//
//  会员权益的客户端展示状态；正式权益仍以服务端校验为准。
//

import Combine
import Foundation
import OSLog

@MainActor
final class HoloEntitlementState: ObservableObject {
    static let shared = HoloEntitlementState()

    @Published private(set) var tier: HoloSubscriptionTier = .free
    @Published private(set) var isPlusActive = false
    @Published private(set) var productId: String?
    @Published private(set) var expiresAt: Date?
    @Published private(set) var quotas: [String: HoloQuotaSnapshot] =
        HoloEntitlementState.acceptanceQuotas(for: .free)
    @Published private(set) var source: HoloEntitlementSource = .backend
    @Published private(set) var acceptanceMode: HoloAcceptanceMode = .followPurchase
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastErrorMessage: String?

    /// 本进程是否已完成过一次权益刷新（不论成败）。false = 冷启动空窗期：内存里的档位
    /// 只是磁盘上的旧快照（续订空档落盘的免费态、不落盘的内部验收态），Plus 门禁应等
    /// 刷新落定再判，别拿过期快照把会员拦在付费墙外。
    var hasSettledStatus = false

    private(set) var hasDirectPurchase = false

    private static let cacheKey = "holo.entitlement.snapshot.v1"
    private static let logger = Logger(subsystem: "com.holo.app", category: "Subscription")

    private init() {
        // 冷启动先恢复上次成功刷新的权益快照：断网/弱网冷启动时 Plus 用户
        // 不被误当免费版（付费墙误弹、语音 60 秒截断）。正式权益仍以服务端校验为准。
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode(CachedEntitlementSnapshot.self, from: data),
           !cached.isPlusActive || cached.directPurchase == true ||
             Self.canRestoreSharedCache(cached) {
            hasDirectPurchase = cached.directPurchase == true
            tier = HoloSubscriptionTier(rawValue: cached.tier) ?? .free
            isPlusActive = cached.isPlusActive
            productId = cached.productId
            expiresAt = cached.expiresAt
            quotas = cached.quotas
            source = .backend
            acceptanceMode = cached.acceptanceModeRaw.flatMap(HoloAcceptanceMode.init(rawValue:)) ?? .followPurchase
        }
        Self.logger.log("权益冷启动快照 plus=\(self.isPlusActive ? 1 : 0)")
    }

    // 此文件同时编入小组件，仅读取绑定进度中的非敏感字段，不引入登录服务。
    private struct LinkSnapshot: Decodable {
        let linkGeneration: Int
        let signedOut: Bool
        let linkedTokenFingerprint: String?
        let pendingUnlinkSource: String?
    }

    private static func canRestoreSharedCache(_ snapshot: CachedEntitlementSnapshot) -> Bool {
        guard let data = UserDefaults.standard.data(forKey: "holo.appleDeviceLink.progress") else {
            return snapshot.sharingGeneration == nil
        }
        guard let progress = try? JSONDecoder().decode(LinkSnapshot.self, from: data),
              !progress.signedOut, progress.pendingUnlinkSource == nil else { return false }
        if let saved = snapshot.sharingGeneration {
            return saved > 0 && progress.linkGeneration == saved && progress.linkedTokenFingerprint != nil
        }
        return progress.linkGeneration == 0 || progress.linkedTokenFingerprint != nil
    }

    func apply(status: HoloSubscriptionStatusResponse, directPurchase: Bool = false, sharingGeneration: Int = 0) {
        hasDirectPurchase = directPurchase && status.isPlusActive
        let wasPlusActive = isPlusActive
        tier = HoloSubscriptionTier(rawValue: status.tier) ?? .free
        isPlusActive = status.isPlusActive
        productId = status.productId
        expiresAt = status.expiresAt.flatMap(Self.parseISODate)
        quotas = status.quotas
        source = status.source == "acceptance" ? .acceptance : .backend
        acceptanceMode = HoloAcceptanceMode(rawValue: status.acceptanceMode ?? "")
            ?? (source == .acceptance ? (tier == .plus ? .plus : .free) : .followPurchase)
        lastErrorMessage = nil
        persistSnapshotIfBackend(sharingGeneration: sharingGeneration)
        if wasPlusActive != isPlusActive {
            // 档位翻转留痕：真机上「会员被当免费版」取证靠这一行
            Self.logger.log("权益档位变化 plus=\(wasPlusActive ? 1 : 0) → \(self.isPlusActive ? 1 : 0)，来源 \(String(describing: self.source), privacy: .public)")
        }
    }

    /// 一次权益刷新结束时调用（成功、失败、超时都算）
    func markStatusAttemptFinished() {
        hasSettledStatus = true
    }

    /// Plus 门禁的冷启动空窗期等待：刷新落定或超时即返回（超时后按现有快照判）
    func waitForFirstStatus(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !hasSettledStatus, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// 仅缓存正式权益；内部验收态（acceptance）不落盘，避免验收残留污染正式启动
    private func persistSnapshotIfBackend(sharingGeneration: Int = 0) {
        guard source == .backend else { return }
        let snapshot = CachedEntitlementSnapshot(
            tier: tier.rawValue,
            isPlusActive: isPlusActive,
            productId: productId,
            expiresAt: expiresAt,
            quotas: quotas,
            acceptanceModeRaw: acceptanceMode.rawValue,
            directPurchase: hasDirectPurchase,
            sharingGeneration: sharingGeneration
        )
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }

    func setRefreshing(_ value: Bool) {
        isRefreshing = value
    }

    #if DEBUG
    /// App Store 截图摆拍专用：本地直接按 Plus 展示，不落盘（截图模式不与服务端同步权益）。
    func applyScreenshotPlusOverride() {
        tier = .plus
        isPlusActive = true
        productId = nil
        expiresAt = nil
        quotas = HoloEntitlementState.acceptanceQuotas(for: .plus)
        source = .backend
        lastErrorMessage = nil
    }
    #endif

    func setError(_ message: String?) {
        lastErrorMessage = message
    }

    /// 切换或退出 Apple 账号时立即隔离共享来源的会员权益（B1，2026-12-19）。
    /// 本机直购独立于登录态，共享来源必须同步清除快照。
    func isolateBackendPlusForAccountChange() {
        guard source == .backend, isPlusActive, !hasDirectPurchase else { return }
        tier = .free
        isPlusActive = false
        productId = nil
        expiresAt = nil
        quotas = Self.acceptanceQuotas(for: .free)
        UserDefaults.standard.removeObject(forKey: Self.cacheKey)
        Self.logger.log("切换 Apple 账号：已隔离共享来源的会员权益，等待服务端对账")
    }

    /// 旧缓存没有来源时，仅凭 StoreKit 当前有效交易恢复，不复制旧主体的积分余额。
    func restoreVerifiedLocalPurchase() {
        tier = .plus
        isPlusActive = true
        hasDirectPurchase = true
        quotas = Self.acceptanceQuotas(for: .plus)
        persistSnapshotIfBackend()
    }

    /// 统一月度 AI 积分池（优先读服务端下发的 quotas["credits"]，冷启动/离线兜底按档位 60/1,000）
    var creditQuota: HoloQuotaSnapshot {
        if let snapshot = quotas["credits"] {
            return snapshot
        }
        let limit = isPlusActive ? 1000 : 60
        return HoloQuotaSnapshot(limit: limit, used: 0, remaining: limit, period: "month")
    }

    /// 当前会员档位下的单条语音最长可识别秒数（客户端 ASR 时长的唯一来源）。
    /// 优先用服务端下发的 quotas["asr"].maxSeconds，兜底按档位 60/300。
    var currentAsrMaxSeconds: TimeInterval {
        if let seconds = quotas["asr"]?.maxSeconds, seconds > 0 {
            return seconds
        }
        return isPlusActive ? 300 : 60
    }

    private static func acceptanceQuotas(for tier: HoloSubscriptionTier) -> [String: HoloQuotaSnapshot] {
        // 数值与后端 quotaPolicy.js 对齐（统一月度积分池 Free 60 / Plus 1000）；仅为冷启动/服务端不可达时的展示兜底
        let creditLimit = tier == .plus ? 1000 : 60
        var result: [String: HoloQuotaSnapshot] = [
            "credits": HoloQuotaSnapshot(limit: creditLimit, used: 0, remaining: creditLimit, period: "month"),
            "asr": HoloQuotaSnapshot(
                limit: creditLimit,
                used: 0,
                remaining: creditLimit,
                period: "month",
                maxSeconds: tier == .plus ? 300 : 60
            ),
        ]
        let actionKeys = [
            "chat",
            "deepAnalysis",
            "naturalLanguageFinance",
            "naturalLanguageTask",
            "memoryInsight",
            "lifePlan",
            "taskSplit",
            "vision",
        ]
        for key in actionKeys {
            result[key] = HoloQuotaSnapshot(limit: creditLimit, used: 0, remaining: creditLimit, period: "month")
        }
        return result
    }

    private static func parseISODate(_ value: String) -> Date? {
        isoDateFormatterWithFractionalSeconds.date(from: value) ?? isoDateFormatter.date(from: value)
    }

    private static let isoDateFormatterWithFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

/// 权益磁盘快照：仅用于冷启动兜底展示，服务端仍是权益唯一事实源
private struct CachedEntitlementSnapshot: Codable {
    let tier: String
    let isPlusActive: Bool
    let productId: String?
    let expiresAt: Date?
    let quotas: [String: HoloQuotaSnapshot]
    let acceptanceModeRaw: String?
    let directPurchase: Bool?
    let sharingGeneration: Int?
}

struct HoloQuotaSnapshot: Codable, Equatable {
    let limit: Int
    let used: Int
    let remaining: Int
    let period: String?
    let resetAt: String?
    let maxSeconds: Double?

    init(
        limit: Int,
        used: Int,
        remaining: Int,
        period: String? = nil,
        resetAt: String? = nil,
        maxSeconds: Double? = nil
    ) {
        self.limit = limit
        self.used = used
        self.remaining = remaining
        self.period = period
        self.resetAt = resetAt
        self.maxSeconds = maxSeconds
    }
}

struct HoloSubscriptionProductsResponse: Decodable {
    let plusMonthly: String
    let plusYearly: String
}

struct HoloSubscriptionStatusResponse: Decodable {
    let tier: String
    let isPlusActive: Bool
    let productId: String?
    let expiresAt: String?
    let products: HoloSubscriptionProductsResponse
    let quotas: [String: HoloQuotaSnapshot]
    let source: String?
    let acceptanceMode: String?
    /// 服务端可控的行为开关（P2：admin 修改即生效，客户端随订阅状态刷新应用）
    let featureFlags: [String: Bool]?
}
