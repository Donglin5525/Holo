//
//  HoloApp.swift
//  Holo
//
//  应用入口 - Holo AI 个人助理
//

import SwiftUI
import BackgroundTasks
import UniformTypeIdentifiers

/// Holo 应用入口
/// 一款"个人数据资产 + AI 规划"一体化的个人 AI 助理
@main
struct HoloApp: App {

    // MARK: - Observed Objects

    /// 深色模式管理器
    @StateObject private var darkModeManager = DarkModeManager.shared
    @StateObject private var plusActionCoordinator = HoloPlusActionCoordinator.shared
    /// 识图记账落点页（待复核 / 最近结果）：置顶弹层，见 ReceiptBookingPagePresenter
    @ObservedObject private var receiptBookingPresenter = ReceiptBookingPagePresenter.shared
    /// 通知权限说明页（建完第一个习惯后）：协调器是唯一状态源，这里只负责置顶呈现
    @ObservedObject private var notificationPermission = NotificationPermissionCoordinator.shared
    @ObservedObject private var strongReminderScheduler = StrongReminderScheduler.shared
    /// 统一即时 AI 数据处理授权弹层：首次发起 AI 功能时置顶询问，同意后自动续跑
    @ObservedObject private var aiConsentCoordinator = HoloAIConsentCoordinator.shared

    /// 应用锁：isLocked 在冷启动首帧前同步确定，根部闸门层防内容闪现（方案 §5.3）
    @ObservedObject private var appLock = AppLockManager.shared

    /// 外接硬件键盘在位状态：根部注入 `holoHasHardwareKeyboard` 环境（iPad 纸本工作台 v3 键盘模式地基）
    @State private var keyboardMode = HoloKeyboardMode()

    /// APNs 推送（云端分析完成通知）：UIApplicationDelegateAdaptor 只为接收
    /// 远程通知 token 回调（didRegister/didFail），SwiftUI App 没有该回调入口。
    @UIApplicationDelegateAdaptor(HoloPushAppDelegate.self) private var pushAppDelegate

    /// 外部文件导入状态（拖拽 CSV 到模拟器 / "Open In" 打开）
    @State private var pendingImportURL: CSVFileURL?

    /// 产品埋点：会话去重状态——冷启动首激活记 cold 会话，此后仅「后台回前台」记 foreground
    @State private var hasLoggedSession = false
    @State private var lastScenePhase: ScenePhase = .background

    #if DEBUG
    /// 调试钩子：HOLO_DEBUG_AUTO_SURFACE=membership 时启动后直接弹会员中心，
    /// 供锁屏/无 idb 环境下的自动化截图与验收使用。Release 构建不参与编译。
    @State private var isDebugMembershipPresented = false
    #endif

    /// 场景阶段：前后台切换驱动 Agent 后台续跑（Agent Runtime 为产品默认能力）
    @Environment(\.scenePhase) private var scenePhase

    // MARK: - Initialization

    init() {
        // hosted test 宿主：不启动任何业务服务，app 只需提供活着的主线程与 bundle。
        // 正常启动的后台服务/通知监听会与测试 task 并发交互，触发运行时 double-free 崩溃。
        guard !TestHostEnvironment.isHostedByXCTest else { return }
        #if DEBUG
        if HoloGrowthValidation.isRequested { return }
        #endif

        // 建模、指纹检查与升级备份在后台完成；业务页面由根部存储门等待成功后挂载。
        HoloProductAnalytics.shared.trackLaunchAttempt(background: UIApplication.shared.applicationState == .background)
        CoreDataStack.shared.prepareIfNeeded()

        // 同步设置通知代理，确保冷启动时 didReceive 不被错过
        TodoNotificationService.shared.setupDelegate()
        TodoNotificationService.shared.registerNotificationCategories()

        // 注册后台洞察生成任务
        MemoryInsightBackgroundService.shared.registerBackgroundTask()

        // 注册周期性支出自动补账任务
        SpendingProjectBackgroundService.shared.registerBackgroundTask()

        // 理解引擎：授权撤销 → 影子残留全清（数据边界：影子产物只在授权内存留）
        UnderstandingConsentSweeper.install(.holoAIDataProcessingConsentDidChange)
        HoloAILifecycleInvalidator.installObservers()

        // 长期记忆只保留严格语义 V2；先清理旧格式，再允许新洞察写入候选。
        HoloLongTermMemoryStore.performSemanticV2MigrationIfNeeded()

        // 迁移旧格式学习映射 key（type|candidate → type|primary|candidate）
        CategoryLearnedMapping.migrateOldFormatKeys()

        // 卡顿取证（2026-10-08 掉帧诊断）：只订阅 MetricKit 落盘，无行为影响；
        // 与 CloudImportRelay 的同步批次日志对时，定位「卡顿时刻主线程在干什么」
        HoloHangDiagnosticCollector.shared.startIfNeeded()
        // 上次崩溃的诊断在这里就补报（2026-12-10 闪退上报）：不等到业务库就绪之后——
        // 启动早期就崩的用户，等不到那一步，这份报告是他唯一能留下的线索。
        Task { await HoloProductAnalytics.shared.uploadPendingDiagnosticsIfNeeded() }

        // 签名未携带 iCloud entitlement 时，CloudKit 容器初始化会触发系统 trap。
        // 因此只在运行时确认可用后提前启动监听；设置页仍可按需展示不可用状态。
        if CloudKitRuntimeAvailability.isAvailable {
            _ = ICloudSyncStatusService.shared
            // 启动即静默拉一次账号状态：列表空态的「首次同步尚未完成」判断
            // 和手动同步的结果反馈都依赖它，不能等到打开设置页才开始
            Task { await ICloudSyncStatusService.shared.warmUpAccountStatus() }
        }

    }

    /// 所有会读写业务库的启动服务都在成功就绪后装配，失败态只展示恢复说明。
    private func startStoreDependentServices() {
        // 回调必须先于云端任务恢复接线。
        _ = HoloPeriodReplayCoordinator.shared
        ThoughtTopicLinkBackfillBootstrap.performIfNeeded()
        FinanceProjectIncomeDetachBootstrap.performIfNeeded()
        Task.detached(priority: .utility) {
            await ThoughtSemanticPipeline.shared.bootstrap()
        }
        Task { await CategoryLearningStore.shared.bootstrap() }
        TaskExecutionMigration.runIfNeeded()
        TodoListEphemeralMigration.runIfNeeded()
        HoloWidgetSnapshotService.shared.startObserving()
        // 专注：触碰单例即安装锁屏 / 灵动岛按钮的指令处理，并恢复被系统杀掉前正在进行的专注
        _ = FocusEngine.shared
        HoloHomeScreenQuickActionService.shared.startObserving()
        GoalMilestoneAnnouncer.shared.startObserving()
        HoloReplayDigestObserver.startObserving()
        HoloReportUnderstandingCoordinator.startObserving()
    }

    // MARK: - Body

    // MARK: - 影子理解试跑（启动参数 -understandingShadowRun，DEBUG-only；东林 11-14
    // 禁令：App 内不加调试口子，验收工具走启动参数）
    #if DEBUG
    @State private var understandingShadowResult: String?
    @State private var understandingShadowFinished = false

    @ViewBuilder
    private var understandingShadowRunView: some View {
        if let understandingShadowResult {
            UnderstandingShadowRunOverlay(summary: understandingShadowResult) {
                understandingShadowFinished = true
            }
        } else if understandingShadowFinished {
            Color.clear.ignoresSafeArea()
        } else {
            ProgressView(String(localized: "影子理解运行中…"))
                .padding(40)
                .task {
                    understandingShadowResult = await UnderstandingShadowLaunchRunner.runAndSummarize()
                }
        }
    }
    #else
    // Release：影子轮验收工具整体不编译（UnderstandingShadowLaunchRunner.swift 包在
    // #if DEBUG 里），此处给同名空壳让 body 的分支引用可编译——isRequested 恒 false，
    // 分支永不进入，线上行为零影响
    private enum UnderstandingShadowLaunchRunner {
        static var isRequested: Bool { false }
    }

    @ViewBuilder
    private var understandingShadowRunView: some View { EmptyView() }
    #endif

    var body: some Scene {
        WindowGroup {
            if TestHostEnvironment.isHostedByXCTest {
                // 测试宿主不渲染业务 UI：HomeView 等界面的 .task 会启动
                // HomeScheduleService/各 ViewModel 刷新，同样会与测试并发交互导致崩溃。
                Color.clear.ignoresSafeArea()
            } else if isGrowthValidationRequested {
                growthValidationView
            } else if HoloChartGalleryView.isRequested {
                HoloChartGalleryView()
            } else if UnderstandingShadowLaunchRunner.isRequested {
                understandingShadowRunView
            } else {
                // 应用锁闸门层与业务根视图同帧渲染：锁定时首帧即锁屏，无内容闪现；
                // 热回时由 AppLockManager 的系统级窗口盖住浮层（fullScreenCover/sheet）
                ZStack {
                    appRoot

                    if appLock.isLocked || appLock.isShowingPrivacyShield {
                        AppLockOverlayView()
                            .zIndex(10)
                            // 出现必须瞬时就位（不透明遮蔽），消失可淡出
                            .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    }
                }
                .animation(HoloAnimation.standard, value: appLock.isLocked)
            }
        }
        // iPad v2 骨架：系统菜单栏命令（接硬件键盘时顶部可见，快捷键任何页面生效）。
        // iPhone 同样注册：外接键盘时行为与旧「透明按钮」等价，菜单栏不可见无感知。
        .commands {
            HoloIPadCommands()
        }
    }

    private var isGrowthValidationRequested: Bool {
        #if DEBUG
        HoloGrowthValidation.isRequested
        #else
        false
        #endif
    }

    @ViewBuilder private var growthValidationView: some View {
        #if DEBUG
        HoloGrowthValidationView()
        #else
        EmptyView()
        #endif
    }

    /// 业务根视图与启动链；hosted test 下不挂载（见 init 注释）。
    private var appRoot: some View {
        ContentView()
            // 全局键盘模式（iPad 纸本工作台 v3）：外接硬件键盘在位状态从根部下发，
            // 读取 `holoHasHardwareKeyboard` 的界面自行切换键盘工作态（弹层内容继承同一环境）
            .environment(\.holoHasHardwareKeyboard, keyboardMode.hasHardwareKeyboard)
            .modifier(HoloGrowthFeedbackModifier())
            .preferredColorScheme(darkModeManager.colorScheme)
            .onOpenURL { url in
                guard url.isFileURL else {
                    DeepLinkState.shared.handle(url: url)
                    return
                }
                let ext = url.pathExtension.lowercased()
                let supported: Set<String> = ["csv", "txt", "tsv", "xlsx", "zip"]
                guard supported.contains(ext) else { return }
                pendingImportURL = CSVFileURL(url: url)
            }
            .fullScreenCover(item: $pendingImportURL) { wrapper in
                CSVQuickImportView(fileURL: wrapper.url) {
                    pendingImportURL = nil
                }
                .holoContentColumn()
            }
            // 付费墙走置顶弹层（2026-11-24）：挂在根视图的 fullScreenCover 会被任何开着的
            // sheet 挡住——在打卡页 / 记账页里点 Plus 功能「按钮点击无响应」，或要关掉当前
            // 页面才弹。收起动画落定后才回调，购买后的续接动作届时再执行。
            .holoTopSheet(
                item: paywallRequest,
                style: .fullScreen,
                onDismiss: { plusActionCoordinator.paywallDidDismiss() }
            ) { request in
                HoloPlusPaywallView(context: request.context)
                    .holoContentColumn()
            }
            // 通知权限说明页同样置顶：建完习惯的表单正在收起，不能挂在会被它挡住的页面上
            .holoTopSheet(
                item: $notificationPermission.primerRequest,
                onDismiss: { notificationPermission.primerDidDismiss() }
            ) { request in
                NotificationPrimerView(
                    request: request,
                    onAccept: { notificationPermission.primerAccepted() },
                    onDecline: { notificationPermission.primerDeclined() },
                    onChangeTime: { hour, minute in
                        notificationPermission.updatePrimerReminderTime(hour: hour, minute: minute)
                    }
                )
            }
            // iOS 26 强提醒点开后的直达闭环浮层
            .holoTopSheet(
                item: $strongReminderScheduler.pendingArrival,
                onDismiss: { strongReminderScheduler.dismissArrival() }
            ) { payload in
                StrongReminderArrivalSheet(payload: payload) {
                    strongReminderScheduler.dismissArrival()
                }
            }
            // 统一即时 AI 授权弹层：任意模块发起 AI 功能未授权时置顶弹出，不与语音/工坊表单抢通道
            .holoTopSheet(
                item: $aiConsentCoordinator.activeRequest,
                onDismiss: { aiConsentCoordinator.handleDismiss() }
            ) { _ in
                HoloAIConsentSheet(
                    onGrant: { aiConsentCoordinator.accept() },
                    onDecline: { aiConsentCoordinator.decline() }
                )
                .holoContentColumn()
            }
            // 识图记账落点页同样置顶：截图后不管开着什么页面，确认页立刻盖在最上面
            .holoTopSheet(
                item: receiptBookingPage,
                onDismiss: {
                    // 复核弹层整体关闭后兜底广播：确保账本/账户汇总与最新入账一致
                    NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                }
            ) { page in
                switch page {
                case .review(let draftID):
                    ReceiptReviewListView(initialDraftID: draftID)
                        .holoSheetWidth(.form)
                        // 换草案时重建视图：直达路由与去重标记都跟着新草案走
                        .id(draftID)
                        .onAppear {
                            // 确认页真正到达才落「已自动弹出」去重标记（2026-10-14）：
                            // 没弹成就不落，下次回前台仍会重试
                            ReceiptBookingForegroundPresenter.acknowledge(draftID: draftID)
                        }
                case .captureReview(let draftID):
                    ScreenshotCaptureReviewListView(initialDraftID: draftID)
                        .holoSheetWidth(.form)
                        .id(draftID)
                        .onAppear {
                            ScreenshotCaptureForegroundPresenter.acknowledge(draftID: draftID)
                        }
                case .bookingSettings:
                    NavigationStack {
                        ReceiptBookingSettingsView()
                    }
                    .holoSheetWidth(.form)
                }
            }
            #if DEBUG
            .fullScreenCover(isPresented: $isDebugMembershipPresented) {
                HoloMembershipCenterView()
                    .holoContentColumn()
            }
            .task {
                // HOLO_DEBUG_AUTO_SURFACE=paywall 走既有协调器弹付费墙
                guard let surface = ProcessInfo.processInfo.environment["HOLO_DEBUG_AUTO_SURFACE"] else { return }
                // 等启动链的首批 task 与订阅状态刷新跑完，避免弹层被抢占或闪断
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if surface == "paywall" {
                    HoloPlusActionCoordinator.shared.requirePlus(context: .membershipCenter)
                } else if surface == "membership" {
                    isDebugMembershipPresented = true
                }
            }
            #endif
            .task {
                // 会员权益最先取（2026-11-24）：门禁、付费墙、小组件快照都读它，点小组件
                // 冷启动的深链更是首帧就要判权益——排在迁移等 await 之后会拉长空窗期
                let entitlementRefresh = Task { await HoloSubscriptionService.shared.refreshStatus() }
                // Debug / Release 均在库真正可用后装配服务，失败态不挂载此 task。
                startStoreDependentServices()
                // 产品埋点：首启事件 + 上次会话积压补报（独立于 Agent 能力，置于长 await 前）
                HoloProductAnalytics.shared.trackFirstLaunchIfNeeded()
                Task { await HoloProductAnalytics.shared.uploadIfNeeded() }

                await SensitiveDebugDataMigration.runIfNeeded()
                await entitlementRefresh.value
                #if DEBUG
                // Plus 功能验收通道：HOLO_DEBUG_PLUS=1 本地按 Plus 展示（不落盘、不与服务端同步权益）。
                // 放服务端刷新之后：后端免费态先落、本地覆盖最后写，测试机无网/有网都成立。
                if ProcessInfo.processInfo.environment["HOLO_DEBUG_PLUS"] == "1" {
                    HoloEntitlementState.shared.applyScreenshotPlusOverride()
                }
                #endif

                // 检查通知权限状态
                TodoNotificationService.shared.checkAuthorizationStatus()
                // 产品埋点：推送权限状态快照（变化才上报，覆盖老用户现状与设置回流）
                await HoloProductAnalytics.shared.trackNotificationPermissionSnapshot()

                // Store 就绪后安排下一次周期性支出补账；具体执行仍由系统后台策略决定
                await CoreDataStack.shared.waitUntilReady()
                // 仅 Xcode 显式请求时上报开发库 schema；日常开发包启动不执行管理操作。
                CloudKitSchemaInitializer.runIfRequested(container: CoreDataStack.shared.persistentContainer)
                // 先恢复用户主动发起的周期回放，再执行低优先级自动洞察与历史回填。
                await HoloPeriodReplayCoordinator.shared.appDidLaunch()

                #if DEBUG
                let appStoreScreenshotModeActive =
                    await HoloAppStoreScreenshotSeeder.runIfRequested()
                let simulatorMemoryValidationActive =
                    await HoloMemorySimulatorValidationScenario.runIfRequested()
                // Matter 模拟器纵向验收合成数据（-MatterDemoSeed 启动参数触发，幂等）
                await MatterDemoSeed.seedIfNeeded()
                // 财务可信度专项：模拟器端到端验收用合成账本（-HoloFinanceTrustDemoSeed 启动参数触发，幂等）
                await HoloFinanceTrustDemoSeed.seedIfNeeded()
                // 剧本文件演示数据（HOLO_STORY_FILE 指向 Documents 下的 JSON，按 storyId 幂等）
                await HoloStorySeeder.runIfRequested()
                #else
                let appStoreScreenshotModeActive = false
                let simulatorMemoryValidationActive = false
                #endif

                // 统一领域记忆链是唯一写入口；旧 JSON 仅保留一个版本用于迁移回滚。
                FinanceRepository.shared.setup()
                // 预置欢迎笔记：新用户首启种进想法模块（物理空表才种；重装误种由
                // SeedRevivalRepair 铁证清理）。与财务种子同链：库就绪即种，
                // 引导完成后 HomeView 深链直达。
                WelcomeNoteSeed.seedIfNeeded(context: CoreDataStack.shared.viewContext)
                #if DEBUG
                // 财务图表/账本模拟器纵向验收合成数据（-FinanceDemoSeed 启动参数触发，幂等）
                await FinanceDemoSeed.seedIfNeeded()
                // 影子理解引擎合成数据（-UnderstandingDemoSeed，幂等）：模拟器全链验证用
                await UnderstandingDemoSeed.seedIfNeeded()
                // 统计页「项目×分类」走查种子（-FinanceProjectSeed 触发，幂等）
                await FinanceDemoSeed.seedProjectIfNeeded()
                #endif

                if HoloAIFeatureFlags.agentRuntimeEnabled {
                    await MainActor.run {
                        HoloBackgroundContinuationManager.shared.appDidLaunch()
                        // 网络恢复自动唤醒等待网络的 Agent 任务（锁屏高可用）
                        HoloBackgroundContinuationManager.shared.startNetworkRecoveryMonitoring()
                        // 云端分析：恢复上次会话未领取的云端任务（结果云端暂存 ≤7 天）
                        HoloCloudAnalysisService.shared.recoverIfNeeded()
                        // 启动即注册远程通知（不弹授权）：云端任务完成推送的令牌上报失败
                        // 在下次启动自动补报——注册面不再只依赖深度分析/回放两个入口
                        HoloCloudPushTokenService.shared.registerRemoteNotifications()
                        // 设备会话预热（S01）：提前持钥换会话，首个业务请求不必等两段往返
                        HoloDeviceSessionManager.shared.warmUp()
                    }
                    // 遥测增量上报：上次会话的锁屏/租约/终态事件落服务端，出障可查
                    Task { await HoloAgentTelemetryUploader.shared.uploadIfNeeded() }
                }

                // 非首屏必需的启动维护延后错峰执行（2026-11-28 真机冷启动掉帧根治）：
                // 通知排期、小组件全量快照、历史标签归一化、记忆观测与语义对账不与首屏前 2.5s
                // 的滑动交互争抢主线程，波次间让出 RunLoop 保持 120Hz 帧预算（≤8.3ms）。
                Task { @MainActor in
                    HoloInteractionGate.shared.installProbeIfNeeded()
                    try? await Task.sleep(for: .seconds(2.5))
                    guard !Task.isCancelled else { return }
                    // 主线程治理（2026-12-06）：固定延时之外再看用户在不在操作，波次之间同样等安静
                    await HoloInteractionGate.shared.waitUntilIdle()

                    // 目标风险通知 + 各模块滚动本地通知排期（波次间让出主线程）
                    GoalNotificationService.shared.rescheduleAll()
                    await Task.yield()
                    await DailyBriefScheduler.shared.handleAppActivity()
                    await HabitReminderScheduler.shared.handleAppActivity()
                    await WeeklyBriefScheduler.shared.handleAppActivity()
                    await WeeklyReviewScheduler.shared.handleAppActivity()
                    await Task.yield()
                    await BillDueReminderScheduler.shared.handleAppActivity()
                    await BudgetOverrunNotificationService.shared.handleAppActivity()
                    await BudgetCarryoverNotificationService.shared.handleAppActivity()
                    await CreditCardDueReminderScheduler.shared.handleAppActivity()

                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    await HoloInteractionGate.shared.waitUntilIdle()

                    // 宣传图截图模式由 Seeder 全权提供可复现记忆数据；跳过迁移与候选重评估，
                    // 避免旧版本地记忆在启动时覆盖「待确认」演示状态。
                    if !simulatorMemoryValidationActive && !appStoreScreenshotModeActive {
                        await HoloMemoryRuntime.shared.migrateLegacyMemoryIfNeeded()
                        await HoloMemoryRuntime.shared.reconcilePendingCandidatesIfNeeded()
                        // 通用知识（v2.2）：存量分流迁移（幂等收据/断点续跑）必须先于新写入开放；
                        // 来源失效扇出挂业务保存/远端变更/授权变更信号。
                            await HoloInteractionGate.shared.waitUntilIdle()
                        await HoloMemoryRuntime.shared.migrateKnowledgeIfNeeded()
                        await HoloInteractionGate.shared.waitUntilIdle()
                        HoloMemoryRuntime.shared.startKnowledgeInvalidationFanout()
                    }
                    await HoloMemorySettings.shared.reconcileWithRepository()
                    if !simulatorMemoryValidationActive {
                        // 2026-12-14 统一理解底座收口：彻底退役旧版 7 域分拆萃取、个人情境旧调度器与影子实验调度器，
                        // 冷启动只保留记忆中心快照预热 + 唯一真源 HoloPortraitSynthesisRuntime 全局画像合成。
                        if !appStoreScreenshotModeActive {
                            Task.detached(priority: .utility) {
                                await HoloMemoryCenterViewModel.prewarmIfNeeded()
                                _ = await HoloPortraitSynthesisRuntime.runIfDue()
                            }
                        }
                    }

                    // 图片快捷指令自动记账（2026-09-14 方案 §27.2）：启动清理过期复核草案/证据（7 天），
                    // 不常驻轮询
                    ReceiptBookingResultStore.shared.purgeExpired()
                    SpendingProjectBackgroundService.shared.scheduleNextTask()
                    if !appStoreScreenshotModeActive {
                        // 后台任务已退役（做不完 ~40s 的洞察生成）：清掉老版本已排的任务
                        MemoryInsightBackgroundService.shared.scheduleBackgroundTask()
                        await MemoryInsightBackgroundService.shared.checkForegroundCompensation()
                    }
                    await Task.yield()

                    // 启动时轻量聚合未消费反馈（更新 rerank 用的偏好）
                    if InsightFeatureFlags.preferenceLearningEnabled {
                        let context = CoreDataStack.shared.viewContext
                        InsightFeedbackAggregator.shared.aggregate(in: context)
                    }

                    // AI 想法整理：首次启动 backfill + 恢复 pending 队列
                    let repository = ThoughtRepository()
                    repository.backfillTagAssignmentsIfNeeded()
                    repository.normalizeExistingTags()
                    // V2（2026-09-05 方案 §8.2）：旧 ai 关系标 legacy、词条身份回填（幂等，一次性）
                    repository.migrateLegacyThoughtIndexIfNeeded()
                    await Task.yield()

                    // 断网挂起 / 网络恢复续做（飞行模式写笔记等场景）
                    ThoughtOrganizationQueue.shared.startObservingNetwork()
                    ThoughtOrganizationQueue.shared.rebuildFromDatabase(coldStart: true)
                    // V2：仅恢复上次会话的持久任务展示，不再自动发起新一轮归并生成
                    Task {
                        await ThoughtTagConvergenceJob.shared.resumePersistedJobIfNeeded()
                    }
                    // 语义索引对账放在后台低优先级任务执行，不阻塞主线程
                    Task.detached(priority: .utility) {
                        await ThoughtSemanticChangeFeed.shared.reconcileAllThoughts()
                        await ThoughtSemanticPipeline.shared.kickQueue()
                    }

                    // 回收站启动维护：旧软删标记一次性迁移 + 30 天过期数据物理清理
                    Task {
                        await RecycleBinService.shared.performStartupMaintenance()
                    }

                    // 首屏数据准备后刷新一次小组件快照，保证冷启动后桌面数据可用
                    await HoloWidgetSnapshotService.shared.refreshAllSnapshots()

                    // 老用户首次升级：回填周期回放远期累计摘要（后台执行，不阻塞 UI）
                    Task {
                        await HoloReplayDigestService.shared.backfillIfNeeded(
                            historyRepo: MemoryInsightRepository()
                        )
                    }
                }
            }
            // §7.2：设备解锁（protected data 可用）后由 Scheduler 恢复等待解锁的 Agent 任务，
            // 并补刷健康/睡眠小组件（锁屏期间 HealthKit 加密不可读）
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIApplication.protectedDataDidBecomeAvailableNotification
                )
            ) { _ in
                if HoloAIFeatureFlags.agentRuntimeEnabled {
                    HoloBackgroundContinuationManager.shared.protectedDataDidBecomeAvailable()
                }
                if HealthRepository.shared.isAuthorized || HealthRepository.shared.hasRequestedPermission {
                    Task { @MainActor in
                        await HoloWidgetSnapshotService.shared.refreshHealthSnapshot(forceFetch: true)
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                handleScenePhaseChange(phase)
            }
            // 冷启动兜底（2026-11-24）：场景在首帧之前就已经是 active 时，上面的 onChange 不会
            // 触发，整段「回到前台」逻辑被整段跳过——截图记账确认页冷启动约一半不弹的根因
            //（专用模拟器实测 8 次只弹 3 次，日志坐实 onChange 从未执行）；同批被跳过的还有
            // 会话埋点、权益回前台刷新、各类提醒重排。首帧已是 active 就补跑一次。
            // 与推送深链冷启动时序是同一类坑（docs/_common/notes/push-deeplink-fix.md）。
            .onAppear {
                if scenePhase == .active, !hasLoggedSession {
                    handleScenePhaseChange(.active)
                }
            }
            .modifier(StoreConflictRecoveryGate())
    }

    /// 付费墙置顶呈现的 item：协调器仍是唯一状态源，这里只做 Bool → item 的桥接
    private var paywallRequest: Binding<HoloPlusPaywallRequest?> {
        Binding(
            get: {
                plusActionCoordinator.isPaywallPresented
                    ? HoloPlusPaywallRequest(context: plusActionCoordinator.context)
                    : nil
            },
            set: { plusActionCoordinator.isPaywallPresented = $0 != nil }
        )
    }

    private var receiptBookingPage: Binding<ReceiptBookingPage?> {
        Binding(
            get: { receiptBookingPresenter.page },
            set: { if $0 == nil { receiptBookingPresenter.dismiss() } }
        )
    }

    /// 场景阶段变化处理：回到前台 / 退后台的统一入口（onChange 与冷启动首帧兜底共用）。
    /// hasLoggedSession 只在 .active 分支置位，因此「尚未处理过 active」可以用它判定。
    private func handleScenePhaseChange(_ phase: ScenePhase) {
        #if DEBUG
        guard HoloMemorySimulatorValidationEnvironment.current == nil else { return }
        guard !HoloAppStoreScreenshotSeeder.isRequested else { return }
        #endif
        switch phase {
        case .background:
            // 退回桌面瞬间刷新长按快捷操作副标题，确保次日跨天或刚操作完即刻最新
            HoloHomeScreenQuickActionService.shared.refreshDynamicShortcuts()
            // 产品埋点：会话终点（与 .active 的 trackSessionStart 对称）+
            // 停前台定时上报 + 退后台兜底冲刷一次
            HoloProductAnalytics.shared.trackSessionEndIfNeeded()
            OnboardingDoorFlowCoordinator.shared.editorTrace?.record(.background)
            HoloProductAnalytics.shared.endForegroundFlushLoop()
            Task { await HoloProductAnalytics.shared.uploadIfNeeded() }
            // 2026-12-14 退役旧版后台 7 域观察调度，统一由全局画像合成在前台智能节流完成。
            if HoloAIFeatureFlags.agentRuntimeEnabled {
                HoloBackgroundContinuationManager.shared.appDidEnterBackground()
            }
        case .active:
            HoloInteractionGate.shared.installProbeIfNeeded()
            let isColdStart = !hasLoggedSession
            // 产品埋点：冷启动首激活记 cold 会话；inactive 抖动（拉下通知中心等）不重复记
            if isColdStart || lastScenePhase == .background {
                HoloProductAnalytics.shared.trackSessionStart(cold: isColdStart)
                HoloProductAnalytics.shared.trackRootVisible()
                hasLoggedSession = true
            }
            HoloProductAnalytics.shared.beginForegroundFlushLoop()
            Task { await HoloProductAnalytics.shared.uploadIfNeeded() }
            HoloPeriodReplayCoordinator.shared.appWillEnterForeground()
            #if DEBUG
            // 删除链路 UITest 冒烟播种：须在兜底弹出之前落盘，弹出检查才能看到草案
            ReceiptBookingResultStore.shared.seedDraftsForUITestsIfRequested()
            #endif
            // 图片快捷记账确认页必达（2026-09-22）：回前台统一兜底——存在
            // 未自动弹过的待复核草案就直接弹复核页。用户从横幅/图标/多任务
            // 任何一路回到 Holo 都命中这里，不再依赖快捷指令拉起或通知点击。
            // 2026-10-14 结果播报必达：确认页没弹（无待复核草案/非刚识别）时，
            // 拒识/失败等结果改由悬浮 toast 交代「这笔没入账」，不再只依赖通知权限。
            if !ReceiptBookingForegroundPresenter.presentIfNeeded()
                && !ScreenshotCaptureForegroundPresenter.presentIfNeeded() {
                if ScreenshotQuotaPaywallSurfacer.presentPaywallIfNeeded() {
                    if let latest = ReceiptBookingResultStore.shared.loadResults().first {
                        ReceiptBookingResultSurfacer.acknowledge(resultID: latest.id)
                    }
                    if let latest = ScreenshotCaptureResultStore.shared.loadResultsSync().first {
                        ScreenshotCaptureResultSurfacer.acknowledge(resultID: latest.id)
                    }
                } else if !ReceiptBookingResultSurfacer.surfaceIfNeeded() {
                    ScreenshotCaptureResultSurfacer.surfaceIfNeeded()
                }
            }
            // 冷启动时下列重任务已由 appRoot.task 错峰调度，不在首帧重复再跑一遍（2026-11-28）；
            // 仅「后台回前台」才执行回前台补偿，且延后 1.5s 避开刚回前台的首屏滑动窗口。
            if !isColdStart && lastScenePhase == .background {
                // 想法整理：断网期间回退 pending 的条目，回前台有网时续做（幂等）
                ThoughtOrganizationQueue.shared.appWillEnterForeground()
                // 权益状态回前台刷新：长期后台驻留后续订/降级/他设备购买，本会话档位需跟上
                Task { await HoloSubscriptionService.shared.refreshStatus() }
                // 跨设备会员绑定回前台续办（B1）：退避到期的重试与 Apple 侧撤销的发现都靠这条入口；
                // 已绑定 / 已被拒 / 未到时间的由绑定状态机就地判定，不发请求。与 Mac 每次窗口激活同口径
                Task { await AppleSignInAuthService.shared.refreshCredentialState() }
                // iCloud 同步回前台轻推（与 Mac 激活同口径，60s 冷却且无 toast 打扰）
                if CloudKitRuntimeAvailability.isAvailable {
                    Task { await ICloudSyncStatusService.shared.nudgeSyncOnForegroundIfNeeded() }
                }
                Task.detached(priority: .utility) {
                    try? await Task.sleep(for: .seconds(1.5))
                    await ThoughtSemanticChangeFeed.shared.reconcileAllThoughts()
                    await ThoughtSemanticPipeline.shared.kickQueue()
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    await HoloInteractionGate.shared.waitUntilIdle()
                    // 回前台滚动重排早报/习惯提醒/晨报：跨天驻留后文案快照已过期
                    await DailyBriefScheduler.shared.handleAppActivity()
                    await HabitReminderScheduler.shared.handleAppActivity()
                    await WeeklyBriefScheduler.shared.handleAppActivity()
                    await WeeklyReviewScheduler.shared.handleAppActivity()
                    await Task.yield()
                    // 财务提醒：周期账单到期（Plus）+ 预算超支检查 + 严格模式结转回执排期
                    await BillDueReminderScheduler.shared.handleAppActivity()
                    await BudgetOverrunNotificationService.shared.handleAppActivity()
                    await BudgetCarryoverNotificationService.shared.handleAppActivity()
                    // 信用卡还款提醒：权益可能在后台变化（续费恢复超额卡 / 过期降级到前 3 张）
                    await CreditCardDueReminderScheduler.shared.handleAppActivity()
                    await Task.yield()
                    await MemoryInsightBackgroundService.shared.checkForegroundCompensation()
                    // 健康洞察：回前台按需后台生成（单飞行 + 新鲜度节流；仅近 7 天访问过健康页
                    // 且已授权 AI 数据处理的用户），进健康页时洞察能已是最新
                    HealthInsightScheduler.shared.refreshIfNeeded(trigger: .appBecameActive)
                    // 回前台同步健康与睡眠小组件快照（覆盖跨天驻留后台、手表刚同步完睡眠等场景）
                    await HoloWidgetSnapshotService.shared.refreshHealthSnapshot(forceFetch: true)
                    await HoloReplayDigestService.shared.backfillIfNeeded(
                        historyRepo: MemoryInsightRepository()
                    )
                    // 2026-12-14 统一理解底座收口：回前台仅运行唯一真源全局画像合成（单飞 + 智能节流）。
                    Task.detached(priority: .utility) {
                        _ = await HoloPortraitSynthesisRuntime.runIfDue()
                    }
                }
            }
            if HoloAIFeatureFlags.agentRuntimeEnabled {
                HoloBackgroundContinuationManager.shared.appWillEnterForeground()
                // 前台化遥测增量上报（含恢复哨兵刚标记的停滞事件）
                Task { await HoloAgentTelemetryUploader.shared.uploadIfNeeded() }
                // 云端分析：锁屏期间轮询暂停、云端持续执行，回前台恢复领取
                HoloCloudAnalysisService.shared.resumePolling()
            }
        default:
            break
        }
        lastScenePhase = phase
    }
}

// MARK: - 系统菜单栏命令（iPad v2 骨架，docs/ipad-adaptation/v2-plan.md 阶段 2c）

/// 菜单栏命令：全部经 HoloShortcutBus 广播，由 ContentView（模块直跳）/ HomeView（新建/关闭/设置）响应。
/// 替代旧「透明按钮挂快捷键」方案：接硬件键盘时菜单栏常显、任何页面都响应。
/// Mac（为 iPad 设计）运行态例外：该运行态对菜单命令 ⌘ 快捷键的响应不可靠，
/// 快捷键改由 ContentView 视图层直挂，这里菜单项保留但不注册快捷键，避免双触发。
struct HoloIPadCommands: Commands {

    /// 仅原生 iPadOS 注册菜单快捷键
    private var registersShortcuts: Bool { !ProcessInfo.processInfo.isiOSAppOnMac }

    /// 菜单命令按钮：按运行态决定是否携带快捷键
    @ViewBuilder
    private func commandButton(
        _ title: String,
        key: KeyEquivalent,
        modifiers: EventModifiers = .command,
        action: @escaping () -> Void
    ) -> some View {
        if registersShortcuts {
            Button(title, action: action)
                .keyboardShortcut(key, modifiers: modifiers)
        } else {
            Button(title, action: action)
        }
    }

    var body: some Commands {
        CommandMenu(String(localized: "前往")) {
            commandButton(String(localized: "快速命令面板…"), key: "k") {
                HoloShortcutBus.shared.post(.openCommandPalette)
            }
            commandButton(String(localized: "显示/隐藏侧边栏"), key: "s", modifiers: [.command, .option]) {
                HoloShortcutBus.shared.post(.toggleSidebar)
            }
            Divider()
            ForEach(HoloSidebarDestination.mainItems) { dest in
                if let number = dest.shortcutNumber {
                    commandButton(dest.title, key: KeyEquivalent(Character(String(number)))) {
                        HoloShortcutBus.shared.post(.goToSidebar(dest))
                    }
                }
            }
            Divider()
            commandButton(String(localized: "个人"), key: "9") {
                HoloShortcutBus.shared.post(.goToSidebar(.profile))
            }
            commandButton(String(localized: "设置"), key: ",") {
                HoloShortcutBus.shared.post(.openSettings)
            }
            Divider()
            // ⌘[ / ⌘] 切当前模块子页签（纸本工作台 v3）：本批只发事件，消费方由后续批次在各模块接
            commandButton(String(localized: "上一个子页签"), key: "[") {
                HoloShortcutBus.shared.post(.cycleModuleTab(-1))
            }
            commandButton(String(localized: "下一个子页签"), key: "]") {
                HoloShortcutBus.shared.post(.cycleModuleTab(1))
            }
        }

        CommandMenu(String(localized: "文件")) {
            commandButton(String(localized: "新建"), key: "n") {
                HoloShortcutBus.shared.post(.newItemAtCurrentModule)
            }
            // ⌘⇧N 强制记一笔：不看当前模块，直接打开记一笔
            commandButton(String(localized: "强制记一笔"), key: "n", modifiers: [.command, .shift]) {
                HoloShortcutBus.shared.post(.forceNewTransaction)
            }
            commandButton(String(localized: "关闭当前模块"), key: "w") {
                HoloShortcutBus.shared.post(.closeCurrentModule)
            }
        }

        CommandMenu(String(localized: "编辑")) {
            commandButton(String(localized: "在当前模块搜索"), key: "f") {
                HoloShortcutBus.shared.post(.searchInCurrentModule)
            }
        }
    }
}

// MARK: - CSV 文件 URL 包装

/// Identifiable URL 包装，用于 .fullScreenCover(item:)
struct CSVFileURL: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - CSV 快速导入视图

/// 从外部打开 CSV 文件时的导入处理视图
struct CSVQuickImportView: View {
    @Environment(\.dismiss) var dismiss

    let fileURL: URL
    let onDismiss: () -> Void

    @State private var importResult: BatchImportResult?
    @State private var showImportResult = false
    @State private var undoErrorMessage: String?
    @State private var showUndoError = false

    /// 复制到临时目录的安全副本（避免安全域引用失效）
    @State private var safeFileURL: URL?

    var body: some View {
        Group {
            if let url = safeFileURL {
                ImportPreviewSheet(fileURL: url) { result in
                    importResult = result
                    safeFileURL = nil        // 关闭 ImportPreviewSheet
                    showImportResult = true
                }
            } else if !showImportResult {
                ProgressView("正在准备文件...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.holoBackground)
            }
        }
        .onAppear {
            prepareFile()
        }
        .sheet(isPresented: $showImportResult, onDismiss: {
            // 结果弹窗关闭后：刷新财务数据 + 关闭整个快速导入界面
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
            onDismiss()
        }) {
            if let result = importResult {
                ImportResultSheet(result: result, onUndo: {
                    guard let batchId = result.batchId else { return }
                    Task {
                        do {
                            _ = try await FinanceRepository.shared.undoImportBatch(batchId: batchId)
                            // 撤回完成后再刷一次（sheet onDismiss 的刷新发生在撤回开始时，数据可能尚未删完）
                            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                        } catch {
                            undoErrorMessage = error.localizedDescription
                            showUndoError = true
                        }
                    }
                })
            }
        }
        .alert("撤回失败", isPresented: $showUndoError) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(undoErrorMessage ?? "请稍后在 设置 → 数据导入导出 中重试")
        }
    }

    private func prepareFile() {
        // 把外部文件复制到临时目录（保留原扩展名），避免安全域引用在 sheet 生命周期内失效
        let ext = fileURL.pathExtension.lowercased()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("holo_quick_import_\(UUID().uuidString).\(ext.isEmpty ? "csv" : ext)")
        if fileURL.startAccessingSecurityScopedResource() {
            defer { fileURL.stopAccessingSecurityScopedResource() }
            do {
                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try FileManager.default.removeItem(at: tempURL)
                }
                try FileManager.default.copyItem(at: fileURL, to: tempURL)
                // 账单预处理：zip 解压 / xlsx 转 CSV（与导入导出页同一条链）
                switch ext {
                case "zip":
                    safeFileURL = try BillArchiveExtractor.extract(archiveURL: tempURL)
                case "xlsx":
                    safeFileURL = try BillExcelReader.convertToCSV(url: tempURL)
                default:
                    safeFileURL = tempURL
                }
            } catch {
                // 复制/预处理失败，直接用原 URL 尝试
                safeFileURL = fileURL
            }
        } else {
            safeFileURL = fileURL
        }
    }
}
