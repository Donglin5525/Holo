//
//  ChatMessageListPane.swift
//  Holo
//
//  消息滚动列表：滚动桥 / 历史分页 / 时间戳分隔 / 消息卡 / 回底按钮。
//  状态仍归 ChatView 单点持有，此处经 Binding 读写；卡片交互回弹见 Actions。
//
//  2026-09-17 真机栈溢出二修拆出的结构体边界（原在 ChatView.swift）；
//  2026-10-23 移到独立文件（红线 §6 行数减负）：struct 边界与行为零变化，
//  仅 private → internal。禁止把本结构体内联回 ChatView 计算属性（红线 §3 陷阱 10）。
//

import SwiftUI
import Combine

struct ChatMessageListPane: View {
    @ObservedObject var viewModel: ChatViewModel
    /// 非 @ObservedObject 持有：滚动中途 viewport 翻转只由角落叶子视图 ChatScrollViewportOverlay 响应，
    /// 彻底切断上下滑动期间对整张消息表（50~100 条气泡）的无谓全量重算。
    let scrollController: ChatScrollController
    let internalLogAction: ((ChatMessageViewData) -> Void)?

    @Binding var didInitialScrollToBottom: Bool
    @Binding var historyLoadGate: ChatHistoryLoadGate
    @Binding var pendingNewMessageCount: Int
    @Binding var hasUnseenStreamingUpdate: Bool
    /// 深链定位请求：非 nil 时滚动到该消息（云端分析完成推送直达结果卡），消费后清空
    @Binding var pendingScrollTargetMessageID: UUID?

    @State private var voiceEditTaskID: UUID? = nil
    @State private var batchVoiceTarget: BatchVoiceTarget? = nil
    @State private var pendingWriteBack: TaskWriteBackDraft? = nil

    private struct IdentifiableVoiceTaskID: Identifiable {
        let id: UUID
    }

    private struct BatchVoiceTarget: Identifiable {
        let id = UUID()
        let taskIDs: [UUID]
        let groupLabel: String
    }

    fileprivate struct TaskWriteBackDraft {
        let taskID: UUID
        let taskTitle: String
        let content: String
    }

    /// 消息卡交互回弹：目标 @State 全在 ChatView（驱动 sheet / 全屏 cover / 侧栏），
    /// 闭包由 ChatView 构造时注入，保持单一数据源。
    struct Actions {
        let onIntentTagTap: (ChatMessageViewData) -> Void
        let onCardTap: (ChatMessageViewData, ChatCardData) -> Void
        let presentSheet: (ChatSheet) -> Void
        let onAgentDetail: (ChatMessageViewData) -> Void
        let onPeriodReplayTap: (ChatMessageViewData) -> Void
        let onOpenTransaction: (UUID) -> Void
        let onOpenFlexibleQuery: (FlexibleQueryChatCardData) -> Void
        /// 财务查询卡「查看全部 N 笔」：按程序持有的明细 ID 全集打开真实账单列表
        let onOpenFinanceDetail: ([UUID], String) -> Void
        let onShowMembership: () -> Void
        let onPendingCardDelete: (PendingCardDelete) -> Void
        let onCategoryEditPrefill: (ChatMessageViewData, String, PendingTransactionPrefill) -> Void
        let onReport: (ChatMessageViewData) -> Void
        /// 待确认任务卡设置行编辑入口：弹层状态归 ChatView，经此回传（单一数据源）
        let onTaskEdit: (PendingTaskEdit) -> Void
    }

    let actions: Actions

    @Environment(\.holoContentWidth) private var paneContentWidth

    var body: some View {
        ScrollViewReader { proxy in
        GeometryReader { viewport in
        ScrollView(showsIndicators: false) {
            // 当前会话首批最多 50 条、历史每次只增 16 条。这里用确定高度的 VStack，
            // 避免 LazyVStack 在复杂卡片离屏后用估算高度占位，出现录屏中的大片空白和跳动。
            VStack(spacing: 12) {
                if viewModel.hasLoadedMessages
                    && (viewModel.hasEarlierSessions
                        || viewModel.isLoadingEarlierSession
                        || viewModel.earlierHistoryLoadFailed) {
                    historyLoadingHeader
                }

                let latestAssistantMessageID = viewModel.messages.last(where: { $0.role != "user" })?.id
                ForEach(viewModel.messages, id: \.id) { message in
                    messageRow(for: message, proxy: proxy, latestAssistantMessageID: latestAssistantMessageID)
                }

                // P1-6：紧贴本轮刚生成的最新 AI 气泡正下方，叶子视图自行观察 composerStore
                ChatFollowUpSuggestionsRow(
                    composerStore: viewModel.composerStore,
                    suggestions: viewModel.freshFollowUpSuggestions
                ) { suggestion in
                    Task { await viewModel.sendFollowUpSuggestion(suggestion) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 12)
            // 宽屏：消息列与下方输入栏、能力条同为 720 居中列（ScrollView 仍铺满，两侧空白也能滚动）
            .frame(maxWidth: HoloAdaptiveLayout.isExpandedWidth(paneContentWidth) ? 720 : .infinity)
            // 短对话贴近输入栏；长对话由 UIScrollView 的真实 contentSize 决定位置。
            // 不再使用 defaultScrollAnchor，避免它与手动 offset 同时重排内容。
            .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .bottom)
            .background(alignment: .topLeading) {
                ChatScrollViewBridge(controller: scrollController)
                    .frame(width: 1, height: 1)
                ChatScrollIndicator()
                    .frame(width: 1, height: 1)
                ChatStreamingScrollFollower(
                    store: viewModel.streamingTextStore,
                    scrollController: scrollController,
                    isStreaming: viewModel.isStreaming,
                    hasUnseenStreamingUpdate: $hasUnseenStreamingUpdate
                )
                .frame(width: 1, height: 1)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .bottomTrailing) {
            ChatScrollViewportOverlay(
                scrollController: scrollController,
                pendingLatestActivityCount: pendingLatestActivityCount,
                onJumpToLatest: {
                    pendingNewMessageCount = 0
                    hasUnseenStreamingUpdate = false
                    scrollController.scrollToBottom(animated: true)
                },
                onViewportChange: { viewport in
                    handleViewportChange(viewport)
                }
            )
        }
        .onAppear {
            performInitialScrollIfNeeded()
        }
        .onChange(of: messageListSignature) { previous, current in
            handleMessageListMutation(previous: previous, current: current)
        }
        .onChange(of: pendingScrollTargetMessageID) { _, _ in
            scrollToPendingTargetIfPossible(proxy: proxy)
        }
        .onChange(of: viewModel.hasLoadedMessages) { _, _ in
            // 冷启动兜底：深链先到、消息后加载完成时补定位
            scrollToPendingTargetIfPossible(proxy: proxy)
        }
        .onChange(of: viewModel.isStreaming) { _, streaming in
            guard streaming else { return }
            // 保留键盘以配合「生成中继续打字排队发送」的连续对话体验（用户可随时下拉收起）；
            // 是否跟随到底部仅由当前视口决定，不打断历史浏览。
            if scrollController.viewport.isNearBottom {
                scrollController.scrollToBottom(animated: false)
            }
        }
        #if os(macOS)
        .onReceive(scrollController.$scrollToBottomTicket.dropFirst()) { _ in
            guard let lastId = viewModel.messages.last?.id else { return }
            if scrollController.lastScrollAnimated {
                withAnimation(HoloAnimation.quick) {
                    proxy.scrollTo(lastId, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(lastId, anchor: .bottom)
            }
        }
        .onChange(of: viewModel.messages.last?.id) { _, lastId in
            guard let lastId else { return }
            DispatchQueue.main.async {
                proxy.scrollTo(lastId, anchor: .bottom)
            }
        }
        #endif
        }
        }
        .sheet(item: Binding(
            get: { voiceEditTaskID.map(IdentifiableVoiceTaskID.init) },
            set: { voiceEditTaskID = $0?.id }
        )) { wrapper in
            TaskVoiceActionSheet(taskID: wrapper.id)
        }
        .sheet(item: $batchVoiceTarget) { target in
            TaskBatchVoiceActionSheet(taskIDs: target.taskIDs, groupLabel: target.groupLabel)
        }
        .holoBottomActionSheet(
            isPresented: Binding(
                get: { pendingWriteBack != nil },
                set: { if !$0 { pendingWriteBack = nil } }
            ),
            title: pendingWriteBack.map { String(localized: "写入「\($0.taskTitle)」") },
            presentation: .sheet
        ) {
            guard let draft = pendingWriteBack else { return [] }
            return [
                HoloBottomAction(String(localized: "追加到任务备注")) {
                    writeBackAsNote(draft)
                },
                HoloBottomAction(String(localized: "拆为子任务写入")) {
                    writeBackAsSubtasks(draft)
                }
            ]
        }
        .taskVoiceUndoBanner()
    }

    // MARK: - Message Row

    /// 单条消息行（时间分隔条 + 消息气泡）。
    /// 从 body 原样拆出：ChatMessageListPane 的 body 表达式已在类型检查上限边缘，
    /// 往 ForEach 内联的巨型初始化里再加参数会触发 "unable to type-check in reasonable time"。
    @ViewBuilder
    private func messageRow(
        for message: ChatMessageViewData,
        proxy: ScrollViewProxy,
        latestAssistantMessageID: UUID?
    ) -> some View {
        if message.showsTimestampSeparator {
            ChatTimeStampSeparator(date: message.timestamp)
        }

        MessageBubbleView(
            message: message,
            streamingText: nil,
            streamingTextStore: viewModel.isStreaming && message.isStreaming ? viewModel.streamingTextStore : nil,
            activeThinkingTrace: viewModel.isStreaming && message.isStreaming ? viewModel.activeThinkingTrace : nil,
            goalDraftForReview: viewModel.goalDraftForReview,
            latestGoalPlanningAssistantMessageID: viewModel.latestGoalPlanningAssistantMessageID,
            showsAIHeader: message.showsAIHeader,
            onIntentTagTap: { msg in
                actions.onIntentTagTap(msg)
            },
            onCardTap: { message, cardData in
                actions.onCardTap(message, cardData)
            },
            onFlexibleQueryTransactionTap: { transactionId in
                actions.onOpenTransaction(transactionId)
            },
            onFlexibleQueryViewAllTap: { queryData in
                actions.onOpenFlexibleQuery(queryData)
            },
            onOpenTransaction: { transactionId in
                actions.onOpenTransaction(transactionId)
            },
            onViewAllFinanceDetail: { ids, scopeText in
                actions.onOpenFinanceDetail(ids, scopeText)
            },
            onEvidenceRecheck: {
                viewModel.inputText = String(localized: "请重新核对一下上面的数据")
                Task { await viewModel.sendMessage() }
            },
            onViewLog: internalLogAction,
            onCompactAnalysisTap: {
                guard message.metadataState == .loaded,
                      message.analysisContext != nil else { return }
                actions.presentSheet(.analysisDetail(message))
            },
            onAgentDeepAnalysisTap: {
                guard message.agentResult != nil else { return }
                actions.onAgentDetail(message)
            },
            onAgentScopeChange: { preset in
                guard let result = message.agentResult else { return }
                Task { await viewModel.changeAnalysisScope(from: result, preset: preset) }
            },
            onAgentResumePaused: {
                viewModel.resumePausedAgentJobs(sourceMessageID: message.id)
            },
            onAgentStop: {
                viewModel.cancelStreaming()
            },
            onPeriodReplayTap: { message in
                actions.onPeriodReplayTap(message)
            },
            onGoalDraftCardTap: {
                viewModel.showGoalDraftReview = true
            },
            onOpenMatter: { matterID in
                actions.presentSheet(.matterDetail(matterID))
            },
            onOpenTask: { taskID in
                actions.presentSheet(.taskDetail(taskID))
            },
            onTaskQueryVoiceEdit: { taskID in
                if let taskID {
                    voiceEditTaskID = taskID
                } else {
                    DeepLinkState.shared.requestChatVoiceInput()
                }
            },
            onTaskQueryBatchVoiceEdit: { taskIDs, label in
                batchVoiceTarget = BatchVoiceTarget(taskIDs: taskIDs, groupLabel: label)
            },
            onOpenTasksTab: {
                DeepLinkState.shared.navigate(to: .tasks)
            },
            isLatestAssistantMessage: message.role != "user" && message.id == latestAssistantMessageID,
            onTaskConsultWriteBack: { msg in
                guard let consult = DeepLinkState.shared.pendingTaskConsult,
                      consult.kind == .task else { return }
                pendingWriteBack = TaskWriteBackDraft(
                    taskID: consult.entityID,
                    taskTitle: consult.entityTitle,
                    content: msg.content
                )
            },
            onSavedGoalCardTap: { goalId in
                DeepLinkState.shared.navigate(to: .goalDetail(goalId: goalId))
            },
            onRetry: {
                Task { await viewModel.retryMessage(message) }
            },
            onEditUserMessage: { msg in
                viewModel.beginEditingUserMessage(msg)
            },
            onLearnPlus: {
                handleQuotaLearnPlus(for: message)
            },
            onCardDelete: { msg, entityId, category, description in
                actions.onPendingCardDelete(PendingCardDelete(
                    category: category,
                    entityId: entityId,
                    description: description
                ))
            },
            onTaskConfirm: { msg, taskData in
                viewModel.confirmPendingTask(from: msg, itemID: taskData.itemID)
            },
            onTaskCancel: { msg, taskData in
                viewModel.cancelPendingTask(from: msg, itemID: taskData.itemID)
            },
            onTaskFollowUp: { msg, taskData in
                viewModel.startTaskFollowUp(taskData)
            },
            onTaskEditDueDate: { msg, taskData in
                actions.onTaskEdit(PendingTaskEdit(messageID: msg.id, itemID: taskData.itemID, kind: .dueDate))
            },
            onTaskEditReminders: { msg, taskData in
                actions.onTaskEdit(PendingTaskEdit(messageID: msg.id, itemID: taskData.itemID, kind: .reminders))
            },
            onTaskEditList: { msg, taskData in
                actions.onTaskEdit(PendingTaskEdit(messageID: msg.id, itemID: taskData.itemID, kind: .list))
            },
            onTaskEditContent: { msg, taskData in
                actions.onTaskEdit(PendingTaskEdit(messageID: msg.id, itemID: taskData.itemID, kind: .content))
            },
            onTaskConflictPatch: { msg, taskData, patch in
                viewModel.updatePendingTaskRenderData(from: msg, itemID: taskData.itemID, patch: patch)
            },
            onTransactionConfirm: { msg, txData in
                viewModel.confirmPendingTransaction(from: msg, itemID: txData.itemID)
            },
            onTransactionCancel: { msg, txData in
                viewModel.cancelPendingTransaction(from: msg, itemID: txData.itemID)
            },
            onTransactionModifyCategory: { msg, txData in
                // 按 itemID 定位被点击卡片的待确认项；确认进行中的项不允许再改分类
                guard let pending = viewModel.pendingFinanceItem(in: msg, itemID: txData.itemID),
                      let renderData = pending.renderData else { return }
                let type: TransactionType = pending.intent == .recordIncome ? .income : .expense
                let prefill = PendingTransactionPrefill(
                    amount: renderData["amount"] ?? "0",
                    note: renderData["note"] ?? renderData["categoryCandidate"],
                    type: type,
                    category: nil,
                    primaryCategoryName: renderData["primaryCategory"],
                    subCategoryName: renderData["subCategory"],
                    date: TransactionDateResolver.resolve(from: renderData),
                    account: FinanceTransactionDraftResolver.matchAccount(candidate: renderData["accountCandidate"] ?? renderData["accountName"])
                )
                actions.onCategoryEditPrefill(msg, pending.id, prefill)
            },
            onBudgetConfirm: { msg, budgetData in
                viewModel.confirmPendingBudget(from: msg, itemID: budgetData.itemID)
            },
            onBudgetCancel: { msg, budgetData in
                viewModel.cancelPendingBudget(from: msg, itemID: budgetData.itemID)
            },
            onAnniversaryConfirm: { msg, anniversaryData in
                viewModel.confirmPendingAnniversary(from: msg, itemID: anniversaryData.itemID)
            },
            onAnniversaryCancel: { msg, anniversaryData in
                viewModel.cancelPendingAnniversary(from: msg, itemID: anniversaryData.itemID)
            },
            onGoalChoiceSelect: { msg, choiceData, candidate in
                viewModel.confirmPendingGoalChoice(
                    from: msg,
                    itemID: choiceData.itemID,
                    goalId: candidate.goalId
                )
            },
            onGoalChoiceCancel: { msg, choiceData in
                viewModel.cancelPendingGoalChoice(from: msg, itemID: choiceData.itemID)
            },
            onReport: { msg in
                actions.onReport(msg)
            },
            lifePlanSnapshotProvider: { msg in
                viewModel.lifePlanSnapshot(for: msg)
            },
            lifePlanUndoPlanID: viewModel.lastPlanUndo?.planID,
            onLifePlanOpenReview: { snapshot in
                viewModel.openLifePlanReview(snapshot)
            },
            onLifePlanUndo: { snapshot in
                if let undo = viewModel.lastPlanUndo, undo.planID == snapshot.id {
                    viewModel.undoLifePlanConfirm(planID: undo.planID, token: undo.token)
                }
            },
            onPlanningRunCancel: { msg in
                viewModel.cancelPlanningRun(msg.id)
            },
            onConfirmAllPending: { msg in
                viewModel.confirmAllPendingCards(from: msg)
            },
            onCancelAllPending: { msg in
                viewModel.cancelAllPendingCards(from: msg)
            },
            onReopenCancelled: { msg, itemID in
                viewModel.reopenCancelledCard(from: msg, itemID: itemID)
            }
        )
        .equatable()
        .id(message.id)
        .onAppear {
            ChatOpenPerfProbe.shared.noteFirstRowAppeared()
            viewModel.loadMetadataIfNeeded(for: message.id)
        }
    }

    // MARK: - IM Scroll Behavior

    /// 深链定位（云端分析完成推送直达结果卡）：目标消息已在列表中才滚动，消费后清空请求；
    /// 消息未加载（冷启动恢复中）时保留请求，等加载完成再定位。
    private func scrollToPendingTargetIfPossible(proxy: ScrollViewProxy) {
        guard let targetID = pendingScrollTargetMessageID,
              viewModel.messages.contains(where: { $0.id == targetID }) else { return }
        pendingScrollTargetMessageID = nil
        withAnimation(HoloAnimation.smooth) {
            proxy.scrollTo(targetID, anchor: .center)
        }
    }

    @ViewBuilder
    private var historyLoadingHeader: some View {
        Group {
            if viewModel.isLoadingEarlierSession {
                HStack(spacing: 7) {
                    ProgressView()
                        .scaleEffect(0.68)
                    Text("正在加载更早的消息")
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                }
                .transition(.opacity)
            } else if viewModel.earlierHistoryLoadFailed {
                Button {
                    Task {
                        await triggerLoadEarlier()
                    }
                } label: {
                    Label("加载失败，点击重试", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.holoPrimary)
                }
                .buttonStyle(.plain)
            } else {
                // 视觉上保持成熟 IM 的无按钮顶部；同时保留点击和 VoiceOver 的分页入口。
                Button {
                    Task {
                        await triggerLoadEarlier()
                    }
                } label: {
                    Color.clear
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "加载更早的消息"))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .animation(HoloAnimation.enter, value: viewModel.isLoadingEarlierSession)
        .animation(HoloAnimation.enter, value: viewModel.earlierHistoryLoadFailed)
    }

    private var pendingLatestActivityCount: Int {
        max(pendingNewMessageCount, hasUnseenStreamingUpdate ? 1 : 0)
    }

    /// 只读取 count/首尾 ID，避免流式输出每个 token 都复制整份消息 ID 数组。
    private var messageListSignature: ChatMessageListSignature {
        ChatMessageListSignature(
            count: viewModel.messages.count,
            firstID: viewModel.messages.first?.id,
            lastID: viewModel.messages.last?.id
        )
    }

    private func performInitialScrollIfNeeded() {
        guard !didInitialScrollToBottom,
              !viewModel.messages.isEmpty else { return }
        didInitialScrollToBottom = true
        pendingNewMessageCount = 0
        hasUnseenStreamingUpdate = false
        scrollController.scrollToBottom(animated: false)
    }

    private func handleMessageListMutation(
        previous: ChatMessageListSignature,
        current: ChatMessageListSignature
    ) {
        let mutation = ChatMessageListMutation.classify(
            previous: previous,
            current: current
        )

        switch mutation {
        case .unchanged:
            break

        case .initial(let count):
            guard count > 0 else { return }
            performInitialScrollIfNeeded()

        case .prepended:
            // 仅在 prepend 已发生、但新布局尚未落地的窗口开启保护。
            // 避免异步查询期间把底部流式增长误当成顶部插入。
            scrollController.beginPreservingPrepend()
            scrollController.endPreservingPrependAfterLayout()

        case .appended(let count):
            let appendedMessages = Array(viewModel.messages.suffix(count))
            if appendedMessages.contains(where: { $0.role == "user" || $0.messageType == .goalPlanning }) {
                // 用户主动发送或发起目标规划是明确的“回到当前对话”意图。
                pendingNewMessageCount = 0
                hasUnseenStreamingUpdate = false
                scrollController.scrollToBottom(animated: true)
            } else if scrollController.viewport.isNearBottom {
                scrollController.scrollToBottom(animated: false)
            } else {
                pendingNewMessageCount += count
            }

        case .replaced:
            if current.count == 0 {
                didInitialScrollToBottom = false
                pendingNewMessageCount = 0
                hasUnseenStreamingUpdate = false
            } else if !didInitialScrollToBottom {
                performInitialScrollIfNeeded()
            }
        }
    }

    private func handleViewportChange(_ viewport: ChatScrollViewportState) {
        if viewport.isNearBottom {
            pendingNewMessageCount = 0
            hasUnseenStreamingUpdate = false
        }

        let shouldLoad = historyLoadGate.shouldLoad(
            viewport: viewport,
            canLoad: didInitialScrollToBottom && viewModel.hasEarlierSessions,
            isLoading: viewModel.isLoadingEarlierSession
        )
        guard shouldLoad else { return }

        Task {
            await triggerLoadEarlier()
        }
    }

    private func triggerLoadEarlier() async {
        guard didInitialScrollToBottom,
              viewModel.hasEarlierSessions,
              !viewModel.isLoadingEarlierSession else { return }

        _ = await viewModel.loadEarlierSession()
    }

    /// 聊天流额度耗尽卡直达付费墙：按消息类型与文案还原触发场景，避免绕去通用会员中心丢上下文。
    private func handleQuotaLearnPlus(for message: ChatMessageViewData) {
        let gateContext = Self.quotaGateContext(for: message)
        if viewModel.messages.last?.id == message.id {
            HoloPlusActionCoordinator.shared.requirePlus(context: gateContext) {
                await viewModel.retryMessage(message)
            }
        } else {
            HoloPlusActionCoordinator.shared.requirePlus(context: gateContext)
        }
    }

    private static func quotaGateContext(for message: ChatMessageViewData) -> HoloPlusGateContext {
        if message.isQueryAnalysis
            || message.content.contains("深度分析")
            || message.content.contains("深度洞察") {
            return .deepAnalysis
        }
        if message.content.contains("周计划") || message.content.contains("生活计划") {
            return .lifePlan
        }
        if message.content.contains("记忆洞察") {
            return .memoryGallery
        }
        if let parentID = message.parentMessageId,
           VisionImageStore.thumbnailURL(for: parentID) != nil {
            return .screenshotCapture
        }
        return .holoAI
    }
}

/// 收起当前第一响应者（键盘随输入框一起落下）。iOS / macOS 双端同一入口。
enum ChatKeyboardDismissal {
    static func resignFirstResponder() {
#if canImport(UIKit)
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
#else
        NSApp.keyWindow?.firstResponder?.tryToPerform(
            #selector(NSResponder.resignFirstResponder), with: nil
        )
#endif
    }
}

/// 独立观察 scrollController 的叶子浮层：只负责「回到底部」按钮显隐与视口变化转发，
/// 避免滚动途中 viewport 翻转触发外层 ChatMessageListPane 重绘全部消息。
private struct ChatScrollViewportOverlay: View {
    @ObservedObject var scrollController: ChatScrollController
    let pendingLatestActivityCount: Int
    let onJumpToLatest: () -> Void
    let onViewportChange: (ChatScrollViewportState) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if scrollController.viewport.showsJumpToLatest {
                Button(action: onJumpToLatest) {
                    HStack(spacing: pendingLatestActivityCount > 0 ? 6 : 0) {
                        if pendingLatestActivityCount > 0 {
                            Text(pendingLatestActivityCount > 99 ? "99+" : "\(pendingLatestActivityCount)")
                                .font(.system(size: 11, weight: .bold))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .frame(minWidth: 20, minHeight: 20)
                                .background(Color.holoPrimary, in: Capsule())
                        }

                        Image(systemName: "chevron.down")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.holoToolText)
                            .frame(width: 36, height: 36)
                    }
                    .padding(.leading, pendingLatestActivityCount > 0 ? 7 : 0)
                    .padding(.trailing, pendingLatestActivityCount > 0 ? 2 : 0)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule()
                            .stroke(Color.holoToolTextSecondary.opacity(0.18), lineWidth: 0.5)
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .accessibilityLabel(
                    pendingLatestActivityCount > 0
                        ? String(localized: "回到最新消息，\(pendingLatestActivityCount) 条新消息")
                        : String(localized: "回到最新消息")
                )
                .padding(.trailing, 14)
                .padding(.bottom, 12)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.82).combined(with: .opacity))
            }
        }
        .animation(
            HoloAnimation.standard,
            value: scrollController.viewport.showsJumpToLatest
        )
        // 新消息计数：数字滚动 + 徽标出现/消失时胶囊宽度平滑变化（按条数变化，非逐 token）
        .animation(HoloAnimation.quick, value: pendingLatestActivityCount)
        .onChange(of: scrollController.viewport) { _, viewport in
            onViewportChange(viewport)
        }
    }
}

private extension ChatMessageListPane {
    func writeBackAsNote(_ draft: ChatMessageListPane.TaskWriteBackDraft) {
        Task { @MainActor in
            guard let task = TodoRepository.shared.findTask(by: draft.taskID) else {
                HoloToastCenter.shared.show(String(localized: "原任务已不存在"), type: .warning)
                return
            }
            // 智能提炼精简结论，过滤寒暄与冗余分析，避免上下文污染任务备注
            let distilled = await Self.distillCleanSummary(from: draft.content, taskTitle: draft.taskTitle)
            guard !distilled.isEmpty else { return }
            let existing = (task.desc ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let merged = existing.isEmpty ? distilled : "\(existing)\n\n\(distilled)"
            do {
                try TodoRepository.shared.updateTask(task, description: merged)
                DeepLinkState.shared.pendingTaskConsult = nil
                HoloToastCenter.shared.show(String(localized: "已提炼精简要点写入「\(draft.taskTitle)」备注"), type: .success)
            } catch {
                HoloToastCenter.shared.show(String(localized: "写入失败，请重试"), type: .error)
            }
        }
    }

    func writeBackAsSubtasks(_ draft: ChatMessageListPane.TaskWriteBackDraft) {
        Task { @MainActor in
            guard let task = TodoRepository.shared.findTask(by: draft.taskID) else {
                HoloToastCenter.shared.show(String(localized: "原任务已不存在"), type: .warning)
                return
            }
            let steps = await Self.distillCleanSubtasks(from: draft.content, taskTitle: draft.taskTitle)
            guard !steps.isEmpty else {
                writeBackAsNote(draft)
                return
            }
            var added = 0
            var nextOrder = Int16(task.checkItems?.count ?? 0)
            for line in steps.prefix(5) {
                if (try? TodoRepository.shared.addCheckItem(title: line, to: task, order: nextOrder)) != nil {
                    added += 1
                    nextOrder += 1
                }
            }
            DeepLinkState.shared.pendingTaskConsult = nil
            if added > 0 {
                HoloToastCenter.shared.show(String(localized: "已提炼 \(added) 条行动要点写入「\(draft.taskTitle)」"), type: .success)
            } else {
                HoloToastCenter.shared.show(String(localized: "写入失败，请重试"), type: .error)
            }
        }
    }

    /// 自动提炼精简行动备注（绝不把聊天寒暄和分析过程贴进任务）
    static func distillCleanSummary(from rawReply: String, taskTitle: String) async -> String {
        let systemPrompt = """
        你是要点提炼助手。请把下面的对话回复提炼成适合写入任务备注的精简行动要点（不超过 120 字，去掉所有寒暄、共情、反问和废话）。
        只输出 JSON：{"summary":"精简要点文本"}
        """
        if let json = await HoloInPlaceVoiceAIResolver.requestStructuredJSON(
            systemPrompt: systemPrompt,
            userPrompt: "任务：「\(taskTitle)」。回复内容：\n\(rawReply)"
        ), let summary = json["summary"] as? String, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return summary.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 本地离线兜底：优先提取带序号/圆点的要点行，否则截断首段去寒暄
        let bullets = extractActionableLines(from: rawReply)
        if !bullets.isEmpty {
            return bullets.prefix(4).map { "· \($0)" }.joined(separator: "\n")
        }
        return String(rawReply.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
    }

    /// 自动提炼 2-4 条干净可执行子任务
    static func distillCleanSubtasks(from rawReply: String, taskTitle: String) async -> [String] {
        let systemPrompt = """
        你是任务拆解提炼助手。请从下面的对话回复中提炼出 2 到 4 条干净、简短、可直接勾选执行的子任务（每条不超过 22 字，去掉寒暄与背景解释）。
        只输出 JSON：{"steps":["步骤1","步骤2"]}
        """
        if let json = await HoloInPlaceVoiceAIResolver.requestStructuredJSON(
            systemPrompt: systemPrompt,
            userPrompt: "任务：「\(taskTitle)」。回复内容：\n\(rawReply)"
        ), let steps = json["steps"] as? [String] {
            let cleaned = steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 2 }
            if !cleaned.isEmpty {
                return Array(cleaned.prefix(5))
            }
        }
        return extractActionableLines(from: rawReply)
    }

    static func extractActionableLines(from text: String) -> [String] {
        let rawLines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let bulletRegex = try? NSRegularExpression(pattern: #"^(?:[-*•·]|[0-9]+[\.、\)）])\s*"#)
        var bullets: [String] = []
        for line in rawLines {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            if let regex = bulletRegex, let match = regex.firstMatch(in: line, range: range) {
                let cleaned = regex.stringByReplacingMatches(in: line, range: match.range, withTemplate: "")
                    .replacingOccurrences(of: "**", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.count >= 2 {
                    bullets.append(String(cleaned.prefix(60)))
                }
            }
        }
        return bullets
    }
}

/// 独立订阅流式文本容器的轻量滚动哨兵：
/// 避免 ChatMessageListPane 订阅流式文本引发全列表重绘，同时对回底请求节流防布局打架。
private struct ChatStreamingScrollFollower: View {
    @ObservedObject var store: ChatStreamingTextStore
    let scrollController: ChatScrollController
    let isStreaming: Bool
    @Binding var hasUnseenStreamingUpdate: Bool

    @State private var lastScrollAt: ContinuousClock.Instant?

    var body: some View {
        Color.clear
            .onChange(of: store.text) { _, newValue in
                guard isStreaming, !newValue.isEmpty else { return }
                if scrollController.viewport.showsJumpToLatest {
                    if !hasUnseenStreamingUpdate {
                        hasUnseenStreamingUpdate = true
                    }
                    return
                }
                let now = ContinuousClock.now
                if let last = lastScrollAt, (now - last) < .milliseconds(120) {
                    return
                }
                lastScrollAt = now
                scrollController.scrollToBottom(animated: false)
            }
            .onChange(of: isStreaming) { _, streaming in
                if !streaming {
                    lastScrollAt = nil
                }
            }
    }
}
