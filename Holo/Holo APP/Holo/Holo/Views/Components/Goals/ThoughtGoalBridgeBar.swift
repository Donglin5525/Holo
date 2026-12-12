//
//  ThoughtGoalBridgeBar.swift
//  Holo
//
//  想法详情/编辑器底部的克制一行（第三批 ⑤）：
//  - 已关联目标 → 「已定成目标：<标题> ›」（点击直达目标详情）
//  - 未关联且命中意图规则 → 「◇ 定成目标」+ 右侧 ×（点 × 这条不再提示；连续 3 次自动关闭）
//  - 点「定成目标」→ 轻量确认弹层（自动带入想法原文并互相关联，也支持点「和 HoloAI 一起想」进共创）
//

import OSLog
import SwiftUI

struct ThoughtGoalBridgeBar: View {
    let thoughtID: UUID
    let content: String
    let createdAt: Date
    var onOpenWorkshop: ((String) -> Void)? = nil

    @State private var linkedGoal: (id: UUID, title: String)?
    @State private var showOffer = false
    @State private var showCreateSheet = false

    var body: some View {
        VStack(spacing: 0) {
            if let linkedGoal {
                Button {
                    DeepLinkState.shared.navigate(to: .goalDetail(goalId: linkedGoal.id))
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "target")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.holoToolAction)
                        Text(String(localized: "已定成目标：\(linkedGoal.title)"))
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("thought-linked-goal")
            } else if showOffer {
                HStack(spacing: 8) {
                    Button {
                        HapticManager.light()
                        showCreateSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "diamond")
                                .font(.system(size: 12, weight: .medium))
                            Text(String(localized: "定成目标"))
                                .holoText(.metadata)
                        }
                        .foregroundStyle(Color.holoToolAI)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("thought-offer-goal")

                    Spacer(minLength: 8)

                    Button {
                        ThoughtGoalDetector.dismiss(thoughtID: thoughtID)
                        HoloToastCenter.shared.show(String(localized: "这条想法不再提示"), type: .info)
                        withAnimation(HoloAnimation.standard) { showOffer = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "不再提示"))
                    .accessibilityIdentifier("thought-offer-goal-dismiss")
                }
            }
        }
        .frame(maxWidth: .infinity)
        // 从确认弹层定成目标回来时，「定成目标」淡换为「已定成目标」，不硬切
        .animation(HoloAnimation.standard, value: linkedGoal?.id)
        .onAppear(perform: reload)
        .onChange(of: content) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .goalDataDidChange)) { _ in reload() }
        .sheet(isPresented: $showCreateSheet, onDismiss: reload) {
            ThoughtToGoalQuickSheet(
                thoughtID: thoughtID,
                thoughtContent: content,
                onOpenWorkshop: onOpenWorkshop
            )
            .presentationDetents([.medium, .large])
        }
    }

    private func reload() {
        if let linked = ThoughtGoalDetector.linkedGoal(forThoughtID: thoughtID) {
            linkedGoal = linked
            showOffer = false
        } else {
            linkedGoal = nil
            showOffer = ThoughtGoalDetector.shouldOffer(
                thoughtID: thoughtID,
                text: content,
                createdAt: createdAt
            )
        }
    }
}

private struct ThoughtToGoalQuickSheet: View {
    let thoughtID: UUID
    let thoughtContent: String
    let onOpenWorkshop: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var deadlineMonths: Int? = 3
    @State private var isSaving = false
    @State private var errorText: String?

    private static let logger = Logger(subsystem: "com.holo.app", category: "ThoughtToGoal")

    init(thoughtID: UUID, thoughtContent: String, onOpenWorkshop: ((String) -> Void)?) {
        self.thoughtID = thoughtID
        self.thoughtContent = thoughtContent
        self.onOpenWorkshop = onOpenWorkshop
        self._title = State(initialValue: ThoughtGoalDetector.suggestedTitle(from: thoughtContent))
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "定成目标"),
            onClose: { dismiss() },
            primaryTitle: String(localized: "创建目标"),
            primaryAction: { save() },
            primaryDisabled: trimmedTitle.isEmpty || isSaving,
            primaryIdentifier: "thought-to-goal-confirm"
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(localized: "起因想法"))
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Text(thoughtContent.trimmingCharacters(in: .whitespacesAndNewlines))
                            .holoText(.supporting)
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(HoloSpacing.md)
                    .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 14))

                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "目标名称"))
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolTextSecondary)
                        TextField(String(localized: "想做成什么？"), text: $title)
                            .holoText(.body)
                            .foregroundStyle(Color.holoToolText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(HoloSpacing.md)
                    .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14))

                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "什么时候（可不设）"))
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolTextSecondary)
                        FlowLayout(spacing: 8) {
                            ForEach([(3, String(localized: "3 个月后")), (6, String(localized: "半年后")), (12, String(localized: "一年后")), (nil, String(localized: "不设期限"))], id: \.1) { months, label in
                                Button {
                                    deadlineMonths = months
                                    HapticManager.light()
                                } label: {
                                    Text(label)
                                        .holoText(.supporting)
                                        .foregroundStyle(Color.holoToolText)
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 36)
                                        .background(deadlineMonths == months ? Color.holoToolSurface : Color.holoToolInset, in: Capsule())
                                        .overlay(Capsule().stroke(deadlineMonths == months ? Color.holoToolAction : .clear, lineWidth: 1.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(HoloSpacing.md)
                    .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14))

                    if let onOpenWorkshop {
                        Button {
                            dismiss()
                            onOpenWorkshop(thoughtContent)
                        } label: {
                            Label(String(localized: "和 HoloAI 一起细化计划"), systemImage: "smallcircle.filled.circle")
                                .holoText(.supporting)
                                .foregroundStyle(Color.holoToolAI)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                    }

                    if let errorText {
                        Text(errorText)
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolWarning)
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, HoloSpacing.md)
            }
        }
    }

    private func save() {
        guard !trimmedTitle.isEmpty else { return }
        isSaving = true
        errorText = nil
        let deadline = deadlineMonths.flatMap { Calendar.current.date(byAdding: .month, value: $0, to: Date()) }
        var draft = GoalQuickDraft.empty(title: trimmedTitle, domain: GoalDomain.infer(from: trimmedTitle), deadline: deadline)
        draft.motivation = String(thoughtContent.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        do {
            let result = try GoalRepository.shared.saveDraft(draft, allowAIContext: true, source: "manual")
            try ThoughtGoalDetector.linkThought(thoughtID: thoughtID, excerpt: thoughtContent, to: result.goal)
            HapticManager.success()
            HoloToastCenter.shared.show(String(localized: "已创建「\(result.goal.title)」"), type: .success)
            dismiss()
        } catch {
            Self.logger.error("从想法创建目标失败: \(String(describing: error), privacy: .public)")
            isSaving = false
            errorText = String(localized: "没有创建成功，请稍后再试")
        }
    }
}
