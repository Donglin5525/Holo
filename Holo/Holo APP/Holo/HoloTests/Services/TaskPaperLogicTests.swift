//
//  TaskPaperLogicTests.swift
//  HoloTests
//
//  纸感任务（R4 列表 / 时间轴 / 自然语言读取 / 快捷改期）纯逻辑单测。
//

import XCTest
@testable import Holo

final class TaskPaperLogicTests: XCTestCase {

    private var calendar: Calendar!
    /// 固定时钟：2026-11-28 14:20（周六）
    private var now: Date!

    override func setUp() {
        super.setUp()
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "zh_CN")
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        cal.firstWeekday = 2
        calendar = cal
        now = makeDate(2026, 11, 28, 14, 20)
    }

    private func makeDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        let comps = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: y, month: m, day: d, hour: h, minute: min)
        return calendar.date(from: comps)!
    }

    private func makeSnap(
        id: UUID = UUID(),
        title: String = "测试任务",
        dueDate: Date? = nil,
        isAllDay: Bool = true,
        completed: Bool = false,
        completedAt: Date? = nil,
        archived: Bool = false,
        deleted: Bool = false,
        listID: UUID? = nil,
        listName: String? = nil,
        listAvailable: Bool = false,
        plannedStart: Date? = nil,
        plannedEnd: Date? = nil,
        checkItems: [CheckItemSnapshot] = []
    ) -> TaskRecordSnapshot {
        let hasValidRange = plannedStart != nil && plannedEnd != nil && (plannedEnd! > plannedStart!)
        return TaskRecordSnapshot(
            id: id,
            title: title,
            note: nil,
            importance: .unknown,
            urgencyMode: .unknown,
            dueDate: dueDate,
            isAllDay: isAllDay,
            completed: completed,
            completedAt: completedAt,
            createdAt: makeDate(2026, 11, 20, 9, 0),
            updatedAt: makeDate(2026, 11, 20, 9, 0),
            archived: archived,
            deleted: deleted,
            listID: listID,
            listName: listName,
            listAvailable: listAvailable,
            listIsArchived: false,
            hasValidPlannedRange: hasValidRange,
            plannedStart: plannedStart,
            plannedEnd: plannedEnd,
            priorityRaw: 0,
            checkItems: checkItems
        )
    }

    // MARK: - TaskPaperListLogic: Hero

    func testListHeroTodayCases() {
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .today, remaining: 4, overdue: 2, completedToday: 0),
            [.plain("还剩 4 件。其中 "), .emphasis("2 件已经过期"), .plain("，先看它们。")]
        )
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .today, remaining: 3, overdue: 0, completedToday: 0),
            [.plain("还剩 3 件。")]
        )
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .today, remaining: 1, overdue: 0, completedToday: 0),
            [.plain("只有一件事。")]
        )
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .today, remaining: 1, overdue: 1, completedToday: 0),
            [.plain("只有一件事，已经过期了。")]
        )
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .today, remaining: 2, overdue: 2, completedToday: 0),
            [.plain("还剩 2 件，"), .emphasis("都已经过期"), .plain("，先看最久的那件。")]
        )
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .today, remaining: 2, overdue: 1, completedToday: 0),
            [.plain("还剩 2 件。其中 "), .emphasis("1 件已经过期"), .plain("，先看它。")]
        )
        XCTAssertNil(TaskPaperListLogic.hero(kind: .today, remaining: 0, overdue: 0, completedToday: 2))
        XCTAssertNil(TaskPaperListLogic.hero(kind: .today, remaining: 0, overdue: 0, completedToday: 0))
    }

    func testListHeroOtherScopes() {
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .allUncompleted, remaining: 7, overdue: 2, completedToday: 0),
            [.plain("共 7 件未完成。其中 "), .emphasis("2 件已经过期"), .plain("，先看它们。")]
        )
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .allUncompleted, remaining: 0, overdue: 0, completedToday: 3),
            [.plain("手头的事，都放下了。")]
        )
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .overdue, remaining: 3, overdue: 3, completedToday: 0),
            [.plain("共 3 件已经过期。")]
        )
        XCTAssertEqual(
            TaskPaperListLogic.hero(kind: .inbox, remaining: 5, overdue: 0, completedToday: 0),
            [.plain("收件箱是先放着的地方。")]
        )
        XCTAssertNil(TaskPaperListLogic.hero(kind: .inbox, remaining: 0, overdue: 0, completedToday: 0))
    }

    // MARK: - TaskPaperListLogic: Buckets & Urgent

    func testListBucketsAndUrgent() {
        let overdueOld = makeSnap(title: "旧过期", dueDate: makeDate(2026, 11, 26), isAllDay: true)
        let overdueRecent = makeSnap(title: "新过期", dueDate: makeDate(2026, 11, 27), isAllDay: true)
        let allDay = makeSnap(title: "全天", dueDate: makeDate(2026, 11, 28), isAllDay: true)
        let afternoon = makeSnap(title: "下午", dueDate: makeDate(2026, 11, 28, 15, 30), isAllDay: false)
        let evening = makeSnap(title: "晚上", dueDate: makeDate(2026, 11, 28, 18, 0), isAllDay: false)
        let planned = makeSnap(
            title: "计划优先",
            dueDate: makeDate(2026, 11, 28),
            isAllDay: true,
            plannedStart: makeDate(2026, 11, 28, 16, 0),
            plannedEnd: makeDate(2026, 11, 28, 17, 0)
        )

        XCTAssertEqual(TaskPaperListLogic.bucket(for: overdueOld, now: now, calendar: calendar), .overdue)
        XCTAssertEqual(TaskPaperListLogic.bucket(for: allDay, now: now, calendar: calendar), .allDay)
        XCTAssertEqual(TaskPaperListLogic.bucket(for: afternoon, now: now, calendar: calendar), .afternoon)
        XCTAssertEqual(TaskPaperListLogic.bucket(for: evening, now: now, calendar: calendar), .evening)
        XCTAssertEqual(TaskPaperListLogic.bucket(for: planned, now: now, calendar: calendar), .afternoon)

        let urgent = TaskPaperListLogic.urgentTaskID(in: [overdueRecent, afternoon, overdueOld], now: now, calendar: calendar)
        XCTAssertEqual(urgent, overdueOld.id)
        XCTAssertNil(TaskPaperListLogic.urgentTaskID(in: [allDay, afternoon], now: now, calendar: calendar))
    }

    func testTomorrowPreviewMaxTwoAndAllDayLast() {
        let t1 = makeSnap(title: "全天", dueDate: makeDate(2026, 11, 29), isAllDay: true)
        let t2 = makeSnap(title: "十点", dueDate: makeDate(2026, 11, 29, 10, 0), isAllDay: false)
        let t3 = makeSnap(title: "九点", dueDate: makeDate(2026, 11, 29, 9, 0), isAllDay: false)
        let preview = TaskPaperListLogic.tomorrowPreview(from: [t1, t2, t3], now: now, calendar: calendar)
        XCTAssertEqual(preview.map(\.title), ["九点", "十点"])
    }

    // MARK: - TaskPaperRowMeta

    func testRowMetaFormatting() {
        let overdueTwoDays = makeSnap(dueDate: makeDate(2026, 11, 26), isAllDay: true)
        let meta1 = TaskPaperRowMeta.make(for: overdueTwoDays, context: .todayGroup, now: now, calendar: calendar)
        XCTAssertEqual(meta1?.text, "11 月 26 日 · 过期 2 天")
        XCTAssertEqual(meta1?.isOverdue, true)

        let todayTimedWithList = makeSnap(
            dueDate: makeDate(2026, 11, 28, 15, 30),
            isAllDay: false,
            listID: UUID(),
            listName: "工作",
            listAvailable: true,
            checkItems: [
                CheckItemSnapshot(id: UUID(), title: "a", isChecked: true, order: 0),
                CheckItemSnapshot(id: UUID(), title: "b", isChecked: false, order: 1),
                CheckItemSnapshot(id: UUID(), title: "c", isChecked: false, order: 2)
            ]
        )
        let meta2 = TaskPaperRowMeta.make(for: todayTimedWithList, context: .todayGroup, now: now, calendar: calendar)
        XCTAssertEqual(meta2?.text, "15:30 · 工作 · 1/3 步")
        XCTAssertEqual(meta2?.timeText, "15:30")
        XCTAssertEqual(meta2?.listName, "工作")
        XCTAssertEqual(meta2?.stepsText, "1/3 步")
        XCTAssertEqual(meta2?.isOverdue, false)

        let singleAllDay = makeSnap(dueDate: makeDate(2026, 11, 28), isAllDay: true)
        let meta3 = TaskPaperRowMeta.make(for: singleAllDay, context: .todayGroup, compactSingle: true, now: now, calendar: calendar)
        XCTAssertEqual(meta3?.text, "今天")
        XCTAssertEqual(meta3?.isOverdue, false)

        let justDone = TaskPaperRowMeta.make(for: todayTimedWithList, context: .todayGroup, isJustCompleted: true, now: now, calendar: calendar)
        XCTAssertEqual(justDone?.text, "刚刚完成")
        XCTAssertEqual(justDone?.isOverdue, false)

        let longList = makeSnap(
            dueDate: nil,
            listID: UUID(),
            listName: "超级无敌长的一个清单名称测试",
            listAvailable: true
        )
        let metaLong = TaskPaperRowMeta.make(for: longList, context: .general, now: now, calendar: calendar)
        XCTAssertEqual(metaLong?.text, "超级无敌长的一个清单名称测试")
        XCTAssertEqual(metaLong?.listName, "超级无敌长的一个清单名称测试")
    }

    // MARK: - TaskPaperTimelineLogic

    func testTimelinePrototypeB1AndB2() {
        let b1 = TaskPaperTimelineBlock(id: UUID(), title: "晨会", start: makeDate(2026, 11, 28, 9, 30), end: makeDate(2026, 11, 28, 10, 0), isCompleted: false)
        let b2 = TaskPaperTimelineBlock(id: UUID(), title: "写方案", start: makeDate(2026, 11, 28, 10, 30), end: makeDate(2026, 11, 28, 11, 30), isCompleted: false)
        let b3 = TaskPaperTimelineBlock(id: UUID(), title: "和老王过一下方案", start: makeDate(2026, 11, 28, 14, 0), end: makeDate(2026, 11, 28, 15, 0), isCompleted: false)
        let b4 = TaskPaperTimelineBlock(id: UUID(), title: "提交周报", start: makeDate(2026, 11, 28, 15, 30), end: makeDate(2026, 11, 28, 16, 30), isCompleted: false)

        let heroB1 = TaskPaperTimelineLogic.hero(blocks: [b1, b2, b3, b4], now: now, calendar: calendar)
        XCTAssertEqual(heroB1, [.plain("正在进行：「和老王过一下方案」，到 15:00。")])
        XCTAssertEqual(TaskPaperTimelineLogic.nextBlockID(blocks: [b1, b2, b3, b4], now: now), b4.id)

        let gapsB1 = TaskPaperTimelineLogic.gaps(blocks: [b1, b2, b3, b4], day: now, isToday: true, unplannedCount: 3, now: now, calendar: calendar)
        XCTAssertEqual(gapsB1.count, 2)
        XCTAssertEqual(gapsB1[0].text, "空档 2 小时 30 分")
        XCTAssertTrue(gapsB1[0].isPast)
        XCTAssertEqual(gapsB1[1].text, "晚上都空着")
        XCTAssertFalse(gapsB1[1].isPast)

        // B2: 只有 1 件（15:00-16:00）
        let only = TaskPaperTimelineBlock(id: UUID(), title: "交水电费", start: makeDate(2026, 11, 28, 15, 0), end: makeDate(2026, 11, 28, 16, 0), isCompleted: false)
        let heroB2 = TaskPaperTimelineLogic.hero(blocks: [only], now: now, calendar: calendar)
        XCTAssertEqual(heroB2, [.plain("今天很空，只有 15:00 一件事。")])
        let gapsB2 = TaskPaperTimelineLogic.gaps(blocks: [only], day: now, isToday: true, unplannedCount: 0, now: now, calendar: calendar)
        XCTAssertEqual(gapsB2.map(\.text), ["这一天还很安静", "之后也是"])
    }

    // MARK: - TaskInputReader

    func testTaskInputReaderNaturalLanguage() {
        let r1 = TaskInputReader.read("明天下午三点，和老王过一下方案", now: now, calendar: calendar)
        XCTAssertEqual(r1.span, 0..<6)
        XCTAssertTrue(r1.hasClock)
        XCTAssertEqual(r1.strippedTitle, "和老王过一下方案")
        XCTAssertNotNil(r1.date)

        let r2 = TaskInputReader.read("买牛奶", now: now, calendar: calendar)
        XCTAssertNil(r2.span)
        XCTAssertNil(r2.date)
        XCTAssertEqual(r2.strippedTitle, "买牛奶")

        // 单独时段词不命中
        let r3 = TaskInputReader.read("下午去开会", now: now, calendar: calendar)
        XCTAssertNil(r3.span)
        XCTAssertNil(r3.date)

        // 只有时间词时不剥离为空
        let r4 = TaskInputReader.read("明天", now: now, calendar: calendar)
        XCTAssertEqual(r4.span, 0..<2)
        XCTAssertEqual(r4.strippedTitle, "明天")

        // 3号楼不是日期
        let r5 = TaskInputReader.read("在3号楼开会", now: now, calendar: calendar)
        XCTAssertNil(r5.span)
    }

    // MARK: - TaskQuickPostpone

    func testTaskQuickPostponeTomorrow() {
        let t1 = TaskQuickPostpone.tomorrow(dueDate: nil, isAllDay: true, now: now, calendar: calendar)
        XCTAssertTrue(t1.isAllDay)
        XCTAssertEqual(t1.dueDate, makeDate(2026, 11, 29, 0, 0))

        let t2 = TaskQuickPostpone.tomorrow(dueDate: makeDate(2026, 11, 27, 15, 30), isAllDay: false, now: now, calendar: calendar)
        XCTAssertFalse(t2.isAllDay)
        XCTAssertEqual(t2.dueDate, makeDate(2026, 11, 29, 15, 30))

        XCTAssertTrue(TaskQuickPostpone.isAlreadyTomorrow(dueDate: makeDate(2026, 11, 29, 10, 0), now: now, calendar: calendar))
        XCTAssertFalse(TaskQuickPostpone.isAlreadyTomorrow(dueDate: makeDate(2026, 11, 28, 10, 0), now: now, calendar: calendar))
    }
}
