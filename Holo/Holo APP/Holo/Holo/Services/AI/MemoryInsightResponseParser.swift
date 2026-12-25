//
//  MemoryInsightResponseParser.swift
//  Holo
//
//  记忆洞察 AI 响应解析器
//  三层 JSON 提取 + Schema 校验
//

import Foundation
import os.log

enum MemoryInsightParseFailure: LocalizedError, Equatable {
    case emptyResponse
    case invalidJSON
    case invalidSchema

    var userMessage: String {
        switch self {
        case .emptyResponse:
            return "AI 服务未返回内容，请稍后重试。"
        case .invalidJSON:
            return "AI 返回格式异常，请重试。"
        case .invalidSchema:
            return "AI 返回内容不完整，请重试。"
        }
    }

    var errorDescription: String? {
        userMessage
    }
}

/// 解析 AI 返回的洞察 JSON
enum MemoryInsightResponseParser {

    private static let logger = Logger(subsystem: "com.holo.app", category: "MemoryInsightResponseParser")

    // MARK: - Parse

    /// 兼容旧调用方：解析失败时返回 nil。
    static func parse(_ raw: String) -> MemoryInsightPayload? {
        try? parseResult(raw).get()
    }

    /// 三层降级解析：直接解析 → 代码块提取 → 花括号提取，并保留失败类别。
    static func parseResult(
        _ raw: String
    ) -> Result<MemoryInsightPayload, MemoryInsightParseFailure> {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            logger.error("洞察响应为空")
            return .failure(.emptyResponse)
        }

        for candidate in parseCandidates(raw) {
            guard let payload = tryParse(candidate) else { continue }
            guard validate(payload) else {
                logger.error("洞察 JSON 可解码，但 Schema 校验失败")
                return .failure(.invalidSchema)
            }
            return .success(payload)
        }

        logger.error("洞察 JSON 解析失败")
        return .failure(.invalidJSON)
    }

    private static func parseCandidates(_ raw: String) -> [String] {
        var candidates = [raw]
        if let codeBlock = extractCodeBlock(raw), codeBlock != raw {
            candidates.append(codeBlock)
        }
        if let braces = extractFirstBraces(raw),
           !candidates.contains(braces) {
            candidates.append(braces)
        }
        return candidates
    }

    // MARK: - Direct Parse

    private static func tryParse(_ text: String) -> MemoryInsightPayload? {
        guard let data = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .data(using: .utf8) else {
            return nil
        }
        let decoder = JSONDecoder()
        if let payload = try? decoder.decode(MemoryInsightPayload.self, from: data) { return payload }
        // 旧云任务可能省略空列表。仅补缺失的两个列表，字段类型错误和缺失正文仍拒绝。
        guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var cards = object["cards"] as? [[String: Any]] else { return nil }
        if object["suggestedQuestions"] == nil { object["suggestedQuestions"] = [String]() }
        for index in cards.indices where cards[index]["evidence"] == nil {
            cards[index]["evidence"] = [Any]()
        }
        object["cards"] = cards
        guard let normalized = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? decoder.decode(MemoryInsightPayload.self, from: normalized)
    }

    // MARK: - Extract Code Block

    private static func extractCodeBlock(_ text: String) -> String? {
        guard let range = text.range(of: "```json") else { return nil }
        let afterMarker = text[range.upperBound...]
        guard let endRange = afterMarker.range(of: "```") else { return nil }
        return String(afterMarker[..<endRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Extract First Braces

    private static func extractFirstBraces(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}") else {
            return nil
        }
        return String(text[start...end])
    }

    // MARK: - Schema Validation

    /// 校验载荷基本结构完整性
    static func validate(_ payload: MemoryInsightPayload) -> Bool {
        // title 和 summary 非空
        guard !payload.title.isEmpty,
              !payload.summary.isEmpty,
              payload.summary.count <= 240,
              payload.cards.count >= 1,
              payload.cards.count <= 8 else {
            return false
        }

        // 验证每张卡的 type 在枚举范围内
        for card in payload.cards {
            guard !card.title.isEmpty,
                  !card.body.isEmpty,
                  MemoryInsightCardType(rawValue: card.type.rawValue) != nil else {
                return false
            }
        }

        return true
    }

    // MARK: - Health Data Guard（2026-12-22 二次复审：直连 / 流式回放路径不经云任务校验器）

    /// 上下文是否有可用的健康数据。与后端 `healthDataAvailable` 同口径：只有完全可用 / 部分可用，
    /// 且至少存在一项有效指标 > 0 才算可用；未授权（notAvailable）、上下文没有 health 或全空占位都不算。
    static func healthDataAvailable(_ health: HealthInsightContext?) -> Bool {
        guard let health else { return false }
        switch health.dataAvailability {
        case .fullyAvailable, .partiallyAvailable:
            return (health.sleepDurationHours ?? 0) > 0
                || (health.stepCount ?? 0) > 0
                || (health.standHours ?? 0) > 0
                || (health.workoutMinutes ?? 0) > 0
                || (health.workoutSessionCount ?? 0) > 0
                || (health.activeMinutesPerDay ?? 0) > 0
                || (health.activeEnergyKcalPerDay ?? 0) > 0
                || (health.distanceKmPerDay ?? 0) > 0
        default:
            return false
        }
    }

    /// 载荷里是否出现健康内容：卡片归属为 health，或证据标为 healthSummary。
    /// 保存前调用：素材不可用时模型仍写出健康内容只能是编造，按 Schema 不完整处理，不落库。
    static func containsHealthContent(_ payload: MemoryInsightPayload) -> Bool {
        payload.cards.contains { card in
            card.moduleHint == "health"
                || card.evidence.contains { $0.sourceType == "healthSummary" }
        }
    }

    static func healthContentWithoutData(_ payload: MemoryInsightPayload, health: HealthInsightContext?) -> Bool {
        containsHealthContent(payload) && !healthDataAvailable(health)
    }

    // MARK: - Post-Process

    /// 为卡片填充 moduleHint / patternType（基于 card.type + 关键词匹配）
    /// 不改 Prompt 输出 schema，纯本地后处理
    static func fillModuleHints(_ payload: MemoryInsightPayload) -> MemoryInsightPayload {
        let processedCards = payload.cards.map { card -> MemoryInsightCard in
            // 已有 moduleHint 的不覆盖
            if card.moduleHint != nil { return card }

            let hint = deriveModuleHint(for: card)
            let pattern = derivePatternType(for: card)

            if hint != nil || pattern != nil {
                return MemoryInsightCard(
                    id: card.id,
                    type: card.type,
                    title: card.title,
                    body: card.body,
                    evidence: card.evidence,
                    suggestedQuestion: card.suggestedQuestion,
                    anomalySeverity: card.anomalySeverity,
                    moduleHint: hint,
                    patternType: pattern,
                    memoryCandidate: card.memoryCandidate
                )
            }
            return card
        }

        return MemoryInsightPayload(
            title: payload.title,
            summary: payload.summary,
            cards: processedCards,
            suggestedQuestions: payload.suggestedQuestions,
            usedMemoryIDs: payload.usedMemoryIDs
        )
    }

    // MARK: - Hint Derivation

    private static func deriveModuleHint(for card: MemoryInsightCard) -> String? {
        switch card.type {
        case .habit, .finance, .task, .thought, .milestone:
            return nil // 直接映射类型无需 hint
        case .overview:
            return deriveOverviewHint(text: card.title + " " + card.body)
        case .crossDomain:
            return "crossDomain"
        case .anomaly:
            return deriveAnomalyHint(text: card.title + " " + card.body)
        }
    }

    private static func deriveOverviewHint(text: String) -> String? {
        let lower = text.lowercased()
        if lower.contains("睡眠") || lower.contains("步数") || lower.contains("运动") || lower.contains("站立") {
            return "health"
        }
        return nil
    }

    private static func deriveAnomalyHint(text: String) -> String? {
        let lower = text.lowercased()
        if lower.contains("消费") || lower.contains("支出") || lower.contains("餐饮") || lower.contains("预算") {
            return "finance"
        }
        if lower.contains("习惯") || lower.contains("打卡") || lower.contains("断连") {
            return "habit"
        }
        if lower.contains("任务") || lower.contains("逾期") || lower.contains("待办") {
            return "task"
        }
        return nil
    }

    private static func derivePatternType(for card: MemoryInsightCard) -> String? {
        let lower = (card.title + " " + card.body).lowercased()
        if lower.contains("消费突增") || lower.contains("支出升高") { return "spending_increase" }
        if lower.contains("习惯断连") || lower.contains("打卡中断") { return "habit_break" }
        if lower.contains("任务堆积") || lower.contains("逾期") { return "task_backlog" }
        if lower.contains("恢复") { return "recovery" }
        return nil
    }
}
