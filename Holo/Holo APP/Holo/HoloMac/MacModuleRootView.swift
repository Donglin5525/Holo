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

struct MacModuleRootView: View {

    /// 重启记忆上次停留的侧边栏目的地（首次或旧值失效/健康入口回退到想法）
    @AppStorage("mac.activeSidebarDestination") private var activeDestinationRaw: String = HoloSidebarDestination.thoughts.rawValue

    /// 用户是否把侧边栏收成图标条（桌面惯例：记住用户的侧栏偏好）
    @AppStorage("mac.sidebarCollapsed") private var sidebarCollapsed = false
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

    /// 非想法模块下「快速记录」= 写一条想法：编辑窗由外壳承载，不打断当前模块
    @State private var quickCaptureRequest: MacThoughtEditorRequest?

    /// 全局深链路由 + 应用锁状态 + 外观管理器
    @ObservedObject private var deepLinkState = DeepLinkState.shared
    @ObservedObject private var appLock = AppLockManager.shared
    @ObservedObject private var darkModeManager = DarkModeManager.shared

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

                    Rectangle()
                        .fill(Color.holoToolBorder.opacity(0.6))
                        .frame(width: 0.5)
                        .ignoresSafeArea()

                    moduleHost
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .environment(\.holoWindowWidth, windowWidth)
        }
        .navigationTitle(activeDestination.title)
        .frame(minWidth: 900, minHeight: 520)
        .preferredColorScheme(darkModeManager.colorScheme)
        .onReceive(HoloShortcutBus.shared.$lastEvent.dropFirst()) { event in
            handleShortcut(event)
        }
        .onChange(of: deepLinkState.pendingTarget) { _, target in
            handleGlobalDeepLink(target)
        }
        .onAppear {
            handleGlobalDeepLink(deepLinkState.pendingTarget)
        }
        // 非想法模块的「快速记录」：写一条想法（保存后自动进入想法列表）
        .sheet(item: $quickCaptureRequest) { _ in
            MacThoughtEditorView(editingThoughtId: nil)
        }
    }

    // MARK: - 模块宿主

    @ViewBuilder
    private var moduleHost: some View {
        // 互斥挂载（保留 2026-10-28 实锤方案：避免多模块工具栏与快捷键叠层冲突）
        switch activeDestination {
        case .thoughts:
            MacThoughtsWorkspaceView()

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
                inputFocusTrigger: $chatFocusTrigger
            )

        case .health:
            // macOS 已按拍板移除健康入口；防御性回退到想法
            MacThoughtsWorkspaceView()
        }
    }

    // MARK: - 动作与快捷键

    private func selectDestination(_ destination: HoloSidebarDestination) {
        let target: HoloSidebarDestination = destination == .health ? .thoughts : destination
        activeDestinationRaw = target.rawValue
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
}
