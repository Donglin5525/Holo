//
//  AnniversaryDaysCalculationTests.swift
//  HoloTests
//
//  纪念日天数计算核心算法测试：倒数、累计、每年重复下一周年。
//

import XCTest
import CoreData
@testable import Holo

final class AnniversaryDaysCalculationTests: XCTestCase {

    // MARK: - 测试上下文

    /// 内存型上下文，用于创建测试用 Anniversary 托管对象
    private var context: NSManagedObjectContext!

    private let calendar = Calendar.current

    override func setUp() {
        super.setUp()
        let container = NSPersistentContainer(
            name: "AnniversaryTest",
            managedObjectModel: CoreDataStack.shared.persistentContainer.managedObjectModel
        )
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, error in
            if let error = error {
                XCTFail("测试上下文加载失败：\(error)")
            }
        }
        context = container.viewContext
    }

    override func tearDown() {
        context = nil
        super.tearDown()
    }

    // MARK: - 辅助

    /// 创建一个测试纪念日
    private func makeAnniversary(
        title: String = "Test",
        date: Date,
        repeatYearly: Bool = false
    ) -> Anniversary {
        Anniversary.create(in: context, title: title, date: date, repeatYearly: repeatYearly)
    }

    /// 生成指定年月日的日期（00:00:00）
    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    // MARK: - 倒数（未来日期，不重复）

    func testFutureDateCountdown() {
        // 今天 + 10 天
        let future = calendar.date(byAdding: .day, value: 10, to: Date())!
        let item = makeAnniversary(date: future)
        XCTAssertEqual(item.daysFromToday(), 10, "未来10天应返回 10")
        XCTAssertEqual(item.displayMode, .countdown(days: 10))
        XCTAssertTrue(item.displayMode.isCountdown)
    }

    func testTodayCountdown() {
        let item = makeAnniversary(date: Date())
        XCTAssertEqual(item.daysFromToday(), 0, "今天应返回 0")
        XCTAssertTrue(item.isToday)
        XCTAssertEqual(item.displayHeadline, "就是今天")
    }

    // MARK: - 累计（过去日期，不重复）

    func testPastDateElapsed() {
        let past = calendar.date(byAdding: .day, value: -30, to: Date())!
        let item = makeAnniversary(date: past)
        XCTAssertEqual(item.daysFromToday(), -30, "过去30天应返回 -30")
        XCTAssertEqual(item.displayDays, 30, "展示天数为绝对值 30")
        XCTAssertEqual(item.displayHeadline, "已经 30 天")
    }

    func testOneYearAgoElapsed() {
        let past = calendar.date(byAdding: .year, value: -1, to: Date())!
        let item = makeAnniversary(date: past)
        XCTAssertEqual(item.displayDays, 365, "一年前约365天")
    }

    // MARK: - 每年重复：下一周年计算

    func testYearlyRepeatNextOccurrenceThisYear() {
        // 假设今年的某天还没到，比如 12月25日
        let next = calendar.date(byAdding: .month, value: 6, to: Date())!  // 约6个月后
        let item = makeAnniversary(date: next, repeatYearly: true)

        // 下一个周年应该就是今年的这个日期
        let nextOccur = item.nextOccurrenceDate()
        XCTAssertEqual(
            calendar.dateComponents([.month, .day], from: nextOccur),
            calendar.dateComponents([.month, .day], from: next),
            "今年未到的周年日，下一个周年应是今年的同月同日"
        )
    }

    func testYearlyRepeatNextOccurrenceNextYear() {
        // 假设今年的周年已经过了，比如 3个月前
        let past = calendar.date(byAdding: .month, value: -3, to: Date())!
        let item = makeAnniversary(date: past, repeatYearly: true)

        // 下一个周年应该是明年的同月同日
        let nextOccur = item.nextOccurrenceDate()
        let nextYear = (calendar.dateComponents([.year], from: Date()).year ?? 0) + 1
        XCTAssertEqual(
            calendar.dateComponents([.year, .month, .day], from: nextOccur),
            DateComponents(year: nextYear,
                           month: calendar.dateComponents([.month], from: past).month,
                           day: calendar.dateComponents([.day], from: past).day),
            "今年已过的周年日，下一个周年应是明年同月同日"
        )
    }

    func testYearlyRepeatDaysFromToday() {
        // 每年重复的纪念日，距今的天数应是"距下一个周年"的天数（按日历日对齐）
        let past = calendar.date(byAdding: .month, value: -3, to: Date())!
        let item = makeAnniversary(date: past, repeatYearly: true)
        let days = item.daysFromToday()

        // 应是正数（未来）
        XCTAssertGreaterThan(days, 0, "每年重复的纪念日距今应为正数（未来）")

        // 验证：手动算距下一个周年的天数（零点对齐，与实现口径一致）
        let nextOccur = item.nextOccurrenceDate()
        let expectedDays = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: nextOccur)).day ?? 0
        XCTAssertEqual(days, expectedDays, "天数应等于距下一个周年的天数")
    }

    // MARK: - 临近判断

    func testIsApproaching() {
        let inFiveDays = calendar.date(byAdding: .day, value: 5, to: Date())!
        let item = makeAnniversary(date: inFiveDays)
        XCTAssertTrue(item.isApproaching, "5天后应判定为临近")

        let inTenDays = calendar.date(byAdding: .day, value: 10, to: Date())!
        let far = makeAnniversary(date: inTenDays)
        XCTAssertFalse(far.isApproaching, "10天后不应判定为临近")
    }

    // MARK: - 周年数

    func testAnniversaryNumber() {
        let threeYearsAgo = calendar.date(byAdding: .year, value: -3, to: Date())!
        let item = makeAnniversary(date: threeYearsAgo, repeatYearly: true)
        XCTAssertEqual(item.anniversaryNumber, 3, "3年前的纪念日应是第3周年")
    }

    // MARK: - 农历重复推算
    //
    // 农历日期取值均按香港天文台《公历与农历日期对照表》口径核对过：
    // 2026-09-25 与 2025-10-06 是中秋（八月十五），2027 年中秋是 9 月 15 日；2026-02-17 是正月初一。

    func testLunarRepeatNextOccurrenceFollowsLunarMonthDay() {
        let item = makeAnniversary(date: date(2026, 9, 25), repeatYearly: true)
        item.isLunar = true

        XCTAssertEqual(item.nextOccurrenceDate(reference: date(2027, 1, 1)), date(2027, 9, 15), "农历八月十五，2027 年应落在中秋当天")
        XCTAssertEqual(item.nextOccurrenceDate(reference: date(2026, 9, 25)), date(2026, 9, 25), "当天：下一个发生日就是今天")
        XCTAssertEqual(item.nextOccurrenceDate(reference: date(2026, 9, 26)), date(2027, 9, 15), "刚过完：应落到明年")
        XCTAssertEqual(item.daysFromToday(reference: date(2027, 9, 1)), 14, "倒数天数应按农历发生日算")
    }

    /// 农历三十遇小月（只有廿九天）按廿九过，不能整年消失。
    /// 八月三十的原始日取 2029-10-07；2026–2028 三年的八月都只有廿九天。
    func testLunarDay30FallsBackToMonthEndInShortMonth() {
        let item = makeAnniversary(date: date(2029, 10, 7), repeatYearly: true)
        item.isLunar = true

        XCTAssertEqual(item.nextOccurrenceDate(reference: date(2026, 6, 1)), date(2026, 10, 9), "2026 年应过八月廿九")
        XCTAssertEqual(item.nextOccurrenceDate(reference: date(2027, 6, 1)), date(2027, 9, 29), "2027 年应过八月廿九")
        XCTAssertEqual(item.nextOccurrenceDate(reference: date(2028, 6, 1)), date(2028, 10, 17), "2028 年应过八月廿九")
        XCTAssertEqual(item.nextOccurrenceDate(reference: date(2029, 6, 1)), date(2029, 10, 7), "2029 年八月有三十，过三十")
        XCTAssertEqual(item.daysFromToday(reference: date(2026, 10, 9)), 0, "八月廿九当天倒数应归零")
    }

    /// 闰月年份不能一年过两次：2031 年闰三月，三月初一（3 月 23 日）过完后不能隔月再来一次（闰三月初一是 4 月 22 日）。
    func testLunarRepeatNeverFallsIntoLeapMonth() {
        let item = makeAnniversary(date: date(2031, 3, 23), repeatYearly: true)
        item.isLunar = true

        let next = item.nextOccurrenceDate(reference: date(2031, 4, 23))
        XCTAssertEqual(next, date(2032, 4, 10), "闰三月过完后的下一次应落到 2032 年的三月初一")
        XCTAssertEqual(ChineseLunarCalendar.lunarDate(of: next), LunarDate(year: 2032, month: 3, day: 1, isLeapMonth: false))
    }

    /// 闰月出生按同号的正常月过：闰四月初一（2020-05-23）在平年过四月初一（2026 年是 5 月 17 日）。
    func testLunarLeapMonthBirthdayObservedInRegularMonth() {
        let item = makeAnniversary(date: date(2020, 5, 23), repeatYearly: true)
        item.isLunar = true

        let next = item.nextOccurrenceDate(reference: date(2026, 1, 1))
        XCTAssertEqual(next, date(2026, 5, 17))
        XCTAssertEqual(ChineseLunarCalendar.lunarDate(of: next), LunarDate(year: 2026, month: 4, day: 1, isLeapMonth: false))
    }

    /// 上一个发生日严格早于参照日：当天回看算上一年，次日回看才回到当天。
    func testLunarPreviousOccurrenceIsStrictlyBeforeReference() {
        let item = makeAnniversary(date: date(2026, 9, 25), repeatYearly: true)
        item.isLunar = true

        XCTAssertEqual(item.previousOccurrenceDate(reference: date(2026, 9, 26)), date(2026, 9, 25), "次日回看：上一个就是昨天")
        XCTAssertEqual(item.previousOccurrenceDate(reference: date(2026, 9, 25)), date(2025, 10, 6), "当天回看：上一个应是 2025 年的中秋")
    }

    // MARK: - 农历 ↔ 公历换算

    func testLunarDateRoundTrip() {
        XCTAssertEqual(ChineseLunarCalendar.date(lunarYear: 2020, month: 4, day: 1, isLeapMonth: true), date(2020, 5, 23), "2020 年闰四月初一")
        XCTAssertEqual(ChineseLunarCalendar.date(lunarYear: 2020, month: 4, day: 1, isLeapMonth: false), date(2020, 4, 23), "2020 年四月初一")
        XCTAssertEqual(ChineseLunarCalendar.lunarDate(of: date(2020, 5, 23)), LunarDate(year: 2020, month: 4, day: 1, isLeapMonth: true))
        XCTAssertEqual(ChineseLunarCalendar.lunarDate(of: date(2020, 4, 23)), LunarDate(year: 2020, month: 4, day: 1, isLeapMonth: false))
    }

    func testLunarYearBoundaryFollowsSpringFestival() {
        XCTAssertEqual(ChineseLunarCalendar.lunarYear(containing: date(2026, 2, 16)), 2025, "除夕仍属上一个农历年")
        XCTAssertEqual(ChineseLunarCalendar.lunarYear(containing: date(2026, 2, 17)), 2026, "正月初一（2026-02-17）起属新年")
        XCTAssertEqual(ChineseLunarCalendar.lunarYear(containing: date(2025, 12, 31)), 2025)
    }

    func testLeapMonthAndMonthLength() {
        XCTAssertEqual(ChineseLunarCalendar.leapMonth(inLunarYear: 2020), 4)
        XCTAssertEqual(ChineseLunarCalendar.leapMonth(inLunarYear: 2033), 11, "2033 年闰冬月")
        XCTAssertNil(ChineseLunarCalendar.leapMonth(inLunarYear: 2026), "2026 年全年无闰月")
        XCTAssertEqual(ChineseLunarCalendar.daysInLunarMonth(year: 2026, month: 8, isLeap: false), 29)
        XCTAssertEqual(ChineseLunarCalendar.daysInLunarMonth(year: 2029, month: 8, isLeap: false), 30)
        XCTAssertEqual(ChineseLunarCalendar.daysInLunarMonth(year: 2020, month: 4, isLeap: true), 29)
        XCTAssertNil(ChineseLunarCalendar.daysInLunarMonth(year: 2026, month: 5, isLeap: true), "不存在的闰月没有月长")
    }

    /// 系统日历对不存在的日期会顺延到下一天而不是报错，所以必须由我们拦住。
    func testNonexistentLeapMonthReturnsNilInsteadOfRollingForward() {
        XCTAssertNil(ChineseLunarCalendar.date(lunarYear: 2026, month: 5, day: 1, isLeapMonth: true), "2026 年没有闰月")
        XCTAssertNil(ChineseLunarCalendar.date(lunarYear: 2028, month: 4, day: 1, isLeapMonth: true), "2028 年只闰五月，没有闰四月")
        XCTAssertEqual(ChineseLunarCalendar.date(lunarYear: 2028, month: 5, day: 1, isLeapMonth: true), date(2028, 6, 23), "2028 年闰五月初一")
    }

    func testLunarDayOutOfRangeClampsToMonthEnd() {
        XCTAssertEqual(ChineseLunarCalendar.date(lunarYear: 2026, month: 8, day: 30, isLeapMonth: false), date(2026, 10, 9), "2026 年八月只有廿九天")
    }

    func testLunarDateTextStyles() {
        XCTAssertEqual(ChineseLunarCalendar.lunarDateText(LunarDate(year: 2026, month: 8, day: 5, isLeapMonth: false), style: .chinese), "八月初五")
        XCTAssertEqual(ChineseLunarCalendar.lunarDateText(LunarDate(year: 2020, month: 4, day: 1, isLeapMonth: true), style: .chinese), "闰四月初一")
        XCTAssertEqual(ChineseLunarCalendar.lunarDateText(LunarDate(year: 2026, month: 1, day: 20, isLeapMonth: false), style: .chinese), "正月二十")
        XCTAssertEqual(ChineseLunarCalendar.lunarDateText(LunarDate(year: 2026, month: 11, day: 29, isLeapMonth: false), style: .chinese), "冬月廿九")
        XCTAssertEqual(ChineseLunarCalendar.lunarDateText(LunarDate(year: 2026, month: 12, day: 30, isLeapMonth: false), style: .chinese), "腊月三十")
        XCTAssertEqual(ChineseLunarCalendar.lunarDateText(LunarDate(year: 2026, month: 8, day: 5, isLeapMonth: false), style: .numeric), "8/5")
        XCTAssertEqual(ChineseLunarCalendar.lunarDateText(LunarDate(year: 2020, month: 4, day: 1, isLeapMonth: true), style: .numeric), "Leap 4/1")
        XCTAssertEqual(ChineseLunarCalendar.lunarDateText(of: date(2026, 9, 25), style: .chinese), "八月十五")
    }

    // MARK: - 从文字里认农历日期
    //
    // 参照日固定为 2026-12-17；2026 年中秋是 9 月 25 日，所以 2026 年八月初五是 9 月 15 日。

    func testLunarDateFromChineseText() {
        let reference = date(2026, 12, 17)
        XCTAssertEqual(
            ChineseLunarCalendar.lunarDate(fromText: "农历八月初五", reference: reference),
            LunarDate(year: 2027, month: 8, day: 5, isLeapMonth: false),
            "当年的八月初五已经过了，取下一个农历年")
        XCTAssertEqual(
            ChineseLunarCalendar.lunarDate(fromText: "阴历腊月廿三", reference: reference),
            LunarDate(year: 2026, month: 12, day: 23, isLeapMonth: false),
            "当年腊月落在次年 1 月，还没过")
        XCTAssertEqual(
            ChineseLunarCalendar.lunarDate(fromText: "农历1990年九月廿一", reference: reference),
            LunarDate(year: 1990, month: 9, day: 21, isLeapMonth: false),
            "写了年份就用那个年份")
        XCTAssertEqual(
            ChineseLunarCalendar.lunarDate(fromText: "闰四月初一", reference: reference),
            LunarDate(year: 2020, month: 4, day: 1, isLeapMonth: true),
            "离参照日最近的有闰四月的年份是 2020")
    }

    func testLunarDateFromArabicNotationWithMarker() {
        let reference = date(2026, 12, 17)
        XCTAssertEqual(
            ChineseLunarCalendar.lunarDate(fromText: "农历8月5日", reference: reference),
            LunarDate(year: 2027, month: 8, day: 5, isLeapMonth: false))
        XCTAssertEqual(
            ChineseLunarCalendar.lunarDate(fromText: "农历1990年8月5号", reference: reference),
            LunarDate(year: 1990, month: 8, day: 5, isLeapMonth: false))
        XCTAssertEqual(
            ChineseLunarCalendar.lunarDate(fromText: "阴历闰6月5日", reference: reference),
            LunarDate(year: 2025, month: 6, day: 5, isLeapMonth: true),
            "2025 年闰六月")
        XCTAssertEqual(
            ChineseLunarCalendar.lunarDate(fromText: "农历八月十五号", reference: reference),
            LunarDate(year: 2027, month: 8, day: 15, isLeapMonth: false),
            "带农历字样时「号」后缀照常认")
    }

    func testGregorianTextIsNotMistakenForLunar() {
        let reference = date(2026, 12, 17)
        XCTAssertNil(ChineseLunarCalendar.lunarDate(fromText: "2026-10-03", reference: reference))
        XCTAssertNil(ChineseLunarCalendar.lunarDate(fromText: "10月3号", reference: reference))
        XCTAssertNil(ChineseLunarCalendar.lunarDate(fromText: "2026年10月3日", reference: reference))
        XCTAssertNil(
            ChineseLunarCalendar.lunarDate(fromText: "八月十五号出发", reference: reference),
            "不带农历字样又带「号」是口语里的公历日期")
        XCTAssertFalse(ChineseLunarCalendar.isLunarNotation("10月3号"))
        XCTAssertTrue(ChineseLunarCalendar.isLunarNotation("农历8月5日"), "带农历字样的文本不许回落成公历解析")
        XCTAssertTrue(ChineseLunarCalendar.isLunarNotation("闰4月1日"))
    }

    func testLunarDateBeforeReferenceKeepsThisLunarYear() {
        XCTAssertEqual(
            ChineseLunarCalendar.lunarDate(fromText: "农历八月初五", reference: date(2026, 1, 1)),
            LunarDate(year: 2026, month: 8, day: 5, isLeapMonth: false))
        XCTAssertNil(
            ChineseLunarCalendar.lunarDate(fromText: "2026年闰四月初一", reference: date(2026, 1, 1)),
            "2026 年没有闰四月")
    }

    // MARK: - 桌面小组件快照

    /// 升级后、快照刷新前，桌面小组件读到的仍是旧快照文件（没有农历与短日期两个字段），必须照常解码
    func testAnniversaryWidgetSnapshotWithoutLunarFieldsStillDecodes() throws {
        let encoded = try JSONEncoder().encode(HoloWidgetAnniversarySnapshot.sample())
        var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        var legacyItems: [[String: Any]] = []
        for case var item as [String: Any] in legacy["items"] as? [[String: Any]] ?? [] {
            item.removeValue(forKey: "lunarDateText")
            item.removeValue(forKey: "shortDateText")
            legacyItems.append(item)
        }
        legacy["items"] = legacyItems

        let decoded = try JSONDecoder().decode(HoloWidgetAnniversarySnapshot.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(decoded.items.count, HoloWidgetAnniversarySnapshot.sample().items.count)
        XCTAssertTrue(decoded.items.allSatisfy { $0.lunarDateText == nil && $0.shortDateText == nil })
    }

    // MARK: - 里程碑轨道

    func testMilestoneInfoAt520Days() {
        let item = makeAnniversary(date: calendar.date(byAdding: .day, value: -520, to: Date())!)
        let info = item.milestoneInfo
        XCTAssertEqual(info.totalDays, 520, "520天前的日子总天数应为520")
        XCTAssertTrue(info.isMilestoneToday, "第520天恰好是里程碑")
        XCTAssertEqual(info.nextThreshold, 1000, "下一个里程碑应为1000天")
        XCTAssertEqual(info.daysToNext, 480, "距1000天里程碑还有480天")
        XCTAssertEqual(info.reached, [100, 365, 520], "已达成 100/365/520")
    }

    func testMilestoneTrackMarksStates() {
        let item = makeAnniversary(date: calendar.date(byAdding: .day, value: -520, to: Date())!)
        let marks = item.milestoneInfo.trackMarks
        // 已达成最多取最近 3 个（此处恰为 100/365/520），520 是「今天」；下一个 1000 upcoming
        XCTAssertEqual(marks.map(\.days), [100, 365, 520, 1000], "轨道标记应为 100/365/520/1000")
        XCTAssertEqual(marks.last?.state, .upcoming, "1000天应为 upcoming")
        XCTAssertTrue(marks.contains { $0.state == .now }, "第520天应标记为 now")
    }

    // MARK: - 年度周期进度

    func testYearlyCycleProgressBounds() {
        let past = calendar.date(byAdding: .month, value: -3, to: Date())!
        let repeating = makeAnniversary(date: past, repeatYearly: true)
        let progress = repeating.yearlyCycleProgress
        XCTAssertNotNil(progress, "每年重复应有周期进度")
        XCTAssertGreaterThanOrEqual(progress!, 0)
        XCTAssertLessThanOrEqual(progress!, 1, "周期进度应在 0...1")

        let once = makeAnniversary(date: past, repeatYearly: false)
        XCTAssertNil(once.yearlyCycleProgress, "不重复的纪念日不应有周期进度")
    }

    func testYearlyCycleProgressAtOccurrenceDay() {
        // 周年当天：上一个周期刚好走完（进度 100%），距下一个周年为 0 天
        let exactlyOneYearAgo = calendar.date(byAdding: .year, value: -1, to: Date())!
        let item = makeAnniversary(date: exactlyOneYearAgo, repeatYearly: true)
        let progress = item.yearlyCycleProgress ?? -1
        XCTAssertLessThan(abs(progress - 1), 0.01, "周年当天上一轮周期进度应为 100%")
        XCTAssertEqual(item.daysFromToday(), 0, "周年当天距下一周年应为0天")
        XCTAssertTrue(item.isToday, "周年当天 isToday 应为真")
    }

    // MARK: - 仓库写入与列表去重（Hero 主卡不与分组重复）

    /// 单条插入后 fetch 结果唯一（列表 Hero/分组不重复的数据前提）。
    /// 不经 AnniversaryRepository.setup——它会触发通知重排，在单测宿主有毒性。
    func testSingleInsertFetchReturnsExactlyOneRow() throws {
        let date = calendar.date(byAdding: .day, value: 30, to: Date())!
        _ = Anniversary.create(in: context, title: "唯一的纪念日", date: date, type: .anniversary, repeatYearly: true)
        try context.save()

        let request = Anniversary.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        let rows = try context.fetch(request)
        XCTAssertEqual(rows.count, 1, "插入一条后 fetch 应恰好一条")
        XCTAssertEqual(Set(rows.map(\.id)).count, 1, "id 唯一")
    }
}
