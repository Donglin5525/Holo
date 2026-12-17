//
//  TaskStarterSection.swift
//  Holo
//
//  任务详情「帮我起个头」区块（2026-12-13 个人小事与破拖延助理）
//  - 默认无卡行式入口（HoloCardlessRow + HoloAIBadge），不抢任务主视图焦点
//  - 展开为独立决策卡：沟通/文档起头（可复制 + 顺手完成）、大块头 5 分钟破冰（直连专注）、缺上下文兜底（挑想法 / 补背景）
//

import SwiftUI
import CoreData
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct TaskStarterSection: View {
    let taskID: UUID
    let taskTitle: String
    let taskNotes: String
    let taskAgeDays: Int
    let isCompleted: Bool
    let defaultSourceThought: Thought?
    /// 从「今天」积灰轻提示跳入时，自动展开并按需生成
    var autoExpand: Bool = false
    let onQuickComplete: () -> Void
    let onArchiveTask: () -> Void

    init(
        task: TodoTask,
        currentTitle: String,
        currentNotes: String,
        autoExpand: Bool = false,
        onQuickComplete: @escaping () -> Void,
        onArchiveTask: @escaping () -> Void
    ) {
        self.taskID = task.id
        let trimmed = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        self.taskTitle = trimmed.isEmpty ? task.title : trimmed
        self.taskNotes = currentNotes
        self.taskAgeDays = max(0, Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: task.createdAt),
            to: Calendar.current.startOfDay(for: Date())
        ).day ?? 0)
        self.isCompleted = task.completed
        self.defaultSourceThought = task.sourceThought
        self.autoExpand = autoExpand
        self.onQuickComplete = onQuickComplete
        self.onArchiveTask = onArchiveTask
    }

    @State private var isExpanded = false
    @State private var isLoading = false
    @State private var response: TaskStarterResponse?
    @State private var errorMessage: String?
    @State private var copiedFeedbackVisible = false
    @State private var pickedThought: Thought?
    @State private var extraContextText: String = ""

    @State private var showThoughtPicker = false
    @State private var showContextSheet = false
    @State private var showArchiveConfirm = false
    @State private var focusRequest: FocusStartRequest?
    @State private var didAutoExpand = false

    private var activeThought: Thought? {
        pickedThought ?? defaultSourceThought
    }

    private var materialInput: TaskStarterService.MaterialInput {
        let thought = activeThought
        let thoughtText: String? = {
            guard let thought, !thought.isFault, thought.managedObjectContext != nil else { return nil }
            let trimmed = thought.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(1200))
        }()
        let extra = extraContextText.trimmingCharacters(in: .whitespacesAndNewlines)
        return TaskStarterService.MaterialInput(
            taskID: taskID,
            title: taskTitle,
            notes: taskNotes,
            ageDays: taskAgeDays,
            sourceThoughtID: thought?.id,
            sourceThoughtUpdatedAt: thought?.updatedAt ?? thought?.createdAt,
            sourceThoughtText: thoughtText,
            extraContext: extra.isEmpty ? nil : extra
        )
    }

    var body: some View {
        if !isCompleted {
            VStack(alignment: .leading, spacing: 0) {
                if !isExpanded {
                    collapsedEntryRow
                } else {
                    expandedDecisionCard
                }
            }
            .focusFlow(request: $focusRequest)
            .sheet(isPresented: $showThoughtPicker) {
                TaskStarterThoughtPickerSheet(
                    selectedThoughtID: activeThought?.id,
                    onSelect: { thought in
                        pickedThought = thought
                        showThoughtPicker = false
                        Task { await loadStarter(forceRefresh: true) }
                    }
                )
            }
            .sheet(isPresented: $showContextSheet) {
                TaskStarterContextInputSheet(
                    initialText: extraContextText,
                    onSubmit: { text in
                        extraContextText = text
                        showContextSheet = false
                        Task { await loadStarter(forceRefresh: true) }
                    }
                )
            }
            .holoBottomConfirm(
                isPresented: $showArchiveConfirm,
                title: "确定不办「\(taskTitle)」了吗？",
                message: "会从待办列表归档收起，以后仍可在归档里找回，不会彻底删除。",
                cancelTitle: "再留着",
                confirmTitle: "归档，不再提醒",
                confirmRole: .destructive,
                presentation: .sheet,
                onConfirm: {
                    TaskStarterService.shared.invalidate(taskID: taskID)
                    onArchiveTask()
                }
            )
            .task {
                if let cached = TaskStarterService.shared.loadCached(for: materialInput) {
                    response = cached
                }
                if autoExpand && !didAutoExpand {
                    didAutoExpand = true
                    isExpanded = true
                    if response == nil {
                        await loadStarter()
                    }
                }
            }
        }
    }

    // MARK: - 收起态：默认无卡行式入口

    private var collapsedEntryRow: some View {
        Button {
            HapticManager.light()
            withAnimation(HoloAnimation.standard) {
                isExpanded = true
            }
            if response == nil && !isLoading {
                Task { await loadStarter() }
            }
        } label: {
            HoloCardlessRow(showsDivider: true) {
                HStack(alignment: .center, spacing: HoloSpacing.md) {
                    VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                        HoloAIBadge(title: "帮我起个头")
                        Text(entrySubtitle)
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: HoloSpacing.sm)
                    Text("→")
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoAI)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var entrySubtitle: String {
        if let response {
            switch response.kind {
            case .draft:
                return "已准备好草稿与要点，点开查看"
            case .microStep:
                return "已切好 \(response.normalizedMinutes) 分钟最小一步"
            case .needContext:
                return "补充一条想法或一句背景即可起头"
            }
        }
        if activeThought != nil {
            return "结合关联想法，整理要点或起一段开场白"
        }
        return "拟个开头草稿，或切出 5 分钟就能动手的最小一步"
    }

    // MARK: - 展开态：独立决策卡（0.5pt 描边，无裸阴影）

    private var expandedDecisionCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HStack(alignment: .center) {
                HoloAIBadge(title: badgeTitle)
                Spacer()
                Button("收起") {
                    withAnimation(HoloAnimation.standard) {
                        isExpanded = false
                        copiedFeedbackVisible = false
                    }
                }
                .buttonStyle(.holoGhostInk)
            }

            if isLoading {
                HStack(spacing: HoloSpacing.sm) {
                    ProgressView()
                    Text("正在理一个最小切口…")
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .padding(.vertical, HoloSpacing.sm)
            } else if let errorMessage {
                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    Text(errorMessage)
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolError)
                    Button("重试") {
                        Task { await loadStarter(forceRefresh: true) }
                    }
                    .buttonStyle(.holoSecondary)
                }
            } else if let response {
                switch response.kind {
                case .draft:
                    draftContentView(response)
                case .microStep:
                    microStepContentView(response)
                case .needContext:
                    needContextContentView(response)
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
        }
        .padding(.vertical, HoloSpacing.xs)
    }

    private var badgeTitle: LocalizedStringKey {
        guard let response else { return "帮我起个头" }
        switch response.kind {
        case .draft:
            return activeThought != nil ? "基于所选想法整理" : "帮你起个头"
        case .microStep:
            return "只做最小的这一步"
        case .needContext:
            return "缺少上下文"
        }
    }

    // MARK: - 1. 沟通 / 文档草稿视图

    @ViewBuilder
    private func draftContentView(_ result: TaskStarterResponse) -> some View {
        Text(result.headline)
            .font(.holoEditorialSerifFixed(size: 18, bold: true))
            .foregroundStyle(Color.holoToolText)

        if !result.bulletPoints.isEmpty {
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                ForEach(Array(result.bulletPoints.enumerated()), id: \.offset) { _, point in
                    HStack(alignment: .top, spacing: HoloSpacing.sm) {
                        Text("·")
                            .holoText(.supporting)
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Text(point)
                            .holoText(.supporting)
                            .foregroundStyle(Color.holoToolText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }

        if let draft = result.draftText, !draft.isEmpty {
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text(result.draftLabel ?? "可直接复制使用的草稿")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                Text(draft)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(HoloSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.holoToolInset)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
        }

        HStack(spacing: HoloSpacing.sm) {
            if let draft = result.draftText, !draft.isEmpty {
                Button("复制草稿") {
                    copyToClipboard(draft)
                    HapticManager.success()
                    withAnimation(HoloAnimation.quick) {
                        copiedFeedbackVisible = true
                    }
                }
                .buttonStyle(.holoPrimaryFullWidth)
            }
            Button("换想法") {
                showThoughtPicker = true
            }
            .buttonStyle(.holoSecondary)
        }

        if copiedFeedbackVisible {
            HStack(spacing: HoloSpacing.sm) {
                Text("已复制到剪贴板。")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolSuccess)
                Spacer()
                Button("顺手标为已完成") {
                    copiedFeedbackVisible = false
                    onQuickComplete()
                }
                .buttonStyle(.holoGhostInk)
            }
            .padding(.horizontal, HoloSpacing.md)
            .background(Color.holoToolInset)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
        }
    }

    // MARK: - 2. 大块头 5 分钟微动作视图

    @ViewBuilder
    private func microStepContentView(_ result: TaskStarterResponse) -> some View {
        Text(result.headline)
            .font(.holoEditorialSerifFixed(size: 18, bold: true))
            .foregroundStyle(Color.holoToolText)

        if let step = result.microStep {
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text("\(result.normalizedMinutes) 分钟微动作")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                Text(step)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(HoloSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.holoToolInset)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
        }

        HStack(spacing: HoloSpacing.sm) {
            Button("专注这 \(result.normalizedMinutes) 分钟") {
                HapticManager.medium()
                focusRequest = FocusStartRequest(
                    binding: .task(id: taskID, title: taskTitle),
                    startsImmediately: true,
                    suggestedMinutes: result.normalizedMinutes
                )
            }
            .buttonStyle(.holoPrimaryFullWidth)

            Button("换更小的") {
                HapticManager.light()
                Task {
                    await loadStarter(requestSmaller: true, previousSuggestion: result.microStep)
                }
            }
            .buttonStyle(.holoSecondary)
        }

        Button("其实不用办了") {
            showArchiveConfirm = true
        }
        .buttonStyle(.holoGhostInk)
    }

    // MARK: - 3. 缺上下文诚实兜底视图

    @ViewBuilder
    private func needContextContentView(_ result: TaskStarterResponse) -> some View {
        Text(result.headline)
            .font(.holoEditorialSerifFixed(size: 18, bold: true))
            .foregroundStyle(Color.holoToolText)

        if let reason = result.missingReason {
            Text(reason)
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        HStack(spacing: HoloSpacing.sm) {
            Button("挑一条想法") {
                showThoughtPicker = true
            }
            .buttonStyle(.holoPrimaryFullWidth)

            Button("说一句背景") {
                showContextSheet = true
            }
            .buttonStyle(.holoSecondary)
        }
    }

    // MARK: - Actions

    private func loadStarter(
        requestSmaller: Bool = false,
        previousSuggestion: String? = nil,
        forceRefresh: Bool = false
    ) async {
        isLoading = true
        errorMessage = nil
        copiedFeedbackVisible = false
        let snapshotInput = materialInput
        do {
            let result = try await TaskStarterService.shared.generate(
                for: snapshotInput,
                requestSmaller: requestSmaller,
                previousSuggestion: previousSuggestion,
                forceRefresh: forceRefresh
            )
            // 防止生成期间用户切换了想法或关闭面板，校验当前指纹一致再回填
            if isExpanded {
                response = result
            }
        } catch {
            errorMessage = "这次没能生成建议，可以稍后重试。"
        }
        isLoading = false
    }

    private func copyToClipboard(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

// MARK: - 底锚定弹层：挑一条相关想法（仅本次授权）

private struct TaskStarterThoughtPickerSheet: View {
    let selectedThoughtID: UUID?
    let onSelect: (Thought) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext
    @State private var thoughts: [Thought] = []

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .holoIconSize(.sm, weight: .medium)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(width: 32, height: 32)
                        .background(Color.holoToolSurface)
                        .clipShape(Circle())
                        .overlay { Circle().strokeBorder(Color.holoToolBorder, lineWidth: 0.5) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")

                Spacer()
                Text("选择想法")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Color.clear.frame(width: 32, height: 32)
            }

            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text("挑一条相关想法")
                    .holoText(.sectionTitle)
                    .foregroundStyle(Color.holoToolText)
                Text("仅本次用来生成起头草稿，不会扫描其他笔记。")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }

            if thoughts.isEmpty {
                HoloQuietEmptyState(
                    line: "还没有可选的想法",
                    byline: "先记一条想法，或直接说一句背景"
                )
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(thoughts.renderable) { thought in
                            Button {
                                HapticManager.selection()
                                onSelect(thought)
                            } label: {
                                HoloCardlessRow(showsDivider: true) {
                                    HStack(alignment: .top, spacing: HoloSpacing.sm) {
                                        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                                            Text(thought.firstLine ?? String(thought.content.prefix(24)))
                                                .holoText(.supporting)
                                                .fontWeight(.medium)
                                                .foregroundStyle(Color.holoToolText)
                                                .lineLimit(1)
                                            Text(thought.content.trimmingCharacters(in: .whitespacesAndNewlines))
                                                .holoText(.metadata)
                                                .foregroundStyle(Color.holoToolTextSecondary)
                                                .lineLimit(2)
                                        }
                                        Spacer()
                                        if thought.id == selectedThoughtID {
                                            Image(systemName: "checkmark")
                                                .holoIconSize(.sm, weight: .semibold)
                                                .foregroundStyle(Color.holoToolAction)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
        }
        .padding(HoloSpacing.lg)
        .holoSheetShell()
        .presentationDragIndicator(.visible)
        .presentationDetents([.medium, .large])
        .task {
            let repo = ThoughtRepository(context: viewContext)
            thoughts = (try? repo.fetchAll(limit: 20, sortBy: .updatedAtDescending)) ?? []
        }
    }
}

// MARK: - 底锚定弹层：补充一句背景（不覆盖任务标题）

private struct TaskStarterContextInputSheet: View {
    let initialText: String
    let onSubmit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draftText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .holoIconSize(.sm, weight: .medium)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(width: 32, height: 32)
                        .background(Color.holoToolSurface)
                        .clipShape(Circle())
                        .overlay { Circle().strokeBorder(Color.holoToolBorder, lineWidth: 0.5) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")

                Spacer()
                HoloAIBadge(title: "补充背景")
                Spacer()
                Color.clear.frame(width: 32, height: 32)
            }

            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text("补充一句背景")
                    .holoText(.sectionTitle)
                    .foregroundStyle(Color.holoToolText)
                Text("只用于生成这一次的起头草稿，不修改原任务标题。")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }

            TextEditor(text: $draftText)
                .holoText(.supporting)
                .scrollContentBackground(.hidden)
                .padding(HoloSpacing.sm)
                .frame(minHeight: 110, maxHeight: 160)
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                }

            Button("用这句话帮我起个头") {
                onSubmit(draftText.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .buttonStyle(.holoPrimaryFullWidth)
            .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(HoloSpacing.lg)
        .holoSheetShell()
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(340)])
        .onAppear {
            draftText = initialText
        }
    }
}

// MARK: - 任务详情来源想法行（从 TaskDetailView 外提以控制单 struct 体积）

struct TaskDetailSourceThoughtRow: View {
    let thought: Thought
    let sourceTextSnippet: String?
    let onTap: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    Image(systemName: "lightbulb")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.holoPrimary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("来自想法")
                            .font(.holoBody)
                            .foregroundStyle(Color.holoTextSecondary)
                        Text(thought.firstLine ?? String(thought.content.prefix(30)))
                            .font(.holoCaption)
                            .foregroundStyle(Color.holoTextPrimary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.holoTextSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let snippet = sourceTextSnippet, !snippet.isEmpty {
                Text("原文：\(snippet)")
                    .font(.holoCaption)
                    .foregroundStyle(Color.holoTextSecondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.holoBackground)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
    }
}
