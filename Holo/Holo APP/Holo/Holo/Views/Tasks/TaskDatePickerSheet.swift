//
//  TaskDatePickerSheet.swift
//  Holo
//
//  统一「时间与提醒」面板（任务新建与详情共用，纸感无卡重构）：
//  - 单一日期源：顶部定好唯一日期，下方三选一（全天 / 具体时刻 / 时间段）。
//  - 彻底合并原「时间（截止）」与「时间段」双弹窗；日期变更时自动同步绝对提醒与时间段。
//  - 提醒严格锚定任务日，消除第二套日期滚轮；未设提醒直接打开强提醒时自动补全默认提醒。
//  - 草稿确认制：「确定」一次性写回，「取消」/下滑关闭完全回滚。
//

import SwiftUI

/// 任务统一「时间与提醒」弹窗
struct TaskDatePickerSheet: View {
    @Environment(\.dismiss) var dismiss

    // MARK: - Bindings（只在「确定」时写回；init 时拷入草稿）

    @Binding var dueDate: Date
    @Binding var isAllDay: Bool
    @Binding var hasDueDate: Bool
    @Binding var selectedReminders: Set<TaskReminder>
    @Binding var hasRepeat: Bool
    @Binding var repeatType: RepeatType
    @Binding var selectedWeekdays: Set<Weekday>
    @Binding var monthDay: Int
    @Binding var monthWeekOrdinal: Int
    @Binding var monthWeekday: Weekday?
    @Binding var monthlyRepeatMode: MonthlyRepeatMode
    @Binding var endConditionType: EndConditionType
    @Binding var repeatEndDate: Date?
    @Binding var repeatEndCount: Int
    var strongReminderEnabled: Binding<Bool>?

    // 可选的时间段绑定（统一时间面板模式）
    var hasPlannedRange: Binding<Bool>?
    var plannedStart: Binding<Date>?
    var plannedEnd: Binding<Date>?
    var taskId: UUID? = nil
    var taskTitle: String = ""
    var onPendingConflictMove: ((PendingTaskConflictMove?) -> Void)? = nil

    // MARK: - 草稿 State

    @State private var draftDueDate: Date
    @State private var draftHasDueDate: Bool
    @State private var draftTimeMode: TaskUnifiedTimeMode
    @State private var draftPlannedStart: Date
    @State private var draftPlannedEnd: Date
    @State private var draftReminders: Set<TaskReminder>
    @State private var draftStrongReminder: Bool
    @State private var draftHasRepeat: Bool
    @State private var draftRepeatType: RepeatType
    @State private var draftSelectedWeekdays: Set<Weekday>
    @State private var draftMonthDay: Int
    @State private var draftMonthWeekOrdinal: Int
    @State private var draftMonthWeekday: Weekday?
    @State private var draftMonthlyRepeatMode: MonthlyRepeatMode
    @State private var draftEndConditionType: EndConditionType
    @State private var draftRepeatEndDate: Date?
    @State private var draftRepeatEndCount: Int

    @State private var showFullCalendar = false
    @State private var showEndDatePicker = false
    @State private var syncNoticeText: String? = nil

    // 冲突轻提示（时间段 / 具体时刻）
    @State private var fallbackCandidateId = UUID()
    @State private var conflictReport: TaskConflictReport? = nil
    @State private var draftPendingConflictMove: PendingTaskConflictMove? = nil
    @State private var dismissedPairKey: String? = nil

    private var calendar: Calendar { Calendar.current }
    private var supportsTimeRange: Bool { hasPlannedRange != nil && plannedStart != nil && plannedEnd != nil }

    init(
        dueDate: Binding<Date>,
        isAllDay: Binding<Bool>,
        hasDueDate: Binding<Bool>,
        selectedReminders: Binding<Set<TaskReminder>>,
        hasRepeat: Binding<Bool>,
        repeatType: Binding<RepeatType>,
        selectedWeekdays: Binding<Set<Weekday>>,
        monthDay: Binding<Int>,
        monthWeekOrdinal: Binding<Int>,
        monthWeekday: Binding<Weekday?>,
        monthlyRepeatMode: Binding<MonthlyRepeatMode>,
        endConditionType: Binding<EndConditionType>,
        repeatEndDate: Binding<Date?>,
        repeatEndCount: Binding<Int>,
        strongReminderEnabled: Binding<Bool>? = nil,
        hasPlannedRange: Binding<Bool>? = nil,
        plannedStart: Binding<Date>? = nil,
        plannedEnd: Binding<Date>? = nil,
        taskId: UUID? = nil,
        taskTitle: String = "",
        onPendingConflictMove: ((PendingTaskConflictMove?) -> Void)? = nil
    ) {
        self._dueDate = dueDate
        self._isAllDay = isAllDay
        self._hasDueDate = hasDueDate
        self._selectedReminders = selectedReminders
        self._hasRepeat = hasRepeat
        self._repeatType = repeatType
        self._selectedWeekdays = selectedWeekdays
        self._monthDay = monthDay
        self._monthWeekOrdinal = monthWeekOrdinal
        self._monthWeekday = monthWeekday
        self._monthlyRepeatMode = monthlyRepeatMode
        self._endConditionType = endConditionType
        self._repeatEndDate = repeatEndDate
        self._repeatEndCount = repeatEndCount
        self.strongReminderEnabled = strongReminderEnabled
        self.hasPlannedRange = hasPlannedRange
        self.plannedStart = plannedStart
        self.plannedEnd = plannedEnd
        self.taskId = taskId
        self.taskTitle = taskTitle
        self.onPendingConflictMove = onPendingConflictMove

        let initialHasRange = hasPlannedRange?.wrappedValue ?? false
        let initialDue = dueDate.wrappedValue
        let initialMode = TaskReminderDateSync.resolveMode(
            hasDueDate: hasDueDate.wrappedValue,
            isAllDay: isAllDay.wrappedValue,
            hasPlannedRange: initialHasRange
        )
        let cal = Calendar.current
        let defaultRange = TaskPlannedTimeDefaults.defaultRange(
            on: initialHasRange ? (plannedStart?.wrappedValue ?? initialDue) : initialDue,
            from: Date(),
            calendar: cal
        )
        let initStart = initialHasRange ? (plannedStart?.wrappedValue ?? defaultRange.start) : defaultRange.start
        let initEnd = initialHasRange ? (plannedEnd?.wrappedValue ?? defaultRange.end) : defaultRange.end

        self._draftDueDate = State(initialValue: initialHasRange ? initStart : initialDue)
        self._draftHasDueDate = State(initialValue: hasDueDate.wrappedValue || initialHasRange)
        self._draftTimeMode = State(initialValue: initialMode)
        self._draftPlannedStart = State(initialValue: initStart)
        self._draftPlannedEnd = State(initialValue: initEnd)
        self._draftReminders = State(initialValue: selectedReminders.wrappedValue)
        self._draftStrongReminder = State(initialValue: strongReminderEnabled?.wrappedValue ?? false)
        self._draftHasRepeat = State(initialValue: hasRepeat.wrappedValue)
        self._draftRepeatType = State(initialValue: repeatType.wrappedValue)
        self._draftSelectedWeekdays = State(initialValue: selectedWeekdays.wrappedValue)
        self._draftMonthDay = State(initialValue: monthDay.wrappedValue)
        self._draftMonthWeekOrdinal = State(initialValue: monthWeekOrdinal.wrappedValue)
        self._draftMonthWeekday = State(initialValue: monthWeekday.wrappedValue)
        self._draftMonthlyRepeatMode = State(initialValue: monthlyRepeatMode.wrappedValue)
        self._draftEndConditionType = State(initialValue: endConditionType.wrappedValue)
        self._draftRepeatEndDate = State(initialValue: repeatEndDate.wrappedValue)
        self._draftRepeatEndCount = State(initialValue: repeatEndCount.wrappedValue)
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ZStack {
                Color.holoToolBackground.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        dateAndModeSection
                        HoloHairlineDivider()
                        reminderSection
                        if draftHasDueDate {
                            HoloHairlineDivider()
                            repeatSection
                        }
                    }
                    .padding(.horizontal, HoloSpacing.page)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                    .holoContentFittedSheet(navigationBar: true)
                }
            }
            .navigationTitle("时间与提醒")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .holoMacSheetHeader(String(localized: "时间与提醒")) {
                HoloMacSheetPrimaryButton(title: String(localized: "确定")) {
                    commitAndDismiss()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { commitAndDismiss() }
                        .foregroundStyle(Color.holoToolAction)
                        .fontWeight(.semibold)
                }
            }
            #endif
        }
        .presentationDragIndicator(.visible)
        .onChange(of: draftReminders) { _, newValue in
            if newValue.isEmpty && draftStrongReminder {
                draftStrongReminder = false
            }
        }
        .task(id: conflictCheckKey) {
            await refreshConflictReport()
        }
    }

    // MARK: - 提交

    private func commitAndDismiss() {
        if !draftHasDueDate {
            hasDueDate = false
            isAllDay = true
            hasPlannedRange?.wrappedValue = false
            selectedReminders = draftReminders.filter { $0.isAbsolute }
            hasRepeat = false
            strongReminderEnabled?.wrappedValue = false
        } else {
            switch draftTimeMode {
            case .allDay:
                hasDueDate = true
                isAllDay = true
                dueDate = calendar.startOfDay(for: draftDueDate)
                hasPlannedRange?.wrappedValue = false
            case .exactTime:
                hasDueDate = true
                isAllDay = false
                dueDate = draftDueDate
                hasPlannedRange?.wrappedValue = false
            case .timeRange:
                let clampedEnd = min(
                    max(draftPlannedEnd, draftPlannedStart.addingTimeInterval(15 * 60)),
                    PlannedRangeContract.dayEnd(from: draftPlannedStart, calendar: calendar)
                )
                hasDueDate = true
                isAllDay = false
                dueDate = draftPlannedStart
                hasPlannedRange?.wrappedValue = true
                plannedStart?.wrappedValue = draftPlannedStart
                plannedEnd?.wrappedValue = clampedEnd
            }
            selectedReminders = draftReminders
            hasRepeat = draftHasRepeat
            repeatType = draftRepeatType
            selectedWeekdays = draftSelectedWeekdays
            monthDay = draftMonthDay
            monthWeekOrdinal = draftMonthWeekOrdinal
            monthWeekday = draftMonthWeekday
            monthlyRepeatMode = draftMonthlyRepeatMode
            endConditionType = draftEndConditionType
            repeatEndDate = draftRepeatEndDate
            repeatEndCount = draftRepeatEndCount
            strongReminderEnabled?.wrappedValue = draftReminders.isEmpty ? false : draftStrongReminder
        }
        onPendingConflictMove?(draftPendingConflictMove)
        dismiss()
    }

    // MARK: - 1. 单一日期源 + 三选一形态

    private var dateAndModeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: HoloSpacing.sm) {
                Text("日期")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer()

                if draftHasDueDate {
                    Button {
                        HapticManager.selection()
                        draftHasDueDate = false
                        draftHasRepeat = false
                        draftReminders.removeAll()
                        draftStrongReminder = false
                        syncNoticeText = nil
                        conflictReport = nil
                    } label: {
                        Text("清除")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(minHeight: 34)

            // 快捷日期胶囊
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    quickDateChip(title: String(localized: "今天"), offsetDays: 0)
                    quickDateChip(title: String(localized: "明天"), offsetDays: 1)
                    quickDateChip(title: String(localized: "后天"), offsetDays: 2)
                    quickDateChip(title: String(localized: "下周"), offsetDays: 7)
                    Button {
                        HapticManager.selection()
                        if !draftHasDueDate {
                            draftHasDueDate = true
                            draftDueDate = calendar.startOfDay(for: Date())
                        }
                        withAnimation(HoloAnimation.quick) {
                            showFullCalendar.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(showFullCalendar ? String(localized: "收起日历") : String(localized: "选日期"))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Image(systemName: showFullCalendar ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .font(.system(size: 12.5, weight: showFullCalendar ? .semibold : .regular))
                        .foregroundStyle(showFullCalendar ? Color.holoToolBackground : Color.holoToolText)
                        .padding(.horizontal, 11)
                        .frame(minHeight: 30)
                        .background(Capsule().fill(showFullCalendar ? Color.holoInkDeep : Color.clear))
                        .overlay(Capsule().strokeBorder(showFullCalendar ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }

            if draftHasDueDate {
                // 近 7 天横向日期格（单手一点即改期）
                weekStrip

                if showFullCalendar {
                    DatePicker(
                        "",
                        selection: Binding(
                            get: { draftDueDate },
                            set: { applyNewDay($0) }
                        ),
                        displayedComponents: .date
                    )
                    #if canImport(UIKit)
                    .datePickerStyle(.graphical)
                    #else
                    .datePickerStyle(.automatic)
                    #endif
                    .tint(.holoToolAction)
                    .environment(\.locale, SeedLanguage.current.displayLocale)
                }

                // 三选一形态（全天 / 具体时刻 / 时间段）
                timeModeSegment

                if draftTimeMode == .exactTime {
                    exactTimeControls
                } else if draftTimeMode == .timeRange {
                    timeRangeControls
                }

                if let pendingMove = draftPendingConflictMove {
                    TaskConflictPendingMoveView(label: pendingMove.label) {
                        draftPendingConflictMove = nil
                    }
                } else if let conflictReport {
                    TaskConflictHintView(
                        report: conflictReport,
                        onSelect: handleConflictSuggestion,
                        onKeepBoth: handleKeepBothConflict
                    )
                }
            } else {
                Text("未设日期时，任务会留在待安排中。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.bottom, 2)
            }
        }
        .padding(.vertical, 16)
    }

    private var weekStrip: some View {
        let todayStart = calendar.startOfDay(for: Date())
        let days: [Date] = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: todayStart) }
        return HStack(spacing: 4) {
            ForEach(days, id: \.self) { day in
                let isSelected = calendar.isDate(draftDueDate, inSameDayAs: day)
                Button {
                    HapticManager.selection()
                    applyNewDay(day)
                } label: {
                    VStack(spacing: 2) {
                        Text(Self.weekdayShort(day))
                            .font(.system(size: 10.5))
                            .foregroundStyle(isSelected ? Color.holoToolBackground.opacity(0.8) : Color.holoToolTextSecondary)
                        Text("\(calendar.component(.day, from: day))")
                            .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? Color.holoInkDeep : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var timeModeSegment: some View {
        let modes: [TaskUnifiedTimeMode] = supportsTimeRange
            ? [.allDay, .exactTime, .timeRange]
            : [.allDay, .exactTime]

        return HStack(spacing: 2) {
            ForEach(modes, id: \.self) { mode in
                let isSelected = draftTimeMode == mode
                Button {
                    HapticManager.selection()
                    switchTimeMode(to: mode)
                } label: {
                    Text(mode.displayTitle)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.holoToolText : Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color.holoToolBackground : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSelected ? Color.holoToolBorder : Color.clear, lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.holoToolInset)
        )
    }

    private var exactTimeControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("任务时刻")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer()
                DatePicker(
                    "",
                    selection: $draftDueDate,
                    displayedComponents: .hourAndMinute
                )
                .labelsHidden()
                .tint(.holoToolAction)
                .environment(\.locale, SeedLanguage.current.displayLocale)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([9, 14, 18, 20], id: \.self) { hour in
                        let isSelected = calendar.component(.hour, from: draftDueDate) == hour
                            && calendar.component(.minute, from: draftDueDate) == 0
                        Button {
                            HapticManager.selection()
                            if let updated = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: draftDueDate) {
                                draftDueDate = updated
                            }
                        } label: {
                            Text(String(format: "%02d:00", hour))
                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolText)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 28)
                                .background(Capsule().fill(isSelected ? Color.holoInkDeep : Color.holoToolBackground))
                                .overlay(Capsule().strokeBorder(isSelected ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                .fill(Color.holoToolInset)
        )
    }

    private var timeRangeControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                DatePicker(
                    "",
                    selection: Binding(
                        get: { draftPlannedStart },
                        set: { newStart in
                            let aligned = TaskReminderDateSync.combining(day: draftDueDate, time: newStart, calendar: calendar)
                            let oldDuration = max(draftPlannedEnd.timeIntervalSince(draftPlannedStart), 15 * 60)
                            draftPlannedStart = aligned
                            let rawEnd = aligned.addingTimeInterval(oldDuration)
                            draftPlannedEnd = min(rawEnd, PlannedRangeContract.dayEnd(from: aligned, calendar: calendar))
                            draftDueDate = aligned
                        }
                    ),
                    displayedComponents: .hourAndMinute
                )
                .labelsHidden()
                .tint(.holoToolAction)
                .environment(\.locale, SeedLanguage.current.displayLocale)

                Text("至")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: true, vertical: false)

                DatePicker(
                    "",
                    selection: Binding(
                        get: { draftPlannedEnd },
                        set: { newEnd in
                            let aligned = TaskReminderDateSync.combining(day: draftDueDate, time: newEnd, calendar: calendar)
                            let minEnd = draftPlannedStart.addingTimeInterval(15 * 60)
                            let dayEnd = PlannedRangeContract.dayEnd(from: draftPlannedStart, calendar: calendar)
                            draftPlannedEnd = min(max(aligned, minEnd), dayEnd)
                        }
                    ),
                    displayedComponents: .hourAndMinute
                )
                .labelsHidden()
                .tint(.holoToolAction)
                .environment(\.locale, SeedLanguage.current.displayLocale)

                Spacer(minLength: 0)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([(30, "30 分钟"), (60, "1 小时"), (90, "1.5 小时"), (120, "2 小时")], id: \.0) { mins, label in
                        let currentMins = Int(draftPlannedEnd.timeIntervalSince(draftPlannedStart) / 60)
                        let isSelected = currentMins == mins
                        Button {
                            HapticManager.selection()
                            let rawEnd = draftPlannedStart.addingTimeInterval(TimeInterval(mins * 60))
                            draftPlannedEnd = min(rawEnd, PlannedRangeContract.dayEnd(from: draftPlannedStart, calendar: calendar))
                        } label: {
                            Text(label)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolText)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 28)
                                .background(Capsule().fill(isSelected ? Color.holoInkDeep : Color.holoToolBackground))
                                .overlay(Capsule().strokeBorder(isSelected ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                .fill(Color.holoToolInset)
        )
    }

    // MARK: - 2. 提醒与强提醒

    private var reminderSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let notice = syncNoticeText {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                    Text(notice)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundStyle(Color.holoSuccessText)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.holoSuccessLight)
                )
            }

            if !draftHasDueDate {
                VStack(alignment: .leading, spacing: 8) {
                    Text("提醒")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                    Text("提醒严格跟随任务日期，不再单独选第二套日期。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Button {
                        HapticManager.selection()
                        draftHasDueDate = true
                        draftTimeMode = .allDay
                        draftDueDate = calendar.startOfDay(for: Date())
                        let def = TaskReminderDateSync.defaultReminderForStrongReminder(
                            mode: .allDay,
                            anchorDay: draftDueDate
                        )
                        draftReminders.insert(def)
                    } label: {
                        Text("设为今天并提醒")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolBackground)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 30)
                            .background(Capsule().fill(Color.holoInkDeep))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                TaskReminderEditor(
                    mode: draftTimeMode == .allDay ? .absolute : .relative,
                    anchorDate: draftTimeMode == .timeRange ? draftPlannedStart : draftDueDate,
                    isTimeRange: draftTimeMode == .timeRange,
                    reminders: $draftReminders
                )

                if StrongReminderScheduler.isPlatformSupported, strongReminderEnabled != nil {
                    HoloHairlineDivider()
                    StrongReminderToggleRow(
                        isEnabled: $draftStrongReminder,
                        isDisabled: draftReminders.isEmpty,
                        showSummaryLink: true,
                        onAutoEnableReminder: {
                            if draftReminders.isEmpty {
                                let auto = TaskReminderDateSync.defaultReminderForStrongReminder(
                                    mode: draftTimeMode,
                                    anchorDay: draftTimeMode == .timeRange ? draftPlannedStart : draftDueDate,
                                    calendar: calendar
                                )
                                draftReminders.insert(auto)
                            }
                        }
                    )
                }
            }
        }
        .padding(.vertical, 16)
    }

    // MARK: - 3. 重复

    private var repeatSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: HoloSpacing.sm) {
                Text("重复")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if draftHasRepeat {
                    Text(draftRepeatType.displayTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolBackground)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.holoInkDeep))
                }

                Spacer()

                Toggle("", isOn: $draftHasRepeat)
                    .labelsHidden()
                    .tint(.holoToolAction)
            }

            if draftHasRepeat {
                repeatTypeSelector
                if draftRepeatType == .custom {
                    customOptionsView
                }
                if draftRepeatType == .monthly {
                    monthlyOptionsView
                }
                endConditionView
            }
        }
        .padding(.vertical, 16)
    }

    private var repeatTypeSelector: some View {
        FlowLayout(spacing: HoloSpacing.xs) {
            ForEach([RepeatType.daily, .weekly, .monthly, .yearly, .custom], id: \.self) { type in
                RepeatTypeChip(
                    type: type,
                    isSelected: draftRepeatType == type,
                    onTap: {
                        withAnimation(HoloAnimation.quick) {
                            draftRepeatType = type
                            if type == .custom && draftSelectedWeekdays.isEmpty {
                                draftSelectedWeekdays = [.monday, .tuesday, .wednesday, .thursday, .friday]
                            }
                        }
                    }
                )
            }
        }
    }

    private var customOptionsView: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Button {
                withAnimation(HoloAnimation.quick) {
                    let workdays: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
                    draftSelectedWeekdays = (draftSelectedWeekdays == workdays) ? [] : workdays
                }
            } label: {
                Text("工作日")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isWorkdaysSelected ? Color.holoToolBackground : Color.holoToolText)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Capsule().fill(isWorkdaysSelected ? Color.holoInkDeep : Color.clear))
                    .overlay(Capsule().strokeBorder(isWorkdaysSelected ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)

            HStack(spacing: HoloSpacing.xs) {
                ForEach(weekdayOrder, id: \.self) { weekday in
                    WeekdayChip(
                        weekday: weekday,
                        isSelected: draftSelectedWeekdays.contains(weekday),
                        onTap: {
                            withAnimation(HoloAnimation.quick) {
                                if draftSelectedWeekdays.contains(weekday) {
                                    draftSelectedWeekdays.remove(weekday)
                                } else {
                                    draftSelectedWeekdays.insert(weekday)
                                }
                            }
                        }
                    )
                }
            }
        }
    }

    private var weekdayOrder: [Weekday] {
        [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]
    }

    private var isWorkdaysSelected: Bool {
        draftSelectedWeekdays == Set([Weekday.monday, .tuesday, .wednesday, .thursday, .friday])
    }

    private var monthlyOptionsView: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(spacing: HoloSpacing.sm) {
                ForEach([MonthlyRepeatMode.dayOfMonth, .nthWeekday], id: \.self) { mode in
                    Button {
                        withAnimation(HoloAnimation.quick) {
                            draftMonthlyRepeatMode = mode
                            if mode == .nthWeekday && draftMonthWeekday == nil {
                                draftMonthWeekday = .thursday
                            }
                        }
                    } label: {
                        Text(mode.displayTitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(draftMonthlyRepeatMode == mode ? Color.holoToolBackground : Color.holoToolText)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 28)
                            .background(Capsule().fill(draftMonthlyRepeatMode == mode ? Color.holoInkDeep : Color.clear))
                            .overlay(Capsule().strokeBorder(draftMonthlyRepeatMode == mode ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }

            if draftMonthlyRepeatMode == .dayOfMonth {
                HStack(spacing: HoloSpacing.xs) {
                    Text("每月")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Picker("", selection: $draftMonthDay) {
                        ForEach(1...31, id: \.self) { day in
                            Text("\(day)").tag(day)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(.holoToolAction)
                    Text("日")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
            } else {
                HStack(spacing: HoloSpacing.xs) {
                    Text("每月第")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Picker("", selection: $draftMonthWeekOrdinal) {
                        ForEach(1...5, id: \.self) { ordinal in
                            Text(ordinalText(ordinal)).tag(ordinal)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(.holoToolAction)
                    Picker("", selection: $draftMonthWeekday) {
                        ForEach(weekdayOrder, id: \.self) { weekday in
                            Text(weekday.displayTitle).tag(weekday as Weekday?)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(.holoToolAction)
                }
            }
        }
    }

    private func ordinalText(_ ordinal: Int) -> String {
        let names = ["", String(localized: "一"), String(localized: "二"), String(localized: "三"), String(localized: "四"), String(localized: "五")]
        return ordinal < names.count ? names[ordinal] : "\(ordinal)"
    }

    private var endConditionView: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("结束条件")
                .font(.system(size: 12.5))
                .foregroundStyle(Color.holoToolTextSecondary)

            HStack(spacing: HoloSpacing.sm) {
                ForEach([EndConditionType.never, .onDate, .afterCount], id: \.self) { type in
                    Button {
                        withAnimation(HoloAnimation.quick) {
                            draftEndConditionType = type
                            if type == .onDate && draftRepeatEndDate == nil {
                                draftRepeatEndDate = calendar.date(byAdding: .month, value: 1, to: Date())
                            }
                        }
                    } label: {
                        Text(type.displayTitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(draftEndConditionType == type ? Color.holoToolBackground : Color.holoToolText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 28)
                            .background(Capsule().fill(draftEndConditionType == type ? Color.holoInkDeep : Color.clear))
                            .overlay(Capsule().strokeBorder(draftEndConditionType == type ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }

            if draftEndConditionType == .onDate {
                HStack {
                    Text(formattedEndDate)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    Button("选择") {
                        showEndDatePicker = true
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.holoToolAction)
                }
                .sheet(isPresented: $showEndDatePicker) {
                    endDatePickerSheet
                }
            } else if draftEndConditionType == .afterCount {
                HStack {
                    Text("重复")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Picker("", selection: $draftRepeatEndCount) {
                        ForEach(1...100, id: \.self) { count in
                            Text("\(count)").tag(count)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(.holoToolAction)
                    Text("次后结束")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
            }
        }
    }

    // MARK: - 日期/模式联动

    private func quickDateChip(title: String, offsetDays: Int) -> some View {
        let nowStart = calendar.startOfDay(for: Date())
        let targetDay = calendar.date(byAdding: .day, value: offsetDays, to: nowStart) ?? nowStart
        let isSelected = draftHasDueDate && calendar.isDate(draftDueDate, inSameDayAs: targetDay)

        return Button {
            HapticManager.selection()
            if !draftHasDueDate {
                draftHasDueDate = true
                draftDueDate = targetDay
                let aligned = TaskReminderDateSync.alignPlannedRange(
                    start: draftPlannedStart,
                    end: draftPlannedEnd,
                    to: targetDay,
                    calendar: calendar
                )
                draftPlannedStart = aligned.start
                draftPlannedEnd = aligned.end
            } else {
                applyNewDay(targetDay)
            }
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(Capsule().fill(isSelected ? Color.holoInkDeep : Color.clear))
                .overlay(Capsule().strokeBorder(isSelected ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    private func applyNewDay(_ targetDay: Date) {
        let oldDay = draftDueDate
        let shiftedDate = TaskReminderDateSync.combining(day: targetDay, time: draftDueDate, calendar: calendar)
        let dayChanged = !calendar.isDate(oldDay, inSameDayAs: targetDay)
        draftHasDueDate = true
        draftDueDate = shiftedDate

        let aligned = TaskReminderDateSync.alignPlannedRange(
            start: draftPlannedStart,
            end: draftPlannedEnd,
            to: targetDay,
            calendar: calendar
        )
        draftPlannedStart = aligned.start
        draftPlannedEnd = aligned.end

        if dayChanged && !draftReminders.isEmpty {
            draftReminders = TaskReminderDateSync.shiftAbsoluteReminders(
                draftReminders,
                from: oldDay,
                to: targetDay,
                calendar: calendar
            )
            syncNoticeText = String(localized: "提醒已同步至 \(Self.shortDateString(targetDay))")
        }
    }

    private func switchTimeMode(to mode: TaskUnifiedTimeMode) {
        guard mode != draftTimeMode else { return }
        let oldMode = draftTimeMode
        draftTimeMode = mode

        if mode == .exactTime && oldMode == .allDay {
            if draftDueDate == calendar.startOfDay(for: draftDueDate) {
                draftDueDate = TaskDetailTimeDefault.timedDate(from: draftDueDate, calendar: calendar)
            }
        } else if mode == .timeRange {
            if oldMode == .exactTime {
                let rawEnd = draftDueDate.addingTimeInterval(3600)
                draftPlannedStart = draftDueDate
                draftPlannedEnd = min(rawEnd, PlannedRangeContract.dayEnd(from: draftDueDate, calendar: calendar))
            } else {
                let aligned = TaskReminderDateSync.alignPlannedRange(
                    start: draftPlannedStart,
                    end: draftPlannedEnd,
                    to: draftDueDate,
                    calendar: calendar
                )
                draftPlannedStart = aligned.start
                draftPlannedEnd = aligned.end
            }
            draftDueDate = draftPlannedStart
        }

        // 在全天 ↔ 带时刻之间切换时清理不匹配的预设提醒，保留自定义绝对提醒
        let hadReminders = !draftReminders.isEmpty
        if mode == .allDay {
            draftReminders = draftReminders.filter { $0.isAbsolute }
        } else if oldMode == .allDay {
            let presetKeys = Set([0, -1].flatMap { offset -> [Int] in
                [(9, 0), (18, 0), (20, 0)].compactMap { h, m in
                    let d = TaskReminderDateSync.anchoredCustomTriggerDate(anchorDay: draftDueDate, dayDelta: offset, hour: h, minute: m, calendar: calendar)
                    return Int(d.timeIntervalSince1970 / 60)
                }
            })
            draftReminders = draftReminders.filter { reminder in
                guard reminder.isAbsolute, let date = reminder.triggerDate else { return true }
                return !presetKeys.contains(Int(date.timeIntervalSince1970 / 60))
            }
        }
        if (hadReminders || draftStrongReminder) && draftReminders.isEmpty {
            let auto = TaskReminderDateSync.defaultReminderForStrongReminder(
                mode: mode,
                anchorDay: mode == .timeRange ? draftPlannedStart : draftDueDate,
                calendar: calendar
            )
            draftReminders.insert(auto)
        }
    }

    // MARK: - 冲突检测

    private var conflictCheckKey: String {
        let active = draftHasDueDate && (draftTimeMode == .exactTime || draftTimeMode == .timeRange)
        guard active else { return "off" }
        return "\(draftTimeMode.rawValue)|\(Int(draftDueDate.timeIntervalSince1970))|\(Int(draftPlannedStart.timeIntervalSince1970))|\(Int(draftPlannedEnd.timeIntervalSince1970))|\(draftHasRepeat)"
    }

    private func refreshConflictReport() async {
        guard draftHasDueDate, draftTimeMode != .allDay else {
            conflictReport = nil
            return
        }
        let input = TaskTimeInput(
            id: taskId ?? fallbackCandidateId,
            title: taskTitle.isEmpty ? String(localized: "任务") : taskTitle,
            dueDate: draftDueDate,
            isAllDay: false,
            plannedStart: draftTimeMode == .timeRange ? draftPlannedStart : nil,
            plannedEnd: draftTimeMode == .timeRange ? draftPlannedEnd : nil,
            timeWindow: .unspecified,
            hasRepeatRule: draftHasRepeat
        )
        let fetched = await TaskConflictService.shared.report(for: input)
        if let fetched,
           TaskConflictDismissalStore.pairKey(fetched.candidate, fetched.conflict.other) == dismissedPairKey {
            conflictReport = nil
        } else {
            conflictReport = fetched
        }
    }

    private func handleConflictSuggestion(_ suggestion: TaskRescheduleSuggestion, label: String) {
        let selfId = taskId ?? fallbackCandidateId
        switch suggestion.target {
        case .task(let id) where id == selfId:
            if draftTimeMode == .timeRange {
                let duration = max(draftPlannedEnd.timeIntervalSince(draftPlannedStart), 15 * 60)
                draftPlannedStart = suggestion.newDueDate
                draftPlannedEnd = min(
                    suggestion.newDueDate.addingTimeInterval(duration),
                    PlannedRangeContract.dayEnd(from: suggestion.newDueDate, calendar: calendar)
                )
                draftDueDate = draftPlannedStart
            } else {
                draftDueDate = suggestion.newDueDate
            }
            draftPendingConflictMove = nil
            dismissedPairKey = nil
        case .task(let id):
            draftPendingConflictMove = PendingTaskConflictMove(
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
            dismissedPairKey = TaskConflictDismissalStore.pairKey(report.candidate, report.conflict.other)
        }
        conflictReport = nil
    }

    // MARK: - Helpers

    private static func weekdayShort(_ date: Date) -> String {
        let symbols = ["日", "一", "二", "三", "四", "五", "六"]
        let idx = Calendar.current.component(.weekday, from: date) - 1
        return symbols[(idx + 7) % 7]
    }

    private static func shortDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("M月d日")
        return formatter.string(from: date)
    }

    private var formattedEndDate: String {
        guard let date = draftRepeatEndDate else { return String(localized: "未选择") }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
        return formatter.string(from: date)
    }

    private var endDatePickerSheet: some View {
        NavigationStack {
            ZStack {
                Color.holoToolBackground.ignoresSafeArea()
                DatePicker(
                    "",
                    selection: Binding(
                        get: { draftRepeatEndDate ?? Date() },
                        set: { draftRepeatEndDate = $0 }
                    ),
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .tint(.holoToolAction)
                .environment(\.locale, SeedLanguage.current.displayLocale)
                .padding()
                .holoContentFittedSheet(navigationBar: true)
            }
            .navigationTitle("选择结束日期")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .holoMacSheetHeader(String(localized: "选择结束日期"), onClose: { showEndDatePicker = false }) {
                HoloMacSheetPrimaryButton(title: String(localized: "确定")) { showEndDatePicker = false }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showEndDatePicker = false }
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { showEndDatePicker = false }
                        .foregroundStyle(Color.holoToolAction)
                        .fontWeight(.semibold)
                }
            }
            #endif
        }
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 关「全天」时的默认时刻规则（新建与详情共用）

enum TaskDetailTimeDefault {
    static func timedDate(
        from allDayDate: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        guard allDayDate == calendar.startOfDay(for: allDayDate) else { return allDayDate }

        var minute = calendar.component(.minute, from: now)
        var hour = calendar.component(.hour, from: now)
        let remainder = minute % 15
        if !(remainder == 0 && calendar.component(.second, from: now) == 0) {
            minute += 15 - remainder
            if minute >= 60 {
                minute -= 60
                hour += 1
            }
        }
        if hour >= 24 {
            hour = 23
            minute = 59
        }

        var components = calendar.dateComponents([.year, .month, .day], from: allDayDate)
        components.hour = hour
        components.minute = minute
        return calendar.date(from: components) ?? allDayDate
    }
}

// MARK: - Preview

#Preview {
    TaskDatePickerSheet(
        dueDate: .constant(Date()),
        isAllDay: .constant(true),
        hasDueDate: .constant(true),
        selectedReminders: .constant([]),
        hasRepeat: .constant(false),
        repeatType: .constant(.daily),
        selectedWeekdays: .constant([]),
        monthDay: .constant(1),
        monthWeekOrdinal: .constant(1),
        monthWeekday: .constant(nil),
        monthlyRepeatMode: .constant(.dayOfMonth),
        endConditionType: .constant(.never),
        repeatEndDate: .constant(nil),
        repeatEndCount: .constant(10)
    )
}
