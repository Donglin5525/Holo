//
//  RepeatOccurrenceProjectionTests.swift
//  HoloTests
//
//  重复任务「未来期」投影（RepeatOccurrenceProjection）纯规则：
//  每天 / 每周 / 每月（固定日、第 N 个周 X、旧数据）/ 工作日 / 每年、结束条件（次数、指定日期）、
//  区间边界、8 周与步数上限、与真实那一期去重、计划时段平移；并与 RepeatRule.nextDueDate 逐规则对拍。
//  固定样例时钟：2026-12-25（周五）10:00 Asia/Shanghai。
//

import XCTest
import CoreData
@testable import Holo

final class RepeatOccurrenceProjectionTests: XCTestCase {

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }

    private var now: Date { makeDate(2026, 12, 25, 10) }

    private func makeDate(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm))!
    }

    private func window(_ start: Date, _ end: Date) -> DateInterval {
        DateInterval(start: calendar.startOfDay(for: start), end: calendar.startOfDay(for: end))
    }

    /// 按序号生成固定任务编号（序号放在最后两个字节）。
    /// 不手写 36 位字符串：写错一位时 UUID(uuidString:) 返回 nil，强解包会崩掉整个测试进程，
    /// 同批用例的结果跟着一起丢（2026-12-25 实踩：2 个被连带判失败、1 个从执行清单消失）
    private func taskID(_ number: Int) -> UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(number >> 8), UInt8(number & 0xFF)))
    }

    private func snap(
        _ id: UUID,
        due: Date?,
        isAllDay: Bool = false,
        spec: RepeatRuleSpec?,
        plannedStart: Date? = nil,
        plannedEnd: Date? = nil,
        completed: Bool = false,
        deleted: Bool = false,
        archived: Bool = false
    ) -> TaskRecordSnapshot {
        let validPlanned: Bool = {
            guard let plannedStart, let plannedEnd else { return false }
            return TodoTask.isValidPlannedRange(plannedStart, plannedEnd, calendar: calendar)
        }()
        return TaskRecordSnapshot(
            id: id,
            title: "任务\(Int(id.uuid.15))",
            note: nil,
            importance: .p1,
            urgencyMode: .auto,
            dueDate: due,
            isAllDay: isAllDay,
            completed: completed,
            completedAt: nil,
            createdAt: makeDate(2026, 12, 1),
            updatedAt: makeDate(2026, 12, 1),
            archived: archived,
            deleted: deleted,
            listID: nil,
            listName: nil,
            listAvailable: false,
            listIsArchived: false,
            hasValidPlannedRange: validPlanned,
            plannedStart: plannedStart,
            plannedEnd: plannedEnd,
            priorityRaw: 1,
            checkItems: [],
            matterLinks: [],
            repeatShortSummary: spec == nil ? nil : "每周",
            plannedRangeText: nil,
            repeatRuleSpec: spec,
            repeatDescription: spec == nil ? nil : "每周"
        )
    }

    private func project(
        _ task: TaskRecordSnapshot,
        window: DateInterval? = nil,
        now: Date? = nil
    ) -> [RepeatOccurrence] {
        RepeatOccurrenceProjector.futureOccurrences(of: task, window: window, now: now ?? self.now, calendar: calendar)
    }

    private func days(_ occurrences: [RepeatOccurrence]) -> [Int] {
        occurrences.map { calendar.component(.day, from: $0.dueDate) }
    }

    // MARK: - 每天

    func test_每天_从当前期次日起逐日推进_不含当前期() {
        let task = snap(taskID(1), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1))
        let result = project(task, window: window(makeDate(2026, 12, 26), makeDate(2026, 12, 30)))
        XCTAssertEqual(days(result), [26, 27, 28, 29])
        XCTAssertEqual(result.map(\.dueDate), [26, 27, 28, 29].map { makeDate(2026, 12, $0, 9) })
    }

    func test_每天_保留钟点与全天标记() {
        let timed = snap(taskID(2), due: makeDate(2026, 12, 25, 18, 30), spec: RepeatRuleSpec(type: .daily, interval: 1))
        XCTAssertEqual(project(timed, window: window(makeDate(2026, 12, 26), makeDate(2026, 12, 27))).first?.dueDate, makeDate(2026, 12, 26, 18, 30))
        XCTAssertFalse(project(timed).first!.isAllDay)

        let allDay = snap(taskID(3), due: makeDate(2026, 12, 25), isAllDay: true, spec: RepeatRuleSpec(type: .daily, interval: 1))
        let allDayResult = project(allDay, window: window(makeDate(2026, 12, 26), makeDate(2026, 12, 28)))
        XCTAssertEqual(allDayResult.map(\.dueDate), [makeDate(2026, 12, 26), makeDate(2026, 12, 27)])
        XCTAssertTrue(allDayResult.allSatisfy(\.isAllDay))
    }

    func test_每隔N天与每隔N周() {
        let every2Days = snap(taskID(4), due: makeDate(2026, 12, 25), spec: RepeatRuleSpec(type: .daily, interval: 2))
        XCTAssertEqual(days(project(every2Days, window: window(makeDate(2026, 12, 26), makeDate(2027, 1, 1)))), [27, 29, 31])

        let weekly = snap(taskID(5), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .weekly, interval: 1))
        XCTAssertEqual(project(weekly).map(\.dueDate), [1, 8, 15, 22, 29].map { makeDate(2027, 1, $0, 9) } + [5, 12].map { makeDate(2027, 2, $0, 9) })

        let biweekly = snap(taskID(6), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .weekly, interval: 2))
        XCTAssertEqual(project(biweekly).map(\.dueDate), [makeDate(2027, 1, 8, 9), makeDate(2027, 1, 22, 9), makeDate(2027, 2, 5, 9)])
    }

    // MARK: - 工作日（自定义星期）

    func test_工作日_跳过周末() {
        let workdays = Weekday.allCases.filter(\.isWeekday)
        let task = snap(taskID(7), due: makeDate(2026, 12, 25, 18), spec: RepeatRuleSpec(type: .custom, interval: 1, weekdays: workdays))
        // 12-25 是周五：下周一 28 日起，跨元旦假期不做特殊处理（规则里没有节假日概念）；
        // 窗口上界取 1 月 5 日之前——1 月 5 日（周二）还有一期，不在本窗口内
        XCTAssertEqual(project(task, window: window(makeDate(2026, 12, 26), makeDate(2027, 1, 5))).map(\.dueDate), [
            makeDate(2026, 12, 28, 18), makeDate(2026, 12, 29, 18), makeDate(2026, 12, 30, 18),
            makeDate(2026, 12, 31, 18), makeDate(2027, 1, 1, 18), makeDate(2027, 1, 4, 18)
        ])
    }

    func test_自定义星期组合_只落选中的星期() {
        let task = snap(taskID(8), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .custom, interval: 1, weekdays: [.monday, .wednesday]))
        XCTAssertEqual(project(task, window: window(makeDate(2026, 12, 26), makeDate(2027, 1, 1))).map(\.dueDate), [
            makeDate(2026, 12, 28, 9), makeDate(2026, 12, 30, 9)
        ])
    }

    // MARK: - 每月

    func test_每月固定日_当月该日未过落当月_否则顺延_保留钟点() {
        let rule = RepeatRuleSpec(type: .monthly, interval: 1, monthDay: 15)
        let anchorLate = snap(taskID(9), due: makeDate(2027, 1, 20, 18), spec: rule)
        XCTAssertEqual(project(anchorLate, now: makeDate(2027, 1, 20)).map(\.dueDate), [
            makeDate(2027, 2, 15, 18), makeDate(2027, 3, 15, 18)
        ])

        let anchorEarly = snap(taskID(10), due: makeDate(2027, 1, 10, 18), spec: rule)
        XCTAssertEqual(project(anchorEarly, now: makeDate(2027, 1, 10)).map(\.dueDate), [
            makeDate(2027, 1, 15, 18), makeDate(2027, 2, 15, 18)
        ])
    }

    func test_每月固定日_小月钳到月末() {
        let task = snap(taskID(11), due: makeDate(2027, 1, 15, 9), spec: RepeatRuleSpec(type: .monthly, interval: 1, monthDay: 31))
        XCTAssertEqual(project(task, now: makeDate(2027, 1, 15)).map(\.dueDate), [
            makeDate(2027, 1, 31, 9), makeDate(2027, 2, 28, 9)
        ])
    }

    func test_每月第N个周X() {
        let task = snap(taskID(12), due: makeDate(2027, 1, 1, 10), spec: RepeatRuleSpec(type: .monthly, interval: 1, monthWeekOrdinal: 2, monthWeekday: .monday))
        // 下一期落在下个月：2027 年 2 月第二个周一是 8 日；3 月 8 日已在 8 周之外
        XCTAssertEqual(project(task, now: makeDate(2027, 1, 1)).map(\.dueDate), [makeDate(2027, 2, 8, 10)])
    }

    func test_每月无固定日的旧数据_按加一个月() {
        let task = snap(taskID(13), due: makeDate(2027, 1, 31, 9), spec: RepeatRuleSpec(type: .monthly, interval: 1))
        XCTAssertEqual(project(task, now: makeDate(2027, 1, 31)).map(\.dueDate), [makeDate(2027, 2, 28, 9)])
    }

    // MARK: - 每年

    func test_每年_推进一年() {
        let spec = RepeatRuleSpec(type: .yearly, interval: 1)
        XCTAssertEqual(RepeatOccurrenceProjector.nextRawDate(after: makeDate(2026, 12, 25, 9), spec: spec, calendar: calendar), makeDate(2027, 12, 25, 9))
        // 默认 8 周窗口内通常遇不到下一期：不画
        let task = snap(taskID(14), due: makeDate(2026, 12, 25, 9), spec: spec)
        XCTAssertTrue(project(task).isEmpty)
    }

    // MARK: - 结束条件

    func test_结束条件_按次数_剩余期数减一() {
        let task = snap(taskID(15), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1, untilCount: 3))
        XCTAssertEqual(days(project(task)), [26, 27], "还剩 3 期（含当前期）→ 之后还有 2 期")

        let last = snap(taskID(16), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1, untilCount: 1))
        XCTAssertTrue(project(last).isEmpty, "只剩当前期这一期")

        let endless = snap(taskID(17), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1, untilCount: 0))
        XCTAssertEqual(project(endless).count, 55, "不按次数结束：只受 8 周上限约束（今天这一期是真实记录，不重复画）")
    }

    func test_结束条件_按次数_逾期跳过的期数不消耗次数() {
        let task = snap(taskID(18), due: makeDate(2026, 12, 20, 9), spec: RepeatRuleSpec(type: .daily, interval: 1, untilCount: 3))
        XCTAssertEqual(days(project(task)), [25, 26], "今天之前的 21–24 日不会再生成的期数不吃次数；之后仍是 2 期")
    }

    func test_结束条件_指定日期_当天算在内() {
        let task = snap(taskID(19), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1, untilDate: makeDate(2026, 12, 28, 9, 30)))
        XCTAssertEqual(days(project(task)), [26, 27, 28], "结束日带时分也按日历日比：当天 09:00 的这一期仍算")
    }

    func test_结束条件_指定日期_之后不再有() {
        let task = snap(taskID(20), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1, untilDate: makeDate(2026, 12, 27)))
        XCTAssertEqual(days(project(task)), [26, 27])
    }

    // MARK: - 区间边界

    func test_区间边界_闭开区间() {
        let task = snap(taskID(21), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1))
        XCTAssertEqual(days(project(task, window: window(makeDate(2026, 12, 27), makeDate(2026, 12, 29)))), [27, 28])
    }

    func test_区间边界_区间在八周之外或今天之前_都不画() {
        let task = snap(taskID(22), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1))
        XCTAssertTrue(project(task, window: window(makeDate(2027, 2, 20), makeDate(2027, 3, 1))).isEmpty, "8 周（56 天）之后不投影")
        XCTAssertTrue(project(task, window: window(makeDate(2026, 12, 1), makeDate(2026, 12, 25))).isEmpty, "今天之前的日期不投影")
    }

    // MARK: - 只画今天起

    func test_只画今天起_逾期多期不回填() {
        let task = snap(taskID(23), due: makeDate(2026, 12, 20, 9), spec: RepeatRuleSpec(type: .daily, interval: 1))
        let result = project(task, window: window(makeDate(2026, 12, 26), makeDate(2027, 1, 1)))
        XCTAssertEqual(days(result), [26, 27, 28, 29, 30, 31], "落在 21–24 日的期数已被真实生成逻辑跳过，不画")
    }

    // MARK: - 上限

    func test_八周上限_从今天起算() {
        let task = snap(taskID(24), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1))
        let result = project(task)
        XCTAssertEqual(result.count, 55)
        XCTAssertEqual(result.first?.dueDate, makeDate(2026, 12, 26, 9))
        XCTAssertEqual(result.last?.dueDate, makeDate(2027, 2, 18, 9), "上界是今天 + 56 天（不含）")
    }

    func test_上限_单任务期数不超过上限() {
        let task = snap(taskID(25), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1))
        XCTAssertLessThanOrEqual(project(task).count, RepeatOccurrenceProjector.maxOccurrencesPerTask)
    }

    func test_上限_规则异常不会空转() {
        // 自定义却没选任何星期几：推不动，直接没有未来期
        let broken = snap(taskID(26), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .custom, interval: 1, weekdays: []))
        XCTAssertTrue(project(broken).isEmpty)

        // 当前期逾期 5 年的每日重复：跨到今天要 1800+ 步，超过步数上限就停，不空转也不假画
        let ancient = snap(taskID(27), due: makeDate(2021, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1))
        let started = Date()
        XCTAssertTrue(project(ancient).isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "步数上限必须生效")
    }

    // MARK: - 不该有未来期的任务

    func test_非重复_已完成_已删除_已归档_无截止_都没有未来期() {
        let spec = RepeatRuleSpec(type: .daily, interval: 1)
        let cases: [TaskRecordSnapshot] = [
            snap(taskID(28), due: makeDate(2026, 12, 25), spec: nil),
            snap(taskID(29), due: makeDate(2026, 12, 25), spec: spec, completed: true),
            snap(taskID(30), due: makeDate(2026, 12, 25), spec: spec, deleted: true),
            snap(taskID(31), due: makeDate(2026, 12, 25), spec: spec, archived: true),
            snap(taskID(32), due: nil, spec: spec)
        ]
        for task in cases {
            XCTAssertTrue(project(task).isEmpty, "\(task.id) 不该有未来期")
        }
    }

    // MARK: - 计划时段平移

    func test_计划时段_随截止日整体平移_保持钟点() {
        let task = snap(
            taskID(33),
            due: makeDate(2026, 12, 25, 9),
            spec: RepeatRuleSpec(type: .daily, interval: 1),
            plannedStart: makeDate(2026, 12, 25, 14),
            plannedEnd: makeDate(2026, 12, 25, 15)
        )
        let first = project(task).first!
        XCTAssertEqual(first.dueDate, makeDate(2026, 12, 26, 9))
        XCTAssertEqual(first.plannedStart, makeDate(2026, 12, 26, 14))
        XCTAssertEqual(first.plannedEnd, makeDate(2026, 12, 26, 15))
    }

    func test_计划时段_计划日与截止日不同天_相对天数保持() {
        let task = snap(
            taskID(34),
            due: makeDate(2026, 12, 25, 9),
            spec: RepeatRuleSpec(type: .daily, interval: 1),
            plannedStart: makeDate(2026, 12, 24, 14),
            plannedEnd: makeDate(2026, 12, 24, 15)
        )
        let first = project(task).first!
        XCTAssertEqual(first.plannedStart, makeDate(2026, 12, 25, 14), "截止日推一天，计划日跟着推一天")
        XCTAssertEqual(first.plannedEnd, makeDate(2026, 12, 25, 15))
    }

    // MARK: - 与真实那一期去重 / 标识

    func test_与真实那一期去重_标识稳定且互不相同() {
        let task = snap(
            taskID(35),
            due: makeDate(2026, 12, 25, 9),
            spec: RepeatRuleSpec(type: .daily, interval: 1),
            plannedStart: makeDate(2026, 12, 25, 14),
            plannedEnd: makeDate(2026, 12, 25, 15)
        )
        let result = project(task)
        XCTAssertFalse(result.contains { $0.dueDate == task.dueDate }, "当前这一期是真实记录，不再画一遍")
        XCTAssertEqual(Set(result.map(\.id)).count, result.count)
        XCTAssertEqual(result.map(\.id), project(task).map(\.id), "同一输入重算，标识不变")
        XCTAssertTrue(result.allSatisfy { $0.taskID == task.id })
    }

    // MARK: - 批量投影

    func test_批量投影_按截止时间升序_并按日归组() {
        let daily = snap(taskID(36), due: makeDate(2026, 12, 25, 9), spec: RepeatRuleSpec(type: .daily, interval: 1))
        let weekly = snap(taskID(37), due: makeDate(2026, 12, 25, 18), spec: RepeatRuleSpec(type: .weekly, interval: 1))
        let merged = RepeatOccurrenceProjector.futureOccurrences(of: [weekly, daily], now: now, calendar: calendar)
        XCTAssertEqual(merged.count, 55 + 7)
        XCTAssertEqual(merged.first?.taskID, daily.id, "同一天先截止的排前面")
        let byDay = RepeatOccurrenceProjector.occurrencesByDay(merged, calendar: calendar)
        XCTAssertEqual(byDay[calendar.startOfDay(for: makeDate(2026, 12, 26))]?.count, 1)
        XCTAssertEqual(byDay[calendar.startOfDay(for: makeDate(2027, 1, 1))]?.count, 2, "1 月 1 日：每天一期的 09:00 与每周一期的 18:00")
    }

    // MARK: - 今天页为什么不需要投影

    /// 任何规则的最小步长都是一整天：当前期在明天，明天就不会再画一期。
    /// 反过来「明天有后续期」⇒ 当前期今天或之前就已到期 ⇒ 它已经在今天页的清单里，
    /// 所以今天页不需要、也不该再单独画它的后续期。
    func test_当前期在明天_明天不会再有后续期() {
        let tomorrow = makeDate(2026, 12, 26)
        let tomorrowWindow = DateInterval(start: tomorrow, end: calendar.date(byAdding: .day, value: 1, to: tomorrow)!)
        let specs: [RepeatRuleSpec] = [
            RepeatRuleSpec(type: .daily, interval: 1),
            RepeatRuleSpec(type: .weekly, interval: 1),
            RepeatRuleSpec(type: .custom, interval: 1, weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday]),
            RepeatRuleSpec(type: .monthly, interval: 1, monthDay: 26),
            RepeatRuleSpec(type: .monthly, interval: 1, monthWeekOrdinal: 5, monthWeekday: .saturday)
        ]
        for (index, spec) in specs.enumerated() {
            for hour in [0, 9, 23] {
                let task = snap(taskID(40 + index), due: makeDate(2026, 12, 26, hour), spec: spec)
                XCTAssertTrue(project(task, window: tomorrowWindow).isEmpty, "\(spec.type)（\(hour) 点）：当前期就在明天，明天不应再有后续期")
            }
        }
    }

    // MARK: - 与真实生成对拍（防两套规则漂移）

    /// 逐规则、逐起点：投影结果 = 真实生成一步步推出来的日期
    func test_与真实生成对拍_逐规则逐起点一致() throws {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        let anchors: [Date] = [
            dateInCurrentCalendar(2026, 12, 25, 12), dateInCurrentCalendar(2027, 1, 31, 12),
            dateInCurrentCalendar(2027, 2, 28, 12), dateInCurrentCalendar(2026, 2, 27, 12)
        ]
        let specs: [(String, RepeatRuleSpec)] = [
            ("每天", RepeatRuleSpec(type: .daily, interval: 1)),
            ("每隔 3 天", RepeatRuleSpec(type: .daily, interval: 3)),
            ("每周", RepeatRuleSpec(type: .weekly, interval: 1)),
            ("每两周", RepeatRuleSpec(type: .weekly, interval: 2)),
            ("每月 15 日", RepeatRuleSpec(type: .monthly, interval: 1, monthDay: 15)),
            ("每月 31 日", RepeatRuleSpec(type: .monthly, interval: 1, monthDay: 31)),
            ("每月第二个周一", RepeatRuleSpec(type: .monthly, interval: 1, monthWeekOrdinal: 2, monthWeekday: .monday)),
            ("每月第五个周一", RepeatRuleSpec(type: .monthly, interval: 1, monthWeekOrdinal: 5, monthWeekday: .monday)),
            ("每月（旧数据）", RepeatRuleSpec(type: .monthly, interval: 1)),
            ("每年", RepeatRuleSpec(type: .yearly, interval: 1)),
            ("工作日", RepeatRuleSpec(type: .custom, interval: 1, weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday])),
            ("每周二四", RepeatRuleSpec(type: .custom, interval: 1, weekdays: [.tuesday, .thursday]))
        ]

        for (name, base) in specs {
            for anchor in anchors {
                for endCondition in 0..<3 {
                    var spec = base
                    if endCondition == 1 { spec = RepeatRuleSpec(type: base.type, interval: base.interval, weekdays: base.weekdays, monthDay: base.monthDay, monthWeekOrdinal: base.monthWeekOrdinal, monthWeekday: base.monthWeekday, untilCount: 4) }
                    if endCondition == 2 { spec = RepeatRuleSpec(type: base.type, interval: base.interval, weekdays: base.weekdays, monthDay: base.monthDay, monthWeekOrdinal: base.monthWeekOrdinal, monthWeekday: base.monthWeekday, untilDate: anchor.addingTimeInterval(10 * 86_400 + 3_600)) }

                    // 真实链：RepeatRule.nextDueDate 一步步推，每生成一期 untilCount 减一
                    let rule = RepeatRule.create(in: context, type: spec.type)
                    rule.repeatInterval = spec.interval
                    rule.weekdaysArray = spec.weekdays
                    rule.monthDay = Int16(spec.monthDay)
                    rule.monthWeekOrdinal = Int16(spec.monthWeekOrdinal)
                    rule.monthWeekdayValue = spec.monthWeekday
                    rule.untilDate = spec.untilDate
                    rule.untilCount = Int16(spec.untilCount)
                    let capturedSpec = RepeatRuleSpec(rule: rule)
                    var remaining = spec.untilCount
                    var expected: [Date] = []
                    var cursor = anchor
                    let horizonEnd = Calendar.current.date(byAdding: .day, value: RepeatOccurrenceProjector.horizonDays, to: Calendar.current.startOfDay(for: anchor))!
                    for _ in 0..<200 {
                        rule.untilCount = Int16(remaining)
                        guard let next = rule.nextDueDate(from: cursor), next > cursor else { break }
                        cursor = next
                        if remaining > 0 { remaining -= 1 }
                        guard next < horizonEnd else { break }
                        expected.append(next)
                    }

                    let task = TaskRecordSnapshot(
                        id: UUID(), title: name, note: nil, importance: .p1, urgencyMode: .auto,
                        dueDate: anchor, isAllDay: false, completed: false, completedAt: nil,
                        createdAt: anchor, updatedAt: anchor, archived: false, deleted: false,
                        listID: nil, listName: nil, listAvailable: false, listIsArchived: false,
                        hasValidPlannedRange: false, plannedStart: nil, plannedEnd: nil,
                        priorityRaw: 1, checkItems: [], matterLinks: [],
                        repeatShortSummary: rule.shortSignalLabel, plannedRangeText: nil,
                        repeatRuleSpec: capturedSpec, repeatDescription: nil
                    )
                    let projected = RepeatOccurrenceProjector.futureOccurrences(of: task, now: anchor, calendar: .current).map(\.dueDate)
                    XCTAssertEqual(projected, expected, "\(name) / 起点 \(anchor) / 结束条件 \(endCondition)")
                    context.delete(rule)
                }
            }
        }
    }

    /// 逾期多期：真实的「下一期」取今天（含）之后的第一期，投影的第一期与它同一天同一刻
    func test_与真实生成对拍_逾期后首期落点一致() throws {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        for type in [RepeatType.daily, .weekly, .monthly, .custom] {
            let rule = RepeatRule.create(in: context, type: type)
            rule.repeatInterval = 1
            rule.weekdaysArray = [.monday, .wednesday, .friday]
            rule.monthDay = 15
            rule.untilCount = 3
            let now = Date()
            let anchor = now.addingTimeInterval(-10 * 86_400)
            let expected = rule.nextOccurrence(from: anchor, now: now)

            let task = TaskRecordSnapshot(
                id: UUID(), title: "逾期", note: nil, importance: .p1, urgencyMode: .auto,
                dueDate: anchor, isAllDay: false, completed: false, completedAt: nil,
                createdAt: anchor, updatedAt: anchor, archived: false, deleted: false,
                listID: nil, listName: nil, listAvailable: false, listIsArchived: false,
                hasValidPlannedRange: false, plannedStart: nil, plannedEnd: nil,
                priorityRaw: 1, checkItems: [], matterLinks: [],
                repeatShortSummary: nil, plannedRangeText: nil,
                repeatRuleSpec: RepeatRuleSpec(rule: rule), repeatDescription: nil
            )
            let projected = RepeatOccurrenceProjector.futureOccurrences(of: task, now: now, calendar: .current).first?.dueDate
            XCTAssertEqual(projected, expected, "\(type.rawValue)：逾期后的第一期应与真实生成同一刻")
            context.delete(rule)
        }
    }

    /// 「重复 N 次」：投影的期数 = 真实连续完成会生成的期数
    func test_与真实生成对拍_按次数结束的期数一致() throws {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        for remaining in [1, 2, 5, 9] {
            let rule = RepeatRule.create(in: context, type: .daily)
            rule.repeatInterval = 1
            rule.untilCount = Int16(remaining)
            let task = TaskRecordSnapshot(
                id: UUID(), title: "按次数", note: nil, importance: .p1, urgencyMode: .auto,
                dueDate: dateInCurrentCalendar(2026, 12, 25, 12), isAllDay: false, completed: false, completedAt: nil,
                createdAt: now, updatedAt: now, archived: false, deleted: false,
                listID: nil, listName: nil, listAvailable: false, listIsArchived: false,
                hasValidPlannedRange: false, plannedStart: nil, plannedEnd: nil,
                priorityRaw: 1, checkItems: [], matterLinks: [],
                repeatShortSummary: nil, plannedRangeText: nil,
                repeatRuleSpec: RepeatRuleSpec(rule: rule), repeatDescription: nil
            )
            let projected = RepeatOccurrenceProjector.futureOccurrences(of: task, now: task.dueDate!, calendar: .current)
            XCTAssertEqual(projected.count, remaining - 1, "还剩 \(remaining) 期（含当前期）→ 之后还有 \(remaining - 1) 期")
            context.delete(rule)
        }
    }

    private func dateInCurrentCalendar(_ y: Int, _ m: Int, _ d: Int, _ hh: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: hh))!
    }
}
