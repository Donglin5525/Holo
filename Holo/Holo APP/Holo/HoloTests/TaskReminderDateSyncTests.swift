//
//  TaskReminderDateSyncTests.swift
//  HoloTests
//
//  验证「统一时间与提醒」纯规则层：模式解析、改期平移绝对提醒、
//  平移计划时间段不跨天、锚定自定义时刻及强提醒默认补全。
//

import Foundation
import XCTest
@testable import Holo

final class TaskReminderDateSyncTests: XCTestCase {

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testResolveModePriority() {
        XCTAssertEqual(TaskReminderDateSync.resolveMode(hasDueDate: false, isAllDay: true, hasPlannedRange: false), .allDay)
        XCTAssertEqual(TaskReminderDateSync.resolveMode(hasDueDate: true, isAllDay: true, hasPlannedRange: false), .allDay)
        XCTAssertEqual(TaskReminderDateSync.resolveMode(hasDueDate: true, isAllDay: false, hasPlannedRange: false), .exactTime)
        XCTAssertEqual(TaskReminderDateSync.resolveMode(hasDueDate: true, isAllDay: false, hasPlannedRange: true), .timeRange)
        XCTAssertEqual(TaskReminderDateSync.resolveMode(hasDueDate: false, isAllDay: true, hasPlannedRange: true), .timeRange)
    }

    func testShiftAbsoluteRemindersAcrossMonthBoundaryAndPreservesRelative() {
        let absId = UUID()
        let absRem = TaskReminder(id: absId, triggerDate: date(2026, 12, 30, 10, 30))
        let prevDayRem = TaskReminder(id: UUID(), triggerDate: date(2026, 12, 29, 20, 0))
        let relRem = TaskReminder(offsetMinutes: 15)

        let shifted = TaskReminderDateSync.shiftAbsoluteReminders(
            [absRem, prevDayRem, relRem],
            from: date(2026, 12, 30, 0, 0),
            to: date(2027, 1, 2, 0, 0),
            calendar: calendar
        )

        let shiftedAbs = shifted.first(where: { $0.id == absId })
        XCTAssertEqual(shiftedAbs?.triggerDate, date(2027, 1, 2, 10, 30))

        let shiftedPrev = shifted.first(where: { $0.id == prevDayRem.id })
        XCTAssertEqual(shiftedPrev?.triggerDate, date(2027, 1, 1, 20, 0))

        let shiftedRel = shifted.first(where: { !$0.isAbsolute })
        XCTAssertEqual(shiftedRel?.offsetMinutes, 15)
    }

    func testShiftPlannedRangePreservesDurationAndClampsSameDay() {
        let start = date(2026, 12, 21, 14, 0)
        let end = date(2026, 12, 21, 15, 30)
        let result = TaskReminderDateSync.shiftPlannedRange(
            start: start,
            end: end,
            from: date(2026, 12, 21),
            to: date(2026, 12, 25),
            calendar: calendar
        )
        XCTAssertEqual(result.start, date(2026, 12, 25, 14, 0))
        XCTAssertEqual(result.end, date(2026, 12, 25, 15, 30))
        XCTAssertTrue(calendar.isDate(result.start, inSameDayAs: result.end))
    }

    func testAnchoredCustomTriggerDateSupportsSameDayAndPreviousDay() {
        let anchor = date(2026, 12, 22, 14, 0)
        let sameDay = TaskReminderDateSync.anchoredCustomTriggerDate(anchorDay: anchor, dayDelta: 0, hour: 10, minute: 30, calendar: calendar)
        let prevDay = TaskReminderDateSync.anchoredCustomTriggerDate(anchorDay: anchor, dayDelta: -1, hour: 20, minute: 0, calendar: calendar)
        XCTAssertEqual(sameDay, date(2026, 12, 22, 10, 30))
        XCTAssertEqual(prevDay, date(2026, 12, 21, 20, 0))
    }

    func testDefaultReminderForStrongReminder() {
        let now = date(2026, 12, 21, 14, 20)

        let exact = TaskReminderDateSync.defaultReminderForStrongReminder(mode: .exactTime, anchorDay: date(2026, 12, 21), now: now, calendar: calendar)
        XCTAssertFalse(exact.isAbsolute)
        XCTAssertEqual(exact.offsetMinutes, 0)

        let range = TaskReminderDateSync.defaultReminderForStrongReminder(mode: .timeRange, anchorDay: date(2026, 12, 21), now: now, calendar: calendar)
        XCTAssertFalse(range.isAbsolute)
        XCTAssertEqual(range.offsetMinutes, 0)

        let allDayFuture = TaskReminderDateSync.defaultReminderForStrongReminder(mode: .allDay, anchorDay: date(2026, 12, 22), now: now, calendar: calendar)
        XCTAssertEqual(allDayFuture.triggerDate, date(2026, 12, 22, 9, 0))

        let allDayTodayAfter9 = TaskReminderDateSync.defaultReminderForStrongReminder(mode: .allDay, anchorDay: date(2026, 12, 21), now: now, calendar: calendar)
        XCTAssertEqual(allDayTodayAfter9.triggerDate, date(2026, 12, 21, 15, 0))
    }
}
