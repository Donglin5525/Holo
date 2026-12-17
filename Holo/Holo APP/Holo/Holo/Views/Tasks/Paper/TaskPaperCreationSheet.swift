//
//  TaskPaperCreationSheet.swift
//  Holo
//
//  新建任务弹层（融合 R4「一句话」自然语言读取 + 新建习惯「纸笺题头 + 渐进折叠」逻辑）：
//  - 默认紧凑高度（360pt），打开即可一句话输入 + 回车直建；
//  - 实时识别「明天下午三点」等自然语言时间，下方浮出苔绿「已读懂」条，保存时剥离时间词；
//  - 快捷日期行（今天 / 明天 / 后天 / 选时间）+ 极简下划线两轴判断（重要/不重要 · 紧急/不紧急）；
//  - 清单、重复、提醒、时间段、备注收进细线「更多设置」折叠区（原地 Menu 选择，告别弹窗套弹窗）；
//  - 全页仅底部主按钮用朱砂色，其余收敛至暖墨与 0.5pt 发丝线。
//

import SwiftUI

struct TaskPaperCreationSheet: View {
    @Environment(\.onboardingTrace) var onboardingTrace
    @ObservedObject var repository: TodoRepository
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var draft: TaskCreationDraft

    // MARK: - 表单与折叠状态
    @State private var selectedReminders: Set<TaskReminder> = []
    @State private var isStrongReminder: Bool = false
    @State private var hasRepeat = false
    @State private var repeatType: RepeatType = .daily
    @State private var selectedWeekdays: Set<Weekday> = []
    @State private var monthDay: Int = 1
    @State private var monthWeekOrdinal: Int = 1
    @State private var monthWeekday: Weekday? = nil
    @State private var monthlyRepeatMode: MonthlyRepeatMode = .dayOfMonth
    @State private var endConditionType: EndConditionType = .never
    @State private var repeatEndDate: Date? = nil
    @State private var repeatEndCount: Int = 10

    /// 用户是否手动修改过时间（手动设置后自然语言识别不再覆盖）
    @State private var userManuallyTouchedDate = false
    /// 当前自然语言识别结果（用于「已读懂」条展示与保存时剥离时间词）
    @State private var inputReading: TaskInputReading? = nil
    @State private var parseTask: Task<Void, Never>? = nil

    @State private var expandedMoreSettings = false
    @State private var selectedDetent: PresentationDetent = .height(360)
    @State private var showTimeSheet = false
    @State private var showPlannedRangeSheet = false
    @State private var showDismissConfirm = false
    @State private var isSaving = false
    @State private var saveErrorMessage: String?
    @State private var createdTask: TodoTask? = nil
    @FocusState private var isTitleFocused: Bool

    // MARK: - 冲突轻提示（保留现有本地规则，不拦保存）
    @State private var conflictCandidateId = UUID()
    @State private var conflictReport: TaskConflictReport?
    @State private var pendingConflictMove: PendingTaskConflictMove?
    @State private var dismissedConflictPairKey: String?
    @State private var selectedTimeWindow: TaskTimeWindow = .unspecified

    private var calendar: Calendar { TaskAnalyticsPeriod.makeCalendar() }
    private let onSave: (() -> Void)?
    private let onCreatedTask: ((TodoTask) -> Void)?

    init(
        repository: TodoRepository,
        context: TaskCreationContext = TaskCreationContext(),
        onCreatedTask: ((TodoTask) -> Void)? = nil,
        onSave: (() -> Void)? = nil
    ) {
        self.repository = repository
        self.onSave = onSave
        self.onCreatedTask = onCreatedTask
        _draft = StateObject(wrappedValue: TaskCreationDraft(context: context))
        _userManuallyTouchedDate = State(initialValue: context.dueDate != nil)
    }

    private var bothSelected: Bool {
        draft.importance != .unknown && draft.urgencyMode.isManual
    }

    private var hasUnsavedChanges: Bool {
        !(draft.isBlank && selectedReminders.isEmpty && !hasRepeat && selectedTimeWindow == .unspecified)
    }

    private var hasConflictBanner: Bool {
        pendingConflictMove != nil || conflictReport != nil
    }

    var body: some View {
        sheetBase
            .sheet(isPresented: $showTimeSheet) {
                timePickerSheet
            }
            .sheet(isPresented: $showPlannedRangeSheet) {
                plannedRangePickerSheet
            }
            .onChange(of: selectedReminders) { _, _ in draft.markEdited() }
            .onChange(of: hasRepeat) { _, _ in draft.markEdited() }
            .unsavedChangesAlert(
                isPresented: $showDismissConfirm,
                title: String(localized: "未保存的修改"),
                message: String(localized: "已有输入的内容还没有保存，确定要关闭吗？"),
                confirmTitle: String(localized: "放弃修改")
            ) {
                dismiss()
            }
            .alert(
                String(localized: "没有保存成功"),
                isPresented: Binding(
                    get: { saveErrorMessage != nil },
                    set: { if !$0 { saveErrorMessage = nil } }
                )
            ) {
                Button(String(localized: "重试")) { save() }
                Button(String(localized: "知道了"), role: .cancel) {}
            } message: {
                Text(saveErrorMessage ?? String(localized: "请重试"))
            }
            .presentationDetents([.height(360), .height(500), .large], selection: $selectedDetent)
    }

    private var sheetBase: some View {
        HoloSheetScaffold(
            title: String(localized: "新建任务"),
            onClose: handleCancel,
            primaryTitle: primaryButtonTitle,
            primaryAction: save,
            primaryDisabled: !draft.canSave || isSaving,
            primaryActionColor: .holoToolAction,
            footerBackground: .holoToolBackground,
            footerShowsDivider: false,
            primaryIdentifier: "taskCreationSaveBar"
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    titleHeaderSection
                    quickDateRow
                    quadrantAxisRow
                    conflictSection
                    moreSettingsRow
                    if expandedMoreSettings {
                        moreSettingsContent
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .sheetDismissGuard { handleCancel() }
        .onChange(of: draft.title) { _, value in
            if !value.isEmpty { onboardingTrace?.record(.input) }
        }
        .onAppear { onboardingTrace?.record(.ready) }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                isTitleFocused = true
            }
            syncDetent()
        }
        .onDisappear {
            parseTask?.cancel()
        }
        .task(id: conflictCheckKey) {
            await refreshConflictReport()
        }
        .onChange(of: hasConflictBanner) { _, _ in
            syncDetent()
        }
    }

    private var timePickerSheet: some View {
        TaskDatePickerSheet(
            dueDate: $draft.dueDate,
            isAllDay: Binding(
                get: { draft.dueIsAllDay },
                set: {
                    draft.dueIsAllDay = $0
                    userManuallyTouchedDate = true
                    draft.markEdited()
                }
            ),
            hasDueDate: Binding(
                get: { draft.hasDueDate },
                set: {
                    draft.hasDueDate = $0
                    userManuallyTouchedDate = true
                    if !$0 { inputReading = nil }
                    draft.markEdited()
                }
            ),
            selectedReminders: $selectedReminders,
            hasRepeat: $hasRepeat,
            repeatType: $repeatType,
            selectedWeekdays: $selectedWeekdays,
            monthDay: $monthDay,
            monthWeekOrdinal: $monthWeekOrdinal,
            monthWeekday: $monthWeekday,
            monthlyRepeatMode: $monthlyRepeatMode,
            endConditionType: $endConditionType,
            repeatEndDate: $repeatEndDate,
            repeatEndCount: $repeatEndCount,
            strongReminderEnabled: $isStrongReminder
        )
    }

    private var plannedRangePickerSheet: some View {
        PlannedTimeRangeSheet(
            hasPlannedRange: Binding(
                get: { draft.hasPlannedRange },
                set: { draft.hasPlannedRange = $0; draft.markEdited() }
            ),
            plannedStart: Binding(
                get: { draft.plannedStart },
                set: { draft.plannedStart = $0; draft.markEdited() }
            ),
            plannedEnd: Binding(
                get: { draft.plannedEnd },
                set: { draft.plannedEnd = $0; draft.markEdited() }
            ),
            defaultDay: draft.hasDueDate ? draft.dueDate : nil,
            taskId: nil,
            taskTitle: draft.title,
            onPendingConflictMove: { move in
                pendingConflictMove = move
            }
        )
    }

    // MARK: - 1. 纸笺题头输入 + 实时自然语言「已读懂」

    private var titleHeaderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(
                String(localized: "要做点什么?"),
                text: Binding(
                    get: { draft.title },
                    set: { handleTitleChange($0) }
                ),
                axis: .vertical
            )
            .font(.holoEditorialSerifFixed(size: expandedMoreSettings ? 20 : 22, bold: true))
            .foregroundStyle(Color.holoInkDeep)
            .tint(Color.holoToolAction)
            .lineLimit(1...3)
            .focused($isTitleFocused)
            .submitLabel(.done)
            .onSubmit { save() }
            .padding(.vertical, 6)

            if let reading = inputReading, let parsedDate = reading.date, !userManuallyTouchedDate {
                HStack(spacing: 8) {
                    Text(String(localized: "已读懂"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(Color.holoChart3)
                    Text(TaskCreationSheet.formatDue(parsedDate, isAllDay: !reading.hasClock))
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkDeep)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(Color.holoChart3)
                                .frame(height: 1.2)
                                .offset(y: 2)
                        }
                    Spacer()
                    Button {
                        userManuallyTouchedDate = true
                        draft.hasDueDate = false
                        inputReading = nil
                        HapticManager.selection()
                    } label: {
                        Text(String(localized: "不设时间"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 4)
                .transition(.opacity)
            }

            HoloHairlineDivider()
        }
    }

    private func handleTitleChange(_ newValue: String) {
        // axis: .vertical 下软键盘/UITest 键入 "\n" 视为提交
        if newValue.contains("\n") {
            let cleaned = newValue.replacingOccurrences(of: "\n", with: "")
            draft.title = cleaned
            draft.markEdited()
            if draft.canSave {
                save()
            }
            return
        }

        draft.title = newValue
        draft.markEdited()

        parseTask?.cancel()
        guard !userManuallyTouchedDate else { return }

        let snapshotText = newValue
        let cal = calendar
        parseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let reading = TaskInputReader.read(snapshotText, now: Date(), calendar: cal)
            withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                if let parsed = reading.date {
                    inputReading = reading
                    draft.hasDueDate = true
                    draft.dueDate = parsed
                    draft.dueIsAllDay = !reading.hasClock
                } else {
                    inputReading = nil
                    if !userManuallyTouchedDate {
                        draft.hasDueDate = false
                    }
                }
            }
        }
    }

    // MARK: - 2. 快捷时间行（仿习惯单位胶囊，暖墨选中）

    private var quickDateRow: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    quickDateChip(title: String(localized: "今天"), offsetDays: 0)
                    quickDateChip(title: String(localized: "明天"), offsetDays: 1)
                    quickDateChip(title: String(localized: "后天"), offsetDays: 2)
                    customDateChip
                }
                .padding(.vertical, 12)
            }
            HoloHairlineDivider()
        }
    }

    private func quickDateChip(title: String, offsetDays: Int) -> some View {
        let nowStart = calendar.startOfDay(for: Date())
        let targetDay = calendar.date(byAdding: .day, value: offsetDays, to: nowStart) ?? nowStart
        let isSelected = draft.hasDueDate && draft.dueIsAllDay && calendar.isDate(draft.dueDate, inSameDayAs: targetDay)

        return Button {
            HapticManager.selection()
            userManuallyTouchedDate = true
            inputReading = nil
            if isSelected {
                draft.hasDueDate = false
            } else {
                draft.hasDueDate = true
                draft.dueIsAllDay = true
                draft.dueDate = targetDay
            }
            draft.markEdited()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolTextSecondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(
                    Capsule().fill(isSelected ? Color.holoInkDeep : Color.clear)
                )
                .overlay(
                    Capsule().strokeBorder(isSelected ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var customDateChip: some View {
        let showsCustomLabel: Bool = {
            guard draft.hasDueDate else { return false }
            if !draft.dueIsAllDay { return true }
            let nowStart = calendar.startOfDay(for: Date())
            for offset in 0...2 {
                if let d = calendar.date(byAdding: .day, value: offset, to: nowStart),
                   calendar.isDate(draft.dueDate, inSameDayAs: d) {
                    return false
                }
            }
            return true
        }()

        let label = showsCustomLabel
            ? TaskCreationSheet.formatDue(draft.dueDate, isAllDay: draft.dueIsAllDay)
            : String(localized: "选时间")

        return Button {
            isTitleFocused = false
            showTimeSheet = true
        } label: {
            HStack(spacing: 4) {
                Text(label)
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .font(.system(size: 13, weight: showsCustomLabel ? .semibold : .regular))
            .foregroundStyle(showsCustomLabel ? Color.holoToolBackground : Color.holoToolTextSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(
                Capsule().fill(showsCustomLabel ? Color.holoInkDeep : Color.clear)
            )
            .overlay(
                Capsule().strokeBorder(showsCustomLabel ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. 放进哪格（R4 极简下划线两轴判断）

    private var quadrantAxisRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                axisToggleButton(
                    title: String(localized: "重要"),
                    isSelected: draft.importance == .p1
                ) {
                    draft.importance = (draft.importance == .p1) ? .unknown : .p1
                    draft.markEdited()
                }
                axisToggleButton(
                    title: String(localized: "不重要"),
                    isSelected: draft.importance == .p3
                ) {
                    draft.importance = (draft.importance == .p3) ? .unknown : .p3
                    draft.markEdited()
                }
                .padding(.leading, 16)

                Rectangle()
                    .fill(Color.holoRuleStrong)
                    .frame(width: 0.5, height: 14)
                    .padding(.horizontal, 18)
                    .accessibilityHidden(true)

                axisToggleButton(
                    title: String(localized: "紧急"),
                    isSelected: draft.urgencyMode == .p1
                ) {
                    draft.urgencyMode = (draft.urgencyMode == .p1) ? .unknown : .p1
                    draft.markEdited()
                }
                axisToggleButton(
                    title: String(localized: "不紧急"),
                    isSelected: draft.urgencyMode == .p3
                ) {
                    draft.urgencyMode = (draft.urgencyMode == .p3) ? .unknown : .p3
                    draft.markEdited()
                }
                .padding(.leading, 16)

                Spacer(minLength: 0)
            }
            .frame(minHeight: 46)

            if bothSelected {
                Text(String(localized: "将放进「\(draft.previewQuadrant.displayTitle)」"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            }

            HoloHairlineDivider()
        }
    }

    private func axisToggleButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            HapticManager.selection()
            withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                action()
            }
        } label: {
            Text(title)
                .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoInkDeep : Color.holoInkSoft)
                .padding(.vertical, 10)
                .overlay(alignment: .bottom) {
                    if isSelected {
                        Rectangle()
                            .fill(Color.holoInkDeep)
                            .frame(height: 1.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 4. 冲突轻提示

    @ViewBuilder
    private var conflictSection: some View {
        if let pendingMove = pendingConflictMove {
            TaskConflictPendingMoveView(label: pendingMove.label) {
                pendingConflictMove = nil
            }
            .padding(.top, 10)
        } else if let conflictReport {
            TaskConflictHintView(
                report: conflictReport,
                onSelect: handleConflictSuggestion,
                onKeepBoth: handleKeepBothConflict
            )
            .padding(.top, 10)
        }
    }

    // MARK: - 5. 更多设置（完全沿用新建习惯的纸本细线折叠区）

    private var moreSettingsRow: some View {
        VStack(spacing: 0) {
            Button {
                isTitleFocused = false
                withAnimation(reduceMotion ? nil : HoloAnimation.standard) {
                    expandedMoreSettings.toggle()
                }
                HapticManager.selection()
                syncDetent()
            } label: {
                HStack(spacing: 8) {
                    Text(String(localized: "更多设置"))
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                    Spacer(minLength: 8)
                    Text(moreSettingsSummary)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .rotationEffect(.degrees(expandedMoreSettings ? 180 : 0))
                }
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("task.create.moreSettings")

            HoloHairlineDivider()
        }
    }

    private var moreSettingsSummary: String {
        var parts: [String] = []
        if let listID = draft.listID, let name = repository.findList(by: listID)?.name {
            parts.append(name)
        } else {
            parts.append(String(localized: "收件箱"))
        }
        if hasRepeat {
            parts.append(repeatType.displayTitle)
        }
        if !selectedReminders.isEmpty {
            parts.append(reminderSummary)
        }
        if draft.hasPlannedRange {
            parts.append(plannedRangeSummary)
        }
        if !draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(String(localized: "有备注"))
        }
        return parts.joined(separator: " · ")
    }

    private var moreSettingsContent: some View {
        VStack(spacing: 0) {
            // 清单（原生 Menu）
            listPickerRow
            HoloHairlineDivider()

            // 重复（原生 Menu）
            repeatPickerRow
            HoloHairlineDivider()

            // 提醒（原生 Menu）
            reminderPickerRow
            HoloHairlineDivider()

            // 时间段
            plannedRangeRow
            HoloHairlineDivider()

            // 备注（行内无框输入）
            noteRow
        }
    }

    private var listPickerRow: some View {
        let lists = repository.allActiveLists().renderable
        return HStack {
            Text(String(localized: "清单"))
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoToolText)
            Spacer()
            Picker(String(localized: "清单"), selection: Binding(
                get: { draft.listID },
                set: { draft.listID = $0; draft.markEdited() }
            )) {
                Text(String(localized: "收件箱")).tag(UUID?.none)
                ForEach(lists, id: \.id) { list in
                    Text(list.name).tag(Optional(list.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(draft.listID == nil ? Color.holoToolTextSecondary : Color.holoToolText)
        }
        .frame(minHeight: 48)
    }

    private var repeatPickerRow: some View {
        HStack {
            Text(String(localized: "重复"))
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoToolText)
            Spacer()
            Menu {
                Button(String(localized: "不重复")) {
                    hasRepeat = false
                    draft.markEdited()
                }
                Button(String(localized: "每天")) {
                    selectQuickRepeat(.daily)
                }
                Button(String(localized: "每周")) {
                    selectQuickRepeat(.weekly)
                }
                Button(String(localized: "每月")) {
                    selectQuickRepeat(.monthly)
                }
                Button(String(localized: "自定义…")) {
                    isTitleFocused = false
                    showTimeSheet = true
                }
            } label: {
                HStack(spacing: 4) {
                    Text(hasRepeat ? repeatType.displayTitle : String(localized: "不重复"))
                        .font(.system(size: 14))
                        .foregroundStyle(hasRepeat ? Color.holoToolText : Color.holoToolTextSecondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.holoInkFaint)
                }
                .frame(minHeight: 44)
            }
        }
        .frame(minHeight: 48)
    }

    private func selectQuickRepeat(_ type: RepeatType) {
        hasRepeat = true
        repeatType = type
        if !draft.hasDueDate {
            draft.hasDueDate = true
            draft.dueIsAllDay = true
            draft.dueDate = calendar.startOfDay(for: Date())
            userManuallyTouchedDate = true
        }
        draft.markEdited()
    }

    private var reminderPickerRow: some View {
        HStack {
            Text(String(localized: "提醒"))
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoToolText)
            Spacer()
            Menu {
                Button(String(localized: "不提醒")) {
                    selectedReminders.removeAll()
                    draft.markEdited()
                }
                ForEach(TaskReminder.presetOptions) { option in
                    Button(option.displayTitle) {
                        selectedReminders = [option]
                        if !draft.hasDueDate {
                            draft.hasDueDate = true
                            draft.dueIsAllDay = true
                            draft.dueDate = calendar.startOfDay(for: Date())
                            userManuallyTouchedDate = true
                        }
                        draft.markEdited()
                    }
                }
                Button(String(localized: "更多提醒…")) {
                    isTitleFocused = false
                    showTimeSheet = true
                }
            } label: {
                HStack(spacing: 4) {
                    Text(reminderSummary)
                        .font(.system(size: 14))
                        .foregroundStyle(selectedReminders.isEmpty ? Color.holoToolTextSecondary : Color.holoToolText)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.holoInkFaint)
                }
                .frame(minHeight: 44)
            }
        }
        .frame(minHeight: 48)
    }

    private var reminderSummary: String {
        if selectedReminders.isEmpty { return String(localized: "不提醒") }
        let sorted = selectedReminders.sorted { $0.offsetMinutes < $1.offsetMinutes }
        if sorted.count <= 2 {
            return sorted.map(\.displayTitle).joined(separator: "、")
        }
        return String(localized: "\(sorted.count) 个提醒")
    }

    private var plannedRangeRow: some View {
        Button {
            isTitleFocused = false
            showPlannedRangeSheet = true
        } label: {
            HStack {
                Text(String(localized: "时间段"))
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Text(draft.hasPlannedRange ? plannedRangeSummary : String(localized: "未设置"))
                    .font(.system(size: 14))
                    .monospacedDigit()
                    .foregroundStyle(draft.hasPlannedRange ? Color.holoToolText : Color.holoToolTextSecondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.holoInkFaint)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static let plannedTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var plannedRangeSummary: String {
        "\(Self.plannedTimeFormatter.string(from: draft.plannedStart))–\(Self.plannedTimeFormatter.string(from: draft.plannedEnd))"
    }

    private var noteRow: some View {
        TextField(
            String(localized: "补充一点备注（选填）"),
            text: Binding(
                get: { draft.note },
                set: { draft.note = $0; draft.markEdited() }
            ),
            axis: .vertical
        )
        .font(.system(size: 14.5))
        .foregroundStyle(Color.holoToolText)
        .tint(Color.holoToolAction)
        .lineLimit(1...4)
        .padding(.vertical, 13)
    }

    // MARK: - 高度自适应（同 AddHabitSheet.syncDetent）

    private func syncDetent() {
        let target: PresentationDetent
        if expandedMoreSettings {
            target = .large
        } else if hasConflictBanner {
            target = .height(500)
        } else {
            target = .height(360)
        }
        if selectedDetent != target {
            withAnimation(reduceMotion ? nil : HoloAnimation.standard) {
                selectedDetent = target
            }
        }
    }

    private var primaryButtonTitle: String {
        guard bothSelected else { return String(localized: "添加") }
        return String(localized: "添加到「\(draft.previewQuadrant.displayTitle)」")
    }

    // MARK: - 取消 / 冲突 / 保存

    private func handleCancel() {
        if hasUnsavedChanges {
            showDismissConfirm = true
        } else {
            dismiss()
        }
    }

    private var conflictCheckKey: String {
        let dueStamp = draft.hasDueDate ? Int(draft.dueDate.timeIntervalSince1970) : 0
        let plannedStamp = draft.hasPlannedRange
            ? "\(Int(draft.plannedStart.timeIntervalSince1970))-\(Int(draft.plannedEnd.timeIntervalSince1970))"
            : "0"
        return "\(draft.hasDueDate)|\(draft.dueIsAllDay)|\(dueStamp)|\(plannedStamp)|\(selectedTimeWindow.rawValue)|\(hasRepeat)"
    }

    private func refreshConflictReport() async {
        guard (draft.hasDueDate && !draft.dueIsAllDay) || draft.hasPlannedRange else {
            conflictReport = nil
            return
        }
        let input = TaskTimeInput(
            id: conflictCandidateId,
            title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "新任务") : draft.title,
            dueDate: draft.hasDueDate ? draft.dueDate : nil,
            isAllDay: draft.hasDueDate && draft.dueIsAllDay,
            plannedStart: draft.hasPlannedRange ? draft.plannedStart : nil,
            plannedEnd: draft.hasPlannedRange ? draft.plannedEnd : nil,
            timeWindow: selectedTimeWindow,
            hasRepeatRule: hasRepeat
        )
        let fetched = await TaskConflictService.shared.report(for: input)
        if let fetched,
           TaskConflictDismissalStore.pairKey(fetched.candidate, fetched.conflict.other) == dismissedConflictPairKey {
            conflictReport = nil
        } else {
            conflictReport = fetched
        }
    }

    private func handleConflictSuggestion(_ suggestion: TaskRescheduleSuggestion, label: String) {
        switch suggestion.target {
        case .task(let id) where id == conflictCandidateId:
            if draft.hasPlannedRange {
                let duration = max(draft.plannedEnd.timeIntervalSince(draft.plannedStart), 15 * 60)
                draft.plannedStart = suggestion.newDueDate
                draft.plannedEnd = min(
                    suggestion.newDueDate.addingTimeInterval(duration),
                    PlannedRangeContract.dayEnd(from: suggestion.newDueDate, calendar: .current)
                )
            } else {
                draft.hasDueDate = true
                draft.dueIsAllDay = false
                draft.dueDate = suggestion.newDueDate
                selectedTimeWindow = suggestion.window
                userManuallyTouchedDate = true
            }
            draft.markEdited()
            pendingConflictMove = nil
            dismissedConflictPairKey = nil
        case .task(let id):
            pendingConflictMove = PendingTaskConflictMove(
                taskId: id,
                dueDate: suggestion.newDueDate,
                window: suggestion.window,
                label: label
            )
            conflictReport = nil
        case .calendar:
            break
        }
    }

    private func handleKeepBothConflict() {
        if let report = conflictReport {
            dismissedConflictPairKey = TaskConflictDismissalStore.pairKey(report.candidate, report.conflict.other)
        }
        conflictReport = nil
    }

    private func save() {
        guard let rawTitle = draft.submitTitle, draft.isPlannedRangeValid, !isSaving else { return }
        onboardingTrace?.record(.save)
        isSaving = true

        // 若时间来自自然语言识别且用户未手动改过，则剥离时间词
        let finalTitle: String
        if !userManuallyTouchedDate, let reading = inputReading, reading.date != nil {
            finalTitle = reading.strippedTitle
        } else {
            finalTitle = rawTitle
        }

        let quadrant = draft.previewQuadrant
        let repeatConfig: TaskCreationSubmitter.RepeatConfig? = hasRepeat ? .init(
            type: repeatType,
            weekdays: selectedWeekdays,
            endCondition: endConditionType,
            endDate: repeatEndDate,
            endCount: repeatEndCount,
            monthlyMode: monthlyRepeatMode,
            monthDay: monthDay,
            monthWeekOrdinal: monthWeekOrdinal,
            monthWeekday: monthWeekday
        ) : nil

        Task { @MainActor in
            do {
                let submitter = TaskCreationSubmitter(repository: repository)
                let task = try submitter.submit(
                    draft: draft,
                    title: finalTitle,
                    reminders: selectedReminders,
                    repeat: repeatConfig,
                    timeWindow: selectedTimeWindow,
                    pendingMove: pendingConflictMove,
                    existing: createdTask
                )
                createdTask = task
                if !selectedReminders.isEmpty && isStrongReminder {
                    StrongReminderStore.shared.setTaskEnabled(task.id, enabled: true)
                    repository.rescheduleRemindersIfNeeded(for: task)
                }
                HapticManager.success()
                onCreatedTask?(task)
                onSave?()
                isSaving = false
                dismiss()
                NotificationCenter.default.post(
                    name: .taskExperienceCreated,
                    object: nil,
                    userInfo: ["id": task.id, "quadrant": quadrant]
                )
            } catch {
                onboardingTrace?.record(.failed)
                isSaving = false
                saveErrorMessage = String(localized: "没有保存成功，请重试")
            }
        }
    }
}
