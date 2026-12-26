//
//  SubscriptionDueReminderTests.swift
//  HoloTests
//
//  覆盖固定支出订阅升级的核心纯逻辑：
//  1. 周 / 月 / 季 / 年四种周期的月均折算与日期推进
//  2. 到期提醒免费档限 3 个名额判定与 Plus 放行/降级
//  3. 单项目提前量（0/1/3/7 天）未来 2 期预排与自动记账/仅提醒文案区分
//

import XCTest
import CoreData
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif
@testable import Holo

@MainActor
final class SubscriptionDueReminderTests: XCTestCase {

    private var context: NSManagedObjectContext!

    override func setUp() async throws {
        try await super.setUp()
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try? CoreDataTestSupport.clearAllEntities(context)
    }

    override func tearDown() async throws {
        try? CoreDataTestSupport.clearAllEntities(context)
        context = nil
        try await super.tearDown()
    }

    // MARK: - 1. 多周期月均折算与日期推进

    func testFrequencyMonthlyAmountConversion() {
        XCTAssertEqual(SpendingProjectFrequency.monthly.monthlyAmount(from: 100), 100)
        XCTAssertEqual(SpendingProjectFrequency.quarterly.monthlyAmount(from: 90), 30)
        XCTAssertEqual(SpendingProjectFrequency.yearly.monthlyAmount(from: 1200), 100)
        // 周付：12 元/周 * 52 / 12 = 52 元/月
        XCTAssertEqual(SpendingProjectFrequency.weekly.monthlyAmount(from: 12), 52)
    }

    func testFrequencyAdvancingDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let base = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15))!

        let nextWeek = SpendingProjectFrequency.weekly.advancing(base, by: 1, calendar: calendar)!
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: nextWeek), DateComponents(year: 2026, month: 1, day: 22))

        let nextMonth = SpendingProjectFrequency.monthly.advancing(base, by: 1, calendar: calendar)!
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: nextMonth), DateComponents(year: 2026, month: 2, day: 15))

        let nextQuarter = SpendingProjectFrequency.quarterly.advancing(base, by: 1, calendar: calendar)!
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: nextQuarter), DateComponents(year: 2026, month: 4, day: 15))

        let nextYear = SpendingProjectFrequency.yearly.advancing(base, by: 1, calendar: calendar)!
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: nextYear), DateComponents(year: 2027, month: 1, day: 15))
    }

    /// 2026-12-22 全局审计 H-020：每期日期从开始日一次算出，不拿上一期接着加（probes/probe2 场景 E）
    func testOccurrenceDates_stayAnchoredToStartDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        func days(_ frequency: SpendingProjectFrequency, anchor: (Int, Int, Int), count: Int) -> [Int] {
            let anchorDate = calendar.date(from: DateComponents(year: anchor.0, month: anchor.1, day: anchor.2))!
            return (0..<count).map { index in
                let date = frequency.occurrenceDate(anchor: anchorDate, index: index, calendar: calendar)!
                return calendar.ordinality(of: .day, in: .era, for: date)! - calendar.ordinality(of: .day, in: .era, for: anchorDate)!
            }
        }
        func ymd(_ year: Int, _ month: Int, _ day: Int) -> DateComponents {
            DateComponents(year: year, month: month, day: day)
        }
        func firstOfMonth(_ frequency: SpendingProjectFrequency, _ anchor: DateComponents) -> [DateComponents] {
            let anchorDate = calendar.date(from: anchor)!
            return (0..<5).map { calendar.dateComponents([.year, .month, .day], from: frequency.occurrenceDate(anchor: anchorDate, index: $0, calendar: calendar)!) }
        }

        // 周：锚点 + 7 × index 天
        XCTAssertEqual(days(.weekly, anchor: (2026, 1, 1), count: 4), [0, 7, 14, 21])

        // 月：31 号锚点在 2 月落到 28 号，3 月回到 31 号
        XCTAssertEqual(firstOfMonth(.monthly, ymd(2026, 1, 31)), [
            ymd(2026, 1, 31), ymd(2026, 2, 28), ymd(2026, 3, 31), ymd(2026, 4, 30), ymd(2026, 5, 31)
        ])
        XCTAssertEqual(Array(firstOfMonth(.monthly, ymd(2026, 1, 30)).prefix(3)), [
            ymd(2026, 1, 30), ymd(2026, 2, 28), ymd(2026, 3, 30)
        ])
        // 季：每 3 个月，同样封顶
        XCTAssertEqual(firstOfMonth(.quarterly, ymd(2026, 11, 30)), [
            ymd(2026, 11, 30), ymd(2027, 2, 28), ymd(2027, 5, 30), ymd(2027, 8, 30), ymd(2027, 11, 30)
        ])
        // 年：闰日锚点在平年落到 28 号，下一个闰年回到 29 号
        XCTAssertEqual(firstOfMonth(.yearly, ymd(2028, 2, 29)), [
            ymd(2028, 2, 29), ymd(2029, 2, 28), ymd(2030, 2, 28), ymd(2031, 2, 28), ymd(2032, 2, 29)
        ])
    }

    func testFirstIndexOnOrAfter_returnsGridSlotForOnAndOffGridDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        func calendarDay(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
        }
        let monthEnd = calendarDay(1, 31)

        XCTAssertEqual(SpendingProjectFrequency.monthly.firstIndex(onOrAfter: calendarDay(1, 1), anchor: monthEnd, calendar: calendar), 0, "不晚于锚点 → 第 0 期")
        XCTAssertEqual(SpendingProjectFrequency.monthly.firstIndex(onOrAfter: calendarDay(1, 31), anchor: monthEnd, calendar: calendar), 0, "恰好落在期次日 → 该期")
        XCTAssertEqual(SpendingProjectFrequency.monthly.firstIndex(onOrAfter: calendarDay(2, 1), anchor: monthEnd, calendar: calendar), 1, "2/1 → 2/28")
        XCTAssertEqual(SpendingProjectFrequency.monthly.firstIndex(onOrAfter: calendarDay(2, 28), anchor: monthEnd, calendar: calendar), 1)
        XCTAssertEqual(SpendingProjectFrequency.monthly.firstIndex(onOrAfter: calendarDay(3, 1), anchor: monthEnd, calendar: calendar), 2, "3/1 → 3/31")
        XCTAssertEqual(SpendingProjectFrequency.monthly.firstIndex(onOrAfter: calendarDay(4, 29), anchor: monthEnd, calendar: calendar), 3, "4/29 → 4/30")
        // 旧版本链式加月留下的离网日期（3/28）：向上落到新网格的 3/31
        XCTAssertEqual(SpendingProjectFrequency.monthly.firstIndex(onOrAfter: calendarDay(3, 28), anchor: monthEnd, calendar: calendar), 2)

        let newYear = calendarDay(1, 1)
        XCTAssertEqual(SpendingProjectFrequency.weekly.firstIndex(onOrAfter: calendarDay(1, 8), anchor: newYear, calendar: calendar), 1)
        XCTAssertEqual(SpendingProjectFrequency.weekly.firstIndex(onOrAfter: calendarDay(1, 9), anchor: newYear, calendar: calendar), 2)
        XCTAssertEqual(SpendingProjectFrequency.weekly.firstIndex(onOrAfter: calendar.date(byAdding: .day, value: 7 * 60 + 3, to: newYear)!, anchor: newYear, calendar: calendar), 61)
        XCTAssertEqual(SpendingProjectFrequency.quarterly.firstIndex(onOrAfter: calendarDay(3, 1), anchor: monthEnd, calendar: calendar), 1, "季频 3/1 → 4/30")
        XCTAssertEqual(SpendingProjectFrequency.yearly.firstIndex(onOrAfter: calendarDay(12, 31), anchor: monthEnd, calendar: calendar), 1, "年内最后一天 → 下一期在明年 1/31")
        XCTAssertEqual(SpendingProjectFrequency.yearly.firstIndex(onOrAfter: calendar.date(byAdding: .year, value: 3, to: monthEnd)!, anchor: monthEnd, calendar: calendar), 3)
    }

    // MARK: - 2. 免费 3 个提醒名额与 Plus 放行

    func testFreeTierQuotaAllowsUpToThreeAndBlocksFourth() {
        let p1 = makeProject(name: "Claude Pro", amount: 145)
        let p2 = makeProject(name: "Netflix", amount: 45)
        let p3 = makeProject(name: "iCloud+", amount: 21)
        let p4 = makeProject(name: "Spotify", amount: 30)

        // 已开 2 个，新项目允许
        XCTAssertTrue(BillDueReminderScheduler.freeQuotaAllows(for: nil, enabledProjects: [p1, p2]))
        // 已开 3 个，第 4 个拦截
        XCTAssertFalse(BillDueReminderScheduler.freeQuotaAllows(for: nil, enabledProjects: [p1, p2, p3]))
        XCTAssertFalse(BillDueReminderScheduler.freeQuotaAllows(for: p4, enabledProjects: [p1, p2, p3]))
        // 已占名额的前 3 个始终允许编辑/关闭
        XCTAssertTrue(BillDueReminderScheduler.freeQuotaAllows(for: p2, enabledProjects: [p1, p2, p3]))

        // 排程裁剪：免费只排前 3，Plus 全部排
        XCTAssertEqual(BillDueReminderScheduler.schedulableProjects(from: [p1, p2, p3, p4], isPlusActive: false).count, 3)
        XCTAssertEqual(BillDueReminderScheduler.schedulableProjects(from: [p1, p2, p3, p4], isPlusActive: true).count, 4)
    }

    // MARK: - 3. 未来 2 期预排与自动记账 / 仅提醒文案区分

    func testMakeRequestsSchedulesTwoPeriodsAndDistinguishesAutoBookCopy() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 10))!
        let nextDue = calendar.date(from: DateComponents(year: 2026, month: 11, day: 29))!

        let autoBookSub = makeProject(
            name: "Claude Pro",
            amount: 145,
            frequency: .monthly,
            nextDue: nextDue,
            autoGenerate: true,
            reminderEnabled: true,
            leadDays: 3
        )
        let manualSub = makeProject(
            name: "Netflix",
            amount: 45,
            frequency: .monthly,
            nextDue: nextDue,
            autoGenerate: false,
            reminderEnabled: true,
            leadDays: 1
        )

        let requests = BillDueReminderScheduler.makeRequests(
            now: now,
            projects: [autoBookSub, manualSub],
            reminderTime: (9, 0),
            calendar: calendar
        )

        // 每条预排 2 期，共 4 条通知
        XCTAssertEqual(requests.count, 4)

        let claudeFirst = requests.first { $0.identifier.contains(autoBookSub.id.uuidString) && $0.identifier.hasSuffix(".0") }
        XCTAssertNotNil(claudeFirst)
        XCTAssertTrue(claudeFirst?.content.title.contains("3天后到期") == true)
        XCTAssertTrue(claudeFirst?.content.body.contains("自动续费并记账") == true)

        let netflixFirst = requests.first { $0.identifier.contains(manualSub.id.uuidString) && $0.identifier.hasSuffix(".0") }
        XCTAssertNotNil(netflixFirst)
        XCTAssertTrue(netflixFirst?.content.title.contains("明天到期") == true)
        XCTAssertTrue(netflixFirst?.content.body.contains("确认是否续订或取消") == true)
    }

    // MARK: - 4. 品牌图标目录与名称自动匹配

    func testBrandIconCatalogKeywordMatching() {
        XCTAssertEqual(SubscriptionBrandIconCatalog.match(for: "Claude Pro")?.id, "sub_claude")
        XCTAssertEqual(SubscriptionBrandIconCatalog.match(for: "网飞家庭组")?.id, "sub_netflix")
        XCTAssertEqual(SubscriptionBrandIconCatalog.match(for: "爱奇艺黄金会员")?.id, "sub_iqiyi")
        XCTAssertEqual(SubscriptionBrandIconCatalog.match(for: "iCloud+ 200GB")?.id, "sub_icloud")
        XCTAssertEqual(SubscriptionBrandIconCatalog.match(for: "B站大会员")?.id, "sub_bilibili")
        XCTAssertEqual(SubscriptionBrandIconCatalog.match(for: "淘宝88VIP")?.id, "sub_taobao88vip")
        XCTAssertNil(SubscriptionBrandIconCatalog.match(for: "房租"))
    }

    func testAllBrandIconsLoadableFromAssetCatalog() {
        XCTAssertEqual(SubscriptionBrandIconCatalog.all.count, 36)
        #if canImport(UIKit)
        for brand in SubscriptionBrandIconCatalog.all {
            XCTAssertNotNil(UIImage(named: brand.id), "Asset Catalog 缺少订阅品牌图标：\(brand.id)")
        }
        #endif
    }

    // MARK: - 5. 幂等同步防死循环回归（2026-11-26 财务卡死根治）

    func testSyncRecurringProjectsDoesNotPostNotificationWhenNothingChanged() throws {
        // 清空数据后连续调用两次 syncRecurringProjects，第二次无任何变更，不应发 .financeDataDidChange
        try SpendingProjectRepository.shared.syncRecurringProjects()

        var notificationCount = 0
        let token = NotificationCenter.default.addObserver(
            forName: .financeDataDidChange,
            object: nil,
            queue: nil
        ) { _ in
            notificationCount += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        try SpendingProjectRepository.shared.syncRecurringProjects()
        XCTAssertEqual(notificationCount, 0, "无变更时 syncRecurringProjects 不得广播 financeDataDidChange，否则会与视图监听形成主线程死循环")
    }

    // MARK: - 6. 周期补账（2026-12-22 全局审计 H-004 / H-015 / H-016 / H-017 / H-020；probes/probe2 五个场景）

    /// 当年某天的 0 点（与补账同一套 Calendar.current）
    private func day(_ month: Int, _ day: Int, year: Int = 2026) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// 项目名下仍在账上的自动流水日期（yyyy-MM-dd，升序）
    private func postedDates(of project: SpendingProject) -> [String] {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.timeZone = Calendar.current.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return projectTransactions(of: project, aliveOnly: true).map { formatter.string(from: $0.date) }
    }

    private func projectTransactions(of project: SpendingProject, aliveOnly: Bool) -> [Transaction] {
        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(
            format: "spendingProjectId == %@" + (aliveOnly ? " AND deletedAt == nil" : ""),
            project.id as CVarArg
        )
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        return (try? context.fetch(request)) ?? []
    }

    private func fireTimes(_ requests: [UNNotificationRequest]) -> [String] {
        requests.map { request in
            let c = (request.trigger as! UNCalendarNotificationTrigger).dateComponents
            return "\(c.year!)-\(c.month!)-\(c.day!) \(c.hour!):\(c.minute!)"
        }
    }

    /// 内存库上的周期项目仓库。这类 MainActor 对象若在测试函数末尾释放，会踩中
    /// 「hosted XCTest + iOS 26.3 模拟器释放 MainActor/Core Data 对象时系统层重复释放」（见 CoreDataTestSupport.retain），
    /// 按既有惯例延长到进程结束；生产里它是单例，不涉及释放
    private func makeRecurringRepo() -> SpendingProjectRepository {
        let finance = FinanceRepository(context: context)
        let repo = SpendingProjectRepository(finance: finance)
        CoreDataTestSupport.retain(finance, repo)
        return repo
    }

    /// 物理删除并保存后的托管对象同样在测试函数末尾释放，一并延长（理由同上）
    private func purgeFromStore(_ object: NSManagedObject) throws {
        context.delete(object)
        try context.save()
        CoreDataTestSupport.retain(object)
    }

    /// 场景 A（H-004）：开始日后调，此前已入账的账单带批次进回收站，可按批次整批取回，不再物理删除
    func testRecurringSync_movingStartDateLater_movesPostedBillsToRecycleBin() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "房租", amount: 1500, frequency: .monthly, nextDue: day(1, 1))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 15))
        XCTAssertEqual(postedDates(of: project),
                       ["2026-01-01", "2026-02-01", "2026-03-01", "2026-04-01", "2026-05-01", "2026-06-01"])

        // 编辑页提交前的预检：新开始日之前有 2 笔已入账；开始日不后调就不该弹确认
        XCTAssertEqual(repo.postedOccurrenceCount(of: project, before: day(3, 1)), 2)
        XCTAssertEqual(repo.postedOccurrenceCount(of: project, before: day(1, 1)), 0)

        project.startDate = day(3, 1)
        try repo.syncRecurringProjects(now: day(6, 15))

        XCTAssertEqual(postedDates(of: project), ["2026-03-01", "2026-04-01", "2026-05-01", "2026-06-01"])
        let removed = projectTransactions(of: project, aliveOnly: false).filter { $0.deletedAt != nil }
        XCTAssertEqual(removed.count, 2)
        let batchID = try XCTUnwrap(removed.first?.deletedBatchId, "被移除的账单必须带回收站批次号，否则回收站里看不到")
        XCTAssertTrue(removed.allSatisfy { $0.deletedBatchId == batchID }, "同一次移除进同一个批次")
        XCTAssertTrue(removed.allSatisfy { $0.managedObjectContext != nil && !$0.isDeleted }, "行还在库里，没有被物理删除")
        // 回收站 / 恢复引擎按批次号取对象：这 2 笔在批次里可见、可整批恢复
        XCTAssertEqual(try RecycleBinService.fetchBatchObjects(entityName: "Transaction", batchId: batchID, in: context).count, 2)

        // 再同步一次：已在回收站的行不重复处理、不另建批次、总行数不变
        try repo.syncRecurringProjects(now: day(6, 15))
        let all = projectTransactions(of: project, aliveOnly: false)
        XCTAssertEqual(all.count, 6)
        XCTAssertEqual(Set(all.compactMap(\.deletedBatchId)).count, 1)
    }

    /// 场景 A 补充（H-016 后半）：自动流水被手动改到开始日之前 → 进回收站，而不是被永久删除
    func testRecurringSync_billMovedBeforeStartDate_isSoftDeletedNotDestroyed() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "会员", amount: 25, frequency: .monthly, nextDue: day(3, 1))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 15))

        let march = try XCTUnwrap(projectTransactions(of: project, aliveOnly: true).first { $0.date == day(3, 1) })
        march.date = day(2, 20)
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 15))

        XCTAssertNotNil(march.deletedAt)
        XCTAssertNotNil(march.deletedBatchId, "进回收站要带批次号")
        XCTAssertNotNil(march.managedObjectContext, "行还在库里，没有被物理删除")
        XCTAssertEqual(postedDates(of: project), ["2026-04-01", "2026-05-01", "2026-06-01"], "原位置不会再长一笔")
    }

    /// 场景 B（H-015）：月频改周频，不在过去两年里按周回填；新频率从下次到期起生效
    func testRecurringSync_frequencyChange_doesNotBackfillHistory() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "旧订阅", amount: 20, frequency: .monthly, nextDue: day(6, 15, year: 2024))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 15))
        let booked = postedDates(of: project).count
        XCTAssertEqual(booked, 25)
        XCTAssertEqual(project.nextOccurrenceDate, day(7, 15))

        project.frequency = SpendingProjectFrequency.weekly.rawValue
        try repo.syncRecurringProjects(now: day(6, 15))

        XCTAssertEqual(postedDates(of: project).count, booked, "改频率不得回填历史")
        XCTAssertEqual(project.nextOccurrenceDate, day(7, 18), "下次到期之后的第一期按新频率、从开始日锚定算出")

        try repo.syncRecurringProjects(now: day(7, 20))
        XCTAssertEqual(postedDates(of: project).count, booked + 1, "到期之后只补新的一期")
        XCTAssertEqual(postedDates(of: project).last, "2026-07-18")
    }

    /// 场景 D（H-016 前半）：自动流水被手动改了日期，原位置不再长出一笔
    func testRecurringSync_billMovedToAnotherDay_doesNotRegrowAtOriginalSlot() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "周更", amount: 10, frequency: .weekly, nextDue: day(1, 1))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 15))
        let booked = postedDates(of: project).count
        XCTAssertEqual(booked, 24)

        let june4 = try XCTUnwrap(projectTransactions(of: project, aliveOnly: true).first { $0.date == day(6, 4) })
        june4.date = day(6, 6)
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 15))

        let dates = postedDates(of: project)
        XCTAssertEqual(dates.count, booked, "没有新增")
        XCTAssertFalse(dates.contains("2026-06-04"), "原位置没有再长一笔")
        XCTAssertTrue(dates.contains("2026-06-06"))
    }

    /// 场景 C（H-017）：用户删掉的期次，在回收站 30 天物理清理之后也不复活
    func testRecurringSync_deletedBill_staysDeletedAfterRecycleBinPurge() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "会员", amount: 25, frequency: .monthly, nextDue: day(1, 1))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 15))
        XCTAssertEqual(postedDates(of: project).count, 6)

        let may = try XCTUnwrap(projectTransactions(of: project, aliveOnly: true).first { $0.date == day(5, 1) })
        may.markDeleted(batchId: UUID())          // 用户删除：软删进回收站
        try context.save()
        try purgeFromStore(may)                   // 30 天后回收站物理清理

        try repo.syncRecurringProjects(now: day(6, 15))
        XCTAssertEqual(postedDates(of: project), ["2026-01-01", "2026-02-01", "2026-03-01", "2026-04-01", "2026-06-01"],
                       "删掉的 5 月那笔不得复活")

        // 时间推进到下一期：只补新的一期
        try repo.syncRecurringProjects(now: day(7, 1))
        XCTAssertEqual(postedDates(of: project),
                       ["2026-01-01", "2026-02-01", "2026-03-01", "2026-04-01", "2026-06-01", "2026-07-01"])
    }

    /// 场景 E（H-020）：31 号开始的月频，扣款日一路锚在月底，不会从 3 月起漂到 28 号
    func testRecurringSync_monthEndStart_doesNotDriftTo28th() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "房租", amount: 1500, frequency: .monthly, nextDue: day(1, 31))
        try context.save()
        try repo.syncRecurringProjects(now: day(1, 15, year: 2027))

        XCTAssertEqual(postedDates(of: project), [
            "2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30", "2026-05-31", "2026-06-30",
            "2026-07-31", "2026-08-31", "2026-09-30", "2026-10-31", "2026-11-30", "2026-12-31"
        ])
        XCTAssertEqual(project.nextOccurrenceDate, day(1, 31, year: 2027))
    }

    func testRecurringSync_reminderOnly_monthEndStart_nextDueStaysOnMonthEnd() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "提醒", amount: 10, frequency: .monthly, nextDue: day(1, 31), autoGenerate: false)
        try context.save()
        try repo.syncRecurringProjects(now: day(3, 15))

        XCTAssertEqual(project.nextOccurrenceDate, day(3, 31), "仅提醒模式的下次到期日同样锚在月底（不是 3/28）")
        XCTAssertTrue(postedDates(of: project).isEmpty, "仅提醒不生成流水")
    }

    func testRecurringSync_installmentStopsAtTotalPeriods() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "分期", amount: 600, frequency: .monthly, nextDue: day(5, 1))
        project.maxOccurrences = 3
        try context.save()
        try repo.syncRecurringProjects(now: day(12, 23))

        XCTAssertEqual(postedDates(of: project), ["2026-05-01", "2026-06-01", "2026-07-01"])
        XCTAssertEqual(project.nextOccurrenceDate, day(8, 1))
        XCTAssertEqual(project.occurrencesGenerated, 3)
    }

    /// 编辑把开始日往前提：只补 [新开始日, 旧开始日) 这一段，已处理过的月份不重复；再调回去则进回收站
    func testRecurringEdit_startDateMovedEarlierThenLater() throws {
        let cal = Calendar.current
        let repo = makeRecurringRepo()
        let thisMonth = cal.date(from: cal.dateComponents([.year, .month], from: Date()))!
        let originalStart = cal.date(byAdding: .month, value: -2, to: thisMonth)!
        let project = makeProject(name: "订阅", amount: 30, frequency: .monthly, nextDue: originalStart)
        try context.save()
        try repo.syncRecurringProjects()
        XCTAssertEqual(postedDates(of: project).count, 3)

        let earlier = cal.date(byAdding: .month, value: -2, to: originalStart)!
        try repo.updateRecurringProject(project, amount: 30, frequency: .monthly, startDate: earlier, endDate: nil, maxOccurrences: 0)
        let backfilled = postedDates(of: project)
        XCTAssertEqual(backfilled.count, 5, "只补提前出来的那 2 个月")
        XCTAssertEqual(Set(backfilled).count, 5, "已处理过的月份不重复生成")

        try repo.updateRecurringProject(project, amount: 30, frequency: .monthly, startDate: originalStart, endDate: nil, maxOccurrences: 0)
        XCTAssertEqual(postedDates(of: project).count, 3)
        let removed = projectTransactions(of: project, aliveOnly: false).filter { $0.deletedAt != nil }
        XCTAssertEqual(removed.count, 2)
        XCTAssertTrue(removed.allSatisfy { $0.deletedBatchId != nil }, "被移除的账单带批次进回收站")
    }

    /// 独立复核发现：开始日后调到另一个日子（1 号 → 15 号），新节奏上已经到期的那一期被旧补账点挡掉、漏记。
    /// 场景：每月 1 号扣款、已记 1~6 月；今天 6 月 20 日把开始日改到 6 月 15 号。
    func testRecurringEdit_startDateMovedToAnotherDayOfMonth_booksTheNewFirstPeriod() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "会员", amount: 25, frequency: .monthly, nextDue: day(1, 1))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 20))
        XCTAssertEqual(postedDates(of: project),
                       ["2026-01-01", "2026-02-01", "2026-03-01", "2026-04-01", "2026-05-01", "2026-06-01"])
        XCTAssertEqual(project.nextOccurrenceDate, day(7, 1))

        try repo.updateRecurringProject(
            project, amount: 25, frequency: .monthly, startDate: day(6, 15), endDate: nil, maxOccurrences: 0, now: day(6, 20)
        )

        // 旧节奏的 6 笔进回收站；新节奏的第一期 6/15 今天已到期，必须当场入账
        //（旧实现：补账点停在旧节奏的 7/1，6/15 被挡在前面；且刚移走的 6/1 还会替它「占位」）
        XCTAssertEqual(postedDates(of: project), ["2026-06-15"], "新节奏上已到期的第一期不能漏记")
        XCTAssertEqual(project.nextOccurrenceDate, day(7, 15))
        let removed = projectTransactions(of: project, aliveOnly: false).filter { $0.deletedAt != nil }
        XCTAssertEqual(removed.count, 6)
        XCTAssertTrue(removed.allSatisfy { $0.deletedBatchId != nil }, "旧节奏的账单带批次进回收站")
        // 「已发生几期」只数在账上的：回收站里的 6 笔不算
        XCTAssertEqual(project.occurrencesGenerated, 1)
    }

    /// 新开始日在更早的月份、日子也不同：新节奏已到期的第一期补上；同一期已有旧账在账的，不重复
    func testRecurringEdit_startDateMovedToEarlierMonthOnAnotherDay_neitherMissesNorDuplicates() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "会员", amount: 25, frequency: .monthly, nextDue: day(1, 1))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 20))

        try repo.updateRecurringProject(
            project, amount: 25, frequency: .monthly, startDate: day(5, 15), endDate: nil, maxOccurrences: 0, now: day(6, 20)
        )

        // 5/15 之前（1~5 月的 1 号）进回收站；5/15 补上；6 月已有 6/1 那笔在账，6/15 不再记
        XCTAssertEqual(postedDates(of: project), ["2026-05-15", "2026-06-01"])
        XCTAssertEqual(project.nextOccurrenceDate, day(7, 15))
        XCTAssertEqual(project.occurrencesGenerated, 2)
    }

    /// 后调开始日会从新开始日起重看一遍：用户此前手动删掉的期次不能借机复活
    func testRecurringEdit_startDateMovedLater_doesNotReviveBillTheUserDeleted() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "会员", amount: 25, frequency: .monthly, nextDue: day(1, 1))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 20))
        let may = try XCTUnwrap(projectTransactions(of: project, aliveOnly: true).first { $0.date == day(5, 1) })
        may.markDeleted(batchId: UUID())          // 用户删掉 5 月那笔
        try context.save()

        try repo.updateRecurringProject(
            project, amount: 25, frequency: .monthly, startDate: day(4, 10), endDate: nil, maxOccurrences: 0, now: day(6, 20)
        )

        // 4/10 是新节奏已到期的第一期（4/1 的旧账在新开始日之前，已进回收站，不占位）；5 月那期用户删过，不补
        XCTAssertEqual(postedDates(of: project), ["2026-04-10", "2026-06-01"])
        XCTAssertEqual(project.nextOccurrenceDate, day(7, 10))
    }

    /// 「已发生几期」只数在账上的账单：回收站里的（开始日后调被移走的、用户手动删的）都不算
    func testRecurringSync_progressCount_excludesBillsInRecycleBin() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "会员", amount: 25, frequency: .monthly, nextDue: day(1, 1))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 20))
        XCTAssertEqual(project.occurrencesGenerated, 6)

        let may = try XCTUnwrap(projectTransactions(of: project, aliveOnly: true).first { $0.date == day(5, 1) })
        may.markDeleted(batchId: UUID())
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 20))

        XCTAssertEqual(project.occurrencesGenerated, 5, "回收站里的账单不算已发生")
    }

    /// 有总期数的项目：用户删掉一期后，计划该结束就结束——不会因为行数变少而被当成「还有剩余」，
    /// 否则会多排一条永远不会入账的到期提醒
    func testRecurringSync_installmentWithDeletedPeriod_endsWhenItsPeriodsAreUsedUp() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "分期", amount: 600, frequency: .monthly, nextDue: day(5, 1))
        project.maxOccurrences = 3
        try context.save()

        try repo.syncRecurringProjects(now: day(5, 10))
        XCTAssertEqual(project.occurrencesGenerated, 1)
        XCTAssertTrue(project.hasRemainingOccurrences, "3 期只发生 1 期：还有剩余")

        try repo.syncRecurringProjects(now: day(12, 23))
        XCTAssertEqual(project.occurrencesGenerated, 3)
        XCTAssertFalse(project.hasRemainingOccurrences, "3 期全部到期：计划结束")

        let june = try XCTUnwrap(projectTransactions(of: project, aliveOnly: true).first { $0.date == day(6, 1) })
        try purgeFromStore(june)                   // 用户删掉一期并已被回收站清理
        try repo.syncRecurringProjects(now: day(12, 23))

        XCTAssertEqual(project.occurrencesGenerated, 2, "已发生几期 = 在账上的 2 笔")
        XCTAssertFalse(project.hasRemainingOccurrences, "删掉一期不代表计划还有剩余：期序已用满")
        XCTAssertEqual(project.nextOccurrenceDate, day(8, 1), "也不会再多排一期")
    }

    /// 「仅提醒」切到「自动记账」：此前从没记过账，从开始日起一次补齐
    func testRecurringToggle_enablingAutoGenerate_backfillsFromStartDate() throws {
        let cal = Calendar.current
        let repo = makeRecurringRepo()
        let start = cal.date(byAdding: .month, value: -3, to: cal.date(from: cal.dateComponents([.year, .month], from: Date()))!)!
        let project = makeProject(name: "提醒", amount: 10, frequency: .monthly, nextDue: start, autoGenerate: false)
        try context.save()
        try repo.syncRecurringProjects()
        XCTAssertTrue(postedDates(of: project).isEmpty)

        try repo.updateAutoGenerate(for: project, enabled: true)
        XCTAssertEqual(postedDates(of: project).count, 4)
    }

    func testRecurringSync_secondRunChangesNothingAndPostsNoNotification() throws {
        let repo = makeRecurringRepo()
        let project = makeProject(name: "订阅", amount: 10, frequency: .monthly, nextDue: day(1, 1))
        try context.save()
        try repo.syncRecurringProjects(now: day(6, 15))

        var notificationCount = 0
        let token = NotificationCenter.default.addObserver(forName: .financeDataDidChange, object: nil, queue: nil) { _ in
            notificationCount += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try repo.syncRecurringProjects(now: day(6, 15))

        XCTAssertEqual(notificationCount, 0)
        XCTAssertEqual(postedDates(of: project).count, 6)
        XCTAssertEqual(project.nextOccurrenceDate, day(7, 1))
    }

    // MARK: - 7. 到期提醒：当天未到点不丢（H-021）、第二期锚定开始日（H-020）

    func testMakeRequests_keepsTodayReminderBeforeItsFireTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 8))!
        let sub = makeProject(
            name: "iCloud+", amount: 21, frequency: .monthly,
            nextDue: calendar.startOfDay(for: morning), reminderEnabled: true, leadDays: 0
        )

        let beforeFireTime = BillDueReminderScheduler.makeRequests(now: morning, projects: [sub], reminderTime: (9, 0), calendar: calendar)
        XCTAssertEqual(fireTimes(beforeFireTime), ["2026-11-20 9:0", "2026-12-20 9:0"], "提醒日当天 8 点重排：9 点那条必须还在")

        let afternoon = calendar.date(byAdding: .hour, value: 4, to: morning)!
        let afterFireTime = BillDueReminderScheduler.makeRequests(now: afternoon, projects: [sub], reminderTime: (9, 0), calendar: calendar)
        XCTAssertEqual(fireTimes(afterFireTime), ["2026-12-20 9:0"], "9 点已过：今天这条不再排，下一期照排")
    }

    func testMakeRequests_secondPeriodIsAnchoredToStartDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        // 月频、开始日 1/31：下次到期 2/28，第二期提醒是 3/31（不是拿 2/28 接着加出来的 3/28）
        let sub = makeProject(
            name: "月末扣款", amount: 50, frequency: .monthly,
            nextDue: calendar.date(from: DateComponents(year: 2026, month: 2, day: 28))!,
            reminderEnabled: true, leadDays: 0
        )
        sub.startDate = calendar.date(from: DateComponents(year: 2026, month: 1, day: 31))!

        let requests = BillDueReminderScheduler.makeRequests(
            now: calendar.date(from: DateComponents(year: 2026, month: 2, day: 1, hour: 10))!,
            projects: [sub], reminderTime: (9, 0), calendar: calendar
        )
        XCTAssertEqual(fireTimes(requests), ["2026-2-28 9:0", "2026-3-31 9:0"])
    }

    // MARK: - Helpers

    private func makeProject(
        name: String,
        amount: Decimal,
        frequency: SpendingProjectFrequency = .monthly,
        nextDue: Date = Date().addingTimeInterval(86400 * 10),
        autoGenerate: Bool = true,
        reminderEnabled: Bool = true,
        leadDays: Int32 = 3
    ) -> SpendingProject {
        let project = SpendingProject(context: context)
        project.id = UUID()
        project.name = name
        project.kind = SpendingProjectKind.recurring.rawValue
        project.amount = NSDecimalNumber(decimal: amount)
        project.frequency = frequency.rawValue
        project.startDate = nextDue
        project.nextOccurrenceDate = nextDue
        project.isPaused = false
        project.autoGenerateTransaction = autoGenerate
        project.reminderEnabled = reminderEnabled
        project.reminderLeadDays = leadDays
        project.maxOccurrences = 0
        project.occurrencesGenerated = 0
        project.plannedLifespanDays = 0
        project.usageCount = 0
        project.usageDayCount = 0
        project.createdAt = Date()
        project.updatedAt = Date()
        return project
    }
}
