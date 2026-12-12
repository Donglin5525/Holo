//
//  HoloShortTermEventIngestor.swift
//  Holo
//
//  Phase 3：72 小时内用户想法的通用短期事件分类与同步入账器（纯 Swift）。
//  - 精准区分「单次瞬时状态（18h）」「开放反思（72h）」「日常便签（24h）」；
//  - 若包含近期频次词（如「最近」「总是」「一直」），不归入单次瞬时状态，保留给长期画像与发现引擎。
//

import Foundation

nonisolated enum HoloShortTermEventIngestor {

    private static let recurringCues = [
        "最近", "总是", "总", "一直", "老是", "经常", "每次", "每晚", "每天", "这阵子", "近来"
    ]

    private static let transientStateCues = [
        "很累", "太累", "心累", "好累", "犯困", "熬夜", "加班", "堵车",
        "头疼", "头痛", "感冒", "生病", "吃撑", "吃多了", "难受", "烦躁",
        "腿麻", "腰酸", "没睡好", "心情不好"
    ]

    private static let reflectionCues = [
        "想", "决定", "复盘", "反思", "整理", "计划", "控制", "减少",
        "以后", "调整", "打算", "总结", "发现", "提醒自己"
    ]

    static func isSingleShotTransient(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if recurringCues.contains(where: { trimmed.contains($0) }) {
            return false
        }
        return transientStateCues.contains { trimmed.contains($0) }
    }

    static func classify(text: String) -> ShortTermEventKind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSingleShotTransient(trimmed) {
            return .transientState
        }
        if recurringCues.contains(where: { trimmed.contains($0) })
            || reflectionCues.contains(where: { trimmed.contains($0) })
            || trimmed.count >= 18 {
            return .openReflection
        }
        return .routineNote
    }

    static func syncRecentThoughts(
        _ thoughts: [ThoughtFeatureInput],
        into ledger: inout HoloShortTermEventLedger,
        now: Date
    ) {
        ledger.pruneExpired(now: now)
        let cutoff72h = now.addingTimeInterval(-72 * 3600)
        var visibleThoughtEventIDs = Set<String>()

        for thought in thoughts {
            guard thought.createdAt >= cutoff72h && thought.createdAt <= now else { continue }
            let cleaned = thought.text
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }

            let eventID = "thought:\(thought.id)"
            visibleThoughtEventIDs.insert(eventID)
            let kind = classify(text: cleaned)
            guard thought.createdAt.addingTimeInterval(kind.defaultTTLSeconds) > now else { continue }

            ledger.upsertEvent(
                id: eventID,
                sourceDomain: "thought",
                sourceRecordID: thought.id,
                kind: kind,
                summary: cleaned,
                occurredAt: thought.createdAt
            )
        }

        // 若用户删除了想法或将想法标记为「不参与 AI」，立即从本地短期账本同步剔除
        ledger.events = ledger.events.filter { key, value in
            !(value.sourceDomain == "thought" && !visibleThoughtEventIDs.contains(key))
        }
        ledger.pruneExpired(now: now)
    }

    static func ingestSingleThought(
        _ thought: ThoughtFeatureInput,
        into ledger: inout HoloShortTermEventLedger,
        now: Date
    ) {
        ledger.pruneExpired(now: now)
        let cleaned = thought.text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let kind = classify(text: cleaned)
        guard thought.createdAt.addingTimeInterval(kind.defaultTTLSeconds) > now else { return }

        ledger.upsertEvent(
            id: "thought:\(thought.id)",
            sourceDomain: "thought",
            sourceRecordID: thought.id,
            kind: kind,
            summary: cleaned,
            occurredAt: thought.createdAt
        )
    }
}
