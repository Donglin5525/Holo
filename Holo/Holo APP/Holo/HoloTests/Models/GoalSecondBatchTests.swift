//
//  GoalSecondBatchTests.swift
//  HoloTests
//
//  目标「用起来」第二批单元测试：
//  - 调整目标值同步更新标题里的旧数字（边界保护 + 歧义保护 + 千分位）
//  - 累计类习惯「长出目标」建议门槛、三档推算与文案
//  - 常见目标一键起步 5 个模板的标题生成与草案组装
//

import XCTest
@testable import Holo

@MainActor
final class GoalSecondBatchTests: XCTestCase {

    // MARK: - 调整目标值同步标题数字

    func testUpdatedTitleReplacesPlainNumber() {
        XCTAssertEqual(
            GoalQuickAdjustService.updatedTitle("本月读书 600 分钟", oldTarget: 600, newTarget: 500),
            "本月读书 500 分钟"
        )
        XCTAssertEqual(
            GoalQuickAdjustService.updatedTitle("减重到 65 kg", oldTarget: 65, newTarget: 68),
            "减重到 68 kg"
        )
    }

    func testUpdatedTitleReplacesGroupedNumber() {
        XCTAssertEqual(
            GoalQuickAdjustService.updatedTitle("给北海道攒 ¥30,000", oldTarget: 30_000, newTarget: 24_000),
            "给北海道攒 ¥24,000"
        )
    }

    func testUpdatedTitleRespectsNumericBoundaries() {
        // 600 不应误伤 6000
        XCTAssertEqual(
            GoalQuickAdjustService.updatedTitle("年度读书 6000 分钟", oldTarget: 600, newTarget: 500),
            "年度读书 6000 分钟"
        )
    }

    func testUpdatedTitleSkipsAmbiguousMultipleOccurrences() {
        XCTAssertEqual(
            GoalQuickAdjustService.updatedTitle("30 天读完 30 本书", oldTarget: 30, newTarget: 20),
            "30 天读完 30 本书"
        )
    }

    func testUpdatedTitleKeepsUnchangedWhenNoMatch() {
        XCTAssertEqual(
            GoalQuickAdjustService.updatedTitle("北海道旅行基金", oldTarget: 30_000, newTarget: 24_000),
            "北海道旅行基金"
        )
    }

    // MARK: - 累计类习惯建议

    func testCumulativeSuggestionThreshold() {
        XCTAssertFalse(GoalSuggestionEngine.shouldSuggestCumulative(activeDays: 14))
        XCTAssertTrue(GoalSuggestionEngine.shouldSuggestCumulative(activeDays: 15))
        XCTAssertTrue(GoalSuggestionEngine.shouldSuggestCumulative(activeDays: 28))
    }

    func testCumulativeTargetOptionsMonthlyAndWeekly() {
        // 30 天共 600 分钟 → 每月基准 600，三档应单调递增且取整美观
        let monthly = GoalSuggestionEngine.cumulativeTargetOptions(totalIn30Days: 600, period: .monthly)
        XCTAssertEqual(monthly.count, 3)
        XCTAssertEqual(monthly[0], 600)
        XCTAssertGreaterThan(monthly[1], monthly[0])
        XCTAssertGreaterThan(monthly[2], monthly[1])

        // 每周基准约 140 → 三档取整到 10 的倍数
        let weekly = GoalSuggestionEngine.cumulativeTargetOptions(totalIn30Days: 600, period: .weekly)
        XCTAssertEqual(weekly.count, 3)
        XCTAssertEqual(weekly[0], 140)
    }

    func testCumulativeSuggestionText() {
        let suggestion = GoalHabitSuggestion(
            habitID: UUID(), habitName: "阅读", unit: "分钟",
            kind: .cumulative(activeDaysIn30Days: 20, totalIn30Days: 540)
        )
        let text = HabitGoalSuggestionCard.suggestionText(suggestion)
        XCTAssertTrue(text.contains("20"))
        XCTAssertTrue(text.contains("540"))
        XCTAssertTrue(text.contains("阅读"))
    }

    // MARK: - 常见目标一键起步

    func testStarterTemplateTitles() {
        XCTAssertEqual(GoalStarterTemplateService.makeTitle(kind: .loseWeight, target: 65), "减重到 65 kg")
        XCTAssertEqual(GoalStarterTemplateService.makeTitle(kind: .saveMoney, target: 30_000, customName: "旅行"), "给旅行攒 ¥30,000")
        XCTAssertEqual(GoalStarterTemplateService.makeTitle(kind: .reading, target: 600), "每月读书 600 分钟")
        XCTAssertEqual(GoalStarterTemplateService.makeTitle(kind: .workout, target: 150), "每周运动 150 分钟")
        XCTAssertEqual(GoalStarterTemplateService.makeTitle(kind: .sleep, target: 7.5), "最近 7 晚平均睡 7.5 小时")
    }

    func testQuickDraftFactoriesForSecondBatch() {
        let now = Date()
        let habitID = UUID()
        let reading = GoalQuickDraft.habitCumulative(
            title: "本月阅读 600 分钟", habitID: habitID, unit: "分钟",
            target: 600, periodStart: now, deadline: now.addingTimeInterval(20 * 86_400)
        )
        XCTAssertEqual(reading.goalKind, .cumulative)
        XCTAssertEqual(reading.metricSource, .habit)
        XCTAssertEqual(reading.sourceHabitId, habitID)
        XCTAssertEqual(reading.metricComparison, .reach)

        let workoutHK = GoalQuickDraft.workout(title: "每周运动 150 分钟", minutes: 150, periodStart: now, deadline: nil, useHealthKit: true)
        XCTAssertEqual(workoutHK.metricSource, .healthKit)
        XCTAssertEqual(workoutHK.healthMetricKind, .workoutMinutes)

        let workoutManual = GoalQuickDraft.workout(title: "每周运动 150 分钟", minutes: 150, periodStart: now, deadline: nil, useHealthKit: false)
        XCTAssertEqual(workoutManual.metricSource, .manual)
        XCTAssertNil(workoutManual.healthMetricKind)

        let sleepHK = GoalQuickDraft.sleep(title: "最近 7 晚平均睡 7.5 小时", hours: 7.5, useHealthKit: true)
        XCTAssertEqual(sleepHK.goalKind, .target)
        XCTAssertEqual(sleepHK.metricSource, .healthKit)
        XCTAssertEqual(sleepHK.healthMetricKind, .sleepAverage)
        XCTAssertEqual(sleepHK.metricComparison, .trendUp)
    }
}
