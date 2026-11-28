//
//  TaskChatConflictSection.swift
//  Holo
//
//  待确认任务卡上的冲突检查：截止时刻/时段一变就重新查一次（本地，不调 AI）。
//  选项通过 onPatch 写回 renderData，确认创建时由路由一起落库（方案 §3.3）。
//

import SwiftUI

struct TaskChatConflictSection: View {

    let data: TaskCardData
    let onPatch: ([String: String]) -> Void

    /// 卡片还没有真实任务，用一个临时 ID 参与比对（区分「挪自己」还是「挪别人」）
    @State private var candidateId = UUID()
    @State private var report: TaskConflictReport?

    var body: some View {
        // 不能用 Group 挂 .task：空 Group 无子节点时 SwiftUI 不会触发 .task
        VStack(spacing: 0) {
            if let label = data.pendingConflictMoveLabel, !label.isEmpty {
                TaskConflictPendingMoveView(label: label) {
                    onPatch(TaskPendingDefaults.undoConflictMovePatch)
                }
            } else if let report, !data.conflictDismissed {
                TaskConflictHintView(
                    report: report,
                    onSelect: { suggestion, label in
                        onPatch(TaskPendingDefaults.conflictPatch(
                            for: suggestion, candidateId: candidateId, label: label
                        ))
                    },
                    onKeepBoth: { onPatch(TaskPendingDefaults.keepBothPatch) }
                )
            }
        }
        .task(id: checkKey) { await refresh() }
    }

    private var checkKey: String {
        "\(data.effectiveDueDate?.timeIntervalSince1970 ?? 0)|\(data.timeWindowRaw)"
    }

    private func refresh() async {
        guard let due = data.effectiveDueDate else {
            report = nil
            return
        }
        let input = TaskTimeInput(
            id: candidateId, title: data.title, dueDate: due, isAllDay: false,
            plannedStart: nil, plannedEnd: nil,
            timeWindow: TaskTimeWindow(rawValue: data.timeWindowRaw) ?? .unspecified
        )
        report = await TaskConflictService.shared.report(for: input)
    }
}
