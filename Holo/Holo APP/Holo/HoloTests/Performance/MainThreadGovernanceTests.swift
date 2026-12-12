//
//  MainThreadGovernanceTests.swift
//  HoloTests
//
//  主线程治理（2026-12-06）：交互闸门判定、任务批量排序与逐对排序同序。
//

import XCTest
@testable import Holo

final class MainThreadGovernanceTests: XCTestCase {

    // MARK: 交互闸门判定

    func testIdlePolicyIsBusyWhileTouching() {
        let now = Date()
        XCTAssertFalse(HoloIdlePolicy.isIdle(now: now, lastActivityAt: now.addingTimeInterval(-60), isTouching: true))
    }

    func testIdlePolicyNeedsQuietInterval() {
        let now = Date()
        XCTAssertFalse(HoloIdlePolicy.isIdle(now: now, lastActivityAt: now.addingTimeInterval(-0.2), isTouching: false))
        XCTAssertTrue(HoloIdlePolicy.isIdle(now: now, lastActivityAt: now.addingTimeInterval(-0.7), isTouching: false))
    }

    func testIdlePolicyIdleWhenNeverTouched() {
        XCTAssertTrue(HoloIdlePolicy.isIdle(now: Date(), lastActivityAt: .distantPast, isTouching: false))
    }

    // MARK: 任务批量排序 == 逐对排序

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return c
    }

    private func snapshot(_ index: Int, due: Date?, allDay: Bool, importance: TaskImportance, created: Date) -> TaskRecordSnapshot {
        TaskRecordSnapshot(
            id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!,
            title: "任务\(index)", note: nil,
            importance: importance,
            urgencyMode: .auto, dueDate: due, isAllDay: allDay,
            completed: false, completedAt: nil, createdAt: created, updatedAt: created,
            archived: false, deleted: false, listID: nil, listName: nil,
            listAvailable: false, listIsArchived: false, hasValidPlannedRange: false,
            plannedStart: nil, plannedEnd: nil, priorityRaw: 1, checkItems: [], matterLinks: []
        )
    }

    func testSortedByDefaultOrderMatchesPairwiseDefaultOrder() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 11))!
        var items: [TaskRecordSnapshot] = []
        for i in 0..<40 {
            let due: Date? = i % 5 == 0 ? nil : calendar.date(byAdding: .hour, value: (i * 7) % 90 - 20, to: now)
            let importance: TaskImportance = [.unknown, .p1, .p2, .p3][i % 4]
            let created = calendar.date(byAdding: .minute, value: -i * 13, to: now)!
            items.append(snapshot(i, due: due, allDay: i % 4 == 0, importance: importance, created: created))
        }
        let expected = items.sorted { TaskRecordSnapshot.defaultOrder($0, $1, now: now, calendar: calendar) }
        let actual = items.sortedByDefaultOrder(now: now, calendar: calendar)
        XCTAssertEqual(actual.map(\.id), expected.map(\.id))
    }
}
