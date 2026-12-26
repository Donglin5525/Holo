//
//  LocalIntentFastPathTests.swift
//  HoloTests
//
//  P1/P2 本地确定性快通道单测：覆盖习惯打卡、简单建任务、完成任务、简单记账的正例与反例防误判。
//

import XCTest
@testable import Holo

@MainActor
final class LocalIntentFastPathTests: XCTestCase {

    private var fixedDate: Date {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 11
        comps.day = 28
        comps.hour = 10
        comps.minute = 0
        return Calendar.current.date(from: comps)!
    }

    private func makeSnapshot(
        habits: [LocalIntentFastPathSnapshot.HabitCandidate] = [
            .init(name: "俯卧撑", isNumericType: false, unitText: ""),
            .init(name: "喝水", isNumericType: true, unitText: "ml"),
            .init(name: "跑步", isNumericType: true, unitText: "公里")
        ],
        tasks: [LocalIntentFastPathSnapshot.TaskCandidate] = [
            .init(title: "买牛奶"),
            .init(title: "提交报销单"),
            .init(title: "周报整理"),
            .init(title: "周报发送")
        ],
        accounts: [String] = ["招商银行信用卡", "微信零钱", "支付宝"],
        projects: [String] = ["日本旅行"],
        categoryResolver: (@MainActor (String) async -> (primary: String, sub: String)?)? = { note in
            switch note {
            case "咖啡", "星巴克": return ("餐饮", "饮品")
            case "打车": return ("交通", "打车")
            case "午饭": return ("餐饮", "午餐")
            default: return nil
            }
        }
    ) -> LocalIntentFastPathSnapshot {
        LocalIntentFastPathSnapshot(
            activeHabits: habits,
            activeTasks: tasks,
            accountNames: accounts,
            activeProjectNames: projects,
            referenceDate: fixedDate,
            resolveExpenseCategory: categoryResolver
        )
    }

    // MARK: - P1 习惯打卡

    func testHabitCheckInPositiveCases() async {
        let snapshot = makeSnapshot()

        let b1 = await LocalIntentFastPath.match(text: "俯卧撑打卡", snapshot: snapshot)
        XCTAssertEqual(b1?.first?.intent, .checkIn)
        XCTAssertEqual(b1?.first?.extractedData?["habitName"], "俯卧撑")
        XCTAssertEqual(b1?.first?.routeSource, "local_fast_path")

        let b2 = await LocalIntentFastPath.match(text: "打卡俯卧撑", snapshot: snapshot)
        XCTAssertEqual(b2?.first?.intent, .checkIn)
        XCTAssertEqual(b2?.first?.extractedData?["habitName"], "俯卧撑")

        let b3 = await LocalIntentFastPath.match(text: "喝水 500ml", snapshot: snapshot)
        XCTAssertEqual(b3?.first?.intent, .checkIn)
        XCTAssertEqual(b3?.first?.extractedData?["habitName"], "喝水")
        XCTAssertEqual(b3?.first?.extractedData?["value"], "500")
        XCTAssertEqual(b3?.first?.extractedData?["unit"], "ml")

        let b4 = await LocalIntentFastPath.match(text: "跑步5公里", snapshot: snapshot)
        XCTAssertEqual(b4?.first?.intent, .checkIn)
        XCTAssertEqual(b4?.first?.extractedData?["habitName"], "跑步")
        XCTAssertEqual(b4?.first?.extractedData?["value"], "5")
        XCTAssertEqual(b4?.first?.extractedData?["unit"], "公里")
    }

    func testHabitCheckInFallbackCases() async {
        let snapshot = makeSnapshot()

        // 未匹配已有习惯
        let unknown = await LocalIntentFastPath.match(text: "冥想打卡", snapshot: snapshot)
        XCTAssertNil(unknown)

        // 历史补卡回退云端
        let past = await LocalIntentFastPath.match(text: "昨天俯卧撑打卡", snapshot: snapshot)
        XCTAssertNil(past)

        // 数值型习惯没给数值回退云端
        let missingVal = await LocalIntentFastPath.match(text: "喝水打卡", snapshot: snapshot)
        XCTAssertNil(missingVal)

        // 疑问/情绪回退云端
        let question = await LocalIntentFastPath.match(text: "今天俯卧撑打卡了吗？", snapshot: snapshot)
        XCTAssertNil(question)
    }

    // MARK: - P1 简单建任务

    func testCreateTaskPositiveCases() async {
        let snapshot = makeSnapshot()

        let b1 = await LocalIntentFastPath.match(text: "提醒我明天下午3点复查", snapshot: snapshot)
        XCTAssertEqual(b1?.first?.intent, .createTask)
        XCTAssertEqual(b1?.first?.extractedData?["title"], "复查")
        XCTAssertEqual(b1?.first?.extractedData?["dueDate"], "2026-11-29 15:00")

        let b2 = await LocalIntentFastPath.match(text: "明天下午去打球", snapshot: snapshot)
        XCTAssertEqual(b2?.first?.intent, .createTask)
        XCTAssertEqual(b2?.first?.extractedData?["title"], "去打球")
        XCTAssertEqual(b2?.first?.extractedData?["dueDate"], "2026-11-29")

        let b3 = await LocalIntentFastPath.match(text: "记得买猫粮", snapshot: snapshot)
        XCTAssertEqual(b3?.first?.intent, .createTask)
        XCTAssertEqual(b3?.first?.extractedData?["title"], "买猫粮")
    }

    func testExplicitReminderUsesTheSpokenClock() async throws {
        let snapshot = makeSnapshot()
        let cases = [
            ("明天早上8点50提醒我交材料", "2026-11-29 08:50"),
            ("提醒我明天早上8点50分交材料", "2026-11-29 08:50"),
            ("明天早上8：50请提醒我交材料", "2026-11-29 08:50"),
            ("提醒我明天早上8点半交材料", "2026-11-29 08:30")
        ]
        for (input, expected) in cases {
            let batch = await LocalIntentFastPath.match(text: input, snapshot: snapshot)
            let item = try XCTUnwrap(batch?.first, input)
            let data = try XCTUnwrap(item.extractedData, input)
            XCTAssertEqual(item.intent, .createTask, input)
            XCTAssertEqual(data["title"], "交材料", input)
            XCTAssertEqual(data["dueDate"], expected, input)
            XCTAssertEqual(data["reminderDate"], expected, input)

            let (dueDate, hasTime) = TaskPendingDefaults.effectiveDueDate(data: data, originalInput: input)
            let reminders = TaskPendingDefaults.effectiveReminders(data: data, dueDate: dueDate, hasTime: hasTime)
            let triggerDate = try XCTUnwrap(reminders?.first?.triggerDate, input)
            XCTAssertEqual(reminders?.count, 1, input)
            XCTAssertEqual(TaskPendingDefaults.formatUserDueDate(triggerDate, hasTime: true), expected, input)
        }
    }

    func testTimedTaskWithoutReminderRequestKeepsTheDefault() async throws {
        let snapshot = makeSnapshot()
        let cases = [
            ("明天早上8点50交材料", "交材料", "2026-11-29 08:50"),
            ("明天早上8点50个俯卧撑", "50个俯卧撑", "2026-11-29 08:00")
        ]
        for (input, expectedTitle, expectedDate) in cases {
            let batch = await LocalIntentFastPath.match(text: input, snapshot: snapshot)
            let data = try XCTUnwrap(batch?.first?.extractedData, input)
            XCTAssertEqual(batch?.first?.intent, .createTask, input)
            XCTAssertEqual(data["title"], expectedTitle, input)
            XCTAssertEqual(data["dueDate"], expectedDate, input)
            XCTAssertNil(data["reminderDate"], input)

            let (dueDate, hasTime) = TaskPendingDefaults.effectiveDueDate(data: data, originalInput: input)
            let reminders = TaskPendingDefaults.effectiveReminders(data: data, dueDate: dueDate, hasTime: hasTime)
            XCTAssertEqual(reminders?.first?.offsetMinutes, 15, input)
            XCTAssertNil(reminders?.first?.triggerDate, input)
        }
    }

    func testCreateTaskFallbackCases() async {
        let snapshot = makeSnapshot()

        // 重复规则必须回退云端走 taskRepeat parser
        let repeatTask = await LocalIntentFastPath.match(text: "提醒我每天晚上10点吃药", snapshot: snapshot)
        XCTAssertNil(repeatTask)

        // 多动作复合句回退云端
        let multi = await LocalIntentFastPath.match(text: "明天下午3点复查，顺便买牛奶", snapshot: snapshot)
        XCTAssertNil(multi)

        let separateReminder = await LocalIntentFastPath.match(text: "明天9点开会8点50提醒我", snapshot: snapshot)
        XCTAssertNil(separateReminder)

        // 过去式陈述句不得误建任务
        let pastStmt = await LocalIntentFastPath.match(text: "今天中午已经吃了拉面", snapshot: snapshot)
        XCTAssertNil(pastStmt)

        // 规划类问句不得误建任务
        let plan = await LocalIntentFastPath.match(text: "帮我规划一下明天的安排", snapshot: snapshot)
        XCTAssertNil(plan)

        // 改期/排期类指令绝对不得被本地快通道误建为新任务（必须回退云端 AI 更新已有任务）
        let rescheduleSnapshot = makeSnapshot(tasks: [
            .init(title: "客户投诉报表-数字人需求撰写"),
            .init(title: "提交报销单"),
            .init(title: "周报整理")
        ])
        let rescheduleCases = [
            "客户投诉报表任务排到明天11点",
            "客户投诉报表的任务排到明天11点",
            "客户投诉报表 明天11点",
            "周报整理顺延到明天",
            "提交报销单延到周五",
            "把报销单提前到下午3点",
            "提交报销单移到明早9点",
            "客户投诉报表放到明天上午"
        ]
        for input in rescheduleCases {
            let result = await LocalIntentFastPath.match(text: input, snapshot: rescheduleSnapshot)
            XCTAssertNil(result, "改期或已有任务指代不应被本地快通道新建任务：\(input)")
        }

        // 过去式陈述 / 习惯模糊打卡 / 今日无钟点陈述绝对不得被本地快通道误建为新任务
        let habitSnapshot = makeSnapshot(habits: [
            .init(name: "猫咪换水", isNumericType: false, unitText: ""),
            .init(name: "背单词", isNumericType: false, unitText: ""),
            .init(name: "健身", isNumericType: false, unitText: "")
        ])
        let pastOrHabitCases = [
            "今天给猫换水了",
            "今天给猫换水",
            "今天去健身房了",
            "今天心情不错",
            "今天背完单词了",
            "明天要降温了"
        ]
        for input in pastOrHabitCases {
            let result = await LocalIntentFastPath.match(text: input, snapshot: habitSnapshot)
            XCTAssertNil(result, "过去式/习惯打卡/今日陈述不应被本地快通道误建任务：\(input)")
        }
    }

    // MARK: - P1 完成任务

    func testCompleteTaskPositiveAndFallbackCases() async {
        let snapshot = makeSnapshot()

        let b1 = await LocalIntentFastPath.match(text: "完成买牛奶", snapshot: snapshot)
        XCTAssertEqual(b1?.first?.intent, .completeTask)
        XCTAssertEqual(b1?.first?.extractedData?["taskKeyword"], "买牛奶")

        let b2 = await LocalIntentFastPath.match(text: "提交报销单搞定了", snapshot: snapshot)
        XCTAssertEqual(b2?.first?.intent, .completeTask)
        XCTAssertEqual(b2?.first?.extractedData?["taskKeyword"], "提交报销单")

        // 模糊多命中（周报整理 + 周报发送）必须回退云端
        let ambiguous = await LocalIntentFastPath.match(text: "完成周报", snapshot: snapshot)
        XCTAssertNil(ambiguous)

        // 否定句不得误判
        let negated = await LocalIntentFastPath.match(text: "买牛奶还没完成", snapshot: snapshot)
        XCTAssertNil(negated)
    }

    // MARK: - P2 简单记账

    func testSimpleExpensePositiveCases() async {
        let snapshot = makeSnapshot()

        let b1 = await LocalIntentFastPath.match(text: "咖啡 28", snapshot: snapshot)
        XCTAssertEqual(b1?.first?.intent, .recordExpense)
        XCTAssertEqual(b1?.first?.extractedData?["amount"], "28")
        XCTAssertEqual(b1?.first?.extractedData?["note"], "咖啡")
        XCTAssertEqual(b1?.first?.extractedData?["primaryCategory"], "餐饮")
        XCTAssertEqual(b1?.first?.extractedData?["subCategory"], "饮品")

        let b2 = await LocalIntentFastPath.match(text: "打车 35.5", snapshot: snapshot)
        XCTAssertEqual(b2?.first?.intent, .recordExpense)
        XCTAssertEqual(b2?.first?.extractedData?["amount"], "35.5")
        XCTAssertEqual(b2?.first?.extractedData?["primaryCategory"], "交通")

        let b3 = await LocalIntentFastPath.match(text: "午饭花了 42", snapshot: snapshot)
        XCTAssertEqual(b3?.first?.intent, .recordExpense)
        XCTAssertEqual(b3?.first?.extractedData?["amount"], "42")
        XCTAssertEqual(b3?.first?.extractedData?["note"], "午饭")
        XCTAssertEqual(b3?.first?.extractedData?["subCategory"], "午餐")
    }

    func testSimpleExpenseFallbackCases() async {
        let snapshot = makeSnapshot()

        // 分类不明确 → 回退云端，绝不落待分类
        let unknownCat = await LocalIntentFastPath.match(text: "杂七杂八东西 88", snapshot: snapshot)
        XCTAssertNil(unknownCat)

        // 退款 / 分期 / 收入 / AA → 回退云端
        let refund = await LocalIntentFastPath.match(text: "咖啡退款 28", snapshot: snapshot)
        XCTAssertNil(refund)
        let installment = await LocalIntentFastPath.match(text: "买电脑分期 6000", snapshot: snapshot)
        XCTAssertNil(installment)

        // 提及具体账户或项目 → 回退云端
        let accountMention = await LocalIntentFastPath.match(text: "支付宝咖啡 28", snapshot: snapshot)
        XCTAssertNil(accountMention)
        let projectMention = await LocalIntentFastPath.match(text: "日本旅行咖啡 28", snapshot: snapshot)
        XCTAssertNil(projectMention)

        // 多数字/多笔复合句 → 回退云端
        let multiNum = await LocalIntentFastPath.match(text: "2杯咖啡 56", snapshot: snapshot)
        XCTAssertNil(multiNum)
        let multiItem = await LocalIntentFastPath.match(text: "咖啡 28 打车 35", snapshot: snapshot)
        XCTAssertNil(multiItem)

        // 历史日期 → 回退云端
        let pastDay = await LocalIntentFastPath.match(text: "昨天咖啡 28", snapshot: snapshot)
        XCTAssertNil(pastDay)
    }

    // MARK: - 全局防误判护栏

    func testGlobalGuardrailsBlockChatAndComplexInputs() async {
        let snapshot = makeSnapshot()

        let cases = [
            "今天好累不想做俯卧撑打卡",
            "最近消费怎么这么高？",
            "咖啡 28，顺便提醒我明天复查",
            "把明天下午3点的复查改到后天"
        ]
        for input in cases {
            let result = await LocalIntentFastPath.match(text: input, snapshot: snapshot)
            XCTAssertNil(result, "不应命中本地快通道：\(input)")
        }
    }

    // MARK: - 凌晨 12 点换算、次日顺延、过期拦截与强提醒放行

    func testEarlyMorningTwelveHourParsing() {
        let ref = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 18, minute: 13))!

        let c1 = NLDateParser.parse("今天凌晨 12:20", referenceDate: ref)
        XCTAssertEqual(Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: c1!),
                       DateComponents(year: 2026, month: 12, day: 20, hour: 0, minute: 20))

        let c2 = NLDateParser.parse("明天凌晨12点半", referenceDate: ref)
        XCTAssertEqual(Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: c2!),
                       DateComponents(year: 2026, month: 12, day: 21, hour: 0, minute: 30))

        let c3 = NLDateParser.parse("今天半夜12点", referenceDate: ref)
        XCTAssertEqual(Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: c3!),
                       DateComponents(year: 2026, month: 12, day: 20, hour: 0, minute: 0))

        let c4 = NLDateParser.parse("今天深夜11点", referenceDate: ref)
        XCTAssertEqual(Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: c4!),
                       DateComponents(year: 2026, month: 12, day: 20, hour: 23, minute: 0))
    }

    func testEarlyMorningFutureRollover() {
        let evening = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 18, minute: 13))!
        let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12, minute: 20))!
        let midnight = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 0, minute: 20))!
        let twoAM = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 2, minute: 0))!
        let earlyNow = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 0, minute: 5))!
        let yesterdayTwoAM = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 2, minute: 0))!

        // 上游误把「凌晨 12:20」算成中午 12:20 → 修正为次日 00:20
        let fixedFromNoon = NLDateParser.adjustEarlyMorningFutureRollover(
            date: noon,
            originalInput: "提醒我今天凌晨 12:20 下楼充电",
            referenceDate: evening
        )
        XCTAssertEqual(Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fixedFromNoon),
                       DateComponents(year: 2026, month: 12, day: 21, hour: 0, minute: 20))

        // 18:13 说「今天凌晨 2 点」→ 次日 02:00
        let rolledTwoAM = NLDateParser.adjustEarlyMorningFutureRollover(
            date: twoAM,
            originalInput: "提醒我今天凌晨 2 点抢票",
            referenceDate: evening
        )
        XCTAssertEqual(Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: rolledTwoAM),
                       DateComponents(year: 2026, month: 12, day: 21, hour: 2, minute: 0))

        // 00:05 说「今天凌晨 12:20」→ 当天 00:20（尚未过去）
        let stayToday = NLDateParser.adjustEarlyMorningFutureRollover(
            date: midnight,
            originalInput: "提醒我今天凌晨 12:20 下楼充电",
            referenceDate: earlyNow
        )
        XCTAssertEqual(Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: stayToday),
                       DateComponents(year: 2026, month: 12, day: 20, hour: 0, minute: 20))

        // 过去日期词「昨天凌晨 2 点」绝不顺延
        let keepYesterday = NLDateParser.adjustEarlyMorningFutureRollover(
            date: yesterdayTwoAM,
            originalInput: "昨天凌晨 2 点睡的",
            referenceDate: evening
        )
        XCTAssertEqual(keepYesterday, yesterdayTwoAM)
    }

    func testFastPathStrongReminderPassthroughAndEarlyMorningTask() async {
        let evening = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 18, minute: 13))!
        let eveningSnapshot = LocalIntentFastPathSnapshot(
            activeHabits: [],
            activeTasks: [],
            accountNames: [],
            activeProjectNames: [],
            referenceDate: evening,
            resolveExpenseCategory: nil
        )

        // 含「强提醒」「闹钟提醒」的句子放行云端 AI
        let strong1 = await LocalIntentFastPath.match(text: "提醒我今天凌晨 12:20 下楼充电强提醒", snapshot: eveningSnapshot)
        XCTAssertNil(strong1)
        let strong2 = await LocalIntentFastPath.match(text: "明天早上7点闹钟提醒我起床", snapshot: eveningSnapshot)
        XCTAssertNil(strong2)
        // 输入法同音误写「抢提醒」同样放行，不许被本地通道当成任务名
        let strong3 = await LocalIntentFastPath.match(text: "今天早上8:50提醒我带耳机去公司抢提醒", snapshot: eveningSnapshot)
        XCTAssertNil(strong3)

        // 无强提醒但含「今天凌晨 12:20」→ 剥离时间词并顺延到次日 00:20
        let rolled = await LocalIntentFastPath.match(text: "提醒我今天凌晨 12:20 下楼充电", snapshot: eveningSnapshot)
        XCTAssertEqual(rolled?.first?.intent, .createTask)
        XCTAssertEqual(rolled?.first?.extractedData?["title"], "下楼充电")
        XCTAssertEqual(rolled?.first?.extractedData?["dueDate"], "2026-12-21 00:20")
        XCTAssertEqual(rolled?.first?.extractedData?["reminderDate"], "2026-12-21 00:20")

        // 18:13 说「今天上午9点开会」已过期 → 不静默创建，返回 nil 回退云端
        let expiredToday = await LocalIntentFastPath.match(text: "提醒我今天上午9点开会", snapshot: eveningSnapshot)
        XCTAssertNil(expiredToday)

        // 常规参考时间 10:00 下「明天凌晨3点半看球」→ 标题干净、时间正确
        let morningSnapshot = makeSnapshot()
        let tomorrowEarly = await LocalIntentFastPath.match(text: "提醒我明天凌晨3点半看球", snapshot: morningSnapshot)
        XCTAssertEqual(tomorrowEarly?.first?.intent, .createTask)
        XCTAssertEqual(tomorrowEarly?.first?.extractedData?["title"], "看球")
        XCTAssertEqual(tomorrowEarly?.first?.extractedData?["dueDate"], "2026-11-29 03:30")
    }

    // MARK: - 2026-12-26 审计交接回归：P0 弹层防循环 + P1 时间解析与意图误触发

    func testContentFittedSheetLogicNeverFallsBackToMeasuredHeightWhenCallerProvidesHeight() {
        // 即使 providedHeight 为 nil（如首帧或空列表），measuresContent == false 也绝不读 measuredHeight
        XCTAssertNil(
            HoloContentFittedSheetLogic.resolveHeight(
                measuresContent: false,
                measuredHeight: 780,
                providedHeight: nil,
                topInset: 44
            )
        )
        XCTAssertEqual(
            HoloContentFittedSheetLogic.resolveHeight(
                measuresContent: false,
                measuredHeight: 780,
                providedHeight: 220,
                topInset: 44
            ),
            264
        )
        // 亚像素抖动 (< 1pt) 必须被过滤，防 detent 反复震荡
        XCTAssertFalse(HoloContentFittedSheetLogic.shouldApplyHeight(264.4, lastApplied: 264.0))
        XCTAssertTrue(HoloContentFittedSheetLogic.shouldApplyHeight(265.0, lastApplied: 264.0))

        // 习惯补录选择弹层：空态、首帧未测到行高、实测行高均返回有限正高度
        XCTAssertEqual(HabitRetroactivePickerMetrics.contentHeight(rowCount: 0, measuredRowHeight: 0), 220)
        XCTAssertEqual(HabitRetroactivePickerMetrics.contentHeight(rowCount: 1, measuredRowHeight: 0), 118)
        XCTAssertEqual(HabitRetroactivePickerMetrics.contentHeight(rowCount: 3, measuredRowHeight: 60), 240)
    }

    func testNLDateParserNextWeek49GridAndChineseClocks() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        cal.firstWeekday = 2 // 周一为一周起点

        let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
        let dayFmt = DateFormatter()
        dayFmt.calendar = cal
        dayFmt.timeZone = cal.timeZone
        dayFmt.dateFormat = "yyyy-MM-dd"

        // 2026-12-21（周一）至 2026-12-27（周日）每天 09:00 说「下周一..下周日」，49 格必须全部落在 2026-12-28..2027-01-03
        let expectedNextWeekDays = [
            "2026-12-28", "2026-12-29", "2026-12-30", "2026-12-31",
            "2027-01-01", "2027-01-02", "2027-01-03"
        ]
        for refOffset in 0..<7 {
            let ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 21 + refOffset, hour: 9, minute: 0))!
            for (targetIdx, wd) in weekdays.enumerated() {
                let parsed = NLDateParser.parse("下周\(wd)下午3点", referenceDate: ref, calendar: cal)
                XCTAssertNotNil(parsed, "refOffset=\(refOffset) target=下周\(wd)")
                if let parsed {
                    XCTAssertEqual(dayFmt.string(from: parsed), expectedNextWeekDays[targetIdx], "refOffset=\(refOffset) target=下周\(wd)")
                    XCTAssertEqual(cal.component(.hour, from: parsed), 15)
                }
            }
        }

        // 周二 2026-12-22 21:30 专项边界
        let tue = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 21, minute: 30))!
        let dtFmt = DateFormatter()
        dtFmt.calendar = cal
        dtFmt.timeZone = cal.timeZone
        dtFmt.dateFormat = "yyyy-MM-dd HH:mm"

        XCTAssertEqual(NLDateParser.parse("明天上午十点", referenceDate: tue, calendar: cal).map { dtFmt.string(from: $0) }, "2026-12-23 10:00")
        XCTAssertEqual(NLDateParser.parse("明晚八点", referenceDate: tue, calendar: cal).map { dtFmt.string(from: $0) }, "2026-12-23 20:00")
        XCTAssertEqual(NLDateParser.parse("后天下午三点半", referenceDate: tue, calendar: cal).map { dtFmt.string(from: $0) }, "2026-12-24 15:30")
        XCTAssertEqual(NLDateParser.parse("星期天晚上十二点", referenceDate: tue, calendar: cal).map { dtFmt.string(from: $0) }, "2026-12-28 00:00")
        XCTAssertEqual(NLDateParser.parse("前天", referenceDate: tue, calendar: cal).map { dayFmt.string(from: $0) }, "2026-12-20")
        XCTAssertEqual(NLDateParser.parse("大前天", referenceDate: tue, calendar: cal).map { dayFmt.string(from: $0) }, "2026-12-19")
        XCTAssertEqual(NLDateParser.parse("明儿早上八点", referenceDate: tue, calendar: cal).map { dtFmt.string(from: $0) }, "2026-12-23 08:00")
        XCTAssertEqual(NLDateParser.parse("月底", referenceDate: tue, calendar: cal).map { dayFmt.string(from: $0) }, "2026-12-31")
        XCTAssertEqual(NLDateParser.parse("月底最后一天的前一天", referenceDate: tue, calendar: cal).map { dayFmt.string(from: $0) }, "2026-12-30")
        XCTAssertEqual(NLDateParser.parse("下个月最后一个工作日", referenceDate: tue, calendar: cal).map { dayFmt.string(from: $0) }, "2027-01-29")
        XCTAssertEqual(NLDateParser.parse("下下个礼拜五", referenceDate: tue, calendar: cal).map { dayFmt.string(from: $0) }, "2027-01-08")
        // 适配器前天/大前天同步支持
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("前天", referenceDate: tue), "2026-12-20")
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("大前天", referenceDate: tue), "2026-12-19")
    }

    func testFastPathAuditRegressionsAndReminderOnlyUpdatePreservesDueDate() async {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        cal.firstWeekday = 2
        let tue = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 21, minute: 30))!
        let snapshot = LocalIntentFastPathSnapshot(
            activeHabits: [],
            activeTasks: [],
            accountNames: [],
            activeProjectNames: [],
            referenceDate: tue,
            resolveExpenseCategory: nil
        )

        // 1. 中文数字钟点必须保留时刻
        let tsk003 = await LocalIntentFastPath.match(text: "提醒我明天上午十点开会", snapshot: snapshot)
        XCTAssertEqual(tsk003?.first?.extractedData?["dueDate"], "2026-12-23 10:00")
        XCTAssertEqual(tsk003?.first?.extractedData?["reminderDate"], "2026-12-23 10:00")
        XCTAssertEqual(tsk003?.first?.extractedData?["title"], "开会")

        let tsk004 = await LocalIntentFastPath.match(text: "提醒我明晚八点给妈打电话", snapshot: snapshot)
        XCTAssertEqual(tsk004?.first?.extractedData?["dueDate"], "2026-12-23 20:00")

        let tsk005 = await LocalIntentFastPath.match(text: "后天下午三点半去取快递", snapshot: snapshot)
        XCTAssertEqual(tsk005?.first?.extractedData?["dueDate"], "2026-12-24 15:30")

        // 2. 下周三必须是 2026-12-30（而非明天 12-23）
        let tsk010 = await LocalIntentFastPath.match(text: "下周三下午和李总吃饭", snapshot: snapshot)
        XCTAssertEqual(tsk010?.first?.extractedData?["dueDate"], "2026-12-30")

        // 3. 显式「提醒我 + 未来日期（无钟点）」带默认 09:00 提醒
        let tsk008 = await LocalIntentFastPath.match(text: "提醒我后天带身份证", snapshot: snapshot)
        XCTAssertEqual(tsk008?.first?.extractedData?["dueDate"], "2026-12-24")
        XCTAssertEqual(tsk008?.first?.extractedData?["reminderDate"], "2026-12-24 09:00")

        // 4. 记一下：前缀不得残留在标题里
        let tho010 = await LocalIntentFastPath.match(text: "记一下：周五开会", snapshot: snapshot)
        XCTAssertEqual(tho010?.first?.extractedData?["title"], "开会")

        // 5. 无内容提醒、陈述句、消费表达绝不误建成任务
        let tsk023 = await LocalIntentFastPath.match(text: "明天下午三点提醒我", snapshot: snapshot)
        XCTAssertNil(tsk023)
        let voice008 = await LocalIntentFastPath.match(text: "星期天晚上十二点提醒我", snapshot: snapshot)
        XCTAssertNil(voice008)
        let voice015 = await LocalIntentFastPath.match(text: "我明天没空", snapshot: snapshot)
        XCTAssertNil(voice015)
        let voice001 = await LocalIntentFastPath.match(text: "先别记", snapshot: snapshot)
        XCTAssertNil(voice001)
        let fin006 = await LocalIntentFastPath.match(text: "早上买包子豆浆12", snapshot: snapshot)
        XCTAssertNil(fin006)

        // 6. TSK-033：只改提醒时不得修改原任务截止时间
        let updateDue = TaskPendingDefaults.resolveUpdateDueDate(
            data: ["taskKeyword": "周会", "enableReminder": "true"],
            originalInput: "明天的周会提醒提前半小时"
        )
        XCTAssertNil(updateDue.dueDate)
        XCTAssertFalse(updateDue.hasTime)
    }
}
