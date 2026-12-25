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

    func testVoiceRenameTitle() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "洗车", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: false, hasReminders: false)
        let plan = TaskVoiceActionEngine.plan(transcript: "把标题改成去4S店洗车打蜡", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let mutation) = plan else {
            return XCTFail("Expected mutate plan, got \(plan)")
        }
        XCTAssertEqual(mutation.newTitle, "去4S店洗车打蜡")
    }

    func testVoiceRelativeShiftDays() {
        let originalDue = makeDate(dayOffset: 1) // 2026-12-10
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "洗车", desc: nil, dueDate: originalDue, isAllDay: true, isImportant: false, hasReminders: false)
        let plan = TaskVoiceActionEngine.plan(transcript: "往后挪3天", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let mutation) = plan, let newDate = mutation.newDueDate else {
            return XCTFail("Expected shifted date")
        }
        XCTAssertEqual(calendar.component(.day, from: newDate), 13)
    }

    func testVoiceWeekendAndMonthEnd() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "整理发票", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: false, hasReminders: false)

        let weekendPlan = TaskVoiceActionEngine.plan(transcript: "挪到周末", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let m1) = weekendPlan, let sat = m1.newDueDate else {
            return XCTFail("Expected weekend date")
        }
        XCTAssertEqual(calendar.component(.weekday, from: sat), 7) // 周六

        let monthEndPlan = TaskVoiceActionEngine.plan(transcript: "改到月底", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let m2) = monthEndPlan, let end = m2.newDueDate else {
            return XCTFail("Expected month end date")
        }
        XCTAssertEqual(calendar.component(.day, from: end), 31)
    }

    func testVoiceDowngradeImportance() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "开家长会", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: true, hasReminders: true)
        let plan = TaskVoiceActionEngine.plan(transcript: "算了不重要了，关闭提醒", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let mutation) = plan else {
            return XCTFail("Expected mutate plan")
        }
        XCTAssertTrue(mutation.clearImportant)
        XCTAssertFalse(mutation.setImportant)
        XCTAssertTrue(mutation.disableReminder)
    }

    @MainActor
    func testGenericVoiceActionCenterExecutesUndoClosure() async {
        var restored = false
        let receipt = HoloVoiceReceipt(
            title: "已修改",
            subtitle: nil,
            suggestsNotificationSettings: false,
            undoAction: {
                restored = true
            }
        )
        HoloVoiceActionCenter.shared.show(receipt, duration: 10)
        XCTAssertNotNil(HoloVoiceActionCenter.shared.activeReceipt)
        HoloVoiceActionCenter.shared.undoCurrent()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(restored)
        XCTAssertNil(HoloVoiceActionCenter.shared.activeReceipt)
    }

    func testLongUnmatchedTaskEditDoesNotHijackToChat() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "洗车", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: false, hasReminders: false)
        // 超过 10 字但不是开放式求助的模糊语音，绝不擅自踢去 HoloAI 对话页
        let plan = TaskVoiceActionEngine.plan(transcript: "嗯这个地方稍微调整一下吧先看看", target: target, now: fixedNow, calendar: calendar)
        guard case .unclear = plan else {
            return XCTFail("Expected unclear staying in-place, got \(plan)")
        }
    }

    func testTransactionVoiceComboEdit() {
        let currentDate = makeDate(dayOffset: 0)
        let plan = TransactionVoiceActionEngine.plan(
            transcript: "金额改成 38.5，改到昨天，备注改成瑞幸拿铁，分类改成餐饮",
            currentDate: currentDate,
            now: fixedNow,
            calendar: calendar
        )
        guard case .mutate(let mutation) = plan else {
            return XCTFail("Expected transaction mutate, got \(plan)")
        }
        XCTAssertEqual(mutation.newAmount, Decimal(string: "38.5"))
        XCTAssertEqual(mutation.newNote, "瑞幸拿铁")
        XCTAssertEqual(mutation.newCategoryKeyword, "餐饮")
        XCTAssertNotNil(mutation.newDate)
        if let d = mutation.newDate {
            XCTAssertEqual(calendar.component(.day, from: d), 8) // fixedNow 为 12-09，昨天为 12-08
        }
    }

    func testTransactionVoiceDeleteRequiresConfirmation() {
        let plan = TransactionVoiceActionEngine.plan(
            transcript: "把这笔账单删掉吧",
            currentDate: fixedNow,
            now: fixedNow,
            calendar: calendar
        )
        XCTAssertEqual(plan, .confirmDelete)
    }

    func testTransactionVoiceChineseAmountNormalization() {
        let plan1 = TransactionVoiceActionEngine.plan(
            transcript: "这笔其实是四十五块五",
            currentDate: fixedNow,
            now: fixedNow,
            calendar: calendar
        )
        guard case .mutate(let m1) = plan1 else {
            return XCTFail("Expected mutate for 四十五块五, got \(plan1)")
        }
        XCTAssertEqual(m1.newAmount, Decimal(string: "45.5"))

        let plan2 = TransactionVoiceActionEngine.plan(
            transcript: "金额改成两百元",
            currentDate: fixedNow,
            now: fixedNow,
            calendar: calendar
        )
        guard case .mutate(let m2) = plan2 else {
            return XCTFail("Expected mutate for 两百元, got \(plan2)")
        }
        XCTAssertEqual(m2.newAmount, Decimal(string: "200"))
    }

    func testCrossModuleDigestIncludesAnniversaryTaskAndHabit() {
        let tasks = [
            TaskQuerySourceTask(id: UUID(), title: "洗车", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, completed: false, completedAt: nil, isHighPriority: false, reminderSummary: nil, listName: nil)
        ]
        let habits = [
            TaskQuerySourceHabit(id: UUID(), name: "早起喝温水", isCompletedToday: false, streakDays: 12)
        ]
        let anniversaries = [
            TaskQuerySourceAnniversary(id: UUID(), title: "妈妈生日", occurrenceDate: makeDate(dayOffset: 1), reminderText: "已设提醒")
        ]

        let filter = TaskQueryEngine.parseFilter(extractedData: nil, originalInput: "明天有什么安排、习惯和纪念日要留意？")
        XCTAssertTrue(filter.includeHabits)
        XCTAssertTrue(filter.includeAnniversaries)

        let payload = TaskQueryEngine.buildPayload(
            filter: filter,
            tasks: tasks,
            habits: habits,
            anniversaries: anniversaries,
            now: fixedNow,
            calendar: calendar
        )
        XCTAssertEqual(payload.sections.count, 3)
        XCTAssertEqual(payload.sections[0].id, "anniversaries")
        XCTAssertEqual(payload.sections[0].items.first?.title, "妈妈生日")
        XCTAssertEqual(payload.heroValue, "3")
    }

    func testVoiceSetQuadrantDoFirstAndScheduleTime() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "准备季度汇报", desc: nil, dueDate: nil, isAllDay: true, isImportant: false, hasReminders: false)

        let p1 = TaskVoiceActionEngine.plan(transcript: "改成优先处理", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let m1) = p1 else { return XCTFail("Expected mutate for 优先处理") }
        XCTAssertEqual(m1.targetImportance, .p1)
        XCTAssertEqual(m1.targetUrgencyMode, .p1)
        XCTAssertEqual(m1.targetQuadrantName, TaskQuadrant.doFirst.displayTitle)

        let p2 = TaskVoiceActionEngine.plan(transcript: "这个属于重要不紧急", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let m2) = p2 else { return XCTFail("Expected mutate for 重要不紧急") }
        XCTAssertEqual(m2.targetImportance, .p1)
        XCTAssertEqual(m2.targetUrgencyMode, .p3)
        XCTAssertEqual(m2.targetQuadrantName, TaskQuadrant.scheduleTime.displayTitle)
    }

    func testVoiceSetQuadrantBatchReviewAndReturnToUnclassified() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "整理报销单", desc: nil, dueDate: nil, isAllDay: true, isImportant: false, hasReminders: false)

        let p3 = TaskVoiceActionEngine.plan(transcript: "放进集中处理", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let m3) = p3 else { return XCTFail("Expected mutate for 集中处理") }
        XCTAssertEqual(m3.targetImportance, .p3)
        XCTAssertEqual(m3.targetUrgencyMode, .p1)

        let p4 = TaskVoiceActionEngine.plan(transcript: "不重要不紧急，稍后再看", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let m4) = p4 else { return XCTFail("Expected mutate for 不重要不紧急") }
        XCTAssertEqual(m4.targetImportance, .p3)
        XCTAssertEqual(m4.targetUrgencyMode, .p3)

        let p5 = TaskVoiceActionEngine.plan(transcript: "移回待确认", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let m5) = p5 else { return XCTFail("Expected mutate for 移回待确认") }
        XCTAssertEqual(m5.targetImportance, .unknown)
        XCTAssertEqual(m5.targetUrgencyMode, .unknown)
    }

    func testTaskLastMileCompletionTodayAndList() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "整理季度总结", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: false, hasReminders: false)

        let pDone = TaskVoiceActionEngine.plan(transcript: "这条标记完成", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let mDone) = pDone else { return XCTFail("Expected mutate for 标记完成") }
        XCTAssertEqual(mDone.markCompleted, true)

        let pToday = TaskVoiceActionEngine.plan(transcript: "加入今日安排，移到工作清单", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let mToday) = pToday else { return XCTFail("Expected mutate for 今日安排与清单") }
        XCTAssertEqual(mToday.todayPlanAction, true)
        XCTAssertEqual(mToday.targetListKeyword, "工作")
    }

    func testTaskLastMilePlannedTimeRange() {
        let target = TaskVoiceTargetSnapshot(id: UUID(), title: "写方案", desc: nil, dueDate: makeDate(dayOffset: 1), isAllDay: true, isImportant: false, hasReminders: false)
        let plan = TaskVoiceActionEngine.plan(transcript: "安排在明天下午2点到4点做", target: target, now: fixedNow, calendar: calendar)
        guard case .mutate(let m) = plan, let start = m.plannedStart, let end = m.plannedEnd else {
            return XCTFail("Expected planned time range")
        }
        XCTAssertEqual(calendar.component(.hour, from: start), 14)
        XCTAssertEqual(calendar.component(.hour, from: end), 16)
    }

    func testTransactionLastMileAccountAndType() {
        let plan = TransactionVoiceActionEngine.plan(
            transcript: "这笔是用招行信用卡付的，其实是收入",
            currentDate: fixedNow,
            now: fixedNow,
            calendar: calendar
        )
        guard case .mutate(let m) = plan else {
            return XCTFail("Expected mutate for account and type")
        }
        XCTAssertEqual(m.newAccountKeyword, "招行信用卡")
        XCTAssertEqual(m.newType, .income)
    }

    func testVoicePreviewItemSelectionToggle() {
        var item = HoloVoicePreviewItem(id: UUID(), title: "洗车", detail: "明天", isSelected: true)
        XCTAssertTrue(item.isSelected)
        item.isSelected.toggle()
        XCTAssertFalse(item.isSelected)
    }
}
