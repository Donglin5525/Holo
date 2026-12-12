//
//  HoloExpenseRigidityClassifier.swift
//  Holo
//
//  共享理解底座 Phase 1：通用刚性支出 vs 日常可控消费分类器（纯 Swift，无平台 UI 依赖）。
//
//  设计原则：
//  - 统一代买/报销识别口径（供财务蒸馏、今日编排与后续发现共享）。
//  - 识别固定/分期标志、通用刚性生活账单关键词与 90 天跨月同额周期支出，避免将房租等固定支出误判为冲动消费。
//  - 原始金额仅在本地 localSlots 与比较计算中使用，不进远端脱敏摘要文案。
//

import Foundation

nonisolated enum ExpenseRigidity: String, Codable, Sendable, Equatable {
    case rigid
    case discretionary
    case proxyOrOrg
}

nonisolated struct FinanceDiscretionarySummary: Codable, Sendable, Equatable {
    var todayDiscretionaryCount: Int
    var yesterdayDiscretionaryCount: Int
    var yesterdayRigidCount: Int
    /// 去标识化刚性概念名列表（最多 3 项，不含金额）。
    var yesterdayRigidLabels: [String]
    /// 相对近 30 天日均可控消费等级："much_higher" | "higher" | "normal" | "lower" | nil
    var yesterdayVsBaselineLevel: String?
    var baselineActiveDays30d: Int
    /// 本机生成的脱敏定性结论（不含具体金额，供今天/画像/发现直接引用）。
    var deterministicConclusion: String?
}

nonisolated struct FinanceDiscretionaryAnalysis: Sendable, Equatable {
    var summary: FinanceDiscretionarySummary
    var classifications: [String: ExpenseRigidity]
    /// 仅限本机展示与输出核验的真实数值槽位（绝不上送未授权远端）。
    var localSlots: [String: String]
}

nonisolated enum HoloExpenseRigidityClassifier {

    static let proxyKeywords: [String] = [
        "帮朋友", "帮同事", "帮邻居", "帮家里", "帮妈", "帮爸",
        "代买", "代购", "代付", "垫付", "报销", "公费", "公司报销", "团建"
    ]

    static let rigidKeywords: [String] = [
        "房租", "房贷", "租金", "物业", "水电", "电费", "水费", "燃气", "煤气",
        "话费", "宽带", "社保", "公积金", "医保", "保险", "学费", "托费",
        "车贷", "停车费", "订阅", "会员续费"
    ]

    private static let genericConceptStopWords: Set<String> = [
        "消费", "支出", "付款", "支付", "微信", "支付宝", "转账",
        "其他", "杂项", "商品", "购物", "买东西", "日常"
    ]

    static func isProxyOrOrganization(_ note: String) -> Bool {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return proxyKeywords.contains { trimmed.contains($0) }
    }

    static func classify(
        _ inputs: [FinanceFeatureInput],
        now: Date,
        calendar: Calendar = .current
    ) -> [String: ExpenseRigidity] {
        var result: [String: ExpenseRigidity] = [:]
        var candidatesByConcept: [String: [FinanceFeatureInput]] = [:]
        let cutoff90 = calendar.date(byAdding: .day, value: -90, to: now) ?? now.addingTimeInterval(-90 * 86_400)

        for item in inputs {
            let note = item.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let category = item.categoryName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if isProxyOrOrganization(note) {
                result[item.id] = .proxyOrOrg
                continue
            }
            if item.isFixedOrRecurring {
                result[item.id] = .rigid
                continue
            }
            if matchesRigidKeyword(note: note, category: category) {
                result[item.id] = .rigid
                continue
            }

            result[item.id] = .discretionary
            if item.occurredAt >= cutoff90 && item.occurredAt <= now,
               let concept = normalizedConcept(note: note, category: category) {
                candidatesByConcept[concept, default: []].append(item)
            }
        }

        // 90 天跨月同额大额周期检测：至少出现在 2 个不同自然月、至少 2 笔正数金额、
        // 中位数 >= 300 且全部样本均在中位数 ±15% 范围内 → 归类为刚性周期账单。
        for (_, group) in candidatesByConcept {
            let positiveAmounts = group.compactMap(\.amount).filter { $0 > 0 }
            guard positiveAmounts.count >= 2 else { continue }

            var monthKeys = Set<String>()
            for entry in group {
                let comps = calendar.dateComponents([.year, .month], from: entry.occurredAt)
                if let y = comps.year, let m = comps.month {
                    monthKeys.insert("\(y)-\(m)")
                }
            }
            guard monthKeys.count >= 2 else { continue }

            let med = median(positiveAmounts)
            guard med >= 300 else { continue }
            let lower = med * 0.85
            let upper = med * 1.15
            let allWithinTolerance = positiveAmounts.allSatisfy { $0 >= lower && $0 <= upper }
            guard allWithinTolerance else { continue }

            for entry in group {
                result[entry.id] = .rigid
            }
        }

        return result
    }

    static func analyzeDiscretionary(
        _ inputs: [FinanceFeatureInput],
        now: Date,
        calendar: Calendar = .current
    ) -> FinanceDiscretionaryAnalysis {
        let classifications = classify(inputs, now: now, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)
        let baselineStart = calendar.date(byAdding: .day, value: -30, to: todayStart) ?? todayStart.addingTimeInterval(-30 * 86_400)

        var todayDiscCount = 0
        var todayDiscSum = 0.0
        var hasTodayDiscAmount = false

        var yesterdayDiscCount = 0
        var yesterdayDiscSum = 0.0
        var hasYesterdayDiscAmount = false

        var yesterdayRigidCount = 0
        var yesterdayRigidSum = 0.0
        var hasYesterdayRigidAmount = false
        var rigidLabels: [String] = []
        var seenRigidLabels = Set<String>()

        var baselineByDay: [Date: Double] = [:]

        for item in inputs {
            guard item.occurredAt <= now else { continue }
            let kind = classifications[item.id] ?? .discretionary
            let day = calendar.startOfDay(for: item.occurredAt)
            let amount = item.amount

            if day == todayStart {
                if kind == .discretionary {
                    todayDiscCount += 1
                    if let amount, amount > 0 {
                        todayDiscSum += amount
                        hasTodayDiscAmount = true
                    }
                }
                continue
            }

            if day == yesterdayStart {
                switch kind {
                case .discretionary:
                    yesterdayDiscCount += 1
                    if let amount, amount > 0 {
                        yesterdayDiscSum += amount
                        hasYesterdayDiscAmount = true
                    }
                case .rigid:
                    yesterdayRigidCount += 1
                    if let amount, amount > 0 {
                        yesterdayRigidSum += amount
                        hasYesterdayRigidAmount = true
                    }
                    if let label = displayConceptLabel(for: item),
                       seenRigidLabels.insert(label).inserted,
                       rigidLabels.count < 3 {
                        rigidLabels.append(label)
                    }
                case .proxyOrOrg:
                    break
                }
            }

            if day >= baselineStart && day < todayStart && kind == .discretionary {
                if let amount, amount > 0 {
                    baselineByDay[day, default: 0] += amount
                }
            }
        }

        let activeDays = baselineByDay.count
        let baselineDailyAvg: Double? = activeDays >= 5
            ? baselineByDay.values.reduce(0, +) / Double(activeDays)
            : nil

        let level: String?
        if let avg = baselineDailyAvg, avg > 0, hasYesterdayDiscAmount {
            let ratio = yesterdayDiscSum / avg
            let delta = yesterdayDiscSum - avg
            if ratio >= 1.8 && delta >= 50 {
                level = "much_higher"
            } else if ratio >= 1.35 {
                level = "higher"
            } else if ratio <= 0.6 {
                level = "lower"
            } else {
                level = "normal"
            }
        } else {
            level = nil
        }

        let conclusion: String?
        switch level {
        case "much_higher":
            conclusion = "昨日日常可控消费明显高于近30天常态"
        case "higher":
            conclusion = "昨日日常可控消费略高于近30天常态"
        case "lower":
            conclusion = yesterdayRigidCount > 0
                ? "昨日以固定账单为主，日常可控消费偏低"
                : "昨日日常可控消费低于近30天常态"
        case "normal":
            conclusion = yesterdayRigidCount > 0
                ? "昨日扣除固定账单后，日常可控消费整体平稳"
                : "昨日日常可控消费整体平稳"
        default:
            if yesterdayRigidCount > 0 && yesterdayDiscCount == 0 {
                conclusion = "昨日仅有固定账单支出，无额外可控消费"
            } else {
                conclusion = nil
            }
        }

        var localSlots: [String: String] = [:]
        if hasTodayDiscAmount {
            localSlots["finance.today_discretionary"] = formatCurrency(todayDiscSum)
        }
        if hasYesterdayDiscAmount {
            localSlots["finance.yesterday_discretionary"] = formatCurrency(yesterdayDiscSum)
        }
        if let avg = baselineDailyAvg {
            localSlots["finance.baseline_daily_discretionary"] = formatCurrency(avg)
        }
        if hasYesterdayRigidAmount {
            localSlots["finance.yesterday_rigid_total"] = formatCurrency(yesterdayRigidSum)
        }

        let summary = FinanceDiscretionarySummary(
            todayDiscretionaryCount: todayDiscCount,
            yesterdayDiscretionaryCount: yesterdayDiscCount,
            yesterdayRigidCount: yesterdayRigidCount,
            yesterdayRigidLabels: rigidLabels,
            yesterdayVsBaselineLevel: level,
            baselineActiveDays30d: activeDays,
            deterministicConclusion: conclusion
        )
        return FinanceDiscretionaryAnalysis(
            summary: summary,
            classifications: classifications,
            localSlots: localSlots
        )
    }

    // MARK: - Helpers

    private static func matchesRigidKeyword(note: String, category: String) -> Bool {
        rigidKeywords.contains { kw in
            (!note.isEmpty && note.contains(kw)) || (!category.isEmpty && category.contains(kw))
        }
    }

    private static func normalizedConcept(note: String, category: String) -> String? {
        if !note.isEmpty {
            let separators = CharacterSet(charactersIn: " ，,。；;、/\\|-—()（）[]【】")
            let first = note.components(separatedBy: separators).first { !$0.isEmpty } ?? note
            if first.count >= 2 && !genericConceptStopWords.contains(first) {
                return String(first.prefix(16))
            }
        }
        if category.count >= 2 && !genericConceptStopWords.contains(category) {
            return String(category.prefix(16))
        }
        return nil
    }

    private static func displayConceptLabel(for item: FinanceFeatureInput) -> String? {
        let note = item.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let category = item.categoryName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return normalizedConcept(note: note, category: category)
            ?? (category.isEmpty ? nil : String(category.prefix(12)))
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let count = sorted.count
        guard count > 0 else { return 0 }
        if count % 2 == 1 {
            return sorted[count / 2]
        } else {
            return (sorted[count / 2 - 1] + sorted[count / 2]) / 2.0
        }
    }

    private static func formatCurrency(_ value: Double) -> String {
        let roundedInt = value.rounded()
        if abs(value - roundedInt) < 0.05 {
            return "¥\(Int(roundedInt))"
        }
        return String(format: "¥%.1f", value)
    }
}
