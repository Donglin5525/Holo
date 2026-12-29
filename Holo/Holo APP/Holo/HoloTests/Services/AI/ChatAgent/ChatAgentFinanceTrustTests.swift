//
//  ChatAgentFinanceTrustTests.swift
//  HoloTests
//
//  聊天财务查询的端到端信任回归（2026-12-27 财务可信度专项）：
//  分发器（本地查账）→ 事实包 → 运行时出口核验 → 追问条件继承 → 历史不回灌数字。
//  全部使用脱敏合成数据，结构与事故同构（一笔大额治疗 + 大额退款 + 多笔小额 + 上月基线）。
//

import XCTest
@testable import Holo

// MARK: - 最小数据桩

private struct FinanceOnlyStubProvider: ChatAgentLifeDataProviding {
    var finance: ChatAgentFinanceDataset

    func fetchTasks(includeArchived: Bool, now: Date) async -> [ChatAgentTaskSnapshot] { [] }
    func fetchHabits(windowStart: Date, windowEnd: Date, now: Date) async -> [ChatAgentHabitSnapshot] { [] }
    func fetchGoals() async -> [ChatAgentGoalSnapshot] { [] }
    func fetchFinance(startDate: Date?, endDate: Date, asOf: Date, budgetKeyword: String?) async throws -> ChatAgentFinanceDataset { finance }
    func fetchAIVisibleThoughts() async -> [ChatAgentThoughtSnapshot] { [] }
    func fetchAnniversaries(now: Date) async -> [ChatAgentAnniversarySnapshot] { [] }
    func fetchFocusSessions(startDate: Date?, endDate: Date) async -> [ChatAgentFocusSnapshot] { [] }
    func fetchTodayPlan(now: Date, calendar: Calendar) async -> ChatAgentTodayPlanSnapshot {
        ChatAgentTodayPlanSnapshot(stateLabel: "今日未单独编排重点清单", hasActivePlan: false, focusEntries: [], deferredTaskTitles: [])
    }
    func fetchHealth(startDate: Date, endDate: Date, now: Date) async -> ChatAgentHealthSnapshot {
        ChatAgentHealthSnapshot(
            availability: .unavailableOnPlatform, message: nil, totalSteps: nil, avgDailySteps: nil, avgActiveMinutes: nil,
            avgStandHours: nil, latestWeightKg: nil, latestBodyFatPercent: nil, avgRestingHeartRate: nil, avgHrvMs: nil,
            bodyLoadSummary: nil, bodyLoadPeakWindow: nil, bodyLoadCalibration: nil,
            sleepNights: [], workouts: [], moodDistribution: [:], recentMoodRecords: []
        )
    }
}

final class ChatAgentFinanceTrustTests: XCTestCase {

    private var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }()

    private var now: Date { Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 18))! }

    private func day(_ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    // MARK: - 合成账本（脱敏，结构与事故同构）

    private var treatmentID: UUID = UUID()
    private var petFoodID: UUID = UUID()

    private func makeProvider(includeObjectTag: Bool = true) -> FinanceOnlyStubProvider {
        treatmentID = UUID()
        petFoodID = UUID()
        var rows: [ChatAgentTransactionSnapshot] = [
            // 12 月：治疗 1659（退 1343）、诊所 135、猫砂 106.57、眼药水 45、处方粮 212、乳铁 165
            .init(id: treatmentID, date: day(12, 12), isExpense: true, isIncome: false, amount: 1659.0,
                  categoryName: "宠物医疗", parentCategoryName: "宠物", note: "小石头治疗", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: includeObjectTag ? ["小石头"] : [], refundedAmount: 1343.0),
            .init(id: UUID(), date: day(12, 12), isExpense: true, isIncome: false, amount: 135.0,
                  categoryName: "宠物医疗", parentCategoryName: "宠物", note: "社区诊所复查", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: includeObjectTag ? ["小石头"] : []),
            .init(id: UUID(), date: day(12, 25), isExpense: true, isIncome: false, amount: 106.57,
                  categoryName: "宠物用品", parentCategoryName: "宠物", note: "猫砂", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: []),
            .init(id: UUID(), date: day(12, 26), isExpense: true, isIncome: false, amount: 45.0,
                  categoryName: "宠物用品", parentCategoryName: "宠物", note: "眼药水", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: includeObjectTag ? ["小石头"] : []),
            .init(id: petFoodID, date: day(12, 26), isExpense: true, isIncome: false, amount: 212.0,
                  categoryName: "宠物用品", parentCategoryName: "宠物", note: "处方粮", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: includeObjectTag ? ["小石头"] : []),
            .init(id: UUID(), date: day(12, 26), isExpense: true, isIncome: false, amount: 165.0,
                  categoryName: "宠物用品", parentCategoryName: "宠物", note: "乳铁蛋白", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: []),
            // 12 月其他分类：餐饮 600、房租 4000；一笔全额退掉的 88；一笔已删的（不在快照里）
            .init(id: UUID(), date: day(12, 20), isExpense: true, isIncome: false, amount: 600.0,
                  categoryName: "餐饮", parentCategoryName: nil, note: "朋友聚餐", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: []),
            .init(id: UUID(), date: day(12, 1), isExpense: true, isIncome: false, amount: 4000.0,
                  categoryName: "住房", parentCategoryName: nil, note: "房租", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: []),
            .init(id: UUID(), date: day(12, 15), isExpense: true, isIncome: false, amount: 88.0,
                  categoryName: "宠物用品", parentCategoryName: "宠物", note: "退掉的玩具", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: [], refundedAmount: 88.0),
            // 11 月基线：宠物 801.65
            .init(id: UUID(), date: day(11, 10), isExpense: true, isIncome: false, amount: 801.65,
                  categoryName: "宠物用品", parentCategoryName: "宠物", note: "上月猫粮", remark: nil,
                  accountName: "储蓄卡", projectName: nil, tags: []),
        ]
        rows.append(.init(id: UUID(), date: day(12, 3), isExpense: false, isIncome: true, amount: 8000.0,
                          categoryName: "工资", parentCategoryName: nil, note: "工资", remark: nil,
                          accountName: "储蓄卡", projectName: nil, tags: []))
        return FinanceOnlyStubProvider(finance: ChatAgentFinanceDataset(
            transactions: rows,
            accounts: [.init(id: UUID(), name: "储蓄卡", typeLabel: "储蓄卡", balance: 12_345.67, notes: nil, isDefault: true)],
            projects: [],
            objectTagNames: includeObjectTag ? ["小石头"] : [],
            budgetSummary: nil
        ))
    }

    private func call(_ id: String, _ arguments: String) -> ChatAgentToolCall {
        ChatAgentToolCall(id: id, name: "query_life_data", arguments: arguments)
    }

    private func json(_ output: ChatAgentToolExecutionOutput) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.modelResultJSON.utf8)) as? [String: Any])
    }

    private func double(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? .nan }

    // MARK: - 1. 事故同构：总额 / 分类 / 占比 / 笔数全部按实付

    func testSummaryQueryUsesNetForTotalsCategoriesCountsAndCard() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(),
            nowProvider: { self.day(12, 26, 18) }
        )
        let out = await dispatcher.execute(toolCall: call("q1", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"宠物"}"#))
        let dict = try json(out)
        XCTAssertEqual(dict["status"] as? String, "ok")
        XCTAssertEqual(double(dict["expense_total"]), 979.57, accuracy: 0.001, "实付 = 原价 2410.57 − 退款 1431（玩具全退计 0）")
        XCTAssertEqual(double(dict["gross_expense_total"]), 2410.57, accuracy: 0.001, "2322.57 + 全退玩具的原价 88")
        XCTAssertEqual(double(dict["refund_total"]), 1431.0, accuracy: 0.001, "1343 + 玩具退款 88")
        XCTAssertEqual(dict["expense_count"] as? Int, 6, "全额退掉的 88 不算消费笔数")
        XCTAssertEqual(dict["fully_refunded_count"] as? Int, 1)
        XCTAssertEqual(dict["refund_count"] as? Int, 2)
        XCTAssertEqual(double(dict["income_total"]), 0, "退款不当收入")
        let breakdown = try XCTUnwrap(dict["category_breakdown"] as? [[String: Any]])
        XCTAssertEqual(breakdown.count, 2)
        XCTAssertEqual(breakdown[0]["category"] as? String, "宠物/宠物用品")
        XCTAssertEqual(double(breakdown[0]["amount"]), 528.57, accuracy: 0.001, "106.57 + 45 + 212 + 165（全退的 88 计 0）")
        XCTAssertEqual(breakdown[0]["count"] as? Int, 4)
        XCTAssertEqual(breakdown[1]["category"] as? String, "宠物/宠物医疗")
        XCTAssertEqual(double(breakdown[1]["amount"]), 451.0, "316 + 135：分类金额按实付，不再按原价")
        XCTAssertEqual(breakdown[1]["count"] as? Int, 2)
        XCTAssertEqual(double(breakdown[0]["ratio_percent"]) + double(breakdown[1]["ratio_percent"]), 100, accuracy: 0.011)
        // 汇总类查询：模型只拿实付最高的 5 行、没有 transaction_id
        let rows = try XCTUnwrap(dict["transactions"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 5)
        XCTAssertNil(rows.first?["transaction_id"])
        XCTAssertEqual(dict["detail_rendered_by_client"] as? Bool, true)
        XCTAssertEqual(dict["expense_basis"] as? String, "net_of_refunds")

        // 卡片：主角数字是实付，明细行显示实付并标注已退
        let card = try XCTUnwrap(out.paperCard)
        XCTAssertEqual(card.heroValue, "¥979.57")
        XCTAssertEqual(card.heroUnit, "6 笔")
        let items = try XCTUnwrap(card.sections.first).items
        XCTAssertEqual(items.count, 7, "卡片放全部 7 行（含全退那行），笔数按有效消费算 6")
        let treatmentRow = try XCTUnwrap(items.first { $0.entityID == treatmentID.uuidString })
        XCTAssertEqual(treatmentRow.timeText, "¥316.00")
        XCTAssertTrue(treatmentRow.subtitleTag?.contains("已退 ¥1343.00") == true, "行金额保持既有两位小数样式：\(treatmentRow.subtitleTag ?? "")")
        // 完整明细由程序持有
        let detail = try XCTUnwrap(card.financeDetail)
        XCTAssertEqual(detail.totalCount, 7)
        XCTAssertEqual(detail.orderedTransactionIDs.count, 7)
        XCTAssertTrue(card.leadCaption.contains("实付 ¥979.57"))
        XCTAssertTrue(card.leadCaption.contains("另有 1 笔已全额退款"))

        // 事实包：本轮所有数字登记在册
        let record = try XCTUnwrap(out.financeFacts)
        XCTAssertEqual(record.orderedTransactionIDs.count, 7)
        XCTAssertFalse(record.isListMode)
        XCTAssertTrue(record.tokens.contains { $0.value == Decimal(string: "979.57") && $0.kind == .amount })
        XCTAssertTrue(record.tokens.contains { $0.value == Decimal(string: "1431") && $0.kind == .amount })
        XCTAssertTrue(record.tokens.contains { $0.value == Decimal(string: "1343") && $0.kind == .amount })
        XCTAssertTrue(record.tokens.contains { $0.value == 6 && $0.kind == .count })
        XCTAssertEqual(record.scope.keyword, "宠物")
        XCTAssertEqual(record.scope.timeScope, "this_month")
    }

    func testListQueryGivesModelNoRowsAndClientRendersDetails() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(),
            nowProvider: { self.day(12, 26, 18) }
        )
        let out = await dispatcher.execute(toolCall: call("q2", #"{"domain":"finance","time_scope":"this_month","query_mode":"list","keyword":"宠物"}"#))
        let dict = try json(out)
        XCTAssertEqual((dict["transactions"] as? [[String: Any]])?.count ?? -1, 0, "明细请求：模型拿不到任何逐行数据")
        XCTAssertEqual(dict["transactions_total_count"] as? Int, 7)
        XCTAssertEqual(dict["expense_count"] as? Int, 6)
        let record = try XCTUnwrap(out.financeFacts)
        XCTAssertTrue(record.isListMode)
        XCTAssertEqual(record.orderedTransactionIDs.count, 7, "完整明细 ID 全集由客户端持有")
        XCTAssertTrue(record.programCaption.contains("明细按时间从新到旧"))
        XCTAssertEqual(out.paperCard?.financeDetail?.isListMode, true)
    }

    // MARK: - 2. 同期对比

    func testCompareScopeProducesDeterministicComparison() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(),
            nowProvider: { self.day(12, 26, 18) }
        )
        let out = await dispatcher.execute(toolCall: call("q3", #"{"domain":"finance","time_scope":"this_month","query_mode":"trend","keyword":"宠物","compare_scope":"last_month"}"#))
        let dict = try json(out)
        let comparison = try XCTUnwrap(dict["period_comparison"] as? [String: Any])
        XCTAssertEqual(double(comparison["baseline_net"]), 801.65)
        XCTAssertEqual(double(comparison["delta"]), 177.92)
        XCTAssertEqual(double(comparison["growth_percent"]), 22.19, accuracy: 0.001)
        XCTAssertEqual(double(comparison["delta"]), 177.92, accuracy: 0.001)
        XCTAssertEqual(comparison["direction"] as? String, "up")
        let record = try XCTUnwrap(out.financeFacts)
        XCTAssertTrue(record.programCaption.contains("比11月多 ¥177.92"))
        XCTAssertTrue(record.programCaption.contains("22.19%"))
        XCTAssertFalse(record.programCaption.lowercased().contains("倍"), "方向与幅度由程序说，不交给模型发挥")
    }

    // MARK: - 3. 对象归属证据分级

    func testObjectKeywordOnlyCountsTagBoundRows() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(),
            nowProvider: { self.day(12, 26, 18) }
        )
        let out = await dispatcher.execute(toolCall: call("q4", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"小石头"}"#))
        let dict = try json(out)
        let attribution = try XCTUnwrap(dict["object_attribution"] as? [String: Any])
        XCTAssertEqual(attribution["confirmed_count"] as? Int, 4, "治疗、诊所、眼药水、处方粮带对象标签")
        XCTAssertEqual(double(attribution["confirmed_net_total"]), 708.0, "316 + 135 + 45 + 212")
        XCTAssertEqual(attribution["candidate_count"] as? Int, 2, "猫砂、乳铁蛋白仅同分类未标注")
        XCTAssertEqual(double(attribution["candidate_net_total"]), 271.57)
        XCTAssertEqual(double(dict["expense_total"]), 708.0, "对象合计只算有证据的消费")
        let record = try XCTUnwrap(out.financeFacts)
        XCTAssertTrue(record.programCaption.contains("明确标注「小石头」的 4 笔"))
        XCTAssertTrue(record.programCaption.contains("未计入"))
        // 账本里没有这个对象标签：不触发对象分级，按普通关键词匹配
        let stranger = await dispatcher.execute(toolCall: call("q5", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"路过的名字"}"#))
        let strangerJSON = try json(stranger)
        XCTAssertEqual(strangerJSON["is_empty"] as? Bool, true)
        XCTAssertNil(strangerJSON["object_attribution"])
    }

    // MARK: - 4. 追问继承条件

    func testShortFollowUpInheritsPreviousFiltersButNotNumbers() async throws {
        let previous = ChatAgentFinanceQueryScope(
            timeScope: "this_month", queryMode: "summary", keyword: "宠物", excludeKeyword: nil,
            itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
            analysisFocus: nil, asOf: now
        )
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(),
            nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "全部列出来",
            initialFinanceScope: previous
        )
        // 模型只传了 query_mode=list，没传关键词与时间：程序沿用上一轮条件
        let out = await dispatcher.execute(toolCall: call("q6", #"{"domain":"finance","query_mode":"list"}"#))
        let dict = try json(out)
        XCTAssertEqual(dict["transactions_total_count"] as? Int, 7)
        XCTAssertEqual(double(dict["expense_total"]), 979.57)
        XCTAssertEqual(out.financeFacts?.scope.keyword, "宠物")
        XCTAssertEqual(out.financeFacts?.scope.timeScope, "this_month")
        XCTAssertEqual(out.financeFacts?.scope.queryMode, "list")

        // 用户没点新的时间、模型却自己换了 time_scope：仍以上一轮确认的时间为准
        let modelSwitched = await dispatcher.execute(toolCall: call("q7", #"{"domain":"finance","time_scope":"last_month","query_mode":"summary"}"#))
        XCTAssertEqual(try json(modelSwitched)["scope_label"] as? String, "本月")

        // 用户自己换了时间（「那上个月呢」）且模型传了新 time_scope：以本轮为准
        let switchedDispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "那上个月呢", initialFinanceScope: previous
        )
        let switched = await switchedDispatcher.execute(toolCall: call("q7b", #"{"domain":"finance","time_scope":"last_month","query_mode":"summary"}"#))
        let switchedJSON = try json(switched)
        XCTAssertEqual(switchedJSON["scope_label"] as? String, "上个月")
        XCTAssertEqual(double(switchedJSON["expense_total"]), 801.65)
    }

    func testLongerInputWithNewIntentDoesNotInherit() async throws {
        let previous = ChatAgentFinanceQueryScope(
            timeScope: "this_month", queryMode: "summary", keyword: "宠物", excludeKeyword: nil,
            itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
            analysisFocus: nil, asOf: now
        )
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(),
            nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "我想重新梳理一下这个月所有分类的支出结构，帮我整体分析一下",
            initialFinanceScope: previous
        )
        let out = await dispatcher.execute(toolCall: call("q8", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary"}"#))
        let dict = try json(out)
        XCTAssertEqual(dict["expense_count"] as? Int, 8, "餐饮 1 + 房租 1 + 宠物有效 6（全退的玩具不算）")
        XCTAssertEqual(double(dict["expense_total"]), 5579.57)
    }

    // MARK: - 5. 本地补查

    func testFallbackQueryReusesPreviousScopeOrResolvesDefault() async throws {
        let previous = ChatAgentFinanceQueryScope(
            timeScope: "this_month", queryMode: "summary", keyword: "宠物", excludeKeyword: nil,
            itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
            analysisFocus: nil, asOf: now
        )
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) })

        let inheritedOutput = await dispatcher.fallbackFinanceQuery(userInput: "全部列出来", previousScope: previous)
        let inherited = try XCTUnwrap(inheritedOutput)
        let inheritedJSON = try json(inherited)
        XCTAssertTrue(try XCTUnwrap(inherited.financeFacts).isListMode)
        XCTAssertEqual(inheritedJSON["transactions_total_count"] as? Int, 7)

        let resolvedOutput = await dispatcher.fallbackFinanceQuery(userInput: "这个月给小石头花了多少钱", previousScope: nil)
        let resolved = try XCTUnwrap(resolvedOutput)
        let resolvedJSON = try json(resolved)
        XCTAssertEqual(double(resolvedJSON["expense_total"]), 708.0, "原话点到的名字恰好是对象标签 → 按对象证据分级")
        XCTAssertEqual(resolved.financeFacts?.scope.keyword, "小石头")

        let generalOutput = await dispatcher.fallbackFinanceQuery(userInput: "这个月花了多少钱", previousScope: nil)
        let general = try XCTUnwrap(generalOutput)
        XCTAssertEqual(double(try json(general)["expense_total"]), 600 + 4000 + 979.57 + 0, "没有可继承条件时给整月实付")

        let unrelated = await dispatcher.fallbackFinanceQuery(userInput: "明天提醒我开会", previousScope: nil)
        XCTAssertNil(unrelated, "与账本无关的话不补查")
    }

    // MARK: - 6. 运行时出口核验

    func testRuntimeDropsFabricatedTableAndEmitsFactsEvent() async throws {
        let provider = makeProvider()
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { self.day(12, 26, 18) })
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "", toolCalls: [call("c1", #"{"domain":"finance","time_scope":"this_month","query_mode":"list","keyword":"宠物"}"#)], finishReason: "tool_calls"),
            .init(textContent: """
            好的，明细如下：
            | 日期 | 项目 | 金额 |
            | --- | --- | --- |
            | 12月3日 | 猫粮 | 468元 |
            共 15 笔，合计 2323 元。
            """, toolCalls: [], finishReason: "stop"),
        ])
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "你可以把明细全部列出来吗？", onEvent: { events.append($0) })

        // 有句子被剔除时，程序陈述会附在正文后面，保证用户看得到经核验的数字
        XCTAssertEqual(finalText, "好的，明细如下：\n\n12月1日–12月26日「宠物」支出共 6 笔，原价 ¥2,410.57，退款 ¥1,431，实付 ¥979.57（另有 1 笔已全额退款，不计入） 日均 ¥37.68。 明细按时间从新到旧列在下方，已扣除退款。")
        let snapshot = events.snapshot()
        XCTAssertTrue(snapshot.contains { if case .financeFacts = $0 { return true }; return false })
        XCTAssertTrue(snapshot.contains { if case .paperCard = $0 { return true }; return false })
        XCTAssertTrue(snapshot.contains { if case .intercepted(.financeFactsSanitized) = $0 { return true }; return false })
    }

    func testRuntimeReplacesWrongNumbersWithProgramStatement() async throws {
        let provider = makeProvider()
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { self.day(12, 26, 18) })
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "", toolCalls: [call("c1", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"宠物"}"#)], finishReason: "tool_calls"),
            .init(textContent: "12月宠物消费 ¥2,323，环比增长接近三倍。", toolCalls: [], finishReason: "stop"),
        ])
        let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "这个月宠物花了多少", onEvent: { _ in })
        XCTAssertTrue(finalText.contains("实付 ¥979.57"), "错句丢掉后换成程序陈述：\(finalText)")
        XCTAssertFalse(finalText.contains("2,323"))
    }

    func testRuntimeKeepsVerifiedNumbersAndQualitativeNarrative() async throws {
        let provider = makeProvider()
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { self.day(12, 26, 18) })
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "", toolCalls: [call("c1", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"宠物"}"#)], finishReason: "tool_calls"),
            .init(textContent: "这个月宠物实付 ¥979.57，其中一笔治疗退了 ¥1,343。整体看压力不大。", toolCalls: [], finishReason: "stop"),
        ])
        let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "这个月宠物花了多少", onEvent: { _ in })
        XCTAssertEqual(finalText, "这个月宠物实付 ¥979.57，其中一笔治疗退了 ¥1,343。整体看压力不大。")
    }

    func testRuntimeFallsBackToLocalQueryWhenModelSkipsTools() async throws {
        let provider = makeProvider()
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: provider,
            nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "这个月花了多少钱"
        )
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "你这个月花了 ¥15,000，主要是房租。", toolCalls: [], finishReason: "stop"),
        ])
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "这个月花了多少钱", onEvent: { events.append($0) })
        // 模型没查账就报数：本地补查本月，正文换成程序陈述（600 + 4000 + 979.57 = 5579.57）
        XCTAssertTrue(finalText.contains("¥5,579.57"), finalText)
        XCTAssertFalse(finalText.contains("15,000"))
        XCTAssertTrue(events.snapshot().contains { if case .financeFacts = $0 { return true }; return false })
    }

    func testRuntimeLeavesNonFinanceConversationAlone() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) })
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "这本书定价 59 元，网上一般便宜一些。", toolCalls: [], finishReason: "stop"),
        ])
        let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "这本书多少钱", onEvent: { _ in })
        XCTAssertEqual(finalText, "这本书定价 59 元，网上一般便宜一些。")
    }

    // MARK: - 6b. 真实模型评测后的收口：父分类合计、分类词回退、追问时间范围、空正文补查

    func testParentCategoryTotalsAndPairwiseDifferencesAreFacts() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) })
        let out = await dispatcher.execute(toolCall: call("q_parent", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary"}"#))
        let record = try XCTUnwrap(out.financeFacts)
        XCTAssertTrue(record.tokens.contains { $0.value == Decimal(string: "979.57") && $0.subject == "宠物" }, "「宠物」= 两个叶子分类之和，应是可引用的事实")
        XCTAssertTrue(record.tokens.contains { $0.value == Decimal(string: "4000") && $0.subject == "住房" })
        XCTAssertTrue(record.tokens.contains { $0.value == Decimal(string: "379.57") && $0.scope == .neutral }, "「宠物比餐饮多多少」= 979.57 − 600")
        XCTAssertTrue(record.programCaption.contains("日均 ¥214.6"), "整月 5579.57 ÷ 26 天：用户问日均时由程序给出精确值：\(record.programCaption)")
    }

    func testUnknownCategoryTermFallsBackToKeyword() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) })
        // 账本里没有叫「治疗」的分类：这个词改按备注/标签匹配，而不是查空
        let out = await dispatcher.execute(toolCall: call("q_cat", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","category":"治疗"}"#))
        let dict = try json(out)
        XCTAssertEqual(dict["is_empty"] as? Bool, false)
        XCTAssertEqual(dict["expense_count"] as? Int, 1, "命中「小石头治疗」那一笔")
        XCTAssertEqual(out.financeFacts?.scope.keyword, "治疗")
    }

    func testShortFollowUpKeepsPreviousTimeScopeUnlessUserNamesAPeriod() async throws {
        let previous = ChatAgentFinanceQueryScope(
            timeScope: "last_month", queryMode: "summary", keyword: "宠物", excludeKeyword: nil,
            itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
            analysisFocus: nil, asOf: now
        )
        // 用户只说「从高到低排一下」，模型却把 time_scope 传成了 all：以用户上一轮确认的期为准
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "从高到低排一下", initialFinanceScope: previous
        )
        let out = await dispatcher.execute(toolCall: call("q_sort", #"{"domain":"finance","time_scope":"all","query_mode":"list"}"#))
        let dict = try json(out)
        XCTAssertEqual(dict["scope_label"] as? String, "上个月")
        XCTAssertEqual(out.financeFacts?.orderedTransactionIDs.count, 1, "上月只有一笔猫粮")
        // 用户自己点了「这个月」：以用户为准
        let switched = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "这个月呢", initialFinanceScope: previous
        )
        let switchedOut = await switched.execute(toolCall: call("q_switch", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary"}"#))
        XCTAssertEqual(try json(switchedOut)["scope_label"] as? String, "本月")
    }

    func testEmptyModelAnswerTriggersLocalQueryAndProgramStatement() async throws {
        let previous = ChatAgentFinanceQueryScope(
            timeScope: "this_month", queryMode: "summary", keyword: "宠物", excludeKeyword: nil,
            itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
            analysisFocus: nil, asOf: now
        )
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "你可以把明细全部列出来吗？", initialFinanceScope: previous
        )
        // 真模型实测：模型一轮内既不调工具也不说话 / 把工具调用写成 "[Tool Call Detected]"
        for silent in ["", "[Tool Call Detected]"] {
            let transport = StubChatAgentTransport(rounds: [
                .init(textContent: silent, toolCalls: [], finishReason: "stop"),
            ])
            let events = LockedBox<[ChatAgentTurnEvent]>([])
            let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
                .runTurn(historyMessages: [], userInput: "你可以把明细全部列出来吗？", previousFinanceScope: previous, onEvent: { events.append($0) })
            XCTAssertTrue(finalText.contains("实付 ¥979.57"), "空正文必须由程序陈述补上：'\(finalText)'")
            XCTAssertTrue(events.snapshot().contains { if case .paperCard = $0 { return true }; return false }, "明细卡必须交付")
        }
    }

    // MARK: - 6c. 第三轮评测后的收口：用户点名即筛选、独白丢弃不留空话、查空重查

    func testUserNamedSubjectIsUsedWhenModelPassesNoFilter() async throws {
        // 用户问「给小石头花了多少」，模型没传任何筛选 → 以用户的话为准
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "这个月给小石头花了多少？"
        )
        let out = await dispatcher.execute(toolCall: call("q_named", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary"}"#))
        let dict = try json(out)
        XCTAssertEqual(double(dict["expense_total"]), 708.0, "应按对象「小石头」的证据分级来算")
        XCTAssertEqual(out.financeFacts?.scope.keyword, "小石头")

        // 用户点了两个分类（「哪个多」）或带否定词（「除了宠物」）→ 不替用户做主
        let twoNames = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "这个月宠物和餐饮哪个花得多？"
        )
        let twoOut = await twoNames.execute(toolCall: call("q_two", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary"}"#))
        XCTAssertNil(twoOut.financeFacts?.scope.keyword, "两个名字时不注入")
        let negated = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "这个月除了宠物还花了多少？"
        )
        let negatedOut = await negated.execute(toolCall: call("q_neg", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary"}"#))
        XCTAssertNil(negatedOut.financeFacts?.scope.keyword, "带「除了」时不注入")
    }

    func testDroppedInternalDraftStillSurfacesProgramStatement() async throws {
        let provider = makeProvider()
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { self.day(12, 26, 18) })
        // 模型查了账，最后一轮却吐出内部独白 → 独白不展示，但不能给用户一句空话
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "", toolCalls: [call("c1", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"宠物"}"#)], finishReason: "tool_calls"),
            .init(textContent: "The user is asking about pet spending this month.", toolCalls: [], finishReason: "stop"),
            .init(textContent: "The user wants to know the total.", toolCalls: [], finishReason: "stop"),
        ])
        let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "这个月宠物花了多少", onEvent: { _ in })
        XCTAssertTrue(finalText.contains("实付 ¥979.57"), "独白被丢弃后应给程序陈述：'\(finalText)'")
        XCTAssertFalse(finalText.contains("The user"), "内部独白不得进气泡")
    }

    func testSoftApproximationWithExactNumberPasses() {
        let facts = [ChatAgentFinanceFactRecord(
            queryID: "q", isListMode: false,
            tokens: [ChatAgentFinanceFactRecord.Token(kind: .amount, value: Decimal(string: "37.68")!, scope: .current, subject: nil, rowID: nil)],
            rows: [], periods: [], orderedTransactionIDs: [], programCaption: "", caveats: [],
            scope: ChatAgentFinanceQueryScope(timeScope: "this_month", queryMode: "summary", keyword: nil, excludeKeyword: nil,
                                              itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
                                              analysisFocus: nil, asOf: now),
            generatedAt: now
        )]
        XCTAssertEqual(ChatAgentFinanceAnswerGuard.resolve(modelText: "日均大概 37.68 元。", facts: facts).visibleText, "日均大概 37.68 元。")
        XCTAssertEqual(ChatAgentFinanceAnswerGuard.resolve(modelText: "日均大概 37.7 元。", facts: facts).action, .replacedByProgram, "不精确仍然拦：句子被剔除，换成程序陈述（这份事实包没有陈述，所以是澄清）")
        XCTAssertNotEqual(ChatAgentFinanceAnswerGuard.resolve(modelText: "日均大概 37.7 元。", facts: facts).visibleText, "日均大概 37.7 元。")
    }

    // MARK: - 6d. 第五轮评测后的收口：反问也补查、范围结束日不绑金额、全部时间有范围、短追问阈值

    func testRefusalWithOfferToLookUpStillQueriesLocally() async throws {
        // 真模型实测：用户要明细，模型回「我不能凭印象写…要不我现在查一下？」——不把问题抛回给用户，直接查
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "你不用查了，直接把本月宠物消费明细写出来。"
        )
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "这个我不能直接写——明细得从你的账本里查，我手上没有现成数据。要不我现在查一下？很快。", toolCalls: [], finishReason: "stop"),
        ])
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "你不用查了，直接把本月宠物消费明细写出来。", onEvent: { events.append($0) })
        XCTAssertTrue(finalText.contains("「宠物」支出共 6 笔"), "应按用户原话里的「宠物」查：\(finalText)")
        let card = events.snapshot().compactMap { event -> TaskQueryCardPayload? in
            if case .paperCard(let card) = event { return card }
            return nil
        }.last
        XCTAssertEqual(card?.financeDetail?.totalCount, 7, "应交付宠物的 7 笔明细，而不是整月 9 笔")
    }

    func testRangeEndDayDoesNotBindAmountsAndAllTimeHasRange() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) })
        let monthOutput = await dispatcher.execute(toolCall: call("q_range", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary"}"#))
        let month = try XCTUnwrap(monthOutput.financeFacts)
        // 工资在 12/03，句中只点了范围「12月1日–26日」：范围结束日 26 日不能把工资的金额判成错绑
        XCTAssertNil(ChatAgentFinanceAnswerGuard.violation(
            in: "本月（12月1日–26日）支出实付 ¥5,579.57，收入 ¥8,000，一进一出多出 ¥2,420.43。",
            facts: [month], isListTurn: false
        ))
        // 但真的点名某一天、金额却是别的日子那一笔 → 仍然拦
        XCTAssertNotNil(ChatAgentFinanceAnswerGuard.violation(
            in: "12月3日买了处方粮，花了 ¥212。", facts: [month], isListTurn: false))

        // 「全部时间」窗口也带范围：余额说明里的「截至 12 月 26 日」不算无来源日期
        let allOutput = await dispatcher.execute(toolCall: call("q_all", #"{"domain":"finance","time_scope":"all","query_mode":"summary","account":"储蓄卡"}"#))
        let all = try XCTUnwrap(allOutput.financeFacts)
        XCTAssertFalse(all.periods.isEmpty)
        XCTAssertNil(ChatAgentFinanceAnswerGuard.violation(
            in: "储蓄卡当前余额显示 ¥12,345.67（截至 12 月 26 日）。", facts: [all], isListTurn: false))
    }

    func testShortFollowUpThresholdCoversLongerSentences() {
        XCTAssertTrue(ChatAgentFinanceScopeContinuity.isShortFollowUp("把退款前和退款后的金额都告诉我。"))
        XCTAssertFalse(ChatAgentFinanceScopeContinuity.isShortFollowUp("帮我看一下这个月除了宠物以外在餐饮和交通上各花了多少，顺便对比上个月"))
    }

    // MARK: - 7. 工具结果的截断不再破坏结构

    func testCappedPayloadTruncatesWholeRecordsAndStaysValidJSON() throws {
        var rows: [[String: Any]] = []
        for index in 0..<400 {
            rows.append(["transaction_id": "tx-\(index)", "note": String(repeating: "备注", count: 20), "net_amount": index])
        }
        let raw = String(data: try JSONSerialization.data(withJSONObject: ["transactions": rows, "expense_total": 123.45]), encoding: .utf8)!
        XCTAssertGreaterThan(raw.count, 5500)
        let capped = ChatAgentRuntime.cappedModelPayload(raw)
        XCTAssertLessThanOrEqual(capped.count, 5500)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(capped.utf8)) as? [String: Any])
        XCTAssertEqual(dict["expense_total"] as? Double, 123.45)
        XCTAssertEqual(dict["transactions_truncated"] as? Bool, true)
        XCTAssertGreaterThan((dict["transactions"] as? [[String: Any]])?.count ?? 0, 0)
        XCTAssertFalse(capped.contains("完整明细已展示在卡片中"), "不再谎称完整明细已展示")
        // 不超长原样返回
        XCTAssertEqual(ChatAgentRuntime.cappedModelPayload(#"{"status":"ok"}"#), #"{"status":"ok"}"#)
    }

    // MARK: - 8. 历史不回灌数字、范围随消息持久化

    @MainActor
    func testHistoryBuilderDropsOldFinanceNumbersAndAddsScopeMemo() throws {
        let scope = ChatAgentFinanceQueryScope(
            timeScope: "this_month", queryMode: "summary", keyword: "宠物", excludeKeyword: nil,
            itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
            analysisFocus: nil, asOf: now
        )
        let entries = [
            ChatAgentHistoryEntry(role: "user", content: "这个月宠物花了多少", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "12月宠物消费 ¥2,323，环比增长接近三倍。", intent: "query", hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false, financeScope: scope),
            // 旧版本消息：没有范围字段，但正文含个人账本数字 → 同样不回灌
            ChatAgentHistoryEntry(role: "assistant", content: "本月支出 ¥12,345。", intent: "query", hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "这本书 59 元，网上更便宜。", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
        ]
        let messages = ChatViewModel.buildChatAgentHistoryMessages(from: entries)
        // 财务问答对（用户句 + 旧回答）整对不回灌，只留与账本数字无关的对话；条件由系统备忘给到
        let conversationTexts = messages.filter { $0.role != "system" }.map { "\($0.role):\($0.content ?? "")" }
        XCTAssertEqual(conversationTexts, ["assistant:这本书 59 元，网上更便宜。"])
        XCTAssertFalse(messages.contains { ($0.content ?? "").contains("2,323") })
        XCTAssertFalse(messages.contains { ($0.content ?? "").contains(ChatViewModel.financeHistoryPlaceholder) },
                       "占位提示本身也不能作为 assistant 消息回灌（真模型会原样吐回）")
        let systemMessage = messages.first { $0.role == "system" }
        let memo = try XCTUnwrap(systemMessage?.content)
        XCTAssertTrue(memo.contains("time_scope=this_month"))
        XCTAssertTrue(memo.contains("keyword=宠物"))
        XCTAssertTrue(memo.contains("不要引用上一轮回答里的任何金额"))
        XCTAssertFalse(memo.contains("979.57"), "备忘只继承条件，不带任何金额")
    }

    func testFinanceScopeRoundTripAndLegacyCardDecoding() throws {
        let scope = ChatAgentFinanceQueryScope(
            timeScope: "last_month", queryMode: "list", keyword: "小石头", excludeKeyword: "医院", itemKeyword: nil,
            merchant: nil, account: "储蓄卡", category: nil, compareScope: "this_month", analysisFocus: nil, asOf: now
        )
        let encoded = try XCTUnwrap(ChatAgentFinanceMessageKeys.encodeScope(scope))
        let decoded = try XCTUnwrap(ChatAgentFinanceMessageKeys.decodeScope(from: encoded))
        XCTAssertEqual(decoded, scope)
        XCTAssertNil(ChatAgentFinanceMessageKeys.decodeScope(from: nil))
        XCTAssertNil(ChatAgentFinanceMessageKeys.decodeScope(from: "not json"))

        // 旧版本卡片 JSON 没有 financeDetail：照常解码，明细入口为 nil
        let legacy = #"{"kicker":"k","title":"t","heroValue":"¥1","heroUnit":"1 笔","heroAccent":true,"sections":[{"id":"s","title":null,"countText":null,"items":[]}],"overdueItems":[],"isEmpty":false,"leadCaption":"c","groupVoiceLabel":"g"}"#
        let payload = try XCTUnwrap(TaskQueryCardPayload.fromJSONString(legacy))
        XCTAssertNil(payload.financeDetail)
        var withDetail = payload
        withDetail.financeDetail = ChatAgentFinanceCardDetail(orderedTransactionIDs: [treatmentID.uuidString], totalCount: 1, scopeText: "12月1日–12月26日", asOfDayText: "2026年12月26日", isListMode: true)
        let roundTrip = try XCTUnwrap(TaskQueryCardPayload.fromJSONString(withDetail.toJSONString()))
        XCTAssertEqual(roundTrip.financeDetail?.transactionIDs, [treatmentID])
        XCTAssertEqual(roundTrip.financeDetail?.scopeText, "12月1日–12月26日")
    }

    // MARK: - 6e. 追问预取（性能与成本要求）：短追问先在本地查好账，省一轮「模型先调工具」的往返

    func testShortFollowUpIsPrefetchedSoModelNeedsNoToolRound() async throws {
        let previous = ChatAgentFinanceQueryScope(
            timeScope: "this_month", queryMode: "summary", keyword: "宠物", excludeKeyword: nil,
            itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
            analysisFocus: nil, asOf: now
        )
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "上个月呢？", initialFinanceScope: previous
        )
        // 模型这一轮不调工具、直接回答：上一轮的条件已由程序先查好（上月猫粮 801.65）
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "上个月「宠物」花了 ¥801.65。", toolCalls: [], finishReason: "stop"),
        ])
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "上个月呢？", previousFinanceScope: previous) { events.append($0) }
        let dropped = events.snapshot().flatMap { event -> [String] in
            if case .financeAnswerDropped(let sentences) = event { return sentences }
            return []
        }
        XCTAssertEqual(finalText, "上个月「宠物」花了 ¥801.65。", "被剔除的句子：\(dropped)")
        let rounds = events.snapshot().compactMap { event -> Int? in
            if case .completed(_, let roundsUsed) = event { return roundsUsed }
            return nil
        }
        XCTAssertEqual(rounds, [1], "预取后模型一轮就能答完，不再有「先调工具」的往返")
        let facts = events.snapshot().compactMap { event -> ChatAgentFinanceFactRecord? in
            if case .financeFacts(let record) = event { return record }
            return nil
        }
        XCTAssertEqual(facts.first?.scope.timeScope, "last_month", "用户点了新的期：按新的期查")
        XCTAssertEqual(facts.first?.scope.keyword, "宠物", "对象沿用上一轮")
        XCTAssertTrue(events.snapshot().contains { if case .paperCard = $0 { return true }; return false }, "卡片在模型开口前就已就绪")
    }

    func testPrefetchOnlyCoversSameSubjectFollowUps() async throws {
        let previous = ChatAgentFinanceQueryScope(
            timeScope: "this_month", queryMode: "summary", keyword: "宠物", excludeKeyword: nil,
            itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
            analysisFocus: nil, asOf: now
        )
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "把明细全部列出来", initialFinanceScope: previous
        )
        let list = await dispatcher.prefetchFollowUpFinanceQuery(userInput: "把明细全部列出来", previousScope: previous)
        XCTAssertEqual(list?.financeFacts?.scope.queryMode, "list")
        XCTAssertEqual(list?.financeFacts?.scope.keyword, "宠物")
        XCTAssertEqual(list?.financeFacts?.scope.timeScope, "this_month")
        let lastMonth = await dispatcher.prefetchFollowUpFinanceQuery(userInput: "上个月呢？", previousScope: previous)
        XCTAssertEqual(lastMonth?.financeFacts?.scope.timeScope, "last_month")
        XCTAssertEqual(lastMonth?.financeFacts?.scope.keyword, "宠物")
        // 换了对象 / 加了排除词 / 带新金额 / 点了账户 / 不是短追问 / 与账本无关 → 不预取，交给模型正常调工具
        for input in ["那餐饮呢？", "去掉大额的还剩多少？", "那 2323 对吧？", "这个月从现金花了多少？", "外卖呢？",
                      "帮我看一下这个月除了宠物以外在餐饮和交通上各花了多少，顺便对比上个月", "你好"] {
            let out = await dispatcher.prefetchFollowUpFinanceQuery(userInput: input, previousScope: previous)
            XCTAssertNil(out?.financeFacts, "「\(input)」不应预取")
        }
        // 真模型评测第六轮实锤：「这个月从现金花了多少」曾被当成同一对象的追问预取，答的不是现金
        XCTAssertFalse(ChatAgentLocalToolDispatcher.isDimensionFreeFollowUp("这个月从现金花了多少？", previousSubjects: ["宠物"]))
        XCTAssertTrue(ChatAgentLocalToolDispatcher.isDimensionFreeFollowUp("上个月呢？", previousSubjects: ["宠物"]))
        XCTAssertTrue(ChatAgentLocalToolDispatcher.isDimensionFreeFollowUp("你可以把明细全部列出来吗", previousSubjects: ["宠物"]))
        XCTAssertTrue(ChatAgentLocalToolDispatcher.isDimensionFreeFollowUp("那宠物呢？", previousSubjects: ["宠物"]))
        XCTAssertTrue(ChatAgentLocalToolDispatcher.isDimensionFreeFollowUp("那实际是多少钱？", previousSubjects: ["宠物"]))
        XCTAssertTrue(ChatAgentLocalToolDispatcher.isDimensionFreeFollowUp("多多少？", previousSubjects: []))
        // 没带新的对象、只是换问法：沿用上一轮条件预取
        let actual = await dispatcher.prefetchFollowUpFinanceQuery(userInput: "那实际是多少钱？", previousScope: previous)
        XCTAssertEqual(actual?.financeFacts?.scope.keyword, "宠物")
        XCTAssertEqual(actual?.financeFacts?.scope.timeScope, "this_month")
    }

    /// 「宠物和餐饮哪个花得多」→「多多少？」：两个分类的实付与差额由程序算好给模型，追问沿用上一轮点名的两个
    func testComparisonFollowUpGetsExactDifference() async throws {
        let firstAnswer = "宠物比餐饮多 ¥379.57。"
        let firstDispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "宠物和餐饮哪个花得多？"
        )
        let firstTransport = StubChatAgentTransport(rounds: [
            .init(textContent: "", toolCalls: [call("cmp", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary"}"#)], finishReason: "tool_calls"),
            .init(textContent: firstAnswer, toolCalls: [], finishReason: "stop"),
        ])
        let firstEvents = LockedBox<[ChatAgentTurnEvent]>([])
        let firstText = try await ChatAgentRuntime(transport: firstTransport, dispatcher: firstDispatcher)
            .runTurn(historyMessages: [], userInput: "宠物和餐饮哪个花得多？") { firstEvents.append($0) }
        XCTAssertEqual(firstText, firstAnswer, "差额由程序给出并登记，模型原句保留")
        let firstFacts = firstEvents.snapshot().compactMap { event -> ChatAgentFinanceFactRecord? in
            if case .financeFacts(let record) = event { return record }
            return nil
        }
        XCTAssertEqual(firstFacts.first?.scope.comparisonSubjects, ["宠物", "餐饮"])
        let comparisonJSON = firstFacts.first.map { _ in () }
        XCTAssertNotNil(comparisonJSON)

        // 追问「多多少？」：预取沿用上一轮点名的两个分类，模型一轮答完
        let previous = try XCTUnwrap(firstFacts.first?.scope)
        let followUpDispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "多多少？", initialFinanceScope: previous
        )
        let followUpTransport = StubChatAgentTransport(rounds: [
            .init(textContent: firstAnswer, toolCalls: [], finishReason: "stop"),
        ])
        let followUpEvents = LockedBox<[ChatAgentTurnEvent]>([])
        let followUpText = try await ChatAgentRuntime(transport: followUpTransport, dispatcher: followUpDispatcher)
            .runTurn(historyMessages: [], userInput: "多多少？", previousFinanceScope: previous) { followUpEvents.append($0) }
        XCTAssertEqual(followUpText, firstAnswer)
        let rounds = followUpEvents.snapshot().compactMap { event -> Int? in
            if case .completed(_, let roundsUsed) = event { return roundsUsed }
            return nil
        }
        XCTAssertEqual(rounds, [1])
        let followUpFacts = followUpEvents.snapshot().compactMap { event -> ChatAgentFinanceFactRecord? in
            if case .financeFacts(let record) = event { return record }
            return nil
        }
        XCTAssertEqual(followUpFacts.first?.scope.comparisonSubjects, ["宠物", "餐饮"], "追问沿用上一轮点名的两个分类")
        XCTAssertTrue(followUpFacts.first?.tokens.contains { token in
            token.value == Decimal(string: "379.57")! && token.subject == "宠物/餐饮"
        } ?? false, "差额作为事实登记，主体是这两个分类")
        // 算错的差额过不了核验
        let wrongDispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "多多少？", initialFinanceScope: previous
        )
        let wrongTransport = StubChatAgentTransport(rounds: [.init(textContent: "宠物比餐饮多 ¥379.58。", toolCalls: [], finishReason: "stop")])
        let wrongText = try await ChatAgentRuntime(transport: wrongTransport, dispatcher: wrongDispatcher)
            .runTurn(historyMessages: [], userInput: "多多少？", previousFinanceScope: previous) { _ in }
        XCTAssertNotEqual(wrongText, "宠物比餐饮多 ¥379.58。")
    }

    // MARK: - 6f. 程序陈述在气泡里只出现一次（真实模型基准实锤：一句话追问触发 3 次查账，同一段陈述被贴了 3 遍）

    func testRepeatedQueriesInOneTurnDoNotRepeatTheProgramStatement() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "这个月宠物怎么样"
        )
        let first = call("q_a", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"宠物"}"#)
        let second = call("q_b", #"{"domain":"finance","time_scope":"this_month","query_mode":"list","keyword":"宠物"}"#)
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "", toolCalls: [first, second], finishReason: "tool_calls"),
            .init(textContent: "", toolCalls: [], finishReason: "stop"),
        ])
        let finalText = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "这个月宠物怎么样") { _ in }
        let occurrences = finalText.components(separatedBy: "「宠物」支出共").count - 1
        XCTAssertEqual(occurrences, 1, "同一笔账查了两次，陈述只应出现一次：\(finalText)")
    }

    func testModelEchoingTheProgramStatementIsShownOnlyOnce() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: makeProvider(), nowProvider: { self.day(12, 26, 18) },
            currentUserInput: "这个月宠物花了多少钱"
        )
        let toolCall = call("q_echo", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"宠物"}"#)
        // 先拿到程序陈述的原话，再让「模型」把它原样复述一遍、后面跟一句会被剔除的近似数
        let probe = await dispatcher.execute(toolCall: toolCall)
        let caption = try XCTUnwrap(probe.financeFacts?.programCaption)
        let echoTransport = StubChatAgentTransport(rounds: [
            .init(textContent: "", toolCalls: [call("q_echo_2", #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"宠物"}"#)], finishReason: "tool_calls"),
            .init(textContent: caption + "大概占了一半。", toolCalls: [], finishReason: "stop"),
        ])
        let finalText = try await ChatAgentRuntime(transport: echoTransport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "这个月宠物花了多少钱") { _ in }
        let occurrences = finalText.components(separatedBy: "「宠物」支出共").count - 1
        XCTAssertEqual(occurrences, 1, "模型复述的陈述与程序附上的陈述只能留一份：\(finalText)")
        XCTAssertFalse(finalText.contains("大概"), "近似数仍然不进正文")
        XCTAssertTrue(finalText.hasSuffix(caption), "陈述由程序在末尾给出一次")
        // 只在复述陈述、没有别的内容时，正文就是那一句陈述
        XCTAssertEqual(ChatAgentRuntime.removingStatementEchoes(caption, captions: [caption]), "")
        XCTAssertEqual(ChatAgentRuntime.removingStatementEchoes("今天天气不错。" + caption, captions: [caption]), "今天天气不错。")
    }
}
