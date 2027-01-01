//
//  TaskContentEditSheet.swift
//  Holo
//
//  AI 建任务确认卡的「调整内容」弹层：标题 / 描述 / 子条目 / 优先级 / 重复。
//  完成时以 renderData patch 形式回传（ChatViewModel 写回待确认项）。
//

import SwiftUI

struct TaskContentEditSheet: View {
    @Environment(\.dismiss) private var dismiss

    struct Prefill {
        var title: String
        var description: String
        var subtasks: [String]
        /// "0"~"3"（TaskPriority rawValue）
        var priorityRaw: String
        var repeatEnabled: Bool
        var repeatType: RepeatType
        var repeatInterval: Int
        var repeatWeekdays: Set<Weekday>
        var repeatMonthDay: Int
    }

    let prefill: Prefill
    /// 完成回调：回传 renderData 增量 patch
    let onDone: ([String: String]) -> Void

    @State private var title: String
    @State private var detailText: String
    @State private var subtasks: [String]
    @State private var priority: TaskPriority
    @State private var userTouchedPriority: Bool = false
    @State private var userTouchedSubtasks: Bool = false
    @State private var userTouchedRepeat: Bool = false
    @State private var showAdvancedOptions: Bool = false
    @State private var repeatEnabled: Bool
    @State private var repeatType: RepeatType
    @State private var repeatInterval: Int
    @State private var repeatWeekdays: Set<Weekday>
    @State private var repeatMonthDay: Int
    @FocusState private var titleFocused: Bool

    init(prefill: Prefill, onDone: @escaping ([String: String]) -> Void) {
        self.prefill = prefill
        self.onDone = onDone
        self._title = State(initialValue: prefill.title)
        self._detailText = State(initialValue: prefill.description)
        self._subtasks = State(initialValue: prefill.subtasks)
        let parsedPriority = Int16(prefill.priorityRaw).flatMap(TaskPriority.init(rawValue:)) ?? .medium
        self._priority = State(initialValue: parsedPriority)
        self._repeatEnabled = State(initialValue: prefill.repeatEnabled)
        self._repeatType = State(initialValue: prefill.repeatType)
        self._repeatInterval = State(initialValue: prefill.repeatInterval)
        self._repeatWeekdays = State(initialValue: prefill.repeatWeekdays)
        self._repeatMonthDay = State(initialValue: prefill.repeatMonthDay)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.holoBackground.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: HoloSpacing.lg) {
                        titleSection
                        subtasksSection
                        descriptionSection
                        advancedOptionsSection
                    }
                    .padding(.horizontal, HoloSpacing.lg)
                    .padding(.top, HoloSpacing.md)
                    .padding(.bottom, HoloSpacing.lg)
                }
            }
            .navigationTitle("调整内容")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（「取消」只是关掉，由 ✕ / Esc 承担）
            .holoMacSheetHeader(String(localized: "调整内容")) {
                HoloMacSheetPrimaryButton(title: String(localized: "确定"), isEnabled: !trimmedTitle.isEmpty) {
                    onDone(buildPatch())
                    dismiss()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                    .foregroundColor(.holoTextSecondary)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        onDone(buildPatch())
                        dismiss()
                    }
                    .foregroundColor(.holoPrimary)
                    .fontWeight(.semibold)
                    .disabled(trimmedTitle.isEmpty)
                }
            }
            #endif
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Sections

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("标题")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)

            TextField("任务标题", text: $title)
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)
                .focused($titleFocused)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.holoCardBackground)
                .cornerRadius(HoloRadius.sm)
        }
    }

    private var subtasksSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("条目")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)

            ForEach(Array(subtasks.enumerated()), id: \.offset) { index, _ in
                HStack(spacing: HoloSpacing.sm) {
                    TextField("条目内容", text: Binding(
                        get: { subtasks.indices.contains(index) ? subtasks[index] : "" },
                        set: {
                            if subtasks.indices.contains(index) {
                                subtasks[index] = $0
                                userTouchedSubtasks = true
                            }
                        }
                    ))
                    .font(.holoBody)
                    .foregroundColor(.holoTextPrimary)

                    Button {
                        guard subtasks.indices.contains(index) else { return }
                        subtasks.remove(at: index)
                        userTouchedSubtasks = true
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(.holoTextSecondary.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.holoCardBackground)
                .cornerRadius(HoloRadius.sm)
            }

            Button {
                subtasks.append("")
                userTouchedSubtasks = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 16))
                    Text("添加条目")
                        .font(.holoBody)
                }
                .foregroundColor(.holoPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
        }
    }

    private var descriptionSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("描述")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)

            TextEditor(text: $detailText)
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)
                .frame(minHeight: 80)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.holoCardBackground)
                .cornerRadius(HoloRadius.sm)
        }
    }

    private var advancedSummaryText: String {
        var parts: [String] = []
        if userTouchedPriority {
            parts.append(priority.displayTitle)
        } else if !prefill.priorityRaw.isEmpty,
                  let p = Int16(prefill.priorityRaw).flatMap(TaskPriority.init(rawValue:)) {
            parts.append(p.displayTitle)
        }
        if repeatEnabled {
            parts.append(repeatSummaryText)
        }
        return parts.isEmpty ? String(localized: "选填") : parts.joined(separator: " · ")
    }

    private var advancedOptionsSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            Button {
                withAnimation(HoloAnimation.quick) {
                    showAdvancedOptions.toggle()
                }
            } label: {
                HStack {
                    Text(String(localized: "更多选项（优先级、重复）"))
                        .font(.holoBody)
                        .foregroundColor(.holoTextPrimary)
                    Spacer()
                    Text(advancedSummaryText)
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                    Image(systemName: showAdvancedOptions ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.holoTextSecondary)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Color.holoCardBackground)
                .cornerRadius(HoloRadius.sm)
            }
            .buttonStyle(.plain)

            if showAdvancedOptions {
                prioritySection
                repeatSection
            }
        }
    }

    private var prioritySection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("优先级")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)

            Picker("", selection: Binding(
                get: { priority },
                set: {
                    priority = $0
                    userTouchedPriority = true
                }
            )) {
                ForEach(TaskPriority.allCases, id: \.self) { level in
                    Text(level.displayTitle).tag(level)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.holoCardBackground)
        .cornerRadius(HoloRadius.sm)
    }

    private var repeatSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(spacing: HoloSpacing.sm) {
                Image(systemName: "repeat")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.holoTextSecondary)
                    .frame(width: 22)

                Text("重复")
                    .font(.holoBody)
                    .foregroundColor(.holoTextPrimary)

                Spacer()

                Toggle("", isOn: Binding(
                    get: { repeatEnabled },
                    set: {
                        repeatEnabled = $0
                        userTouchedRepeat = true
                    }
                ))
                    .labelsHidden()
                    .tint(.holoPrimary)
            }

            if repeatEnabled {
                FlowLayout(spacing: HoloSpacing.xs) {
                    ForEach([RepeatType.daily, .weekly, .monthly, .yearly, .custom], id: \.self) { type in
                        RepeatTypeChip(
                            type: type,
                            isSelected: repeatType == type,
                            onTap: {
                                withAnimation(HoloAnimation.quick) {
                                    repeatType = type
                                    userTouchedRepeat = true
                                    if type == .custom && repeatWeekdays.isEmpty {
                                        repeatWeekdays = [.monday, .tuesday, .wednesday, .thursday, .friday]
                                    }
                                }
                            }
                        )
                    }
                }

                if repeatType == .custom {
                    HStack(spacing: HoloSpacing.xs) {
                        ForEach([Weekday.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday], id: \.self) { weekday in
                            WeekdayChip(
                                weekday: weekday,
                                isSelected: repeatWeekdays.contains(weekday),
                                onTap: {
                                    userTouchedRepeat = true
                                    if repeatWeekdays.contains(weekday) {
                                        repeatWeekdays.remove(weekday)
                                    } else {
                                        repeatWeekdays.insert(weekday)
                                    }
                                }
                            )
                        }
                    }
                }

                if repeatType == .monthly {
                    HStack(spacing: HoloSpacing.xs) {
                        Text("每月")
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)

                        Picker("", selection: Binding(
                            get: { repeatMonthDay },
                            set: {
                                repeatMonthDay = $0
                                userTouchedRepeat = true
                            }
                        )) {
                            ForEach(1...31, id: \.self) { day in
                                Text("\(day)").tag(day)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(.holoPrimary)

                        Text("日")
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.holoCardBackground)
        .cornerRadius(HoloRadius.sm)
    }

    // MARK: - Patch（只回传用户实际触碰或变更的字段，不把默认中档 priority 塞回未触碰任务）

    private func buildPatch() -> [String: String] {
        Self.makeDiffPatch(
            prefill: prefill,
            title: trimmedTitle,
            detailText: detailText,
            subtasks: subtasks,
            userTouchedSubtasks: userTouchedSubtasks,
            priority: priority,
            userTouchedPriority: userTouchedPriority,
            repeatEnabled: repeatEnabled,
            repeatType: repeatType,
            repeatInterval: repeatInterval,
            repeatWeekdays: repeatWeekdays,
            repeatMonthDay: repeatMonthDay,
            userTouchedRepeat: userTouchedRepeat
        )
    }

    nonisolated static func makeDiffPatch(
        prefill: Prefill,
        title: String,
        detailText: String,
        subtasks: [String],
        userTouchedSubtasks: Bool,
        priority: TaskPriority,
        userTouchedPriority: Bool,
        repeatEnabled: Bool,
        repeatType: RepeatType,
        repeatInterval: Int,
        repeatWeekdays: Set<Weekday>,
        repeatMonthDay: Int,
        userTouchedRepeat: Bool
    ) -> [String: String] {
        var patch: [String: String] = [:]
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != prefill.title {
            patch["title"] = trimmed
        }
        if detailText != prefill.description {
            patch["description"] = detailText
        }
        if userTouchedPriority {
            patch["priority"] = String(priority.rawValue)
        }
        if userTouchedSubtasks {
            let cleanedSubtasks = subtasks
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            patch[TaskPendingDefaults.userSubtasksKey] = cleanedSubtasks.joined(separator: "\n")
        }
        if userTouchedRepeat {
            patch["repeatEnabled"] = repeatEnabled ? "true" : "false"
            if repeatEnabled {
                patch["repeatType"] = repeatType.rawValue
                patch["repeatInterval"] = String(max(1, repeatInterval))
                if repeatType == .custom {
                    patch["repeatWeekdays"] = repeatWeekdays
                        .map(\.rawValue)
                        .sorted()
                        .map(String.init)
                        .joined(separator: ",")
                }
                if repeatType == .monthly {
                    patch["repeatMonthDay"] = String(repeatMonthDay)
                }
                patch["repeatSummary"] = formatRepeatSummary(
                    repeatType: repeatType,
                    repeatInterval: repeatInterval,
                    repeatWeekdays: repeatWeekdays
                )
            }
        }
        return patch
    }

    private var repeatSummaryText: String {
        Self.formatRepeatSummary(
            repeatType: repeatType,
            repeatInterval: repeatInterval,
            repeatWeekdays: repeatWeekdays
        )
    }

    nonisolated private static func formatRepeatSummary(
        repeatType: RepeatType,
        repeatInterval: Int,
        repeatWeekdays: Set<Weekday>
    ) -> String {
        switch repeatType {
        case .daily: return repeatInterval > 1 ? "每 \(repeatInterval) 天" : "每天"
        case .weekly: return repeatInterval > 1 ? "每 \(repeatInterval) 周" : "每周"
        case .monthly: return repeatInterval > 1 ? "每 \(repeatInterval) 月" : "每月"
        case .yearly: return repeatInterval > 1 ? "每 \(repeatInterval) 年" : "每年"
        case .custom:
            let names = repeatWeekdays.map(\.displayTitle).sorted().joined(separator: "、")
            return names.isEmpty ? "自定义" : "每\(names)"
        }
    }
}
