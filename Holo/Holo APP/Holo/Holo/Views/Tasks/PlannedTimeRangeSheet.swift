//
//  PlannedTimeRangeSheet.swift
//  Holo
//
//  任务计划时间段编辑弹窗（时间块）
//  与「截止日期」语义分离：这是打算做事的时段，不是死线
//

import SwiftUI

/// 计划时间段弹窗：日期 + 开始/结束时刻，约束在同一天内
struct PlannedTimeRangeSheet: View {
    @Environment(\.dismiss) var dismiss

    // MARK: - Bindings（直通详情页编辑态，与 TaskDatePickerSheet 同模式：关闭即生效，返回详情页才落库）

    @Binding var hasPlannedRange: Bool
    @Binding var plannedStart: Date
    @Binding var plannedEnd: Date

    /// 首次开启时落在哪一天（通常传截止日，无截止日则今天）
    var defaultDay: Date?
    /// 冲突检查上下文（不传时用临时 ID，不影响旧调用方）
    var taskId: UUID? = nil
    var taskTitle: String = ""
    var onPendingConflictMove: ((PendingTaskConflictMove?) -> Void)? = nil

    private let calendar = Calendar.current
    @State private var fallbackCandidateId = UUID()
    @State private var conflictReport: TaskConflictReport?
    @State private var pendingConflictMove: PendingTaskConflictMove?
    @State private var dismissedPairKey: String?

    /// 当天 23:59，结束时刻与自动修正的上界（保证不跨天）。
    /// R06（2026-10-04 体检）：日界按日历推进——夏令时切换日一天可能是 23/25 小时，
    /// 固定 24 小时会算到次日（洛杉矶春令时日实测得到次日 00:59）。
    private var endOfDayBound: Date {
        PlannedRangeContract.dayEnd(from: plannedStart, calendar: calendar)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.holoBackground.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: HoloSpacing.lg) {
                        rangeToggleSection

                        if hasPlannedRange {
                            rangeEditorSection

                            if let pendingMove = pendingConflictMove {
                                TaskConflictPendingMoveView(label: pendingMove.label) {
                                    pendingConflictMove = nil
                                }
                                .padding(.horizontal, 4)
                            } else if let conflictReport {
                                TaskConflictHintView(
                                    report: conflictReport,
                                    onSelect: handleConflictSuggestion,
                                    onKeepBoth: handleKeepBothConflict
                                )
                                .padding(.horizontal, 4)
                            }
                        }
                    }
                    .padding(.horizontal, HoloSpacing.lg)
                    .padding(.top, HoloSpacing.md)
                    .padding(.bottom, HoloSpacing.lg)
                    // 弹层高度随开关与冲突提示卡片动态贴合，不再写死高度档
                    .holoContentFittedSheet(navigationBar: true)
                }
            }
            .navigationTitle("计划时间段")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（✕ 与原「取消」一致：先还原草稿再关闭）
            .holoMacSheetHeader(String(localized: "计划时间段"), onClose: {
                hasPlannedRange = initialHasRange
                plannedStart = initialStart
                plannedEnd = initialEnd
                dismiss()
            }) {
                HoloMacSheetPrimaryButton(title: String(localized: "确定")) {
                    clampEndAfterStartChange()
                    onPendingConflictMove?(pendingConflictMove)
                    dismiss()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        hasPlannedRange = initialHasRange
                        plannedStart = initialStart
                        plannedEnd = initialEnd
                        dismiss()
                    }
                    .foregroundColor(.holoTextSecondary)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        clampEndAfterStartChange()
                        onPendingConflictMove?(pendingConflictMove)
                        dismiss()
                    }
                    .foregroundColor(.holoPrimary)
                    .fontWeight(.semibold)
                }
            }
            #endif
        }
        .presentationDragIndicator(.visible)
        .onAppear { applyDefaultsIfNeeded() }
        .task(id: conflictCheckKey) {
            await refreshConflictReport()
        }
    }

    // MARK: - Sections

    private var rangeToggleSection: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $hasPlannedRange) {
                HStack(spacing: HoloSpacing.sm) {
                    Image(systemName: "clock")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.holoPrimary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("设置计划时间段")
                            .font(.holoBody)
                            .foregroundColor(.holoTextPrimary)
                        Text("打算做这件事的时段，与截止日期互相独立")
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)
                    }
                }
            }
            .toggleStyle(.switch)
            .tint(.holoPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
    }

    private var rangeEditorSection: some View {
        VStack(spacing: 0) {
            DatePicker(
                "日期",
                selection: dayBinding,
                displayedComponents: .date
            )
            .font(.holoBody)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().padding(.horizontal, 12)

            DatePicker(
                "开始",
                selection: $plannedStart,
                in: ...PlannedRangeContract.startUpperBound(from: plannedStart, calendar: calendar),
                displayedComponents: .hourAndMinute
            )
            .font(.holoBody)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().padding(.horizontal, 12)

            DatePicker(
                "结束",
                selection: $plannedEnd,
                in: plannedStart...endOfDayBound,
                displayedComponents: .hourAndMinute
            )
            .font(.holoBody)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
        .onChange(of: plannedStart) { _, newStart in
            // 开始时刻越过结束时把结束推到开始后 15 分钟（上界 23:59，不跨天）
            if newStart >= plannedEnd {
                plannedEnd = min(newStart.addingTimeInterval(15 * 60), endOfDayBound)
            }
        }
    }

    /// 日期与时刻分离选择：改日期时把两个时刻原样搬到新的一天
    private var dayBinding: Binding<Date> {
        Binding(
            get: { plannedStart },
            set: { newDay in
                plannedStart = shiftToDay(plannedStart, day: newDay)
                plannedEnd = shiftToDay(plannedEnd, day: newDay)
            }
        )
    }

    // MARK: - Helpers

    /// 进弹窗快照：取消时还原（时间段的开关比截止日重，关错了不该静默生效）
    @State private var initialHasRange = false
    @State private var initialStart = Date()
    @State private var initialEnd = Date()

    private func applyDefaultsIfNeeded() {
        initialHasRange = hasPlannedRange
        initialStart = plannedStart
        initialEnd = plannedEnd

        guard !hasPlannedRange else { return }
        let day = defaultDay ?? Date()
        let dayStart = calendar.startOfDay(for: day)
        // 默认时刻：当前时间向上取整 15 分钟，结束 = 开始 + 1 小时
        var comps = calendar.dateComponents([.hour, .minute], from: Date())
        let remainder = comps.minute! % 15
        if remainder != 0 {
            comps.minute! += 15 - remainder
        }
        if let minute = comps.minute, minute >= 60, let hour = comps.hour {
            comps.minute = minute - 60
            comps.hour = hour + 1
        }
        var startComps = calendar.dateComponents([.year, .month, .day], from: dayStart)
        startComps.hour = min(comps.hour ?? 9, 22)
        startComps.minute = comps.minute ?? 0
        guard let start = calendar.date(from: startComps) else { return }
        plannedStart = start
        plannedEnd = min(start.addingTimeInterval(3600), endOfDayBound)
    }

    private func clampEndAfterStartChange() {
        if plannedEnd <= plannedStart {
            plannedEnd = min(plannedStart.addingTimeInterval(15 * 60), endOfDayBound)
        }
    }

    private func shiftToDay(_ date: Date, day: Date) -> Date {
        var dayComps = calendar.dateComponents([.year, .month, .day], from: day)
        let time = calendar.dateComponents([.hour, .minute], from: date)
        dayComps.hour = time.hour
        dayComps.minute = time.minute
        return calendar.date(from: dayComps) ?? date
    }

    // MARK: - 冲突检查

    private var activeCandidateId: UUID { taskId ?? fallbackCandidateId }

    private var hasConflictBanner: Bool {
        pendingConflictMove != nil || conflictReport != nil
    }

    private var conflictCheckKey: String {
        "\(hasPlannedRange)|\(Int(plannedStart.timeIntervalSince1970))|\(Int(plannedEnd.timeIntervalSince1970))"
    }

    private func refreshConflictReport() async {
        guard hasPlannedRange, plannedEnd > plannedStart else {
            conflictReport = nil
            return
        }
        let input = TaskTimeInput(
            id: activeCandidateId,
            title: taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "当前任务") : taskTitle,
            dueDate: nil,
            isAllDay: false,
            plannedStart: plannedStart,
            plannedEnd: plannedEnd,
            timeWindow: .unspecified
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
        switch suggestion.target {
        case .task(let id) where id == activeCandidateId:
            let duration = max(plannedEnd.timeIntervalSince(plannedStart), 15 * 60)
            plannedStart = suggestion.newDueDate
            plannedEnd = min(
                suggestion.newDueDate.addingTimeInterval(duration),
                PlannedRangeContract.dayEnd(from: suggestion.newDueDate, calendar: calendar)
            )
            pendingConflictMove = nil
            dismissedPairKey = nil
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
            if taskId != nil {
                TaskConflictService.shared.dismiss(candidate: report.candidate, other: report.conflict.other)
            }
            dismissedPairKey = TaskConflictDismissalStore.pairKey(report.candidate, report.conflict.other)
        }
        conflictReport = nil
    }
}
