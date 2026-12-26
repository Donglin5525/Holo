//
//  TasksView.swift
//  Holo
//
//  待办模块入口视图 - 包含底部导航栏（统计/任务/新增）
//  从首页 fullScreenCover 进入，顶部有返回按钮
//

import SwiftUI
import Combine

// MARK: - Todo Tab 枚举

/// 待办模块底部 Tab 枚举
/// 顺序规则（2026-12-04 东林拍板，全模块统一）：日常功能在左 → 数据分析在右 → 设置最右。
/// 页签顺序由 allCases 决定，rawValue 不变，不影响深链与持久化。
enum TodoTab: String, CaseIterable {
    case tasks
    case anniversary
    case stats

    /// Tab 显示文案
    var displayName: String {
        switch self {
        case .stats: return String(localized: "统计")
        case .tasks: return String(localized: "任务")
        case .anniversary: return String(localized: "纪念日")
        }
    }

    /// 对应的 SF Symbol 图标名
    var icon: String {
        switch self {
        case .stats: return "chart.bar.fill"
        case .tasks: return "checklist"
        case .anniversary: return "heart.text.square.fill"
        }
    }
}

// MARK: - TasksView

/// 待办功能首页视图（容器）
/// 管理三个子 Tab：统计分析、任务列表、新增
/// 支持从左边缘向右滑动返回首页
struct TasksView: View {

    // MARK: - Properties

    @Environment(\.dismiss) var dismiss
    /// ZStack 平级常驻模式下的关闭动作（由 HomeView 注入）。
    /// 未注入时（旧 sheet/cover 场景）fallback 到 @Environment(\.dismiss)。
    @Environment(\.holoDismiss) private var holoDismiss
    /// 统一关闭入口：优先 holoDismiss，否则 dismiss。
    private var close: () -> Void { holoDismiss ?? { dismiss() } }
    @State private var selectedTab: TodoTab = .tasks
    /// 顶部切换条选中胶囊的滑动命名空间
    @Namespace private var todoTabNamespace
    /// 当前窗口宽度（v2 断点判断用）
    @Environment(\.holoContentWidth) private var holoContentWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// expanded 宽度（≥1024pt）：内部 Tab 上移顶部，底部导航栏退役
    private var isExpandedWidth: Bool {
        HoloAdaptiveLayout.isExpandedWidth(holoContentWidth)
    }
    @State private var showAddTask: Bool = false
    @State private var showNotificationSettings: Bool = false
    /// 任务列表当前筛选，用于底部新增按钮继承「今日」或具体清单上下文。
    @State private var selectedTaskFilter: TaskFilterType = .today
    /// Cmd+F 触发计数：切到任务 Tab 并转发给 TaskListView 打开搜索
    @State private var searchTrigger: Int = 0
    /// 小组件/通知深链：纪念日目标落到待办模块时切到纪念日 Tab（此前 pendingTarget 无人消费）
    @ObservedObject private var deepLinkState = DeepLinkState.shared
    /// 深链点名要打开的那一条纪念日（通知/小组件/搜索/AI 回执）：先切到纪念日 Tab，
    /// 再由 AnniversaryListView 定位并打开详情，定位后清空
    @State private var pendingAnniversaryDetailID: UUID?

    /// 直接使用单例，避免 @StateObject 创建新实例
    private var repository: TodoRepository { TodoRepository.shared }

    /// 任务模块 V2 开关（2026-10-06 任务重构方案 §15.1）：关闭只切回旧首页与旧统计入口，
    /// 不删字段、不降模型、不清分类；验收包默认开启。
    @AppStorage("taskExperienceV2Enabled") private var taskExperienceV2Enabled: Bool = true

    /// V2 范围上下文（首页把当前范围/象限传给新增入口预填）
    @State private var v2CreationContext: TaskCreationContext = TaskCreationContext()

    /// 多视图会话（多视图方案 §3.2）：模块内 Tab 往返不销毁，
    /// 从首页新进入/冷启动才新建（默认日历）
    @StateObject private var presentationSession = TaskPresentationSession()

    // MARK: - Body

    var body: some View {
        ZStack {
            Color.holoBackground.ignoresSafeArea()

            #if os(macOS)
            HoloMacWorkspaceHeaderContainer(
                leading: {
                    HoloMacHeaderUnderlineTabs(
                        items: TodoTab.allCases.map { ($0, $0.displayName) },
                        selection: $selectedTab,
                        accessibilityIdPrefix: "tasks.viewPicker"
                    )
                },
                fallbackTrailing: {
                    if selectedTab == .anniversary {
                        HoloMacHeaderActionButton(
                            title: String(localized: "新建纪念日"),
                            systemName: "plus",
                            accessibilityId: "mac.anniversary.addButton"
                        ) {
                            NotificationCenter.default.post(name: .anniversaryRequestAdd, object: nil)
                        }
                    }
                }
            ) {
                tabContent
            }
            #else
            tabContent
            #endif

            // 新增主行动（2026-10-12 视觉改版）：本模块唯一橙色焦点，
            // 独立悬浮右下，不再作为第 4 槽嵌进底部 Tab 栏。
            // 统计页为只读分析视图，收起悬浮加号避免遮挡右侧图例（与财务统计页口径一致）。
            // macOS：新建走侧边栏底部按钮与 ⌘N，不在内容区再悬一个加号
            #if !os(macOS)
            if selectedTab != .stats {
                addButtonFAB
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.86).combined(with: .opacity))
            }
            #endif
        }
        .swipeBackToDismiss(isResidentScreenRoot: true) { close() }
        .onAppear {
            handleDeepLink()
            HoloSidebarContext.shared.isTaskAnniversaryTabActive = (selectedTab == .anniversary)
        }
        .onDisappear {
            HoloSidebarContext.shared.isTaskAnniversaryTabActive = false
        }
        .onChange(of: selectedTab) { _, newTab in
            HoloSidebarContext.shared.isTaskAnniversaryTabActive = (newTab == .anniversary)
        }
        .onChange(of: deepLinkState.pendingTarget) { _, _ in
            handleDeepLink()
        }
        // 统一创建回执：任何入口新建成功后切回任务页（统计页新增后定位，§4.5）
        .onReceive(NotificationCenter.default.publisher(for: .taskExperienceCreated)) { _ in
            if taskExperienceV2Enabled, selectedTab != .tasks {
                selectedTab = .tasks
            }
        }
        // Cmd+F：切到任务 Tab（任务首页是 switch 销毁式，须先建活）再转发触发；
        // macOS 下同步消费 Cmd+N / 侧边栏「新建任务」
        .onReceive(HoloShortcutBus.shared.$lastEvent.dropFirst()) { event in
            guard let event else { return }
            switch event.action {
            case .searchInCurrentModule:
                selectedTab = .tasks
                searchTrigger += 1
            #if os(macOS)
            case .newItemAtCurrentModule:
                if selectedTab == .anniversary {
                    NotificationCenter.default.post(name: .anniversaryRequestAdd, object: nil)
                } else {
                    showAddTask = true
                }
            #endif
            default:
                break
            }
        }
        // v2：expanded 宽度 Tab 上移顶部（胶囊切换条），iPhone/窄屏保持吸底导航栏
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isExpandedWidth {
                todoTabBar
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isExpandedWidth {
                // macOS：三个视图的切换已统一并入 HoloMacWorkspaceHeader 单行纸本顶栏
                #if os(macOS)
                EmptyView()
                #else
                todoTopTabBar
                #endif
            }
        }
        .sheet(isPresented: $showAddTask) {
            Group {
                if taskExperienceV2Enabled {
                    // 普通新增走完整单页（V2）：保存成功经 .taskExperienceCreated 切回任务页并定位
                    TaskCreationSheet(repository: repository, context: v2CreationContext)
                } else {
                    TaskDetailView(
                        repository: repository,
                        list: selectedListForNewTask,
                        defaultDueDate: defaultDueDateForNewTask
                    )
                }
            }
            .holoSheetWidth(.form)
        }
    }

    /// 纪念日深链（小组件 + 通知提醒）：切到纪念日 Tab 并消费目标。
    /// 任务详情目标仍由 TaskListView.handleDeepLink() 消费，这里只处理纪念日。
    @ViewBuilder
    private var tabContent: some View {
        Group {
            switch selectedTab {
            case .stats:
                if taskExperienceV2Enabled {
                    TaskExperienceStatsView(repository: repository, onBack: { close() })
                } else {
                    TaskStatsView(repository: repository, onBack: { close() })
                }
            case .tasks:
                if taskExperienceV2Enabled {
                    TaskExperienceView(
                        repository: repository,
                        onBack: { close() },
                        searchTrigger: searchTrigger,
                        session: presentationSession
                    )
                } else {
                    TaskListView(
                        repository: repository,
                        onBack: { close() },
                        onFilterChanged: { selectedTaskFilter = $0 },
                        searchTrigger: searchTrigger,
                        onAddRequested: { showAddTask = true }
                    )
                }
            case .anniversary:
                AnniversaryListView(
                    onBack: { close() },
                    pendingDetailID: pendingAnniversaryDetailID,
                    onPendingDetailConsumed: { pendingAnniversaryDetailID = nil }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleDeepLink() {
        guard let target = deepLinkState.pendingTarget else { return }
        switch target {
        case .anniversaries:
            pendingAnniversaryDetailID = nil
            selectedTab = .anniversary
            deepLinkState.pendingTarget = nil
        case .anniversaryDetail(let anniversaryId):
            // 点名某一条：切到纪念日 Tab 后直达该条详情，不再停在列表让用户自己找；
            // 原记录已不存在时由列表页提示，不开空页
            selectedTab = .anniversary
            pendingAnniversaryDetailID = anniversaryId
            deepLinkState.pendingTarget = nil
        default:
            break
        }
    }

    /// 当前位于具体清单时，新任务直接归入该清单。
    private var selectedListForNewTask: TodoList? {
        guard case .list(let listId) = selectedTaskFilter else { return nil }
        return repository.findList(by: listId)
    }

    /// 当前位于「今日」时，新任务默认带上今天的全天截止日期。
    private var defaultDueDateForNewTask: Date? {
        guard selectedTaskFilter == .today else { return nil }
        return Calendar.current.startOfDay(for: Date())
    }

    // MARK: - 底部 Tab 栏

    /// 底部导航栏（2026-11-05 原型）：白底上边线、图标 22 + 文字 11、选中橙、无指示点
    /// 骨架层（ContentView）已限宽 720：iPad 上整条栏跟随内容列宽，iPhone 撑满
    private var todoTabBar: some View {
        HoloModuleTabBar(
            items: TodoTab.allCases.map { HoloModuleTabItem(id: $0, icon: $0.icon, title: $0.displayName) },
            selection: $selectedTab,
            reduceMotion: reduceMotion
        )
    }

    /// v3 纸本顶部下划线切换条（一页一橙：暖墨选中下划线 + 底部发丝线 + 竖屏抽屉态左侧安全避让）
    @Environment(\.holoWindowWidth) private var todoWindowWidth

    private var todoTopTabBar: some View {
        let needsDrawerInset = !HoloLayoutPolicy.prefersPersistentSidebar(windowWidth: todoWindowWidth ?? 1194)
        return VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    ForEach(TodoTab.allCases, id: \.self) { tab in
                        let isSelected = selectedTab == tab
                        Button {
                            withAnimation(HoloAnimation.resolved(HoloAnimation.snappy, reduceMotion: reduceMotion)) {
                                selectedTab = tab
                            }
                        } label: {
                            VStack(spacing: 6) {
                                HStack(spacing: 5) {
                                    Image(systemName: tab.icon)
                                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                    Text(tab.displayName)
                                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)

                                ZStack {
                                    Color.clear.frame(height: 2)
                                    if isSelected {
                                        Capsule()
                                            .fill(Color.holoToolText)
                                            .frame(height: 2)
                                            .matchedGeometryEffect(id: "todoTopTabUnderline", in: todoTabNamespace)
                                    }
                                }
                            }
                            .padding(.top, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(HoloPressStyle())
                        .holoHover()
                    }
                }
                .padding(.leading, needsDrawerInset ? 60 : HoloSpacing.lg)
                .padding(.trailing, HoloSpacing.lg)
            }
            HoloHairlineDivider()
        }
        .background(Color.holoToolBackground)
    }

    /// 新增 FAB：模块内唯一橙色主行动。纪念日 Tab 下转发给纪念日页自带的新增 sheet
    /// （TasksView 若也挂 sheet 会与子视图叠层，导致不可见层拦截触摸）。
    /// 任务 Tab（V2）转发给任务页按当前视图组装创建上下文（多视图方案 §7.1：
    /// 日历 FAB 预填选中日计划且不预填截止；四象限/列表保留原范围行为）。
    private var addButtonFAB: some View {
        HoloModuleFAB(accessibilityId: "todoAddFAB", accessibilityLabel: "新增") {
            if selectedTab == .anniversary {
                NotificationCenter.default.post(name: .anniversaryRequestAdd, object: nil)
            } else if selectedTab == .tasks && taskExperienceV2Enabled {
                NotificationCenter.default.post(name: .taskExperienceRequestCreation, object: nil)
            } else {
                showAddTask = true
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 16)
        .padding(.bottom, isExpandedWidth ? 28 : 16)
    }
}

// MARK: - Preview

#Preview {
    TasksView()
}
