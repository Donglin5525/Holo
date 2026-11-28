//
//  TaskConflictHintView.swift
//  Holo
//
//  冲突轻提示：一行说明 + 改期选项 + 「都保留」。不弹窗、不拦保存（方案 §1）。
//  对话确认卡与手动编辑弹层共用。
//

import SwiftUI

struct TaskConflictHintView: View {

    let report: TaskConflictReport
    var now: Date = Date()
    let onSelect: (TaskRescheduleSuggestion, String) -> Void
    let onKeepBoth: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .holoIconSize(.sm)
                    .foregroundColor(.holoToolTextSecondary)
                Text(TaskConflictCopy.conflictLine(report.conflict))
                    .holoText(.supporting)
                    .foregroundColor(.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: HoloSpacing.sm) {
                    ForEach(Array(report.suggestions.enumerated()), id: \.offset) { _, suggestion in
                        let label = TaskConflictCopy.suggestionLabel(suggestion, now: now, calendar: .current)
                        Button(label) { onSelect(suggestion, label) }
                            .buttonStyle(.holoSecondary)
                    }
                    Button(String(localized: "都保留"), action: onKeepBoth)
                        .buttonStyle(.holoGhostInk)
                        .padding(.horizontal, HoloSpacing.xs)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// 已选「挪另一个任务」、等确认创建时一起生效的说明行（可撤销）
struct TaskConflictPendingMoveView: View {

    let label: String
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: HoloSpacing.sm) {
            Text(TaskConflictCopy.pendingMoveLine(label: label))
                .holoText(.supporting)
                .foregroundColor(.holoToolTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(String(localized: "撤销"), action: onUndo)
                .buttonStyle(.holoGhostInk)
        }
    }
}

/// 手动编辑入口共用的冲突检查横幅（内部持有异步检查状态，减轻宿主 View 体积）
struct TaskFormConflictBanner: View {

    let candidateId: UUID
    let title: String
    let dueDate: Date?
    let isAllDay: Bool
    let plannedStart: Date?
    let plannedEnd: Date?
    let timeWindow: TaskTimeWindow
    let hasRepeatRule: Bool
    let isEnabled: Bool
    let persistDismissal: Bool
    @Binding var pendingMove: PendingTaskConflictMove?
    let onMoveSelf: (TaskRescheduleSuggestion) -> Void

    @State private var report: TaskConflictReport?
    @State private var dismissedPairKey: String?

    var body: some View {
        // 不能用 Group 挂 .task：空 Group 无子节点时 SwiftUI 不会触发 .task
        VStack(spacing: 0) {
            if let pendingMove {
                TaskConflictPendingMoveView(label: pendingMove.label) {
                    self.pendingMove = nil
                }
            } else if let report, isEnabled {
                TaskConflictHintView(
                    report: report,
                    onSelect: handleSelect,
                    onKeepBoth: handleKeepBoth
                )
            }
        }
        .task(id: checkKey) {
            await refresh()
        }
    }

    private var checkKey: String {
        let dueStamp = dueDate.map { Int($0.timeIntervalSince1970) } ?? 0
        let startStamp = plannedStart.map { Int($0.timeIntervalSince1970) } ?? 0
        let endStamp = plannedEnd.map { Int($0.timeIntervalSince1970) } ?? 0
        return "\(isEnabled)|\(isAllDay)|\(dueStamp)|\(startStamp)|\(endStamp)|\(timeWindow.rawValue)|\(hasRepeatRule)"
    }

    private func refresh() async {
        guard isEnabled, (dueDate != nil && !isAllDay) || (plannedStart != nil && plannedEnd != nil) else {
            report = nil
            return
        }
        let input = TaskTimeInput(
            id: candidateId,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "新任务") : title,
            dueDate: dueDate,
            isAllDay: isAllDay,
            plannedStart: plannedStart,
            plannedEnd: plannedEnd,
            timeWindow: timeWindow,
            hasRepeatRule: hasRepeatRule
        )
        let fetched = await TaskConflictService.shared.report(for: input)
        if let fetched,
           TaskConflictDismissalStore.pairKey(fetched.candidate, fetched.conflict.other) == dismissedPairKey {
            report = nil
        } else {
            report = fetched
        }
    }

    private func handleSelect(_ suggestion: TaskRescheduleSuggestion, label: String) {
        switch suggestion.target {
        case .task(let id) where id == candidateId:
            pendingMove = nil
            dismissedPairKey = nil
            onMoveSelf(suggestion)
        case .task(let id):
            pendingMove = PendingTaskConflictMove(
                taskId: id, dueDate: suggestion.newDueDate,
                window: suggestion.window, label: label
            )
            report = nil
        case .calendar:
            break
        }
    }

    private func handleKeepBoth() {
        if let report {
            if persistDismissal {
                TaskConflictService.shared.dismiss(candidate: report.candidate, other: report.conflict.other)
            }
            dismissedPairKey = TaskConflictDismissalStore.pairKey(report.candidate, report.conflict.other)
        }
        report = nil
    }
}
