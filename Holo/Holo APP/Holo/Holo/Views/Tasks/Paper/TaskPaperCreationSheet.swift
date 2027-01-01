//
//  TaskPaperCreationSheet.swift
//  Holo
//
//  极速新建任务抽屉（P0-C 减负版，原型 07 / 08 / 09 屏）：
//  - 首屏极简：装饰完成圈 + 标题输入（键盘聚焦）+ 按需轻量摘要胶囊（时间/上下文/更多已填项）
//    + 固定底部工具行（时间与提醒 / 更多 / 固定「添加」按钮）。
//  - 不在首屏强迫判断轻重缓急，主按钮固定「添加」；普通新建未选象限保持 .unknown。
//  - 自然语言时间识别：显式手动修改或清除后，过期的异步回调绝不写回。
//  - 保存与提醒授权状态独立校验：通知未授权时明确告知「任务已保存。通知未开启，到时不会响铃。」
//

import SwiftUI
import UserNotifications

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

    @State private var pendingSubtasks: [String] = []
    @State private var pendingImages: [UIImage] = []

    /// 用户是否手动修改过时间（手动设置或点叉清除后，自然语言异步回调不再写回）
    @State private var userManuallyTouchedDate = false
    @State private var inputReading: TaskInputReading? = nil
    @State private var parseTask: Task<Void, Never>? = nil

    @State private var showTimeSheet = false
    @State private var showMoreSheet = false
    @State private var showDismissConfirm = false
    @State private var showClearDateRepeatAlert = false
    @State private var showNotificationDeniedNotice = false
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
    }

    private var hasUnsavedChanges: Bool {
        let hasPendingSub = pendingSubtasks.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !(draft.isBlank
            && selectedReminders.isEmpty
            && !hasRepeat
            && !hasPendingSub
            && pendingImages.isEmpty
            && selectedTimeWindow == .unspecified)
    }

    private var hasMoreAttributes: Bool {
        draft.importance != .unknown
            || draft.urgencyMode != .unknown
            || hasRepeat
            || !pendingSubtasks.isEmpty
            || !pendingImages.isEmpty
            || !draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var currentListName: String {
        guard let listID = draft.listID else { return String(localized: "收件箱") }
        return repository.findList(by: listID)?.name ?? String(localized: "收件箱")
    }

    private var currentListColorHex: String? {
        guard let listID = draft.listID else { return nil }
        return repository.findList(by: listID)?.color
    }

    private var hasAnySummaryChips: Bool {
        hasScheduleSummary || hasMoreAttributes
    }

    private var hasScheduleSummary: Bool {
        draft.hasDueDate || draft.hasPlannedRange || !selectedReminders.isEmpty || isStrongReminder
    }

    /// 紧凑高度：随内容精确贴合，不传 .medium 避免键盘弹起时拉出大片空白（原型 07 / 08 屏）
    private var compactSheetHeight: CGFloat {
        if pendingConflictMove != nil || conflictReport != nil {
            return 300
        }
        if hasAnySummaryChips {
            return 222
        }
        return 178
    }

    var body: some View {
        sheetBase
            .sheet(isPresented: $showTimeSheet) {
                timePickerSheet
            }
            .sheet(isPresented: $showMoreSheet) {
                TaskPaperCreationMoreSheet(
                    repository: repository,
                    draft: draft,
                    hasRepeat: $hasRepeat,
                    repeatType: $repeatType,
                    pendingSubtasks: $pendingSubtasks,
                    pendingImages: $pendingImages,
                    onOpenRepeatEditor: {
                        isTitleFocused = false
                        showTimeSheet = true
                    }
                )
            }
            .onChange(of: selectedReminders) { _, _ in draft.markEdited() }
            .onChange(of: hasRepeat) { _, _ in draft.markEdited() }
            .unsavedChangesAlert(
                isPresented: $showDismissConfirm,
                title: String(localized: "未保存的修改"),
                message: String(localized: "已有输入的内容还没有保存，确定要放弃吗？"),
                confirmTitle: String(localized: "放弃修改")
            ) {
                dismiss()
            }
            .unsavedChangesAlert(
                isPresented: $showClearDateRepeatAlert,
                title: String(localized: "清除时间？"),
                message: String(localized: "清除日期后，已设置的提醒与重复规则也会一并移除。"),
                confirmTitle: String(localized: "清除时间")
            ) {
                clearAllScheduleFields()
            }
            .alert(
                String(localized: "任务已保存"),
                isPresented: $showNotificationDeniedNotice
            ) {
                #if canImport(UIKit)
                Button(String(localized: "去设置")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                    dismiss()
                }
                #endif
                Button(String(localized: "暂时不用"), role: .cancel) {
                    dismiss()
                }
            } message: {
                Text(String(localized: "任务已保存。通知未开启，到时不会响铃。"))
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
            .presentationDetents([.height(compactSheetHeight)])
            .presentationDragIndicator(.visible)
    }

    // MARK: - 主体布局（原型 07 / 08 屏）

    private var sheetBase: some View {
        VStack(spacing: 0) {
            // 顶部栏：取消 + 新建任务
            ZStack {
                Text(String(localized: "新建任务"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.holoInkDeep)
                HStack {
                    Button(action: handleCancel) {
                        Text(String(localized: "取消"))
                            .font(.system(size: 15))
                            .foregroundStyle(Color.holoInkSoft)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .padding(.bottom, 2)

            VStack(alignment: .leading, spacing: 8) {
                titleInputRow
                if hasAnySummaryChips {
                    summaryChipsRow
                }
                conflictSection
            }
            .padding(.horizontal, 22)
            .padding(.top, 2)
            .padding(.bottom, 10)

            HoloHairlineDivider()
                .padding(.horizontal, 22)

            bottomToolBar
            Spacer(minLength: 0)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .interactiveDismissDisabled(hasUnsavedChanges)
        .sheetDismissGuard { handleCancel() }
        .onChange(of: draft.title) { _, value in
            if !value.isEmpty { onboardingTrace?.record(.input) }
        }
        .onAppear {
            onboardingTrace?.record(.ready)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                isTitleFocused = true
            }
        }
        .onDisappear {
            parseTask?.cancel()
        }
        .task(id: conflictCheckKey) {
            await refreshConflictReport()
        }
    }

    // MARK: - 1. 装饰完成圈 + 标题输入

    private var titleInputRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle()
                .strokeBorder(Color.holoToolBorder, lineWidth: 1.5)
                .frame(width: 22, height: 22)
                .padding(.top, 5)
                .accessibilityHidden(true)

            TextField(
                String(localized: "要做什么？"),
                text: Binding(
                    get: { draft.title },
                    set: { handleTitleChange($0) }
                ),
                axis: .vertical
            )
            .font(.holoEditorialSerifFixed(size: 21, bold: false))
            .foregroundStyle(Color.holoInkDeep)
            .tint(Color.holoToolAction)
            .lineLimit(1...3)
            .focused($isTitleFocused)
            .submitLabel(.done)
            .onSubmit { save() }
            .accessibilityIdentifier("taskCreationTitleField")
        }
        .padding(.vertical, 4)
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
            guard !Task.isCancelled && !userManuallyTouchedDate else { return }
            let reading = TaskInputReader.read(snapshotText, now: Date(), calendar: cal)
            guard !Task.isCancelled && !userManuallyTouchedDate else { return }
            withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                if let parsed = reading.date {
                    inputReading = reading
                    draft.hasDueDate = true
                    draft.dueDate = parsed
                    draft.dueIsAllDay = !reading.hasClock
                } else {
                    inputReading = nil
                    draft.hasDueDate = false
                }
            }
        }
    }

    // MARK: - 2. 轻量摘要胶囊行（已识别时间 / 上下文预填 / 更多已选项）

    private var summaryChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if hasScheduleSummary {
                    scheduleSummaryChip
                }

                if draft.importance != .unknown || draft.urgencyMode != .unknown {
                    let label = draft.previewQuadrant != .unclassified
                        ? draft.previewQuadrant.displayTitle
                        : String(localized: "已设分类")
                    summaryChip(icon: "square.grid.2x2", text: label) {
                        isTitleFocused = false
                        showMoreSheet = true
                    }
                }

                if hasRepeat {
                    summaryChip(icon: "repeat", text: repeatType.displayTitle) {
                        isTitleFocused = false
                        showTimeSheet = true
                    }
                }

                if !pendingSubtasks.isEmpty {
                    summaryChip(icon: "checklist", text: String(localized: "\(pendingSubtasks.count) 步")) {
                        isTitleFocused = false
                        showMoreSheet = true
                    }
                }

                if !pendingImages.isEmpty {
                    summaryChip(icon: "photo", text: String(localized: "\(pendingImages.count) 张图片")) {
                        isTitleFocused = false
                        showMoreSheet = true
                    }
                }

                if !draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    summaryChip(icon: "text.alignleft", text: String(localized: "有备注")) {
                        isTitleFocused = false
                        showMoreSheet = true
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .padding(.leading, 34)
    }

    private var scheduleSummaryChip: some View {
        HStack(spacing: 6) {
            Button {
                isTitleFocused = false
                showTimeSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: (!selectedReminders.isEmpty || isStrongReminder) ? "bell" : "calendar")
                        .font(.system(size: 11.5))
                    Text(unifiedTimeSummary)
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundStyle(Color.holoInkDeep)
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .background(Capsule().fill(Color.holoToolInset))
            }
            .buttonStyle(.plain)

            Button {
                HapticManager.selection()
                if hasRepeat || !selectedReminders.isEmpty || isStrongReminder {
                    showClearDateRepeatAlert = true
                } else {
                    clearAllScheduleFields()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.holoInkSoft)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.holoToolInset))
                    .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "清除时间"))
        }
    }

    private func clearAllScheduleFields() {
        parseTask?.cancel()
        userManuallyTouchedDate = true
        inputReading = nil
        draft.hasDueDate = false
        draft.hasPlannedRange = false
        selectedReminders.removeAll()
        isStrongReminder = false
        hasRepeat = false
        draft.markEdited()
    }

    private func summaryChip(icon: String, text: String, action: @escaping () -> Void) -> some View {
        Button {
            HapticManager.selection()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                Text(text)
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .foregroundStyle(Color.holoInkDeep)
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(Capsule().fill(Color.holoToolInset))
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
            base += " · " + String(localized: "提醒")
        }
        return base
    }

    // MARK: - 3. 固定底部工具行（方案 A：时间提醒 / 清单直出 / 补充 / 添加）

    private var bottomToolBar: some View {
        let lists = repository.allActiveLists().renderable
        let hasCustomList = draft.listID != nil
        return HStack(spacing: 10) {
            Button {
                HapticManager.selection()
                isTitleFocused = false
                showTimeSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .font(.system(size: 13.5))
                    Text(String(localized: "时间提醒"))
                        .font(.system(size: 13.5))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(hasScheduleSummary ? Color.holoInkDeep : Color.holoInkSoft)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(2)
            .accessibilityIdentifier("taskCreationTimeButton")

            Menu {
                Button {
                    HapticManager.selection()
                    draft.listID = nil
                    draft.markEdited()
                } label: {
                    if draft.listID == nil {
                        Label(String(localized: "收件箱（默认）"), systemImage: "checkmark")
                    } else {
                        Text(String(localized: "收件箱（默认）"))
                    }
                }

                if !lists.isEmpty {
                    Divider()
                    ForEach(lists, id: \.id) { list in
                        Button {
                            HapticManager.selection()
                            draft.listID = list.id
                            draft.markEdited()
                        } label: {
                            if draft.listID == list.id {
                                Label(list.name, systemImage: "checkmark")
                            } else {
                                Text(list.name)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(TaskPaperListColor.resolve(listID: draft.listID, colorHex: currentListColorHex))
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(currentListName)
                        .font(.system(size: 13, weight: hasCustomList ? .medium : .regular))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.holoInkFaint)
                }
                .foregroundStyle(hasCustomList ? Color.holoInkDeep : Color.holoInkSoft)
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(Capsule().fill(Color.holoToolInset))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 112, alignment: .leading)
            .accessibilityLabel(String(localized: "所属清单：\(currentListName)"))
            .accessibilityIdentifier("taskCreationListButton")

            Button {
                HapticManager.selection()
                isTitleFocused = false
                showMoreSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 13.5))
                    Text(String(localized: "补充"))
                        .font(.system(size: 13.5))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if hasMoreAttributes {
                        Circle()
                            .fill(Color.holoToolAction)
                            .frame(width: 5, height: 5)
                    }
                }
                .foregroundStyle(hasMoreAttributes ? Color.holoInkDeep : Color.holoInkSoft)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(2)
            .accessibilityIdentifier("taskCreationMoreButton")

            Spacer(minLength: 4)

            Button(action: save) {
                Text(String(localized: "添加"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.holoToolOnAction)
                    .padding(.horizontal, 18)
                    .frame(height: 38)
                    .background(
                        Capsule().fill(
                            (!draft.canSave || isSaving)
                                ? Color.holoToolAction.opacity(0.38)
                                : Color.holoToolAction
                        )
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(3)
            .disabled(!draft.canSave || isSaving)
            .accessibilityIdentifier("taskCreationSaveBar")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }

    // MARK: - 4. 时间与提醒子面板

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

    // MARK: - 5. 冲突轻提示

    @ViewBuilder
    private var conflictSection: some View {
        if let pendingMove = pendingConflictMove {
            TaskConflictPendingMoveView(label: pendingMove.label) {
                pendingConflictMove = nil
            }
        } else if let conflictReport {
            TaskConflictHintView(
                report: conflictReport,
                onSelect: handleConflictSuggestion,
                onKeepBoth: handleKeepBothConflict
            )
        }
    }

    private static let plannedTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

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
        onboardingTrace?.record(.save)
        isSaving = true

        let finalTitle: String
        if !userManuallyTouchedDate, let reading = inputReading, reading.date != nil {
            let stripped = reading.strippedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            finalTitle = stripped.isEmpty ? rawTitle : stripped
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
        let requestedReminder = !selectedReminders.isEmpty || isStrongReminder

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
                    checkItemTitles: subTitles,
                    strongReminder: isStrongReminder
                )
                createdTask = task
                for image in imagesToSave {
                    try? await repository.addAttachment(image: image, to: task)
                }
                HapticManager.success()
                onCreatedTask?(task)
                onSave?()
                isSaving = false
                NotificationCenter.default.post(
                    name: .taskExperienceCreated,
                    object: nil,
                    userInfo: ["id": task.id, "quadrant": quadrant]
                )

                // 保存成功与提醒授权状态分开验证（P0-D / G14.02）
                if requestedReminder {
                    let settings = await UNUserNotificationCenter.current().notificationSettings()
                    if settings.authorizationStatus == .denied || settings.authorizationStatus == .notDetermined {
                        showNotificationDeniedNotice = true
                        return
                    }
                }
                dismiss()
            } catch {
                onboardingTrace?.record(.failed)
                isSaving = false
                if createdTask != nil {
                    saveErrorMessage = String(localized: "任务已保存，但重复规则写入失败，可重试补全。")
                } else {
                    saveErrorMessage = String(localized: "没有保存成功，请重试")
                }
            }
        }
    }
}
