//
//  TaskListView.swift
//  Holo
//
//  任务首页 —— 今日仪表 + 时间分组任务流
//  设计语言与习惯打卡页同源（进度头条 / 渐变 / 庆祝时刻），原型见 task-home-redesign-prototype.html
//

import SwiftUI
import CoreData
import OSLog

// MARK: - 筛选类型

/// 任务筛选类型
enum TaskFilterType: Equatable {
    case all
    case inbox
    case today
    case completed
    case overdue
    case list(UUID)  // 清单筛选

    var title: String {
        switch self {
        case .all: return String(localized: "全部")
        case .inbox: return String(localized: "收件箱")
        case .today: return String(localized: "今日")
        case .completed: return String(localized: "已完成")
        case .overdue: return String(localized: "已过期")
        case .list: return String(localized: "清单")
        }
    }

    var icon: String {
        switch self {
        case .all: return "tray.full.fill"
        case .inbox: return "tray"
        case .today: return "sun.max.fill"
        case .completed: return "checkmark.circle.fill"
        case .overdue: return "exclamationmark.triangle.fill"
        case .list: return "folder"
        }
    }

    /// 是否是预设筛选（非清单）
    var isPreset: Bool {
        switch self {
        case .all, .inbox, .today, .completed, .overdue: return true
        case .list: return false
        }
    }
}

// MARK: - TaskListView

/// 任务首页
struct TaskListView: View {

    // MARK: - Properties

    @ObservedObject var repository: TodoRepository
    let onBack: () -> Void
    /// 把当前筛选上下文传给外层新增入口，保证新增任务继承当前视图语义。
    var onFilterChanged: ((TaskFilterType) -> Void)? = nil
    /// Cmd+F 触发计数（TasksView 转发）：变化即打开任务搜索
    var searchTrigger: Int = 0
    /// 空态行动按钮回调（激活方案 §3.2）：外层 TasksView 打开新建任务
    var onAddRequested: (() -> Void)? = nil

    /// 任务列表（本地缓存）
    @State private var tasks: [TodoTask] = []
    /// 是否已完成首次加载（避免入场时空态先闪现、再被列表替换的分批出现感）
    @State private var hasLoadedOnce = false
    /// 今日进度
    @State private var todayProgress: (completed: Int, total: Int) = (0, 0)
    /// 持久化的预设筛选类型（不含清单，清单每次重选）；默认落在「今日」
    @AppStorage("taskList.selectedPresetFilter") private var selectedPresetFilterRaw: String = "today"
    /// 当前筛选（从持久化恢复）
    @State private var selectedFilter: TaskFilterType = .all
    /// 排序偏好分两个槽位持久化：主列表与已完成页语义不同（已完成页默认「完成时间·最近在前」）
    @AppStorage("taskList.sortOption") private var mainSortOptionRaw: String = TaskSortOption.due.rawValue
    @AppStorage("taskList.sortAscending") private var mainSortAscendingRaw: Bool = true
    @AppStorage("taskList.completedSortOption") private var completedSortOptionRaw: String = TaskSortOption.completed.rawValue
    @AppStorage("taskList.completedSortAscending") private var completedSortAscendingRaw: Bool = false
    /// 当前排序方式与方向（切筛选时从对应槽位装填）
    @State private var sortOption: TaskSortOption = .due
    @State private var sortAscending = true
    /// 排序弹层
    @State private var showSortSheet = false
    /// 缓存的过滤结果
    @State private var cachedFilteredTasks: [TodoTask] = []
    /// 手动折叠的分组（默认折叠集在 onAppear 初始化，之后完全由用户掌控；key 兼容时间组与优先级组）
    @State private var collapsedGroups: Set<String> = []

    /// 选中的任务（用于 sheet 展示）
    private struct TaskSelection: Identifiable, Equatable {
        let id: UUID
    }
    @State private var selectedTask: TaskSelection? = nil

    /// 宽屏双栏门控（D2）：expanded 档列表+详情同屏
    @Environment(\.holoContentWidth) private var taskWindowWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var isWideLayout: Bool {
        HoloAdaptiveLayout.isExpandedWidth(taskWindowWidth)
    }

    /// 详情 sheet 的门控绑定：宽屏详情常驻右栏，sheet 恒 nil 不弹；窄屏原语义
    private var detailSheetBinding: Binding<TaskSelection?> {
        Binding(
            get: { isWideLayout ? nil : selectedTask },
            set: { selectedTask = $0 }
        )
    }

    /// 是否显示归档管理页面
    @State private var showArchiveManagement = false
    /// 是否显示通知设置页面
    @State private var showNotificationSettings = false
    /// 是否显示搜索页面
    @State private var showSearchView = false

    /// 最近已完成是否展开
    @State private var isRecentlyCompletedExpanded = false

    /// Hero 入场
    @State private var heroAppeared = false

    /// 右滑展开的卡片 ID
    @State private var revealedTaskId: UUID? = nil

    /// 延期面板当前任务
    @State private var postponeSelection: TaskSelection? = nil

    /// 延期撤回快照（非 nil 时显示撤回横幅）
    @State private var postponeSnapshots: [TaskPostponeSnapshot]? = nil
    @State private var postponeBannerText: String = ""
    @State private var postponeBannerDismissTask: Task<Void, Never>? = nil

    /// 完成协调层（G1 完成契约：撤回窗口 / confirm / 撤回统一走它）
    @ObservedObject private var completionCoordinator = HoloTaskCompletionCoordinator.shared

    /// 正在完成中的任务 ID（来自完成协调层的全局撤回状态）
    private var pendingCompletionTaskId: UUID? { completionCoordinator.pending?.taskID }

    /// 撤回横条只在完成由本页发起时展示；跨页来源的完成由发起页自己出横条
    private var showsUndoBanner: Bool {
        pendingCompletionTaskId != nil && completionCoordinator.pending?.source == .taskList
    }

    /// 未完成的过期任务数（Hero 副行警示）
    private var overdueCount: Int {
        tasks.filter { $0.isOverdue }.count
    }

    /// Deep Link 状态（通知点击跳转）
    @ObservedObject private var deepLinkState = DeepLinkState.shared

    // MARK: - Body

    /// 任务主列（原单列整页内容：头部 + 列表 + 撤回浮层）；宽屏作双栏左栏
    private var taskMasterColumn: some View {
        VStack(spacing: 0) {
            headerView

            ZStack(alignment: .bottom) {
                // 点击空白区域收起左滑展开的行
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if revealedTaskId != nil {
                            withAnimation(HoloAnimation.standard) {
                                revealedTaskId = nil
                            }
                        }
                    }

                ScrollView {
                    LazyVStack(spacing: 0) {
                        TaskListHeroSection(
                            tasks: tasks,
                            todayProgress: todayProgress,
                            overdueCount: overdueCount,
                            heroAppeared: $heroAppeared
                        )

                        TaskListFilterBar(
                            repository: repository,
                            overdueCount: overdueCount,
                            selectedFilter: $selectedFilter,
                            sortOption: $sortOption,
                            sortAscending: $sortAscending,
                            showSortSheet: $showSortSheet,
                            showArchiveManagement: $showArchiveManagement
                        )

                        if selectedFilter == .completed {
                            // 已完成 tab：按周分组展示
                            completedTabContent
                        } else {
                            // 今日/全部视图：系统日程（未开启时为接入引导条；排任务时看得到今天的时间占用）
                            if selectedFilter == .today || selectedFilter == .all {
                                ScheduleSectionWithDetail()
                            }
                            // 其他 tab：时间分组任务流
                            otherTabContent
                        }

                        if cachedFilteredTasks.isEmpty && hasLoadedOnce {
                            emptyStateView
                        }
                    }
                    .padding(.horizontal, HoloSpacing.lg)
                    .padding(.top, HoloSpacing.xs)
                    .padding(.bottom, showsUndoBanner ? 80 : 100)
                    // 完成状态只改变卡片内容，不更换卡片结构，避免列表跳变。
                    .animation(HoloAnimation.paperSettle, value: showsUndoBanner)
                }

                // 撤回 banner（完成 / 延期可能短时并存，纵向堆叠防重叠）。
                // 只展示本页发起的完成：pending 是跨页共享的单一状态，
                // 不按 source 过滤会同一次完成在详情/列表各弹一条。
                VStack(spacing: 8) {
                    if showsUndoBanner {
                        undoBanner
                    }

                    if postponeSnapshots != nil {
                        postponeUndoBanner
                    }
                }
                .animation(HoloAnimation.snappy, value: showsUndoBanner)
            }
        }
    }

    // MARK: - 宽屏右栏详情（通宵冲刺 D2）

    @ViewBuilder
    private var taskDetailPane: some View {
        if let selection = selectedTask {
            if let task = tasks.first(where: { $0.id == selection.id }) ?? repository.findTask(by: selection.id) {
                TaskDetailView(task: task, repository: repository, onBack: { selectedTask = nil })
                    // 切换任务重置详情滚动与编辑态
                    .id(selection.id)
            } else {
                // 任务被删除/未落库：右栏给出出口，不留死胡同
                TaskNotFoundView(onDismiss: { selectedTask = nil })
            }
        } else {
            taskDetailPlaceholder
        }
    }

    /// 无选中时的引导位（纸本稀疏空态：衬线短句 + 下划线引导，不留大图标）
    private var taskDetailPlaceholder: some View {
        HoloPaneEmptyState(
            title: "还没有打开的任务",
            message: "左侧轻点一条，详情和编辑在这里展开。",
            actionTitle: "新建任务",
            actionShortcut: "⌘N",
            action: { HoloShortcutBus.shared.post(.newItemAtCurrentModule) }
        )
        .background(Color.holoBackground)
    }

    var body: some View {
        // 宽屏左列表 + 右详情同屏（HoloListDetailSplit：内容宽 ≥860 双栏、
        // 列表栏 360–520 钳制、详情栏弹性撑满），详情不再走 sheet；
        // 窄屏/iPhone 维持原单列 + sheet 语义
        HoloListDetailSplit {
            taskMasterColumn
        } detail: {
            taskDetailPane
        }
        .onAppear {
            // 从持久化恢复筛选状态
            switch selectedPresetFilterRaw {
            case "inbox": selectedFilter = .inbox
            case "today": selectedFilter = .today
            case "completed": selectedFilter = .completed
            case "overdue": selectedFilter = .overdue
            default: selectedFilter = .all
            }
            onFilterChanged?(selectedFilter)
            // 恢复当前筛选对应的排序偏好槽位
            restoreSortPreference()
            // 首次进入初始化默认折叠集（远期组收起降噪）
            if collapsedGroups.isEmpty {
                collapsedGroups = Set(TaskTimeGroup.allCases.filter(\.foldsByDefault).map(\.rawValue))
            }
            withAnimation(HoloAnimation.enter.delay(0.1)) {
                heroAppeared = true
            }
            // Core Data 未就绪时 fetch 静默返回空，首次加载交给 .task 等就绪后执行
            guard CoreDataStack.shared.isReady else { return }
            loadTasks()
        }
        .task {
            // 等 Core Data 就绪 + 仓库初始化后再加载，避免入场时列表空态/内容分批出现
            await CoreDataStack.shared.waitUntilReady()
            repository.setup()
            loadTasks()
        }
        // 监听 Deep Link：冷启动时 onAppear 读取已有值
        .onAppear { handleDeepLink() }
        // 监听 Deep Link：热启动/后台时 onChange 检测变化
        .onChange(of: deepLinkState.pendingTarget) { _, _ in
            handleDeepLink()
        }
        .onReceive(NotificationCenter.default.publisher(for: .todoDataDidChange)) { _ in
            loadTasks()
        }
        .onChange(of: selectedFilter) { _, newFilter in
            updateFilteredTasks()
            onFilterChanged?(newFilter)
            // 切筛选时装填对应槽位的排序偏好（主列表 / 已完成页各一份）
            restoreSortPreference()
            // 持久化预设筛选（清单筛选不持久化，每次重选）
            switch newFilter {
            case .all: selectedPresetFilterRaw = "all"
            case .inbox: selectedPresetFilterRaw = "inbox"
            case .today: selectedPresetFilterRaw = "today"
            case .completed: selectedPresetFilterRaw = "completed"
            case .overdue: selectedPresetFilterRaw = "overdue"
            case .list: break
            }
        }
        .onChange(of: tasks) { _, _ in
            updateFilteredTasks()
        }
        .onChange(of: pendingCompletionTaskId) { _, _ in
            // 撤回/确认完成时同步 Hero 数字
            loadTodayProgress()
        }
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding, onDismiss: {
            selectedTask = nil
        }) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        #else
        .sheet(item: detailSheetBinding, onDismiss: {
            // 复位选中状态，确保下次 DeepLink 命中相同 taskId 时能重新触发 sheet
            selectedTask = nil
        }) { selection in
            if let task = tasks.first(where: { $0.id == selection.id }) ?? repository.findTask(by: selection.id) {
                TaskDetailView(task: task, repository: repository)
            } else {
                // 找不到任务（可能落库未完成或已删除）：不能弹无返回按钮的 ProgressView，
                // 否则用户会被困在 sheet 里无法返回。
                TaskNotFoundView(onDismiss: { selectedTask = nil })
            }
        }
        .sheet(isPresented: $showSortSheet) {
            TaskSortSheet(
                availableOptions: availableSortOptions,
                sortOption: $sortOption,
                sortAscending: $sortAscending,
                onPick: { option, ascending in
                    applySort(option, ascending: ascending)
                }
            )
            // 排序面板为固定顶栏 + ScrollView 撑满型布局，补全屏档避免底部重置按钮被截断
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showArchiveManagement) {
            ArchiveManagementView(repository: repository)
        }
        .sheet(item: $postponeSelection) { selection in
            if let task = tasks.first(where: { $0.id == selection.id }) ?? repository.findTask(by: selection.id) {
                TaskPostponeSheet(
                    title: task.title,
                    dueDate: task.dueDate,
                    isAllDay: task.isAllDay,
                    isOverdue: task.isOverdue,
                    taskId: task.id,
                    onPostpone: { option in applyPostpone(task, option: option) }
                )
            }
        }
        .sheet(isPresented: $showNotificationSettings) {
            NotificationSettingsView()
        }
        .fullScreenCover(isPresented: $showSearchView) {
            TaskSearchView(repository: repository)
                .holoContentColumn()
                // 键盘弹出时点结果弹详情 sheet：默认键盘避让会在 cover 的独立
                // hosting 层建视图级 UIKeyboardLayoutGuide，与窗口级 guide 在
                // sheet 层级重组时无共同祖先直接崩溃（NSGenericException）。
                // 搜索页=顶部输入框布局，禁用系统避让（KeyboardAvoidanceDisabler 沉淀方案）
                .disableKeyboardAvoidance()
        }
        #endif
        .onChange(of: searchTrigger) { _, _ in
            showSearchView = true
        }
    }

    #if os(macOS)
    private enum MacTaskListSheet: Identifiable {
        case detail(TaskSelection)
        case sort
        case archiveManagement
        case postpone(TaskSelection)
        case notificationSettings
        case search

        var id: String {
            switch self {
            case .detail(let sel): return "detail-\(sel.id.uuidString)"
            case .sort: return "sort"
            case .archiveManagement: return "archive"
            case .postpone(let sel): return "postpone-\(sel.id.uuidString)"
            case .notificationSettings: return "notifications"
            case .search: return "search"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacTaskListSheet?> {
        Binding(
            get: {
                if let sel = detailSheetBinding.wrappedValue { return .detail(sel) }
                if showSortSheet { return .sort }
                if showArchiveManagement { return .archiveManagement }
                if let sel = postponeSelection { return .postpone(sel) }
                if showNotificationSettings { return .notificationSettings }
                if showSearchView { return .search }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if detailSheetBinding.wrappedValue != nil { detailSheetBinding.wrappedValue = nil; return }
                if showSortSheet { showSortSheet = false; return }
                if showArchiveManagement { showArchiveManagement = false; return }
                if postponeSelection != nil { postponeSelection = nil; return }
                if showNotificationSettings { showNotificationSettings = false; return }
                if showSearchView { showSearchView = false; return }
            }
        )
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacTaskListSheet) -> some View {
        switch sheet {
        case .detail(let selection):
            if let task = tasks.first(where: { $0.id == selection.id }) ?? repository.findTask(by: selection.id) {
                TaskDetailView(task: task, repository: repository)
                    .holoMacSheetContainer(minWidth: 520, idealWidth: 580, minHeight: 540, idealHeight: 640)
            } else {
                TaskNotFoundView(onDismiss: { selectedTask = nil })
                    .holoMacSheetContainer(minWidth: 380, idealWidth: 420, minHeight: 240, idealHeight: 280)
            }
        case .sort:
            TaskSortSheet(
                availableOptions: availableSortOptions,
                sortOption: $sortOption,
                sortAscending: $sortAscending,
                onPick: { option, ascending in applySort(option, ascending: ascending) }
            )
            .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 500)
        case .archiveManagement:
            ArchiveManagementView(repository: repository)
                .holoMacSheetContainer(minWidth: 520, idealWidth: 580, minHeight: 480, idealHeight: 560)
        case .postpone(let selection):
            if let task = tasks.first(where: { $0.id == selection.id }) ?? repository.findTask(by: selection.id) {
                TaskPostponeSheet(
                    title: task.title,
                    dueDate: task.dueDate,
                    isAllDay: task.isAllDay,
                    isOverdue: task.isOverdue,
                    taskId: task.id,
                    onPostpone: { option in applyPostpone(task, option: option) }
                )
                .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 400, idealHeight: 460)
            }
        case .notificationSettings:
            NotificationSettingsView()
                .holoMacSheetContainer(minWidth: 480, idealWidth: 520, minHeight: 480, idealHeight: 560)
        case .search:
            TaskSearchView(repository: repository)
                .holoContentColumn()
                .holoMacSheetContainer(minWidth: 560, idealWidth: 640, minHeight: 520, idealHeight: 620)
        }
    }
    #endif

    // MARK: - 顶部导航栏

    private var headerView: some View {
        HoloPageHeader(title: String(localized: "任务"), style: .compact, onBack: onBack) {
            HStack(spacing: HoloSpacing.xs) {
                HoloIconButton(systemName: "magnifyingglass", title: "搜索", showsSurface: true) {
                    showSearchView = true
                }
                HoloIconButton(systemName: "bell", title: "通知设置", showsSurface: true) {
                    showNotificationSettings = true
                }
            }
        }
    }

    // MARK: - 时间分组任务流（非完成 tab）

    /// 今日视图：过期 + 今天（含已完成卡，组内展示完成态）
    /// 其他视图：未完成进分组、最近已完成走折叠抽屉（现状）
    @ViewBuilder
    private var otherTabContent: some View {
        let groupingTasks = selectedFilter == .today
            ? cachedFilteredTasks
            : cachedFilteredTasks.filter { !$0.completed }

        // 排序方案自带分组策略：截止时间→时间分组；优先级→四分组；创建时间→平铺
        switch sortOption.grouping {
        case .time:
            timeGroupedContent(groupingTasks)
        case .priority:
            priorityGroupedContent(groupingTasks)
        case .flat:
            flatContent(groupingTasks)
        case .week:
            // 完成时间排序仅已完成页可选，其他页不会出现；按时间分组兜底
            timeGroupedContent(groupingTasks)
        }

        // 最近已完成折叠抽屉（非今日视图；今日视图的完成卡已直接展示在组内）
        if selectedFilter != .today {
            let recentlyCompleted = cachedFilteredTasks.filter { $0.completed && isCompletedRecently($0) }
            if !recentlyCompleted.isEmpty {
                recentlyCompletedSection(recentlyCompleted)
            }
        }
    }

    /// 时间分组流（现版本结构：组序固定为信息架构，方向只作用于组内排序）
    @ViewBuilder
    private func timeGroupedContent(_ groupingTasks: [TodoTask]) -> some View {
        let groups = Dictionary(grouping: groupingTasks, by: { TaskTimeGroup.group(for: $0) })

        ForEach(TaskTimeGroup.allCases, id: \.self) { group in
            if let members = groups[group], !members.isEmpty {
                groupHeader(
                    id: group.rawValue,
                    title: group.title,
                    dotColor: group.dotColor,
                    count: members.count
                ) {
                    // 过期组头：一键清债（组内存在可延期任务时才出现）
                    if group == .overdue,
                       members.contains(where: { TaskPostponePolicy.canPostpone(
                           dueDate: $0.dueDate,
                           completed: $0.completed,
                           repeatRuleExists: $0.repeatRule != nil
                       ) }) {
                        postponeAllToTodayChip
                    }
                }

                if !collapsedGroups.contains(group.rawValue) {
                    ForEach(sortedMembers(members), id: \.id) { task in
                        taskRow(task)
                    }
                }
            }
        }
    }

    /// 优先级分组流：紧急/高/中/低四组，方向翻转组序；同级内按截止时间早→晚
    @ViewBuilder
    private func priorityGroupedContent(_ groupingTasks: [TodoTask]) -> some View {
        let priorities = sortAscending
            ? TaskPriority.allCasesSorted.reversed()
            : TaskPriority.allCasesSorted

        ForEach(priorities, id: \.rawValue) { priority in
            let members = groupingTasks.filter { $0.taskPriority == priority }
            if !members.isEmpty {
                groupHeader(
                    id: "priority-\(priority.rawValue)",
                    title: priority.displayTitle,
                    dotColor: priority.color,
                    count: members.count
                )

                if !collapsedGroups.contains("priority-\(priority.rawValue)") {
                    ForEach(sortedMembers(members), id: \.id) { task in
                        taskRow(task)
                    }
                }
            }
        }
    }

    /// 平铺流：不分组，全量按当前排序排
    @ViewBuilder
    private func flatContent(_ groupingTasks: [TodoTask]) -> some View {
        let sorted = sortedMembers(groupingTasks)
        if !sorted.isEmpty {
            SectionHeaderView(title: String(localized: "按\(sortOption.title)排列"), count: sorted.count)
            ForEach(sorted, id: \.id) { task in
                taskRow(task)
            }
        }
    }

    /// 组内排序：按当前排序方式（空值恒沉底、并列次级兜底由比较器保证）
    private func sortedMembers(_ members: [TodoTask]) -> [TodoTask] {
        members.sorted { sortOption.areInOrder($0, $1, ascending: sortAscending) }
    }

    /// 分组头：语义色点 + 组名 + 计数 + 折叠箭头（可挂尾部附加操作）
    private func groupHeader(
        id: String,
        title: String,
        dotColor: Color,
        count: Int,
        @ViewBuilder trailing: () -> some View = { EmptyView() }
    ) -> some View {
        let isCollapsed = collapsedGroups.contains(id)

        return Button {
            HapticManager.selection()
            withAnimation(HoloAnimation.standard) {
                if isCollapsed {
                    collapsedGroups.remove(id)
                } else {
                    collapsedGroups.insert(id)
                }
            }
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)

                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.holoTextPrimary)

                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.holoTextSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.holoBorder))

                if isCollapsed && count > 3 {
                    Text("已折叠")
                        .font(.system(size: 11))
                        .foregroundColor(.holoTextSecondary.opacity(0.7))
                }

                trailing()

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.holoTextPlaceholder)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
            }
            .contentShape(Rectangle())
            .padding(.horizontal, HoloSpacing.xs)
            .padding(.top, HoloSpacing.md)
            .padding(.bottom, HoloSpacing.xs)
        }
        .buttonStyle(.plain)
    }

    /// 过期组头「全部 → 今天」批量胶囊（内层 Button 会优先于组头折叠手势）
    private var postponeAllToTodayChip: some View {
        Button {
            batchPostponeOverdue()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.right")
                    .font(.system(size: 9, weight: .bold))
                Text("全部到今天")
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundColor(.holoPrimaryDark)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.holoPrimary.opacity(0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 已完成 Tab 内容

    /// 已完成 tab：按周分组展示（周序固定近→远），组内顺序由当前排序决定
    @ViewBuilder
    private var completedTabContent: some View {
        let weekGroups = completedTasksGroupedByWeek
        // id 用周起始日而非标题：标题只含月日不含年份，跨年同名周（如 2020 与 2026
        // 同为 10月7日 周一起始）会在已完成长历史里撞 ID 致分组错乱
        ForEach(weekGroups, id: \.weekStart) { group in
            SectionHeaderView(title: group.title, count: group.tasks.count)
            ForEach(sortedMembers(group.tasks), id: \.id) { task in
                taskRow(task)
            }
        }
    }

    // MARK: - 任务行组件

    /// 可复用的任务卡片行（含滑动操作）
    private func taskRow(_ task: TodoTask) -> some View {
        // 延期入口只对「有截止日期、未完成、非重复」的任务开放（重复任务一期不接延期）
        let canPostpone = TaskPostponePolicy.canPostpone(
            dueDate: task.dueDate,
            completed: task.completed,
            repeatRuleExists: task.repeatRule != nil
        )

        return SwipeActionView(
            isRevealed: Binding(
                get: { revealedTaskId == task.id },
                set: { if $0 { revealedTaskId = task.id } else { revealedTaskId = nil } }
            ),
            content: {
                TaskCardView(
                    task: task,
                    repository: repository,
                    onNavigate: {
                        if revealedTaskId == task.id {
                            revealedTaskId = nil
                        } else {
                            selectedTask = TaskSelection(id: task.id)
                        }
                    },
                    isCompleting: pendingCompletionTaskId == task.id,
                    onToggleCompletion: { trigger in
                        if task.completed {
                            // 已完成 → 直接取消完成
                            do {
                                try repository.toggleTaskCompletion(task)
                                HapticManager.medium()
                            } catch {
                                Logger(subsystem: "com.holo.app", category: "TaskListView").error("取消完成失败: \(error.localizedDescription)")
                            }
                        } else if pendingCompletionTaskId == task.id {
                            // 撤回窗口内再点完成圈/反勾子项 → 撤回完成
                            undoCompletion()
                        } else {
                            // 未完成 → 走撤回流程（子任务链触发时带触发子任务快照）
                            handleTaskCompletion(task, trigger: trigger)
                        }
                    },
                    onNavigateToAnniversary: { anniversaryId in
                        DeepLinkState.shared.navigate(to: .anniversaryDetail(anniversaryId: anniversaryId))
                    },
                    onPostpone: canPostpone ? { postponeSelection = TaskSelection(id: task.id) } : nil
                )
            },
            onPostpone: canPostpone ? { postponeSelection = TaskSelection(id: task.id) } : nil,
            onArchive: {
                archiveTask(task)
            },
            onDelete: {
                deleteTask(task)
            }
        )
        .padding(.bottom, 10)
    }

    // MARK: - 撤回 banner

    private var undoBanner: some View {
        Group {
            if HoloTaskMotionRolloutPolicy.isEnabled {
                HoloUndoToast(
                    message: String(localized: "已完成 · \(Int(HoloTaskCompletionCoordinator.confirmDelay)) 秒内可撤回"),
                    onUndo: { undoCompletion() },
                    completedTaskID: completionCoordinator.pending?.taskID
                )
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.bottom, 8)
                .transition(undoBannerTransition)
            } else {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.holoSuccess)
                        Text("任务已完成")
                            .font(.holoBody)
                            .foregroundColor(.holoTextPrimary)
                    }

                    Spacer()

                    Button {
                        undoCompletion()
                    } label: {
                        Text("撤回")
                            .font(.holoBody)
                            .foregroundColor(.holoPrimary)
                            .fontWeight(.semibold)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color.holoCardBackground)
                .cornerRadius(HoloRadius.md)
                .shadow(color: Color.black.opacity(0.1), radius: 8, x: 0, y: 4)
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.bottom, 8)
                .transition(undoBannerTransition)
            }
        }
    }

    // MARK: - 延期（面板 / 批量 / 撤回横幅）

    /// 应用延期：落库 + 弹撤回横幅（5 秒）
    private func applyPostpone(_ task: TodoTask, option: TaskPostponeOption) {
        do {
            let snapshot = try repository.postpone(task: task, to: option)
            HapticManager.medium()
            showPostponeBanner(
                text: String(localized: "已延期到 \(bannerTargetText(option))"),
                snapshots: [snapshot]
            )
        } catch {
            Logger(subsystem: "com.holo.app", category: "TaskListView").error("延期失败: \(error.localizedDescription)")
        }
    }

    /// 过期任务批量推到今天（跳过重复任务）
    private func batchPostponeOverdue() {
        do {
            let snapshots = try repository.postponeOverdueToToday()
            guard !snapshots.isEmpty else { return }
            HapticManager.medium()
            showPostponeBanner(
                text: String(localized: "已将 \(snapshots.count) 个过期任务推到今天"),
                snapshots: snapshots
            )
        } catch {
            Logger(subsystem: "com.holo.app", category: "TaskListView").error("批量延期失败: \(error.localizedDescription)")
        }
    }

    /// 横幅文案的落点：选项小字有实际时间（如「周五 17:00」）时带上，全天只有主词
    private func bannerTargetText(_ option: TaskPostponeOption) -> String {
        option.subLabel.isEmpty ? option.label : "\(option.label) · \(option.subLabel)"
    }

    private func showPostponeBanner(text: String, snapshots: [TaskPostponeSnapshot]) {
        withAnimation(HoloAnimation.snappy) {
            postponeSnapshots = snapshots
            postponeBannerText = text
        }
        postponeBannerDismissTask?.cancel()
        postponeBannerDismissTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(HoloAnimation.snappy) {
                postponeSnapshots = nil
            }
        }
    }

    /// 撤回延期（恢复截止时间与延期计数）
    private func undoPostpone() {
        guard let snapshots = postponeSnapshots else { return }
        postponeBannerDismissTask?.cancel()
        withAnimation(HoloAnimation.snappy) {
            repository.restorePostponed(snapshots)
            postponeSnapshots = nil
        }
        HapticManager.light()
    }

    /// 撤回横幅从底部升起；减少动态效果只淡入淡出
    private var undoBannerTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    /// 延期撤回横幅（与完成撤回横幅同语言：图标 + 文案 + 撤回按钮）
    private var postponeUndoBanner: some View {
        HoloUndoToast(
            message: postponeBannerText,
            onUndo: { undoPostpone() }
        )
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.bottom, 8)
        .transition(undoBannerTransition)
    }

    // MARK: - 数据加载

    /// 处理 Deep Link 跳转
    /// 冷启动由 .onAppear 触发，热启动/后台由 .onChange 触发
    private func handleDeepLink() {
        guard case .taskDetail(let taskId) = deepLinkState.pendingTarget else { return }
        // 延迟确保 fullScreenCover 视图层级完全就绪
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            // 防御性清空：确保 sheet 能重新弹出（避免 @State 残留导致相同值不触发）
            if self.selectedTask != nil {
                self.selectedTask = nil
                DispatchQueue.main.async {
                    self.selectedTask = TaskSelection(id: taskId)
                }
            } else {
                self.selectedTask = TaskSelection(id: taskId)
            }
            self.deepLinkState.pendingTarget = nil
        }
    }

    private func loadTasks() {
        tasks = repository.activeTasks
        loadTodayProgress()
        updateFilteredTasks()
        hasLoadedOnce = true
    }

    private func loadTodayProgress() {
        todayProgress = repository.getTodayTaskProgress()
    }

    // MARK: - 完成任务（带撤回，使用全局撤回状态）

    /// 处理任务完成：启动 3 秒撤回窗口（全局状态，跨界面一致）
    private func handleTaskCompletion(_ task: TodoTask, trigger: (checkItemID: UUID, wasChecked: Bool)? = nil) {
        completionCoordinator.requestCompletion(
            taskID: task.id,
            source: .taskList,
            trigger: trigger,
            in: repository
        )
        HapticManager.taskCompletion()
    }

    /// 撤回任务完成
    private func undoCompletion() {
        withAnimation(HoloAnimation.snappy) {
            completionCoordinator.undo(in: repository)
        }
        HapticManager.light()
    }

    // MARK: - 滑动操作

    /// 归档任务
    private func archiveTask(_ task: TodoTask) {
        do {
            try repository.archiveTask(task)
            withAnimation(HoloAnimation.smooth) {
                revealedTaskId = nil
            }
        } catch {
            Logger(subsystem: "com.holo.app", category: "TaskListView").error("归档任务失败: \(error.localizedDescription)")
        }
    }

    /// 删除任务
    private func deleteTask(_ task: TodoTask) {
        do {
            try repository.deleteTask(task)
            withAnimation(HoloAnimation.smooth) {
                revealedTaskId = nil
            }
        } catch {
            Logger(subsystem: "com.holo.app", category: "TaskListView").error("删除任务失败: \(error.localizedDescription)")
        }
    }

    /// 更新过滤结果（缓存）
    private func updateFilteredTasks() {
        let pendingId = pendingCompletionTaskId
        switch selectedFilter {
        case .all:
            cachedFilteredTasks = tasks
        case .inbox:
            cachedFilteredTasks = tasks.filter { $0.list == nil }
        case .today:
            // 今日视图 = 今天到期 + 未完成的过期任务（拖过来的事也是今天的事）
            cachedFilteredTasks = tasks.filter { $0.isDueToday || $0.isOverdue }
        case .completed:
            cachedFilteredTasks = tasks.filter { $0.completed }
        case .overdue:
            // 撤回窗口期间，把 pending 任务从过期列表中排除（它在视觉上已完成）
            cachedFilteredTasks = tasks.filter { $0.isOverdue && $0.id != pendingId }
        case .list(let listId):
            cachedFilteredTasks = tasks.filter { $0.list?.id == listId }
        }
    }

    // MARK: - 排序偏好

    /// 当前筛选下可选的排序方式（完成时间只在已完成页出现并置顶）
    private var availableSortOptions: [TaskSortOption] {
        if selectedFilter == .completed {
            return [.completed, .due, .priority, .created]
        }
        return [.due, .priority, .created]
    }

    /// 从持久化槽位装填当前筛选的排序偏好（主列表与已完成页各一份）
    private func restoreSortPreference() {
        if selectedFilter == .completed {
            sortOption = TaskSortOption(rawValue: completedSortOptionRaw) ?? .completed
            sortAscending = completedSortAscendingRaw
        } else {
            sortOption = TaskSortOption(rawValue: mainSortOptionRaw) ?? .due
            sortAscending = mainSortAscendingRaw
        }
    }

    /// 应用排序选择：立即持久化到当前上下文对应槽位，并带重排动画
    private func applySort(_ option: TaskSortOption, ascending: Bool) {
        withAnimation(HoloAnimation.paperSettle) {
            sortOption = option
            sortAscending = ascending
        }
        if selectedFilter == .completed {
            completedSortOptionRaw = option.rawValue
            completedSortAscendingRaw = ascending
        } else {
            mainSortOptionRaw = option.rawValue
            mainSortAscendingRaw = ascending
        }
    }

    // MARK: - 空状态

    private var emptyStateView: some View {
        TaskListEmptyState(
            isTodayScope: selectedFilter == .today,
            onAddRequested: onAddRequested,
            showsRestoreHint: ICloudSyncStatusService.shared.isInitialSyncPending
        )
    }

    // MARK: - 已完成任务按周分组

    /// 已完成任务按周分组（用于「已完成」tab）；组内排序统一交给 sortedMembers
    private var completedTasksGroupedByWeek: [(weekStart: Date, title: String, tasks: [TodoTask])] {
        let completedTasks = cachedFilteredTasks.filter { $0.completed }

        let calendar = Calendar.current
        var groups: [Date: [TodoTask]] = [:]

        for task in completedTasks {
            guard let completedAt = task.completedAt else {
                groups[.distantPast, default: []].append(task)
                continue
            }
            let weekStart = calendar.date(
                from: calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: completedAt)
            )!
            groups[weekStart, default: []].append(task)
        }

        let sortedWeeks = groups.keys.sorted(by: >)
        return sortedWeeks.map { weekStart in
            (weekStart: weekStart, title: weekTitle(for: weekStart), tasks: groups[weekStart]!)
        }
    }

    /// 生成周标题
    private func weekTitle(for weekStart: Date) -> String {
        let calendar = Calendar.current
        let now = Date()
        let currentWeekStart = calendar.date(
            from: calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
        )!

        if weekStart == currentWeekStart {
            return String(localized: "本周")
        }

        if let lastWeekStart = calendar.date(byAdding: .weekOfYear, value: -1, to: currentWeekStart),
           weekStart == lastWeekStart {
            return String(localized: "上周")
        }

        let weekEnd = calendar.date(byAdding: .day, value: 6, to: weekStart)!
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return "\(formatter.string(from: weekStart)) - \(formatter.string(from: weekEnd))"
    }

    /// 最近已完成折叠抽屉
    @ViewBuilder
    private func recentlyCompletedSection(_ tasks: [TodoTask]) -> some View {
        let maxCollapsed = 3
        let needsCollapse = tasks.count > maxCollapsed

        VStack(spacing: 0) {
            // 标题栏（可点击折叠/展开）
            Button {
                withAnimation(HoloAnimation.smooth) {
                    isRecentlyCompletedExpanded.toggle()
                }
            } label: {
                HStack {
                    Text("最近已完成")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)

                    Spacer()

                    Text("\(tasks.count)")
                        .font(.holoTinyLabel)
                        .foregroundColor(.holoTextSecondary)

                    if needsCollapse {
                        Image(systemName: isRecentlyCompletedExpanded ? "chevron.up" : "chevron.down")
                            .font(.holoTinyLabel)
                            .foregroundColor(.holoTextSecondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, HoloSpacing.md)

            // 任务列表
            let displayed = isRecentlyCompletedExpanded ? tasks : Array(tasks.prefix(maxCollapsed))
            ForEach(displayed, id: \.id) { task in
                taskRow(task)
            }

            // 展开/收起按钮
            if needsCollapse && !isRecentlyCompletedExpanded {
                Button {
                    withAnimation(HoloAnimation.smooth) {
                        isRecentlyCompletedExpanded = true
                    }
                } label: {
                    Text("还有 \(tasks.count - maxCollapsed) 项")
                        .font(.holoCaption)
                        .foregroundColor(.holoPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, HoloSpacing.sm)
                }
                .buttonStyle(.plain)
            }
        }
        .animation(HoloAnimation.smooth, value: isRecentlyCompletedExpanded)
    }

    /// 判断任务是否在最近一周内完成
    private func isCompletedRecently(_ task: TodoTask) -> Bool {
        guard let completedAt = task.completedAt else { return false }
        return completedAt >= Calendar.current.date(byAdding: .day, value: -7, to: Date())!
    }
}

// MARK: - Task Sort Sheet

/// 排序方式弹层：选项随当前筛选动态增减，即点即生效（不关闭，方便继续调方向）
/// 视觉语言与记账弹层同源：居中标题 + 左关闭/右完成、卡片白底、行间细分隔线
private struct TaskSortSheet: View {
    let availableOptions: [TaskSortOption]
    @Binding var sortOption: TaskSortOption
    @Binding var sortAscending: Bool
    let onPick: (TaskSortOption, Bool) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.sm)
                .padding(.bottom, HoloSpacing.sm)

            Divider()
                .overlay(Color.holoDivider)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(availableOptions) { option in
                        optionRow(option)
                    }

                    directionSection

                    Divider()
                        .overlay(Color.holoDivider)
                        .padding(.top, HoloSpacing.md)

                    resetButton
                }
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.xs)
                .padding(.bottom, HoloSpacing.xl)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // detent 区域整体铺卡片白，杜绝内容不满时露出系统底色的断层
        .background(Color.holoCardBackground)
    }

    /// 顶栏：居中标题 + 左关闭 + 右完成（与记账弹层同构）
    private var topBar: some View {
        ZStack {
            Text("排序方式")
                .font(.holoHeading)
                .foregroundColor(.holoTextPrimary)

            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.holoTextSecondary)
                        .frame(width: 32, height: 32)
                        .background(Color.holoBackground)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Text("完成")
                        .font(.holoBody)
                        .foregroundColor(.holoPrimary)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 44)
    }

    /// 方向切换：文案随维度说人话
    private var directionSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("「\(sortOption.title)」的排列方向")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)

            Picker("", selection: directionBinding) {
                Text(sortOption.directionLabel(ascending: true)).tag(true)
                Text(sortOption.directionLabel(ascending: false)).tag(false)
            }
            .pickerStyle(.segmented)
        }
        .padding(.top, HoloSpacing.md)
    }

    /// 恢复当前上下文的默认排序
    private var resetButton: some View {
        Button {
            let defaultOption = availableOptions.first == TaskSortOption.completed
                ? TaskSortOption.completed
                : TaskSortOption.due
            onPick(defaultOption, defaultOption.defaultAscending)
        } label: {
            Text("恢复默认排序")
                .font(.holoBody)
                .foregroundColor(.holoToolError)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.plain)
    }

    /// 方向切换的 binding：切方向时保持当前排序方式
    private var directionBinding: Binding<Bool> {
        Binding(
            get: { sortAscending },
            set: { ascending in
                onPick(sortOption, ascending)
            }
        )
    }

    @ViewBuilder
    private func optionRow(_ option: TaskSortOption) -> some View {
        let isSelected = sortOption == option

        Button {
            // 换排序方式时方向重置为该维度的直觉默认方向
            onPick(option, option.defaultAscending)
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: option.icon)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(isSelected ? .holoPrimary : .holoTextSecondary)
                        .frame(width: 32, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(isSelected ? Color.holoPrimary.opacity(0.10) : Color.holoBackground)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.title)
                            .font(.holoBody.weight(isSelected ? .semibold : .medium))
                            .foregroundColor(isSelected ? .holoPrimaryDark : .holoTextPrimary)
                        Text(option.subtitle)
                            .font(.holoTinyLabel)
                            .foregroundColor(.holoTextSecondary)
                    }

                    Spacer()

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.holoPrimary)
                    }
                }
                .padding(.vertical, 11)
                .contentShape(Rectangle())

                // 行间细分隔线，与文字左缘对齐
                Rectangle()
                    .fill(Color.holoDivider)
                    .frame(height: 0.5)
                    .padding(.leading, 44)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Section Header View

/// 分组标题视图（已完成 tab 按周分组用）
private struct SectionHeaderView: View {
    let title: String
    let count: Int

    var body: some View {
        HStack {
            Text(title)
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)

            Spacer()

            Text("\(count)")
                .font(.holoTinyLabel)
                .foregroundColor(.holoTextSecondary)
        }
        .padding(.top, HoloSpacing.md)
    }
}

// MARK: - Task Not Found Fallback

/// DeepLink 目标任务未找到时的兜底视图
/// 短暂等待（落库可能稍后完成），仍找不到则自动关闭 sheet，避免用户被困在无返回按钮的页面
private struct TaskNotFoundView: View {
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: HoloSpacing.md) {
            Image(systemName: "trash.slash")
                .font(.system(size: 28))
                .foregroundColor(.holoTextSecondary)
            Text("该任务已被删除")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.holoBackground.ignoresSafeArea())
        .onAppear {
            // 短暂展示「已删除」后自动关闭
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                onDismiss()
            }
        }
    }
}

// MARK: - Preview

#Preview {
    TaskListView(repository: TodoRepository.shared, onBack: {})
}
