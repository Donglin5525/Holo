//
//  TaskDetailTitleSection.swift
//  Holo
//
//  任务详情标题区（纸感无卡重构）：
//  完成圈 + 衬线大标题 + 轻备注输入；去掉旧白卡与带阴影的悬浮双圆钮。
//

import SwiftUI

struct TaskDetailTitleSection: View {

    let existingTask: TodoTask?
    @Binding var title: String
    @Binding var description: String
    @Binding var showTaskVoiceInput: Bool
    @Binding var smartSummaryEnabled: Bool
    let isSplittingTaskVoice: Bool
    let isCompletionPending: Bool
    let repeatType: RepeatType
    var isTitleFocused: FocusState<Bool>.Binding
    let toggleCompletion: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                if let task = existingTask {
                    Button {
                        toggleCompletion()
                    } label: {
                        let isDone = task.completed || isCompletionPending
                        Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 24, weight: .regular))
                            .foregroundStyle(isDone ? Color.holoSuccess : Color.holoInkDeep)
                            .padding(.top, 2)
                    }
                    .buttonStyle(.plain)
                }

                TextField(String(localized: "输入任务名称"), text: $title, axis: .vertical)
                    .font(.holoEditorialSerifFixed(size: 22, bold: true))
                    .foregroundStyle(
                        (existingTask?.completed == true || isCompletionPending)
                            ? Color.holoToolTextSecondary
                            : Color.holoInkDeep
                    )
                    .tint(Color.holoToolAction)
                    .strikethrough(existingTask?.completed == true || isCompletionPending, color: .holoToolTextSecondary)
                    .lineLimit(1...5)
                    .focused(isTitleFocused)
            }

            if let task = existingTask, task.repeatRule != nil, !task.completed {
                HStack(spacing: 4) {
                    Image(systemName: "repeat")
                        .font(.system(size: 10, weight: .medium))
                    Text("\(repeatType.displayTitle)重复")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(Color.holoToolTextSecondary)
                .padding(.leading, 36)
            }

            HStack(alignment: .top, spacing: 8) {
                TextField(
                    String(localized: "添加备注或完成标准…"),
                    text: $description,
                    axis: .vertical
                )
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoToolText)
                .tint(Color.holoToolAction)
                .lineLimit(1...8)

                if isSplittingTaskVoice {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.leading, existingTask != nil ? 36 : 0)
            .padding(.top, 2)
        }
        .padding(.vertical, 6)
    }
}
