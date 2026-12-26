import XCTest
@testable import Holo

final class MemoryInsightResponseParserTests: XCTestCase {
    func testEmptyResponseIsClassifiedSeparately() {
        assertFailure(
            MemoryInsightResponseParser.parseResult(" \n "),
            equals: .emptyResponse
        )
    }

    func testMalformedJSONIsInvalidJSON() {
        assertFailure(
            MemoryInsightResponseParser.parseResult("not-json"),
            equals: .invalidJSON
        )
    }

    func testDecodablePayloadWithInvalidSchemaIsInvalidSchema() {
        let raw = #"{"title":"","summary":"x","cards":[],"suggestedQuestions":[]}"#

        assertFailure(
            MemoryInsightResponseParser.parseResult(raw),
            equals: .invalidSchema
        )
    }

    func testMonthlyLengthPayloadIsAccepted() {
        let payload = makePayload(summaryLength: 140)
        XCTAssertTrue(MemoryInsightResponseParser.validate(payload))
    }

    func testAnnualLengthPayloadIsAcceptedUpTo240Characters() {
        XCTAssertTrue(MemoryInsightResponseParser.validate(makePayload(summaryLength: 240)))
        XCTAssertFalse(MemoryInsightResponseParser.validate(makePayload(summaryLength: 241)))
    }

    private func makePayload(summaryLength: Int) -> MemoryInsightPayload {
        MemoryInsightPayload(
            title: "这一段生活有了更完整的回声",
            summary: String(repeating: "回", count: summaryLength),
            cards: [
                MemoryInsightCard(
                    id: "overview_1",
                    type: .overview,
                    title: "阶段主线",
                    body: "这一阶段的变化有明确记录支撑。",
                    evidence: [],
                    suggestedQuestion: nil
                )
            ],
            suggestedQuestions: []
        )
    }

    private func assertFailure(
        _ result: Result<MemoryInsightPayload, MemoryInsightParseFailure>,
        equals expected: MemoryInsightParseFailure,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch result {
        case .success:
            XCTFail("预期解析失败，实际成功", file: file, line: line)
        case .failure(let failure):
            XCTAssertEqual(failure, expected, file: file, line: line)
        }
    }

    // MARK: - 周期回放健康卡跨端契约（2026-12-21 后端深度排查与执行包 B1）
    //
    // 变更义务：改任一端必须同步另一端与本文件；禁止为了让测试变绿而单方面修改字面量迁就 iOS 模型。
    // 字面量真源 = 后端 HoloBackend/src/agent/insightOutputValidator.js 的 checkInsightOutput 输出
    // （模型给出 type=health 的卡片时，服务端在返回前转换成旧版客户端认识的 overview + moduleHint=health）。

    /// 服务端规范化后的健康卡：与普通概览并存、归属为 health、健康证据原样保留、旧版 8 类卡型内
    func testServerNormalizedHealthCardDecodesAlongsideOverviewCards() throws {
        let raw = #"{"title":"平稳的一周","summary":"这一周节奏平稳，睡眠和运动都保持得不错。","cards":[{"id":"o1","type":"overview","title":"本周主线","body":"工作与生活的节奏比较稳定。","evidence":[{"id":"e1","label":"本周完成 12 项任务","date":"2026-12-18","sourceType":"task"}],"suggestedQuestion":"下周怎么安排？"},{"id":"h1","type":"overview","title":"本期健康盘点","body":"本期日均睡眠 7.2 小时，比上期多 0.4 小时；14 天里 12 天有睡眠记录。","evidence":[{"id":"he1","label":"本期日均睡眠 7.2 小时","date":null,"sourceType":"healthSummary"}],"suggestedQuestion":"睡眠怎么改善？","moduleHint":"health"},{"id":"o2","type":"overview","title":"可执行小动作","body":"保持当前的入睡时间。","evidence":[]}],"suggestedQuestions":["下期关注什么？"]}"#

        let payload = try MemoryInsightResponseParser.parseResult(raw).get()

        XCTAssertEqual(payload.cards.map(\.type), [.overview, .overview, .overview])
        XCTAssertEqual(payload.cards.map(\.id), ["o1", "h1", "o2"])
        XCTAssertEqual(payload.cards[1].moduleHint, "health", "健康汇总卡以 moduleHint=health 表达归属")
        XCTAssertEqual(payload.cards[0].moduleHint, nil, "原有概览卡不被改成健康")
        XCTAssertEqual(payload.cards[1].evidence.map(\.label), ["本期日均睡眠 7.2 小时"])
        XCTAssertEqual(payload.cards[1].evidence.first?.sourceType, "healthSummary")
        XCTAssertEqual(payload.cards[1].suggestedQuestion, "睡眠怎么改善？")

        // 本地后处理不覆盖已有的 moduleHint，健康归属在渲染前保持不变
        let processed = MemoryInsightResponseParser.fillModuleHints(payload)
        XCTAssertEqual(processed.cards[1].moduleHint, "health")
        XCTAssertTrue(MemoryInsightResponseParser.validate(payload))
    }

    /// 未经规范化的 type=health 在已发版客户端整份解析失败（卡型枚举不认识 health，解码即失败）——
    /// 这正是服务端必须转换的原因：不转换就是「额度已扣、整份结果读不出来」。
    func testRawHealthCardTypeIsRejectedByLegacyDecoder() {
        let raw = #"{"title":"t","summary":"s","cards":[{"id":"h1","type":"health","title":"健康","body":"本期日均睡眠 7.2 小时。","evidence":[]}],"suggestedQuestions":[]}"#

        // 旧版 8 类卡型里没有 health
        XCTAssertNil(MemoryInsightCardType(rawValue: "health"))
        assertFailure(MemoryInsightResponseParser.parseResult(raw), equals: .invalidJSON)
    }

    /// 旧版输出（无健康卡、省略空列表）照常通过
    func testLegacyOutputWithoutHealthStillParses() throws {
        let raw = #"{"title":"平稳的一周","summary":"这一周节奏平稳。","cards":[{"id":"c1","type":"overview","title":"概览","body":"本周整体平稳。"}]}"#

        let payload = try MemoryInsightResponseParser.parseResult(raw).get()

        XCTAssertEqual(payload.cards.count, 1)
        XCTAssertEqual(payload.suggestedQuestions, [])
        XCTAssertEqual(payload.cards[0].evidence, [])
    }

    /// v12 模板的直连输出形态：模型直接写 overview + moduleHint=health + healthSummary 证据，与普通概览并存。
    /// 旧版流式回放（不经云任务校验器）直接解析模型输出，所以这种形态必须能被当前解析器完整读取。
    func testV12StyleHealthOverviewCoexistsWithPlainOverviewAndParsesDirectly() throws {
        let raw = #"{"title":"平稳的一周","summary":"这一周节奏平稳，睡眠保持得不错。","cards":[{"id":"overview_main","type":"overview","title":"本周主线","body":"工作与生活的节奏比较稳定。","evidence":[],"suggestedQuestion":"下周怎么安排？"},{"id":"health_sleep","type":"overview","title":"本期健康盘点","body":"本期日均睡眠 7.2 小时，比上期多 0.4 小时；14 天里 12 天有睡眠记录。","evidence":[{"id":"health_e1","label":"本期日均睡眠 7.2 小时","date":null,"sourceType":"healthSummary"}],"moduleHint":"health","suggestedQuestion":"睡眠怎么改善？"}],"suggestedQuestions":["下期关注什么？"]}"#

        let payload = try MemoryInsightResponseParser.parseResult(raw).get()

        XCTAssertEqual(payload.cards.map(\.id), ["overview_main", "health_sleep"], "两张概览并存，互不覆盖")
        XCTAssertEqual(payload.cards[0].moduleHint, nil)
        XCTAssertEqual(payload.cards[1].moduleHint, "health")
        XCTAssertEqual(payload.cards[1].evidence.first?.sourceType, "healthSummary")
        XCTAssertEqual(MemoryInsightResponseParser.fillModuleHints(payload).cards[1].moduleHint, "health")
        // 健康卡不携带记忆候选：晋升器按卡型过滤，overview 不在可晋升类型内
        XCTAssertNil(payload.cards[1].memoryCandidate)
    }

    // MARK: - 直连 / 流式回放的健康素材守卫（2026-12-22 二次复审）

    private var healthOverviewPayload: MemoryInsightPayload {
        let card = MemoryInsightCard(
            id: "health_sleep", type: .overview, title: "本期健康盘点", body: "本期日均睡眠 7.2 小时。",
            evidence: [MemoryInsightEvidence(id: "he1", label: "本期日均睡眠 7.2 小时", date: nil, sourceType: "healthSummary")],
            suggestedQuestion: nil, moduleHint: "health"
        )
        return MemoryInsightPayload(title: "标题", summary: "摘要", cards: [card], suggestedQuestions: [])
    }

    /// 上下文没有 health、或未授权（notAvailable）时出现健康内容 → 拦截
    func testHealthContentWithoutDataIsRejectedWhenUnauthorizedOrAbsent() {
        XCTAssertTrue(MemoryInsightResponseParser.healthContentWithoutData(healthOverviewPayload, health: nil))
        let unauthorized = HealthInsightContext(
            sleepDurationHours: nil, stepCount: nil, standHours: nil, workoutMinutes: nil,
            dataAvailability: .notAvailable(reason: "未授权"), signals: []
        )
        XCTAssertFalse(MemoryInsightResponseParser.healthDataAvailable(unauthorized))
        XCTAssertTrue(MemoryInsightResponseParser.healthContentWithoutData(healthOverviewPayload, health: unauthorized))
    }

    /// 健康可用（完全 / 部分）时正常放行；不含健康内容的载荷与素材无关
    func testHealthContentPassesWhenDataAvailableOrAbsentFromPayload() {
        let partial = HealthInsightContext(
            sleepDurationHours: 7.2, stepCount: nil, standHours: nil, workoutMinutes: nil,
            dataAvailability: .partiallyAvailable(availableTypes: ["sleep"], missingTypes: ["workout"]), signals: []
        )
        XCTAssertTrue(MemoryInsightResponseParser.healthDataAvailable(partial))
        XCTAssertFalse(MemoryInsightResponseParser.healthContentWithoutData(healthOverviewPayload, health: partial))

        let plain = MemoryInsightPayload(
            title: "标题", summary: "摘要",
            cards: [MemoryInsightCard(id: "o1", type: .overview, title: "概览", body: "正文", evidence: [], suggestedQuestion: nil)],
            suggestedQuestions: []
        )
        XCTAssertFalse(MemoryInsightResponseParser.healthContentWithoutData(plain, health: nil), "没有健康信号的载荷不受健康素材约束")
    }

    /// 只靠证据标记（没有 moduleHint）也算健康内容
    func testHealthEvidenceAloneCountsAsHealthContent() {
        let card = MemoryInsightCard(
            id: "a1", type: .anomaly, title: "睡眠骤降", body: "正文",
            evidence: [MemoryInsightEvidence(id: "he1", label: "本期日均睡眠 5 小时", date: nil, sourceType: "healthSummary")],
            suggestedQuestion: nil
        )
        let payload = MemoryInsightPayload(title: "t", summary: "s", cards: [card], suggestedQuestions: [])
        XCTAssertTrue(MemoryInsightResponseParser.containsHealthContent(payload))
    }

    /// 2026-12-25 回归：0 次运动占位不得把健康数据判为 partiallyAvailable；锁屏态诚实标明未解锁
    func testHealthAvailabilityDoesNotTreatEmptyOrLockedDataAsPartial() {
        let empty = MemoryInsightContextBuilder.resolveHealthDataAvailability(
            hasSteps: false, hasSleep: false, hasStand: false, hasWorkouts: false, isLocked: false
        )
        if case .notAvailable = empty { } else {
            XCTFail("所有健康指标均空时应为 notAvailable，实际为 \(empty)")
        }

        let locked = MemoryInsightContextBuilder.resolveHealthDataAvailability(
            hasSteps: false, hasSleep: false, hasStand: false, hasWorkouts: false, isLocked: true
        )
        if case .notAvailable(let reason) = locked {
            XCTAssertTrue(reason.contains("解锁"))
        } else {
            XCTFail("锁屏未解锁且无健康数据时应为 notAvailable，实际为 \(locked)")
        }

        let workoutOnly = MemoryInsightContextBuilder.resolveHealthDataAvailability(
            hasSteps: false, hasSleep: false, hasStand: false, hasWorkouts: true, isLocked: false
        )
        if case .partiallyAvailable(let available, _) = workoutOnly {
            XCTAssertEqual(available, ["workout"])
        } else {
            XCTFail("存在真实运动记录时应为 partiallyAvailable")
        }
    }

    /// 2026-12-25 回归：展示层兜底过滤历史卡片中泄露的底层英文健康字段
    func testPeriodReplayCardSanitizesLeakedInternalEvidenceLabels() {
        XCTAssertNil(
            PeriodReplayChatCard.sanitizedEvidenceLabel(
                "health dataAvailability: partiallyAvailable, recordedDayCount=2, workoutSessionCount=0"
            )
        )
        XCTAssertEqual(
            PeriodReplayChatCard.sanitizedEvidenceLabel("本期日均步数约 8200 步"),
            "本期日均步数约 8200 步"
        )
    }

    /// 2026-12-25 回归：静默自动回放归档仅进报告 Tab，不进入对话流；用户主动触发的回放正常在对话流展示
    func testSilentPeriodReplayArchiveFlagDistinguishesSilentAndUserTriggered() {
        let now = Date()
        var silentJob = HoloPeriodReplayJob(periodType: .weekly, periodStart: now, periodEnd: now, state: .completed)
        silentJob.isSilent = true
        let silentMsg = ChatMessageViewData(
            id: UUID(), role: "assistant", content: "周回放", timestamp: now,
            intent: nil, extractedDataJSON: silentJob.json, isStreaming: false,
            parentMessageId: nil, messageType: .periodReplay
        )
        XCTAssertTrue(silentMsg.isSilentPeriodReplayArchive)

        // 老版本未标 isSilent 但无父用户气泡的静默补落卡同样视为归档
        let legacyBackfillJob = HoloPeriodReplayJob(periodType: .daily, periodStart: now, periodEnd: now, state: .completed)
        let legacyMsg = ChatMessageViewData(
            id: UUID(), role: "assistant", content: "日回放", timestamp: now,
            intent: nil, extractedDataJSON: legacyBackfillJob.json, isStreaming: false,
            parentMessageId: nil, messageType: .periodReplay
        )
        XCTAssertTrue(legacyMsg.isSilentPeriodReplayArchive)

        // 用户主动触发的回放有 parentMessageId 且非静默，正常在对话流展示
        let userTriggeredMsg = ChatMessageViewData(
            id: UUID(), role: "assistant", content: "周回放", timestamp: now,
            intent: nil, extractedDataJSON: legacyBackfillJob.json, isStreaming: false,
            parentMessageId: UUID(), messageType: .periodReplay
        )
        XCTAssertFalse(userTriggeredMsg.isSilentPeriodReplayArchive)
    }
}
