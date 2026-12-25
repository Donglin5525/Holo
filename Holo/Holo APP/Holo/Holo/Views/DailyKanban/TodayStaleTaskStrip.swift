//
//  TodayStaleTaskStrip.swift
//  Holo
//
//  「今天」顶部积灰小事 2 行无卡轻提示（2026-12-13 个人小事与破拖延助理）
//  - 纯本地筛选（零 AI 模型调用），无白卡、无大橙胶囊，高度 ~72pt，把主角还给今日待办
//  - 每日最多展示 1–2 条，无积灰任务时完全隐藏
//

import SwiftUI
import CoreData

struct TodayStaleTaskStrip: View {
    let onOpenStarter: (UUID) -> Void
    let onTasksMutated: () -> Void

    @State private var candidates: [StaleTaskRescueCandidate] = []
    @State private var currentIndex: Int = 0
    @State private var pendingArchiveCandidate: StaleTaskRescueCandidate?
    @State private var lastActionUndo: UndoAction?

    private enum UndoAction: Equatable {
        case snoozed(taskID: UUID)
        case archived(taskID: UUID)

        var message: String {
            switch self {
            case .snoozed:
                return "已延后 3 天，这期间不再提醒。"
            case .archived:
                return "已归档收起，不再提醒。"
            }
        }
    }

    private var currentCandidate: StaleTaskRescueCandidate? {
        guard currentIndex >= 0, currentIndex < candidates.count else { return nil }
        return candidates[currentIndex]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            if let item = currentCandidate {
                VStack(alignment: .leading, spacing: HoloSpacing.xs + 2) {
                    // 第 1 行：靛灰小光点 + 任务名 + 放了 N 天 + 1/2
                    HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.sm) {
                        HStack(spacing: HoloSpacing.xs + 2) {
                            Image(systemName: "smallcircle.filled.circle")
                                .holoIconSize(.xs, weight: .medium)
                                .foregroundStyle(Color.holoAI)
                            Text(item.title)
                                .holoText(.supporting)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.holoToolText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text("放了 \(item.staleDays) 天")
                                .holoText(.metadata)
                                .foregroundStyle(Color.holoAI)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Spacer(minLength: HoloSpacing.sm)
                        if candidates.count > 1 {
                            Text("\(currentIndex + 1) / \(candidates.count)")
                                .holoText(.metadata)
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }

                    // 第 2 行：左行动链接 + 右极轻「改天」「不办了」
                    HStack(alignment: .center, spacing: HoloSpacing.md) {
                        Button {
                            HapticManager.light()
                            onOpenStarter(item.taskID)
                        } label: {
                            Text(item.actionLinkText)
                                .holoText(.metadata)
                                .fontWeight(.medium)
                                .foregroundStyle(Color.holoToolAction)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(minHeight: 32, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: HoloSpacing.sm)

                        HStack(spacing: HoloSpacing.md) {
                            Button {
                                snoozeCurrent(item)
                            } label: {
                                Text("改天")
                                    .holoText(.metadata)
                                    .foregroundStyle(Color.holoToolTextSecondary)
                                    .frame(minHeight: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                HapticManager.light()
                                pendingArchiveCandidate = item
                            } label: {
                                Text("不办了")
                                    .holoText(.metadata)
                                    .foregroundStyle(Color.holoToolTextSecondary)
                                    .frame(minHeight: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 18)
                }
                .padding(.vertical, HoloSpacing.sm + 4)
                .overlay(alignment: .top) { HoloHairlineDivider() }
                .overlay(alignment: .bottom) { HoloHairlineDivider() }
            }

            if let undo = lastActionUndo {
                HStack(spacing: HoloSpacing.sm) {
                    Text(undo.message)
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolText)
                    Spacer()
                    Button("撤回") {
                        performUndo(undo)
                    }
                    .buttonStyle(.holoGhostAccent)
                }
                .padding(.horizontal, HoloSpacing.md)
                .background(Color.holoToolInset)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
            }
        }
        .holoBottomConfirm(
            isPresented: Binding(
                get: { pendingArchiveCandidate != nil },
                set: { if !$0 { pendingArchiveCandidate = nil } }
            ),
            title: "确定不办「\(pendingArchiveCandidate?.title ?? "")」了吗？",
            message: "会从待办列表归档收起，以后仍可在归档里找回，不会彻底删除。",
            cancelTitle: "再留着",
            confirmTitle: "归档，不再提醒",
            confirmRole: .destructive,
            presentation: .sheet,
            onConfirm: {
                if let item = pendingArchiveCandidate {
                    archiveCurrent(item)
                }
                pendingArchiveCandidate = nil
            }
        )
        .task {
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave)) { _ in
            reload()
        }
    }

    // MARK: - Actions

    private func reload() {
        let allTasks = TodoRepository.shared.activeTasks.renderable
        let inputs: [StaleTaskPicker.TaskInput] = allTasks.map { task in
            StaleTaskPicker.TaskInput(
                id: task.id,
                title: task.title,
                isCompleted: task.completed,
                isArchived: task.archived,
                isDeleted: task.deletedFlag,
                isRepeating: task.repeatRule != nil,
                lastTouchedAt: task.updatedAt,
                hasSourceThought: task.sourceThought != nil
            )
        }
        let snoozed = TaskStarterStore.shared.activeSnoozedTaskIDs()
        let cachedHints = TaskStarterStore.shared.cachedActionHintsByTaskID()
        let picked = StaleTaskPicker.pick(
            from: inputs,
            snoozedTaskIDs: snoozed,
            cachedHintsByTaskID: cachedHints
        )
        candidates = picked
        if currentIndex >= picked.count {
            currentIndex = 0
        }
    }

    private func snoozeCurrent(_ item: StaleTaskRescueCandidate) {
        HapticManager.light()
        TaskStarterStore.shared.snooze(taskID: item.taskID, days: 3)
        withAnimation(HoloAnimation.standard) {
            lastActionUndo = .snoozed(taskID: item.taskID)
            reload()
        }
    }

    private func archiveCurrent(_ item: StaleTaskRescueCandidate) {
        guard let task = TodoRepository.shared.findTask(by: item.taskID) else { return }
        do {
            try TodoRepository.shared.archiveTask(task)
            TaskStarterStore.shared.invalidateCache(for: item.taskID)
            HapticManager.success()
            withAnimation(HoloAnimation.standard) {
                lastActionUndo = .archived(taskID: item.taskID)
                reload()
            }
            onTasksMutated()
        } catch {
            HapticManager.error()
        }
    }

    private func performUndo(_ undo: UndoAction) {
        HapticManager.light()
        switch undo {
        case .snoozed(let taskID):
            TaskStarterStore.shared.unsnooze(taskID: taskID)
        case .archived(let taskID):
            if let task = TodoRepository.shared.findTask(by: taskID) {
                try? TodoRepository.shared.unarchiveTask(task)
                onTasksMutated()
            }
        }
        withAnimation(HoloAnimation.standard) {
            lastActionUndo = nil
            reload()
        }
    }
}
