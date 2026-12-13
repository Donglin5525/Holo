//
//  HealthBodyLoad.swift
//  Holo
//
//  健康模块独立能力：身体负荷（方向 A · 刻度留痕 · 算法 2.0）
//  三态隔离（全量睡眠/动态运动冷静期/日常去重步数去噪）+ 夜间/日间精确分轨对数基线 +
//  HRV 与相对心率双信号联合模型 + 连续簇与实时回落判定。
//  纯领域模型与分析器（nonisolated / Sendable），供 HealthRepository 与测试共用。
//

import Foundation
import HealthKit

// MARK: - 身体负荷档位与状态枚举

/// 身体负荷四档状态（去医疗化、非 0–100 伪精确打分）
enum BodyLoadTier: String, Codable, CaseIterable, Sendable {
    /// 放松：恢复充沛、日间波动舒缓
    case relaxed
    /// 平稳：落在个人近 30 天常态区间内
    case steady
    /// 偏紧绷：出现高于日常的安静紧绷采样、高负荷后已回落或晨起恢复偏弱
    case tense
    /// 高负荷：连续出现多次高紧绷采样且尚未持续回落
    case high

    var displayTitle: String {
        switch self {
        case .relaxed: return String(localized: "放松")
        case .steady: return String(localized: "平稳")
        case .tense: return String(localized: "偏紧绷")
        case .high: return String(localized: "高负荷")
        }
    }
}

/// 晨起恢复状态（由主睡眠区间内的生理信号与个人夜间常态对照）
enum MorningRecoveryTier: String, Codable, CaseIterable, Sendable {
    case abundant
    case steady
    case weak
    case unavailable

    var badgeText: String {
        switch self {
        case .abundant: return String(localized: "晨起恢复充沛")
        case .steady: return String(localized: "晨起恢复平稳")
        case .weak: return String(localized: "晨起恢复偏弱")
        case .unavailable: return String(localized: "夜间暂无采样")
        }
    }
}

/// 体感轻校准标签（帮助区分生理兴奋与心理心累）
enum BodyLoadCalibrationTag: String, Codable, CaseIterable, Identifiable, Sendable {
    case mentallyDrained
    case focusedExcited
    case caffeineOrActivity
    case unwell

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mentallyDrained: return String(localized: "事多心累")
        case .focusedExcited: return String(localized: "专注亢奋")
        case .caffeineOrActivity: return String(localized: "刚喝咖啡/动完")
        case .unwell: return String(localized: "身体不适")
        }
    }

    /// 选后是否引导顺手留一条「想法」
    var suggestsThoughtCapture: Bool {
        self == .mentallyDrained
    }
}

// MARK: - 2.0 辅助输入结构

/// 纯时间区间（用于原始睡眠段合并与二分查找）
nonisolated struct BodyLoadTimeInterval: Equatable, Sendable {
    let start: Date
    let end: Date
}

/// 2 分钟去重步数桶（由 HKStatisticsCollectionQuery .cumulativeSum 产出）
nonisolated struct BodyLoadStepBucket: Equatable, Sendable {
    let start: Date
    let end: Date
    let steps: Double
}

// MARK: - 24 小时刻度轨与快照数据结构

/// 单个日间安静采样点（只在手表实际采样时刻落点，未测时段留白）
struct BodyLoadSamplePoint: Identifiable, Equatable, Sendable {
    let id: TimeInterval
    let date: Date
    /// 当日小时刻度（0.0...24.0）
    let hourFraction: Double
    let hrvMs: Double
    let heartRateBpm: Double?
    let tier: BodyLoadTier
    /// 刻度针视觉高度归一化值（0.22...0.92）
    let normalizedHeight: Double
}

/// 运动与冷静期排除带（避免把锻炼心率误判为身体紧绷）
struct BodyLoadExcludedBand: Identifiable, Equatable, Sendable {
    let id: String
    let startHour: Double
    let endHour: Double
    let label: String
}

/// 当日睡眠恢复底带（支持主睡眠、回笼觉、午睡及当晚已入睡段）
struct BodyLoadSleepBand: Identifiable, Equatable, Sendable {
    let startHour: Double
    let endHour: Double
    let asleepHours: Double

    var id: String {
        String(format: "%.3f-%.3f", startHour, endHour)
    }
}

/// 个人近 30 天基线统计（仅与自己比较，不套用人群均值；2.0 支持夜间/日间对数分轨）
nonisolated struct BodyLoadBaseline: Equatable, Sendable {
    let recordedDays: Int
    let requiredDays: Int
    let hrvMedian: Double?
    let hrvQ25: Double?
    let hrvQ75: Double?
    let rhrMedian: Double?
    let rhrQ25: Double?
    let rhrQ75: Double?

    /// 2.0 分轨基线（对数空间）
    let daytimeSampleCount: Int
    let requiredDaytimeSamples: Int
    let daytimeLnMedian: Double?
    let daytimeLnIQR: Double?
    let nightLnMedian: Double?
    let nightLnIQR: Double?
    let usesSplitTracks: Bool

    init(
        recordedDays: Int,
        requiredDays: Int,
        hrvMedian: Double?,
        hrvQ25: Double?,
        hrvQ75: Double?,
        rhrMedian: Double?,
        rhrQ25: Double?,
        rhrQ75: Double?,
        daytimeSampleCount: Int = 0,
        requiredDaytimeSamples: Int = 10,
        daytimeLnMedian: Double? = nil,
        daytimeLnIQR: Double? = nil,
        nightLnMedian: Double? = nil,
        nightLnIQR: Double? = nil,
        usesSplitTracks: Bool = false
    ) {
        self.recordedDays = recordedDays
        self.requiredDays = requiredDays
        self.hrvMedian = hrvMedian
        self.hrvQ25 = hrvQ25
        self.hrvQ75 = hrvQ75
        self.rhrMedian = rhrMedian
        self.rhrQ25 = rhrQ25
        self.rhrQ75 = rhrQ75
        self.daytimeSampleCount = daytimeSampleCount
        self.requiredDaytimeSamples = requiredDaytimeSamples
        self.daytimeLnMedian = daytimeLnMedian
        self.daytimeLnIQR = daytimeLnIQR
        self.nightLnMedian = nightLnMedian
        self.nightLnIQR = nightLnIQR
        self.usesSplitTracks = usesSplitTracks
    }

    var isReady: Bool {
        guard recordedDays >= requiredDays else { return false }
        if usesSplitTracks {
            return daytimeSampleCount >= requiredDaytimeSamples && daytimeLnMedian != nil
        }
        return hrvMedian != nil
    }

    /// 已满 7 天但日间安静采样仍不足
    var isWaitingForDaytimeSamples: Bool {
        usesSplitTracks && recordedDays >= requiredDays && daytimeSampleCount < requiredDaytimeSamples
    }
}

/// 身体负荷整体阶段
enum BodyLoadPhase: Equatable, Sendable {
    case ready(BodyLoadTier)
    case buildingBaseline(recordedDays: Int, requiredDays: Int)
    case noWatchData

    var heroTitle: String {
        switch self {
        case .ready(let tier): return tier.displayTitle
        case .buildingBaseline: return String(localized: "建立常态中")
        case .noWatchData: return String(localized: "暂无手表数据")
        }
    }

    var readyTier: BodyLoadTier? {
        if case .ready(let tier) = self { return tier }
        return nil
    }
}

/// 某一日的身体负荷完整分析结果
struct BodyLoadDaySnapshot: Equatable, Sendable {
    let date: Date
    let phase: BodyLoadPhase
    let morningRecovery: MorningRecoveryTier
    /// 主睡眠底带（向后兼容；多段睡眠请优先读取 sleepBands）
    let sleepBand: BodyLoadSleepBand?
    /// 当日全部睡眠底带（主睡眠 + 回笼觉/午睡 + 当晚已入睡段，仅含真实睡眠不含内部缓冲）
    let sleepBands: [BodyLoadSleepBand]
    let daytimeSamples: [BodyLoadSamplePoint]
    let excludedWorkouts: [BodyLoadExcludedBand]
    let baseline: BodyLoadBaseline
    let latestDaytimeHRV: Double?
    let latestRestingHR: Double?
    let nightRespiratoryRate: Double?
    let summaryText: String
    let detailLeadText: String
    let peakWindowText: String?
    let shouldPromptCalibration: Bool
}

// MARK: - 分析器（纯函数）

nonisolated enum HealthBodyLoadAnalyzer {

    static let baselineRequiredDays = 7
    static let baselineRequiredDaytimeSamples = 10
    /// 醒后睡眠惯性/皮质醇觉醒缓冲时长（15 分钟）
    static let sleepWakeBufferSeconds: TimeInterval = 15 * 60
    /// 连续偏高簇允许的最大相邻采样间隔（3.5 小时，适配 Apple Watch 离散采样节律）
    static let clusterMaxGapSeconds: TimeInterval = 3.5 * 3600
    /// 默认轻度运动冷静缓冲（向后兼容常量）
    static let workoutCooldownSeconds: TimeInterval = 15 * 60

    static func analyze(
        date: Date,
        sleepSession: HealthNightSession?,
        extraSleepSessions: [HealthNightSession] = [],
        rawAsleepIntervals: [BodyLoadTimeInterval] = [],
        nightVitals: HealthNightVitals?,
        daytimeHRVSamples: [HealthVitalSample],
        daytimeHeartRates: [HealthVitalSample],
        stepBuckets: [BodyLoadStepBucket] = [],
        workoutSessions: [WorkoutSessionData],
        baselineDailyVitals: [DailyVitals],
        historicalHRVSamples: [HealthVitalSample] = [],
        historicalAsleepIntervals: [BodyLoadTimeInterval] = [],
        isToday: Bool? = nil,
        calendar: Calendar = .current
    ) -> BodyLoadDaySnapshot {
        let dayStart = calendar.startOfDay(for: date)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        let resolvedIsToday = isToday ?? calendar.isDateInToday(dayStart)

        let baseline = computeBaseline(
            beforeDayStart: dayStart,
            baselineDailyVitals: baselineDailyVitals,
            historicalHRVSamples: historicalHRVSamples,
            historicalAsleepIntervals: historicalAsleepIntervals,
            calendar: calendar
        )

        // 1. 构造当日所有睡眠排除区间（含醒后 15 分钟缓冲）与刻度轨展示底带（仅真实睡眠）
        let allSessions: [HealthNightSession] = (sleepSession.map { [$0] } ?? []) + extraSleepSessions
        let sleepExclusionIntervals = buildSleepExclusionIntervals(
            sessions: allSessions,
            rawAsleepIntervals: rawAsleepIntervals
        )
        let sleepBands = buildSleepBands(
            sessions: allSessions,
            rawAsleepIntervals: rawAsleepIntervals,
            dayStart: dayStart,
            dayEnd: dayEnd
        )
        let primarySleepBand: BodyLoadSleepBand? = {
            if let sleepSession {
                return buildSingleSleepBand(sleepSession: sleepSession, dayStart: dayStart, dayEnd: dayEnd)
            }
            return sleepBands.max(by: { $0.asleepHours < $1.asleepHours })
        }()

        // 2. 运动展示带与按强度动态冷静期排除窗
        let excludedWorkouts = buildExcludedWorkouts(
            workoutSessions: workoutSessions,
            dayStart: dayStart,
            dayEnd: dayEnd
        )
        let workoutExclusionWindows: [BodyLoadTimeInterval] = workoutSessions.map { session in
            BodyLoadTimeInterval(
                start: session.start,
                end: session.end.addingTimeInterval(workoutCooldown(for: session))
            )
        }

        // 3. 判定是否存在覆盖凌晨（00:00–10:00）的睡眠段；仅缺凌晨睡眠时启用动态醒来推断
        let morningEnd = dayStart.addingTimeInterval(10 * 3600)
        let hasMorningSleep = sleepExclusionIntervals.contains { interval in
            interval.end > dayStart && interval.start < morningEnd
        }
        let inferredWakeTime: Date? = hasMorningSleep ? nil : inferWakeTimeWithoutSleepRecord(
            dayStart: dayStart,
            stepBuckets: stepBuckets,
            historicalAsleepIntervals: historicalAsleepIntervals,
            calendar: calendar
        )

        // 4. 三态过滤：排除睡眠态、无睡眠兜底醒前态、运动与冷静期、日常快走活动余波
        struct CandidateSample {
            let sample: HealthVitalSample
            let heartRate: Double?
            let isLightActivity: Bool
        }

        let sortedHR = daytimeHeartRates.sorted { $0.date < $1.date }
        let sortedSteps = stepBuckets.sorted { $0.start < $1.start }

        var candidates: [CandidateSample] = []
        for sample in daytimeHRVSamples.sorted(by: { $0.date < $1.date }) {
            guard sample.date >= dayStart, sample.date < dayEnd, sample.value > 0 else { continue }

            // 4a. 全部睡眠段（含主睡眠、回笼觉、午睡、跨日早睡 + 15 分钟醒后缓冲）
            if containsDate(sample.date, inSorted: sleepExclusionIntervals) {
                continue
            }

            // 4b. 运动与动态冷静期
            if workoutExclusionWindows.contains(where: { sample.date >= $0.start && sample.date <= $0.end }) {
                continue
            }

            let hr = matchedHeartRate(at: sample.date, inSorted: sortedHR)

            // 4c. 仅当缺少凌晨睡眠记录时走动态醒来与睡眠低心率保护
            if let wake = inferredWakeTime {
                if sample.date < wake {
                    continue
                }
                if sample.date < morningEnd,
                   let hr,
                   let rhr = baseline.rhrMedian,
                   hr <= rhr * 1.07 {
                    let nearbySteps = stepsInWindow(
                        start: sample.date.addingTimeInterval(-20 * 60),
                        end: sample.date.addingTimeInterval(20 * 60),
                        buckets: sortedSteps
                    )
                    if nearbySteps == 0 {
                        continue
                    }
                }
            }

            // 4d. 日常活动去噪（基于 HealthKit 原生去重 2 分钟步数桶）
            let recentSteps = stepsInWindow(
                start: sample.date.addingTimeInterval(-10 * 60),
                end: sample.date.addingTimeInterval(2 * 60),
                buckets: sortedSteps
            )
            if recentSteps >= 200 {
                continue
            }
            let isLightActivity = recentSteps >= 80
            candidates.append(CandidateSample(sample: sample, heartRate: hr, isLightActivity: isLightActivity))
        }

        let todayExactResting = baselineDailyVitals
            .first(where: { calendar.isDate($0.date, inSameDayAs: dayStart) })?.restingHeartRate
        let latestResting = todayExactResting ?? baseline.rhrMedian
        let nightResp = nightVitals?.respiratory.median
            ?? baselineDailyVitals.first(where: { calendar.isDate($0.date, inSameDayAs: dayStart) })?.respiratoryRate
        let nightHRVMedian = resolveNightHRVMedian(nightVitals: nightVitals)

        // 全空态判断：无历史基线且当日无任何手表信号
        let hasAnyTodaySignal = !candidates.isEmpty || !sleepBands.isEmpty || nightHRVMedian != nil || !workoutSessions.isEmpty
        if baseline.recordedDays == 0 && !hasAnyTodaySignal {
            return BodyLoadDaySnapshot(
                date: dayStart,
                phase: .noWatchData,
                morningRecovery: .unavailable,
                sleepBand: nil,
                sleepBands: [],
                daytimeSamples: [],
                excludedWorkouts: [],
                baseline: baseline,
                latestDaytimeHRV: nil,
                latestRestingHR: nil,
                nightRespiratoryRate: nil,
                summaryText: String(localized: "佩戴 Apple Watch 记录睡眠与日间心率波动后，将在此生成你的每日身体负荷轨。"),
                detailLeadText: String(localized: "当前尚未读取到 Apple Watch 的睡眠或心率变异性样本。"),
                peakWindowText: nil,
                shouldPromptCalibration: false
            )
        }

        // 冷启动积累期：保留刻度针展示，绝不贴偏离/紧绷结论
        guard baseline.isReady,
              let daytimeLnMedian = baseline.daytimeLnMedian,
              let daytimeLnIQR = baseline.daytimeLnIQR else {
            let neutralPoints = candidates.map { item in
                BodyLoadSamplePoint(
                    id: item.sample.date.timeIntervalSince1970,
                    date: item.sample.date,
                    hourFraction: hourFraction(of: item.sample.date, dayStart: dayStart),
                    hrvMs: item.sample.value,
                    heartRateBpm: item.heartRate,
                    tier: .steady,
                    normalizedHeight: 0.44
                )
            }
            let summary: String
            let lead: String
            if baseline.isWaitingForDaytimeSamples {
                summary = String(localized: "已满 7 天，但日间安静采样尚少。再积累几次手表白天采样即可开启个人常态对照。")
                lead = String(localized: "当前已记录 \(baseline.daytimeSampleCount) 次日间采样（需满 \(baseline.requiredDaytimeSamples) 次），暂仅如实留痕。")
            } else {
                let remaining = max(1, baseline.requiredDays - baseline.recordedDays)
                summary = String(localized: "每个人的日常生理节律差异很大。再积累 \(remaining) 天记录即可生成专属于你的身体负荷档位。")
                lead = String(localized: "前 7 天仅如实记录手表采样点（\(resolvedIsToday ? "今日" : "当日") \(neutralPoints.count) 次），满 7 天后开启个人常态对照。")
            }
            return BodyLoadDaySnapshot(
                date: dayStart,
                phase: .buildingBaseline(recordedDays: baseline.recordedDays, requiredDays: baseline.requiredDays),
                morningRecovery: nightHRVMedian == nil ? .unavailable : .steady,
                sleepBand: primarySleepBand,
                sleepBands: sleepBands,
                daytimeSamples: neutralPoints,
                excludedWorkouts: excludedWorkouts,
                baseline: baseline,
                latestDaytimeHRV: neutralPoints.last?.hrvMs,
                latestRestingHR: latestResting,
                nightRespiratoryRate: nightResp,
                summaryText: summary,
                detailLeadText: lead,
                peakWindowText: nil,
                shouldPromptCalibration: false
            )
        }

        // 5. 晨起恢复评估（严格同口径：夜间对数 HRV + 同口径当日静息心率）
        let rhrIQR: Double? = {
            if let q25 = baseline.rhrQ25, let q75 = baseline.rhrQ75 {
                return max(q75 - q25, 3.0)
            }
            return nil
        }()
        let morningRecovery = classifyMorningRecovery(
            nightHRVMedian: nightHRVMedian,
            nightLnMedian: baseline.nightLnMedian,
            nightLnIQR: baseline.nightLnIQR,
            todayRestingHR: todayExactResting,
            rhrMedian: baseline.rhrMedian,
            rhrIQR: rhrIQR
        )

        // 6. 日间单点双信号评分（对数归一化 + 相对心率比例闸门 + 极端塌陷逃生口）
        let points: [BodyLoadSamplePoint] = candidates.map { item in
            let (tier, height) = classifyDaytimeSample(
                hrvMs: item.sample.value,
                heartRateBpm: item.heartRate,
                isLightActivity: item.isLightActivity,
                daytimeLnMedian: daytimeLnMedian,
                daytimeLnIQR: daytimeLnIQR,
                rhrMedian: baseline.rhrMedian,
                rhrIQR: rhrIQR
            )
            return BodyLoadSamplePoint(
                id: item.sample.date.timeIntervalSince1970,
                date: item.sample.date,
                hourFraction: hourFraction(of: item.sample.date, dayStart: dayStart),
                hrvMs: item.sample.value,
                heartRateBpm: item.heartRate,
                tier: tier,
                normalizedHeight: height
            )
        }

        // 7. 连续簇检测与实时回落判定
        let clusters = detectElevatedClusters(points: points)
        let highClusters = clusters.filter { cluster in
            cluster.count >= 2 && cluster.contains { $0.tier == .high }
        }
        let elevated = points.filter { $0.tier == .tense || $0.tier == .high }

        let latestHighCluster = highClusters.last
        let recoveredAfterHighCluster: Bool = {
            guard let cluster = latestHighCluster, let clusterEnd = cluster.last?.date else { return false }
            let trailing = points.filter { $0.date > clusterEnd }
            guard let lastPoint = trailing.last,
                  lastPoint.tier == .steady || lastPoint.tier == .relaxed else {
                return false
            }
            // 检查簇后是否存在 ≥ 2 个连续平稳/放松恢复点
            var consecutiveCalm = 0
            for pt in trailing {
                if pt.tier == .steady || pt.tier == .relaxed {
                    consecutiveCalm += 1
                    if consecutiveCalm >= 2 { return true }
                } else {
                    consecutiveCalm = 0
                }
            }
            return false
        }()

        let dayTier: BodyLoadTier = {
            if latestHighCluster != nil {
                return recoveredAfterHighCluster ? .tense : .high
            }
            if !elevated.isEmpty || morningRecovery == .weak {
                return .tense
            }
            if morningRecovery == .abundant && elevated.isEmpty {
                return .relaxed
            }
            if points.count >= 2 && points.allSatisfy({ $0.tier == .relaxed }) && morningRecovery != .weak {
                return .relaxed
            }
            return .steady
        }()

        let peakCluster: [BodyLoadSamplePoint]? = {
            if let latestHighCluster { return latestHighCluster }
            if let multiTense = clusters.last(where: { $0.count >= 2 }) { return multiTense }
            return clusters.last
        }()
        let peakWindow = peakCluster.flatMap { formatPeakWindow(elevated: $0) }

        let (summaryText, detailLeadText) = composeNarratives(
            tier: dayTier,
            isToday: resolvedIsToday,
            recoveredAfterHighCluster: recoveredAfterHighCluster,
            morningRecovery: morningRecovery,
            sleepBand: primarySleepBand,
            points: points,
            elevated: elevated,
            excludedWorkouts: excludedWorkouts,
            peakWindow: peakWindow
        )

        let shouldPrompt = (dayTier == .tense || dayTier == .high) && !elevated.isEmpty

        return BodyLoadDaySnapshot(
            date: dayStart,
            phase: .ready(dayTier),
            morningRecovery: morningRecovery,
            sleepBand: primarySleepBand,
            sleepBands: sleepBands,
            daytimeSamples: points,
            excludedWorkouts: excludedWorkouts,
            baseline: baseline,
            latestDaytimeHRV: points.last?.hrvMs,
            latestRestingHR: latestResting,
            nightRespiratoryRate: nightResp,
            summaryText: summaryText,
            detailLeadText: detailLeadText,
            peakWindowText: peakWindow,
            shouldPromptCalibration: shouldPrompt
        )
    }

    // MARK: - 基线计算（60 天缓存窗口内按 30 天切片 + 夜间/日间分轨 + 对数归一化）

    private static func computeBaseline(
        beforeDayStart dayStart: Date,
        baselineDailyVitals: [DailyVitals],
        historicalHRVSamples: [HealthVitalSample],
        historicalAsleepIntervals: [BodyLoadTimeInterval],
        calendar: Calendar
    ) -> BodyLoadBaseline {
        let windowStart = calendar.date(byAdding: .day, value: -HealthThresholds.vitalsWindowDays, to: dayStart) ?? dayStart

        let priorVitals = baselineDailyVitals.filter {
            let d = calendar.startOfDay(for: $0.date)
            return d >= windowStart && d < dayStart
        }
        let rhrValues = priorVitals.compactMap(\.restingHeartRate).filter { $0 > 0 }.sorted()
        let rhrMedian = median(ofSorted: rhrValues)
        let rhrQ25 = percentile(0.25, ofSorted: rhrValues)
        let rhrQ75 = percentile(0.75, ofSorted: rhrValues)

        let priorRawHRV = historicalHRVSamples.filter {
            $0.date >= windowStart && $0.date < dayStart && $0.value > 0
        }

        // 优先走 2.0 原始样本精确分轨路径
        if !priorRawHRV.isEmpty {
            let bufferedSleep = mergeIntervals(
                historicalAsleepIntervals.map {
                    BodyLoadTimeInterval(start: $0.start, end: $0.end.addingTimeInterval(sleepWakeBufferSeconds))
                },
                mergeGap: 0
            )

            // 预计算哪些历史日存在真实睡眠记录，以及近 14 天中位起床/入睡钟点（用于无睡眠历史日）
            var daysWithSleep = Set<Date>()
            for interval in historicalAsleepIntervals {
                daysWithSleep.insert(calendar.startOfDay(for: interval.end))
                daysWithSleep.insert(calendar.startOfDay(for: interval.start))
            }
            let (typicalWakeHour, typicalBedHour) = computeTypicalAwakeHours(
                beforeDayStart: dayStart,
                historicalAsleepIntervals: historicalAsleepIntervals,
                calendar: calendar
            )

            var nightByDay: [Date: [Double]] = [:]
            var daytimeByDayHour: [String: [Double]] = [:]
            var allRecordedDays = Set<Date>()

            for sample in priorRawHRV {
                let sampleDay = calendar.startOfDay(for: sample.date)
                allRecordedDays.insert(sampleDay)
                let lnVal = log(max(sample.value, 1.0))

                if containsDate(sample.date, inSorted: bufferedSleep) {
                    nightByDay[sampleDay, default: []].append(lnVal)
                } else {
                    // 若该日完全无睡眠记录，按个人近 14 天典型清醒窗口（无历史睡眠则 07:00–23:30）过滤
                    if !daysWithSleep.contains(sampleDay) {
                        let hrFrac = hourFraction(of: sample.date, dayStart: sampleDay)
                        let inAwakeWindow: Bool
                        if typicalWakeHour < typicalBedHour {
                            inAwakeWindow = hrFrac >= typicalWakeHour && hrFrac <= typicalBedHour
                        } else {
                            // 夜班作息（例如 16:00 醒、次日 08:00 睡）
                            inAwakeWindow = hrFrac >= typicalWakeHour || hrFrac <= typicalBedHour
                        }
                        guard inAwakeWindow else { continue }
                    }
                    // 同日同小时先取中位数再入池，防止单小时多次正念深呼吸拉偏 30 天权重
                    let hourBucket = Int(floor(hourFraction(of: sample.date, dayStart: sampleDay)))
                    let key = "\(Int(sampleDay.timeIntervalSince1970))-\(hourBucket)"
                    daytimeByDayHour[key, default: []].append(lnVal)
                }
            }

            let nightDailyMedians = nightByDay.values.compactMap { median(ofSorted: $0.sorted()) }.sorted()
            let nightLnMedian = median(ofSorted: nightDailyMedians)
            let nightLnIQR: Double? = {
                guard nightLnMedian != nil else { return nil }
                if let q25 = percentile(0.25, ofSorted: nightDailyMedians),
                   let q75 = percentile(0.75, ofSorted: nightDailyMedians) {
                    return max(q75 - q25, 0.15)
                }
                return 0.15
            }()

            let daytimeHourlyLn = daytimeByDayHour.values.compactMap { median(ofSorted: $0.sorted()) }.sorted()
            let daytimeLnMedian = median(ofSorted: daytimeHourlyLn)
            let daytimeLnQ25 = percentile(0.25, ofSorted: daytimeHourlyLn)
            let daytimeLnQ75 = percentile(0.75, ofSorted: daytimeHourlyLn)
            let daytimeLnIQR: Double? = {
                guard daytimeLnMedian != nil else { return nil }
                if let q25 = daytimeLnQ25, let q75 = daytimeLnQ75 {
                    return max(q75 - q25, 0.22)
                }
                return 0.22
            }()

            return BodyLoadBaseline(
                recordedDays: allRecordedDays.count,
                requiredDays: baselineRequiredDays,
                hrvMedian: daytimeLnMedian.map { exp($0) },
                hrvQ25: daytimeLnQ25.map { exp($0) },
                hrvQ75: daytimeLnQ75.map { exp($0) },
                rhrMedian: rhrMedian,
                rhrQ25: rhrQ25,
                rhrQ75: rhrQ75,
                daytimeSampleCount: daytimeHourlyLn.count,
                requiredDaytimeSamples: baselineRequiredDaytimeSamples,
                daytimeLnMedian: daytimeLnMedian,
                daytimeLnIQR: daytimeLnIQR,
                nightLnMedian: nightLnMedian,
                nightLnIQR: nightLnIQR,
                usesSplitTracks: true
            )
        }

        // 兼容降级路径（未传 60 天原始样本，仅基于 DailyVitals 构造对数基线并放宽单点离散度）
        let hrvValues = priorVitals.compactMap(\.heartRateVariability).filter { $0 > 0 }.sorted()
        let lnValues = hrvValues.map { log(max($0, 1.0)) }
        let lnMedian = median(ofSorted: lnValues)
        let lnQ25 = percentile(0.25, ofSorted: lnValues)
        let lnQ75 = percentile(0.75, ofSorted: lnValues)
        let rawLnIQR = (lnQ25 != nil && lnQ75 != nil) ? (lnQ75! - lnQ25!) : 0.18

        return BodyLoadBaseline(
            recordedDays: hrvValues.count,
            requiredDays: baselineRequiredDays,
            hrvMedian: median(ofSorted: hrvValues),
            hrvQ25: percentile(0.25, ofSorted: hrvValues),
            hrvQ75: percentile(0.75, ofSorted: hrvValues),
            rhrMedian: rhrMedian,
            rhrQ25: rhrQ25,
            rhrQ75: rhrQ75,
            daytimeSampleCount: hrvValues.count,
            requiredDaytimeSamples: baselineRequiredDays,
            daytimeLnMedian: lnMedian,
            daytimeLnIQR: lnMedian != nil ? max(rawLnIQR * 1.35, 0.22) : nil,
            nightLnMedian: lnMedian,
            nightLnIQR: lnMedian != nil ? max(rawLnIQR, 0.15) : nil,
            usesSplitTracks: false
        )
    }

    // MARK: - 睡眠排除与刻度轨底带

    private static func buildSleepExclusionIntervals(
        sessions: [HealthNightSession],
        rawAsleepIntervals: [BodyLoadTimeInterval]
    ) -> [BodyLoadTimeInterval] {
        var intervals: [BodyLoadTimeInterval] = []
        for session in sessions {
            let end = max(session.asleepEnd, session.sessionEnd).addingTimeInterval(sleepWakeBufferSeconds)
            if end > session.start {
                intervals.append(BodyLoadTimeInterval(start: session.start, end: end))
            }
        }
        let mergedRaw = mergeIntervals(rawAsleepIntervals, mergeGap: 15 * 60)
        for raw in mergedRaw {
            let end = raw.end.addingTimeInterval(sleepWakeBufferSeconds)
            if end > raw.start {
                intervals.append(BodyLoadTimeInterval(start: raw.start, end: end))
            }
        }
        return mergeIntervals(intervals, mergeGap: 0)
    }

    private static func buildSingleSleepBand(
        sleepSession: HealthNightSession,
        dayStart: Date,
        dayEnd: Date
    ) -> BodyLoadSleepBand? {
        let clippedStart = max(sleepSession.start, dayStart)
        let clippedEnd = min(sleepSession.asleepEnd, dayEnd)
        guard clippedEnd > clippedStart else { return nil }
        return BodyLoadSleepBand(
            startHour: hourFraction(of: clippedStart, dayStart: dayStart),
            endHour: hourFraction(of: clippedEnd, dayStart: dayStart),
            asleepHours: sleepSession.asleepHours
        )
    }

    private static func buildSleepBands(
        sessions: [HealthNightSession],
        rawAsleepIntervals: [BodyLoadTimeInterval],
        dayStart: Date,
        dayEnd: Date
    ) -> [BodyLoadSleepBand] {
        // 仅画真实睡眠 [start, asleepEnd]，不含内部 +15 分钟缓冲
        var rawDisplay: [BodyLoadTimeInterval] = []
        for session in sessions {
            let s = max(session.start, dayStart)
            let e = min(session.asleepEnd, dayEnd)
            if e > s {
                rawDisplay.append(BodyLoadTimeInterval(start: s, end: e))
            }
        }
        for raw in mergeIntervals(rawAsleepIntervals, mergeGap: 15 * 60) {
            let s = max(raw.start, dayStart)
            let e = min(raw.end, dayEnd)
            if e > s {
                rawDisplay.append(BodyLoadTimeInterval(start: s, end: e))
            }
        }
        let merged = mergeIntervals(rawDisplay, mergeGap: 5 * 60)
        return merged.map { interval in
            let hours = interval.end.timeIntervalSince(interval.start) / 3600.0
            return BodyLoadSleepBand(
                startHour: hourFraction(of: interval.start, dayStart: dayStart),
                endHour: hourFraction(of: interval.end, dayStart: dayStart),
                asleepHours: hours
            )
        }
    }

    /// 缺凌晨睡眠时的动态醒来推断：优先 04:00 后首个 10 分钟 ≥ 40 步窗口，其次近 14 天典型起床时刻，最后 08:30
    private static func inferWakeTimeWithoutSleepRecord(
        dayStart: Date,
        stepBuckets: [BodyLoadStepBucket],
        historicalAsleepIntervals: [BodyLoadTimeInterval],
        calendar: Calendar
    ) -> Date {
        let earliestCheck = dayStart.addingTimeInterval(4 * 3600)
        let sorted = stepBuckets.filter { $0.end > earliestCheck && $0.steps > 0 }.sorted { $0.start < $1.start }

        for bucket in sorted {
            let windowStart = max(bucket.start, earliestCheck)
            let windowEnd = windowStart.addingTimeInterval(10 * 60)
            let total = stepsInWindow(start: windowStart, end: windowEnd, buckets: sorted)
            if total >= 40 {
                return windowStart
            }
        }

        let (typicalWakeHour, _) = computeTypicalAwakeHours(
            beforeDayStart: dayStart,
            historicalAsleepIntervals: historicalAsleepIntervals,
            calendar: calendar,
            defaultWakeHour: 8.5
        )
        return dayStart.addingTimeInterval(typicalWakeHour * 3600)
    }

    /// 计算近 14 天中位起床与入睡钟点；从不戴表睡觉（历史睡眠全空）时安全退回默认清醒窗口
    private static func computeTypicalAwakeHours(
        beforeDayStart dayStart: Date,
        historicalAsleepIntervals: [BodyLoadTimeInterval],
        calendar: Calendar,
        defaultWakeHour: Double = 7.0,
        defaultBedHour: Double = 23.5
    ) -> (wakeHour: Double, bedHour: Double) {
        let recentStart = calendar.date(byAdding: .day, value: -14, to: dayStart) ?? dayStart
        let recent = mergeIntervals(
            historicalAsleepIntervals.filter { $0.end >= recentStart && $0.end < dayStart },
            mergeGap: 45 * 60
        ).filter { $0.end.timeIntervalSince($0.start) >= 2.5 * 3600 }

        guard !recent.isEmpty else {
            return (defaultWakeHour, defaultBedHour)
        }

        let wakeHours = recent.map { interval -> Double in
            let endDay = calendar.startOfDay(for: interval.end)
            return hourFraction(of: interval.end, dayStart: endDay)
        }.sorted()

        let bedHours = recent.map { interval -> Double in
            let startDay = calendar.startOfDay(for: interval.start)
            return hourFraction(of: interval.start, dayStart: startDay)
        }.sorted()

        let wake = median(ofSorted: wakeHours) ?? defaultWakeHour
        let bed = median(ofSorted: bedHours) ?? defaultBedHour
        return (wake, bed)
    }

    // MARK: - 运动动态冷静期与去重步数统计

    static func workoutCooldown(for session: WorkoutSessionData) -> TimeInterval {
        let durationMinutes = max(session.end.timeIntervalSince(session.start) / 60.0, 1.0)
        if let avgHR = session.averageHeartRate {
            if avgHR >= 140 { return 45 * 60 }
            if avgHR >= 115 { return 30 * 60 }
            return 15 * 60
        }
        if let kcal = session.kilocalories {
            let kcalPerMin = kcal / durationMinutes
            if kcalPerMin >= 8.0 { return 45 * 60 }
            if kcalPerMin >= 5.0 { return 30 * 60 }
            return 15 * 60
        }
        // 第三方运动（如 Keep/Strava）缺心率与热量时，按运动类型白名单兜底
        guard let activityType = HKWorkoutActivityType(rawValue: session.activityTypeRaw) else {
            return 30 * 60
        }
        switch activityType {
        case .highIntensityIntervalTraining, .running, .rowing, .jumpRope, .boxing,
             .martialArts, .basketball, .soccer, .tennis, .badminton, .squash, .crossTraining:
            return durationMinutes >= 25 ? 45 * 60 : 30 * 60
        case .cycling, .swimming, .traditionalStrengthTraining, .functionalStrengthTraining,
             .elliptical, .stairClimbing, .hiking, .socialDance, .cardioDance, .skatingSports, .downhillSkiing:
            return 30 * 60
        case .walking, .yoga, .pilates, .flexibility, .mindAndBody, .cooldown, .taiChi:
            return 15 * 60
        default:
            return 20 * 60
        }
    }

    private static func buildExcludedWorkouts(
        workoutSessions: [WorkoutSessionData],
        dayStart: Date,
        dayEnd: Date
    ) -> [BodyLoadExcludedBand] {
        workoutSessions.compactMap { session in
            let clippedStart = max(session.start, dayStart)
            let clippedEnd = min(session.end, dayEnd)
            guard clippedEnd > clippedStart else { return nil }
            let startHour = hourFraction(of: clippedStart, dayStart: dayStart)
            let endHour = hourFraction(of: clippedEnd, dayStart: dayStart)
            return BodyLoadExcludedBand(
                id: session.id.uuidString,
                startHour: startHour,
                endHour: max(endHour, startHour + 0.25),
                label: String(localized: "\(session.localizedName)已排除")
            )
        }
    }

    private static func stepsInWindow(start: Date, end: Date, buckets: [BodyLoadStepBucket]) -> Double {
        guard !buckets.isEmpty, end > start else { return 0 }
        var total = 0.0
        for bucket in buckets {
            if bucket.start >= end { break }
            if bucket.end <= start { continue }
            total += bucket.steps
        }
        return total
    }

    // MARK: - 晨起恢复与日间双信号评分

    private static func resolveNightHRVMedian(nightVitals: HealthNightVitals?) -> Double? {
        guard let hrv = nightVitals?.heartRateVariability else { return nil }
        if let med = hrv.median, med > 0 { return med }
        let values = hrv.samples.map(\.value).filter { $0 > 0 }.sorted()
        return median(ofSorted: values)
    }

    private static func classifyMorningRecovery(
        nightHRVMedian: Double?,
        nightLnMedian: Double?,
        nightLnIQR: Double?,
        todayRestingHR: Double?,
        rhrMedian: Double?,
        rhrIQR: Double?
    ) -> MorningRecoveryTier {
        guard let nightHRVMedian, nightHRVMedian > 0,
              let nightLnMedian,
              let nightLnIQR else {
            return .unavailable
        }
        let zHRV = (nightLnMedian - log(max(nightHRVMedian, 1.0))) / max(nightLnIQR, 0.15)
        let recoveryZ: Double
        if let todayRestingHR, todayRestingHR > 0, let rhrMedian, rhrMedian > 0 {
            let zRHR = (todayRestingHR - rhrMedian) / max(rhrIQR ?? 3.0, 3.0)
            recoveryZ = 0.72 * zHRV + 0.28 * zRHR
        } else {
            recoveryZ = zHRV
        }
        if recoveryZ <= -0.35 { return .abundant }
        if recoveryZ < 0.65 { return .steady }
        return .weak
    }

    private static func classifyDaytimeSample(
        hrvMs: Double,
        heartRateBpm: Double?,
        isLightActivity: Bool,
        daytimeLnMedian: Double,
        daytimeLnIQR: Double,
        rhrMedian: Double?,
        rhrIQR: Double?
    ) -> (BodyLoadTier, Double) {
        let zHRV = (daytimeLnMedian - log(max(hrvMs, 1.0))) / max(daytimeLnIQR, 0.22)

        if let hr = heartRateBpm, hr > 0, let rhr = rhrMedian, rhr > 0 {
            // 闸门 A：心率仍处于睡眠/极静息带，绝不触发偏紧绷或高负荷
            if hr <= rhr * 1.07 {
                if zHRV <= -0.35 {
                    let ratio = min(max((-zHRV - 0.35) / 1.0, 0), 1)
                    return (.relaxed, 0.24 + (1 - ratio) * 0.08)
                }
                let clampedZ = min(max(zHRV, -0.35), 0.65)
                let ratio = (clampedZ + 0.35) / 1.0
                return (.steady, 0.36 + ratio * 0.16)
            }

            let awakeNeutralHR = rhr * 1.12
            let hrScale = max((rhrIQR ?? 3.0) * 1.5, rhr * 0.08, 5.0)
            let zHR = (hr - awakeNeutralHR) / hrScale
            let hrWeight = isLightActivity ? 0.14 : 0.28
            let score = (1.0 - hrWeight) * zHRV + hrWeight * max(zHR, -0.5)

            // 闸门 B + 极端塌陷逃生口（发烧/重感冒/极度耗竭时即便心率仅轻抬也允许触发高负荷）
            let meetsHigh = (score >= 1.25 && hr > rhr * 1.16) || (hr > rhr * 1.07 && zHRV >= 1.65)
            if meetsHigh {
                let effective = max(score, zHRV)
                let ratio = min(max((effective - 1.25) / 0.85, 0), 1)
                return (.high, 0.84 + ratio * 0.08)
            }
            if score >= 0.65 {
                let ratio = min(max((score - 0.65) / 0.60, 0), 1)
                return (.tense, 0.64 + ratio * 0.16)
            }
            if score <= -0.35 {
                let ratio = min(max((-score - 0.35) / 1.0, 0), 1)
                return (.relaxed, 0.24 + (1 - ratio) * 0.08)
            }
            let ratio = (score + 0.35) / 1.0
            return (.steady, 0.36 + ratio * 0.16)
        }

        // 无同期心率或无 RHR 基线时：缺少第二信号佐证，高负荷门槛抬高至极端塌陷 1.80
        if zHRV >= 1.80 {
            let ratio = min(max((zHRV - 1.80) / 0.85, 0), 1)
            return (.high, 0.84 + ratio * 0.08)
        }
        if zHRV >= 0.65 {
            let ratio = min(max((zHRV - 0.65) / 1.15, 0), 1)
            return (.tense, 0.64 + ratio * 0.16)
        }
        if zHRV <= -0.35 {
            let ratio = min(max((-zHRV - 0.35) / 1.0, 0), 1)
            return (.relaxed, 0.24 + (1 - ratio) * 0.08)
        }
        let ratio = (zHRV + 0.35) / 1.0
        return (.steady, 0.36 + ratio * 0.16)
    }

    /// 精准心率匹配：优先 ±2 分钟内中位数，为空时回退 ±5 分钟内最近一条
    private static func matchedHeartRate(at target: Date, inSorted heartRates: [HealthVitalSample]) -> Double? {
        guard !heartRates.isEmpty else { return nil }
        var tightValues: [Double] = []
        var fallbackBest: (delta: TimeInterval, value: Double)?

        for sample in heartRates {
            let delta = abs(sample.date.timeIntervalSince(target))
            if delta <= 120 {
                tightValues.append(sample.value)
            } else if delta <= 300 {
                if fallbackBest == nil || delta < fallbackBest!.delta {
                    fallbackBest = (delta, sample.value)
                }
            }
        }
        if !tightValues.isEmpty {
            return median(ofSorted: tightValues.sorted())
        }
        return fallbackBest?.value
    }

    // MARK: - 连续簇检测与文案合成

    private static func detectElevatedClusters(points: [BodyLoadSamplePoint]) -> [[BodyLoadSamplePoint]] {
        var clusters: [[BodyLoadSamplePoint]] = []
        var current: [BodyLoadSamplePoint] = []

        for point in points {
            let isElevated = point.tier == .tense || point.tier == .high
            if isElevated {
                if let prev = current.last,
                   point.date.timeIntervalSince(prev.date) <= clusterMaxGapSeconds {
                    current.append(point)
                } else {
                    if !current.isEmpty { clusters.append(current) }
                    current = [point]
                }
            } else if !current.isEmpty {
                // 中间出现平稳/放松恢复点，强制断开簇
                clusters.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            clusters.append(current)
        }
        return clusters
    }

    private static func formatPeakWindow(elevated: [BodyLoadSamplePoint]) -> String? {
        guard let first = elevated.first else { return nil }
        let formatter = clockFormatter
        if elevated.count == 1 {
            return formatter.string(from: first.date)
        }
        if let last = elevated.last {
            return "\(formatter.string(from: first.date))–\(formatter.string(from: last.date))"
        }
        return formatter.string(from: first.date)
    }

    private static func composeNarratives(
        tier: BodyLoadTier,
        isToday: Bool,
        recoveredAfterHighCluster: Bool,
        morningRecovery: MorningRecoveryTier,
        sleepBand: BodyLoadSleepBand?,
        points: [BodyLoadSamplePoint],
        elevated: [BodyLoadSamplePoint],
        excludedWorkouts: [BodyLoadExcludedBand],
        peakWindow: String?
    ) -> (summary: String, detailLead: String) {
        let dayWord = isToday ? String(localized: "今日") : String(localized: "当日")
        let todayColloquial = isToday ? String(localized: "今天") : String(localized: "当天")
        let excludedNote = excludedWorkouts.first.map { "，已排除\($0.label.replacingOccurrences(of: "已排除", with: ""))活动" } ?? ""

        switch tier {
        case .high:
            let peak = peakWindow ?? ""
            let summary = String(localized: "\(dayWord)日间 \(peak) 连续出现高负荷采样，高于近 30 天常态。")
            let lead = String(localized: "日间出现连续高紧绷采样\(excludedNote)；可优先核对\(dayWord)行程并留出缓冲。")
            return (summary, lead)
        case .tense:
            if recoveredAfterHighCluster, let peak = peakWindow {
                let summary = isToday
                    ? String(localized: "\(peak) 曾出现连续高负荷，近期采样已回落平稳。")
                    : String(localized: "当日 \(peak) 曾出现连续高负荷，后半日已回落平稳。")
                let lead = String(localized: "日间曾有高紧绷时段，后续采样已回落\(excludedNote)。")
                return (summary, lead)
            }
            if let peak = peakWindow {
                let prefix = morningRecovery == .weak ? String(localized: "夜间睡眠恢复偏弱；") : String(localized: "夜间睡眠恢复尚可；")
                let summary = prefix + String(localized: "\(peak) 安静采样高于近 30 天常态。")
                let lead = String(localized: "日间 \(elevated.count) 次安静采样偏高\(excludedNote)。")
                return (summary, lead)
            } else {
                let summary = String(localized: "夜间睡眠恢复偏弱；日间 \(points.count) 次安静采样暂未见持续紧绷。")
                let lead = String(localized: "夜间恢复指标低于个人常态，日间已自动排除运动与活动干扰\(excludedNote)。")
                return (summary, lead)
            }
        case .relaxed:
            let sleepText = sleepBand.map { String(format: "%.1f 小时", $0.asleepHours) } ?? String(localized: "整晚")
            let summary = String(localized: "夜间\(sleepText)睡眠恢复充分，白天 \(points.count) 次安静采样均落在放松与平稳区间。")
            let lead = String(localized: "心率波动充沛，日间无持续紧绷时段\(excludedNote)。")
            return (summary, lead)
        case .steady:
            if points.isEmpty {
                let summary = String(localized: "夜间睡眠恢复平稳；白天暂无安静间隙采样，未测时段保持留白。")
                let lead = String(localized: "手表在手腕活动较多时不会强制采集 HRV，未采样时段保持诚实留白。")
                return (summary, lead)
            }
            if points.count <= 2 {
                let summary = String(localized: "夜间睡眠恢复完整；\(todayColloquial)手腕活动较多，在安静间隙记录到 \(points.count) 次平稳采样。")
                let lead = String(localized: "未采样时段保持留白，不脑补中间变化\(excludedNote)。")
                return (summary, lead)
            }
            let summary = String(localized: "\(dayWord)晨起与日间 \(points.count) 次安静采样均落在近 30 天常态区间内。")
            let lead = String(localized: "全天身体节律平稳\(excludedNote)。")
            return (summary, lead)
        }
    }

    // MARK: - 区间合并与统计工具

    static func mergeIntervals(
        _ intervals: [BodyLoadTimeInterval],
        mergeGap: TimeInterval
    ) -> [BodyLoadTimeInterval] {
        let valid = intervals.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        guard var current = valid.first else { return [] }
        var merged: [BodyLoadTimeInterval] = []
        for next in valid.dropFirst() {
            if next.start <= current.end.addingTimeInterval(mergeGap) {
                current = BodyLoadTimeInterval(start: current.start, end: max(current.end, next.end))
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }

    /// 二分查找判断时间点是否落在已排序且不重叠的区间数组内
    private static func containsDate(_ date: Date, inSorted intervals: [BodyLoadTimeInterval]) -> Bool {
        var lo = 0
        var hi = intervals.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let interval = intervals[mid]
            if date < interval.start {
                hi = mid - 1
            } else if date > interval.end {
                lo = mid + 1
            } else {
                return true
            }
        }
        return false
    }

    private static func hourFraction(of date: Date, dayStart: Date) -> Double {
        let hours = date.timeIntervalSince(dayStart) / 3600.0
        return min(max(hours, 0), 24)
    }

    private static func median(ofSorted sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) / 2.0
    }

    private static func percentile(_ p: Double, ofSorted sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else { return nil }
        if sorted.count == 1 { return sorted[0] }
        let idx = p * Double(sorted.count - 1)
        let lo = Int(floor(idx))
        let hi = Int(ceil(idx))
        let frac = idx - Double(lo)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
