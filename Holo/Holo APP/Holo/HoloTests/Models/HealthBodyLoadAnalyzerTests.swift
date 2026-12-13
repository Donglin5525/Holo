//
//  HealthBodyLoadAnalyzerTests.swift
//  HoloTests
//
//  身体负荷（方向 A · 刻度留痕 · 算法 2.0）分析器单测：
//  覆盖基础契约（冷启动/空态/运动排除/高负荷/放松/稀疏留白）及 2.0 全部核心防线：
//  回笼觉排除、缺睡眠动态醒来（取消 06:00 硬编码）、跨午夜早睡补查、低心率一票否决、
//  发烧/极度疲劳逃生口、日常步数去噪、按强度动态运动冷静期、夜间/日间精确分轨、
//  从不戴表睡觉用户保底、连续簇间隔/恢复点断开、以及高负荷后实时回落与历史日文案。
//

import XCTest
import HealthKit
@testable import Holo

final class HealthBodyLoadAnalyzerTests: XCTestCase {

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return cal
    }

    private func day(_ daysOffset: Int) -> Date {
        let base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13))!
        return calendar.date(byAdding: .day, value: daysOffset, to: base)!
    }

    private func at(_ dayDate: Date, hour: Int, minute: Int) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayDate)!
    }

    private func makeBaselineVitals(days: Int, hrv: Double = 50, rhr: Double = 60) -> [DailyVitals] {
        (1...days).map { offset in
            DailyVitals(
                date: day(-offset),
                restingHeartRate: rhr + Double(offset % 3),
                heartRateVariability: hrv + Double((offset % 5) - 2) * 2.0,
                respiratoryRate: 15.0
            )
        }
    }

    private func makeSleepSession(
        on targetDay: Date,
        startHour: Int = 23,
        startMinute: Int = 30,
        previousDayStart: Bool = true,
        endHour: Int = 7,
        endMinute: Int = 0,
        kind: HealthNightSession.Kind = .main
    ) -> HealthNightSession {
        let startDay = previousDayStart ? calendar.date(byAdding: .day, value: -1, to: targetDay)! : targetDay
        let start = at(startDay, hour: startHour, minute: startMinute)
        let end = at(targetDay, hour: endHour, minute: endMinute)
        let asleepSeconds = max(end.timeIntervalSince(start), 1800)
        let asleepHours = asleepSeconds / 3600.0
        return HealthNightSession(
            kind: kind,
            start: start,
            asleepEnd: end,
            bedStart: start,
            sessionEnd: end,
            asleepSeconds: asleepSeconds,
            timeline: [],
            stageHours: HealthNightStageHours(core: asleepHours * 0.55, deep: asleepHours * 0.25, rem: asleepHours * 0.20),
            awakeInterruptions: 0,
            sources: [HealthSleepSource(name: "Apple Watch", bundleID: "com.apple.health", deviceName: "Watch")],
            stageStatus: .staged,
            candidates: [],
            excludedFromTrends: false,
            excludedFromClockTrends: false,
            possiblyIncomplete: false,
            timezoneID: "Asia/Shanghai"
        )
    }

    private func makeNightVitals(on targetDay: Date, hrvMedian: Double) -> HealthNightVitals {
        let s1 = HealthVitalSample(date: at(targetDay, hour: 1, minute: 30), value: hrvMedian - 2)
        let s2 = HealthVitalSample(date: at(targetDay, hour: 4, minute: 30), value: hrvMedian + 2)
        return HealthNightVitals(
            heartRate: HealthNightMetricVitals(samples: [], median: 58),
            respiratory: HealthNightMetricVitals(samples: [], median: 15.0),
            heartRateVariability: HealthNightMetricVitals(samples: [s1, s2], median: hrvMedian)
        )
    }

    // MARK: - 既有基础契约回归

    func testBuildingBaselineWhenFewerThanSevenDays() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 4, hrv: 50)
        let samples = [
            HealthVitalSample(date: at(today, hour: 10, minute: 0), value: 25),
            HealthVitalSample(date: at(today, hour: 15, minute: 0), value: 22)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 48),
            daytimeHRVSamples: samples,
            daytimeHeartRates: [],
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.phase, .buildingBaseline(recordedDays: 4, requiredDays: 7))
        XCTAssertFalse(snapshot.shouldPromptCalibration)
        XCTAssertEqual(snapshot.daytimeSamples.count, 2)
        XCTAssertTrue(snapshot.daytimeSamples.allSatisfy { $0.tier == .steady })
    }

    func testNoWatchDataWhenAllInputsEmpty() {
        let today = day(0)
        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: nil,
            nightVitals: nil,
            daytimeHRVSamples: [],
            daytimeHeartRates: [],
            workoutSessions: [],
            baselineDailyVitals: [],
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.phase, .noWatchData)
        XCTAssertEqual(snapshot.morningRecovery, .unavailable)
        XCTAssertTrue(snapshot.daytimeSamples.isEmpty)
        XCTAssertFalse(snapshot.shouldPromptCalibration)
    }

    func testWorkoutAndDynamicCooldownExcludedFromLoadScoring() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 20, hrv: 52, rhr: 58)
        let run = WorkoutSessionData(
            id: UUID(),
            start: at(today, hour: 12, minute: 0),
            end: at(today, hour: 12, minute: 45),
            activityTypeRaw: HKWorkoutActivityType.running.rawValue,
            typeName: "跑步",
            distanceMeters: 6000,
            kilocalories: 400,
            averageHeartRate: 152,
            maxHeartRate: 172,
            sourceName: "Apple Watch"
        )
        let samples = [
            HealthVitalSample(date: at(today, hour: 12, minute: 20), value: 20), // 运动中
            HealthVitalSample(date: at(today, hour: 13, minute: 15), value: 22), // 高强度跑步后 30 分钟仍在 45 分钟冷静期内
            HealthVitalSample(date: at(today, hour: 15, minute: 10), value: 53)  // 正常平稳
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 53),
            daytimeHRVSamples: samples,
            daytimeHeartRates: [],
            workoutSessions: [run],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.excludedWorkouts.count, 1)
        XCTAssertEqual(snapshot.daytimeSamples.count, 1)
        XCTAssertEqual(snapshot.phase, .ready(.steady))
        XCTAssertFalse(snapshot.shouldPromptCalibration)
    }

    func testDaytimeHighAndTenseClassificationTriggersCalibration() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 21, hrv: 52, rhr: 58)
        let samples = [
            HealthVitalSample(date: at(today, hour: 9, minute: 30), value: 50),
            HealthVitalSample(date: at(today, hour: 15, minute: 20), value: 36),
            HealthVitalSample(date: at(today, hour: 16, minute: 45), value: 28)
        ]
        let hrs = [
            HealthVitalSample(date: at(today, hour: 15, minute: 20), value: 74),
            HealthVitalSample(date: at(today, hour: 16, minute: 45), value: 82)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 50),
            daytimeHRVSamples: samples,
            daytimeHeartRates: hrs,
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.phase, .ready(.high))
        XCTAssertTrue(snapshot.shouldPromptCalibration)
        XCTAssertEqual(snapshot.peakWindowText, "15:20–16:45")
    }

    func testRelaxedDayWithAbundantMorningRecovery() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 21, hrv: 48, rhr: 60)
        let samples = [
            HealthVitalSample(date: at(today, hour: 9, minute: 0), value: 58),
            HealthVitalSample(date: at(today, hour: 14, minute: 0), value: 55),
            HealthVitalSample(date: at(today, hour: 19, minute: 0), value: 60)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 60),
            daytimeHRVSamples: samples,
            daytimeHeartRates: [],
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.morningRecovery, .abundant)
        XCTAssertEqual(snapshot.phase, .ready(.relaxed))
        XCTAssertFalse(snapshot.shouldPromptCalibration)
    }

    func testSparseDaytimeSamplesPreservedWithoutInterpolation() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 14, hrv: 50, rhr: 60)
        let samples = [
            HealthVitalSample(date: at(today, hour: 9, minute: 36), value: 53),
            HealthVitalSample(date: at(today, hour: 19, minute: 48), value: 49)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 50),
            daytimeHRVSamples: samples,
            daytimeHeartRates: [],
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.daytimeSamples.count, 2)
        XCTAssertEqual(snapshot.phase, .ready(.steady))
        XCTAssertTrue(snapshot.summaryText.contains("2"))
    }

    // MARK: - 2.0 新增核心防线单测

    func testMorningBackToSleepExtraSessionExcludedFromHighLoad() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 20, hrv: 52, rhr: 58)
        // 主睡眠在 05:45 结束，06:00–08:15 睡回笼觉（落入 extraSleepSessions）
        let mainSleep = makeSleepSession(on: today, startHour: 23, startMinute: 0, previousDayStart: true, endHour: 5, endMinute: 45, kind: .main)
        let backToSleep = makeSleepSession(on: today, startHour: 6, startMinute: 0, previousDayStart: false, endHour: 8, endMinute: 15, kind: .otherSleep)

        let samples = [
            HealthVitalSample(date: at(today, hour: 6, minute: 30), value: 24), // 回笼觉中 REM 低谷
            HealthVitalSample(date: at(today, hour: 7, minute: 45), value: 22), // 回笼觉中 REM 低谷
            HealthVitalSample(date: at(today, hour: 8, minute: 20), value: 26), // 刚醒 15 分钟缓冲内
            HealthVitalSample(date: at(today, hour: 10, minute: 30), value: 51) // 正常清醒采样
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: mainSleep,
            extraSleepSessions: [backToSleep],
            nightVitals: makeNightVitals(on: today, hrvMedian: 52),
            daytimeHRVSamples: samples,
            daytimeHeartRates: [],
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.sleepBands.count, 2, "刻度轨应同时展示主睡眠与回笼觉底带")
        XCTAssertEqual(snapshot.daytimeSamples.count, 1, "06:00–08:30 回笼觉及缓冲期应全部排除")
        XCTAssertEqual(snapshot.phase, .ready(.steady))
        XCTAssertFalse(snapshot.shouldPromptCalibration)
    }

    func testMissingSleepRecordUsesStepActivityInsteadOfHardcodedSixAM() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 20, hrv: 52, rhr: 58)
        // 无任何睡眠记录；05:30 起夜走了 15 步（不应误判起床）；08:40 开始正常起床走动 60 步
        let stepBuckets = [
            BodyLoadStepBucket(start: at(today, hour: 5, minute: 30), end: at(today, hour: 5, minute: 32), steps: 15),
            BodyLoadStepBucket(start: at(today, hour: 8, minute: 40), end: at(today, hour: 8, minute: 42), steps: 25),
            BodyLoadStepBucket(start: at(today, hour: 8, minute: 44), end: at(today, hour: 8, minute: 46), steps: 35)
        ]
        let samples = [
            HealthVitalSample(date: at(today, hour: 6, minute: 20), value: 22), // 实际仍在熟睡
            HealthVitalSample(date: at(today, hour: 7, minute: 50), value: 20), // 实际仍在熟睡
            HealthVitalSample(date: at(today, hour: 10, minute: 15), value: 50) // 起床后正常采样
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: nil,
            nightVitals: nil,
            daytimeHRVSamples: samples,
            daytimeHeartRates: [],
            stepBuckets: stepBuckets,
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.daytimeSamples.count, 1, "缺睡眠记录时不得用 06:00 硬编码把 06:00–08:00 熟睡当白天")
        XCTAssertEqual(snapshot.phase, .ready(.steady))
    }

    func testLateNightSleepRawIntervalExcludedSameDay() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 20, hrv: 52, rhr: 58)
        // 当晚 23:00 已入睡（归属明天，但当日原始 asleep* 区间已捕获）
        let rawAsleep = [
            BodyLoadTimeInterval(start: at(today, hour: 23, minute: 0), end: at(today, hour: 23, minute: 59))
        ]
        let samples = [
            HealthVitalSample(date: at(today, hour: 11, minute: 0), value: 52),
            HealthVitalSample(date: at(today, hour: 23, minute: 25), value: 20)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            rawAsleepIntervals: rawAsleep,
            nightVitals: makeNightVitals(on: today, hrvMedian: 52),
            daytimeHRVSamples: samples,
            daytimeHeartRates: [],
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: false,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.daytimeSamples.count, 1)
        XCTAssertEqual(snapshot.phase, .ready(.steady))
    }

    func testLowHeartRateGatePreventsFalseHighLoad() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 20, hrv: 52, rhr: 60)
        // HRV 很低，但同期心率仅 61–62 bpm（<= 60 * 1.07 = 64.2，仍处极静息/睡眠带）
        let samples = [
            HealthVitalSample(date: at(today, hour: 10, minute: 0), value: 22),
            HealthVitalSample(date: at(today, hour: 11, minute: 0), value: 20)
        ]
        let hrs = [
            HealthVitalSample(date: at(today, hour: 10, minute: 0), value: 61),
            HealthVitalSample(date: at(today, hour: 11, minute: 0), value: 62)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 52),
            daytimeHRVSamples: samples,
            daytimeHeartRates: hrs,
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertTrue(snapshot.daytimeSamples.allSatisfy { $0.tier == .steady })
        XCTAssertEqual(snapshot.phase, .ready(.steady))
    }

    func testSevereHRVCollapseEscapeHatchDetectsIllnessEvenWithMildHR() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 20, hrv: 55, rhr: 60)
        // 生病/重感冒场景：坐着心率 67 bpm（中性点附近，rhr * 1.12），但 HRV 深度塌陷至 22–24ms（z_hrv >= 1.65）
        let samples = [
            HealthVitalSample(date: at(today, hour: 14, minute: 0), value: 24),
            HealthVitalSample(date: at(today, hour: 15, minute: 30), value: 22)
        ]
        let hrs = [
            HealthVitalSample(date: at(today, hour: 14, minute: 0), value: 67),
            HealthVitalSample(date: at(today, hour: 15, minute: 30), value: 67)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 54),
            daytimeHRVSamples: samples,
            daytimeHeartRates: hrs,
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.phase, .ready(.high), "HRV 深度塌陷逃生口应穿透闸门 B，不漏报真实生病/极度耗竭")
        XCTAssertTrue(snapshot.shouldPromptCalibration)
    }

    func testBriskWalkStepNoiseFilteredOut() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 20, hrv: 52, rhr: 58)
        // 13:52–13:58 刚快走了 260 步，14:00 停下被采到低 HRV + 高心率
        let stepBuckets = [
            BodyLoadStepBucket(start: at(today, hour: 13, minute: 52), end: at(today, hour: 13, minute: 54), steps: 90),
            BodyLoadStepBucket(start: at(today, hour: 13, minute: 54), end: at(today, hour: 13, minute: 56), steps: 95),
            BodyLoadStepBucket(start: at(today, hour: 13, minute: 56), end: at(today, hour: 13, minute: 58), steps: 75)
        ]
        let samples = [
            HealthVitalSample(date: at(today, hour: 14, minute: 0), value: 22),
            HealthVitalSample(date: at(today, hour: 16, minute: 30), value: 52)
        ]
        let hrs = [
            HealthVitalSample(date: at(today, hour: 14, minute: 0), value: 95),
            HealthVitalSample(date: at(today, hour: 16, minute: 30), value: 65)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 52),
            daytimeHRVSamples: samples,
            daytimeHeartRates: hrs,
            stepBuckets: stepBuckets,
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.daytimeSamples.count, 1, "刚快走完的余波采样应被日常活动去噪过滤")
        XCTAssertEqual(snapshot.phase, .ready(.steady))
    }

    func testThirdPartyWorkoutWithoutHRUsesActivityTypeCooldown() {
        let today = day(0)
        let hiit = WorkoutSessionData(
            id: UUID(),
            start: at(today, hour: 18, minute: 0),
            end: at(today, hour: 18, minute: 35),
            activityTypeRaw: HKWorkoutActivityType.highIntensityIntervalTraining.rawValue,
            typeName: "高强度间歇训练",
            distanceMeters: nil,
            kilocalories: nil,
            averageHeartRate: nil,
            maxHeartRate: nil,
            sourceName: "Keep"
        )
        XCTAssertEqual(HealthBodyLoadAnalyzer.workoutCooldown(for: hiit), 45 * 60)
    }

    func testSplitNightAndDaytimeBaselinesForLateSleeper() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 15, hrv: 65, rhr: 58)
        // 晚睡晚起族：每天 02:00–10:30 睡（夜间 HRV ~82ms），白天 HRV ~42ms
        var histHRV: [HealthVitalSample] = []
        var histSleep: [BodyLoadTimeInterval] = []
        for offset in 1...14 {
            let d = day(-offset)
            histSleep.append(BodyLoadTimeInterval(start: at(d, hour: 2, minute: 0), end: at(d, hour: 10, minute: 30)))
            histHRV.append(HealthVitalSample(date: at(d, hour: 5, minute: 0), value: 82 + Double(offset % 4)))
            histHRV.append(HealthVitalSample(date: at(d, hour: 9, minute: 30), value: 80 + Double(offset % 3)))
            histHRV.append(HealthVitalSample(date: at(d, hour: 14, minute: 0), value: 42 + Double(offset % 3)))
            histHRV.append(HealthVitalSample(date: at(d, hour: 18, minute: 0), value: 41 + Double(offset % 4)))
        }

        // 今天白天 15:00 采到 42ms（完全符合自己白天常态，绝不该因夜间 82ms 基线而被误判偏紧绷）
        let todaySleep = makeSleepSession(on: today, startHour: 2, startMinute: 0, previousDayStart: false, endHour: 10, endMinute: 30)
        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: todaySleep,
            nightVitals: makeNightVitals(on: today, hrvMedian: 82),
            daytimeHRVSamples: [HealthVitalSample(date: at(today, hour: 15, minute: 0), value: 42)],
            daytimeHeartRates: [HealthVitalSample(date: at(today, hour: 15, minute: 0), value: 66)],
            workoutSessions: [],
            baselineDailyVitals: vitals,
            historicalHRVSamples: histHRV,
            historicalAsleepIntervals: histSleep,
            isToday: true,
            calendar: calendar
        )

        XCTAssertTrue(snapshot.baseline.usesSplitTracks)
        XCTAssertEqual(snapshot.phase, .ready(.steady), "夜间高 HRV 不得污染日间基线，42ms 应稳稳落在日间常态")
    }

    func testDaytimeOnlyWearerWithoutSleepHistoryStillBuildsBaseline() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 12, hrv: 48, rhr: 60)
        // 从不戴表睡觉：60 天历史睡眠全空，只有白天 10:00 和 16:00 采样
        var histHRV: [HealthVitalSample] = []
        for offset in 1...10 {
            let d = day(-offset)
            histHRV.append(HealthVitalSample(date: at(d, hour: 10, minute: 0), value: 48 + Double(offset % 3)))
            histHRV.append(HealthVitalSample(date: at(d, hour: 16, minute: 0), value: 46 + Double(offset % 3)))
        }

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: nil,
            nightVitals: makeNightVitals(on: today, hrvMedian: 60), // 偶发夜间采样但无夜间基线
            daytimeHRVSamples: [HealthVitalSample(date: at(today, hour: 11, minute: 0), value: 48)],
            daytimeHeartRates: [HealthVitalSample(date: at(today, hour: 11, minute: 0), value: 68)],
            stepBuckets: [BodyLoadStepBucket(start: at(today, hour: 8, minute: 0), end: at(today, hour: 8, minute: 2), steps: 60)],
            workoutSessions: [],
            baselineDailyVitals: vitals,
            historicalHRVSamples: histHRV,
            historicalAsleepIntervals: [],
            isToday: true,
            calendar: calendar
        )

        XCTAssertTrue(snapshot.baseline.isReady, "从不戴表睡觉用户必须正常建立日间基线")
        XCTAssertEqual(snapshot.morningRecovery, .unavailable, "无夜间基线时严禁拿日间基线冒充夜间基线")
        XCTAssertEqual(snapshot.phase, .ready(.steady))
    }

    func testIsolatedHighSamplesSeparatedByHoursDoNotFormContinuousHighCluster() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 20, hrv: 52, rhr: 58)
        // 09:00 和 18:00 两个孤立高点，中间隔 9 小时且夹着 13:00 平稳点
        let samples = [
            HealthVitalSample(date: at(today, hour: 9, minute: 0), value: 25),
            HealthVitalSample(date: at(today, hour: 13, minute: 0), value: 52),
            HealthVitalSample(date: at(today, hour: 18, minute: 0), value: 25)
        ]
        let hrs = [
            HealthVitalSample(date: at(today, hour: 9, minute: 0), value: 82),
            HealthVitalSample(date: at(today, hour: 13, minute: 0), value: 64),
            HealthVitalSample(date: at(today, hour: 18, minute: 0), value: 82)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 52),
            daytimeHRVSamples: samples,
            daytimeHeartRates: hrs,
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.phase, .ready(.tense), "相隔 9 小时且夹恢复点的两个高点不得合并成连续高负荷")
        XCTAssertEqual(snapshot.peakWindowText, "18:00", "峰值窗不得误拼成 09:00–18:00")
    }

    func testRecoveryAfterMorningHighClusterDeescalatesToTenseWithAccurateCopy() {
        let today = day(0)
        let vitals = makeBaselineVitals(days: 20, hrv: 52, rhr: 58)
        // 上午 10:00–11:30 连续高负荷，下午 15:00 与 18:00 连续两次平稳回落
        let samples = [
            HealthVitalSample(date: at(today, hour: 10, minute: 0), value: 26),
            HealthVitalSample(date: at(today, hour: 11, minute: 30), value: 24),
            HealthVitalSample(date: at(today, hour: 15, minute: 0), value: 52),
            HealthVitalSample(date: at(today, hour: 18, minute: 0), value: 55)
        ]
        let hrs = [
            HealthVitalSample(date: at(today, hour: 10, minute: 0), value: 80),
            HealthVitalSample(date: at(today, hour: 11, minute: 30), value: 82),
            HealthVitalSample(date: at(today, hour: 15, minute: 0), value: 64),
            HealthVitalSample(date: at(today, hour: 18, minute: 0), value: 62)
        ]

        let todaySnapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 52),
            daytimeHRVSamples: samples,
            daytimeHeartRates: hrs,
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: true,
            calendar: calendar
        )
        XCTAssertEqual(todaySnapshot.phase, .ready(.tense), "持续恢复后主状态应从高负荷回落至偏紧绷，不锁死全天高负荷")
        XCTAssertTrue(todaySnapshot.shouldPromptCalibration, "回落后仍应保留轻校准入口")
        XCTAssertEqual(todaySnapshot.peakWindowText, "10:00–11:30")
        XCTAssertTrue(todaySnapshot.summaryText.contains("近期采样已回落平稳"))

        let pastSnapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 52),
            daytimeHRVSamples: samples,
            daytimeHeartRates: hrs,
            workoutSessions: [],
            baselineDailyVitals: vitals,
            isToday: false,
            calendar: calendar
        )
        XCTAssertEqual(pastSnapshot.phase, .ready(.tense))
        XCTAssertTrue(pastSnapshot.summaryText.contains("当日"))
        XCTAssertTrue(pastSnapshot.summaryText.contains("后半日已回落平稳"))
    }
}
