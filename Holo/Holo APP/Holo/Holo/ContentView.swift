//
//  ContentView.swift
//  Holo
//
//  主导航视图
//  iPhone（compact）：三主 tab（今天/对话/我的）
//  iPad（regular）：v2 侧边栏骨架 + HomeView 宿主（docs/ipad-adaptation/v2-plan.md 阶段 2）
//

import SwiftUI

/// 主导航视图
struct ContentView: View {

    // MARK: - Properties

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// 当前选中的 Tab（iPhone 路径；iPad 骨架下固定 .today、由侧边栏驱动）
    @State private var selectedTab: Tab = .today

    /// iPad 侧边栏选中态
    @State private var sidebarSelection: HoloSidebarDestination = .today

    /// iPad 侧边栏形态：用户手动收起/展开后的选择，落盘记住；空串 = 未干预，跟随窗口自动策略
    /// （11"/13" 横屏常驻；竖屏与分屏窄窗默认走 .drawer，把完整宽度给内容）。
    @AppStorage(Self.sidebarVisibilityKey) private var manualSidebarVisibilityRaw: String = ""

    /// 侧边栏形态偏好的落盘键（值 = `HoloLayoutPolicy.SidebarVisibility.rawValue`）
    private static let sidebarVisibilityKey = "ipad.sidebarVisibility"

    /// 解析后的手动选择；认不出的值按「未干预」处理。
    /// 写入只落 UserDefaults（不碰视图自身的存储），所以是非变更的，可在普通方法里赋值。
    private var manualSidebarVisibility: HoloLayoutPolicy.SidebarVisibility? {
        get { HoloLayoutPolicy.SidebarVisibility(rawValue: manualSidebarVisibilityRaw) }
        nonmutating set { manualSidebarVisibilityRaw = newValue?.rawValue ?? "" }
    }

    /// 竖屏/分屏抽屉形态下侧边栏是否展开
    @State private var isSidebarDrawerPresented = false

    /// ⌘K 全局命令面板开关
    @State private var isCommandPalettePresented = false

    @State private var pendingGoalPlanningRequest: GoalPlanningRequest?
    @State private var pendingGoalDetailId: UUID?
    @State private var directGoalDetailTarget: DirectGoalDetailRoute?
    @ObservedObject private var deepLinkState = DeepLinkState.shared
    @ObservedObject private var onboardingCoordinator = OnboardingDoorFlowCoordinator.shared
    @ObservedObject private var moonPhaseCoach = HomeMoonPhaseCoachCoordinator.shared
    @State private var moonPhaseCoachFrames: [String: CGRect] = [:]

    /// Tab 枚举（iPhone）
    enum Tab: String, CaseIterable {
        case today = "今天"
        case holo = "对话"
        case profile = "我的"
    }

    /// iPad 壳层判定：iPad 设备（含 Split View 窄窗）或 regular 宽度统一走侧边栏壳层，
    /// 避免分屏缩放跨越 compact 边界时重建视图树丢失状态；iPhone 恒走三 Tab 零变化。
    /// 与 HomeView 共用同一口径（单一事实源 `HoloAdaptiveLayout.usesSidebarShell`）。
    private var useIPadSidebar: Bool {
        HoloAdaptiveLayout.usesSidebarShell(
            isPad: HoloAdaptiveLayout.isPadDevice,
            isRegularWidth: HoloAdaptiveLayout.isRegularWidth(horizontalSizeClass)
        )
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 背景色
                Color.holoBackground
                    .ignoresSafeArea()

                if useIPadSidebar {
                    iPadSidebarShell(windowWidth: geo.size.width)
                        .allowsHitTesting(!onboardingCoordinator.isPresented && !moonPhaseCoach.isPresented)
                        .accessibilityHidden(onboardingCoordinator.isPresented)
                } else {
                    iPhoneTabs
                        .allowsHitTesting(!onboardingCoordinator.isPresented && !moonPhaseCoach.isPresented)
                        .accessibilityHidden(onboardingCoordinator.isPresented)
                }

                // 1.2.2 首页默认切月相聚光灯引导蒙版（不与新手引导重叠，盖在 iPhone 底栏与 iPad 侧栏之上）
                if moonPhaseCoach.isPresented && !onboardingCoordinator.isPresented {
                    HomeMoonPhaseCoachOverlay(
                        targetFrames: moonPhaseCoachFrames,
                        isIPadSidebar: useIPadSidebar,
                        onOpenSettings: {
                            moonPhaseCoach.openAppearanceSettings()
                        },
                        onDismiss: {
                            moonPhaseCoach.dismiss()
                        }
                    )
                    .zIndex(550)
                    .transition(.opacity)
                }

                // 新手引导 V7：根层全屏覆盖（同时盖住 iPhone 底栏与 iPad 侧边栏），
                // 不用 fullScreenCover 承载，避免叠放四个真实 sheet/cover 时出现系统 presentation 卡死。
                if onboardingCoordinator.isPresented {
                    OnboardingJourney(coordinator: onboardingCoordinator)
                        .zIndex(600)
                        .transition(.opacity)
                }
            }
            .environment(\.moonPhaseCoachReporting, moonPhaseCoach.isPresented && !onboardingCoordinator.isPresented)
            .onPreferenceChange(HomeMoonPhaseCoachFramesKey.self) { moonPhaseCoachFrames = $0 }
            .environment(\.holoWindowWidth, geo.size.width)
        }
        // 设置页「重看新人笔记」：独立打开「如何使用 Holo」说明页
        .sheet(isPresented: $onboardingCoordinator.showGuideSheet) {
            OnboardingGuideSheet()
        }
        .sheet(
            item: $onboardingCoordinator.activeDoorSheet,
            onDismiss: {
                // onDismiss 时 activeDoorSheet 已为 nil；按当前门类型清理未保存关闭状态。
                onboardingCoordinator.handleDoorPresentationDismissed(for: .money)
                onboardingCoordinator.handleDoorPresentationDismissed(for: .task)
                onboardingCoordinator.handleDoorPresentationDismissed(for: .habit)
                onboardingCoordinator.handleDoorPresentationDismissed(for: .goal)
            }
        ) { doorSheet in
            switch doorSheet {
            case .money:
                AddTransactionSheet(editingTransaction: nil) { saved in
                    NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                    guard let saved else { return }
                    onboardingCoordinator.excerpt = saved.formattedAmountWithSign
                    onboardingCoordinator.finishEditorSave()
                    Task {
                        await onboardingCoordinator.handleDoorSaved(door: .money)
                    }
                }
                .environment(\.onboardingTrace, onboardingCoordinator.editorTrace)
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
            case .task:
                TaskCreationSheet(repository: TodoRepository.shared, onCreatedTask: { task in
                    onboardingCoordinator.createdTaskID = task.id
                }, onSave: {
                    onboardingCoordinator.finishEditorSave()
                    Task {
                        await onboardingCoordinator.handleDoorSaved(door: .task)
                    }
                })
                .environment(\.onboardingTrace, onboardingCoordinator.editorTrace)
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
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
                        onboardingCoordinator.finishEditorSave()
                        Task {
                            await onboardingCoordinator.handleDoorSaved(door: .habit, habitReminder: snapshot)
                        }
                    },
                    prefill: onboardingCoordinator.readingExample ? HabitPrefillDraft(name: String(localized: "阅读 10 分钟")) : nil
                )
                .environment(\.onboardingTrace, onboardingCoordinator.editorTrace)
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
            case .goal:
                GoalManualCreateSheet(
                    initialDraft: nil,
                    onSaved: { _ in
                        onboardingCoordinator.finishEditorSave()
                        Task {
                            await onboardingCoordinator.handleDoorSaved(door: .goal)
                        }
                    },
                    onCancel: {},
                    onPlan: { seedTitle in
                        onboardingCoordinator.editorTrace?.record(.plan)
                        onboardingCoordinator.chooseBrowseFirst(showsNameStep: false)
                        let trimmed = seedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        deepLinkState.pendingTarget = .chat(
                            prefill: trimmed.isEmpty
                                ? String(localized: "帮我理清一个想达成的目标")
                                : trimmed
                        )
                    }
                )
                .environment(\.onboardingTrace, onboardingCoordinator.editorTrace)
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
            }
        }
        #if canImport(UIKit)
        .fullScreenCover(
            isPresented: $onboardingCoordinator.showThoughtCover,
            onDismiss: {
                onboardingCoordinator.handleDoorPresentationDismissed(for: .thought)
            }
        ) {
            LazyView {
                ThoughtEditorView(
                    onSave: {
                        NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                    },
                    onThoughtCreated: {
                        onboardingCoordinator.finishEditorSave()
                        Task {
                            await onboardingCoordinator.handleDoorSaved(door: .thought)
                        }
                    },
                    onCreatedExcerpt: { onboardingCoordinator.excerpt = $0 },
                    suppressCreatedToast: true
                )
                .holoContentColumn()
                .environment(\.onboardingTrace, onboardingCoordinator.editorTrace)
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
            }
        }
        #else
        .sheet(
            isPresented: $onboardingCoordinator.showThoughtCover,
            onDismiss: {
                onboardingCoordinator.handleDoorPresentationDismissed(for: .thought)
            }
        ) {
            LazyView {
                ThoughtEditorView(
                    onSave: {
                        NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                    },
                    onThoughtCreated: {
                        onboardingCoordinator.finishEditorSave()
                        Task {
                            await onboardingCoordinator.handleDoorSaved(door: .thought)
                        }
                    },
                    suppressCreatedToast: true
                )
                .holoContentColumn()
                .environment(\.onboardingTrace, onboardingCoordinator.editorTrace)
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
            }
        }
        #endif
        .onChange(of: deepLinkState.pendingTarget) { _, target in
            handleDeepLink(target)
        }
        .onAppear {
            handleDeepLink(deepLinkState.pendingTarget)
        }
        // 深链直达目标详情（不借道 PersonalView → GoalListView 三层迷宫）
        .sheet(item: $directGoalDetailTarget) { route in
            DirectGoalDetailSheet(
                goalId: route.id,
                onOpenLinkedEntity: { target in
                    directGoalDetailTarget = nil
                    DispatchQueue.main.async {
                        DeepLinkState.shared.navigate(to: target)
                    }
                },
                onClose: {
                    directGoalDetailTarget = nil
                }
            )
            .preferredColorScheme(DarkModeManager.shared.colorScheme)
        }
        // 快捷键分发：⌘1…9 模块直跳 / ⌘K 全局命令面板 / ⌘⌥S 侧边栏切换 / Esc 逐层关闭
        .onReceive(HoloShortcutBus.shared.$lastEvent) { event in
            guard !onboardingCoordinator.isPresented else { return }
            guard let event else { return }
            switch event.action {
            case .goToSidebar(let dest):
                if useIPadSidebar {
                    sidebarSelection = dest
                    if isSidebarDrawerPresented {
                        withAnimation(HoloAnimation.smooth) { isSidebarDrawerPresented = false }
                    }
                } else {
                    switch dest {
                    case .today: selectedTab = .today
                    case .ai: selectedTab = .holo
                    case .profile: selectedTab = .profile
                    default: break
                    }
                }
            case .openCommandPalette:
                if useIPadSidebar {
                    withAnimation(HoloAnimation.quick) {
                        isCommandPalettePresented.toggle()
                    }
                }
            case .toggleSidebar:
                if useIPadSidebar {
                    // 取不到窗口宽时按 11" 横屏（常驻档）处理，与各模块 `?? 1194` 同口径
                    toggleIPadSidebar(windowWidth: HoloAdaptiveLayout.currentWindowWidth ?? 1194)
                }
            case .dismissTopLayer:
                if useIPadSidebar {
                    dismissIPadTopLayer()
                }
            default:
                break
            }
        }
    }

    /// 切换侧边栏形态：竖屏/分屏（自动抽屉）开关浮层抽屉；
    /// 横屏常驻态在常驻 ↔ 窄条之间往返，手动选择落盘记住（旋转/重启后仍生效）。
    private func toggleIPadSidebar(windowWidth: CGFloat) {
        let autoVisibility = HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: windowWidth)
        withAnimation(HoloAnimation.smooth) {
            if autoVisibility == .drawer {
                isSidebarDrawerPresented.toggle()
                return
            }
            let current = manualSidebarVisibility ?? autoVisibility
            manualSidebarVisibility = (current == .rail) ? .persistent : .rail
            isSidebarDrawerPresented = false
        }
    }

    /// Esc 逐层关闭（纸本工作台 v3）：从最上面一层往下，一次只关一层。
    /// 本批壳层拥有两层：⌘K 命令面板 → 浮层侧边栏抽屉。
    /// 系统 sheet / popover 由系统自己响应 Esc，不在此拦截。
    private func dismissIPadTopLayer() {
        if isCommandPalettePresented {
            withAnimation(HoloAnimation.quick) { isCommandPalettePresented = false }
        } else if isSidebarDrawerPresented {
            withAnimation(HoloAnimation.smooth) { isSidebarDrawerPresented = false }
        }
    }

    // MARK: - iPad 纸本侧边栏骨架（v3）

    /// 左侧侧边栏（常驻/窄条/竖屏抽屉三态）+ 右侧宿主。
    /// 竖屏 834 / 1032 与分屏窄窗默认走 `.drawer`（不常驻占位），释放完整宽度给主内容区；
    /// 横屏常驻态可由用户收成 `.rail` 窄条。
    private func iPadSidebarShell(windowWidth: CGFloat) -> some View {
        let autoVisibility = HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: windowWidth)
        let visibility: HoloLayoutPolicy.SidebarVisibility =
            autoVisibility == .drawer ? .drawer : (manualSidebarVisibility ?? autoVisibility)
        let isDrawerMode = visibility == .drawer

        return ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                if !isDrawerMode {
                    HoloSidebarView(
                        selection: $sidebarSelection,
                        visibility: visibility,
                        isDrawerOverlay: false,
                        onToggleVisibility: { toggleIPadSidebar(windowWidth: windowWidth) },
                        onOpenCommandPalette: {
                            withAnimation(HoloAnimation.quick) { isCommandPalettePresented = true }
                        },
                        onQuickCapture: {
                            HoloShortcutBus.shared.post(.newItemAtCurrentModule)
                        }
                    )

                    Rectangle()
                        .fill(Color.holoToolBorder)
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }

                GeometryReader { hostGeo in
                    ZStack(alignment: .topLeading) {
                        Color.holoBackground
                            .ignoresSafeArea()

                        HomeView(sidebarSelection: $sidebarSelection)

                        // 竖屏/分屏抽屉态：左上角纸本侧边栏入口，不占用主内容宽度
                        if isDrawerMode {
                            Button {
                                withAnimation(HoloAnimation.smooth) {
                                    isSidebarDrawerPresented = true
                                }
                            } label: {
                                Image(systemName: "sidebar.left")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.holoToolText)
                                    .frame(width: 38, height: 38)
                                    .background(
                                        Circle()
                                            .fill(Color.holoToolBackground.opacity(0.94))
                                    )
                                    .overlay(
                                        Circle()
                                            .stroke(Color.holoToolBorder, lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(HoloPressStyle())
                            .holoHover()
                            .padding(.leading, 12)
                            .padding(.top, 8)
                            .accessibilityLabel(String(localized: "打开侧边栏导航"))
                            .accessibilityIdentifier("ipad.sidebarDrawerTrigger")
                            .moonPhaseCoachTarget(HomeMoonPhaseCoachTargetID.ipadDrawerTrigger)
                            .zIndex(250)
                        }

                        // Esc 逐层关闭：挂视图层透明按钮，经总线分发，由 dismissIPadTopLayer 按层级响应。
                        // iPad 上键盘 Esc 只绑这一个按钮（命令面板自带的 Esc 在 iPad 上不绑快捷键）：
                        // 同一键绑两处时面板在场会赢得按键，面板关掉后按键不会交还给这里。仅 iPad 壳层挂载。
                        Button(String(localized: "关闭浮层")) { HoloShortcutBus.shared.post(.dismissTopLayer) }
                            .keyboardShortcut(.escape, modifiers: [])
                            .disabled(onboardingCoordinator.isPresented)
                            .opacity(0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)

                        // Mac（为 iPad 设计）运行态直挂快捷键
                        if ProcessInfo.processInfo.isiOSAppOnMac {
                            Group {
                                ForEach(HoloSidebarDestination.allCases) { dest in
                                    if let number = dest.shortcutNumber {
                                        Button(String(localized: "前往") + dest.title) {
                                            HoloShortcutBus.shared.post(.goToSidebar(dest))
                                        }
                                        .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
                                    }
                                }

                                Button(String(localized: "快速命令面板")) { HoloShortcutBus.shared.post(.openCommandPalette) }
                                    .keyboardShortcut("k", modifiers: .command)
                                Button(String(localized: "切换侧边栏")) { HoloShortcutBus.shared.post(.toggleSidebar) }
                                    .keyboardShortcut("s", modifiers: [.command, .option])
                                Button(String(localized: "打开设置")) { HoloShortcutBus.shared.post(.openSettings) }
                                    .keyboardShortcut(",", modifiers: .command)
                                Button(String(localized: "新建")) { HoloShortcutBus.shared.post(.newItemAtCurrentModule) }
                                    .keyboardShortcut("n", modifiers: .command)
                                Button(String(localized: "强制记一笔")) { HoloShortcutBus.shared.post(.forceNewTransaction) }
                                    .keyboardShortcut("n", modifiers: [.command, .shift])
                                Button(String(localized: "关闭当前模块")) { HoloShortcutBus.shared.post(.closeCurrentModule) }
                                    .keyboardShortcut("w", modifiers: .command)
                                Button(String(localized: "在当前模块搜索")) { HoloShortcutBus.shared.post(.searchInCurrentModule) }
                                    .keyboardShortcut("f", modifiers: .command)
                                Button(String(localized: "上一个子页签")) { HoloShortcutBus.shared.post(.cycleModuleTab(-1)) }
                                    .keyboardShortcut("[", modifiers: .command)
                                Button(String(localized: "下一个子页签")) { HoloShortcutBus.shared.post(.cycleModuleTab(1)) }
                                    .keyboardShortcut("]", modifiers: .command)
                            }
                            .disabled(onboardingCoordinator.isPresented)
                            .opacity(0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    .environment(
                        \.holoContentWidth,
                        HoloLayoutPolicy.contentWidth(windowWidth: windowWidth, sidebar: visibility)
                    )
                    .environment(\.holoWindowWidth, hostGeo.size.width)
                    // 侧边栏形态下发给模块：常驻全宽时模块根页头不再放「返回 Holo」（与侧栏「今天」重复）
                    .environment(\.holoSidebarVisibility, visibility)
                }
            }

            // 竖屏/分屏毛玻璃滑出抽屉覆盖层
            if isDrawerMode && isSidebarDrawerPresented {
                Color.black.opacity(0.24)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(HoloAnimation.smooth) { isSidebarDrawerPresented = false }
                    }
                    .transition(.opacity)
                    .zIndex(400)

                HoloSidebarView(
                    selection: $sidebarSelection,
                    visibility: .persistent,
                    isDrawerOverlay: true,
                    onToggleVisibility: {
                        withAnimation(HoloAnimation.smooth) { isSidebarDrawerPresented = false }
                    },
                    onOpenCommandPalette: {
                        withAnimation(HoloAnimation.smooth) { isSidebarDrawerPresented = false }
                        withAnimation(HoloAnimation.quick) { isCommandPalettePresented = true }
                    },
                    onDidSelectDestination: {
                        withAnimation(HoloAnimation.smooth) { isSidebarDrawerPresented = false }
                    },
                    onQuickCapture: {
                        HoloShortcutBus.shared.post(.newItemAtCurrentModule)
                    }
                )
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.holoToolBorder)
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }
                .transition(.move(edge: .leading))
                .zIndex(401)
            }

            // ⌘K 全局命令面板
            if isCommandPalettePresented {
                HoloCommandPaletteView(
                    onSelectDestination: { dest in
                        sidebarSelection = dest
                    },
                    onToggleSidebar: {
                        toggleIPadSidebar(windowWidth: windowWidth)
                    },
                    onDismiss: {
                        withAnimation(HoloAnimation.quick) { isCommandPalettePresented = false }
                    }
                )
                .transition(.opacity)
                .zIndex(500)
            }
        }
        .ignoresSafeArea(.keyboard)
    }

    // MARK: - iPhone 三 Tab（现状不动）

    private var iPhoneTabs: some View {
        ZStack {
            // 硬件键盘 Cmd 快捷键兼容层：仅 iPhone 挂载（iPad 走系统菜单栏命令，
            // 两套并存会双触发）。label 会出现在长按 Cmd 的提示浮层里，须写清动作。
            Group {
                Button("前往今天") { selectedTab = .today }
                    .keyboardShortcut("1", modifiers: .command)
                Button("前往对话") { selectedTab = .holo }
                    .keyboardShortcut("2", modifiers: .command)
                Button("前往我的") { selectedTab = .profile }
                    .keyboardShortcut("3", modifiers: .command)
                Button("打开设置") { HoloShortcutBus.shared.post(.openSettings) }
                    .keyboardShortcut(",", modifiers: .command)
                Button("新建") { HoloShortcutBus.shared.post(.newItemAtCurrentModule) }
                    .keyboardShortcut("n", modifiers: .command)
                Button("关闭当前模块") { HoloShortcutBus.shared.post(.closeCurrentModule) }
                    .keyboardShortcut("w", modifiers: .command)
            }
            .disabled(onboardingCoordinator.isPresented)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // 根据选中的 Tab 显示对应页面
            // iPad（regular 宽度）统一限宽居中，覆盖首页与七个常驻模块；
            // iPhone（compact）行为与不包裹完全一致
            switch selectedTab {
            case .today:
                HomeView()
                    .holoContentColumn()
                    .transition(.opacity)
            case .holo:
                NavigationStack {
                    ChatView(goalPlanningRequest: $pendingGoalPlanningRequest)
                        .navigationBarHidden(true)
                }
                .holoContentColumn()
                .transition(.opacity)
            case .profile:
                PersonalView(
                    onPlanGoal: {
                        pendingGoalPlanningRequest = GoalPlanningRequest(seedText: nil)
                        selectedTab = .holo
                    },
                    onOpenMemoryGallery: {
                        // 深链走 handleDeepLink default 分支：切回「今天」由 HomeView 开长廊
                        DeepLinkState.shared.navigate(to: .memoryGallery(focusNewMemories: false))
                    },
                    onOpenLinkedEntity: { DeepLinkState.shared.navigate(to: $0) },
                    pendingGoalDetailId: $pendingGoalDetailId,
                    onClose: {
                        selectedTab = .today
                    }
                )
                    .holoContentColumn()
                    .transition(.opacity)
            }
        }
        // 声明式挂 value 版动画：快捷键 / 深链 / 点按 Tab 任一路径改 selectedTab 都生效
        .animation(HoloAnimation.smooth, value: selectedTab)
    }

    private func handleDeepLink(_ target: DeepLinkTarget?) {
        guard let target else { return }
        switch target {
        case .goalDetail(let goalId):
            directGoalDetailTarget = DirectGoalDetailRoute(id: goalId)
            deepLinkState.pendingTarget = nil
        default:
            // 其余目标（小组件/通知/内部跳转）全部由 HomeView 的常驻模块栈消费：
            // 先把宿主切回「今天」，HomeView 重建后 onAppear/onChange 领取 pendingTarget
            // 落到对应模块。用户停在「对话/我的」时 HomeView 已被卸载，缺这道分发
            // 跳转目标会滞留，App 停在原界面。pendingTarget 由 HomeView 消费后自清。
            if useIPadSidebar {
                sidebarSelection = .today
            } else {
                selectedTab = .today
            }
        }
    }
}

// MARK: - Preview

#Preview {
    ContentView()
}
