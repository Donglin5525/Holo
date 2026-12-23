//
//  TaskExperienceView.swift
//  Holo
//
//  任务首页 V2（多视图方案 §3）：顶部「日历 / 四象限 / 列表」三段切换，
//  同一份范围与任务数据三个观察角度。三视图 ZStack 常驻保活——切换不丢
//  滚动位置与展开态；历史范围（已完成/归档）强制列表，点其他视图切回全部。
//  撤回提示统一：完成走 HoloTaskCompletionCoordinator，移动/计划走
//  TaskPresentationActionCoordinator，同一时间只展示一条。
//

import SwiftUI
import OSLog

struct TaskExperienceView: View {

    let repository: TodoRepository
    let onBack: () -> Void
    /// 外层容器（TasksView）转发的搜索触发
    var searchTrigger: Int = 0
    /// 多视图会话（TasksView @StateObject 持有并注入；模块内往返不销毁）
    @ObservedObject var session: TaskPresentationSession

    @StateObject private var model: TaskExperienceViewModel
    @ObservedObject private var completionCoordinator = HoloTaskCompletionCoordinator.shared
    @ObservedObject private var actionCoordinator = TaskPresentationActionCoordinator.shared

    @Environment(\.holoContentWidth) private var contentWidth
    @Environment(\.holoMotionSurfaceIsActive) private var presentationIsVisible
    private var isWideLayout: Bool {
        HoloAdaptiveLayout.isExpandedWidth(contentWidth)
    }

    fileprivate struct CreationPresentation: Identifiable {
        let id = UUID()
        let context: TaskCreationContext
    }

    @State private var creationPresentation: CreationPresentation?
    @State private var showRulesSheet = false
    @State private var showAddListSheet = false
    @State private var showSearchView = false
    /// 列表 / 时间轴模式点击「待确认 N」时就地弹出的轻处理弹层（不切回四象限）
    @State private var showPendingTasksSheet = false
    /// 待确认侧栏（浮岛与全屏遮罩在主列 overlay 层渲染，见 sidebarOverlay）
    @State private var showsTaskSidebar = false
    /// 懒挂载标记：首帧只挂载当前可见视图模式（日历/四象限/列表），切到其他模式后常驻保活，
    /// 避免首帧同时构造四棵重型视图树阻塞主线程 1–2 秒。
    @State private var mountedModes: Set<TaskViewMode> = []
    @State private var hasMountedSidebar = false
    /// 侧栏/格内长按拖拽的共享状态（板视图上报格 frame，宿主提交落格）
    @StateObject private var taskDragContext = TaskQuadrantDragContext()
    @State private var showNotificationSettings = false
    @State private var showArchiveManagement = false
    @State private var detailSelection: UUID? = nil
    @State private var classificationTarget: TaskRecordSnapshot? = nil
    @State private var dueDateTarget: TaskRecordSnapshot? = nil
    @State private var voiceActionTarget: TaskRecordSnapshot? = nil
    @State private var plannedRangeTarget: TaskRecordSnapshot? = nil
    @State private var deferConfirmTarget: TaskRecordSnapshot? = nil
    @State private var moveSheetTarget: TaskRecordSnapshot? = nil
    /// 外层页面滚动代理（日历进日程首滚用，§5.2-4）
    @State private var pageScrollProxy: ScrollViewProxy? = nil
    /// 范围外新任务提示（提示+查看，用户点才切范围，§7.1）
    @State private var outOfScopeToastID: UUID? = nil
    @State private var pendingCreatedTaskID: UUID? = nil
    @State private var pendingDeleteTask: TaskRecordSnapshot? = nil
    /// Deep Link 状态（任务详情目标由本页消费，纪念日仍归容器）
    @ObservedObject private var deepLinkState = DeepLinkState.shared

    private static let logger = Logger(subsystem: "com.holo.app", category: "TaskExperienceView")

    init(
        repository: TodoRepository,
        onBack: @escaping () -> Void,
        searchTrigger: Int = 0,
        session: TaskPresentationSession
    ) {
        self.repository = repository
        self.onBack = onBack
        self.searchTrigger = searchTrigger
        self.session = session
        _model = StateObject(wrappedValue: TaskExperienceViewModel(repository: repository))
    }

    /// 历史范围强制列表（§3.3）
    private var effectiveViewMode: TaskViewMode {
        model.scope.isHistorical ? .list : session.viewMode
    }

    @ViewBuilder
    private var splitOrFullContent: some View {
        // 宽屏四象限：2×2 板始终保持全宽，点开任务时右侧滑入抽屉式详情层覆盖，不把四象限挤进左栏重新洗牌（DA2-40）
        if effectiveViewMode == .matrix && isWideLayout {
            masterColumn
                .overlay(alignment: .trailing) {
                    if detailSelection != nil {
                        ZStack(alignment: .trailing) {
                            Color.black.opacity(0.18)
                                .ignoresSafeArea()
                                .onTapGesture {
                                    withAnimation(HoloAnimation.snappy) {
                                        detailSelection = nil
                                    }
                                }
                                .accessibilityHidden(true)

                            let drawerWidth = min(460, max(380, (contentWidth ?? 1000) * 0.42))
                            detailPane
                                .frame(width: drawerWidth)
                                .frame(maxHeight: .infinity)
                                .background(Color.holoToolBackground)
                                .overlay(alignment: .leading) {
                                    Rectangle()
                                        .fill(Color.holoToolBorder)
                                        .frame(width: 0.5)
                                }
                                .transition(.move(edge: .trailing))
                        }
                    }
                }
                .animation(HoloAnimation.snappy, value: detailSelection)
        } else if effectiveViewMode == .matrix && detailSelection == nil {
            masterColumn
        } else {
            // 日历是画布型页面：列表栏按「画布」策略放宽（月格铺开），列表 / 时间轴仍用普通列表栏宽
            HoloListDetailSplit(
                masterWidth: { width in
                    effectiveViewMode == .calendar
                        ? HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: width)
                        : HoloLayoutPolicy.masterColumnWidth(forSplitWidth: width)
                }
            ) {
                masterColumn
            } detail: {
                detailPane
            }
        }
    }

    var body: some View {
        bodyContent
        .task(id: presentationIsVisible) {
            guard presentationIsVisible else { return }
            await CoreDataStack.shared.waitUntilReady()
            guard !Task.isCancelled else { return }
            repository.setup()
            model.setPresentationVisible(true)
            model.startPresentation()
            if let taskID = pendingCreatedTaskID {
                pendingCreatedTaskID = nil
                handleCreated(taskID: taskID)
            }
        }
        .onChange(of: presentationIsVisible, initial: true) { _, visible in
            model.setPresentationVisible(visible)
        }
        .onDisappear { model.setPresentationVisible(false) }
        .onReceive(NotificationCenter.default.publisher(for: .taskExperienceOpenDetail)) { notification in
            if let taskID = notification.object as? UUID {
                detailSelection = taskID
            }
        }
        // 外层 FAB 转发：按当前视图组装创建上下文（§7.1——日历预填选中日计划且不预填截止）
        .onReceive(NotificationCenter.default.publisher(for: .taskExperienceRequestCreation)) { _ in
            guard creationPresentation == nil else { return }
            if session.viewMode == .calendar && !model.scope.isHistorical {
                openCreationForSelectedDay()
            } else {
                openCreation()
            }
        }
        // 统一创建回执：按当前视图定位（§7.2）；范围外任务提示+查看
        .onReceive(NotificationCenter.default.publisher(for: .taskExperienceCreated)) { notification in
            guard let taskID = notification.userInfo?["id"] as? UUID else { return }
            guard model.canRefreshPresentation else {
                pendingCreatedTaskID = taskID
                return
            }
            handleCreated(taskID: taskID)
        }
        // 任务深链（通知/来源想法）：新首页接住，不被切换截断（§4.5）
        .onAppear {
            consumeDeepLink()
            if ProcessInfo.processInfo.arguments.contains("-holo-smoke-open-creation") { openCreation() }
        }
        .onChange(of: deepLinkState.pendingTarget) { _, _ in consumeDeepLink() }
        .onChange(of: searchTrigger) { _, _ in showSearchView = true }
        .onChange(of: model.scope) { _, newScope in
            if newScope.isHistorical { session.viewMode = .list }
        }
        .onChange(of: outOfScopeToastID) { _, newValue in
            guard newValue != nil else { return }
            // 提示 6 秒后自动消失（用户也可点「查看」）
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                if outOfScopeToastID == newValue {
                    outOfScopeToastID = nil
                    model.createdOutOfScopeTaskID = nil
                }
            }
        }
    }

    @ViewBuilder
    private var bodyContent: some View {
        #if os(macOS)
        // macOS：子页头在分栏之上整宽一行，切换条位置与分栏宽度无关
        VStack(spacing: 0) {
            macSubHeader
            splitOrFullContent
        }
        #else
        splitOrFullContent
        #endif
    }

    #if os(macOS)
    private var macSubHeader: some View {
        let isMatrix = effectiveViewMode == .matrix
        return TaskMacSubHeader(
            scopeTitle: model.scopeTitle,
            countText: (model.scope.isHistorical || effectiveViewMode == .list) ? nil : "\(model.conservedTotal)",
            pendingCount: effectiveViewMode == .calendar ? 0 : model.unclassifiedCount,
            showsPendingStamp: isMatrix,
            isMatrix: isMatrix,
            activeViewMode: effectiveViewMode,
            onSelectViewMode: { mode in
                viewModeBinding.wrappedValue = mode
            },
            onToggleScope: {
                withAnimation(TaskQuadrantMetrics.sidebarAnimation) {
                    showsTaskSidebar.toggle()
                }
            },
            onTapPending: {
                if isMatrix {
                    withAnimation(TaskQuadrantMetrics.sidebarAnimation) {
                        showsTaskSidebar.toggle()
                    }
                } else {
                    showPendingTasksSheet = true
                }
            },
            scopeMenu: { paperScopeMenuItems }
        )
    }
    #endif

    private var scopeBinding: Binding<TaskExperienceScope> {
        Binding(
            get: { model.scope },
            set: { model.scope = $0 }
        )
    }

    // MARK: - 主列

    private var viewLayersStack: some View {
        ZStack {
            if mountedModes.contains(.list) || effectiveViewMode == .list {
                listLayer
            }
            if mountedModes.contains(.matrix) || effectiveViewMode == .matrix {
                matrixLayer
            }
            if mountedModes.contains(.calendar) || effectiveViewMode == .calendar {
                calendarLayer
            }
        }
        .opacity(model.isLoading ? 0 : 1)
        .animation(HoloAnimation.quick, value: model.isLoading)
        .clipped()
        .onAppear {
            mountedModes.insert(effectiveViewMode)
        }
        .onChange(of: effectiveViewMode) { _, mode in
            mountedModes.insert(mode)
        }
        .onChange(of: showsTaskSidebar) { _, shown in
            if shown { hasMountedSidebar = true }
        }
        .overlay(alignment: .bottom) {
            undoBannerIfVisible
                .animation(HoloAnimation.snappy, value: showsCompletionUndoBanner)
        }
    }

    /// 纸页底（与刊头、四象限格底同色，格缝发丝线下不露异色）；单独成属性，避免 masterColumn 修饰链过长拖垮类型检查
    private var masterColumnStack: some View {
        VStack(spacing: 0) {
            headerView
            if model.loadFailed {
                failBanner
            }
            viewLayersStack
        }
        .background(Color.holoToolBackground)
        .sheet(item: Binding(
            get: { voiceActionTarget.map { ClassificationTarget(snapshot: $0) } },
            set: { voiceActionTarget = $0?.snapshot }
        ), onDismiss: {
            model.reload()
        }) { target in
            TaskVoiceActionSheet(taskID: target.snapshot.id)
        }
        .taskVoiceUndoBanner()
    }

    private var masterColumn: some View {
        masterColumnStack
        // 待确认侧栏浮层盖全屏（含顶栏；原型 inset:0 遮罩），首次打开时懒挂载
        .overlay {
            sidebarOverlay
        }
        .onChange(of: session.viewMode) { _, _ in closeTaskSidebarIfNeeded() }
        .onChange(of: model.scope) { _, _ in closeTaskSidebarIfNeeded() }
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding, onDismiss: { model.reload() }) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        // 删除确认（普通任务走系统确认框，重复任务走底锚定二选一）收进一个调用点：
        // 宿主 body 贴着类型检查与限重两条红线，不再往里内联修饰符与闭包
        .taskListDeleteConfirmation(pending: $pendingDeleteTask, onSkipOccurrence: repeatDeleteSkipAction, onEndRepeat: repeatDeleteEndAction)
        #else
        .sheet(isPresented: $showAddListSheet) {
            AddListSheet(repository: repository, folder: nil)
        }
        .sheet(item: $creationPresentation) { presentation in
            // 创建回执走 .taskExperienceCreated 统一通知（含底部+/统计页入口）
            TaskCreationSheet(repository: repository, context: presentation.context)
        }
        .sheet(isPresented: $showRulesSheet) {
            TaskQuadrantRulesSheet()
        }
        .sheet(isPresented: $showPendingTasksSheet) {
            TaskPaperPendingSheet(
                members: model.unclassifiedMembers,
                showsScheduleAction: effectiveViewMode == .calendar,
                now: model.now,
                calendar: model.calendar,
                onClassify: { member in
                    showPendingTasksSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        classificationTarget = member
                    }
                },
                onSchedule: effectiveViewMode == .calendar ? { member in
                    showPendingTasksSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        plannedRangeTarget = member
                    }
                } : nil,
                onOpenDetail: { member in
                    showPendingTasksSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        detailSelection = member.id
                    }
                },
                onClose: { showPendingTasksSheet = false }
            )
        }
        // 删除确认（普通任务走系统确认框，重复任务走底锚定二选一）收进一个调用点：
        // 宿主 body 贴着类型检查与限重两条红线，不再往里内联修饰符与闭包
        .taskListDeleteConfirmation(pending: $pendingDeleteTask, onSkipOccurrence: repeatDeleteSkipAction, onEndRepeat: repeatDeleteEndAction)
        .sheet(item: Binding(
            get: { classificationTarget.map { ClassificationTarget(snapshot: $0) } },
            set: { classificationTarget = $0?.snapshot }
        )) { target in
            TaskClassificationSheet(
                initialImportance: target.snapshot.importance,
                initialUrgencyMode: target.snapshot.urgencyMode,
                contextEffectiveDue: target.snapshot.effectiveDue(calendar: model.calendar)
            ) { importance, urgencyMode in
                model.applyClassification(
                    taskID: target.snapshot.id,
                    importance: importance,
                    urgencyMode: urgencyMode
                )
            }
        }
        .sheet(item: Binding(
            get: { dueDateTarget.map { ClassificationTarget(snapshot: $0) } },
            set: { dueDateTarget = $0?.snapshot }
        )) { target in
            TaskDueQuickEditSheet(
                repository: repository,
                snapshot: target.snapshot
            ) {
                dueDateTarget = nil
                model.reload()
            }
        }
        .sheet(item: Binding(
            get: { plannedRangeTarget.map { ClassificationTarget(snapshot: $0) } },
            set: { plannedRangeTarget = $0?.snapshot }
        )) { target in
            TaskPlannedRangeQuickSheet(
                repository: repository,
                snapshot: target.snapshot,
                defaultDay: session.viewMode == .calendar ? session.selectedDay : nil,
                onApplied: { plannedDay in
                    // 成功后选中新的计划日，月标题同步（§5.4）
                    if let plannedDay {
                        session.revealDay(plannedDay)
                    }
                    model.reload()
                }
            )
        }
        .sheet(item: Binding(
            get: { moveSheetTarget.map { ClassificationTarget(snapshot: $0) } },
            set: { moveSheetTarget = $0?.snapshot }
        )) { target in
            TaskQuadrantMoveSheet(
                snapshot: target.snapshot,
                repository: repository,
                now: model.now,
                calendar: model.calendar
            )
        }
        .fullScreenCover(isPresented: $showSearchView) {
            TaskExperienceSearchView(model: model)
                .holoContentColumn()
        }
        .sheet(isPresented: $showNotificationSettings) {
            NotificationSettingsView()
        }
        .sheet(isPresented: $showArchiveManagement) {
            ArchiveManagementView(repository: repository)
        }
        .sheet(item: Binding(
            get: isWideLayout ? { nil } : { detailSelection },
            set: { detailSelection = $0 }
        ), onDismiss: { model.reload() }) { taskID in
            if let task = repository.findTask(by: taskID) {
                TaskDetailView(task: task, repository: repository)
            } else {
                Text("该任务已被删除")
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)
                    .padding()
            }
        }
        #endif
        .alert(
            String(localized: "放下今日安排"),
            isPresented: Binding(
                get: { deferConfirmTarget != nil },
                set: { if !$0 { deferConfirmTarget = nil } }
            )
        ) {
            Button(String(localized: "继续放下"), role: .destructive) {
                if let target = deferConfirmTarget {
                    performDefer(target, acknowledge: true)
                }
                deferConfirmTarget = nil
            }
            Button(String(localized: "取消"), role: .cancel) {
                deferConfirmTarget = nil
            }
        } message: {
            Text("这项任务今天到期或已逾期。放下后它仍在任务列表和逾期提醒里，确定放下吗？")
        }
    }

    // MARK: - 三视图层（ZStack 常驻保状态：滚动/展开/日期切换不丢，V02）

    @ViewBuilder
    private var listLayer: some View {
        Group {
            if TaskPaperFlag.isEnabled {
                TaskPaperListLayer(
                    model: model,
                    repository: repository,
                    actions: rowActions,
                    onCreateTask: { openCreation() },
                    onScrollProxyReady: { pageScrollProxy = $0 }
                )
            } else {
                ScrollView {
                    ScrollViewReader { proxy in
                        LazyVStack(spacing: 0) {
                            if model.scope.isHistorical {
                                historicalContent
                            } else {
                                listContent
                            }
                        }
                        .padding(.horizontal, HoloSpacing.page)
                        .padding(.top, HoloSpacing.xs)
                        .padding(.bottom, 100)
                        .onAppear { pageScrollProxy = proxy }
                        .onChange(of: model.locateTaskID) { _, newValue in
                            guard let id = newValue else { return }
                            withAnimation(HoloAnimation.smooth) {
                                proxy.scrollTo("task-\(id.uuidString)", anchor: .center)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                                if model.locateTaskID == id {
                                    model.locateTaskID = nil
                                }
                            }
                        }
                    }
                }
            }
        }
        .opacity(effectiveViewMode == .list ? 1 : 0)
        .allowsHitTesting(effectiveViewMode == .list)
        .accessibilityHidden(effectiveViewMode != .list)
    }

    private var matrixLayer: some View {
        // 四格全屏化（2026-11-05 原型）：格内各自滚动，矩阵层不再外包竖向滚动
        TaskQuadrantBoardView(
            model: model,
            dragContext: taskDragContext,
            repository: repository,
            onOpenDetail: { detailSelection = $0 },
            onCreateInQuadrant: { openCreation(forQuadrant: $0) },
            onOpenSidebar: { withAnimation(TaskQuadrantMetrics.sidebarAnimation) { showsTaskSidebar = true } }
        )
        .opacity(effectiveViewMode == .matrix ? 1 : 0)
        .allowsHitTesting(effectiveViewMode == .matrix)
        .accessibilityHidden(effectiveViewMode != .matrix)
    }

    /// 待确认侧栏浮层：全屏遮罩连顶栏一起盖住（原型 inset:0）；
    /// 首次打开时懒挂载，之后常驻保活（避免首帧同时构造第四棵重型视图树）
    @ViewBuilder
    private var sidebarOverlay: some View {
        if showsTaskSidebar || hasMountedSidebar {
            TaskQuadrantSidebarOverlay(
                model: model,
                dragContext: taskDragContext,
                repository: repository,
                showsSidebar: showsTaskSidebar,
                onOpenDetail: { detailSelection = $0 },
                onClose: {
                    taskDragContext.clearHover()
                    taskDragContext.endDrag()
                    withAnimation(TaskQuadrantMetrics.sidebarAnimation) {
                        showsTaskSidebar = false
                    }
                }
            )
        }
    }

    private var calendarLayer: some View {
        TaskCalendarView(
            model: model,
            session: session,
            repository: repository,
            actions: rowActions,
            onOpenDetail: { detailSelection = $0 },
            onCreateForSelectedDay: { openCreationForSelectedDay() },
            onCreateAtHour: { hour in openCreationAtHour(hour) },
            scrollProxy: pageScrollProxy
        )
        .opacity(effectiveViewMode == .calendar ? 1 : 0)
        .allowsHitTesting(effectiveViewMode == .calendar)
        .accessibilityHidden(effectiveViewMode != .calendar)
    }

    // MARK: - 头部（返回 + 标题 + 搜索/更多 + 三段切换 + 范围）

    private var headerTitle: String {
        if effectiveViewMode == .matrix {
            return String(localized: "任务")
        }
        if effectiveViewMode == .calendar {
            return TaskCalendarHeaderHelper.masthead(
                mode: session.calendarMode,
                day: session.selectedDay,
                isToday: session.isTodaySelected,
                isCurrentWeek: session.isCurrentWeekSelected,
                calendar: model.calendar
            ).title
        }
        if effectiveViewMode == .list && TaskPaperFlag.isEnabled && model.scope == .todayDue {
            return String(localized: "今天")
        }
        return model.scopeTitle
    }

    private var headerView: some View {
        // 2026-11-30 风格统一：刊头式大标题（日期小字 + 衬线标题 + 细线）。
        // 四象限沿用左侧栏按钮与浮岛侧栏；列表走标题原生下拉菜单；
        // 日历保持同一刊头骨架，右侧嵌入零胶囊「日 周 月」。
        let isMatrix = effectiveViewMode == .matrix
        let isCalendar = effectiveViewMode == .calendar
        let cfg = TaskCalendarHeaderHelper.config(isCalendar: isCalendar, session: session, repository: repository, calendar: model.calendar)
        return TaskExperienceHeader(
            title: headerTitle,
            showsTitleChevron: !isMatrix && !isCalendar,
            showsSidebarButton: isMatrix,
            usesNativeScopeMenu: !isMatrix && !isCalendar,
            scopeLabel: isMatrix ? model.scopeTitle : nil,
            countText: isCalendar ? nil : headerCountText,
            pendingCount: isCalendar ? 0 : model.unclassifiedCount,
            showsPendingStamp: isMatrix,
            trailingHint: nil,
            activeViewMode: effectiveViewMode,
            onSelectViewMode: { mode in viewModeBinding.wrappedValue = mode },
            customKicker: cfg.kicker,
            onStepBackward: cfg.onStepBackward,
            onStepForward: cfg.onStepForward,
            activeCalendarMode: cfg.activeMode,
            onSelectCalendarMode: cfg.onSelectMode,
            showsBackToToday: cfg.showsBackToToday,
            onGoToday: cfg.onGoToday,
            calendarFilterLabel: cfg.filterLabel,
            onClearCalendarFilter: cfg.onClearFilter,
            accessibilityScopeTitle: model.scopeTitle,
            onBack: onBack,
            onToggleScope: {
                withAnimation(TaskQuadrantMetrics.sidebarAnimation) {
                    showsTaskSidebar.toggle()
                }
            },
            onTapPending: {
                if isMatrix {
                    withAnimation(TaskQuadrantMetrics.sidebarAnimation) {
                        showsTaskSidebar.toggle()
                    }
                } else {
                    // 列表 / 时间轴保持在当前视图，就地弹层处理待确认任务，绝不切回四象限
                    showPendingTasksSheet = true
                }
            },
            trailing: {
                // macOS：注入统一纸本顶栏右侧，使用纯暖墨图标风格
                #if os(macOS)
                HoloMacHeaderIconButton(
                    systemName: "magnifyingglass",
                    title: String(localized: "搜索任务 (⌘F)"),
                    accessibilityId: "tasks.search"
                ) {
                    showSearchView = true
                }
                moreMenu
                #else
                HStack(spacing: HoloSpacing.xs) {
                    HoloIconButton(systemName: "magnifyingglass", title: "搜索任务", showsSurface: true) {
                        showSearchView = true
                    }
                    moreMenu
                }
                #endif
            },
            scopeMenu: {
                paperScopeMenuItems
            }
        )
    }

    /// 列表 / 时间轴模式的原生下拉维度切换菜单（告别不自然的四象限侧栏卡片）
    @ViewBuilder
    private var paperScopeMenuItems: some View {
        Section {
            scopeMenuItem(.todayDue, title: String(localized: "今天"))
            scopeMenuItem(.allUncompleted, title: String(localized: "全部未完成"))
            scopeMenuItem(.overdue, title: String(localized: "已过期"))
            scopeMenuItem(.inbox, title: String(localized: "收件箱"))
        }

        let lists = repository.allActiveLists().renderable
        if !lists.isEmpty {
            Section(String(localized: "清单")) {
                ForEach(lists, id: \.id) { list in
                    scopeMenuItem(.list(list.id), title: list.name)
                }
            }
        }

        Section {
            scopeMenuItem(.completed, title: String(localized: "已完成"))
            scopeMenuItem(.archived, title: String(localized: "归档"))
        }

        if !model.scope.isHistorical && model.unclassifiedCount > 0 {
            Section {
                Button { HapticManager.selection(); showPendingTasksSheet = true } label: {
                    Label(String(localized: "未分象限（\(model.unclassifiedCount)）"), systemImage: "square.grid.2x2")
                }.accessibilityIdentifier("tasks.scopeMenu.unclassified")
            }
        }

        Section {
            Button {
                showAddListSheet = true
            } label: {
                Label(String(localized: "新建清单"), systemImage: "folder.badge.plus")
            }
        }
    }

    private func scopeMenuItem(_ target: TaskExperienceScope, title: String) -> some View {
        Button {
            HapticManager.selection()
            model.scope = target
        } label: {
            if model.scope == target {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    /// 范围行计数：四象限紧跟范围名写数字；列表页下方已有衬线结论句，不重复计数
    private var headerCountText: String? {
        guard !model.scope.isHistorical else { return nil }
        if effectiveViewMode == .matrix {
            return "\(model.conservedTotal)"
        }
        if effectiveViewMode == .list && TaskPaperFlag.isEnabled {
            return nil
        }
        return String(localized: "共 \(model.conservedTotal) 件")
    }

    /// 切走四象限视图或换范围时收起待确认侧栏（浮岛属于矩阵页）
    private func closeTaskSidebarIfNeeded() {
        guard showsTaskSidebar, session.viewMode != .matrix || model.scope.isHistorical else { return }
        withAnimation(TaskQuadrantMetrics.sidebarAnimation) {
            showsTaskSidebar = false
        }
    }

    // MARK: - 「···」菜单（2026-11-05 顶栏减负：三视图切换与象限规则收进此处）

    private var moreMenu: some View {
        Menu {
            // inline Picker：行左对齐 + 行首勾，与其余菜单项（图标+左对齐）版式一致
            Picker(String(localized: "查看方式"), selection: viewModeBinding) {
                ForEach(TaskViewMode.allCases) { mode in
                    Text(mode.displayTitle).tag(mode)
                }
            }
            .pickerStyle(.inline)
            Button {
                showRulesSheet = true
            } label: {
                Label(String(localized: "象限规则"), systemImage: "square.grid.2x2")
            }
            Button {
                showAddListSheet = true
            } label: {
                Label(String(localized: "新建清单"), systemImage: "folder.badge.plus")
            }
            if session.viewMode == .calendar && !model.scope.isHistorical {
                TaskCalendarFilterMenu(repository: repository, session: session)

                Toggle(String(localized: "显示已完成"), isOn: Binding(
                    get: { session.calendarShowsCompleted },
                    set: { session.calendarShowsCompleted = $0 }
                ))
            }
            Button {
                showNotificationSettings = true
            } label: {
                Label(String(localized: "提醒设置"), systemImage: "bell")
            }
            Button {
                showArchiveManagement = true
            } label: {
                Label(String(localized: "归档管理"), systemImage: "archivebox")
            }
            // 开发验收开关（§15.1）：误触会把整个模块切回旧版 UI，只留给 Debug 包
            #if DEBUG
            Toggle(String(localized: "新版任务体验"), isOn: v2ToggleBinding)
            #endif
        } label: {
            #if os(macOS)
            Image(systemName: "ellipsis")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .accessibilityLabel(String(localized: "更多"))
            #else
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
                .frame(width: HoloPageHeaderMetrics.backDiameter, height: HoloPageHeaderMetrics.backDiameter)
                .background(Color.holoToolSurface, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            #endif
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .holoHover()
        #endif
    }

    /// 菜单内切换三视图：历史范围切走时显式切回全部未完成并提示（§3.3）
    private var viewModeBinding: Binding<TaskViewMode> {
        Binding(
            get: { effectiveViewMode },
            set: { mode in
                guard effectiveViewMode != mode else { return }
                HapticManager.selection()
                if model.scope.isHistorical {
                    model.scope = .allUncompleted
                    HoloToastCenter.shared.show(String(localized: "已切回全部未完成"), type: .info)
                }
                withAnimation(HoloAnimation.quick) {
                    session.viewMode = mode
                }
            }
        )
    }

    /// 开发验收开关（§15.1）：关闭只切回旧 UI，不动数据与模型
    private var v2ToggleBinding: Binding<Bool> {
        Binding(
            get: { UserDefaults.standard.object(forKey: "taskExperienceV2Enabled") as? Bool ?? true },
            set: { UserDefaults.standard.set($0, forKey: "taskExperienceV2Enabled") }
        )
    }

    private var failBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 13))
                .foregroundColor(.holoToolError)
            Text("更新失败，以下为上次数据")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
            Spacer()
            Button(String(localized: "重试")) {
                model.reload()
            }
            .font(.holoCaption)
            .foregroundColor(.holoPrimary)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.vertical, 6)
        .background(Color.holoError.opacity(0.08))
    }

    // MARK: - 列表内容：清单分组（§3.4）

    private var listContent: some View {
        VStack(spacing: 0) {
            if model.isLoading {
                loadingView
            } else if model.listGroups.isEmpty {
                // 按展示行判断：最后一条任务划掉的 3 秒内仍留在原位，划完再切空态
                emptyStateView
            } else {
                Text("按清单查看任务，包含未安排与未分象限的任务。")
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, HoloSpacing.xs)

                ForEach(model.listGroups) { group in
                    if !omitsGroupHeader {
                        listGroupHeader(group)
                    }
                    rowsContainer(group.members)
                }
            }
        }
    }

    /// 指定清单/收件箱范围省略与范围名重复的组标题（§3.4）
    private var omitsGroupHeader: Bool {
        switch model.scope {
        case .list, .inbox: return true
        default: return false
        }
    }

    /// 分组头（纸页化）：11pt 字距小标题 + 计数，下方一条强发丝线
    private func listGroupHeader(_ group: TaskExperienceViewModel.TaskListGroup) -> some View {
        // 计数不含正在划掉的那条（行留在原位划完再移出，数字先减）
        let count = group.members.filter { !model.isCompletionInFlight($0.id) }.count
        return VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: "\(group.title) · \(count)")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.6)
                .monospacedDigit()
                .foregroundColor(.holoToolTextSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle()
                .fill(Color.holoToolText.opacity(0.22))
                .frame(height: 0.5)
                .accessibilityHidden(true)
        }
        .padding(.top, HoloSpacing.md)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// 行组容器（纸页化）：无底色无卡片，行间 0.5pt 通栏发丝线
    private func rowsContainer(_ members: [TaskRecordSnapshot], isHistory: Bool = false) -> some View {
        VStack(spacing: 0) {
            ForEach(members) { member in
                row(member, isHistoryRow: isHistory)
                if member.id != members.last?.id {
                    HoloHairlineDivider()
                }
            }
        }
        // 划完线落库后行淡出收起，不是整行瞬间消失
        .animation(reduceMotion ? nil : HoloAnimation.smooth, value: members.map(\.id))
        .padding(.bottom, HoloSpacing.sm)
    }

    // MARK: - 历史范围内容（已完成/归档连续列表，§3.4 末段）

    private var historicalContent: some View {
        let members = model.historicalMembers
        return Group {
            if members.isEmpty {
                emptyStateView
            } else {
                rowsContainer(members, isHistory: true)
            }
        }
    }

    // MARK: - 行与动作句柄

    /// 行动作句柄：列表/日历明细/各弹层共用同一套（§3.1 三视图共用操作）
    private var rowActions: TaskRowActionHandlers {
        TaskRowActionHandlers(
            onToggleCompletion: { member in toggleCompletion(member) },
            onOpenDetail: { member in detailSelection = member.id },
            onClassify: { member in classificationTarget = member },
            onChangeDue: { member in dueDateTarget = member },
            onPlanRange: { member in plannedRangeTarget = member },
            onToggleToday: { member in toggleToday(member) },
            onArchive: { member in archiveTask(member) },
            onDelete: { member in pendingDeleteTask = member },
            onToggleCheckItem: { member, snapshot in toggleCheckItem(member: member, snapshot: snapshot) },
            onAddCheckItem: { member, title in addCheckItem(member: member, title: title) },
            onVoiceAction: { member in
                HapticManager.light()
                voiceActionTarget = member
            }
        )
    }

    private func row(
        _ member: TaskRecordSnapshot,
        isHistoryRow: Bool = false
    ) -> some View {
        TaskExperienceRow(
            member: member,
            calendar: model.calendar,
            now: model.now,
            isCompleting: model.isCompletionInFlight(member.id),
            isCompleted: member.completed,
            isHistoryRow: isHistoryRow,
            isInTodayPlan: model.todayEntryIDs.contains(member.id),
            horizontalInset: 0,
            onToggleCompletion: { toggleCompletion(member) },
            onOpenDetail: { detailSelection = member.id },
            onClassify: { classificationTarget = member },
            onChangeDue: { dueDateTarget = member },
            onPlanRange: { plannedRangeTarget = member },
            onToggleToday: { toggleToday(member) },
            onArchive: { archiveTask(member) },
            onDelete: { pendingDeleteTask = member },
            onToggleCheckItem: { toggleCheckItem(member: member, snapshot: $0) },
            onAddCheckItem: { addCheckItem(member: member, title: $0) },
            onVoiceAction: {
                HapticManager.light()
                voiceActionTarget = member
            }
        )
        .id("task-\(member.id.uuidString)")
    }

    /// 完成/撤回（三视图共用协调器，§8）
    private func toggleCompletion(_ member: TaskRecordSnapshot) {
        if member.completed {
            reopenTask(member)
        } else if model.pendingCompletionTaskID == member.id {
            completionCoordinator.undo(in: repository)
            HapticManager.light()
        } else {
            completionCoordinator.requestCompletion(
                taskID: member.id, source: .taskList, in: repository
            )
            HapticManager.taskCompletion()
        }
    }

    /// 卡上勾子任务：经仓储切状态（勾掉即清等待态），通知链路刷新列表
    private func toggleCheckItem(member: TaskRecordSnapshot, snapshot: CheckItemSnapshot) {
        guard let task = repository.findTask(by: member.id),
              let item = (task.checkItems?.allObjects as? [CheckItem])?.first(where: { $0.id == snapshot.id })
        else { return }
        do {
            try repository.toggleCheckItem(item)
            HapticManager.light()
        } catch {
            Self.logger.error("列表勾选子任务失败：\(error.localizedDescription)")
            HoloToastCenter.shared.show(String(localized: "步骤状态未保存，请重试。"), type: .error)
        }
    }

    /// 展开态「加一步」：行内输入回车落库
    private func addCheckItem(member: TaskRecordSnapshot, title: String) -> Bool {
        guard let task = repository.findTask(by: member.id) else { return false }
        do {
            let order = Int16(task.checkItems?.count ?? 0)
            try repository.addCheckItem(title: title, to: task, order: order)
            return true
        } catch {
            Self.logger.error("列表加一步失败：\(error.localizedDescription)")
            return false
        }
    }

    // MARK: - 撤回/操作提示（同一时间一条，§8）

    /// 键盘高度（真机实报：展开态输「加一步」时完成任务的撤回 toast 被键盘盖住）
    @State private var keyboardHeight: CGFloat = 0

    /// 系统「减弱动态效果」：行移出不做过渡
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 完成横条只在完成由本页（列表/四象限视图）发起时展示；跨页来源由发起页自己出横条
    /// （2026-11-05 真机回归：四象限勾选完成一度无撤回提示——source 门闸漏了 taskMatrix）
    private var showsCompletionUndoBanner: Bool {
        guard let source = completionCoordinator.pending?.source else { return false }
        return model.pendingCompletionTaskID != nil
            && (source == .taskList || source == .taskMatrix)
    }

    @ViewBuilder
    private var undoBannerIfVisible: some View {
        // 完成横条只展示本页发起的完成：pending 是跨页共享的单一状态，
        // 不按 source 过滤会同一次完成在首页/详情各弹一条。
        if showsCompletionUndoBanner {
            HoloUndoToast(
                message: String(localized: "已完成 · \(Int(HoloTaskCompletionCoordinator.confirmDelay)) 秒内可撤回"),
                onUndo: {
                    completionCoordinator.undo(in: repository)
                    HapticManager.light()
                },
                completedTaskID: completionCoordinator.pending?.taskID
            )
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.bottom, 80 + keyboardHeight)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            #if canImport(UIKit)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
                withAnimation(HoloAnimation.quick) {
                    keyboardHeight = end.minY >= holoScreenHeight() - 1 ? 0 : end.height
                }
            }
            #endif
        } else if let undoable = actionCoordinator.undoable {
            HoloUndoToast(
                message: undoable.message,
                onUndo: {
                    actionCoordinator.undoCurrent(repository: repository)
                    HapticManager.light()
                }
            )
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.bottom, 80)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let failure = actionCoordinator.failureMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 13))
                    .foregroundColor(.holoToolError)
                Text(failure)
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)
                Spacer()
                Button {
                    actionCoordinator.dismissPrompt()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.holoTextPlaceholder)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, 9)
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
            .shadow(color: HoloShadow.card, radius: 8, x: 0, y: 3)
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.bottom, 80)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if outOfScopeToastID != nil {
            // 范围外新任务：提示 + 查看（用户点才切范围，§7.1）
            HStack(spacing: 8) {
                Text("已新增，当前范围不包含此任务")
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)
                Spacer()
                Button(String(localized: "查看")) {
                    model.revealOutOfScopeTask()
                    outOfScopeToastID = nil
                }
                .font(.holoCaption.weight(.semibold))
                .foregroundColor(.holoPrimary)
            }
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, 9)
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
            .shadow(color: HoloShadow.card, radius: 8, x: 0, y: 3)
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.bottom, 80)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - 空态/加载态

    private var loadingView: some View {
        VStack(spacing: HoloSpacing.md) {
            ProgressView()
            Text("正在读取任务…")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private var emptyStateView: some View {
        // 一句话留白（审美七项 P5）：不放图标、不放描边胶囊；本页已有橙色主行动，链接退为墨色
        HoloQuietEmptyState(
            line: "今天还是\n一张白纸。",
            byline: "— 想做点什么，就写下来",
            actionTitle: "写第一件事",
            actionStyle: .ink,
            action: { openCreation() },
            actionIdentifier: "taskEmptyCtaV2"
        )
    }

    // MARK: - 详情右栏（宽屏）

    @ViewBuilder
    private var detailPane: some View {
        if let taskID = detailSelection, let task = repository.findTask(by: taskID) {
            TaskDetailView(task: task, repository: repository, onBack: { detailSelection = nil })
                .id(taskID)
        } else {
            HoloPaneEmptyState(
                title: "还没有打开的任务",
                message: {
                    #if os(macOS)
                    return "在左侧选择一条任务，详情和编辑在这里展开。"
                    #else
                    return "左侧轻点一条，详情和编辑在这里展开。"
                    #endif
                }(),
                actionTitle: "新建任务",
                actionShortcut: "⌘N",
                action: { HoloShortcutBus.shared.post(.newItemAtCurrentModule) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.holoBackground)
        }
    }

    // MARK: - 创建上下文（§7.1 表）

    private func openCreation(
        forQuadrant quadrant: TaskQuadrant? = nil,
        plannedStart: Date? = nil,
        plannedEnd: Date? = nil
    ) {
        var context = TaskCreationContext()
        if let quadrant = quadrant {
            // 象限新增：预填该象限两轴（新建弹层只有 重要/不重要 + 紧急/不紧急 两档，§7.1）
            context.importance = quadrantImportance(quadrant)
            context.urgencyMode = quadrantUrgencyMode(quadrant)
            context.sourceQuadrant = quadrant
        }
        switch model.scope {
        case .list(let listID):
            context.listID = listID
        case .todayDue:
            // 日历视图不预填截止（即使范围今天到期，§7.1）
            if session.viewMode != .calendar {
                context.dueDate = TaskAnalyticsPeriod.makeCalendar().startOfDay(for: Date())
                context.dueIsAllDay = true
            }
        default:
            break
        }
        context.plannedStart = plannedStart
        context.plannedEnd = plannedEnd
        creationPresentation = CreationPresentation(context: context)
    }

    /// 日历选中日新增：计划=当天默认规则（其他日 09:00–10:00）；不预填截止
    private func openCreationForSelectedDay() {
        let range = TaskPlannedTimeDefaults.defaultRange(
            on: session.selectedDay, from: model.now, calendar: model.calendar
        )
        openCreation(plannedStart: range.start, plannedEnd: range.end)
    }

    /// 日程空白整点：该点至后一小时（23 点至 23:59），不跨日（§5.2-10）
    private func openCreationAtHour(_ hour: Int) {
        let range = TaskPlannedTimeDefaults.hourSlot(day: session.selectedDay, hour: hour, calendar: model.calendar)
        openCreation(plannedStart: range.start, plannedEnd: range.end)
    }

    /// 象限内新建的两轴预填（2026-11-05 新建弹层只有 重要/不重要、紧急/不紧急 两档）
    private func quadrantImportance(_ quadrant: TaskQuadrant) -> TaskImportance {
        switch quadrant {
        case .doFirst, .scheduleTime: return .p1
        case .batchHandle, .reviewLater: return .p3
        case .unclassified: return .unknown
        }
    }

    private func quadrantUrgencyMode(_ quadrant: TaskQuadrant) -> TaskUrgencyMode {
        switch quadrant {
        case .doFirst, .batchHandle: return .p1
        case .scheduleTime, .reviewLater: return .p3
        case .unclassified: return .unknown
        }
    }

    // MARK: - 范围与创建回执

    /// 统一创建回执（§7.2）：日历定位计划日；列表按清单定位；
    /// 范围外任务提示+查看；矩阵快照刷新即达
    private func handleCreated(taskID: UUID) {
        model.handleCreated(taskID: taskID, quadrant: .unclassified)
        if model.createdOutOfScopeTaskID == taskID {
            outOfScopeToastID = taskID
            return
        }
        switch session.viewMode {
        case .calendar:
            // 有计划定位计划日；无计划有截止定位截止日；都无提示已加入待安排（§7.2）
            let snapshot = model.snapshots.first { $0.id == taskID }
            if let plannedDay = snapshot.flatMap({ TaskCalendarProjection.plannedDay(of: $0, calendar: model.calendar) }) {
                session.revealDay(plannedDay)
            } else if let dueDay = snapshot.flatMap({ TaskCalendarProjection.dueDay(of: $0, calendar: model.calendar) }) {
                session.revealDay(dueDay)
            } else {
                HoloToastCenter.shared.show(String(localized: "已新增任务，已加入待安排"), type: .success)
            }
        case .list, .matrix:
            break // locateTaskID 已定位（矩阵四格常显，快照刷新即达）
        }
    }

    /// 任务详情深链：延迟半拍等 fullScreenCover 层级就绪（与旧首页同法）
    private func consumeDeepLink() {
        guard case .taskDetail(let taskID) = deepLinkState.pendingTarget else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            detailSelection = taskID
            self.deepLinkState.pendingTarget = nil
        }
    }

    private func reopenTask(_ member: TaskRecordSnapshot) {
        guard let task = repository.findTask(by: member.id) else { return }
        do {
            try repository.uncompleteTask(task)
        } catch {
            Self.logger.error("重新打开失败: \(error.localizedDescription)")
        }
    }

    private func archiveTask(_ member: TaskRecordSnapshot) {
        guard let task = repository.findTask(by: member.id) else { return }
        do {
            try repository.archiveTask(task)
            HapticManager.medium()
        } catch {
            Self.logger.error("归档失败: \(error.localizedDescription)")
        }
    }

    // MARK: - 今日安排（§6.4：加入/放下走 HoloTodayPlanService，不改截止）

    private func toggleToday(_ member: TaskRecordSnapshot) {
        Task { @MainActor in
            let scope = HoloTodayDayScope.current()
            let heads = KanbanTaskSection.currentTodayPlanHeadIDs(scope: scope)
            do {
                if isTaskInTodayPlan(member.id, scope: scope) {
                    // 放下：今天到期/逾期需行内确认（沿用既有截止约束确认语义）
                    if HoloTodayReliefPolicy.needsDeadlineAcknowledgement(
                        dueDate: member.dueDate, isAllDay: member.isAllDay, scope: scope
                    ) {
                        deferConfirmTarget = member
                        return
                    }
                    performDefer(member, acknowledge: false)
                } else {
                    _ = try await HoloTodayPlanService.shared.addTask(
                        taskID: member.id,
                        goal: .taskResult,
                        scope: scope,
                        expectedHeads: heads,
                        operationID: UUID().uuidString
                    )
                    HapticManager.light()
                }
            } catch {
                Self.logger.error("今日安排调整失败: \(error.localizedDescription)")
            }
        }
    }

    private func performDefer(_ member: TaskRecordSnapshot, acknowledge: Bool) {
        Task { @MainActor in
            let scope = HoloTodayDayScope.current()
            let heads = KanbanTaskSection.currentTodayPlanHeadIDs(scope: scope)
            let acknowledgement: HoloTodayDeadlineAcknowledgement?
            if acknowledge,
               let fingerprint = HoloTodayReliefPolicy.deadlineFingerprint(
                   dueDate: member.dueDate, isAllDay: member.isAllDay
               ) {
                acknowledgement = HoloTodayDeadlineAcknowledgement(
                    taskID: member.id, deadlineFingerprint: fingerprint
                )
            } else {
                acknowledgement = nil
            }
            do {
                _ = try await HoloTodayPlanService.shared.deferTask(
                    taskID: member.id,
                    acknowledgement: acknowledgement,
                    scope: scope,
                    expectedHeads: heads,
                    operationID: UUID().uuidString
                )
                HapticManager.light()
            } catch {
                Self.logger.error("放下今日失败: \(error.localizedDescription)")
            }
        }
    }

    private func isTaskInTodayPlan(_ taskID: UUID, scope: HoloTodayDayScope) -> Bool {
        let read = HoloTodayPlanRepository(context: CoreDataStack.shared.viewContext)
            .currentPlan(scope: scope)
        if case .active(let payload, _) = read.state {
            return payload.entries.contains { $0.taskID == taskID }
        }
        return false
    }
}

// MARK: - macOS 统一单通道弹窗

#if os(macOS)
private extension TaskExperienceView {
    fileprivate enum MacTaskExperienceSheet: Identifiable {
        case addList
        case creation(CreationPresentation)
        case rules
        case pendingTasks
        case classification(ClassificationTarget)
        case dueDate(ClassificationTarget)
        case plannedRange(ClassificationTarget)
        case moveQuadrant(ClassificationTarget)
        case search
        case notificationSettings
        case archiveManagement
        case detail(UUID)

        var id: String {
            switch self {
            case .addList: return "addList"
            case .creation(let p): return "creation-\(p.id)"
            case .rules: return "rules"
            case .pendingTasks: return "pendingTasks"
            case .classification(let t): return "classify-\(t.id)"
            case .dueDate(let t): return "due-\(t.id)"
            case .plannedRange(let t): return "plan-\(t.id)"
            case .moveQuadrant(let t): return "move-\(t.id)"
            case .search: return "search"
            case .notificationSettings: return "notifications"
            case .archiveManagement: return "archive"
            case .detail(let id): return "detail-\(id.uuidString)"
            }
        }
    }

    var macUnifiedSheetBinding: Binding<MacTaskExperienceSheet?> {
        Binding(
            get: {
                if showAddListSheet { return .addList }
                if let p = creationPresentation { return .creation(p) }
                if showRulesSheet { return .rules }
                if showPendingTasksSheet { return .pendingTasks }
                if let t = classificationTarget { return .classification(ClassificationTarget(snapshot: t)) }
                if let t = dueDateTarget { return .dueDate(ClassificationTarget(snapshot: t)) }
                if let t = plannedRangeTarget { return .plannedRange(ClassificationTarget(snapshot: t)) }
                if let t = moveSheetTarget { return .moveQuadrant(ClassificationTarget(snapshot: t)) }
                if showSearchView { return .search }
                if showNotificationSettings { return .notificationSettings }
                if showArchiveManagement { return .archiveManagement }
                if !isWideLayout, let id = detailSelection { return .detail(id) }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showAddListSheet { showAddListSheet = false; return }
                if creationPresentation != nil { creationPresentation = nil; return }
                if showRulesSheet { showRulesSheet = false; return }
                if showPendingTasksSheet { showPendingTasksSheet = false; return }
                if classificationTarget != nil { classificationTarget = nil; return }
                if dueDateTarget != nil { dueDateTarget = nil; return }
                if plannedRangeTarget != nil { plannedRangeTarget = nil; return }
                if moveSheetTarget != nil { moveSheetTarget = nil; return }
                if showSearchView { showSearchView = false; return }
                if showNotificationSettings { showNotificationSettings = false; return }
                if showArchiveManagement { showArchiveManagement = false; return }
                if !isWideLayout && detailSelection != nil { detailSelection = nil; return }
            }
        )
    }

    @ViewBuilder
    func macUnifiedSheetContent(_ sheet: MacTaskExperienceSheet) -> some View {
        switch sheet {
        case .addList:
            AddListSheet(repository: repository, folder: nil)
                .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 360, idealHeight: 420)
        case .creation(let presentation):
            TaskCreationSheet(repository: repository, context: presentation.context)
                .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 480, idealHeight: 580)
        case .rules:
            TaskQuadrantRulesSheet()
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 440, idealHeight: 520)
        case .pendingTasks:
            TaskPaperPendingSheet(
                members: model.unclassifiedMembers,
                showsScheduleAction: effectiveViewMode == .calendar,
                now: model.now,
                calendar: model.calendar,
                onClassify: { member in
                    showPendingTasksSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { classificationTarget = member }
                },
                onSchedule: effectiveViewMode == .calendar ? { member in
                    showPendingTasksSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { plannedRangeTarget = member }
                } : nil,
                onOpenDetail: { member in
                    showPendingTasksSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { detailSelection = member.id }
                },
                onClose: { showPendingTasksSheet = false }
            )
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 440, idealHeight: 520)
        case .classification(let target):
            TaskClassificationSheet(
                initialImportance: target.snapshot.importance,
                initialUrgencyMode: target.snapshot.urgencyMode,
                contextEffectiveDue: target.snapshot.effectiveDue(calendar: model.calendar)
            ) { importance, urgencyMode in
                model.applyClassification(taskID: target.snapshot.id, importance: importance, urgencyMode: urgencyMode)
            }
            .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 400, idealHeight: 460)
        case .dueDate(let target):
            TaskDueQuickEditSheet(repository: repository, snapshot: target.snapshot) {
                dueDateTarget = nil
                model.reload()
            }
            .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 440, idealHeight: 520)
        case .plannedRange(let target):
            TaskPlannedRangeQuickSheet(
                repository: repository,
                snapshot: target.snapshot,
                defaultDay: session.viewMode == .calendar ? session.selectedDay : nil,
                onApplied: { plannedDay in
                    if let plannedDay { session.revealDay(plannedDay) }
                    model.reload()
                }
            )
            .holoMacSheetContainer(minWidth: 440, idealWidth: 480, minHeight: 460, idealHeight: 540)
        case .moveQuadrant(let target):
            TaskQuadrantMoveSheet(snapshot: target.snapshot, repository: repository, now: model.now, calendar: model.calendar)
                .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 380, idealHeight: 440)
        case .search:
            TaskExperienceSearchView(model: model)
                .holoContentColumn()
                .holoMacSheetContainer(minWidth: 560, idealWidth: 640, minHeight: 520, idealHeight: 620)
        case .notificationSettings:
            NotificationSettingsView()
                .holoMacSheetContainer(minWidth: 480, idealWidth: 520, minHeight: 480, idealHeight: 560)
        case .archiveManagement:
            ArchiveManagementView(repository: repository)
                .holoMacSheetContainer(minWidth: 520, idealWidth: 580, minHeight: 480, idealHeight: 560)
        case .detail(let taskID):
            if let task = repository.findTask(by: taskID) {
                TaskDetailView(task: task, repository: repository)
                    .holoMacSheetContainer(minWidth: 520, idealWidth: 580, minHeight: 540, idealHeight: 640)
            } else {
                Text("该任务已被删除")
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)
                    .padding()
            }
        }
    }
}
#endif

// MARK: - 删除（iPhone 与 Mac 共用，所以不放进上面仅 macOS 编译的扩展；
//          2026-12-22 功能完整性审计 TASK-001/002）

private extension TaskExperienceView {

    /// - Parameter skippingOccurrence: 重复任务「仅跳过这一次」——先生成下一期（规则接力）再删当前期；
    ///   直接 deleteTask 会让规则随当前期进回收站，整条重复静默终止
    func deleteTask(_ member: TaskRecordSnapshot, skippingOccurrence: Bool = false) {
        guard let task = repository.findTask(by: member.id) else { return }
        do {
            if skippingOccurrence {
                try repository.skipCurrentOccurrence(of: task)
            } else {
                try repository.deleteTask(task)
            }
            HapticManager.medium()
        } catch {
            Self.logger.error("删除失败: \(error.localizedDescription)")
        }
    }

    /// 重复任务二选一的两个动作。宿主视图贴着 View 限重与类型检查两条红线，
    /// 闭包在这里预先构造好（类型写死），body 里只传名字
    var repeatDeleteSkipAction: (TaskRecordSnapshot) -> Void {
        { deleteTask($0, skippingOccurrence: true) }
    }

    var repeatDeleteEndAction: (TaskRecordSnapshot) -> Void {
        { deleteTask($0) }
    }
}

// MARK: - sheet item 包装

private struct ClassificationTarget: Identifiable {
    let snapshot: TaskRecordSnapshot
    var id: UUID { snapshot.id }
}
