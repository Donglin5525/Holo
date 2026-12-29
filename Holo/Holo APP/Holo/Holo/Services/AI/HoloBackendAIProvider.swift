//
//  HoloBackendAIProvider.swift
//  Holo
//
//  调用 Holo 自有后端网关的 AI Provider
//

import Foundation
import os.log
import CloudKit
import CryptoKit

@MainActor
final class HoloBackendAIProvider: AIProvider {

    private let logger = Logger(subsystem: "com.holo.app", category: "HoloBackendAIProvider")
    private let baseURL: String
    private let apiClient: APIClient
    private let deviceIdProvider: () -> String
    private(set) var lastCallLog: LLMCallLog?

    init(
        baseURL: String = HoloBackendEnvironment.baseURL,
        apiClient: APIClient = .shared,
        deviceIdProvider: @escaping () -> String = { HoloBackendDeviceIdentity.shared.deviceId }
    ) {
        self.baseURL = baseURL
        self.apiClient = apiClient
        self.deviceIdProvider = deviceIdProvider
    }

    // MARK: - AIProvider

    func parseUserInput(_ input: String, context: UserContext) async throws -> ParsedResult {
        try ensureDataProcessingConsent()
        let batch = try await parseUserInputBatch(input, context: context)
        return batch.first?.asParsedResult ?? ParsedResult(
            intent: .unknown,
            confidence: 0.3,
            extractedData: nil,
            needsClarification: batch.needsClarification,
            clarificationQuestion: batch.clarificationQuestion,
            responseText: batch.fallbackResponseText
        )
    }

    func parseUserInputBatch(_ input: String, context: UserContext) async throws -> AIParseBatch {
        try ensureDataProcessingConsent()
        let messages: [ChatMessageDTO] = [
            .system(AIUserContextMessageBuilder.build(from: context, purpose: .intentRecognition)),
            .user(input)
        ]

        let request = buildRequest(
            purpose: .intent,
            messages: messages,
            responseFormat: .jsonObject
        )
        let (response, requestId) = try await sendCompletion(request)

        guard let content = response.choices?.first?.message?.content else {
            throw APIError.serverError("AI 未返回有效内容")
        }

        lastCallLog = LLMCallLog(
            requestId: requestId,
            type: "intent_recognition",
            model: "holo-backend",
            requestMessages: messages,
            responseText: content
        )

        return parseBatchFromJSON(content)
    }

    func parseActionInput(
        _ input: String,
        context: UserContext,
        kind: AIActionParserKind
    ) async throws -> AIParseBatch {
        try ensureDataProcessingConsent()
        let messages: [ChatMessageDTO] = [
            .system(AIUserContextMessageBuilder.build(from: context, purpose: .intentRecognition)),
            .user(input)
        ]

        let request = buildRequest(
            purpose: kind.backendPurpose,
            messages: messages,
            responseFormat: .jsonObject
        )
        let (response, requestId) = try await sendCompletion(request)

        guard let content = response.choices?.first?.message?.content else {
            throw APIError.serverError("AI 未返回有效内容")
        }

        lastCallLog = LLMCallLog(
            requestId: requestId,
            type: kind.promptType.rawValue,
            model: "holo-backend",
            requestMessages: messages,
            responseText: content
        )

        return parseActionBatchFromJSON(content, kind: kind)
    }

    func generateHealthInsight(contextJSON: String) async throws -> HealthInsightGenerationResult {
        try ensureDataProcessingConsent()
        let messages: [ChatMessageDTO] = [
            .user(contextJSON)
        ]
        let request = buildRequest(purpose: .healthInsightGeneration, messages: messages, responseFormat: .jsonObject)
        let (response, _) = try await sendCompletion(request)

        guard let content = response.choices?.first?.message?.content else {
            throw APIError.serverError("AI 未返回有效内容")
        }

        return HealthInsightGenerationResult(
            rawResponse: content,
            promptVersion: nil
        )
    }

    func generateMemoryInsight(type: InsightType, contextJSON: String) async throws -> MemoryInsightGenerationResult {
        try ensureDataProcessingConsent()
        let messages: [ChatMessageDTO] = [
            .user(contextJSON)
        ]
        // DeepSeek 推理模型不强制 json_object；服务端 Prompt + 校验器负责结构化约束。
        let request = buildRequest(purpose: .insight, messages: messages)
        let (response, requestId) = try await sendCompletion(request)

        guard let choice = response.choices?.first,
              choice.finishReason != "length",
              let content = choice.message?.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.serverError("AI 未返回有效内容")
        }

        return MemoryInsightGenerationResult(
            rawResponse: content,
            promptType: "memory_insight_generation",
            promptVersion: nil,
            requestId: requestId
        )
    }

    /// 端到端流式生成记忆洞察。
    /// iOS stream=true → 后端 streamChat 透传 DeepSeek SSE → iOS 边收边 yield。
    /// 避免非流式长生成期间连接无数据，被移动网络 NAT 在 ~30s RST（导致 nginx 499 / iOS -1005）。
    func generateMemoryInsightStreaming(type: InsightType, contextJSON: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try ensureDataProcessingConsent()
                    let messages: [ChatMessageDTO] = [.user(contextJSON)]
                    let request = buildRequest(purpose: .insight, messages: messages, stream: true)

                    for try await chunk in apiClient.sendStreaming(request) {
                        try Task.checkCancellation()
                        continuation.yield(chunk)
                    }
                    // 后台刷新额度，不阻塞流结束
                    Task { await HoloSubscriptionService.shared.refreshStatus() }
                    try Task.checkCancellation()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // 消费端取消时传导给内部 Task，中断下层网络连接（同 chatStreaming）。
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    func chat(messages: [ChatMessageDTO], userContext: UserContext) async throws -> String {
        try ensureDataProcessingConsent()
        let allMessages = buildChatMessages(messages: messages, userContext: userContext)
        let request = buildRequest(purpose: .chat, messages: allMessages)
        let (response, requestId) = try await sendCompletion(request)

        guard let content = response.choices?.first?.message?.content else {
            throw APIError.serverError("AI 未返回有效内容")
        }

        lastCallLog = LLMCallLog(
            requestId: requestId,
            type: "chat",
            model: "holo-backend",
            requestMessages: allMessages,
            responseText: content
        )

        return content
    }

    func completeFlexibleQueryPlan(prompt: String, userContext: UserContext) async throws -> String {
        try ensureDataProcessingConsent()
        let request = buildRequest(
            purpose: .flexibleQueryPlanner,
            messages: [.user(prompt)],
            responseFormat: .jsonObject
        )
        let (response, _) = try await sendCompletion(request)

        guard let content = response.choices?.first?.message?.content, !content.isEmpty else {
            throw APIError.serverError("AI 未返回有效查询计划")
        }
        return content
    }

    /// 每周计划组装：专用 purpose（JSON 模式 + 后端 none 推理档，实测 6-8s）
    func completeWeeklyPlan(prompt: String, context: UserContext) async throws -> String {
        try await chat(messages: [ChatMessageDTO(role: "user", content: prompt)], purpose: .weeklyPlanGeneration)
    }

    /// 个人情境规划草案生成：后端注入 personal_context_planning 系统 prompt（JSON 契约），
    /// prompt 参数已含目标框架与筛选后的情境数据；输出由 iOS 解析层容忍围栏/噪声，
    /// 不走 jsonObject 模式（推理模型对 response_format 支持不稳，提示词已强约束）。
    func generateContextPlan(prompt: String, context: UserContext) async throws -> String {
        try await chat(messages: [ChatMessageDTO(role: "user", content: prompt)], purpose: .personalContextPlanning)
    }

    /// Matter 对账：后端注入 matter_reconciliation 系统 prompt（typed proposal JSON 契约）。
    /// 输入为最小 Matter 快照组装的 prompt，输出由 HoloMatterReconciliationCoordinator 校验后应用。
    func reconcileMatter(prompt: String, context: UserContext) async throws -> String {
        try await chat(messages: [ChatMessageDTO(role: "user", content: prompt)], purpose: .matterReconciliation)
    }

    /// 任务拆解：后端注入 matter_execution_plan 系统 prompt（proposal/clarification/cannotHelp 契约）。
    /// 输入为最小任务快照，输出由 TaskSplitService 解析校验；确认前零业务写入。
    /// usageActionId 为拆解流程稳定额度动作 ID（taskSplit 月池按「拆一次」计量）。
    func generateExecutionPlan(prompt: String, context: UserContext, usageActionId: String? = nil) async throws -> String {
        try await chat(messages: [ChatMessageDTO(role: "user", content: prompt)], purpose: .matterExecutionPlan, explicitUsageActionId: usageActionId)
    }

    /// 任务「帮我起个头」：后端注入 task_starter 系统 prompt（draft / micro_step / need_context 契约）。
    /// 最小取材原则：仅发送本条任务与所选单条想法/口述背景，不携带全量画像。
    func generateTaskStarter(prompt: String, usageActionId: String? = nil) async throws -> String {
        try await chat(messages: [ChatMessageDTO(role: "user", content: prompt)], purpose: .taskStarter, explicitUsageActionId: usageActionId)
    }

    /// 个人情境萃取：后端注入 personal_context_extraction 系统 prompt（JSON 契约），
    /// prompt 已含来源片段与既有候选；解析由 HoloPersonalContextResponseParser 负责。
    func extractPersonalContext(prompt: String, context: UserContext) async throws -> String {
        try await chat(messages: [ChatMessageDTO(role: "user", content: prompt)], purpose: .personalContextExtraction)
    }

    /// 个人情境核验：后端注入 personal_context_verification 系统 prompt（批量 verdict 契约）。
    func verifyPersonalContext(prompt: String, context: UserContext) async throws -> String {
        try await chat(messages: [ChatMessageDTO(role: "user", content: prompt)], purpose: .personalContextVerification)
    }

    /// P2（方案 §5.3）：批量文本 embedding（/v1/ai/embeddings）。
    /// 向量仅作客户端语义候选召回输入，不直接决定用户可见结果（V3 教训）。
    /// - Parameters:
    ///   - texts: 1-16 条非空文本（每条 ≤2000 字符，由调用方保证）
    ///   - purpose: 计费/审计口径；个人情境向量必须用 personal_context_embedding
    ///     （新原文首次外发走 moderation，不得借用 thought_embedding 的已审核假设）
    /// - Returns: 与 texts 等长、等维的向量数组
    func embed(texts: [String], purpose: String = "thought_embedding") async throws -> [[Double]] {
        try await embedWithMetadata(texts: texts, purpose: purpose).vectors
    }

    /// 同 embed，但带回响应的模型标识/版本/维度（个人情境向量缓存键需要）。
    func embedWithMetadata(
        texts: [String],
        purpose: String = "thought_embedding"
    ) async throws -> HoloBackendEmbeddingsResponse {
        try ensureDataProcessingConsent()
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/ai/embeddings",
            method: .post,
            headers: [
                "Content-Type": "application/json",
                "X-Holo-Device-Id": deviceIdProvider()
            ],
            body: HoloBackendEmbeddingsRequest(purpose: purpose, texts: texts)
        )
        let completion: APIClient.Response<HoloBackendEmbeddingsResponse> = try await apiClient.sendWithResponse(request)
        guard completion.value.vectors.count == texts.count else {
            throw APIError.serverError("Embedding 数量不匹配")
        }
        return completion.value
    }

    /// 使用自定义 purpose 的非流式 chat 调用（不注入 UserContext）。
    /// step 非 nil 且 purpose 为 agentLoop 时按 §8.1 携带 runId/stepId/requestHash（step 幂等）。
    /// explicitUsageActionId：会话稳定额度动作 ID（today_relief_plan 等修复沿用同一动作）。
    func chat(messages: [ChatMessageDTO], purpose: HoloBackendPurpose,
              step: HoloAgentLLMRequestRecord? = nil,
              explicitUsageActionId: String? = nil) async throws -> String {
        try ensureDataProcessingConsent()
        let responseFormat: ResponseFormat? = (purpose == .agentLoop || purpose == .weeklyPlanGeneration) ? .jsonObject : nil
        let request = buildRequest(purpose: purpose, messages: messages, responseFormat: responseFormat, step: step, explicitUsageActionId: explicitUsageActionId)
        let completion: APIClient.Response<ChatCompletionResponse> = try await apiClient.sendWithResponse(request)
        let response = completion.value
        let requestId = completion.httpResponse.value(forHTTPHeaderField: "X-Holo-Request-Id")
        if completion.httpResponse.value(forHTTPHeaderField: "X-Holo-Quota-Type") != nil {
            Task { await HoloSubscriptionService.shared.refreshStatus() }
        }

        if completion.httpResponse.value(forHTTPHeaderField: "X-Holo-Step-Idempotency") == "hit",
           let step {
            var event = HoloAgentTelemetryEvent(
                name: .stepIdempotencyHit,
                requestID: step.stepID
            )
            event.jobID = step.runID
            await HoloAgentEventStore.shared.record(event)
        }

        guard let content = response.choices?.first?.message?.content else {
            throw APIError.serverError("AI 未返回有效内容")
        }

        if purpose == .thoughtVoiceSummary, response.choices?.first?.finishReason == "length" {
            throw APIError.serverError("口述整理结果未完整返回")
        }

        lastCallLog = LLMCallLog(
            requestId: requestId,
            type: purpose.rawValue,
            model: "holo-backend",
            requestMessages: messages,
            responseText: content
        )

        return content
    }

    /// 想法自动整理 V2 专用无状态端点（POST /v1/thoughts/organize）。
    /// 与通用 chat 端点隔离：服务器对 A/R/B purpose 强制 metadata_only 日志，
    /// 不走旧通道——不得以 chat(purpose:) 绕过新隐私链路。
    func organizeThoughtIndex(_ body: ThoughtOrganizeRequestDTO) async throws -> ThoughtOrganizeResponseDTO {
        try ensureDataProcessingConsent()
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/thoughts/organize",
            method: .post,
            headers: [
                "Content-Type": "application/json",
                "X-Holo-Device-Id": deviceIdProvider()
            ],
            body: body
        )
        return try await apiClient.send(request)
    }

    /// 想法语义三端点（relate/topic-name/topic-summary）附带 iCloud 账号哈希，
    /// 后端据此让同一账号的多台设备共享已算好的结果（不重复耗 token）。调用点均已过数据处理授权闸。
    private static func withAccountHint(_ headers: [String: String]) -> [String: String] {
        guard let hint = HoloBackendAccountHint.shared.headerValue() else { return headers }
        var merged = headers
        merged[HoloBackendAccountHint.headerName] = hint
        return merged
    }

    /// 想法语义关联 V3 专用无状态端点（POST /v1/thoughts/semantic-relate）。
    /// 与整理端点同隐私口径（服务端 metadata_only 强制），不得以 chat(purpose:) 绕过。
    func semanticRelate(_ body: ThoughtSemanticRelateRequestDTO) async throws -> ThoughtSemanticRelateResponseDTO {
        try ensureDataProcessingConsent()
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/thoughts/semantic-relate",
            method: .post,
            headers: Self.withAccountHint([
                "Content-Type": "application/json",
                "X-Holo-Device-Id": deviceIdProvider()
            ]),
            body: body,
            transportRetriesEnabled: false
        )
        return try await apiClient.send(request)
    }

    /// 归档类别理解器（POST /v1/thoughts/category-brief，2026-10-12 主题双通道）。
    /// 与 semantic-relate 同隐私口径与闸门。
    func categoryBrief(_ body: ThoughtCategoryBriefRequestDTO) async throws -> ThoughtCategoryBriefResponseDTO {
        try ensureDataProcessingConsent()
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/thoughts/category-brief",
            method: .post,
            headers: [
                "Content-Type": "application/json",
                "X-Holo-Device-Id": deviceIdProvider()
            ],
            body: body,
            transportRetriesEnabled: false
        )
        return try await apiClient.send(request)
    }

    /// 主题摘要 V3 专用无状态端点（POST /v1/thoughts/topic-summary）。
    /// 同隐私口径（metadata_only + 独立预算限流）；失败由调用方静默降级为无摘要区。
    func topicSummary(_ body: ThoughtTopicSummaryRequestDTO) async throws -> ThoughtTopicSummaryResponseDTO {
        try ensureDataProcessingConsent()
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/thoughts/topic-summary",
            method: .post,
            headers: Self.withAccountHint([
                "Content-Type": "application/json",
                "X-Holo-Device-Id": deviceIdProvider()
            ]),
            body: body
        )
        return try await apiClient.send(request)
    }

    /// 想法按需洞察（POST /v1/thoughts/insight，2026-09-24 方案 §5.1「帮我想想」）。
    /// 只带当前笔记脱敏正文；回答区分原文观察与 AI 推测；隐私闸门未核实时
    /// 后端 503，调用方展示「暂不可用」。需要后端发版后才生效。
    func thoughtInsight(_ body: ThoughtInsightRequestDTO) async throws -> ThoughtInsightResponseDTO {
        try ensureDataProcessingConsent()
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/thoughts/insight",
            method: .post,
            headers: [
                "Content-Type": "application/json",
                "X-Holo-Device-Id": deviceIdProvider()
            ],
            body: body
        )
        return try await apiClient.send(request)
    }

    /// 主题命名 V3 专用无状态端点（POST /v1/thoughts/topic-name）。
    /// 建议卡「建立主题」的 AI 提议名；失败由调用方降级为无名字占位。
    func topicName(_ body: ThoughtTopicNameRequestDTO) async throws -> ThoughtTopicNameResponseDTO {
        try ensureDataProcessingConsent()
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/thoughts/topic-name",
            method: .post,
            headers: Self.withAccountHint([
                "Content-Type": "application/json",
                "X-Holo-Device-Id": deviceIdProvider()
            ]),
            body: body,
            transportRetriesEnabled: false
        )
        return try await apiClient.send(request)
    }

    func chatStreaming(messages: [ChatMessageDTO], userContext: UserContext) -> AsyncThrowingStream<String, Error> {
        chatStreaming(
            messages: messages,
            userContext: userContext,
            systemContextOverride: nil,
            promptType: .systemPrompt
        )
    }

    func chatStreaming(
        messages: [ChatMessageDTO],
        userContext: UserContext,
        systemContextOverride: String?,
        promptType: PromptManager.PromptType
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try ensureDataProcessingConsent()
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
                var allMessages: [ChatMessageDTO] = []

                // 个人档案不再在客户端消息里注入（chat/analysis 均走 profileBrief
                // 通道由后端统一注入，防止双重注入与两套边界文案打架）
                if let systemContextOverride {
                    allMessages.append(.system(systemContextOverride))
                } else {
                    allMessages.append(.system(AIUserContextMessageBuilder.build(
                        from: userContext,
                        purpose: .chat,
                        userText: Self.latestUserText(in: messages)
                    )))
                }

                allMessages.append(contentsOf: messages)

                let request = buildRequest(
                    purpose: promptType == .analysisPrompt ? .analysis : .chat,
                    messages: allMessages,
                    stream: true
                )

                lastCallLog = LLMCallLog(
                    type: "chat",
                    model: "holo-backend",
                    requestMessages: allMessages,
                    responseText: ""
                )

                do {
                    for try await chunk in apiClient.sendStreaming(request, onResponse: { [weak self] response in
                        let requestId = response.value(forHTTPHeaderField: "X-Holo-Request-Id")
                        Task { @MainActor [weak self] in
                            self?.lastCallLog?.requestId = requestId
                        }
                    }) {
                        continuation.yield(chunk)
                    }
                    Task { await HoloSubscriptionService.shared.refreshStatus() }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // 消费端取消迭代（用户点停止 → 上游 Task.cancel）时，把取消信号传导给
            // 内部 Task，让下层 sendStreaming 的网络连接真正中断（“表面取消”根治）。
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    /// 「一个发现」v4 洞察生成（2026-11-20 方案 03-I3）：必须流式（>20s AI 调用红线）。
    /// 后端为缓冲校验模式（02-B4 方案 A）：流上只有 SSE 心跳注释行（解析器自动跳过）
    /// 与一个最终 chunk——累积内容即后端闸门校验过的 InsightDraft JSON。
    /// 结构化 purpose：不注入 UserContext（与画像合成同模式）。
    func chatInsightStreaming(
        messages: [ChatMessageDTO],
        purpose: HoloBackendPurpose,
        responseFormat: ResponseFormat? = .jsonObject
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try ensureDataProcessingConsent()
                    let request = buildRequest(
                        purpose: purpose,
                        messages: messages,
                        stream: true,
                        responseFormat: responseFormat
                    )
                    for try await chunk in apiClient.sendStreaming(request) {
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // 消费端取消时传导给内部 Task，中断下层网络连接（同 chatStreaming）。
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    // MARK: - Request Building

    private func sendCompletion(_ request: APIRequest) async throws -> (ChatCompletionResponse, String?) {
        let result: APIClient.Response<ChatCompletionResponse> = try await apiClient.sendWithResponse(request)
        if result.httpResponse.value(forHTTPHeaderField: "X-Holo-Quota-Type") != nil {
            // 后台异步刷额度，不阻塞意图识别/建任务出卡
            Task { await HoloSubscriptionService.shared.refreshStatus() }
        }
        return (
            result.value,
            result.httpResponse.value(forHTTPHeaderField: "X-Holo-Request-Id")
        )
    }

    private func ensureDataProcessingConsent() throws {
        guard HoloAIFeatureFlags.aiDataProcessingConsentGranted else {
            throw APIError.serverError(HoloAIDataProcessingConsent.requiredMessage)
        }
    }

    private func buildRequest(
        purpose: HoloBackendPurpose,
        messages: [ChatMessageDTO],
        stream: Bool = false,
        responseFormat: ResponseFormat? = nil,
        step: HoloAgentLLMRequestRecord? = nil,
        explicitUsageActionId: String? = nil
    ) -> APIRequest {
        // §8.1：step 三字段仅 agentLoop 携带；其他 purpose 保持兼容不编码
        let includeStep = purpose == .agentLoop ? step : nil
        // agent_loop / personal_context_planning 非流式单轮时延可达 90s+，60s 默认
        // 超时会掐掉长轮次（客户端超时后上游继续算，重试只能吃 409 等缓存），放宽到 180s；
        // 情境萃取/核验按页批量（50 源/包 ≤12 段），历史补建首跑同样长时延。
        let longTimeoutPurposes: Set<HoloBackendPurpose> = [
            .agentLoop, .personalContextPlanning, .personalContextExtraction, .personalContextVerification
        ]
        // v4 洞察：后端闸门含一次拒因重试（两次上游调用），60s 默认值偏紧；
        // SSE 心跳（5s 间隔）保证等待期字节流动，90s 覆盖两轮生成。
        let timeout: TimeInterval? = longTimeoutPurposes.contains(purpose) ? 180
            : (purpose == .discoveryInsightV2 ? 90 : nil)
        // 个人档案通道：档案原文随「用户直接阅读输出」的 purpose 上行，
        // 后端统一注入（本 Provider 不再在客户端消息里拼档案，防双重注入）。
        // loadProfile 带缓存，每次调用只做一次文件读。
        let profileBrief: String? = purpose.carriesProfileBrief
            ? HoloProfileService.shared.loadProfile().notEmpty
            : nil
        var headers = [
            "Content-Type": "application/json",
            "X-Holo-Device-Id": deviceIdProvider(),
        ]
        if purpose == .intent {
            headers[AIQuantityInput.capabilityHeader] = AIQuantityInput.capabilityVersion
        }
        return APIRequest(
            baseURL: baseURL,
            path: "/v1/ai/chat/completions",
            method: .post,
            headers: headers,
            body: HoloBackendChatCompletionRequest(
                purpose: purpose.rawValue,
                messages: messages,
                stream: stream,
                responseFormat: responseFormat,
                runId: includeStep?.runID,
                stepId: includeStep?.stepID,
                requestHash: includeStep?.requestHash,
                usageActionId: explicitUsageActionId ?? includeStep?.runID ?? UUID().uuidString,
                profileBrief: profileBrief
            ),
            timeoutInterval: timeout
        )
    }

    private func buildChatMessages(messages: [ChatMessageDTO], userContext: UserContext) -> [ChatMessageDTO] {
        var allMessages: [ChatMessageDTO] = [
            .system(AIUserContextMessageBuilder.build(
                from: userContext,
                purpose: .chat,
                userText: Self.latestUserText(in: messages)
            ))
        ]
        allMessages.append(contentsOf: messages)
        return allMessages
    }

    private static func latestUserText(in messages: [ChatMessageDTO]) -> String? {
        messages.last(where: { $0.role == "user" })?.content
    }

    // MARK: - JSON Parsing

    private func parseBatchFromJSON(_ text: String) -> AIParseBatch {
        let jsonString = extractJSON(from: text)

        guard let data = jsonString.data(using: .utf8) else {
            return AIParseBatch(
                mode: .clarification,
                items: [],
                needsClarification: true,
                clarificationQuestion: "我没完全理解这句话，你可以拆开再说一次吗？",
                fallbackResponseText: text
            )
        }

        if let batch = try? JSONDecoder().decode(AIParseBatch.self, from: data) {
            return batch
        }

        if let single = try? JSONDecoder().decode(ParsedResult.self, from: data) {
            let mode: AIInteractionMode = single.intent.isQuery ? .query : .singleAction
            return AIParseBatch(
                mode: mode,
                items: [single.asParseItem],
                needsClarification: single.needsClarification,
                clarificationQuestion: single.clarificationQuestion,
                fallbackResponseText: single.responseText
            )
        }

        logger.error("后端 AI JSON 解析失败，回退为 clarification")
        logger.error("LLM 原始返回：\(text)")

        return AIParseBatch(
            mode: .clarification,
            items: [],
            needsClarification: true,
            clarificationQuestion: "我没完全理解这句话，你可以拆开再说一次吗？",
            fallbackResponseText: text
        )
    }

    private func parseActionBatchFromJSON(_ text: String, kind: AIActionParserKind) -> AIParseBatch {
        let jsonString = extractJSON(from: text)

        guard let data = jsonString.data(using: .utf8) else {
            return actionClarification(fallbackText: text)
        }

        if let batch = try? JSONDecoder().decode(AIParseBatch.self, from: data) {
            return batch
        }

        if let single = try? JSONDecoder().decode(ParsedResult.self, from: data) {
            let mode: AIInteractionMode = single.intent.isQuery ? .query : .singleAction
            return AIParseBatch(
                mode: mode,
                items: [single.asParseItem],
                needsClarification: single.needsClarification,
                clarificationQuestion: single.clarificationQuestion,
                fallbackResponseText: single.responseText
            )
        }

        guard let fields = Self.decodeActionFields(from: data) else {
            logger.error("结构化执行 JSON 解析失败，回退为 clarification")
            logger.error("LLM 原始返回：\(text)")
            return actionClarification(fallbackText: text)
        }

        if fields["needsClarification"] == "true" {
            return actionClarification(
                question: fields["unsupportedReason"] ?? fields["clarificationQuestion"],
                fallbackText: text
            )
        }

        let item = AIParseItem(
            intent: kind.defaultIntent,
            confidence: 0.95,
            extractedData: fields
        )
        return AIParseBatch(mode: .singleAction, items: [item])
    }

    private func actionClarification(question: String? = nil, fallbackText: String) -> AIParseBatch {
        AIParseBatch(
            mode: .clarification,
            items: [],
            needsClarification: true,
            clarificationQuestion: question ?? "这个结构化操作暂不支持，请换一种说法或拆开处理。",
            fallbackResponseText: fallbackText
        )
    }

    private static func decodeActionFields(from data: Data) -> [String: String]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var fields: [String: String] = [:]
        for (key, value) in object {
            switch value {
            case is NSNull:
                continue
            case let string as String:
                fields[key] = string
            case let bool as Bool:
                fields[key] = bool ? "true" : "false"
            case let number as NSNumber:
                fields[key] = number.stringValue
            default:
                fields[key] = String(describing: value)
            }
        }
        return fields.isEmpty ? nil : fields
    }

    private func extractJSON(from text: String) -> String {
        if let range = text.range(of: "```json") {
            let afterMarker = text[range.upperBound...]
            if let endRange = afterMarker.range(of: "```") {
                return String(afterMarker[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            return String(text[start...end])
        }

        return text
    }
}

enum HoloBackendPurpose: String {
    case chat
    case chatAgent = "chat_agent"
    case analysis
    case intent
    case flexibleQueryPlanner = "flexible_query_planner"
    case insight
    case replayDigest = "replayDigest"
    case thoughtVoiceSummary = "thought_voice_summary"
    case memoryObserver = "memory_observer"
    case memoryDomainExtraction = "memory_domain_extraction"
    case memoryCrossDomainFusion = "memory_cross_domain_fusion"
    case financeActionParser = "finance_action_parser"
    case taskActionParser = "task_action_parser"
    case thoughtOrganization = "thought_organization"
    case thoughtTaskExtraction = "thought_task_extraction"
    case thoughtTagConvergence = "thought_tag_convergence"
    case categoryPatternInduction = "category_pattern_induction"
    case agentLoop = "agent_loop"
    case healthInsightGeneration = "health_insight_generation"
    case weeklyPlanGeneration = "weekly_plan_generation"
    case personalContextPlanning = "personal_context_planning"
    /// Matter「进行中的事」对账（typed proposal 契约，方案 §12）
    case matterReconciliation = "matter_reconciliation"
    /// 任务分步推进提案（2026-09-25 实施规格 §6.3）
    case matterExecutionPlan = "matter_execution_plan"
    /// 任务「帮我起个头」（2026-12-13 个人小事与破拖延助理）
    case taskStarter = "task_starter"
    case personalContextExtraction = "personal_context_extraction"
    case personalContextVerification = "personal_context_verification"
    /// 理解引擎提案（2026-11-13 M2.6 发版通道）：主题包语义视图→候选理解提案。
    /// 结构化萃取类：不带 profileBrief（与个人情境萃取同口径）。
    case understandingProposal = "understanding_proposal"
    /// 全局用户画像与跨模块洞察合成（2026-11-20 重构 Phase 2）：七域特征包+当前画像+黑名单→五维度画像增量。
    /// 结构化合成类：不带 profileBrief（档案摘要已由特征包携带）。
    case portraitSynthesis = "portrait_synthesis"
    /// 「一个发现」v4 洞察生成（2026-11-20 方案 02/03）：画像+特征+意图→一条及格线洞察。
    /// 结构化合成类：不带 profileBrief；走后端缓冲校验+SSE 心跳模式（app.js 方案 A）。
    case discoveryInsightV2 = "discovery_insight_v2"
    // 账单智能导入（docs/plans/2026-08-17-finance-bill-import-ai-plan.md §5）
    case billColumnMapping = "bill_column_mapping"
    case billCategorization = "bill_categorization"
    // 目标共创（2026-09-17 完整开发计划 §2.2）：分阶段会话契约，独立 purpose 不走通用 chat
    case goalWorkshop = "goal_workshop"
    // 「今天减负」当日安排整理（2026-10-03 实施方案 §10.2）：proposal/clarification/cannotHelp 契约
    case todayReliefPlan = "today_relief_plan"
    /// 新版「今天」每日编排（2026-12-06 共用理解底座 Phase 2）：仅走 Flash，共用理解快照 → 当日行动建议。
    case todayDailyBrief = "today_daily_brief"

    /// 个人档案通道（2026-11-01 东林拍板「档案=通用指令而非备注」）：
    /// 「用户直接阅读输出」的 purpose 随请求携带 profileBrief（用户亲写档案原文），
    /// 由后端 serverPromptPolicy 统一注入成指令级 system 消息。
    /// 结构化解析、核验和原文编辑类任务仅依据本轮输入，不带个人档案。
    /// 与后端 PROFILE_CHANNEL_PURPOSES（tests/profileChannel.test.js）保持同步。
    var carriesProfileBrief: Bool {
        switch self {
        case .chat, .chatAgent, .analysis, .insight, .agentLoop, .healthInsightGeneration, .weeklyPlanGeneration,
             .personalContextPlanning, .matterReconciliation, .matterExecutionPlan,
             .goalWorkshop, .todayReliefPlan, .todayDailyBrief, .discoveryInsightV2:
            return true
        case .intent, .flexibleQueryPlanner, .replayDigest, .thoughtVoiceSummary, .memoryObserver, .memoryDomainExtraction,
             .memoryCrossDomainFusion, .financeActionParser, .taskActionParser, .thoughtOrganization,
             .thoughtTaskExtraction, .thoughtTagConvergence, .categoryPatternInduction,
             .personalContextExtraction, .personalContextVerification, .understandingProposal, .portraitSynthesis,
             .billColumnMapping, .billCategorization, .taskStarter:
            return false
        }
    }
}

extension HoloBackendAIProvider: GoalWorkshopModelServicing {
    /// 目标共创模型调用：非流式、user message 为版本化 JSON 请求体。
    /// 系统 Prompt 由后端 goal_workshop purpose 注入；不沿用通用 completeGoalPlanning
    /// 的全量 UserContext 注入（§1.5：上下文范围受限 + purpose 隔离 + metadata_only 日志）。
    func sendGoalWorkshop(_ bodyJSON: String) async throws -> String {
        try await chat(messages: [ChatMessageDTO.user(bodyJSON)], purpose: .goalWorkshop)
    }
}

// MARK: - 「今天减负」模型服务（2026-10-03 实施方案 §10.2）

/// today_relief_plan 专用模型协议：仿 goal workshop，避免旧 provider 默默回退普通 chat。
@MainActor
protocol HoloTodayReliefModelServicing {
    /// 发送版本化 JSON 请求体，返回原始文本（raw JSON）。
    /// usageActionId 由协调器提供（会话稳定请求 ID；结构修复沿用同一额度动作）。
    func sendTodayReliefPlan(bodyJSON: String, usageActionId: String) async throws -> String
}

extension HoloBackendAIProvider: HoloTodayReliefModelServicing {
    func sendTodayReliefPlan(bodyJSON: String, usageActionId: String) async throws -> String {
        try await chat(messages: [ChatMessageDTO.user(bodyJSON)], purpose: .todayReliefPlan, explicitUsageActionId: usageActionId)
    }
}

extension HoloBackendAIProvider: ChatAgentTransport {
    func streamChatAgentRound(
        messages: [ChatAgentMessageDTO],
        tools: [ChatAgentToolDefinition],
        usageActionId: String,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAgentRoundOutcome {
        try await streamChatAgentRound(
            messages: messages,
            tools: tools,
            toolChoice: "auto",
            usageActionId: usageActionId,
            onTextDelta: onTextDelta
        )
    }

    func streamChatAgentRound(
        messages: [ChatAgentMessageDTO],
        tools: [ChatAgentToolDefinition],
        toolChoice: String,
        usageActionId: String,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAgentRoundOutcome {
        try ensureDataProcessingConsent()
        let profileBrief = HoloProfileService.shared.loadProfile().notEmpty
        let headers = [
            "Content-Type": "application/json",
            "X-Holo-Device-Id": deviceIdProvider(),
        ]
        let body = ChatAgentCompletionRequest(
            messages: messages,
            stream: true,
            tools: tools,
            toolChoice: toolChoice,
            parallelToolCalls: true,
            usageActionId: usageActionId,
            profileBrief: profileBrief
        )
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/ai/chat/completions",
            method: .post,
            headers: headers,
            body: body
        )

        var accumulator = ChatAgentSSEAccumulator()
        for try await line in apiClient.sendStreamingLines(request, onResponse: { [weak self] response in
            let requestId = response.value(forHTTPHeaderField: "X-Holo-Request-Id")
            Task { @MainActor [weak self] in
                self?.lastCallLog?.requestId = requestId
            }
        }) {
            if let deltaText = accumulator.consume(line: line) {
                await onTextDelta(deltaText)
            }
        }
        Task { await HoloSubscriptionService.shared.refreshStatus() }
        return accumulator.finalize()
    }
}

extension AIActionParserKind {
    var backendPurpose: HoloBackendPurpose {
        switch self {
        case .financeInstallment: return .financeActionParser
        case .taskRepeat: return .taskActionParser
        }
    }
}

// P2：批量 embedding 请求/响应（/v1/ai/embeddings）
struct HoloBackendEmbeddingsRequest: Encodable {
    let purpose: String
    let texts: [String]
}

struct HoloBackendEmbeddingsResponse: Decodable {
    let model: String
    let dimensions: Int
    let vectors: [[Double]]
}

private extension String {
    /// 空串归一为 nil（请求体不编码空档案键）
    var notEmpty: String? { isEmpty ? nil : self }
}

struct HoloBackendChatCompletionRequest: Encodable {    let purpose: String
    let messages: [ChatMessageDTO]
    let stream: Bool
    let responseFormat: ResponseFormat?
    /// step 幂等三字段（§8.1）：仅 agentLoop 且 step 幂等开启时非空；
    /// 三者必须同时编码或同时缺失（后端部分缺失会 400，全缺完全兼容无幂等）。
    let runId: String?
    let stepId: String?
    let requestHash: String?
    let usageActionId: String
    /// 个人档案通道（2026-11-01）：用户亲写档案原文，仅「用户直接阅读输出」的
    /// purpose 携带；后端注入指令级 system 消息。nil 时不编码该键（旧后端完全兼容）。
    let profileBrief: String?

    enum CodingKeys: String, CodingKey {
        case purpose, messages, stream, runId, stepId, requestHash, usageActionId, profileBrief
        case responseFormat = "response_format"
    }

    init(purpose: String, messages: [ChatMessageDTO], stream: Bool,
         responseFormat: ResponseFormat?,
         runId: String? = nil, stepId: String? = nil, requestHash: String? = nil,
         usageActionId: String = UUID().uuidString,
         profileBrief: String? = nil) {
        self.purpose = purpose
        self.messages = messages
        self.stream = stream
        self.responseFormat = responseFormat
        self.runId = runId
        self.stepId = stepId
        self.requestHash = requestHash
        self.usageActionId = usageActionId
        self.profileBrief = profileBrief
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(purpose, forKey: .purpose)
        try container.encode(messages, forKey: .messages)
        try container.encode(stream, forKey: .stream)
        try container.encodeIfPresent(responseFormat, forKey: .responseFormat)
        try container.encode(usageActionId, forKey: .usageActionId)
        if let runId, let stepId, let requestHash {
            try container.encode(runId, forKey: .runId)
            try container.encode(stepId, forKey: .stepId)
            try container.encode(requestHash, forKey: .requestHash)
        }
        if let profileBrief, !profileBrief.isEmpty {
            try container.encode(profileBrief, forKey: .profileBrief)
        }
    }
}

/// iCloud 账号的不可逆哈希标识（2026-12-09 想法语义跨设备复用）。
/// 取 CloudKit userRecordID（App 容器内的不透明 ID，非 Apple ID/邮箱），加固定前缀做 SHA-256 后上送；
/// 后端只拿到哈希，用于把「同一 iCloud 账号的设备」认作同一主体。
/// 只在用户已授权 AI 数据处理后的请求里读取（调用点已过闸）；账号切换/登出即清除。
nonisolated final class HoloBackendAccountHint: @unchecked Sendable {
    static let shared = HoloBackendAccountHint()
    static let headerName = "X-Holo-Account-Hint"

    private let defaultsKey = "holo.backend.accountHint.v1"
    private let lock = NSLock()
    private var refreshStarted = false
    private var observer: NSObjectProtocol?
    private let logger = Logger(subsystem: "com.holo.Holo", category: "AccountHint")

    /// 同步取值（读上次落盘的哈希）；首次调用顺带在后台刷新一次。
    func headerValue() -> String? {
        startRefreshIfNeeded()
        let value = UserDefaults.standard.string(forKey: defaultsKey)
        return (value?.isEmpty == false) ? value : nil
    }

    private func startRefreshIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !refreshStarted else { return }
        refreshStarted = true
        observer = NotificationCenter.default.addObserver(
            forName: .CKAccountChanged, object: nil, queue: nil
        ) { [weak self] _ in
            UserDefaults.standard.removeObject(forKey: self?.defaultsKey ?? "")
            Task.detached { await self?.refresh() }
        }
        Task.detached { [weak self] in await self?.refresh() }
    }

    private func refresh() async {
        guard CloudKitRuntimeAvailability.isAvailable else { return }
        let container = CKContainer(identifier: CloudKitRuntimeAvailability.containerIdentifier)
        do {
            let recordName = try await container.userRecordID().recordName
            let digest = SHA256.hash(data: Data("holo-account-v1:\(recordName)".utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            UserDefaults.standard.set(hex, forKey: defaultsKey)
        } catch let error as CKError where error.code == .notAuthenticated {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } catch {
            logger.error("读取 iCloud 账号标识失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}

nonisolated final class HoloBackendDeviceIdentity {
    static let shared = HoloBackendDeviceIdentity()

    private let key = "holo.backend.deviceId"
    /// Keychain 账号：同设备卸载重装后 Keychain 存活而 UserDefaults 清空，
    /// 设备身份以 Keychain 为最高优先来源，付费权益（按 deviceId 归属）不因重装丢失
    private static let keychainAccount = "com.holo.device.identity"
    private let userDefaults: UserDefaults
    /// iCloud 键值存储：换机/抹机重装（Keychain 与 UserDefaults 都不迁移）后，
    /// 登录同一 iCloud 账号的设备仍可找回同一 deviceId（后端 entitlement 按 deviceId 判定）
    private let iCloudStore = NSUbiquitousKeyValueStore.default

    /// 进程内缓存：deviceId 在一次运行内不会变化，避免每个请求都走 Keychain/UserDefaults
    private var cachedDeviceId: String?

    var deviceId: String {
        if let cached = cachedDeviceId { return cached }

        let resolved = resolveDeviceId()
        cachedDeviceId = resolved
        return resolved
    }

    private func resolveDeviceId() -> String {
        // 1) Keychain：同设备卸载重装后仍存活，最高优先
        if let keychainValue = Self.loadFromKeychain(), !keychainValue.isEmpty {
            if userDefaults.string(forKey: key) != keychainValue {
                userDefaults.set(keychainValue, forKey: key)
            }
            syncToICloudIfNeeded(keychainValue)
            return keychainValue
        }
        // 2) 本地缓存命中（含历史用户：顺带迁入 Keychain）
        if let existing = userDefaults.string(forKey: key), !existing.isEmpty {
            Self.saveToKeychain(existing)
            syncToICloudIfNeeded(existing)
            return existing
        }
        // 3) iCloud KVS 有（换机/抹机后恢复）
        if let restored = iCloudStore.string(forKey: key), !restored.isEmpty {
            userDefaults.set(restored, forKey: key)
            Self.saveToKeychain(restored)
            return restored
        }
        // 4) 全新设备：生成并三写
        let created = UUID().uuidString
        userDefaults.set(created, forKey: key)
        Self.saveToKeychain(created)
        iCloudStore.set(created, forKey: key)
        iCloudStore.synchronize()
        return created
    }

    /// 历史 deviceId 尚未进 iCloud（未登录 iCloud 的用户 KVS 不可用，跳过静默）
    private func syncToICloudIfNeeded(_ deviceId: String) {
        guard iCloudStore.string(forKey: key) != deviceId else { return }
        iCloudStore.set(deviceId, forKey: key)
        iCloudStore.synchronize()
    }

    private static func loadFromKeychain() -> String? {
        var query = KeychainService.baseQuery(account: keychainAccount)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func saveToKeychain(_ value: String) {
        SecItemDelete(KeychainService.baseQuery(account: keychainAccount) as CFDictionary)
        var addQuery = KeychainService.baseQuery(account: keychainAccount)
        addQuery[kSecValueData as String] = Data(value.utf8)
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    private init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }
}
