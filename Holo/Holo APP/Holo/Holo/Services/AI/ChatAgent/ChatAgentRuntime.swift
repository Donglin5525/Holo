//
//  ChatAgentRuntime.swift
//  Holo
//
//  Holo 1.2.3+ 原生 Tool Calling 自由对话端云协同运行时（iOS + Mac 共享核心）。
//  核心护栏：
//  1. 一次用户输入全程复用同一 usageActionId（后端幂等账本保证只扣 1 次聊天积分）。
//  2. 单次用户输入硬限制最多 maxRounds（默认 3）轮工具往返，防死循环与成本失控。
//  3. 并发执行单轮下发的多个工具（TaskGroup），并按 toolCall.id 幂等防重入。
//  4. 坏参数/未知工具不崩溃，向模型返回清晰纠错回执实现自愈。
//

import Foundation

// MARK: - 传输层与本地工具执行协议（便于单测与 M3 写操作热插拔）

protocol ChatAgentTransport: Sendable {
    func streamChatAgentRound(
        messages: [ChatAgentMessageDTO],
        tools: [ChatAgentToolDefinition],
        usageActionId: String,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAgentRoundOutcome
}

nonisolated struct ChatAgentToolExecutionOutput: Equatable, Sendable {
    /// 回传给云端模型的精炼结构化 JSON 字符串（字数受控，明细留在本地纸面卡）
    let modelResultJSON: String
    /// 可选：本地生成的 V2 纸面查询卡（立即挂入对话消息流）
    let paperCard: TaskQueryCardPayload?
    /// 可选：触发深度分析闸门请求（M2 仅当 explicitRequest == false 时弹确认卡，true 时直启）
    let deepAnalysisRequest: ChatAgentDeepAnalysisTrigger?
    /// 可选：思考胶囊单步命中摘要（如「12 笔」「4 项安排」「命中 2 条」）
    let stepDetail: String?
    /// 可选：思考胶囊读取的数据源芯片
    let dataSource: ChatThinkingDataSource?
    /// 可选：按需记忆深查命中的记忆引用列表
    let recalledMemories: [ChatThinkingMemoryRef]
    /// 本步工具是否执行失败
    let isError: Bool

    init(
        modelResultJSON: String,
        paperCard: TaskQueryCardPayload? = nil,
        deepAnalysisRequest: ChatAgentDeepAnalysisTrigger? = nil,
        stepDetail: String? = nil,
        dataSource: ChatThinkingDataSource? = nil,
        recalledMemories: [ChatThinkingMemoryRef] = [],
        isError: Bool = false
    ) {
        self.modelResultJSON = modelResultJSON
        self.paperCard = paperCard
        self.deepAnalysisRequest = deepAnalysisRequest
        self.stepDetail = stepDetail
        self.dataSource = dataSource
        self.recalledMemories = recalledMemories
        self.isError = isError
    }
}

nonisolated struct ChatAgentStepStartInfo: Equatable, Sendable {
    let id: String
    let title: String
    let domainLabel: String?
}

nonisolated struct ChatAgentDeepAnalysisTrigger: Equatable, Sendable {
    let analysisType: String
    let question: String
    let explicitRequest: Bool
}

protocol ChatAgentToolDispatcher: Sendable {
    /// 给 UI 展示的极简无装饰状态文案（如「正在查看本周餐饮记录…」）
    func statusHint(for toolCall: ChatAgentToolCall) -> String
    /// 给思考胶囊展示的简短领域名（如「账单」「日程」「记忆」）
    func stepDomainLabel(for toolCall: ChatAgentToolCall) -> String?
    /// 在客户端本地安全执行工具调用（绝不抛致命异常）
    func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput
}

extension ChatAgentToolDispatcher {
    func stepDomainLabel(for toolCall: ChatAgentToolCall) -> String? { nil }
}

// MARK: - UI 消费事件流

nonisolated enum ChatAgentTurnEvent: Equatable, Sendable {
    /// 工具执行中的极简状态提示
    case statusHint(String)
    /// 本轮并发工具调用开始（供思考胶囊展示步骤）
    case toolCallsStarted([ChatAgentStepStartInfo])
    /// 单个工具调用执行完毕（回填命中摘要、数据源与记忆引用）
    case toolCallFinished(
        id: String,
        detail: String?,
        dataSource: ChatThinkingDataSource?,
        recalledMemories: [ChatThinkingMemoryRef],
        failed: Bool
    )
    /// 过渡轮次触发了工具调用，清空上一轮过渡文本，避免与最终轮回复拼接重复
    case resetTextForNextRound
    /// 工具产出的 V2 纸面查询卡（可立即渲染在气泡上方/内部）
    case paperCard(TaskQueryCardPayload)
    /// 深度分析触发信号（由 UI 按 explicitRequest 决定直启或弹确认卡）
    case deepAnalysisTrigger(ChatAgentDeepAnalysisTrigger)
    /// 云端流式自然人话增量
    case textDelta(String)
    /// 整轮对话正常收口
    case completed(finalText: String, roundsUsed: Int)
}

// MARK: - 端云协同运行时

final class ChatAgentRuntime: Sendable {
    static let defaultMaxToolRounds = 3

    private let transport: any ChatAgentTransport
    private let dispatcher: any ChatAgentToolDispatcher
    private let tools: [ChatAgentToolDefinition]
    private let maxToolRounds: Int

    init(
        transport: any ChatAgentTransport,
        dispatcher: any ChatAgentToolDispatcher,
        tools: [ChatAgentToolDefinition] = ChatAgentToolCatalog.allTools,
        maxToolRounds: Int = ChatAgentRuntime.defaultMaxToolRounds
    ) {
        self.transport = transport
        self.dispatcher = dispatcher
        self.tools = tools
        self.maxToolRounds = max(1, maxToolRounds)
    }

    /// 执行一次完整的自由对话轮次（0..maxToolRounds 次工具往返 + 最终流式人话）。
    func runTurn(
        historyMessages: [ChatAgentMessageDTO],
        userInput: String,
        usageActionId: String = UUID().uuidString,
        memoryEnvelope: String? = nil,
        onEvent: @escaping @Sendable (ChatAgentTurnEvent) async -> Void
    ) async throws -> String {
        var conversation = historyMessages
        if let memoryEnvelope, !memoryEnvelope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            conversation.append(.system(memoryEnvelope))
        }
        conversation.append(.user(userInput))

        var executedToolCallIDs = Set<String>()
        var cachedOutputsByID: [String: ChatAgentToolExecutionOutput] = [:]
        var roundsUsed = 0
        var accumulatedFinalText = ""

        while true {
            try Task.checkCancellation()
            roundsUsed += 1

            // 达到工具往返上限时，本轮不再给 tools，强制模型基于已有事实自然收尾
            let toolsForThisRound = roundsUsed <= maxToolRounds ? tools : []

            let roundOutcome = try await transport.streamChatAgentRound(
                messages: conversation,
                tools: toolsForThisRound,
                usageActionId: usageActionId,
                onTextDelta: { delta in
                    await onEvent(.textDelta(delta))
                }
            )

            // 无工具调用 → 对话自然结束（仅保留最终轮正文，不把过渡轮废话拼接进最终答案）
            guard !roundOutcome.toolCalls.isEmpty, roundsUsed <= maxToolRounds else {
                let finalText = roundOutcome.textContent.isEmpty ? accumulatedFinalText : roundOutcome.textContent
                await onEvent(.completed(finalText: finalText, roundsUsed: roundsUsed))
                return finalText
            }

            if !roundOutcome.textContent.isEmpty {
                accumulatedFinalText = roundOutcome.textContent
                await onEvent(.resetTextForNextRound)
            }

            // 同轮去重：防止 Qwen 偶发在同一轮下发两个完全相同的 tool_call
            let deduplicatedCalls = Self.deduplicateToolCalls(roundOutcome.toolCalls)

            // 记录 assistant 的 tool_calls 轮次（传给模型时去掉过渡正文，保持上下文干净）
            conversation.append(.assistantToolCalls(deduplicatedCalls, content: nil))

            // 给 UI 展示极简状态提示 + 思考胶囊步骤启动
            let startedSteps = deduplicatedCalls.map { call in
                ChatAgentStepStartInfo(
                    id: call.id,
                    title: dispatcher.statusHint(for: call),
                    domainLabel: dispatcher.stepDomainLabel(for: call)
                )
            }
            if !startedSteps.isEmpty {
                await onEvent(.toolCallsStarted(startedSteps))
            }
            if let firstHint = startedSteps.first?.title, !firstHint.isEmpty {
                await onEvent(.statusHint(firstHint))
            }

            // 并发执行本轮所有工具调用（保留原序，且按 toolCall.id 幂等防重复写入）
            let callsToRun = deduplicatedCalls
            let alreadyCached = cachedOutputsByID
            let alreadyExecuted = executedToolCallIDs

            let indexedOutputs: [(Int, ChatAgentToolCall, ChatAgentToolExecutionOutput)] = await withTaskGroup(
                of: (Int, ChatAgentToolCall, ChatAgentToolExecutionOutput).self
            ) { group in
                for (index, call) in callsToRun.enumerated() {
                    group.addTask { [dispatcher] in
                        if alreadyExecuted.contains(call.id), let cached = alreadyCached[call.id] {
                            return (index, call, cached)
                        }
                        let output = await dispatcher.execute(toolCall: call)
                        return (index, call, output)
                    }
                }
                var collected: [(Int, ChatAgentToolCall, ChatAgentToolExecutionOutput)] = []
                for await item in group {
                    collected.append(item)
                }
                return collected.sorted(by: { $0.0 < $1.0 })
            }

            for (_, call, output) in indexedOutputs {
                executedToolCallIDs.insert(call.id)
                cachedOutputsByID[call.id] = output

                await onEvent(.toolCallFinished(
                    id: call.id,
                    detail: output.stepDetail,
                    dataSource: output.dataSource,
                    recalledMemories: output.recalledMemories,
                    failed: output.isError
                ))

                if let card = output.paperCard {
                    await onEvent(.paperCard(card))
                }
                if let trigger = output.deepAnalysisRequest {
                    await onEvent(.deepAnalysisTrigger(trigger))
                }

                conversation.append(.toolResult(
                    toolCallId: call.id,
                    content: Self.cappedModelPayload(output.modelResultJSON)
                ))
            }
        }
    }

    /// 同轮去重：相同工具名 + 相同参数的重复调用只保留第一条
    private static func deduplicateToolCalls(_ calls: [ChatAgentToolCall]) -> [ChatAgentToolCall] {
        var seen = Set<String>()
        var result: [ChatAgentToolCall] = []
        for call in calls {
            let normalizedArgs = call.function.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "\(call.function.name)|\(normalizedArgs)"
            if seen.insert(key).inserted {
                result.append(call)
            }
        }
        return result
    }

    /// 保护云端上下文与成本：工具返回给模型的摘要文本硬封顶 5500 字（各域查询器已做结构化条数与长度裁剪）
    private static func cappedModelPayload(_ raw: String, maxChars: Int = 5500) -> String {
        guard raw.count > maxChars else { return raw }
        return String(raw.prefix(maxChars)) + "...(已截断，完整明细已展示在卡片中)"
    }
}
