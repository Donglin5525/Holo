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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                Text(TaskConflictCopy.conflictLine(report.conflict))
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundColor(.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowLayout(spacing: 6) {
                ForEach(Array(report.suggestions.enumerated()), id: \.offset) { _, suggestion in
                    let chipLabel = TaskConflictCopy.compactSuggestionLabel(
                        suggestion,
                        conflictOther: report.conflict.other.source,
                        now: now,
                        calendar: .current
                    )
                    let fullLabel = TaskConflictCopy.suggestionLabel(suggestion, now: now, calendar: .current)
                    Button {
                        HapticManager.selection()
                        onSelect(suggestion, fullLabel)
                    } label: {
                        Text(chipLabel)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.holoToolText)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.holoToolSurface))
                            .overlay(
                                Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    HapticManager.light()
                    onKeepBoth()
                } label: {
                    Text(String(localized: "都保留"))
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.holoToolInset.opacity(0.65))
        )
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
                .font(.system(size: 12.5, weight: .regular))
                .foregroundColor(.holoToolTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                HapticManager.light()
                onUndo()
            } label: {
                Text(String(localized: "撤销"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.holoToolText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.holoToolInset.opacity(0.65))
        )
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
