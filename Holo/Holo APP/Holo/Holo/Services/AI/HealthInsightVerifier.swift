//
//  HealthInsightVerifier.swift
//  Holo
//
//  健康洞察质量门禁。
//  Parser 已做 evidenceId 同源过滤 + 基本有效性；Verifier 在此之上做质量校验：
//  - 核心洞察 evidenceIds ≥1 命中真实证据
//  - 生活闭环 evidenceIds ≥2 命中，且对应 evidence 的 domain 去重 ≥2（跨域，审查修订 P5）
//  - confidence 范围 + lifestyleLoop < 0.45 丢弃
//  - title ≤24 字、summary ≤90 字
//  - 医疗/强因果/人格判断禁词
//  不合格的单条 loop 丢弃；core 不合格返回 nil（由 Service 走 fallback core）。
//

import Foundation

struct HealthInsightVerifier {

    private let maxTitleLength = 24
    private let maxSummaryLength = 90
    /// loop 最低置信度。从 0.55 下调到 0.45：ContextBuilder 候选 confidenceHint 上界在 lift=1.5 时恰为 0.55，
    /// 原阈值与候选上界临界，LLM 略低于 0.55 即全弃，导致生活闭环系统性为空（记忆 12743）。
    private let minLoopConfidence = 0.45

    /// 医疗诊断 / 强因果 / 人格判断禁词。命中任一则该条洞察被丢弃。
    private let bannedTerms = [
        "诊断", "确诊", "抑郁症", "焦虑症", "疾病", "生病了", "需要治疗",
        "导致", "证明了", "证明", "说明一定", "就是因为", "是因为你",
        "你很焦虑", "你压力很大", "你抑郁了"
    ]

    func verify(_ parsed: HealthInsightParsedInsights, evidence: [HealthInsightEvidence]) -> HealthInsightParsedInsights {
        let evidenceById = Dictionary(evidence.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let domainById = Dictionary(evidence.map { ($0.id, $0.domain) }, uniquingKeysWith: { first, _ in first })

        let core = parsed.coreInsight.flatMap { verifyCore($0, domainById: domainById, evidenceById: evidenceById) }
        let loops = parsed.lifestyleLoops.compactMap { verifyLoop($0, domainById: domainById, evidenceById: evidenceById) }

        return HealthInsightParsedInsights(coreInsight: core, lifestyleLoops: loops)
    }

    // MARK: - 校验规则

    private func verifyCore(
        _ insight: GeneratedHealthInsight,
        domainById: [String: HealthInsightDomain],
        evidenceById: [String: HealthInsightEvidence]
    ) -> GeneratedHealthInsight? {
        let validIds = insight.evidenceIds.filter { domainById[$0] != nil }
        guard validIds.count >= 1 else { return nil }
        guard passesLengthAndSafety(insight) else { return nil }
        guard passesNumericGrounding(insight, citedEvidence: validIds.compactMap { evidenceById[$0] }) else { return nil }
        return insight
    }

    private func verifyLoop(
        _ insight: GeneratedHealthInsight,
        domainById: [String: HealthInsightDomain],
        evidenceById: [String: HealthInsightEvidence]
    ) -> GeneratedHealthInsight? {
        guard insight.confidence >= minLoopConfidence else { return nil }
        let validIds = insight.evidenceIds.filter { domainById[$0] != nil }
        guard validIds.count >= 2 else { return nil }
        // 跨域：命中的 evidenceIds 对应 domain 去重 ≥2（审查修订 P5：判定 evidence.domain，非 loop.domain）
        let domains = Set(validIds.compactMap { domainById[$0] })
        guard domains.count >= 2 else { return nil }
        guard passesLengthAndSafety(insight) else { return nil }
        guard passesNumericGrounding(insight, citedEvidence: validIds.compactMap { evidenceById[$0] }) else { return nil }
        return insight
    }

    private func passesLengthAndSafety(_ insight: GeneratedHealthInsight) -> Bool {
        guard insight.title.count <= maxTitleLength else { return false }
        guard insight.summary.count <= maxSummaryLength else { return false }
        let combined = insight.title + insight.summary + (insight.caveat ?? "")
        return !bannedTerms.contains { combined.contains($0) }
    }

    /// 2026-12-28 对抗排查新增：健康洞察数字真实性校验。
    /// 正文中出现的带单位健康指标（小时/步/分钟/bpm/ms/kg/%）必须能匹配所引用 evidence 中的真实数值，
    /// 防止 LLM 挂着真实 evidenceId 却在正文里编造睡眠时长或步数。
    private func passesNumericGrounding(
        _ insight: GeneratedHealthInsight,
        citedEvidence: [HealthInsightEvidence]
    ) -> Bool {
        var allowed: [Double] = []
        for ev in citedEvidence {
            if let val = ev.metricValue, val.isFinite {
                allowed.append(val)
                if val > 0 && val <= 1 { allowed.append(val * 100) }
            }
            allowed.append(contentsOf: Self.extractAllNumbers(from: ev.title))
            allowed.append(contentsOf: Self.extractAllNumbers(from: ev.detail))
        }
        guard !allowed.isEmpty else { return true }

        let text = insight.title + " " + insight.summary
        let claimed = Self.extractUnitMetrics(from: text)
        for val in claimed {
            // 跳过 <1 的微小差值（如「多了 0.3 小时」）
            if abs(val) < 1.0 { continue }
            let matched = allowed.contains { a in
                let tol = max(0.15, abs(a) * 0.03)
                return abs(a - val) <= tol || abs(a * 100 - val) <= tol
            }
            if !matched { return false }
        }
        return true
    }

    private static func extractAllNumbers(from text: String) -> [Double] {
        let pattern = #"[0-9][0-9,]*(?:\.[0-9]+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            Double(ns.substring(with: m.range).replacingOccurrences(of: ",", with: ""))
        }
    }

    private static func extractUnitMetrics(from text: String) -> [Double] {
        let pattern = #"([0-9][0-9,]*(?:\.[0-9]+)?)\s*(?:小时|个小时|h\b|步|分钟|min\b|bpm|ms|kg|公斤|%)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            Double(ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: ""))
        }
    }
}
