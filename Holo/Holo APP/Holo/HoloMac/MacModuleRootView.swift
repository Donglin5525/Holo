//
//  MacModuleRootView.swift
//  HoloMac
//
//  Holo Mac 纸本工作台多模块外壳（Batch 1 · 2026-12-04）：
//  - 复用 iPadOS v3 纸本侧边栏 HoloSidebarView（macOS 移除健康，共 9 入口）+ ⌘K 全局命令面板；
//  - 根部 GeometryReader 按 HoloLayoutPolicy 实时计算侧边栏形态与主内容实得宽，
//    向子视图注入 holoWindowWidth / holoContentWidth，使双栏纸本页面自适应；
//  - Batch 1 就绪模块：想法（保留 Mac 原生富文本编辑器）、任务、个人（12-03 纸本双栏）、设置（12-03 纸本双栏）；
//  - Batch 2/3/4 模块（今天 / 财务 / 习惯 / 记忆长廊 / AI 对话）以克制纸本预告态承接，逐批替换；
//  - 全局跟随 DarkModeManager.shared.colorScheme。
//

import SwiftUI
import Combine

struct MacModuleRootView: View {

    /// 重启记忆上次停留的侧边栏目的地（首次或旧值失效/健康入口回退到想法）
    @AppStorage("mac.activeSidebarDestination") private var activeDestinationRaw: String = HoloSidebarDestination.thoughts.rawValue

    /// 用户手动切换的侧边栏形态（nil = 随窗口宽度自动决定：≥1024 常驻，<1024 浮层抽屉）
    @State private var manualSidebarVisibility: HoloLayoutPolicy.SidebarVisibility?
    @State private var isSidebarDrawerPresented = false
    @State private var isCommandPalettePresented = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 个人页联动状态（供深链或子页跳转使用）
    @State private var pendingGoalDetailId: UUID?
    @State private var pushWeeklyReviewOpen = false

    /// AI 对话联动状态（Batch 3 接入）
    @State private var pendingGoalPlanningRequest: GoalPlanningRequest?
    @State private var chatPrefillText: String?
    @State private var chatFocusTrigger: Int = 0

    /// 「今天」看板视图模型（Batch 2 接入）
    @StateObject private var todayViewModel = HoloTodayViewModel()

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

    var body: some View {
        GeometryReader { geo in
            let windowWidth = geo.size.width
            let autoVisibility = HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: windowWidth)
            let visibility: HoloLayoutPolicy.SidebarVisibility =
                autoVisibility == .drawer ? .drawer : (manualSidebarVisibility ?? autoVisibility)
            let isDrawerMode = visibility == .drawer
            let contentWidth = HoloLayoutPolicy.contentWidth(windowWidth: windowWidth, sidebar: visibility)

            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    if !isDrawerMode {
                        HoloSidebarView(
                            selection: destinationBinding,
                            visibility: visibility,
                            isDrawerOverlay: false,
                            onToggleVisibility: { toggleSidebar(windowWidth: windowWidth) },
                            onOpenCommandPalette: { toggleCommandPalette() },
                            onQuickCapture: { triggerQuickCapture() }
                        )

                        Rectangle()
                            .fill(Color.holoToolBorder.opacity(0.6))
                            .frame(width: 0.5)
                            .ignoresSafeArea()
                    }

                    moduleHost
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .environment(\.holoContentWidth, contentWidth)
                        .environment(\.holoDismiss) {
                            selectDestination(.today)
                        }
                }

                // 窄窗抽屉态：左上角轻呼出按钮 + 滑出纸本抽屉
                if isDrawerMode {
                    if isSidebarDrawerPresented {
                        Color.black.opacity(0.24)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(HoloAnimation.smooth) {
                                    isSidebarDrawerPresented = false
                                }
                            }
                            .zIndex(240)

                        HoloSidebarView(
                            selection: destinationBinding,
                            visibility: .persistent,
                            isDrawerOverlay: true,
                            onToggleVisibility: {
                                withAnimation(HoloAnimation.smooth) {
                                    isSidebarDrawerPresented = false
                                }
                            },
                            onOpenCommandPalette: {
                                withAnimation(HoloAnimation.smooth) {
                                    isSidebarDrawerPresented = false
                                }
                                toggleCommandPalette()
                            },
                            onDidSelectDestination: {
                                withAnimation(HoloAnimation.smooth) {
                                    isSidebarDrawerPresented = false
                                }
                            },
                            onQuickCapture: {
                                withAnimation(HoloAnimation.smooth) {
                                    isSidebarDrawerPresented = false
                                }
                                triggerQuickCapture()
                            }
                        )
                        .transition(reduceMotion ? .opacity : .move(edge: .leading))
                        .zIndex(250)
                    } else {
                        Button {
                            withAnimation(HoloAnimation.smooth) {
                                isSidebarDrawerPresented = true
                            }
                        } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(.holoToolText)
                                .frame(width: 32, height: 32)
                                .background(Color.holoToolSurface.opacity(0.92))
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(Color.holoToolBorder.opacity(0.7), lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 12)
                        .padding(.top, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .accessibilityLabel(String(localized: "展开侧边栏"))
                        .accessibilityIdentifier("mac.sidebarDrawerTrigger")
                        .zIndex(250)
                    }
                }

                // ⌘K 全局快速命令面板
                if isCommandPalettePresented {
                    Color.black.opacity(0.26)
                        .ignoresSafeArea()
                        .onTapGesture { dismissCommandPalette() }
                        .zIndex(300)

                    VStack {
                        HoloCommandPaletteView(
                            onSelectDestination: { dest in
                                selectDestination(dest)
                            },
                            onToggleSidebar: {
                                toggleSidebar(windowWidth: windowWidth)
                            },
                            onDismiss: {
                                dismissCommandPalette()
                            }
                        )
                        .padding(.top, 72)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                    .zIndex(310)
                }

                // 应用锁覆层（开启 Touch ID / 密码锁时保护窗口隐私）
                if appLock.isLocked || appLock.isShowingPrivacyShield {
                    AppLockOverlayView()
                        .zIndex(500)
                }
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .environment(\.holoWindowWidth, windowWidth)
        }
        .frame(minWidth: 840, minHeight: 600)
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
        if isSidebarDrawerPresented {
            withAnimation(HoloAnimation.smooth) {
                isSidebarDrawerPresented = false
            }
        }
    }

    private func toggleSidebar(windowWidth: CGFloat) {
        let autoVisibility = HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: windowWidth)
        let current = manualSidebarVisibility ?? autoVisibility
        withAnimation(HoloAnimation.smooth) {
            if autoVisibility == .drawer {
                isSidebarDrawerPresented.toggle()
            } else if current == .persistent {
                manualSidebarVisibility = .drawer
                isSidebarDrawerPresented = false
            } else {
                manualSidebarVisibility = .persistent
                isSidebarDrawerPresented = false
            }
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

    private func triggerQuickCapture() {
        switch activeDestination {
        case .thoughts, .tasks, .finance, .habits:
            HoloShortcutBus.shared.post(.newItemAtCurrentModule)
        default:
            // 当前模块尚未接入快速新建或处于个人/设置时，唤起 ⌘K 命令面板
            toggleCommandPalette()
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
            toggleSidebar(windowWidth: HoloAdaptiveLayout.currentWindowWidth ?? 1280)
        case .switchToThoughts:
            selectDestination(.thoughts)
        case .switchToTasks:
            selectDestination(.tasks)
        default:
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
