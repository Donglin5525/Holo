//
//  HoloTaskCompletionCoordinatorTests.swift
//  HoloTests
//
//  完成协调层（G1 完成契约）逻辑单测：
//  撤回窗口内不落库、confirm 落库、重复任务生成下一实例、
//  撤回恢复触发子任务、连续完成显式确认、幂等、失败暴露 lastFailure。
//  计时用注入的假时钟手动触发，不等待真实 3 秒。
//  容器走 CoreDataTestSupport.sharedTestContainer（自建容器重复 load sharedModel
//  会触发实体映射全局歧义，R4-1 实锤；新增套件一律共享容器 + setUp 清实体）。
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class HoloTaskCompletionCoordinatorTests: XCTestCase {

    private var repo: TodoRepository!

    override func setUp() async throws {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["TodoTask", "CheckItem", "RepeatRule"])
        repo = TodoRepository(context: context)
        CoreDataTestSupport.retain(repo)
    }

    // MARK: - 夹具

    /// 假时钟：只记录调度，不发真实异步；测试手动 fireNow 触发 confirm
    private final class FakeConfirmTimer {
        private(set) var scheduleCount = 0
        private(set) var fire: (() -> Void)?

        func schedule(_ fireAt: Date, _ fire: @escaping () -> Void) -> () -> Void {
            scheduleCount += 1
            self.fire = fire
            return { [weak self] in self?.fire = nil }
        }

        func fireNow() {
            fire?()
        }
    }

    private func makeCoordinator(timer: FakeConfirmTimer) -> HoloTaskCompletionCoordinator {
        let coordinator = HoloTaskCompletionCoordinator()
        // hosted XCTest + iOS 26.3 模拟器对 MainActor ObservableObject 的释放存在
        // 系统层重复释放（CoreDataTestSupport 同款注记）：测试实例一律 retain 延寿。
        // 生产侧 .shared 单例永生，不受此环境问题影响。
        CoreDataTestSupport.retain(coordinator)
        coordinator.scheduleConfirm = { fireAt, fire in timer.schedule(fireAt, fire) }
        return coordinator
    }

    private func makeTaskWithItems(_ titles: [String]) throws -> (TodoTask, [CheckItem]) {
        let task = try repo.createTask(title: "整理房间")
        var items: [CheckItem] = []
        for (index, title) in titles.enumerated() {
            items.append(try repo.addCheckItem(title: title, to: task, order: Int16(index)))
        }
        return (task, items)
    }

    private func checkItems(of task: TodoTask) -> [CheckItem] {
        (task.checkItems?.allObjects as? [CheckItem] ?? []).sorted { $0.order < $1.order }
    }

    // MARK: - 用例 1：request 后、confirm 前不落库

    func test_request后confirm前_任务落库层面未完成且pending可见() throws {
        let timer = FakeConfirmTimer()
        let coordinator = makeCoordinator(timer: timer)
        let task = try repo.createTask(title: "写周报")

        coordinator.requestCompletion(taskID: task.id, source: .taskList, in: repo)

        XCTAssertFalse(repo.findTask(by: task.id)?.completed ?? true, "confirm 前任务不应落库完成")
        XCTAssertEqual(coordinator.pending?.taskID, task.id)
        XCTAssertEqual(coordinator.pending?.source, .taskList)
        XCTAssertEqual(timer.scheduleCount, 1, "应恰好开一个撤回窗口")
    }

    // MARK: - 用例 2：计时到 confirm 普通任务落库

    func test_计时到confirm_普通任务落库完成_lastConfirmed置位_pending清空() throws {
        let timer = FakeConfirmTimer()
        let coordinator = makeCoordinator(timer: timer)
        let task = try repo.createTask(title: "写周报")

        coordinator.requestCompletion(taskID: task.id, source: .taskList, in: repo)
        timer.fireNow()

        XCTAssertTrue(repo.findTask(by: task.id)?.completed ?? false, "confirm 后任务应落库完成")
        XCTAssertEqual(coordinator.lastConfirmed?.taskID, task.id)
        XCTAssertEqual(coordinator.lastConfirmed?.generatedNextOccurrence, false)
        XCTAssertNil(coordinator.pending)
    }

    // MARK: - 用例 3：重复任务 confirm 生成下一实例

    func test_重复任务confirm_生成下一实例_generatedNextOccurrence为真() throws {
        let timer = FakeConfirmTimer()
        let coordinator = makeCoordinator(timer: timer)
        let task = try repo.createTask(title: "倒垃圾", dueDate: Date())
        _ = try repo.createRepeatRule(type: .daily, for: task)

        coordinator.requestCompletion(taskID: task.id, source: .taskList, in: repo)
        timer.fireNow()

        XCTAssertTrue(repo.findTask(by: task.id)?.completed ?? false)
        XCTAssertEqual(coordinator.lastConfirmed?.taskID, task.id)
        XCTAssertEqual(coordinator.lastConfirmed?.generatedNextOccurrence, true, "重复任务 confirm 应生成下一实例")
    }

    // MARK: - 用例 4：undo 恢复触发子任务、保留其他勾选

    func test_undo_pending清空_触发子任务恢复原值_其他子任务勾选保留() throws {
        let timer = FakeConfirmTimer()
        let coordinator = makeCoordinator(timer: timer)
        let (task, items) = try makeTaskWithItems(["桌面", "地面", "衣柜"])

        // 前两项先勾上（历史进度），第三项是「本次刚勾选且因此 allChecked」的触发子任务
        try repo.toggleCheckItem(items[0])
        try repo.toggleCheckItem(items[1])
        try repo.toggleCheckItem(items[2])
        coordinator.requestCompletion(
            taskID: task.id,
            source: .taskList,
            trigger: (checkItemID: items[2].id, wasChecked: false),
            in: repo
        )

        coordinator.undo(in: repo)

        XCTAssertNil(coordinator.pending)
        XCTAssertFalse(repo.findTask(by: task.id)?.completed ?? true, "撤回后任务不应完成")
        XCTAssertFalse(checkItems(of: task)[2].isChecked, "触发子任务应恢复为勾选前状态")
        XCTAssertTrue(checkItems(of: task)[0].isChecked, "其他已勾子任务应保留")
        XCTAssertTrue(checkItems(of: task)[1].isChecked, "其他已勾子任务应保留")
    }

    // MARK: - 用例 5：连续完成两项，第一项显式确认

    func test_连续完成两项_第一项显式确认落库_第二项进入撤回窗口() throws {
        let timer = FakeConfirmTimer()
        let coordinator = makeCoordinator(timer: timer)
        let taskA = try repo.createTask(title: "任务A")
        let taskB = try repo.createTask(title: "任务B")

        coordinator.requestCompletion(taskID: taskA.id, source: .taskList, in: repo)
        coordinator.requestCompletion(taskID: taskB.id, source: .taskList, in: repo)

        XCTAssertTrue(repo.findTask(by: taskA.id)?.completed ?? false, "连续完成时任务A 应被显式确认落库")
        XCTAssertEqual(coordinator.lastConfirmed?.taskID, taskA.id, "lastConfirmed 应指向被显式确认的任务A")
        XCTAssertEqual(coordinator.pending?.taskID, taskB.id, "撤回窗口应指向任务B")
        XCTAssertFalse(repo.findTask(by: taskB.id)?.completed ?? true, "任务B 仍在窗口内不应落库")
    }

    // MARK: - 用例 6：同任务重复 request 幂等

    func test_同任务重复request_幂等不重复开窗() throws {
        let timer = FakeConfirmTimer()
        let coordinator = makeCoordinator(timer: timer)
        let task = try repo.createTask(title: "写周报")

        coordinator.requestCompletion(taskID: task.id, source: .taskList, in: repo)
        coordinator.requestCompletion(taskID: task.id, source: .taskDetail, in: repo)

        XCTAssertEqual(timer.scheduleCount, 1, "同任务重复 request 不应重开撤回窗口")
        XCTAssertEqual(coordinator.pending?.taskID, task.id)

        timer.fireNow()
        XCTAssertTrue(repo.findTask(by: task.id)?.completed ?? false, "窗口到期仍应正常确认一次")
    }

    // MARK: - 用例 7：confirm 落库失败暴露 lastFailure

    /// 失败注入手段：TodoRepository 非封闭类，测试子类覆写 completeTask 抛错；
    /// 协调层 confirm 走仓储公开 API，无需为测试改动生产代码。
    private enum TestSaveError: Error { case confirmFailed }

    private final class FailingSaveTodoRepository: TodoRepository {
        override func completeTask(_ task: TodoTask) throws -> Bool {
            throw TestSaveError.confirmFailed
        }
    }

    func test_confirm落库失败_置lastFailure_任务未完成_pending清空() throws {
        let failingRepo = FailingSaveTodoRepository(context: CoreDataTestSupport.sharedTestContainer.viewContext)
        CoreDataTestSupport.retain(failingRepo)
        let timer = FakeConfirmTimer()
        let coordinator = makeCoordinator(timer: timer)
        let task = try failingRepo.createTask(title: "写周报")

        coordinator.requestCompletion(taskID: task.id, source: .taskList, in: failingRepo)
        timer.fireNow()

        XCTAssertNil(coordinator.pending, "失败后撤回窗口应关闭")
        XCTAssertFalse(failingRepo.findTask(by: task.id)?.completed ?? true, "落库失败任务不应被标记完成")
        XCTAssertEqual(coordinator.lastFailure?.taskID, task.id, "失败必须暴露到 lastFailure 供 UI 提示")
        XCTAssertNotNil(coordinator.lastFailure?.message)
        XCTAssertNil(coordinator.lastConfirmed, "失败不应置成功回执")
    }
}

// MARK: - T01 月度固定日期语义（2026-10-04 体检回归锁定）
//
// 修复前 monthDay 只存不算（fromDate+1 个月），选「每月15日」实际生成「每月4日」。
// 独立 XCTestCase 与完成协调测试共享本文件（HoloTests 逐文件挂 pbxproj，
// 并行会话在途改动 pbxproj 时不新增文件挂载）。

@MainActor
final class RepeatRuleMonthlyDayTests: XCTestCase {

    private var context: NSManagedObjectContext!

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["RepeatRule"])
    }

    override func tearDown() async throws {
        try CoreDataTestSupport.clearEntities(context, ["RepeatRule"])
        context = nil
    }

    private func makeMonthlyRule(day: Int16, interval: Int16 = 1) -> RepeatRule {
        let rule = context.insertTestObject(RepeatRule.self)
        rule.id = UUID()
        rule.type = RepeatType.monthly.rawValue
        rule.monthDay = day
        rule.interval = interval
        return rule
    }

    private func makeDate(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = 9
        return Calendar.current.date(from: components)!
    }

    private func assertDay(_ date: Date?, _ y: Int, _ m: Int, _ d: Int, _ message: String) {
        guard let date else {
            XCTFail("\(message)：日期为 nil")
            return
        }
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        XCTAssertEqual(components.year, y, message)
        XCTAssertEqual(components.month, m, message)
        XCTAssertEqual(components.day, d, message)
    }

    /// 月内目标日尚未过：落在当月（10月4日 + 每月15日 → 10月15日）
    func test固定日期_月内未过落当月() throws {
        let rule = makeMonthlyRule(day: 15)
        assertDay(rule.nextDueDate(from: makeDate(2026, 10, 4)), 2026, 10, 15, "月内未过应落当月15日")
    }

    /// 月内目标日已过：顺延下月（10月20日 + 每月15日 → 11月15日）
    func test固定日期_已过顺延下月() throws {
        let rule = makeMonthlyRule(day: 15)
        assertDay(rule.nextDueDate(from: makeDate(2026, 10, 20)), 2026, 11, 15, "已过15日应顺延11月15日")
    }

    /// 当天即目标日：严格晚于当前到期日（10月15日 + 每月15日 → 11月15日）
    func test固定日期_当天不重复生成() throws {
        let rule = makeMonthlyRule(day: 15)
        assertDay(rule.nextDueDate(from: makeDate(2026, 10, 15)), 2026, 11, 15, "完成当天不应再生成同日实例")
    }

    /// 月末缺失日钳到当月最后一天（1月31日 + 每月31日 → 2月28日，2026 非闰年）
    func test固定日期_小月钳到月末() throws {
        let rule = makeMonthlyRule(day: 31)
        assertDay(rule.nextDueDate(from: makeDate(2026, 1, 15)), 2026, 1, 31, "1月应有31日")
        assertDay(rule.nextDueDate(from: makeDate(2026, 1, 31)), 2026, 2, 28, "2月无31日应钳到28日")
    }

    /// 每 N 个月：顺延时按间隔跳月（1月15日 + 间隔2 → 3月15日）
    func test固定日期_顺延按间隔跳月() throws {
        let rule = makeMonthlyRule(day: 15, interval: 2)
        assertDay(rule.nextDueDate(from: makeDate(2026, 1, 10)), 2026, 1, 15, "月内未过先落1月15日")
        assertDay(rule.nextDueDate(from: makeDate(2026, 1, 15)), 2026, 3, 15, "间隔2个月应跳到3月15日")
    }

    /// 旧数据兜底：无 monthDay 的月度规则保持原「加一个月」行为
    func test旧数据无固定日_保持原行为() throws {
        let rule = makeMonthlyRule(day: 0)
        let next = rule.nextDueDate(from: makeDate(2026, 10, 4))
        assertDay(next, 2026, 11, 4, "无固定日配置保持原行为（+1个月）")
    }

    /// untilDate 边界仍生效：下一次越过结束日期时返回 nil
    func test固定日期_结束日期边界仍生效() throws {
        let rule = makeMonthlyRule(day: 15)
        rule.untilDate = makeDate(2026, 10, 31)
        XCTAssertNil(rule.nextDueDate(from: makeDate(2026, 10, 20)), "11月15日越过结束日期应返回 nil")
        assertDay(rule.nextDueDate(from: makeDate(2026, 10, 4)), 2026, 10, 15, "结束日期前的下一次正常生成")
    }
}

// MARK: - 重复任务「下一期」日期语义（2026-12-22 审计 H-026 / H-052 / H-051 回归锁定）
//
// 探针 probes/probe3_repeat_next_due.swift 验证的三个结论在此转为断言：
// 逾期多期才完成 → 下一期落在过去；每月固定日 → 下一期变成 00:00；每周/每年钟点保留（对照）。
// 独立 XCTestCase 追加在本文件（HoloTests 逐文件挂 pbxproj，并行会话在途改动 pbxproj 时不新增文件挂载）。

@MainActor
final class RepeatRuleNextOccurrenceTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var calendar: Calendar { Calendar.current }

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["RepeatRule"])
    }

    override func tearDown() async throws {
        try CoreDataTestSupport.clearEntities(context, ["RepeatRule"])
        context = nil
    }

    /// 不建任务、不保存：只验证规则上的纯日期计算
    private func makeRule(_ type: RepeatType, configure: (RepeatRule) -> Void = { _ in }) -> RepeatRule {
        let rule = context.insertTestObject(RepeatRule.self)
        rule.id = UUID()
        rule.type = type.rawValue
        rule.interval = 1
        configure(rule)
        return rule
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 9, minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour, minute: minute)))
    }

    private func assertTime(
        _ actual: Date?,
        _ y: Int, _ m: Int, _ d: Int, hour: Int, minute: Int = 0,
        _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        guard let actual else {
            XCTFail("\(message)：日期为 nil", file: file, line: line)
            return
        }
        XCTAssertEqual(actual, try date(y, m, d, hour: hour, minute: minute), message, file: file, line: line)
    }

    // MARK: H-026 逾期多期才完成

    /// probe3 场景 1：「每天」任务截止 6 月 5 日，6 月 15 日才完成 → 一次完成，下一期就落回今天（保留原钟点）
    func test每天逾期十天完成_一次完成下一期就落回今天() throws {
        let rule = makeRule(.daily)
        let due = try date(2026, 6, 5, hour: 9)

        let next = rule.nextOccurrence(from: due, now: try date(2026, 6, 15, hour: 15))
        try assertTime(next, 2026, 6, 15, hour: 9, "逾期十天完成，下一期应落在今天 09:00")

        // 对照：纯按规则推进一次只走一期（修复前的行为），要连点 10 次才追到今天
        var cursor = due
        var taps = 0
        while let stepped = rule.nextDueDate(from: cursor), taps < 12 {
            cursor = stepped
            taps += 1
            if calendar.isDate(cursor, inSameDayAs: try date(2026, 6, 15)) { break }
        }
        XCTAssertEqual(taps, 10, "修复前要连点 10 次才追到今天（复现 probe3）")
    }

    /// 工作日任务周五到期、周一才完成 → 下一期是周一（今天），钟点不变；周日完成则自然落周一（明天）
    func test工作日任务跨周末完成_下一期是周一() throws {
        let rule = makeRule(.custom) { $0.weekdaysArray = [.monday, .tuesday, .wednesday, .thursday, .friday] }

        let mondayDone = rule.nextOccurrence(from: try date(2026, 6, 12, hour: 18), now: try date(2026, 6, 15, hour: 10))
        try assertTime(mondayDone, 2026, 6, 15, hour: 18, "周一完成逾期的周五任务，下一期应落周一 18:00")

        let sundayDone = rule.nextOccurrence(from: try date(2026, 6, 12, hour: 18), now: try date(2026, 6, 14, hour: 20))
        try assertTime(sundayDone, 2026, 6, 15, hour: 18, "周日完成，下一期应是下一个工作日周一 18:00")
    }

    /// 按时完成不受影响：下一期就是规则推进的那一期
    func test按时完成_下一期就是规则推进的那一期() throws {
        let rule = makeRule(.daily)
        let next = rule.nextOccurrence(from: try date(2026, 6, 15, hour: 18), now: try date(2026, 6, 15, hour: 10))
        try assertTime(next, 2026, 6, 16, hour: 18, "今天到期今天完成，下一期是明天 18:00")
    }

    /// 逾期不足一期（昨天到期、今天更早完成）：今天那一期还没到点，仍落今天
    func test昨天到期今天更早完成_下一期落今天() throws {
        let rule = makeRule(.daily)
        let next = rule.nextOccurrence(from: try date(2026, 6, 14, hour: 18), now: try date(2026, 6, 15, hour: 10))
        try assertTime(next, 2026, 6, 15, hour: 18, "今天 18:00 尚未到点，下一期应落今天 18:00")
    }

    /// 结束日期在跳期途中被越过：不再生成
    func test跳期途中越过结束日期_不再生成() throws {
        let rule = makeRule(.daily) { $0.untilDate = try? self.date(2026, 6, 10) }
        XCTAssertNil(
            rule.nextOccurrence(from: try date(2026, 6, 5), now: try date(2026, 6, 15)),
            "追到今天要越过 6 月 10 日的结束日期，应不再生成"
        )
    }

    // MARK: H-052 每月重复丢失时分

    /// probe3 场景 2：「每月 15 日 18:00」完成 → 下一期 15 日 18:00，而不是 15 日 00:00
    func test每月固定日_下一期保留时分() throws {
        let rule = makeRule(.monthly) { $0.monthDay = 15 }

        let first = rule.nextDueDate(from: try date(2026, 5, 15, hour: 18))
        try assertTime(first, 2026, 6, 15, hour: 18, "下一期应是 6 月 15 日 18:00")

        let second = first.flatMap { rule.nextDueDate(from: $0) }
        try assertTime(second, 2026, 7, 15, hour: 18, "再下一期应是 7 月 15 日 18:00")
    }

    /// 「每月第二个周二 09:00」：2026 年 7 月的第二个周二是 7 月 14 日
    func test每月第N个周X_下一期保留时分() throws {
        let rule = makeRule(.monthly) {
            $0.monthWeekOrdinal = 2
            $0.monthWeekdayValue = .tuesday
        }

        let next = rule.nextDueDate(from: try date(2026, 6, 1, hour: 9))
        try assertTime(next, 2026, 7, 14, hour: 9, "下一期应是 7 月 14 日（第二个周二）09:00")
    }

    /// probe3 场景 3（对照）：每周 / 每年用日期加法，钟点本来就保留
    func test对照_每周每年_钟点保留() throws {
        let weekly = makeRule(.weekly).nextDueDate(from: try date(2026, 5, 15, hour: 18))
        try assertTime(weekly, 2026, 5, 22, hour: 18, "每周：下一期 5 月 22 日 18:00")

        let yearly = makeRule(.yearly).nextDueDate(from: try date(2026, 5, 15, hour: 18))
        try assertTime(yearly, 2027, 5, 15, hour: 18, "每年：下一期 2027 年 5 月 15 日 18:00")
    }

    // MARK: H-051 重复 N 次后结束

    /// untilCount 是「含当前期在内还剩多少期」：只剩 1 期即最后一期，不再生成；0 表示未设置
    func test重复N次_只剩最后一期时不再生成() throws {
        let due = try date(2026, 6, 15)
        XCTAssertNotNil(makeRule(.daily) { $0.untilCount = 3 }.nextDueDate(from: due), "还剩 3 期，应继续生成")
        XCTAssertNil(makeRule(.daily) { $0.untilCount = 1 }.nextDueDate(from: due), "只剩 1 期，是最后一期")
        XCTAssertNotNil(makeRule(.daily) { $0.untilCount = 0 }.nextDueDate(from: due), "未设置次数，照常生成")
    }

    /// 跳期只改落点、不动剩余次数
    func test跳期不影响剩余次数() throws {
        let rule = makeRule(.daily) { $0.untilCount = 2 }
        let next = rule.nextOccurrence(from: try date(2026, 6, 5), now: try date(2026, 6, 15))
        try assertTime(next, 2026, 6, 15, hour: 9, "还剩 2 期且逾期多期，下一期落回今天 09:00")
        XCTAssertEqual(rule.untilCount, 2, "计算下一期不改动剩余次数（递减发生在生成下一期时）")
    }

    /// 取消完成收回下一期时用的是「不看结束条件」的落点：剩余次数已递减到 1，仍要能重算出下一期的日期
    func test剩余次数已减到一_不看结束条件仍能重算出落点() throws {
        let rule = makeRule(.daily) { $0.untilCount = 1 }
        let due = try date(2026, 6, 14, hour: 18)

        XCTAssertNil(rule.nextOccurrence(from: due, now: try date(2026, 6, 14)), "只剩 1 期，带结束条件不再生成")
        let next = rule.nextOccurrenceIgnoringEndCondition(from: due, notBefore: calendar.startOfDay(for: try date(2026, 6, 14)))
        try assertTime(next, 2026, 6, 15, hour: 18, "不看结束条件时，下一期落点是 6 月 15 日 18:00")
    }

    // MARK: - 结束日按日历日比

    /// 日期面板里用 DatePicker 选出来的日子是零点：「每月 15 日 18:00，直到 6 月 15 日」的 6 月 15 日这一期不能被截掉
    func test结束日是零点_当天带钟点的那一期不被截掉() throws {
        let rule = makeRule(.monthly) { rule in
            rule.monthDay = 15
            rule.untilDate = try? self.date(2026, 6, 15)
        }

        let last = rule.nextDueDate(from: try date(2026, 5, 15, hour: 18))
        try assertTime(last, 2026, 6, 15, hour: 18, "结束日当天 18:00 那一期仍应生成")
        XCTAssertNil(rule.nextDueDate(from: try date(2026, 6, 15, hour: 18)), "再往后越过结束日，不再生成")
    }

    /// 日期面板的默认值是「一个月后的此刻」，带着选规则那一刻的时分；用户不重选直接保存就是这种值
    func test结束日带时分_当天那一期不被截掉() throws {
        let rule = makeRule(.monthly) { rule in
            rule.monthDay = 15
            rule.untilDate = try? self.date(2026, 6, 15, hour: 9, minute: 30)
        }

        let last = rule.nextDueDate(from: try date(2026, 5, 15, hour: 18))
        try assertTime(last, 2026, 6, 15, hour: 18, "钟点晚于结束日的时分，当天那一期仍应生成")
        XCTAssertNil(rule.nextDueDate(from: try date(2026, 6, 15, hour: 18)), "再往后越过结束日，不再生成")
    }
}

// MARK: - 重复任务完成语义（2026-12-22 审计 H-007 / H-025 / H-028 / H-051 回归锁定）
//
// 覆盖：所有完成入口对重复任务都生成下一期、取消完成收回下一期、下一期字段继承、重复次数端到端。

@MainActor
final class RepeatingTaskCompletionTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: TodoRepository!
    private var calendar: Calendar { Calendar.current }

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["TodoTask", "CheckItem", "RepeatRule", "TodoList", "TodoFolder", "TodoTag", "RecycleBinBatch"])
        repo = TodoRepository(context: context)
        CoreDataTestSupport.retain(repo)
    }

    // MARK: - 夹具

    /// 相对今天第 daysFromNow 天的某个钟点
    private func date(daysFromNow: Int, hour: Int, minute: Int = 0) throws -> Date {
        let day = try XCTUnwrap(calendar.date(byAdding: .day, value: daysFromNow, to: calendar.startOfDay(for: Date())))
        return try XCTUnwrap(calendar.date(byAdding: .minute, value: hour * 60 + minute, to: day))
    }

    @discardableResult
    private func makeRepeatingTask(
        title: String,
        dueDate: Date,
        type: RepeatType = .daily,
        untilCount: Int? = nil
    ) throws -> TodoTask {
        let task = try repo.createTask(title: title, dueDate: dueDate)
        _ = try repo.createRepeatRule(type: type, for: task, untilCount: untilCount)
        return task
    }

    private func tasksTitled(_ title: String) throws -> [TodoTask] {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(format: "title == %@", title)
        return try context.fetch(request)
    }

    /// 同名任务里唯一未完成的那一条（重复链的当前期）
    private func openOccurrence(titled title: String) throws -> TodoTask {
        try XCTUnwrap(tasksTitled(title).filter { !$0.completed }.first, "应有且只有一条未完成的「\(title)」")
    }

    private func checkItems(of task: TodoTask) -> [CheckItem] {
        (task.checkItems?.allObjects as? [CheckItem] ?? []).sorted { $0.order < $1.order }
    }

    // MARK: - H-007 所有完成入口都生成下一期

    /// 完成入口全集。视图闭包与私有方法无法在单测直接触发，以其落到的仓库 / Core 方法为代表，
    /// 与源码调用处一一对应——哪个入口改调了别的方法，这里同步改。
    private enum CompletionEntry: CaseIterable {
        case chatTaskCard          // Views/Chat/MessageBubbleView.swift onToggleTask → toggleTaskCompletion
        case goalProgressRow       // Views/Goals/GoalProgressScrollSection.swift taskStepRow → toggleTaskCompletion
        case matterPlanRow         // Views/Matter/MatterDetailView.swift v2Toggle → toggleTaskCompletion
        case voiceMarkCompleted    // Services/AI/TaskVoiceActionEngine.swift 语音改任务「标记完成」→ toggleTaskCompletion
        case voiceRestoreSnapshot  // Services/AI/TaskVoiceActionEngine.swift 撤销语音改动 → toggleTaskCompletion
        case voiceCompleteIntent   // Services/AI/IntentRouter.swift handleCompleteTask → completeTask
        case focusComplete         // Services/Focus/FocusIntegration.swift completeTask(id:)
        case strongReminderSheet   // Views/Components/StrongReminderArrivalSheet.swift performComplete → completeTask
        case widget                // HoloWidgets/HoloWidgetIntents.swift → TodoCompletionCore.toggle
        case taskListCoordinator   // 任务列表 / 详情 / Today 的统一完成协调层
        case taskCardFallback      // Views/Tasks/TaskCardView.swift 搜索页等不走撤回的场景
        case notificationButton    // 通知「完成」按钮

        func complete(
            _ task: TodoTask,
            repo: TodoRepository,
            context: NSManagedObjectContext,
            coordinator: HoloTaskCompletionCoordinator
        ) throws {
            switch self {
            case .chatTaskCard, .goalProgressRow, .matterPlanRow, .voiceMarkCompleted, .voiceRestoreSnapshot:
                _ = try repo.toggleTaskCompletion(task)
            case .voiceCompleteIntent, .strongReminderSheet:
                _ = try repo.completeTask(task)
            case .focusComplete:
                FocusIntegration.completeTask(id: task.id, repository: repo)
            case .widget:
                _ = try TodoCompletionCore.toggle(task, in: context)
            case .taskListCoordinator:
                coordinator.requestCompletion(taskID: task.id, source: .taskList, in: repo)
                coordinator.confirmNow(in: repo)
            case .taskCardFallback, .notificationButton:
                _ = try repo.completeRepeatingTask(task)
            }
        }
    }

    func test所有完成入口_重复任务完成都生成下一期() throws {
        let coordinator = HoloTaskCompletionCoordinator()
        CoreDataTestSupport.retain(coordinator)

        for entry in CompletionEntry.allCases {
            let title = "每天喝八杯水·\(entry)"
            let task = try makeRepeatingTask(title: title, dueDate: try date(daysFromNow: -12, hour: 9, minute: 37))
            let ruleID = task.repeatRule?.id

            try entry.complete(task, repo: repo, context: context, coordinator: coordinator)

            let next = try? openOccurrence(titled: title)
            XCTAssertTrue(task.completed, "\(entry)：当前期应已完成")
            XCTAssertNotNil(next, "\(entry)：完成重复任务后应生成下一期")
            XCTAssertNil(task.repeatRule, "\(entry)：规则应从当前期移走")
            XCTAssertEqual(next?.repeatRule?.id, ruleID, "\(entry)：同一条规则接力到下一期")
            XCTAssertEqual(
                next?.dueDate, try date(daysFromNow: 0, hour: 9, minute: 37),
                "\(entry)：逾期多期才完成，下一期应落回今天并保留原钟点"
            )
            XCTAssertEqual(try tasksTitled(title).count, 2, "\(entry)：当前期 + 下一期，不多不少")
        }
    }

    /// 统一入口对已完成的任务幂等：完成时间不被刷新、不再生成下一期
    func test对已完成任务再点完成_不做任何动作() throws {
        let repeating = try makeRepeatingTask(title: "每天喝水", dueDate: try date(daysFromNow: 0, hour: 9))
        let plain = try repo.createTask(title: "一次性任务")

        _ = try repo.completeTask(repeating)
        try repo.completeTask(plain)
        let repeatingCompletedAt = repeating.completedAt
        let plainCompletedAt = plain.completedAt

        XCTAssertFalse(try repo.completeTask(repeating), "已完成的重复任务再次完成应无动作")
        try repo.completeTask(plain)

        XCTAssertEqual(repeating.completedAt, repeatingCompletedAt, "重复任务的完成时间不应被刷新")
        XCTAssertEqual(plain.completedAt, plainCompletedAt, "普通任务的完成时间不应被刷新")
        XCTAssertEqual(try tasksTitled("每天喝水").count, 2, "不应再生成一条下一期")
        XCTAssertEqual(try tasksTitled("一次性任务").count, 1)
    }

    // MARK: - H-028 取消完成收回下一期

    /// 取消完成入口：列表 / 详情 / 对话卡片 / 目标详情 / 事项详情走 toggle；看板 / 记录页 / 对话助手走 uncomplete；小组件走 Core
    private enum UncompletionEntry: CaseIterable {
        case listAndDetailToggle
        case kanbanUncomplete
        case widget

        func uncomplete(_ task: TodoTask, repo: TodoRepository, context: NSManagedObjectContext) throws {
            switch self {
            case .listAndDetailToggle:
                _ = try repo.toggleTaskCompletion(task)
            case .kanbanUncomplete:
                try repo.uncompleteTask(task)
            case .widget:
                _ = try TodoCompletionCore.toggle(task, in: context)
            }
        }
    }

    func test取消完成重复任务_收回规则_不多出同名任务() throws {
        for entry in UncompletionEntry.allCases {
            let title = "每周写周报·\(entry)"
            let task = try makeRepeatingTask(title: title, dueDate: try date(daysFromNow: 0, hour: 15))
            let rule = task.repeatRule
            _ = try repo.completeTask(task)
            let nextID = try openOccurrence(titled: title).id

            try entry.uncomplete(task, repo: repo, context: context)

            let remaining = try tasksTitled(title)
            XCTAssertFalse(task.completed, "\(entry)：应回到未完成")
            XCTAssertNil(task.completedAt, "\(entry)：完成时间应清空")
            XCTAssertTrue(task.repeatRule === rule, "\(entry)：规则应收回本期")
            XCTAssertEqual(remaining.count, 1, "\(entry)：取消完成后不应多出同名任务")
            XCTAssertFalse(remaining.contains { $0.id == nextID }, "\(entry)：本次生成的下一期应移除")
        }
    }

    func test下一期已被动过_取消完成上一期不收回它() throws {
        let touches: [(String, (TodoTask) throws -> Void)] = [
            ("完成", { [self] next in _ = try repo.completeTask(next) }),
            ("改备注", { [self] next in try repo.updateTask(next, description: "这一期多写一句") }),
            ("加子任务", { [self] next in _ = try repo.addCheckItem(title: "新步骤", to: next, order: 0) }),
            // 下面两种改动不更新任务的更新时间，只能靠子任务逐条比对认出来
            ("改子任务标题", { [self] next in
                try repo.updateCheckItemTitle(try XCTUnwrap(checkItems(of: next).first), newTitle: "改过的步骤")
            }),
            ("子任务排序", { [self] next in
                try repo.updateCheckItemOrder(Array(checkItems(of: next).reversed()))
            }),
        ]

        for (label, touch) in touches {
            let title = "每周写周报·已\(label)"
            let task = try makeRepeatingTask(title: title, dueDate: try date(daysFromNow: 0, hour: 15))
            _ = try repo.addCheckItem(title: "第一步", to: task, order: 0)
            _ = try repo.addCheckItem(title: "第二步", to: task, order: 1)
            _ = try repo.completeTask(task)
            let next = try openOccurrence(titled: title)
            let nextID = next.id
            try touch(next)
            // 用户改完之后的样子：不论收不收回，都不该被抹掉
            let checklistAfterTouch = checkItems(of: next).map(\.title)

            try repo.uncompleteTask(task)

            XCTAssertFalse(task.completed, label)
            XCTAssertNil(task.repeatRule, "\(label)：下一期已被动过，规则不收回")
            let kept = try tasksTitled(title).first { $0.id == nextID }
            XCTAssertNotNil(kept, "\(label)：下一期已是一条独立任务，应保留")
            XCTAssertEqual(
                kept.map { checkItems(of: $0).map(\.title) }, checklistAfterTouch,
                "\(label)：用户在下一期上做过的改动应原样保留"
            )
        }
    }

    /// 上一期带子任务（其中一项完成前已勾）：下一期原样带着、全部未勾，判定为没被动过，正常收回
    func test上一期带子任务_下一期原样未动_仍正常收回() throws {
        let title = "每周复盘·带清单"
        let task = try makeRepeatingTask(title: title, dueDate: try date(daysFromNow: 0, hour: 15))
        _ = try repo.addCheckItem(title: "收集数据", to: task, order: 0)
        let second = try repo.addCheckItem(title: "写初稿", to: task, order: 1)
        try repo.toggleCheckItem(second)
        let rule = task.repeatRule
        _ = try repo.completeTask(task)
        let next = try openOccurrence(titled: title)
        XCTAssertEqual(checkItems(of: next).map(\.title), ["收集数据", "写初稿"], "下一期原样带着子任务")
        XCTAssertTrue(checkItems(of: next).allSatisfy { !$0.isChecked }, "重建为待办")

        try repo.uncompleteTask(task)

        XCTAssertTrue(task.repeatRule === rule, "下一期没被动过，规则收回本期")
        XCTAssertEqual(try openOccurrences(titled: title).count, 1, "只回到本期这一条")
    }

    // MARK: - H-025 下一期继承

    func test下一期继承备注清单标签目标时间段子任务与提醒() throws {
        let folder = try repo.createFolder(name: "工作")
        let list = try repo.createList(name: "周报", folder: folder)
        let tag = context.insertTestObject(TodoTag.self)
        tag.id = UUID()
        tag.name = "例行"
        tag.color = "#64748B"
        tag.createdAt = Date()
        let goal = context.insertTestObject(Goal.self)
        goal.id = UUID()
        goal.title = "持续输出"
        goal.domain = "work"
        goal.status = "active"
        goal.source = "manual"
        goal.allowAIContext = false
        goal.proactiveNudge = false
        goal.goalKind = "binary"
        goal.createdAt = Date()
        goal.updatedAt = Date()

        let title = "每周写周报"
        let task = try repo.createTask(
            title: title,
            description: "含进展、风险、下周计划",
            list: list,
            importance: .p1,
            urgencyMode: .p3,
            dueDate: try date(daysFromNow: 0, hour: 18),
            isAllDay: false,
            reminders: [TaskReminder(offsetMinutes: 60)],
            plannedStart: try date(daysFromNow: 0, hour: 14),
            plannedEnd: try date(daysFromNow: 0, hour: 16),
            timeWindow: .evening
        )
        _ = try repo.addCheckItem(title: "收集数据", to: task, order: 0)
        _ = try repo.addCheckItem(title: "写初稿", to: task, order: 1)
        let lastStep = try repo.addCheckItem(title: "发给主管", to: task, order: 2)
        try repo.toggleCheckItem(lastStep)
        task.addToTags([tag])
        task.goal = goal
        task.postponedCount = 2
        try context.save()
        _ = try repo.createRepeatRule(type: .daily, for: task)

        _ = try repo.completeTask(task)

        let next = try openOccurrence(titled: title)
        XCTAssertEqual(next.desc, "含进展、风险、下周计划", "备注带到下一期")
        XCTAssertTrue(next.list === list, "清单归属带到下一期")
        XCTAssertTrue(next.goal === goal, "目标关联带到下一期")
        XCTAssertEqual(next.tags as? Set<TodoTag>, [tag], "标签带到下一期")
        XCTAssertEqual(next.importance, .p1, "重要性带到下一期")
        XCTAssertEqual(next.urgencyMode, .p3, "手动紧急方式带到下一期")
        XCTAssertEqual(next.remindersArray.map(\.offsetMinutes), [60], "提醒设置带到下一期")
        XCTAssertEqual(next.timeWindowRaw, TaskTimeWindow.evening.rawValue, "模糊时段带到下一期")
        XCTAssertEqual(next.dueDate, try date(daysFromNow: 1, hour: 18), "下一期截止日按规则推进一天")
        XCTAssertEqual(next.plannedStart, try date(daysFromNow: 1, hour: 14), "计划开始时间随截止日平移、钟点不变")
        XCTAssertEqual(next.plannedEnd, try date(daysFromNow: 1, hour: 16), "计划结束时间随截止日平移、钟点不变")
        XCTAssertEqual(checkItems(of: next).map(\.title), ["收集数据", "写初稿", "发给主管"], "子任务整份带过去、顺序一致")
        XCTAssertTrue(checkItems(of: next).allSatisfy { !$0.isChecked }, "下一期子任务重建为待办")
        XCTAssertTrue(checkItems(of: task).allSatisfy(\.isChecked), "当前期子任务仍按原规则全部勾上")
        XCTAssertEqual(next.postponedCount, 0, "延期计数不带到下一期")
        XCTAssertNil(next.actualDurationMinutes, "实际用时是当期记录，不带到下一期")
        XCTAssertFalse(next.completed)
        XCTAssertNil(next.completedAt)
    }

    // MARK: - H-051 重复 N 次后结束（端到端）

    func test重复三次_第三次完成后不再生成_收回下一期时恢复剩余次数() throws {
        let title = "每周复盘"
        let first = try makeRepeatingTask(title: title, dueDate: try date(daysFromNow: 0, hour: 20), untilCount: 3)
        XCTAssertEqual(first.repeatRule?.untilCount, 3)

        XCTAssertTrue(try repo.completeTask(first), "第 1 期完成，生成第 2 期")
        let second = try openOccurrence(titled: title)
        XCTAssertEqual(second.repeatRule?.untilCount, 2, "剩余期数随规则递减")

        XCTAssertTrue(try repo.completeTask(second), "第 2 期完成，生成第 3 期")
        let third = try openOccurrence(titled: title)
        XCTAssertEqual(third.repeatRule?.untilCount, 1, "第 3 期是最后一期")

        try repo.uncompleteTask(second)
        XCTAssertEqual(second.repeatRule?.untilCount, 2, "收回第 3 期，剩余次数恢复")
        XCTAssertEqual(try tasksTitled(title).count, 2)

        XCTAssertTrue(try repo.completeTask(second), "再次完成第 2 期，重新生成第 3 期")
        let thirdAgain = try openOccurrence(titled: title)
        XCTAssertFalse(try repo.completeTask(thirdAgain), "第 3 期是最后一期，完成后不再生成")
        XCTAssertTrue(try tasksTitled(title).allSatisfy(\.completed), "不再有未完成的下一期")
        XCTAssertEqual(try tasksTitled(title).count, 3, "共出现 3 期")
    }

    // MARK: - 强提醒接力

    /// 强提醒按任务 id 记在本机：下一期要重新登记才会在下一期响；收回下一期时登记一并撤掉。
    /// 用独立的开关库，不读写真实的强提醒登记（与仓库注入测试上下文同一思路）。
    func test下一期接力强提醒开关() throws {
        guard StrongReminderScheduler.isPlatformSupported else {
            throw XCTSkip("当前系统不支持强提醒（需 iOS 26）")
        }
        let suiteName = "com.holo.tests.strongReminderInherit.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = StrongReminderStore(defaults: defaults)
        CoreDataTestSupport.retain(store, defaults)
        let inheritingRepo = TodoRepository(context: context, strongReminderStore: store)
        CoreDataTestSupport.retain(inheritingRepo)

        let title = "每天吃药"
        let task = try inheritingRepo.createTask(title: title, dueDate: try date(daysFromNow: 0, hour: 8))
        _ = try inheritingRepo.createRepeatRule(type: .daily, for: task)
        store.setTaskEnabled(task.id, enabled: true)

        _ = try inheritingRepo.completeTask(task)
        let next = try openOccurrence(titled: title)
        XCTAssertTrue(store.isTaskEnabled(next.id), "下一期应接力强提醒开关")
        // 下一期随后会被移除，id 先取出——已删除并保存的托管对象不能再读属性
        let nextID = next.id

        try inheritingRepo.uncompleteTask(task)
        XCTAssertFalse(store.isTaskEnabled(nextID), "收回下一期，它的强提醒登记应撤掉")
    }

    // MARK: - 提醒取消

    /// 记录仓库发起的「按任务 id 取消提醒」请求（真实通知中心需要系统授权，测试宿主验证不了）
    private final class RecordingRepository: TodoRepository {
        private(set) var cancelledTaskIDs: [UUID] = []

        override func cancelReminders(taskIDs: [UUID]) {
            cancelledTaskIDs.append(contentsOf: taskIDs)
        }
    }

    /// 取消完成收回下一期时，要对被收回的那一条发起提醒取消
    func test取消完成收回下一期_对下一期发起取消提醒() throws {
        let recording = RecordingRepository(context: context)
        CoreDataTestSupport.retain(recording)
        let title = "每周写周报·提醒"
        let task = try recording.createTask(title: title, dueDate: try date(daysFromNow: 0, hour: 15))
        _ = try recording.createRepeatRule(type: .daily, for: task)
        _ = try recording.completeTask(task)
        let nextID = try openOccurrence(titled: title).id
        XCTAssertTrue(recording.cancelledTaskIDs.isEmpty, "完成本身不按 id 批量取消")

        try recording.uncompleteTask(task)

        XCTAssertEqual(recording.cancelledTaskIDs, [nextID], "被收回的下一期应发起提醒取消")
    }

    // MARK: - 切换入口交出需要取消提醒的那一条

    /// 桌面小组件走这个入口：它要靠结果里带的那一条任务去取消提醒
    func test切换入口_交出需要取消提醒的那一条() throws {
        let plain = try repo.createTask(title: "一次性任务·切换")
        guard case .completed(let plainNext) = try TodoCompletionCore.toggle(plain, in: context) else {
            return XCTFail("未完成任务切换后应为完成")
        }
        XCTAssertNil(plainNext, "普通任务不生成下一期")
        guard case .uncompleted(let plainRemoved) = try TodoCompletionCore.toggle(plain, in: context) else {
            return XCTFail("已完成任务再切换应为取消完成")
        }
        XCTAssertNil(plainRemoved, "普通任务没有被收回的下一期")

        let title = "每天吃药·切换"
        let task = try makeRepeatingTask(title: title, dueDate: try date(daysFromNow: 0, hour: 8))
        guard case .completed(let generatedNext) = try TodoCompletionCore.toggle(task, in: context) else {
            return XCTFail("未完成的重复任务切换后应为完成")
        }
        let nextID = try XCTUnwrap(generatedNext).id

        guard case .uncompleted(let removedNextID) = try TodoCompletionCore.toggle(task, in: context) else {
            return XCTFail("已完成的重复任务再切换应为取消完成")
        }
        XCTAssertEqual(removedNextID, nextID, "应交出被收回的下一期 id，供调用方取消它的提醒")
    }

    // MARK: - 结束日当天的那一期（端到端）

    /// 「每天 18:00，直到明天」：明天那一期会生成，完成它之后不再生成。
    /// 结束日取日期面板选出来的零点——按秒比会把明天 18:00 那一期提前截掉
    func test结束日当天的那一期仍会生成_之后不再生成() throws {
        let title = "每天背单词"
        let first = try repo.createTask(title: title, dueDate: try date(daysFromNow: 0, hour: 18))
        _ = try repo.createRepeatRule(type: .daily, for: first, untilDate: try date(daysFromNow: 1, hour: 0))

        XCTAssertTrue(try repo.completeTask(first), "明天在结束日当天，这一期应生成")
        let second = try openOccurrence(titled: title)
        XCTAssertEqual(second.dueDate, try date(daysFromNow: 1, hour: 18))

        XCTAssertFalse(try repo.completeTask(second), "后天越过结束日，不再生成")
    }

    // MARK: - 下一期有同 id 副本行

    /// 另一台设备也完成了同一期、各生成了一份下一期，同步回来就是两条同 id、各带一条规则的行。
    /// 分不清哪一条是本次生成的，两条都不动（保持原状，不替用户删）
    func test下一期有同id副本行且都带规则_命中两条候选_不收回任何一条() throws {
        let title = "每周复盘·副本"
        let task = try makeRepeatingTask(title: title, dueDate: try date(daysFromNow: 0, hour: 15))
        let rule = task.repeatRule
        _ = try repo.completeTask(task)
        let next = try openOccurrence(titled: title)
        let copy = makeSameIDCopy(of: next, carryingRule: true)
        try context.save()

        try repo.uncompleteTask(task)

        XCTAssertNil(task.repeatRule, "两条候选分不清，规则不收回")
        XCTAssertTrue(next.repeatRule === rule, "原规则仍留在它生成的那条上，两条候选都原样留着")
        XCTAssertNotNil(copy.repeatRule, "两条候选都原样留着")
        XCTAssertEqual(try openOccurrences(titled: title).filter { $0 !== task }.count, 2, "两条下一期都没被删")
    }

    /// 副本行不带规则（规则同一时刻只能挂在一期上）：候选只有一条，正常收回；副本行原样留着
    func test下一期有同id副本行但副本不带规则_只收回带规则的那一条() throws {
        let title = "每周复盘·孤儿副本"
        let task = try makeRepeatingTask(title: title, dueDate: try date(daysFromNow: 0, hour: 15))
        let rule = task.repeatRule
        _ = try repo.completeTask(task)
        let next = try openOccurrence(titled: title)
        let nextID = next.id
        _ = makeSameIDCopy(of: next, carryingRule: false)
        try context.save()

        try repo.uncompleteTask(task)

        XCTAssertTrue(task.repeatRule === rule, "候选唯一，规则收回本期")
        let remainingCopies = try openOccurrences(titled: title).filter { $0.id == nextID }
        XCTAssertEqual(remainingCopies.count, 1, "带规则的那条被收回，不带规则的副本行留着")
        XCTAssertNil(remainingCopies.first?.repeatRule, "副本行不带规则")
    }

    /// 造一条与 `original` 同 id、同创建时刻的副本行
    private func makeSameIDCopy(of original: TodoTask, carryingRule: Bool) -> TodoTask {
        let copy = TodoTask.create(
            in: context,
            title: original.title,
            desc: original.desc,
            priority: original.taskPriority,
            importance: original.importance,
            urgencyMode: original.urgencyMode,
            dueDate: original.dueDate,
            isAllDay: original.isAllDay
        )
        copy.id = original.id
        copy.createdAt = original.createdAt
        copy.updatedAt = original.createdAt
        if carryingRule {
            copy.repeatRule = RepeatRule.create(in: context, type: .daily, task: copy)
        }
        return copy
    }

    /// 同名任务里所有未完成的（重复链的当前期，含副本行）
    private func openOccurrences(titled title: String) throws -> [TodoTask] {
        try tasksTitled(title).filter { !$0.completed }
    }
}
