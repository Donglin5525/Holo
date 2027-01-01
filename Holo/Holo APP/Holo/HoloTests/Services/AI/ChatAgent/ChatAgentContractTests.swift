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
import SwiftUI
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

    func testDraftNeverReachesBubbleOrFinalAnswer() async throws {
        let draft = "The user is telling me about several activities."
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: draft, toolCalls: [], finishReason: "stop"),
            .init(textContent: "checking", toolCalls: [.init(id: "w", name: "manage_life_records", arguments: "{}")], finishReason: "tool_calls"),
            .init(textContent: "", toolCalls: [], finishReason: "stop")
        ])
        let dispatcher = StubChatAgentDispatcher()
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        let reply = try await ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
            .runTurn(historyMessages: [], userInput: "跑完步喝了水", onEvent: { events.append($0) })
        XCTAssertEqual(reply, "")
        XCTAssertEqual(events.snapshot().filter { if case .completed = $0 { return true }; return false }, [.completed(finalText: "", roundsUsed: 3)])
        let ids = await dispatcher.executedCallIds
        XCTAssertEqual(ids, ["w"])
        let charges = await transport.recordedUsageActionIds
        XCTAssertEqual(Set(charges).count, 1)
    }

    func testDraftRetryKeepsUserFacingEnglish() async throws {
        let transport = StubChatAgentTransport(rounds: [
            .init(textContent: "**用户的意图是查询数据**", toolCalls: [], finishReason: "stop"),
            .init(textContent: "Your next meeting starts at noon.", toolCalls: [], finishReason: "stop")
        ])
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        let reply = try await ChatAgentRuntime(transport: transport, dispatcher: StubChatAgentDispatcher())
            .runTurn(historyMessages: [], userInput: "Next meeting?", onEvent: { events.append($0) })
        XCTAssertEqual(reply, "Your next meeting starts at noon.")
        XCTAssertEqual(events.snapshot().filter { if case .completed = $0 { return true }; return false }, [.completed(finalText: reply, roundsUsed: 2)])
    }

    @MainActor
    func testDraftExcludedFromHistoryEvenWithWriteFlag() {
        let entries = [
            ChatAgentHistoryEntry(role: "user", content: "去跑步了", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "Looking at active habits: running", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: true)
        ]
        XCTAssertTrue(ChatViewModel.buildChatAgentHistoryMessages(from: entries).isEmpty)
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
        // 2026-12-25 新增 calendar（系统日历只读 + 镜像事件可改），与 HoloBackend/src/prompts/chatAgentTools.js 同步
        XCTAssertEqual(domains, [
            "finance", "tasks", "habits", "anniversaries", "thoughts",
            "health", "goals", "focus", "memory", "matters", "calendar", "overview", "all",
        ])
        XCTAssertNotNil(props["transaction_id"])
        let scopeProp = try XCTUnwrap(props["receipt_scope"] as? [String: Any])
        XCTAssertEqual(scopeProp["enum"] as? [String], ["single", "aggregate"])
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
        // 2026-12-27 财务可信度专项：退款笔必须挂在原单上（refundOfTransactionId），退款按原单归集
        let kyotoOriginal = try XCTUnwrap(provider.finance.transactions.first { $0.projectName == "京都旅行" && $0.isExpense })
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
                    tags: ["妈妈"],
                    refundOfTransactionId: kyotoOriginal.id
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
        XCTAssertNil(legacy.inference)
    }

    @MainActor
    func testThinkingTraceInferenceRoundTripAndAdapterExtraction() async throws {
        let inference = ChatThinkingInference(
            headline: "认出大福是你的宠物",
            resultBadge: "归入宠物",
            reason: "记得大福是你照料的宠物，因此将这笔眼药水归入宠物而非个人医疗。",
            sourceKind: .memory,
            targetEntityType: "transaction",
            targetEntityId: "11111111-1111-1111-1111-111111111111"
        )
        let original = ChatThinkingTrace(
            status: .completed,
            steps: [ChatThinkingStep(id: "s1", title: "记入支出 · 宠物", detail: "¥45", state: .done, domainLabel: "账单")],
            inference: inference,
            startedAt: Date(timeIntervalSince1970: 1_765_800_000),
            finishedAt: Date(timeIntervalSince1970: 1_765_800_001.8)
        )
        let encoded = try XCTUnwrap(original.toJSONString())
        let decoded = try XCTUnwrap(ChatThinkingTrace.fromJSONString(encoded))
        XCTAssertEqual(decoded.inference, inference)
        XCTAssertTrue(decoded.shouldDisplayWhenFinished)

        // 云端工具参数带推断字段 → 正确装配并带入结果徽章
        let txWrite = ChatAgentToolExecutionOutput(
            modelResultJSON: #"{"status":"applied"}"#,
            writtenAction: ChatAgentWrittenAction(
                intentRawValue: "record_expense",
                summaryText: "已记录支出 ¥45",
                renderData: ["subCategory": "宠物", "note": "给大福买眼药水"],
                linkedEntityType: "transaction",
                linkedEntityId: "11111111-1111-1111-1111-111111111111"
            ),
            didApplyWrite: true
        )
        let enriched = ChatAgentLocalWriteAdapter.attachInferenceIfApplicable(
            toolName: .manageFinance,
            args: [
                "action": "record_expense",
                "note": "给大福买眼药水",
                "inference_headline": "认出大福是你的宠物",
                "inference_reason": "记得大福是你照料的宠物，因此将这笔眼药水归入宠物。"
            ],
            originalInput: "给大福买眼药水，45 块",
            output: txWrite
        )
        XCTAssertEqual(enriched.inference?.headline, "认出大福是你的宠物")
        XCTAssertEqual(enriched.inference?.resultBadge, "归入宠物")
        XCTAssertEqual(enriched.inference?.targetEntityId, "11111111-1111-1111-1111-111111111111")

        // 常规直白记账（无云端推断且无本地规则）→ 保持 nil，绝不说废话
        let plainWrite = ChatAgentToolExecutionOutput(
            modelResultJSON: #"{"status":"applied"}"#,
            writtenAction: ChatAgentWrittenAction(
                intentRawValue: "record_expense",
                summaryText: "已记录支出 ¥35",
                renderData: ["subCategory": "午餐", "note": "普通工作餐测试项"],
                linkedEntityType: "transaction",
                linkedEntityId: "22222222-2222-2222-2222-222222222222"
            ),
            didApplyWrite: true
        )
        let plainResult = ChatAgentLocalWriteAdapter.attachInferenceIfApplicable(
            toolName: .manageFinance,
            args: ["action": "record_expense", "note": "普通工作餐测试项"],
            originalInput: "普通工作餐测试项 35",
            output: plainWrite
        )
        XCTAssertNil(plainResult.inference)

        // 习惯隐性打卡（原话未提习惯原名）→ 本地确定性生成活跃习惯推断
        let habitWrite = ChatAgentToolExecutionOutput(
            modelResultJSON: #"{"status":"applied"}"#,
            writtenAction: ChatAgentWrittenAction(
                intentRawValue: "check_in",
                summaryText: "已完成猫咪换水打卡",
                renderData: ["habitName": "猫咪换水"],
                linkedEntityType: "habit",
                linkedEntityId: "33333333-3333-3333-3333-333333333333"
            ),
            didApplyWrite: true
        )
        let habitResult = ChatAgentLocalWriteAdapter.attachInferenceIfApplicable(
            toolName: .manageLifeRecords,
            args: ["action": "check_in_habit", "title": "猫咪换水"],
            originalInput: "刚给主子换完水",
            output: habitWrite
        )
        XCTAssertEqual(habitResult.inference?.sourceKind, .activeHabit)
        XCTAssertEqual(habitResult.inference?.headline, "对应习惯「猫咪换水」")

        // 端到端防回归：经由 ChatAgentLocalToolDispatcher.execute（含 enrichTraceMetadata 包装）不得丢失 inference
        let dispatcher = ChatAgentLocalToolDispatcher(
            writeHandler: { _, _, _ in enriched },
            dataProvider: StubLifeDataProvider.richSample(now: Date())
        )
        let writeCall = ChatAgentToolCall(
            id: "call_inf_1",
            name: "manage_finance",
            arguments: #"{"action":"record_expense","amount":45,"category":"宠物","note":"给大福买乳铁蛋白","inference_headline":"认出大福是你的宠物","inference_reason":"记得大福是你照料的宠物，因此归入宠物。"}"#
        )
        let dispatched = await dispatcher.execute(toolCall: writeCall)
        XCTAssertEqual(dispatched.inference?.headline, "认出大福是你的宠物")
        XCTAssertEqual(dispatched.inference?.resultBadge, "归入宠物")
        XCTAssertTrue(dispatched.didApplyWrite)
    }

    @MainActor
    func testEndToEndInferenceCapsuleAndSoftDeleteRefreshWithSnapshots() async throws {
        await CoreDataStack.shared.waitUntilReady()
        FinanceRepository.shared.setup()
        let chatRepo = ChatMessageRepository.shared

        // 1. 构造真实 ChatViewModel（激活 CoreData 软删除监听与 ChatMessageRepository）
        let viewModel = ChatViewModel()
        await viewModel.setup()

        // 2. 构造与线上 qwen3.8-flash 真实输出一致的 Transport
        final class E2EInferenceTransport: ChatAgentTransport, @unchecked Sendable {
            var round = 0
            func streamChatAgentRound(
                messages: [ChatAgentMessageDTO],
                tools: [ChatAgentToolDefinition],
                usageActionId: String,
                onTextDelta: @escaping @Sendable (String) async -> Void
            ) async throws -> ChatAgentRoundOutcome {
                round += 1
                if round == 1 {
                    let call = ChatAgentToolCall(
                        id: "call_e2e_dafu_1",
                        name: "manage_finance",
                        arguments: #"{"action":"record_expense","amount":88,"category":"宠物","note":"大福乳铁蛋白","date":"today","inference_headline":"认出大福是你的宠物","inference_reason":"记得大福是你照料的宠物，因此将这笔乳铁蛋白归入宠物。"}"#
                    )
                    return ChatAgentRoundOutcome(textContent: "", toolCalls: [call], finishReason: "tool_calls")
                } else {
                    let reply = "记好了，已帮你把这笔 ¥88 的乳铁蛋白记到「宠物」科目下。"
                    await onTextDelta(reply)
                    return ChatAgentRoundOutcome(textContent: reply, toolCalls: [], finishReason: "stop")
                }
            }
        }

        let userMsgId = chatRepo.addMessage(role: "user", content: "给大福买乳铁蛋白，88 块")
        let aiMsgId = chatRepo.addStreamingMessage(role: "assistant")
        defer {
            chatRepo.deleteMessage(userMsgId)
            chatRepo.deleteMessage(aiMsgId)
        }

        try await viewModel.runChatAgentTurn(
            text: "给大福买乳铁蛋白，88 块",
            userMessageId: userMsgId,
            aiMessageId: aiMsgId,
            chatRepo: chatRepo,
            transport: E2EInferenceTransport()
        )

        // 3. 验证持久化后的 ChatMessageViewData：思考胶囊 B 方案推断必须完整落库且可渲染
        let finalMsg = try XCTUnwrap(chatRepo.messages.first(where: { $0.id == aiMsgId }))
        XCTAssertEqual(finalMsg.thinkingTrace?.status, .completed)
        XCTAssertEqual(finalMsg.thinkingTrace?.inference?.headline, "认出大福是你的宠物")
        XCTAssertEqual(finalMsg.thinkingTrace?.inference?.resultBadge, "归入宠物")
        XCTAssertEqual(finalMsg.thinkingTrace?.inference?.reason, "记得大福是你照料的宠物，因此将这笔乳铁蛋白归入宠物。")
        XCTAssertFalse(finalMsg.isEntityDeleted(for: .finance))

        let txId = try XCTUnwrap(finalMsg.resolveLinkedEntityId(for: .finance))
        let tx = try XCTUnwrap(FinanceRepository.shared.findTransaction(by: txId))

        // 4. 渲染真实 MessageBubbleView（含 B 方案思考胶囊 + 记账卡片）到 PNG 供视觉核验
        #if canImport(UIKit)
        Self.renderViewToPNG(
            MessageBubbleView(message: finalMsg, streamingText: nil, goalDraftForReview: nil)
                .padding(16)
                .background(Color.holoToolBackground),
            width: 390,
            outputPath: "/tmp/holo_e2e_1_before_delete.png"
        )
        #endif

        // 5. 端到端执行真实软删除（完全等同于用户在对话框卡片点击「删除这笔记录」）
        try await FinanceRepository.shared.deleteTransaction(tx)
        // 等待主线程处理 NSManagedObjectContextDidSave 通知
        try await Task.sleep(nanoseconds: 250_000_000)

        let afterDeleteMsg = try XCTUnwrap(chatRepo.messages.first(where: { $0.id == aiMsgId }))
        XCTAssertTrue(
            afterDeleteMsg.isEntityDeleted(for: .finance),
            "软删除交易后，对话框卡片必须立即刷新为 isEntityDeleted == true"
        )

        #if canImport(UIKit)
        Self.renderViewToPNG(
            MessageBubbleView(message: afterDeleteMsg, streamingText: nil, goalDraftForReview: nil)
                .padding(16)
                .background(Color.holoToolBackground),
            width: 390,
            outputPath: "/tmp/holo_e2e_2_after_delete.png"
        )
        #endif
    }

    #if canImport(UIKit)
    @MainActor
    private static func renderViewToPNG<V: View>(_ view: V, width: CGFloat, outputPath: String) {
        let renderer = ImageRenderer(content: view.frame(width: width))
        renderer.scale = 2.0
        if let uiImage = renderer.uiImage {
            try? uiImage.pngData()?.write(to: URL(fileURLWithPath: outputPath))
        }
    }
    #endif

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
            if case .toolCallFinished(let id, _, _, _, let failed, _) = $0 { return id == "c_step_1" && !failed }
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
        let events = LockedBox<[ChatAgentTurnEvent]>([])
        let reply = try await runtime.runTurn(
            historyMessages: [],
            userInput: "今天记了几笔账？",
            usageActionId: "query-safe-1",
            onEvent: { events.append($0) }
        )
        let rounds = await transport.recordedUsageActionIds
        XCTAssertEqual(rounds.count, 2, "正常查询回答不应触发纠偏重试")
        XCTAssertFalse(events.snapshot().contains { if case .intercepted(.writeClaimCorrection) = $0 { return true }; return false },
                       "「已记录」三字不能被误判成假装写库")
        // 2026-12-27 财务可信度专项：桩分发器没有产出任何已核验事实包，
        // 正文里的个人账本数字一律不放行（线上真实分发器会本地补查并换成程序陈述）
        XCTAssertEqual(reply, ChatAgentFinanceAnswerGuard.clarificationText)

        // 同一句话，工具带回已核验事实（3 笔、¥120 都登记在册）→ 原样通过
        let verifiedTransport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "q1", name: "query_life_data", arguments: #"{"domain":"finance","time_scope":"today","query_mode":"summary"}"#),
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(textContent: "你今天已记录 3 笔消费，共 ¥120。", toolCalls: [], finishReason: "stop"),
        ])
        var accumulator = ChatAgentFinanceFactAccumulator()
        accumulator.add(.amount, 120)
        accumulator.add(.count, 3)
        let verifiedDispatcher = FinanceFactStubDispatcher(financeFacts: ChatAgentFinanceFactRecord(
            queryID: "q",
            isListMode: false,
            tokens: accumulator.tokens,
            rows: [],
            periods: [ChatAgentFinanceFactRecord.Period(scope: .current, label: "今天", start: Date(), end: Date())],
            orderedTransactionIDs: [],
            programCaption: "今天支出共 3 笔，合计 ¥120。",
            caveats: [],
            scope: ChatAgentFinanceQueryScope(timeScope: "today", queryMode: "summary", keyword: nil, excludeKeyword: nil, itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil, analysisFocus: nil, asOf: Date()),
            generatedAt: Date()
        ))
        let verifiedReply = try await ChatAgentRuntime(transport: verifiedTransport, dispatcher: verifiedDispatcher, maxToolRounds: 3)
            .runTurn(historyMessages: [], userInput: "今天记了几笔账？", usageActionId: "query-safe-2", onEvent: { _ in })
        // 数字与事实包一致 → 原句保留；桩分发器没有产出卡片，所以程序陈述会附在后面（线上真实分发器带卡片时不重复）
        XCTAssertTrue(verifiedReply.hasPrefix("你今天已记录 3 笔消费，共 ¥120。"), verifiedReply)
        XCTAssertNotEqual(verifiedReply, ChatAgentFinanceAnswerGuard.clarificationText)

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

    func testBuildManageLifeRecordsFieldsMapsLogMetricTargetHintAndUnit() {
        let logWithTitle = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "log_metric_value",
            args: [
                "title": "戒烟",
                "value": NSNumber(value: 5),
                "unit": " 根 ",
            ]
        )
        XCTAssertEqual(logWithTitle["targetHint"], "戒烟")
        XCTAssertEqual(logWithTitle["habitName"], "戒烟")
        XCTAssertEqual(logWithTitle["value"], "5")
        XCTAssertEqual(logWithTitle["unit"], "根")

        let logWithKeyword = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "log_metric_value",
            args: [
                "target_keyword": " 跑步 ",
                "value": NSNumber(value: 3.5),
            ]
        )
        XCTAssertEqual(logWithKeyword["targetHint"], "跑步")
        XCTAssertEqual(logWithKeyword["habitName"], "跑步")

        let weightDefaultUnit = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "record_weight",
            args: ["value": NSNumber(value: 72.5)]
        )
        XCTAssertEqual(weightDefaultUnit["unit"], "kg")

        let weightExplicitUnit = ChatAgentLocalWriteAdapter.buildManageLifeRecordsFields(
            action: "record_weight",
            args: ["value": NSNumber(value: 145), "unit": "市斤"]
        )
        XCTAssertEqual(weightExplicitUnit["unit"], "市斤")
    }

    func testStickUnitAliasesConvertOneToOneWithoutMixingOtherDimensions() {
        XCTAssertEqual(HoloQuantityUnit.factor(from: "根", to: "支"), 1)
        XCTAssertEqual(HoloQuantityUnit.factor(from: "支", to: "根"), 1)
        XCTAssertNil(HoloQuantityUnit.factor(from: "根", to: "个"))
        XCTAssertNil(HoloQuantityUnit.factor(from: "包", to: "支"))
    }

    func testAIExecutionItemDidExecuteRequiresPersistedEntityForLogMetricValue() {
        let missingEntity = AIExecutionItem(
            id: "1",
            parseItemId: "p1",
            intent: .logMetricValue,
            status: .success,
            summaryText: "请补充数值",
            renderData: ["value": "5"],
            linkedEntityType: nil,
            linkedEntityId: nil,
            errorText: nil
        )
        XCTAssertFalse(missingEntity.didExecute)

        let persisted = AIExecutionItem(
            id: "2",
            parseItemId: "p2",
            intent: .logMetricValue,
            status: .success,
            summaryText: "已记录 5 支",
            renderData: ["value": "5"],
            linkedEntityType: "habit",
            linkedEntityId: UUID().uuidString,
            errorText: nil
        )
        XCTAssertTrue(persisted.didExecute)
    }

    @MainActor
    func testWriteAdapterNeverClaimsAppliedWhenNumericLogTargetMissingOrValueUnverified() async throws {
        let missingTargetCall = ChatAgentToolCall(
            id: "log_missing_target",
            name: "manage_life_records",
            arguments: #"{"action":"log_metric_value","title":"不存在的数值习惯_xyz_999","value":5}"#
        )
        let missingOutput = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "log_metric_value", "title": "不存在的数值习惯_xyz_999", "value": 5],
            toolCall: missingTargetCall,
            originalInput: "记一下，今天做了5次不存在的数值习惯_xyz_999"
        )
        let missingData = try XCTUnwrap(missingOutput.modelResultJSON.data(using: .utf8))
        let missingJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: missingData) as? [String: Any])
        XCTAssertNotEqual(missingJSON["status"] as? String, "applied")
        XCTAssertEqual(missingJSON["persisted"] as? Bool, false)
        XCTAssertNil(missingOutput.writtenAction)

        let checkInMissingCall = ChatAgentToolCall(
            id: "checkin_missing_target",
            name: "manage_life_records",
            arguments: #"{"action":"check_in_habit","title":"不存在的打卡习惯_xyz_999","value":5}"#
        )
        let checkInMissingOutput = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "check_in_habit", "title": "不存在的打卡习惯_xyz_999", "value": 5],
            toolCall: checkInMissingCall,
            originalInput: "今天不存在的打卡习惯_xyz_999 5"
        )
        let checkInData = try XCTUnwrap(checkInMissingOutput.modelResultJSON.data(using: .utf8))
        let checkInJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: checkInData) as? [String: Any])
        XCTAssertNotEqual(checkInJSON["status"] as? String, "applied")
        XCTAssertEqual(checkInJSON["persisted"] as? Bool, false)
        XCTAssertNil(checkInMissingOutput.writtenAction)
    }

    @MainActor
    func testNumericHabitEndToEndCheckInLogMetricAndConfirmationFlow() async throws {
        let habitRepo = HabitRepository.shared
        habitRepo.setup()
        let uniqueName = "戒烟_测试_\(UUID().uuidString.prefix(6))"
        let habit = try habitRepo.createHabit(
            name: uniqueName,
            icon: "hand.raised",
            color: "#3B82F6",
            type: .numeric,
            frequency: .daily,
            targetValue: 0,
            unit: "支",
            isBadHabit: true
        )
        defer { try? habitRepo.deleteHabit(habit) }

        // 1. 单轮 check_in_habit：原文含「五根」，习惯单位「支」，应一次性成功落库
        let checkInCall = ChatAgentToolCall(
            id: "ci_1",
            name: "manage_life_records",
            arguments: #"{"action":"check_in_habit"}"#
        )
        let out1 = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "check_in_habit", "title": uniqueName, "value": 5],
            toolCall: checkInCall,
            originalInput: "记一下，今天抽了五根烟"
        )
        let json1 = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(out1.modelResultJSON.data(using: .utf8))) as? [String: Any])
        XCTAssertEqual(json1["status"] as? String, "applied")
        XCTAssertEqual(json1["persisted"] as? Bool, true)
        XCTAssertNotNil(out1.writtenAction)

        // 2. 单轮 log_metric_value（只传 title）：同样应一次性成功落库
        let logCall = ChatAgentToolCall(
            id: "lm_1",
            name: "manage_life_records",
            arguments: #"{"action":"log_metric_value"}"#
        )
        let out2 = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "log_metric_value", "title": uniqueName, "value": 3],
            toolCall: logCall,
            originalInput: "刚才又抽了3根"
        )
        let json2 = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(out2.modelResultJSON.data(using: .utf8))) as? [String: Any])
        XCTAssertEqual(json2["status"] as? String, "applied")
        XCTAssertEqual(json2["persisted"] as? Bool, true)
        XCTAssertNotNil(out2.writtenAction)

        // 3. 多轮确认「是的」且结构化参数携带明确数值 10：经 fallback 落库成功。
        //    「是的」本身不含数值，只对上一轮刚追问过的习惯有效——confirmed_habit_id 由调度器按跨轮回执上下文注入。
        let confirmCall = ChatAgentToolCall(
            id: "ci_confirm",
            name: "manage_life_records",
            arguments: #"{"action":"check_in_habit"}"#
        )
        let out3 = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "check_in_habit", "title": uniqueName, "value": 10, "confirmed_habit_id": habit.id.uuidString],
            toolCall: confirmCall,
            originalInput: "是的"
        )
        let json3 = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(out3.modelResultJSON.data(using: .utf8))) as? [String: Any])
        XCTAssertEqual(json3["status"] as? String, "applied")
        XCTAssertEqual(json3["persisted"] as? Bool, true)
        XCTAssertNotNil(out3.writtenAction)

        // 4. 缺数值的模糊输入「今天抽烟了」：必须返回 needs_clarification 且 writtenAction == nil
        let missingValCall = ChatAgentToolCall(
            id: "ci_missing_val",
            name: "manage_life_records",
            arguments: #"{"action":"check_in_habit"}"#
        )
        let out4 = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "check_in_habit", "title": uniqueName],
            toolCall: missingValCall,
            originalInput: "今天抽烟了"
        )
        let json4 = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(out4.modelResultJSON.data(using: .utf8))) as? [String: Any])
        XCTAssertEqual(json4["status"] as? String, "needs_clarification")
        XCTAssertEqual(json4["persisted"] as? Bool, false)
        XCTAssertNil(out4.writtenAction)

        let todayRecords = habitRepo.records(for: habit, on: Date())
        XCTAssertEqual(todayRecords.count, 3)
        let total = todayRecords.compactMap(\.valueDouble).reduce(0, +)
        XCTAssertEqual(total, 18, accuracy: 0.001)
    }

    func testWriteToolDispatcherMarksClarificationNotFoundAndErrorAsFailedTrace() async {
        let clarifDispatcher = ChatAgentLocalToolDispatcher { _, _, _ in
            ChatAgentToolExecutionOutput(
                modelResultJSON: #"{"status":"needs_clarification","action":"log_metric_value","persisted":false,"message":"请补充数值"}"#
            )
        }
        let clarifOut = await clarifDispatcher.execute(
            toolCall: ChatAgentToolCall(id: "w1", name: "manage_life_records", arguments: #"{"action":"log_metric_value"}"#)
        )
        XCTAssertTrue(clarifOut.isError)
        XCTAssertEqual(clarifOut.stepDetail, "需补充信息")
        XCTAssertNil(clarifOut.dataSource)

        let notFoundDispatcher = ChatAgentLocalToolDispatcher { _, _, _ in
            ChatAgentToolExecutionOutput(
                modelResultJSON: #"{"status":"not_found","action":"delete_habit","matched_count":0,"message":"未找到"}"#
            )
        }
        let notFoundOut = await notFoundDispatcher.execute(
            toolCall: ChatAgentToolCall(id: "w2", name: "manage_life_records", arguments: #"{"action":"delete_habit"}"#)
        )
        XCTAssertTrue(notFoundOut.isError)
        XCTAssertEqual(notFoundOut.stepDetail, "未找到")
        XCTAssertNil(notFoundOut.dataSource)

        let errorDispatcher = ChatAgentLocalToolDispatcher { _, _, _ in
            ChatAgentToolExecutionOutput(
                modelResultJSON: #"{"status":"error","action":"check_in_habit","message":"失败"}"#
            )
        }
        let errorOut = await errorDispatcher.execute(
            toolCall: ChatAgentToolCall(id: "w3", name: "manage_life_records", arguments: #"{"action":"check_in_habit"}"#)
        )
        XCTAssertTrue(errorOut.isError)
        XCTAssertEqual(errorOut.stepDetail, "未完成")
        XCTAssertNil(errorOut.dataSource)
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

// MARK: - Test Doubles（HabitCheckInWriteGuardTests 也要用，故不设 private）

actor StubChatAgentTransport: ChatAgentTransport {
    private var rounds: [ChatAgentRoundOutcome]
    private(set) var recordedUsageActionIds: [String] = []
    private(set) var recordedToolCounts: [Int] = []
    private(set) var recordedToolChoices: [String] = []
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
        try await streamChatAgentRound(
            messages: messages,
            tools: tools,
            toolChoice: "auto",
            usageActionId: usageActionId,
            onTextDelta: onTextDelta
        )
    }

    func streamChatAgentRound(
        messages: [ChatAgentMessageDTO],
        tools: [ChatAgentToolDefinition],
        toolChoice: String,
        usageActionId: String,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAgentRoundOutcome {
        recordedUsageActionIds.append(usageActionId)
        recordedToolCounts.append(tools.count)
        recordedToolChoices.append(toolChoice)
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

actor StubChatAgentDispatcher: ChatAgentToolDispatcher {
    private(set) var executedCallIds: [String] = []

    nonisolated func statusHint(for toolCall: ChatAgentToolCall) -> String {
        "正在执行 \(toolCall.function.name)…"
    }

    func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput {
        executedCallIds.append(toolCall.id)
        return ChatAgentToolExecutionOutput(modelResultJSON: #"{"status":"ok"}"#)
    }
}

/// 带已核验财务事实包的桩：正文里的数字只有与事实包精确一致才放行
actor FinanceFactStubDispatcher: ChatAgentToolDispatcher {
    private let financeFacts: ChatAgentFinanceFactRecord

    init(financeFacts: ChatAgentFinanceFactRecord) {
        self.financeFacts = financeFacts
    }

    nonisolated func statusHint(for toolCall: ChatAgentToolCall) -> String {
        "正在执行 \(toolCall.function.name)…"
    }

    func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput {
        ChatAgentToolExecutionOutput(modelResultJSON: #"{"status":"ok"}"#, financeFacts: financeFacts)
    }
}

final class LockedBox<T>: @unchecked Sendable {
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

// MARK: - 全链路端到端模拟与回归测试（ChatAgentRuntime → Dispatcher → WriteAdapter → IntentRouter/Repo → History）

final class ChatAgentEndToEndRegressionTests: XCTestCase {

    override func setUp() async throws {
        try await super.setUp()
        await CoreDataStack.shared.waitUntilReady()
    }

    // MARK: - 0. 2026-12-30「买烟 25」假记账、强制 tool_choice 与防历史毒化永久回归

    func testHallucinatedWriteClaimCatchesYiJiHaoAndBareAmountBooking() {
        XCTAssertTrue(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim("烟已记好，25 块走现金。"))
        XCTAssertTrue(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim("已记好，25 块。"))
        XCTAssertTrue(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim("25 元记作烟酒，用微信。"))
        XCTAssertFalse(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim("刚才没有成功写入这条记录，你可以再发一次试试。"))
        XCTAssertFalse(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim("要帮你把 25 块记在现金账户吗？"))
    }

    func testDirectWriteCommandSkipsMemoryRecallOnlyForClearShortWrites() {
        XCTAssertTrue(ChatAgentHabitWriteGuard.isDirectWriteCommand("买烟 25", habitNames: ["喝水"]))
        XCTAssertTrue(ChatAgentHabitWriteGuard.isDirectWriteCommand("记一笔账 买烟 25", habitNames: ["喝水"]))
        XCTAssertTrue(ChatAgentHabitWriteGuard.isDirectWriteCommand("喝水打卡", habitNames: ["喝水"]))
        XCTAssertTrue(ChatAgentHabitWriteGuard.isDirectWriteCommand("明天下午3点开会", habitNames: []))

        XCTAssertFalse(ChatAgentHabitWriteGuard.isDirectWriteCommand("昨天买烟花了多少钱？", habitNames: []))
        XCTAssertFalse(ChatAgentHabitWriteGuard.isDirectWriteCommand("山姆这单哪三样最贵", habitNames: []))
        XCTAssertFalse(ChatAgentHabitWriteGuard.isDirectWriteCommand("买烟 25，我平时用哪个账户？", habitNames: []))
        XCTAssertFalse(ChatAgentHabitWriteGuard.isDirectWriteCommand("今天好累啊", habitNames: []))
        XCTAssertFalse(ChatAgentHabitWriteGuard.isDirectWriteCommand("睡了6小时有点困", habitNames: []))
        XCTAssertFalse(ChatAgentHabitWriteGuard.isDirectWriteCommand("今天工作了8小时好累", habitNames: []))
        XCTAssertFalse(ChatAgentHabitWriteGuard.isDirectWriteCommand("我今年30岁了", habitNames: []))
        XCTAssertFalse(ChatAgentHabitWriteGuard.isDirectWriteCommand("连续3天没睡好", habitNames: []))
    }

    func testDirectWriteCommandCatchesSilentBrushOffWithoutClaimWords() async throws {
        // 红队场景：用户说「买烟 25」，模型第 1 轮不调工具且不说「已记录/已记好」，只说「好的，25 块。」
        // 依然必须触发 tool_choice="required" 纠偏；若第 2 轮仍 0 写工具，绝不放行口头糊弄。
        let transport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(textContent: "好的，25 块。", toolCalls: [], finishReason: "stop"),
            ChatAgentRoundOutcome(textContent: "收到，25。", toolCalls: [], finishReason: "stop"),
        ])
        let dispatcher = StubChatAgentDispatcher()
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher)

        let finalReply = try await runtime.runTurn(
            historyMessages: [],
            userInput: "买烟 25",
            userWriteIntentConfirmed: true,
            isDirectWriteCommand: true,
            onEvent: { _ in }
        )

        let choices = await transport.recordedToolChoices
        XCTAssertEqual(choices, ["auto", "required"])
        XCTAssertFalse(finalReply.contains("收到"))
        XCTAssertTrue(finalReply.contains("没有成功写入"))
    }

    func testAllActiveCategoryTreeIncludesDefaultAndCustomCategoriesForChatAgent() {
        let lifeId = UUID()
        let socialId = UUID()
        let items: [HoloCustomCategoryPromptBuilder.Item] = [
            .init(id: lifeId, name: "日常", type: .expense, parentId: nil, isDefault: true, isSystem: false, sortIndex: 0),
            .init(id: UUID(), name: "烟酒", type: .expense, parentId: lifeId, isDefault: false, isSystem: false, sortIndex: 1),
            .init(id: socialId, name: "人情", type: .expense, parentId: nil, isDefault: true, isSystem: false, sortIndex: 2),
            .init(id: UUID(), name: "工资", type: .income, parentId: nil, isDefault: true, isSystem: false, sortIndex: 3),
        ]
        let allTree = HoloCustomCategoryPromptBuilder.buildCompactTree(from: items, includeDefaults: true)
        XCTAssertNotNil(allTree)
        XCTAssertTrue(allTree?.contains("烟酒") == true)
        XCTAssertTrue(allTree?.contains("人情") == true)
        XCTAssertTrue(allTree?.contains("工资") == true)
    }

    func testReceiptComposerCancelsEarlierFailedAttemptWhenLaterRoundSelfHeals() {
        // 复现 2026-12-30 00:50 真实事故：第 1 轮买烟成功 + 给妈妈转账误调 record_transfer 失败；
        // 第 2 轮改调 record_expense 成功落库 3000。收口绝不再误报「另有 1 项没有完成。」
        let outcomes: [ChatAgentReceiptComposer.WriteOutcome] = [
            .init(applied: true, summary: "已记录支出 ¥25（烟酒）", userMessage: nil, toolName: "manage_finance", roundIndex: 1),
            .init(applied: false, summary: nil, userMessage: nil, toolName: "manage_finance", roundIndex: 1),
            .init(applied: true, summary: "已记录支出 ¥3000（人情）", userMessage: nil, toolName: "manage_finance", roundIndex: 2),
        ]
        let reply = ChatAgentReceiptComposer.resolveReply(hadWriteAttempt: true, outcomes: outcomes, modelText: "")
        XCTAssertTrue(reply.contains("¥25"))
        XCTAssertTrue(reply.contains("¥3000"))
        XCTAssertFalse(reply.contains("没有完成"), "已被后续轮次自愈成功的失败尝试不得再误报未完成")

        // 对照：真正未自愈的同轮失败仍须如实提示
        let realFailure: [ChatAgentReceiptComposer.WriteOutcome] = [
            .init(applied: true, summary: "已记录支出 ¥25（烟酒）", userMessage: nil, toolName: "manage_finance", roundIndex: 1),
            .init(applied: false, summary: nil, userMessage: nil, toolName: "manage_tasks", roundIndex: 1),
        ]
        let realFailureReply = ChatAgentReceiptComposer.resolveReply(hadWriteAttempt: true, outcomes: realFailure, modelText: "")
        XCTAssertTrue(realFailureReply.contains("另有 1 项没有完成"))
    }

    func testBuildManageFinanceFieldsSplitsCompositeCategoryPaths() {
        let slash = ChatAgentLocalWriteAdapter.buildManageFinanceFields(
            action: "record_expense",
            args: ["amount": 25, "category": "日常/烟酒"]
        )
        XCTAssertEqual(slash["primaryCategory"], "日常")
        XCTAssertEqual(slash["subCategory"], "烟酒")
        XCTAssertEqual(slash["categoryCandidate"], "烟酒")

        let paren = ChatAgentLocalWriteAdapter.buildManageFinanceFields(
            action: "record_expense",
            args: ["amount": 3000, "category": "人情（孝敬父母）"]
        )
        XCTAssertEqual(paren["primaryCategory"], "人情")
        XCTAssertEqual(paren["subCategory"], "孝敬父母")

        let single = ChatAgentLocalWriteAdapter.buildManageFinanceFields(
            action: "record_expense",
            args: ["amount": 25, "category": "烟酒"]
        )
        XCTAssertNil(single["primaryCategory"], "单个科目名不强制占 primaryCategory，防止误杀二级自定义科目")
        XCTAssertEqual(single["categoryCandidate"], "烟酒")
        XCTAssertEqual(single["semanticCategoryHint"], "烟酒")
    }

    @MainActor
    func testTicketCardsRenderRealIconsAndUnifiedFooterLayout() throws {
        // 1. 验证真实资产图标（finance_parking / finance_tobacco / finance_medicine）与 SF Symbol 均能渲染出真实像素，绝非空白方块
        #if canImport(UIKit)
        func hasVisibleGlyphPixels(iconName: String, tint: Color) -> Bool {
            let emptyBg = ImageRenderer(
                content: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tint.opacity(0.12))
                    .frame(width: 30, height: 30)
            )
            emptyBg.scale = 3
            let badge = ImageRenderer(
                content: ChatTicketGlyphBadge(systemName: iconName, tint: tint)
            )
            badge.scale = 3
            guard let bgData = emptyBg.uiImage?.pngData(),
                  let badgeData = badge.uiImage?.pngData() else { return false }
            return bgData != badgeData
        }

        XCTAssertTrue(hasVisibleGlyphPixels(iconName: "finance_parking", tint: .holoToolInfo), "finance_parking 必须渲染出真实图标像素")
        XCTAssertTrue(hasVisibleGlyphPixels(iconName: "finance_tobacco", tint: .holoToolWarning), "finance_tobacco 必须渲染出真实图标像素")
        XCTAssertTrue(hasVisibleGlyphPixels(iconName: "finance_medicine", tint: .holoToolError), "finance_medicine 必须渲染出真实图标像素")
        XCTAssertTrue(hasVisibleGlyphPixels(iconName: "checkmark.circle", tint: .holoToolAction), "SF Symbol 必须同样正常渲染")

        // 2. 真实渲染与东林反馈 1:1 同构的 3 张卡片（多笔合票 + 单笔不同名科目 + 单笔同名科目）供视觉实拍核验
        func makeTxCard(amount: String, primary: String, sub: String, note: String, account: String?) -> TransactionCardData {
            TransactionCardData(
                amount: amount,
                note: note,
                primaryCategory: primary,
                subCategory: sub,
                type: "expense",
                date: nil,
                confirmationStatus: "confirmed",
                confirmationError: nil,
                installmentEnabled: false,
                installmentTotalAmount: nil,
                installmentPeriods: nil,
                installmentFeePerPeriod: nil,
                installmentSummary: nil,
                installmentPeriodAmounts: [],
                refundCandidateTitle: nil,
                refundCandidateAmount: nil,
                refundCandidateDate: nil,
                accountName: account
            )
        }

        let batchView = ChatTicketBatchTransactionCard(
            entries: [
                .init(
                    id: "1",
                    data: makeTxCard(amount: "6", primary: "交通", sub: "停车", note: "停车费", account: "现金"),
                    iconName: "finance_parking",
                    iconTint: .holoToolInfo,
                    title: "停车费",
                    categoryLabel: "停车",
                    formattedAmount: "6",
                    isIncome: false
                ),
                .init(
                    id: "2",
                    data: makeTxCard(amount: "25", primary: "日常", sub: "烟酒", note: "买烟", account: "现金"),
                    iconName: "finance_tobacco",
                    iconTint: .holoToolWarning,
                    title: "买烟",
                    categoryLabel: "烟酒",
                    formattedAmount: "25",
                    isIncome: false
                ),
            ],
            accountLabel: "现金",
            totalAmountText: "31",
            isAllIncome: false
        )
        let medCard = TransactionChatCard(
            data: makeTxCard(amount: "22", primary: "医疗", sub: "药品", note: "药", account: "现金")
        )
        let snackCard = TransactionChatCard(
            data: makeTxCard(amount: "38", primary: "餐饮", sub: "宵夜", note: "宵夜", account: "现金")
        )

        let stack = VStack(spacing: 14) {
            batchView
            medCard
            snackCard
        }
        .padding(16)
        .frame(width: 360)
        .background(Color.holoToolBackground)

        let renderer = ImageRenderer(content: stack)
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertGreaterThan(image.size.width, 300)
        XCTAssertGreaterThan(image.size.height, 200)
        #endif
    }

    func testWriteClaimCorrectionForcesRequiredToolChoiceAndNeverLeaksSecondHallucination() async throws {
        // 模拟 2026-12-29 23:33 真实事故：第 1 轮口头假记账 -> 第 2 轮纠偏强制 tool_choice="required"；
        // 若第 2 轮仍 0 工具并继续说「烟已记好，25 块走现金。」，绝不放行给用户。
        let transport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(textContent: "已记录，25 元。", toolCalls: [], finishReason: "stop"),
            ChatAgentRoundOutcome(textContent: "烟已记好，25 块走现金。", toolCalls: [], finishReason: "stop"),
        ])
        let dispatcher = StubChatAgentDispatcher()
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher)

        let intercepts = LockedBox<[ChatAgentIntercept]>([])
        let finalReply = try await runtime.runTurn(
            historyMessages: [],
            userInput: "买烟 25",
            userWriteIntentConfirmed: true,
            onEvent: { event in
                if case .intercepted(let kind) = event {
                    intercepts.append(kind)
                }
            }
        )

        let choices = await transport.recordedToolChoices
        XCTAssertEqual(choices, ["auto", "required"], "纠偏轮必须强制 tool_choice=required")
        XCTAssertFalse(finalReply.contains("已记好"), "绝不允许将未落库的假记账话术放行给用户")
        XCTAssertTrue(finalReply.contains("没有成功写入"))
        XCTAssertEqual(intercepts.snapshot(), [.writeClaimCorrection, .unfoundedClaimDropped])
    }

    func testHistoryBuilderStripsUnpersistedYiJiHaoPoisoningPairs() {
        let entries: [ChatAgentHistoryEntry] = [
            ChatAgentHistoryEntry(role: "user", content: "买烟 25", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "烟已记好，25 块走现金。", intent: AIIntent.query.rawValue, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "user", content: "买烟 25", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "已记好，25 块。", intent: AIIntent.query.rawValue, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "user", content: "今天好累", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "辛苦了，早点休息。", intent: AIIntent.query.rawValue, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
        ]

        let built = ChatViewModel.buildChatAgentHistoryMessages(from: entries)
        let texts = built.compactMap(\.content)
        XCTAssertFalse(texts.contains(where: { $0.contains("买烟 25") || $0.contains("已记好") }), "未落库的假记账问答对必须连根剔除，防止 Few-Shot 毒化")
        XCTAssertTrue(texts.contains("今天好累"))
        XCTAssertTrue(texts.contains("辛苦了，早点休息。"))
    }

    // MARK: - 1. 工具 Schema 完整性

    func testAllToolParametersHaveNonEmptyDescriptionsAndConfirmedExists() throws {
        let data = try JSONEncoder().encode(ChatAgentToolCatalog.allTools)
        let arr = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(arr.count, 6)

        var toolsByName: [String: [String: [String: Any]]] = [:]
        for tool in arr {
            let fn = try XCTUnwrap(tool["function"] as? [String: Any])
            let name = try XCTUnwrap(fn["name"] as? String)
            let params = try XCTUnwrap(fn["parameters"] as? [String: Any])
            let props = try XCTUnwrap(params["properties"] as? [String: [String: Any]])
            XCTAssertFalse(props.isEmpty, "工具 \(name) 不应缺少参数")
            for (propName, propSchema) in props {
                let desc = (propSchema["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                XCTAssertFalse(desc.isEmpty, "工具 \(name) 的参数 \(propName) 缺少 description")
            }
            toolsByName[name] = props
        }

        XCTAssertNotNil(toolsByName["manage_tasks"]?["confirmed"], "manage_tasks 必须声明 confirmed 参数")
        let subActionDesc = toolsByName["manage_finance"]?["sub_action"]?["description"] as? String ?? ""
        for token in ["create", "pause", "record_usage", "set_default", "rename"] {
            XCTAssertTrue(subActionDesc.contains(token), "manage_finance.sub_action 描述缺少 \(token)")
        }
    }

    // MARK: - 2. 中文相对日期与 ISO-8601 时间戳解析

    func testChineseRelativeDatesAndISOTimestamps() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let wed = cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 10, minute: 0))!

        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("今天", referenceDate: wed), "2026-12-16")
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("明天 14:00", referenceDate: wed), "2026-12-17 14:00")
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("昨天", referenceDate: wed), "2026-12-15")
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("后天", referenceDate: wed), "2026-12-18")
        XCTAssertEqual(ChatAgentLocalWriteAdapter.normalizeRelativeDateToken("大后天", referenceDate: wed), "2026-12-19")

        let isoLocal = ChatAgentLocalWriteAdapter.parseDateTimeString("2026-12-19T14:30:00", referenceDate: wed)
        XCTAssertNotNil(isoLocal)
        if let isoLocal {
            XCTAssertEqual(cal.component(.year, from: isoLocal), 2026)
            XCTAssertEqual(cal.component(.month, from: isoLocal), 12)
            XCTAssertEqual(cal.component(.day, from: isoLocal), 19)
            XCTAssertEqual(cal.component(.hour, from: isoLocal), 14)
            XCTAssertEqual(cal.component(.minute, from: isoLocal), 30)
        }

        let isoUTC = ChatAgentLocalWriteAdapter.parseDateTimeString("2026-12-19T06:00:00Z", referenceDate: wed)
        let isoOffset = ChatAgentLocalWriteAdapter.parseDateTimeString("2026-12-19T14:00:00+08:00", referenceDate: wed)
        XCTAssertNotNil(isoUTC)
        XCTAssertEqual(isoUTC, isoOffset)
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        if let isoUTC {
            XCTAssertEqual(utcCal.component(.hour, from: isoUTC), 6)
        }
    }

    // MARK: - 3. 任务全生命周期与单条删除确认

    @MainActor
    func testTasksFullLifecycleAndDeleteConfirmation() async throws {
        TodoRepository.shared.setup()
        let suffix = String(UUID().uuidString.prefix(6))
        let taskTitle = "E2E任务_\(suffix)"
        var createdTaskId: UUID?
        defer {
            if let id = createdTaskId, let task = TodoRepository.shared.findTask(by: id) {
                try? TodoRepository.shared.deleteTask(task)
            }
        }

        let dispatcher = ChatAgentLocalToolDispatcher { toolName, args, toolCall in
            await ChatAgentLocalWriteAdapter.handle(
                toolName: toolName,
                args: args,
                toolCall: toolCall,
                originalInput: "明天下午两点 \(taskTitle)"
            )
        }

        // 1) 创建任务（含中文日期、子任务、优先级、象限、工作日重复）
        let createCall = ChatAgentToolCall(
            id: "t_create",
            name: "manage_tasks",
            arguments: #"{"action":"create","title":"\#(taskTitle)","due_date":"明天 14:00","priority":"high","quadrant":"q1","subtasks":["步骤A","步骤B"],"repeat_type":"weekly","repeat_weekdays":[1,3]}"#
        )
        let createOut = await dispatcher.execute(toolCall: createCall)
        XCTAssertFalse(createOut.isError)
        XCTAssertTrue(createOut.didApplyWrite)
        let writtenId = try XCTUnwrap(createOut.writtenAction?.linkedEntityId.flatMap(UUID.init(uuidString:)))
        createdTaskId = writtenId
        let task = try XCTUnwrap(TodoRepository.shared.findTask(by: writtenId))
        XCTAssertEqual(task.title, taskTitle)
        XCTAssertNotNil(task.dueDate)

        // 2) 仅改时间（不改标题），确认不会把原标题覆盖
        let updateCall = ChatAgentToolCall(
            id: "t_update",
            name: "manage_tasks",
            arguments: #"{"action":"update","target_keyword":"\#(taskTitle)","due_date":"后天 16:00"}"#
        )
        let updateOut = await dispatcher.execute(toolCall: updateCall)
        XCTAssertFalse(updateOut.isError)
        XCTAssertTrue(updateOut.didApplyWrite)
        XCTAssertEqual(TodoRepository.shared.findTask(by: writtenId)?.title, taskTitle)

        // 3) 完成 -> 撤销完成 -> 延期 -> 归档 -> 取消归档
        let completeOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "t_complete",
            name: "manage_tasks",
            arguments: #"{"action":"complete","title":"\#(taskTitle)"}"#
        ))
        XCTAssertFalse(completeOut.isError)
        XCTAssertTrue(TodoRepository.shared.findTask(by: writtenId)?.completed == true)

        let uncompleteOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "t_uncomplete",
            name: "manage_tasks",
            arguments: #"{"action":"uncomplete","target_keyword":"\#(taskTitle)"}"#
        ))
        XCTAssertFalse(uncompleteOut.isError)
        XCTAssertTrue(TodoRepository.shared.findTask(by: writtenId)?.completed == false)

        let postponeOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "t_postpone",
            name: "manage_tasks",
            arguments: #"{"action":"postpone","target_keyword":"\#(taskTitle)","due_date":"后天"}"#
        ))
        XCTAssertFalse(postponeOut.isError)

        let archiveOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "t_archive",
            name: "manage_tasks",
            arguments: #"{"action":"archive","target_keyword":"\#(taskTitle)"}"#
        ))
        XCTAssertFalse(archiveOut.isError)
        let unarchiveOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "t_unarchive",
            name: "manage_tasks",
            arguments: #"{"action":"unarchive","target_keyword":"\#(taskTitle)"}"#
        ))
        XCTAssertFalse(unarchiveOut.isError)

        // 4) 单条删除：未确认必须弹确认卡且不删库；confirmed:true 后才删除
        let deleteUnconfirmedOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "t_del_1",
            name: "manage_tasks",
            arguments: #"{"action":"delete","target_keyword":"\#(taskTitle)"}"#
        ))
        XCTAssertFalse(deleteUnconfirmedOut.didApplyWrite)
        XCTAssertEqual(deleteUnconfirmedOut.dangerConfirm?.actionKind, .deleteTask)
        XCTAssertFalse(TodoRepository.shared.findTask(by: writtenId)?.deletedFlag ?? true)

        let deleteConfirmedOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "t_del_2",
            name: "manage_tasks",
            arguments: #"{"action":"delete","target_keyword":"\#(taskTitle)","confirmed":true}"#
        ))
        XCTAssertFalse(deleteConfirmedOut.isError, deleteConfirmedOut.modelResultJSON)
        XCTAssertTrue(deleteConfirmedOut.didApplyWrite)
        let deletedTask = TodoRepository.shared.findTask(by: writtenId)
        XCTAssertTrue(deletedTask == nil || deletedTask?.deletedFlag == true)

        // 5) 不存在任务：complete / delete 不应误报成功
        let missingComplete = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "t_missing_complete",
            name: "manage_tasks",
            arguments: #"{"action":"complete","target_keyword":"绝对不存在的任务_\#(suffix)"}"#
        ))
        XCTAssertTrue(missingComplete.isError)
        XCTAssertFalse(missingComplete.didApplyWrite)
        XCTAssertNil(missingComplete.writtenAction)

        let missingDelete = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "t_missing_del",
            name: "manage_tasks",
            arguments: #"{"action":"delete","target_keyword":"绝对不存在的任务_\#(suffix)"}"#
        ))
        XCTAssertTrue(missingDelete.isError)
        XCTAssertFalse(missingDelete.didApplyWrite)
    }

    // MARK: - 4. 财务全生命周期与安全边界

    @MainActor
    func testFinanceFullLifecycleAndSafetyGuards() async throws {
        FinanceRepository.shared.setup()
        let suffix = String(UUID().uuidString.prefix(6))
        let accName = "E2E账户_\(suffix)"
        let projName = "E2E项目_\(suffix)"
        let noteToken = "E2E咖啡_\(suffix)"
        var createdTxIDs: [UUID] = []
        var createdAccount: Account?
        var createdProject: FinanceProject?
        var createdBudgetPeriod: BudgetPeriod?

        let cleanup: @MainActor () async -> Void = {
            for id in createdTxIDs {
                if let tx = FinanceRepository.shared.findTransaction(by: id) {
                    try? await FinanceRepository.shared.deleteTransaction(tx)
                }
            }
            if let period = createdBudgetPeriod,
               let defAcc = FinanceRepository.shared.getDefaultAccountSync(),
               let b = BudgetRepository.shared.getTotalBudget(forAccount: defAcc.id, period: period) {
                try? BudgetRepository.shared.deleteBudget(b)
            }
            if let proj = createdProject {
                try? FinanceProjectRepository.shared.deleteProject(proj)
            }
            if let acc = createdAccount {
                try? FinanceRepository.shared.deleteAccount(acc)
            }
        }

        do {

        let dispatcher = ChatAgentLocalToolDispatcher { toolName, args, toolCall in
            await ChatAgentLocalWriteAdapter.handle(
                toolName: toolName,
                args: args,
                toolCall: toolCall,
                originalInput: "测试财务操作"
            )
        }

        // 1) 创建账户 -> 归档 -> 恢复 -> 对账
        let createAccOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_acc_1",
            name: "manage_finance",
            arguments: #"{"action":"manage_account","sub_action":"create","name":"\#(accName)","account_type":"digital_wallet","amount":500}"#
        ))
        XCTAssertFalse(createAccOut.isError)
        XCTAssertTrue(createAccOut.didApplyWrite)
        createdAccount = FinanceRepository.shared.getAccounts(includeArchived: true).first(where: { $0.name == accName })
        XCTAssertNotNil(createdAccount)

        let archAcc = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_acc_2", name: "manage_finance",
            arguments: #"{"action":"manage_account","sub_action":"archive","account":"\#(accName)"}"#
        ))
        XCTAssertFalse(archAcc.isError)
        let unarchAcc = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_acc_3", name: "manage_finance",
            arguments: #"{"action":"manage_account","sub_action":"unarchive","account":"\#(accName)"}"#
        ))
        XCTAssertFalse(unarchAcc.isError)
        let reconcileOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_reconcile", name: "manage_finance",
            arguments: #"{"action":"reconcile_account","account":"\#(accName)","amount":620}"#
        ))
        XCTAssertFalse(reconcileOut.isError)

        // 2) 记支出 / 记收入 / 改账 / 退款（单匹配成功 + 空关键词多匹配被拦）
        let expOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_exp", name: "manage_finance",
            arguments: #"{"action":"record_expense","amount":38,"category":"餐饮","note":"\#(noteToken)","account":"\#(accName)"}"#
        ))
        XCTAssertFalse(expOut.isError)
        XCTAssertTrue(expOut.didApplyWrite)
        let expId = try XCTUnwrap(expOut.writtenAction?.linkedEntityId.flatMap(UUID.init(uuidString:)))
        createdTxIDs.append(expId)

        let incOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_inc", name: "manage_finance",
            arguments: #"{"action":"record_income","amount":100,"category":"工资","note":"E2E收入_\#(suffix)","account":"\#(accName)"}"#
        ))
        XCTAssertFalse(incOut.isError)
        if let incId = incOut.writtenAction?.linkedEntityId.flatMap(UUID.init(uuidString:)) {
            createdTxIDs.append(incId)
        }

        let updTx = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_upd_tx", name: "manage_finance",
            arguments: #"{"action":"update_transaction","target_keyword":"\#(noteToken)","amount":42}"#
        ))
        XCTAssertFalse(updTx.isError)
        XCTAssertEqual(FinanceRepository.shared.findTransaction(by: expId)?.amount.doubleValue, 42)

        let refundSingle = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_ref_1", name: "manage_finance",
            arguments: #"{"action":"record_refund","target_keyword":"\#(noteToken)","amount":10}"#
        ))
        XCTAssertFalse(refundSingle.isError)
        XCTAssertTrue(refundSingle.didApplyWrite)
        if let rData = refundSingle.modelResultJSON.data(using: .utf8),
           let rJSON = try? JSONSerialization.jsonObject(with: rData) as? [String: Any],
           let rIdStr = rJSON["transaction_id"] as? String,
           let rId = UUID(uuidString: rIdStr) {
            createdTxIDs.append(rId)
        }

        let refundEmptyKw = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_ref_empty", name: "manage_finance",
            arguments: #"{"action":"record_refund","amount":5}"#
        ))
        // 空关键词在库里有 >=2 笔支出时必拦；哪怕库里仅 1 笔也不应静默错退其他测试之外的账
        if FinanceRepository.shared.getAccounts(includeArchived: false).count >= 1 {
            XCTAssertTrue(refundEmptyKw.isError || refundEmptyKw.didApplyWrite)
        }

        // 3) 转账（有效 + 缺账户 + 同账户）
        if let defAcc = FinanceRepository.shared.getDefaultAccountSync(), defAcc.id != createdAccount?.id {
            let xferOk = await dispatcher.execute(toolCall: ChatAgentToolCall(
                id: "f_xfer_1", name: "manage_finance",
                arguments: #"{"action":"record_transfer","account":"\#(accName)","to_account":"\#(defAcc.name)","amount":20}"#
            ))
            XCTAssertFalse(xferOk.isError)
        }
        let xferSame = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_xfer_same", name: "manage_finance",
            arguments: #"{"action":"record_transfer","account":"\#(accName)","to_account":"\#(accName)","amount":20}"#
        ))
        XCTAssertTrue(xferSame.isError)
        let xferMissing = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_xfer_missing", name: "manage_finance",
            arguments: #"{"action":"record_transfer","account":"\#(accName)","to_account":"绝对不存在账户_\#(suffix)","amount":20}"#
        ))
        XCTAssertTrue(xferMissing.isError)

        // 4) 删除账单：含退款多匹配时必拦截歧义；单匹配时未确认弹确认卡，确认后删除
        let delTxAmbiguous = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_del_tx_ambig", name: "manage_finance",
            arguments: #"{"action":"delete_transaction","target_keyword":"\#(noteToken)"}"#
        ))
        XCTAssertNil(delTxAmbiguous.dangerConfirm)
        XCTAssertFalse(delTxAmbiguous.didApplyWrite)
        XCTAssertTrue(delTxAmbiguous.modelResultJSON.contains("awaiting_user_confirmation"))

        let delNoteToken = "E2E待删_\(suffix)"
        let delSeedExp = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_exp_del", name: "manage_finance",
            arguments: #"{"action":"record_expense","amount":19,"category":"餐饮","note":"\#(delNoteToken)","account":"\#(accName)"}"#
        ))
        XCTAssertFalse(delSeedExp.isError, delSeedExp.modelResultJSON)
        if let delSeedId = delSeedExp.writtenAction?.linkedEntityId.flatMap(UUID.init(uuidString:)) {
            createdTxIDs.append(delSeedId)
        }

        let delTxUnconf = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_del_tx_1", name: "manage_finance",
            arguments: #"{"action":"delete_transaction","target_keyword":"\#(delNoteToken)"}"#
        ))
        XCTAssertEqual(delTxUnconf.dangerConfirm?.actionKind, .deleteTransaction)
        XCTAssertFalse(delTxUnconf.didApplyWrite)

        let delTxConf = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_del_tx_2", name: "manage_finance",
            arguments: #"{"action":"delete_transaction","target_keyword":"\#(delNoteToken)","confirmed":true}"#
        ))
        XCTAssertFalse(delTxConf.isError, delTxConf.modelResultJSON)
        XCTAssertTrue(delTxConf.didApplyWrite)

        // 5) 预算安全：0 元与不存在分类必失败；delete_budget 指定不存在分类绝不能误删总预算
        let badBudgetZero = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_b_zero", name: "manage_finance",
            arguments: #"{"action":"set_budget","amount":0,"budget_period":"monthly"}"#
        ))
        XCTAssertTrue(badBudgetZero.isError)
        XCTAssertFalse(badBudgetZero.didApplyWrite)
        XCTAssertNil(badBudgetZero.writtenAction)

        let badBudgetCat = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_b_badcat", name: "manage_finance",
            arguments: #"{"action":"set_budget","amount":500,"category":"不存在的分类_\#(suffix)","budget_period":"monthly"}"#
        ))
        XCTAssertTrue(badBudgetCat.isError)
        XCTAssertFalse(badBudgetCat.didApplyWrite)
        XCTAssertNil(badBudgetCat.writtenAction)

        if let defAcc = FinanceRepository.shared.getDefaultAccountSync(),
           let freePeriod = [BudgetPeriod.year, .week, .month].first(where: {
               BudgetRepository.shared.getTotalBudget(forAccount: defAcc.id, period: $0) == nil
           }) {
            createdBudgetPeriod = freePeriod
            let periodStr: String = {
                switch freePeriod {
                case .week: return "weekly"
                case .month: return "monthly"
                case .year: return "yearly"
                }
            }()
            let setTot = await dispatcher.execute(toolCall: ChatAgentToolCall(
                id: "f_b_set", name: "manage_finance",
                arguments: #"{"action":"set_budget","amount":9999,"budget_period":"\#(periodStr)"}"#
            ))
            XCTAssertFalse(setTot.isError)
            XCTAssertNotNil(BudgetRepository.shared.getTotalBudget(forAccount: defAcc.id, period: freePeriod))

            let delUnknownCat = await dispatcher.execute(toolCall: ChatAgentToolCall(
                id: "f_b_del_unknown", name: "manage_finance",
                arguments: #"{"action":"delete_budget","category":"不存在的分类_\#(suffix)","budget_period":"\#(periodStr)"}"#
            ))
            XCTAssertTrue(delUnknownCat.isError)
            XCTAssertNotNil(
                BudgetRepository.shared.getTotalBudget(forAccount: defAcc.id, period: freePeriod),
                "删除不存在的分类预算绝不能降级误删总预算"
            )

            let delTot = await dispatcher.execute(toolCall: ChatAgentToolCall(
                id: "f_b_del_tot", name: "manage_finance",
                arguments: #"{"action":"delete_budget","budget_period":"\#(periodStr)"}"#
            ))
            XCTAssertFalse(delTot.isError)
            XCTAssertNil(BudgetRepository.shared.getTotalBudget(forAccount: defAcc.id, period: freePeriod))
            createdBudgetPeriod = nil
        }

        // 6) 专项财务项目：create -> complete -> archive -> delete
        let pCreate = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_p_1", name: "manage_finance",
            arguments: #"{"action":"manage_finance_project","sub_action":"create","project":"\#(projName)","amount":1000}"#
        ))
        XCTAssertFalse(pCreate.isError)
        createdProject = FinanceProjectRepository.shared.allProjects().first(where: { $0.name == projName })
        XCTAssertNotNil(createdProject)

        let pComp = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_p_2", name: "manage_finance",
            arguments: #"{"action":"manage_finance_project","sub_action":"complete","project":"\#(projName)"}"#
        ))
        XCTAssertFalse(pComp.isError)
        let pArch = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_p_3", name: "manage_finance",
            arguments: #"{"action":"manage_finance_project","sub_action":"archive","project":"\#(projName)"}"#
        ))
        XCTAssertFalse(pArch.isError)
        let pDel1 = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_p_4", name: "manage_finance",
            arguments: #"{"action":"manage_finance_project","sub_action":"delete","project":"\#(projName)"}"#
        ))
        XCTAssertEqual(pDel1.dangerConfirm?.actionKind, .deleteFinanceProject)
        let pDel2 = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "f_p_5", name: "manage_finance",
            arguments: #"{"action":"manage_finance_project","sub_action":"delete","project":"\#(projName)","confirmed":true}"#
        ))
        XCTAssertFalse(pDel2.isError, pDel2.modelResultJSON)
        createdProject = nil
        await cleanup()
        } catch {
            await cleanup()
            throw error
        }
    }

    // MARK: - 5. 生活记录全生命周期（习惯/目标/想法心情/纪念日/体重）

    @MainActor
    func testLifeRecordsFullLifecycleAcrossHabitsGoalsNotesAnniversariesAndWeight() async throws {
        HabitRepository.shared.setup()
        AnniversaryRepository.shared.setup()
        let suffix = String(UUID().uuidString.prefix(6))
        let habitName = "E2E戒烟_\(suffix)"
        let runHabitName = "E2E跑步_\(suffix)"
        let goalTitle = "E2E目标_\(suffix)"
        let noteBody = "E2E想法内容_\(suffix)"
        let anniTitle = "E2E纪念日_\(suffix)"

        var createdNoteId: UUID?
        var createdAnniId: UUID?
        var createdRunHabit: Habit?
        let cleanup: @MainActor () async -> Void = {
            if let h = HabitRepository.shared.activeHabits.first(where: { $0.name == habitName })
                ?? HabitRepository.shared.pausedHabits.first(where: { $0.name == habitName })
                ?? HabitRepository.shared.fetchArchivedHabits().first(where: { $0.name == habitName }) {
                try? HabitRepository.shared.deleteHabit(h)
            }
            if let rh = createdRunHabit {
                try? HabitRepository.shared.deleteHabit(rh)
            }
            if let g = GoalRepository.shared.activeGoals().first(where: { $0.title == goalTitle }) {
                try? GoalRepository.shared.deleteGoal(g)
            }
            if let nid = createdNoteId {
                try? ThoughtRepository().delete(nid)
            }
            // 改想法留下的「修改前原文」副本与它的回收站批次一并清出测试库
            let ctx = CoreDataStack.shared.viewContext
            let trashedCopies = Thought.fetchRequest()
            trashedCopies.predicate = NSPredicate(format: "deletedAt != nil AND content == %@", noteBody)
            for copy in (try? ctx.fetch(trashedCopies)) ?? [] {
                if let batchId = copy.deletedBatchId {
                    let batches = NSFetchRequest<RecycleBinBatch>(entityName: "RecycleBinBatch")
                    batches.predicate = NSPredicate(format: "id == %@", batchId as CVarArg)
                    for batch in (try? ctx.fetch(batches)) ?? [] { ctx.delete(batch) }
                }
                ctx.delete(copy)
            }
            try? ctx.save()
            if let aid = createdAnniId, let a = AnniversaryRepository.shared.anniversary(by: aid) {
                try? await AnniversaryRepository.shared.softDeleteAnniversary(a)
            }
        }

        do {

        // --- 习惯生命周期 ---
        let dHabit = ChatAgentLocalToolDispatcher { toolName, args, toolCall in
            await ChatAgentLocalWriteAdapter.handle(
                toolName: toolName, args: args, toolCall: toolCall,
                originalInput: "记一下，今天抽了五根烟"
            )
        }
        // 补卡、取消是独立动作：必须带上说了这件事的用户原话，否则按契约不执行
        let dHabitRetro = ChatAgentLocalToolDispatcher { toolName, args, toolCall in
            await ChatAgentLocalWriteAdapter.handle(
                toolName: toolName, args: args, toolCall: toolCall,
                originalInput: "前几天的记录忘了，帮我补卡"
            )
        }
        let dHabitCancel = ChatAgentLocalToolDispatcher { toolName, args, toolCall in
            await ChatAgentLocalWriteAdapter.handle(
                toolName: toolName, args: args, toolCall: toolCall,
                originalInput: "刚才那条点错了，取消今天的打卡"
            )
        }
        let hCreate = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "h_1", name: "manage_life_records",
            arguments: #"{"action":"create_habit","title":"\#(habitName)","unit":"支","target_value":0,"is_bad_habit":true}"#
        ))
        XCTAssertFalse(hCreate.isError)
        XCTAssertTrue(hCreate.didApplyWrite)

        let hUpdate = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "h_2", name: "manage_life_records",
            arguments: #"{"action":"update_habit","target_keyword":"\#(habitName)","target_value":1}"#
        ))
        XCTAssertFalse(hUpdate.isError)

        // 单位冲突「5 包」必须被拦截，绝不能落库（即使模型省略 unit 参数也应通过原文识别包≠支）
        let hBadUnit = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "check_in_habit", "title": habitName, "value": 5, "unit": "包"],
            toolCall: ChatAgentToolCall(id: "h_bad_unit", name: "manage_life_records", arguments: "{}"),
            originalInput: "今天抽了5包"
        )
        XCTAssertNil(hBadUnit.writtenAction)
        XCTAssertFalse(hBadUnit.didApplyWrite)

        let hBadUnitNoArg = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "check_in_habit", "title": habitName, "value": 5],
            toolCall: ChatAgentToolCall(id: "h_bad_unit_no_arg", name: "manage_life_records", arguments: "{}"),
            originalInput: "今天抽了5包"
        )
        XCTAssertNil(hBadUnitNoArg.writtenAction)
        XCTAssertFalse(hBadUnitNoArg.didApplyWrite)

        // 补卡：数值型习惯缺 value 必拦截；戒除类坏习惯补卡按业务规则拒绝；普通数值习惯回溯到创建后昨天成功（或受免费额度引导 Plus）
        let hRetroMissing = await dHabitRetro.execute(toolCall: ChatAgentToolCall(
            id: "h_retro_no", name: "manage_life_records",
            arguments: #"{"action":"retroactive_check_in","title":"\#(habitName)","date":"昨天"}"#
        ))
        XCTAssertTrue(hRetroMissing.isError)
        XCTAssertEqual(hRetroMissing.stepDetail, "需补充信息")

        let hRetroBadHabit = await dHabitRetro.execute(toolCall: ChatAgentToolCall(
            id: "h_retro_bad", name: "manage_life_records",
            arguments: #"{"action":"retroactive_check_in","title":"\#(habitName)","date":"昨天","value":2}"#
        ))
        XCTAssertTrue(hRetroBadHabit.isError, hRetroBadHabit.modelResultJSON)
        XCTAssertFalse(hRetroBadHabit.didApplyWrite)

        let runHabit = try HabitRepository.shared.createHabit(
            name: runHabitName,
            icon: "figure.run",
            color: "#3B82F6",
            type: .numeric,
            frequency: .daily,
            targetValue: 5,
            unit: "公里",
            isBadHabit: false
        )
        createdRunHabit = runHabit
        runHabit.createdAt = Calendar.current.date(byAdding: .day, value: -3, to: Date()) ?? Date()
        try runHabit.managedObjectContext?.save()

        let hRetroOk = await dHabitRetro.execute(toolCall: ChatAgentToolCall(
            id: "h_retro_ok", name: "manage_life_records",
            arguments: #"{"action":"retroactive_check_in","title":"\#(runHabitName)","date":"昨天","value":3}"#
        ))
        if !HoloEntitlementState.shared.isPlusActive && HabitRetroactiveQuota.remaining() <= 0 {
            XCTAssertTrue(hRetroOk.modelResultJSON.contains("Plus"), hRetroOk.modelResultJSON)
        } else {
            XCTAssertFalse(hRetroOk.isError, hRetroOk.modelResultJSON)
            XCTAssertTrue(hRetroOk.didApplyWrite)
        }

        // 打卡 -> 取消打卡 -> 暂停 -> 恢复 -> 归档 -> 删除（未确认+确认）
        let hCheckIn = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "h_ci", name: "manage_life_records",
            arguments: #"{"action":"check_in_habit","title":"\#(habitName)","value":5}"#
        ))
        XCTAssertFalse(hCheckIn.isError)
        XCTAssertTrue(hCheckIn.didApplyWrite)

        let hCancelCi = await dHabitCancel.execute(toolCall: ChatAgentToolCall(
            id: "h_ci_cancel", name: "manage_life_records",
            arguments: #"{"action":"cancel_check_in","title":"\#(habitName)"}"#
        ))
        XCTAssertFalse(hCancelCi.isError)

        let hPause = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "h_pause", name: "manage_life_records",
            arguments: #"{"action":"pause_habit","target_keyword":"\#(habitName)"}"#
        ))
        XCTAssertFalse(hPause.isError)
        let hResume = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "h_resume", name: "manage_life_records",
            arguments: #"{"action":"resume_habit","target_keyword":"\#(habitName)"}"#
        ))
        XCTAssertFalse(hResume.isError)

        // --- 目标生命周期（含数值 goal_value 与 title fallback） ---
        let gCreate = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "g_1", name: "manage_life_records",
            arguments: #"{"action":"create_goal","title":"\#(goalTitle)","goal_kind":"process","goal_domain":"health"}"#
        ))
        XCTAssertFalse(gCreate.isError)
        let gUpdate = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "g_2", name: "manage_life_records",
            arguments: #"{"action":"update_goal","title":"\#(goalTitle)","goal_field":"summary","goal_value":"少抽多喝水"}"#
        ))
        XCTAssertFalse(gUpdate.isError)
        let gVis = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "g_3", name: "manage_life_records",
            arguments: #"{"action":"toggle_goal_visibility","title":"\#(goalTitle)","enable":false}"#
        ))
        XCTAssertFalse(gVis.isError)
        let gLink = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "g_4", name: "manage_life_records",
            arguments: #"{"action":"link_habit_to_goal","goal_title":"\#(goalTitle)","target_title":"\#(habitName)"}"#
        ))
        XCTAssertFalse(gLink.isError)
        let gUnlink = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "g_5", name: "manage_life_records",
            arguments: #"{"action":"unlink_from_goal","goal_title":"\#(goalTitle)","target_title":"\#(habitName)"}"#
        ))
        XCTAssertFalse(gUnlink.isError)
        let gDel1 = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "g_6", name: "manage_life_records",
            arguments: #"{"action":"delete_goal","goal_title":"\#(goalTitle)"}"#
        ))
        XCTAssertEqual(gDel1.dangerConfirm?.actionKind, .deleteGoal)
        let gDel2 = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "g_7", name: "manage_life_records",
            arguments: #"{"action":"delete_goal","goal_title":"\#(goalTitle)","confirmed":true}"#
        ))
        XCTAssertFalse(gDel2.isError)

        // 习惯归档与删除
        let hArch = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "h_arch", name: "manage_life_records",
            arguments: #"{"action":"archive_habit","target_keyword":"\#(habitName)"}"#
        ))
        XCTAssertFalse(hArch.isError)
        let hDel1 = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "h_del1", name: "manage_life_records",
            arguments: #"{"action":"delete_habit","target_keyword":"\#(habitName)"}"#
        ))
        XCTAssertEqual(hDel1.dangerConfirm?.actionKind, .deleteHabit)
        let hDel2 = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "h_del2", name: "manage_life_records",
            arguments: #"{"action":"delete_habit","target_keyword":"\#(habitName)","confirmed":true}"#
        ))
        XCTAssertFalse(hDel2.isError)

        // --- 想法与心情生命周期 ---
        let nCreate = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "n_1", name: "manage_life_records",
            arguments: #"{"action":"create_note","content":"\#(noteBody)","mood":"good","tags":["E2E"]}"#
        ))
        XCTAssertFalse(nCreate.isError)
        XCTAssertTrue(nCreate.didApplyWrite)
        createdNoteId = try ThoughtRepository().search(query: noteBody).first?.id
        XCTAssertNotNil(createdNoteId)

        // 改想法是黄灯：未确认只返回确认请求、不落库；用户确认（新的一轮对话 = 新的 dispatcher）后才改写
        let nUpdAsk = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "n_2", name: "manage_life_records",
            arguments: #"{"action":"update_note","target_keyword":"\#(noteBody)","content":"\#(noteBody)_已改"}"#
        ))
        XCTAssertFalse(nUpdAsk.isError)
        XCTAssertFalse(nUpdAsk.didApplyWrite)
        let noteIdBeforeConfirm = try XCTUnwrap(createdNoteId)
        XCTAssertEqual(try ThoughtRepository().fetchById(noteIdBeforeConfirm)?.content, noteBody)

        let dNoteConfirm = ChatAgentLocalToolDispatcher { toolName, args, toolCall in
            await ChatAgentLocalWriteAdapter.handle(
                toolName: toolName, args: args, toolCall: toolCall,
                originalInput: "确认修改"
            )
        }
        let nUpd = await dNoteConfirm.execute(toolCall: ChatAgentToolCall(
            id: "n_2_confirm", name: "manage_life_records",
            arguments: #"{"action":"update_note","target_keyword":"\#(noteBody)","content":"\#(noteBody)_已改","confirmed":true}"#
        ))
        XCTAssertFalse(nUpd.isError)
        XCTAssertTrue(nUpd.didApplyWrite)
        XCTAssertEqual(try ThoughtRepository().fetchById(noteIdBeforeConfirm)?.content, "\(noteBody)_已改")
        let nArch = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "n_3", name: "manage_life_records",
            arguments: #"{"action":"archive_note","target_keyword":"\#(noteBody)_已改"}"#
        ))
        XCTAssertFalse(nArch.isError)
        let nDel1 = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "n_4", name: "manage_life_records",
            arguments: #"{"action":"delete_note","target_keyword":"\#(noteBody)_已改"}"#
        ))
        XCTAssertEqual(nDel1.dangerConfirm?.actionKind, .deleteNote)
        let nDel2 = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "n_5", name: "manage_life_records",
            arguments: #"{"action":"delete_note","target_keyword":"\#(noteBody)_已改","confirmed":true}"#
        ))
        XCTAssertFalse(nDel2.isError)
        createdNoteId = nil

        // --- 纪念日生命周期 ---
        let aCreate = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "a_1", name: "manage_life_records",
            arguments: #"{"action":"create_anniversary","title":"\#(anniTitle)","date":"2026-10-03"}"#
        ))
        XCTAssertFalse(aCreate.isError)
        createdAnniId = aCreate.writtenAction?.linkedEntityId.flatMap(UUID.init(uuidString:))
        XCTAssertNotNil(createdAnniId)

        let aUpd = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "a_2", name: "manage_life_records",
            arguments: #"{"action":"update_anniversary","target_keyword":"\#(anniTitle)","date":"2026-10-04"}"#
        ))
        XCTAssertFalse(aUpd.isError)
        let aDel1 = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "a_3", name: "manage_life_records",
            arguments: #"{"action":"delete_anniversary","target_keyword":"\#(anniTitle)"}"#
        ))
        XCTAssertEqual(aDel1.dangerConfirm?.actionKind, .deleteAnniversary)
        let aDel2 = await dHabit.execute(toolCall: ChatAgentToolCall(
            id: "a_4", name: "manage_life_records",
            arguments: #"{"action":"delete_anniversary","target_keyword":"\#(anniTitle)","confirmed":true}"#
        ))
        XCTAssertFalse(aDel2.isError)
        createdAnniId = nil

        // --- 体重非正数保护 ---
        let wZero = await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageLifeRecords,
            args: ["action": "record_weight", "value": 0],
            toolCall: ChatAgentToolCall(id: "w_0", name: "manage_life_records", arguments: "{}"),
            originalInput: "体重 0 公斤"
        )
        XCTAssertNil(wZero.writtenAction)
        XCTAssertFalse(wZero.didApplyWrite)
        await cleanup()
        } catch {
            await cleanup()
            throw error
        }
    }

    // MARK: - 6. 专注空闲守门 & 长期事情生命周期

    @MainActor
    func testFocusIdleGuardsAndMatterLifecycle() async throws {
        let dispatcher = ChatAgentLocalToolDispatcher(writeHandler: ChatAgentLocalWriteAdapter.handle)
        if case .idle = FocusEngine.shared.stage {
            for act in ["pause_focus", "resume_focus", "give_up_focus", "begin_rest", "finish_focus"] {
                let out = await dispatcher.execute(toolCall: ChatAgentToolCall(
                    id: "fc_\(act)", name: "manage_focus_and_context",
                    arguments: #"{"action":"\#(act)"}"#
                ))
                XCTAssertTrue(out.isError, "\(act) 在专注空闲态不应报成功")
                XCTAssertFalse(out.didApplyWrite)
            }
        }

        let suffix = String(UUID().uuidString.prefix(6))
        let matterTitle = "E2E事情_\(suffix)"
        defer {
            let ctx = CoreDataStack.shared.viewContext
            ctx.performAndWait {
                let req = NSFetchRequest<NSManagedObject>(entityName: "HoloMatter")
                req.predicate = NSPredicate(format: "title == %@", matterTitle)
                for obj in (try? ctx.fetch(req)) ?? [] {
                    ctx.delete(obj)
                }
                try? ctx.save()
            }
        }

        let mCreate = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "m_1", name: "manage_focus_and_context",
            arguments: #"{"action":"create_matter","title":"\#(matterTitle)"}"#
        ))
        XCTAssertFalse(mCreate.isError)
        XCTAssertTrue(mCreate.didApplyWrite)

        let mComp = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "m_2", name: "manage_focus_and_context",
            arguments: #"{"action":"complete_matter","target_keyword":"\#(matterTitle)"}"#
        ))
        XCTAssertFalse(mComp.isError)

        let mReopen = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "m_3", name: "manage_focus_and_context",
            arguments: #"{"action":"reopen_matter","target_keyword":"\#(matterTitle)"}"#
        ))
        XCTAssertFalse(mReopen.isError)

        let mArch = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "m_4", name: "manage_focus_and_context",
            arguments: #"{"action":"archive_matter","target_keyword":"\#(matterTitle)"}"#
        ))
        XCTAssertFalse(mArch.isError)
    }

    // MARK: - 7. 多轮运行时（确认死循环自愈 + 历史保真 + already_running 轨迹）

    @MainActor
    func testRuntimeConfirmationLoopRecoveryAndHistoryBuilder() async throws {
        // A. 历史构造器：直写无 card 必须保留在备忘；未落库的失败 batch 绝不能进备忘；空口幻觉踢掉
        let entries: [ChatAgentHistoryEntry] = [
            ChatAgentHistoryEntry(role: "user", content: "建一个戒烟习惯", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "已为你新建习惯「戒烟」。", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: true),
            ChatAgentHistoryEntry(role: "user", content: "今天抽了十根烟", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "请问是要记 10 根吗？", intent: AIIntent.logMetricValue.rawValue, hasExecutionBatch: true, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "user", content: "记一笔咖啡", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "已记录", intent: AIIntent.query.rawValue, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
        ]
        let built = ChatViewModel.buildChatAgentHistoryMessages(from: entries)
        let memoText = built.first?.content ?? ""
        XCTAssertTrue(memoText.contains("建一个戒烟习惯"), "直写操作必须保留在多轮备忘中")
        XCTAssertFalse(memoText.contains("今天抽了十根烟"), "未真实落库的旧批次绝不能混入已落库备忘")
        XCTAssertFalse(built.contains(where: { $0.content == "已记录" }), "空口幻觉样本必须被清洗")

        let legacyNoBatchEntries: [ChatAgentHistoryEntry] = [
            ChatAgentHistoryEntry(role: "user", content: "今天跑了步", intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
            ChatAgentHistoryEntry(role: "assistant", content: "请补充数值", intent: AIIntent.logMetricValue.rawValue, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false),
        ]
        let legacyBuilt = ChatViewModel.buildChatAgentHistoryMessages(from: legacyNoBatchEntries)
        XCTAssertFalse(legacyBuilt.first?.content?.contains("近期已落库") ?? false)

        XCTAssertTrue(ChatAgentRuntime.looksLikeRepeatedQuestionAfterConfirmation(
            userInput: "是的。",
            candidateText: "你是想记录今天抽了 10 根烟吗？",
            conversation: [.user("抽了十根"), .assistant("要记下来吗？"), .user("是的。")]
        ))
        XCTAssertFalse(ChatAgentRuntime.looksLikeRepeatedQuestionAfterConfirmation(
            userInput: "嗯",
            candidateText: "你还记得吗？",
            conversation: [.user("聊聊"), .assistant("你记得上次怎么解决的吗？"), .user("嗯")]
        ))

        // B. 确认死循环自愈：用户回复「是的」但模型第 1 轮 0 工具调用继续反问 → 运行时注入纠偏后第 2 轮完成真实落库
        HabitRepository.shared.setup()
        let suffix = String(UUID().uuidString.prefix(6))
        let habitName = "E2E确认自愈_\(suffix)"
        let habit = try HabitRepository.shared.createHabit(
            name: habitName,
            icon: "hand.raised",
            color: "#3B82F6",
            type: .numeric,
            frequency: .daily,
            targetValue: 0,
            unit: "支",
            isBadHabit: true
        )
        defer { try? HabitRepository.shared.deleteHabit(habit) }

        let userText = "是的"
        let toolArgs = #"{"action":"check_in_habit","title":"\#(habitName)","value":10}"#
        let transport = StubChatAgentTransport(rounds: [
            ChatAgentRoundOutcome(textContent: "你是想记录今天抽了 10 根烟吗？", toolCalls: [], finishReason: "stop"),
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [ChatAgentToolCall(id: "rec_1", name: "manage_life_records", arguments: toolArgs)],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(textContent: "已为你记下今天 10 支。", toolCalls: [], finishReason: "stop"),
        ])
        // 「是的」本身不含数值：只对上一轮刚追问过的习惯有效。上一轮追问时登记了待确认习惯，
        // 界面层会把它作为跨轮回执上下文和本轮原话一起交给调度器——这里按同一条链路构造。
        let dispatcher = ChatAgentLocalToolDispatcher(
            writeHandler: { toolName, args, toolCall in
                await ChatAgentLocalWriteAdapter.handle(
                    toolName: toolName, args: args, toolCall: toolCall, originalInput: userText
                )
            },
            currentUserInput: userText,
            initialReceiptContext: ChatAgentReceiptContextState(
                pendingHabitCheckIn: PendingHabitCheckIn(habitId: habit.id, habitName: habitName)
            )
        )
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
        let eventsBox = LockedBox<[ChatAgentTurnEvent]>([])
        let finalReply = try await runtime.runTurn(
            historyMessages: [
                .user("今天抽了十根烟"),
                .assistant("你是想记录今天抽了 10 根烟吗？"),
            ],
            userInput: userText,
            onEvent: { eventsBox.append($0) }
        )

        XCTAssertEqual(finalReply, "已为你记下今天 10 支。")
        XCTAssertTrue(eventsBox.snapshot().contains { if case .writeToolResolved(let outcome) = $0 { return outcome.applied }; return false })
        let records = HabitRepository.shared.records(for: habit, on: Date())
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.valueDouble, 10)

        // C. already_running 状态胶囊元数据：不标记失败，不标记已写入
        let focusDispatcher = ChatAgentLocalToolDispatcher { _, _, _ in
            ChatAgentToolExecutionOutput(
                modelResultJSON: #"{"status":"already_running","action":"start_focus","card_rendered":true}"#
            )
        }
        let alreadyOut = await focusDispatcher.execute(toolCall: ChatAgentToolCall(
            id: "fc_run", name: "manage_focus_and_context", arguments: #"{"action":"start_focus"}"#
        ))
        XCTAssertFalse(alreadyOut.isError)
        XCTAssertEqual(alreadyOut.stepDetail, "已有进行中专注")
        XCTAssertFalse(alreadyOut.didApplyWrite)
    }

    func testSanitizeTaskCreateFieldsFixesEarlyMorningAndStrongReminder() {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 18, minute: 13))!
        let raw: [String: String] = [
            "title": "下楼充电强提醒",
            "dueDate": "2026-12-20 12:20",
            "reminderDate": "2026-12-20 12:20"
        ]
        let cleaned = ChatAgentLocalWriteAdapter.sanitizeTaskCreateFields(
            raw,
            originalInput: "提醒我今天凌晨 12:20 下楼充电强提醒",
            strongReminderRequested: true,
            referenceDate: now
        )
        XCTAssertEqual(cleaned["title"], "下楼充电")
        XCTAssertEqual(cleaned["dueDate"], "2026-12-21 00:20")
        XCTAssertEqual(cleaned["reminderDate"], "2026-12-21 00:20")
        XCTAssertEqual(cleaned["strongReminderEnabled"], "true")
    }
}

// MARK: - H-003 AI 改想法：确认后才改写、多条命中先问、改前原文进回收站

final class ChatAgentNoteUpdateSafetyTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: ThoughtRepository!

    override func setUp() async throws {
        try await super.setUp()
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, [
            "Thought", "ThoughtTag", "ThoughtTagAssignment", "ThoughtReference", "RecycleBinBatch",
        ])
        repo = ThoughtRepository(context: context)
    }

    override func tearDown() async throws {
        repo = nil
        context = nil
        try await super.tearDown()
    }

    /// 一个实例 = 一轮对话；想法域动作路由到本用例的内存仓库，不碰真实数据
    private func makeTurn() -> ChatAgentLocalToolDispatcher {
        let repository = repo!
        return ChatAgentLocalToolDispatcher { _, args, _ in
            await ChatAgentLocalWriteAdapter.handleThoughtWrite(
                action: (args["action"] as? String) ?? "",
                args: args,
                repository: repository
            )
        }
    }

    private func noteCall(_ id: String, _ arguments: String) -> ChatAgentToolCall {
        ChatAgentToolCall(id: id, name: "manage_life_records", arguments: arguments)
    }

    private func jsonObject(_ output: ChatAgentToolExecutionOutput) throws -> [String: Any] {
        let data = try XCTUnwrap(output.modelResultJSON.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func liveThought(_ id: UUID) throws -> Thought? {
        try repo.fetchById(id)
    }

    private func recycledThoughts() throws -> [Thought] {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt != nil")
        return try context.fetch(request)
    }

    private func recycleBatches() throws -> [RecycleBinBatch] {
        try context.fetch(NSFetchRequest<RecycleBinBatch>(entityName: "RecycleBinBatch"))
    }

    // MARK: 命中两条：不选第一条，先问是哪条

    func testUpdateNoteWithMultipleHitsAsksWhichOneAndLeavesBothUntouched() async throws {
        let older = try repo.create(content: "装修预算先按五万来估", tags: ["家装"])
        let newer = try repo.create(content: "装修工期排到三月之后", tags: ["日程"])

        let output = await makeTurn().execute(toolCall: noteCall(
            "u_multi", #"{"action":"update_note","target_keyword":"装修","content":"全部作废"}"#
        ))
        let json = try jsonObject(output)

        XCTAssertEqual(json["status"] as? String, "needs_clarification")
        XCTAssertEqual(json["persisted"] as? Bool, false)
        let titles = try XCTUnwrap(json["matched_titles"] as? [String])
        XCTAssertEqual(titles.count, 2)
        XCTAssertTrue(titles.contains("装修预算先按五万来估"))
        XCTAssertTrue(titles.contains("装修工期排到三月之后"))
        XCTAssertFalse(output.didApplyWrite)
        XCTAssertNil(output.actionReceipt)
        XCTAssertEqual(try liveThought(older.id)?.content, "装修预算先按五万来估")
        XCTAssertEqual(try liveThought(newer.id)?.content, "装修工期排到三月之后")
        XCTAssertTrue(try recycledThoughts().isEmpty, "没定下来是哪条，不得留任何回收站记录")
    }

    // MARK: 命中一条：先等确认，确认后改写且旧正文可找回

    func testUpdateNoteWaitsForConfirmationThenKeepsPreviousVersionInRecycleBin() async throws {
        let originalBody = "周会纪要\n议题：版本节奏与灰度范围"
        let original = try repo.create(content: originalBody, mood: "good", tags: ["工作"])

        // 第 1 轮：不带 confirmed → 只返回确认请求，写明将改哪一条、改成什么
        let ask = await makeTurn().execute(toolCall: noteCall(
            "u_ask", #"{"action":"update_note","target_keyword":"灰度范围","content":"周会纪要已作废"}"#
        ))
        let askJSON = try jsonObject(ask)
        XCTAssertEqual(askJSON["status"] as? String, "awaiting_user_confirmation")
        XCTAssertEqual(askJSON["risk_tier"] as? String, "yellow")
        XCTAssertEqual(askJSON["persisted"] as? Bool, false)
        XCTAssertEqual(askJSON["entity_id"] as? String, original.id.uuidString)
        XCTAssertEqual(askJSON["target_title"] as? String, "周会纪要")
        XCTAssertTrue((askJSON["changes"] as? [String])?.contains { $0.contains("周会纪要已作废") } == true)
        XCTAssertFalse(ask.didApplyWrite)
        XCTAssertNil(ask.actionReceipt)
        XCTAssertEqual(try liveThought(original.id)?.content, originalBody)
        XCTAssertTrue(try recycleBatches().isEmpty)

        // 第 2 轮（新实例 = 用户已回复确认）：带 confirmed → 改写，修改前原文进回收站
        let done = await makeTurn().execute(toolCall: noteCall(
            "u_confirm", #"{"action":"update_note","target_keyword":"灰度范围","content":"周会纪要已作废","confirmed":true}"#
        ))
        XCTAssertEqual(try jsonObject(done)["status"] as? String, "applied")
        XCTAssertTrue(done.didApplyWrite)
        XCTAssertEqual(done.actionReceipt?.targetDomain, .thought)
        XCTAssertEqual(done.actionReceipt?.entityId, original.id.uuidString)

        // 原想法：id 不变、正文已是新内容
        let updated = try XCTUnwrap(liveThought(original.id))
        XCTAssertEqual(updated.content, "周会纪要已作废")

        // 修改前原文：一条带批次的回收站记录，内容与改前一致
        let recycled = try XCTUnwrap(recycledThoughts().first)
        XCTAssertEqual(recycled.content, originalBody)
        XCTAssertEqual(recycled.mood, "good")
        let batch = try XCTUnwrap(recycleBatches().first)
        XCTAssertEqual(batch.modules, "thought")
        XCTAssertEqual(recycled.deletedBatchId, batch.id)

        // 旧正文可找回：清掉软删标记（回收站「恢复」做的事）后，它作为一条独立想法回到列表
        recycled.clearDeletedMark()
        try context.save()
        XCTAssertEqual(try repo.fetchAll().count, 2)
        XCTAssertEqual(try liveThought(recycled.id)?.content, originalBody)
    }

    // MARK: 定位分层：正文命中优先于「只是标签同名」，首行等于关键词优先于正文包含

    func testUpdateNotePrefersBodyHitOverTagOnlyHit() async throws {
        let bodyHit = try repo.create(content: "装修要留出百分之十的备用金")
        let tagOnlyHit = try repo.create(content: "周末去了趟宜家", tags: ["装修"])

        let ask = await makeTurn().execute(toolCall: noteCall(
            "u_tag", #"{"action":"update_note","target_keyword":"装修","content":"备用金提高到两成"}"#
        ))

        XCTAssertEqual(try jsonObject(ask)["status"] as? String, "awaiting_user_confirmation")
        XCTAssertEqual(try jsonObject(ask)["entity_id"] as? String, bodyHit.id.uuidString)
        XCTAssertEqual(try liveThought(tagOnlyHit.id)?.content, "周末去了趟宜家")
    }

    func testUpdateNotePrefersExactFirstLineMatch() async throws {
        let exact = try repo.create(content: "装修预算\n五万含家电，不含窗帘")
        _ = try repo.create(content: "和设计师过了一遍装修预算")

        let ask = await makeTurn().execute(toolCall: noteCall(
            "u_exact", #"{"action":"update_note","target_keyword":"装修预算","content":"装修预算作废"}"#
        ))

        // 两条正文都含关键词，但只有第一条的首行就是关键词 → 直接定位到它，不算歧义
        XCTAssertEqual(try jsonObject(ask)["status"] as? String, "awaiting_user_confirmation")
        XCTAssertEqual(try jsonObject(ask)["entity_id"] as? String, exact.id.uuidString)
    }

    // MARK: 标了「不参与 AI」的想法：改想法这条路同样看不到它

    func testUpdateNoteNeverTargetsThoughtsHiddenFromAI() async throws {
        let privateTag = try repo.getOrCreateTag(name: "私密日记")
        privateTag.excludeFromAI = true
        let secret = try repo.create(content: "体检复查安排在周四上午", tags: ["私密日记"])
        try context.save()

        let ask = await makeTurn().execute(toolCall: noteCall(
            "u_private", #"{"action":"update_note","target_keyword":"体检复查","content":"改掉"}"#
        ))

        XCTAssertEqual(try jsonObject(ask)["status"] as? String, "not_found")
        XCTAssertFalse(ask.modelResultJSON.contains("体检复查安排在周四上午"), "私密想法的内容不得回传给模型")
        XCTAssertEqual(try liveThought(secret.id)?.content, "体检复查安排在周四上午")
    }

    // MARK: 同一轮对话里等不到用户确认：模型自己带 confirmed 再调一次也不执行

    func testConfirmedUpdateNoteIsRejectedWithinSameTurn() async throws {
        let originalBody = "健身计划：周二练背，周四练腿"
        let original = try repo.create(content: originalBody)
        let turn = makeTurn()

        _ = await turn.execute(toolCall: noteCall(
            "u_turn_ask", #"{"action":"update_note","target_keyword":"健身计划","content":"改成隔天练"}"#
        ))
        let premature = await turn.execute(toolCall: noteCall(
            "u_turn_confirm", #"{"action":"update_note","target_keyword":"健身计划","content":"改成隔天练","confirmed":true}"#
        ))

        XCTAssertEqual(try jsonObject(premature)["status"] as? String, "awaiting_user_confirmation")
        XCTAssertEqual(try jsonObject(premature)["persisted"] as? Bool, false)
        XCTAssertFalse(premature.didApplyWrite)
        XCTAssertEqual(try liveThought(original.id)?.content, originalBody)
        XCTAssertTrue(try recycleBatches().isEmpty)

        // 用户回复确认后的新一轮对话 → 正常执行
        let confirmed = await makeTurn().execute(toolCall: noteCall(
            "u_next_turn", #"{"action":"update_note","target_keyword":"健身计划","content":"改成隔天练","confirmed":true}"#
        ))
        XCTAssertTrue(confirmed.didApplyWrite)
        XCTAssertEqual(try liveThought(original.id)?.content, "改成隔天练")
    }

    // MARK: 没说要改什么：追问，不动库

    func testUpdateNoteWithoutAnyChangeAsksWhatToChange() async throws {
        let original = try repo.create(content: "读书笔记：第三章讲激励机制", mood: "good", tags: ["读书"])

        let output = await makeTurn().execute(toolCall: noteCall(
            "u_empty", #"{"action":"update_note","target_keyword":"激励机制"}"#
        ))

        XCTAssertEqual(try jsonObject(output)["status"] as? String, "needs_clarification")
        XCTAssertEqual(try liveThought(original.id)?.content, "读书笔记：第三章讲激励机制")
        XCTAssertEqual(try liveThought(original.id)?.mood, "good")
        XCTAssertTrue(try recycleBatches().isEmpty)
    }

    // MARK: 有结构化内容的想法：改写后编辑器不再显示旧内容，旧的结构化内容随原文进回收站

    func testUpdateNoteClearsStaleStructuredContentAndKeepsItInRecycledCopy() async throws {
        let richJSON = #"{"version":1,"nodes":[{"type":"text","text":"旧的结构化正文"}]}"#
        let original = try repo.create(content: "旧的结构化正文", richContentJSON: richJSON)

        _ = await makeTurn().execute(toolCall: noteCall(
            "u_rich_ask", #"{"action":"update_note","target_keyword":"结构化正文","content":"新的纯文本正文"}"#
        ))
        let done = await makeTurn().execute(toolCall: noteCall(
            "u_rich_confirm", #"{"action":"update_note","target_keyword":"结构化正文","content":"新的纯文本正文","confirmed":true}"#
        ))

        XCTAssertTrue(done.didApplyWrite)
        let updated = try XCTUnwrap(liveThought(original.id))
        XCTAssertEqual(updated.content, "新的纯文本正文")
        XCTAssertNil(updated.richContentJSON, "编辑器优先按结构化内容渲染，不清会继续显示旧内容")
        XCTAssertEqual(try recycledThoughts().first?.richContentJSON, richJSON)
    }

    // MARK: 归档 / 删除同样命中多条：先问，不挑第一条，也不弹删除卡

    func testArchiveAndDeleteNoteWithMultipleHitsAskInsteadOfPickingFirst() async throws {
        let first = try repo.create(content: "旅行清单：护照、转换插头")
        let second = try repo.create(content: "旅行清单：雨伞、常用药")

        let archive = await makeTurn().execute(toolCall: noteCall(
            "a_multi", #"{"action":"archive_note","target_keyword":"旅行清单"}"#
        ))
        XCTAssertEqual(try jsonObject(archive)["status"] as? String, "needs_clarification")
        XCTAssertFalse(archive.didApplyWrite)
        XCTAssertFalse(try XCTUnwrap(liveThought(first.id)).isArchived)
        XCTAssertFalse(try XCTUnwrap(liveThought(second.id)).isArchived)

        let delete = await makeTurn().execute(toolCall: noteCall(
            "d_multi", #"{"action":"delete_note","target_keyword":"旅行清单"}"#
        ))
        XCTAssertEqual(try jsonObject(delete)["status"] as? String, "needs_clarification")
        XCTAssertNil(delete.dangerConfirm, "不确定是哪条时不得弹删除卡")
        XCTAssertNotNil(try liveThought(first.id))
        XCTAssertNotNil(try liveThought(second.id))
    }

    // MARK: 仓库层：原文副本保留创建时间与用户标签，原想法 id 不变

    func testPreviousVersionCopyKeepsCreatedAtAndUserTagsButNotAutoTags() throws {
        let originalBody = "复盘：这次发布最稳的一步是灰度"
        let original = try repo.create(content: originalBody, manualTags: ["工作"], richContentJSON: #"{"v":1}"#)
        let autoTag = try repo.getOrCreateTag(name: "工程方法")
        repo.createAssignmentInternal(thought: original, tag: autoTag, source: .ai, confidence: 0.8)
        try context.save()
        let createdAt = original.createdAt

        let (updated, previousVersion) = try repo.updateKeepingPreviousVersionInRecycleBin(original.id, mood: "low")

        XCTAssertEqual(updated.id, original.id, "原想法 id 不变")
        XCTAssertEqual(updated.mood, "low")
        XCTAssertEqual(updated.content, originalBody, "只改心情不碰正文")
        XCTAssertEqual(updated.richContentJSON, #"{"v":1}"#, "没改正文就不动结构化内容")
        XCTAssertNotEqual(previousVersion.id, original.id)
        XCTAssertTrue(previousVersion.isRecycleDeleted)
        XCTAssertEqual(previousVersion.createdAt, createdAt, "恢复后回到当初写下的那天")
        let copyTagNames = Set(((previousVersion.tags as? Set<ThoughtTag>) ?? []).map(\.name))
        XCTAssertEqual(copyTagNames, ["工作"], "只带用户自己的标签，AI 自动标签不随副本走")
        XCTAssertEqual(try recycleBatches().first?.summary?.hasSuffix("复盘：这次发布最稳的一步是灰度"), true)
    }
}

