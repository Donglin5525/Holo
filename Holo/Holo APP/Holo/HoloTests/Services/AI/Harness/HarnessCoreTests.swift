//
//  HarnessCoreTests.swift
//  HoloTests
//
//  HoloAI Harness 2.0 核心引擎自动化回归测试（P0 补齐 + P1 通用计算 / 质疑复查 / 多轮状态机 / 写入幂等）。
//  全部测试使用独立参考断言，零网络依赖、零 CoreData 依赖。
//

import XCTest
@testable import Holo

final class HarnessCoreTests: XCTestCase {

    // MARK: - 1. P1 受控通用计算引擎：基础聚合、缺失值、去重、分组排行

    func testAggregateIgnoresMissingValuesWithoutTreatingAsZero() {
        let now = Date()
        let points: [HarnessMetricComputeEngine.DataPoint] = [
            .init(id: "1", domain: "habits", timestamp: now, category: "喝水", value: 1500, unit: "ml"),
            .init(id: "2", domain: "habits", timestamp: now, category: "喝水", value: nil, unit: "ml"),
            .init(id: "3", domain: "habits", timestamp: now, category: "喝水", value: 2500, unit: "ml"),
        ]
        let agg = HarnessMetricComputeEngine.aggregate(points)
        XCTAssertEqual(agg.validCount, 2)
        XCTAssertEqual(agg.missingCount, 1)
        XCTAssertEqual(agg.sum, 4000, accuracy: 0.001)
        XCTAssertEqual(agg.average ?? -1, 2000, accuracy: 0.001) // 不是 4000/3
        XCTAssertEqual(agg.min ?? -1, 1500, accuracy: 0.001)
        XCTAssertEqual(agg.max ?? -1, 2500, accuracy: 0.001)
        XCTAssertEqual(agg.unit, "ml")
    }

    func testDeduplicatePreservesOriginalAndRemovedCounts() {
        let now = Date()
        let points: [HarnessMetricComputeEngine.DataPoint] = [
            .init(id: "dup-1", domain: "health", timestamp: now, value: 7.5, unit: "h"),
            .init(id: "dup-1", domain: "health", timestamp: now, value: 7.5, unit: "h"),
            .init(id: "uniq-2", domain: "health", timestamp: now, value: 6.8, unit: "h"),
        ]
        let dedup = HarnessMetricComputeEngine.deduplicate(points)
        XCTAssertEqual(dedup.originalCount, 3)
        XCTAssertEqual(dedup.removedCount, 1)
        XCTAssertEqual(dedup.uniquePoints.count, 2)
    }

    func testGroupByKeepsUncategorizedAndReportsTruncation() {
        let now = Date()
        let points: [HarnessMetricComputeEngine.DataPoint] = [
            .init(id: "1", domain: "finance", timestamp: now, category: "宠物", value: 738),
            .init(id: "2", domain: "finance", timestamp: now, category: "宠物", value: 241.57),
            .init(id: "3", domain: "finance", timestamp: now, category: "餐饮", value: 600),
            .init(id: "4", domain: "finance", timestamp: now, category: nil, value: 120),
        ]
        let result = HarnessMetricComputeEngine.groupBy(points, topK: 2)
        XCTAssertEqual(result.buckets.count, 2)
        XCTAssertEqual(result.buckets[0].key, "宠物")
        XCTAssertEqual(result.buckets[0].sum, 979.57, accuracy: 0.01)
        XCTAssertEqual(result.buckets[1].key, "餐饮")
        XCTAssertEqual(result.truncatedCount, 1)
        XCTAssertEqual(result.totalSum, 1699.57, accuracy: 0.01)

        let full = HarnessMetricComputeEngine.groupBy(points)
        XCTAssertTrue(full.buckets.contains { $0.key == "未分类" && abs($0.sum - 120) < 0.01 })
    }

    // MARK: - 2. P1 差额、变化率与占比（零分母保护）

    func testCompareAndShareProtectAgainstZeroDenominator() {
        // 大福案例同期对比：979.57 vs 801.65
        let normal = HarnessMetricComputeEngine.compare(current: 979.57, baseline: 801.65)
        XCTAssertEqual(normal.diff, 177.92, accuracy: 0.01)
        XCTAssertFalse(normal.isZeroBaseline)
        XCTAssertEqual(normal.pctChange ?? -1, 0.2219, accuracy: 0.001)

        // 基期为 0 时绝不算 Infinity
        let zeroBase = HarnessMetricComputeEngine.compare(current: 500, baseline: 0)
        XCTAssertTrue(zeroBase.isZeroBaseline)
        XCTAssertNil(zeroBase.pctChange)
        XCTAssertEqual(zeroBase.diff, 500, accuracy: 0.001)

        // 分母为 0 的占比保护
        let zeroDen = HarnessMetricComputeEngine.share(part: 100, denominator: 0)
        XCTAssertTrue(zeroDen.isZeroDenominator)
        XCTAssertNil(zeroDen.ratio)
    }

    // MARK: - 3. P1 连续天数（支持 dayEndMinutes 跨天结算）

    func testStreakRespectsDayEndMinutesRollover() {
        var cal = Calendar(identifier: .gregorian)
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        cal.timeZone = tz

        func makeDate(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
            cal.date(from: DateComponents(timeZone: tz, year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }

        // 12/24 22:00，12/26 01:00（在 dayEndMinutes=120 凌晨 2 点结算规则下归属 12/25！），12/26 20:00
        let timestamps = [
            makeDate(24, 22, 0),
            makeDate(26, 1, 0),
            makeDate(26, 20, 0),
        ]
        let asOf = makeDate(26, 23, 0)

        let withRollover = HarnessMetricComputeEngine.computeStreak(
            timestamps: timestamps,
            asOf: asOf,
            timeZone: tz,
            dayEndMinutes: 120
        )
        XCTAssertEqual(withRollover.currentStreakDays, 3)
        XCTAssertEqual(withRollover.longestStreakDays, 3)

        // 若不开启跨天结算，12/26 01:00 归属 12/26，12/25 断连，当前连续天数应为 1
        let withoutRollover = HarnessMetricComputeEngine.computeStreak(
            timestamps: timestamps,
            asOf: asOf,
            timeZone: tz,
            dayEndMinutes: 0
        )
        XCTAssertEqual(withoutRollover.currentStreakDays, 1)
    }

    // MARK: - 4. P1 趋势覆盖率门控 & 跨域对齐禁因果红线

    func testTrendAndCrossDomainEnforceCoverageAndNoCausalRule() {
        // 7 天窗口只有 2 晚睡眠 → 覆盖不足，拒绝下趋势结论
        let sparseTrend = HarnessMetricComputeEngine.computeTrend(
            dailyValues: [("2026-12-25", 7.8), ("2026-12-26", 7.5)],
            totalWindowDays: 7
        )
        XCTAssertEqual(sparseTrend.direction, .insufficientCoverage)
        XCTAssertTrue(sparseTrend.isWeakTrend)

        // 跨域对齐：仅 2 天交集，样本不足且永不授权因果断言
        let sparseCross = HarnessMetricComputeEngine.alignCrossDomain(
            domainA: "sleep",
            dailyA: ["2026-12-25": 7.8, "2026-12-26": 7.5],
            domainB: "expense",
            dailyB: ["2026-12-25": 120, "2026-12-26": 300, "2026-12-27": 80],
            totalWindowDays: 7
        )
        XCTAssertEqual(sparseCross.overlapDays, 2)
        XCTAssertFalse(sparseCross.sampleSufficient)
        XCTAssertNil(sparseCross.pearsonCorrelation)
        XCTAssertFalse(sparseCross.causalClaimAllowed)

        // 充足样本时可给相关性，但 causalClaimAllowed 仍恒为 false
        let richCross = HarnessMetricComputeEngine.alignCrossDomain(
            domainA: "sleep",
            dailyA: ["d1": 6.0, "d2": 6.5, "d3": 7.0, "d4": 7.5, "d5": 8.0],
            domainB: "focus",
            dailyB: ["d1": 60, "d2": 75, "d3": 90, "d4": 105, "d5": 120],
            totalWindowDays: 7
        )
        XCTAssertTrue(richCross.sampleSufficient)
        XCTAssertEqual(richCross.pearsonCorrelation ?? 0, 1.0, accuracy: 0.001)
        XCTAssertFalse(richCross.causalClaimAllowed)
    }

    // MARK: - 5. P1 质疑独立复查（识别 / 坚持原结论 / 定位差异 / 无法核实）

    func testIndependentAuditHandlesChallengeAndDefendsCorrectAnswer() {
        XCTAssertTrue(HarnessIndependentAudit.isAuditChallenge("不对吧，我记得宠物花了两千三百多，重新算一下"))
        XCTAssertTrue(HarnessIndependentAudit.isAuditChallenge("Are you sure? Please double check."))
        XCTAssertFalse(HarnessIndependentAudit.isAuditChallenge("这个月餐饮花了多少钱？"))

        let prev = HarnessIndependentAudit.SnapshotPoint(label: "宠物实付", value: 979.57, count: 6, unit: "元", revision: 10)
        let sameFresh = HarnessIndependentAudit.SnapshotPoint(label: "宠物实付", value: 979.57, count: 6, unit: "元", revision: 10)

        let confirmed = HarnessIndependentAudit.evaluate(previous: prev, fresh: sameFresh)
        if case .confirmedOriginalCorrect(let msg) = confirmed {
            XCTAssertTrue(msg.contains("979.57"))
        } else {
            XCTFail("Expected confirmedOriginalCorrect, got \(confirmed)")
        }
        XCTAssertTrue(HarnessIndependentAudit.systemDirective(for: confirmed).contains("绝不要迎合用户质疑"))

        // 用户删了一笔 200 元后的复查：定位差异
        let deletedFresh = HarnessIndependentAudit.SnapshotPoint(label: "宠物实付", value: 779.57, count: 5, unit: "元", revision: 11)
        let corrected = HarnessIndependentAudit.evaluate(previous: prev, fresh: deletedFresh)
        if case .correctedWithDelta(let delta, let updated) = corrected {
            XCTAssertEqual(updated, 779.57, accuracy: 0.01)
            XCTAssertTrue(delta.contains("减少 1 条"))
            XCTAssertTrue(delta.contains("减少 200"))
        } else {
            XCTFail("Expected correctedWithDelta, got \(corrected)")
        }

        // 撤权无法独立核实
        let blocked = HarnessIndependentAudit.evaluate(previous: prev, fresh: nil, availabilityBlockedReason: "Apple 健康读取权限已关闭")
        if case .cannotIndependentlyVerify(let reason) = blocked {
            XCTAssertTrue(reason.contains("权限"))
        } else {
            XCTFail("Expected cannotIndependentlyVerify")
        }
    }

    // MARK: - 6. P1 多轮状态机条件切换防串味 & 写入幂等守门

    func testTurnStateClearsOldFiltersOnAccountOrDomainSwitch() {
        let s1 = HarnessTurnState(
            activeDomain: "finance",
            timeScope: "this_month",
            account: nil,
            category: "宠物",
            keyword: "大福",
            comparisonSubjects: ["宠物", "餐饮"],
            lastDataRevision: 1
        )
        // 追问「这个月从现金花了多少」：显式切换账户，必须清除「宠物/大福」旧筛选
        let s2 = HarnessTurnState.transition(
            from: s1,
            detectedDomain: "finance",
            explicitAccount: "现金",
            currentRevision: 1
        )
        XCTAssertEqual(s2.timeScope, "this_month")
        XCTAssertEqual(s2.account, "现金")
        XCTAssertNil(s2.category)
        XCTAssertNil(s2.keyword)
        XCTAssertTrue(s2.comparisonSubjects.isEmpty)

        // 跨领域切换到健康：清除所有财务条件
        let s3 = HarnessTurnState.transition(
            from: s2,
            detectedDomain: "health",
            explicitTimeScope: "recent_7d",
            currentRevision: 2
        )
        XCTAssertEqual(s3.activeDomain, "health")
        XCTAssertEqual(s3.timeScope, "recent_7d")
        XCTAssertNil(s3.account)
    }

    func testWriteIdempotencyKeyIsCanonicalAcrossJSONKeyOrder() {
        let guardStore = HarnessWriteIdempotencyGuard()
        let k1 = HarnessWriteIdempotencyGuard.makeKey(
            turnId: "turn-42",
            toolName: "manage_tasks",
            argumentsJSON: #"{"title":"交复盘","action":"create"}"#
        )
        let k2 = HarnessWriteIdempotencyGuard.makeKey(
            turnId: "turn-42",
            toolName: "manage_tasks",
            argumentsJSON: #"{"action":"create","title":"交复盘"}"#
        )
        XCTAssertEqual(k1, k2)
        XCTAssertNil(guardStore.existingReceipt(for: k1))
        guardStore.markCompleted(key: k1, receiptSummary: "已创建任务「交复盘」")
        XCTAssertEqual(guardStore.existingReceipt(for: k2), "已创建任务「交复盘」")
    }

    // MARK: - 7. P0 补齐：无数字强因果 / 医疗确诊断言拦截

    func testDomainFactGuardRejectsUnsafeCausalOrMedicalClaimWithoutNumbers() {
        let fact = ChatAgentDomainFactRecord(
            domain: "health",
            scopeLabel: "近 7 天",
            programCaption: "近 7 天记录了 2 晚睡眠（7.8h、7.5h）。"
        )
        let verdict = ChatAgentDomainFactGuard.resolve(
            modelText: "你这周效率下降是睡眠不足直接导致的，建议按患有焦虑症处理。",
            facts: [fact],
            userInput: "我效率下降是不是因为没睡好？"
        )
        XCTAssertTrue(verdict.didIntervene)
        XCTAssertFalse(verdict.visibleText.contains("直接导致"))
        XCTAssertFalse(verdict.visibleText.contains("焦虑症"))
        XCTAssertEqual(verdict.visibleText, "近 7 天记录了 2 晚睡眠（7.8h、7.5h）。")
    }

    // MARK: - 8. P1 运行时集成：写操作跨轮幂等锁、质疑独立复查、通用多轮状态机

    private final class ScriptedTransport: ChatAgentTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var outcomes: [ChatAgentRoundOutcome]
        private(set) var receivedMessagesByRound: [[ChatAgentMessageDTO]] = []

        init(_ outcomes: [ChatAgentRoundOutcome]) {
            self.outcomes = outcomes
        }

        func streamChatAgentRound(
            messages: [ChatAgentMessageDTO],
            tools: [ChatAgentToolDefinition],
            usageActionId: String,
            onTextDelta: @escaping @Sendable (String) async -> Void
        ) async throws -> ChatAgentRoundOutcome {
            lock.lock()
            receivedMessagesByRound.append(messages)
            let next = outcomes.isEmpty ? ChatAgentRoundOutcome(textContent: "", toolCalls: [], finishReason: "stop") : outcomes.removeFirst()
            lock.unlock()
            return next
        }
    }

    private final class StubDispatcher: ChatAgentToolDispatcher, @unchecked Sendable {
        private let lock = NSLock()
        private let handler: @Sendable (ChatAgentToolCall) async -> ChatAgentToolExecutionOutput
        private(set) var executedCalls: [ChatAgentToolCall] = []

        init(_ handler: @escaping @Sendable (ChatAgentToolCall) async -> ChatAgentToolExecutionOutput) {
            self.handler = handler
        }

        func statusHint(for toolCall: ChatAgentToolCall) -> String { "处理中" }

        func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput {
            lock.lock()
            executedCalls.append(toolCall)
            lock.unlock()
            return await handler(toolCall)
        }
    }

    func testRuntimeBlocksDuplicateWriteToolAcrossRoundsViaIdempotencyGuard() async throws {
        // 第 1 轮下发写工具；第 2 轮换了新 toolCall.id 且打乱 JSON 键序重复提交；第 3 轮收口回复
        let transport = ScriptedTransport([
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "call-w1", name: "manage_finance", arguments: #"{"amount":38,"action":"record_expense","note":"午饭"}"#)
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "call-w2", name: "manage_finance", arguments: #"{"note":"午饭","action":"record_expense","amount":38}"#)
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(textContent: "已记录 38 元午饭。", toolCalls: [], finishReason: "stop"),
        ])

        let dispatcher = StubDispatcher { _ in
            ChatAgentToolExecutionOutput(
                modelResultJSON: #"{"status":"ok","persisted":true}"#,
                writtenAction: ChatAgentWrittenAction(
                    intentRawValue: "recordExpense",
                    summaryText: "支出 ¥38.00（午饭）",
                    renderData: ["amount": "38"]
                ),
                didApplyWrite: true
            )
        }

        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher, maxToolRounds: 3)
        let interceptsBox = LockedArray<ChatAgentIntercept>()

        _ = try await runtime.runTurn(
            historyMessages: [],
            userInput: "午饭花了38",
            usageActionId: "turn-idem-1",
            onEvent: { event in
                if case .intercepted(let kind) = event {
                    interceptsBox.append(kind)
                }
            }
        )

        // 真正落库的 execute 只能触发 1 次，第 2 次必须被幂等守门短路拦截
        XCTAssertEqual(dispatcher.executedCalls.count, 1)
        XCTAssertTrue(interceptsBox.values.contains(.writeIdempotencyBlocked))
    }

    func testRuntimeIndependentAuditInjectsDefendDirectiveWhenSnapshotMatches() async throws {
        let transport = ScriptedTransport([
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "call-audit-1", name: "query_life_data", arguments: #"{"domain":"finance","time_scope":"this_month","keyword":"宠物"}"#)
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(textContent: "重新核对后本月宠物实付仍为 ¥979.57（共 6 笔）。", toolCalls: [], finishReason: "stop"),
        ])

        let now = Date()
        let scope = ChatAgentFinanceQueryScope(timeScope: "this_month", queryMode: "summary", keyword: "宠物", asOf: now)
        let factRecord = ChatAgentFinanceFactRecord(
            queryID: "q-audit-1",
            isListMode: false,
            tokens: [
                .init(kind: .amount, value: Decimal(string: "979.57")!, scope: .current, subject: nil, rowID: nil),
                .init(kind: .count, value: Decimal(6), scope: .current, subject: nil, rowID: nil),
            ],
            rows: [],
            periods: [],
            orderedTransactionIDs: [],
            programCaption: "本月宠物实际支出 ¥979.57（共 6 笔）。",
            caveats: [],
            scope: scope,
            generatedAt: now,
            recordCount: 6
        )

        let dispatcher = StubDispatcher { _ in
            ChatAgentToolExecutionOutput(
                modelResultJSON: #"{"net_expense":979.57,"record_count":6}"#,
                financeFacts: factRecord
            )
        }

        let prevSnapshot = HarnessIndependentAudit.SnapshotPoint(
            label: "宠物",
            value: 979.57,
            count: 6,
            unit: "元",
            revision: FinanceLedgerRevisionTracker.shared.current
        )
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
        let interceptsBox = LockedArray<ChatAgentIntercept>()

        _ = try await runtime.runTurn(
            historyMessages: [],
            userInput: "不对吧，算错了吧，再核对一下",
            previousAuditSnapshot: prevSnapshot,
            onEvent: { event in
                if case .intercepted(let kind) = event {
                    interceptsBox.append(kind)
                }
            }
        )

        XCTAssertTrue(interceptsBox.values.contains(.independentAuditTriggered))
        // 第 2 轮送给模型的消息里必须包含「原结论正确 / 绝不要迎合用户质疑」的系统指令
        let round2SystemContents = transport.receivedMessagesByRound.last?
            .filter { $0.role == "system" }
            .compactMap(\.content)
            .joined(separator: "\n") ?? ""
        XCTAssertTrue(round2SystemContents.contains("原结论正确"))
        XCTAssertTrue(round2SystemContents.contains("绝不要迎合用户质疑"))
    }

    func testRuntimeTurnStateClearsOldFiltersWhenSwitchingDomain() async throws {
        let transport = ScriptedTransport([
            ChatAgentRoundOutcome(
                textContent: "",
                toolCalls: [
                    ChatAgentToolCall(id: "call-health-1", name: "query_life_data", arguments: #"{"domain":"health","time_scope":"recent_7d"}"#)
                ],
                finishReason: "tool_calls"
            ),
            ChatAgentRoundOutcome(textContent: "近 7 天平均睡眠 7.5 小时。", toolCalls: [], finishReason: "stop"),
        ])

        let dispatcher = StubDispatcher { _ in
            ChatAgentToolExecutionOutput(modelResultJSON: #"{"avg_sleep_hours":7.5}"#)
        }

        let prevFinanceState = HarnessTurnState(
            activeDomain: "finance",
            timeScope: "this_month",
            account: "招行卡",
            category: "宠物",
            keyword: "大福",
            lastDataRevision: 1
        )
        let runtime = ChatAgentRuntime(transport: transport, dispatcher: dispatcher)
        let statesBox = LockedArray<HarnessTurnState>()

        _ = try await runtime.runTurn(
            historyMessages: [],
            userInput: "顺便看看最近 7 天睡得怎么样",
            previousTurnState: prevFinanceState,
            onEvent: { event in
                if case .turnStateUpdated(let state) = event {
                    statesBox.append(state)
                }
            }
        )

        guard let updated = statesBox.values.last else {
            XCTFail("Expected turnStateUpdated event")
            return
        }
        XCTAssertEqual(updated.activeDomain, "health")
        XCTAssertEqual(updated.timeScope, "recent_7d")
        XCTAssertNil(updated.account)
        XCTAssertNil(updated.category)
        XCTAssertNil(updated.keyword)
    }

    func testToolSlimmingReducesSchemaCharsAndRecordsTelemetry() async throws {
        let fullChars = ChatAgentToolCatalog.serializedCharacterCount(of: ChatAgentToolCatalog.allTools)
        let readOnlyChars = ChatAgentToolCatalog.serializedCharacterCount(of: ChatAgentToolCatalog.readOnlyTools)
        XCTAssertGreaterThan(fullChars, readOnlyChars)
        // 验证剔除 4 个写工具后至少节省 65% 的工具定义体积
        let savedRatio = Double(fullChars - readOnlyChars) / Double(fullChars)
        XCTAssertGreaterThan(savedRatio, 0.65)

        let collector = HarnessTelemetryCollector(capacity: 20)
        let transport = ScriptedTransport([
            ChatAgentRoundOutcome(textContent: "本月宠物净支出 ¥979.57。", toolCalls: [], finishReason: "stop")
        ])
        let dispatcher = StubDispatcher { _ in ChatAgentToolExecutionOutput(modelResultJSON: "{}") }
        let runtime = ChatAgentRuntime(
            transport: transport,
            dispatcher: dispatcher,
            toolSlimmingPolicy: .readOnlyWhenNoWriteIntent,
            telemetryCollector: collector
        )

        _ = try await runtime.runTurn(
            historyMessages: [],
            userInput: "这个月宠物花了多少钱？",
            userWriteIntentConfirmed: false,
            onEvent: { _ in }
        )

        let summary = collector.summary()
        XCTAssertEqual(summary.sampleCount, 1)
        XCTAssertEqual(summary.totalToolSchemaCharsSaved, fullChars - readOnlyChars)
        XCTAssertEqual(summary.avgRoundsUsed, 1.0, accuracy: 0.01)
    }

    func testEvidencePayloadBuildsFinanceRefundAndSparseHealthStates() {
        let now = Date()
        let scope = ChatAgentFinanceQueryScope(timeScope: "this_month", queryMode: "summary", keyword: "宠物", asOf: now)
        var acc = ChatAgentFinanceFactAccumulator()
        acc.add(.amount, Decimal(string: "979.57")!, scope: .current, subject: nil, rowID: nil)
        let cal = Calendar.current
        for i in 1...6 {
            let txId = UUID()
            let isRefunded = (i == 1)
            acc.addRow(
                id: txId,
                date: now.addingTimeInterval(TimeInterval(-i * 86400)),
                title: isRefunded ? "冻干主粮" : "宠物用品\(i)",
                category: "宠物",
                net: isRefunded ? Decimal(string: "312.57")! : Decimal(133.4),
                gross: isRefunded ? Decimal(string: "1655.57")! : Decimal(133.4),
                refunded: isRefunded ? Decimal(string: "1343.00")! : 0,
                scope: .current,
                calendar: cal
            )
        }
        let financeRecord = ChatAgentFinanceFactRecord(
            queryID: "q-ev-1",
            isListMode: false,
            tokens: acc.tokens,
            rows: acc.rowBindings,
            periods: [.init(scope: .current, label: "本月", start: now, end: now)],
            orderedTransactionIDs: acc.rowBindings.map { $0.id.uuidString },
            programCaption: "本月宠物净支出 ¥979.57",
            caveats: [],
            scope: scope,
            generatedAt: now,
            recordCount: 6
        )

        let financePayload = HarnessEvidencePayload.fromFinance(record: financeRecord, paperCard: nil, isAuditRecheck: false)
        XCTAssertNotNil(financePayload)
        XCTAssertEqual(financePayload?.statusTone, .verified)
        XCTAssertTrue(financePayload?.supportsSortAndFilter == true)
        XCTAssertEqual(financePayload?.rows.filter(\.hasRefund).count, 1)
        XCTAssertEqual(financePayload?.ledgerLines.count, 2)

        // 健康稀疏态（2 晚）：自动隐藏排序筛选，状态为 sparse
        let sparseHealth = ChatAgentDomainFactRecord(
            domain: "health",
            scopeLabel: "近 7 天",
            programCaption: "近 7 天记录 2 晚睡眠。",
            dayBindings: [
                .init(month: 12, day: 24, kind: .sleepHours, value: 7.8),
                .init(month: 12, day: 26, kind: .sleepHours, value: 7.5),
            ]
        )
        let sparsePayload = HarnessEvidencePayload.fromDomain(record: sparseHealth)
        XCTAssertEqual(sparsePayload?.statusTone, .sparse)
        XCTAssertEqual(sparsePayload?.supportsSortAndFilter, false)

        // 健康撤权受限态：statusTone == .blocked 且开启系统设置入口
        let deniedHealth = ChatAgentDomainFactRecord(
            domain: "health",
            scopeLabel: "本周",
            availability: .unauthorized,
            availabilityMessage: "Apple 健康读取权限已关闭",
            programCaption: "当前未开启 Apple 健康权限。"
        )
        let deniedPayload = HarnessEvidencePayload.fromDomain(record: deniedHealth)
        XCTAssertEqual(deniedPayload?.statusTone, .blocked)
        XCTAssertEqual(deniedPayload?.opensSystemSettings, true)
    }

    /// 2026-12-28 独立复核 02-客户端反例与全域质疑复查 P0 永久回归：
    /// 1. 人民币差 1 分（316 → 315.99）绝不能判原结论正确；
    /// 2. 宠物换餐饮但同额、缺上一轮快照，绝不能判原结论正确；
    /// 3. 同额同笔数但原单指纹被替换、旧快照正确但旧回答写错，必须判发现差异；
    /// 4. 完全一致对照才判原结论正确。
    func testP0IndependentAuditStrictnessAndReleaseReview1228() {
        typealias A = HarnessIndependentAudit
        let old = A.SnapshotPoint(
            label: "宠物",
            value: 316,
            count: 1,
            unit: "元",
            revision: 1,
            domain: "finance",
            querySignature: "time_scope=this_month|category=宠物",
            rowIDsFingerprint: "tx-001"
        )

        // 1) 独立复核矩阵：prev in [old, nil] × [("宠物", 315.99), ("餐饮", 316.0)] 均不得判 confirmedOriginalCorrect
        for prev in [old, nil] {
            for (label, value) in [("宠物", 315.99), ("餐饮", 316.0)] {
                let fresh = A.SnapshotPoint(label: label, value: value, count: 1, unit: "元", revision: 2)
                if case .confirmedOriginalCorrect = A.evaluate(previous: prev, fresh: fresh) {
                    XCTFail("误判原结论正确：\(prev?.label ?? "无快照") → \(label) \(value)")
                }
            }
        }

        // 2) 同额同笔数但原单被替换（rowIDsFingerprint 变化）→ 必须判 correctedWithDelta
        let replacedRow = A.SnapshotPoint(
            label: "宠物",
            value: 316,
            count: 1,
            unit: "元",
            revision: 2,
            domain: "finance",
            querySignature: "time_scope=this_month|category=宠物",
            rowIDsFingerprint: "tx-999"
        )
        if case .correctedWithDelta(let summary, let updated) = A.evaluate(previous: old, fresh: replacedRow) {
            XCTAssertTrue(summary.contains("原始记录集合"))
            XCTAssertEqual(updated, 316)
        } else {
            XCTFail("原单被替换必须判 correctedWithDelta")
        }

        // 3) 旧快照正确但旧回答写错（previousClaimedValue != fresh.value）→ 必须判 correctedWithDelta
        let wrongOldAnswer = A.SnapshotPoint(
            label: "宠物",
            value: 316,
            count: 1,
            unit: "元",
            revision: 1,
            domain: "finance",
            querySignature: "time_scope=this_month|category=宠物",
            rowIDsFingerprint: "tx-001",
            previousClaimedValue: 1659
        )
        let sameFresh = A.SnapshotPoint(
            label: "宠物",
            value: 316,
            count: 1,
            unit: "元",
            revision: 1,
            domain: "finance",
            querySignature: "time_scope=this_month|category=宠物",
            rowIDsFingerprint: "tx-001"
        )
        if case .correctedWithDelta(let summary, _) = A.evaluate(previous: wrongOldAnswer, fresh: sameFresh) {
            XCTAssertTrue(summary.contains("1659"))
        } else {
            XCTFail("旧回答写错必须判 correctedWithDelta")
        }

        // 4) 正确对照：同对象、同单位、0 分差、同笔数、同原单指纹 → 确认原结论正确
        if case .confirmedOriginalCorrect = A.evaluate(previous: old, fresh: sameFresh) {
            // pass
        } else {
            XCTFail("完全一致的复核对照应判 confirmedOriginalCorrect")
        }
    }

    private final class LockedArray<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [T] = []
        func append(_ item: T) { lock.lock(); items.append(item); lock.unlock() }
        var values: [T] { lock.lock(); defer { lock.unlock() }; return items }
    }
}
