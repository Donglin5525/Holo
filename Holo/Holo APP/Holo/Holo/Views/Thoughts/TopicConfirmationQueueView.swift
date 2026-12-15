//
//  TopicConfirmationQueueView.swift
//  Holo
//
//  知识树 v1 · 待确认池
//  AI 低置信度（<0.75）的主题归属集中轻确认：「放这里」或「换一个」
//  方案：docs/thoughts/plans/2026-08-15-knowledge-tree-mainline-v1.md §4.4
//

import SwiftUI

struct TopicConfirmationQueueView: View {

    let thoughtRepository: ThoughtRepository
    let topicRepository: TopicRepository
    /// 全部处理完的回调（调用方刷新待确认计数）
    var onQueueDrained: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var thoughts: [Thought] = []
    @State private var hasLoaded = false
    @State private var pickerThoughtId: UUID? = nil
    @State private var notice: String? = nil

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    if !hasLoaded {
                        // 首帧占位，避免空态闪现
                        Color.clear.frame(height: 200)
                    } else if thoughts.isEmpty {
                        emptyState
                    } else {
                        Text("AI 对下面 \(thoughts.count) 条想法的主题归属不太有把握，选一下它们该去的书架。确认后类似内容会更准。")
                            .font(ThoughtLayout.secondary)
                            .foregroundColor(.holoTextSecondary)
                            .padding(.horizontal, HoloSpacing.xs)

                        ForEach(thoughts.renderable) { thought in
                            confirmCard(thought)
                        }
                    }
                    Spacer(minLength: HoloSpacing.xxl)
                }
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.sm)
            }
            .background(Color.holoBackground)
            .navigationTitle("待确认")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（原「返回」由 ✕ / Esc 承担，「全部跳过」留在右侧）
            .holoMacSheetHeader(String(localized: "待确认")) {
                if !thoughts.isEmpty {
                    HoloMacHeaderGhostButton(title: String(localized: "全部跳过")) { dismiss() }
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.navLeading) {
                    Button("返回") { dismiss() }
                        .foregroundColor(.holoPrimary)
                }
                ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                    if !thoughts.isEmpty {
                        Button("全部跳过") { dismiss() }
                            .foregroundColor(.holoTextSecondary)
                    }
                }
            }
            #endif
            .overlay(alignment: .top) { noticeToast }
            .sheet(item: $pickerThoughtId) { thoughtId in
                TopicPickerView(
                    thoughtId: thoughtId,
                    topicRepository: topicRepository,
                    onAssigned: { handleReassigned(thoughtId) },
                    allowsRemove: true
                )
            }
        }
        .task { await loadThoughts() }
    }

    // MARK: - 数据

    @MainActor
    private func loadThoughts() async {
        thoughts = (try? thoughtRepository.fetchThoughtsPendingTopicConfirmation()) ?? []
        hasLoaded = true
    }

    /// 处理完一条：移出队列；清空后通知调用方
    private func settle(_ thoughtId: UUID, confirmed: Bool) {
        withAnimation(HoloAnimation.smooth) {
            thoughts.removeAll { $0.id == thoughtId }
        }
        if confirmed {
            notice = String(localized: "已确认，AI 会记住你的判断")
        }
        if thoughts.isEmpty {
            onQueueDrained?()
        }
    }

    /// TopicPickerView 里换主题/移出到未归类都视为已处理
    private func handleReassigned(_ thoughtId: UUID) {
        settle(thoughtId, confirmed: false)
    }

    // MARK: - 确认卡片

    private func confirmCard(_ thought: Thought) -> some View {
        let confidence = min(max(thought.topicConfidence, 0), 1)
        return VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            ReadOnlyRichTextPreview(
                nodes: RichContentSerializer.nodes(
                    richJSON: thought.richContentJSON,
                    fallbackPlainText: thought.content
                ),
                lineLimit: 5
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            suggestBox(thought: thought, confidence: confidence)

            HStack(spacing: HoloSpacing.sm) {
                Button {
                    pickerThoughtId = thought.id
                } label: {
                    Text("换一个")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(HoloActionStyle(role: .secondary))

                Button {
                    confirmPlacement(thought)
                } label: {
                    Text("放这里")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(HoloActionStyle(role: .primary))
            }
        }
        .padding(HoloSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.lg)
                .fill(Color.holoCardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.lg)
                .stroke(Color.holoBorder, lineWidth: 1)
        )
    }

    /// AI 建议区：当前主题 + 一句话理由 + 置信度
    private func suggestBox(thought: Thought, confidence: Double) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(spacing: HoloSpacing.sm) {
                Text(thought.classificationTopic.map { TopicIconProvider.icon(for: $0) } ?? "📥")
                    .font(ThoughtLayout.body)
                Text(thought.classificationTopic?.title ?? String(localized: "未归类"))
                    .font(ThoughtLayout.body)
                    .foregroundColor(.holoTextPrimary)
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "smallcircle.filled.circle")
                        .font(.system(size: 10))
                        .foregroundColor(.holoToolAI)
                    Text("AI 建议")
                        .font(ThoughtLayout.metadata)
                        .foregroundColor(.holoToolAI)
                }
            }

            if let reason = thought.topicAssignmentReason, !reason.isEmpty {
                Text(reason)
                    .font(ThoughtLayout.secondary)
                    .foregroundColor(.holoTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: HoloSpacing.sm) {
                ConfidenceBar(value: confidence)
                Text("把握 \(Int(confidence * 100))%")
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.holoTextSecondary)
            }
        }
        .padding(HoloSpacing.sm + 2)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.md)
                .fill(Color.holoAI.opacity(0.08))
        )
    }

    // MARK: - 动作

    private func confirmPlacement(_ thought: Thought) {
        do {
            try thoughtRepository.confirmTopicAssignment(thoughtId: thought.id)
            ThoughtClassificationFeedbackStore.log(
                .topicConfirm, thoughtId: thought.id, tagName: "",
                topicConfidence: thought.topicConfidence
            )
            HapticManager.light()
            settle(thought.id, confirmed: true)
        } catch {
            HoloToastCenter.shared.show(String(localized: "操作失败，请重试"), type: .error)
        }
    }

    // MARK: - 空态 / toast

    private var emptyState: some View {
        VStack(spacing: HoloSpacing.md) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 44))
                .foregroundColor(.holoSuccessText)
            Text("都确认完了")
                .font(ThoughtLayout.title)
                .foregroundColor(.holoTextPrimary)
            Text("AI 把握不足的想法都已处理，\n你的确认会持续让分类越来越准。")
                .font(ThoughtLayout.secondary)
                .foregroundColor(.holoTextSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, HoloSpacing.xxl)
    }

    private var noticeToast: some View {
        Group {
            if let notice {
                Text(notice)
                    .font(ThoughtLayout.secondary)
                    .foregroundColor(.white)
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.vertical, HoloSpacing.sm)
                    .background(Color.black.opacity(0.75))
                    .cornerRadius(HoloRadius.md)
                    .padding(.top, HoloSpacing.xl)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .task(id: notice) {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        self.notice = nil
                    }
            }
        }
        // 出现与消失同一条曲线：从顶部落下、回到顶部
        .animation(HoloAnimation.standard, value: notice)
    }
}

// MARK: - 置信度条

/// AI 把握度可视化（紫色进度条）
struct ConfidenceBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.holoTextSecondary.opacity(0.15))
                Capsule()
                    .fill(Color.holoAI)
                    .frame(width: geo.size.width * value)
            }
        }
        .frame(width: 88, height: 5)
    }
}

// MARK: - Preview

#Preview {
    Text("TopicConfirmationQueueView 需要 Core Data context")
}
