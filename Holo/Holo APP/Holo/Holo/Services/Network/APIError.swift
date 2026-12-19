//
//  APIError.swift
//  Holo
//
//  API 错误枚举
//  统一的网络请求错误类型
//

import Foundation

enum APIError: LocalizedError {
    case invalidURL
    case networkUnavailable
    case httpError(statusCode: Int, message: String)
    case decodingError(Error)
    case rateLimited(String?)
    case timeout
    case cancelled
    case serverError(String)
    case backendError(statusCode: Int, code: String?, message: String, requestId: String?)
    /// §8.2：409 STEP_IN_PROGRESS——后端同一 step 正在处理中，幂等协议退避重试
    case stepInProgress(String?)
    /// §8.2：409 STEP_ID_CONFLICT——同一 stepID 提交了不同 payload（终态协议错误，不重试）
    case stepIdConflict(String?)
    /// S01：401 设备会话缺失/失效（DEVICE_SESSION_REQUIRED / INVALID_DEVICE_SESSION）
    /// ——刷新设备会话后重试一次可恢复；主体不匹配（403）不走此通道
    case deviceSessionRejected
    /// B1（2026-12-19）：401 INVALID_APPLE_IDENTITY——Apple 身份令牌被服务端拒绝
    /// （过期 / 受众不符 / 签名无效）。同一凭证不可重试，需重新授权 Apple 账号。
    case appleIdentityRejected
    /// B1：503 APPLE_IDENTITY_UNAVAILABLE——Apple 公钥服务暂不可用。
    /// 是外部依赖故障不是凭证问题：保留待同步、退避后再试；传输层不自动重试。
    case appleIdentityUnavailable
    /// B1：409 APPLE_LINK_STALE——本次绑定/解绑所属的登录已被更新的登录覆盖。
    /// currentGeneration 为服务端当前写入代次，供客户端对齐后决定是否重发。
    case appleLinkStale(currentGeneration: Int?)
    /// B3（2026-12-19）：想法后台入口的等待类 429——保留后端受控原因、作用范围与恢复时间。
    /// 只在 `/v1/thoughts/` 路径抛出；其余路径的 429 仍是 `.rateLimited`，既有调用方行为不变。
    /// 四类等待必须区分：分钟限频、日预算、月预算、同一证据冷却——恢复时间各不相同。
    case thoughtRateLimited(code: String, reason: String?, scope: String?, resetAt: Date?, message: String?)

    /// 是否为「等待类」429：通用形态与想法入口的结构化形态都算。调用方据此暂停 / 不重试。
    var isRateLimited: Bool {
        switch self {
        case .rateLimited, .thoughtRateLimited: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "无效的 API 地址")
        case .networkUnavailable:
            return String(localized: "网络不可用，请检查网络连接")
        case .httpError(_, let message):
            return message
        case .decodingError(let error):
            return String(localized: "数据解析失败：\(error.localizedDescription)")
        case .rateLimited(let message):
            return message ?? String(localized: "今天的 AI 使用次数已达上限，稍后再试")
        case .timeout:
            return String(localized: "请求超时，请稍后重试")
        case .cancelled:
            return String(localized: "请求已取消")
        case .serverError(let message):
            return message
        case .backendError(_, _, let message, _):
            return message
        case .stepInProgress(let message):
            return message ?? String(localized: "相同请求正在后端处理中，稍后重试")
        case .stepIdConflict(let message):
            return message ?? String(localized: "请求步标识冲突：同一 step 提交了不同内容")
        case .deviceSessionRejected:
            return String(localized: "安全校验失败，请重试")
        case .appleIdentityRejected:
            return String(localized: "Apple 账号验证未通过，请重新登录")
        case .appleIdentityUnavailable:
            return String(localized: "Apple 账号服务暂时不可用，稍后会自动重试")
        case .appleLinkStale:
            return String(localized: "登录状态已更新")
        case .thoughtRateLimited(_, _, let scope, _, let message):
            // 日额度不是月积分：按后端给出的作用范围说清楚等多久
            if let message, !message.isEmpty { return message }
            switch scope {
            case "subject_day", "global_day": return String(localized: "今天的自动整理额度已用完，明天会自动恢复")
            case "subject_month", "global_month": return String(localized: "本月 AI 积分已用完，下月 1 日重置后继续")
            default: return String(localized: "整理请求稍密，稍候自动继续")
            }
        }
    }

    /// 连接层失败（断网/请求超时）：调用内容根本没到达后端。
    /// 与 isRetryable 的区别：这类错误重试耗尽后应回退待重做状态等网络恢复，
    /// 而不是进失败终态——飞行模式写笔记、地铁弱网都是这个场景。
    var isConnectivityLoss: Bool {
        switch self {
        case .networkUnavailable, .timeout:
            return true
        default:
            return false
        }
    }

    /// 是否可重试
    var isRetryable: Bool {
        switch self {
        case .networkUnavailable, .timeout, .serverError:
            return true
        // B1 的三类绑定错误都不在传输层重试：凭证被拒不可重试；公钥服务不可用与登录冲突
        // 由绑定协调器按 1 / 5 / 30 分钟退避，避免与传输层重试相乘
        case .appleIdentityRejected, .appleIdentityUnavailable, .appleLinkStale, .thoughtRateLimited:
            return false
        case .rateLimited:
            // 429 一律不自动重试：当日限流语义下重试毫无意义，
            // 1+2+4 秒盲重试只会 4 倍放大请求量冲击设备限流窗口（想法批量整理尤其敏感）。
            return false
        case .backendError(let statusCode, let code, _, _):
            // 模型输出结构/流完整性问题不能在 HTTP 层拿同一 payload 盲重放：
            // Agent runtime 会把它计为一轮，生成带纠错上下文的新 step，再按用户轮数预算继续。
            // 洞察类同理，后端已做过其自身的受控重试。
            let outputContractCodes = [
                "EMPTY_MODEL_RESPONSE",
                "TRUNCATED_MODEL_RESPONSE",
                "INVALID_INSIGHT_JSON",
                "INVALID_AGENT_JSON",
                "MODEL_OUTPUT_INVALID",
                "UPSTREAM_SSE_INVALID_FRAME",
                "UPSTREAM_SSE_INCOMPLETE"
            ]
            return statusCode >= 500 && !outputContractCodes.contains(code ?? "")
        case .httpError(let statusCode, _):
            // 429 一律不自动重试：限流窗口内的 1+2+4 秒盲重试只会加重限流，
            // 若后端按请求计费还可能重复扣额度；quota 格式的 429 在上游已提前抛出不至此
            return statusCode >= 500
        default:
            return false
        }
    }

    var diagnosticCategory: String {
        switch self {
        case .backendError(_, let code, _, _): return code ?? "BACKEND_ERROR"
        case .timeout: return "TIMEOUT"
        case .networkUnavailable: return "NETWORK_UNAVAILABLE"
        case .rateLimited: return "RATE_LIMITED"
        case .cancelled: return "CANCELLED"
        case .decodingError: return "DECODING_ERROR"
        case .httpError(let statusCode, _): return "HTTP_\(statusCode)"
        case .invalidURL: return "INVALID_URL"
        case .serverError: return "SERVER_ERROR"
        case .stepInProgress: return "STEP_IN_PROGRESS"
        case .stepIdConflict: return "STEP_ID_CONFLICT"
        case .deviceSessionRejected: return "DEVICE_SESSION_REJECTED"
        case .appleIdentityRejected: return "APPLE_IDENTITY_REJECTED"
        case .appleIdentityUnavailable: return "APPLE_IDENTITY_UNAVAILABLE"
        case .appleLinkStale: return "APPLE_LINK_STALE"
        case .thoughtRateLimited(let code, _, _, _, _): return code
        }
    }

    var requestId: String? {
        if case .backendError(_, _, _, let requestId) = self { return requestId }
        return nil
    }
}
