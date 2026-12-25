//
//  DailyKanbanView.swift
//  Holo
//
//  「今天」主视图（今日看板 Matter 化方案 §4/§9）
//
//  新版（todayCommandCenterEnabled）：当天概况 → 重点目标 → 今天的安排 → 当天近况。
//  今天只做来源事实摘要与原模块跳转，记录和管理沿用原模块。
//  旧版（flag 关闭）：完整保留原今日看板布局（回滚不删数据）。
//

import SwiftUI
import CoreData
import os.log

struct DailyKanbanView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var todoRepo = TodoRepository.shared
    @ObservedObject private var habitRepo = HabitRepository.shared
    @ObservedObject private var healthRepo = HealthRepository.shared
    @ObservedObject private var goalRepo = GoalRepository.shared
    /// 完成协调层（G1 完成契约：议程区完成改走统一撤回窗口，撤回 banner 与其他入口共享）
    @ObservedObject private var completionCoordinator = HoloTaskCompletionCoordinator.shared
    @AppStorage(UserDisplayNameSettings.displayNameKey) private var userName: String = UserDisplayNameSettings.fallbackDisplayName

    /// 周一晨报入口信号：为 true 时顶部展示上周小结卡（默认 false，手动进看板不显示）
    var showWeeklyBrief: Bool = false
    /// 新版统一 ViewModel（HomeView 持有唯一实例；flag 关闭时为 nil 走旧版逻辑）
    var todayViewModel: HoloTodayViewModel? = nil
    /// scoped Chat 出口（HomeView 提供：存上下文 → 关 Today → 切 .ai）
    var onOpenChatWithMatter: ((UUID) -> Void)? = nil
    var onOpenAI: (() -> Void)? = nil
    var onOpenFinance: (() -> Void)? = nil
    /// 睡眠行直达出口（HomeView 提供：关 Today → 健康模块该结束日睡眠详情）
    var onOpenSleepNight: ((Date) -> Void)? = nil
    var onAddTask: (() -> Void)? = nil
    /// 「对 Holo 说」快速记录出口（原「记录今天」误指想法编辑器，已按激活方案改指向 AI + 预填）
    var onQuickRecord: (() -> Void)? = nil

    @StateObject private var dispatcher: TodayActionDispatcher

    init(
        showWeeklyBrief: Bool = false,
        todayViewModel: HoloTodayViewModel? = nil,
        onOpenChatWithMatter: ((UUID) -> Void)? = nil,
        onOpenAI: (() -> Void)? = nil,
        onOpenFinance: (() -> Void)? = nil,
        onOpenSleepNight: ((Date) -> Void)? = nil,
        onAddTask: (() -> Void)? = nil,
        onQuickRecord: (() -> Void)? = nil
    ) {
        self.showWeeklyBrief = showWeeklyBrief
        self.todayViewModel = todayViewModel
        self.onOpenChatWithMatter = onOpenChatWithMatter
        self.onOpenAI = onOpenAI
        self.onOpenFinance = onOpenFinance
        self.onOpenSleepNight = onOpenSleepNight
        self.onAddTask = onAddTask
        self.onQuickRecord = onQuickRecord
        _dispatcher = StateObject(wrappedValue: TodayActionDispatcher(
            viewModel: todayViewModel ?? HoloTodayViewModel()
        ))
    }

    @State private var editingHabit: Habit? = nil
    @State private var inputValue: String = ""
    @State private var habitSource: HabitSourceRoute?
    @State private var showHabitsCover = false
    @State private var habitOperationError: String?
    @State private var showGoalCreate = false
    @State private var goalPlanningTitle: String?
    @State private var showReliefSheet = false
    @State private var numericEditingRow: HoloTodayHabitRow? = nil
    private enum PendingCaptureNavigation {
        case chat(String)
        case chatImage(Data, String)
        case voice
    }

    @State private var showCaptureSheet = false
    @State private var captureReceipt: String? = nil
    @State private var pendingCaptureNavigation: PendingCaptureNavigation? = nil
    @State private var autoExpandStarterTaskID: UUID? = nil
    @FocusState private var isInputFocused: Bool

    /// 键盘高度：数值输入弹窗是手写 overlay（非系统 sheet），系统键盘避让管不到，
    /// 这里手动监听键盘，把弹窗整体上移到键盘上方，避免输入框/保存按钮被挡。
    @State private var keyboardHeight: CGFloat = 0

    /// 当前窗口宽度（v2 断点：宽屏双栏）
    @Environment(\.holoContentWidth) private var kanbanWindowWidth
    private var isExpandedWidth: Bool {
        HoloAdaptiveLayout.isExpandedWidth(kanbanWindowWidth)
    }

    private var useNewToday: Bool {
        HoloTodayRolloutPolicy.isEnabled && todayViewModel != nil
    }

    var body: some View {
        if useNewToday {
            newTodayBody
        } else {
            legacyBody
        }
    }

    // MARK: - 新版「今天」

    private var newTodayBody: some View {
        NavigationStack(path: $dispatcher.path) {
            ZStack(alignment: .bottom) {
                Color.holoToolBackground.ignoresSafeArea()

                VStack(spacing: 0) {
                    if useNewToday {
                        #if os(macOS)
                        HoloMacWorkspaceHeader {
                            HoloMacHeaderTitle(title: String(localized: "今天"))
                        } trailing: {
                            HoloMacHeaderActionButton(
                                title: String(localized: "记一句 / 问 Holo"),
                                systemName: "square.and.pencil",
                                accessibilityId: "today.quickCapture"
                            ) {
                                showCaptureSheet = true
                            }
                        }
                        #else
                        HStack(alignment: .center, spacing: 8) {
                            Button { dismiss() } label: {
                                Image(systemName: "chevron.left")
                                    .holoIconSize(.md, weight: .semibold)
                                    .foregroundStyle(Color.holoToolText)
                                    .frame(width: 36, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("返回")

                            Text("今天")
                                .font(.holoEditorialSerifFixed(size: 24, bold: true))
                                .foregroundStyle(Color.holoToolText)

                            Spacer()

                            Text(todayString)
                                .font(.system(size: 13))
                                .monospacedDigit()
                                .foregroundStyle(Color.holoToolTextSecondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 4)
                        .padding(.bottom, 4)
                        .background(Color.holoToolBackground)
                        #endif
                    }
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 20) {
                            if !useNewToday { headerView }
                            if showWeeklyBrief {
                                KanbanWeeklyBriefCard()
                            }
                            if isExpandedWidth {
                                todaySectionsWide
                            } else {
                                todaySections
                            }
                            #if os(macOS)
                            Spacer().frame(height: 36)
                            #else
                            Spacer().frame(height: 88)
                            #endif
                        }
                        #if os(macOS)
                        // Mac：与其它模块同一条内容栏，左缘对齐顶栏标题（原 1120 居中 + 32 内边距多缩进一截）
                        .padding(.horizontal, HoloSpacing.page)
                        .padding(.top, 6)
                        .holoDashboardColumn()
                        #else
                        .padding(.horizontal, isExpandedWidth ? 32 : 18)
                        .padding(.top, 6)
                        .holoContentColumn(maxWidth: 1120, paintsBackground: false)
                        #endif
                    }
                    .sheet(item: $numericEditingRow) { row in
                        TodayNumericInputSheet(row: row) { value in
                            saveNumericHabit(row.id, value: value)
                        }
                        .holoSheetWidth(.form)
                    }
                }

                // 底部渐隐遮罩 + 撤回/回执轻提示 + 悬浮快记圆钮（macOS 走顶部纸本栏，不放悬浮丸子）
                bottomFloatingOverlay
            }
            #if canImport(UIKit)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .swipeBackToDismiss { dismiss() }
            .navigationDestination(for: HoloTodayRoute.self) { route in
                // 目的地直挂栈内容（不经 .background 隐藏挂载）；真正的闪退根因是
                // MatterDetailView 自带内嵌 NavigationStack（栈中栈，iOS 26 卡死转场 +
                // 连续压栈触发 comparisonTypeMismatch 断言崩溃），已在 MatterDetailView 侧根治。
                routeDestination(route)
            }
            #if os(macOS)
            .alert("没有保存成功", isPresented: Binding(get: { habitOperationError != nil }, set: { if !$0 { habitOperationError = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: { Text(habitOperationError ?? "") }
            .sheet(item: macUnifiedSheetBinding, onDismiss: handleMacUnifiedSheetDismiss) { sheet in
                macUnifiedSheetContent(sheet)
                    .buttonStyle(.plain)
            }
            #else
            .sheet(item: $dispatcher.scheduleDetailItem) { item in
                ScheduleDetailSheet(item: item)
                    .holoSheetWidth(.form)
            }
            .sheet(item: $dispatcher.taskDetailSelection, onDismiss: {
                autoExpandStarterTaskID = nil
                refreshToday()
            }) { taskID in
                // TaskDetailView 全 App 统一弹窗呈现（TasksView/KanbanTaskSection 同款）；
                // 不传 onBack，内部 dismiss 即关闭，sheet(item:) 自动置空 selection
                if let task = TodoRepository.shared.findTask(by: taskID) {
                    TaskDetailView(
                        task: task,
                        repository: TodoRepository.shared,
                        autoExpandStarter: autoExpandStarterTaskID == taskID
                    )
                        .holoSheetWidth(.wide)
                }
            }
            .alert("没有保存成功", isPresented: Binding(get: { habitOperationError != nil }, set: { if !$0 { habitOperationError = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: { Text(habitOperationError ?? "") }
            .sheet(item: $habitSource) { route in
                HabitSourceDetailView(route: route)
                    .holoSheetWidth(.form)
            }
            .sheet(isPresented: $showReliefSheet) {
                TodayReliefSheet()
                    .holoSheetWidth(.form)
            }
            .sheet(isPresented: $showCaptureSheet, onDismiss: handlePendingCaptureNavigation) {
                TodayQuickCaptureSheet(
                    onSendToHolo: { text in
                        pendingCaptureNavigation = .chat(text)
                    },
                    onSendImageToHolo: { data, caption in
                        pendingCaptureNavigation = .chatImage(data, caption)
                    },
                    onSaveLocally: { text in
                        todayViewModel?.submitQuickCapture(text)
                    },
                    onVoice: {
                        pendingCaptureNavigation = .voice
                    },
                    onReceipt: { message in
                        showCaptureReceipt(message)
                    }
                )
            }
            .fullScreenCover(isPresented: $showHabitsCover, onDismiss: refreshToday) {
                HabitModuleContainer()
                    .preferredColorScheme(DarkModeManager.shared.colorScheme)
            }
            #endif
        }
        .task {
            await todayViewModel?.loadIfNeeded()
            await todayViewModel?.loadDailyBriefIfNeeded()
            goalRepo.loadGoals()
        }
        .onChange(of: dispatcher.path) { _, newValue in
            _ = newValue
        }
    }

    #if os(macOS)
    private enum MacDailyKanbanSheet: Identifiable {
        case scheduleDetail(ScheduleItem)
        case taskDetail(UUID)
        case habitSource(HabitSourceRoute)
        case relief
        case capture
        case habitsCover

        var id: String {
            switch self {
            case .scheduleDetail(let item): return "schedule-\(item.id)"
            case .taskDetail(let id): return "task-\(id.uuidString)"
            case .habitSource(let route): return "habitSource-\(route.id)"
            case .relief: return "relief"
            case .capture: return "capture"
            case .habitsCover: return "habitsCover"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacDailyKanbanSheet?> {
        Binding(
            get: {
                if let item = dispatcher.scheduleDetailItem { return .scheduleDetail(item) }
                if let taskID = dispatcher.taskDetailSelection { return .taskDetail(taskID) }
                if let route = habitSource { return .habitSource(route) }
                if showReliefSheet { return .relief }
                if showCaptureSheet { return .capture }
                if showHabitsCover { return .habitsCover }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if dispatcher.scheduleDetailItem != nil { dispatcher.scheduleDetailItem = nil; return }
                if dispatcher.taskDetailSelection != nil { dispatcher.taskDetailSelection = nil; return }
                if habitSource != nil { habitSource = nil; return }
                if showReliefSheet { showReliefSheet = false; return }
                if showCaptureSheet { showCaptureSheet = false; return }
                if showHabitsCover { showHabitsCover = false; return }
            }
        )
    }

    private func handleMacUnifiedSheetDismiss() {
        handlePendingCaptureNavigation()
        refreshToday()
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacDailyKanbanSheet) -> some View {
        switch sheet {
        case .scheduleDetail(let item):
            ScheduleDetailSheet(item: item)
                .holoMacSheetContainer()
        case .taskDetail(let taskID):
            if let task = TodoRepository.shared.findTask(by: taskID) {
                TaskDetailView(
                    task: task,
                    repository: TodoRepository.shared,
                    autoExpandStarter: autoExpandStarterTaskID == taskID
                )
                    .holoMacSheetContainer(minWidth: 520, idealWidth: 580, minHeight: 540, idealHeight: 640)
            }
        case .habitSource(let route):
            HabitSourceDetailView(route: route)
                .holoMacSheetContainer()
        case .relief:
            TodayReliefSheet()
                .holoMacSheetContainer()
        case .capture:
            TodayQuickCaptureSheet(
                onSendToHolo: { text in pendingCaptureNavigation = .chat(text) },
                onSendImageToHolo: { data, caption in pendingCaptureNavigation = .chatImage(data, caption) },
                onSaveLocally: { text in todayViewModel?.submitQuickCapture(text) },
                onVoice: { pendingCaptureNavigation = .voice },
                onReceipt: { message in showCaptureReceipt(message) }
            )
            .frame(minWidth: 460, minHeight: 280)
        case .habitsCover:
            HabitModuleContainer()
                .preferredColorScheme(DarkModeManager.shared.colorScheme)
                .holoMacSheetContainer(minWidth: 720, idealWidth: 820, minHeight: 560, idealHeight: 660)
        }
    }
    #endif

    private var bottomFloatingOverlay: some View {
        ZStack(alignment: .bottomTrailing) {
            #if !os(macOS)
            LinearGradient(
                colors: [
                    Color.holoToolBackground.opacity(0),
                    Color.holoToolBackground.opacity(0.92),
                    Color.holoToolBackground
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 76)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            #endif

            VStack(alignment: .trailing, spacing: 8) {
                if let pending = completionCoordinator.pending, pending.source == .todayAgenda {
                    HStack {
                        Text("已完成 · \(pendingTaskTitle(pending.taskID))")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                        Spacer()
                        Button("撤回") {
                            completionCoordinator.undo(in: todoRepo)
                        }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.holoToolAction)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 1)
                    }
                    .padding(.horizontal, 18)
                    .transition(.opacity)
                } else if let captureReceipt {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .holoIconSize(.xs, weight: .medium)
                            .foregroundStyle(Color.holoSuccessText)
                        Text(captureReceipt)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.holoSuccessText)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.holoSuccessLight, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 18)
                    .transition(.opacity)
                }

                #if !os(macOS)
                TodayFloatingCaptureButton {
                    showCaptureSheet = true
                }
                .padding(.trailing, 18)
                .padding(.bottom, 10)
                #else
                if (completionCoordinator.pending?.source == .todayAgenda) || captureReceipt != nil {
                    Spacer().frame(height: 10)
                }
                #endif
            }
        }
        .animation(HoloAnimation.quick, value: completionCoordinator.pending?.id)
        .animation(HoloAnimation.quick, value: captureReceipt)
    }

    private func pendingTaskTitle(_ taskID: UUID) -> String {
        TodoRepository.shared.findTask(by: taskID)?.title ?? "任务"
    }

    private func handlePendingCaptureNavigation() {
        guard let target = pendingCaptureNavigation else { return }
        pendingCaptureNavigation = nil
        dismiss()
        switch target {
        case .chat(let text):
            DeepLinkState.shared.openChatAndAutoSend(text)
        case .chatImage(let data, let caption):
            DeepLinkState.shared.openChatWithImage(data, caption: caption)
        case .voice:
            DeepLinkState.shared.navigate(to: .ai(voiceInput: true))
        }
    }

    private func showCaptureReceipt(_ message: String) {
        captureReceipt = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if captureReceipt == message { captureReceipt = nil }
        }
    }

    private struct TodayResolvedAgenda {
        let liveFacts: HoloTodayBriefFactBook
        let briefItems: [HoloTodayBriefActionItem]
        let schedules: [HoloTodayAgendaItem]
        let backlogTasks: [HoloTodayAgendaItem]
        var isEmptyAbove: Bool { schedules.isEmpty && briefItems.isEmpty && backlogTasks.isEmpty }
    }

    private func resolveAgenda(snapshot: HoloTodaySnapshot) -> TodayResolvedAgenda {
        var liveFacts = HoloTodayBriefFactBook(todaySnapshot: snapshot)
        if let pendingTaskID = completionCoordinator.pending?.taskID {
            liveFacts.tasks.removeValue(forKey: pendingTaskID.uuidString.lowercased())
        }
        let briefItems = todayViewModel?.dailyBrief?.payload.items ?? []
        let shownTaskIDs = Set(briefItems.compactMap { $0.taskID?.lowercased() })
        let allAgenda = HoloTodayReadOnlyProjection.agenda(snapshot)
        let schedules = allAgenda.filter {
            $0.kind == .scheduleOngoing || $0.kind == .scheduleUpcoming
        }
        let backlogTasks = allAgenda.filter { item in
            if item.kind == .scheduleOngoing || item.kind == .scheduleUpcoming { return false }
            if case .openTask(let id) = item.action {
                return !shownTaskIDs.contains(id.uuidString.lowercased())
            }
            return true
        }
        return TodayResolvedAgenda(
            liveFacts: liveFacts,
            briefItems: briefItems,
            schedules: schedules,
            backlogTasks: backlogTasks
        )
    }

    /// 桌面宽窗：真实左右双栏（左主列：今日判断 + 今日推进；右辅列：日常打卡 + 钱与目标脉搏）；
    /// iPadOS 维持单列节奏。
    @ViewBuilder
    private var todaySectionsWide: some View {
        #if os(macOS)
        Group {
            if let width = kanbanWindowWidth, width >= 880, case .ready(let snapshot) = todayViewModel?.state {
                let agenda = resolveAgenda(snapshot: snapshot)
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 20) {
                        judgmentSection(liveFacts: agenda.liveFacts)
                        staleTaskStripSection
                        doSection(snapshot: snapshot, agenda: agenda)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)

                    VStack(alignment: .leading, spacing: 20) {
                        habitMatrixSection(snapshot: snapshot, isWide: false)
                        pulseCardsSection(snapshot, isEmptyAbove: agenda.isEmptyAbove)
                    }
                    .frame(width: min(max(width * 0.36, 300), 400), alignment: .topLeading)
                }
                .transition(.opacity)
                if let error = dispatcher.localErrorMessage {
                    Text(error).goalJourneyText(.supporting).foregroundStyle(Color.holoToolError)
                }
            } else {
                todaySections
            }
        }
        .animation(HoloAnimation.resolved(HoloAnimation.standard, reduceMotion: reduceMotion), value: isTodaySnapshotReady)
        #else
        todaySections
        #endif
    }

    private var isTodaySnapshotReady: Bool {
        if case .ready = todayViewModel?.state { return true }
        return false
    }

    /// 新版「今天」三阶梯编排页：衬线导语 → 纯白行动主舞台 → 降噪日常与脉搏双卡。
    @ViewBuilder
    private var todaySections: some View {
        Group {
            if case .ready(let snapshot) = todayViewModel?.state {
                let agenda = resolveAgenda(snapshot: snapshot)
                VStack(alignment: .leading, spacing: 20) {
                    judgmentSection(liveFacts: agenda.liveFacts)
                    staleTaskStripSection
                    doSection(snapshot: snapshot, agenda: agenda)
                    habitMatrixSection(snapshot: snapshot, isWide: isExpandedWidth)
                    pulseCardsSection(snapshot, isEmptyAbove: agenda.isEmptyAbove)
                }
                .transition(.opacity)
                if let error = dispatcher.localErrorMessage {
                    Text(error).goalJourneyText(.supporting).foregroundStyle(Color.holoToolError)
                }
            } else {
                ProgressView("正在读取今天")
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .transition(.opacity)
            }
        }
        .animation(HoloAnimation.resolved(HoloAnimation.standard, reduceMotion: reduceMotion), value: isTodaySnapshotReady)
    }

    private var staleTaskStripSection: some View {
        TodayStaleTaskStrip(
            onOpenStarter: { taskID in
                autoExpandStarterTaskID = taskID
                dispatcher.taskDetailSelection = taskID
            },
            onTasksMutated: {
                refreshToday()
            }
        )
    }

    private func judgmentSection(liveFacts: HoloTodayBriefFactBook) -> some View {
        TodayJudgmentSection(
            brief: todayViewModel?.dailyBrief,
            isLoading: todayViewModel?.isLoadingBrief ?? false,
            liveFacts: liveFacts,
            onReplan: { note in
                Task {
                    await todayViewModel?.loadDailyBriefIfNeeded(force: true, userNote: note)
                }
            },
            onClaimFeedback: { claim, reason in
                todayViewModel?.applyClaimFeedback(claim, reason: reason)
                    ?? HoloTodayClaimFeedbackOutcome(message: "", reviewTarget: nil)
            },
            onReview: { ref in
                switch ref {
                case .habit:
                    #if os(macOS)
                    DeepLinkState.shared.navigate(to: .habits)
                    #else
                    showHabitsCover = true
                    #endif
                case .task: DeepLinkState.shared.navigate(to: .tasks)
                case .event: break
                }
            }
        )
    }

    private func doSection(snapshot: HoloTodaySnapshot, agenda: TodayResolvedAgenda) -> some View {
        TodayDoSection(
            items: agenda.briefItems,
            snapshot: snapshot,
            habitRowsByID: habitRowsLookup(from: snapshot.routine.allHabitRows),
            liveFacts: agenda.liveFacts,
            schedules: agenda.schedules,
            backlogTasks: agenda.backlogTasks,
            onToggleHabit: { toggleHabitFromBrief($0) },
            onCompleteTask: { requestTaskCompletion($0) },
            onOpenTask: { dispatcher.perform(.openTask($0)) },
            onOpenMatter: { dispatcher.perform($0) },
            onOpenSchedule: { dispatcher.perform($0) },
            onOpenAllTasks: { DeepLinkState.shared.navigate(to: .tasks) },
            onSkipToday: { todayViewModel?.skipBriefItemToday($0) },
            onNotApplicable: { todayViewModel?.markBriefItemNotApplicable($0) }
        )
    }

    private func habitMatrixSection(snapshot: HoloTodaySnapshot, isWide: Bool) -> some View {
        TodayHabitMatrixSection(
            routine: snapshot.routine,
            isWide: isWide,
            onToggleCheckIn: { row in toggleCheckInHabit(row) },
            onSelectNumeric: { row in numericEditingRow = row },
            onOpenHabits: {
                #if os(macOS)
                DeepLinkState.shared.navigate(to: .habits)
                #else
                showHabitsCover = true
                #endif
            }
        )
    }

    private func habitRowsLookup(from rows: [HoloTodayHabitRow]) -> [String: HoloTodayHabitRow] {
        var lookup: [String: HoloTodayHabitRow] = [:]
        for row in rows {
            lookup[row.id.uuidString.lowercased()] = row
        }
        return lookup
    }

    /// 脉搏双卡（钱 + 目标）：两者都有则并排，缺其一则单张全宽，皆无则克制留白。
    @ViewBuilder
    private func pulseCardsSection(_ snapshot: HoloTodaySnapshot, isEmptyAbove: Bool) -> some View {
        let hasMoney = TodayMoneySection.hasDisplayableData(overview: snapshot.overview)
        let hasActiveGoal = goalRepo.goals.contains {
            !$0.isDeleted && $0.deletedAt == nil && $0.goalStatus == .active
        }

        if hasMoney && hasActiveGoal {
            HStack(alignment: .top, spacing: 10) {
                TodayMoneySection(overview: snapshot.overview, onOpenFinance: openFinanceModule)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                TodayGoalFocusSection()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if hasMoney {
            TodayMoneySection(overview: snapshot.overview, onOpenFinance: openFinanceModule)
        } else if hasActiveGoal {
            TodayGoalFocusSection()
        } else if isEmptyAbove && snapshot.routine.allHabitRows.isEmpty {
            Text("今天安排得很轻，没有需要紧盯的长期目标。")
                .font(.holoEditorialSerifFixed(size: 15))
                .foregroundStyle(Color.holoToolTextSecondary)
                .padding(.top, 4)
        }
    }

    private func openFinanceModule() {
        if let onOpenFinance {
            dismiss()
            onOpenFinance()
        } else {
            DeepLinkState.shared.navigate(to: .finance)
        }
    }

    /// 与财务入口同一通道：关看板后由 HomeView 切到健康模块并直达该结束日的睡眠详情
    private func openSleepNight(_ endDay: Date) {
        dismiss()
        onOpenSleepNight?(endDay)
    }

    private func toggleHabitFromBrief(_ row: HoloTodayHabitRow) {
        if row.isMeasurable {
            numericEditingRow = row
        } else {
            toggleCheckInHabit(row)
        }
    }

    private func toggleCheckInHabit(_ row: HoloTodayHabitRow) {
        guard habitRepo.findHabit(by: row.id) != nil else { return }
        Task {
            let result = await HabitActionCoordinator.shared.perform(.toggleCheckIn, habitId: row.id)
            switch result {
            case .confirmed, .unchanged:
                HapticManager.light()
                await todayViewModel?.refreshNow()
            case .failed(let message):
                habitOperationError = message
            default:
                habitOperationError = "当前无法打卡，请打开习惯核对状态后重试"
            }
        }
    }

    private func saveNumericHabit(_ habitID: UUID, value: Double) {
        guard let habit = habitRepo.findHabit(by: habitID) else { return }
        do {
            let firstOfToday = habitRepo.getTodayValue(for: habit) == nil
            _ = try habitRepo.addNumericRecord(for: habit, value: value)
            if firstOfToday && !habit.isBadHabit {
                HoloMotionFeedbackCenter.shared.completedHabit(habit.id)
            }
            HapticManager.light()
            Task { await todayViewModel?.refreshNow() }
        } catch {
            habitOperationError = error.localizedDescription
        }
    }

    private func refreshToday() {
        Task { await todayViewModel?.refreshNow() }
    }

    /// Today 内部路由目的地（§10.1）。
    @ViewBuilder
    private func routeDestination(_ route: HoloTodayRoute) -> some View {
        switch route {
        case .matterList:
            MatterListContent { matterID in
                openChat(matterID: matterID)
            }
            .navigationTitle(String(localized: "进行中的事"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        case .matterDetail(let matterID, _):
            MatterDetailView(matterID: matterID) { discussID in
                openChat(matterID: discussID)
            }
        case .scheduleDetail:
            EmptyView()
        }
    }

    /// 讨论出口：存上下文 → 关 Today → 进 resident Chat（由 HomeView 接管）。
    private func openChat(matterID: UUID) {
        MatterChatContextStore.shared.enter(matterID: matterID, source: .matterDetail)
        dismiss()
        onOpenChatWithMatter?(matterID)
    }

    // MARK: - 「帮我理一理」入口（§4.1）

    /// 主行动卡后的轻量整理入口；空态也可进入；iPad 复用同一入口。
    private var reliefEntryButton: some View {
        Button {
            showReliefSheet = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                Text(String(localized: "帮我理一理"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(localized: "说说现在的情况"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(Color.holoPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous)
                    .fill(Color.holoPrimary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: HoloRadius.lg)
                    .stroke(Color.holoPrimary.opacity(0.15), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("todayReliefEntryButton")
    }

    /// 分叉解决：选择一份完整安排（两台设备今日安排不同；§8.4）。
    private func resolveTodayPlanConflict(_ candidate: HoloTodayPlanConflictCandidate) {
        Task { @MainActor in
            let scope = HoloTodayDayScope.current()
            let read = HoloTodayPlanRepository(context: CoreDataStack.shared.viewContext).currentPlan(scope: scope)
            guard case .conflict(let candidates) = read.state else { return }
            do {
                _ = try await HoloTodayPlanService.shared.resolveConflict(
                    chosenPayload: candidate.payload,
                    scope: scope,
                    expectedHeads: candidates.map(\.revisionID),
                    operationID: UUID().uuidString
                )
                HapticManager.light()
            } catch {
                Logger(subsystem: "com.holo.app", category: "UI").error("解决安排分叉失败: \(error.localizedDescription)")
            }
        }
    }

    /// 完成任务（真实回执 + 3 秒撤回，统一走完成协调层；落库延迟到 confirm）。
    private func completeTask(_ item: HoloTodayAgendaItem) {
        guard case .openTask(let taskID) = item.action else { return }
        requestTaskCompletion(taskID)
    }

    private func requestTaskCompletion(_ taskID: UUID) {
        completionCoordinator.requestCompletion(taskID: taskID, source: .todayAgenda, in: todoRepo)
        HapticManager.light()
    }

    /// 数值由用户真实输入；打卡复用习惯协调层，目标值绝不当作实测值。
    private func checkInHabit(_ row: HoloTodayHabitRow) {
        guard let habit = habitRepo.findHabit(by: row.id) else { return }
        if habit.isNumericType || habit.isBadHabit {
            habitSource = .recent(row.id)
        } else {
            Task {
                let result = await HabitActionCoordinator.shared.perform(.toggleCheckIn, habitId: row.id)
                switch result {
                case .confirmed, .unchanged: break
                case .failed(let message): habitOperationError = message
                default: habitOperationError = "当前无法打卡，请打开习惯核对状态后重试"
                }
            }
        }
    }

    // MARK: - Header（今天 + 日期 + 关闭）

    @ViewBuilder private var headerView: some View {
        if useNewToday {
            HStack(spacing: 8) {
                Button { dismiss() } label: { Image(systemName: "chevron.left").font(.system(size: 18)).frame(width: 44, height: 44) }.accessibilityLabel("关闭")
                Text("今天").goalJourneyText(.heading)
                Spacer()
                Text(todayString).goalJourneyText(.metadata).foregroundStyle(Color.holoToolTextSecondary)
            }.foregroundStyle(Color.holoToolText).padding(.horizontal, -6).frame(minHeight: 44)
        } else { legacyHeaderView }
    }

    private static let todayHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.setLocalizedDateFormatFromTemplate("MMMdE")
        return f
    }()

    private var todayString: String {
        Self.todayHeaderFormatter.string(from: Date())
    }

    // MARK: - 旧版看板（flag 关闭时完整保留）

    private var legacyBody: some View {
        ZStack {
            Color.holoToolBackground.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    legacyHeaderView
                    if showWeeklyBrief {
                        KanbanWeeklyBriefCard()
                    }
                    KanbanProgressHero(
                        todoRepo: todoRepo,
                        habitRepo: habitRepo,
                        healthRepo: healthRepo,
                        userName: userName,
                        onCreateGoal: { showGoalCreate = true }
                    )

                    if isExpandedWidth {
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 16) {
                                KanbanBudgetSection()
                                KanbanHabitSection(
                                    habitRepo: habitRepo,
                                    inputValue: $inputValue,
                                    editingHabit: $editingHabit
                                )
                                KanbanMoodSection()
                            }
                            VStack(spacing: 16) {
                                ScheduleSectionWithDetail()
                                KanbanTaskSection(todoRepo: todoRepo)
                                KanbanHealthSection(healthRepo: healthRepo, onOpenSleepNight: openSleepNight)
                            }
                        }
                    } else {
                        KanbanBudgetSection()
                        KanbanHabitSection(
                            habitRepo: habitRepo,
                            inputValue: $inputValue,
                            editingHabit: $editingHabit
                        )
                        ScheduleSectionWithDetail()
                        KanbanTaskSection(todoRepo: todoRepo)
                        KanbanMoodSection()
                        KanbanHealthSection(healthRepo: healthRepo, onOpenSleepNight: openSleepNight)
                    }
                    Spacer().frame(height: 80)
                }
                .padding(.horizontal, isExpandedWidth ? 32 : 16)
            }

            // 数值输入弹窗
            if let habit = editingHabit {
                numericInputPopup(habit)
                    .transition(.opacity)
                    .offset(y: -keyboardHeight / 2)
            }
        }
        .animation(HoloAnimation.standard, value: editingHabit != nil)
        .sheet(isPresented: $showGoalCreate, onDismiss: {
            guard let title = goalPlanningTitle else { return }
            goalPlanningTitle = nil
            DeepLinkState.shared.navigate(to: .chat(prefill: title.isEmpty ? nil : title))
        }) {
            GoalManualCreateSheet(
                onSaved: { result in
                    showGoalCreate = false
                    DeepLinkState.shared.navigate(to: .goalDetail(goalId: result.goal.id))
                },
                onCancel: { showGoalCreate = false },
                onPlan: { title in
                    goalPlanningTitle = title
                    showGoalCreate = false
                }
            )
        }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let endFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            let height = endFrame.origin.y >= holoScreenHeight() ? 0 : endFrame.height
            withAnimation(.easeInOut(duration: duration)) {
                keyboardHeight = height
            }
        }
        #endif
        .swipeBackToDismiss { dismiss() }
        .task {
            // 等 Core Data 就绪，避免未就绪时 fetch 静默返回空、内容分批出现
            await CoreDataStack.shared.waitUntilReady()
            habitRepo.loadActiveHabits()
            await healthRepo.fetchTodayData()
            todoRepo.seedDailyRitualsForToday()
        }
    }

    private var legacyHeaderView: some View {
        ZStack {
            Text(String(localized: "今日看板"))
                .holoText(.sectionTitle)
                .foregroundColor(.holoToolText)

            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.holoToolText)
                        .frame(width: 36, height: 36)
                        .background(Color.holoToolSurface)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.holoToolBorder, lineWidth: 1))
                }

                Spacer()

                Text(todayString)
                    .holoText(.metadata)
                    .foregroundColor(.holoToolWarning)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.holoToolInset)
                    .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
    }

    // MARK: - 数值输入弹窗

    @ViewBuilder
    private func numericInputPopup(_ habit: Habit) -> some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .onTapGesture {
                    isInputFocused = false
                    editingHabit = nil
                }

            VStack(spacing: 20) {
                // 头部
                HStack {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(habit.habitColor.opacity(0.1))
                                .frame(width: 40, height: 40)
                            habit.iconImage(size: 18)
                                .foregroundColor(habit.habitColor)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(habit.name)
                                .holoText(.body)
                                .foregroundColor(.holoToolText)
                            Text(habit.unitText.isEmpty ? String(localized: "输入数值") : String(localized: "单位：\(habit.unitText)"))
                                .font(.holoTinyLabel)
                                .foregroundColor(.holoToolTextSecondary)
                        }
                    }
                    Spacer()
                    Button {
                        isInputFocused = false
                        editingHabit = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 24))
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }

                // 输入框
                TextField("0", text: $inputValue)
                    .focused($isInputFocused)
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                    #if canImport(UIKit)
                    .keyboardType(.decimalPad)
                    #endif
                    .padding(.vertical, 16)
                    .background(Color.holoToolBackground)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
                    .toolbar {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("完成") { isInputFocused = false }
                        }
                    }

                // 保存按钮
                Button {
                    saveNumericRecord(habit)
                } label: {
                    Text("保存")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(inputValue.isEmpty ? Color.gray.opacity(0.4) : habit.habitColor)
                        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
                }
                .disabled(inputValue.isEmpty)
            }
            .padding(24)
            .background(Color.holoToolSurface)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.xl))
            .shadow(color: .black.opacity(0.15), radius: 20, y: 8)
            .padding(.horizontal, 32)
        }
    }

    private func saveNumericRecord(_ habit: Habit) {
        guard let value = Double(inputValue) else { return }
        do {
            let firstOfToday = habitRepo.getTodayValue(for: habit) == nil
            _ = try habitRepo.addNumericRecord(for: habit, value: value)
            isInputFocused = false
            editingHabit = nil
            if firstOfToday && !habit.isBadHabit {
                HoloMotionFeedbackCenter.shared.completedHabit(habit.id)
            }
            HapticManager.light()
        } catch {
            Logger(subsystem: "com.holo.app", category: "UI").error("记录数值失败: \(error.localizedDescription)")
        }
    }
}

#Preview {
    DailyKanbanView()
}
