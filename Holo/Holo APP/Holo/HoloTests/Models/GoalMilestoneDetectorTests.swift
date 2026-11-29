//
//  GoalMilestoneDetectorTests.swift
//  HoloTests
//
//  记录时的关键时刻（首批 S4）：只报好消息；同一目标一天一次；补录 / 反弹 / 首次见到不说
//

import XCTest
@testable import Holo

final class GoalMilestoneDetectorTests: XCTestCase {

    private let calendar = Calendar(identifier: .gregorian)
    private let day: TimeInterval = 86_400
    private var today: Date { Date(timeIntervalSince1970: 1_795_000_000) }

    private func weight(_ value: Double, at date: Date, streak: Int = 3) -> GoalMilestoneObservation {
        GoalMilestoneObservation(value: value, observedAt: date, baseline: 75, target: 65,
                                 isDecreasing: true, kind: .measure, streak: streak)
    }

    private func state(last: Double, best: Double, at date: Date, streak: Int = 3, announced: Date? = nil) -> GoalMilestoneState {
        GoalMilestoneState(lastValue: last, bestValue: best, lastObservedAt: date, lastStreak: streak, lastAnnouncedDay: announced)
    }

    func testFirstSightingOnlyBuildsState() {
        let result = GoalMilestoneDetector.detect(previous: nil, now: weight(72.8, at: today), today: today, calendar: calendar)
        XCTAssertNil(result.milestone)
        XCTAssertEqual(result.state.bestValue, 72.8)
    }

    func testFirstTimeBelowInteger() {
        let previous = state(last: 72.8, best: 72.4, at: today - day)
        let result = GoalMilestoneDetector.detect(previous: previous, now: weight(71.9, at: today), today: today, calendar: calendar)
        XCTAssertEqual(result.milestone, .firstBeyond(72))
        XCTAssertEqual(result.state.bestValue, 71.9)
        XCTAssertNotNil(result.state.lastAnnouncedDay)
    }

    func testOncePerDay() {
        let previous = state(last: 71.9, best: 71.9, at: today - 3600, announced: today)
        let result = GoalMilestoneDetector.detect(previous: previous, now: weight(70.9, at: today), today: today, calendar: calendar)
        XCTAssertNil(result.milestone)
        XCTAssertEqual(result.state.bestValue, 70.9, "不说话也要更新历史最好")
    }

    func testReboundSaysNothing() {
        let previous = state(last: 71.9, best: 71.9, at: today - day)
        XCTAssertNil(GoalMilestoneDetector.detect(previous: previous, now: weight(72.6, at: today), today: today, calendar: calendar).milestone)
    }

    func testHalfwayBeatsInteger() {
        let previous = state(last: 70.3, best: 70.3, at: today - day)
        XCTAssertEqual(GoalMilestoneDetector.detect(previous: previous, now: weight(69.8, at: today), today: today, calendar: calendar).milestone, .halfway)
    }

    func testAchieved() {
        let previous = state(last: 65.4, best: 65.2, at: today - day)
        XCTAssertEqual(GoalMilestoneDetector.detect(previous: previous, now: weight(64.8, at: today), today: today, calendar: calendar).milestone, .achieved)
    }

    func testBackfillSaysNothing() {
        let previous = state(last: 72.8, best: 72.4, at: today - day)
        let old = GoalMilestoneDetector.detect(previous: previous, now: weight(71.5, at: today - 3 * day), today: today, calendar: calendar)
        XCTAssertNil(old.milestone, "最新观测时间倒退 = 补录或删除")
        let stale = GoalMilestoneDetector.detect(previous: state(last: 72.8, best: 72.4, at: today - 5 * day),
                                                 now: weight(71.5, at: today - 2 * day), today: today, calendar: calendar)
        XCTAssertNil(stale.milestone, "超过 36 小时前的记录不算刚记的")
    }

    func testSavingCrossesTenThousand() {
        let saving = GoalMilestoneObservation(value: 10_400, observedAt: today, baseline: 0, target: 30_000,
                                              isDecreasing: false, kind: .saving, streak: 0)
        let previous = state(last: 9_200, best: 9_200, at: today - day, streak: 0)
        XCTAssertEqual(GoalMilestoneDetector.detect(previous: previous, now: saving, today: today, calendar: calendar).milestone, .savingCrossed(10_000))
        let small = GoalMilestoneObservation(value: 10_400, observedAt: today, baseline: 0, target: 15_000,
                                             isDecreasing: false, kind: .saving, streak: 0)
        XCTAssertNotEqual(GoalMilestoneDetector.detect(previous: previous, now: small, today: today, calendar: calendar).milestone,
                          .savingCrossed(10_000), "目标不到 2 万时不报整万")
    }

    func testStreakMarks() {
        let previous = state(last: 72.8, best: 72.0, at: today - day, streak: 6)
        XCTAssertEqual(GoalMilestoneDetector.detect(previous: previous, now: weight(72.5, at: today, streak: 7), today: today, calendar: calendar).milestone, .streak(7))
    }

    func testTexts() {
        XCTAssertEqual(GoalMilestoneDetector.text(for: .firstBeyond(72), unit: "kg", isMoney: false, isDecreasing: true), "已记录 · 第一次低于 72 kg")
        XCTAssertEqual(GoalMilestoneDetector.text(for: .savingCrossed(10_000), unit: "元", isMoney: true, isDecreasing: false), "已攒到 ¥10,000 了")
        XCTAssertEqual(GoalMilestoneDetector.everyText(value: 72.3, target: 65, unit: "kg", isDecreasing: true, isSum: false), "已记录 · 离 65 kg 还差 7.3 kg")
        XCTAssertEqual(GoalMilestoneDetector.everyText(value: 64.9, target: 65, unit: "kg", isDecreasing: true, isSum: false), "已记录 · 达成了")
    }

    func testDefaultLevelIsKeyMoments() {
        let suite = "GoalMilestoneDetectorTests.level"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("无法创建测试用 UserDefaults") }
        defaults.removePersistentDomain(forName: suite)
        let goalID = UUID()
        XCTAssertEqual(GoalProgressHintLevel.level(for: goalID, defaults: defaults), .keyMoments)
        GoalProgressHintLevel.set(.quiet, for: goalID, defaults: defaults)
        XCTAssertEqual(GoalProgressHintLevel.level(for: goalID, defaults: defaults), .quiet)
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: - 从数据长出目标（S5）

    func testSuggestionThresholds() {
        XCTAssertTrue(GoalSuggestionEngine.shouldSuggestMeasure(recordCount: 9, spanDays: 24))
        XCTAssertFalse(GoalSuggestionEngine.shouldSuggestMeasure(recordCount: 7, spanDays: 30), "记录不到 8 条")
        XCTAssertFalse(GoalSuggestionEngine.shouldSuggestMeasure(recordCount: 12, spanDays: 14), "跨度不到 21 天")
    }

    func testTargetOptionsMatchPrototype() {
        XCTAssertEqual(GoalSuggestionEngine.targetOptions(latest: 72.8, decreasing: true), [70, 68, 65])
        XCTAssertEqual(GoalSuggestionEngine.targetOptions(latest: 50, decreasing: false), [52, 54, 56])
    }

    func testEtaOnlyTowardTarget() {
        let now = today
        XCTAssertNotNil(GoalSuggestionEngine.eta(to: 70, latest: 72.8, slopePerDay: -0.09, now: now))
        XCTAssertNil(GoalSuggestionEngine.eta(to: 70, latest: 72.8, slopePerDay: 0.05, now: now), "最近在往上走时不给日期")
        XCTAssertNil(GoalSuggestionEngine.eta(to: 70, latest: 72.8, slopePerDay: nil, now: now))
    }

    func testWeeklyCapOfTwoDistinctSuggestions() {
        let suite = "GoalMilestoneDetectorTests.cap"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("无法创建测试用 UserDefaults") }
        defaults.removePersistentDomain(forName: suite)
        XCTAssertTrue(GoalSuggestionEngine.canShow("habit:a", now: today, defaults: defaults))
        XCTAssertTrue(GoalSuggestionEngine.canShow("habit:b", now: today, defaults: defaults))
        XCTAssertFalse(GoalSuggestionEngine.canShow("saving", now: today, defaults: defaults), "7 天内第三条不出现")
        XCTAssertTrue(GoalSuggestionEngine.canShow("habit:a", now: today + 3600, defaults: defaults), "同一条反复打开不算新的")
        XCTAssertTrue(GoalSuggestionEngine.canShow("saving", now: today + 8 * day, defaults: defaults), "过了 7 天重新计数")
        defaults.removePersistentDomain(forName: suite)
    }

    func testSuggestionText() {
        let s = GoalHabitSuggestion(habitID: UUID(), habitName: "体重", unit: "kg", firstValue: 75, latestValue: 72.8, weeks: 3, slopePerDay: -0.09)
        XCTAssertEqual(HabitGoalSuggestionCard.suggestionText(s), "3 周里从 75.0 降到 72.8 kg。要不要定个目标？")
    }

    // MARK: - 每周回顾「目标这周」（S6）

    private func row(_ title: String, note: String? = nil) -> WeeklyGoalRow {
        WeeklyGoalRow(id: UUID(), icon: "🎯", title: title, change: "+1", mark: note == nil ? "按计划" : nil, note: note)
    }

    func testWeeklyArrangeAttentionFirstAndCollapse() {
        let rows = [row("a"), row("b", note: "按时攒够需每月 ¥3,300"), row("c"), row("d"), row("e"), row("f"), row("g", note: "下一步还没排")]
        let arranged = WeeklyGoalDigest.arrange(rows)
        XCTAssertEqual(arranged.shown.map(\.title), ["b", "g", "a", "c", "d", "e"])
        XCTAssertEqual(arranged.hiddenCount, 1)
        XCTAssertEqual(WeeklyGoalDigest.arrange(Array(rows.prefix(3))).hiddenCount, 0)
    }

    func testWeeklyChangeTexts() {
        XCTAssertEqual(WeeklyGoalDigest.signedAmount(-0.62, unit: "kg"), "−0.6 kg")
        XCTAssertEqual(WeeklyGoalDigest.signedAmount(70, unit: "分钟"), "+70 分钟")
        XCTAssertEqual(WeeklyGoalDigest.signedAmount(0.01, unit: "kg"), "0 kg")
        XCTAssertEqual(WeeklyGoalDigest.signedMoney(1200), "+¥1,200")
        XCTAssertEqual(WeeklyGoalDigest.signedMoney(-300), "−¥300")
    }

    func testSavingAmountOptions() {
        let options = GoalQuickSavingSheet.amountOptions(monthlyAverage: 2500)
        XCTAssertEqual(options.map(\.value), [10_000, 30_000])
        XCTAssertEqual(GoalQuickSavingSheet.amountOptions(monthlyAverage: 100).first?.value, 1000, "至少 ¥1,000")
    }
}
