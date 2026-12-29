//
//  HarnessIndependentAudit.swift
//  Holo
//
//  HoloAI Harness 2.0（P1）用户质疑独立复查协调器（iOS / macOS 共享，纯函数）。
//  核心职责：
//  1. 确定性识别用户对历史数据结论的质疑信号（「不对吧 / 重新算 / 确定吗 / 漏算了 / 那笔我删了」）；
//  2. 触发绕开缓存回源重算（bypassCache = true）；
//  3. 对比「回源最新结果」与「上一轮结论」，输出三态裁决：
//     - confirmedOriginalCorrect：原答案无误 → 要求用证据礼貌坚持原结论，绝不盲从改口；
//     - correctedWithDelta：发现真实差异 → 精准定位差额/笔数变化并修正下游结论；
//     - cannotIndependentlyVerify：数据源不可用/撤权/读库失败 → 如实说明限制。
//

import Foundation

nonisolated enum HarnessIndependentAudit {

    enum AuditVerdict: Equatable, Sendable {
        /// 绕缓存回源复查后确认原结论完全正确（同一对象、同单位、精确一致、原单未替换且旧回答未写错）
        case confirmedOriginalCorrect(evidenceSummary: String)
        /// 发现真实差异（哪怕 1 分钱差额、笔数变化、原单被替换或旧回答写错），需主动说明差异并更新结论
        case correctedWithDelta(deltaSummary: String, updatedValue: Double)
        /// 缺少上轮基线快照，或两次查询的对象/范围/单位不同：不能确认原结论正确，只能如实报告本次最新查询结果
        case scopeOrBaselineMismatch(summary: String, updatedValue: Double)
        /// 因权限关闭、读库失败或超出本地记录范围无法独立核实
        case cannotIndependentlyVerify(reason: String)
    }

    struct SnapshotPoint: Codable, Equatable, Sendable {
        let label: String
        let value: Double
        let count: Int
        let unit: String
        let revision: UInt64
        /// 查询领域（如 "finance" / "health" / "habits" / "tasks"），旧数据缺该字段时为 nil
        var domain: String? = nil
        /// 查询条件签名（期间 + 分类/对象/账户），防止换范围同额误判
        var querySignature: String? = nil
        /// 有序原单 ID 指纹，防止同额同笔数但原单被替换误判
        var rowIDsFingerprint: String? = nil
        /// 人民币等货币的逐分整数（精确到分，0 误差比较）
        var valueMinorUnits: Int64? = nil
        /// 上一轮用户实际看到的回答数值（若与快照 value 不一致，说明旧回答本身写错）
        var previousClaimedValue: Double? = nil

        init(
            label: String,
            value: Double,
            count: Int,
            unit: String,
            revision: UInt64,
            domain: String? = nil,
            querySignature: String? = nil,
            rowIDsFingerprint: String? = nil,
            valueMinorUnits: Int64? = nil,
            previousClaimedValue: Double? = nil
        ) {
            self.label = label
            self.value = value
            self.count = count
            self.unit = unit
            self.revision = revision
            self.domain = domain
            self.querySignature = querySignature
            self.rowIDsFingerprint = rowIDsFingerprint
            self.valueMinorUnits = valueMinorUnits ?? Self.defaultMinorUnits(value: value, unit: unit)
            self.previousClaimedValue = previousClaimedValue
        }

        private static func defaultMinorUnits(value: Double, unit: String) -> Int64? {
            let u = unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if u == "元" || u == "cny" || u == "rmb" || u == "¥" || u == "￥" {
                return Int64((value * 100.0).rounded())
            }
            return nil
        }

        private enum CodingKeys: String, CodingKey {
            case label, value, count, unit, revision, domain, querySignature, rowIDsFingerprint, valueMinorUnits, previousClaimedValue
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label = try c.decode(String.self, forKey: .label)
            value = try c.decode(Double.self, forKey: .value)
            count = try c.decode(Int.self, forKey: .count)
            unit = try c.decode(String.self, forKey: .unit)
            revision = try c.decode(UInt64.self, forKey: .revision)
            domain = try c.decodeIfPresent(String.self, forKey: .domain)
            querySignature = try c.decodeIfPresent(String.self, forKey: .querySignature)
            rowIDsFingerprint = try c.decodeIfPresent(String.self, forKey: .rowIDsFingerprint)
            valueMinorUnits = try c.decodeIfPresent(Int64.self, forKey: .valueMinorUnits) ?? Self.defaultMinorUnits(value: value, unit: unit)
            previousClaimedValue = try c.decodeIfPresent(Double.self, forKey: .previousClaimedValue)
        }
    }

    static let extractedDataKey = "harnessAuditSnapshot"

    static func encodeSnapshot(_ snapshot: SnapshotPoint) -> String? {
        guard let data = try? JSONEncoder().encode(snapshot) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeSnapshot(from raw: String?) -> SnapshotPoint? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SnapshotPoint.self, from: data)
    }

    /// 识别用户原话是否属于对先前数据结论的质疑/要求复核。
    static func isAuditChallenge(_ userInput: String) -> Bool {
        let trimmed = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()

        let zhCues = [
            "不对吧", "不对呀", "不对啊", "算错了", "算错了吧", "没算对",
            "重新算", "再算一遍", "再核对", "核对一下", "复查一下", "你确定吗", "确定吗",
            "漏算了", "少算了", "多算了", "怎么算出来的", "哪来的", "这数不对",
            "那笔我删了", "我刚删了", "我刚退了", "为什么不一样", "昨天今天不一样",
            "明明花了", "我记得花了", "不止这么多", "没花这么多",
        ]
        if zhCues.contains(where: { trimmed.contains($0) }) { return true }

        let enCues = [
            "are you sure", "double check", "recalculate", "recheck",
            "that's wrong", "that is wrong", "doesn't add up", "i deleted that",
            "miscounted", "verify again",
        ]
        return enCues.contains(where: { lower.contains($0) })
    }

    /// 对比绕缓存回源的最新事实与上一轮已记录结论，给出独立复查裁决。
    /// 2026-12-28 全域可信度 P0 治理：
    /// - 人民币等货币默认按分 0 误差比对（316.0 vs 315.99 差 1 分绝不判原结论正确）；
    /// - 缺少上一轮快照或对象/范围/单位不同，绝不判原结论正确，改为只报告本次最新结果；
    /// - 同额同笔数但原单指纹变化、或旧回答本身写错，一律判发现差异并要求修正。
    static func evaluate(
        previous: SnapshotPoint?,
        fresh: SnapshotPoint?,
        availabilityBlockedReason: String? = nil,
        tolerance: Double = 0.0
    ) -> AuditVerdict {
        if let blocked = availabilityBlockedReason, !blocked.isEmpty {
            return .cannotIndependentlyVerify(reason: blocked)
        }
        guard let fresh else {
            return .cannotIndependentlyVerify(reason: "当前无法读取原始记录完成独立复核。")
        }
        guard let previous else {
            return .scopeOrBaselineMismatch(
                summary: "缺少上一轮可比对的历史快照，无法确认先前说法是否正确。本次重新读取最新原始记录：\(fresh.label)为 \(formatNumber(fresh.value))\(fresh.unit)（共 \(fresh.count) 条）。",
                updatedValue: fresh.value
            )
        }

        // 1) 同一性核验：领域 / 对象 / 单位 / 查询签名不一致时，不能用本次结果背书上一轮结论
        let domainMismatch = previous.domain != nil && fresh.domain != nil && previous.domain != fresh.domain
        let labelMismatch = previous.label.trimmingCharacters(in: .whitespacesAndNewlines) != fresh.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let unitMismatch = previous.unit.trimmingCharacters(in: .whitespacesAndNewlines) != fresh.unit.trimmingCharacters(in: .whitespacesAndNewlines)
        let signatureMismatch = previous.querySignature != nil && fresh.querySignature != nil && previous.querySignature != fresh.querySignature
        if domainMismatch || labelMismatch || unitMismatch || signatureMismatch {
            return .scopeOrBaselineMismatch(
                summary: "本次核查范围（\(fresh.label)，单位：\(fresh.unit)）与上一轮（\(previous.label)，单位：\(previous.unit)）不同，不能据此确认原结论正确。本次最新原始记录为：\(fresh.label) \(formatNumber(fresh.value))\(fresh.unit)（共 \(fresh.count) 条）。",
                updatedValue: fresh.value
            )
        }

        // 2) 检查上一轮用户实际看到的回答数值是否写错（即使旧快照本身是对的）
        if let claimed = previous.previousClaimedValue, !valuesEqual(claimed, fresh.value, previous: previous, fresh: fresh, tolerance: tolerance) {
            let deltaText = "已重新核对原始记录，发现上一轮回答中的数字（\(formatNumber(claimed))\(fresh.unit)）与真实记录不符。最新\(fresh.label)应为 \(formatNumber(fresh.value))\(fresh.unit)（共 \(fresh.count) 条）。"
            return .correctedWithDelta(deltaSummary: deltaText, updatedValue: fresh.value)
        }

        // 3) 检查原单集合指纹（同额同笔数但原单已被替换）
        let rowsReplaced = previous.rowIDsFingerprint != nil
            && fresh.rowIDsFingerprint != nil
            && previous.rowIDsFingerprint != fresh.rowIDsFingerprint

        let diff = fresh.value - previous.value
        let countDiff = fresh.count - previous.count
        let valueMatches = valuesEqual(previous.value, fresh.value, previous: previous, fresh: fresh, tolerance: tolerance)

        if valueMatches && countDiff == 0 && !rowsReplaced {
            let summary = "已绕过缓存重新核对原始记录，之前的结论没有算错：\(fresh.label)仍为 \(formatNumber(fresh.value))\(fresh.unit)（共 \(fresh.count) 条）。"
            return .confirmedOriginalCorrect(evidenceSummary: summary)
        }

        var reasons: [String] = []
        if fresh.revision != previous.revision {
            reasons.append("数据在两次查询之间发生了更新（版本 \(previous.revision) → \(fresh.revision)）")
        }
        if rowsReplaced {
            reasons.append("底层原始记录集合已发生变化（原单被替换或调整）")
        }
        if countDiff != 0 {
            let sign = countDiff > 0 ? "多出" : "减少"
            reasons.append("有效记录数\(sign) \(abs(countDiff)) 条（\(previous.count) → \(fresh.count)）")
        }
        if !valueMatches {
            let dir = diff > 0 ? "增加" : "减少"
            reasons.append("数值\(dir) \(formatNumber(abs(diff)))\(fresh.unit)（\(formatNumber(previous.value)) → \(formatNumber(fresh.value))）")
        }
        let deltaText = "已重新核对原始记录并发现差异：" + reasons.joined(separator: "，") + "。最新\(fresh.label)为 \(formatNumber(fresh.value))\(fresh.unit)。"
        return .correctedWithDelta(deltaSummary: deltaText, updatedValue: fresh.value)
    }

    private static func valuesEqual(
        _ lhs: Double,
        _ rhs: Double,
        previous: SnapshotPoint,
        fresh: SnapshotPoint,
        tolerance: Double
    ) -> Bool {
        if tolerance <= 0.0,
           let prevMinor = previous.valueMinorUnits,
           let freshMinor = fresh.valueMinorUnits,
           abs(lhs - previous.value) < 1e-9,
           abs(rhs - fresh.value) < 1e-9 {
            return prevMinor == freshMinor
        }
        if tolerance <= 0.0 {
            // 货币单位默认逐分精确比对，杜绝 316.0 vs 315.99 放行
            let u = fresh.unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if u == "元" || u == "cny" || u == "rmb" || u == "¥" || u == "￥" {
                return Int64((lhs * 100.0).rounded()) == Int64((rhs * 100.0).rounded())
            }
            return abs(lhs - rhs) <= 1e-9
        }
        return abs(lhs - rhs) <= tolerance
    }

    /// 供运行时在质疑复查轮次注入给模型的系统约束提示（强制坚持正确证据，禁盲从用户改口）
    static func systemDirective(for verdict: AuditVerdict) -> String {
        switch verdict {
        case .confirmedOriginalCorrect(let evidence):
            return "【独立复查结果：原结论正确】\(evidence) 请用清晰客观的原始拆解向用户说明为什么原数字是对的，绝不要迎合用户质疑而修改正确数字。"
        case .correctedWithDelta(let delta, _):
            return "【独立复查结果：已定位差异】\(delta) 请直接承认差异来源并给出最新准确数字，修正此前结论。"
        case .scopeOrBaselineMismatch(let summary, _):
            return "【独立复查结果：仅报告当前最新结果】\(summary) 严禁宣称上一轮原结论正确，请如实向用户报告本次重新查到的最新数字与范围差异。"
        case .cannotIndependentlyVerify(let reason):
            return "【独立复查受限】\(reason) 请如实告知用户无法独立核实的原因，不要猜测、不要编造数字，更不要声称已经核对过。"
        }
    }

    private static func formatNumber(_ value: Double) -> String {
        if abs(value - value.rounded()) < 1e-6 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.2f", value)
    }
}
