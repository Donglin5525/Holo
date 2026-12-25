//
//  TaskDetailChecklistSection.swift
//  Holo
//
//  任务详情子任务区（纸感无卡重构）：
//  - 空态仅占一行（左侧「子任务」，右侧「+ 添加」与靛灰「拆成几步」）；
//  - 点击「+ 添加」后原地展开输入框并聚焦；有子任务时显示进度、步骤列表与底部添加行。
//

import SwiftUI
import OSLog

// MARK: - 新建模式暂存子任务

struct PendingCheckItem: Identifiable, Equatable {
    let id = UUID()
    var title: String
}

// MARK: - 子任务区

struct TaskDetailChecklistSection: View {

    @ObservedObject var repository: TodoRepository
    let existingTask: TodoTask?
    @Binding var checkItems: [CheckItem]
    @Binding var pendingCheckItems: [PendingCheckItem]
    @Binding var displayedChecklistProgress: Double
    @Binding var showSaveErrorAlert: Bool
    @Binding var showTaskSplitSheet: Bool
    @Binding var waitingCheckItem: CheckItem?
    @Binding var newCheckItemTitle: String
    @Binding var showChecklistCompletionCelebration: Bool
    @Binding var checklistCompletionCelebrationID: UUID

    let addCheckItem: () -> Void
    let resumeWaiting: (CheckItem) -> Void
    let toggleCompletion: ((checkItemID: UUID, wasChecked: Bool)?) -> Void
    let checklistProgress: () -> Double
    let applyChecklistProgressChange: (Double?, Double) -> Void

    @State private var editingCheckItemId: UUID?
    @State private var editingCheckItemTitle = ""
    @State private var isInlineAddExpanded = false
    @FocusState private var isCheckItemEditing: Bool
    @FocusState private var isAddingCheckItemFocused: Bool

    private static let logger = Logger(subsystem: "com.holo.app", category: "TaskDetailView")

    private var totalCheckItemCount: Int {
        existingTask != nil ? checkItems.count : pendingCheckItems.count
    }

    private var showsExpandedContent: Bool {
        totalCheckItemCount > 0 || isInlineAddExpanded || !newCheckItemTitle.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 标题行：空态时极简一行，有内容时显示剩余步数
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text(String(localized: "子任务"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    if existingTask != nil, !checkItems.isEmpty {
                        let remainingCount = checkItems.filter { !$0.isChecked }.count
                        let isComplete = remainingCount == 0
                        Text(isComplete ? String(localized: "全部完成") : String(localized: "还剩 \(remainingCount) 步"))
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(isComplete ? Color.holoSuccessText : Color.holoToolTextSecondary)
                            .contentTransition(.numericText())
                            .lineLimit(1)
                    } else if existingTask == nil, !pendingCheckItems.isEmpty {
                        Text("\(pendingCheckItems.count)")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }

                Spacer(minLength: 8)

                if !showsExpandedContent {
                    Button {
                        isInlineAddExpanded = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            isAddingCheckItemFocused = true
                        }
                    } label: {
                        Text(String(localized: "+ 添加"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("task.detail.addStep.expand")
                }

                if let task = existingTask, !task.completed {
                    Button {
                        showTaskSplitSheet = true
                    } label: {
                        Text(String(localized: "拆成几步"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.holoToolAI)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(minHeight: 44)
            .overlay {
                if showChecklistCompletionCelebration {
                    TaskChecklistCelebrationView {
                        showChecklistCompletionCelebration = false
                    }
                    .id(checklistCompletionCelebrationID)
                    .frame(height: 84)
                    .offset(y: -24)
                    .allowsHitTesting(false)
                }
            }

            if showsExpandedContent {
                if existingTask != nil {
                    ForEach(checkItems.renderable, id: \.id) { item in
                        checkItemRow(item)
                        HoloHairlineDivider()
                    }
                } else {
                    ForEach(pendingCheckItems) { item in
                        HStack(alignment: .center, spacing: 10) {
                            Circle()
                                .strokeBorder(Color.holoToolBorder, lineWidth: 1.25)
                                .frame(width: 18, height: 18)

                            Text(item.title)
                                .font(.system(size: 14.5))
                                .foregroundStyle(Color.holoToolText)

                            Spacer()

                            Button {
                                withAnimation(HoloAnimation.standard) {
                                    pendingCheckItems.removeAll { $0.id == item.id }
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color.holoToolTextSecondary)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 8)
                        HoloHairlineDivider()
                    }
                }

                addCheckItemRow
            }

            HoloHairlineDivider()
        }
    }

    /// 编辑模式的子任务行
    private func checkItemRow(_ item: CheckItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                toggleCheckItem(item)
            } label: {
                Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(item.isChecked ? Color.holoSuccess : Color.holoToolTextSecondary.opacity(0.65))
                    .symbolEffect(.bounce, value: item.isChecked)
                    .padding(.top, 1)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 4) {
                if editingCheckItemId == item.id {
                    TextField(String(localized: "子任务内容"), text: $editingCheckItemTitle, axis: .vertical)
                        .font(.system(size: 14.5))
                        .foregroundStyle(Color.holoToolText)
                        .tint(Color.holoToolAction)
                        .focused($isCheckItemEditing)
                        .submitLabel(.done)
                        .onSubmit { commitCheckItemEdit(item) }
                        .onChange(of: isCheckItemEditing) { _, focused in
                            if !focused { commitCheckItemEdit(item) }
                        }
                } else {
                    Text(item.title)
                        .font(.system(size: 14.5))
                        .foregroundStyle(item.isChecked || item.isWaiting ? Color.holoToolTextSecondary : Color.holoToolText)
                        .strikethrough(item.isChecked, color: .holoToolTextSecondary)
                        .lineSpacing(2)
                        .onTapGesture { startCheckItemEdit(item) }
                }

                if item.isWaiting && !item.isChecked {
                    HStack(spacing: 6) {
                        Text(item.waitNote.map { String(localized: "等待中 · \($0)") } ?? String(localized: "等待中"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.holoToolAction)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .overlay(Capsule().strokeBorder(Color.holoToolAction.opacity(0.7), lineWidth: 0.5))

                        if let remindAt = item.reviewRemindAt {
                            Text(verbatim: "\(remindAt.formatted(.dateTime.month().day().hour().minute()))")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            Menu {
                Button(item.isChecked ? String(localized: "还没做完") : String(localized: "做完了")) {
                    toggleCheckItem(item)
                }
                if item.isWaiting {
                    Button(String(localized: "等到了，接着做")) {
                        resumeWaiting(item)
                    }
                } else {
                    Button(String(localized: "先等等…")) {
                        waitingCheckItem = item
                    }
                }
                Button(String(localized: "改一下")) {
                    startCheckItemEdit(item)
                }
                Button(role: .destructive) {
                    deleteCheckItem(item)
                } label: {
                    Text("删除")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.7))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("checkItemMenuButton")
        }
        .padding(.vertical, 9)
    }

    private var addCheckItemRow: some View {
        let hasText = !newCheckItemTitle.trimmingCharacters(in: .whitespaces).isEmpty

        return HStack(spacing: 10) {
            TextField(String(localized: "添加一步，按回车确认"), text: $newCheckItemTitle)
                .accessibilityIdentifier("task.detail.addStep")
                .font(.system(size: 14))
                .foregroundStyle(Color.holoToolText)
                .tint(Color.holoToolAction)
                .focused($isAddingCheckItemFocused)
                .submitLabel(.done)
                .onSubmit {
                    let hadText = !newCheckItemTitle.trimmingCharacters(in: .whitespaces).isEmpty
                    addCheckItem()
                    isAddingCheckItemFocused = hadText
                    if !hadText && totalCheckItemCount == 0 {
                        isInlineAddExpanded = false
                    }
                }
                .onChange(of: isAddingCheckItemFocused) { _, focused in
                    if !focused && !showSaveErrorAlert {
                        addCheckItem()
                        if totalCheckItemCount == 0 && newCheckItemTitle.trimmingCharacters(in: .whitespaces).isEmpty {
                            isInlineAddExpanded = false
                        }
                    }
                }

            Button(String(localized: "添加")) {
                addCheckItem()
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(hasText ? Color.holoToolAction : Color.holoToolTextSecondary.opacity(0.45))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!hasText)
            .accessibilityIdentifier("task.detail.addStep.confirm")
        }
        .frame(minHeight: 42)
    }

    // MARK: - 操作

    private func toggleCheckItem(_ item: CheckItem) {
        let progressBeforeChange = checklistProgress()
        displayedChecklistProgress = progressBeforeChange

        do {
            let wasChecked = item.isChecked
            try repository.toggleCheckItem(item)
            if let task = existingTask {
                let items = task.checkItems?.allObjects as? [CheckItem] ?? []
                checkItems = items.sorted { $0.order < $1.order }
                let allChecked = !items.isEmpty && items.allSatisfy(\.isChecked)
                if allChecked != task.completed {
                    toggleCompletion(allChecked ? (checkItemID: item.id, wasChecked: wasChecked) : nil)
                }
            }
            applyChecklistProgressChange(progressBeforeChange, checklistProgress())
        } catch {
            Self.logger.error("切换子任务失败：\(error.localizedDescription)")
        }
    }

    private func deleteCheckItem(_ item: CheckItem) {
        let itemID = item.id
        if editingCheckItemId == itemID {
            editingCheckItemId = nil
            editingCheckItemTitle = ""
            isCheckItemEditing = false
        }
        let progressBeforeChange = checklistProgress()
        displayedChecklistProgress = progressBeforeChange

        do {
            checkItems.removeAll { $0.id == itemID }
            try repository.deleteCheckItem(item)
            applyChecklistProgressChange(progressBeforeChange, checklistProgress())
        } catch {
            Self.logger.error("删除子任务失败：\(error.localizedDescription)")
            if let task = existingTask {
                let items = task.checkItems?.allObjects as? [CheckItem] ?? []
                checkItems = items.sorted { $0.order < $1.order }
            }
            applyChecklistProgressChange(nil, checklistProgress())
        }
    }

    private func startCheckItemEdit(_ item: CheckItem) {
        if let editingID = editingCheckItemId, editingID != item.id,
           let editingItem = checkItems.first(where: { $0.id == editingID }) {
            commitCheckItemEdit(editingItem)
        }
        editingCheckItemId = item.id
        editingCheckItemTitle = item.title
        isCheckItemEditing = true
    }

    private func commitCheckItemEdit(_ item: CheckItem) {
        guard editingCheckItemId == item.id else { return }
        let trimmed = editingCheckItemTitle.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty && trimmed != item.title {
            do {
                try repository.updateCheckItemTitle(item, newTitle: trimmed)
            } catch {
                Self.logger.error("更新子任务标题失败：\(error.localizedDescription)")
            }
        }
        editingCheckItemId = nil
        editingCheckItemTitle = ""
    }
}

// MARK: - TaskChecklistCelebrationView

private struct TaskChecklistCelebrationView: View {
    let onComplete: () -> Void

    @State private var isActive = false
    @State private var ribbons: [Ribbon] = []

    private struct Ribbon: Identifiable {
        let id = UUID()
        let x: CGFloat
        let y: CGFloat
        let rotation: Double
        let color: Color
        let width: CGFloat
        let height: CGFloat
        let delay: Double
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                ForEach(ribbons) { ribbon in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(ribbon.color)
                        .frame(width: ribbon.width, height: ribbon.height)
                        .rotationEffect(.degrees(isActive ? ribbon.rotation : 0))
                        .position(x: geometry.size.width / 2, y: geometry.size.height - 8)
                        .offset(x: isActive ? ribbon.x : 0, y: isActive ? ribbon.y : 0)
                        .opacity(isActive ? 0 : 1)
                        .animation(.easeOut(duration: 1.05).delay(ribbon.delay), value: isActive)
                }

                Circle()
                    .stroke(Color.holoSuccess.opacity(isActive ? 0 : 0.28), lineWidth: 2)
                    .frame(width: 28, height: 28)
                    .scaleEffect(isActive ? 1.7 : 0.45)
                    .opacity(isActive ? 0 : 1)
                    .position(x: geometry.size.width / 2, y: geometry.size.height - 10)
                    .animation(.easeOut(duration: 0.5), value: isActive)
            }
        }
        .onAppear {
            generate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                isActive = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) {
                onComplete()
            }
        }
    }

    private func generate() {
        guard ribbons.isEmpty else { return }
        let palette: [Color] = [
            .holoToolAction,
            .holoSuccess,
            .holoChart2,
            .holoInfo,
        ]

        ribbons = (0..<20).map { index in
            let side = index.isMultiple(of: 2) ? -1.0 : 1.0
            return Ribbon(
                x: CGFloat(side * Double.random(in: 24...110)),
                y: CGFloat.random(in: -68...(-18)),
                rotation: Double.random(in: -170...170),
                color: palette[index % palette.count],
                width: CGFloat.random(in: 4...7),
                height: CGFloat.random(in: 10...18),
                delay: Double.random(in: 0...0.08)
            )
        }
    }
}
