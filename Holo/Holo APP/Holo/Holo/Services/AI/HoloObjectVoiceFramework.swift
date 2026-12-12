//
//  HoloObjectVoiceFramework.swift
//  Holo
//
//  领域无关的「对象原地语音操控」通用脚手架：
//  - 任何业务实体（任务 / 账单 / 习惯 / 纪念日 / 目标）只需实现 HoloObjectVoiceActionHandler 协议，
//    即可直接复用全套语音录制、锚点展示、高损二次确认、底部无损撤销条与开放式求助转对话能力，
//    无需为每个业务模块重写 UI 或重复造轮子。
//

import Foundation
import Combine

// MARK: - 通用实体类型

nonisolated enum HoloVoiceEntityKind: String, Codable, Equatable, Sendable {
    case task
    case transaction
    case habit
    case anniversary
    case goal
}

// MARK: - 通用对象锚点描述

struct HoloVoiceTargetDescriptor: Equatable, Sendable {
    let kind: HoloVoiceEntityKind
    let entityID: UUID
    let title: String
    let subtitle: String?
}

// MARK: - 通用开放式求助上下文（任意实体 → 自然对话 → 聊完一键写回）

struct HoloConsultContext: Equatable, Sendable {
    let kind: HoloVoiceEntityKind
    let entityID: UUID
    let entityTitle: String
    let entityDetail: String?
    let entityMetaText: String?
    let userQuestion: String
}

/// 兼容旧名别名，保持渐进清晰
typealias TaskConsultContext = HoloConsultContext

// MARK: - 通用回执与无损撤销（闭包解耦具体领域快照）

struct HoloVoiceReceipt: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let suggestsNotificationSettings: Bool
    let undoAction: (@MainActor () async throws -> Void)?

    var canUndo: Bool { undoAction != nil }
}

// MARK: - 黄灯预览条目（支持批量预览时逐项勾选剔除）

struct HoloVoicePreviewItem: Identifiable, Equatable {
    let id: UUID
    let title: String
    let detail: String
    var isSelected: Bool = true
}

// MARK: - 通用语音操控结果

enum HoloVoiceActionOutcome {
    /// 绿灯：单条明确轻改已生效，展示底部 5 秒可撤销回执条
    case applied(HoloVoiceReceipt)
    /// 黄灯：批量改动或需用户确认的变更，停留在浮层展示可勾选预览清单
    case needsPreview(
        summary: String,
        items: [HoloVoicePreviewItem],
        confirmTitle: String,
        onConfirm: @MainActor ([UUID]) async throws -> HoloVoiceReceipt
    )
    /// 红灯：高损操作（单条/批量删除），触发底锚定红色强二次确认
    case needsConfirmation(
        title: String,
        message: String,
        confirmTitle: String,
        isDestructive: Bool,
        onConfirm: @MainActor () async throws -> String
    )
    /// 开放式难题/求助，顺滑带入 Holo 自然对话
    case openConsult(HoloConsultContext)
    /// 黄灯：意图不清晰 / 残缺句 / 目标不存在，停留在浮层等待补说或微调
    case unclear(message: String, fallbackQuestion: String)
}

// MARK: - 领域插件协议（新业务模块只需实现此协议即可接入整套语音操控）

@MainActor
protocol HoloObjectVoiceActionHandler {
    /// 读取当前锁定对象的实时锚点描述（标题 + 时间/金额等副标题）
    func currentDescriptor() -> HoloVoiceTargetDescriptor?

    /// 执行用户语音转写文本，返回统一操控结果
    func handle(transcript: String) async throws -> HoloVoiceActionOutcome

    /// 当用户点「去对话聊」时，构造默认求助上下文
    func makeConsultContext(question: String) -> HoloConsultContext?
}

// MARK: - 通用原地 AI 兜底解析器（本地快速规则未命中时，原地调用 Holo AI 理解任意复杂口语，绝不跳去对话页）

enum HoloInPlaceVoiceAIResolver {
    static func requestStructuredJSON(systemPrompt: String, userPrompt: String) async -> [String: Any]? {
        let provider = HoloBackendEnvironment.makeDefaultProvider()
        let messages = [
            ChatMessageDTO(role: "system", content: systemPrompt),
            ChatMessageDTO(role: "user", content: userPrompt)
        ]
        let userContext = await UserContextBuilder.shared.buildContext()
        guard let raw = try? await provider.chat(messages: messages, userContext: userContext) else {
            return nil
        }
        return extractJSONObject(from: raw)
    }

    static func extractJSONObject(from text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}") else {
            return nil
        }
        let jsonSlice = String(trimmed[start...end])
        guard let data = jsonSlice.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }
}

// MARK: - 全局回执与撤销状态中心（全 App 唯一，安全承载于 SwiftUI 视图树）

@MainActor
final class HoloVoiceActionCenter: ObservableObject {
    static let shared = HoloVoiceActionCenter()

    @Published var activeReceipt: HoloVoiceReceipt? = nil
    private var dismissTask: Task<Void, Never>? = nil

    private init() {}

    func show(_ receipt: HoloVoiceReceipt, duration: TimeInterval = 5.0) {
        dismissTask?.cancel()
        activeReceipt = receipt
        HapticManager.success()

        let receiptID = receipt.id
        dismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, activeReceipt?.id == receiptID else { return }
            activeReceipt = nil
        }
    }

    func undoCurrent() {
        guard let receipt = activeReceipt, let undo = receipt.undoAction else { return }
        dismissTask?.cancel()
        activeReceipt = nil
        Task { @MainActor in
            do {
                try await undo()
                HoloToastCenter.shared.show(String(localized: "已撤销刚才的修改"), type: .info)
            } catch {
                HoloToastCenter.shared.show(String(localized: "撤销失败，请手动调整"), type: .error)
            }
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        activeReceipt = nil
    }
}
