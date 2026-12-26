//
//  ChatViewModel+InputUpgrade.swift
//  Holo
//
//  手机端对话输入舱 P0 体验升级（方案 A · 纸面一体舱）：
//  1. 生成中不锁死：消息排队发送（pendingQueue）+ 立即插话打断
//  2. 长按用户气泡「重新编辑并重发」+ 停止/失败消息一键重试
//  3. 语音左滑转文字 / 重新编辑后的输入框聚焦触发
//

import Foundation

/// 生成中排队待发的图片识别消息
struct ChatQueuedImageTurn: Identifiable, Sendable {
    let id = UUID()
    let images: [Data]
    let caption: String
}

extension ChatViewModel {

    /// 排队总数（文本队列 + 图片队列）
    var totalQueuedCount: Int {
        pendingQueue.count + pendingImageQueue.count
    }

    /// 首条待发送的排队消息（输入舱顶部单行轻胶囊展示；优先文本，其次图片）
    var nextQueuedMessage: String? {
        if let firstText = pendingQueue.first {
            return firstText
        }
        if let firstImg = pendingImageQueue.first {
            if firstImg.caption.isEmpty {
                return String(localized: "[图片 ×\(firstImg.images.count)] 待发送")
            }
            return "[图片] \(firstImg.caption)"
        }
        return nil
    }

    /// 触发输入舱聚焦（重新编辑、长按语音左滑转文字时调用）
    func requestInputFocus() {
        inputFocusRequestNonce &+= 1
    }

    // MARK: - P0-2：生成中排队发送 + 立即插话

    /// 发送入口统一收口：
    /// 1. 有挂入图片缩略图（P1-5）：打包配文与 @ 锚点走图片识别链路（最多 3 张）；
    /// 2. AI 流式输出中（P0-2）：不锁死，将文本 + @ 锚点压入排队队列；
    /// 3. 空闲纯文本：拼装 @ 锚点后正常发送。
    func enqueueOrSendMessage() async {
        let composedText = ChatMentionQueryParser.composeMessage(
            body: inputText,
            mentions: selectedMentions
        )

        if !pendingAttachments.isEmpty {
            let imagesToSend = pendingAttachments
            pendingAttachments = []
            selectedMentions = []
            inputText = ""
            composerStore.cancelScheduledDraftSave()
            ChatInputDraftStore.clear()
            if let lastAiId = messages.last(where: { $0.role != "user" })?.id {
                consumedFollowUpMessageId = lastAiId
            }
            freshFollowUpTargetMessageId = nil
            if isStreaming {
                pendingImageQueue.append(
                    ChatQueuedImageTurn(images: imagesToSend.map(\.data), caption: composedText)
                )
                return
            }
            if imagesToSend.count > 1 {
                await sendVisionMessages(rawImages: imagesToSend.map(\.data), caption: composedText)
            } else if let first = imagesToSend.first {
                await sendVisionMessage(rawImageData: first.data, caption: composedText)
            }
            return
        }

        guard !composedText.isEmpty else { return }

        if isStreaming {
            pendingQueue.append(composedText)
            selectedMentions = []
            inputText = ""
            composerStore.cancelScheduledDraftSave()
            ChatInputDraftStore.clear()
            return
        }

        inputText = composedText
        selectedMentions = []
        composerStore.cancelScheduledDraftSave()
        ChatInputDraftStore.clear()
        if let lastAiId = messages.last(where: { $0.role != "user" })?.id {
            consumedFollowUpMessageId = lastAiId
        }
        await sendMessage()
    }

    /// 撤回指定位置的排队消息（默认队首；文本队列空时移除图片队列）
    func removeQueuedMessage(at index: Int = 0) {
        if pendingQueue.indices.contains(index) {
            pendingQueue.remove(at: index)
            return
        }
        let imgIndex = index - pendingQueue.count
        if pendingImageQueue.indices.contains(imgIndex) {
            pendingImageQueue.remove(at: imgIndex)
        }
    }

    /// 立即插话：优雅中止当前流式生成，并立刻以队首消息启动新一轮对话。
    func interruptAndSendQueuedMessage() async {
        guard totalQueuedCount > 0 else { return }
        if !pendingQueue.isEmpty {
            let nextText = pendingQueue.removeFirst()
            if isStreaming || hasActiveStreamingMessage {
                cancelStreaming(reason: .superseded)
            }
            inputText = nextText
            await sendMessage()
            return
        }
        let nextImg = pendingImageQueue.removeFirst()
        if isStreaming || hasActiveStreamingMessage {
            cancelStreaming(reason: .superseded)
        }
        if nextImg.images.count > 1 {
            await sendVisionMessages(rawImages: nextImg.images, caption: nextImg.caption)
        } else if let first = nextImg.images.first {
            await sendVisionMessage(rawImageData: first, caption: nextImg.caption)
        }
    }

    /// 当前轮流式自然结束后自动无缝取出队首发起下一轮。
    func drainPendingQueueIfNeeded() {
        guard !isStreaming, totalQueuedCount > 0 else { return }
        if !pendingQueue.isEmpty {
            let nextText = pendingQueue.removeFirst()
            Task { @MainActor [weak self] in
                guard let self, !self.isStreaming else { return }
                self.inputText = nextText
                await self.sendMessage()
            }
            return
        }
        let nextImg = pendingImageQueue.removeFirst()
        Task { @MainActor [weak self] in
            guard let self, !self.isStreaming else { return }
            if nextImg.images.count > 1 {
                await self.sendVisionMessages(rawImages: nextImg.images, caption: nextImg.caption)
            } else if let first = nextImg.images.first {
                await self.sendVisionMessage(rawImageData: first, caption: nextImg.caption)
            }
        }
    }

    // MARK: - P0-3：长按气泡「编辑并重发」

    /// 进入重新编辑态：将原用户消息回填输入框并聚焦，用户改完直接点发送即可重发。
    func beginEditingUserMessage(_ message: ChatMessageViewData) {
        guard message.role == "user" else { return }
        editingMessageId = message.id
        inputText = message.content
        requestInputFocus()
    }

    /// 退出重新编辑态
    func cancelEditingUserMessage() {
        editingMessageId = nil
        inputText = ""
    }

    /// 重发编辑后的消息前，先清理原用户消息及其紧邻的旧 AI 回复（若存在），保持对话脉络干净。
    func consumeEditingMessageBeforeResend(chatRepo: ChatMessageRepository) {
        guard let targetId = editingMessageId else { return }
        editingMessageId = nil

        if let index = messages.firstIndex(where: { $0.id == targetId }) {
            // 若紧随其后的是该条触发的 AI 回复，一并移除，避免留下孤立的旧回答
            let nextIndex = index + 1
            if messages.indices.contains(nextIndex),
               messages[nextIndex].role != "user",
               messages[nextIndex].parentMessageId == targetId || messages[nextIndex].parentMessageId == nil {
                chatRepo.deleteMessage(messages[nextIndex].id)
            }
            chatRepo.deleteMessage(targetId)
        }
    }

    /// 供重试链路查找目标 AI 气泡对应的用户原话（优先 parentMessageId，缺失时兜底取紧前一条用户消息）
    func resolveUserMessageForRetry(of aiMessage: ChatMessageViewData) -> ChatMessageViewData? {
        if let parentId = aiMessage.parentMessageId,
           let matched = messages.first(where: { $0.id == parentId }) {
            return matched
        }
        guard let idx = messages.firstIndex(where: { $0.id == aiMessage.id }), idx > 0 else {
            return nil
        }
        return messages[..<idx].last(where: { $0.role == "user" })
    }

    // MARK: - P1-4：@ 引用真实生活对象

    /// 选中一个 @ 生活对象：移除末尾触发词并挂入顶部锚点胶囊（最多 3 个，去重）
    func selectMentionCandidate(_ candidate: ChatMentionCandidate) {
        inputText = ChatMentionQueryParser.removingTrailingMentionTrigger(from: inputText)
        guard !selectedMentions.contains(where: { $0.id == candidate.id }) else { return }
        if selectedMentions.count >= 3 {
            selectedMentions.removeFirst()
        }
        selectedMentions.append(candidate)
    }

    /// 移除指定 @ 锚点
    func removeMentionCandidate(_ candidate: ChatMentionCandidate) {
        selectedMentions.removeAll { $0.id == candidate.id }
    }

    // MARK: - P1-5：图片先挂缩略图预览（最多 3 张）

    /// 将选图 / 拍照 / 剪贴板截屏挂入待发送缩略图区（最多 3 张），并立即后台降采样预热缩略图缓存
    func attachImageData(_ data: Data) {
        guard !data.isEmpty else { return }
        if pendingAttachments.count >= 3 {
            return
        }
        let attachment = ChatPendingImageAttachment(data: data)
        pendingAttachments.append(attachment)
        ChatPendingAttachmentThumbCache.prewarm(id: attachment.id, data: data)
    }

    /// 移除指定待发送缩略图
    func removePendingAttachment(id: UUID) {
        pendingAttachments.removeAll { $0.id == id }
    }

    // MARK: - P1-6：动态上下文轻追问建议

    /// 当前会话刚完成的最新 AI 回复候选追问（不依赖 composerStore，供叶子视图自行门控显隐）
    var freshFollowUpSuggestions: [String] {
        guard !isStreaming,
              let freshId = freshFollowUpTargetMessageId,
              let latestMessage = messages.last,
              latestMessage.role != "user",
              latestMessage.id == freshId,
              latestMessage.id != consumedFollowUpMessageId else {
            return []
        }
        return ChatFollowUpSuggester.suggestions(for: latestMessage)
    }

    /// 当前应展示的轻追问短胶囊：
    /// 仅对「本次会话刚完成生成的最新 AI 回复」露出（冷启动/历史旧消息绝不翻旧账），
    /// 且紧贴在该 AI 气泡下方展示，不占输入舱；用户开始打字或发新消息时自动收起。
    var activeFollowUpSuggestions: [String] {
        guard inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              pendingAttachments.isEmpty,
              selectedMentions.isEmpty else {
            return []
        }
        return freshFollowUpSuggestions
    }

    /// 点击动态追问短胶囊直接发送
    func sendFollowUpSuggestion(_ text: String) async {
        guard !isStreaming else { return }
        if let latestAssistant = messages.last(where: { $0.role != "user" }) {
            consumedFollowUpMessageId = latestAssistant.id
        }
        freshFollowUpTargetMessageId = nil
        inputText = text
        await enqueueOrSendMessage()
    }

    // MARK: - P2-1：输入草稿自动保存与恢复

    /// 进入或切回聊天页时恢复未发送的草稿（不覆盖已有输入或重新编辑态；一次性迁移旧 key）
    func restoreInputDraftIfNeeded(defaults: UserDefaults = .standard) {
        guard editingMessageId == nil,
              inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let saved = ChatInputDraftStore.load(defaults: defaults)
        if !saved.isEmpty {
            inputText = saved
            return
        }
        if defaults === UserDefaults.standard {
            let legacyKey = "holo_chat_inputDraft"
            if let legacy = defaults.string(forKey: legacyKey),
               !legacy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ChatInputDraftStore.save(legacy, defaults: defaults)
                defaults.removeObject(forKey: legacyKey)
                inputText = legacy
            } else {
                defaults.removeObject(forKey: legacyKey)
            }
        }
    }

    /// 随输入防抖保存草稿（450ms，避免逐字同步写 UserDefaults）
    func scheduleInputDraftSave(_ text: String, defaults: UserDefaults = .standard) {
        composerStore.scheduleDraftSave(defaults: defaults)
    }

    /// 页面退后台/离开时立即落盘未保存草稿
    func flushPendingInputDraft(defaults: UserDefaults = .standard) {
        composerStore.flushDraftNow(defaults: defaults)
    }

    /// 同步保存草稿（供单元测试与明确时机调用；重新编辑旧消息时不覆盖正常草稿）
    func persistInputDraft(_ text: String, defaults: UserDefaults = .standard) {
        guard editingMessageId == nil else { return }
        ChatInputDraftStore.save(text, defaults: defaults)
    }
}

/// P2-1：本地草稿轻量持久化（切换 Tab / 重启不丢字）
enum ChatInputDraftStore {
    static let storageKey = "holo.chat.inputDraft.v1"

    static func save(_ text: String, defaults: UserDefaults = .standard) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(text, forKey: storageKey)
        }
    }

    static func load(defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: storageKey) ?? ""
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey)
    }
}

/// P2-3：长文本一键全屏编辑触发阈值（纯逻辑，便于单测）
enum ChatInputLongTextPolicy {
    static let minimumLineCount = 4
    static let minimumCharacterCount = 80

    static func shouldShowExpandButton(for text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.count >= minimumCharacterCount {
            return true
        }
        let lineCount = text.split(separator: "\n", omittingEmptySubsequences: false).count
        return lineCount >= minimumLineCount
    }
}
