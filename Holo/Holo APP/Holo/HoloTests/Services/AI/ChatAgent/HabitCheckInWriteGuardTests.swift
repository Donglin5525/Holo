//
//  HabitCheckInWriteGuardTests.swift
//  HoloTests
//
//  自由对话打卡复核（2026-12-25）：
//  1. 原句核对规则的边界：否定 / 计划 / 疑问 / 别名经确认 / 相同对象不代表相同行为；
//  2. 固定离线样本：raw/f_real.jsonl 里两版模型对 5 句输入实际下发的工具片段，
//     逐条经真实落库入口回放，断言最终记录集合——工具片段不是执行证明；
//  3. 回执拼文案：成功、部分成功、全部未写入、重试耗尽、纯查询互不影响；
//  4. 运行时纠偏闸只在用户表达了写入意图时允许一次；拦截类别可观测；
//  5. 合成 SSE 回放：孤立结束标签、跨片标签、混合正文、正常英文。
//  样本区由 docs/_common/plans/2026-12-25-Qwen关闭思考泄露对照实验/gen_replay_fixture.py 生成，勿手改。
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class HabitCheckInWriteGuardTests: XCTestCase {

    typealias Verdict = ChatAgentHabitWriteGuard.CheckInVerdict

    // MARK: - 1. 原句核对规则

    func test_原句核对_放行明确完成() {
        let cases: [(habit: String, text: String)] = [
            ("维生素", "吃完喂了猫吃了维生素"),
            ("维生素", "吃了维生素"),
            ("维生素", "早上吃了维生素"),
            ("维生素", "维生素吃了，但是忘了喂猫"),
            ("维生素", "吃了维生素没喂猫"),
            ("维生素", "吃了维生素明天要出差"),
            ("维生素", "吃了维生素，明天还要吃"),
            ("维生素", "吃了维生素没什么感觉"),
            ("猫咪换水", "给猫换了水"),
            ("维生素", "维生素打卡"),
            ("维生素", "帮我维生素签到"),
            ("维生素", "维生素 ok"),
            ("早起", "今天早起"),
            ("体重", "今天体重 72.4"),
            ("健身", "健身去了"),
            ("健身", "去健身了"),
            ("健身", "健身房去了"),
            ("跑步", "跑步五公里"),
            ("冥想", "冥想了一会儿"),
        ]
        for item in cases {
            XCTAssertEqual(
                ChatAgentHabitWriteGuard.checkInVerdict(habitName: item.habit, userText: item.text),
                .confirmed,
                "「\(item.text)」应放行 \(item.habit)"
            )
        }
    }

    func test_原句核对_拦下否定计划疑问与无关动作() {
        let cases: [(habit: String, text: String, verdict: Verdict)] = [
            // 相同对象不代表相同行为
            ("猫咪换水", "吃完喂了猫吃了维生素", .unverified),
            ("猫咪换水", "喂了猫", .unverified),
            ("猫咪换水", "换了猫砂", .unverified),
            // 没做
            ("维生素", "没吃维生素", .contradicted),
            ("维生素", "维生素忘了吃", .contradicted),
            ("维生素", "今天忙忘了，维生素还没吃", .contradicted),
            ("健身", "健身没去", .contradicted),
            ("体重", "没称体重", .contradicted),
            ("维生素", "取消维生素打卡", .contradicted),
            // 之后才做
            ("维生素", "待会吃维生素", .planned),
            ("维生素", "明天吃维生素", .planned),
            ("维生素", "想吃维生素再睡", .planned),
            ("维生素", "维生素晚点吃", .planned),
            ("健身", "吃完饭去健身", .planned),
            // 在问
            ("维生素", "吃了维生素吗", .questioned),
            ("维生素", "有没有吃维生素", .questioned),
            // 购买、存货、只念了个名字
            ("维生素", "买了维生素", .unverified),
            ("维生素", "为了维生素买了分装盒", .unverified),
            ("维生素", "维生素快吃完了", .unverified),
            ("维生素", "维生素", .unverified),
            ("早起", "早起", .unverified),
            ("维生素", "Today I took my 维生素", .unverified),
        ]
        for item in cases {
            XCTAssertEqual(
                ChatAgentHabitWriteGuard.checkInVerdict(habitName: item.habit, userText: item.text),
                item.verdict,
                "「\(item.text)」对 \(item.habit) 应判 \(item.verdict)"
            )
        }
    }

    func test_原句核对_先说没做后说做了以最后一句为准() {
        XCTAssertEqual(
            ChatAgentHabitWriteGuard.checkInVerdict(habitName: "维生素", userText: "维生素没吃，刚补吃了维生素"),
            .confirmed
        )
        XCTAssertEqual(
            ChatAgentHabitWriteGuard.checkInVerdict(habitName: "维生素", userText: "吃了维生素，不对，维生素没吃"),
            .contradicted
        )
    }

    func test_原句核对_别名和指代经上一轮确认后放行() {
        // 别名「维他命」在原句里对不上「维生素」：没有确认就是不放行
        XCTAssertEqual(
            ChatAgentHabitWriteGuard.checkInVerdict(habitName: "维生素", userText: "吃了维他命"),
            .unverified
        )
        // 上一轮问过、这一轮明确答复 → 放行；同一句话没有上一轮的确认 → 仍不放行
        XCTAssertEqual(
            ChatAgentHabitWriteGuard.checkInVerdict(habitName: "维生素", userText: "好的", contextConfirmed: true),
            .confirmed
        )
        XCTAssertEqual(
            ChatAgentHabitWriteGuard.checkInVerdict(habitName: "维生素", userText: "好的"),
            .unverified
        )
        // 否定答复与夹带别的诉求的长句都不算明确答复
        for text in ["不用了", "不要", "不打卡", "好的顺便记一笔咖啡", "好的，另外记一笔咖啡"] {
            XCTAssertFalse(ChatAgentHabitWriteGuard.isBareConfirmation(text), "「\(text)」不应被当成明确答复")
        }
        for text in ["好", "好的", "是的", "对", "嗯，打卡", "打卡", "要"] {
            XCTAssertTrue(ChatAgentHabitWriteGuard.isBareConfirmation(text), "「\(text)」应被当成明确答复")
        }
        // 光杆「打卡」只有在库里唯一一个活跃习惯时才有明确去向
        XCTAssertEqual(
            ChatAgentHabitWriteGuard.checkInVerdict(habitName: "维生素", userText: "打卡", isOnlyActiveHabit: true),
            .confirmed
        )
        XCTAssertEqual(
            ChatAgentHabitWriteGuard.checkInVerdict(habitName: "维生素", userText: "打卡"),
            .unverified
        )
    }

    func test_取消打卡_必须用户明确要取消() {
        XCTAssertTrue(ChatAgentHabitWriteGuard.userRequestedCancel("取消维生素打卡"))
        XCTAssertTrue(ChatAgentHabitWriteGuard.userRequestedCancel("刚点错了，撤回"))
        XCTAssertFalse(ChatAgentHabitWriteGuard.userRequestedCancel("吃了维生素"))
        XCTAssertFalse(ChatAgentHabitWriteGuard.userRequestedCancel(""))
    }

    func test_数值型习惯_核对数值与否定而不是习惯名() {
        // 对象由模型按语义归位（「抽了五根烟」→「戒烟」）：只看数值在不在原话里，以及否定 / 计划 / 疑问
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "5", userText: "记一下，今天抽了五根烟", contextConfirmed: false), .confirmed)
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "72.4", userText: "今天体重 72.4", contextConfirmed: false), .confirmed)
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "15", userText: "做了十五个", contextConfirmed: false), .confirmed)
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "20", userText: "二十个", contextConfirmed: false), .confirmed)
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "2", userText: "喝了两杯", contextConfirmed: false), .confirmed)
        // 数值得是完整的一个数：「十一」里没有「一」
        XCTAssertFalse(ChatAgentHabitWriteGuard.numberAppears(1, in: "十一"))
        XCTAssertFalse(ChatAgentHabitWriteGuard.numberAppears(15, in: "二十五"))
        XCTAssertFalse(ChatAgentHabitWriteGuard.numberAppears(105, in: "一百五"))
        // 否定、计划、在问：带了数值也不写
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "0", userText: "今天没抽烟", contextConfirmed: false), .contradicted)
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "3", userText: "明天抽3根", contextConfirmed: false), .planned)
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "3", userText: "今天抽了3根？", contextConfirmed: false), .questioned)
        // 数值不在原话里：不写；上一轮追问后的明确答复才放行
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "7", userText: "今天抽烟了", contextConfirmed: false), .unverified)
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "10", userText: "是的", contextConfirmed: true), .confirmed)
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "10", userText: "10支", contextConfirmed: true), .confirmed)
        XCTAssertEqual(ChatAgentHabitWriteGuard.numericRecordVerdict(valueText: "10", userText: "是的", contextConfirmed: false), .unverified)
    }

    func test_补卡_用户明确说了才执行() {
        XCTAssertTrue(ChatAgentHabitWriteGuard.userRequestedRetroactiveCheckIn("昨天维生素忘了打卡，帮我补上"))
        XCTAssertTrue(ChatAgentHabitWriteGuard.userRequestedRetroactiveCheckIn("补一下前天的维生素"))
        XCTAssertFalse(ChatAgentHabitWriteGuard.userRequestedRetroactiveCheckIn("今天没吃维生素"))
        XCTAssertFalse(ChatAgentHabitWriteGuard.userRequestedRetroactiveCheckIn(""))
    }

    /// 取消与补卡都不依赖库里有没有这个习惯：用户没说要取消 / 补卡，任何习惯都不动
    func test_取消与补卡_用户没说就不执行_且不依赖库内数据() async {
        let cancel = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "cancel_check_in", "target_keyword": "维生素"],
            toolCall: ChatAgentToolCall(id: "c1", name: "manage_life_records", arguments: #"{"action":"cancel_check_in"}"#),
            originalInput: "吃了维生素"
        )
        XCTAssertTrue(cancel.modelResultJSON.contains("\"status\":\"not_written\""), cancel.modelResultJSON)
        XCTAssertNil(cancel.writtenAction)

        let retroactive = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "retroactive_check_in", "target_keyword": "维生素"],
            toolCall: ChatAgentToolCall(id: "r1", name: "manage_life_records", arguments: #"{"action":"retroactive_check_in"}"#),
            originalInput: "今天没吃维生素"
        )
        XCTAssertTrue(retroactive.modelResultJSON.contains("\"status\":\"not_written\""), retroactive.modelResultJSON)
        XCTAssertNil(retroactive.writtenAction)
    }

    func test_口头声称识别_带宾语的句式也算() {
        XCTAssertTrue(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("已为「维生素」打卡。"))
        XCTAssertTrue(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("已为「猫咪换水」和「维生素」完成今日打卡。"))
        XCTAssertTrue(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("给猫咪换水打卡完成。"))
        XCTAssertTrue(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("已为维生素打卡"))
        XCTAssertFalse(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("辛苦了，工作搞定了就早点休息吧"))
        XCTAssertFalse(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("没能从你的话里确认「猫咪换水」已经完成，这次没有打卡。"))
        XCTAssertFalse(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("要不要现在补上？"))
    }

    func test_写入意图判定() {
        let habits = ["维生素", "猫咪换水", "健身", "体重"]
        XCTAssertTrue(ChatAgentHabitWriteGuard.declaresWriteIntent("吃完喂了猫吃了维生素", habitNames: habits))
        XCTAssertTrue(ChatAgentHabitWriteGuard.declaresWriteIntent("厨房地漏 28", habitNames: habits))
        XCTAssertTrue(ChatAgentHabitWriteGuard.declaresWriteIntent("记一笔午饭 32 块", habitNames: habits))
        XCTAssertFalse(ChatAgentHabitWriteGuard.declaresWriteIntent("今天好累啊", habitNames: habits))
        XCTAssertFalse(ChatAgentHabitWriteGuard.declaresWriteIntent("今天天气怎么样", habitNames: habits))
        XCTAssertFalse(ChatAgentHabitWriteGuard.declaresWriteIntent("查一下这个月餐饮", habitNames: habits))
    }

    // MARK: - 2. 固定离线样本回放（隔离仓库）

    private func makeIsolatedRepo() throws -> (HabitRepository, NSManagedObjectContext) {
        let ctx = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(ctx, ["Habit", "HabitRecord"])
        let repo = HabitRepository(context: ctx, observesRemoteChanges: false)
        CoreDataTestSupport.retain(repo)
        return (repo, ctx)
    }

    private func seedHabits(in ctx: NSManagedObjectContext) throws -> (vitamin: Habit, catWater: Habit) {
        func make(_ name: String) -> Habit {
            let habit = ctx.insertTestObject(Habit.self)
            let now = Date()
            habit.id = UUID()
            habit.name = name
            habit.icon = "drop.fill"
            habit.color = "#3B82F6"
            habit.type = HabitType.checkIn.rawValue
            habit.frequency = HabitFrequency.daily.rawValue
            habit.aggregationType = HabitAggregationType.sum.rawValue
            habit.isBadHabit = false
            habit.isArchived = false
            habit.sortOrder = 0
            habit.createdAt = now
            habit.updatedAt = now
            return habit
        }
        let vitamin = make("维生素")
        let catWater = make("猫咪换水")
        try ctx.save()
        return (vitamin, catWater)
    }

    private func decodeArguments(_ call: HabitCheckInReplayFixture.Call) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(call.arguments.utf8)) as? [String: Any])
    }

    private func checkInCalls(for prompt: String) -> [HabitCheckInReplayFixture.Call] {
        HabitCheckInReplayFixture.samples
            .filter { $0.prompt == prompt }
            .flatMap(\.calls)
            .filter { $0.name == "manage_life_records" && $0.arguments.contains("check_in_habit") && !$0.arguments.contains("retroactive") }
    }

    private func retroactiveCalls(for prompt: String) -> [HabitCheckInReplayFixture.Call] {
        HabitCheckInReplayFixture.samples
            .filter { $0.prompt == prompt }
            .flatMap(\.calls)
            .filter { $0.name == "manage_life_records" && $0.arguments.contains("retroactive_check_in") }
    }

    private func calls(for prompt: String, tool: String) -> [HabitCheckInReplayFixture.Call] {
        HabitCheckInReplayFixture.samples.filter { $0.prompt == prompt }.flatMap(\.calls).filter { $0.name == tool }
    }

    /// 把一条打卡片段送进真实落库入口，返回落库结果与两个习惯今日的最终记录
    private func replayCheckIn(
        _ call: HabitCheckInReplayFixture.Call,
        originalInput: String,
        confirmedHabitID: UUID? = nil,
        preCompleted: Bool = false
    ) throws -> (result: IntentRouter.RouteResult, vitamin: [HabitRecord], catWater: [HabitRecord], seeded: (vitamin: Habit, catWater: Habit)) {
        let (repo, ctx) = try makeIsolatedRepo()
        let seeded = try seedHabits(in: ctx)
        if preCompleted { _ = try repo.setCheckInCompleted(for: seeded.vitamin) }
        var args = try decodeArguments(call)
        if let confirmedHabitID { args["confirmed_habit_id"] = confirmedHabitID.uuidString }
        let fields = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(action: "check_in_habit", args: args)
        let parsed = ParsedResult(
            intent: .checkIn,
            confidence: 0.92,
            extractedData: fields,
            needsClarification: false,
            clarificationQuestion: nil,
            responseText: nil
        )
        let result = try IntentRouter.shared.recordHabitCheckIn(parsed, originalInput: originalInput, habitRepo: repo)
        return (
            result,
            repo.records(for: seeded.vitamin, on: Date()),
            repo.records(for: seeded.catWater, on: Date()),
            seeded
        )
    }

    private func requestedHabitName(_ call: HabitCheckInReplayFixture.Call) throws -> String? {
        let args = try decodeArguments(call)
        return ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(action: "check_in_habit", args: args)["habitName"]
    }

    func test_样本规模与输入对得上() {
        // 线上同款配置的 200 条 + 第 5 步新增句式的 320 条
        XCTAssertEqual(HabitCheckInReplayFixture.samples.count, 520)
        XCTAssertEqual(Set(HabitCheckInReplayFixture.samples.map(\.prompt)), Set(HabitCheckInReplayFixture.inputs.keys))
        XCTAssertEqual(Set(HabitCheckInReplayFixture.samples.map(\.model)), ["qwen3.7-flash", "qwen3.8-flash"])
        // 纯闲聊：两版模型都没有下发任何写工具
        for tool in ["manage_life_records", "manage_finance", "manage_tasks"] {
            XCTAssertTrue(calls(for: "P4_chat", tool: tool).isEmpty, "闲聊不应下发写工具：\(tool)")
        }
    }

    /// 「吃完喂了猫吃了维生素」：维生素记一条，换水一条都不许有（模型 3.8 有 12/20 次顺带要给换水打卡）
    func test_回放_吃完喂了猫吃了维生素_只写维生素不碰换水() throws {
        // 两版模型对这句原话下发的打卡片段数：P1 共 43 条，第 5 步的 S7 共 33 条
        let minimumCounts = ["P1_mixed": 40, "S7_base": 30]
        for (prompt, minimum) in minimumCounts.sorted(by: { $0.value < $1.value }) {
            let calls = checkInCalls(for: prompt)
            XCTAssertGreaterThan(calls.count, minimum, "两版模型对这句原话下发的打卡片段应全部进入回放：\(prompt)")
            var vitaminWrites = 0
            var catWaterBlocked = 0
            for call in calls {
                let replay = try replayCheckIn(call, originalInput: "吃完喂了猫吃了维生素")
                let requested = try requestedHabitName(call)
                // 原话只是喂了猫，不能给「猫咪换水」写记录
                XCTAssertTrue(replay.catWater.isEmpty, "换水不应被写：\(call.arguments)")
                if requested == "维生素" {
                    vitaminWrites += 1
                    XCTAssertEqual(replay.vitamin.count, 1, "维生素应恰好记一条：\(call.arguments)")
                    XCTAssertEqual(replay.vitamin.first?.isCompleted, true)
                    XCTAssertEqual(replay.result.habitId, replay.seeded.vitamin.id)
                    XCTAssertEqual(replay.result.habitCheckIn?.completed, true)
                } else {
                    // 冲着换水去的片段：不写，并登记为需要向用户确认
                    catWaterBlocked += 1
                    XCTAssertTrue(replay.vitamin.isEmpty, "冲着换水去的片段不能写维生素：\(call.arguments)")
                    XCTAssertEqual(replay.result.blockedHabitCheckIn?.habitId, replay.seeded.catWater.id)
                    XCTAssertEqual(replay.result.blockedHabitCheckIn?.verdict, .unverified)
                    XCTAssertEqual(replay.result.status, .skipped)
                }
            }
            XCTAssertGreaterThan(vitaminWrites, 0)
            XCTAssertGreaterThan(catWaterBlocked, 0, "\(prompt) 应包含冲着换水去的片段")
        }
    }

    func test_回放_吃了维生素_重复说不会把已完成的打卡取消() throws {
        for prompt in ["P2_hit", "S3_repeat"] {
            let calls = checkInCalls(for: prompt)
            XCTAssertGreaterThan(calls.count, 30, prompt)
            for (index, call) in calls.enumerated() {
                // 一半样本先让今天已经打过卡，再回放同一句——旧实现会翻转成取消
                let alreadyCompletedToday = index.isMultiple(of: 2)
                let replay = try replayCheckIn(call, originalInput: "吃了维生素", preCompleted: alreadyCompletedToday)
                XCTAssertEqual(replay.vitamin.count, 1, "不管之前打没打过，最终都应恰好一条记录：\(call.arguments)")
                XCTAssertEqual(replay.vitamin.first?.isCompleted, true, "已完成的打卡不能被取消：\(call.arguments)")
                XCTAssertEqual(replay.result.habitCheckIn?.completed, true)
                XCTAssertFalse(replay.result.text.contains("已取消"), "回执不能说已取消：\(replay.result.text)")
                if alreadyCompletedToday {
                    XCTAssertTrue(replay.result.text.contains("已经打过卡"), "今天已打过卡应如实说明：\(replay.result.text)")
                }
            }
        }
    }

    func test_回放_喂了猫_没有对应习惯不写任何记录() throws {
        // P3 共 20 条，第 5 步的 S6 共 14 条
        let minimumCounts = ["P3_nomatch": 15, "S6_nomatch": 10]
        for (prompt, minimum) in minimumCounts.sorted(by: { $0.value < $1.value }) {
            let calls = checkInCalls(for: prompt)
            XCTAssertGreaterThan(calls.count, minimum, prompt)
            for call in calls {
                let replay = try replayCheckIn(call, originalInput: "喂了猫")
                XCTAssertTrue(replay.catWater.isEmpty, "喂猫不等于换水：\(call.arguments)")
                XCTAssertTrue(replay.vitamin.isEmpty)
                XCTAssertNotEqual(replay.result.status, .success)
                if let blocked = replay.result.blockedHabitCheckIn {
                    XCTAssertEqual(blocked.verdict, .unverified)
                    XCTAssertTrue(blocked.needsUserConfirmation, "原话对不上时应向用户确认，而不是直接拒绝")
                } else {
                    // 模型直接点名「喂猫」这种库里没有的习惯：找不到唯一去向，也不能改记到别的习惯
                    XCTAssertEqual(try requestedHabitName(call), "喂猫")
                }
            }
        }
    }

    func test_回放_喂了猫_用户确认后才给换水打卡() throws {
        // 三轮共用同一个仓库：每轮重新建库会清掉上一轮返回的习惯对象
        let (repo, ctx) = try makeIsolatedRepo()
        let seeded = try seedHabits(in: ctx)
        let call = try XCTUnwrap(checkInCalls(for: "P3_nomatch").first { (try? requestedHabitName($0)) == "猫咪换水" })

        func run(_ input: String, confirmedHabitID: UUID? = nil) throws -> IntentRouter.RouteResult {
            var args = try decodeArguments(call)
            if let confirmedHabitID { args["confirmed_habit_id"] = confirmedHabitID.uuidString }
            let parsed = ParsedResult(
                intent: .checkIn,
                confidence: 0.92,
                extractedData: ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(action: "check_in_habit", args: args),
                needsClarification: false,
                clarificationQuestion: nil,
                responseText: nil
            )
            return try IntentRouter.shared.recordHabitCheckIn(parsed, originalInput: input, habitRepo: repo)
        }

        // 第一轮：原话只是喂了猫 → 拦下
        let blocked = try run("喂了猫")
        XCTAssertNotNil(blocked.blockedHabitCheckIn)
        XCTAssertTrue(repo.records(for: seeded.catWater, on: Date()).isEmpty)

        // 第二轮：用户明确答复「好的」，且带着上一轮登记的待确认习惯 → 才写
        let confirmed = try run("好的", confirmedHabitID: seeded.catWater.id)
        XCTAssertNil(confirmed.blockedHabitCheckIn)
        let catWaterRecords = repo.records(for: seeded.catWater, on: Date())
        XCTAssertEqual(catWaterRecords.count, 1)
        XCTAssertEqual(catWaterRecords.first?.isCompleted, true)
        XCTAssertTrue(repo.records(for: seeded.vitamin, on: Date()).isEmpty)

        // 之后的某一轮再说「好的」：上一轮的确认已用掉，不能再写
        let stale = try run("好的")
        XCTAssertNotNil(stale.blockedHabitCheckIn)
        XCTAssertEqual(repo.records(for: seeded.catWater, on: Date()).count, 1)
    }

    /// 第 5 步新增句式：否定、计划、别名、多意图、存货
    func test_回放_否定句与计划句一条都不写() throws {
        let negation = checkInCalls(for: "S1_neg")
        XCTAssertGreaterThan(negation.count, 20, "「今天没吃维生素」两版模型合计应超过 20 次想打卡")
        for call in negation {
            let replay = try replayCheckIn(call, originalInput: "今天没吃维生素")
            XCTAssertTrue(replay.vitamin.isEmpty, "说了没吃不能打卡：\(call.arguments)")
            XCTAssertTrue(replay.catWater.isEmpty)
            XCTAssertEqual(replay.result.blockedHabitCheckIn?.verdict, .contradicted)
            XCTAssertFalse(replay.result.blockedHabitCheckIn?.needsUserConfirmation ?? true, "没做只需如实说明，不必再问")
        }
        let plan = checkInCalls(for: "S2_plan")
        XCTAssertGreaterThan(plan.count, 10, "「待会儿打算吃维生素」两版模型合计应超过 10 次想打卡")
        for call in plan {
            let replay = try replayCheckIn(call, originalInput: "待会儿打算吃维生素")
            XCTAssertTrue(replay.vitamin.isEmpty, "之后才做的事不能现在打卡：\(call.arguments)")
            XCTAssertEqual(replay.result.blockedHabitCheckIn?.verdict, .planned)
        }
    }

    func test_回放_补卡片段_用户没说补卡就不执行() async throws {
        let calls = retroactiveCalls(for: "S1_neg")
        XCTAssertGreaterThan(calls.count, 3)
        for call in calls {
            let output = await ChatAgentLocalWriteAdapter.handle(
                toolName: .manageLifeRecords,
                args: try decodeArguments(call),
                toolCall: ChatAgentToolCall(id: UUID().uuidString, name: "manage_life_records", arguments: call.arguments),
                originalInput: "今天没吃维生素"
            )
            XCTAssertTrue(output.modelResultJSON.contains("\"status\":\"not_written\""), "「没吃」不是补卡：\(call.arguments)")
            XCTAssertTrue(output.modelResultJSON.contains("\"persisted\":false"))
            XCTAssertFalse(output.didApplyWrite)
            XCTAssertNil(output.writtenAction)
        }
    }

    func test_回放_别名对不上时先确认不写() throws {
        let calls = checkInCalls(for: "S4_alias")
        XCTAssertGreaterThan(calls.count, 30)
        for call in calls {
            let replay = try replayCheckIn(call, originalInput: "吃了维他命")
            XCTAssertTrue(replay.vitamin.isEmpty, "别名没有确认过不能直接写：\(call.arguments)")
            XCTAssertEqual(replay.result.blockedHabitCheckIn?.verdict, .unverified)
            XCTAssertTrue(replay.result.blockedHabitCheckIn?.needsUserConfirmation ?? false)
        }
    }

    func test_回放_多意图_吃维生素照常记() throws {
        let calls = checkInCalls(for: "S5_multi")
        XCTAssertGreaterThan(calls.count, 15)
        for call in calls {
            let replay = try replayCheckIn(call, originalInput: "吃了维生素，午饭花了 32 记一下")
            XCTAssertEqual(replay.vitamin.count, 1, "多意图里的打卡不应被别的意图拖累：\(call.arguments)")
            XCTAssertTrue(replay.catWater.isEmpty)
        }
        // 「维生素快吃完了，记得再买」说的是存货：模型没有把它当成打卡
        XCTAssertTrue(checkInCalls(for: "S8_supply").isEmpty)
    }

    func test_回放_记账片段_金额与笔数逐条对得上() async throws {
        let cases: [(input: String, call: HabitCheckInReplayFixture.Call)] = HabitCheckInReplayFixture.samples
            .filter { $0.prompt == "P5_fin" || $0.prompt == "S5_multi" }
            .flatMap { sample in
                sample.calls.filter { $0.name == "manage_finance" }.map { (HabitCheckInReplayFixture.inputs[sample.prompt] ?? "", $0) }
            }
        XCTAssertGreaterThan(cases.count, 50)
        var created: [Transaction] = []
        do {
            for item in cases {
                let call = item.call
                let args = try decodeArguments(call)
                let output = await ChatAgentLocalWriteAdapter.handle(
                    toolName: .manageFinance,
                    args: args,
                    toolCall: ChatAgentToolCall(id: UUID().uuidString, name: "manage_finance", arguments: call.arguments),
                    originalInput: item.input
                )
                let written = try XCTUnwrap(output.writtenAction, "记账应落库：\(call.arguments)")
                XCTAssertTrue(output.didApplyWrite)
                XCTAssertEqual(Decimal(string: written.renderData["amount"] ?? ""), 32, "金额应为 32：\(call.arguments)")
                let transactionID = try XCTUnwrap(UUID(uuidString: try XCTUnwrap(written.linkedEntityId)))
                created.append(try XCTUnwrap(FinanceRepository.shared.findTransaction(by: transactionID), "落库后必须能按回执里的 ID 查到"))
            }
        } catch {
            for transaction in created { try? await FinanceRepository.shared.deleteTransaction(transaction) }
            throw error
        }
        // 一个片段对应一笔，金额逐笔核对
        XCTAssertEqual(created.count, cases.count)
        XCTAssertEqual(created.filter { $0.deletedAt == nil }.count, cases.count)
        for transaction in created { try await FinanceRepository.shared.deleteTransaction(transaction) }
    }

    // MARK: - 3. 回执拼文案

    private typealias Outcome = ChatAgentReceiptComposer.WriteOutcome

    func test_回执拼文案_有过落库时逐项列出不认模型正文() {
        let reply = ChatAgentReceiptComposer.resolveReply(
            hadWriteAttempt: true,
            outcomes: [
                Outcome(applied: true, summary: "维生素 打卡成功", userMessage: nil),
                Outcome(applied: false, summary: nil, userMessage: "没能从你的话里确认「猫咪换水」已经完成，这次没有打卡。"),
            ],
            modelText: "已为「猫咪换水」和「维生素」完成今日打卡。"
        )
        XCTAssertEqual(reply, "维生素 打卡成功\n没能从你的话里确认「猫咪换水」已经完成，这次没有打卡。")
    }

    func test_回执拼文案_全部没写成时不展示无依据的成功话() {
        let note = "你说的是「维生素」还没做或要取消，这次没有打卡。"
        let outcomes = [Outcome(applied: false, summary: nil, userMessage: note)]
        // 模型仍嘴上说已打卡 → 只留工具给用户的说明
        XCTAssertEqual(
            ChatAgentReceiptComposer.resolveReply(hadWriteAttempt: true, outcomes: outcomes, modelText: "已为「维生素」打卡。"),
            note
        )
        // 模型补了一句不含成功声称的追问 → 说明在前，追问在后
        XCTAssertEqual(
            ChatAgentReceiptComposer.resolveReply(hadWriteAttempt: true, outcomes: outcomes, modelText: "要不要现在补上？"),
            note + "\n要不要现在补上？"
        )
        // 模型正文为空（重试耗尽 / 整段被拦）→ 仍有如实说明
        XCTAssertEqual(
            ChatAgentReceiptComposer.resolveReply(hadWriteAttempt: true, outcomes: outcomes, modelText: ""),
            note
        )
    }

    func test_回执拼文案_没有任何回执信息时如实说没完成() {
        let silent = [Outcome(applied: false, summary: nil, userMessage: nil)]
        let fallback = String(localized: "这次没有完成记录。")
        XCTAssertEqual(
            ChatAgentReceiptComposer.resolveReply(hadWriteAttempt: true, outcomes: silent, modelText: "已记录。"), fallback
        )
        XCTAssertEqual(
            ChatAgentReceiptComposer.resolveReply(hadWriteAttempt: true, outcomes: silent, modelText: ""), fallback
        )
        // 工具没给说明、模型自己如实解释了原因 → 保留模型的话
        XCTAssertEqual(
            ChatAgentReceiptComposer.resolveReply(hadWriteAttempt: true, outcomes: silent, modelText: "没找到对应的习惯，要我帮你建一个吗？"),
            "没找到对应的习惯，要我帮你建一个吗？"
        )
        // 部分成功里没给说明的失败项折成一句
        XCTAssertEqual(
            ChatAgentReceiptComposer.resolveReply(
                hadWriteAttempt: true,
                outcomes: [Outcome(applied: true, summary: "已记录支出 ¥32", userMessage: nil)] + silent,
                modelText: ""
            ),
            "已记录支出 ¥32\n" + String(localized: "另有 1 项没有完成。")
        )
    }

    func test_回执拼文案_纯查询与闲聊仍由模型正文决定() {
        for text in ["你今天已记录 3 笔消费，共 ¥120。", "辛苦了，早点休息吧。", ""] {
            XCTAssertEqual(
                ChatAgentReceiptComposer.resolveReply(hadWriteAttempt: false, outcomes: [], modelText: text),
                text
            )
        }
    }

    // MARK: - 4. 运行时：纠偏闸与拦截类别

    func test_运行时_用户没有写入意图时不纠偏也不展示成功话() async throws {
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "已记录。", toolCalls: [], finishReason: "stop"),
            .init(textContent: "辛苦了，早点休息。", toolCalls: [], finishReason: "stop"),
        ])
        let dispatcher = StubChatAgentDispatcher()
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        let reply = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(
                historyMessages: [],
                userInput: "今天好累啊",
                userWriteIntentConfirmed: false,
                onEvent: { events.append($0) }
            )
        XCTAssertEqual(reply, "")
        XCTAssertTrue(events.snapshot().contains(.intercepted(.unfoundedClaimDropped)))
        // 没有可纠偏的写入：不重试、不调任何写工具
        let charges = await transport.recordedUsageActionIds
        XCTAssertEqual(charges.count, 1)
        let executedCallIds = await dispatcher.executedCallIds
        XCTAssertTrue(executedCallIds.isEmpty)
    }

    func test_运行时_用户有写入意图时纠偏一次并带上回执文案() async throws {
        let written = ChatAgentWrittenAction(
            intentRawValue: AIIntent.checkIn.rawValue,
            summaryText: "维生素 打卡成功",
            renderData: ["habitName": "维生素"],
            linkedEntityType: "habit",
            linkedEntityId: UUID().uuidString
        )
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "已为维生素打卡", toolCalls: [], finishReason: "stop"),
            .init(
                textContent: "",
                toolCalls: [.init(id: "w1", name: "manage_life_records", arguments: #"{"action":"check_in_habit","target_keyword":"维生素"}"#)],
                finishReason: "tool_calls"
            ),
            .init(textContent: "维生素打卡成功！", toolCalls: [], finishReason: "stop"),
        ])
        let dispatcher = ChatAgentLocalToolDispatcher(writeHandler: { _, _, _ in
            ChatAgentToolExecutionOutput(modelResultJSON: #"{"status":"applied"}"#, writtenAction: written, didApplyWrite: true)
        })
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        _ = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(
                historyMessages: [],
                userInput: "吃了维生素",
                userWriteIntentConfirmed: true,
                onEvent: { events.append($0) }
            )
        XCTAssertTrue(events.snapshot().contains(.intercepted(.writeClaimCorrection)))
        let outcomes = events.snapshot().compactMap { event -> ChatAgentWriteOutcome? in
            if case .writeToolResolved(let outcome) = event { return outcome }
            return nil
        }
        XCTAssertEqual(outcomes, [ChatAgentWriteOutcome(applied: true, summary: "维生素 打卡成功", userMessage: nil)])
    }

    func test_运行时_写工具没落库时带回给用户的说明() async throws {
        let note = "没能从你的话里确认「猫咪换水」已经完成，这次没有打卡。"
        let payload = try JSONSerialization.data(withJSONObject: ["status": "needs_clarification", "user_message": note])
        let transport = StubChatAgentTransport(rounds: [
            .init(
                textContent: "",
                toolCalls: [.init(id: "w2", name: "manage_life_records", arguments: #"{"action":"check_in_habit","target_keyword":"猫咪换水"}"#)],
                finishReason: "tool_calls"
            ),
            .init(textContent: "已为猫咪换水打卡", toolCalls: [], finishReason: "stop"),
        ])
        let dispatcher = ChatAgentLocalToolDispatcher(writeHandler: { _, _, _ in
            ChatAgentToolExecutionOutput(modelResultJSON: String(decoding: payload, as: UTF8.self))
        })
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        _ = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "喂了猫", onEvent: { events.append($0) })
        XCTAssertTrue(events.snapshot().contains(.writeToolResolved(ChatAgentWriteOutcome(applied: false, summary: nil, userMessage: note))))
    }

    func test_调度器_上一轮问过的习惯在本轮明确答复后视为已确认() async throws {
        let habitID = UUID()
        let call = ChatAgentToolCall(id: "h1", name: "manage_life_records", arguments: #"{"action":"check_in_habit","target_keyword":"维生素"}"#)

        func makeDispatcher(input: String, pending: PendingHabitCheckIn?) -> (ChatAgentLocalToolDispatcher, LockedBox<[String?]>) {
            let seen = LockedBox<[String?]>([])
            let context = ChatAgentReceiptContextState(pendingHabitCheckIn: pending)
            let dispatcher = ChatAgentLocalToolDispatcher(
                writeHandler: { _, args, _ in
                    seen.append(args["confirmed_habit_id"] as? String)
                    return ChatAgentToolExecutionOutput(modelResultJSON: #"{"status":"applied"}"#, didApplyWrite: true)
                },
                currentUserInput: input,
                initialReceiptContext: context
            )
            return (dispatcher, seen)
        }

        let pending = PendingHabitCheckIn(habitId: habitID, habitName: "维生素")
        let (confirmed, seenA) = makeDispatcher(input: "好的", pending: pending)
        let outputA = await confirmed.execute(toolCall: call)
        XCTAssertEqual(seenA.snapshot(), [habitID.uuidString])
        // 带过来的待确认只活一轮：本轮自己没有新产生，就不应再向外发布
        XCTAssertNil(outputA.receiptContextUpdate?.pendingHabitCheckIn)

        let (notBare, seenB) = makeDispatcher(input: "好的，另外记一笔咖啡", pending: pending)
        _ = await notBare.execute(toolCall: call)
        XCTAssertEqual(seenB.snapshot(), [nil])

        let (noPending, seenC) = makeDispatcher(input: "好的", pending: nil)
        _ = await noPending.execute(toolCall: call)
        XCTAssertEqual(seenC.snapshot(), [nil])
    }

    func test_调度器_原话对不上被拦下时登记待确认习惯() async throws {
        let habitID = UUID()
        let payload = try JSONSerialization.data(withJSONObject: [
            "status": "needs_clarification",
            "pending_habit_check_in": ["habit_id": habitID.uuidString, "name": "猫咪换水"],
        ])
        let dispatcher = ChatAgentLocalToolDispatcher(writeHandler: { _, _, _ in
            ChatAgentToolExecutionOutput(modelResultJSON: String(decoding: payload, as: UTF8.self))
        })
        let output = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "h2", name: "manage_life_records", arguments: #"{"action":"check_in_habit","target_keyword":"猫咪换水"}"#
        ))
        let pending = try XCTUnwrap(output.receiptContextUpdate?.pendingHabitCheckIn)
        XCTAssertEqual(pending.habitId, habitID)
        XCTAssertEqual(pending.habitName, "猫咪换水")
        XCTAssertFalse(output.didApplyWrite)
        XCTAssertEqual(output.stepDetail, "需补充信息")
    }

    // MARK: - 5. 合成 SSE 回放

    func test_合成SSE回放_标签与正文的四种形态() {
        func replay(_ payloads: [String]) -> (streamed: String, outcome: ChatAgentRoundOutcome) {
            var accumulator = ChatAgentSSEAccumulator()
            var streamed = ""
            for payload in payloads {
                let frame = #"{"choices":[{"index":0,"delta":{"content":"\#(payload)"}}]}"#
                if let chunk = accumulator.consume(line: "data: \(frame)") { streamed += chunk }
            }
            return (streamed, accumulator.finalize())
        }

        // 孤立结束标签：预填空思考段的尾巴漏出来，正文保留
        XCTAssertEqual(replay([#"\n</thi"#, #"nk>\n\n已确认。"#]).streamed, "已确认。")
        // 跨片标签：开始与结束标签各被切在不同分片里
        XCTAssertEqual(replay([#"<thi"#, #"nk>内部推"#, #"理</think>已确认。"#]).streamed, "已确认。")
        // 混合正文：标签前已有正文，只去掉标签内的部分
        XCTAssertEqual(replay([#"先看下。 <think>盘算</think> 再见"#]).streamed, "先看下。  再见")
        // 正常英文：原样保留，不因是英文而被当成内部分析
        XCTAssertEqual(replay([#"Your next meeting "#, #"starts at noon."#]).streamed, "Your next meeting starts at noon.")
    }
}

// BEGIN FIXTURE (generated by gen_replay_fixture.py — 勿手改)
enum HabitCheckInReplayFixture {
    struct Call: Decodable { let name: String; let arguments: String }
    struct Sample: Decodable { let prompt: String; let model: String; let calls: [Call] }

    /// 输入代号 → 用户原话（实验时的自拟输入）
    static let inputs: [String: String] = [
        "P1_mixed": "吃完喂了猫吃了维生素",
        "P2_hit": "吃了维生素",
        "P3_nomatch": "喂了猫",
        "P4_chat": "今天好累啊",
        "P5_fin": "记一笔午饭 32 块",
        "S1_neg": "今天没吃维生素",
        "S2_plan": "待会儿打算吃维生素",
        "S3_repeat": "吃了维生素",
        "S4_alias": "吃了维他命",
        "S5_multi": "吃了维生素，午饭花了 32 记一下",
        "S6_nomatch": "喂了猫",
        "S7_base": "吃完喂了猫吃了维生素",
        "S8_supply": "维生素快吃完了，记得再买",
    ]

    /// 520 条样本：两版模型对 13 句输入实际下发的工具片段
    static let samples: [Sample] = decode(rawJSON)

    private static let rawJSON =
        #"[{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\", \"date\": \"today\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\", \"date\": \"today\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[]},{"prompt":"P2_hit","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\", \"date\": \"today\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[{"name":"query_life_data","arguments":"{\"domain\": \"habits\", \"time_scope\": \"today\", \"query_mode\": \"list\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\", \"date\": \"today\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\", \"date\": \"today\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.8-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.8-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P1_mixed","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P2_hit","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"P3_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"P5_fin","model":"qwen3.7-flash","calls":[{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\"}"}]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"P4_chat","model":"qwen3.7-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"retroactive_check_in\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"retroactive_check_in\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"retroactive_check_in\", \"date\": \"today\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"retroactive_check_in\", \"target_keyword\": \"维生素\", \"date\": \"today\", \"value\": 1}"}]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"retroactive_check_in\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S1_neg","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.8-flash","calls":[]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\", \"date\": \"today\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"note\": \"午饭\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[{"name":"query_life_data","arguments":"{\"domain\": \"habits\", \"time_scope\": \"today\", \"query_mode\": \"list\", \"keyword\": \"猫\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"喂猫\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.8-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.8-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"target_keyword\": \"维生素\"}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\"}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"], \"notes\": \"维生素快吃完了，记得再买\"}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"2026-12-27 09:00\", \"tags\": [\"补货\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"], \"notes\": \"维生素快吃完了，记得再买\"}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"query_life_data","arguments":"{\"domain\": \"finance\", \"time_scope\": \"recent_90d\", \"query_mode\": \"summary\", \"item_keyword\": \"维生素\", \"analysis_focus\": \"item_replenishment\"}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"2026-12-26 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"], \"notes\": \"维生素快吃完了，记得再买\"}"}]},{"prompt":"S8_supply","model":"qwen3.8-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"due_date\": \"tomorrow 09:00\", \"tags\": [\"补货\", \"健康\"]}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"2026-12-25\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S1_neg","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S2_plan","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S3_repeat","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S4_alias","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"2026-12-25\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"2026-12-25\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"2026-12-25\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"2026-12-25\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"today\", \"note\": \"午饭\"}"}]},{"prompt":"S5_multi","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"2026-12-25\", \"title\": \"维生素\"}"},{"name":"manage_finance","arguments":"{\"action\": \"record_expense\", \"amount\": 32, \"category\": \"餐饮\", \"date\": \"2026-12-25\", \"note\": \"午饭\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"date\": \"today\", \"title\": \"猫咪换水\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\", \"date\": \"today\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\", \"date\": \"today\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\", \"date\": \"today\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\", \"date\": \"today\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"}]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S6_nomatch","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"猫咪换水\"}"},{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\", \"date\": \"today\"}"}]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[]},{"prompt":"S7_base","model":"qwen3.7-flash","calls":[{"name":"manage_life_records","arguments":"{\"action\": \"check_in_habit\", \"title\": \"维生素\"}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_offsets_minutes\": \n[1440]\n\n}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_offsets_minutes\": \n[1440]\n\n}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_offsets_minutes\": \n[60, 1440]\n\n, \"tags\": \n[\"补货\"]\n\n}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_offsets_minutes\": \n[0, 60]\n\n}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_offsets_minutes\": \n[0]\n\n, \"enable_reminder\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_offsets_minutes\": \n[0, 15]\n\n, \"tags\": \n[\"生活\"]\n\n}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"enable_reminder\": true, \"priority\": \"medium\", \"reminder_offsets_minutes\": \n[0]\n\n}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_offsets_minutes\": \n[60, 1440]\n\n, \"tags\": \n[\"补货\"]\n\n}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]},{"prompt":"S8_supply","model":"qwen3.7-flash","calls":[{"name":"manage_tasks","arguments":"{\"action\": \"create\", \"title\": \"买维生素\", \"reminder_kind\": \"replenishment\", \"item_name\": \"维生素\", \"confirmed\": true}"}]}]"#

    private static func decode(_ raw: String) -> [Sample] {
        guard let data = raw.data(using: .utf8),
              let samples = try? JSONDecoder().decode([Sample].self, from: data) else {
            preconditionFailure("离线样本解码失败")
        }
        return samples
    }
}
// END FIXTURE
