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
    var explicitDeepTrigger: ChatAgentDeepAnalysisTrigger?
    var deepSearchedMemories: [ChatThinkingMemoryRef] = []
    var rawStreamBuffer: String = ""
    var lastStreamFlush: ContinuousClock.Instant?

    init(startedAt: Date = Date()) {
        self.trace = ChatThinkingTrace(status: .running, startedAt: startedAt)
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
        let history = buildChatAgentHistory(excluding: [userMessageId, aiMessageId])
        let dispatcher = ChatAgentLocalToolDispatcher(writeHandler: ChatAgentLocalWriteAdapter.handle)
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
        let usageActionId = UUID().uuidString

        let turnState = ChatAgentTurnUIState()
        self.activeThinkingTrace = turnState.trace

        // 第 1 层（常驻档案状态）+ 第 2 层（对话前直觉召回高相关记忆）
        let memoryContext = await ChatMemoryRecallCoordinator.recallForTurn(
            userInput: text,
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
                                ChatThinkingStep(id: $0.id, title: $0.title, state: .running, domainLabel: $0.domainLabel)
                            }
                        )
                        self.activeThinkingTrace = turnState.trace

                    case .toolCallFinished(let id, let detail, let dataSource, let recalledMemories, let failed):
                        turnState.trace.markToolFinished(
                            id: id,
                            detail: detail,
                            dataSource: dataSource,
                            recalledMemories: recalledMemories,
                            failed: failed
                        )
                        for mem in recalledMemories where !turnState.deepSearchedMemories.contains(where: { $0.id == mem.id }) {
                            turnState.deepSearchedMemories.append(mem)
                        }
                        self.activeThinkingTrace = turnState.trace

                    case .resetTextForNextRound:
                        turnState.rawStreamBuffer = ""
                        turnState.lastStreamFlush = nil
                        self.streamingText = ""

                    case .paperCard(let card):
                        if !card.isEmpty {
                            turnState.latestPaperCard = card
                        }

                    case .deepAnalysisTrigger(let trigger):
                        if trigger.explicitRequest {
                            turnState.explicitDeepTrigger = trigger
                        }

                    case .textDelta(let delta):
                        turnState.rawStreamBuffer += delta
                        let now = ContinuousClock.now
                        let isFirstFlush = turnState.lastStreamFlush == nil
                        if isFirstFlush || (now - (turnState.lastStreamFlush ?? now)) >= .milliseconds(33) {
                            let visible = HoloMemoryUsageMarker.visibleTextWhileStreaming(turnState.rawStreamBuffer)
                            self.streamingText = visible
                            turnState.lastStreamFlush = now
                            if !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               turnState.trace.status == .running {
                                turnState.trace.markStreamingTextArrived()
                                self.activeThinkingTrace = turnState.trace.shouldDisplayWhenFinished ? turnState.trace : nil
                            }
                        }

                    case .completed:
                        let visible = HoloMemoryUsageMarker.visibleTextWhileStreaming(turnState.rawStreamBuffer)
                        if !visible.isEmpty {
                            self.streamingText = visible
                        }
                    }
                }
            }
        )

        try Task.checkCancellation()

        // 明确点名深度分析/周报 → 无缝移交现有云端异步深度分析引擎（保持进度卡与推送闭环）
        if let deepTrigger = turnState.explicitDeepTrigger {
            let question = deepTrigger.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? text
                : deepTrigger.question
            let keepsActive = await runCloudOnlyAnalysis(
                question: question,
                aiMessageId: aiMessageId,
                intent: AIIntent.queryAnalysis.rawValue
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

        let trimmedClean = memoryFinal.cleanText.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedContent: String
        if !trimmedClean.isEmpty {
            resolvedContent = memoryFinal.cleanText
        } else if let caption = turnState.latestPaperCard?.leadCaption, !caption.isEmpty {
            resolvedContent = caption
        } else {
            resolvedContent = "我暂时没组织好回复，你可以换个说法再试试。"
        }

        // 确定性收口终态轨迹，统一编码写入 extractedDataJSON
        turnState.trace.markCompleted(memoryReferences: memoryFinal.usedReferences)

        var baseExtracted: [String: String] = [:]
        var resolvedIntent: String? = AIIntent.query.rawValue
        if let card = turnState.latestPaperCard, let cardJSON = card.toJSONString() {
            baseExtracted["taskQueryPayload"] = cardJSON
            resolvedIntent = AIIntent.queryTasks.rawValue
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
            executionBatchJSON: nil,
            analysisContextJSON: nil,
            rawLogJSON: nil
        )
        concludeStreamingSession(aiMessageId: aiMessageId)
    }

    private func buildChatAgentHistory(excluding excludedIDs: Set<UUID>) -> [ChatAgentMessageDTO] {
        messages
            .filter { !excludedIDs.contains($0.id) && !$0.isStreaming }
            .suffix(12)
            .compactMap { msg -> ChatAgentMessageDTO? in
                let trimmed = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                if msg.role == "user" {
                    return .user(trimmed)
                } else if msg.role == "assistant" {
                    return .assistant(trimmed)
                }
                return nil
            }
    }
}
