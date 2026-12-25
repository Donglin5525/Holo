//
//  ChatMemoryRecallCoordinator.swift
//  Holo
//
//  跨对话通道通用的「三层记忆调用 + 诚实回执闭环」中枢：
//  1. 第 1 层（常驻底色）：读取用户亲写个人档案状态；
//  2. 第 2 层（对话前直觉召回）：发消息瞬间按当前话题从统一 Query Service 精选 2~4 条高相关记忆；
//  3. 第 3 层（对话中按需深查）：供自由对话通道 query_life_data(domain="memory") 深挖历史偏好与记录；
//  4. 闭环回执：流式阶段过滤 [[HOLO_MEMORY_IDS:...]]，结束时解析真实被引用的记忆并写入回执账本。
//

import Foundation

nonisolated struct ChatTurnMemoryContext: Equatable, Sendable {
    let summary: HoloMemoryPromptSummary
    let envelopeText: String
    let hasProfileBrief: Bool

    var allowedMemoryIDs: Set<String> {
        Set(summary.entries.map(\.id))
    }

    var isEmpty: Bool {
        summary.entries.isEmpty
    }

    static let empty = ChatTurnMemoryContext(
        summary: HoloMemorySummaryProvider.emptySummary,
        envelopeText: "",
        hasProfileBrief: false
    )
}

nonisolated struct ChatMemoryFinalizationResult: Equatable, Sendable {
    let cleanText: String
    let usedReferences: [ChatThinkingMemoryRef]
    let usedMemoryIDs: [String]
}

enum ChatMemoryRecallCoordinator {
    /// 第 2 层：对话前直觉召回（全对话通道唯一入口，支持普通对话、自由对话与分析对话）。
    static func recallForTurn(
        userInput: String,
        purpose: HoloAICapabilityID? = nil,
        consumer: HoloMemoryAnswerConsumer = .chat,
        limit: Int = 4,
        hasProfileBrief: Bool? = nil
    ) async -> ChatTurnMemoryContext {
        let profilePresent: Bool
        if let hasProfileBrief {
            profilePresent = hasProfileBrief
        } else {
            profilePresent = await MainActor.run {
                !HoloProfileService.shared.loadProfile()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty
            }
        }

        let trimmed = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ChatTurnMemoryContext(
                summary: HoloMemorySummaryProvider.emptySummary,
                envelopeText: "",
                hasProfileBrief: profilePresent
            )
        }

        let summary = await HoloMemorySummaryProvider.selectRelevantSummary(
            purpose: purpose,
            queryText: trimmed,
            requireQueryMatch: true,
            limit: limit,
            consumer: consumer
        )
        let envelope = HoloMemoryContextEnvelope.render(summary)
        return ChatTurnMemoryContext(
            summary: summary,
            envelopeText: envelope,
            hasProfileBrief: profilePresent
        )
    }

    /// 第 3 层：对话中按需深查（用于自由对话工具 query_life_data(domain="memory")）。
    static func deepSearchMemories(
        query: String,
        limit: Int = 6
    ) async -> [ChatThinkingMemoryRef] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveQuery = trimmed.isEmpty ? "我最近的习惯、偏好和重要记忆" : trimmed
        let summary = await HoloMemorySummaryProvider.selectRelevantSummary(
            purpose: nil,
            queryText: effectiveQuery,
            requireQueryMatch: false,
            limit: limit,
            consumer: .chat
        )
        return summary.entries.map { entry in
            ChatThinkingMemoryRef(
                id: entry.id,
                title: entry.title,
                summary: entry.aiUseSummary
            )
        }
    }

    /// 统一解析模型回答末尾的 [[HOLO_MEMORY_IDS:...]] 诚实引用标记，并合并深查命中的记忆条目，
    /// 同时将真实使用回执写入 HoloMemoryReceiptStore 并异步巩固记忆使用统计（全通道统一闭环）。
    static func finalizeAndRecordUsage(
        rawResponseText: String,
        preRecalledContext: ChatTurnMemoryContext,
        deepSearchedMemories: [ChatThinkingMemoryRef] = [],
        channel: HoloMemoryReceiptChannel = .chat,
        recordRepositoryUsage: Bool = true
    ) -> ChatMemoryFinalizationResult {
        var entryMap: [String: ChatThinkingMemoryRef] = [:]
        for entry in preRecalledContext.summary.entries {
            entryMap[entry.id] = ChatThinkingMemoryRef(
                id: entry.id,
                title: entry.title,
                summary: entry.aiUseSummary
            )
        }
        for ref in deepSearchedMemories where entryMap[ref.id] == nil {
            entryMap[ref.id] = ref
        }

        let allowedIDs = Set(entryMap.keys)
        let parsed = HoloMemoryUsageMarker.parseAndStrip(rawResponseText, allowedMemoryIDs: allowedIDs)

        var usedIDs = parsed.usedMemoryIDs
        // 若 AI 主动发起过 memory 深查工具并拿到结果，即使未重复写 marker，也把深查命中的记忆保留在依据区（去重）
        for ref in deepSearchedMemories where !usedIDs.contains(ref.id) {
            usedIDs.append(ref.id)
        }

        let usedRefs = usedIDs.compactMap { entryMap[$0] }
        if !usedIDs.isEmpty {
            let notice = String(localized: "Holo 参考了 \(usedIDs.count) 条已记住的信息")
            HoloMemoryReceiptStore.record(
                kind: .use,
                channel: channel,
                memoryIDs: usedIDs,
                message: notice
            )
            if recordRepositoryUsage {
                let idsForUsage = usedIDs
                Task {
                    guard let repository = try? await HoloMemoryRuntime.shared.repository() else { return }
                    try? await repository.recordUsage(ids: idsForUsage, now: Date())
                }
            }
        }

        return ChatMemoryFinalizationResult(
            cleanText: parsed.cleanText,
            usedReferences: usedRefs,
            usedMemoryIDs: usedIDs
        )
    }
}
