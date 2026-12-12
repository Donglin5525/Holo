//
//  TaskQueryAndVoiceActionTests.swift
//  HoloTests
//
//  覆盖通用任务查询引擎（TaskQueryEngine）与任务原地语音操控引擎（TaskVoiceActionEngine）
//  的所有核心场景与边界条件。
//

import XCTest
@testable import Holo

final class TaskQueryAndVoiceActionTests: XCTestCase {

    private var calendar: Calendar!
    private var fixedNow: Date!

    override func setUp() {
        super.setUp()
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.firstWeekday = 2 // 周一为一周起始
        // 固定基准时间：2026-12-09（周三）10:00
        fixedNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 10, minute: 0))!
    }

    private func makeDate(dayOffset: Int, hour: Int = 0, minute: Int = 0) -> Date {
        let base = calendar.startOfDay(for: fixedNow)
        let day = calendar.date(byAdding: .day, value: dayOffset, to: base)!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    // MARK: - 1. 通用任务查询引擎测试

    func testTomorrowQueryFiltersPreciselyAndSeparatesOverdue() {
        let tasks = [
            TaskQuerySourceTask(id: UUID(), title: "洗车", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, completed: false, completedAt: nil, isHighPriority: false, reminderSummary: nil, listName: nil),
            TaskQuerySourceTask(id: UUID(), title: "开家长会", desc: nil, dueDate: makeDate(dayOffset: 1, hour: 14, minute: 30), isAllDay: false, completed: false, completedAt: nil, isHighPriority: true, reminderSummary: "13:30 提醒", listName: nil),
            TaskQuerySourceTask(id: UUID(), title: "给妈妈寄体检报告", desc: nil, dueDate: makeDate(dayOffset: -2), isAllDay: true, completed: false, completedAt: nil, isHighPriority: false, reminderSummary: nil, listName: nil),
            TaskQuerySourceTask(id: UUID(), title: "下周复查", desc: nil, dueDate: makeDate(dayOffset: 6), isAllDay: true, completed: false, completedAt: nil, isHighPriority: false, reminderSummary: nil, listName: nil)
        ]

        let filter = TaskQueryEngine.parseFilter(extractedData: nil, originalInput: "明天还有哪些事要做？")
        XCTAssertEqual(filter.timeScope, .tomorrow)
        XCTAssertEqual(filter.statusScope, .pending)

        let payload = TaskQueryEngine.buildPayload(filter: filter, tasks: tasks, now: fixedNow, calendar: calendar)
        XCTAssertFalse(payload.isEmpty)
        XCTAssertEqual(payload.heroValue, "2")
        XCTAssertEqual(payload.sections.count, 1)
        XCTAssertEqual(payload.sections[0].items.map(\.title), ["开家长会", "洗车"]) // 重要优先
        XCTAssertEqual(payload.overdueItems.count, 1)
        XCTAssertEqual(payload.overdueItems[0].title, "给妈妈寄体检报告")
        XCTAssertTrue(payload.overdueItems[0].isOverdue)

        // JSON 持久化往返校验
        let json = payload.toJSONString()
        XCTAssertNotNil(json)
        XCTAssertEqual(TaskQueryCardPayload.fromJSONString(json), payload)
    }

    func testKeywordFilterQueryWithProgressRatio() {
        let tasks = [
            TaskQuerySourceTask(id: UUID(), title: "确认全屋装修橱柜复尺", desc: nil, dueDate: makeDate(dayOffset: 2), isAllDay: true, completed: false, completedAt: nil, isHighPriority: true, reminderSummary: nil, listName: "装修"),
            TaskQuerySourceTask(id: UUID(), title: "买装修美缝材料", desc: nil, dueDate: makeDate(dayOffset: -1), isAllDay: true, completed: true, completedAt: makeDate(dayOffset: -1), isHighPriority: false, reminderSummary: nil, listName: "装修"),
            TaskQuerySourceTask(id: UUID(), title: "洗车", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, completed: false, completedAt: nil, isHighPriority: false, reminderSummary: nil, listName: nil)
        ]

        let filter = TaskQueryEngine.parseFilter(extractedData: nil, originalInput: "跟装修有关还没搞定的有哪些？")
        XCTAssertEqual(filter.keyword, "装修")

        let payload = TaskQueryEngine.buildPayload(filter: filter, tasks: tasks, now: fixedNow, calendar: calendar)
        XCTAssertEqual(payload.heroValue, "1")
        XCTAssertEqual(payload.progressRatio ?? 0, 0.5, accuracy: 0.01)
        XCTAssertEqual(payload.sections.first?.items.map(\.title), ["确认全屋装修橱柜复尺"])
    }

    func testWeeklyStatsQueryComputesCompletionRate() {
        // fixedNow 为 2026-12-09 周三，本周为 12-07(周一) ~ 12-13(周日)
        let tasks = [
            TaskQuerySourceTask(id: UUID(), title: "周一复盘", desc: nil, dueDate: makeDate(dayOffset: -2), isAllDay: true, completed: true, completedAt: makeDate(dayOffset: -2), isHighPriority: false, reminderSummary: nil, listName: nil),
            TaskQuerySourceTask(id: UUID(), title: "周二提交周报", desc: nil, dueDate: makeDate(dayOffset: -1), isAllDay: true, completed: true, completedAt: makeDate(dayOffset: -1), isHighPriority: false, reminderSummary: nil, listName: nil),
            TaskQuerySourceTask(id: UUID(), title: "周三发版", desc: nil, dueDate: makeDate(dayOffset: 0), isAllDay: true, completed: true, completedAt: makeDate(dayOffset: 0), isHighPriority: false, reminderSummary: nil, listName: nil),
            TaskQuerySourceTask(id: UUID(), title: "周四开会", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, completed: false, completedAt: nil, isHighPriority: false, reminderSummary: nil, listName: nil)
        ]

        let filter = TaskQueryEngine.parseFilter(extractedData: nil, originalInput: "我这周任务完成得怎么样？")
        XCTAssertEqual(filter.timeScope, .thisWeek)
        XCTAssertTrue(filter.isStatsQuery)

        let payload = TaskQueryEngine.buildPayload(filter: filter, tasks: tasks, now: fixedNow, calendar: calendar)
        XCTAssertEqual(payload.heroValue, "75%")
        XCTAssertEqual(payload.progressRatio ?? 0, 0.75, accuracy: 0.01)
        XCTAssertEqual(payload.sections.first?.items.map(\.title), ["周四开会"])
    }

    func testMixedHabitAndTaskDigest() {
        let tasks = [
            TaskQuerySourceTask(id: UUID(), title: "洗车", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, completed: false, completedAt: nil, isHighPriority: false, reminderSummary: nil, listName: nil)
        ]
        let habits = [
            TaskQuerySourceHabit(id: UUID(), name: "早起喝温水", isCompletedToday: false, streakDays: 12)
        ]

        let filter = TaskQueryEngine.parseFilter(extractedData: nil, originalInput: "明天有什么待办和习惯要留意？")
        XCTAssertTrue(filter.includeHabits)

        let payload = TaskQueryEngine.buildPayload(filter: filter, tasks: tasks, habits: habits, now: fixedNow, calendar: calendar)
        XCTAssertEqual(payload.sections.count, 2)
        XCTAssertEqual(payload.heroValue, "2")
    }

    func testEmptyTomorrowStateProducesCleanEmptyCard() {
        let filter = TaskQueryEngine.parseFilter(extractedData: nil, originalInput: "明天还有哪些事要做？")
        let payload = TaskQueryEngine.buildPayload(filter: filter, tasks: [], now: fixedNow, calendar: calendar)
        XCTAssertTrue(payload.isEmpty)
        XCTAssertNotNil(payload.emptyTitle)
    }

    // MARK: - 2. 任务原地语音操控引擎测试

    func testVoiceMoveToSunday() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "洗车", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: false, hasReminders: false)
        let plan = TaskVoiceActionEngine.plan(transcript: "把洗车改到周日", target: target, now: fixedNow, calendar: calendar)

        guard case .mutate(let mutation) = plan else {
            return XCTFail("Expected mutate plan, got \(plan)")
        }
        XCTAssertNotNil(mutation.newDueDate)
        XCTAssertEqual(mutation.newIsAllDay, true)
        if let d = mutation.newDueDate {
            // 2026-12-09 周三 → 本周日为 2026-12-13 (weekday == 1)
            XCTAssertEqual(calendar.component(.weekday, from: d), 1)
        }
    }

    func testVoiceImportantOpensDefaultNineAMReminderForAllDayTask() {
        let dueTomorrow = makeDate(dayOffset: 1)
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "开家长会", desc: nil, dueDate: dueTomorrow, isAllDay: true, isImportant: false, hasReminders: false)
        let plan = TaskVoiceActionEngine.plan(transcript: "这个非常重要，帮我把推送打开", target: target, now: fixedNow, calendar: calendar)

        guard case .mutate(let mutation) = plan else {
            return XCTFail("Expected mutate plan")
        }
        XCTAssertTrue(mutation.setImportant)
        XCTAssertTrue(mutation.setHighPriority)
        XCTAssertTrue(mutation.enableReminder)

        let reminderCalc = TaskVoiceActionEngine.computeReminderUpdate(
            mutation: mutation,
            effectiveDueDate: dueTomorrow,
            effectiveIsAllDay: true,
            existingReminders: [],
            now: fixedNow,
            calendar: calendar
        )
        XCTAssertTrue(reminderCalc.usedDefaultNineAM)
        XCTAssertEqual(reminderCalc.reminders?.count, 1)
        if let trigger = reminderCalc.reminders?.first?.triggerDate {
            XCTAssertEqual(calendar.component(.hour, from: trigger), 9)
            XCTAssertEqual(calendar.component(.minute, from: trigger), 0)
        } else {
            XCTFail("Expected absolute 09:00 triggerDate for all-day task")
        }
    }

    func testVoiceComboCommandUpdatesDatePriorityAndRelativeReminder() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "开家长会", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: false, hasReminders: false)
        let plan = TaskVoiceActionEngine.plan(transcript: "改到周五下午3点，很重要，提前1小时提醒我", target: target, now: fixedNow, calendar: calendar)

        guard case .mutate(let mutation) = plan else {
            return XCTFail("Expected mutate plan")
        }
        XCTAssertNotNil(mutation.newDueDate)
        XCTAssertEqual(mutation.newIsAllDay, false)
        XCTAssertTrue(mutation.setImportant)
        XCTAssertTrue(mutation.enableReminder)
        XCTAssertEqual(mutation.reminderOffsetMinutes, 60)

        let reminderCalc = TaskVoiceActionEngine.computeReminderUpdate(
            mutation: mutation,
            effectiveDueDate: mutation.newDueDate,
            effectiveIsAllDay: false,
            existingReminders: [],
            now: fixedNow,
            calendar: calendar
        )
        XCTAssertFalse(reminderCalc.usedDefaultNineAM)
        XCTAssertEqual(reminderCalc.reminders?.first?.offsetMinutes, 60)
    }

    func testVoiceDeleteAlwaysRequiresConfirmation() {
        let taskID = UUID()
        let target = TaskVoiceTargetSnapshot(id: taskID, title: "洗车", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: false, hasReminders: false)
        let plan = TaskVoiceActionEngine.plan(transcript: "把这条任务删掉吧", target: target, now: fixedNow, calendar: calendar)
        XCTAssertEqual(plan, .confirmDelete(taskID: taskID, title: "洗车"))
    }

    func testVoiceOpenEndedConsultRoutesToNaturalChat() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "谈员工绩效和 AA 转正", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: true, hasReminders: false)
        let plan = TaskVoiceActionEngine.plan(transcript: "AA 的表现不好，明天想想怎么处理", target: target, now: fixedNow, calendar: calendar)
        guard case .openEndedConsult(let q) = plan else {
            return XCTFail("Expected openEndedConsult, got \(plan)")
        }
        XCTAssertTrue(q.contains("AA"))
    }
}
