//
//  APIClient.swift
//  Holo
//
//  API 客户端
//  URLSession 封装，支持普通请求和 SSE 流式请求
//

import Foundation
import os.log

nonisolated final class APIClient {

    static let shared = APIClient()

    private let logger = Logger(subsystem: "com.holo.app", category: "APIClient")
    private let urlSession: URLSession
    private let maxRetries = 3
    /// STEP_IN_PROGRESS 退避序列：入参为第几次重试（1 起），默认指数 2^n 秒。
    /// 步锁重试预算（次数×间隔）须覆盖 agent 单轮上游时延，见 sendWithResponse 注释。
    var stepInProgressDelayForAttempt: (Int) -> TimeInterval = { pow(2.0, Double($0)) }

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        // 活跃流的总时长上限：需高于 ChatViewModel 的流式 watchdog（300s），
        // 否则长分析回复会先被 URLSession 掐断；对普通请求无影响（它们由 60s 请求超时约束）
        config.timeoutIntervalForResource = 360
        self.urlSession = URLSession(configuration: config)
    }

    /// 测试注入用（§8.2 step 幂等重试验证：配 MockURLProtocol 的 session）。
    init(urlSession: URLSession) {
        self.urlSession = urlSession
    }

    // MARK: - 普通请求

    struct Response<Value> {
        let value: Value
        let httpResponse: HTTPURLResponse
    }

    /// 发送普通 API 请求，支持指数退避重试
    func send<T: Decodable>(_ request: APIRequest) async throws -> T {
        let response: Response<T> = try await sendWithResponse(request)
        return response.value
    }

    /// 发送请求并保留响应头，供内部诊断关联 requestId。
    /// 重试归并（Phase 4 任务5）：APIClient 是唯一 HTTP 重试层；
    /// 409 STEP_IN_PROGRESS 是幂等协议的一部分，走独立退避计数（不挤占普通重试预算）。
    func sendWithResponse<T: Decodable>(_ request: APIRequest) async throws -> Response<T> {
        var attempt = 0
        var stepInProgressRetries = 0
        // 预算必须盖过「本 step 的上游仍在算」的窗口：agent 单轮模型时延 30-60s，
        // 首试瞬断后重试会在锁放行前连续吃 409（2026-09-08 实测：2/4/8 共 14s
        // 不够，耗尽后旧代码静默上抛致任务卡死）。5 次 2/4/8/16/32 ≈ 62s 覆盖，
        // 上游算完即幂等命中秒回；仍耗尽则由 runLoop 落 failed 终态如实收尾。
        let maxStepInProgressRetries = 5
        // 步锁退避序列（测试注入零延迟用）
        let stepInProgressDelay = stepInProgressDelayForAttempt
        // 设备会话 401 刷新重试只做一次（S01）
        var didRetryAfterSessionRefresh = false

        while true {
            do {
                var urlRequest = try request.toURLRequest()
                await HoloDeviceSessionManager.shared.attachAuthorization(to: &urlRequest)

                logger.debug("API 请求: \(request.method.rawValue) \(request.baseURL)\(request.path)")

                let (data, response) = try await urlSession.data(for: urlRequest)

                try validateHTTPResponse(response, data: data)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw APIError.networkUnavailable
                }

                let decoded = try JSONDecoder().decode(T.self, from: data)
                return Response(value: decoded, httpResponse: httpResponse)
            } catch let error as APIError {
                // S01 设备会话被拒（服务端强制开关开启后会话缺失/失效）：刷新会话重试一次，
                // 不占普通重试预算；主体不匹配（403）不属于可刷新问题，走原错误上抛。
                if case .deviceSessionRejected = error, !didRetryAfterSessionRefresh {
                    didRetryAfterSessionRefresh = true
                    HoloDeviceSessionManager.shared.invalidate()
                    continue
                }

                // §8.2：STEP_IN_PROGRESS——后端正在处理同一 step，独立退避重试同一请求
                if case .stepInProgress = error, stepInProgressRetries < maxStepInProgressRetries {
                    stepInProgressRetries += 1
                    let delay = stepInProgressDelay(stepInProgressRetries)
                    logger.warning("后端 step 处理中，\(delay)秒后重试同一请求（第\(stepInProgressRetries)次）")
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }

                // 仅对可重试的错误进行重试。调用方自管退避的请求关闭传输层重试，一次失败只外发一次
                if error.isRetryable && request.transportRetriesEnabled && attempt < maxRetries {
                    attempt += 1
                    let delay = pow(2.0, Double(attempt - 1))
                    logger.warning("请求失败，\(delay)秒后重试（第\(attempt)次）：\(error.errorDescription ?? "")")
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw error
            } catch let urlError as URLError {
                // 取消（后台租约被收回 / 用户点停止传导的 cancel）不是网络故障，
                // 不得重试——否则暂停/取消语义之后请求还会被悄悄重发若干轮，
                // 与流式路径的 onTermination 语义对齐。
                if urlError.code == .cancelled {
                    throw CancellationError()
                }
                let apiError: APIError = urlError.code == .timedOut ? .timeout : .networkUnavailable
                if apiError.isRetryable && request.transportRetriesEnabled && attempt < maxRetries {
                    attempt += 1
                    let delay = pow(2.0, Double(attempt - 1))
                    logger.warning("网络请求中断，\(delay)秒后重试（第\(attempt)次，\(urlError.code.rawValue)）")
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw apiError
            } catch {
                throw error
            }
        }
    }

    // MARK: - SSE 流式请求

    /// 发送 SSE 流式请求，支持超时重试
    /// 网络请求和 SSE 解码在后台 Task 中执行，只将解码后的纯字符串通过 AsyncThrowingStream 传递
    func sendStreaming(
        _ request: APIRequest,
        onResponse: (@Sendable (HTTPURLResponse) -> Void)? = nil
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var lastError: Error?

                for attempt in 0...maxRetries {
                    var didYieldContent = false
                    do {
                        var urlRequest = try request.toURLRequest()
                        await HoloDeviceSessionManager.shared.attachAuthorization(to: &urlRequest)

                        if attempt > 0 {
                            logger.debug("SSE 流式重试（第\(attempt)次）: \(request.baseURL)\(request.path)")
                        } else {
                            logger.debug("SSE 流式请求: \(request.baseURL)\(request.path)")
                        }

                        let (bytes, response) = try await urlSession.bytes(for: urlRequest)
                        if let httpResponse = response as? HTTPURLResponse,
                           !(200...299).contains(httpResponse.statusCode) {
                            var errorData = Data()
                            for try await byte in bytes {
                                errorData.append(byte)
                                if errorData.count >= 64 * 1024 { break }
                            }
                            try validateHTTPResponse(response, data: errorData)
                        }
                        try validateHTTPResponse(response, data: nil)
                        if let httpResponse = response as? HTTPURLResponse {
                            onResponse?(httpResponse)
                        }

                        var parser = SSEParser()

                        for try await line in bytes.lines {
                            try Task.checkCancellation()

                            if let content = parser.parse(line) {
                                didYieldContent = true
                                continuation.yield(content)
                            }
                        }

                        continuation.finish()
                        return
                    } catch let error as APIError {
                        lastError = error
                        // 已向上游交付过内容后不能在同一流里重放，否则会把
                        // “第一次的半截 JSON + 第二次的完整 JSON”拼成无法解析的数据。
                        if !didYieldContent, error.isRetryable && attempt < maxRetries {
                            let delay = pow(2.0, Double(attempt))
                            logger.warning("SSE 流式失败，\(delay)秒后重试（第\(attempt + 1)次）：\(error.errorDescription ?? "")")
                            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                            continue
                        }
                        continuation.finish(throwing: error)
                        return
                    } catch let error as HoloQuotaError {
                        continuation.finish(throwing: error)
                        return
                    } catch is CancellationError {
                        continuation.finish(throwing: CancellationError())
                        return
                    } catch let urlError as URLError {
                        // 取消（内部 Task 被 onTermination cancel）不应当作可重试的网络错误，
                        // 否则用户点停止后请求还会被重发若干轮，造成“表面取消”。
                        if urlError.code == .cancelled {
                            continuation.finish(throwing: CancellationError())
                            return
                        }
                        let apiError: APIError = urlError.code == .timedOut ? .timeout : .networkUnavailable
                        lastError = apiError
                        if !didYieldContent, attempt < maxRetries {
                            let delay = pow(2.0, Double(attempt))
                            logger.warning("SSE 网络中断，\(delay)秒后重试（第\(attempt + 1)次，\(urlError.code.rawValue)）")
                            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                            continue
                        }
                        continuation.finish(throwing: apiError)
                        return
                    } catch {
                        continuation.finish(throwing: APIError.networkUnavailable)
                        return
                    }
                }

                continuation.finish(throwing: lastError ?? APIError.serverError(String(localized: "未知错误")))
            }
            // 消费端取消迭代（用户点停止 → 上游 Task.cancel）时，把取消信号传导给
            // 真正持有网络连接的内部 Task，让 urlSession.bytes 真正中断；否则请求会在
            // 后台继续挂起并自动重试，是“表面取消”的根因。
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    /// 原始 SSE 行流（供原生 Tool Calling 新通道同时解析 `delta.content`、`delta.tool_calls` 与 `finish_reason`）。
    /// 与 `sendStreaming` 共享同一套鉴权、重试与取消传导纪律，不改动既有文本流调用方。
    func sendStreamingLines(
        _ request: APIRequest,
        onResponse: (@Sendable (HTTPURLResponse) -> Void)? = nil
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var lastError: Error?

                for attempt in 0...maxRetries {
                    var didYieldLine = false
                    do {
                        var urlRequest = try request.toURLRequest()
                        await HoloDeviceSessionManager.shared.attachAuthorization(to: &urlRequest)

                        let (bytes, response) = try await urlSession.bytes(for: urlRequest)
                        if let httpResponse = response as? HTTPURLResponse,
                           !(200...299).contains(httpResponse.statusCode) {
                            var errorData = Data()
                            for try await byte in bytes {
                                errorData.append(byte)
                                if errorData.count >= 64 * 1024 { break }
                            }
                            try validateHTTPResponse(response, data: errorData)
                        }
                        try validateHTTPResponse(response, data: nil)
                        if let httpResponse = response as? HTTPURLResponse {
                            onResponse?(httpResponse)
                        }

                        for try await line in bytes.lines {
                            try Task.checkCancellation()
                            if !line.isEmpty {
                                didYieldLine = true
                                continuation.yield(line)
                            }
                        }

                        continuation.finish()
                        return
                    } catch let error as APIError {
                        lastError = error
                        if !didYieldLine, error.isRetryable && attempt < maxRetries {
                            let delay = pow(2.0, Double(attempt))
                            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                            continue
                        }
                        continuation.finish(throwing: error)
                        return
                    } catch let error as HoloQuotaError {
                        continuation.finish(throwing: error)
                        return
                    } catch is CancellationError {
                        continuation.finish(throwing: CancellationError())
                        return
                    } catch let urlError as URLError {
                        if urlError.code == .cancelled {
                            continuation.finish(throwing: CancellationError())
                            return
                        }
                        let apiError: APIError = urlError.code == .timedOut ? .timeout : .networkUnavailable
                        lastError = apiError
                        if !didYieldLine, attempt < maxRetries {
                            let delay = pow(2.0, Double(attempt))
                            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                            continue
                        }
                        continuation.finish(throwing: apiError)
                        return
                    } catch {
                        continuation.finish(throwing: APIError.networkUnavailable)
                        return
                    }
                }

                continuation.finish(throwing: lastError ?? APIError.serverError(String(localized: "未知错误")))
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    // MARK: - 设备会话注入（S01）

    // 注入逻辑统一收敛在 HoloDeviceSessionManager.attachAuthorization(to:)——
    // 直连 URLSession 的服务（订阅/语音/云快照上传）调用同一实现，规则只有一份。

    // MARK: - HTTP 响应验证

    /// 后端错误响应结构
    private struct BackendErrorResponse: Decodable {
        let error: ErrorPayload
        struct ErrorPayload: Decodable {
            let code: String?
            let message: String?
            let reason: String?
            /// B1：409 APPLE_LINK_STALE 附带的当前写入代次；其余错误不带（解码为 nil）
            let currentGeneration: Int?
            /// B3：想法后台入口等待类 429 的作用范围与恢复时间；旧后端不返回时为 nil
            let scope: String?
            let resetAt: String?
        }
    }

    /// 从响应体中提取后端错误码与用户友好消息。
    private func extractBackendError(from data: Data?) -> BackendErrorResponse.ErrorPayload? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(BackendErrorResponse.self, from: data).error
    }

    /// 兼容后端两种 ISO 8601 写法：UTC 带毫秒（`…T09:07:00.000Z`）与固定东八区偏移（`…T00:00:00+08:00`）。
    /// 解析不出返回 nil，由调用方按已知桶回退——任何情况下不得因此立即重试。
    static func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }

    private func validateHTTPResponse(_ response: URLResponse?, data: Data?) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.networkUnavailable
        }

        let backendError = extractBackendError(from: data)
        let backendMessage = backendError?.message
        let requestId = httpResponse.value(forHTTPHeaderField: "X-Holo-Request-Id")

        if let data, let quotaError = HoloQuotaError.decode(from: data) {
            throw quotaError
        }

        switch httpResponse.statusCode {
        case 200...299:
            return
        case 409:
            // §8.2：step 幂等协议错误——按后端 code 映射为 typed error
            switch backendError?.code {
            case "STEP_IN_PROGRESS":
                throw APIError.stepInProgress(backendMessage)
            case "STEP_ID_CONFLICT":
                throw APIError.stepIdConflict(backendMessage)
            // B1：本次绑定/解绑所属的登录已被更新的登录覆盖；带出当前代次供客户端对齐
            case "APPLE_LINK_STALE":
                throw APIError.appleLinkStale(currentGeneration: backendError?.currentGeneration)
            default:
                throw APIError.httpError(statusCode: httpResponse.statusCode, message: backendMessage ?? String(localized: "请求冲突，请稍后重试"))
            }
        case 429:
            // 整理预算、日次数与分钟频率是不同等待条件，不能丢掉后端原因。
            // 想法后台路径的 429 一律走下面的结构化分支（带作用范围与恢复时间）；
            // 当日限流（daily_limit）保留原有映射，其余路径行为不变。
            let isThoughtPath = httpResponse.url?.path.hasPrefix("/v1/thoughts/") == true
            if (backendError?.reason == "daily_limit" && (!isThoughtPath || backendError?.resetAt == nil)) ||
                (backendError?.code == "BUDGET_EXCEEDED" && !isThoughtPath) {
                let fallbackMessage = backendError?.code == "BUDGET_EXCEEDED"
                    ? String(localized: "本月 AI 积分已用完")
                    : String(localized: "当前请求较频繁，请稍后重试")
                throw APIError.backendError(statusCode: 429,
                    code: backendError?.reason == "daily_limit" ? "DAILY_RATE_LIMITED" : backendError?.code,
                    message: backendMessage ?? fallbackMessage, requestId: requestId)
            }
            // B3：想法后台入口的等待类 429 保留后端受控原因、作用范围与恢复时间，
            // 让退避按实际原因恢复（分钟限频 / 日预算 / 月预算 / 同一证据冷却各不相同）。
            // 只在想法路径生效，其余路径的 429 仍是通用形态、既有调用方行为不变。
            if isThoughtPath {
                throw APIError.thoughtRateLimited(
                    code: backendError?.code ?? "RATE_LIMITED",
                    reason: backendError?.reason,
                    scope: backendError?.scope,
                    resetAt: backendError?.resetAt.flatMap(Self.parseISO8601),
                    message: backendMessage)
            }
            throw APIError.rateLimited(backendMessage)
        case 401:
            // 设备会话类拒绝是可恢复的（刷新会话重试），与其余 401 区分（S01）
            if let code = backendError?.code,
               ["DEVICE_SESSION_REQUIRED", "INVALID_DEVICE_SESSION"].contains(code) {
                throw APIError.deviceSessionRejected
            }
            // B1：Apple 身份令牌被拒（过期 / 受众 / 签名）——同一凭证不可重试，须区别于设备会话问题
            if backendError?.code == "INVALID_APPLE_IDENTITY" {
                throw APIError.appleIdentityRejected
            }
            throw APIError.httpError(statusCode: httpResponse.statusCode, message: backendMessage ?? String(localized: "安全校验失败，请重试"))
        case 400...499:
            throw APIError.httpError(statusCode: httpResponse.statusCode, message: backendMessage ?? String(localized: "请求参数无效"))
        case 500...599:
            // B1：Apple 公钥服务暂不可用——外部依赖故障，不是凭证问题；交业务层退避、不走传输层重试
            if backendError?.code == "APPLE_IDENTITY_UNAVAILABLE" {
                throw APIError.appleIdentityUnavailable
            }
            throw APIError.backendError(
                statusCode: httpResponse.statusCode,
                code: backendError?.code,
                message: backendMessage ?? String(localized: "服务暂时不可用，请稍后重试"),
                requestId: requestId
            )
        default:
            throw APIError.httpError(statusCode: httpResponse.statusCode, message: backendMessage ?? String(localized: "请求失败，请稍后重试"))
        }
    }
}
