//
//  HealthBodyLoad.swift
//  Holo
//
//  健康模块独立能力：身体负荷（方向 A · 刻度留痕）
//  基于 Apple Watch 离散 HRV / 安静心率 / 主睡眠建立个人 30 天常态基线，
//  在 24 小时时间轨上如实呈现已采样时段与运动排除区间，不脑补未测时段、不打伪精确分数。
//  纯领域模型与分析器（nonisolated / Sendable），供 HealthRepository 与测试共用。
//

import Foundation

// MARK: - 身体负荷档位与状态枚举

/// 身体负荷四档状态（去医疗化、非 0–100 伪精确打分）
enum BodyLoadTier: String, Codable, CaseIterable, Sendable {
    /// 放松：恢复充沛、日间波动舒缓
    case relaxed
    /// 平稳：落在个人近 30 天常态区间内
    case steady
    /// 偏紧绷：出现高于日常的安静紧绷采样或晨起恢复偏弱
    case tense
    /// 高负荷：连续出现多次高紧绷采样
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

/// 晨起恢复状态（由主睡眠区间内的生理信号与个人常态对照）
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

/// 当日夜间睡眠恢复底带（落在 00:00 至醒来时刻）
struct BodyLoadSleepBand: Equatable, Sendable {
    let startHour: Double
    let endHour: Double
    let asleepHours: Double
}

/// 个人近 30 天基线统计（仅与自己比较，不套用人群均值）
nonisolated struct BodyLoadBaseline: Equatable, Sendable {
    let recordedDays: Int
    let requiredDays: Int
    let hrvMedian: Double?
    let hrvQ25: Double?
    let hrvQ75: Double?
    let rhrMedian: Double?
    let rhrQ25: Double?
    let rhrQ75: Double?

    var isReady: Bool {
        recordedDays >= requiredDays && hrvMedian != nil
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
    let sleepBand: BodyLoadSleepBand?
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
    /// 运动结束后继续排除的冷静缓冲时长（15 分钟）
    static let workoutCooldownSeconds: TimeInterval = 15 * 60

    static func analyze(
        date: Date,
        sleepSession: HealthNightSession?,
        nightVitals: HealthNightVitals?,
        daytimeHRVSamples: [HealthVitalSample],
        daytimeHeartRates: [HealthVitalSample],
        workoutSessions: [WorkoutSessionData],
        baselineDailyVitals: [DailyVitals],
        calendar: Calendar = .current
    ) -> BodyLoadDaySnapshot {
        let dayStart = calendar.startOfDay(for: date)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)

        let baseline = computeBaseline(
            beforeDayStart: dayStart,
            baselineDailyVitals: baselineDailyVitals,
            calendar: calendar
        )

        let sleepBand = buildSleepBand(
            sleepSession: sleepSession,
            dayStart: dayStart,
            dayEnd: dayEnd
        )

        let excludedWorkouts = buildExcludedWorkouts(
            workoutSessions: workoutSessions,
            dayStart: dayStart,
            dayEnd: dayEnd
        )

        let exclusionWindows = workoutSessions.map {
            (start: $0.start, end: $0.end.addingTimeInterval(workoutCooldownSeconds))
        }

        // 醒来分界：有落在当日内的主睡眠结束时刻则以它为准，否则取当日 06:00
        let defaultMorningCutoff = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: dayStart) ?? dayStart
        let wakeCutoff: Date = {
            if let asleepEnd = sleepSession?.asleepEnd,
               asleepEnd > dayStart,
               asleepEnd < dayEnd {
                return asleepEnd
            }
            return defaultMorningCutoff
        }()

        let filteredDaytimeHRV = daytimeHRVSamples
            .filter { sample in
                sample.date >= wakeCutoff &&
                sample.date < dayEnd &&
                !exclusionWindows.contains { sample.date >= $0.start && sample.date <= $0.end }
            }
            .sorted { $0.date < $1.date }

        let latestResting = baselineDailyVitals
            .first(where: { calendar.isDate($0.date, inSameDayAs: dayStart) })?.restingHeartRate
            ?? baseline.rhrMedian
        let nightResp = nightVitals?.respiratory.median
            ?? baselineDailyVitals.first(where: { calendar.isDate($0.date, inSameDayAs: dayStart) })?.respiratoryRate

        let nightHRVMedian = resolveNightHRVMedian(nightVitals: nightVitals)

        // 全空态判断：无历史基线且当日无夜间/日间任何采样
        let hasAnyTodaySignal = !filteredDaytimeHRV.isEmpty || sleepSession != nil || nightHRVMedian != nil || !workoutSessions.isEmpty
        if baseline.recordedDays == 0 && !hasAnyTodaySignal {
            return BodyLoadDaySnapshot(
                date: dayStart,
                phase: .noWatchData,
                morningRecovery: .unavailable,
                sleepBand: nil,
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

        // 冷启动积累期（< 7 天）：保留刻度针展示，但绝不贴偏离/紧绷结论
        guard baseline.isReady, let hrvMedian = baseline.hrvMedian else {
            let neutralPoints = filteredDaytimeHRV.map { sample in
                BodyLoadSamplePoint(
                    id: sample.date.timeIntervalSince1970,
                    date: sample.date,
                    hourFraction: hourFraction(of: sample.date, dayStart: dayStart),
                    hrvMs: sample.value,
                    heartRateBpm: nearestHeartRate(to: sample.date, in: daytimeHeartRates),
                    tier: .steady,
                    normalizedHeight: 0.44
                )
            }
            let remaining = max(1, baseline.requiredDays - baseline.recordedDays)
            let summary = String(localized: "每个人的日常生理节律差异很大。再积累 \(remaining) 天记录即可生成专属于你的身体负荷档位。")
            let lead = String(localized: "前 7 天仅如实记录手表采样点（今日 \(neutralPoints.count) 次），满 7 天后开启个人常态对照。")
            return BodyLoadDaySnapshot(
                date: dayStart,
                phase: .buildingBaseline(recordedDays: baseline.recordedDays, requiredDays: baseline.requiredDays),
                morningRecovery: nightHRVMedian == nil ? .unavailable : .steady,
                sleepBand: sleepBand,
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

        let q25 = baseline.hrvQ25 ?? hrvMedian * 0.88
        let q75 = baseline.hrvQ75 ?? hrvMedian * 1.12
        let hrvIQR = max(q75 - q25, hrvMedian * 0.12, 1.0)
        let rhrReference = baseline.rhrMedian

        let morningRecovery = classifyMorningRecovery(
            nightHRVMedian: nightHRVMedian,
            hrvMedian: hrvMedian,
            hrvIQR: hrvIQR
        )

        let points: [BodyLoadSamplePoint] = filteredDaytimeHRV.map { sample in
            let hr = nearestHeartRate(to: sample.date, in: daytimeHeartRates)
            var z = (hrvMedian - sample.value) / hrvIQR
            if let hr, let rhrReference, hr > rhrReference + 12 {
                z += 0.25
            }
            let (tier, height) = classifySample(z: z)
            return BodyLoadSamplePoint(
                id: sample.date.timeIntervalSince1970,
                date: sample.date,
                hourFraction: hourFraction(of: sample.date, dayStart: dayStart),
                hrvMs: sample.value,
                heartRateBpm: hr,
                tier: tier,
                normalizedHeight: height
            )
        }

        let elevated = points.filter { $0.tier == .tense || $0.tier == .high }
        let hasHigh = elevated.contains { $0.tier == .high }
        let dayTier: BodyLoadTier = {
            if elevated.count >= 2 && hasHigh {
                return .high
            }
            if !elevated.isEmpty || morningRecovery == .weak {
                return .tense
            }
            if morningRecovery == .abundant && elevated.isEmpty {
                return .relaxed
            }
            return .steady
        }()

        let peakWindow = formatPeakWindow(elevated: elevated)
        let (summaryText, detailLeadText) = composeNarratives(
            tier: dayTier,
            morningRecovery: morningRecovery,
            sleepBand: sleepBand,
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
            sleepBand: sleepBand,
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

    // MARK: - 内部纯计算辅助

    private static func computeBaseline(
        beforeDayStart dayStart: Date,
        baselineDailyVitals: [DailyVitals],
        calendar: Calendar
    ) -> BodyLoadBaseline {
        let windowStart = calendar.date(byAdding: .day, value: -HealthThresholds.vitalsWindowDays, to: dayStart) ?? dayStart
        let prior = baselineDailyVitals.filter {
            let d = calendar.startOfDay(for: $0.date)
            return d >= windowStart && d < dayStart
        }
        let hrvValues = prior.compactMap(\.heartRateVariability).filter { $0 > 0 }.sorted()
        let rhrValues = prior.compactMap(\.restingHeartRate).filter { $0 > 0 }.sorted()

        return BodyLoadBaseline(
            recordedDays: hrvValues.count,
            requiredDays: baselineRequiredDays,
            hrvMedian: median(ofSorted: hrvValues),
            hrvQ25: percentile(0.25, ofSorted: hrvValues),
            hrvQ75: percentile(0.75, ofSorted: hrvValues),
            rhrMedian: median(ofSorted: rhrValues),
            rhrQ25: percentile(0.25, ofSorted: rhrValues),
            rhrQ75: percentile(0.75, ofSorted: rhrValues)
        )
    }

    private static func buildSleepBand(
        sleepSession: HealthNightSession?,
        dayStart: Date,
        dayEnd: Date
    ) -> BodyLoadSleepBand? {
        guard let session = sleepSession else { return nil }
        let clippedStart = max(session.start, dayStart)
        let clippedEnd = min(session.asleepEnd, dayEnd)
        guard clippedEnd > clippedStart else { return nil }
        return BodyLoadSleepBand(
            startHour: hourFraction(of: clippedStart, dayStart: dayStart),
            endHour: hourFraction(of: clippedEnd, dayStart: dayStart),
            asleepHours: session.asleepHours
        )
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

    private static func resolveNightHRVMedian(nightVitals: HealthNightVitals?) -> Double? {
        guard let hrv = nightVitals?.heartRateVariability else { return nil }
        if let med = hrv.median { return med }
        let values = hrv.samples.map(\.value).filter { $0 > 0 }.sorted()
        return median(ofSorted: values)
    }

    private static func classifyMorningRecovery(
        nightHRVMedian: Double?,
        hrvMedian: Double,
        hrvIQR: Double
    ) -> MorningRecoveryTier {
        guard let nightHRVMedian else { return .unavailable }
        let z = (hrvMedian - nightHRVMedian) / hrvIQR
        if z <= -0.35 { return .abundant }
        if z < 0.65 { return .steady }
        return .weak
    }

    private static func classifySample(z: Double) -> (BodyLoadTier, Double) {
        if z <= -0.25 {
            let ratio = min(max((-z - 0.25) / 1.0, 0), 1)
            return (.relaxed, 0.24 + (1 - ratio) * 0.08)
        } else if z < 0.55 {
            let ratio = (z + 0.25) / 0.80
            return (.steady, 0.36 + ratio * 0.16)
        } else if z < 1.15 {
            let ratio = (z - 0.55) / 0.60
            return (.tense, 0.64 + ratio * 0.16)
        } else {
            let ratio = min(max((z - 1.15) / 0.85, 0), 1)
            return (.high, 0.84 + ratio * 0.08)
        }
    }

    private static func nearestHeartRate(to target: Date, in heartRates: [HealthVitalSample]) -> Double? {
        var best: (delta: TimeInterval, value: Double)?
        for sample in heartRates {
            let delta = abs(sample.date.timeIntervalSince(target))
            guard delta <= 600 else { continue }
            if best == nil || delta < best!.delta {
                best = (delta, sample.value)
            }
        }
        return best?.value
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
        morningRecovery: MorningRecoveryTier,
        sleepBand: BodyLoadSleepBand?,
        points: [BodyLoadSamplePoint],
        elevated: [BodyLoadSamplePoint],
        excludedWorkouts: [BodyLoadExcludedBand],
        peakWindow: String?
    ) -> (summary: String, detailLead: String) {
        let excludedNote = excludedWorkouts.first.map { "，已排除\($0.label.replacingOccurrences(of: "已排除", with: ""))活动" } ?? ""
        switch tier {
        case .high:
            let peak = peakWindow ?? ""
            let summary = String(localized: "今日日间 \(peak) 连续出现高负荷采样，高于近 30 天常态。")
            let lead = String(localized: "日间出现连续高紧绷采样\(excludedNote)；可优先核对当日行程并留出缓冲。")
            return (summary, lead)
        case .tense:
            if let peak = peakWindow {
                let prefix = morningRecovery == .weak ? String(localized: "昨晚睡眠恢复偏弱；") : String(localized: "昨晚睡眠恢复尚可；")
                let summary = prefix + String(localized: "\(peak) 安静采样高于近 30 天常态。")
                let lead = String(localized: "日间 \(elevated.count) 次安静采样偏高\(excludedNote)。")
                return (summary, lead)
            } else {
                let summary = String(localized: "昨晚睡眠恢复偏弱；日间 \(points.count) 次安静采样暂未见持续紧绷。")
                let lead = String(localized: "夜间恢复指标低于个人常态，日间已自动排除运动干扰\(excludedNote)。")
                return (summary, lead)
            }
        case .relaxed:
            let sleepText = sleepBand.map { String(format: "%.1f 小时", $0.asleepHours) } ?? String(localized: "整晚")
            let summary = String(localized: "昨晚\(sleepText)睡眠恢复充分，白天 \(points.count) 次安静采样均落在放松与平稳区间。")
            let lead = String(localized: "心率波动充沛，日间无持续紧绷时段\(excludedNote)。")
            return (summary, lead)
        case .steady:
            if points.isEmpty {
                let summary = String(localized: "昨晚睡眠恢复平稳；白天暂无安静间隙采样，未测时段保持留白。")
                let lead = String(localized: "手表在手腕活动较多时不会强制采集 HRV，未采样时段保持诚实留白。")
                return (summary, lead)
            }
            if points.count <= 2 {
                let summary = String(localized: "昨晚睡眠恢复完整；今天手腕活动较多，在安静间隙记录到 \(points.count) 次平稳采样。")
                let lead = String(localized: "未采样时段保持留白，不脑补中间变化\(excludedNote)。")
                return (summary, lead)
            }
            let summary = String(localized: "今日晨起与日间 \(points.count) 次安静采样均落在近 30 天常态区间内。")
            let lead = String(localized: "全天身体节律平稳\(excludedNote)。")
            return (summary, lead)
        }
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
