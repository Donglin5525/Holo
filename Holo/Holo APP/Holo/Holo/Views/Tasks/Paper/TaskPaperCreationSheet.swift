//
//  TaskPaperCreationSheet.swift
//  Holo
//
//  极速新建任务抽屉（纸感无卡重构，全 App 统一入口）：
//  - 默认紧凑一屏：标题（含实时自然语言「已读懂」）+ 快捷时间胶囊 + 下划线两轴 + 清单 + 底部轻工具栏。
//  - 点击「时间与提醒 ›」拉起统一 TaskDatePickerSheet（合二为一管理全天/具体时刻/时间段/提醒/强提醒/重复）。
//  - 底部轻工具栏（备注 / 子任务 / 附件 / 重复）默认全收起不占地，点击原地展开、告别弹窗套弹窗。
//  - 全页仅底部主按钮用朱砂色；所有标签与按钮强制单行防折行。
//

import SwiftUI
import PhotosUI

struct TaskPaperCreationSheet: View {
    @Environment(\.onboardingTrace) var onboardingTrace
    @ObservedObject var repository: TodoRepository
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var draft: TaskCreationDraft

    // MARK: - 表单状态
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

    // MARK: - 底部轻工具栏原地展开态
    private enum InlineTool: String, CaseIterable {
        case note, subtask, attachment, repeatRule
    }
    @State private var expandedTools: Set<InlineTool> = []
    @State private var pendingSubtasks: [String] = []
    @State private var newSubtaskTitle: String = ""
    @State private var pendingImages: [UIImage] = []
    @State private var showPhotoPicker = false
    @State private var selectedPhotos: [PhotosPickerItem] = []

    /// 用户是否手动修改过时间（手动设置后自然语言识别不再覆盖）
    @State private var userManuallyTouchedDate = false
    @State private var inputReading: TaskInputReading? = nil
    @State private var parseTask: Task<Void, Never>? = nil

    @State private var selectedDetent: PresentationDetent = .height(390)
    @State private var showTimeSheet = false
    @State private var showDismissConfirm = false
    @State private var isSaving = false
    @State private var saveErrorMessage: String?
    @State private var createdTask: TodoTask? = nil
    @FocusState private var isTitleFocused: Bool

    // MARK: - 冲突轻提示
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
        _userManuallyTouchedDate = State(initialValue: context.dueDate != nil || context.plannedStart != nil)
        let hasInitialNote = !(context.prefilledNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        _expandedTools = State(initialValue: hasInitialNote ? [.note] : [])
    }

    private var bothSelected: Bool {
        draft.importance != .unknown && draft.urgencyMode.isManual
    }

    private var hasUnsavedChanges: Bool {
        let hasPendingSub = pendingSubtasks.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || !newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !(draft.isBlank
            && selectedReminders.isEmpty
            && !hasRepeat
            && !hasPendingSub
            && pendingImages.isEmpty
            && selectedTimeWindow == .unspecified)
    }

    private var hasConflictBanner: Bool {
        pendingConflictMove != nil || conflictReport != nil
    }

    var body: some View {
        sheetBase
            .sheet(isPresented: $showTimeSheet) {
                timePickerSheet
            }
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $selectedPhotos,
                maxSelectionCount: max(0, 9 - pendingImages.count),
                matching: .images,
                photoLibrary: .shared()
            )
            .onChange(of: selectedPhotos) { _, items in
                loadPhotos(items)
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
            .presentationDetents([.height(390), .height(540), .large], selection: $selectedDetent)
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
                    conflictSection
                    quadrantAxisRow
                    listPickerRow
                    HoloHairlineDivider()
                    quickToolbarRow
                    expandedToolsContent
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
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
        .onChange(of: hasConflictBanner) { _, _ in syncDetent() }
        .onChange(of: expandedTools) { _, _ in syncDetent() }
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
            strongReminderEnabled: $isStrongReminder,
            hasPlannedRange: Binding(
                get: { draft.hasPlannedRange },
                set: {
                    draft.hasPlannedRange = $0
                    userManuallyTouchedDate = true
                    draft.markEdited()
                }
            ),
            plannedStart: Binding(
                get: { draft.plannedStart },
                set: {
                    draft.plannedStart = $0
                    userManuallyTouchedDate = true
                    draft.markEdited()
                }
            ),
            plannedEnd: Binding(
                get: { draft.plannedEnd },
                set: {
                    draft.plannedEnd = $0
                    userManuallyTouchedDate = true
                    draft.markEdited()
                }
            ),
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
            .font(.holoEditorialSerifFixed(size: expandedTools.isEmpty ? 22 : 20, bold: true))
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
                        .tracking(1.0)
                        .foregroundStyle(Color.holoChart3)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(TaskCreationSheet.formatDue(parsedDate, isAllDay: !reading.hasClock))
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkDeep)
                        .lineLimit(1)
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
                        draft.hasPlannedRange = false
                        selectedReminders.removeAll()
                        isStrongReminder = false
                        inputReading = nil
                        HapticManager.selection()
                    } label: {
                        Text(String(localized: "不设时间"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoInkSoft)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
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

    // MARK: - 2. 快捷时间行

    private var quickDateRow: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    quickDateChip(title: String(localized: "今天"), offsetDays: 0)
                    quickDateChip(title: String(localized: "明天"), offsetDays: 1)
                    quickDateChip(title: String(localized: "后天"), offsetDays: 2)
                    unifiedTimeChip
                }
                .padding(.vertical, 12)
            }
            HoloHairlineDivider()
        }
    }

    private func quickDateChip(title: String, offsetDays: Int) -> some View {
        let nowStart = calendar.startOfDay(for: Date())
        let targetDay = calendar.date(byAdding: .day, value: offsetDays, to: nowStart) ?? nowStart
        let isSelected = draft.hasDueDate && draft.dueIsAllDay && !draft.hasPlannedRange
            && calendar.isDate(draft.dueDate, inSameDayAs: targetDay)

        return Button {
            HapticManager.selection()
            userManuallyTouchedDate = true
            inputReading = nil
            if isSelected {
                draft.hasDueDate = false
                draft.hasPlannedRange = false
                selectedReminders.removeAll()
                isStrongReminder = false
            } else {
                let oldDay = draft.dueDate
                if draft.hasDueDate && !selectedReminders.isEmpty {
                    selectedReminders = TaskReminderDateSync.shiftAbsoluteReminders(
                        selectedReminders,
                        from: oldDay,
                        to: targetDay,
                        calendar: calendar
                    )
                }
                draft.hasDueDate = true
                draft.dueIsAllDay = true
                draft.hasPlannedRange = false
                draft.dueDate = targetDay
            }
            draft.markEdited()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolTextSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(Capsule().fill(isSelected ? Color.holoInkDeep : Color.clear))
                .overlay(Capsule().strokeBorder(isSelected ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var unifiedTimeChip: some View {
        let hasRichSchedule: Bool = {
            if draft.hasPlannedRange { return true }
            if !selectedReminders.isEmpty || isStrongReminder { return true }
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

        let label = hasRichSchedule ? unifiedTimeSummary : String(localized: "时间与提醒")

        return Button {
            isTitleFocused = false
            showTimeSheet = true
        } label: {
            HStack(spacing: 4) {
                Text(label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .font(.system(size: 13, weight: hasRichSchedule ? .semibold : .regular))
            .foregroundStyle(hasRichSchedule ? Color.holoToolBackground : Color.holoToolTextSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(Capsule().fill(hasRichSchedule ? Color.holoInkDeep : Color.clear))
            .overlay(Capsule().strokeBorder(hasRichSchedule ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    private var unifiedTimeSummary: String {
        var base: String
        if draft.hasPlannedRange {
            let dayPart = TaskCreationSheet.formatDue(draft.plannedStart, isAllDay: true)
            let rangePart = "\(Self.plannedTimeFormatter.string(from: draft.plannedStart))–\(Self.plannedTimeFormatter.string(from: draft.plannedEnd))"
            base = "\(dayPart) \(rangePart)"
        } else if draft.hasDueDate {
            base = TaskCreationSheet.formatDue(draft.dueDate, isAllDay: draft.dueIsAllDay)
        } else {
            base = String(localized: "时间与提醒")
        }
        if isStrongReminder {
            base += " · " + String(localized: "强提醒")
        } else if !selectedReminders.isEmpty {
            base += " · " + String(localized: "有提醒")
        }
        return base
    }

    // MARK: - 3. 轻重缓急两轴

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
                .padding(.leading, 14)

                Rectangle()
                    .fill(Color.holoRuleStrong)
                    .frame(width: 0.5, height: 14)
                    .padding(.horizontal, 16)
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
                .padding(.leading, 14)

                Spacer(minLength: 0)
            }
            .frame(minHeight: 46)

            if bothSelected {
                Text(String(localized: "将放进「\(draft.previewQuadrant.displayTitle)」"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }

            HoloHairlineDivider()
        }
    }

    private func axisToggleButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            HapticManager.selection()
            withAnimation(reduceMotion ? nil : HoloAnimation.quick) { action() }
        } label: {
            Text(title)
                .font(.system(size: 14.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoInkDeep : Color.holoInkSoft)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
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

    // MARK: - 4. 清单内联选择

    private var listPickerRow: some View {
        let lists = repository.allActiveLists().renderable
        return HStack {
            Text(String(localized: "清单"))
                .font(.system(size: 14))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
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
            .tint(Color.holoToolText)
        }
        .frame(minHeight: 46)
    }

    // MARK: - 5. 冲突轻提示

    @ViewBuilder
    private var conflictSection: some View {
        if let pendingMove = pendingConflictMove {
            TaskConflictPendingMoveView(label: pendingMove.label) {
                pendingConflictMove = nil
            }
            .padding(.top, 8)
        } else if let conflictReport {
            TaskConflictHintView(
                report: conflictReport,
                onSelect: handleConflictSuggestion,
                onKeepBoth: handleKeepBothConflict
            )
            .padding(.top, 8)
        }
    }

    // MARK: - 6. 底部轻工具栏（原地展开，不弹窗套弹窗）

    private var quickToolbarRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                toolButton(
                    tool: .note,
                    icon: "text.alignleft",
                    title: String(localized: "备注"),
                    hasValue: !draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    count: nil
                )
                toolButton(
                    tool: .subtask,
                    icon: "checklist",
                    title: String(localized: "子任务"),
                    hasValue: !pendingSubtasks.isEmpty,
                    count: pendingSubtasks.isEmpty ? nil : pendingSubtasks.count
                )
                toolButton(
                    tool: .attachment,
                    icon: "paperclip",
                    title: String(localized: "附件"),
                    hasValue: !pendingImages.isEmpty,
                    count: pendingImages.isEmpty ? nil : pendingImages.count
                )
                toolButton(
                    tool: .repeatRule,
                    icon: "repeat",
                    title: hasRepeat ? repeatType.displayTitle : String(localized: "重复"),
                    hasValue: hasRepeat,
                    count: nil
                )
            }
            .padding(.vertical, 10)
        }
    }

    private func toolButton(
        tool: InlineTool,
        icon: String,
        title: String,
        hasValue: Bool,
        count: Int?
    ) -> some View {
        let isExpanded = expandedTools.contains(tool)
        return Button {
            HapticManager.selection()
            isTitleFocused = false
            withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                if isExpanded {
                    expandedTools.remove(tool)
                } else {
                    expandedTools.insert(tool)
                }
            }
        } label: {
            HStack(spacing: 5) {
                if isExpanded || hasValue {
                    Circle()
                        .fill(Color.holoInkDeep)
                        .frame(width: 5, height: 5)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .medium))
                }
                Text(count.map { "\(title) \($0)" } ?? title)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .font(.system(size: 12.5, weight: (isExpanded || hasValue) ? .semibold : .regular))
            .foregroundStyle((isExpanded || hasValue) ? Color.holoToolText : Color.holoToolTextSecondary)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isExpanded ? Color.holoToolInset : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var expandedToolsContent: some View {
        if expandedTools.contains(.note) {
            VStack(alignment: .leading, spacing: 6) {
                HoloHairlineDivider()
                Text(String(localized: "备注"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.top, 10)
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
                .padding(.bottom, 10)
            }
        }

        if expandedTools.contains(.subtask) {
            VStack(alignment: .leading, spacing: 8) {
                HoloHairlineDivider()
                HStack {
                    Text(String(localized: "子任务"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    if !pendingSubtasks.isEmpty {
                        Text("\(pendingSubtasks.count) 项")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }
                .padding(.top, 10)

                ForEach(Array(pendingSubtasks.enumerated()), id: \.offset) { idx, item in
                    HStack(spacing: 10) {
                        Circle()
                            .strokeBorder(Color.holoToolBorder, lineWidth: 1.25)
                            .frame(width: 16, height: 16)
                        Text(item)
                            .font(.system(size: 14))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            pendingSubtasks.remove(at: idx)
                        } label: {
                            Text(String(localized: "移除"))
                                .font(.system(size: 12))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }

                HStack(spacing: 8) {
                    TextField(String(localized: "输入一步并回车…"), text: $newSubtaskTitle)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolText)
                        .tint(Color.holoToolAction)
                        .submitLabel(.done)
                        .onSubmit { appendPendingSubtask() }
                    Button(String(localized: "添加")) {
                        appendPendingSubtask()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.bottom, 10)
            }
        }

        if expandedTools.contains(.attachment) {
            VStack(alignment: .leading, spacing: 8) {
                HoloHairlineDivider()
                HStack {
                    Text(String(localized: "附件"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    Text("\(pendingImages.count) / 9")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .padding(.top, 10)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pendingImages.enumerated()), id: \.offset) { index, image in
                            ZStack(alignment: .topTrailing) {
                                #if canImport(UIKit)
                                Image(uiImage: image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                #else
                                Image(nsImage: image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                #endif
                                Button {
                                    pendingImages.remove(at: index)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 18, height: 18)
                                        .background(Circle().fill(Color.black.opacity(0.65)))
                                }
                                .buttonStyle(.plain)
                                .padding(3)
                            }
                        }

                        if pendingImages.count < 9 {
                            Button {
                                showPhotoPicker = true
                            } label: {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                    .foregroundStyle(Color.holoToolBorder)
                                    .frame(width: 64, height: 64)
                                    .overlay(
                                        Image(systemName: "plus")
                                            .font(.system(size: 18, weight: .medium))
                                            .foregroundStyle(Color.holoToolTextSecondary)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
        }

        if expandedTools.contains(.repeatRule) {
            VStack(alignment: .leading, spacing: 8) {
                HoloHairlineDivider()
                Text(String(localized: "重复周期"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.top, 10)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        quickRepeatChip(title: String(localized: "不重复"), isSelected: !hasRepeat) {
                            hasRepeat = false
                            draft.markEdited()
                        }
                        quickRepeatChip(title: String(localized: "每天"), isSelected: hasRepeat && repeatType == .daily) {
                            selectQuickRepeat(.daily)
                        }
                        quickRepeatChip(title: String(localized: "每周"), isSelected: hasRepeat && repeatType == .weekly) {
                            selectQuickRepeat(.weekly)
                        }
                        quickRepeatChip(title: String(localized: "每月"), isSelected: hasRepeat && repeatType == .monthly) {
                            selectQuickRepeat(.monthly)
                        }
                        quickRepeatChip(title: String(localized: "每年"), isSelected: hasRepeat && repeatType == .yearly) {
                            selectQuickRepeat(.yearly)
                        }
                        quickRepeatChip(title: String(localized: "自定义…"), isSelected: false) {
                            isTitleFocused = false
                            showTimeSheet = true
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private func quickRepeatChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            HapticManager.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 11)
                .frame(minHeight: 28)
                .background(Capsule().fill(isSelected ? Color.holoInkDeep : Color.clear))
                .overlay(Capsule().strokeBorder(isSelected ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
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

    private func appendPendingSubtask() {
        let trimmed = newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingSubtasks.append(trimmed)
        newSubtaskTitle = ""
        draft.markEdited()
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task { @MainActor in
            selectedPhotos = []
            for item in items {
                let outcome = await PhotoLibraryImageLoader.loadImageData(from: item)
                if case .data(let data) = outcome, let img = UIImage(data: data) {
                    if pendingImages.count < 9 {
                        pendingImages.append(img)
                    }
                }
            }
        }
    }

    private static let plannedTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    // MARK: - 高度自适应

    private func syncDetent() {
        let target: PresentationDetent
        if !expandedTools.isEmpty {
            target = expandedTools.count >= 2 ? .large : .height(540)
        } else if hasConflictBanner {
            target = .height(540)
        } else {
            target = .height(390)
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
                draft.dueDate = draft.plannedStart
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
        appendPendingSubtask()
        onboardingTrace?.record(.save)
        isSaving = true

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

        let subTitles = pendingSubtasks.isEmpty ? nil : pendingSubtasks
        let imagesToSave = pendingImages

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
                    existing: createdTask,
                    checkItemTitles: subTitles
                )
                createdTask = task
                if !selectedReminders.isEmpty && isStrongReminder {
                    StrongReminderStore.shared.setTaskEnabled(task.id, enabled: true)
                    repository.rescheduleRemindersIfNeeded(for: task)
                }
                for image in imagesToSave {
                    try? await repository.addAttachment(image: image, to: task)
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
