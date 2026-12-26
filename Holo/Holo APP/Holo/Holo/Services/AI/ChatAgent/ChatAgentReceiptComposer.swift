//
//  ChatAgentReceiptComposer.swift
//  Holo
//
//  写入后的回复文案只由实际回执拼出：模型正文不再决定「什么已经记上了」。
//  - 有落库：逐项列出回执摘要，未落库但带有用户说明的项如实附在后面；
//  - 全部落库失败：优先用工具给用户的说明；模型正文若是「已记录/已打卡」这类无依据的成功话，一律不展示；
//  - 本轮没有调用任何写工具（纯查询、闲聊）：文案仍由模型正文决定，不在此处理。
//  纯函数，供 ChatViewModel 收口时调用。
//

import Foundation

nonisolated enum ChatAgentReceiptComposer {

    struct WriteOutcome: Equatable, Sendable {
        let applied: Bool
        /// 已落库时的回执摘要
        let summary: String?
        /// 未落库时写给用户看的说明（工具没有提供则为 nil）
        let userMessage: String?
    }

    static func resolveReply(hadWriteAttempt: Bool, outcomes: [WriteOutcome], modelText: String) -> String {
        let trimmed = modelText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hadWriteAttempt else {
            // 未调用任何写工具时，绝不允许模型空口宣称「已经记下了 / 已经记住偏好」
            if ChatAgentRuntime.looksLikeUnfoundedSuccessClaimWithoutTool(trimmed) {
                return String(localized: "这次没有完成记录。")
            }
            return modelText
        }

        let appliedSummaries = outcomes.filter(\.applied).compactMap(\.summary).filter { !$0.isEmpty }
        let failedNotes = outcomes.filter { !$0.applied }.compactMap(\.userMessage).filter { !$0.isEmpty }
        let silentFailures = outcomes.filter { !$0.applied && ($0.userMessage ?? "").isEmpty }.count

        if !appliedSummaries.isEmpty {
            var parts = appliedSummaries + failedNotes
            if silentFailures > 0 {
                parts.append(String(localized: "另有 \(silentFailures) 项没有完成。"))
            }
            return parts.joined(separator: "\n")
        }

        if !failedNotes.isEmpty {
            // 工具已说明没写成；模型补充的追问在不构成成功声称时保留在后面
            if !trimmed.isEmpty, !ChatAgentRuntime.looksLikeHallucinatedWriteClaim(trimmed) {
                return (failedNotes + [trimmed]).joined(separator: "\n")
            }
            return failedNotes.joined(separator: "\n")
        }
        if trimmed.isEmpty || ChatAgentRuntime.looksLikeHallucinatedWriteClaim(trimmed) {
            return String(localized: "这次没有完成记录。")
        }
        return modelText
    }
}
