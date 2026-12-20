//
//  ChatComposerStore.swift
//  Holo
//
//  隔离的对话输入状态容器（2026-12-20 性能根治）：
//  将打字草稿、@ 锚点、待发图片缩略图、编辑态与聚焦信号从 ChatViewModel 拆离，
//  彻底切断逐字输入对整页 ChatView 与全部历史消息气泡的重绘风暴。
//

import SwiftUI
import Combine

@MainActor
final class ChatComposerStore: ObservableObject {
    @Published var text: String = "" {
        didSet {
            if !oldValue.isEmpty && text.isEmpty {
                onTextBecameEmpty?()
            }
        }
    }
    @Published var selectedMentions: [ChatMentionCandidate] = []
    @Published var pendingAttachments: [ChatPendingImageAttachment] = []
    @Published var editingMessageId: UUID?
    /// 主动请求输入框落焦的递增信号（重新编辑 / 语音右滑转文字）
    @Published var inputFocusRequestNonce: Int = 0

    /// 当输入从非空被清空时触发（用于解除显式分析场景绑定）
    var onTextBecameEmpty: (() -> Void)?

    private var draftSaveTask: Task<Void, Never>?

    deinit {
        draftSaveTask?.cancel()
    }

    /// 450ms 防抖保存草稿，消灭逐字同步写入 UserDefaults 的磁盘 IO 抖动
    func scheduleDraftSave(defaults: UserDefaults = .standard) {
        draftSaveTask?.cancel()
        guard editingMessageId == nil else {
            draftSaveTask = nil
            return
        }
        let snapshot = text
        draftSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            guard let self, self.editingMessageId == nil else { return }
            ChatInputDraftStore.save(snapshot, defaults: defaults)
            self.draftSaveTask = nil
        }
    }

    /// 页面退后台/离开/失焦时立即落盘未保存草稿
    func flushDraftNow(defaults: UserDefaults = .standard) {
        draftSaveTask?.cancel()
        draftSaveTask = nil
        guard editingMessageId == nil else { return }
        ChatInputDraftStore.save(text, defaults: defaults)
    }

    /// 发送或清空后取消待执行的防抖落盘任务
    func cancelScheduledDraftSave() {
        draftSaveTask?.cancel()
        draftSaveTask = nil
    }
}

/// 场景预填来源提示条（叶子视图：仅观察 composerStore，避免打字牵连 ChatContentColumn）
struct ChatScenarioPrefillBanner: View {
    @ObservedObject var composerStore: ChatComposerStore
    let scenarioTitle: String?

    var body: some View {
        if let scenarioTitle, !composerStore.text.isEmpty {
            HStack(spacing: 5) {
                Image(systemName: "smallcircle.filled.circle")
                    .font(.system(size: 10, weight: .semibold))
                Text("将按「\(scenarioTitle)」场景分析 · 可改写问句，确认后发送")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(Color.holoToolAI.opacity(0.95))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Color.holoToolAI.opacity(0.08), in: Capsule())
            .overlay(Capsule().stroke(Color.holoToolAI.opacity(0.22), lineWidth: 0.8))
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
            .transition(.opacity)
        }
    }
}
