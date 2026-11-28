//
//  GoalPaceJudgeTests.swift
//  HoloTests
//
//  目标节奏统一推算（首批 S1）：四类目标 × 四种结论 + 审查列出的边界
//  - 按月发工资：只看完整月，月中余额跳动不影响结论
//  - 体重反弹 / 记录太少 / 跨度不足：不说话
//  - 没有截止日：只给预计日期，不判「不够」
//

import XCTest
@testable import Holo

final class GoalPaceJudgeTests: XCTestCase {

    private let calendar = Calendar(identifier: .gregorian)

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
        var components = DateComponents(year: y, month: m, day: d, hour: hour)
        components.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private var now: Date { date(2026, 11, 26) }

    /// 11-01 起每 3 天一条体重，最新 72.8（与原型同一组数据）
    private var weightPoints: [GoalPacePoint] {
        let values = [75.0, 74.8, 74.5, 74.2, 74.0, 73.6, 73.3, 73.0, 72.8]
        return values.enumerated().map { index, value in
            GoalPacePoint(date: date(2026, 11, 1 + index * 3), value: value)
        }
    }

    private func weightInput(deadline: Date?, points: [GoalPacePoint]? = nil, current: Double = 72.8) -> GoalPaceInput {
        GoalPaceInput(method: .measure, start: date(2026, 11, 1), baseline: 75, current: current, target: 65,
                      isDecreasing: true, deadline: deadline, now: now, points: points ?? weightPoints)
    }

    // MARK: - 测量值

    func testMeasureOnTrackGivesEtaBeforeDeadline() {
        guard case .onTrack(let eta) = GoalPaceJudge.judge(weightInput(deadline: date(2027, 3, 1))) else {
            return XCTFail("应判定能按时")
        }
        XCTAssertLessThan(eta, date(2027, 3, 1))
        XCTAssertGreaterThan(eta, date(2027, 1, 15))
    }

    func testMeasureShortGivesNeedAndRecentPerWeek() {
        guard case .short(let need, let recent, let unit, let adjustment) = GoalPaceJudge.judge(weightInput(deadline: date(2027, 1, 1))) else {
            return XCTFail("应判定不够")
        }
        XCTAssertEqual(unit, .perWeek)
        XCTAssertGreaterThan(need, recent)
        XCTAssertEqual(recent, 0.63, accuracy: 0.08)
        XCTAssertNotNil(adjustment.reachableDate)
        XCTAssertLessThan(adjustment.valueAtDeadline, 72.8)
        XCTAssertGreaterThan(adjustment.valueAtDeadline, 65)
    }

    func testMeasureReboundStaysQuiet() {
        let rising = weightPoints.enumerated().map { index, point in GoalPacePoint(date: point.date, value: 72 + Double(index) * 0.3) }
        guard case .quiet = GoalPaceJudge.judge(weightInput(deadline: date(2027, 3, 1), points: rising, current: 74.4)) else {
            return XCTFail("体重往上走时不应给出结论")
        }
    }

    func testMeasureTooFewPointsStaysQuiet() {
        let few = Array(weightPoints.suffix(4))
        guard case .quiet = GoalPaceJudge.judge(weightInput(deadline: date(2027, 3, 1), points: few)) else {
            return XCTFail("少于 5 条记录不应开口")
        }
    }

    func testMeasureShortSpanStaysQuiet() {
        let dense = (0..<8).map { GoalPacePoint(date: date(2026, 11, 18 + $0), value: 74 - Double($0) * 0.1) }
        guard case .quiet = GoalPaceJudge.judge(weightInput(deadline: date(2027, 3, 1), points: dense, current: 73.3)) else {
            return XCTFail("跨度不足 21 天不应开口")
        }
    }

    func testNoDeadlineNeverSaysShort() {
        guard case .onTrack = GoalPaceJudge.judge(weightInput(deadline: nil)) else {
            return XCTFail("没有截止日只给预计日期")
        }
    }

    func testPastDeadlineStaysQuiet() {
        guard case .quiet = GoalPaceJudge.judge(weightInput(deadline: date(2026, 11, 20))) else {
            return XCTFail("过了截止日交给已到期状态处理")
        }
    }

    func testAchievedWins() {
        XCTAssertEqual(GoalPaceJudge.judge(weightInput(deadline: date(2027, 3, 1), current: 64.8)), .achieved)
    }

    // MARK: - 储蓄

    /// 9 月、10 月各攒 2400 / 2600 → 11 月 1 日为 5000
    private func savingInput(now: Date, current: Double, months: [Double]) -> GoalPaceInput {
        GoalPaceInput(method: .saving, start: date(2026, 9, 1), baseline: 0, current: current, target: 30000,
                      isDecreasing: false, deadline: date(2027, 6, 30), now: now, monthlyChanges: months,
                      savingMonthAnchor: GoalPacePoint(date: date(2026, 11, 1, hour: 0), value: months.reduce(0, +)))
    }

    func testSavingShortUsesCompleteMonthAverage() {
        guard case .short(let need, let recent, let unit, let adjustment) = GoalPaceJudge.judge(
            savingInput(now: now, current: 6800, months: [2400, 2600])) else {
            return XCTFail("月均 2500 攒不够 3 万")
        }
        XCTAssertEqual(unit, .perMonth)
        XCTAssertEqual(recent, 2500, accuracy: 0.5)
        XCTAssertEqual(need, 3160, accuracy: 60)
        XCTAssertEqual(adjustment.valueAtDeadline, 24_800, accuracy: 300)
    }

    func testSavingPaydayDoesNotFlipVerdict() {
        // 10 号发薪前余额被花到 3200，发薪后跳到 13000：推算从 11 月 1 日起算，结论与数字完全一致
        let beforePayday = GoalPaceJudge.judge(savingInput(now: date(2026, 11, 9), current: 3200, months: [2400, 2600]))
        let afterPayday = GoalPaceJudge.judge(savingInput(now: date(2026, 11, 11), current: 13000, months: [2400, 2600]))
        guard case .short = beforePayday else { return XCTFail("发薪前应是不够") }
        XCTAssertEqual(beforePayday, afterPayday)
    }

    func testSavingNeedsTwoCompleteMonths() {
        guard case .quiet = GoalPaceJudge.judge(savingInput(now: now, current: 2400, months: [2400])) else {
            return XCTFail("不满两个完整月不应开口")
        }
    }

    func testSavingNegativeMonthsStayQuiet() {
        guard case .quiet = GoalPaceJudge.judge(savingInput(now: now, current: 1000, months: [-300, -200])) else {
            return XCTFail("最近在花老本时不给日期，也不评判")
        }
    }

    // MARK: - 期内累计

    private func readingInput(now: Date, current: Double) -> GoalPaceInput {
        GoalPaceInput(method: .periodSum, start: date(2026, 11, 1, hour: 0), baseline: 0, current: current, target: 600,
                      isDecreasing: false, deadline: date(2026, 11, 30, hour: 23), now: now)
    }

    func testPeriodSumShortSaysPerDay() {
        guard case .short(let need, let recent, let unit, let adjustment) = GoalPaceJudge.judge(readingInput(now: now, current: 470)) else {
            return XCTFail("日均 18 分钟读不满 600")
        }
        XCTAssertEqual(unit, .perDay)
        XCTAssertEqual(recent, 470 / 25.5, accuracy: 0.5)
        XCTAssertGreaterThan(need, 25)
        XCTAssertLessThan(adjustment.valueAtDeadline, 600)
    }

    func testPeriodSumOnTrack() {
        guard case .onTrack = GoalPaceJudge.judge(readingInput(now: now, current: 560)) else {
            return XCTFail("日均 22 分钟能读满")
        }
    }

    func testPeriodSumJustStartedStaysQuiet() {
        guard case .quiet = GoalPaceJudge.judge(readingInput(now: date(2026, 11, 2), current: 40)) else {
            return XCTFail("本期刚开始不应开口")
        }
    }

    // MARK: - 两点估算 / 维持型

    func testTwoPointRequiresSpan() {
        var input = weightInput(deadline: date(2027, 3, 1))
        input.method = .twoPoint
        input.start = date(2026, 11, 20)
        guard case .quiet = GoalPaceJudge.judge(input) else { return XCTFail("两点跨度不足 21 天不应开口") }
        input.start = date(2026, 11, 1)
        guard case .onTrack = GoalPaceJudge.judge(input) else { return XCTFail("跨度足够时按两点估算") }
    }

    func testUnsupportedStaysQuiet() {
        var input = weightInput(deadline: date(2027, 3, 1))
        input.method = .unsupported
        guard case .quiet = GoalPaceJudge.judge(input) else { return XCTFail("维持型不推算") }
    }

    // MARK: - 兼容既有预测下游

    func testForecastMapping() {
        let deadline = date(2027, 3, 1)
        let onTrack = GoalPaceJudge.forecast(from: GoalPaceJudge.judge(weightInput(deadline: deadline)), deadline: deadline)
        XCTAssertEqual(onTrack?.meetsDeadline, true)
        let shortDeadline = date(2027, 1, 1)
        let short = GoalPaceJudge.forecast(from: GoalPaceJudge.judge(weightInput(deadline: shortDeadline)), deadline: shortDeadline)
        XCTAssertEqual(short?.meetsDeadline, false)
        XCTAssertNil(GoalPaceJudge.forecast(from: .quiet(reason: "x"), deadline: deadline))
        let noDeadline = GoalPaceJudge.forecast(from: GoalPaceJudge.judge(weightInput(deadline: nil)), deadline: nil)
        XCTAssertNotNil(noDeadline)
        XCTAssertNil(noDeadline?.meetsDeadline)
    }

    // MARK: - 调整一下（S2）

    func testQuickAdjustSavingOffersNextMonthAndThousands() {
        let input = savingInput(now: now, current: 6800, months: [2400, 2600])
        let choices = GoalQuickAdjustService.choices(verdict: GoalPaceJudge.judge(input), input: input, calendar: calendar)
        guard choices.count == 3, case .extendDeadline(let date) = choices[0], case .changeTarget(let value) = choices[1] else {
            return XCTFail("储蓄应给 延后 / 改目标 / 先不改：\(choices)")
        }
        XCTAssertEqual(calendar.component(.day, from: date), 1, "储蓄延后取到某月 1 号")
        XCTAssertEqual(value.truncatingRemainder(dividingBy: 1000), 0)
        XCTAssertLessThan(value, 30000)
        XCTAssertEqual(choices[2], .keep)
    }

    func testQuickAdjustPeriodSumHasNoDeadlineOption() {
        let input = readingInput(now: now, current: 470)
        let choices = GoalQuickAdjustService.choices(verdict: GoalPaceJudge.judge(input), input: input, calendar: calendar)
        XCTAssertFalse(choices.contains { if case .extendDeadline = $0 { return true } else { return false } })
        guard case .changeTarget(let value) = choices.first else { return XCTFail("期内累计只给改目标") }
        XCTAssertEqual(value.truncatingRemainder(dividingBy: 10), 0)
    }

    func testQuickAdjustWeightRoundsTowardAchievable() {
        let input = weightInput(deadline: date(2027, 1, 1))
        let verdict = GoalPaceJudge.judge(input)
        guard case .short(_, _, _, let adjustment) = verdict,
              case .changeTarget(let value)? = GoalQuickAdjustService.choices(verdict: verdict, input: input, calendar: calendar)
                .first(where: { if case .changeTarget = $0 { return true } else { return false } }) else {
            return XCTFail("应给改目标选项")
        }
        XCTAssertGreaterThanOrEqual(value, adjustment.valueAtDeadline, "减重取整到做得到的一侧（更高）")
        XCTAssertEqual(value.truncatingRemainder(dividingBy: 0.5), 0)
    }

    func testQuickAdjustOnlyWhenShort() {
        let input = weightInput(deadline: date(2027, 3, 1))
        XCTAssertTrue(GoalQuickAdjustService.choices(verdict: GoalPaceJudge.judge(input), input: input).isEmpty)
    }

    func testSnoozeLastsSevenDays() {
        let suite = "GoalPaceJudgeTests.snooze"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("无法创建测试用 UserDefaults") }
        defaults.removePersistentDomain(forName: suite)
        let goalID = UUID()
        XCTAssertFalse(GoalQuickAdjustService.isSnoozed(goalID: goalID, now: now, defaults: defaults))
        GoalQuickAdjustService.snooze(goalID: goalID, now: now, defaults: defaults)
        XCTAssertTrue(GoalQuickAdjustService.isSnoozed(goalID: goalID, now: now.addingTimeInterval(6 * 86_400), defaults: defaults))
        XCTAssertFalse(GoalQuickAdjustService.isSnoozed(goalID: goalID, now: now.addingTimeInterval(7 * 86_400 + 1), defaults: defaults))
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: - 文案（S2）

    func testCopyShortSentences() {
        let saving = savingInput(now: now, current: 6800, months: [2400, 2600])
        let savingText = GoalPaceCopy.sentence(verdict: GoalPaceJudge.judge(saving), input: saving, unit: "元", isMoney: true)
        XCTAssertEqual(savingText?.offersAdjustment, true)
        XCTAssertTrue(savingText?.text.hasPrefix("按时攒够需每月 ¥3,200") == true, savingText?.text ?? "nil")
        XCTAssertTrue(savingText?.text.contains("近 2 个月平均 ¥2,500") == true, savingText?.text ?? "nil")

        let weight = weightInput(deadline: date(2027, 1, 1))
        let weightText = GoalPaceCopy.sentence(verdict: GoalPaceJudge.judge(weight), input: weight, unit: "kg", isMoney: false)
        XCTAssertTrue(weightText?.text.hasPrefix("按时完成需每周减") == true, weightText?.text ?? "nil")
        XCTAssertTrue(weightText?.text.contains("kg，近 4 周平均") == true, weightText?.text ?? "nil")
    }

    func testCopyOnTrackAndQuiet() {
        let weight = weightInput(deadline: date(2027, 3, 1))
        let onTrack = GoalPaceCopy.sentence(verdict: GoalPaceJudge.judge(weight), input: weight, unit: "kg", isMoney: false)
        XCTAssertEqual(onTrack?.text, "照最近 4 周的趋势，能在 3月1日前完成")
        XCTAssertEqual(onTrack?.offersAdjustment, false)
        XCTAssertNil(GoalPaceCopy.sentence(verdict: .quiet(reason: "x"), input: weight, unit: "kg", isMoney: false))
        XCTAssertNil(GoalPaceCopy.sentence(verdict: .achieved, input: weight, unit: "kg", isMoney: false))
    }

    // MARK: - 磁贴副标题 / 下一步提示（S3）

    func testTileSublineTexts() {
        XCTAssertEqual(GoalHabitSourceLink.subline(value: 72.4, target: 65, unit: "kg", isSum: false, isAchieved: false), "离 65 kg 还差 7.4 kg")
        XCTAssertEqual(GoalHabitSourceLink.subline(value: 470, target: 600, unit: "分钟", isSum: true, isAchieved: false), "还差 130 分钟")
        XCTAssertEqual(GoalHabitSourceLink.subline(value: 64.8, target: 65, unit: "kg", isSum: false, isAchieved: true), "已达到 65 kg")
    }

    func testNextStepPromptOnlyWhenGoalWouldStall() {
        XCTAssertTrue(GoalNextStepPrompt.shouldPrompt(goalIsActive: true, isRepeatingTask: false, otherOpenTasks: 0, activeHabits: 0))
        XCTAssertFalse(GoalNextStepPrompt.shouldPrompt(goalIsActive: true, isRepeatingTask: false, otherOpenTasks: 1, activeHabits: 0), "还有别的任务")
        XCTAssertFalse(GoalNextStepPrompt.shouldPrompt(goalIsActive: true, isRepeatingTask: false, otherOpenTasks: 0, activeHabits: 1), "习惯还在推进")
        XCTAssertFalse(GoalNextStepPrompt.shouldPrompt(goalIsActive: true, isRepeatingTask: true, otherOpenTasks: 0, activeHabits: 0), "重复任务会自动生成下一次")
        XCTAssertFalse(GoalNextStepPrompt.shouldPrompt(goalIsActive: false, isRepeatingTask: false, otherOpenTasks: 0, activeHabits: 0), "暂停的目标不提示")
    }
}
