//
//  TaskReminderEditor.swift
//  Holo
//
//  共用提醒编辑器（纸感无卡重构）：
//  - 任务统一「时间与提醒」面板与 AI 建任务确认卡共用。
//  - 严格消除第二套年月日滚轮：当锚定任务日（anchorDate != nil）时，
//    自定义提醒仅提供「当天 / 前一天」两档切换 + 时:分选择，并明确提示锚定日期与自动同步。
//  - 相对模式（具体时刻/时间段）和绝对模式（全天）均支持添加自定义时刻。
//  - 全部芯片/标签/按钮强制单行防折行。
//

import SwiftUI

// MARK: - 提醒编辑器（区块组件）

struct TaskReminderEditor: View {

    enum Mode {
        /// 有带时刻的截止时间/时间段：预设「提前 N 分钟」chips 多选
        case relative
        /// 全天/无截止日：锚定任务日的快捷档位 chips + 自定义提醒时刻
        case absolute
    }

    let mode: TaskReminderEditor.Mode
    /// 锚定任务日（非 nil 时自定义提醒仅选「当天 / 前一天 + 时:分」，不再弹出第二套日期滚轮）
    var anchorDate: Date? = nil
    /// 时间段模式下 0 分钟偏移文案显示「开始时」
    var isTimeRange: Bool = false
    @Binding var reminders: Set<TaskReminder>

    /// 行级草稿态：nil = 静息；adding = 新提醒草稿行；editing = 修改某条
    private enum Draft {
        case adding
        case editing(id: UUID, originalDate: Date)
    }
    @State private var draft: Draft?
    /// 仅当 anchorDate != nil 时使用（0 = 当天，-1 = 前一天）
    @State private var draftDayDelta: Int = 0
    /// 时刻（anchorDate != nil 时仅取 hour/minute；nil 时取完整日期+时刻）
    @State private var draftDate = Date()

    private struct AnchoredPreset {
        let dayOffset: Int
        let hour: Int
        let minute: Int
        let label: String
    }
    private static let anchoredPresets: [AnchoredPreset] = [
        AnchoredPreset(dayOffset: 0, hour: 9, minute: 0, label: "当天 09:00"),
        AnchoredPreset(dayOffset: 0, hour: 18, minute: 0, label: "当天 18:00"),
        AnchoredPreset(dayOffset: -1, hour: 20, minute: 0, label: "前一天 20:00"),
    ]

    private var calendar: Calendar { Calendar.current }

    // MARK: - 语义判等（去重核心）

    private static func minuteKey(_ date: Date) -> Int {
        Int(date.timeIntervalSince1970 / 60)
    }

    private var resolvedDraftDate: Date {
        if let anchorDate {
            let comps = calendar.dateComponents([.hour, .minute], from: draftDate)
            return TaskReminderDateSync.anchoredCustomTriggerDate(
                anchorDay: anchorDate,
                dayDelta: draftDayDelta,
                hour: comps.hour ?? 9,
                minute: comps.minute ?? 0,
                calendar: calendar
            )
        }
        return draftDate
    }

    private func isDateTaken(_ date: Date, excluding excludedId: UUID?) -> Bool {
        reminders.contains { reminder in
            reminder.id != excludedId
                && reminder.isAbsolute
                && reminder.triggerDate.map { Self.minuteKey($0) == Self.minuteKey(date) } == true
        }
    }

    private func hasAbsoluteReminder(at date: Date) -> Bool {
        reminders.contains { reminder in
            reminder.isAbsolute && reminder.triggerDate.map { Self.minuteKey($0) == Self.minuteKey(date) } == true
        }
    }

    private func hasRelativeReminder(matchingOffset offsetMinutes: Int) -> Bool {
        reminders.contains { !$0.isAbsolute && $0.offsetMinutes == offsetMinutes }
    }

    private var presetDateKeys: Set<Int> {
        guard mode == .absolute, anchorDate != nil else { return [] }
        return Set(
            Self.anchoredPresets.compactMap { preset in
                presetDate(preset).map { Self.minuteKey($0) }
            }
        )
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            switch mode {
            case .relative:
                relativeSection
            case .absolute:
                absoluteSection
            }
        }
    }

    // MARK: - 头部行

    private var headerRow: some View {
        HStack(spacing: HoloSpacing.sm) {
            Text("提醒")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            if !reminders.isEmpty {
                Text("\(reminders.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolBackground)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.holoInkDeep))
            }

            Spacer(minLength: 8)

            if let anchorDate {
                Text(anchorHintText(for: anchorDate))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func anchorHintText(for date: Date) -> String {
        let dayText = Self.shortDateString(date)
        if mode == .relative {
            return String(localized: "相对 \(dayText) \(Self.timeString(date))")
        }
        return String(localized: "锚定 \(dayText)")
    }

    // MARK: - 相对模式（具体时刻 / 时间段）

    private var relativeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 8) {
                ForEach(TaskReminder.presetOptions, id: \.offsetMinutes) { reminder in
                    presetChipButton(
                        label: relativePresetLabel(reminder),
                        isSelected: hasRelativeReminder(matchingOffset: reminder.offsetMinutes),
                        isDisabled: false
                    ) {
                        togglePresetReminder(offsetMinutes: reminder.offsetMinutes)
                    }
                }
            }

            reminderList
            addReminderButton
        }
    }

    private func relativePresetLabel(_ reminder: TaskReminder) -> String {
        if reminder.offsetMinutes == 0 {
            return isTimeRange ? String(localized: "开始时") : String(localized: "准时")
        }
        return reminder.displayTitle
    }

    // MARK: - 绝对模式（全天 / 无截止日）

    private var absoluteSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if anchorDate != nil {
                anchoredPresetChips
            } else {
                Text("没有具体时间时，设置一个提醒时刻")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }

            reminderList
            addReminderButton
        }
    }

    private var anchoredPresetChips: some View {
        FlowLayout(spacing: 8) {
            ForEach(Array(Self.anchoredPresets.enumerated()), id: \.offset) { _, preset in
                if let date = presetDate(preset) {
                    presetChipButton(
                        label: preset.label,
                        isSelected: hasAbsoluteReminder(at: date),
                        isDisabled: date < Date()
                    ) {
                        togglePreset(date)
                    }
                }
            }
        }
    }

    private func presetChipButton(
        label: String,
        isSelected: Bool,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 11)
                .frame(minHeight: 30)
                .background(
                    Capsule().fill(isSelected ? Color.holoInkDeep : Color.clear)
                )
                .overlay(
                    Capsule().strokeBorder(isSelected ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.35 : 1)
    }

    // MARK: - 非档位条目列表

    private var visibleReminders: [TaskReminder] {
        let presetKeys = presetDateKeys
        let absolute = reminders
            .filter { reminder in
                guard reminder.isAbsolute, let date = reminder.triggerDate else { return false }
                return !presetKeys.contains(Self.minuteKey(date))
            }
            .sorted { ($0.triggerDate ?? .distantFuture) < ($1.triggerDate ?? .distantFuture) }
        let relative = reminders
            .filter { !$0.isAbsolute }
            .filter { reminder in
                mode == .absolute
                    || !TaskReminder.presetOptions.contains(where: { $0.offsetMinutes == reminder.offsetMinutes })
            }
            .sorted { $0.offsetMinutes > $1.offsetMinutes }
        return absolute + relative
    }

    private var reminderList: some View {
        VStack(spacing: 0) {
            ForEach(visibleReminders, id: \.id) { reminder in
                if case .editing(let editingId, let originalDate) = draft, editingId == reminder.id {
                    draftRow(originalDate: originalDate, editingId: editingId)
                        .padding(.vertical, 4)
                } else {
                    reminderRow(reminder)
                }
            }
            if case .adding = draft {
                draftRow(originalDate: nil, editingId: nil)
                    .padding(.vertical, 4)
            }
        }
    }

    private func reminderRow(_ reminder: TaskReminder) -> some View {
        HStack(spacing: 8) {
            Button {
                guard let date = reminder.triggerDate else { return }
                beginEditing(reminderID: reminder.id, date: date)
            } label: {
                HStack(spacing: 6) {
                    Text(reminderRowTitle(reminder))
                        .font(.system(size: 13.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)

                    Text(reminderRowTag(reminder))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!reminder.isAbsolute)

            Spacer()

            Button {
                if case .editing(let editingId, _) = draft, editingId == reminder.id {
                    draft = nil
                }
                reminders.remove(reminder)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "移除提醒"))
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            HoloHairlineDivider()
        }
    }

    private func reminderRowTitle(_ reminder: TaskReminder) -> String {
        if let date = reminder.triggerDate, let anchorDate {
            let delta = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: anchorDate),
                to: calendar.startOfDay(for: date)
            ).day ?? 0
            let timeText = Self.timeString(date)
            if delta == 0 {
                return String(localized: "当天 \(timeText)")
            } else if delta == -1 {
                return String(localized: "前一天 \(timeText)")
            }
            return reminder.displayTitle
        }
        return reminder.displayTitle
    }

    private func reminderRowTag(_ reminder: TaskReminder) -> String {
        if reminder.isAbsolute {
            return anchorDate != nil ? String(localized: "随改期同步") : String(localized: "自定义")
        }
        return String(localized: "提前")
    }

    // MARK: - 行级草稿（严格无第二套日期滚轮）

    private func draftRow(originalDate: Date?, editingId: UUID?) -> some View {
        let candidate = resolvedDraftDate
        let taken = isDateTaken(candidate, excluding: editingId)
        let isPast = candidate < Date()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(originalDate == nil ? String(localized: "新提醒") : String(localized: "修改提醒"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer()

                Button(String(localized: "取消")) {
                    draft = nil
                }
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

                Button(originalDate == nil ? String(localized: "添加") : String(localized: "完成")) {
                    commitDraft()
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.holoToolAction)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .opacity(taken ? 0.35 : 1)
                .disabled(taken)
            }

            if anchorDate != nil {
                // 只提供「当天 / 前一天」两档切换 + 时:分选择，彻底消除第二个日期滚轮
                HStack(spacing: 8) {
                    dayOffsetChip(title: String(localized: "当天"), value: 0)
                    dayOffsetChip(title: String(localized: "前一天"), value: -1)
                    Spacer()
                }

                DatePicker(
                    "",
                    selection: $draftDate,
                    displayedComponents: .hourAndMinute
                )
                #if canImport(UIKit)
                .datePickerStyle(.wheel)
                .frame(height: 156)
                #else
                .datePickerStyle(.automatic)
                #endif
                .labelsHidden()
                .environment(\.locale, SeedLanguage.current.displayLocale)

                Text(String(localized: "将按 \(Self.shortDateTimeString(candidate)) 提醒，改期自动同步"))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)
            } else {
                // 无截止日旧路径：保留日期 + 时刻选择
                DatePicker(
                    "",
                    selection: $draftDate,
                    displayedComponents: [.date, .hourAndMinute]
                )
                #if canImport(UIKit)
                .datePickerStyle(.wheel)
                #else
                .datePickerStyle(.automatic)
                #endif
                .labelsHidden()
                .environment(\.locale, SeedLanguage.current.displayLocale)
            }

            if taken {
                Text("该时刻已有提醒")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolWarning)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.holoToolWarning.opacity(0.12))
                    )
            } else if isPast {
                Text("该时刻已过，保存后不会响铃")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolWarning)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                .fill(Color.holoToolInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                .strokeBorder(Color.holoInkDeep.opacity(0.5), lineWidth: 0.75)
        )
    }

    private func dayOffsetChip(title: String, value: Int) -> some View {
        let isSelected = draftDayDelta == value
        return Button {
            HapticManager.selection()
            draftDayDelta = value
        } label: {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 11)
                .frame(minHeight: 28)
                .background(Capsule().fill(isSelected ? Color.holoInkDeep : Color.holoToolBackground))
                .overlay(Capsule().strokeBorder(isSelected ? Color.holoInkDeep : Color.holoToolBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    private func beginEditing(reminderID: UUID, date: Date) {
        if let anchorDate {
            let delta = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: anchorDate),
                to: calendar.startOfDay(for: date)
            ).day ?? 0
            draftDayDelta = delta <= -1 ? -1 : 0
        } else {
            draftDayDelta = 0
        }
        draftDate = date
        draft = .editing(id: reminderID, originalDate: date)
    }

    private func commitDraft() {
        let targetDate = resolvedDraftDate
        switch draft {
        case .adding:
            guard !isDateTaken(targetDate, excluding: nil) else { return }
            reminders.insert(TaskReminder(triggerDate: targetDate))
        case .editing(let id, _):
            guard !isDateTaken(targetDate, excluding: id) else { return }
            if reminders.contains(where: { $0.id == id }) {
                reminders = reminders.filter { $0.id != id }
                reminders.insert(TaskReminder(id: id, triggerDate: targetDate))
            }
        case nil:
            break
        }
        draft = nil
    }

    private var addReminderButton: some View {
        Button {
            HapticManager.selection()
            let defaultDate = TaskPendingDefaults.defaultAbsoluteTrigger(anchorDate: anchorDate)
            draftDayDelta = 0
            draftDate = defaultDate
            draft = .adding
        } label: {
            Text("+ 添加自定义时刻")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.bottom, 2)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Color.holoToolBorder).frame(height: 0.75)
                }
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
        .opacity(draft == nil ? 1 : 0.35)
        .disabled(draft != nil)
    }

    // MARK: - 预设档计算

    private func presetDate(_ preset: AnchoredPreset) -> Date? {
        guard let anchorDate else { return nil }
        return TaskPendingDefaults.anchoredPresetDate(
            anchorDate: anchorDate,
            dayOffset: preset.dayOffset,
            hour: preset.hour,
            minute: preset.minute
        )
    }

    private func togglePreset(_ date: Date) {
        if hasAbsoluteReminder(at: date) {
            reminders = reminders.filter { reminder in
                !reminder.isAbsolute || reminder.triggerDate.map { Self.minuteKey($0) != Self.minuteKey(date) } ?? true
            }
        } else {
            reminders.insert(TaskReminder(triggerDate: date))
        }
    }

    private func togglePresetReminder(offsetMinutes: Int) {
        if hasRelativeReminder(matchingOffset: offsetMinutes) {
            reminders = reminders.filter { reminder in
                reminder.isAbsolute || reminder.offsetMinutes != offsetMinutes
            }
        } else if let preset = TaskReminder.presetOptions.first(where: { $0.offsetMinutes == offsetMinutes }) {
            reminders.insert(preset)
        }
    }

    // MARK: - 格式化

    private static func shortDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("M月d日")
        return formatter.string(from: date)
    }

    private static func shortDateTimeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("M月d日 HH:mm")
        return formatter.string(from: date)
    }

    private static func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - 弹层壳（AI 建任务确认卡用）

/// 提醒选择弹层：完成时整体回传选中的提醒集合。
/// 空选 = 显式不要提醒（写回侧编码为空数组哨兵，不再回落默认 15 分钟）。
struct TaskReminderPickerSheet: View {
    let mode: TaskReminderEditor.Mode
    var anchorDate: Date? = nil
    let onDone: (Set<TaskReminder>) -> Void

    @State private var reminders: Set<TaskReminder>
    @Environment(\.dismiss) private var dismiss

    init(
        mode: TaskReminderEditor.Mode,
        initialReminders: Set<TaskReminder>,
        anchorDate: Date? = nil,
        onDone: @escaping (Set<TaskReminder>) -> Void
    ) {
        self.mode = mode
        self.anchorDate = anchorDate
        self.onDone = onDone
        self._reminders = State(initialValue: initialReminders)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.holoToolBackground.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    TaskReminderEditor(mode: mode, anchorDate: anchorDate, reminders: $reminders)
                        .padding(.horizontal, HoloSpacing.page)
                        .padding(.vertical, HoloSpacing.md)
                        .holoContentFittedSheet(navigationBar: true)
                }
            }
            .navigationTitle(mode == .relative ? "提醒" : "提醒时刻")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .holoMacSheetHeader(mode == .relative ? String(localized: "提醒") : String(localized: "提醒时刻")) {
                HoloMacSheetPrimaryButton(title: String(localized: "完成")) {
                    onDone(reminders)
                    dismiss()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onDone(reminders)
                        dismiss()
                    }
                    .foregroundStyle(Color.holoToolAction)
                    .fontWeight(.semibold)
                }
            }
            #endif
        }
        .presentationDragIndicator(.visible)
    }
}
