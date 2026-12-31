//
//  ChatViewModel.swift
//  Holo
//
//  对话核心 ViewModel
//  管理消息收发、意图识别、流式对话
//

import Foundation
import Combine
import CoreData
import os.log

/// 聊天发送的确定性路由结论（resolveSendRoute 产出，sendMessage 执行）。
/// 显式场景直发深度分析；规划会话消费普通输入；草案待确认给提示；其余走意图识别。
enum ChatSendRoute: Equatable {
    case explicitDeepAnalysis(AnalysisScenario)
    case goalPlanningReply
    case goalDraftPendingNotice
    case regular
}

@MainActor
final class ChatViewModel: ObservableObject {

    // MARK: - Published State

    @Published var messages: [ChatMessageViewData] = []
    /// 隔离的输入状态容器（2026-12-20）：打字/挂图/@ 锚点仅通知 ChatInputView 叶子视图，
    /// 彻底切断逐字输入对整页 ChatView 与历史消息列表的重绘风暴。
    let composerStore = ChatComposerStore()
    var inputText: String {
        get { composerStore.text }
        set { composerStore.text = newValue }
    }
    @Published var isStreaming: Bool = false
    /// 云端异步规划的轮询任务表（messageID → Task）：运行卡停止按钮可精准取消。
    private var cloudPlanningPollTasks: [UUID: Task<Void, Never>] = [:]

    /// 云端分析首次启用前的隐私说明 sheet（只出现一次，确认后下次发起生效）
    @Published var showCloudPrivacySheet = false
    /// 云端独占轨道：隐私确认弹窗挂起中的深度分析（确认后续跑上云，关闭则落不可用卡）
    struct CloudPendingAnalysis {
        let messageID: UUID
        let question: String
        let intent: String?
        /// 显式场景 rawValue（隐私确认后续跑时还原场景绑定）
        var scenarioID: String? = nil
    }
    private var pendingCloudAnalysis: CloudPendingAnalysis?
    /// 是否存在仍在等待/执行中的 AI 消息（消息级 streaming）。
    /// Agent 深度分析等待网络/系统资源期间，全局输入锁（isStreaming）已解锁、
    /// 但停止键必须保持可见（cancelStreaming 取消等待任务并定稿消息）。
    var hasActiveStreamingMessage: Bool {
        messages.contains { $0.isStreaming }
    }
    /// 流式超 90s 未完成时的「AI 还在工作」提示（watchdog 第一段写入，结束/取消时清空）
    @Published var streamingStatusHint: String?
    /// AI 数据处理授权未开启时，点发送触发此提示（替代静默失败）
    @Published var showConsentPrompt: Bool = false
    /// 隔离的流式文本容器：只由正在生成的那一条气泡叶子视图与轻量滚动哨兵订阅，
    /// 彻底切断高频吐字对 ChatView / ChatMessageListPane 整页与全部历史消息的重绘。
    let streamingTextStore = ChatStreamingTextStore()
    var streamingText: String {
        get { streamingTextStore.text }
        set { streamingTextStore.text = newValue }
    }
    /// 当前流式消息的方案 A 思考与调用胶囊实时状态（结束/取消时清空）
    @Published var activeThinkingTrace: ChatThinkingTrace? = nil
    @Published var errorMessage: String?
    @Published var memoryNotice: String?
    @Published var isConfigured: Bool = false
    @Published var isLoadingConfig: Bool = false
    @Published private(set) var hasFinishedSetup: Bool = false
    @Published private(set) var hasLoadedMessages: Bool = false
    @Published private(set) var didTimeoutLoadingConfig: Bool = false
    @Published private(set) var hasEarlierSessions: Bool = false
    @Published private(set) var isLoadingEarlierSession: Bool = false
    @Published private(set) var earlierHistoryLoadFailed: Bool = false
    /// 用户从某份 Agent Result 发起的短时追问锚点；发送、取消或离开页面后清空。
    @Published var continuationDraft: HoloAgentContinuationDraft?
    /// 用户从小组件「追问 Holo」发起的完整发现追问上下文；发送或点取消后清空。
    @Published var insightFollowUpDraft: HoloInsightFollowUpContext?
    /// 生成中排队待发消息队列（P0-2：AI 思考/输出中不锁死输入框，按序接棒或立即插话）
    @Published var pendingQueue: [String] = []
    /// 生成中排队待发的图片识别消息（修复挂图排队静默失效）
    @Published var pendingImageQueue: [ChatQueuedImageTurn] = []
    /// 当前正在重新编辑的用户消息 ID（转发至隔离容器 composerStore）
    var editingMessageId: UUID? {
        get { composerStore.editingMessageId }
        set { composerStore.editingMessageId = newValue }
    }
    /// 主动请求输入框落焦的递增信号（转发至隔离容器 composerStore）
    var inputFocusRequestNonce: Int {
        get { composerStore.inputFocusRequestNonce }
        set { composerStore.inputFocusRequestNonce = newValue }
    }
    /// P1-4：已选中的 @ 生活对象锚点（转发至隔离容器 composerStore）
    var selectedMentions: [ChatMentionCandidate] {
        get { composerStore.selectedMentions }
        set { composerStore.selectedMentions = newValue }
    }
    /// P1-5：待发送的图片缩略图队列（转发至隔离容器 composerStore）
    var pendingAttachments: [ChatPendingImageAttachment] {
        get { composerStore.pendingAttachments }
        set { composerStore.pendingAttachments = newValue }
    }
    /// P1-6：用户手动或发消息后已消费追问建议的最新 AI 消息 ID
    @Published var consumedFollowUpMessageId: UUID?
    /// P1-6：本次会话刚完成生成的 AI 消息 ID（历史冷启动为 nil，不翻旧账弹追问）
    @Published var freshFollowUpTargetMessageId: UUID?
    /// 截图识别：AI 消息 → 识别出支付通道匹配的账户。确认落库后把交易
    /// 从默认账户搬到该账户（拍板 6）；优先读持久化在 renderData 的 visionAccountId。
    private var visionAccountByMessageID: [UUID: UUID] = [:]

    // MARK: - Private

    private let logger = Logger(subsystem: "com.holo.app", category: "ChatViewModel")
    /// 首屏只装载足够覆盖约 3～5 屏的内容，降低复杂卡片首次布局的尖峰。
    private let initialHistoryLimit = 24
    private var chatRepo: ChatMessageRepository?
    private var currentTask: Task<Void, Never>?
    /// 当前请求对应的占位消息；用于停止时立即关闭持久化 streaming 状态，
    /// 并防止已经取消的旧 Task 晚返回后覆盖下一次请求的 UI。
    private var activeStreamingMessageID: UUID?
    private var provider: AIProvider
    private let coordinator: ConversationCoordinator
    /// 本地深度 Agent 分析服务（Phase 6.2 灰度，agentRuntimeEnabled 把关）
    private let analysisService = HoloAgentAnalysisService()
    private var repositoryBootstrapTask: Task<Void, Never>?
    private var confirmingItemIds: Set<String> = []
    private var repoMessagesCancellable: AnyCancellable?
    private var metadataLoadPendingIds: Set<UUID> = []
    private var metadataLoadTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var streamingWatchdogTask: Task<Void, Never>?
    private var usesInjectedProvider: Bool
    private var coreDataObserver: NSObjectProtocol?
    /// 常驻页可见性标记：隐藏时暂停 8s 轮询对账与 CoreData 卡片刷新，恢复可见后合并补刷
    private var isScreenActive: Bool = true
    private var deferredAffectedMessageIDs: Set<UUID> = []
    private var deferredFinanceRefreshIDs: Set<UUID> = []
    private var deferredTaskRefreshIDs: Set<UUID> = []
    private var deferredAnniversaryRefreshIDs: Set<UUID> = []

    // MARK: - Capability Launchpad

    /// 空状态卡片使用的能力入口（含 onboarding 引导等，按用户状态动态生成）。
    @Published private(set) var emptyStateCapabilities: [HoloAICapability] = []

    /// 输入框上方常驻能力行使用的能力入口（深度分析/周期回放/规划目标；「一个发现」
    /// 胶囊由 QuickActionBar 在周期回放前按 presentationState 独立渲染，不在此列）。
    @Published private(set) var persistentCapabilities: [HoloAICapability] = HoloAICapabilityProvider.persistentCapabilities()

    // MARK: - 一个发现（Discovery）

    /// 胶囊呈现状态（拉取式同步：发现一天最多一批，onAppear/回前台/动作后刷新足够）。
    @Published private(set) var discoveryPresentationState: DiscoveryPresentationState = .disabled
    /// 当前正在阅读的发现（打开期间不被新结果替换；撤权/失效由服务侧强制关闭）。
    @Published var discoveryFinding: DiscoveryFindingPresentation?
    @Published var showsDiscoveryDetail = false
    /// 详情被服务侧强制关闭时的失效说明（撤权/来源失效）。
    @Published var discoveryInvalidationText: String?

    var discoveryService: any DiscoveryService { DiscoveryLocalService.shared }

    /// 拉取发现状态（onAppear / 回前台 / 关键动作后调用）。
    @MainActor
    func refreshDiscoveryState() async {
        await discoveryService.refresh()
        discoveryPresentationState = discoveryService.presentationState
        if !discoveryService.isDetailPresented, showsDiscoveryDetail, discoveryFinding != nil {
            // 撤权/失效：服务侧已关闭阅读，带上失效说明
            discoveryInvalidationText = "这条发现已失效或授权已撤回"
            showsDiscoveryDetail = false
        }
    }

    /// 胶囊打开规律确认页，允许用户查看整理中、无结果和有结果。
    @MainActor
    func openDiscoveryFinding() {
        discoveryFinding = nil
        discoveryInvalidationText = nil
        showsDiscoveryDetail = true
    }

    @MainActor
    func openEarlierDiscoveryFinding() {
        if let finding = discoveryService.openFinding() {
            discoveryFinding = finding
            discoveryInvalidationText = nil
            showsDiscoveryDetail = true
        }
        discoveryPresentationState = discoveryService.presentationState
    }

    @MainActor
    func closeDiscoveryDetail() {
        showsDiscoveryDetail = false
        discoveryFinding = nil
        // 关闭即刷新（设计检查 #11）：处理完今日卡后胶囊状态立即回真，不等下次回前台。
        Task { await refreshDiscoveryState() }
    }

    /// 「一个发现」依据「打开原记录」路由：sourceRef canonical 串（thought:<uuid> /
    /// task:<uuid> / habitEvent:<uuid>；habitEvent 无独立详情页，跳对应习惯详情——
    /// V1 事件 ref 的 localID 即 HabitRecord id，经 habitId 反查跳转见 habitEvent 分支）。
    @MainActor
    func openRecord(sourceRef: String) {
        let parts = sourceRef.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return }
        switch parts[0] {
        case "thought":
            DeepLinkState.shared.navigate(to: .thoughtDetail(thoughtId: id))
        case "task":
            DeepLinkState.shared.navigate(to: .taskDetail(taskId: id))
        case "habitEvent":
            if let habitId = HabitRepository.shared.habitId(ofRecord: id) {
                DeepLinkState.shared.navigate(to: .habitDetail(habitId: habitId))
            } else {
                DeepLinkState.shared.navigate(to: .habits)
            }
        default:
            break
        }
    }

    /// 「聊聊这个」续聊草稿：仅在输入框为空时预填（01 §3「草稿非空时给保留/替换选择」的
    /// V1 简化——不覆盖用户未发送的草稿；完整选择弹窗待协议补齐后接入）。
    @MainActor
    func seedDiscoveryDraft(_ draft: DiscoveryConversationDraft) {
        guard inputText.isEmpty else { return }
        inputText = draft.suggestedDraftText
    }

    /// 是否处于真正的空会话（历史消息加载完成且无消息）。
    /// 用于区分「加载中的假空」与「加载完成的真空」，避免空状态 UI 闪烁出现又消失。
    var isTrulyEmptyConversation: Bool {
        hasLoadedMessages && messages.isEmpty
    }

    /// 根据当前用户状态刷新能力入口（onboarding、数据充足度、记忆状态等）。
    /// 在 setup 完成、消息加载完成后调用，让 Provider 的动态分支真正生效。
    private func refreshCapabilities() {
        let context = HoloAICapabilityProviderContext(
            hasSufficientData: hasSufficientDataForCapabilities,
            hasLongTermMemories: hasLongTermMemoriesForCapabilities,
            hasLongTermCandidates: hasLongTermCandidatesForCapabilities,
            onboardingCompleted: LightweightOnboardingSettings.isCompleted
        )
        emptyStateCapabilities = HoloAICapabilityProvider.emptyStateCapabilities(context: context)
        persistentCapabilities = HoloAICapabilityProvider.persistentCapabilities(context: context)
    }

    /// 数据/记忆状态判定（目前保守返回 false，后续可接入记忆仓库细化）。
    private var hasSufficientDataForCapabilities: Bool { false }
    private var hasLongTermMemoriesForCapabilities: Bool { false }
    private var hasLongTermCandidatesForCapabilities: Bool { false }

    // MARK: - Goal Planning

    @Published private(set) var activeGoalPlanningSession: GoalPlanningSession?

    /// 草案卡归属：最新一条 AI 规划消息。历史追问同属 goalPlanning 类型但不渲染卡。
    var latestGoalPlanningAssistantMessageID: UUID? {
        messages.last(where: { $0.role == "assistant" && $0.messageType == .goalPlanning })?.id
    }

    /// 目标共创（一起想清楚）流程入口：开闸时旧「规划目标」入口指向同一会话
    @Published var goalWorkshopLaunch: GoalWorkshopLaunch?
    @Published var goalDraftForReview: GoalDraft?
    @Published var showGoalDraftReview = false
    /// 周期回放选择 Sheet（从记忆长廊迁移而来）
    @Published var showPeriodReplayPicker = false

    // MARK: - 分析场景面板（甲方案：深度分析胶囊点开场景目录）

    /// 「深度分析」胶囊展开的场景面板。点胶囊切换，选场景即预填问句（不发送）。
    @Published var showAnalysisScenarioPanel = false
    /// 最近一次场景预填（用于输入框上方的来源提示；用户改动问句后提示自然消失）
    private(set) var lastScenarioPrefill: (title: String, question: String)?

    /// 当前待生效的显式分析场景标题（仅场景绑定变化时发布，供 ChatScenarioPrefillBanner 消费）
    @Published private(set) var pendingScenarioTitle: String? = nil

    /// 预填来源提示：场景绑定存续期间展示（含用户改写问句时——改写仍按该
    /// 场景分析）；清空输入框或发送后绑定解除，提示自然消失。
    var activeScenarioPrefillTitle: String? {
        guard pendingScenarioIntent != nil, !inputText.isEmpty else { return nil }
        return lastScenarioPrefill?.title
    }

    /// 场景预填携带的显式发送意图：绑定随预填建立，改写问句不丢场景——
    /// 客户端确定性路由进深度分析，不依赖后端词面识别，也不会被规划会话等
    /// 本地状态劫持（2026-09-19 深度分析失效事故 + 提示词方案 P1 根治：
    /// 「认真改写问题反而失去所选模式」）。
    private(set) var pendingScenarioIntent: AnalysisScenario?
    /// 对话问目标且有多个进行中目标时，等用户选一个（ChatGoalReviewRouting）
    @Published var pendingGoalReviewChoice: ChatPendingGoalReviewChoice?

    /// 目标规划问答是否处于收集答案期（此期间普通输入会被会话消费，UI 需常驻提示）
    var isGoalPlanningCollecting: Bool {
        activeGoalPlanningSession?.status == .collecting
    }

    /// 发送时消费显式场景意图：绑定存续期间发送任意非空文本均按该场景深度
    /// 分析（改写自由）；长期模式不占额度，发送即按普通对话处理。发送后绑定解除。
    func consumeExplicitScenarioIntent(for text: String) -> AnalysisScenario? {
        defer {
            pendingScenarioIntent = nil
            if pendingScenarioTitle != nil {
                pendingScenarioTitle = nil
            }
        }
        guard let scenario = pendingScenarioIntent,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              scenario.consumesAnalysisQuota else { return nil }
        return scenario
    }

    /// 发送路由的确定性决策（纯函数，可单测）。优先级：
    /// 显式场景 > 规划会话续答 > 草案待确认提示 > 常规意图识别。
    /// 显式场景不要求问句与预填原句相等——用户改写保留场景（P1 契约）。
    static func resolveSendRoute(
        text: String,
        explicitScenario: AnalysisScenario?,
        planningStatus: GoalPlanningStatus?,
        hasDraftForReview: Bool
    ) -> ChatSendRoute {
        if let scenario = explicitScenario, scenario.consumesAnalysisQuota {
            return .explicitDeepAnalysis(scenario)
        }
        if planningStatus == .collecting { return .goalPlanningReply }
        if planningStatus == .draftReady || hasDraftForReview { return .goalDraftPendingNotice }
        return .regular
    }

    func selectAnalysisScenario(_ scenario: AnalysisScenario) {
        // 场景选择是显式分析意图：收集中的目标规划会话让位（取消有气泡交代），
        // 不再把预填问句吞成规划回答（2026-09-19 深度分析失效事故根因）。
        if activeGoalPlanningSession != nil || goalDraftForReview != nil {
            cancelGoalPlanning()
        }
        inputText = scenario.question
        showAnalysisScenarioPanel = false
        pendingScenarioIntent = scenario
        pendingScenarioTitle = scenario.title
        lastScenarioPrefill = (title: scenario.title, question: scenario.question)
        // 用户点开场景即关注额度余量，顺手刷新一次（面板经 @ObservedObject 实时更新）
        Task {
            await HoloSubscriptionService.shared.refreshStatus()
        }
    }

    private let goalPlanningCoordinator = GoalPlanningCoordinator()

    // MARK: - Init

    /// init 不做任何 I/O 操作，避免 Core Data / Keychain 阻塞主线程
    deinit {
        if let observer = coreDataObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        analysisReconcileTask?.cancel()
    }
    init(provider: AIProvider? = nil, coordinator: ConversationCoordinator? = nil) {
        self.usesInjectedProvider = provider != nil
        self.provider = provider ?? HoloBackendEnvironment.makeDefaultProvider()
        self.coordinator = coordinator ?? ConversationCoordinator()
        checkConfiguration()
        if KeychainService.hasCachedAIConfig {
            isConfigured = true
        }
        composerStore.onTextBecameEmpty = { [weak self] in
            guard let self else { return }
            self.pendingScenarioIntent = nil
            if self.pendingScenarioTitle != nil {
                self.pendingScenarioTitle = nil
            }
        }
        // 草稿恢复统一交由 ChatInputView.onAppear 的 restoreInputDraftIfNeeded 处理（单一真源 + 兼容旧 key 迁移）
    }

    /// 在 .task 中调用，延迟初始化仓库和加载配置
    /// 流程：先读取 Keychain 配置，再在后台补加载消息仓库
    func setup() async {
        if hasFinishedSetup { return }
        bootstrapChatRepositoryIfNeeded()
        startAnalysisReconcileLoop()
        restoreActiveGoalPlanningIfNeeded()

        if !usesInjectedProvider {
            provider = HoloBackendEnvironment.makeDefaultProvider()
        }
        isConfigured = true
        isLoadingConfig = false
        didTimeoutLoadingConfig = false
        hasFinishedSetup = true
        // 初始化时按当前 onboarding 状态生成空状态卡片内容（消息加载后再刷新一次）
        refreshCapabilities()
        logger.info("AI 已配置为 Holo 后端网关")
    }

    // MARK: - Analysis Reconcile Loop（P0：悬挂「分析中」兜底）

    /// 页面驻留期间的低频对账：无悬挂分析消息时单次轻量查询即返回，
    /// 有则交 analysisService 处理三类悬挂（超截止终结 / 进度刷新 / 无 job 落地中断）。
    /// 一次性孤儿清理（bootstrap 时跑一次 + 180s 宽限）接不住「强杀后短时间内
    /// 重进并停留在聊天页」的场景——用户会看着「分析中」永远转圈。
    /// 2026-11-02：同轮补上规划运行对账——规划此前只在冷启动 bootstrap 收治一次，
    /// 「App 冻结/轮询任务随页面销毁静默退出 + 仅前后台切换」的运行卡会无限期
    /// 停在旧阶段（真机实锤：卡片转 3 小时，云端 35 秒已完成）；页面驻留每 8 秒
    /// 复查一次，中断运行/就绪孤儿都在 ~10s 内进入补领或诚实失败。
    private var analysisReconcileTask: Task<Void, Never>?

    /// 规划恢复在途防重入：云查证+补领链路一次可达分钟级（本机检索重建慢），
    /// 对账循环每 8 秒都会扫到同一条非终态消息，没有守卫会叠出并发补领。
    private var planningRecoveryInFlight = Set<UUID>()

    func setScreenActive(_ active: Bool) {
        isScreenActive = active
        if !active {
            analysisReconcileTask?.cancel()
            analysisReconcileTask = nil
            return
        }
        if hasFinishedSetup {
            startAnalysisReconcileLoop()
        }
        flushDeferredCoreDataRefreshes()
    }

    private func flushDeferredCoreDataRefreshes() {
        guard !deferredAffectedMessageIDs.isEmpty
                || !deferredFinanceRefreshIDs.isEmpty
                || !deferredTaskRefreshIDs.isEmpty
                || !deferredAnniversaryRefreshIDs.isEmpty else { return }
        let affected = deferredAffectedMessageIDs
        let financeIDs = deferredFinanceRefreshIDs
        let taskIDs = deferredTaskRefreshIDs
        let anniversaryIDs = deferredAnniversaryRefreshIDs
        deferredAffectedMessageIDs.removeAll()
        deferredFinanceRefreshIDs.removeAll()
        deferredTaskRefreshIDs.removeAll()
        deferredAnniversaryRefreshIDs.removeAll()

        for messageID in affected {
            chatRepo?.refreshDeletionState(for: messageID, affectedCategories: [.finance, .task, .anniversary])
        }
        for transactionId in financeIDs {
            chatRepo?.refreshTransactionCard(transactionId: transactionId)
        }
        for taskId in taskIDs {
            chatRepo?.refreshTaskCard(taskId: taskId)
        }
        for anniversaryId in anniversaryIDs {
            chatRepo?.refreshAnniversaryCard(anniversaryId: anniversaryId)
        }
    }

    private func startAnalysisReconcileLoop() {
        guard isScreenActive, analysisReconcileTask == nil else { return }
        analysisReconcileTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard let self else { return }
                await self.analysisService.reconcileStalledAnalysisMessages()
                self.reconcileInterruptedPlanningRuns()
            }
        }
    }

    // MARK: - Paused Agent Jobs Resume

    /// Chat 页兜底：存在暂停态（waitingForForeground/paused）的 Agent job 时拉起恢复链。
    /// 生命周期事件（回前台/解锁/冷启动）的恢复各有条件，一旦错过时机任务会一直停在
    /// 「已暂停」；页面就绪是用户注意力所在，此处兜底最可靠。
    /// Scheduler 唯一执行权 + manager 内部 cancel 旧任务，重复调用无副作用。
    func resumePausedAgentJobsIfNeeded() {
        guard !isStreaming else { return }
        HoloBackgroundContinuationManager.shared.resumePausedJobsForChatAppearance()
    }

    /// 暂停卡片「立即继续」按钮的手动入口（与自动兜底同一条恢复链）。
    /// 点击瞬间先把消息置为「正在继续分析…」——状态走消息管道立即上屏，
    /// 不等恢复链跑完才变样；之后由轮询/同步刷成真实进度。
    func resumePausedAgentJobs(sourceMessageID: UUID? = nil) {
        if let sourceMessageID, let repo = chatRepo {
            repo.updateAgentMessageProgress(
                sourceMessageID,
                status: HoloAgentChatStatusPresenter.resumingStatus()
            )
        }
        HoloBackgroundContinuationManager.shared.resumePausedJobsForChatAppearance()
    }

    // MARK: - 云端独占深度分析（2026-09-11 拍板：不再回落本地）

    /// 深度分析只走云端。返回 true = 本条消息已由云端轨道终局
    /// （成功落卡 / 失败落诚实卡 / 不可用落说明卡 / 挂起等隐私确认）；
    /// 返回 false = 用户点了停止，调用方走取消检查。
    /// scenario：显式场景（P1 起随快照冻结为 AnalysisAnswerTaskV1 上云——
    /// 范围/类型/回答清单由客户端声明，模型不靠词面猜场景）；nil = 常规深度分析。
    @MainActor
    func runCloudOnlyAnalysis(
        question: String,
        aiMessageId: UUID,
        intent: String?,
        scenario: AnalysisScenario? = nil,
        parentReportBrief: String? = nil
    ) async -> Bool {
        if !HoloCloudAnalysisService.privacyConsented {
            // 首次使用：弹隐私说明并把本次分析挂起；确认后续跑上云，关闭则落不可用卡
            pendingCloudAnalysis = CloudPendingAnalysis(
                messageID: aiMessageId,
                question: question,
                intent: intent,
                scenarioID: scenario?.rawValue
            )
            showCloudPrivacySheet = true
            return true
        }
        // 云端轨道启动即请求通知授权+注册 APNs（「分析完成」推送）；
        // 权限拒绝/注册失败不影响分析本身（打开 App 照常领取结果）
        #if canImport(UIKit)
HoloCloudPushTokenService.shared.requestAuthorizationAndRegister()
#endif
        // 问目标 → 绑定到具体目标走目标复盘（追问沿用父报告范围，不改道）
        if parentReportBrief == nil,
           await routeGoalReviewIfNeeded(question: question, aiMessageId: aiMessageId,
                                         intent: intent, scenarioID: scenario?.rawValue) {
            return true
        }
        switch await HoloCloudAnalysisService.shared.attempt(
            question: question,
            sourceMessageID: aiMessageId,
            scenario: scenario,
            parentReportBrief: parentReportBrief
        ) {
        case .handled:
            return true
        case .userCancelled:
            return false
        case .unavailable(let reason):
            let detail: String
            switch reason {
            case .busy:
                detail = "已有一个云端分析在进行中，等它完成后再发起。"
            case .featureDisabled:
                detail = "云端分析功能未开启。"
            case .needsConsent:
                detail = "深度分析需要先确认云端隐私说明。"
            }
            finalizeDeepAnalysisUnavailableCard(aiMessageId, intent: intent, detail: detail)
            return true
        }
    }

    /// 隐私说明点「知道了」：登记同意并把挂起中的分析真正送上云端。
    @MainActor
    func confirmCloudPrivacyAndContinue() {
        showCloudPrivacySheet = false
        HoloCloudAnalysisService.markPrivacyConsented()
        guard let pending = pendingCloudAnalysis else { return }
        pendingCloudAnalysis = nil
        let scenario = pending.scenarioID.flatMap(AnalysisScenario.init(rawValue:))
        Task { [weak self] in
            guard let self else { return }
            let finished = await self.runCloudOnlyAnalysis(
                question: pending.question,
                aiMessageId: pending.messageID,
                intent: pending.intent,
                scenario: scenario
            )
            if finished {
                self.concludeStreamingSession(aiMessageId: pending.messageID)
            }
        }
    }

    /// 隐私说明未确认就关闭：诚实落「未开启」卡，不再像旧版那样悄悄转本地。
    @MainActor
    func abandonPendingCloudAnalysis() {
        guard let pending = pendingCloudAnalysis else { return }
        pendingCloudAnalysis = nil
        finalizeDeepAnalysisUnavailableCard(
            pending.messageID,
            intent: pending.intent,
            detail: "深度分析需要开启云端模式。重新发起时会再次询问。"
        )
    }

    /// 目标复盘路由的说明卡（复用深度分析不可用卡的落库形态）
    @MainActor
    func finalizeGoalReviewCard(_ aiMessageId: UUID, intent: String?, detail: String) {
        finalizeDeepAnalysisUnavailableCard(aiMessageId, intent: intent, detail: detail)
    }

    @MainActor
    private func finalizeDeepAnalysisUnavailableCard(_ aiMessageId: UUID, intent: String?, detail: String) {
        let title = "这次没有开始云端分析"
        let rendered = HoloRenderedAgentResult(
            title: title,
            summary: detail,
            sections: [],
            evidenceReferences: [],
            failure: .analysisFailed
        )
        chatRepo?.finalizeMessage(
            aiMessageId,
            finalContent: [title, detail].joined(separator: "\n"),
            intent: intent,
            extractedDataJSON: nil,
            parsedBatchJSON: nil,
            executionBatchJSON: nil,
            analysisContextJSON: nil,
            rawLogJSON: nil,
            agentResultJSON: Self.encodeAgentResult(rendered)
        )
    }

    private func bootstrapChatRepositoryIfNeeded() {
        guard chatRepo == nil, repositoryBootstrapTask == nil else { return }

        repositoryBootstrapTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let repo = ChatMessageRepository.shared
            self.bindRepository(repo)

            // 消息加载先行，让首屏尽早上屏；Agent 状态校准与孤儿清理并行在后台进行。
            // sync/cleanup 完成后会通过 Repository.updateSnapshot 回主线程刷新受影响消息，
            // 极端情况（崩溃恢复有孤儿 streaming）首屏可能短暂显示占位，随后自动收敛。
            await repo.loadCurrentSessionLightweightMessagesAsync(limit: self.initialHistoryLimit)
            self.hasLoadedMessages = true
            ChatOpenPerfProbe.shared.mark("hasLoadedMessages")
            self.reconcileInterruptedPlanningRuns()
            self.syncHasEarlierSessions()
            // 消息加载完成后刷新能力入口（此时 isTrulyEmptyConversation 可靠）
            self.refreshCapabilities()
            self.repositoryBootstrapTask = nil

            // 后台并行：校准 Agent job 状态 + 清理孤儿 streaming 消息（不阻塞首屏）
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 注意：syncRecoverableChatMessages 已会回填完成的 Agent 结果，
                // 这里跑一次即可拿到准确的 preserve 集合，无需重复执行。
                let preserved = await self.analysisService.syncRecoverableChatMessages(repository: repo)
                    .union(HoloPeriodReplayCoordinator.shared.recoverableMessageIDs())
                await repo.cleanupOrphanedStreamingMessagesOffMain(preserveMessageIDs: preserved)
                self.resumePausedAgentJobsIfNeeded()
            }
        }
    }

    private func ensureChatRepositoryReady() async {
        if let repositoryBootstrapTask {
            await repositoryBootstrapTask.value
            if chatRepo != nil, hasLoadedMessages {
                return
            }
        }

        let repo: ChatMessageRepository

        if let chatRepo {
            repo = chatRepo
        } else {
            repo = ChatMessageRepository.shared
            bindRepository(repo)
        }

        if !hasLoadedMessages {
            let preserved = await analysisService.syncRecoverableChatMessages(repository: repo)
                .union(HoloPeriodReplayCoordinator.shared.recoverableMessageIDs())
            await repo.cleanupOrphanedStreamingMessagesOffMain(preserveMessageIDs: preserved)
            await repo.loadCurrentSessionLightweightMessagesAsync(limit: initialHistoryLimit)
            // 上次确认流程若中途被杀，消息停在 confirming 态：对账防重复入账
            repo.reconcileInterruptedConfirmations()
            hasLoadedMessages = true
            syncHasEarlierSessions()
        }

        repositoryBootstrapTask = nil
    }

    private func bindRepository(_ repo: ChatMessageRepository) {
        guard chatRepo !== repo else { return }

        chatRepo = repo
        repo.responsePrewarmer = { texts in
            AIResponseParsedContentCache.prewarm(texts: texts)
        }
        repoMessagesCancellable = repo.$messages
            .receive(on: DispatchQueue.main)
            .sink { [weak self] messages in
                guard let self else { return }
                let visibleMessages = messages.filter { !$0.isSilentPeriodReplayArchive }
                self.messages = Self.annotateTimestampSeparators(visibleMessages)
                // 全局 isStreaming（输入锁语义）只由「当前请求」的生命周期管理
                // （sendMessage 置 true / concludeStreamingSession 收尾），不得从消息级
                // streaming 重建：Agent 等待网络/前台的消息会把它反复顶回 true，
                // 把用户锁在聊天框外（最长等到 30 分钟截止）。停止键的可见性
                // 由 hasActiveStreamingMessage（消息级）覆盖等待场景。
            }

        // 同步 hasEarlierSessions
        repo.$hasEarlierSessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                self?.hasEarlierSessions = value
            }
            .store(in: &cancellables)

        startObservingCoreDataChanges()
    }

    private func syncHasEarlierSessions() {
        hasEarlierSessions = chatRepo?.hasEarlierSessions ?? false
    }

    /// 预计算每条消息是否需要在其上方显示时间分隔条。
    /// 首条消息或距上一条 ≥ 5 分钟时显示。在数据进入列表前一次性算好，
    /// 让 ForEach 不再依赖 enumerated() 复制整个数组、也不在渲染期逐条判断时间差。
    private static func annotateTimestampSeparators(_ messages: [ChatMessageViewData]) -> [ChatMessageViewData] {
        guard !messages.isEmpty else { return messages }
        var result = messages
        for index in result.indices {
            let previous = index > 0 ? result[index - 1].timestamp : nil
            result[index].showsTimestampSeparator = ChatTimeStampSeparator.shouldShow(
                current: result[index].timestamp,
                previous: previous
            )
        }
        ChatMessageViewData.applyAIHeaderFlags(to: &result)
        return result
    }

    // MARK: - Configuration

    /// 切换 AI Provider
    func updateProvider(_ newProvider: AIProvider) {
        self.provider = newProvider
        checkConfiguration()
    }

    private func checkConfiguration() {
        isConfigured = true
    }

    // MARK: - Agent Continuation

    /// 从已完成的 Result 建立输入栏锚点。只保存身份和展示摘要，
    /// 真正执行时由 Runtime 重新读取 canonical Job / Result / Evidence。
    func startContinuation(from result: HoloRenderedAgentResult) {
        guard result.failure == nil,
              let parentJobID = result.agentJobID,
              let parentResultID = result.agentResultID else {
            errorMessage = String(localized: "这份历史分析缺少可追溯依据，请重新发起一次分析。")
            return
        }

        insightFollowUpDraft = nil
        continuationDraft = HoloAgentContinuationDraft(
            parentJobID: parentJobID,
            parentResultID: parentResultID,
            rootUserQuestion: result.rootUserQuestion
                ?? result.question
                ?? result.title,
            parentDomains: Array(Set(
                result.evidenceReferences.compactMap { $0.sourceModule?.rawValue }
            )).sorted(),
            parentRecommendations: (result.recommendations ?? []).map {
                HoloAgentContinuationDraft.RecommendationRef(
                    id: $0.id,
                    title: $0.title,
                    body: $0.body
                )
            },
            relation: .explain
        )
        errorMessage = nil
    }

    func clearContinuationDraft() {
        continuationDraft = nil
    }

    /// 桌面小组件「追问 Holo」入口：按 insightId 反查完整 MemoryInsight 挂载到输入栏承接条；
    /// 查不到（已被删除/同步未达/小组件示例卡片）时诚实降级为 fallbackPrefill，不伪造上下文。
    func prepareInsightFollowUp(id: UUID, fallbackPrefill: String?) {
        let repository = MemoryInsightRepository()
        guard let insight = repository.fetchAvailableInsight(id: id) else {
            insightFollowUpDraft = nil
            if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let fallback = fallbackPrefill, !fallback.isEmpty {
                inputText = fallback
            }
            return
        }

        let periodLabel: String
        switch insight.insightPeriodType {
        case .daily: periodLabel = String(localized: "每日观察")
        case .weekly: periodLabel = String(localized: "本周观察")
        case .monthly: periodLabel = String(localized: "月度洞察")
        default: periodLabel = String(localized: "生活观察")
        }

        let cards = insight.parsedCards.map {
            HoloInsightFollowUpContext.CardDigest(title: $0.title, body: $0.body)
        }
        let displayTitle = (cards.first?.title.isEmpty == false ? cards.first?.title : nil) ?? insight.title

        continuationDraft = nil
        insightFollowUpDraft = HoloInsightFollowUpContext(
            insightID: insight.id,
            periodLabel: periodLabel,
            periodRange: insight.formattedPeriodRange,
            title: displayTitle,
            summary: insight.summary,
            cards: cards
        )
        errorMessage = nil

        if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            inputText = String(localized: "展开说说这条发现，背后的具体数据是什么？")
        }
    }

    func clearInsightFollowUpDraft() {
        insightFollowUpDraft = nil
    }

    /// 结果卡「换范围」：以显式窗口重跑同一分析（.changeScope 追问）。
    /// 范围由 UI 直接注入（userOverride），不经文本解析，确定性 100%；
    /// 聊天里会落一条「换成近半年再看」的用户消息，链路与手动追问完全一致。
    func changeAnalysisScope(from result: HoloRenderedAgentResult, preset: AgentScopeChangePreset) async {
        guard result.failure == nil,
              let parentJobID = result.agentJobID,
              let parentResultID = result.agentResultID else {
            errorMessage = String(localized: "这份历史分析缺少可追溯依据，请重新发起一次分析。")
            return
        }
        continuationDraft = HoloAgentContinuationDraft(
            parentJobID: parentJobID,
            parentResultID: parentResultID,
            rootUserQuestion: result.rootUserQuestion
                ?? result.question
                ?? result.title,
            parentDomains: Array(Set(
                result.evidenceReferences.compactMap { $0.sourceModule?.rawValue }
            )).sorted(),
            parentRecommendations: (result.recommendations ?? []).map {
                HoloAgentContinuationDraft.RecommendationRef(
                    id: $0.id,
                    title: $0.title,
                    body: $0.body
                )
            },
            relation: .changeScope,
            overrideTimeRange: preset.timeRange()
        )
        errorMessage = nil
        inputText = preset.followUpText
        await sendMessage()
    }

    /// 显式锚定优先；没有锚定时，只在 4 小时内且包含明确承接词时自动继承最近 Result。
    /// “执行建议”交回原有动作确认链，避免分析 Agent 绕过确认直接改数据。
    private func resolvedContinuationDraft(for text: String, now: Date = Date()) -> HoloAgentContinuationDraft? {
        if var explicitDraft = continuationDraft {
            let relation = HoloAgentFollowUpRouter.classify(
                followUpText: text,
                parent: HoloAgentFollowUpParentContext(
                    parentDomains: explicitDraft.parentDomains,
                    hasRecommendations: !explicitDraft.parentRecommendations.isEmpty
                )
            )
            switch relation {
            case .newTopic:
                continuationDraft = nil
                return nil
            case .executeFromResult:
                explicitDraft.relation = .executeFromResult
            case .ambiguous:
                // 用户已主动点击“继续追问”，不要因为句子短而丢失锚点。
                explicitDraft.relation = .explain
            default:
                explicitDraft.relation = relation
            }
            return explicitDraft
        }

        // 隐式承接只允许锚定“最近一条已完成的助手回复”。如果中间已经有普通聊天，
        // 即使四小时内存在更早的 Agent Result，也不能跨过新话题回捞旧结果。
        guard let parentMessage = messages.reversed().first(where: {
            $0.role == "assistant" && !$0.isStreaming
        }), let result = parentMessage.agentResult,
              result.failure == nil,
              result.agentJobID != nil,
              result.agentResultID != nil else {
            return nil
        }

        var draft = HoloAgentContinuationDraft(
            parentJobID: result.agentJobID ?? "",
            parentResultID: result.agentResultID ?? "",
            rootUserQuestion: result.rootUserQuestion ?? result.question ?? result.title,
            parentDomains: Array(Set(
                result.evidenceReferences.compactMap { $0.sourceModule?.rawValue }
            )).sorted(),
            parentRecommendations: (result.recommendations ?? []).map {
                HoloAgentContinuationDraft.RecommendationRef(
                    id: $0.id,
                    title: $0.title,
                    body: $0.body
                )
            }
        )
        let relation = HoloAgentFollowUpRouter.implicitRelation(
            text: text,
            parent: HoloAgentFollowUpParentContext(
                parentDomains: draft.parentDomains,
                hasRecommendations: !draft.parentRecommendations.isEmpty
            ),
            parentCompletedAt: parentMessage.timestamp,
            now: now
        )
        guard let relation else { return nil }
        draft.relation = relation
        return draft
    }

    /// “执行建议”只转换成待确认的任务草案，不直接落库。
    /// 多条建议且用户未指明序号时先做确定性澄清，避免替用户猜。
    private func recommendationActionCommand(
        for draft: HoloAgentContinuationDraft,
        userText: String
    ) -> String? {
        guard let recommendation = selectedRecommendation(in: draft, userText: userText) else {
            return nil
        }
        return """
        创建一个待办草案，标题是“\(recommendation.title)”，补充说明是“\(recommendation.body)”。
        这条草案来自上一份分析建议；必须走现有确认流程，用户确认前不得写入任何数据。
        """
    }

    private func selectedRecommendation(
        in draft: HoloAgentContinuationDraft,
        userText: String
    ) -> HoloAgentContinuationDraft.RecommendationRef? {
        let recommendations = draft.parentRecommendations
        guard !recommendations.isEmpty else { return nil }
        if recommendations.count == 1 { return recommendations[0] }

        let normalized = userText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let exact = recommendations.first(where: {
            !$0.title.isEmpty && normalized.contains($0.title.lowercased())
        }) {
            return exact
        }

        let ordinalMarkers: [[String]] = [
            ["第一条", "第1条", "第 1 条", "建议1", "建议 1", "1号建议"],
            ["第二条", "第2条", "第 2 条", "建议2", "建议 2", "2号建议"],
            ["第三条", "第3条", "第 3 条", "建议3", "建议 3", "3号建议"],
            ["第四条", "第4条", "第 4 条", "建议4", "建议 4", "4号建议"],
            ["第五条", "第5条", "第 5 条", "建议5", "建议 5", "5号建议"]
        ]
        for (index, markers) in ordinalMarkers.enumerated()
            where index < recommendations.count
                && markers.contains(where: normalized.contains) {
            return recommendations[index]
        }
        return nil
    }

    private func recommendationSelectionClarification(
        for draft: HoloAgentContinuationDraft
    ) -> ConversationProcessResult {
        let titles = draft.parentRecommendations.prefix(5).enumerated().map {
            "\($0.offset + 1). \($0.element.title)"
        }.joined(separator: "\n")
        return ConversationProcessResult(
            finalText: String(localized: "这份分析有多条建议，请告诉我要执行哪一条，例如“执行第 2 条”。\n\n\(titles)"),
            parsedBatch: nil,
            executionBatch: nil,
            firstIntent: nil,
            firstExtractedData: nil,
            shouldStreamChat: false,
            analysisContext: nil,
            flexibleQueryResult: nil,
            shouldRouteToAgent: false
        )
    }

    private func safeActionHandoffFailure() -> ConversationProcessResult {
        ConversationProcessResult(
            finalText: String(localized: "我没能把这条建议可靠地转换成可确认的操作。你可以说“把第 2 条创建成待办”。"),
            parsedBatch: nil,
            executionBatch: nil,
            firstIntent: nil,
            firstExtractedData: nil,
            shouldStreamChat: false,
            analysisContext: nil,
            flexibleQueryResult: nil,
            shouldRouteToAgent: false
        )
    }

    // MARK: - Send Message

    // MARK: - 截图识别记账（Vision）

    /// 截图识别入口（docs/plans/2026-09-09-screenshot-receipt-billing-plan.md §4）。
    /// 独立发送分支：不嵌进 sendMessage 的文本分支（该分支已承载 contextPlan/Agent/
    /// 续问等多路分流）。两段式：第一段视觉调用出「图片理解单」；第二段把理解单
    /// 拼成自然语言走现有 coordinator 管道，落同一套 TransactionChatCard 确认流。
    /// 拒识（转账/外币/无关/低置信）直接落拒识气泡，不进管道——宁可问不瞎猜落库。
    func sendVisionMessage(rawImageData: Data, caption rawCaption: String) async {
        await sendVisionMessages(rawImages: [rawImageData], caption: rawCaption)
    }

    /// 截图识别多图合单入口（一期 M2）：1~4 张连续小票或超长截图合并为 1 次识别请求，不重复记账、不重复扣额度。
    func sendVisionMessages(rawImages: [Data], caption rawCaption: String) async {
        guard !rawImages.isEmpty, !isStreaming else { return }
        let rawImageData = rawImages[0]
        await retryConfigurationLoadIfNeeded()
        await ensureChatRepositoryReady()
        guard let chatRepo = chatRepo else { return }
        if !HoloAIFeatureFlags.aiDataProcessingConsentGranted {
            guard await HoloAIConsentCoordinator.shared.ensureConsent() else { return }
        }
        let caption = rawCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        errorMessage = nil
        trackOutgoingMessage(kind: "image")

        // 1. 压缩先行（后台线程，重活不占主线程）：完成后再落用户消息+缩略图，
        //    保持「缩略图先于气泡渲染存在」的既有时序（气泡探测不到文件=不显示图）
        var thumbnailJPEGs: [Data] = []
        for raw in rawImages.prefix(3) {
            if let compressed = await HoloVisionImagePipeline.compressedJPEGInBackground(from: raw) {
                thumbnailJPEGs.append(compressed)
            }
        }
        let defaultLabel = rawImages.count > 1
            ? String(localized: "[图片 ×\(rawImages.count)]")
            : String(localized: "[图片]")
        let displayText = caption.isEmpty ? defaultLabel : caption
        let userMessageId = chatRepo.addMessage(role: "user", content: displayText)
        if !thumbnailJPEGs.isEmpty {
            VisionImageStore.saveAll(thumbnailJPEGs, messageID: userMessageId)
        }

        // 2. AI 占位 + 流式状态（停止键/watchdog 复用既有机制）
        let aiMessageId = chatRepo.addStreamingMessage(role: "assistant", parentMessageId: userMessageId)
        isStreaming = true
        streamingText = String(localized: "正在看图…")
        activeStreamingMessageID = aiMessageId
        startStreamingWatchdog(aiMessageId: aiMessageId)

        currentTask = Task { [weak self] in
            guard let self = self else { return }
            var extracted = false
            do {
                // 方案 A 一阶段：一次压缩/切片供一二阶段共用，同 usageActionId 仅扣 1 次识图额度
                let usageActionId = UUID().uuidString
                let preparedJPEGs = await HoloVisionImagePipeline.preparedVisionJPEGPayloadsInBackground(from: rawImages)
                let preparation = try await ReceiptBookingCoordinator.shared.prepareFastVisionExtraction(
                    rawImages: rawImages,
                    precompressedJPEGs: preparedJPEGs,
                    caption: caption.isEmpty ? nil : caption,
                    operationID: aiMessageId,
                    usageActionId: usageActionId
                )
                extracted = true
                try Task.checkCancellation()

                // 拒识分流：资金流转/外币/清单/未支付/无关/低置信 → 诚实拒识气泡
                if let rejection = preparation.rejectionText {
                    HoloProductAnalytics.shared.receiptOutcome(aiMessageId, step: "extract", result: "rejected")
                    self.chatRepo?.finalizeMessage(
                        aiMessageId,
                        finalContent: rejection,
                        intent: nil,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        rawLogJSON: nil
                    )
                    self.concludeStreamingSession(aiMessageId: aiMessageId)
                    return
                }

                // 防重软提示（拍板 9：只提示不阻断），独立消息不入卡片流
                // 待收款转账/红包（2026-11-06 东林拍板照常记，被退回自己删）同样走独立提示，同一说法只提示一次
                var awaitingReceiptHints: [String] = []
                for transaction in preparation.understanding.transactions where transaction.transfer?.awaitingReceipt == true {
                    let hint = HoloVisionTransferInfo.awaitingReceiptHint(isIncome: transaction.isIncome)
                    if !awaitingReceiptHints.contains(hint) { awaitingReceiptHints.append(hint) }
                }
                for hint in preparation.duplicateHints + awaitingReceiptHints {
                    _ = chatRepo.addMessage(role: "assistant", content: hint)
                }
                if let accountID = preparation.matchedAccountID {
                    self.visionAccountByMessageID[aiMessageId] = accountID
                }

                // 判断是否需要触发方案 A 二阶段商品明细异步拆解
                let singleExpenseTx = preparation.understanding.transactions.count == 1
                    ? preparation.understanding.transactions.first
                    : nil
                let inlineDetail = singleExpenseTx?.receiptDetail
                if let inlineDetail, inlineDetail.items.count >= 2 {
                    ReceiptLineItemDraftStore.shared.save(inlineDetail, forMessageID: aiMessageId)
                }
                let expectsAsyncLineItems: Bool = {
                    guard let tx = singleExpenseTx, !tx.isIncome, tx.transfer == nil else { return false }
                    if let inlineDetail, inlineDetail.items.count >= 2 { return false }
                    return preparation.understanding.hasLineItems == true
                        || (preparation.understanding.items?.count ?? 0) >= 2
                        || rawImages.count >= 2
                        || preparedJPEGs.count >= 2
                }()

                // 彻底移除二段通用意图 LLM：直接由理解单确定性构建记账卡片（-3.4s 且 100% 根治误建任务）
                let built = await VisionChatExecutionBuilder.build(
                    understanding: preparation.understanding,
                    caption: caption.isEmpty ? nil : caption,
                    expectsAsyncLineItems: expectsAsyncLineItems
                )
                try Task.checkCancellation()

                let finalBatch = built.executionBatch
                let items = finalBatch.items.filter { $0.intent.isFinance }
                let result = items.contains { $0.renderData?["confirmationStatus"] == "pending" }
                    ? "needs_review" : (items.contains { $0.didExecute && $0.linkedEntityId != nil } ? "saved" : "unresolved")
                HoloProductAnalytics.shared.receiptOutcome(aiMessageId, step: "route", result: result)
                self.chatRepo?.finalizeMessage(
                    aiMessageId,
                    finalContent: built.finalText,
                    intent: built.parseBatch.items.first?.intent.rawValue,
                    extractedDataJSON: Self.encodeExtractedData(built.parseBatch.items.first?.extractedData),
                    parsedBatchJSON: Self.encodeParseBatch(built.parseBatch),
                    executionBatchJSON: Self.encodeExecutionBatch(finalBatch),
                    rawLogJSON: nil
                )
                self.concludeStreamingSession(aiMessageId: aiMessageId)

                // 方案 A 二阶段：不阻塞主账单确认，后台极限瘦身拆解商品明细并回填
                if expectsAsyncLineItems, let singleExpenseTx, !preparedJPEGs.isEmpty {
                    let merchantHint = singleExpenseTx.note ?? preparation.understanding.merchant
                    let paidHint = singleExpenseTx.amount
                    let captionHint = caption.isEmpty ? nil : caption
                    self.launchAsyncLineItemsEnrichment(
                        forMessageID: aiMessageId,
                        jpegs: preparedJPEGs,
                        usageActionId: usageActionId,
                        paidTotal: paidHint,
                        merchant: merchantHint,
                        caption: captionHint
                    )
                }
            } catch is CancellationError {
                if extracted { HoloProductAnalytics.shared.receiptOutcome(aiMessageId, step: "route", result: "cancelled") }
                // 用户点停止：占位消息已由 cancelStreaming 收尾，这里只防旧 Task 晚归覆盖
                if self.activeStreamingMessageID == aiMessageId {
                    self.chatRepo?.finishStreaming(aiMessageId, finalContent: self.streamingText)
                }
            } catch {
                if extracted { HoloProductAnalytics.shared.receiptOutcome(aiMessageId, step: "route", result: "failed") }
                guard self.activeStreamingMessageID == aiMessageId else { return }
                self.logger.error("截图识别失败：\(error.localizedDescription)")
                if let quotaError = error as? HoloQuotaError {
                    self.errorMessage = quotaError.userMessage
                    self.chatRepo?.finalizeMessage(
                        aiMessageId,
                        finalContent: quotaError.userMessage,
                        intent: nil,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        messageType: .quotaExhausted
                    )
                    Task { await HoloSubscriptionService.shared.refreshStatus() }
                } else {
                    let userMessage: String
                    if let visionError = error as? HoloVisionExtractionService.VisionError {
                        userMessage = visionError.userMessage
                    } else {
                        userMessage = HoloAIUserErrorMapper.message(for: error)
                    }
                    self.errorMessage = userMessage
                    self.chatRepo?.finishStreaming(aiMessageId, finalContent: userMessage)
                }
                if self.activeStreamingMessageID == aiMessageId {
                    self.concludeStreamingSession(aiMessageId: aiMessageId)
                }
            }
        }
    }

    /// 方案 A 二阶段：后台异步拆解购物小账商品明细（与主账单确认解耦）。
    /// - 卡片仍待确认：落盘至 ReceiptLineItemDraftStore，回填「含 N 件 · 核对明细 ›」；
    /// - 用户已抢先确认入账：直接挂回已建主账单，刷新卡片为「查看明细 ›」；
    /// - 用户已取消/删除：静默丢弃；
    /// - 识别无明细或失败：收起「正在拆解…」状态条，不打扰主账单。
    private func launchAsyncLineItemsEnrichment(
        forMessageID messageID: UUID,
        jpegs: [Data],
        usageActionId: String,
        paidTotal: Double?,
        merchant: String?,
        caption: String?
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let detail: HoloVisionReceiptDetail?
            do {
                detail = try await HoloVisionExtractionService.shared.extractLineItems(
                    precompressedJPEGs: jpegs,
                    usageActionId: usageActionId,
                    paidTotal: paidTotal,
                    merchant: merchant,
                    caption: caption
                )
            } catch {
                self.logger.info("异步拆解商品明细跳过（msg \(messageID, privacy: .public)）：\(error.localizedDescription)")
                self.clearLoadingLineItemsState(forMessageID: messageID)
                return
            }

            guard let currentBatch = self.latestExecutionBatch(for: messageID),
                  let idx = currentBatch.items.firstIndex(where: { $0.intent.isFinance }) else {
                return
            }
            let item = currentBatch.items[idx]
            var rd = item.renderData ?? [:]
            let status = rd["confirmationStatus"]

            if status == "cancelled" {
                ReceiptLineItemDraftStore.shared.remove(forMessageID: messageID)
                return
            }

            guard let detail, detail.items.count >= 2 else {
                self.clearLoadingLineItemsState(forMessageID: messageID)
                return
            }

            if status == "confirmed",
               let txID = (rd["transactionId"] ?? item.linkedEntityId).flatMap(UUID.init(uuidString:)),
               let tx = FinanceRepository.shared.findTransaction(by: txID) {
                if let summary = ReceiptLineItemAttachmentService.persistVisionDetail(
                    detail,
                    forTransactionID: txID,
                    parentCategoryID: tx.category?.id,
                    purchasedAt: tx.date,
                    postNotification: true
                ) {
                    rd["receiptLineItemsStatus"] = "ready"
                    rd["receiptItemCount"] = String(summary.itemCount)
                    if !summary.topCategoryNames.isEmpty {
                        rd["receiptCategorySummary"] = summary.topCategoryNames.joined(separator: " / ")
                    }
                    if summary.needsReviewCount > 0 {
                        rd["receiptNeedsReviewCount"] = String(summary.needsReviewCount)
                    } else {
                        rd.removeValue(forKey: "receiptNeedsReviewCount")
                    }
                    if detail.allocationMode == "partial_with_residual" {
                        rd["receiptWarningReason"] = "partial_receipt_residual"
                    }
                } else {
                    rd["receiptLineItemsStatus"] = "none"
                }
            } else {
                ReceiptLineItemDraftStore.shared.save(detail, forMessageID: messageID)
                VisionChatExecutionBuilder.applyReceiptDetailMetadata(detail, into: &rd)
            }

            var updatedItems = currentBatch.items
            updatedItems[idx] = AIExecutionItem(
                id: item.id,
                parseItemId: item.parseItemId,
                intent: item.intent,
                status: item.status,
                summaryText: item.summaryText,
                renderData: rd,
                linkedEntityType: item.linkedEntityType,
                linkedEntityId: item.linkedEntityId,
                errorText: item.errorText
            )
            let updatedBatch = AIExecutionBatch(
                mode: currentBatch.mode,
                items: updatedItems,
                finalText: currentBatch.finalText
            )
            let existingMessage = self.messages.first(where: { $0.id == messageID })
            self.chatRepo?.updateMessageMetadata(
                messageID,
                intent: existingMessage?.intent ?? item.intent.rawValue,
                extractedDataJSON: Self.encodeExtractedData(existingMessage?.extractedDataDictionary),
                parsedBatchJSON: Self.encodeParseBatch(existingMessage?.parsedBatch),
                executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
            )
        }
    }

    private func clearLoadingLineItemsState(forMessageID messageID: UUID) {
        guard let currentBatch = latestExecutionBatch(for: messageID),
              let idx = currentBatch.items.firstIndex(where: { $0.intent.isFinance }) else {
            return
        }
        let item = currentBatch.items[idx]
        guard item.renderData?["receiptLineItemsStatus"] == "loading" else { return }
        var rd = item.renderData ?? [:]
        rd["receiptLineItemsStatus"] = "none"
        var updatedItems = currentBatch.items
        updatedItems[idx] = AIExecutionItem(
            id: item.id,
            parseItemId: item.parseItemId,
            intent: item.intent,
            status: item.status,
            summaryText: item.summaryText,
            renderData: rd,
            linkedEntityType: item.linkedEntityType,
            linkedEntityId: item.linkedEntityId,
            errorText: item.errorText
        )
        let updatedBatch = AIExecutionBatch(
            mode: currentBatch.mode,
            items: updatedItems,
            finalText: currentBatch.finalText
        )
        let existingMessage = messages.first(where: { $0.id == messageID })
        chatRepo?.updateMessageMetadata(
            messageID,
            intent: existingMessage?.intent ?? item.intent.rawValue,
            extractedDataJSON: Self.encodeExtractedData(existingMessage?.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(existingMessage?.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    // MARK: - 产品埋点（AI 交互，字典 v2）

    /// 本进程内最近一次记过 ai_conversation_started 的分析会话键。会话 ID 每次前台激活换新
    ///（HoloAnalyticsSession），自然得到「每次使用 App 首次发 AI 消息记一次」；
    /// 与 app_session_start 相除即 AI 渗透率。无会话时用哨兵键，保证首条消息必记。
    private static var lastConversationTrackedKey: String?

    /// 用户消息真正发出时调用（本地拦截分支如草案待确认提示不计）：
    /// 首条消息补记会话开始，再记消息本身；kind=text/image/report_followup
    private func trackOutgoingMessage(kind: String) {
        let key = HoloAnalyticsSession.currentId ?? "no-session"
        if key != Self.lastConversationTrackedKey {
            Self.lastConversationTrackedKey = key
            HoloProductAnalytics.shared.track(.aiConversationStarted)
        }
        HoloProductAnalytics.shared.track(.aiMessageSent, ["kind": kind])
    }

    func sendMessage() async {
        // 一条流式回复进行中时禁止再发：并发发送会互相覆盖 currentTask/activeStreamingMessageID，
        // 两条气泡还会显示同一段交叉串流内容（发送按钮已切换为停止键，这里挡住键盘回车等旁路入口）
        guard !isStreaming else { return }
        await retryConfigurationLoadIfNeeded()
        await ensureChatRepositoryReady()
        guard let chatRepo = chatRepo else { return }
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        if !HoloAIFeatureFlags.aiDataProcessingConsentGranted {
            guard await HoloAIConsentCoordinator.shared.ensureConsent() else { return }
        }

        // 发送路由统一决策：显式场景 > 规划续答 > 草案待确认 > 常规意图识别。
        // 显式场景命中时规划会话让位（取消有气泡交代），深度分析不再被吞（2026-09-19）。
        // 场景意图必须在 inputText 置空前捕获：didSet 会把清空视为「用户删光预填=
        // 放弃场景」解除绑定（4764ad2849），先清后取会让每次显式场景发送都退回
        // 常规意图识别（2026-10-25 埋点冒烟实锤回归）。
        let explicitScenario = consumeExplicitScenarioIntent(for: text)
        consumeEditingMessageBeforeResend(chatRepo: chatRepo)
        inputText = ""
        errorMessage = nil
        // 上一轮的记忆署名提示随新一轮发送收起（提示不再 3 秒自动消失后，
        // 由发送动作负责生命周期：核对入口保留完整一轮）。
        memoryNotice = nil

        // 目标规划分流。会话可能因页面重建（切 Tab / 杀 App）丢失，先从持久化恢复：
        // 恢复失败就当普通消息走路由，不再让回答掉进意图识别被误判成建任务（2026-09-18）
        if activeGoalPlanningSession == nil, goalDraftForReview == nil {
            restoreActiveGoalPlanningIfNeeded()
        }

        switch Self.resolveSendRoute(
            text: text,
            explicitScenario: explicitScenario,
            planningStatus: activeGoalPlanningSession?.status,
            hasDraftForReview: goalDraftForReview != nil
        ) {
        case .explicitDeepAnalysis(let scenario):
            if activeGoalPlanningSession != nil || goalDraftForReview != nil {
                cancelGoalPlanning()
            }
            // 产品埋点：深度洞察发起（消耗 Plus 额度；消息本身在下方统一记 ai_message_sent）
            HoloProductAnalytics.shared.track(.aiDeepReportRequested, ["scenario": scenario.rawValue])
        case .goalPlanningReply:
            if let session = activeGoalPlanningSession {
                trackOutgoingMessage(kind: "text")
                await handleGoalPlanningReply(text, session: session)
            }
            return
        case .goalDraftPendingNotice:
            // 落到气泡告知：此分支此前只写 errorMessage（无界面消费点），用户看到的是
            // 「发送没反应」（09-18 模拟器 QA 实锤）。输入文字放回输入框。
            // 保持默认 .normal 类型：goalPlanning 类型会撞草案卡归属条件（最新一条 AI
            // 规划消息），拦截一次堆一张卡（09-18 QA 复验实锤）。
            _ = chatRepo.addMessage(
                role: "assistant",
                content: String(localized: "目标草案正在等你确认。先处理上面的草案卡：点开可以查看、保存或重新生成。")
            )
            inputText = text
            return
        case .regular:
            if continuationDraft == nil, insightFollowUpDraft == nil,
               handlePendingQuantityReply(text, chatRepo: chatRepo) { return }
            break
        }

        // 1. 保存用户消息
        let activeInsightFollowUp = self.insightFollowUpDraft
        if activeInsightFollowUp != nil {
            self.insightFollowUpDraft = nil
        }
        let messageKind: String = {
            if continuationDraft != nil { return "report_followup" }
            if activeInsightFollowUp != nil { return "insight_followup" }
            return "text"
        }()
        trackOutgoingMessage(kind: messageKind)
        let userMessageId = chatRepo.addMessage(role: "user", content: text)
        lastSentUserText = text

        // Matter-scoped Chat：冻结请求级上下文——消息关联、回答注入、回答后对账共用同一 matterID；
        // 回答期间用户切换 Matter 时，迟到对账按原请求上下文校验，不写入新 Matter（§8.6）。
        let requestMatterContext = matterChatContext.active
        if let matterContext = requestMatterContext {
            pendingReconciliationContext = matterContext
            Task { [weak self] in
                _ = try? await HoloMatterRepository.shared.addLink(
                    matterID: matterContext.matterID,
                    entityType: .chatMessage,
                    entityID: userMessageId.uuidString,
                    role: .conversation,
                    origin: .system
                )
                _ = self // 保持 weak 语义明确
            }
        }

        // 2. 创建 AI 占位消息
        let aiMessageId = chatRepo.addStreamingMessage(role: "assistant", parentMessageId: userMessageId)

        // 3. 处理用户输入
        isStreaming = true
        streamingText = ""
        activeStreamingMessageID = aiMessageId

        startStreamingWatchdog(aiMessageId: aiMessageId)

        currentTask = Task { [weak self] in
            guard let self = self else { return }
            let keepsAgentMessageActive = false

            do {
                // 仅构建意图识别最小上下文（<10ms），避免全库串行无用功；
                // 真正进入自由对话 / 分析 / 周计划时再按需补全全量 UserContext。
                let needsIntentContext = explicitScenario == nil
                var userContext: UserContext
                if needsIntentContext {
                    userContext = await UserContextBuilder.shared.buildIntentContext()
                    userContext.recentLinkedTask = self.resolveRecentLinkedTask()
                    userContext.insightFollowUp = activeInsightFollowUp
                } else {
                    userContext = .empty
                    userContext.insightFollowUp = activeInsightFollowUp
                }

                // 活跃规划会话检测：过滤流式占位，只看已定稿的历史消息
                let activePlanningRunID = self.latestUnresolvedContextPlanRunID()

                // ENERGY: 锁定检查预留位

                // 用户明确从 Result 发起或当前会话存在高置信承接词时，
                // 直接进 Agent，不再让一次意图识别失败切断追问链。
                // 场景显式发送（sendMessage 开头已消费判定）最优先：问句未改写时
                // 确定性进深度分析，不过意图识别、不吃本地会话状态（2026-09-19）。
                let resolvedContinuation = explicitScenario == nil
                    ? self.resolvedContinuationDraft(for: text)
                    : nil
                if resolvedContinuation != nil {
                    self.continuationDraft = nil
                }
                let continuation = resolvedContinuation?.relation == .executeFromResult
                    ? nil
                    : resolvedContinuation

                // 报告追问血统盖章（对齐 2026-11-01 追问链路原型）：用户消息与
                // 生成中占位消息都带上根报告提问——生成完成前（continuationMetadata
                // 尚未随结果返回）聊天侧就能认出这是对哪份报告的追问。
                if let rootQuestion = continuation?.rootUserQuestion, !rootQuestion.isEmpty {
                    let parentResultID = continuation?.parentResultID
                    self.chatRepo?.stampContinuationRoot(userMessageId, rootQuestion: rootQuestion, parentResultID: parentResultID)
                    self.chatRepo?.stampContinuationRoot(aiMessageId, rootQuestion: rootQuestion, parentResultID: parentResultID)
                }
                // 规划运行态（§6.2）：首个进度事件把占位消息升级为 .contextPlan 运行卡，
                // 阶段迁移经 RunController 守卫（revision 单调 + 终态锁）后原子落盘；
                // 退出重进按持久化信封渲染同一张卡，不再依赖全局 isStreaming 推断。
                let planningRunBox = HoloContextPlanRunBox()
                let progressPersist: (UUID, String?) -> Void = { messageID, runJSON in
                    Task { @MainActor in
                        // 终态保护：取消/失败/完成后，排队中的旧阶段写不再覆盖（§5.1）。
                        if let current = self.messages.first(where: { $0.id == messageID }),
                           let currentEnvelope = HoloContextPlanRunController.decode(current.contextPlanRunJSON),
                           currentEnvelope.stage.isTerminal {
                            return
                        }
                        self.chatRepo?.updateContextPlanRun(messageID, runJSON: runJSON, messageType: .contextPlan)
                    }
                }
                let planningProgressHandler: (HoloContextPlanStage, HoloContextPlanRouteSource?, String?) -> Void = { stage, source, reason in
                    // 协调器回调来自非隔离上下文：切回主线程操作状态与仓库。
                    Task { @MainActor in
                        if let run = planningRunBox.value {
                            run.advance(to: stage, routeSource: source, routeReasonCode: reason)
                        } else {
                            let envelope = HoloContextPlanRunEnvelope(
                                runID: aiMessageId.uuidString,
                                assistantMessageID: aiMessageId,
                                stage: stage,
                                routeSource: source,
                                routeReasonCode: reason
                            )
                            let run = HoloContextPlanRunController(envelope: envelope, persist: progressPersist)
                            planningRunBox.set(run)
                            progressPersist(aiMessageId, HoloContextPlanRunController.encode(envelope))
                        }
                    }
                }
                let processResult: ConversationProcessResult
                if explicitScenario != nil {
                    // 场景显式发送：确定性路由进深度分析 Agent（quota 预检/云端轨道
                    // 由下方 shouldRouteToAgent 分支统一承接）
                    processResult = ConversationProcessResult(
                        finalText: "",
                        parsedBatch: nil,
                        executionBatch: nil,
                        firstIntent: .queryAnalysis,
                        firstExtractedData: nil,
                        shouldStreamChat: false,
                        analysisContext: nil,
                        flexibleQueryResult: nil,
                        shouldRouteToAgent: true
                    )
                } else if continuation != nil {
                    processResult = ConversationProcessResult(
                        finalText: "",
                        parsedBatch: nil,
                        executionBatch: nil,
                        firstIntent: .queryAnalysis,
                        firstExtractedData: nil,
                        shouldStreamChat: false,
                        analysisContext: nil,
                        flexibleQueryResult: nil,
                        shouldRouteToAgent: true
                    )
                } else if let actionDraft = resolvedContinuation,
                          actionDraft.relation == .executeFromResult {
                    if let actionCommand = self.recommendationActionCommand(
                        for: actionDraft,
                        userText: text
                    ) {
                        let handoff = try await self.coordinator.process(
                            text: actionCommand,
                            userContext: userContext,
                            provider: self.provider
                        )
                        // 结果建议的执行面只允许“单个创建待办”进入现有确认卡。
                        // 如果模型把建议正文误识别成删除、记账、多动作或查询，一律拒绝交付。
                        let isSingleTaskDraft = handoff.parsedBatch?.items.count == 1
                            && handoff.firstIntent == .createTask
                            && !handoff.shouldRouteToAgent
                            && !handoff.shouldStreamChat
                        processResult = isSingleTaskDraft
                            ? handoff
                            : self.safeActionHandoffFailure()
                    } else {
                        processResult = self.recommendationSelectionClarification(for: actionDraft)
                    }
                } else if HoloServerFeatureFlags.chatAgentV1,
                          activePlanningRunID == nil,
                          !Self.isExplicitTodayReliefRequest(text),
                          await LocalIntentFastPath.matchLive(text: text) == nil,
                          let agentTransport = self.provider as? any ChatAgentTransport {
                    // 原生 Tool Calling 自由对话双轨新通道（1.2.3+，受服务端 chatAgentV1 开关管控；
                    // 关闸即 100% 回落下方既有 coordinator 老轨道，零回归）。
                    try await self.runChatAgentTurn(
                        text: text,
                        userMessageId: userMessageId,
                        aiMessageId: aiMessageId,
                        chatRepo: chatRepo,
                        transport: agentTransport
                    )
                    return
                } else {
                    // 通过 Coordinator 处理（支持多动作）
                    processResult = try await self.coordinator.process(
                        text: text,
                        userContext: userContext,
                        provider: self.provider,
                        activePlanningRunID: activePlanningRunID,
                        planningProgress: planningProgressHandler,
                        contextPlanCloudAsync: HoloContextChatPlanner.isCloudAsyncEnabled
                    )
                }
                try Task.checkCancellation()

                // 云端异步规划已启动（§5.3）：流式会话立即收尾（输入不锁死），
                // 轮询/领取/ack 由独立任务接管；运行卡按真实阶段推进。
                if let cloudStart = processResult.contextPlanCloudStart {
                    // 云端任务接管即注册推送（「个性化规划已就绪」通知；拒绝不影响规划）——
                    // 2026-11-02 实锤：规划路径此前从不注册，完成推送无处可发。
                    #if canImport(UIKit)
                    HoloCloudPushTokenService.shared.requestAuthorizationAndRegister()
                    #endif
                    planningRunBox.value?.advance(to: .uploadingContext, cloudTaskID: cloudStart.cloudTaskID)
                    planningRunBox.value?.advance(to: .cloudPlanning)
                    let runController = planningRunBox.value
                    let pollTask = Task { [weak self] in
                        guard let self else { return }
                        await self.pollCloudPlanningRun(
                            cloudStart,
                            aiMessageId: aiMessageId,
                            runController: runController
                        )
                    }
                    cloudPlanningPollTasks[aiMessageId] = pollTask
                    self.concludeStreamingSession(aiMessageId: aiMessageId)
                    return
                }

                // 「今天减负」候选卡（只读；采用走卡片按钮/PlanService，§12）
                if let reliefCandidate = processResult.todayReliefCandidate {
                    let envelope = TodayReliefCardEnvelope(
                        schemaVersion: TodayReliefCardEnvelope.schema,
                        scopeKey: reliefCandidate.scope.scopeKey,
                        payload: reliefCandidate.payload,
                        newTaskTitle: reliefCandidate.newTaskTitle,
                        expectedHeads: reliefCandidate.expectedHeads,
                        createdAt: Date()
                    )
                    self.chatRepo?.finalizeMessage(
                        aiMessageId,
                        finalContent: TodayReliefChatCard.summaryText(for: reliefCandidate.payload),
                        intent: AIIntent.todayRelief.rawValue,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        analysisContextJSON: nil,
                        rawLogJSON: nil,
                        todayReliefJSON: envelope.encode(),
                        messageType: .todayRelief
                    )
                    self.concludeStreamingSession(aiMessageId: aiMessageId)
                    return
                }

                // 个人情境规划产出：草案卡消息（只读，不写业务事项；保存走卡片按钮）
                if let planOutcome = processResult.contextPlanOutcome {
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    // 编码失败不允许「就绪无方案」定稿（try? 静默曾留死状态）：诚实失败。
                    guard let draftData = try? encoder.encode(planOutcome.draft),
                          let draftJSON = String(data: draftData, encoding: .utf8),
                          !draftJSON.isEmpty
                    else {
                        logger.error("PLAN-DIAG 本地草案编码失败，落诚实失败")
                        planningRunBox.value?.fail(code: "PLANNING_DRAFT_ENCODE_FAILED")
                        let failedRunJSON = planningRunBox.value.flatMap { HoloContextPlanRunController.encode($0.envelope) }
                        self.chatRepo?.finalizeMessage(
                            aiMessageId,
                            finalContent: String(localized: "这次的个性化规划没有完成（结果保存失败）。这条回答不是个性化方案，重新发送刚才的话即可再试。"),
                            intent: nil,
                            extractedDataJSON: nil,
                            parsedBatchJSON: nil,
                            executionBatchJSON: nil,
                            analysisContextJSON: nil,
                            rawLogJSON: nil,
                            contextPlanRunJSON: failedRunJSON,
                            messageType: .contextPlan
                        )
                        self.concludeStreamingSession(aiMessageId: aiMessageId)
                        return
                    }
                    // 运行卡终态：换真实 runID + draftReady；同一消息原位转方案卡（§6.2）。
                    // draftReady 信封不单独落盘，与草案同笔原子定稿（2026-09-20）。
                    planningRunBox.value?.completeDraft(finalRunID: planOutcome.runID)
                    let finalRunJSON = planningRunBox.value.flatMap { HoloContextPlanRunController.encode($0.envelope) }
                    self.chatRepo?.finalizeMessage(
                        aiMessageId,
                        finalContent: planOutcome.draft.answerText,
                        intent: AIIntent.contextualPlanning.rawValue,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        analysisContextJSON: nil,
                        rawLogJSON: nil,
                        contextPlanJSON: draftJSON,
                        contextPlanRunJSON: finalRunJSON,
                        messageType: .contextPlan
                    )
                    self.concludeStreamingSession(aiMessageId: aiMessageId)
                    return
                }

                // 规划已路由但失败：显式降级定稿（实施方案 §5.4），绝不静默续走普通流式
                // 回答伪装成「没触发过规划」。运行卡同步落失败终态，普通文本承载交代文案。
                if let planningFailure = processResult.contextPlanningFailure {
                    planningRunBox.value?.fail(code: planningFailure.code)
                    let failedRunJSON = planningRunBox.value.flatMap { HoloContextPlanRunController.encode($0.envelope) }
                    self.chatRepo?.finalizeMessage(
                        aiMessageId,
                        finalContent: planningFailure.userMessage,
                        intent: nil,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        rawLogJSON: nil,
                        contextPlanRunJSON: failedRunJSON,
                        messageType: .contextPlan
                    )
                    self.concludeStreamingSession(aiMessageId: aiMessageId)
                    return
                }

                // ENERGY: 能量检查预留位

                // 深度 Agent 分流（Phase 6.2）：命中则启动本地 Agent，不走流式分析
                if processResult.shouldRouteToAgent {
                    // 额度预检（先验票再进场）：deepAnalysis 池余量为 0 时直接落地付费墙卡片，
                    // 不进「分析中」转圈态。余量在每次 AI 请求成功后自动刷新，一般准确；
                    // 数据缺失（nil）或刚好过期时放行，由后端拦截 + 终态额度卡片兜底。
                    if let remaining = HoloEntitlementState.shared.quotas["deepAnalysis"]?.remaining,
                       remaining <= 0 {
                        self.chatRepo?.finalizeMessage(
                            aiMessageId,
                            finalContent: HoloQuotaError.deepAnalysisExhaustedMessage(
                                isPlusActive: HoloEntitlementState.shared.isPlusActive
                            ),
                            intent: processResult.firstIntent?.rawValue,
                            extractedDataJSON: nil,
                            parsedBatchJSON: nil,
                            executionBatchJSON: nil,
                            analysisContextJSON: nil,
                            rawLogJSON: nil,
                            agentResultJSON: nil,
                            messageType: .quotaExhausted
                        )
                        self.concludeStreamingSession(aiMessageId: aiMessageId)
                        return
                    }
                    // 周计划：数据充分度前置（不足时不烧 Agent，诚实提示缺什么）
                    let isWeeklyPlanning = processResult.firstIntent == .weeklyPlanning
                    if isWeeklyPlanning {
                        let check = LifePlanGenerationService.checkDataSufficiency()
                        guard check.sufficient else {
                            let missing = check.missing.joined(separator: "、")
                            self.chatRepo?.finalizeMessage(
                                aiMessageId,
                                finalContent: String(localized: "这周你的记录还不够，我先不装懂。\n\n近 7 天还缺：\(missing)。再记几天，我就能给出有依据的本周重点，而不是一份谁都能用的通用计划。"),
                                intent: processResult.firstIntent?.rawValue,
                                extractedDataJSON: nil,
                                parsedBatchJSON: nil,
                                executionBatchJSON: nil,
                                analysisContextJSON: nil,
                                rawLogJSON: nil
                            )
                            self.concludeStreamingSession(aiMessageId: aiMessageId)
                            return
                        }
                    }
                    self.streamingWatchdogTask?.cancel()
                    self.streamingWatchdogTask = nil
                    self.chatRepo?.setAnalysisLoadingState(
                        aiMessageId,
                        intent: processResult.firstIntent?.rawValue ?? "query_analysis",
                        analysisContext: nil
                    )
                    let initialStatus = HoloAgentChatStatus(
                    title: isWeeklyPlanning ? String(localized: "Holo 正在为你的本周计划分析数据…") : String(localized: "Holo 正在深度分析中…"),
                    detail: String(localized: "可以离开当前页面；系统支持时会继续处理，中止后会保留进度并在回到 App 后恢复。"),
                        keepsMessageStreaming: true,
                        showsActivityIndicator: true
                    )
                    self.chatRepo?.updateAgentMessageProgress(aiMessageId, status: initialStatus)
                    self.streamingText = initialStatus.messageContent
                    // P2 步骤实时化：等待期间低频轮询当前步骤文案，前台卡片不再静止
                    // （2s 间隔本地读，成本可忽略；终态由下方主路径落地，轮询天然停止）
                    let progressPoller = Task { [weak self] in
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .seconds(2))
                            guard let self else { return }
                            await self.analysisService.refreshLiveProgress(sourceMessageID: aiMessageId)
                        }
                    }
                    // 云端独占轨道（2026-09-11 拍板）：深度分析只走云端，失败落诚实卡片
                    // 不再回落本地。追问上云 + 周计划上云（2026-11-10 东林拍板本地分析
                    // 软退役）：分析类追问（executeFromResult 已在上方分流处置 nil）与
                    // 周计划固定问句同样走云端轨道，本地分析入口至此全部收口。
                    // 显式场景随问题上云（P1 冻结任务）：改写问句不丢场景。
                    if isWeeklyPlanning {
                        // 周计划：固定问句走云端深度分析，完成后从消息库读回 rendered
                        // 组装计划卡；云端不可用/失败=诚实卡片，不回落本地。
                        let weeklyQuestion = "汇总我最近一周的生活数据快照：任务完成与逾期、习惯打卡、支出结构、睡眠与活动、想法主题；列出其中显著的变化与异常（附数据依据）。不需要深挖单个域，快照汇总即可，供制定本周生活计划使用"
                        let cloudFinished = await self.runCloudOnlyAnalysis(
                            question: weeklyQuestion,
                            aiMessageId: aiMessageId,
                            intent: processResult.firstIntent?.rawValue
                        )
                        progressPoller.cancel()
                        if cloudFinished {
                            if let rendered = await self.chatRepo?.loadRenderedResultByMessageID(aiMessageId),
                               rendered.failure == nil {
                                let fullUserContext = await UserContextBuilder.shared.buildContext()
                                await self.finalizeWeeklyPlanning(
                                    aiMessageId: aiMessageId,
                                    rendered: rendered,
                                    intent: processResult.firstIntent?.rawValue,
                                    userContext: fullUserContext
                                )
                            } else if await self.chatRepo?.loadRenderedResultByMessageID(aiMessageId) == nil {
                                // 云端已终局但结果读不回（竞态/损坏）：诚实失败，不留转圈
                                self.chatRepo?.finalizeMessage(
                                    aiMessageId,
                                    finalContent: "本周计划的数据分析没有完成，重新发起即可重试。",
                                    intent: processResult.firstIntent?.rawValue,
                                    extractedDataJSON: nil,
                                    parsedBatchJSON: nil,
                                    executionBatchJSON: nil,
                                    analysisContextJSON: nil,
                                    rawLogJSON: nil,
                                    agentResultJSON: nil
                                )
                            }
                            self.concludeStreamingSession(aiMessageId: aiMessageId)
                            return
                        }
                        // 用户点「停止」退出云端轨道：取消语义到此为止，不回落本地
                        try Task.checkCancellation()
                        return
                    }
                    var parentBrief: String? = nil
                    if let continuation {
                        parentBrief = await HoloCloudAnalysisService.makeParentReportBrief(draft: continuation)
                    } else if let activeInsightFollowUp {
                        parentBrief = activeInsightFollowUp.makeCloudAnalysisBrief()
                    }
                    let cloudFinished = await self.runCloudOnlyAnalysis(
                        question: text,
                        aiMessageId: aiMessageId,
                        intent: processResult.firstIntent?.rawValue,
                        scenario: explicitScenario,
                        parentReportBrief: parentBrief
                    )
                    if cloudFinished {
                        progressPoller.cancel()
                        self.concludeStreamingSession(aiMessageId: aiMessageId)
                        return
                    }
                    // 云端轨道因用户点「停止」而退出：取消语义到此为止，
                    // 不得再启动本地全量分析（结果不展示但额度照烧）
                    try Task.checkCancellation()
                    // 软退役（2026-11-10 东林拍板）：云端未终局且非用户取消的理论
                    // 边缘同样不回落本地——诚实收尾，本地 runAnalysis 至此不可达
                    self.chatRepo?.finalizeMessage(
                        aiMessageId,
                        finalContent: "这次分析没有完成，重新提问即可重试。",
                        intent: processResult.firstIntent?.rawValue,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        analysisContextJSON: nil,
                        rawLogJSON: nil,
                        agentResultJSON: nil
                    )
                    progressPoller.cancel()
                    self.concludeStreamingSession(aiMessageId: aiMessageId)
                    return
                } else if processResult.shouldStreamChat {
                    // 发前预检：chat 池余量为 0 时不再发起流式请求（省一次必败的
                    // 网络往返和转圈等待），直接落额度卡片。余量缺失（nil）放行，
                    // 由后端拦截 + 934 行额度终态卡片兜底。
                    if let remaining = HoloEntitlementState.shared.quotas["chat"]?.remaining,
                       remaining <= 0 {
                        self.chatRepo?.finalizeMessage(
                            aiMessageId,
                            finalContent: HoloQuotaError.chatExhaustedMessage(
                                isPlusActive: HoloEntitlementState.shared.isPlusActive
                            ),
                            intent: processResult.firstIntent?.rawValue,
                            extractedDataJSON: nil,
                            parsedBatchJSON: nil,
                            executionBatchJSON: nil,
                            analysisContextJSON: nil,
                            rawLogJSON: nil,
                            messageType: .quotaExhausted
                        )
                        self.concludeStreamingSession(aiMessageId: aiMessageId)
                        return
                    }
                    if let analysisContext = processResult.analysisContext {
                        // 立即设置 intent + analysisContext → 渲染 loading 卡片
                        self.chatRepo?.setAnalysisLoadingState(
                            aiMessageId,
                            intent: processResult.firstIntent?.rawValue,
                            analysisContext: analysisContext
                        )

                        // 分析查询路径：统一走跨通道记忆召回管道与方案 A 轨迹收口
                        let contextJSON = Self.encodeAnalysisContext(analysisContext)
                        let analysisMemoryContext = await ChatMemoryRecallCoordinator.recallForTurn(
                            userInput: text,
                            purpose: .recentAnalysis,
                            consumer: .analysis,
                            limit: 5
                        )
                        let memoryEnvelope = analysisMemoryContext.envelopeText
                        // 诊断日志：只记数量，不记正文（分析路径不注入画像）
                        Logger(subsystem: "com.holo.app", category: "MemoryInjection")
                            .info("analysis 记忆注入：记忆条数=\(analysisMemoryContext.summary.entries.count, privacy: .public) 已注入=\(!memoryEnvelope.isEmpty, privacy: .public)")
                        let analysisSystemContext = [contextJSON, memoryEnvelope.isEmpty ? nil : memoryEnvelope]
                            .compactMap { $0 }
                            .joined(separator: "\n\n")

                        var analysisTrace = ChatThinkingTrace(
                            status: .running,
                            usedProfileBrief: analysisMemoryContext.hasProfileBrief,
                            startedAt: Date()
                        )
                        self.activeThinkingTrace = analysisTrace

                        // 传递实际全量 userContext（含 profileSnapshot）而非轻量/empty
                        // Provider 内部会从 userContext.profileSnapshot 读取 profile 注入
                        let fullUserContext = await UserContextBuilder.shared.buildContext()
                        let stream = self.provider.chatStreaming(
                            messages: [],
                            userContext: fullUserContext,
                            systemContextOverride: analysisSystemContext,
                            promptType: .analysisPrompt
                        )

                        var fullText = ""
                        var lastFlush = ContinuousClock.now
                        var clearedAnalysisThinking = false
                        for try await chunk in stream {
                            try Task.checkCancellation()
                            fullText += chunk
                            if !clearedAnalysisThinking && !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                clearedAnalysisThinking = true
                                self.activeThinkingTrace = nil
                            }
                            // 节流：合并到 ~30fps，避免每个 token 都触发整列表重绘
                            let now = ContinuousClock.now
                            if now - lastFlush > .milliseconds(33) {
                                self.streamingText = Self.legacyVisibleStreamingText(fullText, userInput: text)
                                lastFlush = now
                            }
                        }
                        // 流式结束前补齐最终累积文本，保证 consume 前的可见内容完整
                        self.streamingText = Self.legacyVisibleStreamingText(fullText, userInput: text)

                        let analysisMemoryFinal = ChatMemoryRecallCoordinator.finalizeAndRecordUsage(
                            rawResponseText: fullText,
                            preRecalledContext: analysisMemoryContext,
                            channel: .analysis
                        )
                        if !analysisMemoryFinal.usedMemoryIDs.isEmpty {
                            self.memoryNotice = String(localized: "Holo 参考了 \(analysisMemoryFinal.usedMemoryIDs.count) 条已记住的信息")
                        }
                        // 财务出口核验（2026-12-27）：分析上下文里的数字是程序算的，正文复述必须与之一致
                        let analysisVerdict = ChatAgentFinanceAnswerGuard.resolve(
                            modelText: analysisMemoryFinal.cleanText,
                            facts: Self.legacyFinanceFacts(analysisContextJSON: contextJSON)
                        )
                        let analysisFinalText = Self.resolvedLegacyFinanceText(
                            original: analysisMemoryFinal.cleanText, verdict: analysisVerdict
                        )
                        var analysisBaseExtracted = processResult.firstExtractedData ?? [:]
                        if analysisFinalText != analysisMemoryFinal.cleanText {
                            // 脱敏观测：只记「发生过」，随消息本地留存，不记任何内容
                            analysisBaseExtracted["legacyFinanceSanitized"] = "true"
                        }
                        self.streamingText = analysisFinalText
                        analysisTrace.markCompleted(memoryReferences: analysisMemoryFinal.usedReferences)
                        self.chatRepo?.finalizeMessage(
                            aiMessageId,
                            finalContent: analysisFinalText,
                            intent: processResult.firstIntent?.rawValue,
                            extractedDataJSON: ChatThinkingTrace.encodeMergedExtractedData(
                                base: analysisBaseExtracted,
                                trace: analysisTrace,
                                usedMemoryIDs: analysisMemoryFinal.usedMemoryIDs
                            ),
                            parsedBatchJSON: Self.encodeParseBatch(processResult.parsedBatch),
                            executionBatchJSON: Self.encodeExecutionBatch(processResult.executionBatch),
                            analysisContextJSON: contextJSON,
                            rawLogJSON: nil
                        )
                    } else {
                        // 标准查询路径 → 统一走跨通道记忆召回管道与方案 A 轨迹收口
                        guard let chatRepo = self.chatRepo else { return }
                        let memoryContext = await ChatMemoryRecallCoordinator.recallForTurn(
                            userInput: text,
                            purpose: nil,
                            consumer: .chat,
                            limit: 4
                        )
                        var legacyTrace = ChatThinkingTrace(
                            status: .running,
                            usedProfileBrief: memoryContext.hasProfileBrief,
                            startedAt: Date()
                        )
                        self.activeThinkingTrace = legacyTrace

                        let historyDTOs = await chatRepo.loadRecentDTOsAsync(limit: 20)
                        var contextualUserContext = await UserContextBuilder.shared.buildContext()
                        contextualUserContext.memorySummary = memoryContext.summary
                        contextualUserContext.insightFollowUp = activeInsightFollowUp
                        let stream = self.provider.chatStreaming(
                            messages: historyDTOs,
                            userContext: contextualUserContext
                        )

                        var fullText = ""
                        var lastFlush = ContinuousClock.now
                        var clearedInitialThinking = false
                        for try await chunk in stream {
                            try Task.checkCancellation()
                            fullText += chunk
                            if !clearedInitialThinking && !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                clearedInitialThinking = true
                                self.activeThinkingTrace = nil
                            }
                            // 节流：合并到 ~30fps，避免每个 token 都触发整列表重绘
                            let now = ContinuousClock.now
                            if now - lastFlush > .milliseconds(33) {
                                self.streamingText = Self.legacyVisibleStreamingText(fullText, userInput: text)
                                lastFlush = now
                            }
                        }
                        // 流式结束前补齐最终累积文本，保证 consume 前的可见内容完整
                        self.streamingText = Self.legacyVisibleStreamingText(fullText, userInput: text)

                        let memoryFinal = ChatMemoryRecallCoordinator.finalizeAndRecordUsage(
                            rawResponseText: fullText,
                            preRecalledContext: memoryContext,
                            channel: .chat
                        )
                        if !memoryFinal.usedMemoryIDs.isEmpty {
                            self.memoryNotice = String(localized: "Holo 参考了 \(memoryFinal.usedMemoryIDs.count) 条已记住的信息")
                        }
                        // 财务出口核验（2026-12-27）：上下文里的近期交易是程序给的实付金额，
                        // 正文复述今天任何一笔都必须与今日账本事实包精确一致
                        let legacyVerdict = ChatAgentFinanceAnswerGuard.resolve(
                            modelText: memoryFinal.cleanText,
                            facts: Self.legacyFinanceFacts(analysisContextJSON: nil)
                        )
                        var legacyFinalText = Self.resolvedLegacyFinanceText(
                            original: memoryFinal.cleanText, verdict: legacyVerdict
                        )
                        var legacyBaseExtracted = processResult.firstExtractedData ?? [:]
                        if legacyFinalText != memoryFinal.cleanText {
                            // 脱敏观测：只记「发生过」，随消息本地留存，不记任何内容
                            legacyBaseExtracted["legacyFinanceSanitized"] = "true"
                        }
                        // 空流兜底：后端正常关流但零内容（上游偶发空回复）时落兜底文案，
                        // 不把空白存成消息（历史缺陷：空白正文+意图标签悬空，用户以为坏机）
                        let finalContent = legacyFinalText.isEmpty
                            ? String(localized: "抱歉，这次没拿到回复，请再试一次")
                            : legacyFinalText
                        legacyFinalText = finalContent
                        self.streamingText = finalContent

                        legacyTrace.markCompleted(memoryReferences: memoryFinal.usedReferences)
                        // 原子化写入：结束流式 + 元数据，单次 save + 单次 snapshot
                        self.chatRepo?.finalizeMessage(
                            aiMessageId,
                            finalContent: finalContent,
                            intent: processResult.firstIntent?.rawValue,
                            extractedDataJSON: ChatThinkingTrace.encodeMergedExtractedData(
                                base: legacyBaseExtracted,
                                trace: legacyTrace,
                                usedMemoryIDs: memoryFinal.usedMemoryIDs
                            ),
                            parsedBatchJSON: Self.encodeParseBatch(processResult.parsedBatch),
                            executionBatchJSON: Self.encodeExecutionBatch(processResult.executionBatch),
                            rawLogJSON: nil
                        )
                    }
                } else {
                    // 操作结果 / 澄清 / 错误 → 原子化写入
                    self.chatRepo?.finalizeMessage(
                        aiMessageId,
                        finalContent: processResult.finalText,
                        intent: processResult.firstIntent?.rawValue,
                        extractedDataJSON: Self.encodeExtractedData(
                            processResult.firstExtractedData,
                            flexibleQueryResult: processResult.flexibleQueryResult
                        ),
                        parsedBatchJSON: Self.encodeParseBatch(processResult.parsedBatch),
                        executionBatchJSON: Self.encodeExecutionBatch(processResult.executionBatch),
                        rawLogJSON: nil
                    )
                }

                #if DEBUG || INTERNAL_DIAGNOSTICS
                let internalRequestIds = [
                    processResult.intentCallLog?.requestId,
                    self.provider.lastCallLog?.requestId
                ].compactMap { $0 }
                await HoloInternalLogService.shared.capture(
                    messageId: aiMessageId,
                    requestIds: Array(Set(internalRequestIds))
                )
                #endif

                // ENERGY: 能量恢复预留位

            } catch is CancellationError {
                // 用户点击停止时已经同步关闭这条消息；旧 Task 晚返回不得覆盖后续请求。
                if self.activeStreamingMessageID == aiMessageId {
                    // 不是经停止键取消的：来源不明，如实记一笔
                    self.trackChatInterruption(.cancelledUnknown)
                    self.chatRepo?.finishStreaming(aiMessageId, finalContent: self.streamingText)
                }
            } catch {
                // 这条请求已被用户停止，或已经有更新的请求接管输入栏。
                // URLSession 取消偶尔会被上游包装成普通网络错误，不能再把旧错误写回界面。
                guard self.activeStreamingMessageID == aiMessageId else { return }
                self.trackChatInterruption(ChatInterruptionReason.classify(error: error))
                self.logger.error("AI 处理失败：\(error.localizedDescription)")

                // 配额耗尽走专属提示：档位限制不是系统错误，用 quotaExhausted 类型标记，
                // 渲染层据此展示柔和的额度卡片 + 「了解 Holo Plus」入口，而非红色错误样式。
                // 不提前 return：跳过末尾收尾会被 watchdog 300s 覆盖成「AI 响应超时」。
                if let quotaError = error as? HoloQuotaError {
                    self.errorMessage = quotaError.userMessage
                    self.chatRepo?.finalizeMessage(
                        aiMessageId,
                        finalContent: quotaError.userMessage,
                        intent: nil,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        messageType: .quotaExhausted
                    )
                } else {
                    let userMessage = HoloAIUserErrorMapper.message(for: error)
                    self.errorMessage = userMessage

                    // 保留已接收的部分内容，追加错误提示而非完全覆盖
                    let partialContent = self.streamingText
                    let finalContent: String
                    if partialContent.isEmpty {
                        finalContent = userMessage
                    } else {
                        finalContent = partialContent + String(localized: "\n\n处理中断：\(userMessage)")
                    }

                    self.persistInterruptedStreamingMessage(
                        id: aiMessageId,
                        status: .failed,
                        finalContent: finalContent,
                        messageType: nil
                    )
                }
            }

            if self.activeStreamingMessageID == aiMessageId {
                self.concludeStreamingSession(
                    aiMessageId: aiMessageId,
                    keepsAgentActive: keepsAgentMessageActive
                )
            }
        }
    }

    // MARK: - 老对话通道的财务出口保护（2026-12-27 财务可信度专项）

    /// 流式阶段：财务话题只放行「已写完且不含个人账本声称」的句子，未核验金额不提前闪现
    nonisolated static func legacyVisibleStreamingText(_ fullText: String, userInput: String) -> String {
        HoloMemoryUsageMarker.visibleTextWhileStreaming(
            ChatAgentLegacyStreamingPolicy.visibleText(fullText: fullText, userInput: userInput)
        )
    }

    /// 老对话通道可用的已核验事实：今日账本事实包（与上下文里的近期交易同源）+ 轻分析上下文里的程序数字
    @MainActor
    static func legacyFinanceFacts(analysisContextJSON: String?) -> [ChatAgentFinanceFactRecord] {
        var records: [ChatAgentFinanceFactRecord] = []
        if let analysis = ChatAgentFinanceFactRecord.analysisContextRecord(json: analysisContextJSON, asOf: Date()) {
            records.append(analysis)
        }
        if let today = ChatAgentFinanceFactRecord.todayFinanceFacts() {
            records.append(today)
        }
        return records
    }

    /// 核验后的正文：没有可核验事实且正文与账本无关时原样通过；否则只保留核验通过的部分
    nonisolated static func resolvedLegacyFinanceText(original: String, verdict: ChatAgentFinanceAnswerGuard.Verdict) -> String {
        switch verdict.action {
        case .notFinance:
            return original
        case .verified, .replacedByProgram, .needsClarification:
            return verdict.visibleText
        }
    }

    /// sendMessage 各退出路径的统一收尾（watchdog/任务/流式状态）。
    /// 提前 return 的分支（额度预检、周计划数据不足）若跳过收尾，
    /// watchdog 会在 300s 后把已落地的卡片覆盖成「AI 响应超时」，且 isStreaming 挂起。
    func concludeStreamingSession(aiMessageId: UUID, keepsAgentActive: Bool = false) {
        guard activeStreamingMessageID == aiMessageId else { return }
        streamingStatusHint = nil
        streamingWatchdogTask?.cancel()
        streamingWatchdogTask = nil
        currentTask = nil
        // keepsAgentActive 只保留消息级活跃（等待/恢复卡片继续渲染、恢复链回填），
        // 全局输入框必须解锁：深度分析是可暂停的后台任务，等待网络/系统资源期间
        // 不应把用户锁在聊天框外（最长可等到 30 分钟截止）。用户此时发起新深度
        // 分析会按 P0 门控自然抢占旧任务，发普通消息则与后台恢复互不干扰。
        isStreaming = false
        activeThinkingTrace = nil
        if !keepsAgentActive {
            streamingText = ""
            activeStreamingMessageID = nil
            freshFollowUpTargetMessageId = aiMessageId
        }
        // Matter 对账（方案 §11.4）：回答落定后再跑，与普通回答串行，不阻塞消息入库。
        triggerMatterReconciliationIfScoped()
        // 若用户在流式生成期间排队了下一句，无缝取出队首继续发送
        if !keepsAgentActive {
            drainPendingQueueIfNeeded()
        }
    }

    /// Matter 内对话的持续对账：失败静默（不写假状态），歧义转追问。
    /// 用 sendMessage 时冻结的请求级上下文（pendingReconciliationContext），不用读取时的 active——
    /// 回答期间用户切换 Matter，迟到对账仍按原请求 matterID 校验（§8.6）。
    private func triggerMatterReconciliationIfScoped() {
        guard HoloMatterRolloutPolicy.scopedChatEnabled else { return }
        guard let context = pendingReconciliationContext else { return }
        pendingReconciliationContext = nil
        let text = lastSentUserText ?? ""
        guard !text.isEmpty else { return }
        lastSentUserText = nil
        let store = MatterChatContextStore.shared
        Task { @MainActor in
            let matterTitle = HoloMatterRepository.shared.matter(id: context.matterID)?.title
            let coordinator = HoloMatterReconciliationCoordinator()
            let result = await coordinator.reconcile(matterID: context.matterID, messageID: UUID(), messageText: text)
            // 迟到对账守卫：用户退出胶囊（active=nil）或已切到别的 Matter → 结果丢弃，不串事项。
            guard store.active?.matterID == context.matterID else { return }
            if let draft = result.pendingTaskProposals.first {
                // 计划修订提案（2026-09-23）：交确认卡；同一时刻只留最新一条
                store.pendingTaskProposal = MatterChatContextStore.PendingTaskProposal(
                    proposalID: result.sourceProposalID ?? UUID().uuidString,
                    draft: draft
                )
            } else if result.hasChanges {
                store.lastFeedback = MatterChatContextStore.MatterFeedback(
                    matterTitle: matterTitle ?? "",
                    summaries: result.appliedSummaries,
                    revertEventID: result.lastResolvedEventIDs.last
                )
            } else if let ambiguity = result.ambiguities.first {
                store.pendingAmbiguity = ambiguity
            }
        }
    }

    /// 请求级冻结的 Matter 对账上下文（sendMessage 设置、回答落定后消费一次）。
    fileprivate var pendingReconciliationContext: HoloMatterConversationContext?

    /// 最近一次发送的用户消息文本（对账输入；回答结束后消费一次）。
    nonisolated(unsafe) fileprivate var lastSentUserText: String?

    /// Matter 对话上下文通道（详情页进入、胶囊退出）。
    fileprivate var matterChatContext: MatterChatContextStore { MatterChatContextStore.shared }

    // MARK: - 每周生活计划（LifePlan）

    /// Agent 分析完成后的计划组装与落卡：成功 → .lifePlan 计划卡；降级 → 普通分析卡
    private func finalizeWeeklyPlanning(
        aiMessageId: UUID,
        rendered: HoloRenderedAgentResult,
        intent: String?,
        userContext: UserContext
    ) async {
        let consumption = analysisService.lastRunConsumption
        let outcome = await LifePlanGenerationService.shared.generatePlan(
            agentResult: rendered,
            jobID: consumption?.jobID ?? "unknown",
            budget: consumption?.budget,
            provider: provider,
            userContext: userContext
        )
        switch outcome {
        case .saved(let snapshot):
            refreshLifePlanSnapshots()
            chatRepo?.finalizeMessage(
                aiMessageId,
                finalContent: String(localized: "本周重点已生成（\(snapshot.priorities.count) 个重点 · \(snapshot.actions.count) 张行动卡）"),
                intent: intent,
                extractedDataJSON: Self.encodeExtractedData(["planID": snapshot.id.uuidString]),
                parsedBatchJSON: nil,
                executionBatchJSON: nil,
                analysisContextJSON: nil,
                rawLogJSON: nil,
                messageType: .lifePlan
            )
        case .degraded:
            // 降级：用户先拿到分析（计划版稍后再试），PlanRun 已记录 failedDegraded
            let fallbackText = [rendered.title, rendered.summary]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            chatRepo?.finalizeMessage(
                aiMessageId,
                finalContent: fallbackText + String(localized: "\n\n（本周计划的结构化版暂时没有生成成功，以上是分析结论，稍后可再试一次）"),
                intent: intent,
                extractedDataJSON: nil,
                parsedBatchJSON: nil,
                executionBatchJSON: nil,
                analysisContextJSON: nil,
                rawLogJSON: nil,
                agentResultJSON: Self.encodeAgentResult(rendered)
            )
        case .quotaExhausted(let userMessage):
            // 计划生成额度（lifePlan 池，免费 1 次/周）耗尽：分析结论照常交付，附注写明原因；
            // 不用「稍后再试」措辞——重试要先重烧深度分析额度，且额度重置前必失败。
            let fallbackText = [rendered.title, rendered.summary]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            chatRepo?.finalizeMessage(
                aiMessageId,
                finalContent: fallbackText + String(localized: "\n\n（\(userMessage)，本周的分析结论已在上面）"),
                intent: intent,
                extractedDataJSON: nil,
                parsedBatchJSON: nil,
                executionBatchJSON: nil,
                analysisContextJSON: nil,
                rawLogJSON: nil,
                agentResultJSON: Self.encodeAgentResult(rendered)
            )
        case .dataInsufficient:
            break // 前置检查已拦截，理论上不可达
        }
    }

    /// 计划卡实时快照缓存（planID → snapshot），避免消息流渲染逐条查库
    @Published private(set) var lifePlanSnapshots: [UUID: LifePlanSnapshot] = [:]

    private func refreshLifePlanSnapshots() {
        var snapshots: [UUID: LifePlanSnapshot] = [:]
        for message in messages where message.messageType == .lifePlan {
            if let planIDStr = message.extractedDataDictionary?["planID"],
               let planID = UUID(uuidString: planIDStr),
               let snapshot = LifePlanRepository.shared.snapshot(planID: planID) {
                snapshots[planID] = snapshot
            }
        }
        lifePlanSnapshots = snapshots
    }

    /// 计划卡快照读取入口（MessageBubbleView 经 ChatView 注入）
    func lifePlanSnapshot(for message: ChatMessageViewData) -> LifePlanSnapshot? {
        guard let planIDStr = message.extractedDataDictionary?["planID"],
              let planID = UUID(uuidString: planIDStr) else { return nil }
        if let cached = lifePlanSnapshots[planID] { return cached }
        let snapshot = LifePlanRepository.shared.snapshot(planID: planID)
        if let snapshot { lifePlanSnapshots[planID] = snapshot }
        return snapshot
    }

    /// 计划确认页状态（仿 goalDraftForReview 模式）
    @Published var lifePlanForReview: LifePlanSnapshot?
    @Published var showLifePlanReview = false
    /// 最近一次确认的撤销提示（计划卡/成功提示条提供撤销入口）
    @Published var lastPlanUndo: (planID: UUID, token: PlanUndoToken)?

    func openLifePlanReview(_ snapshot: LifePlanSnapshot) {
        lifePlanForReview = snapshot
        showLifePlanReview = true
    }

    func finishLifePlanConfirm(
        planID: UUID,
        token: PlanUndoToken,
        createdGoalTitle: String?,
        createdTaskCount: Int,
        createdHabitCount: Int
    ) {
        refreshLifePlanSnapshots()
        lastPlanUndo = (planID, token)
        HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "life_plan", "result": "success"])
        var summaryParts: [String] = []
        if createdTaskCount > 0 { summaryParts.append(String(localized: "\(createdTaskCount) 个任务")) }
        if createdHabitCount > 0 { summaryParts.append(String(localized: "\(createdHabitCount) 个习惯")) }
        let summary = summaryParts.isEmpty ? String(localized: "已确认") : String(localized: "已创建 ") + summaryParts.joined(separator: " · ")
        chatRepo?.addMessage(
            role: "assistant",
            content: String(localized: "已按你的确认落库：\(summary)。可随时撤销。"),
            messageType: .lifePlan
        )
        lifePlanForReview = nil
        showLifePlanReview = false
    }

    func undoLifePlanConfirm(planID: UUID, token: PlanUndoToken) {
        do {
            try LifePlanRepository.shared.undoConfirm(planID: planID, token: token)
            GoalNotificationService.broadcastGoalDataChange()
            refreshLifePlanSnapshots()
            lastPlanUndo = nil
            chatRepo?.addMessage(
                role: "assistant",
                content: String(localized: "已撤销本次确认：创建的目标、任务、习惯已删除，行动卡恢复为待确认。"),
                messageType: .lifePlan
            )
        } catch {
            chatRepo?.addMessage(
                role: "assistant",
                content: String(localized: "撤销失败：\(error.localizedDescription)。可手动删除刚创建的内容。"),
                messageType: .lifePlan
            )
        }
    }

    /// 统一中断/失败消息收尾：若当前思考胶囊已有步骤或依据，转为终态并持久落库供历史回看。
    private func persistInterruptedStreamingMessage(
        id: UUID,
        status: ChatThinkingTrace.TraceStatus,
        finalContent: String,
        messageType: ChatMessageType?
    ) {
        if var interruptedTrace = activeThinkingTrace {
            interruptedTrace.markTerminated(as: status)
            activeThinkingTrace = nil
            if interruptedTrace.shouldDisplayWhenFinished,
               let extractedJSON = ChatThinkingTrace.encodeMergedExtractedData(
                trace: interruptedTrace,
                usedMemoryIDs: interruptedTrace.memoryReferences.map(\.id)
               ) {
                chatRepo?.finalizeMessage(
                    id,
                    finalContent: finalContent,
                    intent: nil,
                    extractedDataJSON: extractedJSON,
                    parsedBatchJSON: nil,
                    executionBatchJSON: nil,
                    rawLogJSON: nil,
                    messageType: messageType
                )
                return
            }
        }
        activeThinkingTrace = nil
        chatRepo?.finishStreaming(id, finalContent: finalContent, messageType: messageType)
    }

    // MARK: - Cancel

    func cancelStreaming(reason: ChatInterruptionReason = .userStop) {
        let cancelledMessageID = activeStreamingMessageID
        let traceSnapshot = activeThinkingTrace
        trackChatInterruption(reason)
        currentTask?.cancel()
        currentTask = nil
        streamingWatchdogTask?.cancel()
        streamingWatchdogTask = nil
        // 点击后立即结束输入栏的运行态；底层任务取消和持久化落盘继续异步完成。
        // 不能让按钮是否消失取决于网络请求何时响应取消。
        isStreaming = false
        streamingText = ""
        streamingStatusHint = nil
        activeThinkingTrace = nil
        activeStreamingMessageID = nil
        if let cancelledMessageID {
            // 规划运行取消（§6.3）：先落终态信封再定稿，运行卡显示「已停止」；
            // 迟到结果被终态锁与终态写保护拒绝，不会复活卡片。
            let cancelledView = messages.first(where: { $0.id == cancelledMessageID })
            if cancelledView?.messageType == .contextPlan,
               cancelledView?.contextPlanJSON == nil,
               var envelope = HoloContextPlanRunController.decode(cancelledView?.contextPlanRunJSON),
               !envelope.stage.isTerminal {
                envelope.stage = .cancelled
                envelope.stageRevision += 1
                envelope.updatedAt = Date()
                envelope.canResume = false
                chatRepo?.updateContextPlanRun(
                    cancelledMessageID,
                    runJSON: HoloContextPlanRunController.encode(envelope),
                    messageType: .contextPlan
                )
                chatRepo?.finishStreaming(
                    cancelledMessageID,
                    finalContent: String(localized: "已停止本次规划"),
                    messageType: .contextPlan
                )
            } else {
                // 打 .userCancelled 持久标记：重新进入页面做 Agent 状态同步时，
                // 看到此标记不再把消息重新点亮成「还在分析中」，切断取消与同步的竞态。
                activeThinkingTrace = traceSnapshot
                persistInterruptedStreamingMessage(
                    id: cancelledMessageID,
                    status: .stopped,
                    finalContent: String(localized: "已停止生成"),
                    messageType: .userCancelled
                )
            }
        }
        // 兜底：页面重进后 currentTask/activeStreamingMessageID 已丢失（旧 VM 已销毁，
        // 其 watchdog 因 weak self 一并失效），残留 streaming 消息既停不掉也无人收尾。
        // 点停止时把它们一并定稿为「已停止」，让按钮真正生效；后台 Agent 由下方调用继续取消。
        let orphanedIDs = messages
            .filter { $0.isStreaming && $0.id != cancelledMessageID }
            .map(\.id)
        for id in orphanedIDs {
            chatRepo?.finishStreaming(id, finalContent: String(localized: "已停止生成"), messageType: .userCancelled)
        }
        var cancelledCloudIDs = Set(orphanedIDs)
        if let cancelledMessageID {
            cancelledCloudIDs.insert(cancelledMessageID)
        }
        if !cancelledCloudIDs.isEmpty {
            HoloCloudAnalysisService.shared.cancelActiveTasks(forMessageIDs: cancelledCloudIDs)
        }
        // 关键修复：Agent 深度分析跑在 Scheduler 独立 Task 上（activeTasks[jobID]），
        // 与 chat 的 currentTask 是不同对象。此前只取消 currentTask 对 Agent 无效，
        // 导致点「停止」后分析继续跑到预算耗尽。这里显式取消 Scheduler 上活跃的用户任务。
        // HoloAIFeatureFlags 守卫：未启用 Agent runtime 时不触发（避免无谓的 actor 调用）。
        if HoloAIFeatureFlags.agentRuntimeEnabled {
            Task { await HoloAgentScheduler.shared.cancelActiveUserQuestions() }
        }
    }

    static let quantityOriginMessageKey = "quantityOriginMessageID"

    static func pendingQuantitySource(
        after latest: ChatMessageViewData, load: (UUID) -> ChatMessageViewData?
    ) -> ChatMessageViewData? {
        guard latest.role == "assistant", !latest.isStreaming else { return nil }
        if let originID = latest.extractedDataDictionary?[quantityOriginMessageKey].flatMap(UUID.init(uuidString:)) {
            return load(originID)
        }
        if latest.metadataState == .unloaded || latest.metadataState == .loading { return load(latest.id) }
        return latest
    }

    /// 补数始终回到原回复更新对应记录，保存用原动作 ID 防重。
    private func handlePendingQuantityReply(_ text: String, chatRepo: ChatMessageRepository) -> Bool {
        guard let latest = chatRepo.messages.last,
              let message = Self.pendingQuantitySource(after: latest, load: { id in
                  if let cached = chatRepo.messages.first(where: { $0.id == id }), cached.metadataState == .loaded {
                      return cached
                  }
                  return chatRepo.loadMessageViewData(id: id)
              }),
              let batch = message.executionBatch else { return false }
        let candidates = batch.items.compactMap { item -> (AIExecutionItem, IntentRouter.QuantityTarget)? in
            guard item.status == .skipped,
                  let target = IntentRouter.QuantityTarget(renderData: item.renderData) else { return nil }
            return (item, target)
        }
        let named = candidates.filter { text.hasPrefix($0.1.title) }
        let matches = named.isEmpty ? candidates : named
        guard matches.count == 1, let (pending, target) = matches.first,
              let recordID = UUID(uuidString: pending.id) else { return false }
        let quantity = named.isEmpty ? text : String(text.dropFirst(target.title.count))
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：")))
        let result: IntentRouter.RouteResult
        do {
            guard let resumed = try IntentRouter.shared.resumeQuantity(
                quantity, intent: pending.intent, target: target, recordID: recordID, habitRepo: .shared, goalRepo: .shared
            ) else { return false }
            result = resumed
        } catch {
            let notice = String(localized: "「\(target.title)」暂时保存失败，可以再补发这一项。")
            result = IntentRouter.RouteResult(text: notice, status: .skipped, pendingQuantity: target)
        }
        trackOutgoingMessage(kind: "text")
        let userID = chatRepo.addMessage(role: "user", content: text)
        lastSentUserText = text
        let renderData = ConversationCoordinator.buildRenderData(intent: pending.intent, parsedData: nil, routeResult: result)
        let next = AIExecutionItem(
            id: pending.id, parseItemId: pending.parseItemId, intent: pending.intent, status: result.status,
            summaryText: result.text,
            renderData: renderData,
            linkedEntityType: result.linkedEntity?.type.rawValue, linkedEntityId: result.linkedEntity?.id.uuidString,
            errorText: nil
        )
        replaceQuantityItem(next, in: message, batch: batch, chatRepo: chatRepo)
        let hasMorePending = result.pendingQuantity != nil || candidates.contains { $0.0.id != pending.id }
        let followUp = hasMorePending ? Self.encodeExtractedData([Self.quantityOriginMessageKey: message.id.uuidString]) : nil
        chatRepo.addMessage(role: "assistant", content: result.text, extractedDataJSON: followUp, parentMessageId: userID)
        return true
    }

    private func replaceQuantityItem(
        _ next: AIExecutionItem, in message: ChatMessageViewData, batch: AIExecutionBatch, chatRepo: ChatMessageRepository
    ) {
        guard let index = batch.items.firstIndex(where: { $0.id == next.id && $0.status == .skipped }) else { return }
        var items = batch.items
        items[index] = next
        let updated = AIExecutionBatch(mode: batch.mode, items: items, finalText: ConversationCoordinator.buildFinalText(from: items))
        chatRepo.updateMessage(message.id, content: updated.finalText)
        chatRepo.updateMessageMetadata(
            message.id, intent: message.intent, extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch), executionBatchJSON: Self.encodeExecutionBatch(updated)
        )
    }

    // MARK: - Retry

    /// 重试发送：找到该错误或已停止消息对应的用户原话，原地重新发送
    func retryMessage(_ errorMessage: ChatMessageViewData) async {
        guard !isStreaming else { return }
        guard let userMessage = resolveUserMessageForRetry(of: errorMessage) else { return }

        // 删除旧的错误/已停止消息
        chatRepo?.deleteMessage(errorMessage.id)

        // 若原始用户消息附带截图（如识图记账被积分拒绝后升级 Holo Plus 自动续接），
        // 直接复用本地截图重新走识图流程，避免误发纯文本 "[图片]"。
        let imagePlaceholder = String(localized: "[图片]")
        if let imageURL = VisionImageStore.thumbnailURL(for: userMessage.id),
           let imageData = try? Data(contentsOf: imageURL),
           !imageData.isEmpty {
            let caption = userMessage.content == imagePlaceholder ? "" : userMessage.content
            await sendVisionMessage(rawImageData: imageData, caption: caption)
            return
        }
        if userMessage.content == imagePlaceholder {
            return
        }

        // 用原始用户消息重新发送
        inputText = userMessage.content
        await sendMessage()
    }

    /// 中断原因上报（2026-12-22 P2-08）：服务端只看得到连接断开，原因由这里给出。
    /// 只上报受控枚举与「是否已收到内容」，不含对话内容。
    private func trackChatInterruption(_ reason: ChatInterruptionReason) {
        guard activeStreamingMessageID != nil else { return }
        HoloProductAnalytics.shared.track(.aiChatInterrupted, [
            "reason": reason.rawValue,
            "received": streamingText.isEmpty ? "false" : "true",
        ])
    }

    // MARK: - Streaming Watchdog

    /// 流式守护分两段：90 秒未完成先提示「AI 还在工作」（不掐断，长分析回复常见超过 90s）；
    /// 累计 300 秒仍未完成才强制超时。两段都要求仍是当前活跃消息。
    private func startStreamingWatchdog(aiMessageId: UUID) {
        streamingWatchdogTask?.cancel()
        streamingWatchdogTask = Task { [weak self] in
            guard let self = self else { return }
            try? await Task.sleep(nanoseconds: 90_000_000_000) // 90s：进入提示段
            guard !Task.isCancelled else { return }
            guard self.activeStreamingMessageID == aiMessageId else { return }
            self.streamingStatusHint = String(localized: "AI 正在处理较长的内容，仍在工作中，可随时停止")

            try? await Task.sleep(nanoseconds: 210_000_000_000) // 累计 300s：超时
            guard !Task.isCancelled else { return }
            guard self.activeStreamingMessageID == aiMessageId else { return }

            self.logger.error("Streaming watchdog 触发：300 秒超时，强制终止")

            self.trackChatInterruption(.clientTimeout)
            self.currentTask?.cancel()
            self.currentTask = nil

            let partialContent = self.streamingText
            let finalContent: String
            if partialContent.isEmpty {
                finalContent = String(localized: "抱歉，AI 响应超时了，请稍后重试")
            } else {
                finalContent = partialContent + String(localized: "\n\n---\n⚠️ AI 响应超时，以上为已接收的部分内容")
            }

            // 规划运行卡超时：同步落失败终态信封，运行卡不永久转圈（§6.3）。
            if let viewData = self.messages.first(where: { $0.id == aiMessageId }),
               viewData.messageType == .contextPlan,
               viewData.contextPlanJSON == nil,
               var envelope = HoloContextPlanRunController.decode(viewData.contextPlanRunJSON),
               !envelope.stage.isTerminal {
                envelope.stage = .failed
                envelope.stageRevision += 1
                envelope.updatedAt = Date()
                envelope.failureCode = "PLANNING_TIMEOUT"
                envelope.canResume = false
                self.chatRepo?.finalizeMessage(
                    aiMessageId,
                    finalContent: finalContent,
                    intent: nil,
                    extractedDataJSON: nil,
                    parsedBatchJSON: nil,
                    executionBatchJSON: nil,
                    contextPlanRunJSON: HoloContextPlanRunController.encode(envelope),
                    messageType: .contextPlan
                )
            } else {
                self.chatRepo?.finishStreaming(aiMessageId, finalContent: finalContent)
            }
            self.isStreaming = false
            self.streamingText = ""
            self.streamingStatusHint = nil
            self.errorMessage = String(localized: "AI 响应超时")
            self.currentTask = nil
            self.activeStreamingMessageID = nil
        }
    }

    // MARK: - Core Data Change Observation

    /// 监听 CoreData 实体落盘保存（硬删/软删/编辑），刷新受影响的卡片。
    /// 必须监听 NSManagedObjectContextDidSave 而非 ObjectsDidChange：
    /// 软删除查询使用 dictionaryResultType（只读 SQLite 磁盘，忽略未保存的内存变更），
    /// ObjectsDidChange 在 save() 前触发会导致查不到刚写入的 deletedAt，卡片永远不折叠为「已删除」。
    private func startObservingCoreDataChanges() {
        guard coreDataObserver == nil else { return }
        let context = CoreDataStack.shared.viewContext

        coreDataObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSManagedObjectContextDidSave,
            object: context,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleCoreDataChange(notification)
            }
        }
    }

    private func stopObservingCoreDataChanges() {
        if let observer = coreDataObserver {
            NotificationCenter.default.removeObserver(observer)
            coreDataObserver = nil
        }
    }

    private func handleCoreDataChange(_ notification: Notification) {
        guard let userInfo = notification.userInfo else { return }

        var affectedIds: Set<UUID> = []          // 删除态刷新（含软删除）
        var updatedFinanceIds: Set<UUID> = []    // 交易内容刷新（账本页编辑金额/分类/日期）
        var updatedTaskIds: Set<UUID> = []       // 任务内容刷新（任务页改名/改期）
        var updatedAnniversaryIds: Set<UUID> = [] // 纪念日内容刷新

        // 硬删除：Transaction、TodoTask、Anniversary 永久删除
        if let deleted = userInfo[NSDeletedObjectsKey] as? Set<NSManagedObject> {
            for object in deleted {
                if let transaction = object as? Transaction {
                    affectedIds.insert(transaction.id)
                }
                if let task = object as? TodoTask {
                    affectedIds.insert(task.id)
                }
                if let anniversary = object as? Anniversary {
                    affectedIds.insert(anniversary.id)
                }
                if let checkItem = object as? CheckItem, let task = checkItem.task {
                    updatedTaskIds.insert(task.id)
                }
            }
        }

        // 新增子条目：CheckItem 插入时联动所属任务卡片刷新
        if let inserted = userInfo[NSInsertedObjectsKey] as? Set<NSManagedObject> {
            for object in inserted {
                if let checkItem = object as? CheckItem, let task = checkItem.task {
                    updatedTaskIds.insert(task.id)
                }
            }
        }

        // 更新：TodoTask（含软删除/改名/改期）、Transaction、Anniversary、CheckItem
        if let updated = userInfo[NSUpdatedObjectsKey] as? Set<NSManagedObject> {
            for object in updated {
                if let task = object as? TodoTask {
                    affectedIds.insert(task.id)
                    updatedTaskIds.insert(task.id)
                }
                if let transaction = object as? Transaction {
                    affectedIds.insert(transaction.id)
                    if transaction.deletedAt == nil {
                        updatedFinanceIds.insert(transaction.id)
                    }
                }
                if let anniversary = object as? Anniversary {
                    affectedIds.insert(anniversary.id)
                    updatedAnniversaryIds.insert(anniversary.id)
                }
                if let checkItem = object as? CheckItem, let task = checkItem.task {
                    updatedTaskIds.insert(task.id)
                }
            }
        }

        guard !affectedIds.isEmpty || !updatedFinanceIds.isEmpty || !updatedTaskIds.isEmpty || !updatedAnniversaryIds.isEmpty else { return }

        // 命中受影响实体的消息：直接以 chatRepo.messages 为真源（避免 Combine .receive(on: .main) 异步一帧延迟漏掉刚定稿消息）
        let sourceMessages = chatRepo?.messages ?? messages
        var affectedMessageIDs: Set<UUID> = []
        var financeRefreshIDs: Set<UUID> = []
        var taskRefreshIDs: Set<UUID> = []
        var anniversaryRefreshIDs: Set<UUID> = []
        for message in sourceMessages {
            let financeIds = message.allLinkedEntityIds(for: .finance)
            let taskIds = message.allLinkedEntityIds(for: .task)
            let anniversaryIds = message.allLinkedEntityIds(for: .anniversary)
            if affectedIds.contains(where: { financeIds.contains($0) || taskIds.contains($0) || anniversaryIds.contains($0) }) {
                affectedMessageIDs.insert(message.id)
            }
            if !updatedFinanceIds.isDisjoint(with: financeIds) {
                financeRefreshIDs.formUnion(updatedFinanceIds.intersection(financeIds))
            }
            if !updatedTaskIds.isDisjoint(with: taskIds) {
                taskRefreshIDs.formUnion(updatedTaskIds.intersection(taskIds))
            }
            if !updatedAnniversaryIds.isDisjoint(with: anniversaryIds) {
                anniversaryRefreshIDs.formUnion(updatedAnniversaryIds.intersection(anniversaryIds))
            }
        }

        if !isScreenActive {
            deferredAffectedMessageIDs.formUnion(affectedMessageIDs)
            deferredFinanceRefreshIDs.formUnion(financeRefreshIDs)
            deferredTaskRefreshIDs.formUnion(taskRefreshIDs)
            deferredAnniversaryRefreshIDs.formUnion(anniversaryRefreshIDs)
            return
        }

        for messageID in affectedMessageIDs {
            chatRepo?.refreshDeletionState(for: messageID, affectedCategories: [.finance, .task, .anniversary])
        }
        for transactionId in financeRefreshIDs {
            chatRepo?.refreshTransactionCard(transactionId: transactionId)
        }
        for taskId in taskRefreshIDs {
            chatRepo?.refreshTaskCard(taskId: taskId)
        }
        for anniversaryId in anniversaryRefreshIDs {
            chatRepo?.refreshAnniversaryCard(anniversaryId: anniversaryId)
        }
    }

    // MARK: - Recent Linked Task

    /// 卡片「补充条目」锚定的任务：优先于历史消息推导，一次性消费（下一条消息用后即清）。
    /// 解决多任务/间隔较久时「接着说」的指代歧义——点哪张卡就是哪个任务。
    private var anchoredTask: RecentLinkedTaskSummary?

    /// 任务卡片「补充条目」入口：锚定目标任务并预填输入框，用户补完发送即走 modify 流程
    func startTaskFollowUp(_ taskData: TaskCardData) {
        guard let taskId = taskData.taskId,
              let task = TodoRepository.shared.findTask(by: taskId),
              !task.deletedFlag else {
            errorMessage = String(localized: "该任务已不存在，无法补充条目")
            return
        }
        let itemTitles = ((task.checkItems as? Set<CheckItem>) ?? [])
            .sorted { $0.order < $1.order }
            .map(\.title)
        anchoredTask = RecentLinkedTaskSummary(taskId: taskId, title: task.title, itemTitles: itemTitles)
        inputText = String(localized: "给「\(task.title)」补充：")
    }

    /// 查「最近对话关联的任务」：锚定任务优先（卡片显式指定，零歧义）；
    /// 否则倒序遍历最近约20条消息，找第一个关联了 task 的，拉取标题 + 现有条目标题。
    /// 任务已软删或无关联任务时返回 nil。
    /// 用途：注入意图识别的「备忘单」+ modifyTaskItems 执行时补 taskId。
    private func resolveRecentLinkedTask() -> RecentLinkedTaskSummary? {
        if let anchored = anchoredTask {
            anchoredTask = nil
            return anchored
        }
        for message in messages.suffix(20).reversed() {
            guard let taskId = message.resolveLinkedEntityId(for: .task) else { continue }
            guard let task = TodoRepository.shared.findTask(by: taskId),
                  !task.deletedFlag else { return nil }
            let itemTitles = ((task.checkItems as? Set<CheckItem>) ?? [])
                .sorted { $0.order < $1.order }
                .map(\.title)
            return RecentLinkedTaskSummary(taskId: taskId, title: task.title, itemTitles: itemTitles)
        }
        return nil
    }

    // MARK: - Pending Task Confirmation

    /// 待确认任务项谓词（createTask / modifyTaskItems / deleteTask；确认入口含 failed 重试）
    private static func isPendingTaskItem(_ item: AIExecutionItem) -> Bool {
        Self.isTaskActionItem(item)
            && item.status == .skipped
            && item.renderData?["confirmationStatus"] == "pending"
    }

    private static func isTaskActionItem(_ item: AIExecutionItem) -> Bool {
        item.intent == .createTask || item.intent == .modifyTaskItems || item.intent == .deleteTask
    }

    /// 可确认（含失败重试）的任务项
    private static func isConfirmableTaskItem(_ item: AIExecutionItem) -> Bool {
        Self.isTaskActionItem(item)
            && item.status == .skipped
            && ["pending", "failed"].contains(item.renderData?["confirmationStatus"] ?? "")
    }

    /// 待确认财务项谓词（pending/failed 均可操作：failed 卡的「重试」走确认入口、
    /// 「修改分类」走编辑入口——此前只认 pending，重试按钮在入口闸门即被挡回，
    /// 用户点了多少次都不会真的执行，2026-11-01 实报）
    private static func isPendingFinanceItem(_ item: AIExecutionItem) -> Bool {
        item.intent.isFinance
            && item.status == .skipped
            && ["pending", "failed"].contains(item.renderData?["confirmationStatus"] ?? "")
    }

    /// 把消息里指定 item 的确认状态持久化（基于重读的最新 batch 按 itemId 定位）。
    /// 状态机：pending → confirming（路由执行前落库）→ confirmed / failed / cancelled。
    /// confirming 中间态 + 实体上的 AI 来源标记，构成「确认中途 App 被杀」后的对账依据。
    func persistConfirmationStatus(messageId: UUID, itemId: String, status: String) {
        guard let msg = messages.first(where: { $0.id == messageId }),
              let batch = msg.executionBatch,
              let index = batch.items.firstIndex(where: { $0.id == itemId }),
              var rd = batch.items[index].renderData else { return }
        rd["confirmationStatus"] = status
        var updatedItems = batch.items
        let item = updatedItems[index]
        updatedItems[index] = AIExecutionItem(
            id: item.id,
            parseItemId: item.parseItemId,
            intent: item.intent,
            status: item.status,
            summaryText: item.summaryText,
            renderData: rd,
            linkedEntityType: item.linkedEntityType,
            linkedEntityId: item.linkedEntityId,
            errorText: item.errorText
        )
        let updatedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: batch.finalText
        )
        chatRepo?.updateMessageMetadata(
            messageId,
            intent: msg.intent,
            extractedDataJSON: Self.encodeExtractedData(msg.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(msg.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    /// 取消息里被点击卡片的待确认财务项：多卡消息按 itemID 精确定位，
    /// 单意图旧格式（itemID 为 nil）退回第一个 pending 项；确认进行中的项不可再操作。
    func pendingFinanceItem(in message: ChatMessageViewData, itemID: String?) -> AIExecutionItem? {
        guard let batch = message.executionBatch else { return nil }
        guard let item = batch.items.first(where: {
            Self.isPendingFinanceItem($0) && (itemID == nil || $0.id == itemID)
        }) else { return nil }
        guard !confirmingItemIds.contains(item.id) else { return nil }
        return item
    }

    /// 取消息里被点击卡片的待确认任务项（create_task，pending/failed 可编辑）：
    /// 多卡消息按 itemID 精确定位；确认进行中的项不允许再改。
    func pendingTaskItem(in message: ChatMessageViewData, itemID: String?) -> AIExecutionItem? {
        let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch
        guard let batch else { return nil }
        guard let item = batch.items.first(where: {
            $0.intent == .createTask
                && $0.status == .skipped
                && ["pending", "failed"].contains($0.renderData?["confirmationStatus"] ?? "")
                && (itemID == nil || $0.id == itemID)
        }) else { return nil }
        guard !confirmingItemIds.contains(item.id) else { return nil }
        return item
    }

    /// 待确认任务卡的编辑写回：用户在确认前就地改日期/提醒/清单/内容，
    /// patch 合并进该 item 的 renderData（确认执行时原样重放路由，userX 键优先生效）。
    /// 基于重读的最新 batch 定位，防同消息多卡先后编辑时回滚兄弟卡片。
    func updatePendingTaskRenderData(
        from message: ChatMessageViewData,
        itemID: String?,
        patch: [String: String]
    ) {
        guard let msg = messages.first(where: { $0.id == message.id }),
              let batch = msg.executionBatch,
              let index = batch.items.firstIndex(where: {
                  $0.intent == .createTask
                      && ["pending", "failed"].contains($0.renderData?["confirmationStatus"] ?? "")
                      && (itemID == nil || $0.id == itemID)
              }),
              var rd = batch.items[index].renderData else { return }

        guard !confirmingItemIds.contains(batch.items[index].id) else { return }
        for (key, value) in patch { rd[key] = value }

        let item = batch.items[index]
        var updatedItems = batch.items
        updatedItems[index] = AIExecutionItem(
            id: item.id,
            parseItemId: item.parseItemId,
            intent: item.intent,
            status: item.status,
            summaryText: item.summaryText,
            renderData: rd,
            linkedEntityType: item.linkedEntityType,
            linkedEntityId: item.linkedEntityId,
            errorText: item.errorText
        )

        let updatedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: batch.finalText
        )
        chatRepo?.updateMessageMetadata(
            message.id,
            intent: msg.intent,
            extractedDataJSON: Self.encodeExtractedData(msg.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(msg.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    func confirmPendingTask(from message: ChatMessageViewData, itemID: String? = nil) {
        guard let batch = message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                  Self.isConfirmableTaskItem($0) && (itemID == nil || $0.id == itemID)
              }),
              let renderData = batch.items[pendingIndex].renderData else {
            return
        }

        let itemId = batch.items[pendingIndex].id
        guard !confirmingItemIds.contains(itemId) else { return }
        confirmingItemIds.insert(itemId)

        Task { @MainActor [weak self] in
            guard let self, let chatRepo = self.chatRepo else {
                self?.confirmingItemIds.remove(itemId)
                return
            }

            do {
                // 重读最新消息状态，防止过期数据重复确认；failed 也放行（失败卡重试走同一入口）
                guard let currentBatch = self.latestExecutionBatch(for: message.id),
                      let currentItems = currentBatch.items.first(where: { $0.id == itemId }),
                      ["pending", "failed"].contains(currentItems.renderData?["confirmationStatus"] ?? "") else {
                    self.confirmingItemIds.remove(itemId)
                    return
                }

                // 路由执行前先落 confirming 中间态（对账依据，与交易侧同构）
                self.persistConfirmationStatus(messageId: message.id, itemId: itemId, status: "confirming")
                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "task", "operation": HoloProductAnalytics.operationKey(message.id), "result": "confirmed"])

                // 删除确认卡：直接按 ID 删（不回头走关键词模糊匹配路由）
                if currentItems.intent == .deleteTask {
                    var deleteRouteResult: IntentRouter.RouteResult
                    if let taskIdStr = renderData["taskId"],
                       let taskId = UUID(uuidString: taskIdStr),
                       let task = TodoRepository.shared.findTask(by: taskId) {
                        try TodoRepository.shared.deleteTask(task)
                        deleteRouteResult = IntentRouter.RouteResult(
                            text: String(localized: "已删除任务：\(task.title)"),
                            taskId: taskId,
                            linkedEntity: LinkedEntity(type: .task, id: taskId)
                        )
                    } else {
                        deleteRouteResult = IntentRouter.RouteResult(text: String(localized: "任务已不存在，可能已被删除"))
                    }
                    await self.finalizeTaskConfirmation(
                        chatRepo: chatRepo, message: message, itemId: itemId,
                        currentBatch: currentBatch, renderData: renderData,
                        routeResult: deleteRouteResult
                    )
                    self.confirmingItemIds.remove(itemId)
                    return
                }

                let result = ParsedResult(
                    intent: currentItems.intent,
                    confidence: 1,
                    extractedData: renderData,
                    needsClarification: false,
                    clarificationQuestion: nil,
                    responseText: nil
                )
                // 原话兜底：Coordinator 生成确认卡时存进 renderData，
                // 让 IntentRouter 在 LLM 漏填时间/日期时能用原文解析（与立即执行路径对齐）
                let routeResult = try await IntentRouter.shared.route(
                    result,
                    originalInput: currentItems.renderData?["originalInput"]
                )
                await self.finalizeTaskConfirmation(
                    chatRepo: chatRepo, message: message, itemId: itemId,
                    currentBatch: currentBatch, renderData: renderData,
                    routeResult: routeResult
                )
            } catch {
                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "task", "operation": HoloProductAnalytics.operationKey(message.id), "result": "failed"])
                // 错误回写：标记卡片为 failed
                var failedRenderData = renderData
                failedRenderData["confirmationStatus"] = "failed"
                failedRenderData["errorText"] = error.localizedDescription

                var updatedItems = batch.items
                let pending = updatedItems[pendingIndex]
                updatedItems[pendingIndex] = AIExecutionItem(
                    id: pending.id,
                    parseItemId: pending.parseItemId,
                    intent: pending.intent,
                    status: .failed,
                    summaryText: pending.intent == .modifyTaskItems ? String(localized: "修改条目失败") : String(localized: "创建任务失败"),
                    renderData: failedRenderData,
                    linkedEntityType: nil,
                    linkedEntityId: nil,
                    errorText: error.localizedDescription
                )

                let failedBatch = AIExecutionBatch(
                    mode: batch.mode,
                    items: updatedItems,
                    finalText: Self.confirmedFinalText(from: updatedItems)
                )

                chatRepo.updateMessage(message.id, content: failedBatch.finalText)
                chatRepo.updateMessageMetadata(
                    message.id,
                    intent: message.intent,
                    extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
                    parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
                    executionBatchJSON: Self.encodeExecutionBatch(failedBatch)
                )
                self.errorMessage = (pending.intent == .modifyTaskItems ? String(localized: "修改条目失败") : String(localized: "创建任务失败")) + String(localized: "：\(error.localizedDescription)")
            }

            self.confirmingItemIds.remove(itemId)
        }
    }

    /// 任务确认成功后的统一回写：来源标记 + confirmed 状态 + 基于最新 batch 定位回写
    private func finalizeTaskConfirmation(
        chatRepo: ChatMessageRepository,
        message: ChatMessageViewData,
        itemId: String,
        currentBatch: AIExecutionBatch,
        renderData: [String: String],
        routeResult: IntentRouter.RouteResult
    ) async {
        HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "task", "operation": HoloProductAnalytics.operationKey(message.id), "result": routeResult.status.rawValue])
        // 任务侧来源标记（对账依据，与交易侧同构）
        if let taskId = routeResult.taskId {
            TodoRepository.shared.markTaskAISource(
                taskId: taskId,
                messageId: message.id.uuidString,
                itemId: itemId
            )
        }

        var confirmedRenderData = renderData
        confirmedRenderData["confirmationStatus"] = "confirmed"
        if let entity = routeResult.linkedEntity {
            confirmedRenderData["entityType"] = entity.type.rawValue
            confirmedRenderData["entityId"] = entity.id.uuidString
        }
        if let taskId = routeResult.taskId {
            confirmedRenderData["taskId"] = taskId.uuidString
        }

        // 回写基于重读的最新 batch 按 itemId 定位：
        // 同消息多张卡先后确认时，旧快照里的 pendingIndex 已过期，
        // 会把兄弟卡片刚写入的状态回滚成 pending（诱导重复确认）
        guard let currentIndex = currentBatch.items.firstIndex(where: { $0.id == itemId }) else { return }
        var updatedItems = currentBatch.items
        let pending = updatedItems[currentIndex]
        updatedItems[currentIndex] = AIExecutionItem(
            id: pending.id,
            parseItemId: pending.parseItemId,
            intent: pending.intent,
            status: .success,
            summaryText: routeResult.text,
            renderData: confirmedRenderData,
            linkedEntityType: routeResult.linkedEntity?.type.rawValue,
            linkedEntityId: routeResult.linkedEntity?.id.uuidString,
            errorText: nil
        )

        let updatedBatch = AIExecutionBatch(
            mode: currentBatch.mode,
            items: updatedItems,
            finalText: Self.confirmedFinalText(from: updatedItems)
        )

        chatRepo.updateMessage(message.id, content: updatedBatch.finalText)
        chatRepo.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    /// 取消任务类待确认卡（创建/修改/删除通用）：置 cancelled，不执行任何动作
    func cancelPendingTask(from message: ChatMessageViewData, itemID: String? = nil) {
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                  Self.isPendingTaskItem($0) && (itemID == nil || $0.id == itemID)
              }) else {
            return
        }

        let pending = batch.items[pendingIndex]
        guard !confirmingItemIds.contains(pending.id) else { return }

        var renderData = pending.renderData
        renderData?["confirmationStatus"] = "cancelled"

        var updatedItems = batch.items
        updatedItems[pendingIndex] = AIExecutionItem(
            id: pending.id,
            parseItemId: pending.parseItemId,
            intent: pending.intent,
            status: pending.status,
            summaryText: String(localized: "已取消"),
            renderData: renderData,
            linkedEntityType: pending.linkedEntityType,
            linkedEntityId: pending.linkedEntityId,
            errorText: nil
        )

        let updatedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: Self.confirmedFinalText(from: updatedItems)
        )

        chatRepo?.updateMessage(message.id, content: updatedBatch.finalText)
        chatRepo?.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    private static func confirmedFinalText(from items: [AIExecutionItem]) -> String {
        if items.contains(where: { $0.renderData?["pendingKind"] == "quantity" }) {
            return ConversationCoordinator.buildFinalText(from: items)
        }
        guard !items.isEmpty else { return String(localized: "已处理") }
        if items.count == 1 { return items[0].summaryText }
        // 与真实状态对齐：还有未确认项时不说「已处理」。
        // 待确认口径与卡片渲染同源（ChatCardData.isPendingConfirmation）：
        // 已取消的项 status 仍是 skipped，但卡片已显示「已取消」，不能再计入「待确认」
        let pendingCount = items.filter { ChatCardData.from(executionItem: $0)?.isPendingConfirmation == true }.count
        let body = items.enumerated().map { index, item in
            "\(index + 1). \(item.summaryText)"
        }.joined(separator: "\n")
        if pendingCount == items.count {
            return String(localized: "识别到 \(items.count) 项待办，待你确认后创建：\n") + body
        }
        if pendingCount > 0 {
            return String(localized: "已处理 \(items.count - pendingCount) 项，\(pendingCount) 项待你确认：\n") + body
        }
        return String(localized: "已为你处理 \(items.count) 件事：\n") + body
    }

    // MARK: - Pending Goal Choice Confirmation

    /// 待选择目标项谓词（goalChoice 选择卡）
    private static func isPendingGoalChoiceItem(_ item: AIExecutionItem) -> Bool {
        item.status == .skipped
            && item.renderData?["pendingKind"] == "goalChoice"
            && item.renderData?["confirmationStatus"] == "pending"
    }

    /// 可确认（含失败重试）的目标选择项
    private static func isConfirmableGoalChoiceItem(_ item: AIExecutionItem) -> Bool {
        item.status == .skipped
            && item.renderData?["pendingKind"] == "goalChoice"
            && ["pending", "failed"].contains(item.renderData?["confirmationStatus"] ?? "")
    }

    /// 目标选择卡确认：把选中的 goalId 注入 extractedData 重放路由
    /// （matchGoal 第一级就是 goalId 精确匹配，天然闭环）。
    /// 状态机与任务/交易侧同构：pending → confirming → confirmed / failed。
    func confirmPendingGoalChoice(from message: ChatMessageViewData, itemID: String? = nil, goalId: String) {
        guard let batch = message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                  Self.isConfirmableGoalChoiceItem($0) && (itemID == nil || $0.id == itemID)
              }),
              batch.items[pendingIndex].renderData != nil else {
            return
        }

        let itemId = batch.items[pendingIndex].id
        guard !confirmingItemIds.contains(itemId) else { return }
        confirmingItemIds.insert(itemId)

        Task { @MainActor [weak self] in
            guard let self, let chatRepo = self.chatRepo else {
                self?.confirmingItemIds.remove(itemId)
                return
            }

            do {
                // 重读最新消息状态，防止过期数据重复确认；failed 也放行（失败卡重试走同一入口）
                guard let currentBatch = self.latestExecutionBatch(for: message.id),
                      let currentItems = currentBatch.items.first(where: { $0.id == itemId }),
                      let currentRenderData = currentItems.renderData,
                      ["pending", "failed"].contains(currentRenderData["confirmationStatus"] ?? "") else {
                    self.confirmingItemIds.remove(itemId)
                    return
                }

                // 路由执行前先落 confirming 中间态（对账依据，与任务/交易侧同构）
                self.persistConfirmationStatus(messageId: message.id, itemId: itemId, status: "confirming")
                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "goal", "operation": HoloProductAnalytics.operationKey(message.id), "result": "confirmed"])

                var confirmedRenderData = currentRenderData
                confirmedRenderData["goalId"] = goalId

                let result = ParsedResult(
                    intent: currentItems.intent,
                    confidence: 1,
                    extractedData: confirmedRenderData,
                    needsClarification: false,
                    clarificationQuestion: nil,
                    responseText: nil
                )
                let routeResult: IntentRouter.RouteResult
                if currentItems.intent == .logMetricValue {
                    let original = currentRenderData["originalInput"] ?? self.messages
                        .first(where: { $0.id == message.parentMessageId })?.content
                    routeResult = try IntentRouter.shared.recordMetricValue(
                        result, originalInput: original, habitRepo: .shared, goalRepo: .shared,
                        recordID: UUID(uuidString: itemId)
                    )
                } else {
                    routeResult = try await IntentRouter.shared.route(result)
                    GoalNotificationService.broadcastGoalDataChange()
                }
                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "goal", "operation": HoloProductAnalytics.operationKey(message.id), "result": routeResult.pendingQuantity == nil ? routeResult.status.rawValue : "pending"])
                if let pendingQuantity = routeResult.pendingQuantity {
                    confirmedRenderData = pendingQuantity.renderData
                } else {
                    confirmedRenderData["confirmationStatus"] = routeResult.status == .success ? "confirmed" : "failed"
                    confirmedRenderData["errorText"] = routeResult.status == .failed ? routeResult.text : nil
                }
                if let entity = routeResult.linkedEntity {
                    confirmedRenderData["entityType"] = entity.type.rawValue
                    confirmedRenderData["entityId"] = entity.id.uuidString
                }
                if let goalUUID = routeResult.linkedEntity?.id,
                   let goal = GoalRepository.shared.findGoal(by: goalUUID) {
                    confirmedRenderData["goalTitle"] = goal.title
                }

                guard let currentIndex = currentBatch.items.firstIndex(where: { $0.id == itemId }) else {
                    self.confirmingItemIds.remove(itemId)
                    return
                }
                var updatedItems = currentBatch.items
                let pending = updatedItems[currentIndex]
                updatedItems[currentIndex] = AIExecutionItem(
                    id: pending.id,
                    parseItemId: pending.parseItemId,
                    intent: pending.intent,
                    status: routeResult.status == .failed ? .skipped : routeResult.status,
                    summaryText: routeResult.text,
                    renderData: confirmedRenderData,
                    linkedEntityType: routeResult.linkedEntity?.type.rawValue,
                    linkedEntityId: routeResult.linkedEntity?.id.uuidString,
                    errorText: nil
                )

                let updatedBatch = AIExecutionBatch(
                    mode: currentBatch.mode,
                    items: updatedItems,
                    finalText: Self.confirmedFinalText(from: updatedItems)
                )

                chatRepo.updateMessage(message.id, content: updatedBatch.finalText)
                chatRepo.updateMessageMetadata(
                    message.id,
                    intent: message.intent,
                    extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
                    parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
                    executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
                )
            } catch {
                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "goal", "operation": HoloProductAnalytics.operationKey(message.id), "result": "failed"])
                self.writeGoalChoiceError(message: message, itemId: itemId, error: error)
            }

            self.confirmingItemIds.remove(itemId)
        }
    }

    /// 取消目标选择卡：置 cancelled，不执行任何动作
    func cancelPendingGoalChoice(from message: ChatMessageViewData, itemID: String? = nil) {
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                  Self.isPendingGoalChoiceItem($0) && (itemID == nil || $0.id == itemID)
              }) else {
            return
        }

        let pending = batch.items[pendingIndex]
        guard !confirmingItemIds.contains(pending.id) else { return }

        var renderData = pending.renderData
        renderData?["confirmationStatus"] = "cancelled"

        var updatedItems = batch.items
        updatedItems[pendingIndex] = AIExecutionItem(
            id: pending.id,
            parseItemId: pending.parseItemId,
            intent: pending.intent,
            status: pending.status,
            summaryText: String(localized: "已取消"),
            renderData: renderData,
            linkedEntityType: pending.linkedEntityType,
            linkedEntityId: pending.linkedEntityId,
            errorText: nil
        )

        let updatedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: Self.confirmedFinalText(from: updatedItems)
        )

        chatRepo?.updateMessage(message.id, content: updatedBatch.finalText)
        chatRepo?.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    /// 目标选择确认失败回写：标记卡片为 failed，候选行可再次点选重试
    private func writeGoalChoiceError(message: ChatMessageViewData, itemId: String, error: Error) {
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch,
              let index = batch.items.firstIndex(where: { $0.id == itemId }) else { return }
        let item = batch.items[index]
        guard var renderData = item.renderData else { return }

        renderData["confirmationStatus"] = "failed"
        renderData["errorText"] = error.localizedDescription

        var updatedItems = batch.items
        updatedItems[index] = AIExecutionItem(
            id: item.id,
            parseItemId: item.parseItemId,
            intent: item.intent,
            status: item.status,
            summaryText: item.summaryText,
            renderData: renderData,
            linkedEntityType: item.linkedEntityType,
            linkedEntityId: item.linkedEntityId,
            errorText: error.localizedDescription
        )

        let failedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: Self.confirmedFinalText(from: updatedItems)
        )

        chatRepo?.updateMessage(message.id, content: failedBatch.finalText)
        chatRepo?.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(failedBatch)
        )
        errorMessage = String(localized: "目标操作失败：\(error.localizedDescription)")
    }

    // MARK: - Pending Transaction Confirmation

    func confirmPendingTransaction(from message: ChatMessageViewData, itemID: String? = nil) {
        guard let batch = message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                  Self.isPendingFinanceItem($0) && (itemID == nil || $0.id == itemID)
              }),
              batch.items[pendingIndex].renderData != nil else {
            return
        }

        let itemId = batch.items[pendingIndex].id
        guard !confirmingItemIds.contains(itemId) else { return }
        confirmingItemIds.insert(itemId)

        Task { @MainActor [weak self] in
            guard let self, let chatRepo = self.chatRepo else {
                self?.confirmingItemIds.remove(itemId)
                return
            }

            // 重读最新 batch 供校验与回写共用；route 抛错时错误回写也要基于它，
            // 避免旧快照把同消息兄弟卡片的状态回滚
            var latestBatch: AIExecutionBatch?

            do {
                // 重读最新消息状态，防止过期数据重复确认；
                // failed 也放行：失败卡上的「重试」按钮走同一入口
                guard let currentBatch = self.latestExecutionBatch(for: message.id),
                      let currentItems = currentBatch.items.first(where: { $0.id == itemId }),
                      let currentRenderData = currentItems.renderData,
                      currentRenderData["confirmationStatus"] == "pending"
                          || currentRenderData["confirmationStatus"] == "failed" else {
                    self.confirmingItemIds.remove(itemId)
                    return
                }
                latestBatch = currentBatch

                // 分期入账 = 创建新分期组：免费版先过分期准入（Plus 不受限）。
                // 名额已满 → 弹付费墙，购买成功后自动续上本次确认（直接关闭 = 放弃本次确认）；
                // 一次只能进行一个 → 不确认，落一条独立说明（卡片保持待确认，之后可再点）
                if currentRenderData["installmentEnabled"] == "true" {
                    switch await self.resolveInstallmentAccess() {
                    case .allowed:
                        break
                    case .blockedByActiveInstallment:
                        // 同「防重软提示」：独立消息不入卡片流（errorMessage 没有界面消费点）
                        self.confirmingItemIds.remove(itemId)
                        _ = chatRepo.addMessage(
                            role: "assistant",
                            content: String(localized: "免费版一次只能进行一个分期，结束后可再建；升级 Holo Plus 可同时进行多个分期")
                        )
                        return
                    case .blockedByQuota:
                        self.confirmingItemIds.remove(itemId)
                        HoloPlusActionCoordinator.shared.requirePlus(
                            context: .financeInstallment,
                            resume: { [weak self] in
                                self?.confirmPendingTransaction(from: message, itemID: itemID)
                            }
                        )
                        return
                    }
                }

                // 路由执行前先落 confirming 中间态：路由期间 App 被杀，
                // 重启对账据此（配合实体上的 AI 来源标记）判断是否已入账，防止重复确认
                self.persistConfirmationStatus(messageId: message.id, itemId: itemId, status: "confirming")
                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "finance", "operation": HoloProductAnalytics.operationKey(message.id), "result": "confirmed"])

                let intent: AIIntent = currentRenderData["pendingKind"] == "transaction"
                    ? (currentItems.intent == .recordIncome ? .recordIncome : .recordExpense)
                    : currentItems.intent

                // AI 来源键 + 截图识别账户注入执行数据（2026-09-14 完整方案 §24.4/§27.2）：
                // 交易、AI 来源标记、目标账户在同一次 save 落库，不再「先建卡再补标记、确认后再搬账户」；
                // 路由期间被杀也能凭来源键对账（ChatMessageRepository.reconcileInterruptedConfirmations）
                var routeData = currentRenderData
                routeData["aiSourceMessageId"] = message.id.uuidString
                routeData["aiSourceItemId"] = itemId
                if let accountID = self.visionAccountByMessageID[message.id] {
                    routeData["visionAccountId"] = accountID.uuidString
                } else if let persistedAccount = currentRenderData["visionAccountId"], !persistedAccount.isEmpty {
                    routeData["visionAccountId"] = persistedAccount
                }

                let result = ParsedResult(
                    intent: intent,
                    confidence: 1,
                    extractedData: routeData,
                    needsClarification: false,
                    clarificationQuestion: nil,
                    responseText: nil
                )
                let routeResult = try await IntentRouter.shared.route(result)

                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "finance", "operation": HoloProductAnalytics.operationKey(message.id), "result": routeResult.status.rawValue])
                var confirmedRenderData = currentRenderData
                confirmedRenderData["confirmationStatus"] = "confirmed"
                if let entity = routeResult.linkedEntity {
                    confirmedRenderData["entityType"] = entity.type.rawValue
                    confirmedRenderData["entityId"] = entity.id.uuidString
                }
                if let txId = routeResult.transactionId {
                    confirmedRenderData["transactionId"] = txId.uuidString
                    if let accountName = FinanceRepository.shared.findTransaction(by: txId)?.account?.name,
                       !accountName.isEmpty {
                        confirmedRenderData["accountName"] = accountName
                    }
                    if let receiptDetail = ReceiptLineItemDraftStore.shared.load(forMessageID: message.id),
                       let tx = FinanceRepository.shared.findTransaction(by: txId) {
                        if let summary = ReceiptLineItemAttachmentService.persistVisionDetail(
                            receiptDetail,
                            forTransactionID: txId,
                            parentCategoryID: tx.category?.id,
                            purchasedAt: tx.date,
                            postNotification: true
                        ) {
                            confirmedRenderData["receiptLineItemsStatus"] = "ready"
                            confirmedRenderData["receiptItemCount"] = String(summary.itemCount)
                            if !summary.topCategoryNames.isEmpty {
                                confirmedRenderData["receiptCategorySummary"] = summary.topCategoryNames.joined(separator: " / ")
                            }
                            if summary.needsReviewCount > 0 {
                                confirmedRenderData["receiptNeedsReviewCount"] = String(summary.needsReviewCount)
                            } else {
                                confirmedRenderData.removeValue(forKey: "receiptNeedsReviewCount")
                            }
                            ReceiptLineItemDraftStore.shared.remove(forMessageID: message.id)
                        }
                    } else if let tx = FinanceRepository.shared.findTransaction(by: txId),
                              tx.transactionType == .expense, !tx.isTransfer, !tx.isRefund,
                              let canonical = currentRenderData["canonicalItem"] {
                        ReceiptLineItemAttachmentService.persistCanonicalItemIfNeeded(
                            canonicalItem: canonical,
                            rawDisplayName: tx.note,
                            merchant: tx.tags?.first,
                            amount: abs(tx.amount.decimalValue),
                            forTransactionID: tx.id,
                            parentCategoryID: tx.category?.id,
                            purchasedAt: tx.date,
                            postNotification: false
                        )
                    }
                }
                if let primary = routeResult.matchedPrimaryCategory {
                    confirmedRenderData["primaryCategory"] = primary
                }
                if let sub = routeResult.matchedSubCategory {
                    confirmedRenderData["subCategory"] = sub
                }

                guard let currentIndex = currentBatch.items.firstIndex(where: { $0.id == itemId }) else {
                    self.confirmingItemIds.remove(itemId)
                    return
                }
                var updatedItems = currentBatch.items
                let pending = updatedItems[currentIndex]
                updatedItems[currentIndex] = AIExecutionItem(
                    id: pending.id,
                    parseItemId: pending.parseItemId,
                    intent: pending.intent,
                    status: .success,
                    summaryText: routeResult.text,
                    renderData: confirmedRenderData,
                    linkedEntityType: routeResult.linkedEntity?.type.rawValue,
                    linkedEntityId: routeResult.linkedEntity?.id.uuidString,
                    errorText: nil
                )

                let updatedBatch = AIExecutionBatch(
                    mode: currentBatch.mode,
                    items: updatedItems,
                    finalText: Self.confirmedFinalText(from: updatedItems)
                )

                chatRepo.updateMessage(message.id, content: updatedBatch.finalText)
                chatRepo.updateMessageMetadata(
                    message.id,
                    intent: message.intent,
                    extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
                    parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
                    executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
                )

                // 用户修改过分类时触发学习
                self.recordCategoryLearningIfNeeded(
                    renderData: currentRenderData,
                    routeResult: routeResult,
                    intent: intent
                )

                // 归纳学习：记录样本并尝试触发 LLM 归纳
                self.recordInductionSampleIfNeeded(
                    renderData: currentRenderData,
                    routeResult: routeResult,
                    intent: intent
                )
            } catch {
                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "finance", "operation": HoloProductAnalytics.operationKey(message.id), "result": "failed"])
                self.writeTransactionError(
                    itemId: itemId,
                    batch: latestBatch ?? batch,
                    message: message,
                    error: error
                )
            }

            self.confirmingItemIds.remove(itemId)
        }
    }

    /// 分期入账前的准入判定。冷启动空窗期先等权益刷新落定（或到点按现有快照判），
    /// 不拿旧的免费快照把会员拦在说明卡外；等待发生在这一次确认里，不会被自己再触发。
    private func resolveInstallmentAccess() async -> InstallmentAccessDecision {
        await HoloPlusActionCoordinator.shared.waitForSettledEntitlement()
        return InstallmentAccessPolicy.evaluate(
            isPlusActive: HoloEntitlementState.shared.isPlusActive,
            groups: InstallmentAccessPolicy.currentGroups()
        )
    }

    func cancelPendingTransaction(from message: ChatMessageViewData, itemID: String? = nil) {
        // 基于重读的最新 batch 取消，且确认进行中的项不允许取消：
        // 否则「确认的路由刚创建实体、取消把卡片改写、确认结果又覆盖回来」会绕过用户最后的意图
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                  Self.isPendingFinanceItem($0) && (itemID == nil || $0.id == itemID)
              }) else {
            return
        }

        let pending = batch.items[pendingIndex]
        guard !confirmingItemIds.contains(pending.id) else { return }
        ReceiptLineItemDraftStore.shared.remove(forMessageID: message.id)
        HoloProductAnalytics.shared.track(.aiActionResult, ["kind": "finance", "operation": HoloProductAnalytics.operationKey(message.id), "result": "cancelled"])

        var renderData = pending.renderData
        renderData?["confirmationStatus"] = "cancelled"

        var updatedItems = batch.items
        updatedItems[pendingIndex] = AIExecutionItem(
            id: pending.id,
            parseItemId: pending.parseItemId,
            intent: pending.intent,
            status: pending.status,
            summaryText: String(localized: "已取消记账"),
            renderData: renderData,
            linkedEntityType: pending.linkedEntityType,
            linkedEntityId: pending.linkedEntityId,
            errorText: nil
        )

        let updatedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: Self.confirmedFinalText(from: updatedItems)
        )

        chatRepo?.updateMessage(message.id, content: updatedBatch.finalText)
        chatRepo?.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    // MARK: - Pending Budget / Anniversary Confirmation

    /// 可确认（含失败重试）的预算项
    private static func isConfirmableBudgetItem(_ item: AIExecutionItem) -> Bool {
        item.intent == .setBudget
            && item.status == .skipped
            && ["pending", "failed"].contains(item.renderData?["confirmationStatus"] ?? "")
    }

    /// 可确认（含失败重试）的纪念日项
    private static func isConfirmableAnniversaryItem(_ item: AIExecutionItem) -> Bool {
        item.intent == .createAnniversary
            && item.status == .skipped
            && ["pending", "failed"].contains(item.renderData?["confirmationStatus"] ?? "")
    }

    func confirmPendingBudget(from message: ChatMessageViewData, itemID: String? = nil) {
        confirmPendingExecutionCard(from: message, itemID: itemID, matcher: Self.isConfirmableBudgetItem)
    }

    func confirmPendingAnniversary(from message: ChatMessageViewData, itemID: String? = nil) {
        confirmPendingExecutionCard(from: message, itemID: itemID, matcher: Self.isConfirmableAnniversaryItem)
    }

    /// 预算/纪念日确认卡的通用确认流程（与交易确认同构：
    /// 重读最新 batch → confirming 中间态 → route → confirmed 回写）
    private func confirmPendingExecutionCard(
        from message: ChatMessageViewData,
        itemID: String?,
        matcher: (AIExecutionItem) -> Bool
    ) {
        guard let batch = message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                  matcher($0) && (itemID == nil || $0.id == itemID)
              }),
              batch.items[pendingIndex].renderData != nil else {
            return
        }

        let itemId = batch.items[pendingIndex].id
        guard !confirmingItemIds.contains(itemId) else { return }
        confirmingItemIds.insert(itemId)

        Task { @MainActor [weak self] in
            guard let self, let chatRepo = self.chatRepo else {
                self?.confirmingItemIds.remove(itemId)
                return
            }

            do {
                guard let currentBatch = self.latestExecutionBatch(for: message.id),
                      let currentItems = currentBatch.items.first(where: { $0.id == itemId }),
                      let currentRenderData = currentItems.renderData,
                      ["pending", "failed"].contains(currentRenderData["confirmationStatus"] ?? "") else {
                    self.confirmingItemIds.remove(itemId)
                    return
                }

                self.persistConfirmationStatus(messageId: message.id, itemId: itemId, status: "confirming")
                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": batch.items[pendingIndex].intent == .setBudget ? "budget" : "anniversary", "operation": HoloProductAnalytics.operationKey(message.id), "result": "confirmed"])

                let result = ParsedResult(
                    intent: currentItems.intent,
                    confidence: 1,
                    extractedData: currentRenderData,
                    needsClarification: false,
                    clarificationQuestion: nil,
                    responseText: nil
                )
                let routeResult = try await IntentRouter.shared.route(result)

                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": batch.items[pendingIndex].intent == .setBudget ? "budget" : "anniversary", "operation": HoloProductAnalytics.operationKey(message.id), "result": routeResult.status.rawValue])
                var confirmedRenderData = currentRenderData
                confirmedRenderData["confirmationStatus"] = "confirmed"
                if let entity = routeResult.linkedEntity {
                    confirmedRenderData["entityType"] = entity.type.rawValue
                    confirmedRenderData["entityId"] = entity.id.uuidString
                    if entity.type == .anniversary {
                        confirmedRenderData["anniversaryId"] = entity.id.uuidString
                    }
                }

                guard let currentIndex = currentBatch.items.firstIndex(where: { $0.id == itemId }) else {
                    self.confirmingItemIds.remove(itemId)
                    return
                }
                var updatedItems = currentBatch.items
                let pending = updatedItems[currentIndex]
                updatedItems[currentIndex] = AIExecutionItem(
                    id: pending.id,
                    parseItemId: pending.parseItemId,
                    intent: pending.intent,
                    status: .success,
                    summaryText: routeResult.text,
                    renderData: confirmedRenderData,
                    linkedEntityType: routeResult.linkedEntity?.type.rawValue,
                    linkedEntityId: routeResult.linkedEntity?.id.uuidString,
                    errorText: nil
                )

                let updatedBatch = AIExecutionBatch(
                    mode: currentBatch.mode,
                    items: updatedItems,
                    finalText: Self.confirmedFinalText(from: updatedItems)
                )

                chatRepo.updateMessage(message.id, content: updatedBatch.finalText)
                chatRepo.updateMessageMetadata(
                    message.id,
                    intent: message.intent,
                    extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
                    parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
                    executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
                )
            } catch {
                HoloProductAnalytics.shared.track(.aiActionResult, ["kind": batch.items[pendingIndex].intent == .setBudget ? "budget" : "anniversary", "operation": HoloProductAnalytics.operationKey(message.id), "result": "failed"])
                self.writeExecutionCardError(
                    itemId: itemId,
                    message: message,
                    error: error
                )
            }

            self.confirmingItemIds.remove(itemId)
        }
    }

    /// 确认卡 route 抛错的 failed 态回写（供重试），与交易侧 writeTransactionError 同构
    private func writeExecutionCardError(
        itemId: String,
        message: ChatMessageViewData,
        error: Error
    ) {
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch,
              let index = batch.items.firstIndex(where: { $0.id == itemId }) else { return }
        let item = batch.items[index]
        guard var renderData = item.renderData else { return }

        renderData["confirmationStatus"] = "failed"
        renderData["errorText"] = error.localizedDescription

        var updatedItems = batch.items
        updatedItems[index] = AIExecutionItem(
            id: item.id,
            parseItemId: item.parseItemId,
            intent: item.intent,
            status: item.status,
            summaryText: item.summaryText,
            renderData: renderData,
            linkedEntityType: item.linkedEntityType,
            linkedEntityId: item.linkedEntityId,
            errorText: error.localizedDescription
        )

        let failedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: Self.confirmedFinalText(from: updatedItems)
        )

        chatRepo?.updateMessage(message.id, content: failedBatch.finalText)
        chatRepo?.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(failedBatch)
        )
        errorMessage = String(localized: "操作失败：\(error.localizedDescription)")
    }

    func cancelPendingBudget(from message: ChatMessageViewData, itemID: String? = nil) {
        cancelPendingExecutionCard(
            from: message,
            itemID: itemID,
            matcher: { $0.intent == .setBudget },
            cancelledText: String(localized: "已取消，预算未改动")
        )
    }

    func cancelPendingAnniversary(from message: ChatMessageViewData, itemID: String? = nil) {
        cancelPendingExecutionCard(
            from: message,
            itemID: itemID,
            matcher: { $0.intent == .createAnniversary },
            cancelledText: String(localized: "已取消，未创建")
        )
    }

    /// 预算/纪念日确认卡的通用取消（基于重读的最新 batch；确认进行中的项不允许取消）
    private func cancelPendingExecutionCard(
        from message: ChatMessageViewData,
        itemID: String?,
        matcher: (AIExecutionItem) -> Bool,
        cancelledText: String
    ) {
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                  matcher($0)
                      && $0.status == .skipped
                      && $0.renderData?["confirmationStatus"] == "pending"
                      && (itemID == nil || $0.id == itemID)
              }) else {
            return
        }

        let pending = batch.items[pendingIndex]
        guard !confirmingItemIds.contains(pending.id) else { return }

        var renderData = pending.renderData
        renderData?["confirmationStatus"] = "cancelled"

        var updatedItems = batch.items
        updatedItems[pendingIndex] = AIExecutionItem(
            id: pending.id,
            parseItemId: pending.parseItemId,
            intent: pending.intent,
            status: pending.status,
            summaryText: cancelledText,
            renderData: renderData,
            linkedEntityType: pending.linkedEntityType,
            linkedEntityId: pending.linkedEntityId,
            errorText: nil
        )

        let updatedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: Self.confirmedFinalText(from: updatedItems)
        )

        chatRepo?.updateMessage(message.id, content: updatedBatch.finalText)
        chatRepo?.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    private static let transactionSyncDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    /// AddTransactionSheet 编辑保存后，将待确认卡片标记为"已确认"（不重复创建交易）
    func dismissPendingCardAfterEdit(
        from message: ChatMessageViewData,
        itemID: String? = nil,
        createdTransaction: Transaction? = nil
    ) {
        let repo = chatRepo ?? ChatMessageRepository.shared
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                Self.isPendingFinanceItem($0) && (itemID == nil || $0.id == itemID)
              }) else {
            return
        }

        let pending = batch.items[pendingIndex]
        let originalCandidate = [pending.renderData?["note"], pending.renderData?["categoryCandidate"]]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        var renderData = pending.renderData ?? [:]
        renderData["confirmationStatus"] = "confirmed"
        var updatedIntent = pending.intent

        // 如果 AddTransactionSheet 创建了交易，同步用户在弹层里做的全部修改（金额、名称、分类、收支类型、日期、账户）
        if let tx = createdTransaction, let category = tx.category {
            let names = FinanceRepository.shared.resolveCategoryNames(from: category)
            renderData["amount"] = tx.amount.stringValue
            renderData["type"] = tx.type
            updatedIntent = tx.transactionType == .income ? .recordIncome : .recordExpense

            let dateString = Self.transactionSyncDateFormatter.string(from: tx.date)
            renderData["date"] = dateString
            renderData["transactionDate"] = dateString

            let cleanedNote = InstallmentNoteSanitizer.clean(tx.note)
            if let note = cleanedNote, !note.isEmpty {
                renderData["note"] = note
            } else {
                renderData.removeValue(forKey: "note")
                renderData.removeValue(forKey: "categoryCandidate")
            }
            if let accountName = tx.account?.name, !accountName.isEmpty {
                renderData["accountName"] = accountName
            } else {
                renderData.removeValue(forKey: "accountName")
            }

            renderData["primaryCategory"] = names.primary
            if let sub = names.sub {
                renderData["subCategory"] = sub
            } else {
                renderData.removeValue(forKey: "subCategory")
            }
            renderData["entityType"] = "finance"
            renderData["entityId"] = tx.id.uuidString
            renderData["transactionId"] = tx.id.uuidString

            // 一期 M2：确认编辑保存后同步无侵入挂载购物小账明细（从持久化草稿库读取）
            if let receiptDetail = ReceiptLineItemDraftStore.shared.load(forMessageID: message.id) {
                if let summary = ReceiptLineItemAttachmentService.persistVisionDetail(
                    receiptDetail,
                    forTransactionID: tx.id,
                    parentCategoryID: tx.category?.id,
                    purchasedAt: tx.date,
                    postNotification: true
                ) {
                    renderData["receiptLineItemsStatus"] = "ready"
                    renderData["receiptItemCount"] = String(summary.itemCount)
                    if !summary.topCategoryNames.isEmpty {
                        renderData["receiptCategorySummary"] = summary.topCategoryNames.joined(separator: " / ")
                    }
                    if summary.needsReviewCount > 0 {
                        renderData["receiptNeedsReviewCount"] = String(summary.needsReviewCount)
                    } else {
                        renderData.removeValue(forKey: "receiptNeedsReviewCount")
                    }
                    ReceiptLineItemDraftStore.shared.remove(forMessageID: message.id)
                }
            } else if tx.transactionType == .expense, !tx.isTransfer, !tx.isRefund,
                      let canonical = renderData["canonicalItem"] {
                ReceiptLineItemAttachmentService.persistCanonicalItemIfNeeded(
                    canonicalItem: canonical,
                    rawDisplayName: tx.note,
                    merchant: tx.tags?.first,
                    amount: abs(tx.amount.decimalValue),
                    forTransactionID: tx.id,
                    parentCategoryID: tx.category?.id,
                    purchasedAt: tx.date,
                    postNotification: false
                )
            }

            // 标记为 AI 创建（分类学习仍使用 AI 最初识别的候选词）
            markTransactionAsAICreated(tx.id, candidate: originalCandidate)

            // 分类学习：将原始候选词映射到用户选择的正确分类
            if let candidateText = originalCandidate, !candidateText.trimmingCharacters(in: .whitespaces).isEmpty {
                let txType: TransactionType = tx.transactionType
                CategoryLearnedMapping.record(
                    candidate: candidateText,
                    type: txType,
                    targetPrimary: names.primary,
                    targetSub: names.sub ?? names.primary
                )

                // 归纳学习：记录样本并尝试触发 LLM 归纳
                CategoryLearnedMapping.recordInductionSample(
                    candidate: candidateText,
                    targetPrimary: names.primary,
                    targetSub: names.sub ?? names.primary,
                    transactionType: txType
                )
                CategoryLearnedMapping.tryTriggerInduction(
                    targetPrimary: names.primary,
                    targetSub: names.sub ?? names.primary,
                    transactionType: txType
                )
            }
        }

        var updatedItems = batch.items
        updatedItems[pendingIndex] = AIExecutionItem(
            id: pending.id,
            parseItemId: pending.parseItemId,
            intent: updatedIntent,
            status: .success,
            summaryText: String(localized: "已确认并记录"),
            renderData: renderData,
            linkedEntityType: createdTransaction != nil ? "finance" : pending.linkedEntityType,
            linkedEntityId: createdTransaction?.id.uuidString ?? pending.linkedEntityId,
            errorText: nil
        )

        let updatedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: Self.confirmedFinalText(from: updatedItems)
        )

        repo.updateMessage(message.id, content: updatedBatch.finalText)
        repo.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    private func writeTransactionError(
        itemId: String,
        batch: AIExecutionBatch,
        message: ChatMessageViewData,
        error: Error
    ) {
        guard let pendingIndex = batch.items.firstIndex(where: { $0.id == itemId }) else { return }
        let pending = batch.items[pendingIndex]
        var renderData = pending.renderData ?? [:]
        renderData["confirmationStatus"] = "failed"
        renderData["confirmationError"] = error.localizedDescription

        var updatedItems = batch.items
        updatedItems[pendingIndex] = AIExecutionItem(
            id: pending.id,
            parseItemId: pending.parseItemId,
            intent: pending.intent,
            status: .skipped,
            summaryText: pending.summaryText,
            renderData: renderData,
            linkedEntityType: pending.linkedEntityType,
            linkedEntityId: pending.linkedEntityId,
            errorText: error.localizedDescription
        )

        let updatedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: Self.confirmedFinalText(from: updatedItems)
        )

        chatRepo?.updateMessage(message.id, content: updatedBatch.finalText)
        chatRepo?.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    func latestExecutionBatch(for messageId: UUID) -> AIExecutionBatch? {
        guard let msg = (chatRepo?.messages ?? messages).first(where: { $0.id == messageId }) else { return nil }
        return msg.executionBatch
    }

    // MARK: - Pending Transaction Category Update

    func updatePendingTransactionCategory(
        from message: ChatMessageViewData,
        category: Category
    ) {
        guard category.isSubCategory,
              let batch = message.executionBatch,
              let pendingIndex = batch.items.firstIndex(where: {
                  $0.intent.isFinance && $0.status == .skipped && $0.renderData?["confirmationStatus"] == "pending"
              }) else {
            return
        }

        let pending = batch.items[pendingIndex]
        var renderData = pending.renderData ?? [:]

        // 查找父分类名称
        let parentName = FinanceRepository.shared.parentCategoryName(for: category)
        renderData["primaryCategory"] = parentName
        renderData["subCategory"] = category.name
        renderData["selectedCategoryId"] = category.id.uuidString

        var updatedItems = batch.items
        updatedItems[pendingIndex] = AIExecutionItem(
            id: pending.id,
            parseItemId: pending.parseItemId,
            intent: pending.intent,
            status: pending.status,
            summaryText: pending.summaryText,
            renderData: renderData,
            linkedEntityType: pending.linkedEntityType,
            linkedEntityId: pending.linkedEntityId,
            errorText: pending.errorText
        )

        let updatedBatch = AIExecutionBatch(
            mode: batch.mode,
            items: updatedItems,
            finalText: batch.finalText
        )

        chatRepo?.updateMessage(message.id, content: updatedBatch.finalText)
        chatRepo?.updateMessageMetadata(
            message.id,
            intent: message.intent,
            extractedDataJSON: Self.encodeExtractedData(message.extractedDataDictionary),
            parsedBatchJSON: Self.encodeParseBatch(message.parsedBatch),
            executionBatchJSON: Self.encodeExecutionBatch(updatedBatch)
        )
    }

    // MARK: - Category Learning

    private func markTransactionAsAICreated(
        _ transactionId: UUID,
        candidate: String?,
        sourceMessageId: String? = nil,
        sourceItemId: String? = nil
    ) {
        FinanceRepository.shared.markTransactionAsAICreated(
            transactionId,
            candidate: candidate,
            sourceMessageId: sourceMessageId,
            sourceItemId: sourceItemId
        )
    }

    private func recordCategoryLearningIfNeeded(
        renderData: [String: String],
        routeResult: IntentRouter.RouteResult,
        intent: AIIntent
    ) {
        // 只有用户通过 Sheet 修改过分类才触发学习
        guard renderData["selectedCategoryId"] != nil else { return }
        guard let candidate = [renderData["note"], renderData["categoryCandidate"]]
            .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) else { return }
        guard let targetPrimary = routeResult.matchedPrimaryCategory,
              let targetSub = routeResult.matchedSubCategory else { return }

        let type: TransactionType = intent == .recordIncome ? .income : .expense
        CategoryLearnedMapping.record(
            candidate: candidate,
            type: type,
            primaryCategory: renderData["primaryCategory"] ?? "",
            targetPrimary: targetPrimary,
            targetSub: targetSub
        )
        logger.info("记账分类学习：\(candidate) → \(targetPrimary)/\(targetSub)")
    }

    /// 归纳学习：记录样本并尝试触发 LLM 归纳
    private func recordInductionSampleIfNeeded(
        renderData: [String: String],
        routeResult: IntentRouter.RouteResult,
        intent: AIIntent
    ) {
        guard let candidate = [renderData["note"], renderData["categoryCandidate"]]
            .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) else { return }
        guard let targetPrimary = routeResult.matchedPrimaryCategory,
              let targetSub = routeResult.matchedSubCategory else { return }

        let type: TransactionType = intent == .recordIncome ? .income : .expense
        CategoryLearnedMapping.recordInductionSample(
            candidate: candidate,
            targetPrimary: targetPrimary,
            targetSub: targetSub,
            transactionType: type
        )
        CategoryLearnedMapping.tryTriggerInduction(
            targetPrimary: targetPrimary,
            targetSub: targetSub,
            transactionType: type
        )
    }

    // MARK: - Helpers

    /// 将 extractedData 字典编码为 JSON 字符串
    private static func encodeExtractedData(
        _ data: [String: String]?,
        flexibleQueryResult: FlexibleQueryResult? = nil,
        usedMemoryIDs: [String] = []
    ) -> String? {
        var payload = data ?? [:]
        if let flexibleQueryResult,
           let resultData = try? JSONEncoder().encode(flexibleQueryResult),
           let resultJSON = String(data: resultData, encoding: .utf8) {
            payload["flexibleQueryResultJSON"] = resultJSON
            // 本地快查轻回执（2026-12-12 方案 A）：不弹多步面板，只挂一行可展开的查阅数据回执
            let now = Date()
            let rangeText = flexibleQueryResult.summary.queryDateRange ?? flexibleQueryResult.summary.dateRange
            let metaParts = [
                "\(flexibleQueryResult.summary.totalMatched) 笔",
                rangeText
            ].compactMap { $0?.isEmpty == false ? $0 : nil }
            let quickTrace = HoloAgentExecutionTrace(
                kind: .quickQuery,
                outcome: .completed,
                startedAt: now.addingTimeInterval(-0.6),
                finishedAt: now,
                activeHeadline: String(localized: "已查阅本机账目"),
                dataSources: [
                    HoloAgentReadDataSource(
                        key: "finance.transactions",
                        displayName: String(localized: "消费与收支"),
                        metaText: metaParts.joined(separator: " · "),
                        count: flexibleQueryResult.summary.totalMatched,
                        isMissing: flexibleQueryResult.summary.totalMatched == 0
                    )
                ],
                steps: [
                    HoloAgentTraceStep(
                        id: "local_query",
                        title: String(localized: "检索本机记录"),
                        state: .done,
                        startedAt: now.addingTimeInterval(-0.6),
                        finishedAt: now
                    )
                ],
                includesMemory: !usedMemoryIDs.isEmpty
            )
            if let traceJSON = quickTrace.encodedJSON() {
                payload[HoloAgentExecutionTrace.extractedDataKey] = traceJSON
            }
        }
        // 记忆引用署名：本条回答实际使用的长期记忆，供气泡持久展示
        if !usedMemoryIDs.isEmpty {
            payload["memoryUsedCount"] = String(usedMemoryIDs.count)
            payload["memoryUsedIDs"] = usedMemoryIDs.joined(separator: ",")
        }
        guard !payload.isEmpty else { return nil }
        do {
            let encoded = try JSONEncoder().encode(payload)
            return String(data: encoded, encoding: .utf8)
        } catch {
            Logger(subsystem: "com.holo.app", category: "ChatViewModel")
                .error("编码 extractedData 失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 将 AIParseBatch 编码为 JSON 字符串
    private static func encodeParseBatch(_ batch: AIParseBatch?) -> String? {
        guard let batch = batch else { return nil }
        do {
            let encoded = try JSONEncoder().encode(batch)
            return String(data: encoded, encoding: .utf8)
        } catch {
            Logger(subsystem: "com.holo.app", category: "ChatViewModel")
                .error("编码 parsedBatch 失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 将 AIExecutionBatch 编码为 JSON 字符串
    static func isExplicitTodayReliefRequest(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.contains("减负") || (trimmed.contains("今天") && trimmed.contains("帮我减"))
    }

    static func encodeExecutionBatch(_ batch: AIExecutionBatch?) -> String? {
        guard let batch = batch else { return nil }
        do {
            let encoded = try JSONEncoder().encode(batch)
            return String(data: encoded, encoding: .utf8)
        } catch {
            Logger(subsystem: "com.holo.app", category: "ChatViewModel")
                .error("编码 executionBatch 失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 将 AnalysisContext 编码为 JSON 字符串
    private static func encodeAgentResult(_ result: HoloRenderedAgentResult) -> String? {
        guard let data = try? JSONEncoder().encode(result) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func encodeAnalysisContext(_ context: AnalysisContext) -> String? {
        do {
            let encoder = JSONEncoder()
            let encoded = try encoder.encode(context)
            return String(data: encoded, encoding: .utf8)
        } catch {
            Logger(subsystem: "com.holo.app", category: "ChatViewModel")
                .error("编码 analysisContext 失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 活跃规划会话检测：最后一条已定稿的 AI 消息是未解决的规划草案卡时，
    /// 会话处于规划续接态，非写消息由 Coordinator 走 followUp 重新生成草案。
    /// 用户点过「已安排好/本次不用」或之后又聊了别的，即退出续接态。
    private func latestUnresolvedContextPlanRunID() -> String? {
        guard let lastAIMessage = messages.last(where: { $0.role != "user" && !$0.isStreaming }) else { return nil }
        guard lastAIMessage.messageType == .contextPlan,
              let json = lastAIMessage.contextPlanJSON,
              let data = json.data(using: .utf8),
              let runID = try? JSONDecoder().decode(ContextPlanRunIDEnvelope.self, from: data).runID,
              !runID.isEmpty
        else { return nil }
        // resolve 只会落 arranged/declined；无记录 = 仍在续接态
        guard ContextPlanUserDefaultsReceipts().loadResolution(runID: runID) == nil else { return nil }
        return runID
    }

    /// 重进/冷启动对账（实施方案 §6.3）：未终态规划运行先向云端查证——
    /// 任务已完成则恢复领取落方案卡，进行中则恢复轮询；查无任务才落明确失败。
    /// 2026-09-13 修复：此前只查进程内登记表（闪退后必为空），把云端仍在跑/已跑完的任务误判死。
    /// 只在消息装载后跑一次（活跃运行由登记表豁免）。
    /// 2026-09-20 增收「就绪但无方案」孤儿（终态死状态，真机实锤用户只见
    /// 「已就绪」无方案无报错无入口）：云端结果仍在则补领落卡，已销毁转诚实失败。
    /// 注意读 chatRepo.messages（装载刚写完、必然新鲜）；self.messages 经
    /// receive(on: main) 异步镜像，此处读取时可能尚未同步（实测会读到空数组，
    /// 对账整段空转——恢复/收治从未真正执行过）。
    private func reconcileInterruptedPlanningRuns() {
        let loadedMessages = chatRepo?.messages ?? messages
        let interruptedIDs = HoloContextPlanRunController.interruptedRunIDs(from: loadedMessages)
        let orphanReadyIDs = HoloContextPlanRunController.orphanReadyRunIDs(from: loadedMessages)
        for messageID in interruptedIDs where !planningRecoveryInFlight.contains(messageID) {
            guard let view = loadedMessages.first(where: { $0.id == messageID }),
                  let envelope = HoloContextPlanRunController.decode(view.contextPlanRunJSON) else { continue }
            // 云端查证优先：有云端任务 ID 的先尝试恢复，而不是直接判死
            if let cloudTaskID = envelope.cloudTaskID, !cloudTaskID.isEmpty {
                let utterance = view.parentMessageId
                    .flatMap { parentID in loadedMessages.first(where: { $0.id == parentID }) }?
                    .content ?? ""
                let parentMessageID = view.parentMessageId?.uuidString
                planningRecoveryInFlight.insert(messageID)
                Task { @MainActor [weak self] in
                    defer { self?.planningRecoveryInFlight.remove(messageID) }
                    guard let self else { return }
                    await self.resumeInterruptedCloudRun(
                        messageID: messageID,
                        previous: envelope,
                        cloudTaskID: cloudTaskID,
                        parentMessageID: parentMessageID,
                        utterance: utterance
                    )
                }
                continue
            }
            finalizeInterruptedRun(messageID: messageID, previous: envelope)
        }
        for messageID in orphanReadyIDs where !planningRecoveryInFlight.contains(messageID) {
            guard let view = loadedMessages.first(where: { $0.id == messageID }),
                  let envelope = HoloContextPlanRunController.decode(view.contextPlanRunJSON) else { continue }
            guard let cloudTaskID = envelope.cloudTaskID, !cloudTaskID.isEmpty else {
                finalizeLostDraftRun(messageID: messageID, previous: envelope)
                continue
            }
            let utterance = view.parentMessageId
                .flatMap { parentID in loadedMessages.first(where: { $0.id == parentID }) }?
                .content ?? ""
            let parentMessageID = view.parentMessageId?.uuidString
            planningRecoveryInFlight.insert(messageID)
            Task { @MainActor [weak self] in
                defer { self?.planningRecoveryInFlight.remove(messageID) }
                guard let self else { return }
                await self.recoverOrphanReadyRun(
                    messageID: messageID,
                    previous: envelope,
                    cloudTaskID: cloudTaskID,
                    parentMessageID: parentMessageID,
                    utterance: utterance
                )
            }
        }
    }

    /// 查无云端任务时的诚实失败态（原判死路径）。
    private func finalizeInterruptedRun(messageID: UUID, previous: HoloContextPlanRunEnvelope?) {
        let envelope = HoloContextPlanRunController.interruptedEnvelope(for: messageID, previous: previous)
        chatRepo?.finalizeMessage(
            messageID,
            finalContent: String(localized: "这次个性化规划没有完成（App 中途退出）。这条回答不是个性化方案，重新发送刚才的话即可再试。"),
            intent: nil,
            extractedDataJSON: nil,
            parsedBatchJSON: nil,
            executionBatchJSON: nil,
            contextPlanRunJSON: HoloContextPlanRunController.encode(envelope),
            messageType: .contextPlan
        )
    }

    /// 中断运行的云端查证与恢复：completed 直接领取落方案卡；进行中恢复轮询；查无/失败落判死。
    private func resumeInterruptedCloudRun(
        messageID: UUID,
        previous: HoloContextPlanRunEnvelope,
        cloudTaskID: String,
        parentMessageID: String?,
        utterance: String
    ) async {
        let client = HoloCloudAnalysisClient()
        do {
            let status = try await client.fetchStatus(taskId: cloudTaskID)
            switch status.status {
            case "completed":
                let output = status.result?.output ?? ""
                guard !output.isEmpty else {
                    finalizeInterruptedRun(messageID: messageID, previous: previous)
                    return
                }
                // 凭用户原话重建本机检索产物（交付校验的依赖），再走统一落卡收口
                let preparation = try await HoloContextChatPlanner.resumePreparation(
                    utterance: utterance, parentMessageID: parentMessageID
                )
                let start = HoloContextChatPlanner.CloudPlanStart(
                    cloudTaskID: cloudTaskID, preparation: preparation, utterance: utterance
                )
                _ = try await landCloudPlanDraft(
                    start: start,
                    output: output,
                    messageID: messageID,
                    previousEnvelope: previous,
                    runController: nil,
                    client: client
                )
            case "failed":
                finalizeInterruptedRun(messageID: messageID, previous: previous)
            default:
                // 进行中（pending/running/queued 等）：登记存活 + 重建材料后恢复既有轮询
                let preparation = try await HoloContextChatPlanner.resumePreparation(
                    utterance: utterance, parentMessageID: parentMessageID
                )
                let start = HoloContextChatPlanner.CloudPlanStart(
                    cloudTaskID: cloudTaskID, preparation: preparation, utterance: utterance
                )
                HoloContextPlanRunRegistry.shared.markLive(messageID)
                let pollTask = Task { [weak self] in
                    guard let self else { return }
                    await self.pollCloudPlanningRun(start, aiMessageId: messageID, runController: nil)
                }
                cloudPlanningPollTasks[messageID] = pollTask
            }
        } catch {
            // 云端查证失败（任务过期/网络）→ 维持诚实判死，不比原行为差
            logger.error("中断云端运行查证失败，落判死：\(error.localizedDescription)")
            finalizeInterruptedRun(messageID: messageID, previous: previous)
        }
    }

    /// 云端方案领取后的统一落卡（2026-09-20 收口，轮询/恢复/孤儿补领三路共用）：
    /// 交付解析 → 草案编码（失败当场诚实定稿，不再 try? 静默成「就绪无方案」）→
    /// 「就绪」终态信封与方案 JSON 同一笔 finalizeMessage 原子定稿 →
    /// 回读校验落库成功后才 ack 销毁云端副本。
    /// - Throws: 只抛交付异常（解析/校验/运行时暂不可用），由调用方按各自语义重试或判死；
    ///   编码失败与落库回读失败不抛（返回 false）：
    ///   前者已诚实定稿，后者保留云端结果、消息留在可对账状态，重进后补领。
    /// - Returns: true = 方案已落卡并 ack；false = 已定稿失败或保留待补领。
    @discardableResult
    private func landCloudPlanDraft(
        start: HoloContextChatPlanner.CloudPlanStart,
        output: String,
        messageID: UUID,
        previousEnvelope: HoloContextPlanRunEnvelope,
        runController: HoloContextPlanRunController?,
        client: HoloCloudAnalysisClient
    ) async throws -> Bool {
        let outcome = try await HoloContextChatPlanner.deliverCloudPlan(start, output: output)
        let draftJSON: String
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            draftJSON = String(data: try encoder.encode(outcome.draft), encoding: .utf8) ?? ""
        } catch {
            logger.error("PLAN-DIAG 草案编码失败，落诚实失败：\(error.localizedDescription)")
            finalizeLostDraftRun(messageID: messageID, previous: previousEnvelope)
            return false
        }
        guard !draftJSON.isEmpty else {
            logger.error("PLAN-DIAG 草案编码为空，落诚实失败")
            finalizeLostDraftRun(messageID: messageID, previous: previousEnvelope)
            return false
        }
        var finalEnvelope = previousEnvelope
        if !outcome.runID.isEmpty { finalEnvelope.runID = outcome.runID }
        finalEnvelope.stage = .draftReady
        finalEnvelope.stageRevision += 1
        finalEnvelope.updatedAt = Date()
        finalEnvelope.failureCode = nil
        // 登记表注销（内存态推进；draftReady 不单独落盘——与方案同笔原子写）
        runController?.completeDraft(finalRunID: outcome.runID)
        chatRepo?.finalizeMessage(
            messageID,
            finalContent: outcome.draft.answerText,
            intent: AIIntent.contextualPlanning.rawValue,
            extractedDataJSON: nil,
            parsedBatchJSON: nil,
            executionBatchJSON: nil,
            analysisContextJSON: nil,
            rawLogJSON: nil,
            contextPlanJSON: draftJSON,
            contextPlanRunJSON: HoloContextPlanRunController.encode(finalEnvelope),
            messageType: .contextPlan
        )
        // ack 前回读校验：方案没落上绝不销毁云端结果（ack 即焚不可逆；未 ack 的
        // 结果留云端 7 天，由重进对账补领恢复）。2026-11-02：改读「已提交存储」——
        // 主上下文对象在 save 失败时仍带内存值，据此 ack 会把云端唯一副本销毁掉。
        if let landed = await chatRepo?.committedContextPlanDraftJSON(messageID), !landed.isEmpty {
            try? await client.ackResult(taskId: start.cloudTaskID, outcome: .persisted)
            logger.info("PLAN-DIAG 云端方案已落卡并确认领取：task=\(start.cloudTaskID)")
            return true
        }
        logger.error("PLAN-DIAG 草案落库回读为空，保留云端结果待补领：task=\(start.cloudTaskID)")
        return false
    }

    /// 「就绪但无方案」孤儿的云端查证与收治：结果仍在（未 ack）→ 重新领取落卡
    /// （完整恢复）；已被领取确认销毁/任务失效 → 诚实失败，不残留「已就绪」假状态。
    private func recoverOrphanReadyRun(
        messageID: UUID,
        previous: HoloContextPlanRunEnvelope,
        cloudTaskID: String,
        parentMessageID: String?,
        utterance: String
    ) async {
        let client = HoloCloudAnalysisClient()
        do {
            let status = try await client.fetchStatus(taskId: cloudTaskID)
            switch status.status {
            case "completed":
                let output = status.result?.output ?? ""
                guard !output.isEmpty else {
                    // 云端结果已被领取确认销毁（历史版本 ack 先于落库校验）：
                    // 方案不可恢复，诚实失败 + 可重发。
                    finalizeLostDraftRun(messageID: messageID, previous: previous)
                    return
                }
                let preparation = try await HoloContextChatPlanner.resumePreparation(
                    utterance: utterance, parentMessageID: parentMessageID
                )
                let start = HoloContextChatPlanner.CloudPlanStart(
                    cloudTaskID: cloudTaskID, preparation: preparation, utterance: utterance
                )
                _ = try await landCloudPlanDraft(
                    start: start,
                    output: output,
                    messageID: messageID,
                    previousEnvelope: previous,
                    runController: nil,
                    client: client
                )
            case "failed", "cancelled", "expired":
                finalizeLostDraftRun(messageID: messageID, previous: previous)
            default:
                // 理论不可达（孤儿此前已到过就绪）；留待下次对账，不误杀
                break
            }
        } catch APIError.backendError(let statusCode, _, _, _) where statusCode == 404 {
            // 任务已过期清理：结果不可恢复，诚实失败
            finalizeLostDraftRun(messageID: messageID, previous: previous)
        } catch {
            // 瞬时网络/服务错误：云端结果可能仍在，不判死，留待下次对账补领
            logger.error("PLAN-DIAG 就绪孤儿查证暂失败，留待下次对账：\(error.localizedDescription)")
        }
    }

    /// 方案不可恢复时的诚实收尾（PLANNING_DRAFT_LOST）：明确告知结果没能保存，
    /// 而不是留在「已就绪」假状态让用户对着空白等。
    private func finalizeLostDraftRun(messageID: UUID, previous: HoloContextPlanRunEnvelope?) {
        chatRepo?.finalizeMessage(
            messageID,
            finalContent: String(localized: "这次的个性化规划已生成，但结果没能保存到手机上。这条回答不是个性化方案，重新发送刚才的话即可再试。"),
            intent: nil,
            extractedDataJSON: nil,
            parsedBatchJSON: nil,
            executionBatchJSON: nil,
            analysisContextJSON: nil,
            rawLogJSON: nil,
            contextPlanRunJSON: HoloContextPlanRunController.encode(
                HoloContextPlanRunController.interruptedEnvelope(
                    for: messageID,
                    previous: previous,
                    failureCode: "PLANNING_DRAFT_LOST"
                )
            ),
            messageType: .contextPlan
        )
    }

    /// 运行卡停止按钮（§6.3）：只允许停当前活跃的规划运行；非活跃卡由对账判死。
    func cancelPlanningRun(_ messageID: UUID) {
        // 云端异步运行：精准取消轮询任务 + DELETE 云端任务 + 落取消终态信封。
        if let pollTask = cloudPlanningPollTasks[messageID] {
            pollTask.cancel()
            cloudPlanningPollTasks[messageID] = nil
            if let view = messages.first(where: { $0.id == messageID }),
               var envelope = HoloContextPlanRunController.decode(view.contextPlanRunJSON),
               !envelope.stage.isTerminal {
                envelope.stage = .cancelled
                envelope.stageRevision += 1
                envelope.updatedAt = Date()
                envelope.canResume = false
                chatRepo?.updateContextPlanRun(
                    messageID,
                    runJSON: HoloContextPlanRunController.encode(envelope),
                    messageType: .contextPlan
                )
                chatRepo?.finishStreaming(
                    messageID,
                    finalContent: String(localized: "已停止本次规划"),
                    messageType: .contextPlan
                )
                let cloudTaskID = envelope.cloudTaskID
                Task { [client = HoloCloudAnalysisClient()] in
                    if let cloudTaskID {
                        try? await client.cancel(taskId: cloudTaskID)
                    }
                }
            }
            return
        }
        guard activeStreamingMessageID == messageID else { return }
        cancelStreaming()
    }

    /// 云端规划任务轮询（§5.3/§6.3）：真实阶段推进、结果领取-落盘-ack 严格排序、
    /// 网络瞬断续轮、终态一律落盘。只在轮询任务内执行（MainActor）。
    private func pollCloudPlanningRun(
        _ start: HoloContextChatPlanner.CloudPlanStart,
        aiMessageId: UUID,
        runController: HoloContextPlanRunController?
    ) async {
        let client = HoloCloudAnalysisClient()
        var consecutiveFailures = 0
        // 2s 节奏 × 90 次 = 3 分钟上限：云端任务超时兜底（不永久转圈）
        for _ in 0..<90 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            do {
                let status = try await client.fetchStatus(taskId: start.cloudTaskID)
                consecutiveFailures = 0
                switch status.status {
                case "completed":
                    let output = status.result?.output ?? ""
                    guard !output.isEmpty else {
                        finishCloudRunAsFailed(
                            aiMessageId: aiMessageId,
                            runController: runController,
                            code: "PLANNING_CLOUD_EMPTY_OUTPUT",
                            copy: String(localized: "这次的个性化规划没有完成：云端返回了空结果。这条回答不是个性化方案，可以重新发送再试一次。")
                        )
                        cloudPlanningPollTasks[aiMessageId] = nil
                        return
                    }
                    // 统一落卡（2026-09-20 收口）：草案编码失败→当场诚实定稿；
                    // 交付异常→抛给外层计数续轮（保持既有重试语义）；
                    // 落库回读校验通过才 ack，失败保留云端结果交对账补领。
                    let previousEnvelope = runController?.envelope
                        ?? HoloContextPlanRunController.decode(
                            messages.first(where: { $0.id == aiMessageId })?.contextPlanRunJSON
                        )
                        ?? HoloContextPlanRunEnvelope(
                            runID: aiMessageId.uuidString,
                            assistantMessageID: aiMessageId,
                            stage: .cloudPlanning
                        )
                    _ = try await landCloudPlanDraft(
                        start: start,
                        output: output,
                        messageID: aiMessageId,
                        previousEnvelope: previousEnvelope,
                        runController: runController,
                        client: client
                    )
                    cloudPlanningPollTasks[aiMessageId] = nil
                    return
                case "failed":
                    let reason = status.failureReason ?? ""
                    finishCloudRunAsFailed(
                        aiMessageId: aiMessageId,
                        runController: runController,
                        code: "PLANNING_CLOUD_FAILED",
                        copy: String(localized: "这次的个性化规划没有完成（云端生成失败）。这条回答不是个性化方案，可以重新发送再试一次。")
                    )
                    logger.error("云端规划任务失败：task=\(start.cloudTaskID) reason=\(reason)")
                    cloudPlanningPollTasks[aiMessageId] = nil
                    return
                case "cancelled", "expired":
                    finishCloudRunAsFailed(
                        aiMessageId: aiMessageId,
                        runController: runController,
                        code: "PLANNING_CLOUD_TASK_GONE",
                        copy: String(localized: "这次的个性化规划已失效。这条回答不是个性化方案，重新发送刚才的话即可再试。")
                    )
                    cloudPlanningPollTasks[aiMessageId] = nil
                    return
                default: // uploading/queued/running：真实阶段推进（幂等，终态锁兜底）
                    runController?.advance(to: .cloudPlanning, cloudTaskID: start.cloudTaskID)
                }
            } catch is CancellationError {
                return
            } catch {
                consecutiveFailures += 1
                if consecutiveFailures >= 5 {
                    finishCloudRunAsFailed(
                        aiMessageId: aiMessageId,
                        runController: runController,
                        code: "PLANNING_CLOUD_UNREACHABLE",
                        copy: String(localized: "这次个性化规划没有完成：网络暂时不可用。这条回答不是个性化方案，网络恢复后重新发送即可再试。")
                    )
                    cloudPlanningPollTasks[aiMessageId] = nil
                    return
                }
            }
        }
        // 轮询超上限：云端任务可能仍在跑但不再等待——落明确失败，可重发
        finishCloudRunAsFailed(
            aiMessageId: aiMessageId,
            runController: runController,
            code: "PLANNING_POLL_TIMEOUT",
            copy: String(localized: "这次个性化规划等待超时。这条回答不是个性化方案，可以重新发送再试一次。")
        )
        cloudPlanningPollTasks[aiMessageId] = nil
    }

    /// 云端运行失败终态的统一落盘（信封失败终态 + 消息定稿为运行卡失败态）。
    /// 2026-11-02：两类历史病灶收口——
    /// ① 领取已成功（消息已带方案+就绪终态）时，迟到的失败收尾整体跳过：
    ///   此前会把已交付方案抹成「已就绪无方案」死卡（真机实锤）；
    /// ② 控制器信封已终态（fail 被终态锁拒绝）或控制器缺席时，不再把
    ///   「就绪信封/nil 信封」当失败载荷写库——一律从消息当前信封强制构造
    ///   failed 终态，保证失败定稿永远携带失败信封。
    private func finishCloudRunAsFailed(
        aiMessageId: UUID,
        runController: HoloContextPlanRunController?,
        code: String,
        copy: String
    ) {
        let currentView = (chatRepo?.messages ?? messages).first(where: { $0.id == aiMessageId })
        // 已交付保护：方案在库且信封已就绪，这条失败写没有意义
        if let envelope = currentView?.contextPlanRunJSON.flatMap(HoloContextPlanRunController.decode(_:)),
           envelope.stage == .draftReady,
           currentView?.contextPlanJSON?.isEmpty == false {
            logger.error("PLAN-DIAG 迟到失败写被丢弃（方案已交付）：message=\(aiMessageId) code=\(code)")
            return
        }
        runController?.fail(code: code)
        let previous: HoloContextPlanRunEnvelope?
        if runController?.envelope.stage == .failed {
            previous = runController?.envelope
        } else {
            // fail 被终态锁拒绝（如控制器已 draftReady）或无控制器：回读消息信封兜底
            previous = currentView?.contextPlanRunJSON.flatMap(HoloContextPlanRunController.decode(_:))
        }
        let failedRunJSON = HoloContextPlanRunController.encode(
            HoloContextPlanRunController.interruptedEnvelope(
                for: aiMessageId,
                previous: previous,
                failureCode: code
            )
        )
        chatRepo?.finalizeMessage(
            aiMessageId,
            finalContent: copy,
            intent: nil,
            extractedDataJSON: nil,
            parsedBatchJSON: nil,
            executionBatchJSON: nil,
            rawLogJSON: nil,
            contextPlanRunJSON: failedRunJSON,
            messageType: .contextPlan
        )
    }

    private struct ContextPlanRunIDEnvelope: Decodable {
        let runID: String
    }

    /// 返回剥离 marker 后的正文 + 实际引用的记忆 ID（供消息持久署名）。
    /// 只认模型显式引用标记（09-R13）：词重合兜底已删除——「我不游泳」也会被
    /// 词重合算成引用游泳记忆（实测反例），冒领的归因比没有归因更糟。
    /// 缺标记时只保留「本次提供」事实，不擅称「回答引用」。
    private func consumeMemoryUsageMarker(
        from text: String,
        availableMemoryIDs: [String],
        memoryEntries: [HoloMemorySummaryEntry],
        channel: HoloMemoryReceiptChannel
    ) -> (cleanText: String, usedMemoryIDs: [String]) {
        let result = HoloMemoryUsageMarker.parseAndStrip(
            text,
            allowedMemoryIDs: Set(availableMemoryIDs)
        )
        let usedMemoryIDs = result.usedMemoryIDs
        if !usedMemoryIDs.isEmpty {
            let notice = String(localized: "Holo 参考了 \(usedMemoryIDs.count) 条已记住的信息")
            HoloMemoryReceiptStore.record(
                kind: .use,
                channel: channel,
                memoryIDs: usedMemoryIDs,
                message: notice
            )
            recordMemoryUsage(usedMemoryIDs)
            // 提示保留到下一轮（减法原型⑥）：署名入口不能 3 秒消失，
            // 否则用户来不及核对「用了哪几条」。memoryNotice 在下一条
            // 用户消息发送流程中会被置空。
            memoryNotice = notice
        }
        return (result.cleanText, usedMemoryIDs)
    }

    /// 使用统计写入：走 repository 专用通道，不进版本链、不触发萃取调度；失败静默（统计非关键数据）。
    private func recordMemoryUsage(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        Task {
            guard let repository = try? await HoloMemoryRuntime.shared.repository() else { return }
            try? await repository.recordUsage(ids: ids, now: Date())
        }
    }

    /// 目标规划追问走 chat userContext 注入（含记忆 marker 规则），历史链路没有剥标记——
    /// 统一在此剥离并把引用计入使用统计，防止 [[HOLO_MEMORY_IDS:]] 原文漏进气泡。
    private func strippedGoalPlanningText(_ text: String, allowedMemoryIDs: [String]) -> String {
        let marker = HoloMemoryUsageMarker.parseAndStrip(
            text,
            allowedMemoryIDs: Set(allowedMemoryIDs)
        )
        if !marker.usedMemoryIDs.isEmpty {
            HoloMemoryReceiptStore.record(
                kind: .use,
                channel: .chat,
                memoryIDs: marker.usedMemoryIDs,
                message: String(localized: "Holo 参考了 \(marker.usedMemoryIDs.count) 条已记住的信息")
            )
            recordMemoryUsage(marker.usedMemoryIDs)
        }
        return marker.cleanText
    }

    private func retryConfigurationLoadIfNeeded() async {
        // 正式能力统一由 Holo 后端提供，不读取客户端模型配置。
    }

// MARK: - Capability Tap

    func handleCapabilityTap(_ capability: HoloAICapability) {
        switch capability.id {
        case .onboarding:
            inputText = String(localized: "我是新用户，能教我怎么用 Holo 吗？")
        case .todayState:
            // 确认权原则（2026-08-22 东林拍板）：预填不发送，
            // 与深度分析场景面板同一底线——用户看到并确认将发出的话再按发送。
            inputText = String(localized: "帮我看看今天的整体状态")
            return
        case .recentAnalysis:
            // 甲方案（2026-08-22）：不再点击即发——点开场景面板，
            // 由用户选场景并确认发送，发起的确认权在用户。
            showAnalysisScenarioPanel.toggle()
            return
        case .longTermPatterns:
            // 与「今日状态」同类：快问快答也走预填确认
            inputText = String(localized: "你了解我哪些长期偏好和模式？")
            return
        case .goalPlanning:
            startGoalPlanning(seedText: nil)
            return
        case .periodReplay:
            // 弹周期选择 Sheet，选完后走 startPeriodReplay（独立流程，不走 sendMessage）
            showPeriodReplayPicker = true
            return
        }
        Task { await sendMessage() }
    }

    // MARK: - Period Replay（周期回放，从记忆长廊迁移而来）

    /// 周期回放交给应用级协调器执行，页面销毁、息屏或冷启动都能从原消息继续。
    func startPeriodReplay(periodType: MemoryInsightPeriodType, start: Date, end: Date) async {
        if !HoloAIFeatureFlags.aiDataProcessingConsentGranted {
            guard await HoloAIConsentCoordinator.shared.ensureConsent() else { return }
        }
        // 云端回放轨道的首次确认（v2：含健康摘要说明）：未同意时本次走本地，下次生效
        if HoloAIFeatureFlags.cloudDeepAnalysisEnabled,
           !HoloCloudAnalysisService.privacyConsented {
            showCloudPrivacySheet = true
        } else if HoloCloudAnalysisService.shared.canTakeCloudTask() {
            // 云端接管即注册推送（「回放已生成」通知）；拒绝不影响生成
            #if canImport(UIKit)
            HoloCloudPushTokenService.shared.requestAuthorizationAndRegister()
            #endif
        }
        await HoloPeriodReplayCoordinator.shared.start(
            periodType: periodType,
            start: start,
            end: end
        )
    }

    /// 首页胶囊 / 系统通知直达洞察：把已生成的洞察直接落成回放卡片。
    /// 卡片落地即视为「看过」（方案 §7.5），随后刷新首页候选让胶囊让位；
    /// 洞察已不可用时什么都不做——不 markRead，胶囊保留。
    func openScheduledInsight(id: UUID) async {
        let repository = MemoryInsightRepository()
        guard let insight = repository.fetchAvailableInsight(id: id),
              insight.parsedPayload != nil else { return }
        try? repository.markRead(insight: insight)
        HomeScheduleService.shared.refresh()
        HoloPeriodReplayCoordinator.shared.presentCachedInsight(insight)
    }

    // MARK: - Quick Actions（兼容旧入口）

    func sendQuickAction(_ action: QuickAction) {
        if action == .planGoal {
            startGoalPlanning(seedText: nil)
            return
        }
        inputText = action.prompt
        Task { await sendMessage() }
    }

    // MARK: - Clear

    func clearMessages() {
        if chatRepo == nil {
            bootstrapChatRepositoryIfNeeded()
        }
        chatRepo?.clearAllMessages()
    }

    // MARK: - Metadata Lazy Load

    /// 触发单条消息的元数据加载（带 debounce 合并）
    func loadMetadataIfNeeded(for messageId: UUID) {
        metadataLoadPendingIds.insert(messageId)
        metadataLoadTask?.cancel()
        metadataLoadTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            try? await Task.sleep(nanoseconds: 80_000_000) // 80ms debounce
            guard !Task.isCancelled else { return }
            let ids = Array(self.metadataLoadPendingIds)
            self.metadataLoadPendingIds.removeAll()
            await self.chatRepo?.loadMetadataForMessagesIfNeeded(ids)
        }
    }

    // MARK: - Goal Planning

    /// 从持久化恢复进行中的目标问答（仅内存态缺失时）。
    /// draftReady 态连带恢复草案，让页面重建后草案卡照常显示。
    private func restoreActiveGoalPlanningIfNeeded() {
        guard activeGoalPlanningSession == nil, goalDraftForReview == nil else { return }
        guard let restored = GoalPlanningSessionStore.restore() else { return }
        guard restored.session.status == .collecting || restored.session.status == .draftReady else {
            GoalPlanningSessionStore.clear()
            return
        }
        activeGoalPlanningSession = restored.session
        if restored.session.status == .draftReady {
            goalDraftForReview = restored.draftForReview
        }
    }

    func startGoalPlanning(seedText: String?) {
        // 进入目标规划即清掉已挂起的分析场景与面板，避免双模式横幅同时抢输入框
        showAnalysisScenarioPanel = false
        if pendingScenarioIntent != nil {
            if let prefill = lastScenarioPrefill, inputText == prefill.question {
                inputText = ""
            }
            pendingScenarioIntent = nil
            lastScenarioPrefill = nil
        }

        // 目标共创开闸时，旧入口直接指向新流程（同一会话）；关闸走原有链路
        if HoloAIFeatureFlags.goalWorkshopEnabled {
            goalWorkshopLaunch = .new(seedText: seedText)
            return
        }
        Task { @MainActor in
            await retryConfigurationLoadIfNeeded()
            await ensureChatRepositoryReady()
            guard let chatRepo else { return }

            // 额度预检（按统一月度 AI 积分池）：余量为 0 时落付费墙卡片，不进问答流程；
            // 不再按每日次数上限拦截或压缩追问轮数，余量不足由后端拦截 + 额度卡片兜底。
            let planningMaxTurns = GoalPlanningSession.defaultMaxTurns
            if HoloEntitlementState.shared.creditQuota.remaining <= 0 {
                _ = chatRepo.addMessage(
                    role: "assistant",
                    content: HoloQuotaError.goalPlanningExhaustedMessage(
                        isPlusActive: HoloEntitlementState.shared.isPlusActive
                    ),
                    messageType: .quotaExhausted
                )
                return
            }

            let userMessageId: UUID?
            if let seedText, !seedText.isEmpty {
                userMessageId = chatRepo.addMessage(role: "user", content: seedText, messageType: .goalPlanning)
            } else {
                userMessageId = nil
            }

            let aiMessageId = chatRepo.addStreamingMessage(
                role: "assistant",
                parentMessageId: userMessageId,
                messageType: .goalPlanning
            )
            isStreaming = true
            streamingText = ""
            defer {
                isStreaming = false
                streamingText = ""
            }

            do {
                let userContext = await UserContextBuilder.shared.buildContext()
                let allowedMemoryIDs = userContext.memorySummary?.sourceIDs ?? []
                var lastFlush = ContinuousClock.now
                let result = try await goalPlanningCoordinator.startStreaming(
                    seedText: seedText,
                    userContext: userContext,
                    provider: provider,
                    maxTurns: planningMaxTurns,
                    onQuestionText: { [weak self] partial in
                        guard let self else { return }
                        let now = ContinuousClock.now
                        if now - lastFlush > .milliseconds(33) {
                            self.streamingText = self.strippedGoalPlanningText(partial, allowedMemoryIDs: allowedMemoryIDs)
                            lastFlush = now
                        }
                    },
                    onDraftGenerating: { [weak self] in
                        self?.streamingText = String(localized: "信息已经清楚了，正在为你整理目标计划…")
                    }
                )
                activeGoalPlanningSession = result.session
                GoalPlanningSessionStore.save(session: result.session, draftForReview: result.draft)
                if let draft = result.draft {
                    goalDraftForReview = draft
                    let summary = String(localized: "我为你整理好了目标计划「\(draft.title)」（\(draft.cardSummary)），你可以点击下方卡片确认或微调细节。")
                    chatRepo.finalizeMessage(
                        aiMessageId,
                        finalContent: summary,
                        intent: nil,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        analysisContextJSON: nil,
                        rawLogJSON: nil,
                        messageType: .goalPlanning
                    )
                } else if let question = result.assistantText {
                    let cleanQuestion = strippedGoalPlanningText(question, allowedMemoryIDs: allowedMemoryIDs)
                    streamingText = cleanQuestion
                    chatRepo.finalizeMessage(
                        aiMessageId,
                        finalContent: cleanQuestion,
                        intent: nil,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        analysisContextJSON: nil,
                        rawLogJSON: nil,
                        messageType: .goalPlanning
                    )
                }
            } catch {
                if let quotaError = error as? HoloQuotaError {
                    errorMessage = quotaError.userMessage
                    // 额度按天重置是确定终态：会话不能继续占用聊天入口，
                    // 否则后续普通消息仍会被路由成规划回答、反复触发额度报错。
                    activeGoalPlanningSession = nil
                    GoalPlanningSessionStore.clear()
                    chatRepo.finalizeMessage(
                        aiMessageId,
                        finalContent: quotaError.userMessage,
                        intent: nil,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        analysisContextJSON: nil,
                        rawLogJSON: nil,
                        messageType: .quotaExhausted
                    )
                } else {
                    // errorMessage 没有界面消费点，失败必须落到气泡，否则用户发消息石沉大海
                    let userMessage = HoloAIUserErrorMapper.message(for: error)
                    errorMessage = userMessage
                    chatRepo.finalizeMessage(
                        aiMessageId,
                        finalContent: String(localized: "目标规划没有完成：\(userMessage) 可以再试一次，或直接用文字告诉我你的目标。"),
                        intent: nil,
                        extractedDataJSON: nil,
                        parsedBatchJSON: nil,
                        executionBatchJSON: nil,
                        analysisContextJSON: nil,
                        rawLogJSON: nil,
                        messageType: .goalPlanning
                    )
                }
            }
        }
    }

    private func handleGoalPlanningReply(_ text: String, session: GoalPlanningSession) async {
        guard let chatRepo else { return }
        inputText = ""
        errorMessage = nil
        let userMessageId = chatRepo.addMessage(role: "user", content: text, messageType: .goalPlanning)
        let aiMessageId = chatRepo.addStreamingMessage(
            role: "assistant",
            parentMessageId: userMessageId,
            messageType: .goalPlanning
        )
        isStreaming = true
        streamingText = ""
        defer {
            isStreaming = false
            streamingText = ""
        }

        do {
            let userContext = await UserContextBuilder.shared.buildContext()
            let allowedMemoryIDs = userContext.memorySummary?.sourceIDs ?? []
            var lastFlush = ContinuousClock.now
            let result = try await goalPlanningCoordinator.handleUserReplyStreaming(
                text,
                session: session,
                userContext: userContext,
                provider: provider,
                onQuestionText: { [weak self] partial in
                    guard let self else { return }
                    let now = ContinuousClock.now
                    if now - lastFlush > .milliseconds(33) {
                        self.streamingText = self.strippedGoalPlanningText(partial, allowedMemoryIDs: allowedMemoryIDs)
                        lastFlush = now
                    }
                },
                onDraftGenerating: { [weak self] in
                    self?.streamingText = String(localized: "信息已经清楚了，正在为你整理目标计划…")
                }
            )
            activeGoalPlanningSession = result.session
            GoalPlanningSessionStore.save(session: result.session, draftForReview: result.draft)
            if let draft = result.draft {
                goalDraftForReview = draft
                let summary = String(localized: "我为你整理好了目标计划「\(draft.title)」（\(draft.cardSummary)），你可以点击下方卡片确认或微调细节。")
                chatRepo.finalizeMessage(
                    aiMessageId,
                    finalContent: summary,
                    intent: nil,
                    extractedDataJSON: nil,
                    parsedBatchJSON: nil,
                    executionBatchJSON: nil,
                    analysisContextJSON: nil,
                    rawLogJSON: nil,
                    messageType: .goalPlanning
                )
            } else if let question = result.assistantText {
                let cleanQuestion = strippedGoalPlanningText(question, allowedMemoryIDs: allowedMemoryIDs)
                streamingText = cleanQuestion
                chatRepo.finalizeMessage(
                    aiMessageId,
                    finalContent: cleanQuestion,
                    intent: nil,
                    extractedDataJSON: nil,
                    parsedBatchJSON: nil,
                    executionBatchJSON: nil,
                    analysisContextJSON: nil,
                    rawLogJSON: nil,
                    messageType: .goalPlanning
                )
            }
        } catch {
            if let quotaError = error as? HoloQuotaError {
                errorMessage = quotaError.userMessage
                // 同 startGoalPlanning：额度终态必须释放会话，让聊天入口回到普通对话，
                // 不能让用户后续每条消息都被当成规划回答反复撞额度墙。
                activeGoalPlanningSession = nil
                GoalPlanningSessionStore.clear()
                chatRepo.finalizeMessage(
                    aiMessageId,
                    finalContent: quotaError.userMessage,
                    intent: nil,
                    extractedDataJSON: nil,
                    parsedBatchJSON: nil,
                    executionBatchJSON: nil,
                    analysisContextJSON: nil,
                    rawLogJSON: nil,
                    messageType: .quotaExhausted
                )
            } else {
                // 同上：失败写气泡，避免静默失败
                let userMessage = HoloAIUserErrorMapper.message(for: error)
                errorMessage = userMessage
                chatRepo.finalizeMessage(
                    aiMessageId,
                    finalContent: String(localized: "目标规划没有完成：\(userMessage) 可以再试一次，或直接用文字告诉我你的目标。"),
                    intent: nil,
                    extractedDataJSON: nil,
                    parsedBatchJSON: nil,
                    executionBatchJSON: nil,
                    analysisContextJSON: nil,
                    rawLogJSON: nil,
                    messageType: .goalPlanning
                )
            }
        }
    }

    func cancelGoalPlanning() {
        activeGoalPlanningSession?.status = .cancelled
        goalDraftForReview = nil
        showGoalDraftReview = false
        GoalPlanningSessionStore.clear()
        _ = chatRepo?.addMessage(
            role: "assistant",
            content: String(localized: "已取消这次目标规划。"),
            messageType: .goalPlanning
        )
        activeGoalPlanningSession = nil
    }

    func markGoalPlanningConfirmed() {
        activeGoalPlanningSession?.status = .confirmed
        goalDraftForReview = nil
        showGoalDraftReview = false
        GoalPlanningSessionStore.clear()
        activeGoalPlanningSession = nil
    }

    func finishGoalPlanningSave(_ result: GoalDraftSaveResult) {
        let goal = result.goal
        var metricSummary: String? = nil
        if goal.goalKindEnum != .process, let target = goal.metricTargetValueDouble {
            let fmt: (Double) -> String = { v in
                v.rounded() == v ? String(Int(v)) : String(format: "%.1f", v)
            }
            let unitSuffix = (goal.metricUnit ?? "").isEmpty ? "" : " \(goal.metricUnit ?? "")"
            if goal.goalKindEnum == .target, let baseline = goal.baselineValueDouble {
                metricSummary = "\(fmt(baseline)) → \(fmt(target))\(unitSuffix)"
            } else {
                metricSummary = String(localized: "目标 \(fmt(target))\(unitSuffix)")
            }
        }

        var extractedData: [String: String] = [
            "goalId": goal.id.uuidString,
            "goalTitle": goal.title,
            "createdTaskCount": "\(result.createdTaskCount)",
            "createdHabitCount": "\(result.createdHabitCount)"
        ]
        if let metricSummary {
            extractedData["metricSummary"] = metricSummary
        }

        let closingMessage: String
        if let metricSummary {
            closingMessage = String(localized: "目标「\(goal.title)」已经建好了，核心指标是 \(metricSummary)，同时帮你安排了 \(result.createdTaskCount) 个任务和 \(result.createdHabitCount) 个习惯。之后可以在目标详情里随时记录进展，点下面卡片就能直接查看。")
        } else {
            closingMessage = String(localized: "目标「\(goal.title)」已经建好了，共生成 \(result.createdTaskCount) 个任务和 \(result.createdHabitCount) 个习惯。点下面卡片可以直接进入目标详情开始推进。")
        }

        _ = chatRepo?.addMessage(
            role: "assistant",
            content: closingMessage,
            extractedDataJSON: Self.encodeExtractedData(extractedData),
            messageType: .goalPlanning
        )
        markGoalPlanningConfirmed()
    }

    // MARK: - Session History

    /// 小批量加载更早消息。视口保持由 ChatScrollController 负责，
    /// ViewModel 只暴露明确的成功/失败状态，便于顶部提供轻量重试。
    func loadEarlierSession() async -> ChatHistoryPageResult {
        guard !isLoadingEarlierSession else {
            return .loaded(0, hasEarlierMessages: hasEarlierSessions)
        }
        isLoadingEarlierSession = true
        earlierHistoryLoadFailed = false
        defer { isLoadingEarlierSession = false }

        guard let chatRepo else {
            earlierHistoryLoadFailed = true
            return .failed(hasEarlierMessages: hasEarlierSessions)
        }

        let result = await chatRepo.loadEarlierSessionLightweightMessagesAsync()
        earlierHistoryLoadFailed = result.didFail
        hasEarlierSessions = result.hasEarlierMessages
        return result
    }
}

// MARK: - Quick Action

enum QuickAction: String, CaseIterable {
    case recordExpense = "记一笔消费"
    case createTask = "创建任务"
    case recordMood = "记录心情"
    case checkIn = "习惯打卡"
    case weeklyReport = "本周总结"
    case createNote = "记笔记"
    case queryTasks = "今日任务"
    case queryHabits = "习惯状态"
    case planGoal = "规划目标"

    var prompt: String {
        switch self {
        case .recordExpense: return String(localized: "帮我记一笔消费")
        case .createTask: return String(localized: "帮我创建一个任务")
        case .recordMood: return String(localized: "记录我现在的心情")
        case .checkIn: return String(localized: "帮我打卡")
        case .weeklyReport: return String(localized: "生成本周总结")
        case .createNote: return String(localized: "帮我记一条笔记")
        case .queryTasks: return String(localized: "今天有什么待办")
        case .queryHabits: return String(localized: "今天习惯完成了吗")
        case .planGoal: return ""
        }
    }

    var icon: String {
        switch self {
        case .recordExpense: return "yensign.circle"
        case .createTask: return "checklist"
        case .recordMood: return "heart.circle"
        case .checkIn: return "flame.circle"
        case .weeklyReport: return "chart.bar"
        case .createNote: return "note.text"
        case .queryTasks: return "list.bullet.circle"
        case .queryHabits: return "chart.bar.xaxis"
        case .planGoal: return "target"
        }
    }
}
