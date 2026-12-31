//
//  ConversationCoordinator.swift
//  Holo
//
//  AI Chat 的轻量编排层
//  负责 batch 解析、顺序执行和结果聚合
//

import Foundation
import os.log

/// Coordinator 处理结果
struct ConversationProcessResult {
    let finalText: String
    let parsedBatch: AIParseBatch?
    let executionBatch: AIExecutionBatch?
    /// 仅用于兼容旧字段写入，多动作消息的真实渲染优先读取 executionBatch
    let firstIntent: AIIntent?
    let firstExtractedData: [String: String]?
    let shouldStreamChat: Bool
    let analysisContext: AnalysisContext?
    /// 灵活查询结构化结果，供 ChatViewModel 渲染
    let flexibleQueryResult: FlexibleQueryResult?
    /// 命中本地 Agent 统一查询入口（query_analysis / flexible_data_query）。默认 false。
    var shouldRouteToAgent: Bool = false
    /// 意图识别 LLM 调用日志
    var intentCallLog: LLMCallLog?
    /// 结构化执行 parser 调用日志
    var actionParserCallLog: LLMCallLog?
    /// 个人情境规划产出（只读草案，不写业务事项）；非 nil 时 ChatViewModel 落 .contextPlan 草案卡消息。
    var contextPlanOutcome: HoloContextChatPlanner.PlanOutcome?
    /// 个人情境规划已路由但执行失败的显式降级载荷（实施方案 §5.4）。非 nil 时
    /// ChatViewModel 直接以 finalText 定稿该消息，不得继续普通流式回答。
    var contextPlanningFailure: ContextPlanningFailure? = nil
    /// 云端异步规划已启动（§5.3）：非 nil 时 ChatViewModel 接管轮询/领取/ack，
    /// 流式会话立即收尾，不锁全局输入。
    var contextPlanCloudStart: HoloContextChatPlanner.CloudPlanStart? = nil
    /// 「今天减负」候选（只读，§12）：非 nil 时 ChatViewModel 落 .todayRelief 候选卡消息；
    /// 采用走同一 PlanService，不在此写任何业务。
    var todayReliefCandidate: HoloTodayReliefCandidate? = nil
}

/// 个人情境规划已路由但执行失败的类型化降级（实施方案 §5.4 unavailable 语义）：
/// 区分失败原因给用户明确交代，替代旧的 `try?` 静默回落。
struct ContextPlanningFailure: Error {
    let code: String
    let userMessage: String
    let retryable: Bool

    static func make(from error: Error) -> ContextPlanningFailure {
        switch error {
        case HoloContextChatPlanner.PlannerError.generationUnavailable:
            ContextPlanningFailure(
                code: "PLANNING_GENERATION_UNAVAILABLE",
                userMessage: String(localized: "这次的个性化规划没有完成：AI 服务暂时连不上。这条回答不是个性化方案，稍后可以重新发送再试一次。"),
                retryable: true
            )
        case HoloContextPlanningCoordinator.PlanningError.gateClosed:
            ContextPlanningFailure(
                code: "PLANNING_GATE_CLOSED",
                userMessage: String(localized: "个性化规划当前没有开启，这条回答不是个性化方案。在设置里开启记忆相关开关后，重新发送就能再试。"),
                retryable: true
            )
        case HoloContextPlanningCoordinator.PlanningError.staleRun:
            ContextPlanningFailure(
                code: "PLANNING_STALE_RUN",
                userMessage: String(localized: "这次规划被新的请求取代，没有生成方案。重新发送刚才的话即可再试。"),
                retryable: true
            )
        case HoloContextPlanningCoordinator.PlanningError.generationChanged:
            ContextPlanningFailure(
                code: "PLANNING_GENERATION_CHANGED",
                userMessage: String(localized: "数据授权刚刚发生了变化，这次规划没有完成。重新发送刚才的话即可再试。"),
                retryable: true
            )
        case HoloContextPlanningCoordinator.PlanningError.undeliverableAfterRepair:
            ContextPlanningFailure(
                code: "PLANNING_UNDELIVERABLE",
                userMessage: String(localized: "这次的个性化规划没有完成：生成的方案没有通过校验。这条回答不是个性化方案，可以重新发送再试一次。"),
                retryable: true
            )
        default:
            ContextPlanningFailure(
                code: "PLANNING_EXECUTION_FAILED",
                userMessage: String(localized: "这次的个性化规划没有完成。这条回答不是个性化方案，你可以重新发送刚才的话再试一次。"),
                retryable: true
            )
        }
    }
}

@MainActor
final class ConversationCoordinator {

    private let logger = Logger(subsystem: "com.holo.app", category: "ConversationCoordinator")
    private let intentRouter: IntentRouting

    init(intentRouter: IntentRouting? = nil) {
        self.intentRouter = intentRouter ?? IntentRouter.shared
    }

    /// 是否应把该 intent 路由到本地深度 Agent（灰度，agentRuntimeEnabled flag 保护）。
    /// 分析与确定性数据查询统一进入 Agent；动态开关关闭时 flexible query 回退旧路径。
    /// 服务端急停总闸（HoloServerFeatureFlags.agentDeepAnalysis）：admin 后台关闭后
    /// 客户端随订阅状态刷新应用，无需发版。
    static func shouldRouteToDeepAgent(intent: String) -> Bool {
        guard HoloAIFeatureFlags.agentRuntimeEnabled else { return false }
        guard HoloServerFeatureFlags.agentDeepAnalysis else { return false }
        let executionIntents: Set<String> = [
            "record_expense", "record_income", "create_task", "complete_task",
            "update_task", "modify_task_items", "delete_task", "check_in",
            "update_goal_field", "link_task_to_goal", "link_habit_to_goal", "toggle_goal_visibility",
            "log_metric_value", "set_budget", "create_anniversary", "update_anniversary"
        ]
        guard !executionIntents.contains(intent) else { return false }
        if intent == "query_analysis" { return true }
        // 每周生活计划：走云端深度分析拿证据与结论，完成后由生成服务组装计划
        // （2026-11-10 上云，见 ChatViewModel 云端轨道）
        if intent == "weekly_planning" { return true }
        // 软退役（2026-11-10 东林拍板本地分析退役）：自由数据查询不再走本地
        // Agent——回落旧的结构化查询路径（轻量确定性，不上云不烧快照）
        return false
    }

    // MARK: - Main Entry

    /// 规划分流成功路径的统一出参（成功/失败两类出参共用同一批固定字段）。
    private static func planningSuccessResult(
        _ outcome: HoloContextChatPlanner.PlanOutcome,
        parseBatch: AIParseBatch,
        intentLog: LLMCallLog?
    ) -> ConversationProcessResult {
        ConversationProcessResult(
            finalText: outcome.draft.answerText,
            parsedBatch: parseBatch,
            executionBatch: nil,
            firstIntent: .contextualPlanning,
            firstExtractedData: nil,
            shouldStreamChat: false,
            analysisContext: nil,
            flexibleQueryResult: nil,
            intentCallLog: intentLog,
            actionParserCallLog: nil,
            contextPlanOutcome: outcome
        )
    }

    func process(
        text: String,
        userContext: UserContext,
        provider: AIProvider,
        activePlanningRunID: String? = nil,
        planningProgress: ((HoloContextPlanStage, HoloContextPlanRouteSource?, String?) -> Void)? = nil,
        contextPlanCloudAsync: Bool = false
    ) async throws -> ConversationProcessResult {
        var parseBatch: AIParseBatch
        let intentLog: LLMCallLog?
        // 本地确定性快通道（P1/P2）：无活跃规划会话时优先尝试高置信本地解析（<50ms，不调 LLM）；
        // 任何歧义或未命中均返回 nil，零感知回退原有云端 LLM。
        if activePlanningRunID == nil,
           let fastBatch = await LocalIntentFastPath.matchLive(text: text) {
            parseBatch = fastBatch
            intentLog = nil
        } else {
            parseBatch = try await provider.parseUserInputBatch(text, context: userContext)
            intentLog = provider.lastCallLog
        }
        // 时段词未来下限：今晚类模糊时刻（如 21:59 说「今晚」得 20:00 的过期提醒）
        // 在结果进系统这一刻冻结顺延值，卡片/编辑弹层/落库读到同一个字符串
        parseBatch = TaskPendingDefaults.applyingFutureFloor(to: parseBatch, originalInput: text)

        // 需要追问
        if parseBatch.needsClarification {
            return ConversationProcessResult(
                finalText: parseBatch.clarificationQuestion ?? parseBatch.fallbackResponseText ?? "我没完全理解，可以换个方式再说一次吗？",
                parsedBatch: parseBatch,
                executionBatch: nil,
                firstIntent: parseBatch.first?.intent,
                firstExtractedData: parseBatch.first?.extractedData,
                shouldStreamChat: false,
                analysisContext: nil,
                flexibleQueryResult: nil,
                intentCallLog: intentLog,
                actionParserCallLog: nil
            )
        }

        // 空结果
        if parseBatch.isEmpty {
            return ConversationProcessResult(
                finalText: "我没能识别出可执行操作，请拆开重试。",
                parsedBatch: parseBatch,
                executionBatch: nil,
                firstIntent: nil,
                firstExtractedData: nil,
                shouldStreamChat: false,
                analysisContext: nil,
                flexibleQueryResult: nil,
                intentCallLog: intentLog,
                actionParserCallLog: nil
            )
        }

        // Agent 统一查询入口：动态开启时 query_analysis / flexible_data_query 都走本地 Agent。
        if let firstIntent = parseBatch.first?.intent,
           Self.shouldRouteToDeepAgent(intent: firstIntent.rawValue) {
            return ConversationProcessResult(
                finalText: "",
                parsedBatch: parseBatch,
                executionBatch: nil,
                firstIntent: firstIntent,
                firstExtractedData: parseBatch.first?.extractedData,
                shouldStreamChat: false,
                analysisContext: nil,
                flexibleQueryResult: nil,
                shouldRouteToAgent: true,
                intentCallLog: intentLog,
                actionParserCallLog: nil
            )
        }

        // 分析查询拦截：queryAnalysis 不走普通查询路径
        // 不限制 mode，因为不同 LLM 可能返回 single_action 而非 query
        if parseBatch.items.count == 1,
           parseBatch.first?.intent == .queryAnalysis {
            let request = AnalysisPeriodResolver.resolve(
                extractedData: parseBatch.first?.extractedData,
                originalText: text,
                referenceDate: Date()
            )

            let context = await AnalysisContextBuilder().build(request: request)

            if context.isEmpty {
                return ConversationProcessResult(
                    finalText: "在 \(request.periodLabel) 期间没有找到可分析的数据。你可以换一个时间范围试试。",
                    parsedBatch: parseBatch,
                    executionBatch: nil,
                    firstIntent: .queryAnalysis,
                    firstExtractedData: parseBatch.first?.extractedData,
                    shouldStreamChat: false,
                    analysisContext: nil,
                    flexibleQueryResult: nil,
                    intentCallLog: intentLog,
                    actionParserCallLog: nil
                )
            }

            return ConversationProcessResult(
                finalText: "",
                parsedBatch: parseBatch,
                executionBatch: nil,
                firstIntent: .queryAnalysis,
                firstExtractedData: parseBatch.first?.extractedData,
                shouldStreamChat: true,
                analysisContext: context,
                flexibleQueryResult: nil,
                intentCallLog: intentLog,
                actionParserCallLog: nil
            )
        }

        // 灵活数据查询拦截（Branch 3.5）：无论 mode 是 query 还是 single_action
        if parseBatch.items.count == 1,
           parseBatch.first?.intent == .flexibleDataQuery {
            return await handleFlexibleQuery(
                text: text,
                extractedData: parseBatch.first?.extractedData,
                userContext: userContext,
                provider: provider,
                parseBatch: parseBatch,
                intentLog: intentLog
            )
        }

        // 个人情境规划分流（只读，实施方案 §9.1）：显式规划意图开新 run；
        // 活跃规划会话（最后一条 AI 消息是未解决草案卡）内的非写消息续接追问，
        // 不再绕过草案直接走写链路或普通聊天。
        // 失败语义（实施方案 §5.4）：规划一旦被路由就必须给明确结果——闸关闭
        // （能力未开启）按既有产品规则降级普通聊天；其余失败显式降级定稿，
        // 不得吞掉后伪装成「没触发过规划」继续流式闲聊。
        let planningWriteItems = parseBatch.items.filter { !$0.intent.isQuery && $0.intent != .unknown }
        if planningWriteItems.isEmpty {
            let explicitPlanning = parseBatch.items.contains { $0.intent == .contextualPlanning }
            if explicitPlanning || activePlanningRunID != nil {
                // 路由已确认（§4.2）：此时才能显示「已识别为个性化规划」；routeSource
                // 来自后端稳定层标记（旧后端不下发时按 model 口径）。
                if let planningProgress {
                    let planningItem = parseBatch.items.first { $0.intent == .contextualPlanning }
                    planningProgress(
                        .planningRecognized,
                        planningItem?.routeSource.flatMap(HoloContextPlanRouteSource.init(rawValue:)) ?? .model,
                        planningItem?.routeReasonCode
                    )
                }
                // 真实阶段映射：协调器的 retrieving/generating 是已发生的工作阶段（§12.3）。
                let stageReporter: ((HoloPlanningRunState) -> Void)? = planningProgress.map { report in
                    { state in
                        let stage: HoloContextPlanStage
                        switch state {
                        case .preparing: stage = .planningRecognized
                        case .retrieving: stage = .readingPersonalContext
                        case .generating: stage = .generatingDraft
                        case .needsInput: stage = .needsInput
                        case .draftReady: stage = .validatingDraft
                        case .failed: stage = .failed
                        case .cancelled: stage = .cancelled
                        }
                        report(stage, nil, nil)
                    }
                }
                do {
                    if explicitPlanning {
                        // 云异步灰度路径（§5.3）：本机检索+prompt 组装，生成移交云端任务；
                        // 立即返回启动载荷，轮询/领取/ack 由 ChatViewModel 接管。
                        if contextPlanCloudAsync, HoloContextChatPlanner.isCloudAsyncEnabled {
                            // 云路径没有「本地生成」阶段：preparePrompt 的 generating 事件拦截掉，
                            // uploadingContext/cloudPlanning 由 VM 在任务创建后按真实事件推进。
                            let cloudStageReporter: ((HoloPlanningRunState) -> Void)? = stageReporter.map { base in
                                { state in
                                    guard state != .generating else { return }
                                    base(state)
                                }
                            }
                            let cloudStart = try await HoloContextChatPlanner.startCloudPlan(
                                utterance: text,
                                parentMessageID: nil,
                                provider: provider,
                                onStage: cloudStageReporter
                            )
                            logger.info("个人情境规划云任务已启动：task=\(cloudStart.cloudTaskID)")
                            return ConversationProcessResult(
                                finalText: "",
                                parsedBatch: parseBatch,
                                executionBatch: nil,
                                firstIntent: .contextualPlanning,
                                firstExtractedData: nil,
                                shouldStreamChat: false,
                                analysisContext: nil,
                                flexibleQueryResult: nil,
                                intentCallLog: intentLog,
                                actionParserCallLog: nil,
                                contextPlanCloudStart: cloudStart
                            )
                        }
                        let outcome = try await HoloContextChatPlanner.plan(
                            utterance: text,
                            parentMessageID: nil,
                            provider: provider,
                            onStage: stageReporter
                        )
                        return Self.planningSuccessResult(
                            outcome,
                            parseBatch: parseBatch,
                            intentLog: intentLog
                        )
                    }
                    if let runID = activePlanningRunID {
                        let outcome = try await HoloContextChatPlanner.followUp(
                            runID: runID,
                            utterance: text,
                            provider: provider,
                            onStage: stageReporter
                        )
                        return Self.planningSuccessResult(
                            outcome,
                            parseBatch: parseBatch,
                            intentLog: intentLog
                        )
                    }
                } catch HoloContextChatPlanner.PlannerError.gateClosed {
                    logger.info("个人情境规划闸关闭，按既有规则走普通聊天路径")
                } catch {
                    let failure = ContextPlanningFailure.make(from: error)
                    logger.error("个人情境规划失败，显式降级：code=\(failure.code)")
                    return ConversationProcessResult(
                        finalText: failure.userMessage,
                        parsedBatch: parseBatch,
                        executionBatch: nil,
                        firstIntent: .contextualPlanning,
                        firstExtractedData: nil,
                        shouldStreamChat: false,
                        analysisContext: nil,
                        flexibleQueryResult: nil,
                        intentCallLog: intentLog,
                        actionParserCallLog: nil,
                        contextPlanningFailure: failure
                    )
                }
            }
        }

        // 「今天减负」分流（只读，2026-10-03 实施方案 §12）：单 today_relief 进入
        // 同一 ReliefCoordinator 候选/校验链（与 Today 弹层同一服务，不重复生成第二份计划）；
        // 混合「记账 + 整理」先问处理哪个，此分支未选前零业务写入。
        if parseBatch.items.contains(where: { $0.intent == .todayRelief }) {
            let hasOtherAction = parseBatch.items.contains {
                $0.intent != .todayRelief && $0.intent != .unknown && $0.intent != .query
            }
            if hasOtherAction {
                return ConversationProcessResult(
                    finalText: String(localized: "这句话里既有要办的事，又有整理今天的安排。先处理哪一个？回我「整理」或把要办的事再说一遍。"),
                    parsedBatch: parseBatch,
                    executionBatch: nil,
                    firstIntent: .todayRelief,
                    firstExtractedData: nil,
                    shouldStreamChat: false,
                    analysisContext: nil,
                    flexibleQueryResult: nil,
                    intentCallLog: intentLog,
                    actionParserCallLog: nil
                )
            }
            do {
                let sessionContext = await HoloTodayReliefSessionFactory.makeContext(situation: text)
                let coordinator = HoloTodayReliefCoordinator.makeDefault()
                let outcome = try await coordinator.generate(
                    situation: text,
                    clarificationAnswer: nil,
                    context: sessionContext
                )
                switch outcome {
                case .proposal(let candidate):
                    var result = ConversationProcessResult(
                        finalText: "",
                        parsedBatch: parseBatch,
                        executionBatch: nil,
                        firstIntent: .todayRelief,
                        firstExtractedData: nil,
                        shouldStreamChat: false,
                        analysisContext: nil,
                        flexibleQueryResult: nil,
                        intentCallLog: intentLog,
                        actionParserCallLog: nil
                    )
                    result.todayReliefCandidate = candidate
                    return result
                case .clarification(let question, let answers):
                    let suggestion = answers.prefix(2).joined(separator: " / ")
                    return ConversationProcessResult(
                        finalText: suggestion.isEmpty ? question : question + "\n（" + suggestion + "）",
                        parsedBatch: parseBatch,
                        executionBatch: nil,
                        firstIntent: .todayRelief,
                        firstExtractedData: nil,
                        shouldStreamChat: false,
                        analysisContext: nil,
                        flexibleQueryResult: nil,
                        intentCallLog: intentLog,
                        actionParserCallLog: nil
                    )
                case .cannotHelp(let message):
                    return ConversationProcessResult(
                        finalText: message,
                        parsedBatch: parseBatch,
                        executionBatch: nil,
                        firstIntent: .todayRelief,
                        firstExtractedData: nil,
                        shouldStreamChat: false,
                        analysisContext: nil,
                        flexibleQueryResult: nil,
                        intentCallLog: intentLog,
                        actionParserCallLog: nil
                    )
                }
            } catch {
                logger.error("今天减负生成失败，显式降级手动：\(error.localizedDescription)")
                return ConversationProcessResult(
                    finalText: String(localized: "这次没能自动整理今天的安排（网络或服务暂不可用）。你可以打开「今天」页点「帮我理一理」手动挑，稍后再试。"),
                    parsedBatch: parseBatch,
                    executionBatch: nil,
                    firstIntent: .todayRelief,
                    firstExtractedData: nil,
                    shouldStreamChat: false,
                    analysisContext: nil,
                    flexibleQueryResult: nil,
                    intentCallLog: intentLog,
                    actionParserCallLog: nil
                )
            }
        }

        // 纯查询
        if parseBatch.mode == .query, parseBatch.items.count == 1 {
            return ConversationProcessResult(
                finalText: "",
                parsedBatch: parseBatch,
                executionBatch: nil,
                firstIntent: parseBatch.first?.intent,
                firstExtractedData: parseBatch.first?.extractedData,
                shouldStreamChat: true,
                analysisContext: nil,
                flexibleQueryResult: nil,
                intentCallLog: intentLog,
                actionParserCallLog: nil
            )
        }

        // 混合 query + action
        let hasQuery = parseBatch.items.contains { $0.intent.isQuery }
        let hasAction = parseBatch.items.contains { !$0.intent.isQuery && $0.intent != .unknown }
        if hasQuery && hasAction {
            return ConversationProcessResult(
                finalText: "当前版本暂不支持把查询和执行操作混在一句话里，请拆成两句发送。",
                parsedBatch: parseBatch,
                executionBatch: nil,
                firstIntent: parseBatch.first?.intent,
                firstExtractedData: parseBatch.first?.extractedData,
                shouldStreamChat: false,
                analysisContext: nil,
                flexibleQueryResult: nil,
                intentCallLog: intentLog,
                actionParserCallLog: nil
            )
        }

        // 低置信度检查
        let hasLowConfidence = parseBatch.items.contains {
            !$0.isHighConfidence && !$0.intent.isQuery && !AIQuantityInput.accepts($0.intent)
        }
        if hasLowConfidence {
            return ConversationProcessResult(
                finalText: "我不太确定你想要做什么，可以再描述得清楚一些吗？",
                parsedBatch: parseBatch,
                executionBatch: nil,
                firstIntent: parseBatch.first?.intent,
                firstExtractedData: parseBatch.first?.extractedData,
                shouldStreamChat: false,
                analysisContext: nil,
                flexibleQueryResult: nil,
                intentCallLog: intentLog,
                actionParserCallLog: nil
            )
        }

        // 执行前校验
        let validationResult = AIParseBatchValidator.validate(batch: parseBatch)
        if !validationResult.isValid {
            for issue in validationResult.issues {
                logger.info("校验问题 [item \(issue.itemIndex)] \(issue.code.rawValue): \(issue.message)")
            }
        }

        // 顺序执行每个动作
        var executionItems: [AIExecutionItem] = []
        var actionParserLog: LLMCallLog?
        var quantitySpans: [NSRange] = []

        // 同一句话识别出的多条待办：日期相容（都无日期或同一天）时是同一个场景，
        // 合并为一个主任务 + 子条目，避免拆成一堆碎片任务；日期各异保持独立。
        let taskGroupPlan = TaskGroupMergePlanner.mergePlan(
            for: parseBatch.items.map {
                TaskGroupMergePlanner.Candidate(isCreateTask: $0.intent == .createTask, extractedData: $0.extractedData)
            },
            originalText: text
        )

        for (itemIndex, item) in parseBatch.items.enumerated() {
            try Task.checkCancellation()

            var quantitySpan: NSRange?
            if AIQuantityInput.accepts(item.intent) {
                if !item.isHighConfidence {
                    executionItems.append(AIExecutionItem(
                        id: UUID().uuidString, parseItemId: item.id, intent: item.intent, status: .failed,
                        summaryText: String(localized: "这项\(item.intent.chatDisplayLabel)还需要核对，请单独补充。"),
                        renderData: nil, linkedEntityType: nil, linkedEntityId: nil, errorText: nil
                    ))
                    continue
                }
                if let evidence = AIQuantityInput.evidenceRange(in: text, data: item.extractedData) {
                    let span = NSRange(evidence, in: text)
                    if quantitySpans.contains(where: { NSIntersectionRange($0, span).length > 0 }) { continue }
                    quantitySpan = span
                }
            }

            // 删除任务必须经用户确认（删除是破坏性操作）：唯一命中时生成「删除确认卡」，
            // 无命中/多命中仍走 IntentRouter 的文本追问
            if item.intent == .deleteTask,
               let keyword = item.extractedData?["taskKeyword"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !keyword.isEmpty,
               let task = IntentRouter.shared.matchUniqueTaskForDeletion(keyword: keyword) {
                var renderData = item.extractedData ?? [:]
                renderData["confirmationStatus"] = "pending"
                renderData["pendingKind"] = "taskDelete"
                renderData["taskId"] = task.id.uuidString
                renderData["taskTitle"] = task.title
                executionItems.append(
                    AIExecutionItem(
                        id: UUID().uuidString,
                        parseItemId: item.id,
                        intent: item.intent,
                        status: .skipped,
                        summaryText: "我找到了要删除的任务「\(task.title)」，请确认",
                        renderData: renderData,
                        linkedEntityType: nil,
                        linkedEntityId: nil,
                        errorText: nil
                    )
                )
                continue
            }

            // 方案 A 交互收口（2026-12-31）：开启 ChatAgent 新通道时，本地快通道命中的简单记账/建待办
            // 与云端通道统一为「直接落库 + 实体票根」，不再弹出老版待确认卡，消除同一 HoloAI 内的交互割裂。
            let isLocalFastPathDirectWrite = HoloServerFeatureFlags.chatAgentV1 && item.routeSource == "local_fast_path"

            if item.intent == .createTask && !isLocalFastPathDirectWrite {
                // 合并组成员：由锚点项统一产出一张合并确认卡
                if let plan = taskGroupPlan, plan.memberIndices.contains(itemIndex), plan.anchorIndex != itemIndex {
                    continue
                }

                var renderData: [String: String]
                var pendingSummary: String
                if let plan = taskGroupPlan, plan.anchorIndex == itemIndex {
                    renderData = plan.plan.renderData
                    pendingSummary = "我识别到 \(plan.plan.memberCount) 项待办，已并为一个任务清单，请确认后创建"
                } else {
                    renderData = item.extractedData ?? [:]
                    pendingSummary = "我识别到一个待办，请确认后创建"
                }

                // 重复任务：触发 action parser 补充 repeat 字段
                if Self.looksLikeRepeatTask(text, data: renderData),
                   let actionResult = try? await callActionParser(
                       text: text,
                       data: renderData,
                       kind: .taskRepeat,
                       userContext: userContext,
                       provider: provider
                   ) {
                    actionParserLog = actionResult.log
                    // Step 3a: DEBUG 探针——只记录 key set，不记录 value
                    #if DEBUG
                    let taskParserKeys = actionResult.data.keys.sorted().joined(separator: ",")
                    logger.debug("Task action parser returned keys: \(taskParserKeys, privacy: .public)")
                    #endif
                    // Step 3b: 显式白名单合并——只允许 repeat* 字段
                    for (key, value) in actionResult.data where !value.isEmpty && Self.repeatParserKeys.contains(key) {
                        renderData[key] = value
                    }
                }

                renderData["confirmationStatus"] = "pending"
                renderData["pendingKind"] = "task"
                // 透传原话：确认执行（confirmPendingTask → route）无法拿到对话上下文，
                // 存进 renderData 让 IntentRouter 的原文兜底解析（漏填时间/日期时）仍然生效
                renderData["originalInput"] = text
                // 冲突提示的模糊时段：只建一个任务时，原话里的「下午」才能确定属于它（方案 §2.2）
                if taskGroupPlan == nil, parseBatch.items.filter({ $0.intent == .createTask }).count == 1 {
                    let window = TaskTimeWindow.detect(in: text)
                    if window != .unspecified {
                        renderData[TaskPendingDefaults.timeWindowKey] = String(window.rawValue)
                    }
                }
                executionItems.append(
                    AIExecutionItem(
                        id: UUID().uuidString,
                        parseItemId: item.id,
                        intent: item.intent,
                        status: .skipped,
                        summaryText: renderData["repeatEnabled"] == "true"
                            ? "我识别到一个重复提醒，请确认后创建"
                            : pendingSummary,
                        renderData: renderData.isEmpty ? nil : renderData,
                        linkedEntityType: nil,
                        linkedEntityId: nil,
                        errorText: nil
                    )
                )
                continue
            }

            if item.intent == .modifyTaskItems {
                var renderData = item.extractedData ?? [:]

                // taskId + 目标标题由客户端从「最近关联任务」确定性补全（AI 不出 id）。
                // 备忘单为空却输出 modify_task_items（LLM 失控）时降级提示，不进待确认流程。
                guard let recent = userContext.recentLinkedTask else {
                    executionItems.append(
                        AIExecutionItem(
                            id: UUID().uuidString,
                            parseItemId: item.id,
                            intent: item.intent,
                            status: .failed,
                            summaryText: "未找到最近的任务，请说明要修改哪个任务的条目",
                            renderData: renderData.isEmpty ? nil : renderData,
                            linkedEntityType: nil,
                            linkedEntityId: nil,
                            errorText: "recentLinkedTask 为空，无法补 taskId"
                        )
                    )
                    continue
                }

                renderData["taskId"] = recent.taskId.uuidString
                renderData["targetTaskTitle"] = recent.title
                renderData["confirmationStatus"] = "pending"
                renderData["pendingKind"] = "task_modify"
                executionItems.append(
                    AIExecutionItem(
                        id: UUID().uuidString,
                        parseItemId: item.id,
                        intent: item.intent,
                        status: .skipped,
                        summaryText: "我识别到要修改「\(recent.title)」的条目，请确认",
                        renderData: renderData.isEmpty ? nil : renderData,
                        linkedEntityType: nil,
                        linkedEntityId: nil,
                        errorText: nil
                    )
                )
                continue
            }

            if item.intent.isFinance && !isLocalFastPathDirectWrite {
                var renderData = item.extractedData ?? [:]

                // 分期记账：触发 action parser 补充 installment 字段
                if Self.looksLikeInstallment(text, data: item.extractedData),
                   let actionResult = try? await callActionParser(
                       text: text,
                       data: item.extractedData,
                       kind: .financeInstallment,
                       userContext: userContext,
                       provider: provider
                   ) {
                    actionParserLog = actionResult.log
                    // Step 3a: DEBUG 探针——只记录 key set，不记录 value
                    #if DEBUG
                    let financeParserKeys = actionResult.data.keys.sorted().joined(separator: ",")
                    logger.debug("Finance action parser returned keys: \(financeParserKeys, privacy: .public)")
                    #endif
                    // Step 3b: 显式白名单合并——只允许 installment* 字段
                    for (key, value) in actionResult.data where !value.isEmpty && Self.installmentParserKeys.contains(key) {
                        renderData[key] = value
                    }
                }

                // 预览分类匹配（不创建交易，仅获取真实分类名用于卡片展示）
                let txType: TransactionType = item.intent == .recordIncome ? .income : .expense
                if let preview = try? await intentRouter.previewCategoryMatch(
                    extractedData: item.extractedData,
                    type: txType
                ) {
                    if let primary = preview.primary {
                        renderData["primaryCategory"] = primary
                    }
                    if let sub = preview.sub {
                        renderData["subCategory"] = sub
                    }
                }

                // 账户候选预览匹配（不写库）：用户话中点名账户（如「用招商银行付的」）时，
                // 卡片显示将记入的账户；确认落账由 resolveWriteAccount 按同一匹配重算
                if let named = FinanceTransactionDraftResolver.matchAccount(
                    candidate: item.extractedData?["accountCandidate"]
                ) {
                    renderData["accountName"] = named.name
                }

                // 退款识别（iOS 侧识别，零后端依赖）：收入话术带退款语义时匹配候选原支出，
                // 命中则卡片携带关联候选；用户确认后由 IntentRouter 落成退款笔（统计冲减原分类）
                if item.intent == .recordIncome,
                   let amountStr = item.extractedData?["amount"],
                   let refundAmount = Decimal(string: amountStr),
                   Self.looksLikeRefund(text: text, data: item.extractedData),
                   let candidate = try? await FinanceRepository.shared.findRefundCandidates(
                       amount: refundAmount,
                       keyword: item.extractedData?["categoryCandidate"] ?? item.extractedData?["note"]
                   ).first {
                    renderData["refundCandidateTransactionId"] = candidate.id.uuidString
                    let candidateTitle = candidate.note?.isEmpty == false
                        ? candidate.note!
                        : (candidate.category?.name ?? "")
                    renderData["refundCandidateTitle"] = candidateTitle
                    renderData["refundCandidateAmount"] = candidate.formattedAmount
                    renderData["refundCandidateDate"] = Self.refundCandidateDateText(candidate.date)
                }

                renderData["confirmationStatus"] = "pending"
                renderData["pendingKind"] = "transaction"
                let summary: String
                if renderData["refundCandidateTransactionId"] != nil {
                    summary = "我识别到一笔退款，确认后关联原支出并自动冲减"
                } else if renderData["installmentEnabled"] == "true" {
                    let periods = renderData["installmentPeriods"] ?? "?"
                    summary = "我识别到一笔分期支出，分 \(periods) 期，请确认后记录"
                } else {
                    summary = item.intent == .recordExpense
                        ? "我识别到一笔支出，请确认后记录"
                        : "我识别到一笔收入，请确认后记录"
                }
                executionItems.append(
                    AIExecutionItem(
                        id: UUID().uuidString,
                        parseItemId: item.id,
                        intent: item.intent,
                        status: .skipped,
                        summaryText: summary,
                        renderData: renderData.isEmpty ? nil : renderData,
                        linkedEntityType: nil,
                        linkedEntityId: nil,
                        errorText: nil
                    )
                )
                continue
            }

            // 预算设置：金额写操作，经用户确认后生效（与记账同构的确认模式）
            if item.intent == .setBudget,
               let amountStr = item.extractedData?["amount"], !amountStr.isEmpty {
                var renderData = item.extractedData ?? [:]

                // 预览分类匹配（分类预算卡展示真实分类名，不创建任何数据）
                if renderData["categoryCandidate"] != nil,
                   let preview = try? await intentRouter.previewCategoryMatch(extractedData: item.extractedData, type: .expense) {
                    if let primary = preview.primary { renderData["primaryCategory"] = primary }
                    if let sub = preview.sub { renderData["subCategory"] = sub }
                }

                renderData["confirmationStatus"] = "pending"
                renderData["pendingKind"] = "budget"
                executionItems.append(
                    AIExecutionItem(
                        id: UUID().uuidString,
                        parseItemId: item.id,
                        intent: item.intent,
                        status: .skipped,
                        summaryText: renderData["categoryCandidate"] != nil
                            ? "我识别到一个分类预算设置，请确认后生效"
                            : "我识别到一个总预算设置，请确认后生效",
                        renderData: renderData.isEmpty ? nil : renderData,
                        linkedEntityType: nil,
                        linkedEntityId: nil,
                        errorText: nil
                    )
                )
                continue
            }

            // 纪念日创建：名称/日期经用户确认后落库（新建是新增数据，与建任务同构）
            if item.intent == .createAnniversary,
               let title = item.extractedData?["anniversaryTitle"], !title.isEmpty,
               let dateText = item.extractedData?["anniversaryDate"], !dateText.isEmpty {
                var renderData = item.extractedData ?? [:]
                renderData["confirmationStatus"] = "pending"
                renderData["pendingKind"] = "anniversary"
                executionItems.append(
                    AIExecutionItem(
                        id: UUID().uuidString,
                        parseItemId: item.id,
                        intent: item.intent,
                        status: .skipped,
                        summaryText: "我识别到一个纪念日，请确认后创建",
                        renderData: renderData,
                        linkedEntityType: nil,
                        linkedEntityId: nil,
                        errorText: nil
                    )
                )
                continue
            }

            // 目标歧义选择卡：goal 写操作命中多个活跃目标时不执行，
            // 发 N 选 1 卡；用户点选后 ChatViewModel 把 goalId 注入 renderData
            // 重放路由（matchGoal 第一级就是 goalId 精确匹配，天然闭环）
            if Self.isGoalWriteIntent(item.intent) {
                // log_metric_value 用户未指名目标时不弹卡（优先按习惯名匹配记录），
                // 指名（goalId/targetHint）且命中多个才需要选
                let goals = item.intent == .logMetricValue
                    ? IntentRouter.shared.ambiguousGoalCandidatesForMetricLog(from: item.extractedData)
                    : IntentRouter.shared.ambiguousGoalCandidates(from: item.extractedData)
                if let goals {
                    var renderData = item.extractedData ?? [:]
                    renderData["confirmationStatus"] = "pending"
                    renderData["pendingKind"] = "goalChoice"
                    renderData["goalChoiceCandidates"] = Self.encodeGoalChoiceCandidates(goals)
                    if item.intent == .logMetricValue { renderData["originalInput"] = text }
                    executionItems.append(
                        AIExecutionItem(
                            id: UUID().uuidString,
                            parseItemId: item.id,
                            intent: item.intent,
                            status: .skipped,
                            summaryText: "匹配到多个目标，请选择要\(Self.goalActionLabel(item.intent))的目标",
                            renderData: renderData.isEmpty ? nil : renderData,
                            linkedEntityType: nil,
                            linkedEntityId: nil,
                            errorText: nil
                        )
                    )
                    continue
                }
            }

            do {
                // 透传原始输入文本：LLM 偶尔漏填任务的时间/日期，
                // IntentRouter 会用 NLDateParser 对原文兜底解析
                let routeResult = try await intentRouter.route(item.asParsedResult, originalInput: text)
                if routeResult.status == .success, let quantitySpan { quantitySpans.append(quantitySpan) }
                let renderData = Self.buildRenderData(intent: item.intent, parsedData: item.extractedData, routeResult: routeResult)

                if routeResult.status == .success,
                   (Self.isGoalWriteIntent(item.intent) && item.intent != .logMetricValue) || item.intent == .toggleGoalVisibility {
                    GoalNotificationService.broadcastGoalDataChange()
                }

                logger.info("[多动作] item=\(item.id) intent=\(item.intent.rawValue) note=\(renderData?["note"] ?? "nil") candidate=\(renderData?["categoryCandidate"] ?? "nil") primary=\(renderData?["primaryCategory"] ?? "nil") sub=\(renderData?["subCategory"] ?? "nil")")

                executionItems.append(
                    AIExecutionItem(
                        id: UUID().uuidString,
                        parseItemId: item.id,
                        intent: item.intent,
                        status: routeResult.status,
                        summaryText: routeResult.text,
                        renderData: renderData,
                        linkedEntityType: routeResult.linkedEntity?.type.rawValue,
                        linkedEntityId: routeResult.linkedEntity?.id.uuidString,
                        errorText: nil
                    )
                )
            } catch {
                logger.error("动作执行失败: \(item.intent.rawValue) - \(error.localizedDescription)")
                executionItems.append(
                    AIExecutionItem(
                        id: UUID().uuidString,
                        parseItemId: item.id,
                        intent: item.intent,
                        status: .failed,
                        summaryText: String(localized: "\(item.intent.chatDisplayLabel)未完成"),
                        renderData: item.extractedData,
                        linkedEntityType: nil,
                        linkedEntityId: nil,
                        errorText: error.localizedDescription
                    )
                )
            }
        }

        let finalText = Self.buildFinalText(from: executionItems)
        let executionBatch = AIExecutionBatch(
            mode: executionItems.count > 1 ? .multiAction : .singleAction,
            items: executionItems,
            finalText: finalText
        )

        return ConversationProcessResult(
            finalText: finalText,
            parsedBatch: parseBatch,
            executionBatch: executionBatch,
            firstIntent: parseBatch.first?.intent,
            firstExtractedData: parseBatch.first?.extractedData,
            shouldStreamChat: false,
            analysisContext: nil,
            flexibleQueryResult: nil,
            intentCallLog: intentLog,
            actionParserCallLog: actionParserLog
        )
    }

    // MARK: - Private Helpers

    // MARK: goalChoice 选择卡

    /// goal 写操作意图：这些意图的目标匹配歧义走 goalChoice 选择卡（toggle_goal_visibility 仍走文本反问）
    private static func isGoalWriteIntent(_ intent: AIIntent) -> Bool {
        intent == .linkTaskToGoal || intent == .linkHabitToGoal || intent == .updateGoalField || intent == .logMetricValue
    }

    private static func goalActionLabel(_ intent: AIIntent) -> String {
        switch intent {
        case .linkTaskToGoal: return "关联任务"
        case .linkHabitToGoal: return "关联习惯"
        case .logMetricValue: return "记录数值"
        default: return "修改"
        }
    }

    private static func encodeGoalChoiceCandidates(_ goals: [Goal]) -> String? {
        let candidates = goals.map { GoalChoiceCandidate(goalId: $0.id.uuidString, title: $0.title) }
        guard let data = try? JSONEncoder().encode(candidates) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Parser 白名单——显式列出允许从 parser 结果写入 renderData 的字段

    /// finance_action_parser 允许覆盖的字段（与 defaultPrompts.json finance_action_parser 输出字段对齐）
    private static let installmentParserKeys: Set<String> = [
        "installmentEnabled", "installmentTotalAmount",
        "installmentPeriods", "installmentFeePerPeriod",
        "installmentFirstDueDate", "installmentSummary",
    ]

    /// task_action_parser 允许覆盖的字段（与 defaultPrompts.json task_action_parser 输出字段对齐）
    private static let repeatParserKeys: Set<String> = [
        "repeatEnabled", "repeatType", "repeatInterval",
        "repeatWeekdays", "repeatMonthDay", "repeatUntilDate", "repeatSummary",
    ]

    // MARK: Action Parser 触发判断

    private static func looksLikeInstallment(_ text: String, data: [String: String]?) -> Bool {
        if let data = data, data["installmentEnabled"] == "true" { return true }
        let patterns = ["分\\d+期", "分\\s*期", "分期", "分[二三四五六七八九十]+期"]
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    private static func looksLikeRepeatTask(_ text: String, data: [String: String]?) -> Bool {
        if let data = data, data["repeatEnabled"] == "true" { return true }
        let patterns = ["每隔", "每天", "每周[一二三四五六日天]", "每月\\d+号", "每周[一二三四五六日天]和"]
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    // MARK: 退款语义识别（iOS 侧，零后端依赖）

    /// 收入话术是否带退款语义（原话/分类候选/名称 任一命中即算）。
    /// 词表见 RefundSemantics（与手动「记一笔」退款引导共用）
    static func looksLikeRefund(text: String, data: [String: String]?) -> Bool {
        let haystacks = [text, data?["categoryCandidate"] ?? "", data?["note"] ?? ""]
        return haystacks.contains(where: RefundSemantics.matches)
    }

    /// 候选原交易的日期短文案（如「9月23日」），确认卡展示用
    static func refundCandidateDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("Mdd")
        return formatter.string(from: date)
    }

    private func callActionParser(
        text: String,
        data: [String: String]?,
        kind: AIActionParserKind,
        userContext: UserContext,
        provider: AIProvider
    ) async throws -> (data: [String: String], log: LLMCallLog?) {
        let batch = try await provider.parseActionInput(text, context: userContext, kind: kind)
        guard let data = batch.first?.extractedData else {
            throw APIError.serverError(batch.clarificationQuestion ?? "结构化执行解析没有返回有效字段")
        }
        return (data, provider.lastCallLog)
    }

    static func buildRenderData(
        intent: AIIntent, parsedData: [String: String]?,
        routeResult: IntentRouter.RouteResult
    ) -> [String: String]? {
        var data = parsedData ?? [:]

        if let entity = routeResult.linkedEntity {
            data["entityType"] = entity.type.rawValue
            data["entityId"] = entity.id.uuidString
        }
        if let txId = routeResult.transactionId {
            data["transactionId"] = txId.uuidString
            if let accountName = FinanceRepository.shared.findTransaction(by: txId)?.account?.name,
               !accountName.isEmpty {
                data["accountName"] = accountName
            }
        }
        if let taskId = routeResult.taskId {
            data["taskId"] = taskId.uuidString
        }
        if let taskTitle = routeResult.taskTitle, !taskTitle.isEmpty {
            data["title"] = taskTitle
        }
        if let taskDueDateText = routeResult.taskDueDateText, !taskDueDateText.isEmpty {
            data["dueDate"] = taskDueDateText
        }
        if let habitId = routeResult.habitId {
            data["habitId"] = habitId.uuidString
        }
        if let checkIn = routeResult.habitCheckIn {
            data["habitName"] = checkIn.name
            data["completed"] = String(checkIn.completed)
            data["recordedValue"] = checkIn.recordedValue
        }
        if intent == .recordWeight, let saved = routeResult.savedQuantity {
            data["weight"] = saved.numberText
            data["unit"] = saved.unit
        }
        if let pending = routeResult.pendingQuantity {
            data.merge(pending.renderData) { _, value in value }
        }
        if let thoughtId = routeResult.thoughtId {
            data["thoughtId"] = thoughtId.uuidString
        }
        if let taskQueryPayloadJSON = routeResult.taskQueryPayloadJSON {
            data["taskQueryPayload"] = taskQueryPayloadJSON
        }

        // 分类未匹配时，覆盖卡片显示为统一兜底分类，保留 categoryCandidate 供 UI 展示
        if routeResult.categoryUnmatched {
            data["primaryCategory"] = FinancePendingCategory.currentName
            data["subCategory"] = nil
        } else {
            // 匹配成功时，用 Core Data 真实科目名覆盖 LLM 可能缺失的值
            if let primary = routeResult.matchedPrimaryCategory {
                data["primaryCategory"] = primary
            }
            if let sub = routeResult.matchedSubCategory {
                data["subCategory"] = sub
            }
        }

        return data.isEmpty ? nil : data
    }

    static func buildFinalText(from items: [AIExecutionItem]) -> String {
        guard !items.isEmpty else { return "我没能识别出可执行操作，请拆开重试。" }
        if items.count == 1 { return items[0].summaryText }

        let lines = items.enumerated().map { index, item in
            let prefix = "\(index + 1). "
            if item.status == .failed, let errorText = item.errorText {
                return prefix + "\(item.summaryText)：\(errorText)"
            }
            return prefix + item.summaryText
        }

        // 话术与真实状态对齐：没执行完就不说「已处理」
        let failedCount = items.filter { $0.status == .failed }.count
        let pendingCount = items.filter { $0.status == .skipped && $0.renderData?["confirmationStatus"] != "cancelled" }.count
        let successCount = items.filter(\.didExecute).count
        var header: String
        if pendingCount == items.count, items.contains(where: { $0.renderData?["pendingKind"] == "quantity" }) {
            header = String(localized: "有 \(pendingCount) 项待补充或确认\n")
        } else if pendingCount == items.count {
            header = "识别到 \(items.count) 项待办，待你确认后创建：\n"
        } else if pendingCount > 0 {
            header = "已处理 \(successCount) 项，\(pendingCount) 项待你确认：\n"
        } else if successCount == 0 {
            header = "未完成这些操作：\n"
        } else {
            header = "已为你处理 \(successCount) 件事：\n"
        }
        var result = header + lines.joined(separator: "\n")
        if failedCount > 0 {
            result += "\n其中 \(failedCount) 项失败"
        }
        return result
    }

    // MARK: - Flexible Query

    private func handleFlexibleQuery(
        text: String,
        extractedData: [String: String]?,
        userContext: UserContext,
        provider: AIProvider,
        parseBatch: AIParseBatch,
        intentLog: LLMCallLog?
    ) async -> ConversationProcessResult {
        do {
            let plannerResult = try await FlexibleQueryPlanner(provider: provider)
                .plan(userQuestion: text, extractedData: extractedData, userContext: userContext)

            switch plannerResult.status {
            case .needsClarification:
                return ConversationProcessResult(
                    finalText: plannerResult.clarificationQuestion ?? "你能再说具体一些吗？",
                    parsedBatch: parseBatch,
                    executionBatch: nil,
                    firstIntent: .flexibleDataQuery,
                    firstExtractedData: extractedData,
                    shouldStreamChat: false,
                    analysisContext: nil,
                    flexibleQueryResult: nil,
                    intentCallLog: intentLog,
                    actionParserCallLog: nil
                )

            case .unsupported:
                return ConversationProcessResult(
                    finalText: "这个问题当前还不能基于本地数据查询，我可以帮你分析一段时间的消费趋势。",
                    parsedBatch: parseBatch,
                    executionBatch: nil,
                    firstIntent: .flexibleDataQuery,
                    firstExtractedData: extractedData,
                    shouldStreamChat: false,
                    analysisContext: nil,
                    flexibleQueryResult: nil,
                    intentCallLog: intentLog,
                    actionParserCallLog: nil
                )

            case .ready:
                guard let plan = plannerResult.plan else {
                    return ConversationProcessResult(
                        finalText: "抱歉，查询出了点问题。你可以换个方式问我。",
                        parsedBatch: parseBatch,
                        executionBatch: nil,
                        firstIntent: .flexibleDataQuery,
                        firstExtractedData: extractedData,
                        shouldStreamChat: false,
                        analysisContext: nil,
                        flexibleQueryResult: nil,
                        intentCallLog: intentLog,
                        actionParserCallLog: nil
                    )
                }

                let result = try await FlexibleQueryExecutor().execute(plan)
                let answer = FlexibleQueryAnswerBuilder().answer(result)

                return ConversationProcessResult(
                    finalText: answer,
                    parsedBatch: parseBatch,
                    executionBatch: nil,
                    firstIntent: .flexibleDataQuery,
                    firstExtractedData: extractedData,
                    shouldStreamChat: false,
                    analysisContext: nil,
                    flexibleQueryResult: result,
                    intentCallLog: intentLog,
                    actionParserCallLog: nil
                )
            }
        } catch {
            logger.error("FlexibleQuery 失败: \(error.localizedDescription)")
            return ConversationProcessResult(
                finalText: "抱歉，查询出了点问题。你可以换个方式问我，或者让我帮你分析一段时间的消费记录。",
                parsedBatch: parseBatch,
                executionBatch: nil,
                firstIntent: .flexibleDataQuery,
                firstExtractedData: extractedData,
                shouldStreamChat: false,
                analysisContext: nil,
                flexibleQueryResult: nil,
                intentCallLog: intentLog,
                actionParserCallLog: nil
            )
        }
    }
}
