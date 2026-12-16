//
//  HoloQuotaError.swift
//  Holo
//
//  后端付费额度错误的统一客户端类型。
//

import Foundation

nonisolated struct HoloQuotaErrorResponse: Decodable, Error {
    nonisolated struct Payload: Decodable, Equatable {
        let code: String
        let message: String
        let quotaType: String?
        let tier: String?
        let limit: Int?
        let used: Int?
        let remaining: Int?
        let resetAt: String?
        let period: String?
        let upgradeAvailable: Bool?
        let maxSeconds: Double?
        let actualSeconds: Double?
    }

    let error: Payload
}

nonisolated enum HoloQuotaError: Error, Equatable, LocalizedError {
    case quotaExceeded(payload: HoloQuotaErrorResponse.Payload)
    case asrDurationExceeded(payload: HoloQuotaErrorResponse.Payload)

    var payload: HoloQuotaErrorResponse.Payload {
        switch self {
        case .quotaExceeded(let payload), .asrDurationExceeded(let payload):
            return payload
        }
    }

    var code: String {
        payload.code
    }

    var upgradeAvailable: Bool {
        switch self {
        case .quotaExceeded(let payload), .asrDurationExceeded(let payload):
            return payload.upgradeAvailable ?? false
        }
    }

    var userMessage: String {
        switch self {
        case .quotaExceeded:
            return Self.monthlyCreditsExhaustedMessage(isPlusActive: !upgradeAvailable)
        case .asrDurationExceeded(let payload):
            let seconds = Int(payload.maxSeconds ?? 60)
            return upgradeAvailable
                ? String(localized: "当前单条语音最长支持 \(seconds) 秒，升级 Holo Plus 可扩展至 5 分钟。")
                : String(localized: "单条语音最长支持 \(seconds) 秒，请缩短录音后再试。")
        }
    }

    /// 面向日志的完整诊断信息；用户提示使用 userMessage，避免丢失额度周期和重置时间。
    var diagnosticDescription: String {
        let resetAt = payload.resetAt ?? "unknown"
        return "\(payload.code) quotaType=\(payload.quotaType ?? "unknown") tier=\(payload.tier ?? "unknown") period=\(payload.period ?? "unknown") used=\(payload.used ?? -1)/\(payload.limit ?? -1) remaining=\(payload.remaining ?? -1) resetAt=\(resetAt)"
    }

    var errorDescription: String? {
        userMessage
    }

    static func decode(from data: Data) -> HoloQuotaError? {
        guard let response = try? JSONDecoder().decode(HoloQuotaErrorResponse.self, from: data) else {
            return nil
        }

        switch response.error.code {
        case "QUOTA_EXCEEDED":
            Self.trackExhaustion(response.error)
            return .quotaExceeded(payload: response.error)
        case "ASR_DURATION_EXCEEDED":
            return .asrDurationExceeded(payload: response.error)
        default:
            return nil
        }
    }

    /// 月度积分被后端拒绝时上报 quota_exceeded。客户端没有本地预检，所有入口（识图、对话、
    /// 洞察、语音等）的额度拒绝都由 APIClient 在 decode 这里解码，记这一处即覆盖全部路径；
    /// 用户随后看到付费墙由 paywall_viewed 承接，购买由 paywall_purchase_completed 承接。
    private static func trackExhaustion(_ payload: HoloQuotaErrorResponse.Payload) {
        HoloProductAnalytics.shared.track(.quotaExceeded, [
            "quotaType": payload.quotaType ?? "unknown",
            "tier": payload.tier ?? "unknown",
            "period": payload.period ?? "unknown",
            "used": String(payload.used ?? -1),
            "limit": String(payload.limit ?? -1),
            "remaining": String(payload.remaining ?? -1),
            "upgradeAvailable": (payload.upgradeAvailable ?? false) ? "true" : "false",
        ])
    }

    /// 统一月度 AI 积分用尽文案（本地预检与后端 QUOTA_EXCEEDED 共用同一口径，不暴露单次动作积分标价）。
    static func monthlyCreditsExhaustedMessage(isPlusActive: Bool) -> String {
        isPlusActive
            ? String(localized: "本月的 AI 积分额度已用完，将在下月 1 日自动重置。")
            : String(localized: "本月免费 AI 积分额度已用完，下月 1 日重置；升级 Holo Plus 可享高于免费版10倍用量。")
    }

    static func deepAnalysisExhaustedMessage(isPlusActive: Bool) -> String {
        monthlyCreditsExhaustedMessage(isPlusActive: isPlusActive)
    }

    static func memoryInsightExhaustedMessage(isPlusActive: Bool) -> String {
        monthlyCreditsExhaustedMessage(isPlusActive: isPlusActive)
    }

    static func asrExhaustedMessage(isPlusActive: Bool) -> String {
        monthlyCreditsExhaustedMessage(isPlusActive: isPlusActive)
    }

    static func chatExhaustedMessage(isPlusActive: Bool) -> String {
        monthlyCreditsExhaustedMessage(isPlusActive: isPlusActive)
    }

    static func taskSplitExhaustedMessage(isPlusActive: Bool) -> String {
        monthlyCreditsExhaustedMessage(isPlusActive: isPlusActive)
    }

    static func goalPlanningExhaustedMessage(isPlusActive: Bool) -> String {
        monthlyCreditsExhaustedMessage(isPlusActive: isPlusActive)
    }

    static func visionExhaustedMessage(isPlusActive: Bool) -> String {
        monthlyCreditsExhaustedMessage(isPlusActive: isPlusActive)
    }
}
