//
//  FocusStatsCalculatorTests.swift
//  HoloTests
//
//  专注统计：区间、走势柱、总览读数、花在哪、时段、连续天数。
//

import XCTest
@testable import Holo

final class FocusStatsCalculatorTests: XCTestCase {

    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        c.firstWeekday = 2
        c.locale = Locale(identifier: "zh_CN")
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    /// 示例「今天」：2026-12-04（周五）21:00
    private var now: Date { date(2026, 12, 4, 21) }

    private func session(
        _ d: Date,
        minutes: Int = 25,
        completed: Bool = true,
        binding: FocusBinding = .none
    ) -> FocusSessionSnapshot {
        FocusSessionSnapshot(
            id: UUID(), startedAt: d, plannedSeconds: minutes * 60,
            spentSeconds: completed ? minutes * 60 : 300,
            completed: completed, binding: binding, theme: .moon
        )
    }

    // MARK: 区间

    func testWeekRangeStartsOnMonday() {
        let r = FocusStatsCalculator.range(period: .week, offset: 0, now: now, calendar: calendar)
        XCTAssertEqual(r.start, calendar.startOfDay(for: date(2026, 11, 30)))
        XCTAssertEqual(r.endInclusive, calendar.startOfDay(for: date(2026, 12, 6)))
        let prev = FocusStatsCalculator.range(period: .week, offset: -1, now: now, calendar: calendar)
        XCTAssertEqual(prev.start, calendar.startOfDay(for: date(2026, 11, 23)))
    }

    func testMonthAndYearRange() {
        let m = FocusStatsCalculator.range(period: .month, offset: 0, now: now, calendar: calendar)
        XCTAssertEqual(m.start, calendar.startOfDay(for: date(2026, 12, 1)))
        XCTAssertEqual(m.endInclusive, calendar.startOfDay(for: date(2026, 12, 31)))
        let y = FocusStatsCalculator.range(period: .year, offset: -1, now: now, calendar: calendar)
        XCTAssertEqual(y.start, calendar.startOfDay(for: date(2025, 1, 1)))
        XCTAssertEqual(y.endInclusive, calendar.startOfDay(for: date(2025, 12, 31)))
    }

    func testFuturePeriodOffsetIsClampedToCurrent() {
        let r = FocusStatsCalculator.compute(sessions: [], period: .month, offset: 3, now: now, calendar: calendar)
        XCTAssertEqual(r.offset, 0)
        XCTAssertEqual(r.start, calendar.startOfDay(for: date(2026, 12, 1)))
    }

    // MARK: 总览读数

    func testTotalsCountOnlyCompletedMinutes() {
        let list = [
            session(date(2026, 12, 1, 9)),
            session(date(2026, 12, 2, 10), minutes: 45),
            session(date(2026, 12, 3, 22), minutes: 25, completed: false),
            session(date(2026, 11, 20, 9)),          // 区间外
        ]
        let r = FocusStatsCalculator.compute(sessions: list, period: .month, offset: 0, now: now, calendar: calendar)
        XCTAssertEqual(r.completedCount, 2)
        XCTAssertEqual(r.abandonedCount, 1)
        XCTAssertEqual(r.totalMinutes, 70)
        XCTAssertEqual(r.totalDays, 31)
        XCTAssertEqual(r.passedDays, 4, "当前月已过 12/1–12/4 共 4 天")
        XCTAssertEqual(r.averageMinutesPerDay, 18, "70 ÷ 4 = 17.5 四舍五入")
    }

    func testPastPeriodUsesFullDaysForAverage() {
        let list = [session(date(2026, 11, 10, 9), minutes: 60)]
        let r = FocusStatsCalculator.compute(sessions: list, period: .month, offset: -1, now: now, calendar: calendar)
        XCTAssertEqual(r.totalDays, 30)
        XCTAssertEqual(r.passedDays, 30)
        XCTAssertEqual(r.averageMinutesPerDay, 2)
    }

    // MARK: 走势柱

    func testBarsStackSessionsByDayAndFlagCurrentAndFuture() {
        let list = [
            session(date(2026, 12, 1, 9)),
            session(date(2026, 12, 1, 14)),
            session(date(2026, 12, 4, 20), completed: false),
        ]
        let r = FocusStatsCalculator.compute(sessions: list, period: .week, offset: 0, now: now, calendar: calendar)
        XCTAssertEqual(r.bars.count, 7)
        XCTAssertEqual(r.bars[1].sessions.count, 2, "周二 12/1 两次")
        XCTAssertEqual(r.bars[1].completedMinutes, 50)
        XCTAssertEqual(r.bars[4].abandonedCount, 1, "周五 12/4 一次放下")
        XCTAssertEqual(r.bars[4].completedMinutes, 0)
        XCTAssertTrue(r.bars[4].isCurrent)
        XCTAssertFalse(r.bars[4].isFuture)
        XCTAssertTrue(r.bars[5].isFuture, "周六还没到")
        XCTAssertLessThan(r.bars[1].sessions[0].startedAt, r.bars[1].sessions[1].startedAt, "按开始时间升序")
    }

    func testYearBarsAreMonths() {
        let list = [session(date(2026, 3, 5)), session(date(2026, 12, 2))]
        let r = FocusStatsCalculator.compute(sessions: list, period: .year, offset: 0, now: now, calendar: calendar)
        XCTAssertEqual(r.bars.count, 12)
        XCTAssertEqual(r.bars[2].completedCount, 1)
        XCTAssertTrue(r.bars[11].isCurrent)
        XCTAssertEqual(r.totalDays, 365)
    }

    // MARK: 过滤与花在哪

    func testFilterAffectsBarsAndTotalsButNotSources() {
        let habit = FocusBinding.habit(id: UUID(), title: "阅读")
        let task = FocusBinding.task(id: UUID(), title: "写周报")
        let list = [
            session(date(2026, 12, 1, 9), binding: habit),
            session(date(2026, 12, 2, 9), binding: task),
            session(date(2026, 12, 3, 9), binding: .none),
        ]
        let onlyHabit = FocusStatsCalculator.compute(sessions: list, period: .month, offset: 0, filter: habit, now: now, calendar: calendar)
        XCTAssertEqual(onlyHabit.completedCount, 1)
        XCTAssertEqual(onlyHabit.totalMinutes, 25)
        XCTAssertEqual(onlyHabit.sources.count, 3, "花在哪永远展示完整分布")

        let onlyUnbound = FocusStatsCalculator.compute(sessions: list, period: .month, offset: 0, filter: FocusBinding.none, now: now, calendar: calendar)
        XCTAssertEqual(onlyUnbound.completedCount, 1)
    }

    func testSourcesRankedByMinutesWithShare() {
        let a = FocusBinding.habit(id: UUID(), title: "阅读")
        let b = FocusBinding.task(id: UUID(), title: "写周报")
        let list = [
            session(date(2026, 12, 1, 9), minutes: 25, binding: a),
            session(date(2026, 12, 2, 9), minutes: 45, binding: b),
            session(date(2026, 12, 3, 9), minutes: 30, binding: b),
            session(date(2026, 12, 3, 12), minutes: 25, completed: false, binding: a),
        ]
        let r = FocusStatsCalculator.compute(sessions: list, period: .month, offset: 0, now: now, calendar: calendar)
        XCTAssertEqual(r.sources.map(\.minutes), [75, 25])
        XCTAssertEqual(r.sources.first?.binding.title, "写周报")
        XCTAssertEqual(r.sources.first?.share ?? 0, 0.75, accuracy: 0.0001)
    }

    func testSourceKeepsLatestTitleSnapshotForRenamedObject() {
        let id = UUID()
        let list = [
            session(date(2026, 12, 1, 9), binding: .habit(id: id, title: "旧名")),
            session(date(2026, 12, 3, 9), binding: .habit(id: id, title: "新名")),
        ]
        let r = FocusStatsCalculator.compute(sessions: list, period: .month, offset: 0, now: now, calendar: calendar)
        XCTAssertEqual(r.sources.count, 1)
        XCTAssertEqual(r.sources[0].binding.title, "新名")
        XCTAssertEqual(r.sources[0].minutes, 50)
    }

    // MARK: 时段

    func testHourHistogramAndBestHour() {
        let list = [
            session(date(2026, 12, 1, 9, 10), minutes: 25),
            session(date(2026, 12, 2, 21, 5), minutes: 45),
            session(date(2026, 12, 3, 21, 50), minutes: 25),
            session(date(2026, 12, 3, 9, 0), minutes: 25, completed: false),
        ]
        let r = FocusStatsCalculator.compute(sessions: list, period: .month, offset: 0, now: now, calendar: calendar)
        XCTAssertEqual(r.hourMinutes[9], 25)
        XCTAssertEqual(r.hourMinutes[21], 70)
        XCTAssertEqual(r.bestHour, 21)
        let empty = FocusStatsCalculator.compute(sessions: [], period: .month, offset: 0, now: now, calendar: calendar)
        XCTAssertNil(empty.bestHour)
    }

    // MARK: 今日 / 连续

    func testStreakDoesNotBreakWhenTodayNotStartedYet() {
        let list = [
            session(date(2026, 12, 3, 9)),
            session(date(2026, 12, 2, 9)),
            session(date(2026, 12, 1, 9)),
        ]
        XCTAssertEqual(FocusStatsCalculator.streakDays(sessions: list, now: now, calendar: calendar), 3)
    }

    func testStreakCountsTodayAndStopsAtGap() {
        let list = [
            session(date(2026, 12, 4, 8)),
            session(date(2026, 12, 3, 8)),
            session(date(2026, 12, 1, 8)),   // 12/2 断了
        ]
        XCTAssertEqual(FocusStatsCalculator.streakDays(sessions: list, now: now, calendar: calendar), 2)
    }

    func testAbandonedSessionsDoNotKeepStreak() {
        let list = [session(date(2026, 12, 3, 8), completed: false)]
        XCTAssertEqual(FocusStatsCalculator.streakDays(sessions: list, now: now, calendar: calendar), 0)
    }

    func testCompletedCountOnDay() {
        let list = [
            session(date(2026, 12, 4, 8)),
            session(date(2026, 12, 4, 10)),
            session(date(2026, 12, 4, 12), completed: false),
            session(date(2026, 12, 3, 12)),
        ]
        XCTAssertEqual(FocusStatsCalculator.completedCount(on: now, sessions: list, calendar: calendar), 2)
    }
}
