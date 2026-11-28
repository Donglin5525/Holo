//
//  TaskConflictCopyTests.swift
//  HoloTests
//
//  任务冲突提示（P1）：提示/选项文案 + 待确认卡 renderData 写回与生效值
//

import XCTest
@testable import Holo

final class TaskConflictCopyTests: XCTestCase {

    private var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return cal
    }()

    private func date(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))
            ?? Date(timeIntervalSince1970: 0)
    }

    private func footprint(_ title: String, _ start: Date, _ end: Date,
                           window: TaskTimeWindow = .unspecified, certainty: FootprintCertainty = .sure,
                           source: FootprintSource? = nil) -> TaskTimeFootprint {
        TaskTimeFootprint(source: source ?? .calendar(title), title: title,
                          interval: DateInterval(start: start, end: end), certainty: certainty, window: window)
    }

    private func suggestion(_ title: String, due: Date, window: TaskTimeWindow,
                            originalDay: Date, target: FootprintSource = .task(UUID())) -> TaskRescheduleSuggestion {
        TaskRescheduleSuggestion(target: target, targetTitle: title, newDueDate: due,
                                 window: window, originalDay: calendar.startOfDay(for: originalDay))
    }

    // MARK: - 文案

    func testConflictLineMaybeUsesWindowLabel() {
        let ball = footprint("打球", date(12, 4, 13), date(12, 4, 18), window: .afternoon, certainty: .maybe)
        let line = TaskConflictCopy.conflictLine(TaskConflict(other: ball, certainty: .maybe), calendar: calendar)
        XCTAssertEqual(line, "和「打球」（下午）可能撞车")
    }

    func testConflictLineSureUsesClockRange() {
        let meeting = footprint("组会", date(12, 4, 15, 30), date(12, 4, 17))
        let line = TaskConflictCopy.conflictLine(TaskConflict(other: meeting, certainty: .sure), calendar: calendar)
        XCTAssertEqual(line, "和「组会」（15:30-17:00）时间撞了")
    }

    func testSuggestionLabels() {
        let friday = date(12, 4, 15)
        let sameDayEvening = suggestion("打球", due: date(12, 4, 20), window: .evening, originalDay: friday)
        XCTAssertEqual(TaskConflictCopy.suggestionLabel(sameDayEvening, now: date(12, 1, 10), calendar: calendar),
                       "打球改到晚上")
        let saturday = suggestion("打球", due: date(12, 5, 15), window: .afternoon, originalDay: friday)
        XCTAssertEqual(TaskConflictCopy.suggestionLabel(saturday, now: date(12, 1, 10), calendar: calendar),
                       "打球改到周六下午")
        let exactSameDay = suggestion("复查", due: date(12, 4, 16), window: .unspecified, originalDay: friday)
        XCTAssertEqual(TaskConflictCopy.suggestionLabel(exactSameDay, now: date(12, 1, 10), calendar: calendar),
                       "复查改到16:00")
        let exactLater = suggestion("复查", due: date(12, 5, 15), window: .unspecified, originalDay: friday)
        XCTAssertEqual(TaskConflictCopy.suggestionLabel(exactLater, now: date(12, 3, 10), calendar: calendar),
                       "复查改到后天 15:00")
    }

    func testCompactSuggestionLabelsOmitRedundantTaskTitle() {
        let friday = date(12, 4, 15)
        let ballId = FootprintSource.task(UUID())
        let selfId = FootprintSource.task(UUID())
        let moveOther = suggestion("打球", due: date(12, 4, 20), window: .evening, originalDay: friday, target: ballId)
        XCTAssertEqual(
            TaskConflictCopy.compactSuggestionLabel(moveOther, conflictOther: ballId, now: date(12, 1, 10), calendar: calendar),
            "挪到晚上"
        )
        let moveOtherNextDay = suggestion("打球", due: date(12, 5, 15), window: .afternoon, originalDay: friday, target: ballId)
        XCTAssertEqual(
            TaskConflictCopy.compactSuggestionLabel(moveOtherNextDay, conflictOther: ballId, now: date(12, 1, 10), calendar: calendar),
            "挪到周六下午"
        )
        let moveSelf = suggestion("复查", due: date(12, 4, 16), window: .unspecified, originalDay: friday, target: selfId)
        XCTAssertEqual(
            TaskConflictCopy.compactSuggestionLabel(moveSelf, conflictOther: ballId, now: date(12, 1, 10), calendar: calendar),
            "改到16:00"
        )
    }

    // MARK: - 生效时段

    func testEffectiveTimeWindowPriority() {
        let ai = [TaskPendingDefaults.timeWindowKey: "3"]
        XCTAssertEqual(TaskPendingDefaults.effectiveTimeWindow(data: ai), .afternoon)

        var edited = ai
        edited[TaskPendingDefaults.userDueDateKey] = "2026-12-04 16:00"
        XCTAssertEqual(TaskPendingDefaults.effectiveTimeWindow(data: edited), .unspecified)

        edited[TaskPendingDefaults.userTimeWindowKey] = "4"
        XCTAssertEqual(TaskPendingDefaults.effectiveTimeWindow(data: edited), .evening)

        XCTAssertEqual(TaskPendingDefaults.effectiveTimeWindow(data: [:]), .unspecified)
    }

    // MARK: - 写回

    func testPatchMovingCandidateRewritesOwnDueDate() {
        let candidateId = UUID()
        let move = suggestion("复查", due: date(12, 4, 16), window: .unspecified,
                              originalDay: date(12, 4, 15), target: .task(candidateId))
        let patch = TaskPendingDefaults.conflictPatch(for: move, candidateId: candidateId, label: "复查改到16:00")
        XCTAssertEqual(patch[TaskPendingDefaults.userTimeWindowKey], "0")
        XCTAssertNotNil(patch[TaskPendingDefaults.userDueDateKey])
        XCTAssertNil(patch[TaskPendingDefaults.conflictMoveTaskIdKey])
    }

    func testPatchMovingOtherTaskIsDeferredUntilConfirmAndUndoable() {
        let otherId = UUID()
        let move = suggestion("打球", due: date(12, 5, 15), window: .afternoon,
                              originalDay: date(12, 4, 15), target: .task(otherId))
        var data = TaskPendingDefaults.conflictPatch(for: move, candidateId: UUID(), label: "打球改到周六下午")
        XCTAssertNil(data[TaskPendingDefaults.userDueDateKey])

        let pending = TaskPendingDefaults.pendingConflictMove(data: data)
        XCTAssertEqual(pending?.taskId, otherId)
        XCTAssertEqual(pending?.window, .afternoon)
        XCTAssertEqual(pending?.label, "打球改到周六下午")
        XCTAssertEqual(pending.map { calendar.component(.day, from: $0.dueDate) }, 5)

        for (key, value) in TaskPendingDefaults.undoConflictMovePatch { data[key] = value }
        XCTAssertNil(TaskPendingDefaults.pendingConflictMove(data: data))
    }

    func testCalendarTargetProducesNoPatch() {
        let move = suggestion("组会", due: date(12, 4, 16), window: .unspecified,
                              originalDay: date(12, 4, 15), target: .calendar("组会"))
        XCTAssertTrue(TaskPendingDefaults.conflictPatch(for: move, candidateId: UUID(), label: "").isEmpty)
    }
}
