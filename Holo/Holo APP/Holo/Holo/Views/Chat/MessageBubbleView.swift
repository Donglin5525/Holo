//
//  MessageBubbleView.swift
//  Holo
//
//  消息气泡视图
//  区分用户/AI 消息样式
//

import SwiftUI
import CoreData
import ImageIO

struct MessageBubbleView: View {
    let message: ChatMessageViewData
    let streamingText: String?
    /// 隔离的流式文本状态容器（非 nil 且消息处于流式态时，由叶子视图局部订阅刷新，避免整列表重绘）
    var streamingTextStore: ChatStreamingTextStore? = nil
    /// 流式期间的实时思考胶囊状态（方案 A）；非流式消息传 nil，自动读取持久化轨迹
    var activeThinkingTrace: ChatThinkingTrace? = nil
    let goalDraftForReview: GoalDraft?
    /// 草案卡只允许落在最新一条 AI 规划消息上：否则草案就绪期间（含恢复场景）
    /// 历史追问消息会全部渲染成草案卡
    var latestGoalPlanningAssistantMessageID: UUID? = nil
    /// 名头分组（iMessage/微信惯例）：连续 Holo 消息仅组首显示「Holo + AI」名头行，
    /// 由上层按相邻消息预计算传入；默认 true 保持独立渲染场景不变
    var showsAIHeader: Bool = true
    var onIntentTagTap: ((ChatMessageViewData) -> Void)? = nil
    var onCardTap: ((ChatMessageViewData, ChatCardData) -> Void)? = nil
    var onFlexibleQueryTransactionTap: ((UUID) -> Void)? = nil
    var onFlexibleQueryViewAllTap: ((FlexibleQueryChatCardData) -> Void)? = nil
    /// 财务查询卡：点击某笔打开原账单；「查看全部」按程序持有的明细 ID 全集打开
    var onOpenTransaction: ((UUID) -> Void)? = nil
    var onViewAllFinanceDetail: (([UUID], String) -> Void)? = nil
    /// Harness 2.0（P2）：按需证据抽屉右上角「重新核对」触发独立复查
    var onEvidenceRecheck: (() -> Void)? = nil
    var onViewLog: ((ChatMessageViewData) -> Void)? = nil
    var onCompactAnalysisTap: (() -> Void)? = nil
    var onAgentDeepAnalysisTap: (() -> Void)? = nil
    var onAgentScopeChange: ((AgentScopeChangePreset) -> Void)? = nil
    var onAgentResumePaused: (() -> Void)? = nil
    var onAgentStop: (() -> Void)? = nil
    var onPeriodReplayTap: ((ChatMessageViewData) -> Void)? = nil
    var onGoalDraftCardTap: (() -> Void)? = nil
    var onOpenMatter: ((UUID) -> Void)? = nil
    /// 方案卡单项「查看」已加入任务（跳任务详情）。
    var onOpenTask: ((UUID) -> Void)? = nil
    /// 通用任务查询卡：原地语音修改单条（非 nil）或锁定卡片内整组任务批量调整
    var onTaskQueryVoiceEdit: ((UUID?) -> Void)? = nil
    var onTaskQueryBatchVoiceEdit: (([UUID], String) -> Void)? = nil
    /// 通用任务查询卡：跳转任务页查看
    var onOpenTasksTab: (() -> Void)? = nil
    /// 开放式求助聊完后：仅最新一条 AI 回复展示「将要点写入对象」按钮
    var isLatestAssistantMessage: Bool = false
    var onTaskConsultWriteBack: ((ChatMessageViewData) -> Void)? = nil
    var onSavedGoalCardTap: ((UUID) -> Void)? = nil
    var onRetry: (() -> Void)? = nil
    /// 长按自己发出的用户气泡「重新编辑」（P0-3：回填输入框并聚焦，改完直接重发）
    var onEditUserMessage: ((ChatMessageViewData) -> Void)? = nil
    /// 额度耗尽卡片「了解 Holo Plus」点击，由上层导航到会员中心
    var onLearnPlus: (() -> Void)? = nil
    var onCardDelete: ((ChatMessageViewData, UUID, EntityCategory, String) -> Void)? = nil
    var onTaskConfirm: ((ChatMessageViewData, TaskCardData) -> Void)? = nil
    /// 任务卡片「取消」：取消待确认的创建/修改/删除
    var onTaskCancel: ((ChatMessageViewData, TaskCardData) -> Void)? = nil
    /// 任务卡片「补充条目」：锚定该任务继续对话修改条目
    var onTaskFollowUp: ((ChatMessageViewData, TaskCardData) -> Void)? = nil
    // 待确认任务卡设置行编辑入口（确认前就地改，写回 renderData）
    var onTaskEditDueDate: ((ChatMessageViewData, TaskCardData) -> Void)? = nil
    var onTaskEditReminders: ((ChatMessageViewData, TaskCardData) -> Void)? = nil
    var onTaskEditList: ((ChatMessageViewData, TaskCardData) -> Void)? = nil
    var onTaskEditContent: ((ChatMessageViewData, TaskCardData) -> Void)? = nil
    var onTaskConflictPatch: ((ChatMessageViewData, TaskCardData, [String: String]) -> Void)? = nil
    var onTransactionConfirm: ((ChatMessageViewData, TransactionCardData) -> Void)? = nil
    var onTransactionCancel: ((ChatMessageViewData, TransactionCardData) -> Void)? = nil
    var onTransactionModifyCategory: ((ChatMessageViewData, TransactionCardData) -> Void)? = nil
    var onBudgetConfirm: ((ChatMessageViewData, BudgetChatCardData) -> Void)? = nil
    /// 预算卡片「取消」：取消待确认的预算设置
    var onBudgetCancel: ((ChatMessageViewData, BudgetChatCardData) -> Void)? = nil
    var onAnniversaryConfirm: ((ChatMessageViewData, AnniversaryChatCardData) -> Void)? = nil
    /// 纪念日卡片「取消」：取消待确认的创建
    var onAnniversaryCancel: ((ChatMessageViewData, AnniversaryChatCardData) -> Void)? = nil
    /// goalChoice 选择卡：点选候选目标确认执行
    var onGoalChoiceSelect: ((ChatMessageViewData, GoalChoiceCardData, GoalChoiceCandidate) -> Void)? = nil
    /// goalChoice 选择卡取消：不执行动作
    var onGoalChoiceCancel: ((ChatMessageViewData, GoalChoiceCardData) -> Void)? = nil
    /// 举报 AI 生成内容（App Store Guideline 1.2），仅对 AI 消息生效。
    var onReport: ((ChatMessageViewData) -> Void)? = nil
    /// 周计划卡：快照按台账实时读取（provider 注入，避免逐条查库阻塞渲染）
    var lifePlanSnapshotProvider: ((ChatMessageViewData) -> LifePlanSnapshot?)? = nil
    var lifePlanUndoPlanID: UUID? = nil
    var onLifePlanOpenReview: ((LifePlanSnapshot) -> Void)? = nil
    var onLifePlanUndo: ((LifePlanSnapshot) -> Void)? = nil
    /// 规划运行卡停止按钮（实施方案 §6.3：取消具体 run，不是取消全局流式）。
    var onPlanningRunCancel: ((ChatMessageViewData) -> Void)? = nil
    /// 同轮多动作合并容器：批量确认 / 批量取消 / 取消单项 / 重新打开已取消草稿
    var onConfirmAllPending: ((ChatMessageViewData) -> Void)? = nil
    var onCancelAllPending: ((ChatMessageViewData) -> Void)? = nil
    var onReopenCancelled: ((ChatMessageViewData, String?) -> Void)? = nil

    private var displayText: String {
        streamingText ?? message.content
    }

    private var trimmedDisplayText: String {
        displayText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 本条带卡片的 AI 消息是否具备自由对话自然语言正文（应保留在卡片上方）：
    /// 自由对话通道（chatAgentV1）每条回复都会落库 thinkingTrace；
    /// 纯本地极速秒记（如随手输「午饭 25」）无 thinkingTrace，保持单卡最简不硬凑文字。
    private var hasConversationalLeadText: Bool {
        guard !isUser else { return false }
        guard !trimmedDisplayText.isEmpty else { return false }
        return message.thinkingTrace != nil || activeThinkingTrace != nil
    }

    /// 本条 AI 消息应展示的方案 A 思考与调用胶囊轨迹（实时态优先，历史消息读持久化快照）
    private var resolvedThinkingTrace: ChatThinkingTrace? {
        guard !isUser else { return nil }
        if let activeThinkingTrace {
            return activeThinkingTrace
        }
        if !message.isStreaming, let persisted = message.thinkingTrace, persisted.shouldDisplayWhenFinished {
            return persisted
        }
        return nil
    }

    /// 是否为目标计划草稿就绪消息（需要渲染为卡片而非气泡）
    private var isGoalDraftReady: Bool {
        !isUser
            && message.messageType == .goalPlanning
            && !message.isStreaming
            && goalDraftForReview != nil
            && message.id == latestGoalPlanningAssistantMessageID
    }

    /// 目标规划会话消息标识：这些气泡由规划流程消费/产出，须与普通聊天区分——
    /// 此前规划回复伪装成普通聊天气泡，用户把规划追问误读成分析反问（2026-09-19）。
    /// 草稿卡/已存卡本身形态已区分，不重复挂标。
    private var showsPlanningBadge: Bool {
        message.messageType == .goalPlanning
            && !isGoalDraftReady
            && message.savedGoalCard == nil
    }

    private var planningBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "target")
                .font(.system(size: 8.5, weight: .bold))
            Text("目标规划")
                .font(.system(size: 9.5, weight: .bold))
        }
        .foregroundColor(.holoPrimary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Color.holoPrimary.opacity(0.08), in: Capsule())
        .overlay(Capsule().stroke(Color.holoPrimary.opacity(0.2), lineWidth: 0.8))
    }

    /// 报告追问胶囊（2026-11-01 追问链路原型）：这条消息是从某份报告发起的追问时，
    /// 气泡上方交代锚定的根报告提问——追问消息与普通聊天一眼可辨。
    @ViewBuilder
    private var continuationBadge: some View {
        if let rootQuestion = message.continuationRootQuestion {
            HStack(spacing: 3) {
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(.system(size: 8.5, weight: .bold))
                Text(String(localized: "就报告「\(rootQuestion)」追问"))
                    .font(.system(size: 9.5, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundColor(Color.holoFollowUpTint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.holoFollowUpTint.opacity(0.10), in: Capsule())
            .overlay(Capsule().stroke(Color.holoFollowUpTint.opacity(0.25), lineWidth: 0.8))
            .accessibilityLabel(String(localized: "报告追问：锚定报告「\(rootQuestion)」"))
        }
    }

    private var isUser: Bool {
        message.role == "user"
    }

    /// 截图识别无附言时的占位内容；已有缩略图时不再重复渲染文字气泡
    private var isImageOnlyCaption: Bool {
        message.content == String(localized: "[图片]")
    }

    var body: some View {
        Group {
            if isUser {
                HStack(alignment: .top, spacing: 8) {
                    Spacer(minLength: 60)
                    // 截图识别消息：缩略图按确定性路径探测（拍板 5），
                    // 图 + 无附言时不再渲染「[图片]」占位气泡
                    VStack(alignment: .trailing, spacing: 8) {
                        if showsPlanningBadge {
                            planningBadge
                        }
                        continuationBadge
                        let thumbURLs = VisionImageStore.thumbnailURLs(for: message.id)
                        if !thumbURLs.isEmpty {
                            ChatCompactVisionStrip(urls: thumbURLs)
                            if !isImageOnlyCaption && message.content != String(localized: "[图片 ×\(thumbURLs.count)]") {
                                messageContent
                            }
                        } else {
                            messageContent
                        }
                    }
                    userAvatar
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if showsAIHeader {
                        aiHeader
                    }
                    if showsPlanningBadge {
                        planningBadge
                    }
                    messageContent
                    if !message.isStreaming,
                       let evidence = HarnessEvidencePayload.decode(
                        from: message.extractedDataDictionary?[HarnessEvidencePayload.extractedDataKey]
                       ) {
                        HarnessEvidenceTriggerRow(
                            payload: evidence,
                            onViewAllFinance: { idStrings, scopeText in
                                let uuids = idStrings.compactMap(UUID.init(uuidString:))
                                if !uuids.isEmpty {
                                    onViewAllFinanceDetail?(uuids, scopeText)
                                }
                            },
                            onOpenTransaction: onOpenTransaction,
                            onRecheck: onEvidenceRecheck
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .contextMenu {
            // 长按用户气泡：重新编辑并重发（P0-3）
            if isUser,
               let onEditUserMessage,
               !displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    HapticManager.light()
                    onEditUserMessage(message)
                } label: {
                    Label("重新编辑", systemImage: "pencil")
                }
            }
            // 复制全文（替代逐段 .textSelection(.enabled)，消除百余个文本手势与滑动争抢）
            if !displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = displayText
                    #else
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(displayText, forType: .string)
                    #endif
                    HapticManager.light()
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }
            }
            // 删除记录（仅有关联实体且未删除的卡片消息；多卡消息逐张列出）
            if !isUser {
                ForEach(deletableCards, id: \.entityId) { info in
                    Button(role: .destructive) {
                        onCardDelete?(message, info.entityId, info.category, info.description)
                    } label: {
                        Label("删除\(info.description)", systemImage: "trash")
                    }
                }
            }
            // 举报 AI 生成内容（App Store Guideline 1.2）：对所有 AI 消息开放。
            if !isUser {
                Button {
                    onReport?(message)
                } label: {
                    Label("举报", systemImage: "exclamationmark.bubble")
                }
            }
            #if DEBUG || INTERNAL_DIAGNOSTICS
            // 完整日志仅在内部构建中开放，并继续校验后端身份，不属于 Plus 权益。
            if !isUser,
               HoloInternalAccessService.shared.canViewAILogs,
               HoloInternalLogService.shared.hasLog(for: message.id) {
                Button {
                    onViewLog?(message)
                } label: {
                    Label("查看日志", systemImage: "doc.text.magnifyingglass")
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private var messageContent: some View {
        let analysisCardsData = message.analysisCards
        let hasAnalysisCards = !analysisCardsData.isEmpty
        let cards = message.executionCards
        let hasCards = !cards.isEmpty
        let singleCard = message.singleCard
        let flexibleQueryCard = message.flexibleQueryCard

        VStack(alignment: isUser ? .trailing : .leading, spacing: 8) {
            // 渲染优先级：用户已停止 > 额度耗尽提示 > 已保存目标卡片 > 目标计划卡片 > 周期回放 > 分析卡片 > 批处理卡片 > 单卡片 > 通用文字。
            // 用户已停止的消息统一走纯文本气泡（显示「已停止生成」），
            // 不再残留 Agent 分析卡 / loading 态。
            if message.messageType == .userCancelled {
                VStack(alignment: .leading, spacing: 6) {
                    bubbleContent
                    if let onRetry {
                        Button {
                            HapticManager.light()
                            onRetry()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 12, weight: .medium))
                                Text(String(localized: "重试"))
                                    .font(.system(size: 13, weight: .medium))
                            }
                            .foregroundColor(.holoToolText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "重试上一条消息"))
                    }
                }
            } else if message.isQuotaExhausted {
                QuotaExhaustedChatCard(message: message.content, onLearnPlus: onLearnPlus)
            } else if let savedGoalCard = message.savedGoalCard {
                if !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    bubbleContent
                }
                GoalSavedChatCard(data: savedGoalCard) {
                    onSavedGoalCardTap?(savedGoalCard.goalId)
                }
            } else if isGoalDraftReady {
                if !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    bubbleContent
                }
                if let draft = goalDraftForReview {
                    GoalDraftReadyChatCard(draft: draft) {
                        onGoalDraftCardTap?()
                    }
                }
            } else if message.messageType == .periodReplay {
                if message.insightResult != nil || message.isStreaming || message.periodReplayJob != nil {
                    PeriodReplayChatCard(
                        message: message,
                        mode: .compact,
                        onOpenReader: {
                            onPeriodReplayTap?(message)
                        }
                    )
                } else {
                    bubbleContent
                }
            } else if message.messageType == .lifePlan {
                if let snapshot = lifePlanSnapshotProvider?(message) {
                    LifePlanChatCard(
                        snapshot: snapshot,
                        canUndo: lifePlanUndoPlanID == snapshot.id,
                        onOpenReview: { onLifePlanOpenReview?(snapshot) },
                        onUndo: { onLifePlanUndo?(snapshot) }
                    )
                } else {
                    bubbleContent
                }
            } else if message.messageType == .todayRelief {
                // 「今天减负」候选卡：同一候选/回执；过期只允许重新整理（R45）
                if let json = message.todayReliefJSON,
                   let envelope = TodayReliefCardEnvelope.decode(json) {
                    TodayReliefChatCard(envelope: envelope)
                } else {
                    bubbleContent
                }
            } else if message.messageType == .contextPlan {
                if message.contextPlanJSON != nil {
                    ContextPlanChatCard(
                        draftJSON: message.contextPlanJSON,
                        messageID: message.id,
                        userMessageID: message.parentMessageId,
                        receipts: ContextPlanUserDefaultsReceipts(),
                        onCreateTasks: { creations in
                            // 结构化映射直接建任务（§10：不把计划重新丢回意图识别模型）。
                            // 逐条真实创建、逐条回报回执（§8.1：不再按数量合并主任务）。
                            let repo = TodoRepository.shared
                            var receipts: [String: HoloContextPlanCreationReceipt] = [:]

                            // 多条目落卡按方案主题归清单（匹配已有优先，未命中自动创建），
                            // 不让一整个场景的准备任务散在「全部」；归组失败不阻断建任务。
                            // 单条落卡主题性弱，保持默认位置。
                            var planList: TodoList?
                            let planSummary = Self.contextPlanGoalSummary(of: message)
                            if creations.count >= 2, let planSummary,
                               let outcome = try? repo.matchOrCreateList(
                                   named: TaskGroupMergePlanner.mergedGroupTitle(from: planSummary)
                               ) {
                                planList = outcome.list
                            }

                            for creation in creations {
                                do {
                                    let task = try repo.createContextPlanTask(
                                        creation: creation,
                                        sourceMessageID: message.id
                                    )
                                    // 创建后若清单归属为空则补挂方案清单（幂等创建返回既有任务时也一样）。
                                    if let planList, task.list == nil {
                                        task.list = planList
                                        try? repo.context.save()
                                    }
                                    receipts[creation.idempotencyKey] = .success(taskID: task.id.uuidString)
                                } catch {
                                    receipts[creation.idempotencyKey] = .failure(
                                        error.localizedDescription
                                    )
                                }
                            }

                            // 创建后即时补链（§8.3）：该方案卡已激活 Matter 时，把新任务链进去。
                            // 失败不回滚任务——激活补链通道会按 V2 回执兜底。
                            if HoloMatterRolloutPolicy.storageEnabled {
                                let linkedTaskIDs = receipts.values
                                    .filter(\.succeeded)
                                    .compactMap { $0.taskID.flatMap(UUID.init(uuidString:)) }
                                if !linkedTaskIDs.isEmpty {
                                    Task {
                                        await HoloMatterLinkingCoordinator.linkCreatedTasks(
                                            contextPlanMessageID: message.id,
                                            taskIDs: linkedTaskIDs
                                        )
                                    }
                                }
                            }
                            return receipts
                        },
                        taskExists: { taskID in
                            TodoRepository.shared.findTask(by: taskID) != nil
                        },
                        onOpenTask: { taskID in
                            onOpenTask?(taskID)
                        },
                        onOpenMatter: { matterID in
                            onOpenMatter?(matterID)
                        }
                    )
                } else if let runEnvelope = message.contextPlanRunJSON.flatMap(HoloContextPlanRunController.decode(_:)),
                        runEnvelope.stage == .draftReady,
                        let launched = MatterPlanQuery.restoreLaunchSummary(
                            contextPlanMessageID: message.id,
                            repository: .shared
                        ) {
                    // V2 孤儿恢复（云异步已知病：信封已就绪、方案 JSON 未随落）：
                    // Matter 已启动时按 origin link 恢复成功回执，不给没有出口的「已就绪」卡。
                    MatterPlanLaunchedReceiptCard(
                        matterID: launched.matterID,
                        matterTitle: launched.matterTitle,
                        stepCount: launched.stepCount,
                        nextActionTitle: launched.nextAction?.title,
                        onOpenMatter: { matterID in
                            onOpenMatter?(matterID)
                        }
                    )
                } else if let runEnvelope = message.contextPlanRunJSON.flatMap(HoloContextPlanRunController.decode(_:)) {
                    // 运行态卡（§6.2）：草案未落时按持久化 run 信封渲染真实阶段；
                    // 退出重进/冷启动读同一信封，不再是空白消息或三个点。
                    ContextPlanRunStatusView(
                        envelope: runEnvelope,
                        failureMessage: runEnvelope.stage == .failed ? message.content : nil,
                        onStop: runEnvelope.stage.isTerminal ? nil : { onPlanningRunCancel?(message) }
                    )
                } else {
                    bubbleContent
                }
            } else if message.isQueryAnalysis {
                if message.agentResult != nil || (message.isStreaming && message.analysisContext == nil) {
                    AgentDeepAnalysisCard(message: message) {
                        onAgentDeepAnalysisTap?()
                    } onScopeChange: { preset in
                        onAgentScopeChange?(preset)
                    } onResumePaused: {
                        onAgentResumePaused?()
                    } onStop: {
                        onAgentStop?()
                    } onRetry: {
                        onRetry?()
                    }
                } else if message.analysisContext != nil {
                    AnalysisCompactChatCard(message: message) {
                        onCompactAnalysisTap?()
                    }
                } else {
                    bubbleContent
                }
            } else if hasAnalysisCards {
                VStack(alignment: .leading, spacing: 12) {
                    if !trimmedDisplayText.isEmpty {
                        bubbleContent
                    }
                    ForEach(Array(analysisCardsData.enumerated()), id: \.offset) { _, card in
                        cardView(for: card)
                            .transition(.opacity)
                    }
                }
            } else if let flexibleQueryCard {
                VStack(alignment: .leading, spacing: 10) {
                    if let trace = message.agentExecutionTrace, trace.kind == .quickQuery {
                        AgentExecutionTrailView(trace: trace)
                    }
                    if !trimmedDisplayText.isEmpty {
                        bubbleContent
                    }
                    cardView(for: flexibleQueryCard)
                        .transition(.opacity)
                }
            } else if hasCards {
                if cards.count + message.executionTextItems.count > 1 {
                    if hasConversationalLeadText {
                        VStack(alignment: .leading, spacing: 10) {
                            bubbleContent
                            multiCardView(
                                cards: cards,
                                textItems: message.executionTextItems,
                                showSummaryHeader: false
                            )
                            .transition(.opacity)
                        }
                    } else {
                        multiCardView(
                            cards: cards,
                            textItems: message.executionTextItems,
                            showSummaryHeader: true
                        )
                    }
                } else if hasConversationalLeadText {
                    VStack(alignment: .leading, spacing: 10) {
                        bubbleContent
                        cardView(for: cards[0])
                            .transition(.opacity)
                    }
                } else {
                    cardView(for: cards[0])
                }
            } else if let card = singleCard {
                if case .taskQuery = card {
                    // 自由对话 + V2 纸面查询卡并存：先说人话（顶部思考胶囊 + 自然总结），再递卡片，永不吞字/顶飞文字
                    VStack(alignment: .leading, spacing: 10) {
                        if !trimmedDisplayText.isEmpty {
                            bubbleContent
                            cardView(for: card, showTaskQueryLeadCaption: false)
                                .transition(.opacity)
                        } else {
                            if let trace = resolvedThinkingTrace {
                                ChatThinkingCapsuleView(trace: trace)
                            }
                            cardView(for: card, showTaskQueryLeadCaption: true)
                                .transition(.opacity)
                        }
                    }
                } else if hasConversationalLeadText {
                    VStack(alignment: .leading, spacing: 10) {
                        bubbleContent
                        cardView(for: card)
                            .transition(.opacity)
                    }
                } else {
                    cardView(for: card)
                }
            } else {
                bubbleContent
            }

            // HoloAI 第 1、2 批全模块交互卡片（专注控制卡 / 极简纸面回执条 / 红灯高危确认卡）
            if !isUser && !message.isStreaming {
                chatAgentInteractiveCardsSection
            }

            // 意图标签只服务于可跳转结果；普通对话、未知意图和草案卡消息不增加视觉噪声。
            if let intent = message.intent,
               let intentValue = AIIntent(rawValue: intent),
               intentValue != .unknown,
               message.messageType != .contextPlan,
               !isUser,
               !hasCards,
               singleCard == nil,
               flexibleQueryCard == nil,
               !hasAnalysisCards,
               !message.isQueryAnalysis,
               (message.executionBatch?.items.contains(where: \.didExecute) ?? true) {
                intentTag(intent)
            }
        }
        // v2：AI 消息宽屏限宽（约 640pt），修复长段落一行拉满 720/通铺宽导致的阅读行长失控
        .frame(maxWidth: bubbleMaxWidth, alignment: isUser ? .trailing : .leading)
        .animation(
            reduceMotion ? nil : .easeOut(duration: 0.2),
            value: hasCards || singleCard != nil || flexibleQueryCard != nil || hasAnalysisCards
        )
    }

    /// 气泡最大宽度：用户气泡不设限（贴右）；AI 气泡手机保持原 .infinity 满行、
    /// 宽屏限 640pt 保护阅读行长
    @Environment(\.holoContentWidth) private var bubbleWindowWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var bubbleMaxWidth: CGFloat? {
        if isUser { return nil }
        return HoloAdaptiveLayout.isExpandedWidth(bubbleWindowWidth) ? 640 : .infinity
    }

    // MARK: - Avatars

    /// 删除菜单候选：按卡片粒度列出（多卡消息每张卡各带自己的实体 ID），
    /// 避免旧行为「只取第一个可删除实体」在多卡时删错对象
    private var deletableCards: [(category: EntityCategory, entityId: UUID, description: String)] {
        let allCards = message.executionCards.isEmpty ? (message.singleCard.map { [$0] } ?? []) : message.executionCards

        var result: [(EntityCategory, UUID, String)] = []
        for card in allCards {
            switch card {
            case .transaction(let data):
                if let id = data.entityID.flatMap(UUID.init(uuidString:))
                    ?? message.resolveLinkedEntityId(for: .finance),
                    !message.isEntityDeleted(for: .finance) {
                    result.append((.finance, id, "\(data.displayTitle) ¥\(data.amount)"))
                }
            case .task(let data):
                if let id = data.taskId ?? message.resolveLinkedEntityId(for: .task),
                    !message.isEntityDeleted(for: .task) {
                    result.append((.task, id, String(localized: "任务「\(data.title)」")))
                }
            default:
                break
            }
        }
        return result
    }

    private var aiAvatar: some View {
        Circle()
            .fill(Color.holoToolAI.opacity(0.15))
            .frame(width: 32, height: 32)
            .overlay {
                Image(systemName: "smallcircle.filled.circle")
                    .font(.system(size: 14))
                    .foregroundColor(.holoToolAI)
            }
    }

    private var aiHeader: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.holoToolAI)
                .frame(width: 6, height: 6)

            Text("Holo")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.holoToolText)

            Text("AI")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color.holoToolAI)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .overlay {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                }

            Spacer(minLength: 0)
        }
        .frame(height: 22)
        .padding(.leading, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Holo，AI 生成"))
    }

    private var parsedFocusCardPayload: ChatAgentFocusCardPayload? {
        ChatAgentFocusCardPayload.decode(from: message.extractedDataDictionary?[ChatAgentInteractiveCardKeys.focusCard])
    }

    private var parsedActionReceiptPayloads: [ChatAgentActionReceiptPayload] {
        ChatAgentActionReceiptPayload.decodeList(from: message.extractedDataDictionary?[ChatAgentInteractiveCardKeys.actionReceipts])
    }

    private var parsedDangerConfirmPayload: ChatAgentDangerConfirmPayload? {
        ChatAgentDangerConfirmPayload.decode(from: message.extractedDataDictionary?[ChatAgentInteractiveCardKeys.dangerConfirm])
    }

    @ViewBuilder
    private var chatAgentInteractiveCardsSection: some View {
        if let focusPayload = parsedFocusCardPayload {
            FocusControlChatCard(payload: focusPayload)
                .padding(.top, 4)
        }
        if !parsedActionReceiptPayloads.isEmpty {
            ChatActionReceiptListView(receipts: parsedActionReceiptPayloads)
                .padding(.top, 4)
        }
        if let dangerPayload = parsedDangerConfirmPayload {
            ChatDangerConfirmCard(messageId: message.id, payload: dangerPayload)
                .padding(.top, 4)
        }
    }

    private var userAvatar: some View {
        UserAvatarView(size: 32)
    }

    // MARK: - Bubble Content

    @ViewBuilder
    private var bubbleContent: some View {
        bubbleContentView(includeThinkingCapsule: true)
    }

    @ViewBuilder
    private func bubbleContentView(includeThinkingCapsule: Bool) -> some View {
        if isUser {
            // 2026-11-07 东林拍板「舒展」：行距 +4 拉开、内边距加宽，治长问题字墙感（密密麻麻）
            StreamingTextView(
                text: displayText,
                isStreaming: message.isStreaming && streamingText != nil,
                lineSpacing: 4
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.holoDivider.opacity(0.5))
            .clipShape(BubbleShape(isUser: true))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                // 方案 A 暖纸嵌槽思考与记忆/数据调用胶囊（替代纯文字状态提示与底部旧记忆署名行）
                if includeThinkingCapsule, let trace = resolvedThinkingTrace {
                    ChatThinkingCapsuleView(trace: trace)
                }

                if message.isStreaming, let streamingTextStore {
                    LiveStreamingAssistantTextView(
                        store: streamingTextStore,
                        isError: message.isError,
                        hasThinkingTrace: resolvedThinkingTrace != nil,
                        includeThinkingCapsule: includeThinkingCapsule,
                        onRetry: onRetry
                    )
                } else {
                    let hasVisibleText = !displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if hasVisibleText || !includeThinkingCapsule || resolvedThinkingTrace == nil {
                        AIReadableResponseView(
                            text: displayText,
                            isStreaming: message.isStreaming && streamingText != nil,
                            isError: message.isError,
                            onRetry: onRetry
                        )
                    }
                }

                // 开放式求助聊完后：仅在最新一条 AI 回复下轻轻浮出「将要点写入对象」按钮，不污染历史气泡
                if isLatestAssistantMessage,
                   !message.isStreaming,
                   !message.isError,
                   !displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let onWriteBack = onTaskConsultWriteBack,
                   let consult = DeepLinkState.shared.pendingTaskConsult {
                    Button {
                        HapticManager.selection()
                        onWriteBack(message)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.pencil")
                                .holoIconSize(.xs, weight: .medium)
                            Text(String(localized: "将要点写入「\(consult.entityTitle)」"))
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Color.holoToolAction)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.holoToolAction.opacity(0.08))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
            }
        }
    }

    // MARK: - Card View

    /// 多卡片渲染：已落纸项无卡紧贴上方，待确认/失败项合并进同一个焦点纸笺
    @ViewBuilder
    private func multiCardView(
        cards: [ChatCardData],
        textItems: [AIExecutionItem],
        showSummaryHeader: Bool = true
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let hasGroupedActionable = cards.contains { ChatMultiActionGroupCard<EmptyView>.isGroupedPendingOrFailed($0) }
            if hasGroupedActionable {
                ChatMultiActionGroupCard(
                    cards: cards,
                    message: message,
                    onTapCard: { card in handleGroupedCardTap(card) },
                    onCancelCard: { card in handleGroupedCardCancel(card) },
                    onConfirmAll: { onConfirmAllPending?(message) },
                    onCancelAll: { onCancelAllPending?(message) },
                    settledRowBuilder: { card, isFirst in
                        cardView(for: card, showsTopDivider: isFirst)
                    }
                )
            } else {
                settledCardsView(cards: cards)
            }

            ForEach(textItems) { item in
                Text(item.summaryText)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, HoloSpacing.xs)
            }
        }
    }

    /// 已落库多卡渲染：同轮 >= 2 笔已入账交易自动合进同一张实体票根（底栏左账户右总计，零中点）
    @ViewBuilder
    private func settledCardsView(cards: [ChatCardData]) -> some View {
        let isDeletedFinance = message.isEntityDeleted(for: .finance)
        let confirmedTxs: [TransactionCardData] = cards.compactMap { card in
            guard case .transaction(let tx) = card,
                  !isDeletedFinance,
                  !tx.isCancelled,
                  !tx.requiresConfirmation,
                  !tx.isFailed else { return nil }
            return tx
        }
        let otherCards: [ChatCardData] = cards.filter { card in
            if case .transaction(let tx) = card,
               confirmedTxs.count >= 2,
               !isDeletedFinance,
               !tx.isCancelled,
               !tx.requiresConfirmation,
               !tx.isFailed {
                return false
            }
            return true
        }

        VStack(alignment: .leading, spacing: 6) {
            if confirmedTxs.count >= 2 {
                batchTransactionTicket(transactions: confirmedTxs)
            }
            ForEach(Array(otherCards.enumerated()), id: \.offset) { index, card in
                cardView(for: card, showsTopDivider: index == 0)
            }
        }
    }

    private func batchTransactionTicket(transactions: [TransactionCardData]) -> some View {
        let entries: [ChatTicketBatchTransactionCard.Entry] = transactions.enumerated().map { idx, tx in
            let glyph = TransactionChatCard.resolveTicketGlyph(for: tx)
            let title = (tx.note?.isEmpty == false) ? tx.note! : tx.displayTitle
            let rawCat = tx.singleCategoryName
            let catLabel = (rawCat != nil && rawCat != title) ? rawCat : nil
            return ChatTicketBatchTransactionCard.Entry(
                id: tx.itemID ?? tx.entityID ?? "\(idx)-\(title)-\(tx.amount)",
                data: tx,
                iconName: glyph.icon,
                iconTint: glyph.tint,
                title: title,
                categoryLabel: catLabel,
                formattedAmount: tx.formattedTicketAmount,
                isIncome: !tx.isExpense
            )
        }
        let accounts = Set(transactions.compactMap { $0.accountName?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let accountLabel: String? = {
            if accounts.count == 1 { return accounts.first }
            if accounts.count > 1 { return String(localized: "多账户") }
            return nil
        }()
        let totalDecimal = transactions.reduce(Decimal.zero) { partial, tx in
            let cleaned = tx.amount.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return partial + (Decimal(string: cleaned) ?? 0)
        }
        let isAllIncome = transactions.allSatisfy { !$0.isExpense }
        let totalFormatter = NumberFormatter()
        totalFormatter.numberStyle = .decimal
        totalFormatter.maximumFractionDigits = 2
        totalFormatter.minimumFractionDigits = 0
        totalFormatter.groupingSeparator = ","
        let totalText = totalFormatter.string(from: NSDecimalNumber(decimal: totalDecimal)) ?? "\(totalDecimal)"

        return ChatTicketBatchTransactionCard(
            entries: entries,
            accountLabel: accountLabel,
            totalAmountText: totalText,
            isAllIncome: isAllIncome,
            onTapEntry: { txData in
                onCardTap?(message, .transaction(txData))
            }
        )
    }

    private func handleGroupedCardTap(_ card: ChatCardData) {
        switch card {
        case .transaction(let txData):
            onTransactionModifyCategory?(message, txData)
        case .task(let taskData):
            onTaskEditContent?(message, taskData)
        case .budget(let budgetData):
            onBudgetConfirm?(message, budgetData)
        case .anniversary(let annData):
            onAnniversaryConfirm?(message, annData)
        default:
            onCardTap?(message, card)
        }
    }

    private func handleGroupedCardCancel(_ card: ChatCardData) {
        switch card {
        case .transaction(let txData):
            onTransactionCancel?(message, txData)
        case .task(let taskData):
            onTaskCancel?(message, taskData)
        case .budget(let budgetData):
            onBudgetCancel?(message, budgetData)
        case .anniversary(let annData):
            onAnniversaryCancel?(message, annData)
        default:
            break
        }
    }

    /// 根据卡片数据渲染对应领域的卡片视图
    @ViewBuilder
    private func cardView(for data: ChatCardData, showTaskQueryLeadCaption: Bool = true, showsTopDivider: Bool = true) -> some View {
        switch data {
        case .transaction(let txData):
            TransactionChatCard(
                data: txData,
                messageID: message.id,
                isDeleted: message.isEntityDeleted(for: .finance),
                showsTopDivider: showsTopDivider,
                onTap: {
                    onCardTap?(message, data)
                },
                onConfirm: {
                    onTransactionConfirm?(message, txData)
                },
                onCancel: {
                    onTransactionCancel?(message, txData)
                },
                onModifyCategory: {
                    onTransactionModifyCategory?(message, txData)
                },
                onReopen: {
                    onReopenCancelled?(message, txData.itemID)
                }
            )
        case .task(let taskData):
            TaskChatCard(
                data: taskData,
                isDeleted: message.isEntityDeleted(for: .task),
                showsTopDivider: showsTopDivider,
                onTap: {
                    onCardTap?(message, data)
                },
                onConfirm: {
                    onTaskConfirm?(message, taskData)
                },
                onCancel: {
                    onTaskCancel?(message, taskData)
                },
                onFollowUp: {
                    onTaskFollowUp?(message, taskData)
                },
                onEditDueDate: {
                    onTaskEditDueDate?(message, taskData)
                },
                onEditReminders: {
                    onTaskEditReminders?(message, taskData)
                },
                onEditList: {
                    onTaskEditList?(message, taskData)
                },
                onEditContent: {
                    onTaskEditContent?(message, taskData)
                },
                onConflictPatch: { patch in
                    onTaskConflictPatch?(message, taskData, patch)
                },
                onReopen: {
                    onReopenCancelled?(message, taskData.itemID)
                }
            )
        case .budget(let budgetData):
            BudgetChatCard(
                data: budgetData,
                showsTopDivider: showsTopDivider,
                onConfirm: {
                    onBudgetConfirm?(message, budgetData)
                },
                onCancel: {
                    onBudgetCancel?(message, budgetData)
                },
                onReopen: {
                    onReopenCancelled?(message, budgetData.itemID)
                }
            )
        case .anniversary(let anniversaryData):
            AnniversaryChatCard(
                data: anniversaryData,
                isDeleted: message.isEntityDeleted(for: .anniversary),
                showsTopDivider: showsTopDivider,
                onTap: {
                    onCardTap?(message, data)
                },
                onConfirm: {
                    onAnniversaryConfirm?(message, anniversaryData)
                },
                onCancel: {
                    onAnniversaryCancel?(message, anniversaryData)
                },
                onReopen: {
                    onReopenCancelled?(message, anniversaryData.itemID)
                }
            )
        case .habitCheckIn(let habitData):
            HabitCheckInChatCard(data: habitData, showsTopDivider: showsTopDivider)
        case .mood(let moodData):
            MoodChatCard(data: moodData)
        case .weight(let weightData):
            WeightChatCard(data: weightData, showsTopDivider: showsTopDivider)
        case .analysisSummary(let summaryData):
            AnalysisSummaryChatCard(data: summaryData)
        case .analysisTrend(let trendData):
            AnalysisTrendChatCard(data: trendData)
        case .analysisBreakdown(let breakdownData):
            AnalysisBreakdownChatCard(data: breakdownData)
        case .analysisComparison(let comparisonData):
            AnalysisComparisonChatCard(data: comparisonData)
        case .analysisHighlights(let highlightsData):
            AnalysisHighlightsChatCard(data: highlightsData)
        case .flexibleQuery(let queryData):
            FlexibleQueryChatCard(data: queryData) { transactionId in
                onFlexibleQueryTransactionTap?(transactionId)
            } onViewAllTap: {
                onFlexibleQueryViewAllTap?(queryData)
            }
        case .goalChoice(let choiceData):
            GoalChoiceChatCard(
                data: choiceData,
                onSelect: { candidate in
                    onGoalChoiceSelect?(message, choiceData, candidate)
                },
                onCancel: {
                    onGoalChoiceCancel?(message, choiceData)
                },
                onReopen: {
                    onReopenCancelled?(message, choiceData.itemID)
                }
            )
        case .taskQuery(let payload):
            TaskQueryChatCard(
                payload: payload,
                showLeadCaption: showTaskQueryLeadCaption,
                onToggleTask: { taskID in
                    if let task = TodoRepository.shared.findTask(by: taskID) {
                        _ = try? TodoRepository.shared.toggleTaskCompletion(task)
                    }
                },
                onOpenTaskDetail: { taskID in
                    onOpenTask?(taskID)
                },
                onVoiceEditTask: { taskID in
                    onTaskQueryVoiceEdit?(taskID)
                },
                onVoiceEditGroup: { taskIDs, label in
                    if !taskIDs.isEmpty, let batchHandler = onTaskQueryBatchVoiceEdit {
                        batchHandler(taskIDs, label)
                    } else {
                        onTaskQueryVoiceEdit?(nil)
                    }
                },
                onOpenTasksTab: {
                    onOpenTasksTab?()
                },
                onOpenTransaction: { transactionID in
                    onOpenTransaction?(transactionID)
                },
                onViewAllTransactions: { ids, scopeText in
                    onViewAllFinanceDetail?(ids, scopeText)
                }
            )
        }
    }

    // MARK: - Intent Tag

    private func intentTag(_ intentStr: String) -> some View {
        guard let intent = AIIntent(rawValue: intentStr) else {
            return AnyView(EmptyView())
        }
        let canTap: Bool
        if intent.isFinance {
            canTap = message.hasLinkedEntity(for: .finance)
        } else if intent.isTask {
            canTap = message.hasLinkedEntity(for: .task)
        } else if intent == .generateMemoryInsight {
            canTap = message.hasLinkedEntity(for: .memoryInsight)
        } else if intent == .createAnniversary || intent == .updateAnniversary {
            canTap = message.hasLinkedEntity(for: .anniversary)
        } else {
            canTap = false
        }

        // 无跳转目标的标签不渲染成按钮（避免「看起来能点、点了没反应」）
        let chip = HStack(spacing: 4) {
            Image(systemName: intentIcon(intent))
                .font(.system(size: 10))
            Text(intent.chatDisplayLabel)
                .font(.system(size: 11))
            if canTap {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
            }
        }
        .foregroundColor(.holoPrimary.opacity(canTap ? 1 : 0.65))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.holoPrimary.opacity(canTap ? 0.1 : 0.06))
        .cornerRadius(8)

        if canTap {
            return AnyView(
                Button {
                    onIntentTagTap?(message)
                } label: {
                    chip
                }
                .buttonStyle(.plain)
            )
        }
        return AnyView(chip)
    }

    private func intentIcon(_ intent: AIIntent) -> String {
        switch intent {
        case .recordExpense, .recordIncome: return "yensign.circle"
        case .setBudget: return "chart.pie"
        case .createTask: return "checklist"
        case .completeTask: return "checkmark.circle"
        case .updateTask: return "pencil.circle"
        case .deleteTask: return "trash.circle"
        case .recordMood: return "heart.circle"
        case .checkIn: return "flame.circle"
        case .createNote: return "note.text"
        case .createAnniversary, .updateAnniversary: return "calendar"
        case .queryTasks: return "list.bullet.circle"
        case .queryHabits: return "chart.bar.xaxis"
        case .recordWeight: return "scalemass"
        case .unknown: return "questionmark.circle"
        default: return "smallcircle.filled.circle"
        }
    }

}

// MARK: - Equatable（隔离流式刷新：message 不变时跳过 body 重算）

extension MessageBubbleView: Equatable {
    /// 只比较影响渲染外观的字段，闭包不参与比较（其 identity 在 ChatView 父视图中稳定）。
    static func == (lhs: MessageBubbleView, rhs: MessageBubbleView) -> Bool {
        lhs.message == rhs.message
            && lhs.streamingText == rhs.streamingText
            && lhs.streamingTextStore === rhs.streamingTextStore
            && lhs.activeThinkingTrace == rhs.activeThinkingTrace
            && lhs.goalDraftForReview == rhs.goalDraftForReview
            && lhs.showsAIHeader == rhs.showsAIHeader
            && lhs.isLatestAssistantMessage == rhs.isLatestAssistantMessage
    }
}

// MARK: - 方案卡辅助

extension MessageBubbleView {
    /// 从方案卡消息的草案 JSON 取 goalSummary（归清单主题；解析失败即 nil）。
    nonisolated static func contextPlanGoalSummary(of message: ChatMessageViewData) -> String? {
        guard let json = message.contextPlanJSON, let data = json.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(HoloContextPlanDraft.self, from: data))?.goalSummary
    }
}

// MARK: - Bubble Shape

struct BubbleShape: Shape {
    let isUser: Bool

    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 16
        let tailSize: CGFloat = 6

        var path = Path()

        if isUser {
            // 用户消息：右下角有小尾巴
            path.addRoundedRect(in: CGRect(x: 0, y: 0, width: rect.width - tailSize, height: rect.height), cornerSize: CGSize(width: radius, height: radius))
            path.addRoundedRect(in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height - tailSize), cornerSize: CGSize(width: radius, height: radius))
        } else {
            // AI 消息：左下角有小尾巴
            path.addRoundedRect(in: CGRect(x: tailSize, y: 0, width: rect.width - tailSize, height: rect.height), cornerSize: CGSize(width: radius, height: radius))
            path.addRoundedRect(in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height - tailSize), cornerSize: CGSize(width: radius, height: radius))
        }

        return path
    }
}

/// 截图识别消息的用户侧缩略图：一次性从本地文件加载，不参与流式重绘
struct VisionChatThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                #if canImport(UIKit)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                #else
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                #endif
            } else {
                Color.holoToolSurface
            }
        }
        .frame(width: 128, height: 170)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.holoToolTextSecondary.opacity(0.12), lineWidth: 1)
        )
        .task {
            // 显示窗口仅 128×170pt：按 3x 上限在后台线程用 ImageIO 降采样解码。
            // 存量压缩图长边 ≤2400，整图解码像素约是所需的 30 倍，既拖慢首屏
            // 又白占内存；降采样后每张图解码与绘制成本都与窗口尺寸成正比。
            let fileURL = url
            image = await Task.detached(priority: .utility) {
                Self.downsampledImage(at: fileURL, maxPixel: 800)
            }.value
        }
        .accessibilityLabel(String(localized: "识别的图片"))
    }

    /// ImageIO 降采样解码：解码即缩到 maxPixel，不再先解整图再缩。
    private nonisolated static func downsampledImage(at url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        #if canImport(UIKit)
        return UIImage(cgImage: cgImage)
        #else
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
        #endif
    }
}
