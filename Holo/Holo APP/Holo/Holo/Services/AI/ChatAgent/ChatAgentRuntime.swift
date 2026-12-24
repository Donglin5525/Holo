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

nonisolated struct ChatAgentWrittenAction: Equatable, Sendable {
    let intentRawValue: String
    let summaryText: String
    let renderData: [String: String]
    let linkedEntityType: String?
    let linkedEntityId: String?

    init(
        intentRawValue: String,
        summaryText: String = "",
        renderData: [String: String],
        linkedEntityType: String? = nil,
        linkedEntityId: String? = nil
    ) {
        self.intentRawValue = intentRawValue
        self.summaryText = summaryText
        self.renderData = renderData
        self.linkedEntityType = linkedEntityType
        self.linkedEntityId = linkedEntityId
    }
}

// MARK: - 购物小账跨轮与重启持久化上下文（零 Schema 改动，存 ChatMessage.extractedDataJSON）

nonisolated struct ChatAgentReceiptRef: Codable, Equatable, Sendable {
    let transactionId: String
    let date: String
    let time: String?
    let merchant: String
    let account: String?
    let amount: Double
    let lineItemCount: Int?

    init(
        transactionId: String,
        date: String,
        time: String? = nil,
        merchant: String,
        account: String? = nil,
        amount: Double,
        lineItemCount: Int? = nil
    ) {
        self.transactionId = transactionId
        self.date = date
        self.time = time
        self.merchant = merchant
        self.account = account
        self.amount = amount
        self.lineItemCount = lineItemCount
    }
}

nonisolated struct ChatAgentReceiptContextState: Codable, Equatable, Sendable {
    var recentReceipts: [ChatAgentReceiptRef]
    var lockedTransactionId: String?
    var lastItemKeyword: String?
    var lastMerchant: String?
    var pendingReplenishmentProposal: PendingReplenishmentProposal?
    var consumedProposalIds: [UUID]

    init(
        recentReceipts: [ChatAgentReceiptRef] = [],
        lockedTransactionId: String? = nil,
        lastItemKeyword: String? = nil,
        lastMerchant: String? = nil,
        pendingReplenishmentProposal: PendingReplenishmentProposal? = nil,
        consumedProposalIds: [UUID] = []
    ) {
        self.recentReceipts = recentReceipts
        self.lockedTransactionId = lockedTransactionId
        self.lastItemKeyword = lastItemKeyword
        self.lastMerchant = lastMerchant
        self.pendingReplenishmentProposal = pendingReplenishmentProposal
        self.consumedProposalIds = consumedProposalIds
    }

    static let extractedDataKey = "chatAgentReceiptContext"

    func toJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from raw: String?) -> ChatAgentReceiptContextState? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ChatAgentReceiptContextState.self, from: data)
    }
}

nonisolated struct ChatAgentToolExecutionOutput: Equatable, Sendable {
    /// 回传给云端模型的精炼结构化 JSON 字符串（字数受控，明细留在本地纸面卡）
    let modelResultJSON: String
    /// 可选：本地生成的 V2 纸面查询卡（立即挂入对话消息流）
    let paperCard: TaskQueryCardPayload?
    /// 可选：本地写操作成功落库后的实体与卡片渲染快照（供气泡渲染记账/任务/打卡卡片与正确意图标签）
    let writtenAction: ChatAgentWrittenAction?
    /// 可选：方向 A 纸面专注控制卡
    let focusCard: ChatAgentFocusCardPayload?
    /// 可选：统一极简纸面回执条
    let actionReceipt: ChatAgentActionReceiptPayload?
    /// 可选：红灯高危删除 / 彻底遗忘确认卡
    let dangerConfirm: ChatAgentDangerConfirmPayload?
    /// 可选：触发深度分析闸门请求（M2 仅当 explicitRequest == false 时弹确认卡，true 时直启）
    let deepAnalysisRequest: ChatAgentDeepAnalysisTrigger?
    /// 可选：购物小账跨轮上下文更新（单票候选、锁定单票、商品话题、待确认补货提案）
    let receiptContextUpdate: ChatAgentReceiptContextState?
    /// 可选：思考胶囊单步命中摘要（如「12 笔」「4 项安排」「命中 2 条」）
    let stepDetail: String?
    /// 可选：思考胶囊读取的数据源芯片
    let dataSource: ChatThinkingDataSource?
    /// 可选：按需记忆深查命中的记忆引用列表
    let recalledMemories: [ChatThinkingMemoryRef]
    /// 本步工具是否执行失败
    let isError: Bool
    /// 写操作工具是否实际完成了持久化写入
    let didApplyWrite: Bool

    init(
        modelResultJSON: String,
        paperCard: TaskQueryCardPayload? = nil,
        writtenAction: ChatAgentWrittenAction? = nil,
        focusCard: ChatAgentFocusCardPayload? = nil,
        actionReceipt: ChatAgentActionReceiptPayload? = nil,
        dangerConfirm: ChatAgentDangerConfirmPayload? = nil,
        deepAnalysisRequest: ChatAgentDeepAnalysisTrigger? = nil,
        receiptContextUpdate: ChatAgentReceiptContextState? = nil,
        stepDetail: String? = nil,
        dataSource: ChatThinkingDataSource? = nil,
        recalledMemories: [ChatThinkingMemoryRef] = [],
        isError: Bool = false,
        didApplyWrite: Bool = false
    ) {
        self.modelResultJSON = modelResultJSON
        self.paperCard = paperCard
        self.writtenAction = writtenAction
        self.focusCard = focusCard
        self.actionReceipt = actionReceipt
        self.dangerConfirm = dangerConfirm
        self.deepAnalysisRequest = deepAnalysisRequest
        self.receiptContextUpdate = receiptContextUpdate
        self.stepDetail = stepDetail
        self.dataSource = dataSource
        self.recalledMemories = recalledMemories
        self.isError = isError
        self.didApplyWrite = didApplyWrite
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
    /// 写工具成功落库后的实体卡片与意图快照（记账卡/任务卡/打卡卡等）
    case writtenAction(ChatAgentWrittenAction)
    /// 方向 A 纸面专注控制卡
    case focusCard(ChatAgentFocusCardPayload)
    /// 统一极简纸面回执条
    case actionReceipt(ChatAgentActionReceiptPayload)
    /// 红灯高危删除 / 彻底遗忘确认卡
    case dangerConfirm(ChatAgentDangerConfirmPayload)
    /// 深度分析触发信号（由 UI 按 explicitRequest 决定直启或弹确认卡）
    case deepAnalysisTrigger(ChatAgentDeepAnalysisTrigger)
    /// 购物小账跨轮上下文更新（候选小票、锁定单票、商品词、待确认补货提案）
    case receiptContextUpdate(ChatAgentReceiptContextState)
    /// 写工具执行结果反馈（区分是否真实持久化）
    case writeToolResolved(applied: Bool)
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
        var hasExecutedWriteTool = false
        var hasAttemptedHallucinationRecovery = false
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

            // 无工具调用 → 先过「反假装落库」硬守门，防止模型未调工具却口头回「已记录」
            // 仅在整轮 0 次调用任何工具（executedToolCallIDs.isEmpty）时触发，避免误伤「查完数据后汇报已记录 3 笔」的正常查询回答。
            guard !roundOutcome.toolCalls.isEmpty, roundsUsed <= maxToolRounds else {
                let candidateText = roundOutcome.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
                if executedToolCallIDs.isEmpty,
                   !hasExecutedWriteTool,
                   !hasAttemptedHallucinationRecovery,
                   roundsUsed <= maxToolRounds,
                   Self.looksLikeHallucinatedWriteClaim(candidateText) {
                    hasAttemptedHallucinationRecovery = true
                    await onEvent(.resetTextForNextRound)
                    conversation.append(.assistant(candidateText))
                    conversation.append(.user("【系统核验失败】你刚才没有发起任何工具调用，用户的数据并未写入数据库。请立即针对用户的上一条输入调用对应的写工具（manage_finance / manage_tasks / manage_life_records）完成实际落库，严禁仅口头回复已记录或已完成。"))
                    continue
                }
                if executedToolCallIDs.isEmpty,
                   !hasExecutedWriteTool,
                   !hasAttemptedHallucinationRecovery,
                   roundsUsed <= maxToolRounds,
                   Self.looksLikeRepeatedQuestionAfterConfirmation(
                    userInput: userInput,
                    candidateText: candidateText,
                    conversation: conversation
                   ) {
                    hasAttemptedHallucinationRecovery = true
                    await onEvent(.resetTextForNextRound)
                    conversation.append(.assistant(candidateText))
                    conversation.append(.user("【系统核验提示】用户刚刚回复了确认，但你没有调用任何工具。请直接结合上下文调用对应工具完成操作，不要在未调用工具的情况下重复提问。"))
                    continue
                }
                if !hasAttemptedHallucinationRecovery,
                   roundsUsed <= maxToolRounds,
                   Self.looksLikeRawToolCallText(candidateText) {
                    hasAttemptedHallucinationRecovery = true
                    await onEvent(.resetTextForNextRound)
                    conversation.append(.assistant(candidateText))
                    conversation.append(.user("【系统核验失败】你刚才把工具调用写成了纯文本（如 [TOOL_CALL]），客户端无法执行。请改为通过原生 tool_calls 机制直接发起工具调用，严禁在正文输出 [TOOL_CALL] 或 JSON 工具文本。"))
                    continue
                }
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
                if Self.writeToolNames.contains(call.function.name) {
                    hasExecutedWriteTool = true
                    await onEvent(.writeToolResolved(applied: output.didApplyWrite || output.writtenAction != nil))
                }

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
                if let written = output.writtenAction {
                    await onEvent(.writtenAction(written))
                }
                if let focus = output.focusCard {
                    await onEvent(.focusCard(focus))
                }
                if let receipt = output.actionReceipt {
                    await onEvent(.actionReceipt(receipt))
                }
                if let danger = output.dangerConfirm {
                    await onEvent(.dangerConfirm(danger))
                }
                if let trigger = output.deepAnalysisRequest {
                    await onEvent(.deepAnalysisTrigger(trigger))
                }
                if let receiptCtx = output.receiptContextUpdate {
                    await onEvent(.receiptContextUpdate(receiptCtx))
                }

                conversation.append(.toolResult(
                    toolCallId: call.id,
                    content: Self.cappedModelPayload(output.modelResultJSON)
                ))
            }
        }
    }

    private static let writeToolNames: Set<String> = [
        ChatAgentToolName.manageFinance.rawValue,
        ChatAgentToolName.manageTasks.rawValue,
        ChatAgentToolName.manageLifeRecords.rawValue,
        ChatAgentToolName.manageFocusAndContext.rawValue,
    ]

    /// 检测模型偶发将工具调用以纯文本标记 `[TOOL_CALL]` / `<tool_call>` 泄漏到正文的情况。
    static func looksLikeRawToolCallText(_ text: String) -> Bool {
        let upper = text.uppercased()
        return upper.contains("[TOOL_CALL]") || upper.contains("<TOOL_CALL>")
    }

    /// 检测「0 写工具调用却口头宣称已落库」的模型幻觉（如「已记录」「已帮你记下」「已创建」「已调整」）。
    static func looksLikeHallucinatedWriteClaim(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return false }

        let negationTokens = ["未", "没有", "无法", "不能", "失败", "没找到", "暂不支持", "需要确认", "请确认", "取消"]
        if negationTokens.contains(where: { trimmed.contains($0) }) {
            return false
        }

        let claimTokens = [
            "已记录", "已记下", "已记账", "已入账", "已帮你记", "已为你记", "记下了", "记好了", "记上了",
            "已创建", "已添加", "已新建", "已帮你建", "已为你建",
            "已更新", "已修改", "已调整", "已改到", "已排到", "已顺延", "已推迟", "改好了", "排好了",
            "已将", "已把", "已帮你把", "已为你把", "已打卡", "已完成打卡", "已保存"
        ]
        return claimTokens.contains(where: { trimmed.contains($0) })
    }

    /// 检测「用户回复确认词后，模型 0 工具调用并重复反问」的死循环。
    static func looksLikeRepeatedQuestionAfterConfirmation(
        userInput: String,
        candidateText: String,
        conversation: [ChatAgentMessageDTO]
    ) -> Bool {
        let userTrimmed = userInput.trimmingCharacters(in: CharacterSet(charactersIn: "。！!.,，？? \t\n"))
        guard !userTrimmed.isEmpty, userTrimmed.count <= 12 else { return false }
        let confirmPrefixes = ["是的", "对的", "好", "好的", "确认", "没错", "嗯", "行", "可以", "记上", "对"]
        let isConfirm = confirmPrefixes.contains(where: {
            userTrimmed == $0
                || userTrimmed.hasPrefix("\($0)，")
                || userTrimmed.hasPrefix("\($0),")
                || userTrimmed.hasPrefix("\($0) ")
        })
        guard isConfirm else { return false }

        let candidateTrimmed = candidateText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidateTrimmed.isEmpty, candidateTrimmed.count <= 120,
              candidateTrimmed.contains("？") || candidateTrimmed.contains("?") else {
            return false
        }

        guard let lastAssistant = conversation.dropLast().last(where: { $0.role == "assistant" })?.content?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              lastAssistant.hasSuffix("？") || lastAssistant.hasSuffix("?") || lastAssistant.contains("？") else {
            return false
        }
        let actionTokens = [
            "记录", "记上", "记下", "记账", "记到", "帮你记", "为你记",
            "删除", "删掉", "修改", "改成", "创建", "新建",
            "打卡", "补卡", "补记", "转账", "退款", "开启",
            "设置", "更新", "暂停", "恢复", "归档", "取消",
            "遗忘", "停用", "更正", "延期", "完成",
        ]
        return actionTokens.contains(where: { lastAssistant.contains($0) })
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
