//
//  TaskCreationSheet.swift
//  Holo
//
//  新建任务弹层（2026-11-05 原型 task-quadrant-redesign 拍板重做）：
//  标题 + 重要性（重要/不重要）与紧急性（紧急/不紧急）两组分段 + 截止 chip + 主按钮。
//  分段默认全不选、可再点取消；任一未选 → 任务落待确认；
//  两组都选 → 主按钮「添加到「目标格名」」且底色跟随目标格深色，否则「添加」（绿）。
//  时间细节（提醒/重复）仍走 TaskDatePickerSheet；描述/清单等进详情再补。
//

import SwiftUI

struct TaskCreationSheet: View {
    @Environment(\.onboardingTrace) var onboardingTrace

    @ObservedObject var repository: TodoRepository

    @Environment(\.dismiss) private var dismiss

    @StateObject private var draft: TaskCreationDraft

    // MARK: 时间（截止·全天·提醒·重复，与详情同一弹窗编辑）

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
    @State private var showTimeSheet = false

    @State private var showDismissConfirm = false
    @State private var isSaving = false
    @State private var saveErrorMessage: String?
    /// 首次保存已建成的任务：后续步骤（重复规则）失败重试时跳过重建，杜绝重复任务（R11）
    @State private var createdTask: TodoTask? = nil

    // MARK: 冲突轻提示（方案 §4，本地规则，不拦保存）
    @State private var conflictCandidateId = UUID()
    @State private var conflictReport: TaskConflictReport?
    @State private var pendingConflictMove: PendingTaskConflictMove?
    @State private var dismissedConflictPairKey: String?
    @State private var selectedTimeWindow: TaskTimeWindow = .unspecified

    /// 纸感新建（融合 R4 + 新建习惯逻辑）；保留原 context 供纸感弹层使用
    private let initialContext: TaskCreationContext
    /// 保存成功回调（仅新建成功落库时调用，供新手引导 V6 接管完成页）
    private let onSave: (() -> Void)?
    private let onCreatedTask: ((TodoTask) -> Void)?

    init(
        repository: TodoRepository,
        context: TaskCreationContext = TaskCreationContext(),
        onCreatedTask: ((TodoTask) -> Void)? = nil,
        onSave: (() -> Void)? = nil
    ) {
        self.repository = repository
        self.initialContext = context
        self.onSave = onSave
        self.onCreatedTask = onCreatedTask
        _draft = StateObject(wrappedValue: TaskCreationDraft(context: context))
    }

    /// 跨模块便捷入口（避免 DailyKanban/Schedule 额外耦合 TaskCreationContext）
    init(
        repository: TodoRepository,
        defaultDueDate: Date?,
        dueIsAllDay: Bool = true,
        prefilledTitle: String? = nil,
        prefilledNote: String? = nil,
        prefilledPlannedRange: (start: Date, end: Date)? = nil,
        onCreatedTask: ((TodoTask) -> Void)? = nil,
        onSave: (() -> Void)? = nil
    ) {
        self.init(
            repository: repository,
            context: TaskCreationContext(
                dueDate: defaultDueDate,
                dueIsAllDay: dueIsAllDay,
                plannedStart: prefilledPlannedRange?.start,
                plannedEnd: prefilledPlannedRange?.end,
                prefilledTitle: prefilledTitle,
                prefilledNote: prefilledNote
            ),
            onCreatedTask: onCreatedTask,
            onSave: onSave
        )
    }

    /// 两轴都已判断（任一未选 → 落待确认）
    private var bothSelected: Bool {
        draft.importance != .unknown && draft.urgencyMode.isManual
    }

    private var hasUnsavedChanges: Bool {
        !(draft.isBlank && selectedReminders.isEmpty && !hasRepeat && selectedTimeWindow == .unspecified)
    }

    var body: some View {
        if TaskPaperFlag.isEnabled {
            TaskPaperCreationSheet(repository: repository, context: initialContext, onCreatedTask: onCreatedTask, onSave: onSave)
        } else {
            legacyBody
        }
    }

    private var legacyBody: some View {
        HoloSheetScaffold(
            title: String(localized: "新建任务"),
            onClose: handleCancel,
            primaryTitle: primaryButtonTitle,
            primaryAction: save,
            primaryDisabled: !draft.canSave || isSaving,
            primaryActionColor: primaryButtonColor,
            footerBackground: .holoToolBackground,
            footerShowsDivider: false,
            primaryIdentifier: "taskCreationSaveBar"
        ) {
            ScrollView(showsIndicators: false) {
                formContent
                    .padding(.horizontal, HoloSpacing.page)
                    .padding(.vertical, HoloSpacing.sm)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .sheetDismissGuard { handleCancel() }
        .onChange(of: draft.title) { _, value in
            if !value.isEmpty { onboardingTrace?.record(.input) }
        }
        .onAppear { onboardingTrace?.record(.ready) }
        .task(id: conflictCheckKey) {
            await refreshConflictReport()
        }
        .sheet(isPresented: $showTimeSheet) {
            TaskDatePickerSheet(
                dueDate: $draft.dueDate,
                isAllDay: Binding(
                    get: { draft.dueIsAllDay },
                    set: { draft.dueIsAllDay = $0; draft.markEdited() }
                ),
                hasDueDate: Binding(
                    get: { draft.hasDueDate },
                    set: { draft.hasDueDate = $0; draft.markEdited() }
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
        .onChange(of: selectedReminders) { _, _ in
            draft.markEdited()
        }
        .onChange(of: hasRepeat) { _, _ in
            draft.markEdited()
        }
        .unsavedChangesAlert(
            isPresented: $showDismissConfirm,
            title: String(localized: "未保存的修改"),
            message: String(localized: "已有输入的内容还没有保存，确定要关闭吗？"),
            confirmTitle: String(localized: "放弃修改")
        ) {
            dismiss()
        }
        // HoloSheetScaffold 撑满型壳，补全屏档避免冲突提示展开或大字号下内容受限（放 unsavedChangesAlert 外层防 iOS 17 死循环）
        .presentationDetents([.height(hasConflictBanner ? 446 : 372), .large])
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
    }

    private var formContent: some View {
        VStack(spacing: 0) {
            TextField(String(localized: "要做点什么?"), text: Binding(
                get: { draft.title },
                set: { draft.title = $0; draft.markEdited() }
            ))
            .holoText(.supporting)
            .foregroundStyle(Color.holoToolText)
            .padding(.horizontal, HoloSpacing.md)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                    .fill(Color.holoToolInset)
            )
            .submitLabel(.done)
            .onSubmit(save)

            VStack(spacing: 6) {
                TaskCreationTwoWaySegment(
                    first: (String(localized: "重要"), TaskImportance.p1),
                    second: (String(localized: "不重要"), TaskImportance.p3),
                    selection: Binding(
                        get: { draft.importance == .p1 || draft.importance == .p3 ? draft.importance : nil },
                        set: { draft.importance = $0 ?? .unknown; draft.markEdited() }
                    )
                )
                TaskCreationTwoWaySegment(
                    first: (String(localized: "紧急"), TaskUrgencyMode.p1),
                    second: (String(localized: "不紧急"), TaskUrgencyMode.p3),
                    selection: Binding(
                        get: { draft.urgencyMode == .p1 || draft.urgencyMode == .p3 ? draft.urgencyMode : nil },
                        set: { draft.urgencyMode = $0 ?? .unknown; draft.markEdited() }
                    )
                )
            }
            .padding(.top, 12)

            Button {
                showTimeSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11))
                    Text(dueChipText)
                        .monospacedDigit()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11))
                }
                .font(.system(size: 11))
                .foregroundColor(TaskQuadrantPalette.inkSecondary)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(TaskQuadrantPalette.fill))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(dueChipText)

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
    }

    // MARK: - 分段与按钮状态

    private var dueChipText: String {
        guard draft.hasDueDate else { return String(localized: "截止:") + String(localized: "未设置") }
        return String(localized: "截止:") + TaskCreationSheet.formatDue(draft.dueDate, isAllDay: draft.dueIsAllDay)
    }

    private var primaryButtonTitle: String {
        guard bothSelected else { return String(localized: "添加") }
        return String(localized: "添加到「\(draft.previewQuadrant.displayTitle)」")
    }

    private var primaryButtonColor: Color {
        return bothSelected ? draft.previewQuadrant.tintColor : TaskQuadrantPalette.addGreen
    }

    // MARK: - 格式化

    static func formatDue(_ date: Date, isAllDay: Bool) -> String {
        let calendar = TaskAnalyticsPeriod.makeCalendar()
        if calendar.isDateInToday(date) {
            return isAllDay ? String(localized: "今天") : String(localized: "今天") + " " + Self.timeString(date)
        }
        if calendar.isDateInTomorrow(date) {
            return isAllDay ? String(localized: "明天") : String(localized: "明天") + " " + Self.timeString(date)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate(isAllDay ? "M月d日" : "M月d日 HH:mm")
        return formatter.string(from: date)
    }

    private static func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    // MARK: - 动作

    private func handleCancel() {
        if hasUnsavedChanges {
            showDismissConfirm = true
        } else {
            dismiss()
        }
    }

    // MARK: - 冲突检查

    private var hasConflictBanner: Bool {
        pendingConflictMove != nil || conflictReport != nil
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
            }
            draft.markEdited()
            pendingConflictMove = nil
            dismissedConflictPairKey = nil
        case .task(let id):
            pendingConflictMove = PendingTaskConflictMove(
                taskId: id, dueDate: suggestion.newDueDate,
                window: suggestion.window, label: label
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
        guard let title = draft.submitTitle, draft.isPlannedRangeValid, !isSaving else { return }
        onboardingTrace?.record(.save)
        isSaving = true
        let quadrant = draft.previewQuadrant
        Task { @MainActor in
            do {
                // 主任务 + 计划时段同一次保存（原子，§7.2；重试续跑不重建，R11）
                let task: TodoTask
                if let createdTask {
                    task = createdTask
                } else {
                    task = try repository.createTask(
                        title: title,
                        description: nil,
                        list: draft.listID.flatMap { repository.findList(by: $0) },
                        importance: draft.importance,
                        urgencyMode: draft.urgencyMode,
                        dueDate: draft.hasDueDate ? draft.dueDate : nil,
                        isAllDay: draft.hasDueDate && draft.dueIsAllDay,
                        reminders: selectedReminders.isEmpty ? nil : selectedReminders,
                        checkItemTitles: nil,
                        plannedStart: draft.hasPlannedRange ? draft.plannedStart : nil,
                        plannedEnd: draft.hasPlannedRange ? draft.plannedEnd : nil,
                        timeWindow: selectedTimeWindow
                    )
                    createdTask = task
                    if !selectedReminders.isEmpty && isStrongReminder, task.isRenderable {
                        StrongReminderStore.shared.setTaskEnabled(task.id, enabled: true)
                        repository.rescheduleRemindersIfNeeded(for: task)
                    }
                    pendingConflictMove?.apply(using: repository)
                }

                // 重复规则（有截止日才有意义，与详情同一套规则创建）
                if hasRepeat && draft.hasDueDate {
                    _ = try repository.createRepeatRule(
                        type: repeatType,
                        for: task,
                        weekdays: repeatType == .custom ? Array(selectedWeekdays) : nil,
                        untilDate: endConditionType == .onDate ? repeatEndDate : nil
                    )
                    if repeatType == .monthly, let rule = task.repeatRule {
                        try repository.updateRepeatRuleMonthlyParams(
                            rule,
                            monthDay: monthlyRepeatMode == .dayOfMonth ? monthDay : nil,
                            monthWeekOrdinal: monthlyRepeatMode == .nthWeekday ? monthWeekOrdinal : nil,
                            monthWeekday: monthlyRepeatMode == .nthWeekday ? monthWeekday : nil,
                            untilCount: endConditionType == .afterCount ? repeatEndCount : nil
                        )
                    }
                }

                HapticManager.success()
                onCreatedTask?(task)
                onSave?()
                isSaving = false
                dismiss()
                // 统一创建回执：首页展开定位、容器切回任务页（底部+/统计页入口同样生效）
                NotificationCenter.default.post(
                    name: .taskExperienceCreated,
                    object: nil,
                    userInfo: ["id": task.id, "quadrant": quadrant]
                )
            } catch {
                onboardingTrace?.record(.failed)
                // 失败保留草稿可重试；已建成的主任务在重试中续跑不重建（§5.4/R11）
                isSaving = false
                saveErrorMessage = String(localized: "没有保存成功，请重试")
            }
        }
    }
}

// MARK: - 二选一分段（默认全不选、可再点取消）

/// 两档分段（原型 tqp-seg）：轨道浅底 + 白色选中块；
/// 点选中项取消选择（selection 置 nil）。
private struct TaskCreationTwoWaySegment<T: Equatable>: View {
    let first: (title: String, value: T)
    let second: (title: String, value: T)
    @Binding var selection: T?

    var body: some View {
        HStack(spacing: 0) {
            segmentItem(title: first.title, value: first.value)
            segmentItem(title: second.title, value: second.value)
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(TaskQuadrantPalette.fill)
        )
    }

    private func segmentItem(title: String, value: T) -> some View {
        let isSelected = selection == value
        return Button {
            HapticManager.selection()
            // 再点取消：已选中 → 置空；未选中 → 选中
            selection = isSelected ? nil : value
        } label: {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? TaskQuadrantPalette.ink : TaskQuadrantPalette.inkSecondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? TaskQuadrantPalette.segmentThumb : Color.clear)
                        .shadow(color: isSelected ? Color.black.opacity(0.12) : .clear, radius: 2, y: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
