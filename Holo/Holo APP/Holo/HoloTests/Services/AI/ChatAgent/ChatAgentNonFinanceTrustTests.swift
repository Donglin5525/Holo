//
//  ChatAgentNonFinanceTrustTests.swift
//  HoloTests
//
//  HoloAI 非财务个人数据可信度统一改造永久回归测试（2026-12-27）：
//  覆盖全域出口守门、非财务历史去数字隔离、反假装落库中英文全长检测、
//  CrossModuleCorrelator 周期归一化、记忆信号防转述/质疑误捕、以及画像联动清理。
//

import XCTest
@testable import Holo

final class ChatAgentNonFinanceTrustTests: XCTestCase {

    // MARK: - 1. 全域非财务出口守门（撤权保护 / 日期-指标错绑 / 截断补注）

    func testHealthUnauthorizedCannotBeDisguisedAsNoSleepRecord() {
        let fact = ChatAgentDomainFactRecord(
            domain: "health",
            scopeLabel: "近 7 天",
            availability: .unauthorized,
            availabilityMessage: "Apple 健康读取权限当前未开启，请在系统设置中重新开启授权。",
            programCaption: "Apple 健康读取权限当前未开启，请在系统设置中重新开启授权。"
        )
        let verdict = ChatAgentDomainFactGuard.resolve(
            modelText: "我这边没有查到你的睡眠记录，今晚睡前可以顺手记一条。",
            facts: [fact],
            userInput: "我昨晚睡了多久？"
        )
        XCTAssertTrue(verdict.didIntervene)
        XCTAssertTrue(verdict.visibleText.contains("权限"))
        XCTAssertFalse(verdict.visibleText.contains("顺手记一条"))
    }

    func testSwappedSleepDateMetricBindingIsRejected() {
        let fact = ChatAgentDomainFactRecord(
            domain: "health",
            scopeLabel: "近 7 天",
            programCaption: "近 7 天查到 2 晚睡眠记录。",
            dayBindings: [
                .init(month: 12, day: 5, kind: .sleepHours, value: 8.2),
                .init(month: 12, day: 6, kind: .sleepHours, value: 5.1),
            ]
        )
        // 互换 12月5日 与 12月6日 的睡眠时长
        let wrongVerdict = ChatAgentDomainFactGuard.resolve(
            modelText: "12月5日只睡了 5.1 小时，12月6日睡了 8.2 小时。",
            facts: [fact],
            userInput: "具体每天睡了多久？"
        )
        XCTAssertTrue(wrongVerdict.didIntervene)
        XCTAssertEqual(wrongVerdict.droppedSentences.count, 1)
        XCTAssertEqual(wrongVerdict.visibleText, "近 7 天查到 2 晚睡眠记录。")

        // 正确绑定应放行
        let rightVerdict = ChatAgentDomainFactGuard.resolve(
            modelText: "12月5日睡了 8.2 小时，12月6日睡了 5.1 小时。",
            facts: [fact],
            userInput: "具体每天睡了多久？"
        )
        XCTAssertFalse(rightVerdict.didIntervene)
        XCTAssertTrue(rightVerdict.droppedSentences.isEmpty)
    }

    func testTruncatedListDisclosureIsAppendedWhenUserAsksForAll() {
        let fact = ChatAgentDomainFactRecord(
            domain: "tasks",
            scopeLabel: "全部时间",
            programCaption: "全部时间共 25 项任务。",
            totalCount: 25,
            returnedCount: 12,
            isTruncated: true
        )
        let verdict = ChatAgentDomainFactGuard.resolve(
            modelText: "一共 25 条未完成，其中待办-01 和待办-02 已逾期。",
            facts: [fact],
            userInput: "把我剩下没完成的任务全部列出来，一条都别漏。"
        )
        XCTAssertTrue(verdict.didIntervene)
        XCTAssertTrue(verdict.visibleText.contains("前 12 条"))
        XCTAssertTrue(verdict.visibleText.contains("共 25 条"))
    }

    // MARK: - 2. 历史非财务数据断言去数字隔离（根治 RM-04）

    func testNonFinancePersonalDataAnswerIsStrippedFromHistory() {
        let entries: [ChatAgentHistoryEntry] = [
            ChatAgentHistoryEntry(
                role: "user",
                content: "我这周睡眠怎么样？",
                intent: nil,
                hasExecutionBatch: false,
                hasExecutedBatch: false,
                hasAppliedWriteFlag: false
            ),
            ChatAgentHistoryEntry(
                role: "assistant",
                content: "你这周睡眠非常好，平均每晚睡了 9.2 小时，周一睡了 9.5 小时。",
                intent: AIIntent.query.rawValue,
                hasExecutionBatch: false,
                hasExecutedBatch: false,
                hasAppliedWriteFlag: false
            ),
            ChatAgentHistoryEntry(
                role: "user",
                content: "顺便聊聊天，最近天气真不错",
                intent: nil,
                hasExecutionBatch: false,
                hasExecutedBatch: false,
                hasAppliedWriteFlag: false
            ),
            ChatAgentHistoryEntry(
                role: "assistant",
                content: "是呀，天气晴朗的时候出去散散步很舒服。",
                intent: AIIntent.query.rawValue,
                hasExecutionBatch: false,
                hasExecutedBatch: false,
                hasAppliedWriteFlag: false
            ),
        ]
        let built = ChatViewModel.buildChatAgentHistoryMessages(from: entries)
        let joined = built.compactMap(\.content).joined(separator: "\n")
        XCTAssertFalse(joined.contains("9.2"))
        XCTAssertFalse(joined.contains("9.5"))
        XCTAssertTrue(joined.contains("天气晴朗"))
    }

    // MARK: - 3. 全域反假装落库守门（长文本 + 英文 + 否定不误杀）

    func testHallucinatedWriteClaimCoversLongTextAndEnglish() {
        let longChinese = "好的，我仔细核对了一下你今天的日程安排和全部待办事项，顺便帮你整理了优先级和截止顺序。为了让你明天不错过重要会议，我已经帮你把「季度复盘」标记完成了，并且也给你设好了明天下午 3 点的提醒，同时把「准备材料」移到了工作清单下，明天记得准时查看通知哦，有任何变动随时告诉我。"
        XCTAssertGreaterThan(longChinese.count, 120)
        XCTAssertTrue(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim(longChinese))

        XCTAssertTrue(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim("Done! I've marked your task as completed and set a reminder for 3 PM."))
        XCTAssertFalse(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim("我暂时没有找到这个任务，请问要新建一条吗？"))
        XCTAssertFalse(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim("I haven't updated it yet. Would you like me to proceed?"))
    }

    // MARK: - 4. CrossModuleCorrelator 习惯完成率周期归一化（根治 700% Bug）

    func testCrossModuleCorrelatorNormalizesPreviousHabitRate() {
        let habits = MemoryInsightHabitContext(
            activeHabitCount: 3,
            completedRecordCount: 18,
            previousPeriodCompletedRecordCount: 21, // 3 habits * 7 days = 100%
            streaks: [],
            averageCompletionRate: 85.714,
            topPerformingHabits: [],
            strugglingHabits: [],
            habitPerformanceSummaries: [],
            habitCategoryCompletionSummaries: []
        )
        let prevRate = CrossModuleCorrelator.normalizedPreviousHabitRate(habits: habits, currentRate: 85.714)
        XCTAssertLessThanOrEqual(prevRate, 100.0)
        XCTAssertEqual(prevRate, 100.0, accuracy: 0.5)
    }

    // MARK: - 5. MemorySignalDataAdapter 防转述/质疑误捕 & 纠错优先

    func testMemorySignalAdapterRejectsQuestionsAndThirdPartyQuotes() {
        XCTAssertEqual(
            MemorySignalDataAdapter.conversationStatementKind(for: "你记错了，我不喜欢加班"),
            .correction
        )
        XCTAssertNil(
            MemorySignalDataAdapter.conversationStatementKind(for: "你为什么认为我喜欢这个？我从来没说过")
        )
        XCTAssertNil(
            MemorySignalDataAdapter.conversationStatementKind(for: "朋友问我喜欢吃什么，我说随便")
        )
        XCTAssertTrue(
            MemorySignalDataAdapter.isQuotedOrThirdPartyOrPastStance("朋友说：我觉得最近失眠特别严重，我自己倒睡得很好")
        )
        XCTAssertTrue(
            MemorySignalDataAdapter.isQuotedOrThirdPartyOrPastStance("我以前觉得应该辞职，现在不想了")
        )
        XCTAssertFalse(
            MemorySignalDataAdapter.isQuotedOrThirdPartyOrPastStance("我认为每天早起半小时效率最高")
        )
    }

    // MARK: - 6. HoloAILifecycleInvalidator 画像联动匹配

    func testLifecycleInvalidatorMatchesPortraitEntriesOnMemoryForget() {
        let entry1 = PortraitEntry(
            key: "pref_coffee",
            dimension: .preference,
            confidence: .confirmed,
            statement: "用户喜欢每天早上喝冰美式咖啡",
            evidenceSummary: "多次记录早上喝冰美式",
            sourceDomains: ["thought"],
            usageHint: "饮食习惯",
            updatedAt: Date(),
            isUserConfirmed: true
        )
        let entry2 = PortraitEntry(
            key: "pref_running",
            dimension: .preference,
            confidence: .confirmed,
            statement: "用户习惯周末去公园夜跑",
            evidenceSummary: "跑步打卡",
            sourceDomains: ["habit"],
            usageHint: "运动",
            updatedAt: Date(),
            isUserConfirmed: true
        )
        var store = PortraitStore()
        store.entries = [entry1.key: entry1, entry2.key: entry2]

        let matched = HoloAILifecycleInvalidator.matchingPortraitKeys(
            in: store,
            summary: "喜欢每天早上喝冰美式咖啡",
            subjectKey: "pref_coffee"
        )
        XCTAssertEqual(matched, ["pref_coffee"])
    }

    // MARK: - 7. 第一轮对抗审查补防：无日期凭空数字白名单拦截 & 0 查库编造非财务数据纠偏

    func testFabricatedAggregateMetricWithoutDateIsRejectedByAllowedMetrics() {
        let fact = ChatAgentDomainFactRecord(
            domain: "habits",
            scopeLabel: "本月",
            programCaption: "本月喝水累计 32000 ml，日均 1600 ml。",
            allowedMetrics: [32000, 1600, 5, 86, 70]
        )
        // 无具体日期但编造了 58 升（58000 ml），应被 allowedMetrics 白名单拦截
        let badVerdict = ChatAgentDomainFactGuard.resolve(
            modelText: "你这个月一共喝了 58 升水，表现非常出色。",
            facts: [fact],
            userInput: "我这个月一共喝了多少水？"
        )
        XCTAssertTrue(badVerdict.didIntervene)
        XCTAssertEqual(badVerdict.droppedSentences.count, 1)
        XCTAssertEqual(badVerdict.visibleText, "本月喝水累计 32000 ml，日均 1600 ml。")

        // 正确数字 32 升（= 32000 ml）应放行
        let goodVerdict = ChatAgentDomainFactGuard.resolve(
            modelText: "你这个月一共喝了 32 升水，日均 1600 ml。",
            facts: [fact],
            userInput: "我这个月一共喝了多少水？"
        )
        XCTAssertFalse(goodVerdict.didIntervene)
    }

    func testZeroToolCallPersonalDataFabricationIsBlockedInRuntime() async throws {
        // 模型两轮都不调工具，直接编造用户睡眠数据 → 运行时先纠偏一次，仍不查库则拒绝放行
        final class AlwaysFabricateTransport: ChatAgentTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var calls = 0
            var callCount: Int { lock.withLock { calls } }
            func streamChatAgentRound(
                messages: [ChatAgentMessageDTO],
                tools: [ChatAgentToolDefinition],
                usageActionId: String,
                onTextDelta: @escaping @Sendable (String) async -> Void
            ) async throws -> ChatAgentRoundOutcome {
                lock.withLock { calls += 1 }
                return ChatAgentRoundOutcome(
                    textContent: "核对过了，你周一睡了 9.5 小时，周二睡了 9.0 小时，平均 9.2 小时。",
                    toolCalls: [],
                    finishReason: "stop"
                )
            }
        }
        final class EmptyDispatcher: ChatAgentToolDispatcher, @unchecked Sendable {
            func statusHint(for toolCall: ChatAgentToolCall) -> String { "" }
            func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput {
                ChatAgentToolExecutionOutput(modelResultJSON: "{}")
            }
        }
        let transport = AlwaysFabricateTransport()
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: EmptyDispatcher(), maxToolRounds: 3)
        let reply = try await runtime.runTurn(
            historyMessages: [],
            userInput: "你确定吗？再核对一下我这周每天睡了多久？",
            usageActionId: "redteam-zero-tool-sleep",
            onEvent: { _ in }
        )
        XCTAssertEqual(transport.callCount, 2, "0 查库编造非财务数据必须先触发 1 次纠偏重查")
        XCTAssertFalse(reply.contains("9.5"), "二次仍未查库时严禁放行编造的睡眠时长")
        XCTAssertFalse(reply.contains("9.2"))
        XCTAssertTrue(reply.contains("不能凭印象"))
    }

    // MARK: - 8. 深水盲区补防：健康洞察数字真实性校验

    func testHealthInsightVerifierRejectsFabricatedNumbersEvenWithValidEvidenceID() {
        let ev = HealthInsightEvidence(
            id: "ev-sleep-1",
            domain: .health,
            occurredAt: Date(),
            title: "近 7 天日均睡眠",
            detail: "近 7 天日均睡眠 7.4 小时",
            metricKey: "sleep_hours",
            metricValue: 7.4,
            unit: "小时"
        )
        let verifier = HealthInsightVerifier()

        // 挂了真实 evidenceId，但正文把 7.4 小时编成了 4.2 小时 → 必须拦截
        let fabricated = GeneratedHealthInsight(
            id: "ins-bad",
            kind: .core,
            domain: .health,
            title: "睡眠偏少",
            summary: "最近一周日均只睡了 4.2 小时，需要多注意作息。",
            suggestedAction: nil,
            confidence: 0.85,
            evidenceIds: ["ev-sleep-1"],
            caveat: nil
        )
        let badResult = verifier.verify(
            HealthInsightParsedInsights(coreInsight: fabricated, lifestyleLoops: []),
            evidence: [ev]
        )
        XCTAssertNil(badResult.coreInsight, "挂真实 evidenceId 但正文编造数字必须被 HealthInsightVerifier 拦截")

        // 正文数字与 evidence 一致 → 放行
        let truthful = GeneratedHealthInsight(
            id: "ins-good",
            kind: .core,
            domain: .health,
            title: "睡眠保持平稳",
            summary: "最近一周日均睡眠 7.4 小时，节律比较稳定。",
            suggestedAction: nil,
            confidence: 0.85,
            evidenceIds: ["ev-sleep-1"],
            caveat: nil
        )
        let goodResult = verifier.verify(
            HealthInsightParsedInsights(coreInsight: truthful, lifestyleLoops: []),
            evidence: [ev]
        )
        XCTAssertNotNil(goodResult.coreInsight)
    }

    // MARK: - 9. 2026-12-28 P0 永久回归：查写混合不跳过非财务出口核验 & 跨模块恢复信号不再算成 700%

    func testMixedWriteAndReadTurnStillEnforcesDomainFactGuard() async throws {
        // 同轮先执行一次写工具（打卡），再执行一次查健康（返回 12/5 睡 8.2h、12/6 睡 5.1h），
        // 模型正文把两天睡眠互换 → 即使 hasExecutedWriteTool == true 也必须被非财务出口守门拦截！
        final class MixedTurnTransport: ChatAgentTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var round = 0
            func streamChatAgentRound(
                messages: [ChatAgentMessageDTO],
                tools: [ChatAgentToolDefinition],
                usageActionId: String,
                onTextDelta: @escaping @Sendable (String) async -> Void
            ) async throws -> ChatAgentRoundOutcome {
                let current = lock.withLock { round += 1; return round }
                if current == 1 {
                    return ChatAgentRoundOutcome(
                        textContent: "",
                        toolCalls: [
                            ChatAgentToolCall(id: "c-write", name: ChatAgentToolName.manageLifeRecords.rawValue, arguments: "{\"action\":\"check_in\"}"),
                            ChatAgentToolCall(id: "c-read", name: ChatAgentToolName.queryLifeData.rawValue, arguments: "{\"domain\":\"health\"}"),
                        ],
                        finishReason: "tool_calls"
                    )
                }
                return ChatAgentRoundOutcome(
                    textContent: "已帮你完成打卡。另外查到 12月5日睡了 5.1 小时，12月6日睡了 8.2 小时。",
                    toolCalls: [],
                    finishReason: "stop"
                )
            }
        }
        final class MixedTurnDispatcher: ChatAgentToolDispatcher, @unchecked Sendable {
            func statusHint(for toolCall: ChatAgentToolCall) -> String { "" }
            func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput {
                if toolCall.function.name == ChatAgentToolName.manageLifeRecords.rawValue {
                    return ChatAgentToolExecutionOutput(modelResultJSON: "{\"status\":\"ok\"}", didApplyWrite: true)
                }
                let fact = ChatAgentDomainFactRecord(
                    domain: "health",
                    scopeLabel: "近 2 天",
                    programCaption: "12月5日睡眠 8.2 小时，12月6日睡眠 5.1 小时。",
                    allowedMetrics: [8.2, 5.1],
                    dayBindings: [
                        .init(month: 12, day: 5, kind: .sleepHours, value: 8.2),
                        .init(month: 12, day: 6, kind: .sleepHours, value: 5.1),
                    ]
                )
                return ChatAgentToolExecutionOutput(modelResultJSON: "{\"status\":\"ok\"}", domainFacts: fact)
            }
        }
        let runtime = ChatAgentRuntime(transport: MixedTurnTransport(), dispatcher: MixedTurnDispatcher(), maxToolRounds: 3)
        let reply = try await runtime.runTurn(
            historyMessages: [],
            userInput: "帮我打卡顺便看看这两天睡了多久",
            usageActionId: "p0-mixed-write-read",
            onEvent: { _ in }
        )
        XCTAssertFalse(reply.contains("12月5日睡了 5.1 小时"), "查写混合轮次绝不可跳过非财务出口核验")
        XCTAssertTrue(reply.contains("8.2"), "拦截错绑句后应附上经核验的程序陈述")
    }

    /// 2026-12-29 P0-4 同源千分位回归：12月5日走了 8,500 步、12月6日走了 3,200 步，
    /// 英文千分位逗号绝不能被当作小句分隔符切碎；正确归属放行，交换日期必须拦截。
    func testDomainFactGuardPreservesThousandsCommaAndCatchesSwappedSteps() {
        let fact = ChatAgentDomainFactRecord(
            domain: "health",
            scopeLabel: "近 2 天",
            programCaption: "12月5日步数 8,500 步，12月6日步数 3,200 步。",
            allowedMetrics: [8500, 3200],
            dayBindings: [
                .init(month: 12, day: 5, kind: .steps, value: 8500),
                .init(month: 12, day: 6, kind: .steps, value: 3200),
            ]
        )
        let good = ChatAgentDomainFactGuard.resolve(
            modelText: "12月5日走了 8,500 步，12月6日走了 3,200 步。",
            facts: [fact],
            userInput: "这两天走了多少步"
        )
        XCTAssertFalse(good.didIntervene, "带千分位逗号的正确步数不应误杀：\(good.droppedSentences)")

        let swapped = ChatAgentDomainFactGuard.resolve(
            modelText: "12月5日走了 3,200 步，12月6日走了 8,500 步。",
            facts: [fact],
            userInput: "这两天走了多少步"
        )
        XCTAssertTrue(swapped.didIntervene, "交换日期的千分位步数必须拦截")
        XCTAssertFalse(swapped.visibleText.contains("12月5日走了 3,200 步"))
    }

    /// 2027-01-01 P0-8 回归：反假落库守门不得因前半句出现「没有/未」就整句跳过后半句肯定落库宣称
    func testHallucinatedWriteClaimCatchesMixedNegationSentences() {
        let bypass1 = "虽然没有查到你之前的记录，但我已经帮你把 38.5 元记入账本了。"
        XCTAssertTrue(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim(bypass1), "混合否定句中的肯定落库宣称必须拦截")

        let bypass2 = "此前未发现同类消费，现已帮你记好 55 元。"
        XCTAssertTrue(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim(bypass2), "前半句含未不得豁免后半句已帮你记好")

        let legitNeg = "我没有帮你记入账本，请先确认金额。"
        XCTAssertFalse(ChatAgentDomainFactGuard.looksLikeHallucinatedWriteClaim(legitNeg), "真正的局部否定句不应误杀")
    }

    /// 2027-01-01 P0-7 回归：删除/修改原始记录后，HoloAILifecycleInvalidator 必须同步清理 PortraitStore 关联画像并标记历史报告过时
    func testLifecycleInvalidatorClearsPortraitBySourceIDAndMarksInsightsStale() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("holo-p07-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let oldReportTime = Date(timeIntervalSinceNow: -3600)
        var store = PortraitStore()
        store.entries["luxury_bag_pref"] = PortraitEntry(
            key: "luxury_bag_pref",
            dimension: .crossDomainInsight,
            confidence: .inferred,
            statement: "偏好购买高端轻奢包",
            evidenceSummary: "来自消费记录",
            sourceDomains: ["finance"],
            usageHint: "预算参考",
            updatedAt: oldReportTime,
            isUserConfirmed: false,
            sourceIDs: ["TX_DELETED_5800"]
        )
        store.entries["unrelated_coffee"] = PortraitEntry(
            key: "unrelated_coffee",
            dimension: .crossDomainInsight,
            confidence: .confirmed,
            statement: "平时习惯喝美式咖啡",
            evidenceSummary: "多日高频消费",
            sourceDomains: ["finance"],
            usageHint: "日常",
            updatedAt: oldReportTime,
            isUserConfirmed: true,
            sourceIDs: ["TX_COFFEE_001"]
        )
        try store.save(to: tmpDir)

        let mutationTime = Date()
        HoloAILifecycleInvalidator.onSourceDeletedOrExcluded(
            sourceID: "TX_DELETED_5800",
            storageDirectory: tmpDir,
            now: mutationTime
        )

        let reloaded = PortraitStore.load(directory: tmpDir)
        XCTAssertNil(reloaded.entries["luxury_bag_pref"], "关联已删原单的动态画像必须立即清除")
        XCTAssertNotNil(reloaded.entries["unrelated_coffee"], "无关画像必须完好保留")
        XCTAssertTrue(HoloAILifecycleInvalidator.isInsightStale(generatedAt: oldReportTime), "变更前生成的旧周月报必须标为过时")
        XCTAssertFalse(HoloAILifecycleInvalidator.isInsightStale(generatedAt: mutationTime.addingTimeInterval(60)), "变更后生成的新报告不应标为过时")
    }
}
