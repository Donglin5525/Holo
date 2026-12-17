//
//  AIProvider.swift
//  Holo
//
//  AI Provider 协议定义
//  统一的 AI 服务接口
//

import Foundation

/// 记忆洞察生成结果（包含原始响应和 Prompt 版本信息）
nonisolated struct MemoryInsightGenerationResult: Sendable {
    let rawResponse: String
    let promptType: String
    let promptVersion: Int?
    let requestId: String?

    init(
        rawResponse: String,
        promptType: String,
        promptVersion: Int?,
        requestId: String? = nil
    ) {
        self.rawResponse = rawResponse
        self.promptType = promptType
        self.promptVersion = promptVersion
        self.requestId = requestId
    }
}

/// 健康洞察生成结果（包含原始响应和 Prompt 版本，promptVersion 供缓存判断升级失效）
nonisolated struct HealthInsightGenerationResult: Sendable {
    let rawResponse: String
    let promptVersion: Int?
}

/// AI 服务提供者协议
protocol AIProvider {
    /// 最近一次 LLM 调用的日志（请求+响应），由 Provider 在每次调用后更新
    var lastCallLog: LLMCallLog? { get }

    /// 解析用户输入（意图识别 + 数据提取）
    func parseUserInput(_ input: String, context: UserContext) async throws -> ParsedResult

    /// 非流式对话
    func chat(messages: [ChatMessageDTO], userContext: UserContext) async throws -> String

    /// 灵活查询结构化规划
    func completeFlexibleQueryPlan(prompt: String, userContext: UserContext) async throws -> String

    /// 每周计划组装（简单结构化 JSON；声明在协议本体以获得动态派发，
    /// HoloBackendAIProvider 覆盖为专用 purpose 走 JSON 模式+none 推理档）
    func completeWeeklyPlan(prompt: String, context: UserContext) async throws -> String

    /// 流式对话
    func chatStreaming(messages: [ChatMessageDTO], userContext: UserContext) -> AsyncThrowingStream<String, Error>

    /// 流式对话（扩展参数，支持分析模式）
    func chatStreaming(
        messages: [ChatMessageDTO],
        userContext: UserContext,
        systemContextOverride: String?,
        promptType: PromptManager.PromptType
    ) -> AsyncThrowingStream<String, Error>

    /// 批量解析用户输入（多动作支持）
    func parseUserInputBatch(_ input: String, context: UserContext) async throws -> AIParseBatch

    /// 结构化执行参数解析（分期记账/重复任务）
    func parseActionInput(
        _ input: String,
        context: UserContext,
        kind: AIActionParserKind
    ) async throws -> AIParseBatch

    /// 生成记忆洞察（自定义 prompt + 结构化 context JSON）
    func generateMemoryInsight(type: InsightType, contextJSON: String) async throws -> MemoryInsightGenerationResult

    /// 生成记忆洞察（流式接收）
    /// 端到端流式：避免非流式长生成期间连接无数据传输，被移动网络 NAT 判定空闲并 RST
    /// （导致 nginx 499 / iOS -1005）。流式 chunk 透传给调用方累积后解析。
    /// 不支持流式的 Provider 回退到非流式 generateMemoryInsight。
    func generateMemoryInsightStreaming(type: InsightType, contextJSON: String) -> AsyncThrowingStream<String, Error>

    /// 生成健康洞察（健康专用 system prompt + 结构化 context JSON，JSON mode）
    func generateHealthInsight(contextJSON: String) async throws -> HealthInsightGenerationResult

    // MARK: 通用个人情境（实施方案 §11）
    // 声明在协议本体以获得动态派发（与 completeWeeklyPlan 同理）；
    // 输入为程序组装好的结构化 prompt，输出为原始 JSON 文本（解析与校验在服务层）。

    /// 领域内开放关系萃取：从来源包中提取情境候选。
    func extractPersonalContext(prompt: String, context: UserContext) async throws -> String

    /// 候选语义核验：批量检查 supported/qualified/unsupported。
    func verifyPersonalContext(prompt: String, context: UserContext) async throws -> String

    /// 显式入口无 frame 时的目标框架准备。
    func prepareContextRequest(prompt: String, context: UserContext) async throws -> String

    /// 本次方案生成（结构化 JSON 契约输出）。
    func generateContextPlan(prompt: String, context: UserContext) async throws -> String

    /// Matter 对账（typed proposal 契约输出）。
    func reconcileMatter(prompt: String, context: UserContext) async throws -> String

    /// 任务分步推进提案（matter_execution_plan 契约输出；2026-09-25 实施规格 §6.3）。
    /// usageActionId 为拆解流程稳定额度动作 ID：同一次拆解（含澄清追问/修复重试）只扣一次额度。
    func generateExecutionPlan(prompt: String, context: UserContext, usageActionId: String?) async throws -> String

    /// 任务「帮我起个头」（task_starter 契约输出；2026-12-13 个人小事与破拖延助理）。
    func generateTaskStarter(prompt: String, usageActionId: String?) async throws -> String
}

/// 支持通用情境向量批量的 Provider 能力协议（可选能力）。
/// 不支持的 Provider 降级混合词法检索，不得悄悄把原文改发另一家。
protocol HoloContextEmbeddingProvider: AIProvider {
    /// 批量文本向量（1-16 条，每条 ≤2000 字符，由调用方保证）。
    func embedPersonalContext(texts: [String]) async throws -> [[Double]]
}

/// 结构化执行解析类型
nonisolated enum AIActionParserKind: Sendable {
    case financeInstallment
    case taskRepeat

    var promptType: PromptManager.PromptType {
        switch self {
        case .financeInstallment: return .financeActionParser
        case .taskRepeat: return .taskActionParser
        }
    }

    var defaultIntent: AIIntent {
        switch self {
        case .financeInstallment: return .recordExpense
        case .taskRepeat: return .createTask
        }
    }
}

extension AIProvider {
    /// 非 HoloBackend Provider 保持兼容，回退到现有非流式对话。
    func completeFlexibleQueryPlan(prompt: String, userContext: UserContext) async throws -> String {
        try await chat(
            messages: [ChatMessageDTO(role: "user", content: prompt)],
            userContext: userContext
        )
    }

    /// 便捷方法：不带分析参数的流式对话（向后兼容）
    func chatStreaming(
        messages: [ChatMessageDTO],
        userContext: UserContext
    ) -> AsyncThrowingStream<String, Error> {
        chatStreaming(
            messages: messages,
            userContext: userContext,
            systemContextOverride: nil,
            promptType: .systemPrompt
        )
    }

    /// 默认实现：不支持记忆洞察
    func generateMemoryInsight(type: InsightType, contextJSON: String) async throws -> MemoryInsightGenerationResult {
        throw APIError.serverError("当前 Provider 不支持记忆洞察生成")
    }

    /// 默认实现：流式洞察回退到非流式（拼成单次 yield，调用方无感）
    func generateMemoryInsightStreaming(type: InsightType, contextJSON: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    let result = try await generateMemoryInsight(type: type, contextJSON: contextJSON)
                    continuation.yield(result.rawResponse)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    /// 默认实现：不支持健康洞察生成
    func generateHealthInsight(contextJSON: String) async throws -> HealthInsightGenerationResult {
        throw APIError.serverError("当前 Provider 不支持健康洞察生成")
    }

    /// 默认实现：不支持通用情境四方法（OpenAICompatibleProvider 覆盖为 iOS 后备契约）。
    func extractPersonalContext(prompt: String, context: UserContext) async throws -> String {
        throw APIError.serverError("当前 Provider 不支持个人情境萃取")
    }

    func verifyPersonalContext(prompt: String, context: UserContext) async throws -> String {
        throw APIError.serverError("当前 Provider 不支持个人情境核验")
    }

    func prepareContextRequest(prompt: String, context: UserContext) async throws -> String {
        throw APIError.serverError("当前 Provider 不支持个人情境请求准备")
    }

    func generateContextPlan(prompt: String, context: UserContext) async throws -> String {
        throw APIError.serverError("当前 Provider 不支持个人情境规划")
    }

    func reconcileMatter(prompt: String, context: UserContext) async throws -> String {
        throw APIError.serverError("当前 Provider 不支持 Matter 对账")
    }

    func generateExecutionPlan(prompt: String, context: UserContext, usageActionId: String?) async throws -> String {
        throw APIError.serverError("当前 Provider 不支持分步推进提案")
    }

    func generateTaskStarter(prompt: String, usageActionId: String?) async throws -> String {
        throw APIError.serverError("当前 Provider 不支持任务起头助手")
    }

    /// 默认实现：不支持结构化执行解析
    func parseActionInput(
        _ input: String,
        context: UserContext,
        kind: AIActionParserKind
    ) async throws -> AIParseBatch {
        throw APIError.serverError("当前 Provider 不支持结构化执行解析")
    }

    /// 非流式目标规划调用
    func completeGoalPlanning(prompt: String, context: UserContext) async throws -> String {
        let messages = [
            ChatMessageDTO(role: "user", content: prompt)
        ]
        var text = ""
        for try await chunk in chatStreaming(messages: messages, userContext: context) {
            text += chunk
        }
        return text
    }

    /// 非流式每周计划生成调用
    func completeWeeklyPlan(prompt: String, context: UserContext) async throws -> String {
        try await completeGoalPlanning(prompt: prompt, context: context)
    }

    /// 默认实现：将单意图结果包装为 batch
    func parseUserInputBatch(_ input: String, context: UserContext) async throws -> AIParseBatch {
        let single = try await parseUserInput(input, context: context)

        let mode: AIInteractionMode
        switch single.intent {
        case _ where single.intent.isQuery:
            mode = .query
        case .unknown:
            mode = single.needsClarification ? .clarification : .unknown
        default:
            mode = .singleAction
        }

        return AIParseBatch(
            mode: mode,
            items: [single.asParseItem],
            needsClarification: single.needsClarification,
            clarificationQuestion: single.clarificationQuestion,
            fallbackResponseText: single.responseText
        )
    }
}
