//
//  HealthBodyLoadAnalyzerTests.swift
//  HoloTests
//
//  身体负荷（方向 A · 刻度留痕）分析器单测：
//  1. 不足 7 天基线只记录不贴高负荷标签；
//  2. 全空输入返回 .noWatchData；
//  3. 运动中及运动后 15 分钟冷静期样本排除，并生成排除带；
//  4. 日间连续低于个人常态产出高负荷并触发校准；
//  5. 晨起恢复充沛 + 平稳日间产出放松态；
//  6. 仅 2 个采样点如实保留，不插值补点。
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
        let base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7))!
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

    private func makeSleepSession(on targetDay: Date, asleepHours: Double = 7.5) -> HealthNightSession {
        let start = at(calendar.date(byAdding: .day, value: -1, to: targetDay)!, hour: 23, minute: 30)
        let end = at(targetDay, hour: 7, minute: 0)
        return HealthNightSession(
            kind: .main,
            start: start,
            asleepEnd: end,
            bedStart: start,
            sessionEnd: end,
            asleepSeconds: asleepHours * 3600,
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
            calendar: calendar
        )

        XCTAssertEqual(snapshot.phase, .noWatchData)
        XCTAssertEqual(snapshot.morningRecovery, .unavailable)
        XCTAssertTrue(snapshot.daytimeSamples.isEmpty)
        XCTAssertFalse(snapshot.shouldPromptCalibration)
    }

    func testWorkoutAndCooldownExcludedFromLoadScoring() {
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
            HealthVitalSample(date: at(today, hour: 12, minute: 55), value: 22), // 运动后 10 分钟冷静期内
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
            HealthVitalSample(date: at(today, hour: 16, minute: 45), value: 78)
        ]

        let snapshot = HealthBodyLoadAnalyzer.analyze(
            date: today,
            sleepSession: makeSleepSession(on: today),
            nightVitals: makeNightVitals(on: today, hrvMedian: 50),
            daytimeHRVSamples: samples,
            daytimeHeartRates: hrs,
            workoutSessions: [],
            baselineDailyVitals: vitals,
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
            sleepSession: makeSleepSession(on: today, asleepHours: 7.8),
            nightVitals: makeNightVitals(on: today, hrvMedian: 60),
            daytimeHRVSamples: samples,
            daytimeHeartRates: [],
            workoutSessions: [],
            baselineDailyVitals: vitals,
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
            calendar: calendar
        )

        XCTAssertEqual(snapshot.daytimeSamples.count, 2)
        XCTAssertEqual(snapshot.phase, .ready(.steady))
        XCTAssertTrue(snapshot.summaryText.contains("2"))
    }
}
