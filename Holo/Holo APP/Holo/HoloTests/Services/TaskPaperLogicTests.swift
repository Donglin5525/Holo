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

    // MARK: - P0 固定样本与回归验收（T03 / T04 / T05 / T10）

    private func makeBenchmarkDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, _ s: Int = 0) -> Date {
        let comps = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: y, month: m, day: d, hour: h, minute: min, second: s
        )
        return calendar.date(from: comps)!
    }

    func testP0FixedSampleBenchmarkCountsAndOrder() {
        let refNow = makeBenchmarkDate(2026, 12, 31, 10, 0, 0)
        let workID = UUID()
        let lifeID = UUID()
        let orphanListID = UUID()
        let activeLists = [
            TaskPaperListLogic.ListDescriptor(id: workID, name: "工作", colorHex: nil),
            TaskPaperListLogic.ListDescriptor(id: lifeID, name: "生活", colorHex: nil)
        ]

        let a = makeSnap(title: "缴停车费", dueDate: makeBenchmarkDate(2026, 12, 29), isAllDay: true, listID: lifeID, listName: "生活", listAvailable: true)
        let b = makeSnap(title: "回复邮件", dueDate: makeBenchmarkDate(2026, 12, 31, 9, 30), isAllDay: false, listID: workID, listName: "工作", listAvailable: true)
        let c = makeSnap(title: "取花", dueDate: makeBenchmarkDate(2026, 12, 31, 18, 30), isAllDay: false, listID: lifeID, listName: "生活", listAvailable: true)
        let d = makeSnap(title: "买牛奶", dueDate: nil, isAllDay: true)
        let e = makeSnap(title: "交提纲", dueDate: makeBenchmarkDate(2026, 12, 31), isAllDay: true, listID: workID, listName: "工作", listAvailable: true)
        let f = makeSnap(title: "还书", dueDate: makeBenchmarkDate(2027, 1, 1), isAllDay: true)
        let g = makeSnap(
            title: "整理相册",
            dueDate: nil,
            isAllDay: true,
            listID: orphanListID,
            listName: nil,
            listAvailable: false,
            plannedStart: makeBenchmarkDate(2026, 12, 31, 8, 0),
            plannedEnd: makeBenchmarkDate(2026, 12, 31, 9, 0)
        )
        let h = makeSnap(title: "预约洗牙", dueDate: makeBenchmarkDate(2026, 12, 30), isAllDay: true, completed: true, completedAt: makeBenchmarkDate(2026, 12, 31, 8, 30), listID: workID, listName: "工作", listAvailable: true)
        let j = makeSnap(title: "旧计划", dueDate: makeBenchmarkDate(2026, 12, 30), isAllDay: true, archived: true, listID: lifeID, listName: "生活", listAvailable: true)
        let k = makeSnap(title: "旧备忘", dueDate: makeBenchmarkDate(2026, 12, 30), isAllDay: true, deleted: true)

        let all = [a, b, c, d, e, f, g, h, j, k]

        // 1. 全部未完成 = 7，过期 A, B 共 2，常规组顺序：收件箱(D,F) -> 工作(E) -> 生活(C) -> 未归属清单(G)
        let allActive = TaskExperienceScope.allUncompleted.activeMembers(from: all, now: refNow, calendar: calendar)
        let allPartition = TaskPaperListLogic.partitionOverdue(displayMembers: allActive, completingIDs: [], now: refNow, calendar: calendar)
        XCTAssertEqual(allPartition.totalActiveCount, 7)
        XCTAssertEqual(allPartition.overdueDisplayMembers.map(\.title), ["缴停车费", "回复邮件"])
        XCTAssertEqual(allPartition.overdueActiveCount, 2)
        XCTAssertEqual(allPartition.regularActiveCount, 5)

        let allSections = TaskPaperListLogic.regularListSections(
            scope: .allUncompleted,
            regularMembers: allPartition.regularDisplayMembers,
            completingIDs: [],
            activeLists: activeLists,
            hasOverdueSection: true,
            now: refNow,
            calendar: calendar
        )
        XCTAssertEqual(allSections.map(\.title), ["收件箱", "工作", "生活", "未归属清单"])
        XCTAssertEqual(Set(allSections[0].members.map(\.title)), Set(["买牛奶", "还书"]))
        XCTAssertEqual(allSections[1].members.map(\.title), ["交提纲"])
        XCTAssertEqual(allSections[2].members.map(\.title), ["取花"])
        XCTAssertEqual(allSections[3].members.map(\.title), ["整理相册"])
        XCTAssertEqual(allSections.reduce(0) { $0 + $1.activeCount } + allPartition.overdueActiveCount, 7)

        // 2. 工作范围：B、E，过期 1
        let workActive = TaskExperienceScope.list(workID).activeMembers(from: all, now: refNow, calendar: calendar)
        let workPartition = TaskPaperListLogic.partitionOverdue(displayMembers: workActive, completingIDs: [], now: refNow, calendar: calendar)
        XCTAssertEqual(workPartition.totalActiveCount, 2)
        XCTAssertEqual(workPartition.overdueDisplayMembers.map(\.title), ["回复邮件"])
        XCTAssertEqual(workPartition.regularDisplayMembers.map(\.title), ["交提纲"])

        // 3. 今天列表（并入全部逾期并去重）：A, B, C, E 共 4，B 只出现一次；原今天到期 = 3
        let todayRaw = TaskExperienceScope.todayDue.activeMembers(from: all, now: refNow, calendar: calendar)
        XCTAssertEqual(Set(todayRaw.map(\.title)), Set(["回复邮件", "取花", "交提纲"]))
        let overdueAll = TaskPaperListLogic.overdueAll(from: all, now: refNow, calendar: calendar)
        let todayMerged = todayRaw + overdueAll
        let todayPartition = TaskPaperListLogic.partitionOverdue(displayMembers: todayMerged, completingIDs: [], now: refNow, calendar: calendar)
        XCTAssertEqual(todayPartition.totalActiveCount, 4)
        XCTAssertEqual(todayPartition.overdueDisplayMembers.map(\.title), ["缴停车费", "回复邮件"])
        XCTAssertEqual(Set(todayPartition.regularDisplayMembers.map(\.title)), Set(["取花", "交提纲"]))

        // 4. 明天预览仅 F；今日已完成仅 H
        XCTAssertEqual(TaskPaperListLogic.tomorrowPreview(from: all, now: refNow, calendar: calendar).map(\.title), ["还书"])
        XCTAssertEqual(TaskPaperListLogic.completedToday(from: all, scope: .todayDue, now: refNow, calendar: calendar).map(\.title), ["预约洗牙"])
    }

    func testP0OverdueBoundaryExactSecondAndAllDay() {
        let b = makeSnap(title: "回复邮件", dueDate: makeBenchmarkDate(2026, 12, 31, 9, 30, 0), isAllDay: false)
        let e = makeSnap(title: "交提纲", dueDate: makeBenchmarkDate(2026, 12, 31), isAllDay: true)
        let g = makeSnap(
            title: "整理相册",
            dueDate: nil,
            isAllDay: true,
            plannedStart: makeBenchmarkDate(2026, 12, 31, 8, 0),
            plannedEnd: makeBenchmarkDate(2026, 12, 31, 9, 0)
        )

        // 恰好 09:30:00 不算过期
        XCTAssertFalse(b.isOverdue(asOf: makeBenchmarkDate(2026, 12, 31, 9, 30, 0), calendar: calendar))
        // 09:30:01 算过期
        XCTAssertTrue(b.isOverdue(asOf: makeBenchmarkDate(2026, 12, 31, 9, 30, 1), calendar: calendar))
        // 全天任务当天中午不算过期，翌日零点算过期
        XCTAssertFalse(e.isOverdue(asOf: makeBenchmarkDate(2026, 12, 31, 12, 0, 0), calendar: calendar))
        XCTAssertTrue(e.isOverdue(asOf: makeBenchmarkDate(2027, 1, 1, 0, 0, 0), calendar: calendar))
        // 无截止仅计划时段不算过期
        XCTAssertFalse(g.isOverdue(asOf: makeBenchmarkDate(2026, 12, 31, 10, 0, 0), calendar: calendar))
    }

    func testP0CompletionInFlightKeepsRowAndDeductsCount() {
        let refNow = makeBenchmarkDate(2026, 12, 31, 10, 0, 0)
        let a = makeSnap(title: "缴停车费", dueDate: makeBenchmarkDate(2026, 12, 29), isAllDay: true)
        let b = makeSnap(title: "回复邮件", dueDate: makeBenchmarkDate(2026, 12, 31, 9, 30), isAllDay: false)

        let p0 = TaskPaperListLogic.partitionOverdue(displayMembers: [a, b], completingIDs: [], now: refNow, calendar: calendar)
        XCTAssertEqual(p0.overdueActiveCount, 2)
        XCTAssertEqual(p0.overdueDisplayMembers.count, 2)

        // 勾选 A：计数 2→1，行保留在原位过渡
        let p1 = TaskPaperListLogic.partitionOverdue(displayMembers: [a, b], completingIDs: [a.id], now: refNow, calendar: calendar)
        XCTAssertEqual(p1.overdueActiveCount, 1)
        XCTAssertEqual(p1.overdueDisplayMembers.count, 2)

        // 连续勾选 A 和 B：计数 2→0，不负数，两行仍在原位保留撤销过渡
        let p2 = TaskPaperListLogic.partitionOverdue(displayMembers: [a, b], completingIDs: [a.id, b.id], now: refNow, calendar: calendar)
        XCTAssertEqual(p2.overdueActiveCount, 0)
        XCTAssertEqual(p2.overdueDisplayMembers.count, 2)
    }

    func testP0OverdueFoldTrackerBehavior() {
        var tracker = TaskPaperOverdueFoldTracker()
        let day1 = makeBenchmarkDate(2026, 12, 31, 10, 0, 0)
        let day2 = makeBenchmarkDate(2027, 1, 1, 9, 0, 0)
        let idA = UUID()
        let idB = UUID()
        let idC = UUID()

        // 首次出现默认展开
        tracker.sync(scope: .allUncompleted, overdueIDs: [idA, idB], now: day1, calendar: calendar)
        XCTAssertFalse(tracker.isCollapsed(for: .allUncompleted))

        // 手动折叠后记忆
        tracker.toggle(scope: .allUncompleted)
        XCTAssertTrue(tracker.isCollapsed(for: .allUncompleted))

        // 已有条目减少不打扰折叠态
        tracker.sync(scope: .allUncompleted, overdueIDs: [idA], now: day1, calendar: calendar)
        XCTAssertTrue(tracker.isCollapsed(for: .allUncompleted))

        // 新增过期 ID 自动展开
        tracker.sync(scope: .allUncompleted, overdueIDs: [idA, idC], now: day1, calendar: calendar)
        XCTAssertFalse(tracker.isCollapsed(for: .allUncompleted))

        // 再折叠，跨业务日自动展开
        tracker.toggle(scope: .allUncompleted)
        XCTAssertTrue(tracker.isCollapsed(for: .allUncompleted))
        tracker.sync(scope: .allUncompleted, overdueIDs: [idA, idC], now: day2, calendar: calendar)
        XCTAssertFalse(tracker.isCollapsed(for: .allUncompleted))

        // 清空后下次出现默认展开
        tracker.toggle(scope: .allUncompleted)
        tracker.sync(scope: .allUncompleted, overdueIDs: [], now: day2, calendar: calendar)
        tracker.sync(scope: .allUncompleted, overdueIDs: [idA], now: day2, calendar: calendar)
        XCTAssertFalse(tracker.isCollapsed(for: .allUncompleted))
    }

    func testP0OverdueRowMetaShowsListAndSteps() {
        let overdueWithList = makeSnap(
            dueDate: makeDate(2026, 11, 26),
            isAllDay: true,
            listID: UUID(),
            listName: "生活",
            listAvailable: true,
            checkItems: [
                CheckItemSnapshot(id: UUID(), title: "步1", isChecked: false, order: 0)
            ]
        )
        let meta = TaskPaperRowMeta.make(for: overdueWithList, context: .general, now: now, calendar: calendar)
        XCTAssertEqual(meta?.isOverdue, true)
        XCTAssertEqual(meta?.listName, "生活")
        XCTAssertEqual(meta?.stepsText, "0/1 步")
    }

    func testP0AIContentEditOnlyTitleDoesNotOverwritePriority() {
        let prefill = TaskContentEditSheet.Prefill(
            title: "寄快递",
            description: "",
            subtasks: [],
            priorityRaw: "",
            repeatEnabled: false,
            repeatType: .daily,
            repeatInterval: 1,
            repeatWeekdays: [],
            repeatMonthDay: 1
        )
        let patch = TaskContentEditSheet.makeDiffPatch(
            prefill: prefill,
            title: "明天寄顺丰快递",
            detailText: "",
            subtasks: [],
            userTouchedSubtasks: false,
            priority: .medium,
            userTouchedPriority: false,
            repeatEnabled: false,
            repeatType: .daily,
            repeatInterval: 1,
            repeatWeekdays: [],
            repeatMonthDay: 1,
            userTouchedRepeat: false
        )
        XCTAssertEqual(patch["title"], "明天寄顺丰快递")
        XCTAssertNil(patch["priority"])
        XCTAssertNil(patch["repeatEnabled"])
        XCTAssertNil(patch[TaskPendingDefaults.userSubtasksKey])
    }
}
