//
//  HarnessMetricComputeEngine.swift
//  Holo
//
//  HoloAI Harness 2.0（P1）受控通用确定性计算引擎（iOS / macOS 共享，纯函数，零外部依赖）。
//  设计原则：
//  1. 所有数学聚合、差额、变化率、占比、连续天数、趋势与跨域对齐全部由确定性代码执行，
//     拒绝动态脚本沙箱，确保零审核风险与毫秒级端侧执行。
//  2. 只接受带来源标识（sourceId / factId）的结构化数据点，绝不替模型传入的自由数字背书。
//  3. 内置零分母保护、缺失值不补零、日度覆盖率门控与「跨域相关不等于因果」硬约束。
//

import Foundation

nonisolated enum HarnessMetricComputeEngine {

    // MARK: - 输入数据契约

    /// 单条确定性数据点（来自领域真源适配器，必带来源标识）
    struct DataPoint: Equatable, Sendable {
        let id: String
        let domain: String
        let timestamp: Date
        let category: String?
        let value: Double?
        let unit: String

        init(
            id: String,
            domain: String,
            timestamp: Date,
            category: String? = nil,
            value: Double?,
            unit: String = ""
        ) {
            self.id = id
            self.domain = domain
            self.timestamp = timestamp
            self.category = category
            self.value = value
            self.unit = unit
        }
    }

    // MARK: - 1. 基础聚合（sum / count / avg / min / max）— 缺失值不补零

    struct AggregateSummary: Equatable, Sendable {
        let validCount: Int
        let missingCount: Int
        let sum: Double
        let average: Double?
        let min: Double?
        let max: Double?
        let unit: String
    }

    static func aggregate(_ points: [DataPoint], unit: String = "") -> AggregateSummary {
        var validValues: [Double] = []
        var missing = 0
        for p in points {
            if let v = p.value, v.isFinite {
                validValues.append(v)
            } else {
                missing += 1
            }
        }
        guard !validValues.isEmpty else {
            return AggregateSummary(
                validCount: 0,
                missingCount: missing,
                sum: 0,
                average: nil,
                min: nil,
                max: nil,
                unit: unit.isEmpty ? (points.first?.unit ?? "") : unit
            )
        }
        let total = validValues.reduce(0, +)
        let avg = total / Double(validValues.count)
        return AggregateSummary(
            validCount: validValues.count,
            missingCount: missing,
            sum: roundTo4(total),
            average: roundTo4(avg),
            min: validValues.min().map(roundTo4),
            max: validValues.max().map(roundTo4),
            unit: unit.isEmpty ? (points.first?.unit ?? "") : unit
        )
    }

    // MARK: - 2. 分组与排行（groupBy / topK）— 显式保留未分类桶

    struct GroupBucket: Equatable, Sendable {
        let key: String
        let count: Int
        let sum: Double
        let share: Double?
    }

    struct GroupByResult: Equatable, Sendable {
        let buckets: [GroupBucket]
        let totalSum: Double
        let totalValidCount: Int
        let truncatedCount: Int
    }

    static func groupBy(
        _ points: [DataPoint],
        topK: Int? = nil,
        uncategorizedLabel: String = "未分类"
    ) -> GroupByResult {
        var totals: [String: (count: Int, sum: Double)] = [:]
        var grandTotal = 0.0
        var validCount = 0

        for p in points {
            guard let v = p.value, v.isFinite else { continue }
            let rawKey = p.category?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let key = rawKey.isEmpty ? uncategorizedLabel : rawKey
            let prev = totals[key] ?? (0, 0.0)
            totals[key] = (prev.count + 1, prev.sum + v)
            grandTotal += v
            validCount += 1
        }

        let sorted = totals.map { key, stat in
            let share: Double? = abs(grandTotal) > 1e-9 ? roundTo4(stat.sum / grandTotal) : nil
            return GroupBucket(key: key, count: stat.count, sum: roundTo4(stat.sum), share: share)
        }.sorted { lhs, rhs in
            if abs(lhs.sum - rhs.sum) > 1e-9 { return lhs.sum > rhs.sum }
            return lhs.key < rhs.key
        }

        if let limit = topK, limit > 0, sorted.count > limit {
            return GroupByResult(
                buckets: Array(sorted.prefix(limit)),
                totalSum: roundTo4(grandTotal),
                totalValidCount: validCount,
                truncatedCount: sorted.count - limit
            )
        }
        return GroupByResult(
            buckets: sorted,
            totalSum: roundTo4(grandTotal),
            totalValidCount: validCount,
            truncatedCount: 0
        )
    }

    // MARK: - 3. 去重（dedup）— 保留去重前后计数

    struct DedupResult: Equatable, Sendable {
        let uniquePoints: [DataPoint]
        let originalCount: Int
        let removedCount: Int
    }

    static func deduplicate(_ points: [DataPoint]) -> DedupResult {
        var seen = Set<String>()
        var kept: [DataPoint] = []
        for p in points {
            if seen.insert(p.id).inserted {
                kept.append(p)
            }
        }
        return DedupResult(
            uniquePoints: kept,
            originalCount: points.count,
            removedCount: points.count - kept.count
        )
    }

    // MARK: - 4. 差额与变化率（diff / pctChange）— 零分母保护

    struct ComparisonResult: Equatable, Sendable {
        let current: Double
        let baseline: Double
        let diff: Double
        /// 相对变化率（如 +0.2219 表示 +22.19%）；基期为 0 时恒为 nil
        let pctChange: Double?
        let isZeroBaseline: Bool
    }

    static func compare(current: Double, baseline: Double) -> ComparisonResult {
        let diff = roundTo4(current - baseline)
        if abs(baseline) < 1e-9 {
            return ComparisonResult(
                current: roundTo4(current),
                baseline: 0,
                diff: diff,
                pctChange: nil,
                isZeroBaseline: true
            )
        }
        let pct = roundTo4((current - baseline) / abs(baseline))
        return ComparisonResult(
            current: roundTo4(current),
            baseline: roundTo4(baseline),
            diff: diff,
            pctChange: pct,
            isZeroBaseline: false
        )
    }

    // MARK: - 5. 占比与增量贡献度（share / contribution）

    struct ShareResult: Equatable, Sendable {
        let part: Double
        let denominator: Double
        let ratio: Double?
        let isZeroDenominator: Bool
    }

    static func share(part: Double, denominator: Double) -> ShareResult {
        guard abs(denominator) >= 1e-9 else {
            return ShareResult(part: roundTo4(part), denominator: 0, ratio: nil, isZeroDenominator: true)
        }
        return ShareResult(
            part: roundTo4(part),
            denominator: roundTo4(denominator),
            ratio: roundTo4(part / denominator),
            isZeroDenominator: false
        )
    }

    // MARK: - 6. 连续天数（streak）— 支持自定义时区与跨天结算偏移 dayEndMinutes

    struct StreakResult: Equatable, Sendable {
        let currentStreakDays: Int
        let longestStreakDays: Int
        let activeDaysCount: Int
    }

    static func computeStreak(
        timestamps: [Date],
        asOf: Date,
        timeZone: TimeZone = .current,
        dayEndMinutes: Int = 0
    ) -> StreakResult {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let shiftSeconds = TimeInterval(-max(0, min(dayEndMinutes, 360)) * 60)

        func logicalDay(_ date: Date) -> Date {
            calendar.startOfDay(for: date.addingTimeInterval(shiftSeconds))
        }

        let asOfDay = logicalDay(asOf)
        let uniqueDays = Set(
            timestamps
                .filter { $0 <= asOf }
                .map { logicalDay($0) }
        ).sorted()

        guard !uniqueDays.isEmpty else {
            return StreakResult(currentStreakDays: 0, longestStreakDays: 0, activeDaysCount: 0)
        }

        var longest = 1
        var run = 1
        for i in 1..<uniqueDays.count {
            let diffDays = calendar.dateComponents([.day], from: uniqueDays[i - 1], to: uniqueDays[i]).day ?? 0
            if diffDays == 1 {
                run += 1
                if run > longest { longest = run }
            } else {
                run = 1
            }
        }

        // 当前连续天数：允许截止在今天或昨天（若今天尚未结束）
        let daySet = Set(uniqueDays)
        var current = 0
        var cursor: Date?
        if daySet.contains(asOfDay) {
            cursor = asOfDay
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: asOfDay), daySet.contains(yesterday) {
            cursor = yesterday
        }
        while let c = cursor, daySet.contains(c) {
            current += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: c)
        }

        return StreakResult(
            currentStreakDays: current,
            longestStreakDays: longest,
            activeDaysCount: uniqueDays.count
        )
    }

    // MARK: - 7. 趋势分析（trend）— 带日度覆盖率门控

    enum TrendDirection: String, Equatable, Sendable {
        case up
        case down
        case flat
        case insufficientCoverage
    }

    struct TrendResult: Equatable, Sendable {
        let direction: TrendDirection
        let observedDays: Int
        let totalWindowDays: Int
        let coverageRatio: Double
        let firstHalfAverage: Double?
        let secondHalfAverage: Double?
        let delta: Double?
        let isWeakTrend: Bool
    }

    static func computeTrend(
        dailyValues: [(dayKey: String, value: Double)],
        totalWindowDays: Int,
        minCoverageForStrongTrend: Double = 0.6,
        minObservedDays: Int = 4
    ) -> TrendResult {
        let sorted = dailyValues.filter { $0.value.isFinite }.sorted { $0.dayKey < $1.dayKey }
        let safeWindow = max(1, totalWindowDays)
        let coverage = roundTo4(Double(sorted.count) / Double(safeWindow))

        guard sorted.count >= minObservedDays else {
            return TrendResult(
                direction: .insufficientCoverage,
                observedDays: sorted.count,
                totalWindowDays: safeWindow,
                coverageRatio: coverage,
                firstHalfAverage: nil,
                secondHalfAverage: nil,
                delta: nil,
                isWeakTrend: true
            )
        }

        let mid = sorted.count / 2
        let firstHalf = sorted.prefix(mid).map(\.value)
        let secondHalf = sorted.suffix(sorted.count - mid).map(\.value)
        let firstAvg = firstHalf.reduce(0, +) / Double(firstHalf.count)
        let secondAvg = secondHalf.reduce(0, +) / Double(secondHalf.count)
        let delta = roundTo4(secondAvg - firstAvg)

        let threshold = max(1e-6, abs(firstAvg) * 0.05)
        let direction: TrendDirection
        if delta > threshold {
            direction = .up
        } else if delta < -threshold {
            direction = .down
        } else {
            direction = .flat
        }

        return TrendResult(
            direction: direction,
            observedDays: sorted.count,
            totalWindowDays: safeWindow,
            coverageRatio: coverage,
            firstHalfAverage: roundTo4(firstAvg),
            secondHalfAverage: roundTo4(secondAvg),
            delta: delta,
            isWeakTrend: coverage < minCoverageForStrongTrend
        )
    }

    // MARK: - 8. 跨域按日对齐（crossDomainAlign）— 交集日计算 + 永不禁松因果红线

    struct CrossDomainAlignmentResult: Equatable, Sendable {
        let domainA: String
        let domainB: String
        let overlapDays: Int
        let totalWindowDays: Int
        let overlapCoverage: Double
        let sampleSufficient: Bool
        /// 皮尔逊相关系数（样本不足或方差为 0 时为 nil）
        let pearsonCorrelation: Double?
        /// 架构硬红线：程序只产出相关性观察，永不授权模型输出因果断言
        let causalClaimAllowed: Bool
    }

    static func alignCrossDomain(
        domainA: String,
        dailyA: [String: Double],
        domainB: String,
        dailyB: [String: Double],
        totalWindowDays: Int,
        minOverlapDays: Int = 5,
        minOverlapCoverage: Double = 0.6
    ) -> CrossDomainAlignmentResult {
        let commonDays = Set(dailyA.keys).intersection(dailyB.keys).sorted()
        let pairs: [(Double, Double)] = commonDays.compactMap { day in
            guard let a = dailyA[day], let b = dailyB[day], a.isFinite, b.isFinite else { return nil }
            return (a, b)
        }
        let safeWindow = max(1, totalWindowDays)
        let coverage = roundTo4(Double(pairs.count) / Double(safeWindow))
        let sufficient = pairs.count >= minOverlapDays && coverage >= minOverlapCoverage

        guard sufficient else {
            return CrossDomainAlignmentResult(
                domainA: domainA,
                domainB: domainB,
                overlapDays: pairs.count,
                totalWindowDays: safeWindow,
                overlapCoverage: coverage,
                sampleSufficient: false,
                pearsonCorrelation: nil,
                causalClaimAllowed: false
            )
        }

        let n = Double(pairs.count)
        let meanA = pairs.map(\.0).reduce(0, +) / n
        let meanB = pairs.map(\.1).reduce(0, +) / n
        var num = 0.0
        var denA = 0.0
        var denB = 0.0
        for (a, b) in pairs {
            let da = a - meanA
            let db = b - meanB
            num += da * db
            denA += da * da
            denB += db * db
        }
        let denom = sqrt(denA * denB)
        let r: Double? = denom > 1e-9 ? roundTo4(num / denom) : nil

        return CrossDomainAlignmentResult(
            domainA: domainA,
            domainB: domainB,
            overlapDays: pairs.count,
            totalWindowDays: safeWindow,
            overlapCoverage: coverage,
            sampleSufficient: true,
            pearsonCorrelation: r,
            causalClaimAllowed: false
        )
    }

    // MARK: - 内部精度归一

    private static func roundTo4(_ value: Double) -> Double {
        (value * 10_000).rounded() / 10_000
    }
}
