//
//  APIRequest.swift
//  Holo
//
//  API 请求构建器
//  Builder 模式构建 URLRequest
//

import Foundation

nonisolated struct APIRequest {
    let baseURL: String
    let path: String
    let method: HTTPMethod
    let headers: [String: String]
    let body: Encodable?
    /// 请求级超时覆盖（秒）；nil = 默认 60s。长时延的非流式 AI 调用必须覆盖：
    /// agent 单轮模型时延实测可达 90s+，60s 会导致首试必然超时、重试全部撞
    /// 自己的在途步锁吃 409（2026-09-08 深度分析卡死事故的深层根因）。
    var timeoutInterval: TimeInterval?
    /// 请求体大小上限（字节）。nil = 全局默认 512KB。
    /// 统一预检（2026-11-14 影子引擎 413 实锤后设立）：文本类 AI 上送材料不该超过
    /// 该量级，超限在本地拒绝并带诊断（实际大小/上限/路径），不出网——防止任何
    /// 链路漏写条目约束把超大请求发到服务端吃裸 413。合法大 body 端点（图片 base64
    /// 等）在构造处显式覆盖。
    var bodySizeLimitBytes: Int?

    /// 是否允许 APIClient 的传输层自动重试（网络中断 / 超时 / 5xx 最多 3 次）。
    /// 默认开启。退避节奏由调用方自己掌握的请求必须关闭，否则传输层与业务层重试相乘
    /// （B1，2026-12-19：Apple 设备绑定按 1 / 5 / 30 分钟退避，一次「失败」不该是 4 次外发）。
    var transportRetriesEnabled: Bool

    static let defaultBodySizeLimitBytes = 512 * 1024
    /// 1.2.2+ 统一月度 AI 积分制能力标识：服务端据此区分新版（credits）与老版本（<=1.2.1 legacy）
    static let quotaModeHeader = "x-holo-quota-mode"
    static let quotaModeCreditsValue = "credits"

    init(
        baseURL: String,
        path: String,
        method: HTTPMethod,
        headers: [String: String] = [:],
        body: Encodable? = nil,
        timeoutInterval: TimeInterval? = nil,
        bodySizeLimitBytes: Int? = nil,
        transportRetriesEnabled: Bool = true
    ) {
        self.baseURL = baseURL
        self.path = path
        self.method = method
        self.headers = headers
        self.body = body
        self.timeoutInterval = timeoutInterval
        self.bodySizeLimitBytes = bodySizeLimitBytes
        self.transportRetriesEnabled = transportRetriesEnabled
    }

    nonisolated enum HTTPMethod: String {
        case get = "GET"
        case post = "POST"
        case put = "PUT"
        case delete = "DELETE"
    }

    func toURLRequest() throws -> URLRequest {
        guard let url = URL(string: baseURL + path) else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.timeoutInterval = timeoutInterval ?? 60

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        // App 实际生效语言随所有后端请求上送（zh-Hans/zh-Hant/en），
        // 后端据此注入 AI 输出语言指令；未声明时回落源语言
        request.setValue(
            Bundle.main.preferredLocalizations.first ?? "zh-Hans",
            forHTTPHeaderField: "x-holo-language"
        )
        // 声明支持统一月度 AI 积分制（1.2.2+），确保线上老版本（<=1.2.1）不受影响
        request.setValue(
            Self.quotaModeCreditsValue,
            forHTTPHeaderField: Self.quotaModeHeader
        )

        // 会话关联键（2026-10-19 前后端链路打通）：所有后端请求携带当前分析会话
        // ID，服务端 request_logs / ai_call_logs 记录该列，与 product_events
        // 的 session_id 对齐；无前台会话（后台唤醒）不带此头。
        if let sessionId = HoloAnalyticsSession.currentId {
            request.setValue(sessionId, forHTTPHeaderField: "x-holo-session-id")
        }

        if let body = body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload = try JSONEncoder().encode(body)
            let limit = bodySizeLimitBytes ?? APIRequest.defaultBodySizeLimitBytes
            if payload.count > limit {
                throw APIError.serverError(
                    "请求体 \(payload.count / 1024)KB 超过 \(limit / 1024)KB 上限（\(path)）——材料打包失控，请在链路侧收窄条目数"
                )
            }
            request.httpBody = payload
        }

        return request
    }
}
