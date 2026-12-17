//
//  ChatAgentContractTests.swift
//  HoloTests
//
//  跨端接口契约测试（真源：HoloBackend/src/app.js + HoloBackend/src/prompts/chatAgentTools.js +
//  HoloBackend/src/providers/openAICompatibleProvider.js）。
//  变更义务：改任一端必须同步另一端与本文件；禁止为了让测试变绿而单方面修改字面量迁就 iOS 模型。
//

import XCTest
import CoreData
@testable import Holo

final class ChatAgentContractTests: XCTestCase {

    // MARK: - 1. 工具目录真源与请求体编码契约（对齐 HoloBackend/src/prompts/chatAgentTools.js）

    func testRequestBodyEncodesChatAgentContract() throws {
        let toolCall = ChatAgentToolCall(
            id: "call_1",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"this_week","query_mode":"budget","keyword":"餐饮"}"#
        )
        let body = ChatAgentCompletionRequest(
            messages: [
                .user("看看这周餐饮超预算没"),
                .assistantToolCalls([toolCall], content: nil),
                .toolResult(toolCallId: "call_1", content: #"{"spent":320,"budget":500}"#),
            ],
            stream: true,
            usageActionId: "turn-uuid-001",
            profileBrief: "叫我林同学"
        )

        let data = try JSONEncoder().encode(body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["purpose"] as? String, "chat_agent")
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertEqual(json["tool_choice"] as? String, "auto")
        XCTAssertEqual(json["parallel_tool_calls"] as? Bool, true)
        XCTAssertEqual(json["usageActionId"] as? String, "turn-uuid-001")
        XCTAssertEqual(json["profileBrief"] as? String, "叫我林同学")

        let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 6)
        let toolNames = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        XCTAssertEqual(toolNames, [
            "query_life_data",
            "manage_tasks",
            "manage_finance",
            "manage_life_records",
            "manage_focus_and_context",
            "launch_deep_analysis",
        ])

        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 3)
        // assistant 发起 tool_calls 且无正文时必须显式编码 content: null（对齐后端 app.js 校验）
        XCTAssertEqual(messages[1]["role"] as? String, "assistant")
        XCTAssertTrue(messages[1]["content"] is NSNull)
        XCTAssertEqual((messages[1]["tool_calls"] as? [[String: Any]])?.count, 1)
        // tool 消息必须携带 tool_call_id
        XCTAssertEqual(messages[2]["role"] as? String, "tool")
        XCTAssertEqual(messages[2]["tool_call_id"] as? String, "call_1")
    }

    // MARK: - 2. 真实后端 SSE 流式分片拼接契约（字面量源自 openAICompatibleProvider.js 测试真源）

    func testSSEAccumulatorMergesConcurrentToolCallDeltas() {
        let sseLines = [
            ": hb",
            #"data: {"choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"manage_tasks","arguments":""}}]}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"action\":\"update\""}}]}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":",\"target_keyword\":\"会议\"}"}},{"index":1,"id":"call_b","type":"function","function":{"name":"query_life_data","arguments":"{\"domain\":\"finance\"}"}}]}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#,
            "data: [DONE]",
        ]

        var accumulator = ChatAgentSSEAccumulator()
        var textDeltas: [String] = []
        for line in sseLines {
            if let text = accumulator.consume(line: line) {
                textDeltas.append(text)
            }
        }

        let outcome = accumulator.finalize()
        XCTAssertTrue(textDeltas.isEmpty)
        XCTAssertEqual(outcome.textContent, "")
        XCTAssertEqual(outcome.finishReason, "tool_calls")
        XCTAssertEqual(outcome.toolCalls.count, 2)
        XCTAssertEqual(outcome.toolCalls[0].id, "call_a")
        XCTAssertEqual(outcome.toolCalls[0].function.name, "manage_tasks")
        XCTAssertEqual(outcome.toolCalls[0].function.arguments, #"{"action":"update","target_keyword":"会议"}"#)
        XCTAssertEqual(outcome.toolCalls[1].id, "call_b")
        XCTAssertEqual(outcome.toolCalls[1].function.name, "query_life_data")
        XCTAssertEqual(outcome.toolCalls[1].function.arguments, #"{"domain":"finance"}"#)
    }

    // MARK: - 3. 端云多轮循环、并发执行、单 usageActionId 防重扣与 3 轮上限护栏

    func testRuntimeReusesSingleUsageActionIdAndExecutesConcurrentTools() async throws {
        let transport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "c1", name: "manage_tasks", arguments: #"{"action":"update"}"#),
                    ChatAgentToolCall(id: "c2", name: "query_life_data", arguments: #"{"domain":"finance","time_scope":"this_week","query_mode":"budget"}"#),
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(
                textContent: "会议已调整，本周餐饮还在预算内。",
                toolCalls: [],
                finishReason: "stop"
            ),
        ])
        let dispatcher = StubChatAgentDispatcher()
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher, maxToolRounds: 3)

        let eventsBox = LockedBox<[ChatAgentTurnEvent]>([])
        let finalText = try await runtime.runTurn(
            historyMessages: [],
            userInput: "把明天两点的会推到周五，顺便看看这周餐饮超预算没",
            usageActionId: "stable-turn-id-999",
            onEvent: { event in
                eventsBox.append(event)
            }
        )

        XCTAssertEqual(finalText, "会议已调整，本周餐饮还在预算内。")
        // 验证两轮云端请求全部复用同一个 usageActionId（后端幂等账本只扣 1 次 2 积分）
        let capturedActionIds = await transport.recordedUsageActionIds
        XCTAssertEqual(capturedActionIds, ["stable-turn-id-999", "stable-turn-id-999"])
        // 验证两个工具都被执行
        let executedIDs = await dispatcher.executedCallIds
        XCTAssertEqual(Set(executedIDs), Set(["c1", "c2"]))
    }

    func testRuntimeEnforcesMaxToolRoundsCap() async throws {
        // 模拟模型不断要求调工具，第 4 轮必须强制传空 tools 收口，避免死循环
        let repeatingCall = ChatAgentRoundOutcome(
            textContent: "",
            toolCalls: [ChatAgentToolCall(id: "loop_1", name: "query_life_data", arguments: #"{"domain":"tasks","time_scope":"today","query_mode":"list"}"#)],
            finishReason: "tool_calls"
        )
        let finalRound = ChatAgentRoundOutcome(
            textContent: "基于已查到的数据先为你总结如下。",
            toolCalls: [],
            finishReason: "stop"
        )
        let transport = StubChatAgentTransport(rounds: [repeatingCall, repeatingCall, finalRound])
        let dispatcher = StubChatAgentDispatcher()
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher, maxToolRounds: 2)

        let text = try await runtime.runTurn(
            historyMessages: [],
            userInput: "查今天任务",
            usageActionId: "cap-turn-1",
            onEvent: { _ in }
        )

        XCTAssertEqual(text, "基于已查到的数据先为你总结如下。")
        let toolCounts = await transport.recordedToolCounts
        XCTAssertEqual(toolCounts, [6, 6, 0], "超出 maxToolRounds 后的收口轮必须清空 tools 强制模型收敛")
    }

    // MARK: - 4. 三档风险门控红线：先查后拦（无匹配诚实返回 not_found），删除绝不静默执行

    func testWriteAdapterChecksBeforeGatingAndBlocksRedDelete() async {
        // 场景 A：待办里根本没有该关键词的任务 → 必须先查出 0 条并返回 not_found，绝不对不存在的任务瞎弹删除确认
        let missingTaskCall = ChatAgentToolCall(
            id: "del_missing",
            name: "manage_tasks",
            arguments: #"{"action":"batch_delete","target_keyword":"绝对不存在的会议关键词_999"}"#
        )
        let missingOutput = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageTasks,
            args: ["action": "batch_delete", "target_keyword": "绝对不存在的会议关键词_999"],
            toolCall: missingTaskCall
        )
        XCTAssertTrue(missingOutput.modelResultJSON.contains("\"status\":\"not_found\""))
        XCTAssertTrue(missingOutput.modelResultJSON.contains("\"matched_count\":0"))
        XCTAssertNil(missingOutput.paperCard)

        // 场景 B：账单删除绝不静默执行，先查库并带红灯标记（无匹配返回 not_found，有匹配返回 awaiting_user_confirmation）
        let deleteFinanceCall = ChatAgentToolCall(
            id: "del_2",
            name: "manage_finance",
            arguments: #"{"action":"delete_transaction","target_keyword":"咖啡"}"#
        )
        let finDeleteOutput = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageFinance,
            args: ["action": "delete_transaction", "target_keyword": "咖啡"],
            toolCall: deleteFinanceCall
        )
        XCTAssertTrue(
            finDeleteOutput.modelResultJSON.contains("awaiting_user_confirmation")
                || finDeleteOutput.modelResultJSON.contains("\"status\":\"not_found\"")
        )
        XCTAssertFalse(finDeleteOutput.modelResultJSON.contains("\"status\":\"applied\""))
        XCTAssertTrue(finDeleteOutput.modelResultJSON.contains("\"risk_tier\":\"red\""))
    }

    func testGoalStatusIsLocalizedToChinese() {
        XCTAssertEqual(ChatAgentLocalToolDispatcher.localizedGoalStatus("active"), "进行中")
        XCTAssertEqual(ChatAgentLocalToolDispatcher.localizedGoalStatus("completed"), "已完成")
        XCTAssertEqual(ChatAgentLocalToolDispatcher.localizedGoalStatus("paused"), "已暂停")
        XCTAssertEqual(ChatAgentLocalToolDispatcher.localizedGoalStatus("archived"), "已归档")
    }

    // MARK: - 5. 线上实测回归：剥离 </think> / <think>...</think> 思考标签 & 同轮重复 tool_call 去重

    func testSSEAccumulatorStripsStrayAndChunkedThinkTags() {
        let sseLines = [
            #"data: {"choices":[{"index":0,"delta":{"content":"\n</thi"}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"content":"nk>\n\n东林，"}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"content":"<think>内部推"}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"content":"理内容</think>已确认。"}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#,
            "data: [DONE]",
        ]

        var accumulator = ChatAgentSSEAccumulator()
        var streamed = ""
        for line in sseLines {
            if let chunk = accumulator.consume(line: line) {
                streamed += chunk
            }
        }
        let outcome = accumulator.finalize()

        XCTAssertFalse(streamed.contains("think"))
        XCTAssertEqual(streamed, "东林，已确认。")
        XCTAssertEqual(outcome.textContent, "东林，已确认。")
    }

    func testRuntimeDeduplicatesIdenticalToolCallsAndDiscardsIntermediatePreamble() async throws {
        let transport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(
                textContent: "东林，正在帮你清理日程里的会议安排。",
                toolCalls: [
                    ChatAgentToolCall(id: "dup_1", name: "manage_tasks", arguments: #"{"action":"delete","target_keyword":"会议"}"#),
                    ChatAgentToolCall(id: "dup_2", name: "manage_tasks", arguments: #"{"action":"delete","target_keyword":"会议"}"#),
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(
                textContent: "删除会议属于高风险操作，请确认是否继续。",
                toolCalls: [],
                finishReason: "stop"
            ),
        ])
        let dispatcher = StubChatAgentDispatcher()
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher)

        let finalText = try await runtime.runTurn(
            historyMessages: [],
            userInput: "把会议全部取消",
            usageActionId: "dedup-turn-1",
            onEvent: { _ in }
        )

        // 最终回复只保留最终轮，不拼接过渡轮文本
        XCTAssertEqual(finalText, "删除会议属于高风险操作，请确认是否继续。")
        // 同轮重复的 manage_tasks 只执行 1 次
        let executed = await dispatcher.executedCallIds
        XCTAssertEqual(executed.count, 1)
    }

    // MARK: - 6. 全模块深度查询、备注/标签/项目检索、隐私过滤与跨模块全域检索

    func testQueryToolSchemaIncludesFocusAndAllDomains() throws {
        let data = try JSONEncoder().encode(ChatAgentToolCatalog.allTools)
        let tools = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let queryTool = try XCTUnwrap(tools.first { ($0["function"] as? [String: Any])?["name"] as? String == "query_life_data" })
        let params = try XCTUnwrap((queryTool["function"] as? [String: Any])?["parameters"] as? [String: Any])
        let props = try XCTUnwrap(params["properties"] as? [String: Any])
        let domainProp = try XCTUnwrap(props["domain"] as? [String: Any])
        let domains = try XCTUnwrap(domainProp["enum"] as? [String])
        XCTAssertEqual(domains, [
            "finance", "tasks", "habits", "anniversaries", "thoughts",
            "health", "goals", "focus", "memory", "matters", "overview", "all",
        ])
    }

    func testFinanceQueryReturnsRichDetailsMatchesProjectTagsAccountsAndSkipsEmptyCard() async throws {
        let fixedNow = Self.makeDate(2026, 12, 15, 14, 0)
        let provider = StubLifeDataProvider.richSample(now: fixedNow)
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { fixedNow })

        // 按财务项目名检索，验证传给模型的明细包含备注、账户、项目、对象标签，且同步附带项目与账户余额
        let projCall = ChatAgentToolCall(
            id: "fin_proj",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"this_month","query_mode":"search","keyword":"京都旅行"}"#
        )
        let projOut = await dispatcher.execute(toolCall: projCall)
        let projJSON = try Self.parseJSON(projOut.modelResultJSON)
        XCTAssertEqual(projJSON["expense_count"] as? Int, 1)
        XCTAssertEqual(projJSON["card_rendered"] as? Bool, true)
        XCTAssertNotNil(projOut.paperCard)
        let txs = try XCTUnwrap(projJSON["transactions"] as? [[String: Any]])
        XCTAssertEqual(txs.count, 1)
        XCTAssertEqual(txs[0]["project"] as? String, "京都旅行")
        XCTAssertEqual(txs[0]["account"] as? String, "招商银行")
        XCTAssertEqual(txs[0]["remark"] as? String, "含早餐与温泉税")
        XCTAssertEqual(txs[0]["objects"] as? [String], ["妈妈"])

        // 按标签/对象检索
        let tagCall = ChatAgentToolCall(
            id: "fin_tag",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"this_month","query_mode":"search","keyword":"妈妈"}"#
        )
        let tagOut = await dispatcher.execute(toolCall: tagCall)
        let tagJSON = try Self.parseJSON(tagOut.modelResultJSON)
        XCTAssertEqual(tagJSON["expense_count"] as? Int, 1)

        // 查无数据时绝不贴空卡
        let emptyCall = ChatAgentToolCall(
            id: "fin_empty",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"this_month","query_mode":"search","keyword":"不存在的商户XYZ"}"#
        )
        let emptyOut = await dispatcher.execute(toolCall: emptyCall)
        let emptyJSON = try Self.parseJSON(emptyOut.modelResultJSON)
        XCTAssertEqual(emptyJSON["card_rendered"] as? Bool, false)
        XCTAssertEqual(emptyJSON["is_empty"] as? Bool, true)
        XCTAssertNil(emptyOut.paperCard)

        // 退款冲减净支出校验（1680 支出 - 200 退款 = 1480 净支出，且不计入收入）
        var refundProvider = provider
        refundProvider.finance = ChatAgentFinanceDataset(
            transactions: provider.finance.transactions + [
                ChatAgentTransactionSnapshot(
                    id: UUID(),
                    date: fixedNow,
                    isExpense: false,
                    isIncome: false,
                    isRefund: true,
                    amount: 200.0,
                    categoryName: "酒店住宿",
                    parentCategoryName: "旅行",
                    note: "温泉旅馆退押金",
                    remark: nil,
                    accountName: "招商银行",
                    projectName: "京都旅行",
                    tags: ["妈妈"]
                ),
            ],
            accounts: provider.finance.accounts,
            projects: provider.finance.projects,
            objectTagNames: provider.finance.objectTagNames,
            budgetSummary: provider.finance.budgetSummary
        )
        let refundDispatcher = ChatAgentLocalToolDispatcher(dataProvider: refundProvider, nowProvider: { fixedNow })
        let refundOut = await refundDispatcher.execute(toolCall: projCall)
        let refundJSON = try Self.parseJSON(refundOut.modelResultJSON)
        XCTAssertEqual(refundJSON["expense_total"] as? Double, 1480.0)
        XCTAssertEqual(refundJSON["refund_total"] as? Double, 200.0)
        XCTAssertEqual(refundJSON["income_total"] as? Double, 0.0)
    }

    func testFinanceExcludeKeywordYearMonthAndCategoryBreakdown() async throws {
        let fixedNow = Self.makeDate(2026, 12, 16, 12, 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current

        // 1. YYYY-MM 精确解析为整月窗口（2026-10 → 2026年10月，31天），不退化为「近 30 天」
        let octWindow = ChatAgentLocalToolDispatcher.resolveDateWindow(
            timeScope: "2026-10",
            now: fixedNow,
            calendar: calendar
        )
        XCTAssertEqual(octWindow.label, "2026年10月")
        let octStartComps = calendar.dateComponents([.year, .month, .day], from: try XCTUnwrap(octWindow.start))
        let octEndComps = calendar.dateComponents([.year, .month, .day], from: octWindow.end)
        XCTAssertEqual(octStartComps.year, 2026)
        XCTAssertEqual(octStartComps.month, 10)
        XCTAssertEqual(octStartComps.day, 1)
        XCTAssertEqual(octEndComps.month, 10)
        XCTAssertEqual(octEndComps.day, 31)

        // 2. 财务排除筛选（如剔除「日本旅游」）+ 确定性全量分类汇总 + 日均支出 + 思考胶囊排除笔数
        let octDay5 = Self.makeDate(2026, 10, 5, 12, 0)
        let octDay12 = Self.makeDate(2026, 10, 12, 18, 0)
        let octDay20 = Self.makeDate(2026, 10, 20, 9, 0)
        var provider = StubLifeDataProvider.richSample(now: fixedNow)
        provider.finance = ChatAgentFinanceDataset(
            transactions: [
                ChatAgentTransactionSnapshot(
                    id: UUID(),
                    date: octDay5,
                    isExpense: true,
                    isIncome: false,
                    isRefund: false,
                    amount: 6500.0,
                    categoryName: "旅游",
                    parentCategoryName: nil,
                    note: "东京机票",
                    remark: nil,
                    accountName: "招商银行",
                    projectName: "日本旅游",
                    tags: ["旅行"]
                ),
                ChatAgentTransactionSnapshot(
                    id: UUID(),
                    date: octDay12,
                    isExpense: true,
                    isIncome: false,
                    isRefund: false,
                    amount: 120.0,
                    categoryName: "餐饮",
                    parentCategoryName: nil,
                    note: "午餐外卖",
                    remark: nil,
                    accountName: "招商银行",
                    projectName: nil,
                    tags: []
                ),
                ChatAgentTransactionSnapshot(
                    id: UUID(),
                    date: octDay20,
                    isExpense: true,
                    isIncome: false,
                    isRefund: false,
                    amount: 80.0,
                    categoryName: "餐饮",
                    parentCategoryName: nil,
                    note: "火锅",
                    remark: nil,
                    accountName: "招商银行",
                    projectName: nil,
                    tags: []
                ),
                ChatAgentTransactionSnapshot(
                    id: UUID(),
                    date: octDay20,
                    isExpense: true,
                    isIncome: false,
                    isRefund: false,
                    amount: 110.0,
                    categoryName: "交通",
                    parentCategoryName: nil,
                    note: "打车",
                    remark: nil,
                    accountName: "招商银行",
                    projectName: nil,
                    tags: []
                ),
            ],
            accounts: provider.finance.accounts,
            projects: provider.finance.projects,
            objectTagNames: [],
            budgetSummary: nil
        )

        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { fixedNow })
        let call = ChatAgentToolCall(
            id: "fin_oct_excl",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-10","query_mode":"summary","exclude_keyword":"日本旅游"}"#
        )
        let out = await dispatcher.execute(toolCall: call)
        let json = try Self.parseJSON(out.modelResultJSON)

        XCTAssertEqual(json["scope_label"] as? String, "2026年10月")
        XCTAssertEqual(json["expense_total"] as? Double, 310.0)
        XCTAssertEqual(json["expense_count"] as? Int, 3)
        XCTAssertEqual(json["excluded_count"] as? Int, 1)
        XCTAssertEqual(json["excluded_expense_total"] as? Double, 6500.0)
        XCTAssertEqual(json["window_days"] as? Int, 31)
        XCTAssertEqual(json["daily_avg_expense"] as? Double, 10.0)

        let breakdown = try XCTUnwrap(json["category_breakdown"] as? [[String: Any]])
        XCTAssertEqual(breakdown.count, 2)
        XCTAssertEqual(breakdown[0]["category"] as? String, "餐饮")
        XCTAssertEqual(breakdown[0]["amount"] as? Double, 200.0)
        XCTAssertEqual(breakdown[0]["count"] as? Int, 2)
        XCTAssertEqual(breakdown[1]["category"] as? String, "交通")
        XCTAssertEqual(breakdown[1]["amount"] as? Double, 110.0)

        XCTAssertEqual(out.stepDetail, "3 笔（已剔除 1 笔）")
        XCTAssertTrue(out.dataSource?.summary.contains("2026年10月") == true)
        XCTAssertTrue(out.paperCard?.title.contains("已剔除日本旅游") == true)
    }

    func testTasksGoalsHabitsAnniversariesFocusExposeFullFields() async throws {
        let fixedNow = Self.makeDate(2026, 12, 15, 14, 0)
        let provider = StubLifeDataProvider.richSample(now: fixedNow)
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { fixedNow })

        // 1. 任务：支持备注/子步骤检索 + 已完成历史查询 + 自动全时间兜底
        let taskCall = ChatAgentToolCall(
            id: "t1",
            name: "query_life_data",
            arguments: #"{"domain":"tasks","time_scope":"today","query_mode":"search","keyword":"空腹抽血"}"#
        )
        let taskOut = await dispatcher.execute(toolCall: taskCall)
        let taskJSON = try Self.parseJSON(taskOut.modelResultJSON)
        XCTAssertEqual(taskJSON["total_count"] as? Int, 1)
        XCTAssertEqual(taskJSON["completed_count"] as? Int, 1)
        let taskItems = try XCTUnwrap(taskJSON["tasks"] as? [[String: Any]])
        XCTAssertEqual(taskItems[0]["desc"] as? String, "记得带医保卡，早上空腹抽血")
        XCTAssertEqual(taskItems[0]["list"] as? String, "健康管理")
        XCTAssertEqual((taskItems[0]["subtasks"] as? [[String: Any]])?.count, 2)
        XCTAssertNotNil(taskItems[0]["completed_at"])

        // 2. 目标：返回描述、进度、截止时间、关联任务与习惯
        let goalCall = ChatAgentToolCall(
            id: "g1",
            name: "query_life_data",
            arguments: #"{"domain":"goals","time_scope":"all","query_mode":"list"}"#
        )
        let goalOut = await dispatcher.execute(toolCall: goalCall)
        let goalJSON = try Self.parseJSON(goalOut.modelResultJSON)
        let goals = try XCTUnwrap(goalJSON["goals"] as? [[String: Any]])
        XCTAssertEqual(goals.count, 1)
        XCTAssertEqual(goals[0]["summary"] as? String, "年底前跑完半马并把静息心率降到 58")
        XCTAssertEqual(goals[0]["progress_percent"] as? Int, 70)
        XCTAssertEqual(goals[0]["deadline"] as? String, "2026-12-31")
        XCTAssertEqual((goals[0]["linked_tasks"] as? [String])?.isEmpty, false)
        XCTAssertEqual((goals[0]["linked_habits"] as? [String])?.isEmpty, false)

        // 3. 习惯：返回习惯备注、完成率、历史打卡备注，并支持按打卡备注搜索
        let habitCall = ChatAgentToolCall(
            id: "h1",
            name: "query_life_data",
            arguments: #"{"domain":"habits","time_scope":"recent_30d","query_mode":"search","keyword":"膝盖"}"#
        )
        let habitOut = await dispatcher.execute(toolCall: habitCall)
        let habitJSON = try Self.parseJSON(habitOut.modelResultJSON)
        let habits = try XCTUnwrap(habitJSON["habits"] as? [[String: Any]])
        XCTAssertEqual(habits.count, 1)
        XCTAssertEqual(habits[0]["description"] as? String, "每周三次轻松跑，热身 10 分钟")
        XCTAssertEqual(habits[0]["completion_rate_7d"] as? Int, 86)
        let recs = try XCTUnwrap(habits[0]["recent_records"] as? [[String: Any]])
        XCTAssertEqual(recs[0]["note"] as? String, "今天左膝盖有点紧，配速放慢")

        // 4. 纪念日：返回备注、原始年份、周年数
        let annCall = ChatAgentToolCall(
            id: "a1",
            name: "query_life_data",
            arguments: #"{"domain":"anniversaries","time_scope":"all","query_mode":"list","keyword":"妈妈"}"#
        )
        let annOut = await dispatcher.execute(toolCall: annCall)
        let annJSON = try Self.parseJSON(annOut.modelResultJSON)
        let anns = try XCTUnwrap(annJSON["anniversaries"] as? [[String: Any]])
        XCTAssertEqual(anns.count, 1)
        XCTAssertEqual(anns[0]["original_year"] as? Int, 1966)
        XCTAssertEqual(anns[0]["anniversary_number"] as? Int, 60)
        XCTAssertEqual(anns[0]["note"] as? String, "提前一周订体检套餐和鲜花")

        // 5. 专注记录
        let focusCall = ChatAgentToolCall(
            id: "f1",
            name: "query_life_data",
            arguments: #"{"domain":"focus","time_scope":"this_week","query_mode":"summary"}"#
        )
        let focusOut = await dispatcher.execute(toolCall: focusCall)
        let focusJSON = try Self.parseJSON(focusOut.modelResultJSON)
        XCTAssertEqual(focusJSON["total_minutes"] as? Int, 45)
        XCTAssertEqual(focusJSON["session_count"] as? Int, 1)
        XCTAssertNotNil(focusOut.paperCard)
    }

    func testHealthAndOverviewAndCrossDomainAllSearch() async throws {
        let fixedNow = Self.makeDate(2026, 12, 15, 14, 0)
        var provider = StubLifeDataProvider.richSample(now: fixedNow)
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { fixedNow })

        // 1. 健康有数据
        let healthCall = ChatAgentToolCall(
            id: "hl_1",
            name: "query_life_data",
            arguments: #"{"domain":"health","time_scope":"recent_7d","query_mode":"summary"}"#
        )
        let healthOut = await dispatcher.execute(toolCall: healthCall)
        let healthJSON = try Self.parseJSON(healthOut.modelResultJSON)
        XCTAssertEqual(healthJSON["status"] as? String, "ok")
        XCTAssertEqual(healthJSON["has_data"] as? Bool, true)
        XCTAssertEqual(healthJSON["latest_weight_kg"] as? Double, 68.4)
        XCTAssertEqual(healthJSON["avg_hrv_ms"] as? Double, 62.5)
        XCTAssertEqual(healthJSON["body_load_summary"] as? String, "今日恢复良好，适合中等强度训练")
        XCTAssertEqual((healthJSON["sleep_nights"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((healthJSON["workouts"] as? [[String: Any]])?.count, 1)

        // 2. 健康无权限/平台降级诚实返回空态边界
        provider.health = ChatAgentHealthSnapshot(
            availability: .unauthorized,
            message: "尚未开启 Apple 健康读取授权",
            totalSteps: nil, avgDailySteps: nil, avgActiveMinutes: nil, avgStandHours: nil,
            latestWeightKg: nil, latestBodyFatPercent: nil, avgRestingHeartRate: nil, avgHrvMs: nil,
            bodyLoadSummary: nil, bodyLoadPeakWindow: nil, bodyLoadCalibration: nil,
            sleepNights: [], workouts: [], moodDistribution: [:], recentMoodRecords: []
        )
        let unauthDispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { fixedNow })
        let unauthOut = await unauthDispatcher.execute(toolCall: healthCall)
        let unauthJSON = try Self.parseJSON(unauthOut.modelResultJSON)
        XCTAssertEqual(unauthJSON["status"] as? String, "unauthorized")
        XCTAssertEqual(unauthJSON["has_data"] as? Bool, false)
        XCTAssertNil(unauthOut.paperCard)

        // 3. 今日概览含今日重点安排
        let overviewCall = ChatAgentToolCall(
            id: "ov_1",
            name: "query_life_data",
            arguments: #"{"domain":"overview","time_scope":"today","query_mode":"summary"}"#
        )
        let overviewOut = await dispatcher.execute(toolCall: overviewCall)
        let overviewJSON = try Self.parseJSON(overviewOut.modelResultJSON)
        let todayPlan = try XCTUnwrap(overviewJSON["today_plan"] as? [String: Any])
        XCTAssertEqual(todayPlan["has_active_plan"] as? Bool, true)
        XCTAssertEqual((todayPlan["focus_entries"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(overviewJSON["focus_minutes"] as? Int, 45)

        // 4. 跨模块全域检索（domain = "all"）一次命中任务、财务、想法、纪念日
        let allCall = ChatAgentToolCall(
            id: "all_1",
            name: "query_life_data",
            arguments: #"{"domain":"all","time_scope":"all","query_mode":"search","keyword":"体检"}"#
        )
        let allOut = await dispatcher.execute(toolCall: allCall)
        let allJSON = try Self.parseJSON(allOut.modelResultJSON)
        let matchedDomains = Set((allJSON["matched_domains"] as? [String]) ?? [])
        XCTAssertTrue(matchedDomains.contains("tasks"))
        XCTAssertTrue(matchedDomains.contains("thoughts"))
        XCTAssertTrue(matchedDomains.contains("anniversaries"))
        XCTAssertEqual(allJSON["card_rendered"] as? Bool, true)
        XCTAssertNotNil(allOut.paperCard)
    }

    @MainActor
    func testThoughtsPrivacyFilterStrictlyExcludesPrivateTaggedThoughts() throws {
        // 复用主工程 ManagedObjectModel 构造纯内存容器，验证 ThoughtAIAudience.aiVisibleOnly 绝不泄露私密想法
        let model = CoreDataStack.shared.persistentContainer.managedObjectModel
        let container = NSPersistentContainer(name: "HoloPrivacyTest", managedObjectModel: model)
        let desc = NSPersistentStoreDescription()
        desc.type = NSInMemoryStoreType
        container.persistentStoreDescriptions = [desc]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        XCTAssertNil(loadError)

        let ctx = container.viewContext
        let privateTag = ThoughtTag(context: ctx)
        privateTag.id = UUID()
        privateTag.name = "私密日记"
        privateTag.excludeFromAI = true
        privateTag.usageCount = 1

        let publicThought = Thought(context: ctx)
        publicThought.id = UUID()
        publicThought.content = "关于体检复查的公开备忘"
        publicThought.createdAt = Date()
        publicThought.updatedAt = Date()

        let secretThought = Thought(context: ctx)
        secretThought.id = UUID()
        secretThought.content = "绝对不可泄露给AI的体检隐私细节"
        secretThought.createdAt = Date()
        secretThought.updatedAt = Date()

        let assignment = ThoughtTagAssignment(context: ctx)
        assignment.id = UUID()
        assignment.thought = secretThought
        assignment.tag = privateTag
        assignment.source = ThoughtTagAssignment.Source.manual.rawValue
        assignment.assignedAt = Date()

        try ctx.save()

        let visible = ThoughtAIAudience.aiVisibleOnly([publicThought, secretThought])
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(visible.first?.id, publicThought.id)
        XCTAssertFalse(visible.contains(where: { $0.id == secretThought.id }))
    }

    // MARK: - 方案 A 思考胶囊与跨通道通用记忆契约

    func testQueryLifeDataSchemaIncludesMemoryDomain() throws {
        let data = try JSONEncoder().encode(ChatAgentToolCatalog.allTools)
        let tools = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let queryTool = try XCTUnwrap(tools.first {
            (($0["function"] as? [String: Any])?["name"] as? String) == "query_life_data"
        })
        let fn = try XCTUnwrap(queryTool["function"] as? [String: Any])
        let params = try XCTUnwrap(fn["parameters"] as? [String: Any])
        let props = try XCTUnwrap(params["properties"] as? [String: Any])
        let domain = try XCTUnwrap(props["domain"] as? [String: Any])
        let enumValues = try XCTUnwrap(domain["enum"] as? [String])
        XCTAssertTrue(enumValues.contains("memory"))
    }

    func testThinkingTraceSummaryCoversStandardSparseAndPureChatStates() {
        // 1. 纯闲聊（0 步骤、0 记忆、0 数据源）完成后自动退场
        let pureChat = ChatThinkingTrace(status: .completed)
        XCTAssertFalse(pureChat.shouldDisplayWhenFinished)

        // 2. 稀疏态（仅 1 步无记忆）直白写出动作与命中
        let sparse = ChatThinkingTrace(
            status: .completed,
            steps: [ChatThinkingStep(title: "正在查看今日待办…", detail: "3 项未完成", state: .done, domainLabel: "日程")],
            dataSources: [ChatThinkingDataSource(domainLabel: "日程", summary: "今日 · 3 项")]
        )
        XCTAssertTrue(sparse.shouldDisplayWhenFinished)
        XCTAssertEqual(sparse.collapsedSummaryText, "查看了今日待办（3 项未完成）")

        // 3. 常规多源调用（记忆 + 多生活领域）
        let multi = ChatThinkingTrace(
            status: .completed,
            steps: [
                ChatThinkingStep(title: "查看本周餐饮账单", detail: "12 笔", state: .done, domainLabel: "账单"),
                ChatThinkingStep(title: "查看明日日程", detail: "4 项", state: .done, domainLabel: "日程"),
            ],
            dataSources: [
                ChatThinkingDataSource(domainLabel: "账单", summary: "本周 · 12 笔"),
                ChatThinkingDataSource(domainLabel: "日程", summary: "明日 · 4 项"),
            ],
            memoryReferences: [
                ChatThinkingMemoryRef(id: "m1", title: "财务记忆", summary: "本周餐饮预算上限 800"),
                ChatThinkingMemoryRef(id: "m2", title: "工作节奏", summary: "周三上午固定做版本评审"),
            ],
            usedProfileBrief: true
        )
        XCTAssertEqual(multi.collapsedSummaryText, "参考了 2 条记忆 · 查了账单与日程")

        // 4. 中途停止态
        let stopped = ChatThinkingTrace(
            status: .stopped,
            steps: [
                ChatThinkingStep(title: "读取近 90 天财务账单", detail: "184 笔", state: .done, domainLabel: "账单"),
                ChatThinkingStep(title: "读取近 90 天睡眠数据", detail: "已取消", state: .failed, domainLabel: "健康"),
            ]
        )
        XCTAssertTrue(stopped.shouldDisplayWhenFinished)
        XCTAssertEqual(stopped.collapsedSummaryText, "已停止 · 已完成 1/2 步")
    }

    func testThinkingTraceRoundTripAndLegacyMemoryBridge() throws {
        let original = ChatThinkingTrace(
            status: .completed,
            steps: [ChatThinkingStep(id: "s1", title: "查看本周餐饮账单", detail: "12 笔", state: .done, domainLabel: "账单")],
            dataSources: [ChatThinkingDataSource(domainLabel: "账单", summary: "本周 · 12 笔")],
            memoryReferences: [ChatThinkingMemoryRef(id: "mem-1", title: "偏好记忆", summary: "晚饭清淡控糖")],
            usedProfileBrief: true,
            startedAt: Date(timeIntervalSince1970: 1_765_800_000),
            finishedAt: Date(timeIntervalSince1970: 1_765_800_001.6)
        )
        let encoded = try XCTUnwrap(original.toJSONString())
        let decoded = try XCTUnwrap(ChatThinkingTrace.fromJSONString(encoded))
        XCTAssertEqual(decoded.steps, original.steps)
        XCTAssertEqual(decoded.memoryReferences, original.memoryReferences)
        XCTAssertEqual(decoded.usedProfileBrief, true)

        let legacy = try XCTUnwrap(ChatThinkingTrace.fromLegacyMemoryAttribution(count: 2, ids: ["a", "b"]))
        XCTAssertTrue(legacy.shouldDisplayWhenFinished)
        XCTAssertEqual(legacy.collapsedSummaryText, "参考了 2 条记忆")
    }

    func testMemoryDomainDeepSearchAndHonestFinalization() async throws {
        let expectedRefs = [
            ChatThinkingMemoryRef(id: "mem-diet", title: "饮食偏好", summary: "晚饭尽量控糖不吃辣"),
        ]
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: StubLifeDataProvider.richSample(now: Date()),
            memorySearchHandler: { _, _ in expectedRefs }
        )
        let call = ChatAgentToolCall(
            id: "call_mem_1",
            name: "query_life_data",
            arguments: #"{"domain":"memory","time_scope":"all","query_mode":"search","keyword":"晚饭"}"#
        )
        XCTAssertEqual(dispatcher.statusHint(for: call), "正在翻看相关记忆…")
        XCTAssertEqual(dispatcher.stepDomainLabel(for: call), "记忆")

        let output = await dispatcher.execute(toolCall: call)
        XCTAssertEqual(output.stepDetail, "命中 1 条")
        XCTAssertEqual(output.recalledMemories, expectedRefs)

        // 验证诚实引用解析：剥离 [[HOLO_MEMORY_IDS:...]] 且仅保留真实用到或深查命中的记忆
        let preEntry = HoloMemorySummaryEntry(
            id: "mem-budget",
            title: "财务记忆",
            aiUseSummary: "周餐饮预算 800 元",
            useScopeLabels: ["finance"],
            prohibitedInferences: []
        )
        let preUnused = HoloMemorySummaryEntry(
            id: "mem-unused",
            title: "无关记忆",
            aiUseSummary: "喜欢周末爬山",
            useScopeLabels: ["habit"],
            prohibitedInferences: []
        )
        let preContext = ChatTurnMemoryContext(
            summary: HoloMemoryPromptSummary(sourceIDs: ["mem-budget", "mem-unused"], coverage: .partial, entries: [preEntry, preUnused]),
            envelopeText: "envelope",
            hasProfileBrief: true
        )
        let finalized = ChatMemoryRecallCoordinator.finalizeAndRecordUsage(
            rawResponseText: "今晚可以吃清淡的轻食沙拉，预算也完全够。[[HOLO_MEMORY_IDS:mem-budget]]",
            preRecalledContext: preContext,
            deepSearchedMemories: expectedRefs,
            recordRepositoryUsage: false
        )
        XCTAssertEqual(finalized.cleanText, "今晚可以吃清淡的轻食沙拉，预算也完全够。")
        XCTAssertEqual(finalized.usedMemoryIDs, ["mem-budget", "mem-diet"])
        XCTAssertFalse(finalized.usedMemoryIDs.contains("mem-unused"))
    }

    func testRuntimeInjectsMemoryEnvelopeAndEmitsStructuredStepEvents() async throws {
        let transport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "c_step_1", name: "query_life_data", arguments: #"{"domain":"finance"}"#),
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(
                textContent: "已查完账单。",
                toolCalls: [],
                finishReason: "stop"
            ),
        ])
        let dispatcher = StubChatAgentDispatcher()
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher, maxToolRounds: 3)

        let eventsBox = LockedBox<[ChatAgentTurnEvent]>([])
        let answer = try await runtime.runTurn(
            historyMessages: [],
            userInput: "这周花了多少",
            usageActionId: "turn-mem-001",
            memoryEnvelope: "--- 可用长期记忆 ---\n- [memory_id=m1] 财务记忆：餐饮预算 800"
        ) { event in
            eventsBox.append(event)
        }

        XCTAssertEqual(answer, "已查完账单。")
        let recordedFirstRoundMessages = await transport.recordedMessagesByRound.first ?? []
        XCTAssertTrue(recordedFirstRoundMessages.contains(where: { $0.role == "system" && ($0.content?.contains("可用长期记忆") == true) }))

        let hasStarted = eventsBox.snapshot().contains {
            if case .toolCallsStarted(let steps) = $0 { return steps.count == 1 && steps[0].id == "c_step_1" }
            return false
        }
        let hasFinished = eventsBox.snapshot().contains {
            if case .toolCallFinished(let id, _, _, _, let failed) = $0 { return id == "c_step_1" && !failed }
            return false
        }
        XCTAssertTrue(hasStarted)
        XCTAssertTrue(hasFinished)
    }

    func testThinkingTraceStateMachineMultiRoundReentryAndInterruptedPersistence() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_800_100)
        var trace = ChatThinkingTrace(status: .running, startedAt: t0)

        // 1. 第 1 轮工具启动并完成
        trace.markToolsStarted([ChatThinkingStep(id: "s1", title: "正在查看本周餐饮账单…", state: .running, domainLabel: "账单")])
        trace.markToolFinished(
            id: "s1",
            detail: "12 笔",
            dataSource: ChatThinkingDataSource(domainLabel: "账单", summary: "本周 · 12 笔"),
            recalledMemories: [],
            failed: false
        )
        // 模拟过渡正文曾让胶囊短暂进入 completed
        trace.markStreamingTextArrived(at: t0.addingTimeInterval(0.8))
        XCTAssertEqual(trace.status, .completed)
        XCTAssertNotNil(trace.finishedAt)

        // 2. 第 2 轮工具重入：finishedAt 必须被清空且回到 running
        trace.markToolsStarted([ChatThinkingStep(id: "s2", title: "正在翻看相关记忆…", state: .running, domainLabel: "记忆")])
        XCTAssertEqual(trace.status, .running)
        XCTAssertNil(trace.finishedAt)

        // 3. 第 2 轮执行中途用户点击停止：running 步骤转 failed 并标「已取消」，持久化合并编码保留完整数据
        trace.markTerminated(as: .stopped, at: t0.addingTimeInterval(1.9))
        XCTAssertEqual(trace.status, .stopped)
        XCTAssertEqual(trace.steps.count, 2)
        XCTAssertEqual(trace.steps[0].state, .done)
        XCTAssertEqual(trace.steps[1].state, .failed)
        XCTAssertEqual(trace.steps[1].detail, "已取消")
        XCTAssertEqual(trace.collapsedSummaryText, "已停止 · 已完成 1/2 步")

        let mergedJSON = try XCTUnwrap(
            ChatThinkingTrace.encodeMergedExtractedData(
                base: ["existingKey": "keepMe"],
                trace: trace,
                usedMemoryIDs: ["m-1"]
            )
        )
        let data = try XCTUnwrap(mergedJSON.data(using: .utf8))
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(dict["existingKey"], "keepMe")
        XCTAssertEqual(dict["memoryUsedCount"], "1")
        XCTAssertEqual(dict["memoryUsedIDs"], "m-1")
        let restored = try XCTUnwrap(ChatThinkingTrace.fromJSONString(dict[ChatThinkingTrace.extractedDataKey]))
        XCTAssertEqual(restored.status, .stopped)
        XCTAssertEqual(restored.steps.count, 2)
    }

    func testManageTasksUpdateDoesNotOverwriteTitleWithTargetKeyword() {
        let updateFields = ChatAgentLocalWriteAdapter.buildManageTasksFields(
            action: "update",
            args: [
                "target_keyword": "客户投诉报表",
                "due_date": "2026-12-17 11:00",
                "quadrant": "q1",
                "notes": "重点跟进",
            ]
        )
        XCTAssertEqual(updateFields["taskKeyword"], "客户投诉报表")
        XCTAssertNil(updateFields["title"], "仅改期时绝不能把 target_keyword 覆盖写入 title")
        XCTAssertEqual(updateFields["dueDate"], "2026-12-17 11:00")
        XCTAssertEqual(updateFields["quadrant"], "doFirst")
        XCTAssertEqual(updateFields["description"], "重点跟进")

        let renameFields = ChatAgentLocalWriteAdapter.buildManageTasksFields(
            action: "update",
            args: [
                "target_keyword": "客户投诉报表",
                "title": "客户投诉报表-数字人需求终稿",
            ]
        )
        XCTAssertEqual(renameFields["taskKeyword"], "客户投诉报表")
        XCTAssertEqual(renameFields["title"], "客户投诉报表-数字人需求终稿")

        let createFields = ChatAgentLocalWriteAdapter.buildManageTasksFields(
            action: "create",
            args: [
                "target_keyword": "买牛奶",
                "due_date": "2026-12-17 09:00",
            ]
        )
        XCTAssertEqual(createFields["title"], "买牛奶")
    }

    func testDispatcherPreservesWrittenActionAcrossTraceEnrichment() async {
        let expected = ChatAgentWrittenAction(
            intentRawValue: AIIntent.recordExpense.rawValue,
            renderData: [
                "amount": "28.54",
                "note": "厨房地漏",
                "entityType": "transaction",
                "entityId": UUID().uuidString,
            ]
        )
        let dispatcher = ChatAgentLocalToolDispatcher(
            writeHandler: { _, _, _ in
                ChatAgentToolExecutionOutput(
                    modelResultJSON: #"{"status":"applied","action":"record_expense","summary":"已记录 ¥28.54"}"#,
                    writtenAction: expected
                )
            }
        )
        let call = ChatAgentToolCall(
            id: "call_fin_1",
            name: ChatAgentToolName.manageFinance.rawValue,
            arguments: #"{"action":"record_expense","amount":28.54,"note":"厨房地漏"}"#
        )
        let output = await dispatcher.execute(toolCall: call)
        XCTAssertEqual(output.writtenAction, expected)
    }

    func testManageFinanceTasksAndLifeRecordsFieldsAlignment() {
        let finFields = ChatAgentLocalWriteAdapter.buildManageFinanceFields(
            action: "record_expense",
            args: [
                "amount": NSNumber(value: 28.54),
                "category": "家居维修",
                "note": "厨房地漏",
                "account": "微信零钱",
            ]
        )
        XCTAssertEqual(finFields["amount"], "28.54")
        XCTAssertEqual(finFields["category"], "家居维修")
        XCTAssertEqual(finFields["categoryCandidate"], "家居维修")
        XCTAssertEqual(finFields["semanticCategoryHint"], "家居维修")
        XCTAssertEqual(finFields["note"], "厨房地漏")
        XCTAssertEqual(finFields["account"], "微信零钱")
        XCTAssertEqual(finFields["accountName"], "微信零钱")
        XCTAssertEqual(finFields["accountCandidate"], "微信零钱")

        // 任务改期必须可构造为可点击任务卡片（带完整原标题 + 改后时间 + taskId）
        let updatedTaskID = UUID()
        let updateCard = ChatCardData.from(
            intent: .updateTask,
            data: [
                "title": "客户投诉报表-数字人需求撰写",
                "dueDate": "2026-12-18 11:00",
                "taskId": updatedTaskID.uuidString,
            ]
        )
        if case .task(let taskCard) = updateCard {
            XCTAssertEqual(taskCard.title, "客户投诉报表-数字人需求撰写")
            XCTAssertEqual(taskCard.dueDate, "2026-12-18 11:00")
            XCTAssertEqual(taskCard.taskId, updatedTaskID)
            XCTAssertFalse(taskCard.requiresConfirmation)
        } else {
            XCTFail("updateTask 应构造为可点击的 .task 卡片")
        }

        // 纯写操作（单笔或复合）完成后不硬推追问胶囊
        let writeReply = ChatMessageViewData(
            id: UUID(),
            role: "assistant",
            content: "已帮你记下 15 元鸡胸肉（餐饮），并把任务改到明天 11 点。",
            timestamp: Date(),
            intent: AIIntent.updateTask.rawValue,
            extractedDataJSON: nil,
            isStreaming: false,
            parentMessageId: nil
        )
        XCTAssertTrue(ChatFollowUpSuggester.suggestions(for: writeReply).isEmpty)

        // 2026-12-16（周三）基准下验证英文相对日期精确换算，防 NLDateParser 不识英文导致改期/补记静默失效
        let wed = Self.makeDate(2026, 12, 16, 22, 0)
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("tomorrow 11:00", referenceDate: wed), "2026-12-17 11:00")
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("yesterday", referenceDate: wed), "2026-12-15")
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("this_friday 18:30", referenceDate: wed), "2026-12-18 18:30")
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("next_monday", referenceDate: wed), "2026-12-21")
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("2026-12-20 09:00", referenceDate: wed), "2026-12-20 09:00")

        let anniFields = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "create_anniversary",
            args: ["title": "结婚纪念日", "date": "2026-12-20"]
        )
        XCTAssertEqual(anniFields["anniversaryTitle"], "结婚纪念日")
        XCTAssertEqual(anniFields["anniversaryDate"], "2026-12-20")

        let updateAnniFields = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "update_anniversary",
            args: ["title": "结婚纪念日", "date": "2026-12-21"]
        )
        XCTAssertEqual(updateAnniFields["anniversaryKeyword"], "结婚纪念日")
        XCTAssertEqual(updateAnniFields["anniversaryDate"], "2026-12-21")

        let noteFields = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "create_note",
            args: ["content": "今天散步想到一个新的产品点子"]
        )
        XCTAssertEqual(noteFields["noteContent"], "今天散步想到一个新的产品点子")

        let moodFields = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "record_mood",
            args: ["mood": "tired"]
        )
        XCTAssertEqual(moodFields["mood"], "tired")
        XCTAssertEqual(moodFields["content"], "有点累")

        let taskFields = ChatAgentLocalWriteAdapter.buildManageTasksFields(
            action: "create",
            args: [
                "title": "日本旅行准备",
                "due_date": "2026-12-17 11:00",
                "enable_reminder": true,
                "subtasks": ["办签证", "订机票", ""],
            ]
        )
        XCTAssertEqual(taskFields["title"], "日本旅行准备")
        XCTAssertEqual(taskFields["subtasks"], "办签证,订机票")
        XCTAssertEqual(taskFields["reminderDate"], "2026-12-17 11:00")

        let weightFields = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "record_weight",
            args: ["value": NSNumber(value: 72.5)]
        )
        XCTAssertEqual(weightFields["weight"], "72.5")
        XCTAssertEqual(weightFields["unit"], "kg")
    }

    func testRuntimeEmitsMultipleWrittenActionsForConcurrentWrites() async throws {
        let action1 = ChatAgentWrittenAction(
            intentRawValue: AIIntent.recordExpense.rawValue,
            summaryText: "已记录支出 ¥28.54",
            renderData: ["amount": "28.54", "note": "厨房地漏"],
            linkedEntityType: "transaction",
            linkedEntityId: UUID().uuidString
        )
        let action2 = ChatAgentWrittenAction(
            intentRawValue: AIIntent.updateTask.rawValue,
            summaryText: "已更新任务时间",
            renderData: ["title": "客户投诉报表-数字人需求撰写"],
            linkedEntityType: "task",
            linkedEntityId: UUID().uuidString
        )
        let transport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "w1", name: "manage_finance", arguments: #"{"action":"record_expense","amount":28.54,"note":"厨房地漏"}"#),
                    ChatAgentToolCall(id: "w2", name: "manage_tasks", arguments: #"{"action":"update","target_keyword":"客户投诉报表","due_date":"2026-12-17 11:00"}"#),
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(
                textContent: "已记下厨房地漏支出，也把客户投诉报表任务调到了明天 11 点。",
                toolCalls: [],
                finishReason: "stop"
            ),
        ])
        let dispatcher = ChatAgentLocalToolDispatcher(
            writeHandler: { toolName, _, _ in
                if toolName == .manageFinance {
                    return ChatAgentToolExecutionOutput(
                        modelResultJSON: #"{"status":"applied","action":"record_expense"}"#,
                        writtenAction: action1
                    )
                }
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: #"{"status":"applied","action":"update"}"#,
                    writtenAction: action2
                )
            }
        )
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher, maxToolRounds: 3)
        let emitted = LockedBox<[ChatAgentWrittenAction]>([])
        _ = try await runtime.runTurn(
            historyMessages: [],
            userInput: "厨房地漏 28.54，顺便把客户投诉报表任务排到明天11点",
            usageActionId: "multi-write-1",
            onEvent: { event in
                if case .writtenAction(let written) = event {
                    emitted.append(written)
                }
            }
        )
        XCTAssertEqual(emitted.snapshot(), [action1, action2])
    }

    func testRuntimeRecoversFromHallucinatedWriteClaimWithoutToolCall() async throws {
        // 线上实锤回归（2026-12-16 23:34）：模型第 1 轮不调任何工具直接吐「已记录」，
        // 运行时必须抓现行打回并强制纠偏，第 2 轮真调 manage_finance 落库并产出记账卡片。
        let expectedAction = ChatAgentWrittenAction(
            intentRawValue: AIIntent.recordExpense.rawValue,
            summaryText: "已记录支出 ¥28",
            renderData: ["amount": "28", "note": "厨房地漏"],
            linkedEntityType: "transaction",
            linkedEntityId: UUID().uuidString
        )
        let transport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(textContent: "已记录", toolCalls: [], finishReason: "stop"),
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "fin_rec_1", name: "manage_finance", arguments: #"{"action":"record_expense","amount":28,"note":"厨房地漏"}"#),
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(textContent: "已帮你记下 ¥28 的厨房地漏支出。", toolCalls: [], finishReason: "stop"),
        ])
        let dispatcher = ChatAgentLocalToolDispatcher(
            writeHandler: { _, _, _ in
                ChatAgentToolExecutionOutput(
                    modelResultJSON: #"{"status":"applied","action":"record_expense","card_rendered":true}"#,
                    writtenAction: expectedAction
                )
            }
        )
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher, maxToolRounds: 3)
        let emitted = LockedBox<[ChatAgentWrittenAction]>([])
        let finalText = try await runtime.runTurn(
            historyMessages: [],
            userInput: "厨房地漏 28",
            usageActionId: "hallucination-guard-1",
            onEvent: { event in
                if case .writtenAction(let written) = event {
                    emitted.append(written)
                }
            }
        )
        XCTAssertEqual(finalText, "已帮你记下 ¥28 的厨房地漏支出。")
        XCTAssertEqual(emitted.snapshot(), [expectedAction])
        // 整轮纠偏复用同一个 usageActionId，绝不重复扣积分
        let actionIds = await transport.recordedUsageActionIds
        XCTAssertEqual(actionIds, ["hallucination-guard-1", "hallucination-guard-1", "hallucination-guard-1"])
    }

    func testHallucinationGuardDoesNotFalseTriggerOnQuerySummaryOrEmpathyChat() async throws {
        // 极端场景 1：调过 query_life_data 后回复含「已记录」三字，绝不可误判成假装写库
        let transport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "q1", name: "query_life_data", arguments: #"{"domain":"finance","time_scope":"today","query_mode":"summary"}"#),
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(textContent: "你今天已记录 3 笔消费，共 ¥120。", toolCalls: [], finishReason: "stop"),
        ])
        let dispatcher = StubChatAgentDispatcher()
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher, maxToolRounds: 3)
        let reply = try await runtime.runTurn(
            historyMessages: [],
            userInput: "今天记了几笔账？",
            usageActionId: "query-safe-1",
            onEvent: { _ in }
        )
        XCTAssertEqual(reply, "你今天已记录 3 笔消费，共 ¥120。")
        let rounds = await transport.recordedUsageActionIds
        XCTAssertEqual(rounds.count, 2, "正常查询回答不应触发纠偏重试")

        // 极端场景 2：纯情绪陪伴与否定提示不误伤；口语假装落库（「记下了」「排好了」）精准命中
        XCTAssertFalse(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("辛苦了，工作搞定了就早点休息吧"))
        XCTAssertFalse(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("暂未找到匹配的账单，无法删除"))
        XCTAssertTrue(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("记下了"))
        XCTAssertTrue(ChatAgentRuntime.looksLikeHallucinatedWriteClaim("排好了"))
    }

    func testMigratedLegacyCapabilitiesRepeatInstallmentProjectGoalAndCompleteCard() {
        // 1. 重复任务：工作日 / ISO 星期一三五 / 每月15号
        let weekdayRepeat = ChatAgentLocalWriteAdapter.buildManageTasksFields(
            action: "create",
            args: ["title": "晚间复盘", "repeat_type": "weekdays", "due_date": "2026-12-18 20:00"]
        )
        XCTAssertEqual(weekdayRepeat["repeatEnabled"], "true")
        XCTAssertEqual(weekdayRepeat["repeatType"], "custom")
        XCTAssertEqual(weekdayRepeat["repeatWeekdays"], "2,3,4,5,6")
        XCTAssertEqual(weekdayRepeat["repeatSummary"], "每工作日")

        let mwfRepeat = ChatAgentLocalWriteAdapter.buildManageTasksFields(
            action: "create",
            args: ["title": "写周报", "repeat_type": "weekly", "repeat_weekdays": [1, 3, 5], "list_name": "工作"]
        )
        XCTAssertEqual(mwfRepeat["repeatType"], "custom")
        XCTAssertEqual(mwfRepeat["repeatWeekdays"], "2,4,6")
        XCTAssertEqual(mwfRepeat["listName"], "工作")
        XCTAssertNotNil(mwfRepeat["repeatSummary"])

        let monthlyRepeat = ChatAgentLocalWriteAdapter.buildManageTasksFields(
            action: "create",
            args: ["title": "还房贷", "repeat_type": "monthly", "repeat_month_day": 15]
        )
        XCTAssertEqual(monthlyRepeat["repeatType"], "monthly")
        XCTAssertEqual(monthlyRepeat["repeatMonthDay"], "15")
        XCTAssertEqual(monthlyRepeat["repeatSummary"], "每月15日")

        let toggleVis = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "toggle_goal_visibility",
            args: ["goal_title": "减脂", "enable": false]
        )
        XCTAssertEqual(toggleVis["goalTitle"], "减脂")
        XCTAssertEqual(toggleVis["enable"], "false")

        let taggedNote = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "create_note",
            args: ["content": "复盘方法论", "tags": ["产品", "复盘"]]
        )
        XCTAssertEqual(taggedNote["noteContent"], "复盘方法论")
        XCTAssertEqual(taggedNote["tags"], "产品,复盘")

        let yearlyAnni = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "create_anniversary",
            args: ["title": "妈妈生日", "date": "农历八月初五", "anniversary_type": "生日", "repeat_yearly": true]
        )
        XCTAssertEqual(yearlyAnni["anniversaryTitle"], "妈妈生日")
        XCTAssertEqual(yearlyAnni["typeCandidate"], "生日")
        XCTAssertEqual(yearlyAnni["repeatYearly"], "true")

        // 2. 清单增删条目
        let modifyItems = ChatAgentLocalWriteAdapter.buildManageTasksFields(
            action: "modify_items",
            args: ["target_keyword": "去山姆购物", "add_items": ["买可乐"], "remove_items": ["买牛奶"]]
        )
        XCTAssertEqual(modifyItems["addItems"], "买可乐")
        XCTAssertEqual(modifyItems["removeItems"], "买牛奶")

        // 3. 财务项目 + 分期付款
        let installmentFields = ChatAgentLocalWriteAdapter.buildManageFinanceFields(
            action: "record_expense",
            args: [
                "amount": NSNumber(value: 6000),
                "category": "数码",
                "note": "买电脑",
                "project": "居家升级",
                "installment_periods": 6,
                "installment_fee_per_period": NSNumber(value: 12.5),
                "installment_first_due_date": "2026-12-20",
            ]
        )
        XCTAssertEqual(installmentFields["projectCandidate"], "居家升级")
        XCTAssertEqual(installmentFields["installmentEnabled"], "true")
        XCTAssertEqual(installmentFields["installmentPeriods"], "6")
        XCTAssertEqual(installmentFields["installmentFeePerPeriod"], "12.5")
        XCTAssertEqual(installmentFields["installmentFirstDueDate"], "2026-12-20")

        // 4. 目标修改 / 任务关联目标 / 习惯关联目标 / 记录数值
        let goalUpdate = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "update_goal",
            args: ["goal_title": "英语学习", "goal_field": "status", "goal_value": "completed"]
        )
        XCTAssertEqual(goalUpdate["goalTitle"], "英语学习")
        XCTAssertEqual(goalUpdate["field"], "status")
        XCTAssertEqual(goalUpdate["value"], "completed")

        let linkTask = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "link_task_to_goal",
            args: ["goal_title": "英语学习", "target_title": "背单词"]
        )
        XCTAssertEqual(linkTask["goalTitle"], "英语学习")
        XCTAssertEqual(linkTask["taskTitle"], "背单词")

        // 5. 完成任务展示为可点击任务卡片
        let doneID = UUID()
        let doneCard = ChatCardData.from(
            intent: .completeTask,
            data: ["title": "提交报销单", "taskId": doneID.uuidString]
        )
        if case .task(let card) = doneCard {
            XCTAssertEqual(card.title, "提交报销单")
            XCTAssertEqual(card.taskId, doneID)
            XCTAssertFalse(card.requiresConfirmation)
        } else {
            XCTFail("completeTask 必须构造为可点击的 .task 卡片")
        }
    }

    // MARK: - 7. 第 1、2 批全模块扩展契约对齐（强提醒 / 财务闭环 / 习惯目标 / 专注 / 记忆治理 / 事情）

    func testExpandedSixToolSchemasMatchBackendContract() throws {
        let data = try JSONEncoder().encode(ChatAgentToolCatalog.allTools)
        let tools = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(tools.count, 6)

        func props(of toolName: String) throws -> [String: Any] {
            let tool = try XCTUnwrap(tools.first { ($0["function"] as? [String: Any])?["name"] as? String == toolName })
            let params = try XCTUnwrap((tool["function"] as? [String: Any])?["parameters"] as? [String: Any])
            return try XCTUnwrap(params["properties"] as? [String: Any])
        }
        func actions(of toolName: String) throws -> [String] {
            let p = try props(of: toolName)
            let act = try XCTUnwrap(p["action"] as? [String: Any])
            return try XCTUnwrap(act["enum"] as? [String])
        }

        let taskProps = try props(of: "manage_tasks")
        XCTAssertNotNil(taskProps["strong_reminder"])
        XCTAssertNotNil(taskProps["planned_start"])
        XCTAssertNotNil(taskProps["planned_end"])
        XCTAssertNotNil(taskProps["reminder_offsets_minutes"])
        XCTAssertNotNil(taskProps["reminder_times"])
        let taskActions = try actions(of: "manage_tasks")
        XCTAssertTrue(taskActions.contains("postpone"))
        XCTAssertTrue(taskActions.contains("uncomplete"))
        XCTAssertTrue(taskActions.contains("complete_item"))
        XCTAssertTrue(taskActions.contains("wait_item"))
        XCTAssertTrue(taskActions.contains("manage_list"))

        let finActions = try actions(of: "manage_finance")
        XCTAssertTrue(finActions.contains("record_refund"))
        XCTAssertTrue(finActions.contains("reconcile_account"))
        XCTAssertTrue(finActions.contains("delete_budget"))
        XCTAssertTrue(finActions.contains("manage_spending_project"))
        XCTAssertTrue(finActions.contains("manage_finance_project"))
        XCTAssertTrue(finActions.contains("manage_account"))
        XCTAssertTrue(finActions.contains("manage_category"))

        let lifeProps = try props(of: "manage_life_records")
        XCTAssertNotNil(lifeProps["strong_reminder"])
        let lifeActions = try actions(of: "manage_life_records")
        XCTAssertTrue(lifeActions.contains("create_habit"))
        XCTAssertTrue(lifeActions.contains("update_habit"))
        XCTAssertTrue(lifeActions.contains("pause_habit"))
        XCTAssertTrue(lifeActions.contains("retroactive_check_in"))
        XCTAssertTrue(lifeActions.contains("create_goal"))
        XCTAssertTrue(lifeActions.contains("unlink_from_goal"))
        XCTAssertTrue(lifeActions.contains("update_note"))
        XCTAssertTrue(lifeActions.contains("add_anniversary_ring"))

        let focusActions = try actions(of: "manage_focus_and_context")
        XCTAssertTrue(focusActions.contains("start_focus"))
        XCTAssertTrue(focusActions.contains("pause_focus"))
        XCTAssertTrue(focusActions.contains("correct_memory"))
        XCTAssertTrue(focusActions.contains("forget_memory"))
        XCTAssertTrue(focusActions.contains("create_matter"))
        XCTAssertTrue(focusActions.contains("convert_open_loop_to_task"))
    }

    func testQueryLifeDataMattersDomainReturnsStructuredMatters() async throws {
        let fixedNow = Self.makeDate(2026, 12, 17, 10, 0)
        var provider = StubLifeDataProvider.richSample(now: fixedNow)
        provider.matters = [
            ChatAgentMatterSnapshot(
                id: UUID(),
                title: "年终搬家安排",
                lifecycleLabel: "进行中",
                targetDate: Self.makeDate(2026, 12, 30, 0, 0),
                typeLabel: "搬家",
                activeOpenLoops: [
                    ChatAgentMatterOpenLoopSnapshot(id: UUID(), title: "确认搬家公司报价", stateLabel: "待处理", isLinkedToTask: false),
                ]
            ),
        ]
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { fixedNow })
        let call = ChatAgentToolCall(
            id: "matter_q1",
            name: "query_life_data",
            arguments: #"{"domain":"matters","time_scope":"all","query_mode":"list","keyword":"搬家"}"#
        )
        let out = await dispatcher.execute(toolCall: call)
        let json = try Self.parseJSON(out.modelResultJSON)
        XCTAssertEqual(json["domain"] as? String, "matters")
        XCTAssertEqual(json["count"] as? Int, 1)
        let matters = try XCTUnwrap(json["matters"] as? [[String: Any]])
        XCTAssertEqual(matters.first?["title"] as? String, "年终搬家安排")
        XCTAssertEqual(matters.first?["open_loops_count"] as? Int, 1)
    }

    func testFocusAndContextDispatcherStepLabelsAndValidation() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(writeHandler: ChatAgentLocalWriteAdapter.handle)
        let focusCall = ChatAgentToolCall(
            id: "fc_1",
            name: "manage_focus_and_context",
            arguments: #"{"action":"pause_focus"}"#
        )
        XCTAssertEqual(dispatcher.stepDomainLabel(for: focusCall), "专注与记忆")
        XCTAssertEqual(dispatcher.statusHint(for: focusCall), "正在处理专注与上下文…")
    }

    func testInteractiveCardPayloadsRoundTripEncodingAndDecoding() throws {
        let focus = ChatAgentFocusCardPayload(
            sessionToken: "sess-001",
            bindingKind: "task",
            bindingId: UUID().uuidString,
            bindingTitle: "写季度复盘",
            plannedMinutes: 25,
            restMinutes: 5,
            themeRaw: "incense",
            startedAt: Date(timeIntervalSince1970: 1_765_980_000)
        )
        let decodedFocus = ChatAgentFocusCardPayload.decode(from: focus.toJSONString())
        XCTAssertEqual(decodedFocus?.sessionToken, "sess-001")
        XCTAssertEqual(decodedFocus?.displayBindingTitle, "写季度复盘")
        XCTAssertEqual(decodedFocus?.themeDisplayName, "线香")

        let receipts = [
            ChatAgentActionReceiptPayload(
                kicker: "账户转账",
                title: "招商银行 → 微信零钱",
                valueText: "¥2000",
                valueStyle: .normal,
                targetDomain: .finance
            ),
            ChatAgentActionReceiptPayload(
                kicker: "新建习惯",
                title: "喝水",
                valueText: "强提醒 10:00",
                valueStyle: .accent,
                targetDomain: .habit
            ),
        ]
        let decodedReceipts = ChatAgentActionReceiptPayload.decodeList(from: ChatAgentActionReceiptPayload.encodeList(receipts))
        XCTAssertEqual(decodedReceipts.count, 2)
        XCTAssertEqual(decodedReceipts[1].valueStyle, .accent)

        var danger = ChatAgentDangerConfirmPayload(
            actionKind: .forgetMemory,
            kicker: "彻底遗忘确认 · 不可撤销",
            itemTitle: "习惯下午喝冰美式",
            consequenceNote: "可改为停用",
            entityId: "mem-123",
            allowDisableInstead: true
        )
        danger.resolvedState = .disabled
        let decodedDanger = ChatAgentDangerConfirmPayload.decode(from: danger.toJSONString())
        XCTAssertEqual(decodedDanger?.resolvedState, .disabled)
        XCTAssertEqual(decodedDanger?.allowDisableInstead, true)
    }

    // MARK: - Helpers

    private static func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)) ?? Date()
    }

    private static func parseJSON(_ raw: String) throws -> [String: Any] {
        let data = try XCTUnwrap(raw.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

private struct StubLifeDataProvider: ChatAgentLifeDataProviding {
    var tasks: [ChatAgentTaskSnapshot]
    var habits: [ChatAgentHabitSnapshot]
    var goals: [ChatAgentGoalSnapshot]
    var finance: ChatAgentFinanceDataset
    var thoughts: [ChatAgentThoughtSnapshot]
    var anniversaries: [ChatAgentAnniversarySnapshot]
    var focusSessions: [ChatAgentFocusSnapshot]
    var todayPlan: ChatAgentTodayPlanSnapshot
    var health: ChatAgentHealthSnapshot
    var matters: [ChatAgentMatterSnapshot] = []

    func fetchTasks(includeArchived: Bool, now: Date) async -> [ChatAgentTaskSnapshot] { tasks }
    func fetchHabits(windowStart: Date, windowEnd: Date, now: Date) async -> [ChatAgentHabitSnapshot] { habits }
    func fetchGoals() async -> [ChatAgentGoalSnapshot] { goals }
    func fetchFinance(startDate: Date?, endDate: Date, asOf: Date, budgetKeyword: String?) async throws -> ChatAgentFinanceDataset { finance }
    func fetchAIVisibleThoughts() async -> [ChatAgentThoughtSnapshot] { thoughts }
    func fetchAnniversaries(now: Date) async -> [ChatAgentAnniversarySnapshot] { anniversaries }
    func fetchFocusSessions(startDate: Date?, endDate: Date) async -> [ChatAgentFocusSnapshot] { focusSessions }
    func fetchTodayPlan(now: Date, calendar: Calendar) async -> ChatAgentTodayPlanSnapshot { todayPlan }
    func fetchHealth(startDate: Date, endDate: Date, now: Date) async -> ChatAgentHealthSnapshot { health }
    func fetchMatters() async -> [ChatAgentMatterSnapshot] { matters }

    static func richSample(now: Date) -> StubLifeDataProvider {
        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let deadline = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31)) ?? now
        let origBirth = calendar.date(from: DateComponents(year: 1966, month: 12, day: 20)) ?? now
        let nextBirth = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20)) ?? now

        return StubLifeDataProvider(
            tasks: [
                ChatAgentTaskSnapshot(
                    id: UUID(),
                    title: "年度体检预约与复查",
                    desc: "记得带医保卡，早上空腹抽血",
                    dueDate: yesterday,
                    isAllDay: false,
                    completed: true,
                    completedAt: yesterday,
                    priorityLabel: "高",
                    isHighPriority: true,
                    listName: "健康管理",
                    goalTitle: "年底半马",
                    tags: ["健康"],
                    subtasks: [
                        ChatAgentSubtaskSnapshot(title: "确认体检中心地址", isChecked: true),
                        ChatAgentSubtaskSnapshot(title: "空腹抽血", isChecked: true),
                    ],
                    reminderSummary: nil
                ),
            ],
            habits: [
                ChatAgentHabitSnapshot(
                    id: UUID(),
                    name: "晨跑 5 公里",
                    descriptionText: "每周三次轻松跑，热身 10 分钟",
                    isNumeric: true,
                    frequencyLabel: "每周",
                    targetSummary: "5km",
                    unit: "km",
                    isPaused: false,
                    isCompletedToday: true,
                    streakDays: 6,
                    completionRate7d: 85.7,
                    completionRate30d: 78.0,
                    recentRecords: [
                        ChatAgentHabitCheckInSnapshot(date: yesterday, isCompleted: true, value: 5.2, note: "今天左膝盖有点紧，配速放慢"),
                    ]
                ),
            ],
            goals: [
                ChatAgentGoalSnapshot(
                    id: UUID(),
                    title: "年底半马",
                    status: "active",
                    summary: "年底前跑完半马并把静息心率降到 58",
                    desiredOutcome: "无伤完赛 2 小时以内",
                    motivation: "保持精力充沛",
                    deadline: deadline,
                    progressPercent: 70,
                    progressStateLabel: "稳定推进",
                    metricSummary: "当前 14km / 目标 21km",
                    linkedTaskSummaries: ["✓ 年度体检预约与复查"],
                    linkedHabitSummaries: ["晨跑 5 公里(连击6天)"]
                ),
            ],
            finance: ChatAgentFinanceDataset(
                transactions: [
                    ChatAgentTransactionSnapshot(
                        id: UUID(),
                        date: yesterday,
                        isExpense: true,
                        isIncome: false,
                        amount: 1680.0,
                        categoryName: "酒店住宿",
                        parentCategoryName: "旅行",
                        note: "岚山温泉旅馆",
                        remark: "含早餐与温泉税",
                        accountName: "招商银行",
                        projectName: "京都旅行",
                        tags: ["妈妈", "旅行住宿"]
                    ),
                ],
                accounts: [
                    ChatAgentAccountSnapshot(id: UUID(), name: "招商银行", typeLabel: "储蓄卡", balance: 45200.5, notes: "工资卡", isDefault: true),
                ],
                projects: [
                    ChatAgentFinanceProjectSnapshot(id: UUID(), name: "京都旅行", statusLabel: "进行中", note: "带家人跨年", budgetAmount: 15000, totalExpense: 1680, totalIncome: 0),
                ],
                objectTagNames: ["妈妈"],
                budgetSummary: ChatAgentBudgetSnapshot(limit: 8000, remaining: 6320, progressRatio: 0.21, label: "总预算")
            ),
            thoughts: [
                ChatAgentThoughtSnapshot(
                    id: UUID(),
                    createdAt: yesterday,
                    content: "今年体检报告整体不错，就是睡眠时间还要再提前半小时。",
                    mood: "good",
                    tags: ["健康"],
                    topics: ["年度体检复盘"]
                ),
            ],
            anniversaries: [
                ChatAgentAnniversarySnapshot(
                    id: UUID(),
                    title: "妈妈生日",
                    typeLabel: "生日",
                    originalDate: origBirth,
                    originalYear: 1966,
                    anniversaryNumber: 60,
                    nextOccurrenceDate: nextBirth,
                    daysFromToday: 5,
                    repeatYearly: true,
                    isLunar: false,
                    note: "提前一周订体检套餐和鲜花",
                    reminderEnabled: true
                ),
            ],
            focusSessions: [
                ChatAgentFocusSnapshot(
                    id: UUID(),
                    startedAt: now,
                    plannedMinutes: 45,
                    spentMinutes: 45,
                    completed: true,
                    bindingKind: "任务",
                    bindingTitle: "年度复盘方案",
                    themeLabel: "paper"
                ),
            ],
            todayPlan: ChatAgentTodayPlanSnapshot(
                stateLabel: "已规划",
                hasActivePlan: true,
                focusEntries: [
                    ChatAgentTodayPlanEntrySnapshot(taskTitle: "年度复盘方案", stepTitle: "梳理核心指标", isCompleted: false, isMust: true),
                ],
                deferredTaskTitles: ["整理旧发票"]
            ),
            health: ChatAgentHealthSnapshot(
                availability: .available,
                message: nil,
                totalSteps: 52300,
                avgDailySteps: 7471,
                avgActiveMinutes: 42,
                avgStandHours: 11.2,
                latestWeightKg: 68.4,
                latestBodyFatPercent: 18.2,
                avgRestingHeartRate: 57.5,
                avgHrvMs: 62.5,
                bodyLoadSummary: "今日恢复良好，适合中等强度训练",
                bodyLoadPeakWindow: "14:00-16:00",
                bodyLoadCalibration: "轻松",
                sleepNights: [
                    ChatAgentSleepNightSnapshot(dateText: "12/15", asleepHours: 7.4, bedTimeText: "23:20", wakeTimeText: "06:50", deepHours: 1.5, remHours: 1.8, awakeInterruptions: 1),
                ],
                workouts: [
                    ChatAgentWorkoutSnapshot(dateText: "12/14", typeName: "户外跑步", durationMinutes: 32, distanceKm: 5.2, kilocalories: 340, averageHeartRate: 148, sourceName: "Apple Watch"),
                ],
                moodDistribution: ["good": 2],
                recentMoodRecords: [
                    ChatAgentMoodRecordSnapshot(dateText: "12/14", mood: "good", snippet: "今年体检报告整体不错"),
                ]
            )
        )
    }

}

// MARK: - Test Doubles

private actor StubChatAgentTransport: ChatAgentTransport {
    private var rounds: [ChatAgentRoundOutcome]
    private(set) var recordedUsageActionIds: [String] = []
    private(set) var recordedToolCounts: [Int] = []
    private(set) var recordedMessagesByRound: [[ChatAgentMessageDTO]] = []

    init(rounds: [ChatAgentRoundOutcome]) {
        self.rounds = rounds
    }

    func streamChatAgentRound(
        messages: [ChatAgentMessageDTO],
        tools: [ChatAgentToolDefinition],
        usageActionId: String,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAgentRoundOutcome {
        recordedUsageActionIds.append(usageActionId)
        recordedToolCounts.append(tools.count)
        recordedMessagesByRound.append(messages)
        let next = rounds.isEmpty
            ? ChatAgentRoundOutcome(textContent: "", toolCalls: [], finishReason: "stop")
            : rounds.removeFirst()
        if !next.textContent.isEmpty {
            await onTextDelta(next.textContent)
        }
        return next
    }
}

private actor StubChatAgentDispatcher: ChatAgentToolDispatcher {
    private(set) var executedCallIds: [String] = []

    nonisolated func statusHint(for toolCall: ChatAgentToolCall) -> String {
        "正在执行 \(toolCall.function.name)…"
    }

    func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput {
        executedCallIds.append(toolCall.id)
        return ChatAgentToolExecutionOutput(modelResultJSON: #"{"status":"ok"}"#)
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func append<E>(_ element: E) where T == [E] {
        lock.lock()
        defer { lock.unlock() }
        value.append(element)
    }
    func snapshot() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
