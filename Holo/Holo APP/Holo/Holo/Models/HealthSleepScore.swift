//
//  HealthSleepScore.swift
//  Holo
//
//  主睡眠评分 v1（规则真源：docs/health/plans/2026-12-24-Holo主睡眠评分/产品与实施方案.md §3–4）。
//
//  只回答一件事：按 Holo 的时长目标，这一晚的主睡眠实际睡了多久、中途记录到多少清醒。
//  入睡早晚、小睡、深睡占比、体征都不计分；作息变化留给趋势，补觉留给当日总量。
//  不判断身体恢复、睡眠障碍或是否需要治疗，总分不得当作医学质量。
//
//  输入只认按晚还原结果（HealthNightSleepRecord），不读自然日合计、在床长度或钟点差。
//  纯函数：无网络、无持久化、无模型调用；出不了分时给明确原因，不以零替代未知、不折算缺项权重。
//

import Foundation

enum HealthSleepScore {

    /// 规则版本（参数调整时递增，供后续分数趋势按同一版本比较）
    static let version = 1

    /// 本地功能开关：关闭时评分行与看板改动回到原界面，不迁移或删除任何数据
    static let isEnabled = true

    /// 出分门槛：主段实际睡着不足 3 小时不评分（试用值，真实短睡也可能被挡住）
    static let minimumMainSeconds: TimeInterval = 180 * 60
    /// 中途清醒前 10 分钟不扣分
    static let awakeGraceSeconds: TimeInterval = 10 * 60
    /// 之后每 2 分钟扣 1 分，最多扣 25 分
    static let awakePenaltyPerSeconds: TimeInterval = 2 * 60
    static let awakePenaltyCap: Double = 25

    /// 主段最后一段睡着结束不到这么久，视为这一晚可能还没结束，不出分。
    /// 手表的睡眠是一小段一小段写入的，每段都已结束，「末段未结束」永远不成立，
    /// 只能按离查询时刻的远近判断（睡到一半查看、刚醒数据还没同步完，都会先给偏低的分）。
    static let settleSeconds: TimeInterval = 15 * 60
    /// 区间累计的浮点误差容差（核对用，不填洞）
    private static let accumulationTolerance: TimeInterval = 1

    /// 无法评分的原因（文案在 HealthSleepScoreRow 的扩展里，规则本身不含本地化）
    enum UnavailableReason: String, Sendable, CaseIterable {
        /// 结束日内有未裁决的来源冲突
        case sourceConflict
        /// 两段睡眠时长接近，暂不区分主睡眠
        case mainAmbiguous
        /// 缺主睡眠，或主睡眠实际睡着不足门槛
        case mainTooShort
        /// 主段可能不完整、未结束、区间无效或退出趋势
        case possiblyIncomplete
        /// 分期待确认、仅有笼统睡着记录——无法判断中途清醒
        case wakeUnobservable
        /// 主段中有冲突、时间轴缺口或覆盖不一致
        case unreliableCoverage
    }

    struct Scored: Equatable, Sendable {
        let endDate: Date
        /// 主段入睡与记录结束（可信睡着区间的首尾）
        let start: Date
        let asleepEnd: Date
        /// M：主段实际睡着秒数
        let asleepSeconds: TimeInterval
        /// W：主段内明确清醒秒数（完整分期内无清醒记录时为 0）
        let awakeSeconds: TimeInterval
        /// G：时长目标秒数
        let goalSeconds: TimeInterval
        /// D：时长基础分
        let durationPoints: Int
        /// L：清醒扣分
        let awakePenalty: Int
        let total: Int
        let version: Int

        /// 时长是否达到目标（按原始时长判断，不从分数推断：7 小时 58 分也能四舍五入到 100）
        var meetsDurationGoal: Bool { asleepSeconds >= goalSeconds }
    }

    enum Outcome: Equatable, Sendable {
        case scored(Scored)
        case unavailable(UnavailableReason)
    }

    typealias Interval = HealthSleepSampleAggregator.Interval

    /// 按顺序取首个不出分原因；全部通过才出分。
    /// - now：查询时刻。主段末次睡着结束晚于它视为未结束。
    static func evaluate(
        record: HealthNightSleepRecord,
        goalSeconds: TimeInterval,
        now: Date
    ) -> Outcome {
        // 结束日内任一冲突会话均阻止评分，包括被放进额外记录的冲突段
        let sessions = record.mainSession.map { [$0] } ?? []
        if (sessions + record.extraSessions).contains(where: { $0.stageStatus == .conflicting }) {
            return .unavailable(.sourceConflict)
        }
        if record.mainAmbiguous {
            return .unavailable(.mainAmbiguous)
        }
        guard let main = record.mainSession, main.asleepSeconds >= minimumMainSeconds else {
            return .unavailable(.mainTooShort)
        }
        if main.possiblyIncomplete || main.excludedFromTrends
            || main.asleepEnd > now || now.timeIntervalSince(main.asleepEnd) < settleSeconds
            || main.asleepEnd <= main.start {
            return .unavailable(.possiblyIncomplete)
        }
        // 首版要求主段为已证实分期，才有依据判断中途清醒
        guard main.stageStatus == .staged else {
            return .unavailable(.wakeUnobservable)
        }

        // 清醒可观测：主段时间轴裁到 [start, asleepEnd)。
        // S = core/deep/REM 并集，W = 明确 awake 并集；在床轨道不算清醒，笼统睡着不参与覆盖。
        let window = Interval(start: main.start, end: main.asleepEnd)
        var asleepIntervals: [Interval] = []
        var awakeIntervals: [Interval] = []
        for segment in main.timeline {
            let clipped = Interval(
                start: max(segment.start, window.start),
                end: min(segment.end, window.end)
            )
            guard clipped.end > clipped.start else { continue }
            switch segment.stage {
            case .asleepCore, .asleepDeep, .asleepREM:
                asleepIntervals.append(clipped)
            case .awake:
                awakeIntervals.append(clipped)
            case .conflict:
                return .unavailable(.unreliableCoverage)
            case .asleepUnspecified, .inBedAwake:
                continue
            }
        }
        // 同一段清醒被拆成多条或重复写入时只算一次（并集）
        let asleep = HealthSleepSampleAggregator.merged(asleepIntervals)
        let awake = HealthSleepSampleAggregator.merged(awakeIntervals)
        if let reason = coverageProblem(asleep: asleep, awake: awake, window: window, main: main) {
            return .unavailable(reason)
        }

        let asleepSeconds = totalLength(asleep)
        let awakeSeconds = totalLength(awake)
        let basePoints = Self.durationPoints(asleepSeconds: asleepSeconds, goalSeconds: goalSeconds)
        let penalty = Self.awakePenalty(awakeSeconds: awakeSeconds)
        return .scored(Scored(
            endDate: record.endDate,
            start: main.start,
            asleepEnd: main.asleepEnd,
            asleepSeconds: asleepSeconds,
            awakeSeconds: awakeSeconds,
            goalSeconds: goalSeconds,
            durationPoints: basePoints,
            awakePenalty: penalty,
            total: max(0, basePoints - penalty),
            version: version
        ))
    }

    /// D = round(min(100, 100 × M / G))。先分别取整、恰好半分向上；不能先把秒取整成分钟。
    static func durationPoints(asleepSeconds: TimeInterval, goalSeconds: TimeInterval) -> Int {
        Int((min(100, 100 * asleepSeconds / goalSeconds)).rounded(.toNearestOrAwayFromZero))
    }

    /// L = round(min(25, max(0, W − 10 分钟) / 2 分钟))
    static func awakePenalty(awakeSeconds: TimeInterval) -> Int {
        let exceeded = max(0, awakeSeconds - awakeGraceSeconds)
        return Int((min(awakePenaltyCap, exceeded / awakePenaltyPerSeconds)).rounded(.toNearestOrAwayFromZero))
    }

    // MARK: - 覆盖核对

    private static func totalLength(_ intervals: [Interval]) -> TimeInterval {
        intervals.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    }

    /// 返回 nil 表示可评分。按原始 Date 逐段首尾相接核对，只有累计量允许 1 秒浮点误差。
    private static func coverageProblem(
        asleep: [Interval],
        awake: [Interval],
        window: Interval,
        main: HealthNightSession
    ) -> UnavailableReason? {
        // S 与 W 不得交叠
        for asleepInterval in asleep {
            for awakeInterval in awake {
                let overlap = min(asleepInterval.end, awakeInterval.end).timeIntervalSince(
                    max(asleepInterval.start, awakeInterval.start)
                )
                if overlap > accumulationTolerance { return .unreliableCoverage }
            }
        }

        // S∪W 须完整覆盖窗口：不跨缺口合并，不把缺口算作清醒或睡着
        var cursor = window.start
        for interval in (asleep + awake).sorted(by: { $0.start < $1.start }) {
            if interval.start > cursor { return .unreliableCoverage }
            cursor = max(cursor, interval.end)
        }
        if cursor < window.end { return .unreliableCoverage }

        // S 须与还原器记录的主段实际睡着时长一致（存在仅由笼统睡着覆盖的片段时不一致）
        let asleepLength = totalLength(asleep)
        if abs(asleepLength - main.asleepSeconds) > accumulationTolerance {
            return .unreliableCoverage
        }
        return nil
    }
}

enum HealthSleepScoreText {

    /// 秒 → 本地化时长。秒位非零时显示到秒：展开复算时整分钟代入会算出不同分数，不能被显示掩盖。
    static func durationText(seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded()), 0)
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let secs = total % 60
        if hours > 0, minutes > 0 {
            if secs > 0 { return String(localized: "\(hours)小时\(minutes)分\(secs)秒") }
            return String(localized: "\(hours)小时\(minutes)分")
        }
        if hours > 0 {
            if secs > 0 { return String(localized: "\(hours)小时\(secs)秒") }
            return String(localized: "\(hours)小时")
        }
        if minutes > 0 {
            if secs > 0 { return String(localized: "\(minutes)分钟\(secs)秒") }
            return String(localized: "\(minutes)分钟")
        }
        return String(localized: "\(secs)秒")
    }

    /// 「主睡眠 7小时42分，中途清醒 18分钟」；完整分期内没有清醒记录时如实说记录到的情况
    static func summaryText(for scored: HealthSleepScore.Scored) -> String {
        let asleep = durationText(seconds: scored.asleepSeconds)
        let asleepText = String(localized: "主睡眠 \(asleep)")
        if scored.awakeSeconds > 0 {
            return String(localized: "\(asleepText)，中途清醒 \(durationText(seconds: scored.awakeSeconds))")
        }
        return String(localized: "\(asleepText)，完整分期内未记录到中途清醒")
    }
}
