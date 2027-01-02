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

    func streamChatAgentRound(
        messages: [ChatAgentMessageDTO],
        tools: [ChatAgentToolDefinition],
        toolChoice: String,
        usageActionId: String,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAgentRoundOutcome
}

extension ChatAgentTransport {
    func streamChatAgentRound(
        messages: [ChatAgentMessageDTO],
        tools: [ChatAgentToolDefinition],
        toolChoice: String,
        usageActionId: String,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAgentRoundOutcome {
        try await streamChatAgentRound(
            messages: messages,
            tools: tools,
            usageActionId: usageActionId,
            onTextDelta: onTextDelta
        )
    }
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

/// 上一轮助手就某个习惯问过「要打卡吗」。用户下一轮明确答复「好/是的」时，
/// 这个习惯视为「上下文已确认的指代」（别名、代词都靠这一步落地，不靠猜）。
nonisolated struct PendingHabitCheckIn: Codable, Equatable, Sendable {
    let habitId: UUID
    let habitName: String
}

nonisolated struct ChatAgentReceiptContextState: Codable, Equatable, Sendable {
    var recentReceipts: [ChatAgentReceiptRef]
    var lockedTransactionId: String?
    var lastItemKeyword: String?
    var lastMerchant: String?
    var pendingReplenishmentProposal: PendingReplenishmentProposal?
    /// 只在「刚问过的下一轮」有效：本轮没有新产生就随本轮结束清空
    var pendingHabitCheckIn: PendingHabitCheckIn?
    var consumedProposalIds: [UUID]

    init(
        recentReceipts: [ChatAgentReceiptRef] = [],
        lockedTransactionId: String? = nil,
        lastItemKeyword: String? = nil,
        lastMerchant: String? = nil,
        pendingReplenishmentProposal: PendingReplenishmentProposal? = nil,
        pendingHabitCheckIn: PendingHabitCheckIn? = nil,
        consumedProposalIds: [UUID] = []
    ) {
        self.recentReceipts = recentReceipts
        self.lockedTransactionId = lockedTransactionId
        self.lastItemKeyword = lastItemKeyword
        self.lastMerchant = lastMerchant
        self.pendingReplenishmentProposal = pendingReplenishmentProposal
        self.pendingHabitCheckIn = pendingHabitCheckIn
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
    /// 可选：本次工具执行产出的高价值隐性推断（B 方案思考胶囊显性展示）
    let inference: ChatThinkingInference?
    /// 本步工具是否执行失败
    let isError: Bool
    /// 写操作工具是否实际完成了持久化写入
    let didApplyWrite: Bool
    /// 本地财务查询产出的已核验事实包（2026-12-27 财务可信度专项）：
    /// 本轮正文里允许出现的全部财务数字、可重跑的查询范围、程序陈述。
    let financeFacts: ChatAgentFinanceFactRecord?
    /// 本地非财务域查询产出的已核验事实包（2026-12-27 全局个人数据可信度统一改造）：
    /// 承载权限边界、逐日日期—指标绑定、截断信息与程序兜底陈述。
    let domainFacts: ChatAgentDomainFactRecord?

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
        inference: ChatThinkingInference? = nil,
        isError: Bool = false,
        didApplyWrite: Bool = false,
        financeFacts: ChatAgentFinanceFactRecord? = nil,
        domainFacts: ChatAgentDomainFactRecord? = nil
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
        self.inference = inference
        self.isError = isError
        self.didApplyWrite = didApplyWrite
        self.financeFacts = financeFacts
        self.domainFacts = domainFacts
    }

    func withInference(_ inference: ChatThinkingInference?) -> ChatAgentToolExecutionOutput {
        ChatAgentToolExecutionOutput(
            modelResultJSON: modelResultJSON,
            paperCard: paperCard,
            writtenAction: writtenAction,
            focusCard: focusCard,
            actionReceipt: actionReceipt,
            dangerConfirm: dangerConfirm,
            deepAnalysisRequest: deepAnalysisRequest,
            receiptContextUpdate: receiptContextUpdate,
            stepDetail: stepDetail,
            dataSource: dataSource,
            recalledMemories: recalledMemories,
            inference: inference ?? self.inference,
            isError: isError,
            didApplyWrite: didApplyWrite,
            financeFacts: financeFacts,
            domainFacts: domainFacts
        )
    }
}

nonisolated struct ChatAgentStepStartInfo: Equatable, Sendable {
    let id: String
    let title: String
    let completedTitle: String?
    let domainLabel: String?

    init(id: String, title: String, completedTitle: String? = nil, domainLabel: String?) {
        self.id = id
        self.title = title
        self.completedTitle = completedTitle
        self.domainLabel = domainLabel
    }
}

nonisolated struct ChatAgentDeepAnalysisTrigger: Equatable, Sendable {
    let analysisType: String
    let question: String
    let explicitRequest: Bool
}

protocol ChatAgentToolDispatcher: Sendable {
    /// 给 UI 展示的极简无装饰状态文案（如「正在查看本周餐饮记录…」）
    func statusHint(for toolCall: ChatAgentToolCall) -> String
    /// 该工具调用完成后的结构化文案（与进行中文案成对声明，避免终态残留「正在…」）
    func completedStepTitle(for toolCall: ChatAgentToolCall) -> String?
    /// 模型跳过查账却要报个人账本数字时的本地补查：
    /// 优先沿用上一轮已确认的查询范围，其次从原话确定默认范围；确定不了返回 nil（由 UI 如实澄清）。
    func fallbackFinanceQuery(userInput: String, previousScope: ChatAgentFinanceQueryScope?) async -> ChatAgentToolExecutionOutput?
    /// 模型查的期不是用户问的期（问「上个月」却只查了本月）时，按用户明确点到的期间沿用上一轮条件补查一次
    func supplementaryFinanceQuery(timeScope: String, previousScope: ChatAgentFinanceQueryScope?) async -> ChatAgentToolExecutionOutput?
    /// 追问预取：上一轮查过账、这句是没换对象的短追问 → 先把账查好放进对话，省掉一轮「模型先调工具」的往返
    func prefetchFollowUpFinanceQuery(userInput: String, previousScope: ChatAgentFinanceQueryScope) async -> ChatAgentToolExecutionOutput?
    /// 给思考胶囊展示的简短领域名（如「账单」「日程」「记忆」）
    func stepDomainLabel(for toolCall: ChatAgentToolCall) -> String?
    /// 在客户端本地安全执行工具调用（绝不抛致命异常）
    func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput
}

extension ChatAgentToolDispatcher {
    func completedStepTitle(for toolCall: ChatAgentToolCall) -> String? { nil }
    func stepDomainLabel(for toolCall: ChatAgentToolCall) -> String? { nil }
    func fallbackFinanceQuery(userInput: String, previousScope: ChatAgentFinanceQueryScope?) async -> ChatAgentToolExecutionOutput? { nil }
    func supplementaryFinanceQuery(timeScope: String, previousScope: ChatAgentFinanceQueryScope?) async -> ChatAgentToolExecutionOutput? { nil }
    func prefetchFollowUpFinanceQuery(userInput: String, previousScope: ChatAgentFinanceQueryScope) async -> ChatAgentToolExecutionOutput? { nil }
}

/// 运行时拦截类别。排查「正文混入内部分析」「口头说已记录」这类问题时，只凭这些类别定位是哪一层拦的。
nonisolated enum ChatAgentIntercept: String, Equatable, Sendable {
    /// 正文像内部独白，用原上下文重试一次
    case draftRetried = "draft_retried"
    /// 重试后仍是独白，整段不展示
    case draftDropped = "draft_dropped"
    /// 用户没有表达写入意图，模型却口头说「已记录」：不展示
    case unfoundedClaimDropped = "unfounded_claim_dropped"
    /// 用户有写入意图但模型没调任何工具：纠偏一次
    case writeClaimCorrection = "write_claim_correction"
    /// 工具调用被写成纯文本：丢弃并纠偏一次
    case rawToolTextDropped = "raw_tool_text_dropped"
    /// 财务正文经出口核验：有句子被剔除或整段换成程序陈述（只记类别，不记内容）
    case financeFactsSanitized = "finance_facts_sanitized"
    /// 非财务正文经出口核验：权限边界修正、日期—指标错绑剔除或截断补注
    case domainFactsSanitized = "domain_facts_sanitized"
    /// Harness 2.0：用户质疑历史数据结论，触发独立复查与证据比对
    case independentAuditTriggered = "independent_audit_triggered"
    /// Harness 2.0：同一轮内重复写操作被幂等守门拦截，避免重复落库
    case writeIdempotencyBlocked = "write_idempotency_blocked"
}

// MARK: - UI 消费事件流

/// 写工具执行结果（是否真实持久化 + 给用户看的回执文案），与回执拼文案共用同一形状
typealias ChatAgentWriteOutcome = ChatAgentReceiptComposer.WriteOutcome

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
        failed: Bool,
        inference: ChatThinkingInference?
    )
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
    /// 本地财务查询的已核验事实包（供 UI 持久化可重跑的查询范围与程序陈述）
    case financeFacts(ChatAgentFinanceFactRecord)
    /// 本地非财务查询的已核验事实包（供 UI 生成按需证据抽屉）
    case domainFacts(ChatAgentDomainFactRecord)
    /// 财务出口核验剔除的句子与原因（仅内存诊断，不持久化、不上报）
    case financeAnswerDropped([String])
    /// 写工具执行结果反馈：是否真实持久化，以及给用户看的回执文案
    /// （已落库 = 回执摘要；未落库 = 工具提供的说明，没有则为 nil）
    case writeToolResolved(ChatAgentWriteOutcome)
    /// 运行时拦截（脱敏观测：只记类别，不记内容），与 ai_call_logs 按 requestId / usageActionId 关联
    case intercepted(ChatAgentIntercept)
    /// Harness 2.0：通用多轮查询状态更新（仅含条件不含数字，持久化供下轮追问）
    case turnStateUpdated(HarnessTurnState)
    /// Harness 2.0：本轮关键数值快照（供下轮用户质疑时进行独立复查比对）
    case auditSnapshot(HarnessIndependentAudit.SnapshotPoint)
    /// 整轮对话正常收口
    case completed(finalText: String, roundsUsed: Int)
}

// MARK: - 端云协同运行时

final class ChatAgentRuntime: Sendable {
    // 部分模型直接把未加标签的内部独白写进 content。按段识别，保留正常英文回复。
    nonisolated static func looksLikeInternalDraft(_ text: String) -> Bool {
        let pattern = #"(?im)^[\t *#>-]*(?:the user (?:is (?:telling|asking|saying|reporting|trying)|wants me to|said\b)|looking at (?:the )?active habits\b|(?:internal analysis|thinking|internal reasoning|思考过程|内部推理)[:：]|用户(?:正在告诉我|想让我|的意图是|提到自己)|我(?:需要|应该)先(?:判断|分析|检查|调用))"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    static let defaultMaxToolRounds = 3

    private let transport: any ChatAgentTransport
    private let dispatcher: any ChatAgentToolDispatcher
    private let tools: [ChatAgentToolDefinition]
    private let maxToolRounds: Int
    private let toolSlimmingPolicy: HarnessToolSlimmingPolicy
    private let telemetryCollector: HarnessTelemetryCollector

    init(
        transport: any ChatAgentTransport,
        dispatcher: any ChatAgentToolDispatcher,
        tools: [ChatAgentToolDefinition] = ChatAgentToolCatalog.allTools,
        maxToolRounds: Int = ChatAgentRuntime.defaultMaxToolRounds,
        toolSlimmingPolicy: HarnessToolSlimmingPolicy = .disabled,
        telemetryCollector: HarnessTelemetryCollector = .shared
    ) {
        self.transport = transport
        self.dispatcher = dispatcher
        self.tools = tools
        self.maxToolRounds = max(1, maxToolRounds)
        self.toolSlimmingPolicy = toolSlimmingPolicy
        self.telemetryCollector = telemetryCollector
    }

    /// 执行一次完整的自由对话轮次（0..maxToolRounds 次工具往返 + 最终回复）。
    func runTurn(
        historyMessages: [ChatAgentMessageDTO],
        userInput: String,
        usageActionId: String = UUID().uuidString,
        memoryEnvelope: String? = nil,
        userWriteIntentConfirmed: Bool = true,
        isDirectWriteCommand: Bool = false,
        previousFinanceScope: ChatAgentFinanceQueryScope? = nil,
        previousAuditSnapshot: HarnessIndependentAudit.SnapshotPoint? = nil,
        previousTurnState: HarnessTurnState? = nil,
        onEvent: @escaping @Sendable (ChatAgentTurnEvent) async -> Void
    ) async throws -> String {
        let turnStartedAt = Date()
        var recordedIntercepts: [ChatAgentIntercept] = []
        var totalToolSchemaCharsSent = 0
        var totalToolSchemaCharsSaved = 0
        var didHitPrefetch = false
        var roundsUsed = 0
        let fullToolsChars = ChatAgentToolCatalog.serializedCharacterCount(of: tools)

        func emitEvent(_ event: ChatAgentTurnEvent) async {
            if case .intercepted(let kind) = event {
                recordedIntercepts.append(kind)
            }
            await onEvent(event)
        }

        defer {
            let durationMs = max(0, Int(Date().timeIntervalSince(turnStartedAt) * 1000))
            telemetryCollector.record(HarnessTelemetryCollector.TurnMetric(
                timestamp: turnStartedAt,
                durationMs: durationMs,
                roundsUsed: roundsUsed,
                toolSchemaCharsSent: totalToolSchemaCharsSent,
                toolSchemaCharsSaved: totalToolSchemaCharsSaved,
                prefetchHit: didHitPrefetch,
                intercepts: recordedIntercepts,
                slimmingPolicy: toolSlimmingPolicy
            ))
        }

        var conversation = historyMessages
        if let memoryEnvelope, !memoryEnvelope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            conversation.append(.system(memoryEnvelope))
        }
        let isAuditChallenge = HarnessIndependentAudit.isAuditChallenge(userInput)
        var hasEmittedAuditDirective = false
        if isAuditChallenge {
            await emitEvent(.intercepted(.independentAuditTriggered))
            conversation.append(.system(
                "【独立复查模式】用户正在质疑此前的数据结论或要求重新核对。请绕过上一轮印象，必须重新调用 query_life_data 读取最新原始数据后再作答；若核对后原结论无误请用证据礼貌坚持，若有真实差异请直接说明差额与原因。"
            ))
        }
        conversation.append(.user(userInput))

        var executedToolCallIDs = Set<String>()
        var hasExecutedWriteTool = false
        var hasAttemptedHallucinationRecovery = false
        var forceToolChoiceRequiredNextRound = false
        var cachedOutputsByID: [String: ChatAgentToolExecutionOutput] = [:]
        let writeIdempotencyGuard = HarnessWriteIdempotencyGuard()
        var activeTurnState = previousTurnState
        var retriedDraft = false
        // 本轮全部已核验财务事实包：正文出口核验的唯一依据
        var financeFactRecords: [ChatAgentFinanceFactRecord] = []
        // 本轮全部已核验非财务事实包（任务/习惯/健康/目标/想法等）：统一出口核验依据
        var domainFactRecords: [ChatAgentDomainFactRecord] = []
        var paperCardEmittedInTurn = false
        var supplementaryQueryRan = false
        // 需要露出程序陈述的记录：本轮第一次查账的结果 + 程序补查的结果（模型并行查了多个分类时不把每个陈述都贴出来）
        var statementRecords: [ChatAgentFinanceFactRecord] = []

        // 追问预取（2026-12-27 性能与成本要求）：上一轮查过账、这句是没换对象的短追问（「上个月呢」「把明细全部列出来」），
        // 先把账查好放进对话——模型直接基于事实回答，省掉一轮工具调用；卡片与程序陈述也在模型开口前就能上屏
        if let previousFinanceScope,
           let prefetch = await dispatcher.prefetchFollowUpFinanceQuery(userInput: userInput, previousScope: previousFinanceScope),
           let record = prefetch.financeFacts, record.recordCount > 0 {
            didHitPrefetch = true
            let call = ChatAgentToolCall(id: "prefetch-\(UUID().uuidString)", name: ChatAgentToolName.queryLifeData.rawValue, arguments: "{}")
            conversation.append(.assistantToolCalls([call], content: nil))
            conversation.append(.toolResult(toolCallId: call.id, content: Self.cappedModelPayload(prefetch.modelResultJSON)))
            financeFactRecords.append(record)
            statementRecords.append(record)
            if let snapshot = Self.auditSnapshot(from: record) {
                await onEvent(.auditSnapshot(snapshot))
                if isAuditChallenge, !hasEmittedAuditDirective {
                    let verdict = HarnessIndependentAudit.evaluate(previous: previousAuditSnapshot, fresh: snapshot)
                    conversation.append(.system(HarnessIndependentAudit.systemDirective(for: verdict)))
                    hasEmittedAuditDirective = true
                }
            }
            if let card = prefetch.paperCard {
                paperCardEmittedInTurn = true
                await onEvent(.paperCard(card))
            }
            if let receiptCtx = prefetch.receiptContextUpdate {
                await onEvent(.receiptContextUpdate(receiptCtx))
            }
            await onEvent(.financeFacts(record))
        }

        while true {
            try Task.checkCancellation()
            roundsUsed += 1

            // 达到工具往返上限时，本轮不再给 tools，强制模型基于已有事实自然收尾；
            // 若启用了 P1·D5 工具清单瘦身策略且无写意图，仅传只读工具子集以大幅降低固定输入成本
            let toolsForThisRound: [ChatAgentToolDefinition]
            if roundsUsed > maxToolRounds {
                toolsForThisRound = []
            } else {
                switch toolSlimmingPolicy {
                case .disabled:
                    toolsForThisRound = tools
                case .readOnlyAfterPrefetch:
                    toolsForThisRound = (didHitPrefetch && !userWriteIntentConfirmed) ? ChatAgentToolCatalog.readOnlyTools : tools
                case .readOnlyWhenNoWriteIntent:
                    toolsForThisRound = !userWriteIntentConfirmed ? ChatAgentToolCatalog.readOnlyTools : tools
                }
            }
            let sentChars = ChatAgentToolCatalog.serializedCharacterCount(of: toolsForThisRound)
            totalToolSchemaCharsSent += sentChars
            if roundsUsed <= maxToolRounds {
                totalToolSchemaCharsSaved += max(0, fullToolsChars - sentChars)
            }

            let effectiveToolChoice = (forceToolChoiceRequiredNextRound && !toolsForThisRound.isEmpty) ? "required" : "auto"
            forceToolChoiceRequiredNextRound = false

            let roundOutcome = try await transport.streamChatAgentRound(
                messages: conversation,
                tools: toolsForThisRound,
                toolChoice: effectiveToolChoice,
                usageActionId: usageActionId,
                // 最后一个分片仍可能带工具调用。确认整轮性质前，任何正文都不能进气泡。
                onTextDelta: { _ in }
            )

            // 无工具调用 → 先过「反假装落库」硬守门，防止模型未调工具却口头回「已记录」
            // 仅在整轮 0 次调用任何工具（executedToolCallIDs.isEmpty）时触发，避免误伤「查完数据后汇报已记录 3 笔」的正常查询回答。
            guard !roundOutcome.toolCalls.isEmpty, roundsUsed <= maxToolRounds else {
                let candidateText = roundOutcome.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                if !roundOutcome.toolCalls.isEmpty || roundOutcome.finishReason == "tool_calls"
                    || Self.looksLikeInternalDraft(candidateText) {
                    let isDraft = Self.looksLikeInternalDraft(candidateText)
                    // 只在尚未执行任何操作时，使用原上下文和原扣费标识重试一次。
                    if !retriedDraft, executedToolCallIDs.isEmpty, roundsUsed <= maxToolRounds {
                        retriedDraft = true
                        if isDraft { await onEvent(.intercepted(.draftRetried)) }
                        continue
                    }
                    if isDraft { await onEvent(.intercepted(.draftDropped)) }
                    // 本轮已经查过账：正文被整段丢弃时用程序陈述，不能让用户看到一句空话
                    let draftFallback = financeFactRecords.isEmpty ? "" : ChatAgentFinanceAnswerGuard.programCaption(for: financeFactRecords)
                    await onEvent(.completed(finalText: draftFallback, roundsUsed: roundsUsed))
                    return draftFallback
                }
                // 反假装落库守门（2026-12-27 全局改造 + 2026-12-30 红队补强）：
                // 1. 0 工具调用时维持原有严格拦断（纯闲聊丢弃，有写意图纠偏）；
                // 2. 即使本轮已查过数据（!executedToolCallIDs.isEmpty），只要用户明确表达写意图且 !hasExecutedWriteTool，
                //    模型却口头宣称「已完成/已设提醒/已记录/已记好」→ 同样拦截纠偏，根治「先查后假装落库」；
                // 3. 当用户输入是极简明确写指令（isDirectWriteCommand）且整轮 0 工具调用时，
                //    只要模型回复既不是澄清提问（无问号）也不是明确拒绝/失败说明，无论措辞是否含「已记」字样
                //    （如「好的，25 块。」「收到，25。」），一律触发强制 tool_choice="required" 纠偏，绝不放行口头糊弄。
                let looksLikeHallucinatedWrite = ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim(
                    candidateText,
                    afterReadTool: !executedToolCallIDs.isEmpty
                )
                let looksLikeSilentWriteBrushOff: Bool = {
                    guard isDirectWriteCommand, executedToolCallIDs.isEmpty, !candidateText.isEmpty else { return false }
                    if candidateText.contains("？") || candidateText.contains("?") { return false }
                    let refusalTokens = ["未", "没有", "无法", "不能", "失败", "暂不支持", "取消", "需要确认", "请确认", "抱歉"]
                    return !refusalTokens.contains(where: { candidateText.contains($0) })
                }()
                if !hasExecutedWriteTool,
                   (looksLikeHallucinatedWrite || looksLikeSilentWriteBrushOff),
                   (executedToolCallIDs.isEmpty || userWriteIntentConfirmed) {
                    guard userWriteIntentConfirmed else {
                        // 用户没有表达写入意图，模型却口头说「已记录」：没有可纠偏的写入，这句不能给用户看
                        await onEvent(.intercepted(.unfoundedClaimDropped))
                        await onEvent(.completed(finalText: "", roundsUsed: roundsUsed))
                        return ""
                    }
                    if !hasAttemptedHallucinationRecovery, roundsUsed <= maxToolRounds {
                        hasAttemptedHallucinationRecovery = true
                        forceToolChoiceRequiredNextRound = true
                        await onEvent(.intercepted(.writeClaimCorrection))
                        conversation.append(.assistant(candidateText))
                        // 纠偏不等于强写：拿不准是否该记时先查询核对，用户原话没有依据的项如实说明
                        conversation.append(.user("【系统核验失败】你刚才没有发起任何写操作工具调用，用户的数据并未写入或修改。用户的上一条输入已表达明确操作意图：请直接调用对应的写工具（manage_finance / manage_tasks / manage_life_records / manage_focus_and_context）完成实际落库，不要只做查询也不要口头糊弄；原话里没有依据或拿不准的内容不要写，再如实向用户说明。严禁在未落库时回复已记录、已记好、好的或已完成。"))
                        continue
                    }
                    // 硬底线：即使纠偏重试后仍未调用写工具，也绝不允许把「已记好/已记录/好的，25块」等假承诺放行给用户，
                    // 彻底杜绝欺骗用户与毒化下一轮历史。
                    await onEvent(.intercepted(.unfoundedClaimDropped))
                    let honestFallback = String(localized: "刚才没有成功写入这条记录，你可以再发一次试试。")
                    await onEvent(.completed(finalText: honestFallback, roundsUsed: roundsUsed))
                    return honestFallback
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
                    conversation.append(.assistant(candidateText))
                    conversation.append(.user("【系统核验提示】用户刚刚回复了确认，但你没有调用任何工具。请直接结合上下文调用对应工具完成操作，不要在未调用工具的情况下重复提问。"))
                    continue
                }
                // 0 工具调用下编造非财务个人数据统计（如追问「你确定吗？」时模型直接顺着错误前提编造睡眠/习惯/任务数字）
                // → 触发一次纠偏重查；若仍未查库则拦截替换为诚实澄清，绝不放行凭空编造！
                if executedToolCallIDs.isEmpty,
                   !hasExecutedWriteTool,
                   financeFactRecords.isEmpty,
                   domainFactRecords.isEmpty,
                   !ChatAgentFinanceAnswerGuard.looksLikePersonalFinanceClaim(candidateText),
                   ChatAgentDomainFactGuard.looksLikePersonalDataClaim(candidateText) {
                    if !hasAttemptedHallucinationRecovery, roundsUsed <= maxToolRounds {
                        hasAttemptedHallucinationRecovery = true
                        await onEvent(.intercepted(.domainFactsSanitized))
                        conversation.append(.assistant(candidateText))
                        conversation.append(.user("【系统核验失败】你刚才没有调用任何查询工具，就直接给出了用户的个人生活数据统计。严禁凭记忆、上一轮印象或用户前提作答；请先调用 query_life_data 查证真实数据后再如实回答。"))
                        continue
                    } else {
                        await onEvent(.intercepted(.domainFactsSanitized))
                        let clarification = "我刚才没有核对到这部分原始记录，不能凭印象给出具体数字。你可以告诉我具体想查哪个时间范围，我重新为你核对。"
                        await onEvent(.completed(finalText: clarification, roundsUsed: roundsUsed))
                        return clarification
                    }
                }

                if !hasAttemptedHallucinationRecovery,
                   roundsUsed <= maxToolRounds,
                   Self.looksLikeRawToolCallText(candidateText) {
                    hasAttemptedHallucinationRecovery = true
                    forceToolChoiceRequiredNextRound = true
                    await onEvent(.intercepted(.rawToolTextDropped))
                    conversation.append(.assistant(candidateText))
                    conversation.append(.user("【系统核验失败】你刚才把工具调用写成了纯文本（如 [TOOL_CALL]），客户端无法执行。请改为通过原生 tool_calls 机制直接发起工具调用，严禁在正文输出 [TOOL_CALL] 或 JSON 工具文本。"))
                    continue
                }
                var finalText = Self.looksLikeRawToolCallText(candidateText) ? "" : roundOutcome.textContent

                // ===== 财务出口核验（2026-12-27 财务可信度专项）=====
                // 未核验的财务正文绝不进气泡。写工具已执行的一轮由回执拼文案，这里不介入。
                let wantsFinance = !hasExecutedWriteTool
                let now = Date()
                // 模型这一轮没有查账、由程序补查：模型正文里的推脱 / 反问句不进正文
                var modelSkippedLookup = false
                if wantsFinance {
                    // (1) 用户在问账 / 要明细，模型却没查（凭印象报数、只回一句「要不要我查」、空正文、把工具调用写成文本）
                    //     → 本地直接查一次（沿用上一轮条件，或从原话确定范围），不把「要不要我查」再抛回给用户
                    let userWantsLedger = ChatAgentFinanceAnswerGuard.userInputTouchesFinance(userInput)
                        || ChatAgentFinanceScopeContinuity.requestsList(userInput)
                    let modelFailedToAnswer = finalText.isEmpty || ChatAgentRuntime.looksLikeRawToolCallText(finalText)
                    // 程序已代查：模型此前写的「我不能凭印象写 / 要不我查一下」不再进正文（见下方出口核验）
                    if financeFactRecords.isEmpty,
                       userWantsLedger
                           || ChatAgentFinanceAnswerGuard.looksLikePersonalFinanceClaim(finalText)
                           || modelFailedToAnswer,
                       let fallback = await dispatcher.fallbackFinanceQuery(userInput: userInput, previousScope: previousFinanceScope),
                       let record = fallback.financeFacts {
                        modelSkippedLookup = true
                        financeFactRecords.append(record)
                        statementRecords.append(record)
                        if let card = fallback.paperCard {
                            paperCardEmittedInTurn = true
                            await onEvent(.paperCard(card))
                        }
                        if let receiptCtx = fallback.receiptContextUpdate {
                            await onEvent(.receiptContextUpdate(receiptCtx))
                        }
                        await onEvent(.financeFacts(record))
                    }
                    // (1b) 本轮查了个空，而上一轮同一主题明明有账单（模型把参数传错了）→ 重查一次：
                    //      期用用户这句点到的（「那上个月呢」），没点才用上一轮的
                    if let last = financeFactRecords.last,
                       last.recordCount == 0,
                       !financeFactRecords.contains(where: { $0.recordCount > 0 }),
                       let previous = previousFinanceScope,
                       previous.keyword == last.scope.keyword || last.scope.keyword == nil {
                        let retryTimeScope = ChatAgentFinanceScopeContinuity.explicitTimeScope(in: userInput, now: now, calendar: .current)
                            ?? previous.timeScope
                        if let retry = await dispatcher.supplementaryFinanceQuery(timeScope: retryTimeScope, previousScope: previous),
                           let record = retry.financeFacts, record.recordCount > 0 {
                            financeFactRecords.append(record)
                            statementRecords.append(record)
                            supplementaryQueryRan = true
                            if !paperCardEmittedInTurn, let card = retry.paperCard {
                                paperCardEmittedInTurn = true
                                await onEvent(.paperCard(card))
                            }
                            await onEvent(.financeFacts(record))
                        }
                    }
                    // (2) 模型查了、但查的期不是用户问的期（问「上个月」却只查了本月）→ 按用户点到的期补查一次
                    if !financeFactRecords.isEmpty,
                       let wanted = ChatAgentFinanceScopeContinuity.explicitTimeScope(in: userInput, now: now, calendar: .current),
                       !financeFactRecords.contains(where: { $0.coversTimeScope(wanted, now: now) }),
                       let extra = await dispatcher.supplementaryFinanceQuery(timeScope: wanted, previousScope: previousFinanceScope),
                       let record = extra.financeFacts {
                        financeFactRecords.append(record)
                        statementRecords.append(record)
                        supplementaryQueryRan = true
                        if !paperCardEmittedInTurn, let card = extra.paperCard {
                            paperCardEmittedInTurn = true
                            await onEvent(.paperCard(card))
                        }
                        await onEvent(.financeFacts(record))
                    }
                }

                var dropped: [String] = []
                if !financeFactRecords.isEmpty {
                    let verdict = ChatAgentFinanceAnswerGuard.resolve(
                        modelText: finalText, facts: financeFactRecords, userInput: userInput, modelSkippedLookup: modelSkippedLookup
                    )
                    finalText = verdict.visibleText
                    dropped = verdict.droppedSentences
                } else if wantsFinance {
                    let verdict = ChatAgentFinanceAnswerGuard.resolve(modelText: finalText, facts: [])
                    if verdict.action == .needsClarification {
                        finalText = verdict.visibleText
                        dropped = verdict.droppedSentences
                    }
                }
                if !dropped.isEmpty {
                    await onEvent(.intercepted(.financeFactsSanitized))
                    await onEvent(.financeAnswerDropped(dropped))
                }

                // 把工具调用写成文本的占位（"[Tool Call Detected]"）不能当回答
                if ChatAgentRuntime.looksLikeRawToolCallText(finalText) { finalText = "" }

                // 模型把历史里的占位提示原样吐回来当回答（真模型实测会发生）→ 换成程序陈述
                if finalText.contains(ChatViewModel.financeHistoryPlaceholder), !financeFactRecords.isEmpty {
                    finalText = ChatAgentFinanceAnswerGuard.programCaption(for: financeFactRecords)
                }

                // 程序陈述的露出规则：没有卡片（余额、空结果）、有句子被剔除、或做过补查时，
                // 把程序陈述附在正文后面——保证用户一定看得到经核验的数字；有卡片且叙述干净时由卡片承载
                if !financeFactRecords.isEmpty {
                    let needsStatement = supplementaryQueryRan || !dropped.isEmpty || !paperCardEmittedInTurn || finalText.isEmpty
                    if needsStatement {
                        // 同一笔账被查了几次时陈述几乎相同（只差一句「明细按时间…」）：互相包含的只留最完整的一条
                        var appended: [String] = []
                        for caption in statementRecords.map(\.programCaption) where !caption.isEmpty {
                            if let index = appended.firstIndex(where: { caption.contains($0) || $0.contains(caption) }) {
                                if caption.count > appended[index].count { appended[index] = caption }
                                continue
                            }
                            appended.append(caption)
                        }
                        // 模型会把工具结果里的程序陈述原样（或略改标点）复述进正文：先从正文里拿掉，陈述只在末尾出现一次
                        finalText = Self.removingStatementEchoes(finalText, captions: appended)
                        for caption in appended where !finalText.contains(caption) {
                            finalText = finalText.isEmpty ? caption : finalText + "\n\n" + caption
                        }
                    }
                }


                // ===== 全域非财务出口核验（2026-12-28 P0 治理：查写混合时照常核验查询断言，不再因执行过写工具而跳过）=====
                if !domainFactRecords.isEmpty {
                    let domainVerdict = ChatAgentDomainFactGuard.resolve(
                        modelText: finalText,
                        facts: domainFactRecords,
                        userInput: userInput
                    )
                    if domainVerdict.didIntervene {
                        finalText = domainVerdict.visibleText
                        await onEvent(.intercepted(.domainFactsSanitized))
                    }
                }

                // ===== 质疑未查证防谎报（2026-12-28 P0 治理）=====
                // 用户明确质疑要求复核，但本轮未读取到任何权威数据（财务与非财务事实包均为空），
                // 模型却口头宣称「核对过了 / 复查过了 / 确认没错」→ 强制拦截，绝不伪造复查结果。
                if isAuditChallenge,
                   financeFactRecords.isEmpty,
                   domainFactRecords.isEmpty,
                   Self.looksLikeUnverifiedAuditClaim(finalText) {
                    await emitEvent(.intercepted(.domainFactsSanitized))
                    finalText = "我本轮未能读取到对应的原始记录，暂时无法独立复核之前的结论。请确认相关权限已开启或告诉我具体要核对的时间与项目范围。"
                }

                await onEvent(.completed(finalText: finalText, roundsUsed: roundsUsed))
                return finalText
            }

            // 同轮去重：防止 Qwen 偶发在同一轮下发两个语义相同（含 JSON 键序不同）的 tool_call
            let deduplicatedCalls = Self.deduplicateToolCalls(roundOutcome.toolCalls, turnId: usageActionId)

            // 记录 assistant 的 tool_calls 轮次（传给模型时去掉过渡正文，保持上下文干净）
            conversation.append(.assistantToolCalls(deduplicatedCalls, content: nil))

            // 给 UI 展示极简状态提示 + 思考胶囊步骤启动
            let startedSteps = deduplicatedCalls.map { call in
                ChatAgentStepStartInfo(
                    id: call.id,
                    title: dispatcher.statusHint(for: call),
                    completedTitle: dispatcher.completedStepTitle(for: call),
                    domainLabel: dispatcher.stepDomainLabel(for: call)
                )
            }
            if !startedSteps.isEmpty {
                await onEvent(.toolCallsStarted(startedSteps))
            }
            if let firstHint = startedSteps.first?.title, !firstHint.isEmpty {
                await onEvent(.statusHint(firstHint))
            }

            // 并发执行本轮所有工具调用（保留原序，按 toolCall.id + 写操作语义幂等键双重防重复写入）
            let callsToRun = deduplicatedCalls
            let alreadyCached = cachedOutputsByID
            let alreadyExecuted = executedToolCallIDs

            let indexedOutputs: [(Int, ChatAgentToolCall, ChatAgentToolExecutionOutput, Bool)] = await withTaskGroup(
                of: (Int, ChatAgentToolCall, ChatAgentToolExecutionOutput, Bool).self
            ) { group in
                for (index, call) in callsToRun.enumerated() {
                    group.addTask { [dispatcher, writeIdempotencyGuard, usageActionId] in
                        if alreadyExecuted.contains(call.id), let cached = alreadyCached[call.id] {
                            return (index, call, cached, false)
                        }
                        if Self.writeToolNames.contains(call.function.name) {
                            let idemKey = HarnessWriteIdempotencyGuard.makeKey(
                                turnId: usageActionId,
                                toolName: call.function.name,
                                argumentsJSON: call.function.arguments
                            )
                            if let existing = writeIdempotencyGuard.existingReceipt(for: idemKey) {
                                let payload = "{\"status\":\"already_applied_idempotent\",\"persisted\":true,\"summary\":\"\(existing.replacingOccurrences(of: "\"", with: "\\\""))\",\"message\":\"该操作在本轮已完成落库（幂等防重入拦截），请直接回复用户结果，不要重复提交。\"}"
                                return (index, call, ChatAgentToolExecutionOutput(modelResultJSON: payload, didApplyWrite: false), true)
                            }
                        }
                        let output = await dispatcher.execute(toolCall: call)
                        return (index, call, output, false)
                    }
                }
                var collected: [(Int, ChatAgentToolCall, ChatAgentToolExecutionOutput, Bool)] = []
                for await item in group {
                    collected.append(item)
                }
                return collected.sorted(by: { $0.0 < $1.0 })
            }

            for (_, call, output, blockedByIdempotency) in indexedOutputs {
                executedToolCallIDs.insert(call.id)
                cachedOutputsByID[call.id] = output
                if blockedByIdempotency {
                    await emitEvent(.intercepted(.writeIdempotencyBlocked))
                }
                if Self.writeToolNames.contains(call.function.name) {
                    let applied = output.didApplyWrite || output.writtenAction != nil
                    if applied {
                        let idemKey = HarnessWriteIdempotencyGuard.makeKey(
                            turnId: usageActionId,
                            toolName: call.function.name,
                            argumentsJSON: call.function.arguments
                        )
                        writeIdempotencyGuard.markCompleted(
                            key: idemKey,
                            receiptSummary: output.writtenAction?.summaryText ?? "已完成"
                        )
                    }
                    hasExecutedWriteTool = true
                    if !blockedByIdempotency {
                        await onEvent(.writeToolResolved(ChatAgentWriteOutcome(
                            applied: applied,
                            summary: output.writtenAction?.summaryText,
                            userMessage: applied ? nil : Self.userMessage(in: output.modelResultJSON),
                            toolName: call.function.name,
                            roundIndex: roundsUsed
                        )))
                    }
                }

                // Harness 2.0：每次 query_life_data 调用后演进通用多轮查询状态（防跨领域/跨账户串台）
                if call.function.name == ChatAgentToolName.queryLifeData.rawValue,
                   let nextState = Self.transitionTurnState(from: activeTurnState, argumentsJSON: call.function.arguments) {
                    activeTurnState = nextState
                    await onEvent(.turnStateUpdated(nextState))
                }

                await onEvent(.toolCallFinished(
                    id: call.id,
                    detail: output.stepDetail,
                    dataSource: output.dataSource,
                    recalledMemories: output.recalledMemories,
                    failed: output.isError,
                    inference: output.inference
                ))

                if let card = output.paperCard {
                    paperCardEmittedInTurn = true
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
                if let record = output.financeFacts {
                    financeFactRecords.append(record)
                    if statementRecords.isEmpty { statementRecords.append(record) }
                    await onEvent(.financeFacts(record))
                    if let snapshot = Self.auditSnapshot(from: record) {
                        await onEvent(.auditSnapshot(snapshot))
                        if isAuditChallenge, !hasEmittedAuditDirective {
                            let verdict = HarnessIndependentAudit.evaluate(previous: previousAuditSnapshot, fresh: snapshot)
                            conversation.append(.system(HarnessIndependentAudit.systemDirective(for: verdict)))
                            hasEmittedAuditDirective = true
                        }
                    }
                }
                if let domainRecord = output.domainFacts {
                    domainFactRecords.append(domainRecord)
                    await emitEvent(.domainFacts(domainRecord))
                    if let snapshot = Self.auditSnapshot(from: domainRecord) {
                        await onEvent(.auditSnapshot(snapshot))
                        if isAuditChallenge, !hasEmittedAuditDirective {
                            let blockedReason = domainRecord.availability == .available ? nil : (domainRecord.availabilityMessage ?? "数据源当前不可用")
                            let verdict = HarnessIndependentAudit.evaluate(
                                previous: previousAuditSnapshot,
                                fresh: blockedReason == nil ? snapshot : nil,
                                availabilityBlockedReason: blockedReason
                            )
                            conversation.append(.system(HarnessIndependentAudit.systemDirective(for: verdict)))
                            hasEmittedAuditDirective = true
                        }
                    } else if isAuditChallenge, !hasEmittedAuditDirective, domainRecord.availability != .available {
                        let blockedReason = domainRecord.availabilityMessage ?? "数据源当前不可用，无法完成独立复核。"
                        let verdict = HarnessIndependentAudit.evaluate(previous: previousAuditSnapshot, fresh: nil, availabilityBlockedReason: blockedReason)
                        conversation.append(.system(HarnessIndependentAudit.systemDirective(for: verdict)))
                        hasEmittedAuditDirective = true
                    }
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

    /// 把正文里「只是在复述程序陈述」的句子拿掉（忽略空白与标点后互相包含即算），
    /// 陈述由程序在末尾给出一次，避免同一段话在气泡里出现两三遍
    static func removingStatementEchoes(_ text: String, captions: [String]) -> String {
        guard !text.isEmpty, !captions.isEmpty else { return text }
        let captionKeys = captions.map(Self.statementKey).filter { $0.count >= 8 }
        guard !captionKeys.isEmpty else { return text }
        var kept: [String] = []
        for line in text.components(separatedBy: "\n") {
            var sentenceStart = line.startIndex
            var index = line.startIndex
            while index < line.endIndex {
                if line[index] == "。" {
                    let sentence = String(line[sentenceStart...index])
                    let key = Self.statementKey(sentence)
                    let isEcho = key.count >= 8 && captionKeys.contains { key.contains($0) || $0.contains(key) }
                    if !isEcho { kept.append(sentence) }
                    sentenceStart = line.index(after: index)
                }
                index = line.index(after: index)
            }
            let tail = String(line[sentenceStart...])
            if !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { kept.append(tail) }
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 只留字母、数字、¥、%：用于「这段话是不是同一句陈述」的比较
    private static func statementKey(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "¥" || scalar == "%" || scalar == "-"
        }))
    }

    /// 检测模型偶发将工具调用以纯文本标记 `[TOOL_CALL]` / `<tool_call>` 泄漏到正文的情况。
    static func looksLikeRawToolCallText(_ text: String) -> Bool {
        let upper = text.uppercased()
        return upper.contains("[TOOL_CALL]") || upper.contains("<TOOL_CALL>") || upper.contains("[TOOL CALL DETECTED]")
    }

    /// 检测「未调写工具却口头宣称已落库/已完成/已设提醒」的模型幻觉（统一委托至全域守门，支持全长逐句与中英文）。
    nonisolated static func looksLikeHallucinatedWriteClaim(_ text: String) -> Bool {
        ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim(text)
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

    /// 同轮去重：相同工具名 + 规范化后语义相同的参数（含 JSON 键序不同）只保留第一条
    private static func deduplicateToolCalls(_ calls: [ChatAgentToolCall], turnId: String) -> [ChatAgentToolCall] {
        var seen = Set<String>()
        var result: [ChatAgentToolCall] = []
        for call in calls {
            let key = HarnessWriteIdempotencyGuard.makeKey(
                turnId: turnId,
                toolName: call.function.name,
                argumentsJSON: call.function.arguments
            )
            if seen.insert(key).inserted {
                result.append(call)
            }
        }
        return result
    }

    /// 从 query_life_data 参数演进通用多轮查询状态
    private static func transitionTurnState(from previous: HarnessTurnState?, argumentsJSON: String) -> HarnessTurnState? {
        guard let data = argumentsJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let domain = (json["domain"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let timeScope = (json["time_scope"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = (json["account"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = (json["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword = (json["keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let excludeKeyword = (json["exclude_keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return HarnessTurnState.transition(
            from: previous,
            detectedDomain: domain?.isEmpty == false ? domain : nil,
            explicitTimeScope: timeScope?.isEmpty == false ? timeScope : nil,
            explicitAccount: account?.isEmpty == false ? account : nil,
            explicitCategory: category?.isEmpty == false ? category : nil,
            explicitKeyword: keyword?.isEmpty == false ? keyword : nil,
            explicitExclude: excludeKeyword?.isEmpty == false ? excludeKeyword : nil,
            currentRevision: FinanceLedgerRevisionTracker.shared.current
        )
    }

    /// 检测模型在未查到任何权威数据时谎称「核对过了 / 复查过了 / 确认没错」的幻觉
    nonisolated static func looksLikeUnverifiedAuditClaim(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        let zhCues = ["核对过了", "已经核对", "重新核对过", "复查过了", "已经复查", "确认没错", "确实没错", "我刚才查过", "刚才重新算过"]
        if zhCues.contains(where: { trimmed.contains($0) }) { return true }
        let enCues = ["i double checked", "i've double-checked", "i verified", "confirmed it is correct", "rechecked your records"]
        return enCues.contains(where: { lower.contains($0) })
    }

    /// 从财务事实包提取可供下轮质疑独立复查比对的确定性数值快照（严格绑定 .net 实付角色、查询签名与原单指纹）
    private static func auditSnapshot(from record: ChatAgentFinanceFactRecord) -> HarnessIndependentAudit.SnapshotPoint? {
        guard let primaryToken = record.tokens.first(where: { $0.kind == .amount && $0.role == .net && $0.subject == nil && $0.scope == .current })
            ?? record.tokens.first(where: { $0.kind == .amount && $0.role == .net && $0.scope == .current })
            ?? record.tokens.first(where: { $0.kind == .amount && $0.subject == nil && $0.scope == .current })
            ?? record.tokens.first(where: { $0.kind == .amount && $0.scope == .current }) else {
            return nil
        }
        let value = NSDecimalNumber(decimal: primaryToken.value).doubleValue
        let minorUnits = Int64((value * 100.0).rounded())
        let label = [record.scope.keyword, record.scope.category, record.scope.account, "账本净额"]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty }) ?? "账本净额"
        let querySig = record.scope.memoLines.joined(separator: "|")
        let rowFingerprint = record.orderedTransactionIDs.isEmpty
            ? nil
            : record.orderedTransactionIDs.joined(separator: ",")
        return HarnessIndependentAudit.SnapshotPoint(
            label: label,
            value: value,
            count: record.recordCount,
            unit: "元",
            revision: FinanceLedgerRevisionTracker.shared.current,
            domain: "finance",
            querySignature: querySig,
            rowIDsFingerprint: rowFingerprint,
            valueMinorUnits: minorUnits
        )
    }

    /// 从非财务事实包提取可供下轮质疑复查比对的快照（覆盖健康/习惯/任务等非财务域）
    private static func auditSnapshot(from record: ChatAgentDomainFactRecord) -> HarnessIndependentAudit.SnapshotPoint? {
        guard record.availability == .available, let primaryValue = record.allowedMetrics.first else {
            return nil
        }
        let count = record.totalCount ?? record.dayBindings.count
        let unit: String = {
            switch record.dayBindings.first?.kind {
            case .sleepHours: return "小时"
            case .steps: return "步"
            case .weightKg: return "kg"
            case .durationMinutes: return "分钟"
            case .taskCount: return "项"
            default: return "次"
            }
        }()
        return HarnessIndependentAudit.SnapshotPoint(
            label: "\(record.domain):\(record.scopeLabel)",
            value: primaryValue,
            count: count,
            unit: unit,
            revision: 0,
            domain: record.domain,
            querySignature: "\(record.domain)|\(record.scopeLabel)"
        )
    }

    /// 写工具未落库时提供给用户看的说明（与给模型的操作指令分开）
    nonisolated static func userMessage(in modelResultJSON: String) -> String? {
        guard let data = modelResultJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["user_message"] as? String,
              !message.isEmpty else { return nil }
        return message
    }

    /// 保护云端上下文与成本：工具返回给模型的摘要文本封顶（各域查询器已做结构化条数与长度裁剪）。
    /// 超长时按「完整字段」缩减——逐个丢掉列表末尾的整条记录，始终保持合法 JSON；
    /// 绝不按字符硬切（会破坏结构、让模型拿着半截数据脑补），也绝不谎称「完整明细已展示在卡片中」。
    static func cappedModelPayload(_ raw: String, maxChars: Int = 5500) -> String {
        guard raw.count > maxChars else { return raw }
        let hardCut = String(raw.prefix(maxChars)) + "...(内容过长已省略；不要据此补全任何未出现的明细或数字)"
        guard let data = raw.data(using: .utf8),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return hardCut
        }
        func encoded() -> String? {
            guard let out = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return nil }
            return String(data: out, encoding: .utf8)
        }
        for key in [
            "transactions", "accounts", "projects", "tasks", "habits",
            "thoughts", "goals", "anniversaries", "sleep_nights", "workouts",
            "recent_mood_records", "weight_history", "sessions", "matters", "memories", "events",
            "results", "items", "matched",
        ] {
            guard json[key] is [Any] else { continue }
            while let text = encoded(), text.count > maxChars,
                  let list = json[key] as? [Any], list.count > 1 {
                json[key] = Array(list.dropLast())
                json["\(key)_truncated"] = true
                json["truncation_note"] = "列表因长度限制省略了末尾记录；不要据此推断条数，也不要补全任何未出现的记录或数字。"
            }
        }
        return encoded() ?? hardCut
    }
}
