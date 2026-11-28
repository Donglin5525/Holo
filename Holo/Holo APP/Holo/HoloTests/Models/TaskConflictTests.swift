//
//  TaskConflictTests.swift
//  HoloTests
//
//  任务日程冲突（P0 纯逻辑）：模糊时段识别 / 占用区间 / 重叠判定 / 改期空档
//  场景基准：周一说「周五下午去打球」，周二说「周五下午 3 点复查」
//

import XCTest
@testable import Holo

final class TaskConflictTests: XCTestCase {

    private var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return cal
    }()

    /// 2026-12-04 是周五
    private func date(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        let components = DateComponents(year: 2026, month: m, day: d, hour: h, minute: min)
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private var now: Date { date(11, 27, 10) }

    private func task(
        _ title: String,
        due: Date? = nil,
        allDay: Bool = false,
        window: TaskTimeWindow = .unspecified,
        planned: (Date, Date)? = nil
    ) -> TaskTimeInput {
        TaskTimeInput(id: UUID(), title: title, dueDate: due, isAllDay: allDay,
                      plannedStart: planned?.0, plannedEnd: planned?.1, timeWindow: window)
    }

    private func footprint(_ input: TaskTimeInput) -> TaskTimeFootprint? {
        TaskTimeFootprintBuilder.footprint(for: input, now: now, calendar: calendar)
    }

    private func event(_ title: String, _ start: Date, _ end: Date,
                       allDay: Bool = false, holoTaskId: UUID? = nil) -> TaskTimeFootprint? {
        TaskTimeFootprintBuilder.footprint(
            for: CalendarEventInput(id: title, title: title, start: start, end: end,
                                    isAllDay: allDay, holoTaskId: holoTaskId),
            now: now
        )
    }

    // MARK: - 模糊时段识别

    func testDetectWindowFromVaguePhrases() {
        XCTAssertEqual(TaskTimeWindow.detect(in: "周五下午去打球"), .afternoon)
        XCTAssertEqual(TaskTimeWindow.detect(in: "明天晚上吃饭"), .evening)
        XCTAssertEqual(TaskTimeWindow.detect(in: "今晚看电影"), .evening)
        XCTAssertEqual(TaskTimeWindow.detect(in: "傍晚去跑步"), .evening)
        XCTAssertEqual(TaskTimeWindow.detect(in: "明天上午开会"), .morning)
        XCTAssertEqual(TaskTimeWindow.detect(in: "早上取快递"), .morning)
        XCTAssertEqual(TaskTimeWindow.detect(in: "中午和同事吃饭"), .noon)
    }

    func testExplicitClockIsNotVague() {
        XCTAssertEqual(TaskTimeWindow.detect(in: "提醒我周五下午3点复查"), .unspecified)
        XCTAssertEqual(TaskTimeWindow.detect(in: "晚上8:30开会"), .unspecified)
    }

    func testNoPeriodOrMultiplePeriodsIsNone() {
        XCTAssertEqual(TaskTimeWindow.detect(in: "买牛奶"), .unspecified)
        XCTAssertEqual(TaskTimeWindow.detect(in: "上午开会下午打球"), .unspecified)
    }

    // MARK: - 占用区间

    func testFuzzyAfternoonOccupiesWholeAfternoonAsMaybe() {
        let fp = footprint(task("打球", due: date(12, 4, 15), window: .afternoon))
        XCTAssertEqual(fp?.interval, DateInterval(start: date(12, 4, 13), end: date(12, 4, 18)))
        XCTAssertEqual(fp?.certainty, .maybe)
    }

    func testExactClockOccupiesOneHourAsSure() {
        let fp = footprint(task("复查", due: date(12, 4, 15)))
        XCTAssertEqual(fp?.interval, DateInterval(start: date(12, 4, 15), end: date(12, 4, 16)))
        XCTAssertEqual(fp?.certainty, .sure)
    }

    func testPlannedRangeWins() {
        let fp = footprint(task("写方案", due: date(12, 4, 9), window: .morning,
                                planned: (date(12, 4, 14), date(12, 4, 16, 30))))
        XCTAssertEqual(fp?.interval, DateInterval(start: date(12, 4, 14), end: date(12, 4, 16, 30)))
        XCTAssertEqual(fp?.certainty, .sure)
    }

    func testAllDayAndUndatedTasksDoNotOccupy() {
        XCTAssertNil(footprint(task("交报告", due: date(12, 4, 0), allDay: true)))
        XCTAssertNil(footprint(task("买牛奶")))
    }

    func testTodayWindowStartsNoEarlierThanNow() {
        // 现在 10:00，「今天上午」只剩 10-12
        let fp = footprint(task("取快递", due: date(11, 27, 9), window: .morning))
        XCTAssertEqual(fp?.interval, DateInterval(start: date(11, 27, 10), end: date(11, 27, 12)))
    }

    func testPassedWindowDoesNotOccupy() {
        let fp = TaskTimeFootprintBuilder.footprint(
            for: task("取快递", due: date(11, 27, 9), window: .morning),
            now: date(11, 27, 13), calendar: calendar)
        XCTAssertNil(fp)
    }

    func testCalendarEvents() {
        XCTAssertEqual(event("组会", date(12, 4, 14), date(12, 4, 15))?.certainty, .sure)
        XCTAssertNil(event("生日", date(12, 4, 0), date(12, 5, 0), allDay: true))
        // 任务同步到日历的镜像：任务本身已参与比对，镜像剔除
        XCTAssertNil(event("复查", date(12, 4, 15), date(12, 4, 16), holoTaskId: UUID()))
    }

    // MARK: - 重叠判定

    func testUserScenarioFlagsMaybeConflict() throws {
        let ball = try XCTUnwrap(footprint(task("打球", due: date(12, 4, 15), window: .afternoon)))
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        let conflicts = TaskConflictDetector.conflicts(for: checkup, among: [ball, checkup])
        XCTAssertEqual(conflicts.map(\.other.title), ["打球"])
        XCTAssertEqual(conflicts.first?.certainty, .maybe)
    }

    func testFourPmCheckupStillOverlapsFuzzyAfternoon() throws {
        let ball = try XCTUnwrap(footprint(task("打球", due: date(12, 4, 15), window: .afternoon)))
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 16))))
        XCTAssertEqual(TaskConflictDetector.conflicts(for: checkup, among: [ball]).count, 1)
    }

    func testBothExactOverlapIsSure() throws {
        let a = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        let b = try XCTUnwrap(event("组会", date(12, 4, 15, 30), date(12, 4, 17)))
        XCTAssertEqual(TaskConflictDetector.conflicts(for: a, among: [b]).first?.certainty, .sure)
    }

    func testTouchingEdgesAndOtherDaysDoNotConflict() throws {
        let a = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        let touching = try XCTUnwrap(event("组会", date(12, 4, 16), date(12, 4, 17)))
        let otherDay = try XCTUnwrap(footprint(task("打球", due: date(12, 5, 15), window: .afternoon)))
        XCTAssertTrue(TaskConflictDetector.conflicts(for: a, among: [touching, otherDay]).isEmpty)
    }

    // MARK: - 挪哪个

    func testMoveFuzzyOneWhenOtherIsExact() throws {
        let ball = try XCTUnwrap(footprint(task("打球", due: date(12, 4, 15), window: .afternoon)))
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        XCTAssertEqual(TaskSlotFinder.moveTarget(candidate: checkup, other: ball)?.title, "打球")
        XCTAssertEqual(TaskSlotFinder.moveTarget(candidate: ball, other: checkup)?.title, "打球")
    }

    func testMoveCandidateWhenBothExactOrOtherIsCalendar() throws {
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        let dinner = try XCTUnwrap(footprint(task("吃饭", due: date(12, 4, 15, 30))))
        let meeting = try XCTUnwrap(event("组会", date(12, 4, 14), date(12, 4, 18)))
        XCTAssertEqual(TaskSlotFinder.moveTarget(candidate: checkup, other: dinner)?.title, "复查")
        XCTAssertEqual(TaskSlotFinder.moveTarget(candidate: checkup, other: meeting)?.title, "复查")
    }

    func testCalendarNeverMoved() throws {
        let ball = try XCTUnwrap(footprint(task("打球", due: date(12, 4, 15), window: .afternoon)))
        let meeting = try XCTUnwrap(event("组会", date(12, 4, 14), date(12, 4, 15)))
        // 打球是模糊时段，组会是日历 → 仍挪打球
        XCTAssertEqual(TaskSlotFinder.moveTarget(candidate: ball, other: meeting)?.title, "打球")
    }

    // MARK: - 改期空档

    private func suggestions(candidate: TaskTimeFootprint, other: TaskTimeFootprint,
                             busy: [TaskTimeFootprint]) -> [TaskRescheduleSuggestion] {
        TaskSlotFinder.suggestions(candidate: candidate, other: other, busy: busy,
                                   now: now, calendar: calendar)
    }

    func testUserScenarioSuggestsEveningThenNextAfternoon() throws {
        let ball = try XCTUnwrap(footprint(task("打球", due: date(12, 4, 15), window: .afternoon)))
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        let result = suggestions(candidate: checkup, other: ball, busy: [ball, checkup])
        XCTAssertEqual(result.map(\.target), [ball.source, ball.source])
        XCTAssertEqual(result.map(\.newDueDate), [date(12, 4, 20), date(12, 5, 15)])
        XCTAssertEqual(result.map(\.window), [.evening, .afternoon])
    }

    func testFuzzyWindowWithoutTwoHourGapIsSkipped() throws {
        let ball = try XCTUnwrap(footprint(task("打球", due: date(12, 4, 15), window: .afternoon)))
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        let dinner = try XCTUnwrap(event("聚餐", date(12, 4, 19), date(12, 4, 21)))
        let result = suggestions(candidate: checkup, other: ball, busy: [ball, checkup, dinner])
        XCTAssertEqual(result.map(\.newDueDate), [date(12, 5, 15), date(12, 4, 9)])
        XCTAssertEqual(result.map(\.window), [.afternoon, .morning])
    }

    func testExactTaskMovesAfterThenNextDaySameTime() throws {
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        let meeting = try XCTUnwrap(event("组会", date(12, 4, 14, 30), date(12, 4, 16)))
        let result = suggestions(candidate: checkup, other: meeting, busy: [checkup, meeting])
        XCTAssertEqual(result.map(\.target), [checkup.source, checkup.source])
        XCTAssertEqual(result.map(\.newDueDate), [date(12, 4, 16), date(12, 5, 15)])
        XCTAssertEqual(result.map(\.window), [TaskTimeWindow.unspecified, .unspecified])
    }

    func testExactSlotSkipsOtherBusyBlocks() throws {
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        let meeting = try XCTUnwrap(event("组会", date(12, 4, 14, 30), date(12, 4, 16)))
        let gym = try XCTUnwrap(event("健身", date(12, 4, 16), date(12, 4, 17, 15)))
        let result = suggestions(candidate: checkup, other: meeting, busy: [checkup, meeting, gym])
        XCTAssertEqual(result.first?.newDueDate, date(12, 4, 17, 30))
    }

    func testTodaySlotsRespectNowPlusOneHour() throws {
        // 今天 10:00，复查 10:30 与组会 10:00-12:00 冲突 → 之前没有可用时段，之后 12:00
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(11, 27, 10, 30))))
        let meeting = try XCTUnwrap(event("组会", date(11, 27, 10), date(11, 27, 12)))
        let result = suggestions(candidate: checkup, other: meeting, busy: [checkup, meeting])
        XCTAssertEqual(result.first?.newDueDate, date(11, 27, 12))
        XCTAssertTrue(result.allSatisfy { $0.newDueDate >= date(11, 27, 11) })
    }

    func testNoFreeSlotReturnsEmpty() throws {
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        let wall1 = try XCTUnwrap(event("出差", date(12, 4, 7), date(12, 4, 23)))
        let wall2 = try XCTUnwrap(event("出差2", date(12, 5, 7), date(12, 5, 23)))
        let result = suggestions(candidate: checkup, other: wall1, busy: [checkup, wall1, wall2])
        XCTAssertTrue(result.isEmpty)
    }

    // MARK: - 重复任务保护（评审 #5）与「都保留」记忆（§3.3）

    func testRepeatingOtherTaskIsNotMovedEvenWhenFuzzy() throws {
        let weeklyBall = try XCTUnwrap(footprint(TaskTimeInput(
            id: UUID(), title: "每周打球", dueDate: date(12, 4, 15), isAllDay: false,
            plannedStart: nil, plannedEnd: nil, timeWindow: .afternoon, hasRepeatRule: true
        )))
        let checkup = try XCTUnwrap(footprint(task("复查", due: date(12, 4, 15))))
        // 打球虽是模糊时段但带重复规则，挪它会带歪后续系列 → 改为挪当前新建的复查
        XCTAssertEqual(TaskSlotFinder.moveTarget(candidate: checkup, other: weeklyBall)?.title, "复查")
    }

    func testDismissalStoreRemembersPairUntilEitherTimeChanges() throws {
        let suite = "com.holo.tests.conflict.dismissal.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let store = TaskConflictDismissalStore(suiteName: suite)

        let idA = UUID(), idB = UUID()
        let a1 = try XCTUnwrap(footprint(TaskTimeInput(
            id: idA, title: "复查", dueDate: date(12, 4, 15), isAllDay: false,
            plannedStart: nil, plannedEnd: nil, timeWindow: .unspecified
        )))
        let b1 = try XCTUnwrap(footprint(TaskTimeInput(
            id: idB, title: "打球", dueDate: date(12, 4, 15), isAllDay: false,
            plannedStart: nil, plannedEnd: nil, timeWindow: .afternoon
        )))

        XCTAssertFalse(store.isDismissed(candidate: a1, other: b1))
        store.dismiss(candidate: a1, other: b1)
        XCTAssertTrue(store.isDismissed(candidate: a1, other: b1))
        // 顺序无关：反向比对也识别为同一对
        XCTAssertTrue(store.isDismissed(candidate: b1, other: a1))

        // 任一方改时间后不再忽略
        let aMoved = try XCTUnwrap(footprint(TaskTimeInput(
            id: idA, title: "复查", dueDate: date(12, 4, 16), isAllDay: false,
            plannedStart: nil, plannedEnd: nil, timeWindow: .unspecified
        )))
        XCTAssertFalse(store.isDismissed(candidate: aMoved, other: b1))
    }
}
