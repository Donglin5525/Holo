//
//  ChatViewModel+ChatAgent.swift
//  Holo
//
//  Holo 1.2.3+ 原生 Tool Calling 自由对话双轨入口（iOS + Mac 共享核心）。
//  受服务端开关 HoloServerFeatureFlags.chatAgentV1 管控，关闸即 100% 走老轨道。
//  2026-12-15 升级：接入跨通道通用记忆调用（常驻档案 + 对话前直觉召回 + 对话中按需深查）
//  与方案 A 暖纸嵌槽思考胶囊（确定性状态机实时推进 + 历史持久化回看）。
//

import Foundation

/// 单轮自由对话的 @MainActor 托管状态，杜绝闭包跨并发域裸改局部变量。
@MainActor
private final class ChatAgentTurnUIState {
    var trace: ChatThinkingTrace
    var latestPaperCard: TaskQueryCardPayload?
    var writtenActions: [ChatAgentWrittenAction] = []
    var latestFocusCard: ChatAgentFocusCardPayload?
    var actionReceipts: [ChatAgentActionReceiptPayload] = []
    var latestDangerConfirm: ChatAgentDangerConfirmPayload?
    var explicitDeepTrigger: ChatAgentDeepAnalysisTrigger?
    var latestReceiptContext: ChatAgentReceiptContextState?
    var deepSearchedMemories: [ChatThinkingMemoryRef] = []
    var hadWriteToolAttempt = false
    var hadAppliedWrite = false
    var writeOutcomes: [ChatAgentReceiptComposer.WriteOutcome] = []
    var intercepts: [ChatAgentIntercept] = []
    /// 本轮最近一次财务查询的已核验事实包（程序陈述 + 可重跑的查询范围）
    var latestFinanceFacts: ChatAgentFinanceFactRecord?
    /// 本轮最近一次非财务查询的已核验事实包（健康/习惯/任务等证据抽屉真源）
    var latestDomainFacts: ChatAgentDomainFactRecord?
    /// Harness 2.0：本轮更新后的通用多轮查询状态（仅条件不含数字）
    var latestTurnState: HarnessTurnState?
    /// Harness 2.0：本轮关键数值快照（供下轮用户质疑时独立复查比对）
    var latestAuditSnapshot: HarnessIndependentAudit.SnapshotPoint?
    /// 本轮是否有工具更新过跨轮回执上下文（决定上一轮带来的待确认习惯是否继续保留）
    var receivedReceiptContextUpdate = false

    init(startedAt: Date = Date()) {
        self.trace = ChatThinkingTrace(status: .running, startedAt: startedAt)
    }
}

/// 纯历史条目结构，供自由对话历史上下文构造与单测复用
nonisolated struct ChatAgentHistoryEntry: Sendable {
    let role: String
    let content: String
    let intent: String?
    let hasExecutionBatch: Bool
    let hasExecutedBatch: Bool
    let hasAppliedWriteFlag: Bool
    let receiptRefs: [ChatAgentReceiptRef]
    let receiptContext: ChatAgentReceiptContextState?
    /// 这条助手消息对应的、已确认的财务查询范围（随消息持久化，供追问继承条件）
    let financeScope: ChatAgentFinanceQueryScope?
    /// Harness 2.0：通用多轮查询状态（随消息持久化，防跨领域/跨账户串台）
    let turnState: HarnessTurnState?

    init(
        role: String,
        content: String,
        intent: String?,
        hasExecutionBatch: Bool,
        hasExecutedBatch: Bool,
        hasAppliedWriteFlag: Bool,
        receiptRefs: [ChatAgentReceiptRef] = [],
        receiptContext: ChatAgentReceiptContextState? = nil,
        financeScope: ChatAgentFinanceQueryScope? = nil,
        turnState: HarnessTurnState? = nil
    ) {
        self.role = role
        self.content = content
        self.intent = intent
        self.hasExecutionBatch = hasExecutionBatch
        self.hasExecutedBatch = hasExecutedBatch
        self.hasAppliedWriteFlag = hasAppliedWriteFlag
        self.receiptRefs = receiptRefs
        self.receiptContext = receiptContext
        self.financeScope = financeScope
        self.turnState = turnState
    }
}

/// 财务查询范围与事实包在消息元数据里的键（随 ChatMessage.extractedDataJSON 持久化）
nonisolated enum ChatAgentFinanceMessageKeys {
    static let scope = "chatAgentFinanceScope"
    static let programStatement = "chatAgentFinanceProgramStatement"

    static func decodeScope(from raw: String?) -> ChatAgentFinanceQueryScope? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ChatAgentFinanceQueryScope.self, from: data)
    }

    static func encodeScope(_ scope: ChatAgentFinanceQueryScope) -> String? {
        guard let data = try? JSONEncoder().encode(scope) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension ChatViewModel {

    /// 执行一次原生 Tool Calling 自由对话轮次：
    /// 1. 对话前毫秒级直觉召回高相关记忆（跨通道通用机制），并感知个人档案；
    /// 2. 仅带最近多轮历史，由云端按需并发调用本地原子工具（含 domain="memory" 深查）；
    /// 3. 通过确定性状态机驱动方案 A 思考胶囊，不再把状态文字塞进回复正文；
    /// 4. 明确请求的深度分析无缝移交现有云端异步深度分析引擎；模糊请求不自动扣 40 积分；
    /// 5. 整轮复用单一 usageActionId，确保多轮工具往返只扣 1 次聊天积分。
    func runChatAgentTurn(
        text: String,
        userMessageId: UUID,
        aiMessageId: UUID,
        chatRepo: ChatMessageRepository,
        transport: any ChatAgentTransport
    ) async throws {
        let restoredReceiptContext = latestReceiptContextFromHistory(excluding: [userMessageId, aiMessageId])
        var history = buildChatAgentHistory(excluding: [userMessageId, aiMessageId])
        if let catalogMsg = buildActiveEntityCatalogMessage(queryText: text) {
            history.insert(catalogMsg, at: 0)
        }
        let restoredFinanceScope = latestFinanceScopeFromHistory(excluding: [userMessageId, aiMessageId])
        let restoredAuditSnapshot = latestAuditSnapshotFromHistory(excluding: [userMessageId, aiMessageId])
        let restoredTurnState = latestTurnStateFromHistory(excluding: [userMessageId, aiMessageId])
        let dispatcher = ChatAgentLocalToolDispatcher(
            writeHandler: { toolName, args, toolCall in
                await ChatAgentLocalWriteAdapter.handle(
                    toolName: toolName,
                    args: args,
                    toolCall: toolCall,
                    originalInput: text
                )
            },
            currentUserInput: text,
            initialReceiptContext: restoredReceiptContext,
            initialFinanceScope: restoredFinanceScope
        )
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
        let usageActionId = UUID().uuidString

        let turnState = ChatAgentTurnUIState()
        turnState.latestReceiptContext = restoredReceiptContext
        self.activeThinkingTrace = turnState.trace

        // 「口头声称已记录」的纠偏只在用户原话确实表达了写入意图时允许，纯闲聊不触发
        let activeHabitNames = HabitRepository.shared.activeHabits.map(\.name)
        let userWriteIntentConfirmed = ChatAgentHabitWriteGuard.declaresWriteIntent(text, habitNames: activeHabitNames)
        let skipPreTurnMemoryRecall = ChatAgentHabitWriteGuard.isDirectWriteCommand(text, habitNames: activeHabitNames)

        // 第 1 层（常驻档案状态）+ 第 2 层（对话前直觉召回高相关记忆）
        // 极简明确写指令（如「买烟 25」「喝水打卡」）跳过无关记忆直觉召回，防止记忆上下文干扰工具决策
        let memoryContext = await ChatMemoryRecallCoordinator.recallForTurn(
            userInput: skipPreTurnMemoryRecall ? "" : text,
            purpose: nil,
            consumer: .chat,
            limit: 4
        )
        turnState.trace.usedProfileBrief = memoryContext.hasProfileBrief
        self.activeThinkingTrace = turnState.trace

        let finalText = try await runtime.runTurn(
            historyMessages: history,
            userInput: text,
            usageActionId: usageActionId,
            memoryEnvelope: memoryContext.envelopeText.isEmpty ? nil : memoryContext.envelopeText,
            userWriteIntentConfirmed: userWriteIntentConfirmed,
            isDirectWriteCommand: skipPreTurnMemoryRecall,
            previousFinanceScope: restoredFinanceScope,
            previousAuditSnapshot: restoredAuditSnapshot,
            previousTurnState: restoredTurnState,
            onEvent: { [weak self] event in
                await MainActor.run {
                    guard let self else { return }
                    switch event {
                    case .statusHint:
                        // 状态已由 toolCallsStarted 驱动方案 A 思考胶囊，不再污染 streamingText 正文
                        break

                    case .toolCallsStarted(let startedSteps):
                        turnState.trace.markToolsStarted(
                            startedSteps.map {
                                ChatThinkingStep(
                                    id: $0.id,
                                    title: $0.title,
                                    completedTitle: $0.completedTitle,
                                    state: .running,
                                    domainLabel: $0.domainLabel
                                )
                            }
                        )
                        self.activeThinkingTrace = turnState.trace

                    case .toolCallFinished(let id, let detail, let dataSource, let recalledMemories, let failed, let inference):
                        turnState.trace.markToolFinished(
                            id: id,
                            detail: detail,
                            dataSource: dataSource,
                            recalledMemories: recalledMemories,
                            failed: failed,
                            inference: inference
                        )
                        for mem in recalledMemories where !turnState.deepSearchedMemories.contains(where: { $0.id == mem.id }) {
                            turnState.deepSearchedMemories.append(mem)
                        }
                        self.activeThinkingTrace = turnState.trace

                    case .paperCard(let card):
                        if !card.isEmpty {
                            // 用户在要明细时，保留「最完整」的那张明细卡：带「查看全部」入口的不被其他卡片顶掉，
                            // 两张都带入口时留下笔数多的（模型一轮里并行查了多个分类的情况）
                            var keepsCurrent = false
                            if let current = turnState.latestPaperCard, let currentDetail = current.financeDetail {
                                if let incoming = card.financeDetail {
                                    keepsCurrent = incoming.totalCount <= currentDetail.totalCount
                                } else {
                                    keepsCurrent = ChatAgentFinanceScopeContinuity.requestsList(text)
                                }
                            }
                            if !keepsCurrent {
                                turnState.latestPaperCard = card
                                // 财务卡片由程序按账本事实渲染，查账一完成就先上屏（金额与明细已核验）；
                                // 模型写的正文仍要等出口核验通过后才显示
                                if card.financeDetail != nil {
                                    self.revealVerifiedFinanceCardEarly(card, chatRepo: chatRepo, aiMessageId: aiMessageId, turnState: turnState)
                                }
                            }
                        }

                    case .writtenAction(let written):
                        turnState.writtenActions.append(written)

                    case .focusCard(let focus):
                        turnState.latestFocusCard = focus

                    case .actionReceipt(let receipt):
                        turnState.actionReceipts.append(receipt)

                    case .dangerConfirm(let danger):
                        turnState.latestDangerConfirm = danger

                    case .deepAnalysisTrigger(let trigger):
                        if trigger.explicitRequest {
                            turnState.explicitDeepTrigger = trigger
                        }

                    case .receiptContextUpdate(let ctx):
                        turnState.latestReceiptContext = ctx
                        turnState.receivedReceiptContextUpdate = true

                    case .financeFacts(let record):
                        turnState.latestFinanceFacts = record

                    case .domainFacts(let record):
                        turnState.latestDomainFacts = record

                    case .financeAnswerDropped:
                        // 仅内存诊断（评测用），不落消息、不上报
                        break

                    case .intercepted(let kind):
                        turnState.intercepts.append(kind)

                    case .turnStateUpdated(let state):
                        turnState.latestTurnState = state

                    case .auditSnapshot(let snapshot):
                        turnState.latestAuditSnapshot = snapshot

                    case .writeToolResolved(let outcome):
                        turnState.hadWriteToolAttempt = true
                        turnState.writeOutcomes.append(outcome)
                        if outcome.applied {
                            turnState.hadAppliedWrite = true
                        }

                    case .completed(let reply, _):
                        let visible = HoloMemoryUsageMarker.visibleTextWhileStreaming(reply)
                        if !visible.isEmpty {
                            self.streamingText = visible
                            if turnState.trace.status == .running {
                                turnState.trace.markStreamingTextArrived()
                                self.activeThinkingTrace = turnState.trace.shouldDisplayWhenFinished ? turnState.trace : nil
                            }
                        }
                    }
                }
            }
        )

        try Task.checkCancellation()

        // 明确点名深度分析 / 周计划 / 周期回放 → 按 analysisType 精准移交对应专属引擎
        if let deepTrigger = turnState.explicitDeepTrigger {
            let normalizedType = deepTrigger.analysisType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalizedType == "period_replay" {
                let guideText = String(localized: "已为你打开周期回放选择，选好时间范围后我立即为你生成回放。")
                chatRepo.finalizeMessage(
                    aiMessageId,
                    finalContent: guideText,
                    intent: AIIntent.generateMemoryInsight.rawValue,
                    extractedDataJSON: nil,
                    parsedBatchJSON: nil,
                    executionBatchJSON: nil,
                    analysisContextJSON: nil,
                    rawLogJSON: nil
                )
                concludeStreamingSession(aiMessageId: aiMessageId)
                self.showPeriodReplayPicker = true
                return
            }
            let question = deepTrigger.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? text
                : deepTrigger.question
            let targetIntent = (normalizedType == "weekly_plan")
                ? AIIntent.weeklyPlanning.rawValue
                : AIIntent.queryAnalysis.rawValue
            let keepsActive = await runCloudOnlyAnalysis(
                question: question,
                aiMessageId: aiMessageId,
                intent: targetIntent
            )
            concludeStreamingSession(aiMessageId: aiMessageId, keepsAgentActive: keepsActive)
            return
        }

        // 解析诚实记忆引用标记 + 写入回执与使用统计（全通道统一闭环）
        let memoryFinal = ChatMemoryRecallCoordinator.finalizeAndRecordUsage(
            rawResponseText: finalText,
            preRecalledContext: memoryContext,
            deepSearchedMemories: turnState.deepSearchedMemories,
            channel: .chat
        )
        if !memoryFinal.usedMemoryIDs.isEmpty {
            self.memoryNotice = String(localized: "Holo 参考了 \(memoryFinal.usedMemoryIDs.count) 条已记住的信息")
        }

        // 调过写工具的一轮：给用户看的话只由实际回执拼出，模型正文不能决定「什么已经记上了」
        let receiptReply = ChatAgentReceiptComposer.resolveReply(
            hadWriteAttempt: turnState.hadWriteToolAttempt,
            outcomes: turnState.writeOutcomes,
            modelText: memoryFinal.cleanText
        )
        let trimmedClean = receiptReply.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedContent: String
        if !trimmedClean.isEmpty {
            resolvedContent = receiptReply
        } else if let statement = turnState.latestFinanceFacts?.programCaption, !statement.isEmpty {
            // 查过账但正文没留下来：用程序陈述，不用「没组织好回复」这种空话
            resolvedContent = statement
        } else if let caption = turnState.latestPaperCard?.leadCaption, !caption.isEmpty {
            resolvedContent = caption
        } else {
            resolvedContent = "我暂时没组织好回复，你可以换个说法再试试。"
        }

        // 确定性收口终态轨迹，统一编码写入 extractedDataJSON
        turnState.trace.markCompleted(memoryReferences: memoryFinal.usedReferences)

        var baseExtracted: [String: String] = [:]
        var resolvedIntent: String? = AIIntent.query.rawValue
        var executionBatchJSON: String? = nil

        if !turnState.writtenActions.isEmpty {
            let executionItems: [AIExecutionItem] = turnState.writtenActions.compactMap { written -> AIExecutionItem? in
                guard let intent = AIIntent(rawValue: written.intentRawValue) else { return nil }
                return AIExecutionItem(
                    id: UUID().uuidString,
                    parseItemId: UUID().uuidString,
                    intent: intent,
                    status: .success,
                    summaryText: written.summaryText.isEmpty ? resolvedContent : written.summaryText,
                    renderData: written.renderData,
                    linkedEntityType: written.linkedEntityType,
                    linkedEntityId: written.linkedEntityId,
                    errorText: nil
                )
            }
            if !executionItems.isEmpty {
                let batch = AIExecutionBatch(
                    mode: executionItems.count > 1 ? .multiAction : .singleAction,
                    items: executionItems,
                    finalText: resolvedContent
                )
                executionBatchJSON = Self.encodeExecutionBatch(batch)
            }
            if let primaryWritten = turnState.writtenActions.first {
                baseExtracted.merge(primaryWritten.renderData) { _, new in new }
                resolvedIntent = primaryWritten.intentRawValue
            }
        }
        if let card = turnState.latestPaperCard, let cardJSON = card.toJSONString() {
            baseExtracted["taskQueryPayload"] = cardJSON
            if turnState.writtenActions.isEmpty {
                resolvedIntent = AIIntent.queryTasks.rawValue
            }
        }
        if let focus = turnState.latestFocusCard, let focusJSON = focus.toJSONString() {
            baseExtracted[ChatAgentInteractiveCardKeys.focusCard] = focusJSON
        }
        if !turnState.actionReceipts.isEmpty,
           let receiptsJSON = ChatAgentActionReceiptPayload.encodeList(turnState.actionReceipts) {
            baseExtracted[ChatAgentInteractiveCardKeys.actionReceipts] = receiptsJSON
        }
        if let danger = turnState.latestDangerConfirm, let dangerJSON = danger.toJSONString() {
            baseExtracted[ChatAgentInteractiveCardKeys.dangerConfirm] = dangerJSON
        }
        // 待确认习惯只活一轮：本轮没有新的确认请求就清掉，避免之后的「好的」被误当成对它的答复
        if !turnState.receivedReceiptContextUpdate {
            turnState.latestReceiptContext?.pendingHabitCheckIn = nil
        }
        if let receiptCtx = turnState.latestReceiptContext,
           let ctxJSON = receiptCtx.toJSONString() {
            baseExtracted[ChatAgentReceiptContextState.extractedDataKey] = ctxJSON
        }
        if turnState.hadAppliedWrite || !turnState.writtenActions.isEmpty || !turnState.actionReceipts.isEmpty {
            baseExtracted["chatAgentWriteApplied"] = "true"
        }
        // 财务查询范围随消息持久化：追问继承的是条件，不是这一轮的数字
        if let financeFacts = turnState.latestFinanceFacts {
            if let scopeJSON = ChatAgentFinanceMessageKeys.encodeScope(financeFacts.scope) {
                baseExtracted[ChatAgentFinanceMessageKeys.scope] = scopeJSON
            }
            if !financeFacts.programCaption.isEmpty {
                baseExtracted[ChatAgentFinanceMessageKeys.programStatement] = financeFacts.programCaption
            }
        }
        // Harness 2.0：持久化通用多轮查询状态（仅条件）与关键数值快照（供下轮质疑复查）
        if let state = turnState.latestTurnState, let stateJSON = state.toJSONString() {
            baseExtracted[HarnessTurnState.extractedDataKey] = stateJSON
        }
        if let snapshot = turnState.latestAuditSnapshot,
           let snapshotJSON = HarnessIndependentAudit.encodeSnapshot(snapshot) {
            baseExtracted[HarnessIndependentAudit.extractedDataKey] = snapshotJSON
        }
        // Harness 2.0（P2）：确定性构造按需证据抽屉数据包（财务优先，其次非财务域）
        let isAuditTurn = turnState.intercepts.contains(.independentAuditTriggered)
        let evidencePayload: HarnessEvidencePayload? = {
            if let financeFacts = turnState.latestFinanceFacts {
                return HarnessEvidencePayload.fromFinance(
                    record: financeFacts,
                    paperCard: turnState.latestPaperCard,
                    isAuditRecheck: isAuditTurn
                )
            }
            if let domainFacts = turnState.latestDomainFacts {
                return HarnessEvidencePayload.fromDomain(record: domainFacts)
            }
            return nil
        }()
        if let evidencePayload, let evidenceJSON = evidencePayload.toJSONString() {
            baseExtracted[HarnessEvidencePayload.extractedDataKey] = evidenceJSON
        }
        // 脱敏观测：本轮运行时在哪一层拦过什么（只记类别，随消息本地留存，便于拿日志证据定位）
        if !turnState.intercepts.isEmpty {
            baseExtracted["chatAgentIntercepts"] = turnState.intercepts.map(\.rawValue).joined(separator: ",")
        }
        if turnState.writtenActions.isEmpty && turnState.latestPaperCard == nil,
           turnState.hadWriteToolAttempt || turnState.hadAppliedWrite
            || !turnState.actionReceipts.isEmpty
            || turnState.latestFocusCard != nil
            || turnState.latestDangerConfirm != nil {
            resolvedIntent = nil
        }

        let extractedJSON = ChatThinkingTrace.encodeMergedExtractedData(
            base: baseExtracted.isEmpty ? nil : baseExtracted,
            trace: turnState.trace,
            usedMemoryIDs: memoryFinal.usedMemoryIDs
        )

        chatRepo.finalizeMessage(
            aiMessageId,
            finalContent: resolvedContent,
            intent: resolvedIntent,
            extractedDataJSON: extractedJSON,
            parsedBatchJSON: nil,
            executionBatchJSON: executionBatchJSON,
            analysisContextJSON: nil,
            rawLogJSON: nil
        )
        concludeStreamingSession(aiMessageId: aiMessageId)
    }

    /// 已核验的财务卡片与程序陈述先上屏：卡片挂到流式消息上，正文位置先放程序陈述。
    /// 模型正文到达后由 .completed 覆盖；模型没留下正文时，收口仍用同一句程序陈述，前后一致。
    private func revealVerifiedFinanceCardEarly(
        _ card: TaskQueryCardPayload,
        chatRepo: ChatMessageRepository,
        aiMessageId: UUID,
        turnState: ChatAgentTurnUIState
    ) {
        if let cardJSON = card.toJSONString() {
            chatRepo.attachStreamingCard(aiMessageId, key: "taskQueryPayload", json: cardJSON)
        }
        guard streamingText.isEmpty else { return }
        let statement = card.leadCaption
        guard !statement.isEmpty else { return }
        streamingText = statement
        if turnState.trace.status == .running {
            turnState.trace.markStreamingTextArrived()
            activeThinkingTrace = turnState.trace.shouldDisplayWhenFinished ? turnState.trace : nil
        }
    }

    /// 构建自由对话历史上下文（彻底根治 Few-Shot 模仿中毒，同时 100% 保留多轮指代）：
    /// - 历史上通过工具落库的写操作不再以「无 tool_calls 的 assistant 回执」形式留在对话流里
    ///   （20 轮真实对抗 QA 实锤：qwen3.7-flash 会直接模仿历史 assistant 文本、0 工具调用假装落库），
    ///   而是汇总为一条前置 `system` 参考备忘，让「刚才那笔写错了」「改成下午3点」等多轮指代依然精准不断链；
    /// - 历史上无任何落库实体却口头回「已记录/已取消」的旧毒样本直接丢弃。
    private func latestReceiptContextFromHistory(excluding excludedIDs: Set<UUID>) -> ChatAgentReceiptContextState? {
        for msg in messages.reversed() where !excludedIDs.contains(msg.id) && !msg.isStreaming {
            if let raw = msg.extractedDataDictionary?[ChatAgentReceiptContextState.extractedDataKey],
               let decoded = ChatAgentReceiptContextState.decode(from: raw) {
                return decoded
            }
        }
        return nil
    }

    /// 最近一条带财务查询范围的历史消息（跳过流式占位与本轮两条）
    private func latestFinanceScopeFromHistory(excluding excludedIDs: Set<UUID>) -> ChatAgentFinanceQueryScope? {
        for msg in messages.reversed() where !excludedIDs.contains(msg.id) && !msg.isStreaming {
            if let scope = ChatAgentFinanceMessageKeys.decodeScope(from: msg.extractedDataDictionary?[ChatAgentFinanceMessageKeys.scope]) {
                return scope
            }
        }
        return nil
    }

    /// Harness 2.0：最近一条带关键数值快照的历史消息（供质疑时独立复查比对）
    private func latestAuditSnapshotFromHistory(excluding excludedIDs: Set<UUID>) -> HarnessIndependentAudit.SnapshotPoint? {
        for msg in messages.reversed() where !excludedIDs.contains(msg.id) && !msg.isStreaming {
            if let snapshot = HarnessIndependentAudit.decodeSnapshot(from: msg.extractedDataDictionary?[HarnessIndependentAudit.extractedDataKey]) {
                return snapshot
            }
        }
        return nil
    }

    /// Harness 2.0：最近一条带通用多轮查询状态的历史消息
    private func latestTurnStateFromHistory(excluding excludedIDs: Set<UUID>) -> HarnessTurnState? {
        for msg in messages.reversed() where !excludedIDs.contains(msg.id) && !msg.isStreaming {
            if let state = HarnessTurnState.decode(from: msg.extractedDataDictionary?[HarnessTurnState.extractedDataKey]) {
                return state
            }
        }
        return nil
    }

    private func buildChatAgentHistory(excluding excludedIDs: Set<UUID>) -> [ChatAgentMessageDTO] {
        let entries = messages
            .filter { !excludedIDs.contains($0.id) && !$0.isStreaming }
            .suffix(12)
            .map { msg in
                let extracted = msg.extractedDataDictionary
                var refs: [ChatAgentReceiptRef] = []
                if let batch = msg.executionBatch {
                    for item in batch.items where item.intent.isFinance && item.didExecute {
                        let rd = item.renderData ?? [:]
                        if let txId = (rd["transactionId"] ?? item.linkedEntityId)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !txId.isEmpty, UUID(uuidString: txId) != nil {
                            let merchant = (rd["note"] ?? rd["merchant"] ?? rd["category"] ?? "账单")
                            let amount = Double(rd["amount"] ?? "") ?? 0
                            let dateText = rd["date"] ?? ""
                            let account = rd["account"] ?? rd["accountName"]
                            let count = rd["receiptItemCount"].flatMap(Int.init)
                            refs.append(ChatAgentReceiptRef(
                                transactionId: txId,
                                date: dateText,
                                merchant: merchant,
                                account: account,
                                amount: amount,
                                lineItemCount: count
                            ))
                        }
                    }
                } else if let txId = extracted?["transactionId"], UUID(uuidString: txId) != nil {
                    let merchant = extracted?["note"] ?? extracted?["merchant"] ?? "账单"
                    let amount = Double(extracted?["amount"] ?? "") ?? 0
                    refs.append(ChatAgentReceiptRef(
                        transactionId: txId,
                        date: extracted?["date"] ?? "",
                        merchant: merchant,
                        account: extracted?["account"] ?? extracted?["accountName"],
                        amount: amount,
                        lineItemCount: extracted?["receiptItemCount"].flatMap(Int.init)
                    ))
                }
                let decodedCtx = extracted?[ChatAgentReceiptContextState.extractedDataKey]
                    .flatMap { ChatAgentReceiptContextState.decode(from: $0) }
                return ChatAgentHistoryEntry(
                    role: msg.role,
                    content: msg.content,
                    intent: msg.intent,
                    hasExecutionBatch: msg.executionBatch != nil,
                    hasExecutedBatch: msg.executionBatch?.items.contains(where: \.didExecute) == true,
                    hasAppliedWriteFlag: extracted?["chatAgentWriteApplied"] == "true"
                        || extracted?[ChatAgentInteractiveCardKeys.actionReceipts] != nil,
                    receiptRefs: refs,
                    receiptContext: decodedCtx,
                    financeScope: ChatAgentFinanceMessageKeys.decodeScope(from: extracted?[ChatAgentFinanceMessageKeys.scope]),
                    turnState: HarnessTurnState.decode(from: extracted?[HarnessTurnState.extractedDataKey])
                )
            }
        return Self.buildChatAgentHistoryMessages(from: entries)
    }

    /// 旧财务回答在历史里的替身：保留「这里回答过」的对话位置，不保留任何数字
    nonisolated static let financeHistoryPlaceholder = "（这里是对你账本的一次查询回答，金额与明细已由系统按真实账单核对展示；后续追问请以重新查账的结果为准。）"

    nonisolated static func buildChatAgentHistoryMessages(from entries: [ChatAgentHistoryEntry]) -> [ChatAgentMessageDTO] {
        let writeIntents: Set<String> = [
            AIIntent.recordExpense.rawValue,
            AIIntent.recordIncome.rawValue,
            AIIntent.createTask.rawValue,
            AIIntent.updateTask.rawValue,
            AIIntent.completeTask.rawValue,
            AIIntent.deleteTask.rawValue,
            AIIntent.checkIn.rawValue,
            AIIntent.recordMood.rawValue,
            AIIntent.recordWeight.rawValue,
            AIIntent.createNote.rawValue,
            AIIntent.setBudget.rawValue,
            AIIntent.createAnniversary.rawValue,
            AIIntent.updateAnniversary.rawValue,
        ]
        let poisonedShortReceipts: Set<String> = [
            "已记录", "已记录。", "已记下", "已记好", "已记好。", "记好了", "记好了。",
            "已记账", "已取消", "已取消。", "已创建", "已更新", "已修改", "已完成", "已打卡"
        ]

        var conversationMsgs: [ChatAgentMessageDTO] = []
        var recentWriteSummaries: [String] = []
        var mergedReceiptRefs: [ChatAgentReceiptRef] = []
        var seenTxIDs = Set<String>()
        var latestContext: ChatAgentReceiptContextState? = nil
        var latestFinanceScope: ChatAgentFinanceQueryScope? = nil
        var latestTurnState: HarnessTurnState? = nil

        for entry in entries {
            if let ctx = entry.receiptContext {
                latestContext = ctx
            }
            if let scope = entry.financeScope, entry.role == "assistant" {
                latestFinanceScope = scope
            }
            if let state = entry.turnState, entry.role == "assistant" {
                latestTurnState = state
            }
            for ref in entry.receiptRefs {
                if seenTxIDs.insert(ref.transactionId).inserted {
                    mergedReceiptRefs.append(ref)
                }
            }
            let trimmed = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if entry.role == "user" {
                conversationMsgs.append(.user(trimmed))
            } else if entry.role == "assistant" {
                // 旧版本保存的内部独白不可作为示范，也不能把孤立的上一句当成新指令。
                if ChatAgentRuntime.looksLikeInternalDraft(trimmed) {
                    if conversationMsgs.last?.role == "user" { conversationMsgs.removeLast() }
                    continue
                }
                let hasRealWriteIntent = entry.intent.map { writeIntents.contains($0) } ?? false
                let hasPersistedArtifact = entry.hasExecutedBatch
                    || entry.hasAppliedWriteFlag
                    || (!entry.hasExecutionBatch && hasRealWriteIntent)

                if hasPersistedArtifact {
                    let pairedUserText: String?
                    if conversationMsgs.last?.role == "user" {
                        pairedUserText = conversationMsgs.removeLast().content
                    } else {
                        pairedUserText = nil
                    }
                    if let userText = pairedUserText, !userText.isEmpty {
                        recentWriteSummaries.append("- 用户曾输入「\(userText)」→ 已由系统落库：\(trimmed)")
                    } else {
                        recentWriteSummaries.append("- 近期已由系统落库：\(trimmed)")
                    }
                    continue
                }

                // 无真实落库证据却口头宣称「已记录/已记好/已取消」的旧毒样本 → 连同触发句一起剔除
                let pairedUserTextForPoisonCheck = conversationMsgs.last?.role == "user" ? (conversationMsgs.last?.content ?? "") : ""
                let isUnpersistedShortWriteConfirmation: Bool = {
                    guard !pairedUserTextForPoisonCheck.isEmpty,
                          ChatAgentHabitWriteGuard.isDirectWriteCommand(pairedUserTextForPoisonCheck, habitNames: []),
                          trimmed.count <= 36,
                          !trimmed.contains("？"), !trimmed.contains("?") else {
                        return false
                    }
                    let failureTokens = ["未", "没有", "无法", "不能", "失败", "取消", "暂不支持", "请确认", "需要确认", "抱歉"]
                    return !failureTokens.contains(where: { trimmed.contains($0) })
                }()
                let isPoisonedHallucination = poisonedShortReceipts.contains(trimmed)
                    || ChatAgentRuntime.looksLikeHallucinatedWriteClaim(trimmed)
                    || isUnpersistedShortWriteConfirmation
                if isPoisonedHallucination {
                    if conversationMsgs.last?.role == "user" {
                        conversationMsgs.removeLast()
                    }
                    continue
                }

                // 历史个人数据回答不是事实来源（2026-12-27 全局个人数据可信度统一改造）：
                // 无论是财务账本回答还是非财务（睡眠/习惯/任务/目标/健康等）含数字断言的旧回答，
                // 一律不回灌给下一轮模型，防止模型跳过查库直接复读上一轮错话或编造新数字圆谎（实测 RM-04）。
                if entry.financeScope != nil
                    || ChatAgentFinanceAnswerGuard.looksLikePersonalFinanceClaim(trimmed)
                    || ChatAgentDomainFactGuard.looksLikePersonalDataClaim(trimmed) {
                    if conversationMsgs.last?.role == "user" {
                        conversationMsgs.removeLast()
                    }
                    continue
                }
                conversationMsgs.append(.assistant(trimmed))
            }
        }

        if let latestContext {
            for ref in latestContext.recentReceipts {
                if seenTxIDs.insert(ref.transactionId).inserted {
                    mergedReceiptRefs.append(ref)
                }
            }
        }

        var memoSections: [String] = []
        if !recentWriteSummaries.isEmpty {
            memoSections.append("""
            【近期已落库的操作参考（仅用于理解「刚才那笔」「改成下午3点」等多轮指代；本轮任何新记录或修改仍必须调用工具，严禁直接口头回复已记录）】
            \(recentWriteSummaries.suffix(4).joined(separator: "\n"))
            """)
        }

        var receiptMemoLines: [String] = []
        if let locked = latestContext?.lockedTransactionId, !locked.isEmpty {
            receiptMemoLines.append("- 当前已锁定单票 transaction_id=\(locked)（若用户继续追问「这单」，可直接传此 transaction_id）")
        }
        if let lastItem = latestContext?.lastItemKeyword, !lastItem.isEmpty {
            receiptMemoLines.append("- 最近讨论的商品词：「\(lastItem)」（用户追问「那我什么时候该补？」「买贵了吗？」等未重复商品名时，沿用此 item_keyword）")
        }
        if let lastMerchant = latestContext?.lastMerchant, !lastMerchant.isEmpty {
            receiptMemoLines.append("- 最近讨论的商家：「\(lastMerchant)」")
        }
        if !mergedReceiptRefs.isEmpty {
            let refLines = mergedReceiptRefs.suffix(6).map { ref -> String in
                let accPart = ref.account.map { "，账户=\($0)" } ?? ""
                let timePart = ref.time.map { " \($0)" } ?? ""
                let cntPart = ref.lineItemCount.map { "，明细=\($0)件" } ?? ""
                return "  * [transaction_id=\(ref.transactionId)，日期=\(ref.date)\(timePart)，商家=\(ref.merchant)\(accPart)，实付=¥\(String(format: "%.2f", ref.amount))\(cntPart)]"
            }
            receiptMemoLines.append("- 对话中出现过的小票/账单引用（同店多张候选不可擅自合并，用户选定后传对应 transaction_id）：\n\(refLines.joined(separator: "\n"))")
        }
        if let proposal = latestContext?.pendingReplenishmentProposal,
           !(latestContext?.consumedProposalIds.contains(proposal.proposalId) ?? false) {
            let dueFmt = DateFormatter()
            dueFmt.dateFormat = "yyyy-MM-dd HH:mm"
            let dueStr = proposal.proposedDueDate.map(dueFmt.string(from:)) ?? "待定"
            receiptMemoLines.append("- 待用户确认的补货提醒提案：操作=\(proposal.operation.rawValue)，商品=「\(proposal.itemName)」，时间=\(dueStr)（仅在用户本轮明确同意且商品时间一致时调用 manage_tasks）")
        }
        if !receiptMemoLines.isEmpty {
            memoSections.append("【购物小账多轮上下文（供重启与追问精确锁定单票与商品）】\n\(receiptMemoLines.joined(separator: "\n"))")
        }
        if let latestFinanceScope {
            // 只继承查询条件；范围由程序持久化，金额每轮重新查账
            let modeLine = latestFinanceScope.queryMode == "list"
                ? "上一轮用户要的是明细（query_mode=list）。追问「全部列出来 / 具体哪几笔」沿用 list；明细由客户端按账本原样渲染，你不要逐行复述，更不要自行编写任何一笔。"
                : "追问沿用以下条件并重新调用 query_life_data(domain=\"finance\")，本轮数字一律以工具返回为准。"
            memoSections.append("""
            【上一轮财务查询范围（继承条件，不继承数字）】
            \(latestFinanceScope.memoLines.joined(separator: "，"))
            \(modeLine)不要引用上一轮回答里的任何金额、笔数或明细。
            """)
        }
        if let latestTurnState, latestTurnState.activeDomain != "finance" {
            memoSections.append("""
            【上一轮查询上下文（仅条件，不含数字；若本轮切换领域或筛选条件则自动清除旧条件）】
            \(latestTurnState.memoLines.joined(separator: "，"))
            """)
        }

        if memoSections.isEmpty {
            return conversationMsgs
        }
        return [.system(memoSections.joined(separator: "\n\n"))] + conversationMsgs
    }

    /// 注入极轻量的用户当前活跃实体目录（习惯/目标/进行中项目/财务账户/近期未完成任务），
    /// 让自由对话引擎像老引擎一样一眼认出「今天给猫换水了 → 打卡『猫咪换水』」「日本旅行买机票 → 挂靠项目『日本旅行』」，
    /// 彻底解决无上下文时的「睁眼瞎」误判（纯本地内存读取，零网络、零延迟）。
    private func buildActiveEntityCatalogMessage(queryText: String? = nil) -> ChatAgentMessageDTO? {
        HabitRepository.shared.setup()
        TodoRepository.shared.setup()
        FinanceRepository.shared.setup()
        let categoryCatalog = HoloCustomCategoryPromptBuilder.currentAllActiveHint(queryText: queryText)
        let habits = HabitRepository.shared.activeHabits
            .filter { !$0.isArchived }
            .prefix(20)
            .map { habit -> String in
                let name = habit.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if habit.isNumericType, !habit.unitText.isEmpty {
                    return "\(name)(\(habit.unitText))"
                }
                return name
            }
            .filter { !$0.isEmpty }

        let goals = GoalRepository.shared.activeGoals()
            .prefix(10)
            .map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let projects = FinanceProjectRepository.shared.activeProjects()
            .prefix(10)
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let accounts = FinanceRepository.shared.getAccounts(includeArchived: false)
            .prefix(10)
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let tasks = TodoRepository.shared.activeTasks
            .filter { !$0.completed && !$0.deletedFlag }
            .prefix(15)
            .map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var lines: [String] = []
        if !habits.isEmpty { lines.append("- 活跃习惯（用户说做过其中某项时优先用原名调 check_in_habit 打卡，勿误建新任务）：\(habits.joined(separator: "、"))") }
        if !goals.isEmpty { lines.append("- 活跃目标：\(goals.joined(separator: "、"))") }
        if !projects.isEmpty { lines.append("- 进行中财务项目：\(projects.joined(separator: "、"))") }
        if let categoryCatalog, !categoryCatalog.isEmpty {
            lines.append("- 活跃记账科目（记账时请根据交易语义，从以下用户真实科目目录中挑选最贴切的一级或二级科目原名填入 category，不要硬套目录里没有的分类）：\n\(categoryCatalog)")
        }
        if !accounts.isEmpty { lines.append("- 活跃财务账户（仅本人名下两个账户互转才用 record_transfer；资金流出给他人属支出，走 record_expense）：\(accounts.joined(separator: "、"))") }
        if !tasks.isEmpty { lines.append("- 近期未完成任务（改期/完成/删改优先匹配原名）：\(tasks.joined(separator: "、"))") }

        guard !lines.isEmpty else { return nil }
        let content = """
        【用户当前活跃实体目录（供精准匹配已有习惯、目标、财务项目与任务原名，严禁编造目录外条目）】
        \(lines.joined(separator: "\n"))
        """
        return .system(content)
    }
}
