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
        /// 触发该回执的写工具名（用于识别跨轮自愈：前轮误调失败、后轮同工具改参数成功时抵消旧失败）
        let toolName: String?
        /// 发生轮次（1-based；0 表示调用方未显式传入轮次，不做跨轮抵消）
        let roundIndex: Int

        init(
            applied: Bool,
            summary: String?,
            userMessage: String?,
            toolName: String? = nil,
            roundIndex: Int = 0
        ) {
            self.applied = applied
            self.summary = summary
            self.userMessage = userMessage
            self.toolName = toolName
            self.roundIndex = roundIndex
        }
    }

    static func resolveReply(hadWriteAttempt: Bool, outcomes: [WriteOutcome], modelText: String) -> String {
        guard hadWriteAttempt else { return modelText }

        // 跨轮自愈抵消：若模型在第 R 轮误调某写工具失败（如把「给妈妈转账 3000」先误调为 record_transfer），
        // 随后在 R+1 轮用同一写工具（manage_finance）纠正参数并成功落库，则前轮失败已被自愈覆盖，
        // 不再向用户误报「另有 1 项没有完成」。
        let effectiveOutcomes = filterSupersededFailures(outcomes)

        let appliedSummaries = effectiveOutcomes.filter(\.applied).compactMap(\.summary).filter { !$0.isEmpty }
        let failedNotes = effectiveOutcomes.filter { !$0.applied }.compactMap(\.userMessage).filter { !$0.isEmpty }
        let silentFailures = effectiveOutcomes.filter { !$0.applied && ($0.userMessage ?? "").isEmpty }.count

        if !appliedSummaries.isEmpty {
            var parts = appliedSummaries + failedNotes
            if silentFailures > 0 {
                parts.append(String(localized: "另有 \(silentFailures) 项没有完成。"))
            }
            return parts.joined(separator: "\n")
        }

        let trimmed = modelText.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func filterSupersededFailures(_ outcomes: [WriteOutcome]) -> [WriteOutcome] {
        var remainingRecoveryBudget: [String: Int] = [:]
        // 统计每个工具在更晚轮次里成功落库的次数，按工具逐个抵消更早轮次的失败尝试
        var result: [WriteOutcome] = []
        for idx in outcomes.indices.reversed() {
            let item = outcomes[idx]
            if item.applied {
                result.append(item)
                if let tool = item.toolName, !tool.isEmpty, item.roundIndex > 0 {
                    // 仅用后续轮次的成功去抵消更早轮次的失败，通过按 roundIndex 区分
                    remainingRecoveryBudget["\(tool)#\(item.roundIndex)", default: 0] += 1
                }
            } else {
                var recoveredByLaterRound = false
                if let tool = item.toolName, !tool.isEmpty, item.roundIndex > 0 {
                    let prefix = "\(tool)#"
                    if let matchedKey = remainingRecoveryBudget.keys.first(where: { key in
                        guard key.hasPrefix(prefix),
                              let laterRound = Int(key.dropFirst(prefix.count)),
                              laterRound > item.roundIndex,
                              (remainingRecoveryBudget[key] ?? 0) > 0 else { return false }
                        return true
                    }) {
                        remainingRecoveryBudget[matchedKey, default: 0] -= 1
                        recoveredByLaterRound = true
                    }
                }
                if !recoveredByLaterRound {
                    result.append(item)
                }
            }
        }
        return result.reversed()
    }
}
