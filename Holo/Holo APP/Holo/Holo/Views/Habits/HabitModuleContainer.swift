//
//  HabitModuleContainer.swift
//  Holo
//
//  习惯模块根容器（V2 §4）：今天 / 回顾两页签；右上角更多承载低频选项。
//  回顾路由（整体 ↔ 单习惯）与模块级月份、弹层集中在根容器；
//  整体页在单习惯页期间常驻底层，返回时月份与滚动位置自然保留。
//

import SwiftUI
import Combine

struct HabitModuleContainer: View {

    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.holoDismiss) private var holoDismiss
    @Environment(\.holoContentWidth) private var holoContentWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.holoMotionSurfaceIsActive) private var surfaceActive
    private var isExpandedWidth: Bool {
        HoloAdaptiveLayout.isExpandedWidth(holoContentWidth)
    }
    private var close: () -> Void { holoDismiss ?? { dismiss() } }

    @StateObject private var model = HabitModuleViewModel()
    @ObservedObject private var deepLinkState = DeepLinkState.shared
    @ObservedObject private var retroOpener = PendingRetroactiveOpener.shared
    @Namespace private var tabNamespace

    // MARK: 弹层状态（一次一个 sheet；跨层交接用待办，不靠 Bool 竞争）

    /// 新增习惯（nil = 关闭）
    @State private var addHabitDraft: HabitPrefillDraft? = nil
    /// 编辑目标（习惯设置）
    @State private var editTarget: Habit? = nil
    /// 「今天的记录」弹层目标（窄屏用 sheet；宽屏/834pt 竖屏直接驱动右栏常驻 V3 详情）
    @State private var todayRecordTarget: UUID? = nil
    /// 宽屏双栏右栏当前选中的习惯（默认首项，右栏永不留白）
    @State private var selectedSplitHabitId: UUID? = nil
    /// 更多选项弹层
    @State private var showOptionsSheet = false
    /// 开始专注请求（习惯行「◔ 专注」与专注页签共用；流程挂在独立背景节点上）
    @State private var focusStartRequest: FocusStartRequest? = nil
    @State private var focusSessionUp = false
    /// 更多弹层打开后直接进入的二级页（今天页「已暂停 N 项」→ 名单）
    @State private var optionsInitialPage: HabitModuleOptionsSheetInitial? = nil
    /// 补签弹层目标
    @State private var retroactiveTarget: HabitRetroactiveSheetContext? = nil
    /// 「去今天记录」定位（回今天后滚动到该习惯）
    @State private var focusHabitId: UUID? = nil
    /// 弹层发起的测量输入：弹层收起（onDismiss 必回调）后确定性地接住开键盘。
    /// 不用 asyncAfter 赌收起时长——固定延迟与收起动画竞态，偶发被吞（两轮实锤）
    @State private var measureSheetTarget: HabitRowSnapshot? = nil
    @State private var pendingMeasureHabitId: UUID? = nil

    /// 页面骨架（拆出来是为了让 body 的修饰符链不超过类型推断上限）
    private var contentWithChrome: some View {
        VStack(spacing: 0) {
            header

            Group {
                switch model.selectedTab {
                case .today:
                    if isExpandedWidth, !model.todayRows.isEmpty {
                        let masterWidth = HoloLayoutPolicy.masterColumnWidth(forSplitWidth: holoContentWidth ?? 834)
                        let activeHabitId = selectedSplitHabitId.flatMap { id in
                            model.todayRows.contains(where: { $0.id == id }) ? id : nil
                        } ?? model.todayRows.first?.id

                        HStack(spacing: 0) {
                            HabitTodayView(
                                model: model,
                                onOpenAddHabit: { addHabitDraft = HabitPrefillDraft(folderID: $0) },
                                onStartFocus: { binding, immediately in focusStartRequest = FocusStartRequest(binding: binding, startsImmediately: immediately) },
                                onOpenTodayRecords: { selectedSplitHabitId = $0 },
                                onOpenHabitSettings: { openSettingsAfterSheetDismiss($0) },
                                onOpenLifecycleList: {
                                    optionsInitialPage = .lifecycle
                                    showOptionsSheet = true
                                },
                                focusHabitId: focusHabitId,
                                onFocusConsumed: { focusHabitId = nil }
                            )
                            .frame(width: masterWidth)

                            Rectangle()
                                .fill(Color.holoToolBorder)
                                .frame(width: 0.5)
                                .ignoresSafeArea()

                            if let activeHabitId {
                                HabitTodayRecordSheet(
                                    habitId: activeHabitId,
                                    model: model,
                                    onOpenSettings: { id in
                                        openSettingsAfterSheetDismiss(id)
                                    },
                                    onOpenReview: { id in
                                        model.singleReviewEntryRange = .lastDays(30)
                                        model.selectedTab = .review
                                        model.reviewRoute = .single(id)
                                    },
                                    onRequestMeasureInput: { id in
                                        measureSheetTarget = model.todayRows.first { $0.id == id }
                                    },
                                    isEmbeddedInSplit: true
                                )
                                .id(activeHabitId)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    } else {
                        HabitTodayView(
                            model: model,
                            onOpenAddHabit: { addHabitDraft = HabitPrefillDraft(folderID: $0) },
                                onStartFocus: { binding, immediately in focusStartRequest = FocusStartRequest(binding: binding, startsImmediately: immediately) },
                            onOpenTodayRecords: { todayRecordTarget = $0 },
                            // 长按菜单「编辑习惯」（§9 同款节拍：菜单收起后再开编辑表单）
                            onOpenHabitSettings: { openSettingsAfterSheetDismiss($0) },
                            onOpenLifecycleList: {
                                optionsInitialPage = .lifecycle
                                showOptionsSheet = true
                            },
                            focusHabitId: focusHabitId,
                            onFocusConsumed: { focusHabitId = nil }
                        )
                    }
                case .focus:
                    focusTabContent
                case .review:
                    reviewStack
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // 单习惯回顾页是 ZStack 覆盖层（无 NavigationStack 可让位），容器手势必须在
        // 该页期间整层失效穿透，由单习惯页自己的右滑手势接管「返回回顾整体」——
        // 否则让位判断找不到导航栈恒失效，子页右滑会把整个模块滑出去直达首页
        .swipeBackToDismiss(isEnabled: !isSingleReviewShown, isResidentScreenRoot: true) { close() }
        .background(Color.clear.focusFlow(request: $focusStartRequest, isSessionPresented: $focusSessionUp))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isExpandedWidth, !isSingleReviewShown {
                bottomBarWithFocusStrip
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isExpandedWidth, !isSingleReviewShown {
                // macOS：今天 / 回顾的切换放进窗口工具栏的分段控件（见下方 .toolbar），
                // 不再在内容区顶部占一行
                #if os(macOS)
                EmptyView()
                #else
                topTabBar
                #endif
            }
        }
    }

    var body: some View {
        contentWithChrome
        // 每个节点只挂一个 sheet（同一节点双 sheet 会互相吞掉）
        #if os(macOS)
        .onReceive(HoloShortcutBus.shared.$lastEvent.dropFirst()) { event in
            guard event?.action == .newItemAtCurrentModule else { return }
            addHabitDraft = HabitPrefillDraft(folderID: nil)
        }
        #endif
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding, onDismiss: handleMacUnifiedSheetDismiss) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        #else
        .sheet(item: $addHabitDraft) { draft in
            AddHabitSheet(prefill: draft)
                .holoSheetWidth(.form)
        }
        .sheet(item: $editTarget) { habit in
            AddHabitSheet(editingHabit: habit)
                .holoSheetWidth(.form)
        }
        .sheet(item: todayRecordItemBinding, onDismiss: {
            guard let id = pendingMeasureHabitId else { return }
            pendingMeasureHabitId = nil
            measureSheetTarget = model.todayRows.first { $0.id == id }
        }) { item in
            HabitTodayRecordSheet(
                habitId: item.id,
                model: model,
                onOpenSettings: { id in
                    // 明确路由交接：先收弹层，再开编辑（§9）
                    todayRecordTarget = nil
                    openSettingsAfterSheetDismiss(id)
                },
                onOpenReview: { id in
                    // 「查看长期回顾」：先收弹层，转场落定后再切回顾（与 ··· 菜单同款节拍，
                    // 避免dismissal中途叠转场把展示状态卡死——模拟器连击实锤过一次）
                    todayRecordTarget = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        model.singleReviewEntryRange = .lastDays(30)
                        model.selectedTab = .review
                        model.reviewRoute = .single(id)
                    }
                },
                onRequestMeasureInput: { id in
                    // 只登记待接目标；sheet onDismiss（收起动画完成后必回调）统一交接开键盘
                    pendingMeasureHabitId = id
                }
            )
        }
        .sheet(item: $measureSheetTarget) { snapshot in
            HabitMeasureInputSheet(snapshot: snapshot) { value, note in
                await model.record(kind: .addNumeric(value: value), habitId: snapshot.id, note: note)
            }
        }
        .sheet(isPresented: $showOptionsSheet, onDismiss: { optionsInitialPage = nil }) {
            HabitModuleOptionsSheet(
                model: model,
                initialPage: optionsInitialPage,
                onOpenSingleReview: { id in
                    // 名单点名称：关弹层 → 单习惯回顾（默认继承当前月份）
                    showOptionsSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        model.reviewRoute = .single(id)
                    }
                },
                onOpenSettings: { id in
                    showOptionsSheet = false
                    openSettingsAfterSheetDismiss(id)
                }
            )
        }
        .sheet(item: $retroactiveTarget) { context in
            HabitRetroactiveSheet(context: context)
        }
        #endif
        .onAppear {
            model.warmUp()
            handleDeepLink(deepLinkState.pendingTarget)
        }
        // 专注中全屏页盖在习惯模块上时视同隐藏：iCloud 导入触发的习惯刷新不再在专注动画期间抢主线程，
        // 退出专注页后补刷一次
        .onChange(of: surfaceActive && !focusSessionUp, initial: true) { _, visible in
            model.setPresentationVisible(visible)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            model.refresh()
        }
        .onChange(of: deepLinkState.pendingTarget) { _, target in
            handleDeepLink(target)
        }
        .onChange(of: retroOpener.habitId) { _, habitId in
            guard let habitId else { return }
            if let habit = HabitRepository.shared.findHabit(by: habitId) {
                retroactiveTarget = HabitRetroactiveSheetContext(habit: habit, preselectedDay: nil, mode: .sign)
            }
            retroOpener.habitId = nil
        }
        .onChange(of: model.reviewRoute) { _, route in
            // 习惯对象失效（删除/归档后离开页面）时收回整体
            if case .single(let id) = route,
               HabitRepository.shared.findHabit(by: id) == nil {
                model.reviewRoute = .overview
            }
        }
    }

    #if os(macOS)
    private enum MacHabitModuleSheet: Identifiable {
        case addHabit(HabitPrefillDraft)
        case editHabit(Habit)
        case todayRecord(TodayRecordItem)
        case measure(HabitRowSnapshot)
        case options
        case retroactive(HabitRetroactiveSheetContext)

        var id: String {
            switch self {
            case .addHabit(let d): return "add-\(d.id)"
            case .editHabit(let h): return "edit-\(h.id.uuidString)"
            case .todayRecord(let item): return "today-\(item.id.uuidString)"
            case .measure(let snap): return "measure-\(snap.id.uuidString)"
            case .options: return "options"
            case .retroactive(let ctx): return "retro-\(ctx.id)"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacHabitModuleSheet?> {
        Binding(
            get: {
                if let d = addHabitDraft { return .addHabit(d) }
                if let h = editTarget { return .editHabit(h) }
                if let item = todayRecordItemBinding.wrappedValue { return .todayRecord(item) }
                if let snap = measureSheetTarget { return .measure(snap) }
                if showOptionsSheet { return .options }
                if let ctx = retroactiveTarget { return .retroactive(ctx) }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if addHabitDraft != nil { addHabitDraft = nil; return }
                if editTarget != nil { editTarget = nil; return }
                if todayRecordItemBinding.wrappedValue != nil { todayRecordItemBinding.wrappedValue = nil; return }
                if measureSheetTarget != nil { measureSheetTarget = nil; return }
                if showOptionsSheet { showOptionsSheet = false; return }
                if retroactiveTarget != nil { retroactiveTarget = nil; return }
            }
        )
    }

    private func handleMacUnifiedSheetDismiss() {
        optionsInitialPage = nil
        if let id = pendingMeasureHabitId {
            pendingMeasureHabitId = nil
            measureSheetTarget = model.todayRows.first { $0.id == id }
        }
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacHabitModuleSheet) -> some View {
        switch sheet {
        case .addHabit(let draft):
            AddHabitSheet(prefill: draft)
                .holoMacSheetContainer(minWidth: 480, idealWidth: 540, minHeight: 500, idealHeight: 600)
        case .editHabit(let habit):
            AddHabitSheet(editingHabit: habit)
                .holoMacSheetContainer(minWidth: 480, idealWidth: 540, minHeight: 500, idealHeight: 600)
        case .todayRecord(let item):
            HabitTodayRecordSheet(
                habitId: item.id,
                model: model,
                onOpenSettings: { id in
                    todayRecordTarget = nil
                    openSettingsAfterSheetDismiss(id)
                },
                onOpenReview: { id in
                    todayRecordTarget = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        model.singleReviewEntryRange = .lastDays(30)
                        model.selectedTab = .review
                        model.reviewRoute = .single(id)
                    }
                },
                onRequestMeasureInput: { id in
                    pendingMeasureHabitId = id
                }
            )
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .measure(let snapshot):
            HabitMeasureInputSheet(snapshot: snapshot) { value, note in
                await model.record(kind: .addNumeric(value: value), habitId: snapshot.id, note: note)
            }
            .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 360, idealHeight: 420)
        case .options:
            HabitModuleOptionsSheet(
                model: model,
                initialPage: optionsInitialPage,
                onOpenSingleReview: { id in
                    showOptionsSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        model.reviewRoute = .single(id)
                    }
                },
                onOpenSettings: { id in
                    showOptionsSheet = false
                    openSettingsAfterSheetDismiss(id)
                }
            )
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .retroactive(let context):
            HabitRetroactiveSheet(context: context)
                .holoMacSheetContainer(minWidth: 440, idealWidth: 480, minHeight: 420, idealHeight: 500)
        }
    }
    #endif

    // MARK: 回顾栈（整体常驻底层；单习惯覆盖，返回保留月份与滚动位置）

    private var isSingleReviewShown: Bool {
        if case .single = model.reviewRoute { return true }
        return false
    }

    private var reviewStack: some View {
        ZStack {
            HabitReviewView(model: model) { id in
                // 数值型默认「最近记录」窗口（固定月份对低频记录只剩孤点），打卡型本月
                let isCheckIn = HabitRepository.shared.findHabit(by: id)?.isCheckInType ?? false
                model.singleReviewEntryRange = model.defaultSingleReviewRange(isCheckIn: isCheckIn)
                model.reviewRoute = .single(id)
            }
            .allowsHitTesting(!isSingleReviewShown)
            .opacity(isSingleReviewShown ? 0 : 1)

            if case .single(let id) = model.reviewRoute {
                HabitSingleReviewView(
                    habitId: id,
                    model: model,
                    onOpenSettings: { settingsId in
                        openSettingsAfterSheetDismiss(settingsId)
                    },
                    onGoTodayRecord: { targetId in
                        focusHabitId = targetId
                        model.reviewRoute = .overview
                        model.selectedTab = .today
                    }
                )
                .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(
            HoloAnimation.resolved(
                HoloAnimation.smooth,
                reduceMotion: reduceMotion,
                fallback: HoloAnimation.reducedFade
            ),
            value: model.reviewRoute
        )
    }

    // MARK: 头部（按当前页面切换标题与动作）

    private var header: some View {
        #if os(macOS)
        HoloMacWorkspaceHeader {
            if isSingleReviewShown {
                HStack(spacing: 6) {
                    HoloMacHeaderIconButton(
                        systemName: "chevron.left",
                        title: String(localized: "返回回顾整体"),
                        accessibilityId: "habit.single.back"
                    ) {
                        model.reviewRoute = .overview
                    }
                    HoloMacHeaderTitle(title: headerTitle)
                }
            } else {
                HoloMacHeaderUnderlineTabs(
                    items: HabitModuleViewModel.Tab.allCases.map { ($0, $0.displayName) },
                    selection: $model.selectedTab,
                    accessibilityIdPrefix: "habit.viewPicker"
                )
            }
        } trailing: {
            macHeaderTrailing
        }
        #else
        let backAction: (() -> Void)? = (isExpandedWidth && !isSingleReviewShown) ? nil : { headerBackAction() }
        return HoloPageHeader(
            title: headerTitle,
            kicker: isSingleReviewShown ? nil : HoloPageHeaderKicker.date(model.projectionNow),
            onBack: backAction,
            backAccessibilityId: isSingleReviewShown ? "habit.single.back" : "habit.back",
            backAccessibilityLabel: isSingleReviewShown ? String(localized: "返回回顾整体") : String(localized: "返回"),
            titleAccessibilityId: "habit.title"
        ) {
            headerTrailing
        }
        .animation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion), value: headerTitle)
        #endif
    }

    #if os(macOS)
    /// macOS 顶栏右侧的操作：更多选项 / 单习惯回顾页的习惯设置
    /// （新增习惯走侧边栏底部按钮与 ⌘N，不在顶栏重复）
    @ViewBuilder
    private var macHeaderTrailing: some View {
        if isSingleReviewShown {
            HoloMacHeaderIconButton(
                systemName: "ellipsis",
                title: String(localized: "习惯设置")
            ) {
                if case .single(let id) = model.reviewRoute {
                    openSettingsAfterSheetDismiss(id)
                }
            }
        } else {
            HoloMacHeaderIconButton(
                systemName: "ellipsis",
                title: String(localized: "更多选项"),
                accessibilityId: "habit.more"
            ) {
                optionsInitialPage = nil
                showOptionsSheet = true
            }
        }
    }
    #endif

    private func headerBackAction() {
        if isSingleReviewShown {
            model.reviewRoute = .overview
        } else {
            close()
        }
    }

    @ViewBuilder
    private var headerTrailing: some View {
        if isSingleReviewShown {
            HoloIconButton(systemName: "ellipsis", title: "习惯设置", showsSurface: true) {
                if case .single(let id) = model.reviewRoute {
                    openSettingsAfterSheetDismiss(id)
                }
            }
            .holoHover()
        } else if model.selectedTab == .focus {
            Button {
                focusStartRequest = FocusStartRequest(binding: .none)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoToolOnAction)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.holoToolAction))
            }
            .frame(width: 44, height: 44)
            .buttonStyle(HoloPressStyle())
            .holoHover()
            .accessibilityIdentifier("habit.focus.start")
            .accessibilityLabel(Text(String(localized: "开始专注")))
        } else if model.selectedTab == .today {
            Button {
                addHabitDraft = HabitPrefillDraft()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoToolOnAction)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.holoToolAction))
            }
            .frame(width: 44, height: 44)
            .buttonStyle(HoloPressStyle())
            .holoHover()
            .accessibilityIdentifier("habit.add")
            .accessibilityLabel(Text(String(localized: "新增习惯")))

            moreButton
        } else {
            // 回顾页没有新增/打卡主动作（V2 §4）
            moreButton
        }
    }

    private var headerTitle: String {
        if isSingleReviewShown { return String(localized: "习惯回顾") }
        switch model.selectedTab {
        case .today: return String(localized: "习惯")
        case .focus: return String(localized: "专注")
        case .review: return String(localized: "回顾")
        }
    }

    private var moreButton: some View {
        HoloIconButton(systemName: "ellipsis", title: "更多选项", showsSurface: true) {
            optionsInitialPage = nil
            showOptionsSheet = true
        }
        .holoHover()
        .accessibilityIdentifier("habit.more")
    }

    // MARK: 专注页签（拆成独立属性，避免 body 类型推断超时）

    private var focusTabContent: some View {
        FocusModuleView { binding, immediately in
            focusStartRequest = FocusStartRequest(binding: binding, startsImmediately: immediately)
        }
    }

    /// 专注进行中时，细条叠在底栏上方
    private var bottomBarWithFocusStrip: some View {
        VStack(spacing: 0) {
            FocusActiveStrip()
            tabBar
        }
    }

    // MARK: 底部导航

    private var tabBar: some View {
        HoloModuleTabBar(
            items: HabitModuleViewModel.Tab.allCases.map {
                HoloModuleTabItem(id: $0, icon: $0.icon, title: $0.displayName,
                                  accessibilityId: "habit.tab.\($0.rawValue)")
            },
            selection: $model.selectedTab,
            reduceMotion: reduceMotion
        )
    }

    @Environment(\.holoWindowWidth) private var habitWindowWidth

    private var topTabBar: some View {
        let needsDrawerInset = !HoloLayoutPolicy.prefersPersistentSidebar(windowWidth: habitWindowWidth ?? 1194)
        return VStack(spacing: 0) {
            HStack(spacing: 22) {
                ForEach(HabitModuleViewModel.Tab.allCases, id: \.self) { tab in
                    let isSelected = model.selectedTab == tab
                    Button {
                        withAnimation(HoloAnimation.resolved(HoloAnimation.snappy, reduceMotion: reduceMotion)) {
                            model.selectedTab = tab
                        }
                    } label: {
                        VStack(spacing: 6) {
                            HStack(spacing: 5) {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                Text(tab.displayName)
                                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                            }
                            .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)

                            ZStack {
                                Color.clear.frame(height: 2)
                                if isSelected {
                                    Capsule()
                                        .fill(Color.holoToolText)
                                        .frame(height: 2)
                                        .matchedGeometryEffect(id: "habitV3TabUnderline", in: tabNamespace)
                                }
                            }
                        }
                        .padding(.top, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HoloPressStyle())
                    .holoHover()
                }
                Spacer()
            }
            .padding(.leading, needsDrawerInset ? 60 : HoloSpacing.lg)
            .padding(.trailing, HoloSpacing.lg)

            HoloHairlineDivider()
        }
        .background(Color.holoToolBackground)
    }

    // MARK: 弹层交接

    private var todayRecordItemBinding: Binding<TodayRecordItem?> {
        Binding(
            get: { todayRecordTarget.map(TodayRecordItem.init) },
            set: { todayRecordTarget = $0?.id }
        )
    }

    private struct TodayRecordItem: Identifiable {
        let id: UUID
    }

    /// 等当前 sheet 收起后再开习惯设置（同一节点不竞争双 sheet）
    private func openSettingsAfterSheetDismiss(_ id: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            editTarget = HabitRepository.shared.findHabit(by: id)
        }
    }

    // MARK: 深链（habitDetail → 单习惯回顾；habitRecord → 直达数值输入面板）

    private func handleDeepLink(_ target: DeepLinkTarget?) {
        switch target {
        case .habitDetail(let habitId):
            let exists = HabitRepository.shared.findHabit(by: habitId) != nil
            model.selectedTab = .review
            model.reviewRoute = exists ? .single(habitId) : .overview
            deepLinkState.pendingTarget = nil
        case .habitRecord(let habitId):
            model.selectedTab = .today
            if model.todayRows.first(where: { $0.id == habitId }) == nil {
                model.refresh()
            }
            if let row = model.todayRows.first(where: { $0.id == habitId }) {
                measureSheetTarget = row
            } else {
                focusHabitId = habitId
            }
            deepLinkState.pendingTarget = nil
        default:
            break
        }
    }
}
