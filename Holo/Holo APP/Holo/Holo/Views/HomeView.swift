//
//  HomeView.swift
//  Holo
//
//  首页视图 - Holo 应用的主界面
//  包含问候语、日程提醒、中央今日看板入口、功能入口和底部导航
//

import SwiftUI
import EventKit
import Combine

/// 首页视图
/// 设计布局：
/// - Header: 顶部问候语和用户头像
/// - Main: 中央语音助手 + 五角形功能入口按钮（支持长按拖拽排序）
/// - Nav: 底部浮动导航栏
struct HomeView: View {
    
    // MARK: - Properties
    
    /// 用户昵称
    @AppStorage(UserDisplayNameSettings.displayNameKey) private var userName: String = UserDisplayNameSettings.fallbackDisplayName

    /// 当前窗口宽度（v2 断点判断用，旋转自动刷新）
    @Environment(\.holoContentWidth) private var holoContentWidth
    @Environment(\.horizontalSizeClass) private var homeSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// iPad v2 骨架：侧边栏是否在位。与 ContentView 同一口径（单一事实源 `HoloAdaptiveLayout.usesSidebarShell`）：
    /// iPad 设备恒 true——分屏窄窗的 size class 落到 compact 时壳层仍是侧边栏，
    /// 这里若按宽度判定会误回 iPhone 路径，侧边栏目的地就不路由；iPhone 恒 false。
    private var useIPadSidebar: Bool {
        HoloAdaptiveLayout.usesSidebarShell(
            isPad: HoloAdaptiveLayout.isPadDevice,
            isRegularWidth: HoloAdaptiveLayout.isRegularWidth(homeSizeClass)
        )
    }

    /// iPad 侧边栏选中的目的地（iPhone 下为常量绑定，不参与任何逻辑）
    @Binding var sidebarSelection: HoloSidebarDestination

    init(sidebarSelection: Binding<HoloSidebarDestination> = .constant(.today)) {
        _sidebarSelection = sidebarSelection
    }

    /// 新手引导 V6「选一扇门」全局协调器（宿主在 ContentView 根层，首页只读显隐以暂停背景动效与触发首启检查）
    @ObservedObject private var onboardingCoordinator = OnboardingDoorFlowCoordinator.shared

    /// 1.2.2 首页默认切月相聚光灯引导协调器
    @ObservedObject private var moonPhaseCoach = HomeMoonPhaseCoachCoordinator.shared
    @State private var pendingSettingsDestination: SettingsView.InitialDestination? = nil

    /// 是否播放首页三步导览（设置页「重看新手引导」手动触发）

    /// 首页推送通道服务
    @ObservedObject private var scheduleService = HomeScheduleService.shared

    /// 首页视觉模板（允许用户自由切换经典光球 / 纸本星象 / 盈亏月相）
    @ObservedObject private var homeTemplate = HomeTemplateManager.shared

    /// 当前选中的导航标签
    @State private var selectedTab: BottomNavBar.TabItem = .ai

    /// 常驻全屏模块导航栈。跨模块跳转时保留来源页面及其交互状态。
    @State private var residentNavigation = ResidentScreenRouteStack()

    private var activeScreen: ActiveScreen? {
        residentNavigation.current
    }

    /// 本次模块关闭是否由右滑手势触发（由 SwipeBackModifier 通过 holoSwipeCloseMarker 标记）。
    /// 右滑已把页面推出右边缘，退出转场改用纯淡出，避免"先右滑再下滑"的重复动画。
    @State private var swipeDismissalActive: Bool = false

    /// 从 Agent 等入口跳转到财务统计页时携带的时间范围
    @State private var pendingFinanceAnalysisDeepLink: FinanceAnalysisDeepLink?

    /// 从 Agent 证据引用跳转到财务证据核对页时携带的上下文
    @State private var pendingFinanceEvidenceReviewDeepLink: FinanceEvidenceReviewDeepLink?

    /// 是否显示设置页面
    @State private var showSettingsView: Bool = false

    /// 是否显示个人页面（保留 sheet 形式：内部还要弹子页面）
    @State private var showPersonalView: Bool = false

    /// iPad v2 骨架：设置页面层（侧边栏目的地，非弹窗；iPhone 走 showSettingsView sheet）
    @State private var showSettingsPage: Bool = false

    /// iPad v2 骨架：个人页面层
    @State private var showPersonalPage: Bool = false

    /// 是否显示今日看板（保留 cover 形式：它本身就是首页的一个临时展开层，
    /// 不参与跨模块跳转，无需常驻）
    @State private var showDailyKanban: Bool = false
    /// 周一晨报入口信号：点通知打开看板时置 true，让看板顶部展示上周小结卡
    @State private var showWeeklyBriefCard: Bool = false
    /// 每周回顾入口信号：点通知打开个人页并 push 回顾页
    @State private var pushWeeklyReviewOpen: Bool = false

    /// AI 对话页面的预填文本
    @State private var chatPrefillText: String?
    /// AI 对话页面「只聚焦不预填」信号：看板「对 Holo 说」/第一步行动卡跳转后
    /// 光标直接落在输入框等用户开口，App 不替用户说话（示例句预填已废弃）
    @State private var chatFocusTrigger: Int = 0

    /// 新用户「第一步行动卡」：引导完成第一句 AI 记录（完成后自动消失，× 关闭落盘）
    @State private var showFirstStepCard = false
    /// 首次记录庆祝浮层（仅空库用户的第一笔，一次即封）
    @State private var showFirstRecordCelebration = false
    /// 本次启动时全库是否无记录：庆祝只对「启动时还是新用户」的人生第一笔触发，老用户升级永不误弹
    @State private var wasEmptyAtLaunch = false

    /// 是否在打开 AI 对话后自动弹出语音输入面板
    @State private var openChatVoiceInput: Bool = false

    /// 目标规划请求（跨页面传递：PersonalView → ChatView）
    @State private var pendingGoalPlanningRequest: GoalPlanningRequest?

    /// 从 AI 对话卡片跳转到个人目标详情
    @State private var pendingGoalDetailId: UUID?
    /// 深链直达目标详情页（不借道 PersonalView → GoalListView 三层迷宫）
    @State private var directGoalDetailTarget: DirectGoalDetailRoute?

    /// 从小组件跳转到想法详情
    @State private var pendingThoughtDetailId: UUID?
    /// 今日看板睡眠行直达：健康模块打开后切到该结束日的睡眠详情（HealthView 消费后清空）
    @State private var pendingHealthSleepEndDay: Date?

    /// 首页与 Deep Link 触发的快捷创建状态
    @State private var showAddTransactionSheet: Bool = false
    @State private var showAddTaskSheet: Bool = false
    @State private var showThoughtEditor: Bool = false

    /// Deep Link 状态（通知点击跳转）
    @ObservedObject private var deepLinkState = DeepLinkState.shared

    // MARK: - 五角形功能按钮拖拽排序状态
    
    /// 图标配置仓库（负责持久化）
    @StateObject private var iconRepository = HomeIconConfigRepository.shared
    
    /// 功能按钮配置数组（顺序决定五角形位置：顶部 -> 右上 -> 右下 -> 左下 -> 左上）
    /// 从 iconRepository 加载并按 sortOrder 排序
    @State private var featureItems: [FeatureButtonConfig] = FeatureButtonConfig.defaultItems
    
    /// 当前正在拖拽的按钮配置
    @State private var draggingItem: FeatureButtonConfig? = nil
    
    /// 拖拽偏移量（已包含锚点补偿）
    /// 视图位置 = 当前锚点位置 + dragOffset
    @State private var dragOffset: CGSize = .zero

    /// 拖拽起始位置索引
    @State private var draggingFromIndex: Int? = nil

    /// 拖拽时当前锚定的五角形位置（swap 后更新）
    @State private var dragAnchorPosition: CGPoint = .zero

    /// 累计锚点位移：从拖拽起始位置到当前锚点位置的总偏移
    /// 用于将 DragGesture.translation 转换为视图所需的 dragOffset
    /// dragOffset = translation - anchorTotalShift
    @State private var anchorTotalShift: CGSize = .zero
    
    /// 是否正在进行长按手势（防止点击误触发）
    @GestureState private var isLongPressing: Bool = false
    
    // MARK: - 五角形布局常量

    /// 五角形半径（距离语音按钮中心的距离，需大于语音按钮 192pt/2 + 按钮宽度 56pt/2 = 124pt）
    /// v2：按宽度断点布局级分档（不再对整个主视觉 scaleEffect 硬放大——缩放会糊图标、热区错位）
    private var pentagonRadius: CGFloat {
        switch homeWidthTier {
        case .compact: return 155
        case .medium: return 195
        case .expanded: return 235
        }
    }

    /// 五角形区域的总高度
    private var pentagonAreaHeight: CGFloat {
        switch homeWidthTier {
        case .compact: return 420
        case .medium: return 500
        case .expanded: return 580
        }
    }

    /// 宽度档位
    private var homeWidthTier: HoloWidthTier {
        HoloWidthTier(width: holoContentWidth, isRegular: HoloAdaptiveLayout.isRegularWidth(homeSizeClass))
    }
    
    // MARK: - Body
    
    var body: some View {
        ZStack {
            // 根底色：原底色。常驻模块页与 iPad 的设置 / 个人页都盖在这层 ZStack 上、自己不带整页底色，
            // 透出来的就是这里——所以它必须保持原色。
            Color.holoBackground
                .ignoresSafeArea()

            // 随一天的时间走的纸色：只在首页自己露面时铺，盖上来时与转场同步淡回原底色
            //（否则会透给所有盖在上面的页面）。仅浅色模式生效，深色模式与正午仍是原底色；
            // 见 HoloDaylightPaperBackground。
            HoloDaylightPaperBackground()
                .ignoresSafeArea()
                .opacity(homePageIsOnTop ? 1 : 0)
                .animation(.holoScreenTransition, value: homePageIsOnTop)

            // 首页内容：activeScreen 非 nil 时隐藏（但保留在视图树以维持状态）。
            // 尺寸钉死为宿主实得大小：首页内容有最小高度（页头 + 主视觉 + 底部留白），
            // mini 横屏（744pt 高）放不下时它会把这层 ZStack 撑到比窗口高约 40pt，
            // 盖在上面的所有模块跟着变高——财务 / 任务的右下角悬浮加号被屏幕底边裁掉半个
            // （2026-12-22 实测：加号 732–784pt，窗口只有 744pt）。高度够的设备上无任何变化。
            GeometryReader { hostGeo in
                homeContent
                    .frame(width: hostGeo.size.width, height: hostGeo.size.height)
            }
                .environment(\.holoMotionSurfaceIsActive, homeMotionIsVisible)
                .opacity(activeScreen == nil ? 1 : 0)
                .allowsHitTesting(activeScreen == nil)
                .accessibilityHidden(activeScreen != nil)
                // C3b（2026-10-09）：首页被模块/覆盖层遮挡时，信号灯服务只记脏
                // 不重算候选；恢复可见补一次刷新。幂等入口，initial 对齐首帧。
                .onChange(of: homeMotionIsVisible, initial: true) { _, visible in
                    scheduleService.setPresentationVisible(visible)
                }
                .onChange(of: todayViewModelIsVisible, initial: true) { _, visible in
                    todayViewModel.setPresentationVisible(visible)
                }
                .zIndex(0)

            // 每个模块首次进入时挂载，之后仅隐藏、不销毁：侧边栏往返切换只翻转
            // 可见性（交叉淡出），滚动位置、聊天现场等状态跨切换保留，重入零重建。
            // zIndex 按挂载顺序稳定排列，顶层由 current 决定（与挂载顺序无关）。
            ForEach(Array(residentNavigation.routes.enumerated()), id: \.element.id) { index, route in
                let isTop = residentNavigation.current == route.screen
                if HoloAdaptiveLayout.isExpandedWidth(holoContentWidth) {
                    residentDestination(for: route.screen)
                        .environment(\.holoMotionSurfaceIsActive, isTop && !showDailyKanban && !showSettingsView && !showPersonalView && !showSettingsPage && !showPersonalPage)
                        .opacity(isTop ? 1 : 0)
                        .allowsHitTesting(isTop)
                        .accessibilityHidden(!isTop)
                        .zIndex(Double(index + 1))
                        .transition(swipeDismissalActive ? .opacity : .holoScreenTransition)
                } else {
                    residentDestination(for: route.screen)
                        .holoContentColumn(paintsBackground: false)
                        .environment(\.holoMotionSurfaceIsActive, isTop && !showDailyKanban && !showSettingsView && !showPersonalView && !showSettingsPage && !showPersonalPage)
                        .opacity(isTop ? 1 : 0)
                        .allowsHitTesting(isTop)
                        .accessibilityHidden(!isTop)
                        .zIndex(Double(index + 1))
                        .transition(swipeDismissalActive ? .opacity : .holoScreenTransition)
                }
            }

            // iPad 纸本工作台 v3：设置 / 个人页面层（双栏就绪时全宽铺满，窄窗居中限宽）
            if showSettingsPage {
                if HoloLayoutPolicy.isSplitReady(contentWidth: holoContentWidth) {
                    SettingsView(
                        onClose: {
                            pendingSettingsDestination = nil
                            sidebarSelection = .today
                        },
                        initialDestination: pendingSettingsDestination
                    )
                        .transition(.holoScreenTransition)
                        .zIndex(200)
                } else {
                    SettingsView(
                        onClose: {
                            pendingSettingsDestination = nil
                            sidebarSelection = .today
                        },
                        initialDestination: pendingSettingsDestination
                    )
                        .holoContentColumn(paintsBackground: false)
                        .transition(.holoScreenTransition)
                        .zIndex(200)
                }
            }
            if showPersonalPage {
                let personalLayer = PersonalView(
                    onPlanGoal: {
                        showPersonalPage = false
                        sidebarSelection = .today
                        DispatchQueue.main.async {
                            openRootScreen(.ai)
                        }
                    },
                    onOpenMemoryGallery: {
                        sidebarSelection = .today
                        DispatchQueue.main.async {
                            openRootScreen(.memoryGallery)
                        }
                    },
                    onOpenLinkedEntity: { target in
                        sidebarSelection = .today
                        DispatchQueue.main.async {
                            DeepLinkState.shared.navigate(to: target)
                        }
                    },
                    pendingGoalDetailId: $pendingGoalDetailId,
                    pushWeeklyReviewOpen: $pushWeeklyReviewOpen,
                    onClose: { sidebarSelection = .today }
                )
                if HoloLayoutPolicy.isSplitReady(contentWidth: holoContentWidth) {
                    personalLayer
                        .transition(.holoScreenTransition)
                        .zIndex(201)
                } else {
                    personalLayer
                        .holoContentColumn(paintsBackground: false)
                        .transition(.holoScreenTransition)
                        .zIndex(201)
                }
            }

            // 首次记录庆祝浮层：盖在常驻模块（含 AI 对话）之上——第一笔常在对话中产生
            if showFirstRecordCelebration {
                FirstRecordCelebrationOverlay(
                    onOpenGallery: {
                        showFirstRecordCelebration = false
                        openRootScreen(.memoryGallery)
                    },
                    onDismiss: {
                        showFirstRecordCelebration = false
                    }
                )
                .zIndex(300)
                .transition(.opacity)
            }
        }
        // 常驻层所有模块共用同一个 root hosting controller：
        // 顶部搜索框（想法/任务/财务）与底部键盘互不重叠，本就不需要键盘避让。
        // iOS 17 系统对「不在 ScrollView 内的聚焦 TextField」会平移整个 hosting view，
        // .ignoresSafeArea(.keyboard) 管不住，这里从 UIKit 层统一关闭键盘避让。
        // sheet / fullScreenCover 有独立 hosting controller，不受影响。
        .disableKeyboardAvoidance()
        // 注入自定义 dismiss：模块内部用 holoDismiss?() 替代 @Environment(\.dismiss)
        .environment(\.holoDismiss) {
            withAnimation(.holoScreenTransition) {
                _ = residentNavigation.dismissCurrent()
            }
        }
        // 注入右滑关闭标记：SwipeBackModifier 在关闭常驻模块前调用，
        // 让下面的 .transition 切换到纯淡出（见 swipeDismissalActive）
        .environment(\.holoSwipeCloseMarker) {
            swipeDismissalActive = true
        }
        .onChange(of: activeScreen) { _, newValue in
            // 产品埋点：模块打开（常驻栈是所有模块进出的唯一闸口，iPhone/iPad 通吃；关闭不打）
            if let screen = newValue {
                HoloProductAnalytics.shared.track(.moduleView, ["module": screen.rawValue])
            }
            // 回到首页：复位底部导航选中态。
            // 走常驻栈的模块（如记忆长廊）退回时 activeScreen 变 nil，
            // 在此统一清理高亮，避免选中态残留。
            if newValue == nil {
                selectedTab = .ai
                // iPad v2：常驻模块被关闭（右滑 / 模块内返回）时侧边栏同步回「今天」。
                // 页面层（个人/设置）打开时 selection 本就指向它们，不在此列。
                if useIPadSidebar,
                   !showSettingsPage, !showPersonalPage,
                   HoloSidebarDestination(rawValue: sidebarSelection.rawValue)?.activeScreen != nil {
                    sidebarSelection = .today
                }
                evaluateMoonPhaseCoachIfNeeded()
            }
            // 进入任一模块时复位右滑标记，保证下次退出用默认的下滑转场
            if newValue != nil {
                swipeDismissalActive = false
            }
            // iPad：从首页五入口、深链、模块间跳转进入模块时，侧边栏高亮跟着当前模块走。
            // 此前只有点侧栏才会改选中态，从首页进模块后高亮一直停在「今天」。
            // 只认有侧栏条目的模块；设置 / 个人页面层打开时高亮由它们自己持有。
            if useIPadSidebar,
               let screen = newValue,
               !showSettingsPage, !showPersonalPage,
               let destination = HoloSidebarDestination(rawValue: screen.rawValue),
               sidebarSelection != destination {
                sidebarSelection = destination
            }
            // 离开 AI 对话时清理一次性预填状态
            if newValue != .ai {
                chatPrefillText = nil
                openChatVoiceInput = false
            }
            // 离开财务页时清理 deep link 参数
            if newValue != .finance {
                pendingFinanceAnalysisDeepLink = nil
                pendingFinanceEvidenceReviewDeepLink = nil
            }
        }
        // 将 fullScreenCover 挂在整个 HomeView 上，更稳定
        .task {
            // 等待 Core Data store 异步加载完毕（HoloApp.init 中启动，后台加载）
            // UI 已以默认值渲染，不阻塞用户看到首屏
            await CoreDataStack.shared.waitUntilReady()
            iconRepository.setup()
            TodoRepository.shared.setup()
            // 习惯仓库必须在此初始化：首页三环习惯进度依赖 activeHabits，
            // 否则冷启动习惯环恒为 0，需进入今日看板后才被加载
            HabitRepository.shared.setup()
            // 用户偏好（昵称等）云同步仓库：注册 iCloud 变更监听 + 采纳云端恢复的名字
            UserPreferenceRepository.shared.setup()
            HoloGrowthService.shared.start()
            // 用户头像：本地即时展示，并监听私有 iCloud 恢复/跨设备变更
            UserAvatarRepository.shared.setup()
            loadFeatureItemsFromRepository()
            scheduleService.setup()
            // 本周观察：有效记录日 Service（首屏读缓存，后台监听四模块刷新）
            EffectiveRecordDayService.shared.setup()
            // 关联实体变化协调：任务完成/删除联动 Matter 投影（§8.4；Matter 关闭时空转）
            HoloMatterLinkedEntityChangeCoordinator.shared.startObserving()
            // 「今天」入口摘要预热：首页出现即构建快照，入口按钮不再停在加载态
            await todayViewModel.loadIfNeeded()
            // 纪念日：初始化 + 兜底生成到期任务
            AnniversaryRepository.shared.setup()
            _ = await AnniversaryTaskGenerator.shared.generateDueTasks()
            // 新用户激活判定要在 store 就绪后做，否则空库误判（老用户会闪现行动卡）
            wasEmptyAtLaunch = !NewUserActivationState.hasAnyRecord()
            refreshFirstStepCard()
        }
        // 设置页面（Sheet 形式）
        .sheet(isPresented: $showSettingsView, onDismiss: {
            pendingSettingsDestination = nil
        }) {
            LazyView {
                SettingsView(initialDestination: pendingSettingsDestination)
            }
        }
        // 今日看板（Full Screen Cover：临时展开层，不参与跨模块跳转，保留 cover）
        #if canImport(UIKit)
        .fullScreenCover(isPresented: $showDailyKanban, onDismiss: {
            // 晨报信号只在本次打开期间有效，手动进看板不残留小结卡
            showWeeklyBriefCard = false
        }) {
            LazyView {
                DailyKanbanView(
                    showWeeklyBrief: showWeeklyBriefCard,
                    todayViewModel: todayViewModel,
                    onOpenChatWithMatter: { matterID in
                        // Today 详情页讨论：上下文已由调用方保存，这里只负责关闭后进 Chat。
                        openRootScreen(.ai)
                    },
                    onOpenAI: {
                        // 「＋开始一件事」：关看板 → 预填引导语 → 进 AI（只预填不发送，
                        // 方案 §5.2；用户补后半句发送即走情境规划 → 方案卡 → 加入进行中的事）
                        showDailyKanban = false
                        chatPrefillText = String(localized: "我想开始一件事：")
                        openRootScreen(.ai)
                    },
                    onOpenFinance: {
                        showDailyKanban = false
                        navigateToScreen(.finance)
                    },
                    onOpenSleepNight: { endDay in
                        pendingHealthSleepEndDay = endDay
                        showDailyKanban = false
                        navigateToScreen(.health)
                    },
                    onAddTask: {
                        showDailyKanban = false
                        showAddTaskSheet = true
                    },
                    onQuickRecord: {
                        // 「对 Holo 说」/看板 calm 态出口：关看板 → 进 AI → 落焦输入框。
                        // 不预填示例句（「午饭花了 35 元」曾让用户误以为已记假账），
                        // 输入框 placeholder 承担「说什么」的提示职责
                        showDailyKanban = false
                        chatFocusTrigger += 1
                        openRootScreen(.ai)
                    }
                )
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
                .holoContentColumn()
            }
        }
        #else
                .sheet(isPresented: $showDailyKanban, onDismiss: {
            // 晨报信号只在本次打开期间有效，手动进看板不残留小结卡
            showWeeklyBriefCard = false
        }) {
            LazyView {
                DailyKanbanView(
                    showWeeklyBrief: showWeeklyBriefCard,
                    todayViewModel: todayViewModel,
                    onOpenChatWithMatter: { matterID in
                        // Today 详情页讨论：上下文已由调用方保存，这里只负责关闭后进 Chat。
                        openRootScreen(.ai)
                    },
                    onOpenAI: {
                        // 「＋开始一件事」：关看板 → 预填引导语 → 进 AI（只预填不发送，
                        // 方案 §5.2；用户补后半句发送即走情境规划 → 方案卡 → 加入进行中的事）
                        showDailyKanban = false
                        chatPrefillText = String(localized: "我想开始一件事：")
                        openRootScreen(.ai)
                    },
                    onOpenFinance: {
                        showDailyKanban = false
                        navigateToScreen(.finance)
                    },
                    onOpenSleepNight: { endDay in
                        pendingHealthSleepEndDay = endDay
                        showDailyKanban = false
                        navigateToScreen(.health)
                    },
                    onAddTask: {
                        showDailyKanban = false
                        showAddTaskSheet = true
                    },
                    onQuickRecord: {
                        // 「对 Holo 说」/看板 calm 态出口：关看板 → 进 AI → 落焦输入框。
                        // 不预填示例句（「午饭花了 35 元」曾让用户误以为已记假账），
                        // 输入框 placeholder 承担「说什么」的提示职责
                        showDailyKanban = false
                        chatFocusTrigger += 1
                        openRootScreen(.ai)
                    }
                )
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
                .holoContentColumn()
            }
        }
        #endif
        // 个人页面（Sheet 形式，与 SettingsView 一致，支持内部弹出子页面）
        .sheet(isPresented: $showPersonalView, onDismiss: {
            selectedTab = .ai
        }) {
            LazyView {
                PersonalView(onPlanGoal: {
                    pendingGoalPlanningRequest = GoalPlanningRequest(seedText: nil)
                    showPersonalView = false
                    DispatchQueue.main.async {
                        openRootScreen(.ai)
                    }
                }, onOpenMemoryGallery: {
                    showPersonalView = false
                    DispatchQueue.main.async {
                        openRootScreen(.memoryGallery)
                    }
                }, onOpenLinkedEntity: { target in
                    showPersonalView = false
                    DispatchQueue.main.async {
                        DeepLinkState.shared.navigate(to: target)
                    }
                }, pendingGoalDetailId: $pendingGoalDetailId, pushWeeklyReviewOpen: $pushWeeklyReviewOpen, onClose: {
                    showPersonalView = false
                })
                    .preferredColorScheme(DarkModeManager.shared.colorScheme)
            }
        }
        // 深链直达目标详情（从对话卡片 / 通知直接打开，关闭即原位返回）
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
        // Deep Link / 小组件 - 快速记账
        .sheet(isPresented: $showAddTransactionSheet) {
            LazyView {
                AddTransactionSheet(editingTransaction: nil) { _ in
                    NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                }
            }
        }
        // Deep Link / 小组件 / 看板 / 模块快捷键 - 新建待办
        // （2026-10-07 起统一走新添加任务页：旧 TaskDetailView 空白态三合一不再承接新建）
        .sheet(isPresented: $showAddTaskSheet) {
            LazyView {
                TaskCreationSheet(repository: TodoRepository.shared)
            }
        }
        // Matter「进行中的事」列表（查看全部；内部路由，不占 Tab）
        .sheet(isPresented: $showMatterList) {
            MatterListView(
                onAddTapped: {
                    showMatterList = false
                    openRootScreen(.ai)
                },
                onDiscussMatter: { matterID in
                    // 列表详情内「和 Holo 讨论」：先存上下文，再关列表进 Chat（§8.5）。
                    MatterChatContextStore.shared.enter(matterID: matterID, source: .matterDetail)
                    showMatterList = false
                    openRootScreen(.ai)
                }
            )
        }
        // Matter 详情（首页焦点卡直达；讨论入口统一接线，§8.5）
        // sheet 根视图需外部包栈：MatterDetailView 本体已去内嵌 NavigationStack
        .sheet(item: $matterDetailTarget) { target in
            NavigationStack {
                MatterDetailView(matterID: target.id, isSheetRoot: true) { discussID in
                    // 先保存 scoped 上下文再关 sheet（路由转换期间不清空 Matter context），随后进 resident Chat。
                    MatterChatContextStore.shared.enter(matterID: discussID, source: .homeFocusCard)
                    matterDetailTarget = nil
                    openRootScreen(.ai)
                }
            }
        }
        // Deep Link / 小组件 - 记录想法
        // fullScreenCover：编辑器作为完整页面承载，避免 sheet 下滑误触丢内容。
        // 显式 onSave: 防止 trailing closure 绑到编辑器的其他可选闭包参数。
        #if canImport(UIKit)
        .fullScreenCover(isPresented: $showThoughtEditor) {
            LazyView {
                ThoughtEditorView(onSave: {
                    NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                })
                .holoContentColumn()
            }
        }
        #else
                .sheet(isPresented: $showThoughtEditor) {
            LazyView {
                ThoughtEditorView(onSave: {
                    NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                })
                .holoContentColumn()
            }
        }
        #endif
        // 监听 Deep Link：冷启动时 onAppear 读取已有值
        // 方案 11：先记录是否携带 Deep Link → 处理 Deep Link → 再判断轻量 onboarding
        .onAppear {
            let hadPendingDeepLink = deepLinkState.pendingTarget != nil
            handleDeepLink()
            // 先于新手引导判定锁定资格，确保全新安装用户走完首启引导后不误弹 1.2.2 老用户蒙版
            moonPhaseCoach.resolveEligibilityAtLaunch()
            guard !hadPendingDeepLink else { return }
            #if DEBUG
            // 模拟器无头走查：启动直达财务模块（-HoloOpenFinance，idb 不可用时的导航通道）
            if ProcessInfo.processInfo.arguments.contains("-HoloOpenFinance") {
                navigateToScreen(.finance)
                return
            }
            #endif
            onboardingCoordinator.presentInitialIfNeeded(deepLinkPending: false)
            DispatchQueue.main.async {
                evaluateMoonPhaseCoachIfNeeded()
            }
        }
        .onChange(of: onboardingCoordinator.isPresented) { _, presented in
            if !presented {
                refreshFirstStepCard()
                evaluateMoonPhaseCoachIfNeeded()
            }
        }
        .modifier(moonPhaseCoachLifecycleModifier)
        // 监听 Deep Link：热启动/后台时 onChange 检测变化
        .onChange(of: deepLinkState.pendingTarget) { _, _ in
            handleDeepLink()
        }
        // 监听 repository 变化，自动刷新（拖拽中不刷新，避免干扰排序状态）
        .onChange(of: iconRepository.visibleConfigs) { _, _ in
            if draggingItem == nil {
                loadFeatureItemsFromRepository()
            }
        }
        // 硬件键盘 Cmd 快捷键（iPad 适配 D3）：按当前常驻模块分流响应。
        // 注意：HomeView 只在「今天」主 tab 存活，对话/我的 tab 下这些事件无响应。
        .onReceive(HoloShortcutBus.shared.$lastEvent) { event in
            guard !onboardingCoordinator.isPresented else { return }
            guard let event else { return }
            handleShortcut(event.action)
        }
        // iPad v2：侧边栏选中变化 → 统一路由（模块直跳 / 页面层切换）
        .onChange(of: sidebarSelection) { _, newDestination in
            guard useIPadSidebar else { return }
            routeSidebarSelection(newDestination)
        }
        // 数据刷新只更新行动卡；庆祝只接收手动保存事件，避免云同步触发。
        .onReceive(
            NotificationCenter.default.publisher(for: .financeDataDidChange)
                .merge(with: NotificationCenter.default.publisher(for: .todoDataDidChange))
                .merge(with: NotificationCenter.default.publisher(for: .habitDataDidChange))
                .merge(with: NotificationCenter.default.publisher(for: .thoughtDataDidChange))
                .merge(with: NotificationCenter.default.publisher(for: .goalDataDidChange))
        ) { _ in
            if showFirstStepCard {
                refreshFirstStepCard()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .holoManualFinanceRecordSaved)) { _ in
            checkFirstRecordCelebration()
        }
    }

    // MARK: - 新用户激活（第一步行动条 + 首次记录庆祝）

    /// 行动条与门：引导已完成且当前未展示引导 + 未手动关闭 + 全库无记录（交易/任务/想法/习惯任一出现即消失）
    private func refreshFirstStepCard() {
        let shouldShow = LightweightOnboardingSettings.isCompleted
            && !onboardingCoordinator.isPresented
            && !OnboardingProgressStore.hasSeen(OnboardingProgressStore.firstStepCardDismissedKey)
            && !NewUserActivationState.hasAnyRecord()
        guard showFirstStepCard != shouldShow else { return }
        withAnimation(HoloAnimation.standard) {
            showFirstStepCard = shouldShow
        }
    }

    /// 首次记录庆祝：只对「启动时全库为空」的用户在第一笔交易落库时弹一次；
    /// 走四扇门「一笔钱」引导时记好页已承担回应，直接标记已看避免重复庆祝。
    private func checkFirstRecordCelebration() {
        if onboardingCoordinator.isPresented {
            OnboardingProgressStore.markSeen(OnboardingProgressStore.firstRecordCelebrationShownKey)
            return
        }
        guard wasEmptyAtLaunch,
              !OnboardingProgressStore.hasSeen(OnboardingProgressStore.firstRecordCelebrationShownKey),
              NewUserActivationState.isFirstTransactionEver()
        else { return }
        OnboardingProgressStore.markSeen(OnboardingProgressStore.firstRecordCelebrationShownKey)
        withAnimation(HoloAnimation.standard) {
            showFirstRecordCelebration = true
        }
    }

    // MARK: - 硬件键盘快捷键

    private func handleShortcut(_ action: HoloShortcutAction) {
        switch action {
        case .openSettings:
            // iPad：设置是侧边栏目的地（页面层）；iPhone：保持 sheet
            if useIPadSidebar {
                sidebarSelection = .settings
            } else {
                showSettingsView = true
            }

        case .closeCurrentModule:
            // 页面层（个人/设置）打开时 ⌘W 先关页面层
            if showSettingsPage || showPersonalPage {
                sidebarSelection = .today
                return
            }
            guard activeScreen != nil else { return }
            withAnimation(.holoScreenTransition) {
                _ = residentNavigation.dismissCurrent()
            }

        case .newItemAtCurrentModule:
            // 按当前模块分流；首页与任务页默认新建任务（最高频）。
            // 习惯/健康/长廊/AI 无「一条快捷键直开表单」的新建语义，忽略。
            switch activeScreen {
            case .finance:
                showAddTransactionSheet = true
            case .thoughts:
                showThoughtEditor = true
            case .tasks, nil:
                showAddTaskSheet = true
            default:
                break
            }

        case .searchInCurrentModule:
            // 由模块根视图自行订阅响应（TasksView/FinanceView 转发、ThoughtListView 聚焦），
            // 见 docs/ipad-adaptation/plan.md §6.1
            break

        case .forceNewTransaction:
            // ⌘⇧N 强制记一笔（iPad 纸本工作台 v3）：不看当前模块，直接走记一笔入口。
            // iPhone 没有这条快捷键的消费语义，保持零变化。
            if useIPadSidebar {
                showAddTransactionSheet = true
            }

        case .cycleModuleTab:
            // ⌘[ / ⌘] 切当前模块子页签：本批只发事件，消费方由后续批次在各模块接
            break

        case .goToSidebar, .openCommandPalette, .toggleSidebar, .dismissTopLayer:
            // 由 ContentView 统一处理（iPad 改侧边栏选中态/命令面板/侧栏形态/Esc 逐层关闭；iPhone 映射主 tab）
            break

        case .switchToThoughts, .switchToTasks:
            // Mac 工作台模块切换专用（⌘1/⌘2），iOS 端无对应语义
            break
        }
    }

    // MARK: - iPad v2 侧边栏路由

    /// 侧边栏选中变化后的统一路由：模块直跳走常驻栈（保状态），
    /// 个人/设置走页面层；目的地切换时先收掉旧层，保证内容区一次只显示一个目的地。
    private func routeSidebarSelection(_ destination: HoloSidebarDestination) {
        withAnimation(.holoScreenTransition) {
            switch destination {
            case .today:
                showSettingsPage = false
                showPersonalPage = false
                if activeScreen != nil {
                    residentNavigation.dismissAll()
                }

            case .profile:
                showSettingsPage = false
                showPersonalPage = true
                if activeScreen != nil {
                    residentNavigation.dismissAll()
                }

            case .settings:
                showPersonalPage = false
                showSettingsPage = true
                if activeScreen != nil {
                    residentNavigation.dismissAll()
                }

            default:
                showSettingsPage = false
                showPersonalPage = false
                if let screen = destination.activeScreen {
                    // 已经停在目的地模块上（侧栏高亮由 activeScreen 反向同步而来）：不重开根，
                    // 否则会把「对话 → 财务」这类跨模块浏览链路压成单层
                    guard activeScreen != screen else { return }
                    residentNavigation.openRoot(screen)
                }
            }
        }
    }

    // MARK: - 常驻模块导航

    @ViewBuilder
    private func residentDestination(for screen: ActiveScreen) -> some View {
        switch screen {
        case .ai:
            ChatView(
                goalPlanningRequest: $pendingGoalPlanningRequest,
                prefillText: chatPrefillText,
                opensVoiceInputOnAppear: openChatVoiceInput,
                inputFocusTrigger: $chatFocusTrigger,
                isScreenActive: activeScreen == .ai
            )
            .preferredColorScheme(DarkModeManager.shared.colorScheme)

        case .finance:
            FinanceView(
                initialAnalysisDeepLink: pendingFinanceAnalysisDeepLink,
                initialEvidenceReviewDeepLink: pendingFinanceEvidenceReviewDeepLink,
                // ZStack 常驻活性标记（2026-11-10）：隐藏时不得消费全局深链
                isScreenActive: activeScreen == .finance
            )
            .preferredColorScheme(DarkModeManager.shared.colorScheme)

        case .habits:
            HabitModuleContainer()
                .preferredColorScheme(DarkModeManager.shared.colorScheme)

        case .tasks:
            TasksView()
                .preferredColorScheme(DarkModeManager.shared.colorScheme)

        case .memoryGallery:
            MemoryGalleryView()
                .preferredColorScheme(DarkModeManager.shared.colorScheme)

        case .health:
            HealthView(
                initialSleepEndDay: pendingHealthSleepEndDay,
                onInitialSleepConsumed: { pendingHealthSleepEndDay = nil }
            )
                .preferredColorScheme(DarkModeManager.shared.colorScheme)

        case .thoughts:
            ThoughtsView(initialThoughtId: pendingThoughtDetailId)
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
        }
    }

    /// 首页一级入口：建立新的根模块，不继承上一条已结束的浏览链路。
    private func openRootScreen(_ screen: ActiveScreen) {
        withAnimation(.holoScreenTransition) {
            residentNavigation.openRoot(screen)
        }
    }

    /// 模块间跳转：保留来源；目标已在栈内时直接回退到已有页面。
    private func navigateToScreen(_ screen: ActiveScreen) {
        withAnimation(.holoScreenTransition) {
            residentNavigation.navigate(to: screen)
        }
    }

    // MARK: - 数据加载

    /// 从 Repository 加载图标配置，转换为 FeatureButtonConfig 数组
    private func loadFeatureItemsFromRepository() {
        let orderedIds = iconRepository.getVisibleIconIds()
        
        // 将持久化的顺序映射到 FeatureButtonConfig
        featureItems = orderedIds.compactMap { iconId in
            // 从默认配置中查找对应的 FeatureButtonConfig
            FeatureButtonConfig.defaultItems.first { $0.id == iconId }
        }
        
        // 如果持久化数据为空或不完整，使用默认配置
        if featureItems.isEmpty {
            featureItems = FeatureButtonConfig.defaultItems
        }
    }
    
    // MARK: - Matter 焦点卡（方案 §13.2）

    @ObservedObject private var matterRepository = HoloMatterRepository.shared
    @State private var showMatterList = false
    /// 「今天」唯一 ViewModel：首页入口与 Today 页共用同一快照（§9.1）。
    @StateObject private var todayViewModel = HoloTodayViewModel()
    @State private var matterDetailTarget: MatterDetailTarget?

    /// sheet(item:) 的 Identifiable 包装。
    struct MatterDetailTarget: Identifiable {
        let id: UUID
    }

    /// 焦点卡区域：0 件 active 时整块不出现；1 件完整卡；多件只展示最高关注的一件 + 查看全部。
    @ViewBuilder
    private var matterFocusSection: some View {
        // 新版「今天」开启后 Matter 焦点并入 Today 页，首页不再重复两套焦点（§4/T4）。
        if !HoloTodayRolloutPolicy.isEnabled,
           HoloMatterRolloutPolicy.storageEnabled, let item = matterFocusItem {
            MatterFocusCard(
                item: item,
                compact: shouldCompactMatterCard,
                onTap: {
                    matterDetailTarget = MatterDetailTarget(id: item.id)
                },
                onViewAll: {
                    showMatterList = true
                }
            )
        }
    }

    /// 小屏机型（高度不足）自动降档为紧凑条，不挤占中央大按钮（方案 §13.2）。
    private var shouldCompactMatterCard: Bool {
        holoScreenHeight() < 700
    }

    private var matterFocusItem: MatterFocusCard.Item? {
        let active = matterRepository.matters(lifecycles: [.active])
        guard !active.isEmpty else { return nil }
        let candidates = active.map { matter -> MatterHomeSurface.Candidate in
            let loops = matterRepository.openLoops(matterID: matter.id, activeOnly: true).map {
                HoloMatterAttentionPolicy.LoopInput(
                    title: $0.title, state: $0.state, epistemic: $0.epistemic, targetDate: $0.targetDate
                )
            }
            let projection = matter.isProjectionStale ? nil : matter.projection
            return MatterHomeSurface.Candidate(
                id: matter.id,
                title: matter.title,
                targetDate: matter.targetDate,
                updatedAt: matter.updatedAt,
                nextActionTitle: projection?.nextAction?.title,
                nextActionTargetDate: projection?.nextAction?.targetDate,
                loops: loops,
                projectionAttention: projection?.attention
            )
        }
        return MatterHomeSurface.select(candidates).first
    }

    // MARK: - Home Content

    /// 正常的首页内容（数据加载完毕后显示）
    private var homeContent: some View {
        // 主内容
        VStack(spacing: 0) {
            // 顶部 Header
            // iPad 上与底部导航条同宽（520 列），问候语/设置齿轮不再贴屏幕边缘
            headerView
                .holoContentColumn(maxWidth: 520, paintsBackground: false)
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.xxl)
                .padding(.bottom, HoloSpacing.md)

            // 日程提醒 - 位于 Header 下方，语音按钮上方
            scheduleReminder

            // 今日日程摘要条（系统日历开启且有日程时出现，点击进今日看板）
            todayScheduleBar

            // Matter「进行中的事」焦点卡（方案 §13.2：日程条下方、中央主内容上方）
            // 无 active Matter 时整块消失，不制造空模块
            matterFocusSection
                .holoContentColumn(maxWidth: 520, paintsBackground: false)
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.sm)

            Spacer()

            // 中央主内容区域（语音按钮 + 功能入口）
            mainContent

            Spacer()

            // 底部导航栏；导览第 3 步高亮整条（AI 入口 + 记忆长廊）
            // iPad v2 骨架：导航由侧边栏承担，胶囊退役（iPhone 不变）
            if !useIPadSidebar {
                BottomNavBar(
                    selectedTab: $selectedTab,
                    onProfileTap: {
                        selectedTab = .profile
                        showPersonalView = true
                    },
                    onMemoryTap: {
                        selectedTab = .memory
                        openRootScreen(.memoryGallery)
                    },
                    onCenterTap: {
                        openRootScreen(.ai)
                    }
                )
                // 新用户「先逛逛」底部轻提示条：独立悬浮在底栏上方，点击打开四扇门首屏
                .overlay(alignment: .top) {
                    if showFirstStepCard {
                        firstStepActionBar
                            .offset(y: -76)
                    }
                }
            } else {
                // 侧边栏骨架下保留同等底部留白，主视觉不贴边
                Spacer().frame(height: HoloSpacing.xl)
            }
        }
        .overlay(alignment: .bottom) {
            if useIPadSidebar && showFirstStepCard {
                firstStepActionBar
                    .padding(.bottom, HoloSpacing.xl)
            }
        }
        .background(
            activeBackgroundDecorations
        )
    }

    private var firstStepActionBar: some View {
        FirstStepActionBubble(
            onTap: {
                onboardingCoordinator.reopenFromActionCard()
            },
            onDismiss: {
                OnboardingProgressStore.markSeen(OnboardingProgressStore.firstStepCardDismissedKey)
                withAnimation(HoloAnimation.standard) {
                    showFirstStepCard = false
                }
            }
        )
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
    }

    @ViewBuilder
    private var activeBackgroundDecorations: some View {
        switch homeTemplate.currentStyle {
        case .classic:
            backgroundDecorations
        case .sundial:
            sundialAmbientBackground
        case .moonPhase:
            moonPhaseAmbientBackground
        }
    }

    /// 纸本星象环境光：克制的暖纸微光晕 + 大径极细天文轨道与缓慢巡游星点
    private var sundialAmbientBackground: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: !backgroundMotionActive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let drift = CGFloat(0.5 + 0.5 * sin(2 * .pi * t / 8.0))
            let slowArc = (t / 90.0).truncatingRemainder(dividingBy: 1.0) * 360.0
            let twinkle = 0.4 + 0.6 * (0.5 + 0.5 * sin(2 * .pi * t / 5.2))
            ZStack {

                // 顶部极淡暖日光晕
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.holoPrimaryLight.opacity(0.18), Color.clear],
                            center: .center,
                            startRadius: 10,
                            endRadius: 240
                        )
                    )
                    .frame(width: 480, height: 480)
                    .offset(x: 70, y: -150 + drift * 10)
                    .blur(radius: 70)

                // 底部极淡墨蓝空气感
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.holoInfo.opacity(0.07), Color.clear],
                            center: .center,
                            startRadius: 10,
                            endRadius: 220
                        )
                    )
                    .frame(width: 420, height: 420)
                    .offset(x: -90, y: 180 - drift * 8)
                    .blur(radius: 65)

                // 大径极细天文弧线（对向缓慢巡游）
                Circle()
                    .trim(from: 0.05, to: 0.34)
                    .stroke(Color.holoAlmanacInk.opacity(0.08), style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
                    .frame(width: 390, height: 390)
                    .rotationEffect(.degrees(slowArc))

                Circle()
                    .trim(from: 0.52, to: 0.76)
                    .stroke(Color.holoPrimary.opacity(0.09), style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
                    .frame(width: 356, height: 356)
                    .rotationEffect(.degrees(-slowArc * 0.65))

                // 沿天文轨道缓慢巡游的星象微点
                decorDot(color: .holoPrimary, size: 3.5, radius: 195, angle: 30 + slowArc * 0.35, opacity: twinkle * 0.85)
                decorDot(color: .holoAlmanacInk, size: 2.8, radius: 178, angle: 155 - slowArc * 0.4, opacity: twinkle * 0.65)
                decorDot(color: .holoInfo, size: 3.0, radius: 186, angle: 265 + slowArc * 0.3, opacity: twinkle * 0.7)
            }
            .allowsHitTesting(false)
        }
        .scaleEffect(homeWidthTier == .expanded ? 1.6 : (homeWidthTier == .medium ? 1.25 : 1.0))
        // 纸底不参与上面的放大：宽屏档放大 1.6 倍时，一块不透明的整幅底色会向四周各溢出约 300pt，
        // 在 iPad 横屏把左侧常驻侧边栏整块盖住（2026-12-22 实测：首页与设置页上侧栏空白但点得到）。
        // 底色单独铺在装饰层后面，只铺首页自己的范围。
        .background(Color.holoPaper.ignoresSafeArea())
    }

    /// 盈亏月相环境光：晨昏雾感渐变 + 缓慢巡游呼吸星尘细点
    private var moonPhaseAmbientBackground: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: !backgroundMotionActive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let drift = CGFloat(0.5 + 0.5 * sin(2 * .pi * t / 9.0))
            let slowOrbit = (t / 90.0).truncatingRemainder(dividingBy: 1.0) * 360.0
            let twinkleA = 0.35 + 0.65 * (0.5 + 0.5 * sin(2 * .pi * t / 4.8))
            let twinkleB = 0.35 + 0.65 * (0.5 + 0.5 * sin(2 * .pi * t / 6.2 + 1.4))
            ZStack {

                // 中心柔和月雾光晕
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.holoInfo.opacity(0.11),
                                Color.holoPrimaryLight.opacity(0.09),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 20,
                            endRadius: 250
                        )
                    )
                    .frame(width: 500, height: 500)
                    .offset(y: -12 + drift * 10)
                    .blur(radius: 75)

                // 右上淡琥珀晨昏晕
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.holoPrimary.opacity(0.07), Color.clear],
                            center: .center,
                            startRadius: 10,
                            endRadius: 190
                        )
                    )
                    .frame(width: 360, height: 360)
                    .offset(x: 110, y: -170 - drift * 8)
                    .blur(radius: 60)

                // 4 颗克制呼吸并沿星轨缓慢滚动的细微星点
                decorDot(color: .holoAlmanacInk, size: 3.0, radius: 182, angle: -24 + slowOrbit * 0.4, opacity: twinkleA * 0.7)
                decorDot(color: .holoPrimary, size: 3.5, radius: 196, angle: 48 - slowOrbit * 0.3, opacity: twinkleB * 0.85)
                decorDot(color: .holoInfo, size: 3.0, radius: 174, angle: 142 + slowOrbit * 0.5, opacity: twinkleA * 0.75)
                decorDot(color: .holoAlmanacInk, size: 2.5, radius: 188, angle: 235 - slowOrbit * 0.35, opacity: twinkleB * 0.65)
            }
            .allowsHitTesting(false)
        }
        .scaleEffect(homeWidthTier == .expanded ? 1.6 : (homeWidthTier == .medium ? 1.25 : 1.0))
        // 纸底不参与上面的放大：宽屏档放大 1.6 倍时，一块不透明的整幅底色会向四周各溢出约 300pt，
        // 在 iPad 横屏把左侧常驻侧边栏整块盖住（2026-12-22 实测：首页与设置页上侧栏空白但点得到）。
        // 底色单独铺在装饰层后面，只铺首页自己的范围。
        .background(Color.holoPaper.ignoresSafeArea())
    }

    // MARK: - 子视图
    
    /// 背景装饰元素 — 鲜艳渐变光球 + 装饰弧线
    @AppStorage(HoloMotionRollout.interactionKey) private var brandMotionEnabled = true
    @Environment(\.scenePhase) private var motionScenePhase

    private var homeMotionIsVisible: Bool {
        activeScreen == nil && !showDailyKanban && !showSettingsView && !showPersonalView && !showSettingsPage && !showPersonalPage && !onboardingCoordinator.isPresented
    }

    /// 今日快照（HoloTodayViewModel）可见门：首页露面或打开今日看板时为 true；
    /// 进入习惯/任务/财务/想法等常驻模块时置 false，避免在底层偷偷重扫全库抢占前台动画帧。
    private var todayViewModelIsVisible: Bool {
        homeMotionIsVisible || showDailyKanban
    }

    /// 首页自己是否正露在这层 ZStack 的最上面：没有常驻模块、也没有 iPad 侧栏的设置 / 个人页盖着。
    /// iPhone 上设置 / 个人 / 今日看板走系统 sheet 与全屏覆盖，首页仍在它们后面，不算盖住。
    private var homePageIsOnTop: Bool {
        activeScreen == nil && !showSettingsPage && !showPersonalPage
    }
    private var backgroundDecorations: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: !backgroundMotionActive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            // 原参数正弦化：光晕浮动 0↔1（6s 周期）、弧线 60s/圈、闪烁 1↔0.3（4s 周期）；
            // 相位只依赖绝对时间，跨暂停/恢复/门控翻转连续，无「转一半跳回起点」重置
            let drift = CGFloat(0.5 + 0.5 * sin(2 * .pi * t / 6))
            let arc = (t / 60).truncatingRemainder(dividingBy: 1) * 360
            let twinkle = 0.65 + 0.35 * sin(2 * .pi * t / 4)
            return ZStack {
                // 中心大橙色光晕 — 缓慢浮动
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.holoPrimary.opacity(0.12), Color.holoPrimary.opacity(0)],
                            center: .center, startRadius: 0, endRadius: 250
                        )
                    )
                    .frame(width: 500, height: 500)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .offset(y: drift * 8)
                    .blur(radius: 80)

                // 右上紫 — 对向浮动
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.holoPurple.opacity(0.08), Color.holoPurple.opacity(0)],
                            center: .center, startRadius: 0, endRadius: 210
                        )
                    )
                    .frame(width: 420, height: 420)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .offset(x: 100, y: -40 + drift * -6)
                    .blur(radius: 65)

                // 左下蓝 — 独立节奏
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.holoInfo.opacity(0.06), Color.holoInfo.opacity(0)],
                            center: .center, startRadius: 0, endRadius: 190
                        )
                    )
                    .frame(width: 380, height: 380)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .offset(x: -80, y: 60 + drift * 10)
                    .blur(radius: 55)

                // 装饰弧线 — 缓慢旋转
                Circle()
                    .trim(from: 0, to: 0.3)
                    .stroke(Color.holoPrimary.opacity(0.15), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    .frame(width: 380, height: 380)
                    .rotationEffect(.degrees(-30 + arc * 0.3))

                Circle()
                    .trim(from: 0.4, to: 0.7)
                    .stroke(Color.holoPurple.opacity(0.12), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    .frame(width: 350, height: 350)
                    .rotationEffect(.degrees(60 + arc * 0.5))

                // 弧线上的光点 — 闪烁
                decorDot(color: .holoPrimary, size: 5, radius: 190, angle: -10, opacity: twinkle)
                decorDot(color: .holoPrimary, size: 3, radius: 190, angle: 70, opacity: twinkle * 0.7)
                decorDot(color: .holoPurple, size: 4, radius: 175, angle: 150, opacity: twinkle * 0.8)
                decorDot(color: .holoPurple, size: 3, radius: 175, angle: 210, opacity: twinkle * 0.6)
                decorDot(color: .holoInfo, size: 4, radius: 160, angle: 300, opacity: twinkle * 0.9)
            }
            .allowsHitTesting(false)
        }
        // v2：光球/弧线按手机画布设计（最大 500pt），大屏四角露黑；
        // 整组渐变无文字，缩放无损，宽屏放大铺满
        .scaleEffect(homeWidthTier == .expanded ? 1.7 : (homeWidthTier == .medium ? 1.3 : 1.0))
    }

    /// 背景光球的门：动效开关开启、首页可见、App 前台。减少动态效果不停转（2026-10-06 拍板）。
    private var backgroundMotionActive: Bool {
        brandMotionEnabled && homeMotionIsVisible && motionScenePhase == .active
    }

    /// 装饰光点
    private func decorDot(color: Color, size: CGFloat, radius: CGFloat, angle: Double, opacity: Double) -> some View {
        let radians = angle * .pi / 180
        return Circle()
            .fill(color.opacity(0.4 * opacity))
            .frame(width: size, height: size)
            .blur(radius: 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .offset(x: radius * cos(radians - .pi / 2), y: radius * sin(radians - .pi / 2))
    }
    
    /// 顶部 Header
    private var headerView: some View {
        HStack {
            // 左侧问候语
            VStack(alignment: .leading, spacing: 4) {
                if homeTemplate.currentStyle.isEditorial {
                    Text(Self.editorialDateEyebrow)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .kerning(1.8)

                    Text(UserDisplayNameSettings.greetingText(
                        hour: Calendar.current.component(.hour, from: Date()),
                        rawName: userName
                    ))
                    .font(.holoEditorialSerif(size: 24, bold: true))
                    .kerning(0.6)
                    .foregroundStyle(Color.holoAlmanacInk)
                } else {
                    Text("Holo")
                        .font(.holoLabel)
                        .foregroundColor(.holoToolTextSecondary)
                        .kerning(1.2)
                    
                    Text(UserDisplayNameSettings.greetingText(
                        hour: Calendar.current.component(.hour, from: Date()),
                        rawName: userName
                    ))
                        .font(.holoHeading)
                        .foregroundColor(.holoToolText)
                }
            }
            
            Spacer()

            // 右侧用户按钮（iPad v2：设置在侧边栏，齿轮退役）
            if !useIPadSidebar {
                Button {
                    showSettingsView = true
                } label: {
                    if homeTemplate.currentStyle.isEditorial {
                        ZStack {
                            Circle()
                                .fill(Color.holoCardBackground.opacity(0.65))
                                .frame(width: 44, height: 44)
                                .overlay(
                                    Circle()
                                        .stroke(Color.holoAlmanacInk.opacity(0.18), lineWidth: 0.7)
                                )

                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 16, weight: .light))
                                .foregroundStyle(Color.holoAlmanacInk)
                        }
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: HoloRadius.full)
                                .fill(.ultraThinMaterial)
                                .frame(width: 52, height: 52)
                                .overlay(
                                    RoundedRectangle(cornerRadius: HoloRadius.full)
                                        .stroke(Color.holoBorder, lineWidth: 1)
                                )

                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundColor(.holoToolText)
                        }
                    }
                }
                .accessibilityLabel(String(localized: "设置"))
                .moonPhaseCoachTarget(HomeMoonPhaseCoachTargetID.iphoneSettings)
            }
        }
    }

    private static let editorialDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy · MM · dd · EEE"
        return formatter
    }()

    private static var editorialDateEyebrow: String {
        editorialDateFormatter.string(from: Date()).uppercased()
    }
    
    /// 中央主内容区域
    /// v2：五角形按宽度档位布局级放大（pentagonRadius/areaHeight 分档），
    /// 弃用旧的整体 scaleEffect 1.25/1.45 硬放大（缩放糊图标、点按热区与视觉脱节）
    private var mainContent: some View {
        ZStack {
            // 五角形功能入口按钮（支持拖拽排序）
            featureButtons

            // 中央「今天」入口按钮（置于顶层，确保真机触摸事件不被 GeometryReader 拦截）
            DailyKanbanEntryButton(
                action: { showDailyKanban = true },
                todayViewModel: todayViewModel
            )
        }
        .padding(.horizontal, HoloSpacing.lg)
    }
    
    // MARK: - 五角形功能按钮布局
    
    /// 五角形功能入口按钮
    /// 布局逻辑：以语音按钮中心为圆心，5 个位置按五角形均匀分布
    /// 位置顺序：顶部(0) -> 右上(1) -> 右下(2) -> 左下(3) -> 左上(4)
    private var featureButtons: some View {
        GeometryReader { geometry in
            // 整体上移 10pt，使布局更紧凑
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2 - 10)
            let positions = calculatePentagonPositions(center: center, radius: pentagonRadius)
            
            ZStack {
                ForEach(Array(featureItems.enumerated()), id: \.element.id) { index, item in
                    let isDragging = draggingItem?.id == item.id
                    let position = positions[index]
                    
                    Button {
                        guard draggingItem == nil && !isLongPressing else { return }
                        handleFeatureButtonTap(item)
                    } label: {
                        FeatureButtonContent(config: item)
                    }
                    .buttonStyle(.plain)
                        .contentShape(Rectangle())  // 扩大点击区域
                        .scaleEffect(isDragging ? 1.15 : 1.0)
                        .shadow(
                            color: isDragging ? .black.opacity(0.2) : .clear,
                            radius: isDragging ? 15 : 0,
                            x: 0,
                            y: isDragging ? 10 : 0
                        )
                        .zIndex(isDragging ? 100 : 0)
                        .position(
                            x: isDragging ? position.x + dragOffset.width : position.x,
                            y: isDragging ? position.y + dragOffset.height : position.y
                        )
                        // 长按 + 拖拽排序作为附加手势，普通点击仍交给 Button 处理。
                        .simultaneousGesture(
                            createDragGesture(for: item, at: index, positions: positions)
                        )
                        .animation(HoloAnimation.resolved(HoloAnimation.snappy, reduceMotion: reduceMotion), value: isDragging)
                }
            }
        }
        .frame(height: pentagonAreaHeight)
    }
    
    // MARK: - 五角形位置计算
    
    /// 计算五角形五个顶点的位置
    /// - Parameters:
    ///   - center: 圆心位置
    ///   - radius: 半径
    /// - Returns: 五个位置点的数组，从顶部开始顺时针排列
    private func calculatePentagonPositions(center: CGPoint, radius: CGFloat) -> [CGPoint] {
        var positions: [CGPoint] = []
        
        // 五角形每个顶点之间的角度间隔（360° / 5 = 72°）
        let angleStep = 2 * CGFloat.pi / 5
        
        // 起始角度：-90°（即 270°），使第一个顶点在正上方
        let startAngle = -CGFloat.pi / 2
        
        for i in 0..<5 {
            let angle = startAngle + CGFloat(i) * angleStep
            let x = center.x + radius * cos(angle)
            let y = center.y + radius * sin(angle)
            positions.append(CGPoint(x: x, y: y))
        }
        
        return positions
    }
    
    // MARK: - 拖拽手势处理
    
    /// 创建长按 + 拖拽组合手势
    /// - Parameters:
    ///   - item: 当前按钮配置
    ///   - index: 当前在数组中的索引
    ///   - positions: 五角形位置数组
    /// - Returns: 组合手势
    private func createDragGesture(
        for item: FeatureButtonConfig,
        at index: Int,
        positions: [CGPoint]
    ) -> some Gesture {
        // 长按手势：0.5 秒触发
        let longPress = LongPressGesture(minimumDuration: 0.5)
            .updating($isLongPressing) { currentState, gestureState, _ in
                // 当长按开始时，更新 GestureState
                gestureState = currentState
            }
            .onEnded { _ in
                HapticManager.medium()

                // 设置拖拽状态，记录锚点位置
                draggingItem = item
                draggingFromIndex = index
                dragAnchorPosition = positions[index]
            }
        
        // 拖拽手势：保留轻微阈值，避免 iOS 17 将普通点击卷入拖拽识别。
        let drag = DragGesture(minimumDistance: 6)
            .onChanged { value in
                // 只有在长按激活后才处理拖拽
                guard draggingItem != nil else { return }

                // 先计算当前手指屏幕位置（用于 swap 判断）
                let currentScreenPos = CGPoint(
                    x: dragAnchorPosition.x + value.translation.width - anchorTotalShift.width,
                    y: dragAnchorPosition.y + value.translation.height - anchorTotalShift.height
                )

                // 检测并执行 swap（swap 会更新 anchorTotalShift 和 dragAnchorPosition）
                checkAndSwapPosition(currentPosition: currentScreenPos, positions: positions)

                // swap 之后再计算 dragOffset，确保用最新的 anchorTotalShift
                // dragOffset = 手势偏移 - 累计锚点位移
                dragOffset = CGSize(
                    width: value.translation.width - anchorTotalShift.width,
                    height: value.translation.height - anchorTotalShift.height
                )
            }
            .onEnded { _ in
                // 拖拽结束，保存新顺序到持久化存储
                let orderedIds = featureItems.map { $0.id }
                iconRepository.updateOrder(orderedIds)

                // 重置拖拽状态
                withAnimation(HoloAnimation.resolved(HoloAnimation.snappy, reduceMotion: reduceMotion)) {
                    draggingFromIndex = nil
                    dragOffset = .zero
                    dragAnchorPosition = .zero
                    anchorTotalShift = .zero
                }
                // draggingItem 必须延迟一帧清空：立即清空会让 Button 的 tap 判定
                // （guard draggingItem == nil）在同一个 runloop 里放行，
                // 长按震动后不拖动直接抬手就会误开功能页（真机已复现）
                DispatchQueue.main.async {
                    withAnimation(HoloAnimation.resolved(HoloAnimation.snappy, reduceMotion: reduceMotion)) {
                        draggingItem = nil
                    }
                }
            }
        
        // 组合手势：先长按，再拖拽
        return longPress.sequenced(before: drag)
    }
    
    /// 检测拖拽位置并在必要时交换
    /// - Parameters:
    ///   - currentPosition: 当前拖拽位置（锚点 + dragOffset）
    ///   - positions: 五角形位置数组
    private func checkAndSwapPosition(currentPosition: CGPoint, positions: [CGPoint]) {
        guard let fromIndex = draggingFromIndex else { return }

        // 检测距离阈值（50pt 范围内触发交换）
        let swapThreshold: CGFloat = 50

        for (targetIndex, targetPosition) in positions.enumerated() {
            // 跳过自身位置
            guard targetIndex != fromIndex else { continue }

            // 计算当前拖拽位置与目标位置的距离
            let distance = hypot(
                currentPosition.x - targetPosition.x,
                currentPosition.y - targetPosition.y
            )

            // 如果距离小于阈值，执行交换
            if distance < swapThreshold {
                HapticManager.selection()

                // 计算锚点位置的变化量
                let oldAnchor = dragAnchorPosition
                let newAnchor = targetPosition
                let anchorDelta = CGSize(
                    width: newAnchor.x - oldAnchor.x,
                    height: newAnchor.y - oldAnchor.y
                )

                // 交换数组中的位置：被挤开的图标滑向空出的位置（拖拽中的图标由 dragOffset
                // 同帧抵消锚点变化，合成位置不变，不会被这层动画带偏）
                withAnimation(HoloAnimation.resolved(HoloAnimation.snappy, reduceMotion: reduceMotion)) {
                    featureItems.swapAt(fromIndex, targetIndex)
                }
                draggingFromIndex = targetIndex
                dragAnchorPosition = newAnchor

                // 累加锚点位移，onChanged 下一帧会用 translation - anchorTotalShift
                // 自动抵消锚点变化，保持图标屏幕位置不变
                anchorTotalShift = CGSize(
                    width: anchorTotalShift.width + anchorDelta.width,
                    height: anchorTotalShift.height + anchorDelta.height
                )

                break
            }
        }
    }
    
    // MARK: - Deep Link 处理

    /// 处理 Deep Link 跳转
    /// 由 .onAppear（冷启动）和 .onChange（热启动/后台）触发
    ///
    /// 改造说明（ZStack 平级常驻方案）：
    /// 不再有"先关闭所有 cover → 等 0.3s → 打开目标"的中间帧。
    /// 直接切换 activeScreen，目标模块淡入即可，首页不会闪现。
    private func handleDeepLink() {
        guard let target = deepLinkState.pendingTarget else { return }

        // 识图记账落点：置顶弹层直接盖在当前界面之上——不切屏、不收任何已开页面。
        // 旧做法「先收掉挡路弹层、切到财务模块、等 dismissal 落定再由 FinanceView 弹」
        // 认不全所有页面（聊天页等兄弟模块的 sheet 就收不到）——东林实报「开着别的页面，
        // 截图记账的内容要关掉那个页面才出来」（2026-11-24）。
        if case .receiptReview(let draftID) = target {
            // 草案可能已被处理/过期：不存在时明确提示，不开空页
            if ReceiptBookingResultStore.shared.loadDrafts().contains(where: { $0.id == draftID }) {
                ReceiptBookingPagePresenter.shared.present(.review(draftID: draftID))
            } else {
                HoloToastCenter.shared.show(String(localized: "这条待复核已处理或已过期"), type: .info)
            }
            deepLinkState.pendingTarget = nil
            return
        }
        if case .receiptBookingResult(let resultID) = target {
            if ReceiptBookingResultStore.shared.loadResults().contains(where: { $0.id == resultID }) {
                ReceiptBookingPagePresenter.shared.present(.bookingSettings(resultID: resultID))
            } else {
                HoloToastCenter.shared.show(String(localized: "这条结果已过期清理"), type: .info)
            }
            deepLinkState.pendingTarget = nil
            return
        }

        // 深链到达时先收起内容覆盖层（个人/设置、iPad 页面层、看板 cover）：
        // 下方 navigateToScreen 只切常驻栈，导航发生在覆盖层下面时用户看到的
        // 还是原界面（点小组件拉起后停在个人页不动的根因）。目标自身要开的层
        // （看板、各编辑器 sheet、goalDetail 的个人页）在各 case 里再开。
        showPersonalView = false
        showSettingsView = false
        showPersonalPage = false
        showSettingsPage = false
        showDailyKanban = false

        switch target {
        case .ai(let voiceInput):
            // 已在 AI 页则只更新预填参数，不重新触发转场
            if activeScreen != .ai {
                openChatVoiceInput = voiceInput
                navigateToScreen(.ai)
            }
            deepLinkState.pendingTarget = nil
        case .chat(let prefill):
            // 跨模块「就这条问问 Holo」：切到 AI 页 + 预填文本到输入框（不自动发送）
            chatPrefillText = prefill
            if activeScreen != .ai {
                navigateToScreen(.ai)
            }
            deepLinkState.pendingTarget = nil
        case .dailyReminder:
            // 早报点开直达今日看板：「今天 N 件事」与看板任务区直接衔接
            showDailyKanban = true
            deepLinkState.pendingTarget = nil
        case .taskDetail:
            // pendingTarget 由 TaskListView.handleDeepLink() 消费清除
            if activeScreen != .tasks {
                navigateToScreen(.tasks)
            }
        case .goalDetail(let goalId):
            directGoalDetailTarget = DirectGoalDetailRoute(id: goalId)
            deepLinkState.pendingTarget = nil
        case .habitDetail, .habitRecord:
            if activeScreen != .habits {
                navigateToScreen(.habits)
            }
        case .habits:
            if activeScreen != .habits {
                navigateToScreen(.habits)
            }
            deepLinkState.pendingTarget = nil
        case .focusLaunch(let minutes):
            if let minutes, minutes > 0, !FocusEngine.shared.isActive {
                FocusEngine.shared.plannedMinutes = minutes
                FocusEngine.shared.start(binding: .none)
            }
            if activeScreen != .habits {
                navigateToScreen(.habits)
            }
            deepLinkState.pendingTarget = nil
        case .weeklyBrief:
            // 晨报点开直达今日看板：顶部展示上周小结卡（拍板：复用看板，不新建晨报页）
            showWeeklyBriefCard = true
            showDailyKanban = true
            deepLinkState.pendingTarget = nil
        case .weeklyReview:
            // 周回顾点开直达个人页 → 每周回顾页（push 信号由 PersonalView 的 navigationDestination 消费）
            pushWeeklyReviewOpen = true
            showPersonalView = true
            deepLinkState.pendingTarget = nil
        case .finance:
            pendingFinanceAnalysisDeepLink = nil
            pendingFinanceEvidenceReviewDeepLink = nil
            navigateToScreen(.finance)
            deepLinkState.pendingTarget = nil
        case .budgetDetail:
            // 结转回执通知：切到财务模块，pendingTarget 由 FinanceView 消费弹预算详情页
            navigateToScreen(.finance)
        case .accountDetail:
            // 信用卡还款提醒：切到财务模块，pendingTarget 由 FinanceView 消费弹账户详情页
            navigateToScreen(.finance)
        case .transactionDetail:
            navigateToScreen(.finance)
        case .financeAnalysis(let link):
            pendingFinanceAnalysisDeepLink = link
            pendingFinanceEvidenceReviewDeepLink = nil
            navigateToScreen(.finance)
        case .financeEvidenceReview(let link):
            pendingFinanceAnalysisDeepLink = nil
            pendingFinanceEvidenceReviewDeepLink = link
            navigateToScreen(.finance)
        case .receiptReview, .receiptBookingResult:
            // 函数开头已交给置顶弹层并 return，此分支只为 switch 穷尽
            break
        case .addTransaction:
            showAddTaskSheet = false
            showThoughtEditor = false
            showAddTransactionSheet = true
            deepLinkState.pendingTarget = nil
        case .tasks:
            navigateToScreen(.tasks)
            deepLinkState.pendingTarget = nil
        case .anniversaries:
            // pendingTarget 由 TasksView.handleDeepLink() 消费：切到纪念日 Tab 后清除
            navigateToScreen(.tasks)
        case .health:
            navigateToScreen(.health)
            deepLinkState.pendingTarget = nil
        case .dailyKanban:
            withAnimation(.holoScreenTransition) {
                residentNavigation.dismissAll()
            }
            deepLinkState.pendingTarget = nil
        case .anniversaryDetail:
            // 同上；详情 ID 的展开暂不直开，先落到纪念日列表
            navigateToScreen(.tasks)
        case .addTask:
            showAddTransactionSheet = false
            showThoughtEditor = false
            showAddTaskSheet = true
            deepLinkState.pendingTarget = nil
        case .recordThought:
            showAddTransactionSheet = false
            showAddTaskSheet = false
            showThoughtEditor = true
            deepLinkState.pendingTarget = nil
        case .thoughtDetail(let thoughtId):
            pendingThoughtDetailId = thoughtId
            navigateToScreen(.thoughts)
            // 清掉一次性参数，保证下次跳转同一条想法时仍能触发 onChange。
            DispatchQueue.main.async {
                pendingThoughtDetailId = nil
            }
            deepLinkState.pendingTarget = nil
        case .memoryGallery(let focusNewMemories):
            navigateToScreen(.memoryGallery)
            if focusNewMemories {
                // 聚焦目标由 MemoryGalleryView 在切到洞察 Tab 后消费并清空 pendingTarget。
            } else {
                deepLinkState.pendingTarget = nil
            }
        case .memoryInsight(_):
            // 目标由 ChatView 消费：洞察内容自长廊撤除回放卡后统一在 AI 页展示，
            // ChatView 打开对应回放卡片后清空 pendingTarget 并落已读。
            if activeScreen != .ai {
                navigateToScreen(.ai)
            }
        case .insightFollowUp:
            // 小组件「追问 Holo」：切到 AI 页，由 ChatView 反查完整 MemoryInsight 并挂载承接条
            if activeScreen != .ai {
                navigateToScreen(.ai)
            }
        case .cloudAnalysisReport:
            // 完成推送点开：切到 AI 页即可，定位由 ChatView 消费（滚动到结果消息）
            if activeScreen != .ai {
                navigateToScreen(.ai)
            }
        }
    }

    // MARK: - 按钮点击处理

    /// 处理功能按钮点击事件
    /// - Parameter item: 被点击的按钮配置
    private func handleFeatureButtonTap(_ item: FeatureButtonConfig) {
        let destination: ActiveScreen? = {
            switch item.id {
            case "task": return .tasks
            case "finance": return .finance
            case "health": return .health
            case "thoughts": return .thoughts
            case "habit": return .habits
            default: return nil
            }
        }()
        if let destination {
            openRootScreen(destination)
        }
    }
    
    /// 日程提醒（站内推送通道）
    @ViewBuilder
    private var scheduleReminder: some View {
        if let state = scheduleService.currentState {
            HStack(spacing: 8) {
                // 状态指示点（颜色随紧急程度变化）
                Circle()
                    .fill(state.urgency.indicatorColor)
                    .frame(width: 8, height: 8)

                // 推送文案
                Text(state.message)
                    .font(.holoLabel)
                    .foregroundColor(.holoTextPrimary)
            }
            .padding(.horizontal, 17)
            .padding(.vertical, 9)
            .background(
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.2), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.05), radius: 10, x: 0, y: 10)
            )
            .onTapGesture {
                handleScheduleTap(state)
            }
        }
    }

    /// 今日日程摘要条（系统日历开启且有日程时出现，点击进今日看板）
    private var todayScheduleBar: some View {
        TodayScheduleBar {
            showDailyKanban = true
        }
        .onAppear {
            let store = ScheduleStore.shared
            if store.isEnabled, store.authorizationStatus == .fullAccess {
                Task { await store.reloadActiveWindow() }
            }
        }
    }

    /// 处理推送点击跳转
    ///
    /// 洞察胶囊不在点击瞬间 markRead（方案 §7.5 的「已读」语义是看过内容）：
    /// 由 ChatView 把洞察卡片落地展示后才落已读并刷新首页候选，
    /// 跳转链路断了胶囊就还在，不会出现「没看到内容、入口却消失了」。
    private func handleScheduleTap(_ state: ScheduleReminderState) {
        guard let target = state.deepLinkTarget else { return }
        deepLinkState.pendingTarget = target
    }
}

struct DirectGoalDetailRoute: Identifiable, Equatable {
    let id: UUID
}

struct DirectGoalDetailSheet: View {
    let goalId: UUID
    let onOpenLinkedEntity: (DeepLinkTarget) -> Void
    let onClose: () -> Void

    @ObservedObject private var repository = GoalRepository.shared

    var body: some View {
        NavigationStack {
            Group {
                if let goal = repository.findGoal(by: goalId) {
                    GoalDetailView(
                        goal: goal,
                        onOpenLinkedEntity: onOpenLinkedEntity,
                        onDeleteRequested: { deletedId, cascading in
                            try? repository.deleteGoal(id: deletedId, deletingOwnedEntities: cascading)
                            GoalNotificationService.broadcastGoalDataChange()
                            onClose()
                        },
                        isSheetRoot: true
                    )
                } else {
                    VStack(spacing: HoloSpacing.md) {
                        Text("未找到该目标")
                            .font(.holoBody)
                            .foregroundColor(.holoToolTextSecondary)
                        Button("返回") { onClose() }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.holoToolBackground)
                }
            }
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.navLeading) {
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("关闭目标详情")
                }
            }
            .swipeBackToDismiss {
                onClose()
            }
        }
    }
}

// MARK: - Preview

#Preview {
    HomeView()
}

private extension HomeView {
    var isHomeReadyForMoonPhaseCoach: Bool {
        homePageIsOnTop
            && !showDailyKanban
            && !showSettingsView
            && !showPersonalView
            && !onboardingCoordinator.isPresented
            && !showFirstRecordCelebration
            && !showAddTransactionSheet
            && !showAddTaskSheet
            && !showThoughtEditor
            && !showMatterList
            && matterDetailTarget == nil
            && directGoalDetailTarget == nil
            && deepLinkState.pendingTarget == nil
    }

    var moonPhaseCoachLifecycleModifier: HomeMoonPhaseCoachLifecycleModifier {
        HomeMoonPhaseCoachLifecycleModifier(
            isReady: isHomeReadyForMoonPhaseCoach,
            openAppearanceTrigger: moonPhaseCoach.openAppearanceTrigger,
            onReadyChanged: {
                evaluateMoonPhaseCoachIfNeeded()
            },
            onOpenAppearance: {
                pendingSettingsDestination = .appearance
                if useIPadSidebar {
                    sidebarSelection = .settings
                } else {
                    showSettingsView = true
                }
            }
        )
    }

    func evaluateMoonPhaseCoachIfNeeded() {
        moonPhaseCoach.evaluatePresentationIfNeeded(
            isHomeVisibleOnTop: isHomeReadyForMoonPhaseCoach,
            deepLinkPending: deepLinkState.pendingTarget != nil
        )
    }
}

private struct HomeMoonPhaseCoachLifecycleModifier: ViewModifier {
    let isReady: Bool
    let openAppearanceTrigger: Int
    let onReadyChanged: () -> Void
    let onOpenAppearance: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isReady) { _, ready in
                if ready {
                    onReadyChanged()
                }
            }
            .onChange(of: openAppearanceTrigger) { _, _ in
                onOpenAppearance()
            }
    }
}
