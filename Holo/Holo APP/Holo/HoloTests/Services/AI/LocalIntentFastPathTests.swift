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
}
