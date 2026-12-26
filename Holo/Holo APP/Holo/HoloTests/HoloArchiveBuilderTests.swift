//
//  HoloArchiveBuilderTests.swift
//  HoloTests
//
//  「我的积累 · 案头书案」纯本地聚合逻辑单元测试：
//  覆盖跨年分卷、按月装订、四模块统计、话题排序、停顿与回归、未来日期过滤。
//

import XCTest
@testable import Holo

final class HoloArchiveBuilderTests: XCTestCase {
    private var calendar: Calendar!

    override func setUp() {
        super.setUp()
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func testEmptyInputProducesEmptySnapshot() {
        let input = HoloArchiveRawInput(
            transactionDates: [],
            thoughts: [],
            habitCheckInDays: [],
            completedTaskDates: []
        )
        let snap = HoloArchiveBuilder.build(input: input, now: day(2026, 10, 25), calendar: calendar)
        XCTAssertEqual(snap.lifetimeDays, 0)
        XCTAssertEqual(snap.lifetimeTotalRecords, 0)
        XCTAssertTrue(snap.years.isEmpty)
        XCTAssertNil(snap.firstRecordDate)
    }

    func testMultiYearAggregationTopicsAndPauses() {
        let now = day(2026, 10, 25)
        let input = HoloArchiveRawInput(
            transactionDates: [
                day(2025, 11, 1),
                day(2025, 11, 1), // 同一天两笔账只算 1 个记录日
                day(2026, 10, 10),
                day(2026, 10, 20),
                day(2026, 12, 31) // 未来日期应被过滤
            ],
            thoughts: [
                HoloArchiveRawThought(
                    date: day(2025, 11, 2),
                    wordCount: 240,
                    excerpt: "十一月的长复盘",
                    topicNames: ["产品思考", "阅读"]
                ),
                HoloArchiveRawThought(
                    date: day(2026, 10, 10),
                    wordCount: 160,
                    excerpt: "十月十日的灵感记录",
                    topicNames: ["产品思考"]
                )
            ],
            habitCheckInDays: [
                day(2026, 10, 10),
                day(2026, 10, 11)
            ],
            completedTaskDates: [
                day(2026, 10, 20)
            ]
        )

        let snap = HoloArchiveBuilder.build(input: input, now: now, calendar: calendar)

        // 去重后记录日：2025-11-01, 2025-11-02, 2026-10-10, 2026-10-11, 2026-10-20 => 共 5 天
        XCTAssertEqual(snap.lifetimeDays, 5)
        XCTAssertEqual(snap.years.map(\.year), [2025, 2026])
        XCTAssertEqual(snap.lifetimeTransactionCount, 4) // 未来日期 2026-12-31 已排除
        XCTAssertEqual(snap.lifetimeThoughtCount, 2)
        XCTAssertEqual(snap.lifetimeHabitDays, 2)
        XCTAssertEqual(snap.lifetimeTaskCount, 1)

        // 话题统计：产品思考=2，阅读=1
        XCTAssertEqual(snap.lifetimeTopics.first?.name, "产品思考")
        XCTAssertEqual(snap.lifetimeTopics.first?.count, 2)

        // 2026 年内：10-11 到 10-20 间隔 8 天 => 停顿 1 次、最长间隔 8 天
        let y2026 = try! XCTUnwrap(snap.yearVolume(2026))
        XCTAssertEqual(y2026.recordedDays, 3)
        XCTAssertEqual(y2026.months.count, 1)
        XCTAssertEqual(y2026.months.first?.month, 10)
        XCTAssertEqual(y2026.pauseCount, 1)
        XCTAssertEqual(y2026.longestGapDays, 8)
        XCTAssertFalse(y2026.months.first?.highlights.isEmpty ?? true)
    }
}
