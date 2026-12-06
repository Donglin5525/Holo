//
//  TodayDoSection.swift
//  Holo
//
//  「今天做这几件」（2026-12-06 今天页重做）：AI 挑出的至多 3 件事，待办/习惯/事项下一步同一种行。
//
//  铁律：每一行的圆圈只改这一行所代表的实体，且控件按实体类型决定——
//  - 任务：圆圈 → 完成协调层（3 秒撤回）；勾选态取自协调层真实状态，撤回即复原；
//  - 习惯：普通习惯圆圈打卡；数值习惯点开输入；反向（少做型）习惯不画圆圈；
//  - 无关联实体（休息/预算/日程）：只展示，不画圆圈。
//  事项（Matter）不再单独成块：任务属于某事项时，行下挂一条事项进度。
//

import SwiftUI

struct TodayDoSection: View {
    let items: [HoloTodayBriefActionItem]
    let snapshot: HoloTodaySnapshot
    let habitRowsByID: [String: HoloTodayHabitRow]
    let liveFacts: HoloTodayBriefFactBook
    let onToggleHabit: (HoloTodayHabitRow) -> Void
    let onCompleteTask: (UUID) -> Void
    let onOpenTask: (UUID) -> Void
    let onOpenMatter: (HoloTodayAction) -> Void
    let onSkipToday: (HoloTodayBriefActionItem) -> Void
    let onNotApplicable: (HoloTodayBriefActionItem) -> Void

    @ObservedObject private var completion = HoloTaskCompletionCoordinator.shared

    private var visibleItems: [HoloTodayBriefActionItem] {
        items.filter { item in
            if item.kind == .habit, let id = item.habitID?.lowercased() { return habitRowsByID[id] != nil }
            return true
        }
    }

    var body: some View {
        if !visibleItems.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                    row(item, showsDivider: index < visibleItems.count - 1)
                }
            }
        }
    }

    // MARK: - 行

    private func row(_ item: HoloTodayBriefActionItem, showsDivider: Bool) -> some View {
        let habit = item.habitID.flatMap { habitRowsByID[$0.lowercased()] }
        let taskID = item.taskID.flatMap(UUID.init(uuidString:))
        return HoloCardlessRow(showsDivider: showsDivider) {
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                HStack(alignment: .top, spacing: HoloSpacing.sm + 2) {
                    control(habit: habit, taskID: taskID, kind: item.kind)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .holoText(.body)
                            .fontWeight(.medium)
                            .strikethrough(isDone(habit: habit, taskID: taskID), color: Color.holoToolTextSecondary)
                            .foregroundStyle(isDone(habit: habit, taskID: taskID) ? Color.holoToolTextSecondary : Color.holoToolText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !item.reason.isEmpty {
                            Text(item.reason)
                                .holoText(.metadata)
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .lineLimit(2)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if let taskID { onOpenTask(taskID) } }
                    menu(item)
                }
                if let taskID, let thread = thread(for: taskID) {
                    threadTag(thread)
                }
            }
        }
    }

    @ViewBuilder
    private func control(habit: HoloTodayHabitRow?, taskID: UUID?, kind: HoloTodayBriefItemKind) -> some View {
        if let habit {
            if habit.isNegative {
                // 反向习惯没有「打卡完成」语义：只提示，不给圆圈
                glyph("minus.circle")
            } else {
                Button { onToggleHabit(habit) } label: {
                    circle(done: habit.isDone, systemName: habit.isMeasurable ? "plus.circle" : nil)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(habit.isMeasurable ? "记录\(habit.name)" : (habit.isDone ? "取消打卡" : "打卡"))
            }
        } else if let taskID {
            Button { onCompleteTask(taskID) } label: {
                circle(done: isTaskDone(taskID), systemName: nil)
            }
            .buttonStyle(.plain)
            .disabled(isTaskDone(taskID))
            .accessibilityLabel("完成任务")
        } else {
            glyph(infoIcon(kind))
        }
    }

    private func circle(done: Bool, systemName: String?) -> some View {
        Image(systemName: done ? "checkmark.circle.fill" : (systemName ?? "circle"))
            .holoIconSize(.md, weight: .regular)
            .foregroundStyle(done ? Color.holoToolAction : Color.holoToolTextSecondary)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
    }

    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .holoIconSize(.md, weight: .regular)
            .foregroundStyle(Color.holoToolTextSecondary)
            .frame(width: 28, height: 28)
    }

    private func menu(_ item: HoloTodayBriefActionItem) -> some View {
        Menu {
            Button("今天不做") { onSkipToday(item) }
            Button("这条不适用我") { onNotApplicable(item) }
        } label: {
            Image(systemName: "ellipsis")
                .holoIconSize(.sm, weight: .medium)
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多操作")
    }

    // MARK: - 状态（全部取自真实状态，不自己维护）

    private func isDone(habit: HoloTodayHabitRow?, taskID: UUID?) -> Bool {
        if let habit { return !habit.isNegative && habit.isDone }
        if let taskID { return isTaskDone(taskID) }
        return false
    }

    /// 撤回窗口内（协调层 pending）或已不在待办中（已落库完成）都算完成；撤回后自动复原。
    private func isTaskDone(_ id: UUID) -> Bool {
        completion.pending?.taskID == id || liveFacts.tasks[id.uuidString.lowercased()] == nil
    }

    private func infoIcon(_ kind: HoloTodayBriefItemKind) -> String {
        switch kind {
        case .event: return "text.quote"
        case .budget: return "yensign.circle"
        case .task: return "arrow.up.right.circle"
        case .rest, .habit: return "circle.dotted"
        }
    }

    // MARK: - 事项并入

    private struct MatterThread {
        let title: String
        let done: Int
        let total: Int
        let action: HoloTodayAction
    }

    /// 任务所属事项：按任务自带的 matterID 精确匹配事项（不靠标题，重名也不会串）；无计划进度则不画。
    private func thread(for taskID: UUID) -> MatterThread? {
        guard let candidate = snapshot.focusInput.tasks.first(where: { $0.id == taskID }),
              let matterID = candidate.matterID,
              let matter = snapshot.matters.first(where: { $0.id == matterID }),
              matter.planTotalCount > 0 else { return nil }
        return MatterThread(title: matter.title, done: matter.planDoneCount, total: matter.planTotalCount, action: matter.cardAction)
    }

    private func threadTag(_ t: MatterThread) -> some View {
        Button { onOpenMatter(t.action) } label: {
            HStack(spacing: HoloSpacing.sm) {
                Text(t.title)
                    .holoText(.metadata)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.holoToolText)
                segments(done: t.done, total: t.total)
                Text("\(t.done)/\(t.total)")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.horizontal, HoloSpacing.sm)
            .padding(.vertical, 6)
            .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.leading, 38)
        .accessibilityLabel("\(t.title)，进度 \(t.done) / \(t.total)")
    }

    private func segments(done: Int, total: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<min(total, 12), id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i < done ? Color.holoPrimary : Color.holoToolBorder)
                    .frame(height: 5)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
