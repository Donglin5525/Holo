//
//  MacModuleRootView.swift
//  HoloMac
//
//  Holo Mac 纸本工作台多模块外壳：
//  - 复用 iPadOS v3 纸本侧边栏 HoloSidebarView（macOS 移除健康，共 9 入口）+ ⌘K 全局命令面板；
//  - 根部 GeometryReader 按 HoloLayoutPolicy 实时计算侧边栏形态与主内容实得宽，
//    向子视图注入 holoWindowWidth / holoContentWidth，使双栏纸本页面自适应；
//  - 桌面侧边栏只有两种形态：全宽（图标 + 文字）与图标条（60pt），可由用户收起并记住；
//    不用 iPad 的浮层抽屉（桌面惯例是侧栏内联显示或收起，不是盖在内容上）；
//  - 全部模块：想法 / 财务 / 任务 / 习惯 / 记忆长廊 / AI 对话 / 今天 / 个人 / 设置；
//  - 全局跟随 DarkModeManager.shared.colorScheme。
//
//  2026-12-05 桌面整治：
//  - 窗口标题随当前模块变化（此前恒为「Holo Mac」）；
//  - 侧边栏底部「快速记录」在无新建表单的模块下真的去记一条想法（此前弹出的是命令面板）；
//  - 窗口最小宽度交还给各模块自己声明（此前想法模块的 1000pt 最小宽把窄窗形态顶死）。
//

import SwiftUI
import Combine
import CoreData

struct MacModuleRootView: View {

    /// 重启记忆上次停留的侧边栏目的地（首次或旧值失效/健康入口回退到想法）
    @AppStorage("mac.activeSidebarDestination") private var activeDestinationRaw: String = HoloSidebarDestination.thoughts.rawValue

    /// 用户是否把侧边栏收成图标条（桌面惯例：默认采用极简图标条，记住用户的展开偏好）
    @AppStorage("mac.sidebarCollapsedV2") private var sidebarCollapsed = true
    @State private var isCommandPalettePresented = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 个人页联动状态（供深链或子页跳转使用）
    @State private var pendingGoalDetailId: UUID?
    @State private var pushWeeklyReviewOpen = false

    /// AI 对话联动状态
    @State private var pendingGoalPlanningRequest: GoalPlanningRequest?
    @State private var chatPrefillText: String?
    @State private var chatFocusTrigger: Int = 0

    /// 「今天」看板视图模型
    @StateObject private var todayViewModel = HoloTodayViewModel()
    /// 想法工作区状态提升到外壳，跨模块切换后保留目录范围、搜索词与排序现场（DA2-03）
    @StateObject private var thoughtsModel = MacThoughtsBrowserModel()

    /// 非想法模块下「快速记录」= 写一条想法：编辑窗由外壳承载，不打断当前模块
    @State private var quickCaptureRequest: MacThoughtEditorRequest?
    /// Mac 主窗口统一弹窗通道（macOS SwiftUI 在同一节点叠加多个 .sheet 会吞掉中间层的弹窗触发）
    private enum MacRootSheet: Identifiable {
        case aiConsent(HoloAIConsentCoordinator.Request)
        case paywall(HoloPlusPaywallRequest)
        case quickCapture(MacThoughtEditorRequest)
        case onboardingGuide
        case onboardingDoor(OnboardingDoorFlowCoordinator.ActiveDoorSheet)
        case onboardingThought

        var id: String {
            switch self {
            case .aiConsent(let req): return "aiConsent-\(req.id.uuidString)"
            case .paywall(let req): return "paywall-\(req.id)"
            case .quickCapture(let req): return "quickCapture-\(req.id.uuidString)"
            case .onboardingGuide: return "onboardingGuide"
            case .onboardingDoor(let door): return "onboardingDoor-\(door.id)"
            case .onboardingThought: return "onboardingThought"
            }
        }
    }
    @State private var activeRootSheet: MacRootSheet?
    @State private var lastPresentedRootSheet: MacRootSheet?

    /// 全局深链路由 + 应用锁状态 + 外观管理器 + 付费墙 / AI 授权 / 新手引导 / Apple 登录
    @ObservedObject private var deepLinkState = DeepLinkState.shared
    @ObservedObject private var appLock = AppLockManager.shared
    @ObservedObject private var darkModeManager = DarkModeManager.shared
    @ObservedObject private var plusActionCoordinator = HoloPlusActionCoordinator.shared
    @ObservedObject private var aiConsentCoordinator = HoloAIConsentCoordinator.shared
    @ObservedObject private var onboardingCoordinator = OnboardingDoorFlowCoordinator.shared
    @ObservedObject private var authService = AppleSignInAuthService.shared

    private var activeDestination: HoloSidebarDestination {
        if let dest = HoloSidebarDestination(rawValue: activeDestinationRaw),
           HoloSidebarDestination.platformCases.contains(dest) {
            return dest
        }
        return .thoughts
    }

    private var destinationBinding: Binding<HoloSidebarDestination> {
        Binding(
            get: { activeDestination },
            set: { selectDestination($0) }
        )
    }

    /// 桌面侧边栏形态：窗口不够宽时自动收成图标条，否则跟随用户偏好。
    /// 折叠线是桌面自己的常量，不随 iPad 的常驻 / 抽屉分界线变动（桌面没有浮层抽屉）。
    private static func sidebarVisibility(windowWidth: CGFloat, collapsed: Bool) -> HoloLayoutPolicy.SidebarVisibility {
        if windowWidth < HoloLayoutPolicy.macSidebarAutoRailBelowWindowWidth { return .rail }
        return collapsed ? .rail : .persistent
    }

    private var paywallRequest: HoloPlusPaywallRequest? {
        plusActionCoordinator.isPaywallPresented
            ? HoloPlusPaywallRequest(context: plusActionCoordinator.context)
            : nil
    }

    var body: some View {
        GeometryReader { geo in
            let windowWidth = geo.size.width
            let visibility = Self.sidebarVisibility(windowWidth: windowWidth, collapsed: sidebarCollapsed)
            let contentWidth = HoloLayoutPolicy.contentWidth(windowWidth: windowWidth, sidebar: visibility)

            ZStack(alignment: .top) {
                HStack(spacing: 0) {
                    HoloSidebarView(
                        selection: destinationBinding,
                        visibility: visibility,
                        isDrawerOverlay: false,
                        onToggleVisibility: { toggleSidebar() },
                        onOpenCommandPalette: { toggleCommandPalette() },
                        onQuickCapture: { triggerQuickCapture() }
                    )
                    .disabled(activeRootSheet != nil || isCommandPalettePresented)

                    Rectangle()
                        .fill(Color.holoToolBorder.opacity(0.6))
                        .frame(width: 0.5)
                        .ignoresSafeArea()

                    moduleHost
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .buttonStyle(.plain)
                        .environment(\.holoContentWidth, contentWidth)
                        .environment(\.holoDismiss) {
                            selectDestination(.today)
                        }
                }

                // ⌘K 全局快速命令面板
                if isCommandPalettePresented {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture { dismissCommandPalette() }

                    HoloCommandPaletteView(
                        onSelectDestination: { dest in
                            selectDestination(dest)
                        },
                        onToggleSidebar: {
                            toggleSidebar()
                        },
                        onDismiss: {
                            dismissCommandPalette()
                        }
                    )
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                }

                // 应用锁覆层（开启 Touch ID / 密码锁时保护窗口隐私）
                if appLock.isLocked || appLock.isShowingPrivacyShield {
                    AppLockOverlayView()
                }

                // 首次打开桌面引导（与 iPhone/iPad 同套「选一扇门」，叠加顶部 iCloud 同步感知条）
                if onboardingCoordinator.isPresented {
                    ZStack(alignment: .top) {
                        OnboardingDoorHostOverlay(coordinator: onboardingCoordinator)

                        if onboardingCoordinator.step == .doors {
                            macOnboardingSyncBanner
                        }
                    }
                    .zIndex(600)
                    .transition(.opacity)
                }

                // 全局轻提示浮层（承接 HoloToastCenter 全部操作反馈）
                HoloMacToastOverlay()
                    .zIndex(700)
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .environment(\.holoWindowWidth, windowWidth)
        }
        .navigationTitle(activeDestination.title)
        // 想法 / AI 对话 / 个人 / 设置自身没有工具栏项，窗口会退化成矮标题栏，
        // 侧栏整体上移十几个点——切模块时导航位置跳动。放一个零尺寸锚点，让所有模块共用同一高度的标题栏
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            }
        }
        .frame(minWidth: 900, minHeight: 520)
        .preferredColorScheme(darkModeManager.colorScheme)
        .onReceive(HoloShortcutBus.shared.$lastEvent.dropFirst()) { event in
            handleShortcut(event)
        }
        .onReceive(NotificationCenter.default.publisher(for: .macQuickCaptureThought)) { _ in
            guard activeRootSheet == nil, !appLock.isLocked, !onboardingCoordinator.isPresented else { return }
            quickCaptureRequest = MacThoughtEditorRequest(thoughtId: nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: .macCycleModule)) { note in
            guard activeRootSheet == nil, !appLock.isLocked, !onboardingCoordinator.isPresented,
                  let step = note.object as? Int else { return }
            let all = HoloSidebarDestination.platformCases
            guard let index = all.firstIndex(of: activeDestination), !all.isEmpty else { return }
            selectDestination(all[(index + step + all.count) % all.count])
        }
        .onChange(of: deepLinkState.pendingTarget) { _, target in
            handleGlobalDeepLink(target)
        }
        .onAppear {
            darkModeManager.applyMacAppearanceIfNeeded()
            handleGlobalDeepLink(deepLinkState.pendingTarget)
            evaluateMacInitialOnboarding()
        }
        .onReceive(NotificationCenter.default.publisher(for: .thoughtDataDidChange)) { _ in
            handlePotentialICloudSyncDuringOnboarding()
        }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
            handlePotentialICloudSyncDuringOnboarding()
        }
        .onReceive(NotificationCenter.default.publisher(for: .todoDataDidChange)) { _ in
            handlePotentialICloudSyncDuringOnboarding()
        }
        .onReceive(NotificationCenter.default.publisher(for: .habitDataDidChange)) { _ in
            handlePotentialICloudSyncDuringOnboarding()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)) { _ in
            Task { @MainActor in
                handlePotentialICloudSyncDuringOnboarding()
            }
        }
        // 主窗口统一弹窗单通道：避免 6 个并列 .sheet 在 macOS 上互相吞掉触发信号
        .onChange(of: aiConsentCoordinator.activeRequest) { _, _ in syncActiveRootSheet() }
        .onChange(of: plusActionCoordinator.isPaywallPresented) { _, _ in syncActiveRootSheet() }
        .onChange(of: quickCaptureRequest?.id) { _, _ in syncActiveRootSheet() }
        .onChange(of: onboardingCoordinator.showGuideSheet) { _, _ in syncActiveRootSheet() }
        .onChange(of: onboardingCoordinator.activeDoorSheet) { _, _ in syncActiveRootSheet() }
        .onChange(of: onboardingCoordinator.showThoughtCover) { _, _ in syncActiveRootSheet() }
        .sheet(item: $activeRootSheet, onDismiss: handleRootSheetDismiss) { sheet in
            rootSheetContent(sheet)
                .buttonStyle(.plain)
                .preferredColorScheme(darkModeManager.colorScheme)
        }
    }

    private func syncActiveRootSheet() {
        let next = nextPendingRootSheet()
        if let next {
            // 仅在无弹窗或同源更新时切换，正在展示其他弹窗时不强行顶掉（关掉后 onDismiss 续接）
            if activeRootSheet == nil || isSameRootSheetSource(activeRootSheet, next) {
                lastPresentedRootSheet = next
                activeRootSheet = next
            }
        } else if activeRootSheet != nil {
            activeRootSheet = nil
        }
    }

    private func nextPendingRootSheet() -> MacRootSheet? {
        if let req = aiConsentCoordinator.activeRequest {
            return .aiConsent(req)
        }
        if let req = paywallRequest {
            return .paywall(req)
        }
        if let req = quickCaptureRequest {
            return .quickCapture(req)
        }
        if onboardingCoordinator.showGuideSheet {
            return .onboardingGuide
        }
        if let door = onboardingCoordinator.activeDoorSheet {
            return .onboardingDoor(door)
        }
        if onboardingCoordinator.showThoughtCover {
            return .onboardingThought
        }
        return nil
    }

    private func isSameRootSheetSource(_ lhs: MacRootSheet?, _ rhs: MacRootSheet) -> Bool {
        switch (lhs, rhs) {
        case (.aiConsent, .aiConsent),
             (.paywall, .paywall),
             (.quickCapture, .quickCapture),
             (.onboardingGuide, .onboardingGuide),
             (.onboardingDoor, .onboardingDoor),
             (.onboardingThought, .onboardingThought):
            return true
        default:
            return false
        }
    }

    private func handleRootSheetDismiss() {
        let dismissed = lastPresentedRootSheet
        lastPresentedRootSheet = nil
        switch dismissed {
        case .aiConsent:
            aiConsentCoordinator.activeRequest = nil
            aiConsentCoordinator.handleDismiss()
        case .paywall:
            plusActionCoordinator.dismissPaywall()
            plusActionCoordinator.paywallDidDismiss()
        case .quickCapture:
            quickCaptureRequest = nil
        case .onboardingGuide:
            onboardingCoordinator.showGuideSheet = false
        case .onboardingDoor:
            onboardingCoordinator.activeDoorSheet = nil
            onboardingCoordinator.handleDoorPresentationDismissed(for: .money)
            onboardingCoordinator.handleDoorPresentationDismissed(for: .task)
            onboardingCoordinator.handleDoorPresentationDismissed(for: .habit)
            onboardingCoordinator.handleDoorPresentationDismissed(for: .goal)
        case .onboardingThought:
            onboardingCoordinator.showThoughtCover = false
            onboardingCoordinator.handleDoorPresentationDismissed(for: .thought)
        case nil:
            break
        }
        if let next = nextPendingRootSheet() {
            DispatchQueue.main.async {
                lastPresentedRootSheet = next
                activeRootSheet = next
            }
        }
    }

    @ViewBuilder
    private func rootSheetContent(_ sheet: MacRootSheet) -> some View {
        switch sheet {
        case .quickCapture:
            MacThoughtEditorView(editingThoughtId: nil)

        case .paywall(let request):
            HoloPlusPaywallView(context: request.context)
                .frame(minWidth: 520, idealWidth: 560, minHeight: 460, idealHeight: 680)

        case .aiConsent:
            HoloAIConsentSheet(
                onGrant: { aiConsentCoordinator.accept() },
                onDecline: { aiConsentCoordinator.decline() }
            )
            .frame(minWidth: 460, idealWidth: 500, minHeight: 420, idealHeight: 500)

        case .onboardingGuide:
            OnboardingGuideSheet()

        case .onboardingDoor(let doorSheet):
            macOnboardingDoorSheet(doorSheet)

        case .onboardingThought:
            MacThoughtEditorView(
                editingThoughtId: nil,
                onSave: {
                    NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                },
                onCreated: { _ in
                    Task {
                        await onboardingCoordinator.handleDoorSaved(door: .thought)
                    }
                }
            )
            .preferredColorScheme(darkModeManager.colorScheme)
        }
    }

    // MARK: - 模块宿主

    @ViewBuilder
    private var moduleHost: some View {
        // 互斥挂载（保留 2026-10-28 实锤方案：避免多模块工具栏与快捷键叠层冲突）
        switch activeDestination {
        case .thoughts:
            MacThoughtsWorkspaceView(model: thoughtsModel)

        case .tasks:
            // D3 拍板：双端维护一套纸本任务工作台（清单 / 四象限 / 日历 / 统计 / 纪念日）
            TasksView()

        case .profile:
            PersonalView(
                onPlanGoal: {
                    pendingGoalPlanningRequest = GoalPlanningRequest(seedText: nil)
                    selectDestination(.ai)
                },
                onOpenMemoryGallery: {
                    selectDestination(.memoryGallery)
                },
                onOpenLinkedEntity: { target in
                    handlePersonalDeepLink(target)
                },
                pendingGoalDetailId: $pendingGoalDetailId,
                pushWeeklyReviewOpen: $pushWeeklyReviewOpen,
                onClose: {
                    selectDestination(.thoughts)
                }
            )

        case .settings:
            SettingsView(
                onClose: {
                    selectDestination(.thoughts)
                },
                onReturnHome: {
                    selectDestination(.today)
                }
            )

        case .today:
            DailyKanbanView(
                todayViewModel: todayViewModel,
                onOpenChatWithMatter: { _ in selectDestination(.ai) },
                onOpenAI: { selectDestination(.ai) },
                onOpenFinance: { selectDestination(.finance) },
                onAddTask: {
                    selectDestination(.tasks)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        HoloShortcutBus.shared.post(.newItemAtCurrentModule)
                    }
                },
                onQuickRecord: { selectDestination(.ai) }
            )

        case .finance:
            FinanceView(isScreenActive: true)

        case .habits:
            HabitModuleContainer()

        case .memoryGallery:
            MemoryGalleryView()

        case .ai:
            ChatView(
                goalPlanningRequest: $pendingGoalPlanningRequest,
                prefillText: chatPrefillText,
                opensVoiceInputOnAppear: false,
                inputFocusTrigger: $chatFocusTrigger,
                showsCloseButton: false
            )

        case .health:
            // macOS 已按拍板移除健康入口；防御性回退到想法
            MacThoughtsWorkspaceView(model: thoughtsModel)
        }
    }

    // MARK: - 动作与快捷键

    private func selectDestination(_ destination: HoloSidebarDestination) {
        let target: HoloSidebarDestination = destination == .health ? .thoughts : destination
        activeDestinationRaw = target.rawValue
        if isCommandPalettePresented {
            isCommandPalettePresented = false
        }
    }

    private func toggleSidebar() {
        withAnimation(HoloAnimation.smooth) {
            sidebarCollapsed.toggle()
        }
    }

    private func toggleCommandPalette() {
        withAnimation(HoloAnimation.quick) {
            isCommandPalettePresented.toggle()
        }
    }

    private func dismissCommandPalette() {
        withAnimation(HoloAnimation.quick) {
            isCommandPalettePresented = false
        }
    }

    /// 侧边栏底部按钮：有新建表单的模块走各自的新建；其余模块的「快速记录」就是写一条想法
    private func triggerQuickCapture() {
        switch activeDestination {
        case .thoughts, .tasks, .finance, .habits:
            HoloShortcutBus.shared.post(.newItemAtCurrentModule)
        case .today, .profile, .settings, .memoryGallery, .ai, .health:
            quickCaptureRequest = MacThoughtEditorRequest(thoughtId: nil)
        }
    }

    private func handleShortcut(_ event: HoloShortcutEvent?) {
        guard let event else { return }
        // 主窗口有模态弹层（如新想法/付费墙/AI授权/引导）或应用锁时，忽略全局导航快捷键，避免后台拆毁正在编辑的弹层
        if activeRootSheet != nil || appLock.isLocked || onboardingCoordinator.isPresented {
            return
        }
        switch event.action {
        case .goToSidebar(let dest):
            selectDestination(dest)
        case .openSettings:
            selectDestination(.settings)
        case .openCommandPalette:
            toggleCommandPalette()
        case .toggleSidebar:
            toggleSidebar()
        case .newItemAtCurrentModule:
            // 各模块自己订阅并响应；无新建表单的模块在此兜底为写一条想法
            switch activeDestination {
            case .thoughts, .tasks, .finance, .habits:
                break
            case .today, .profile, .settings, .memoryGallery, .ai, .health:
                quickCaptureRequest = MacThoughtEditorRequest(thoughtId: nil)
            }
        case .switchToThoughts:
            selectDestination(.thoughts)
        case .switchToTasks:
            selectDestination(.tasks)
        case .searchInCurrentModule, .closeCurrentModule:
            break
        case .forceNewTransaction, .cycleModuleTab, .dismissTopLayer:
            // iPad 纸本工作台 v3 的快捷键（⌘⇧N / ⌘[ ⌘] / Esc）：Mac 菜单不注册，无事件到达
            break
        }
    }

    private func handleGlobalDeepLink(_ target: DeepLinkTarget?) {
        guard let target else { return }
        switch target {
        case .dailyKanban, .weeklyBrief, .dailyReminder:
            selectDestination(.today)
        case .tasks, .taskDetail, .anniversaries, .anniversaryDetail:
            selectDestination(.tasks)
        case .addTask:
            selectDestination(.tasks)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                HoloShortcutBus.shared.post(.newItemAtCurrentModule)
            }
        case .thoughtDetail:
            selectDestination(.thoughts)
        case .recordThought:
            selectDestination(.thoughts)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                HoloShortcutBus.shared.post(.newItemAtCurrentModule)
            }
        case .finance, .financeAnalysis, .financeEvidenceReview, .budgetDetail, .accountDetail, .transactionDetail:
            selectDestination(.finance)
        case .addTransaction:
            selectDestination(.finance)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                HoloShortcutBus.shared.post(.newItemAtCurrentModule)
            }
        case .habits, .habitDetail:
            selectDestination(.habits)
        case .memoryGallery, .memoryInsight:
            selectDestination(.memoryGallery)
        case .chat(let prefill):
            chatPrefillText = prefill
            chatFocusTrigger &+= 1
            selectDestination(.ai)
        case .ai, .cloudAnalysisReport, .insightFollowUp:
            selectDestination(.ai)
        case .weeklyReview:
            pushWeeklyReviewOpen = true
            selectDestination(.profile)
        case .goalDetail(let id):
            pendingGoalDetailId = id
            selectDestination(.profile)
        default:
            break
        }
    }

    private func handlePersonalDeepLink(_ target: DeepLinkTarget) {
        handleGlobalDeepLink(target)
    }

    // MARK: - 首次打开引导与 iCloud 同步感知

    @ViewBuilder
    private var macOnboardingSyncBanner: some View {
        if CloudKitRuntimeAvailability.isAvailable || !authService.isSignedIn {
            HStack(spacing: 12) {
                if CloudKitRuntimeAvailability.isAvailable {
                    ProgressView()
                        .controlSize(.small)
                    Text("如果你已在 iPhone 上用过 Holo，正在从 iCloud 同步记录…")
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                }

                if !authService.isSignedIn {
                    Button {
                        onboardingCoordinator.chooseBrowseFirst(showsNameStep: false)
                        selectDestination(.settings)
                    } label: {
                        Text("已有会员？通过 Apple 登录同步")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.holoToolAction)
                            .underline(color: .holoToolAction.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.holoToolInset.opacity(0.9))
            .clipShape(Capsule())
            .overlay {
                Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
            }
            .padding(.top, 14)
        }
    }

    @ViewBuilder
    private func macOnboardingDoorSheet(_ doorSheet: OnboardingDoorFlowCoordinator.ActiveDoorSheet) -> some View {
        switch doorSheet {
        case .money:
            AddTransactionSheet(editingTransaction: nil) { saved in
                NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                guard saved != nil else { return }
                Task {
                    await onboardingCoordinator.handleDoorSaved(door: .money)
                }
            }
            .frame(minWidth: 520, idealWidth: 560, minHeight: 580)
            .preferredColorScheme(darkModeManager.colorScheme)

        case .task:
            TaskCreationSheet(repository: TodoRepository.shared) {
                Task {
                    await onboardingCoordinator.handleDoorSaved(door: .task)
                }
            }
            .frame(minWidth: 500, idealWidth: 540, minHeight: 500)
            .preferredColorScheme(darkModeManager.colorScheme)

        case .habit:
            AddHabitSheet(
                onSave: {
                    NotificationCenter.default.post(name: .habitDataDidChange, object: nil)
                },
                onCreatedReminderInfo: { habitId, isCheckIn, reminderMode, soloTime in
                    let snapshot = OnboardingHabitReminderSnapshot(
                        habitId: habitId,
                        isCheckIn: isCheckIn,
                        reminderMode: reminderMode,
                        hour: soloTime.hour,
                        minute: soloTime.minute
                    )
                    Task {
                        await onboardingCoordinator.handleDoorSaved(door: .habit, habitReminder: snapshot)
                    }
                }
            )
            .frame(minWidth: 500, idealWidth: 540, minHeight: 540)
            .preferredColorScheme(darkModeManager.colorScheme)

        case .goal:
            GoalManualCreateSheet(
                initialDraft: nil,
                onSaved: { _ in
                    Task {
                        await onboardingCoordinator.handleDoorSaved(door: .goal)
                    }
                },
                onCancel: {},
                onPlan: { seedTitle in
                    onboardingCoordinator.chooseBrowseFirst(showsNameStep: false)
                    let trimmed = seedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    selectDestination(.ai)
                    chatPrefillText = trimmed.isEmpty
                        ? String(localized: "帮我理清一个想达成的目标")
                        : trimmed
                    chatFocusTrigger &+= 1
                }
            )
            .frame(minWidth: 500, idealWidth: 540, minHeight: 520)
            .preferredColorScheme(darkModeManager.colorScheme)
        }
    }

    private func evaluateMacInitialOnboarding() {
        if hasAnyLocalUserData() {
            LightweightOnboardingSettings.markCompleted()
            return
        }
        onboardingCoordinator.presentInitialIfNeeded(
            deepLinkPending: deepLinkState.pendingTarget != nil
        )
    }

    private func handlePotentialICloudSyncDuringOnboarding() {
        guard onboardingCoordinator.isPresented,
              onboardingCoordinator.step == .doors,
              hasAnyLocalUserData() else {
            return
        }
        onboardingCoordinator.chooseBrowseFirst()
        HoloToastCenter.shared.show(String(localized: "已从 iCloud 同步你的记录"), type: .success)
    }

    private func hasAnyLocalUserData() -> Bool {
        guard CoreDataStack.shared.isReady else { return false }
        let context = CoreDataStack.shared.viewContext
        let entityNames = ["Thought", "Transaction", "TodoTask", "Habit", "LifeGoal"]
        for name in entityNames {
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: name)
            request.includesSubentities = false
            request.fetchLimit = 1
            if let count = try? context.count(for: request), count > 0 {
                return true
            }
        }
        return false
    }
}
