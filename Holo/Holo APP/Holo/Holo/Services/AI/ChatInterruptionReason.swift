//
//  ChatInterruptionReason.swift
//  Holo
//
//  聊天流被中断的原因（2026-12-22 P2-08）。服务端只看得到连接断开（499），
//  分不清是用户点停止、被新消息接管、客户端超时还是网络断了；客户端在中断时上报这一项。
//  只含受控枚举，不含任何对话内容。
//

import Foundation

enum ChatInterruptionReason: String {
    /// 用户点了停止
    case userStop = "user_stop"
    /// 用户插话或发了新消息，旧的一轮被新一轮接管
    case superseded = "superseded"
    /// 客户端 300 秒守护超时，强制终止
    case clientTimeout = "client_timeout"
    /// 额度用尽
    case quota = "quota"
    /// 网络不通或超时
    case network = "network"
    /// 服务端或模型返回错误
    case server = "server"
    /// 任务被取消但不是经停止键触发，来源无法确定
    case cancelledUnknown = "cancelled_unknown"

    /// 把一次失败的聊天请求归到中断原因
    static func classify(error: Error) -> ChatInterruptionReason {
        if error is HoloQuotaError { return .quota }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed:
                return .network
            case .cancelled:
                return .cancelledUnknown
            default:
                return .network
            }
        }
        if error is CancellationError { return .cancelledUnknown }
        if let apiError = error as? APIError {
            switch apiError {
            case .networkUnavailable, .timeout: return .network
            case .cancelled: return .cancelledUnknown
            default: return .server
            }
        }
        return .server
    }
}
