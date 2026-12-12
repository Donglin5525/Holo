//
//  TodayDailyBriefContractTests.swift
//  HoloTests
//
//  跨端接口契约测试：today_daily_brief（后端真源：HoloBackend/src/prompts/defaultPrompts.json today_daily_brief v1）。
//  变更义务：改任一端响应字段或约束必须同步另一端与本文件；禁止为让测试变绿而单方面修改字面量迁就 iOS 模型。
//

import XCTest
@testable import Holo

final class TodayDailyBriefContractTests: XCTestCase {

    private func makeCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        return cal
    }

    private func makeDate(day: Int, hour: Int = 9, minute: Int = 0, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(
            year: 2026,
            month: 12,
            day: day,
            hour: hour,
            minute: minute,
            second: 0
        )) ?? Date()
    }

    private func makeSampleSnapshot(now: Date, calendar: Calendar) -> HoloSharedUnderstandingSnapshot {
        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: calendar)
        return HoloSharedUnderstandingSnapshot(
            schemaVersion: 1,
            dayKey: dayKey,
            isWeekend: false,
            sleepCoverage: .none,
            financeDiscretionary: FinanceDiscretionarySummary(
                todayDiscretionaryCount: 0,
                yesterdayDiscretionaryCount: 1,
                yesterdayRigidCount: 1,
                yesterdayRigidLabels: ["房租"],
                yesterdayVsBaselineLevel: "normal",
                baselineActiveDays30d: 10,
                deterministicConclusion: "昨日扣除固定账单后，日常可控消费整体平稳"
            ),
            habitRhythms: [
                HabitRhythmProfile(
                    habitID: "h_pushup",
                    habitName: "俯卧撑",
                    isNumeric: true,
                    isMeasurement: false,
                    isBadHabit: false,
                    frequency: "daily",
                    unit: "个",
                    targetValue: nil,
                    targetCount: nil,
                    realtimeSampleCount30d: 8,
                    excludedRetroactiveCount30d: 0,
                    reliableWindow: .evening,
                    reliableWindowRatio: 0.75,
                    typicalDailyValue: 20,
                    completedToday: false,
                    todayNumericValue: nil,
                    weekToDateCount: 3,
                    weeklyLagSignal: false,
                    yesterdayBadHabitOverLimit: false,
                    measurementTrendDirection: nil,
                    deterministicConclusion: nil
                ),
                HabitRhythmProfile(
                    habitID: "h_stretch",
                    habitName: "肩颈拉伸",
                    isNumeric: false,
                    isMeasurement: false,
                    isBadHabit: false,
                    frequency: "daily",
                    unit: nil,
                    targetValue: nil,
                    targetCount: nil,
                    realtimeSampleCount30d: 2,
                    excludedRetroactiveCount30d: 3,
                    reliableWindow: nil,
                    reliableWindowRatio: nil,
                    typicalDailyValue: nil,
                    completedToday: false,
                    todayNumericValue: nil,
                    weekToDateCount: 2,
                    weeklyLagSignal: false,
                    yesterdayBadHabitOverLimit: false,
                    measurementTrendDirection: nil,
                    deterministicConclusion: nil
                )
            ],
            activeTodayEvents: [
                TodayEventPromptItem(
                    eventID: "ev_1",
                    kind: .openReflection,
                    sourceDomain: "thought",
                    timeLabel: "昨晚 21:30",
                    summary: "周末想整理一下工作台桌面"
                )
            ],
            temporarilySkippedKeys: [],
            confirmedPortraitHints: ["喜欢轻量分步"],
            rejectedPortraitStatements: ["午饭前补维生素"],
            localSlots: [
                "finance.yesterday_rigid_total": "¥5000",
                "finance.yesterday_discretionary": "¥45",
                "habit.h_pushup.typical": "20 个"
            ]
        )
    }

    // 1. 契约解码：按 defaultPrompts.json today_daily_brief v1 规范字面量解码
    func testContractDecode_ValidTodayBriefJSON() throws {
        let json = """
        {
          "schemaVersion": 1,
          "openingLine": "昨晚提到周末想整理工作台，今天先稳住常用习惯。",
          "items": [
            {
              "id": "habit:h_pushup",
              "title": "晚间顺手做 20 个俯卧撑",
              "reason": "近期多在晚间完成，平时约 20 个",
              "kind": "habit",
              "habitID": "h_pushup"
            }
          ],
          "avoidNote": null
        }
        """
        let payload = try HoloTodayBriefParser.parse(from: json)
        XCTAssertEqual(payload.schemaVersion, 1)
        XCTAssertEqual(payload.items.count, 1)
        XCTAssertEqual(payload.items.first?.kind, .habit)
        XCTAssertEqual(payload.items.first?.habitID, "h_pushup")
        XCTAssertNil(payload.avoidNote)
    }

    // 2. 兼容清洗：剥离 Markdown 代码围栏 + 清洗英文时段词 + items 上限 3 条
    func testContractDecode_StripsMarkdownFencesAndCapsItemsAtThree() throws {
        let raw = """
        ```json
        {
          "schemaVersion": 1,
          "openingLine": "evening 节奏放轻一点就好。",
          "items": [
            {"id": "1", "title": "事项一", "reason": "morning 常见", "kind": "habit", "habitID": null},
            {"id": "2", "title": "事项二", "reason": "依据二", "kind": "event", "habitID": null},
            {"id": "3", "title": "事项三", "reason": "依据三", "kind": "budget", "habitID": null},
            {"id": "4", "title": "事项四（应截断）", "reason": "依据四", "kind": "task", "habitID": null}
          ],
          "avoidNote": "night 注意早点休息"
        }
        ```
        """
        let payload = try HoloTodayBriefParser.parse(from: raw)
        XCTAssertEqual(payload.items.count, 3)
        XCTAssertTrue(payload.openingLine.hasPrefix("晚间"))
        XCTAssertEqual(payload.items.first?.reason, "上午 常见")
        XCTAssertTrue(payload.avoidNote?.hasPrefix("深夜") == true)
    }

    // 3. 隐私边界：上送请求载荷绝不序列化本地真实金额 localSlots
    func testRequestPayload_NeverSerializesRawLocalSlots() throws {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 9, calendar: cal)
        let snapshot = makeSampleSnapshot(now: now, calendar: cal)
        let req = HoloTodayBriefRequestPayload(snapshot: snapshot, userNote: "今天有点累")
        let encoded = try XCTUnwrap(req.encodeCompactJSON())
        XCTAssertFalse(encoded.contains("5000"))
        XCTAssertFalse(encoded.contains("localSlots"))
        XCTAssertTrue(encoded.contains("今天有点累"))
        XCTAssertTrue(encoded.contains("午饭前补维生素"))
    }

    // 4. 确定性兜底：尊重临时跳过、忙碌减量、并隔离刚性账单
    func testDeterministicFallback_RespectsSkipsBusyNoteAndRigidIsolation() {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 9, calendar: cal)
        var snapshot = makeSampleSnapshot(now: now, calendar: cal)
        snapshot.temporarilySkippedKeys = ["habit:h_pushup"]

        let payload = HoloTodayBriefDeterministicBuilder.build(from: snapshot, userNote: "今天有点累")
        XCTAssertLessThanOrEqual(payload.items.count, 2)
        XCTAssertFalse(payload.items.contains { $0.habitID == "h_pushup" })
        XCTAssertNil(payload.avoidNote) // 昨日可控平稳、房租不触发消费警告
    }

    // 5. 日缓存命中 + 跨消费面事件打标：首次调用模型并标记今天已承接，同天再次进入不重复调模型
    @MainActor
    func testBriefService_CachesPerDayAndMarksEventAddressed() async throws {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 9, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayBriefServiceTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var ledger = HoloShortTermEventLedger()
        ledger.upsertEvent(
            id: "ev_1",
            sourceDomain: "thought",
            kind: .openReflection,
            summary: "周末想整理一下工作台桌面",
            occurredAt: makeDate(day: 5, hour: 21, minute: 30, calendar: cal)
        )
        try ledger.save(to: dir)

        let stub = StubBriefClient(response: """
        {"schemaVersion":1,"openingLine":"昨晚提到想整理工作台桌面，今天先按常用节律来。","items":[{"id":"habit:h_pushup","title":"晚间顺手做 20 个俯卧撑","reason":"近期多在晚间完成","kind":"habit","habitID":"h_pushup"}],"avoidNote":null}
        """)
        let snapshot = makeSampleSnapshot(now: now, calendar: cal)

        let first = await HoloTodayBriefService.shared.loadOrGenerate(
            now: now, calendar: cal, storageDirectory: dir,
            snapshotOverride: snapshot, client: stub, aiEnabledOverride: true
        )
        XCTAssertEqual(first.record.source, .aiFlash)
        let callCountAfterFirst = await stub.callCount
        XCTAssertEqual(callCountAfterFirst, 1)

        // 确认短期事件已被标记为今天已处理 → 「一个发现」72h 内不撞车
        let reloadedLedger = HoloShortTermEventLedger.load(directory: dir, now: now)
        XCTAssertTrue(reloadedLedger.activeEvents(for: .discovery, now: now, calendar: cal).isEmpty)

        // 同天第二次打开命中本地缓存，不再请求模型
        let second = await HoloTodayBriefService.shared.loadOrGenerate(
            now: now, calendar: cal, storageDirectory: dir,
            snapshotOverride: snapshot, client: stub, aiEnabledOverride: true
        )
        XCTAssertEqual(second.record.source, .aiFlash)
        let callCountAfterSecond = await stub.callCount
        XCTAssertEqual(callCountAfterSecond, 1)
    }

    // 6. 终检失败兜底：模型擅自猜起床时间或编造数字时自动切回确定性兜底方案
    @MainActor
    func testBriefService_FallsBackWhenVerifierRejectsHallucination() async {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 9, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayBriefFallbackTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let hallucinated = StubBriefClient(response: """
        {"schemaVersion":1,"openingLine":"今早7点半才睡醒，先喘口气。","items":[{"id":"habit:h_pushup","title":"先做 5 个俯卧撑","reason":"随便加的数","kind":"habit","habitID":"h_pushup"}],"avoidNote":null}
        """)
        let snapshot = makeSampleSnapshot(now: now, calendar: cal)

        let result = await HoloTodayBriefService.shared.loadOrGenerate(
            now: now, calendar: cal, storageDirectory: dir,
            snapshotOverride: snapshot, client: hallucinated, aiEnabledOverride: true
        )
        XCTAssertEqual(result.record.source, .deterministicFallback)
        XCTAssertFalse(result.record.payload.openingLine.contains("才睡醒"))
    }

    // 7. 反馈分流：「今天不做」只进当日跳过且清除今日缓存条目；「不适用我」进入长期黑名单
    @MainActor
    func testBriefService_SkipTodayVsNotApplicableFeedbackSeparation() async throws {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 9, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayBriefFeedbackTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubBriefClient(response: """
        {"schemaVersion":1,"openingLine":"今天稳住日常即可。","items":[{"id":"habit:h_pushup","title":"做 20 个俯卧撑","reason":"常态节奏","kind":"habit","habitID":"h_pushup"},{"id":"habit:h_stretch","title":"肩颈拉伸","reason":"放松一下","kind":"habit","habitID":"h_stretch"}],"avoidNote":null}
        """)
        let snapshot = makeSampleSnapshot(now: now, calendar: cal)
        _ = await HoloTodayBriefService.shared.loadOrGenerate(
            now: now, calendar: cal, storageDirectory: dir,
            snapshotOverride: snapshot, client: stub, aiEnabledOverride: true
        )

        HoloTodayBriefService.shared.skipItemToday(
            itemKey: "habit:h_pushup", now: now, calendar: cal, storageDirectory: dir
        )
        HoloTodayBriefService.shared.markItemNotApplicable(
            key: "today_rule_stretch", statement: "工作间隙做肩颈拉伸",
            itemKeyToRemove: "habit:h_stretch", now: now, calendar: cal, storageDirectory: dir
        )

        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: cal)
        let cache = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey)
        let cachedItems = cache.recordsByKey["\(dayKey)|default"]?.payload.items ?? []
        XCTAssertTrue(cachedItems.isEmpty)

        let store = PortraitStore.load(directory: dir)
        XCTAssertEqual(store.rejectedBlacklist.map(\.key), ["today_rule_stretch"])
        let ledger = HoloShortTermEventLedger.load(directory: dir, now: now)
        XCTAssertTrue(ledger.isTemporarilySkipped(itemKey: "habit:h_pushup", now: now, calendar: cal))
    }

    // 8. 底部快捷输入本地零成本分流：明确待办前缀与提醒句归入待办，随手想法归入想法
    func testQuickCaptureRouter_ClassifiesTaskVsThought() {
        XCTAssertEqual(HoloTodayQuickCaptureRouter.classify("待办：周一下午续费宽带"), .task(title: "周一下午续费宽带"))
        XCTAssertEqual(HoloTodayQuickCaptureRouter.classify("别忘了晚上买猫砂"), .task(title: "别忘了晚上买猫砂"))
        XCTAssertEqual(HoloTodayQuickCaptureRouter.classify("刚想到下周复盘可以换个顺序"), .thought(content: "刚想到下周复盘可以换个顺序"))
        XCTAssertNil(HoloTodayQuickCaptureRouter.classify("   \n  "))
    }

    // 9. 日缓存往返与跨天自动清理：加载今日缓存时自动丢弃昨日缓存条目
    func testCacheStore_RoundTripAndEvictsPreviousDay() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayCacheRoundTrip-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = HoloTodayBriefPayload(schemaVersion: 1, openingLine: "测试", items: [], avoidNote: nil)
        var store = HoloTodayBriefCacheStore()
        store.recordsByKey["2026-12-05|default"] = HoloTodayBriefRecord(
            dayKey: "2026-12-05", userNote: nil, source: .deterministicFallback,
            generatedAt: Date(), payload: payload, referencedEventIDs: []
        )
        store.recordsByKey["2026-12-06|default"] = HoloTodayBriefRecord(
            dayKey: "2026-12-06", userNote: nil, source: .aiFlash,
            generatedAt: Date(), payload: payload, referencedEventIDs: []
        )
        try store.save(to: dir)

        let loaded = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: "2026-12-06")
        XCTAssertNil(loaded.recordsByKey["2026-12-05|default"])
        XCTAssertEqual(loaded.recordsByKey["2026-12-06|default"]?.source, .aiFlash)
    }

    // 10. 硬过滤与精准锁定：模型误推已完成/已跳过/已否决项会被剥离，未提及的反思不会被误锁
    @MainActor
    func testBriefService_FiltersCompletedSkippedRejectedAndSelectiveEventLock() async {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 9, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayBriefHardFilter-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var ledger = HoloShortTermEventLedger()
        ledger.upsertEvent(
            id: "ev_mentioned", sourceDomain: "thought", kind: .openReflection,
            summary: "昨晚打算把周末桌面收拾干净", occurredAt: makeDate(day: 5, hour: 21, calendar: cal)
        )
        ledger.upsertEvent(
            id: "ev_ignored", sourceDomain: "thought", kind: .openReflection,
            summary: "下个月想安排一次短途旅行攻略", occurredAt: makeDate(day: 5, hour: 22, calendar: cal)
        )
        try? ledger.save(to: dir)

        var snapshot = makeSampleSnapshot(now: now, calendar: cal)
        snapshot.habitRhythms[0].completedToday = true // 俯卧撑今天已完成
        snapshot.temporarilySkippedKeys = ["habit:h_stretch"] // 拉伸今日已跳过
        snapshot.rejectedPortraitStatements = ["睡前喝热牛奶"]
        snapshot.activeTodayEvents = [
            TodayEventPromptItem(eventID: "ev_mentioned", kind: .openReflection, sourceDomain: "thought", timeLabel: "昨晚 21:00", summary: "昨晚打算把周末桌面收拾干净"),
            TodayEventPromptItem(eventID: "ev_ignored", kind: .openReflection, sourceDomain: "thought", timeLabel: "昨晚 22:00", summary: "下个月想安排一次短途旅行攻略")
        ]

        let stub = StubBriefClient(response: """
        {
          "schemaVersion": 1,
          "openingLine": "昨晚打算把周末桌面收拾干净，今天按自己的步调来就好。",
          "items": [
            {"id": "habit:h_pushup", "title": "再做 20 个俯卧撑", "reason": "已完成但模型漏看了", "kind": "habit", "habitID": "h_pushup"},
            {"id": "habit:h_stretch", "title": "肩颈拉伸", "reason": "已跳过但模型漏看了", "kind": "habit", "habitID": "h_stretch"},
            {"id": "extra_rejected", "title": "睡前喝热牛奶助眠", "reason": "已被用户否决", "kind": "rest", "habitID": null}
          ],
          "avoidNote": "记得睡前喝热牛奶"
        }
        """)

        let result = await HoloTodayBriefService.shared.loadOrGenerate(
            now: now, calendar: cal, storageDirectory: dir,
            snapshotOverride: snapshot, client: stub, aiEnabledOverride: true
        )
        XCTAssertEqual(result.record.source, .aiFlash)
        // 所有已完成/跳过/黑名单项均被剥离，允许为空列表透传，avoidNote 被清除
        XCTAssertTrue(result.record.payload.items.isEmpty)
        XCTAssertNil(result.record.payload.avoidNote)
        // 只有被正文引用的 ev_mentioned 才被锁定；未引用的 ev_ignored 仍可在后续「一个发现」或明日继续承接
        XCTAssertEqual(result.record.referencedEventIDs, ["ev_mentioned"])
        let reloaded = HoloShortTermEventLedger.load(directory: dir, now: now)
        let discoveryIDs = reloaded.activeEvents(for: .discovery, now: now, calendar: cal).map(\.id)
        XCTAssertEqual(discoveryIDs, ["ev_ignored"])
    }

    // 12. claims 只保留站得住的：正文逐字、实体存在、数字属于该实体；其余静默剥离为普通文字
    @MainActor
    func testBriefService_KeepsOnlyVerifiableClaims() async {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 9, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayClaimsService-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubBriefClient(response: """
        {"schemaVersion":2,"openingLine":"晚上做20个俯卧撑，其余顺手就好。","items":[{"id":"habit:h_pushup","title":"晚间做 20 个俯卧撑","reason":"常态节奏","kind":"habit","habitID":"h_pushup"}],"avoidNote":null,
         "claims":[{"text":"晚上做20个俯卧撑","fact":"habit:h_pushup"},{"text":"其余顺手","fact":"habit:ghost"},{"text":"根本不在正文里","fact":"habit:h_pushup"}]}
        """)
        let result = await HoloTodayBriefService.shared.loadOrGenerate(
            now: now, calendar: cal, storageDirectory: dir,
            snapshotOverride: makeSampleSnapshot(now: now, calendar: cal), client: stub, aiEnabledOverride: true
        )
        XCTAssertEqual(result.record.source, .aiFlash)
        let claims = result.record.payload.claims
        XCTAssertEqual(claims.map(\.fact), ["habit:h_pushup"])
        XCTAssertEqual(claims.first?.text, "晚上做20个俯卧撑")
        XCTAssertEqual(claims.first?.entityName, "俯卧撑")
        XCTAssertEqual(claims.first?.evidence?.source, "习惯记录", "依据必须由本地真值写入")
    }

    // 11. 重排结果持久记忆：用户「调整一下」后再次进入「今天」直接延续最新重排方案，不退回旧默认版
    @MainActor
    func testBriefService_PersistsLatestReplanAcrossRevisits() async {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 9, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayReplanPersist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let snapshot = makeSampleSnapshot(now: now, calendar: cal)
        let initialStub = StubBriefClient(response: """
        {"schemaVersion":1,"openingLine":"早安，今天顺着节奏来。","items":[{"id":"habit:h_pushup","title":"晚间做 20 个俯卧撑","reason":"常态节奏","kind":"habit","habitID":"h_pushup"}],"avoidNote":null}
        """)
        let first = await HoloTodayBriefService.shared.loadOrGenerate(
            now: now, calendar: cal, storageDirectory: dir,
            snapshotOverride: snapshot, client: initialStub, aiEnabledOverride: true
        )
        XCTAssertEqual(first.record.payload.openingLine, "早安，今天顺着节奏来。")

        let replanStub = StubBriefClient(response: """
        {"schemaVersion":1,"openingLine":"今天很忙，只留这件轻的就够了。","items":[{"id":"habit:h_stretch","title":"肩颈拉伸两分钟","reason":"忙的时候放松一下","kind":"habit","habitID":"h_stretch"}],"avoidNote":null}
        """)
        let replanned = await HoloTodayBriefService.shared.loadOrGenerate(
            now: now, calendar: cal, userNote: "今天很忙", forceRefresh: true,
            storageDirectory: dir, snapshotOverride: snapshot, client: replanStub, aiEnabledOverride: true
        )
        XCTAssertEqual(replanned.record.userNote, "今天很忙")

        let revisit = await HoloTodayBriefService.shared.loadOrGenerate(
            now: now, calendar: cal, userNote: nil, forceRefresh: false,
            storageDirectory: dir, snapshotOverride: snapshot, client: initialStub, aiEnabledOverride: true
        )
        XCTAssertEqual(revisit.record.payload.openingLine, "今天很忙，只留这件轻的就够了。")
        XCTAssertEqual(revisit.record.userNote, "今天很忙")
        let initialCallsAfterRevisit = await initialStub.callCount
        XCTAssertEqual(initialCallsAfterRevisit, 1)
    }

    // 12. 纯待办导向用户 & 晚间习惯全部完成态：有待办可直达、全完成有温暖收尾
    func testDeterministicAndVerifier_TaskFocusedAndAllDoneEveningStates() {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 21, calendar: cal)

        // A. 纯待办用户（0 习惯 + 2 条待办，含数字"第3季度报告"不应触发误拦）
        let taskSnapshot = HoloSharedUnderstandingSnapshot(
            schemaVersion: 1,
            dayKey: HoloShortTermEventLedger.dayKey(for: now, calendar: cal),
            isWeekend: false,
            sleepCoverage: .none,
            financeDiscretionary: FinanceDiscretionarySummary(
                todayDiscretionaryCount: 0, yesterdayDiscretionaryCount: 0,
                yesterdayRigidCount: 0, yesterdayRigidLabels: [],
                yesterdayVsBaselineLevel: nil, baselineActiveDays30d: 0, deterministicConclusion: nil
            ),
            habitRhythms: [],
            activeTodayEvents: [],
            todayTasks: [
                TodayTaskPromptItem(taskID: "t_over", title: "提交第3季度周报", isOverdue: true),
                TodayTaskPromptItem(taskID: "t_due", title: "回复设计评审意见", isOverdue: false)
            ],
            temporarilySkippedKeys: [],
            confirmedPortraitHints: [],
            rejectedPortraitStatements: [],
            localSlots: [:]
        )
        let taskPayload = HoloTodayBriefDeterministicBuilder.build(from: taskSnapshot)
        XCTAssertEqual(taskPayload.items.count, 2)
        XCTAssertEqual(taskPayload.items.first?.kind, .task)
        XCTAssertEqual(taskPayload.items.first?.taskID, "t_over")
        let taskNumCheck = HoloUnderstandingOutputVerifier.verify(text: "先把第3季度周报发出去", snapshot: taskSnapshot)
        XCTAssertTrue(taskNumCheck.isValid)

        // B. 晚间全部习惯完成 & 无待办 → 温暖收尾
        var doneSnapshot = makeSampleSnapshot(now: now, calendar: cal)
        doneSnapshot.habitRhythms = doneSnapshot.habitRhythms.map { row in
            var copy = row
            copy.completedToday = true
            return copy
        }
        doneSnapshot.activeTodayEvents = []
        let donePayload = HoloTodayBriefDeterministicBuilder.build(from: doneSnapshot)
        XCTAssertTrue(donePayload.openingLine.contains("稳稳收尾"))
        XCTAssertTrue(donePayload.items.isEmpty)
    }

    // 13. 请求载荷包含星期几与事件记录日期；离线兜底不再把想法写成行动或盲目复述游记
    func testRequestCoordinatesAndDeterministicIgnoresPastReflection() throws {
        let cal = makeCalendar()
        let tuesday = makeDate(day: 8, hour: 10, calendar: cal)
        let saturday = makeDate(day: 5, hour: 17, minute: 38, calendar: cal)

        var ledger = HoloShortTermEventLedger()
        ledger.upsertEvent(
            id: "thought:mangrove",
            sourceDomain: "thought",
            kind: .openReflection,
            summary: "来西湾红树林了，最近天气是真的不错啊，双休的日子真的可以来外面充充电",
            occurredAt: saturday
        )
        let snapshot = HoloSharedUnderstandingSnapshotBuilder.build(
            now: tuesday,
            calendar: cal,
            finance: [],
            sleep: [],
            habits: [],
            ledger: ledger,
            portraitStore: PortraitStore()
        )
        XCTAssertEqual(snapshot.weekday, "Tuesday")
        XCTAssertEqual(snapshot.activeTodayEvents.first?.recordedDay, "2026-12-05")
        XCTAssertEqual(snapshot.activeTodayEvents.first?.recordedWeekday, "Saturday")

        let req = HoloTodayBriefRequestPayload(snapshot: snapshot)
        let encoded = try XCTUnwrap(req.encodeCompactJSON())
        XCTAssertTrue(encoded.contains(#""weekday":"Tuesday""#))
        XCTAssertTrue(encoded.contains(#""recordedDay":"2026-12-05""#))
        XCTAssertTrue(encoded.contains(#""recordedWeekday":"Saturday""#))

        let fallback = HoloTodayBriefDeterministicBuilder.build(from: snapshot)
        XCTAssertTrue(fallback.items.isEmpty, "离线兜底不得把近况/游记写成「抽几分钟理一下……」或 rest:pace")
        XCTAssertFalse(fallback.openingLine.contains("西湾红树林"))
    }

    // 14. v3 eventAssessments 硬守门：past/wish/constraint/cancelled/非今日承诺一律拦截，有效当日 commitment 放行
    @MainActor
    func testBriefService_V3EventAssessmentsHardGuards() async {
        let cal = makeCalendar()
        let tuesday = makeDate(day: 8, hour: 9, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayV3EventGuard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var snapshot = makeSampleSnapshot(now: tuesday, calendar: cal)
        snapshot.weekday = "Tuesday"
        snapshot.todayTasks = []
        snapshot.habitRhythms = []
        snapshot.activeTodayEvents = [
            TodayEventPromptItem(
                eventID: "thought:cancel_note",
                kind: .openReflection,
                sourceDomain: "thought",
                timeLabel: "昨晚 21:00",
                summary: "洗牙改到周四了，明天不去",
                recordedDay: "2026-12-07",
                recordedWeekday: "Monday"
            ),
            TodayEventPromptItem(
                eventID: "thought:missing_date_friday",
                kind: .openReflection,
                sourceDomain: "thought",
                timeLabel: "昨晚 21:00",
                summary: "这周五早上八点半要去医院做年度体检",
                recordedDay: "2026-12-07",
                recordedWeekday: "Monday"
            ),
            TodayEventPromptItem(
                eventID: "thought:valid_today",
                kind: .openReflection,
                sourceDomain: "thought",
                timeLabel: "昨晚 20:00",
                summary: "明天下班后去植物园看夜展",
                recordedDay: "2026-12-07",
                recordedWeekday: "Monday"
            ),
            TodayEventPromptItem(
                eventID: "thought:cancelled_old",
                kind: .openReflection,
                sourceDomain: "thought",
                timeLabel: "昨晚 18:00",
                summary: "明天下午三点去洗牙",
                recordedDay: "2026-12-07",
                recordedWeekday: "Monday"
            ),
            TodayEventPromptItem(
                eventID: "thought:wrong_day",
                kind: .openReflection,
                sourceDomain: "thought",
                timeLabel: "12月5日 18:00",
                summary: "明天去菜市场买排骨",
                recordedDay: "2026-12-05",
                recordedWeekday: "Saturday"
            ),
            TodayEventPromptItem(
                eventID: "thought:past_trip",
                kind: .openReflection,
                sourceDomain: "thought",
                timeLabel: "12月5日 17:38",
                summary: "来西湾红树林了，最近天气是真的不错啊",
                recordedDay: "2026-12-05",
                recordedWeekday: "Saturday"
            )
        ]

        // 模拟模型虽然在 eventAssessments 里定性正确，却仍在 items 和 openingLine 泄漏游记/取消/错日约定与天气
        let stubA = StubBriefClient(response: """
        {
          "schemaVersion": 3,
          "eventAssessments": [
            {"eventID": "thought:valid_today", "category": "commitment", "targetDate": "2026-12-08", "timeConstraint": "下班后", "cancelsEventIDs": []},
            {"eventID": "thought:cancelled_old", "category": "commitment", "targetDate": "2026-12-08", "timeConstraint": "下午三点", "cancelsEventIDs": []},
            {"eventID": "thought:cancel_note", "category": "cancelled", "targetDate": null, "timeConstraint": null, "cancelsEventIDs": ["thought:cancelled_old"]},
            {"eventID": "thought:past_trip", "category": "past", "targetDate": null, "timeConstraint": null, "cancelsEventIDs": []},
            {"eventID": "thought:wrong_day", "category": "commitment", "targetDate": "2026-12-06", "timeConstraint": null, "cancelsEventIDs": []},
            {"eventID": "thought:missing_date_friday", "category": "commitment", "targetDate": null, "timeConstraint": "早上八点半", "cancelsEventIDs": []}
          ],
          "openingLine": "西湾红树林的天气不错，今天下班后去植物园看夜展吧。",
          "items": [
            {"id": "event:thought:past_trip", "title": "去西湾红树林走走", "reason": "最近天气不错", "kind": "event", "habitID": null, "taskID": null, "sourceEventID": "thought:past_trip"},
            {"id": "event:thought:cancelled_old", "title": "去口腔诊所洗牙", "reason": "下午三点", "kind": "event", "habitID": null, "taskID": null, "sourceEventID": "thought:cancelled_old"},
            {"id": "event:thought:valid_today", "title": "下班后去植物园看夜展", "reason": "昨晚记下的安排", "kind": "event", "habitID": null, "taskID": null, "sourceEventID": "thought:valid_today"}
          ],
          "avoidNote": null,
          "claims": [{"text": "植物园看夜展", "fact": "event:thought:valid_today"}]
        }
        """)

        let resultA = await HoloTodayBriefService.shared.loadOrGenerate(
            now: tuesday, calendar: cal, storageDirectory: dir,
            snapshotOverride: snapshot, client: stubA, aiEnabledOverride: true
        )
        XCTAssertEqual(resultA.record.source, .aiFlash)
        XCTAssertEqual(resultA.record.payload.items.map(\.sourceEventID), ["thought:valid_today"])
        XCTAssertFalse(resultA.record.payload.openingLine.contains("西湾红树林"))
        XCTAssertFalse(resultA.record.payload.openingLine.contains("天气不错"))
        XCTAssertEqual(resultA.record.referencedEventIDs, ["thought:valid_today"])

        // 另验错日承诺 + 漏填 targetDate 的周五月安排（周二）同样被客户端硬拦截
        let stubB = StubBriefClient(response: """
        {
          "schemaVersion": 3,
          "eventAssessments": [
            {"eventID": "thought:valid_today", "category": "commitment", "targetDate": "2026-12-08", "timeConstraint": "下班后", "cancelsEventIDs": []},
            {"eventID": "thought:wrong_day", "category": "commitment", "targetDate": "2026-12-06", "timeConstraint": null, "cancelsEventIDs": []},
            {"eventID": "thought:missing_date_friday", "category": "commitment", "targetDate": null, "timeConstraint": "早上八点半", "cancelsEventIDs": []}
          ],
          "openingLine": "今天按节奏稳住就好。",
          "items": [
            {"id": "event:thought:wrong_day", "title": "去菜市场买排骨", "reason": "昨天写的明天", "kind": "event", "habitID": null, "taskID": null, "sourceEventID": "thought:wrong_day"},
            {"id": "event:thought:missing_date_friday", "title": "早上八点半去医院体检", "reason": "周五体检", "kind": "event", "habitID": null, "taskID": null, "sourceEventID": "thought:missing_date_friday"},
            {"id": "event:thought:valid_today", "title": "下班后去植物园看夜展", "reason": "昨晚记下的安排", "kind": "event", "habitID": null, "taskID": null, "sourceEventID": "thought:valid_today"}
          ],
          "avoidNote": null,
          "claims": []
        }
        """)
        let resultB = await HoloTodayBriefService.shared.loadOrGenerate(
            now: tuesday, calendar: cal, forceRefresh: true, storageDirectory: dir,
            snapshotOverride: snapshot, client: stubB, aiEnabledOverride: true
        )
        XCTAssertEqual(resultB.record.source, .aiFlash)
        XCTAssertEqual(resultB.record.payload.items.map(\.sourceEventID), ["thought:valid_today"])
    }

    // 15. 真实待办守门：标题改写不解绑、同 taskID 去重、拦截无依据周末/值班间隙/天气理由
    @MainActor
    func testBriefService_TaskTitleHardeningDeduplicationAndReasonGuard() async {
        let cal = makeCalendar()
        let tuesday = makeDate(day: 8, hour: 9, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayTaskHardening-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var snapshot = makeSampleSnapshot(now: tuesday, calendar: cal)
        snapshot.weekday = "Tuesday"
        snapshot.activeTodayEvents = []
        snapshot.habitRhythms = []
        snapshot.todayTasks = [
            TodayTaskPromptItem(taskID: "t_desk", title: "小房间电脑桌整理与 Mac mini 中转站搭建", isOverdue: true)
        ]

        let stub = StubBriefClient(response: """
        {
          "schemaVersion": 3,
          "eventAssessments": [],
          "openingLine": "今天把逾期任务推进一下。",
          "items": [
            {"id": "focus:1", "title": "整理小房间电脑桌与 Mac mini 中转站", "reason": "这件待办已经逾期了，趁周末有空处理掉", "kind": "task", "habitID": null, "taskID": null},
            {"id": "task:t_desk", "title": "小房间电脑桌整理与 Mac mini 中转站搭建", "reason": "趁值班间隙处理", "kind": "task", "habitID": null, "taskID": "t_desk"}
          ],
          "avoidNote": null,
          "claims": []
        }
        """)

        let result = await HoloTodayBriefService.shared.loadOrGenerate(
            now: tuesday, calendar: cal, storageDirectory: dir,
            snapshotOverride: snapshot, client: stub, aiEnabledOverride: true
        )
        XCTAssertEqual(result.record.source, .aiFlash)
        XCTAssertEqual(result.record.payload.items.count, 1)
        XCTAssertEqual(result.record.payload.items.first?.taskID, "t_desk")
        XCTAssertEqual(result.record.payload.items.first?.title, "小房间电脑桌整理与 Mac mini 中转站搭建")
        XCTAssertEqual(result.record.payload.items.first?.reason, "已逾期，优先处理")
    }

    // 16. 缓存版本升级：自动淘汰旧版 schemaVersion 1 缓存，触发重算
    func testCacheStore_InvalidatesLegacySchemaVersion1() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayCacheUpgrade-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = HoloTodayBriefPayload(schemaVersion: 2, openingLine: "旧版缓存", items: [], avoidNote: nil)
        let legacyStore = HoloTodayBriefCacheStore(
            schemaVersion: 1,
            recordsByKey: [
                "2026-12-08|default": HoloTodayBriefRecord(
                    dayKey: "2026-12-08", userNote: nil, source: .aiFlash,
                    generatedAt: Date(), payload: payload, referencedEventIDs: []
                )
            ],
            activeKeyByDay: ["2026-12-08": "2026-12-08|default"]
        )
        try legacyStore.save(to: dir)

        let loaded = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: "2026-12-08")
        XCTAssertTrue(loaded.recordsByKey.isEmpty)
        XCTAssertEqual(loaded.schemaVersion, HoloTodayBriefCacheStore.currentSchemaVersion)
    }
}

private actor StubBriefClient: HoloTodayBriefModelClient {
    let response: String
    private(set) var callCount = 0

    init(response: String) {
        self.response = response
    }

    func generateBrief(requestJSON: String) async throws -> String {
        callCount += 1
        return response
    }
}

/// 后端 today_daily_brief v2（2026-12-06）新增 claims：旧解析器必须无损兼容（后端先发版、客户端后上线）。
final class TodayDailyBriefV2ForwardCompatTests: XCTestCase {
    func test_v2PayloadWithClaims_parsesWithoutError() throws {
        let raw = #"""
        {"schemaVersion":2,"openingLine":"周报今天截止，维生素这周偏少。",
         "items":[{"id":"task:t1","title":"提交周报","reason":"今天截止","kind":"task","habitID":null,"taskID":"t1"}],
         "avoidNote":null,
         "claims":[{"text":"周报今天截止","fact":"task:t1"}]}
        """#
        let payload = try HoloTodayBriefParser.parse(from: raw)
        XCTAssertEqual(payload.openingLine, "周报今天截止，维生素这周偏少。")
        XCTAssertEqual(payload.items.count, 1)
        XCTAssertEqual(payload.items.first?.taskID, "t1")
    }
}

/// 建议条目「显示的文字」与「勾选的对象」必须是同一件事（2026-12-06 验收：点「给猫换水」却勾掉了「维生素」）。
final class HoloTodayBriefLinkGuardTests: XCTestCase {

    private let habits: [HoloTodayBriefLinkGuard.Candidate] = [
        .init(id: "h_vitamin", name: "维生素"),
        .init(id: "h_cat", name: "给猫换水")
    ]
    private let tasks: [HoloTodayBriefLinkGuard.Candidate] = [
        .init(id: "t_report", name: "提交周报")
    ]

    private func item(_ title: String, kind: HoloTodayBriefItemKind = .habit,
                      habitID: String? = nil, taskID: String? = nil) -> HoloTodayBriefActionItem {
        HoloTodayBriefActionItem(id: "i", title: title, reason: "", kind: kind, habitID: habitID, taskID: taskID)
    }

    func test_matchingHabitID_isKept() {
        let r = HoloTodayBriefLinkGuard.reconcile(item("顺手给猫换水", habitID: "h_cat"), habits: habits, tasks: tasks)
        XCTAssertEqual(r.habitID, "h_cat")
    }

    func test_wrongHabitID_isReboundToHabitNamedInTitle() {
        let r = HoloTodayBriefLinkGuard.reconcile(item("顺手给猫换水", habitID: "h_vitamin"), habits: habits, tasks: tasks)
        XCTAssertEqual(r.habitID, "h_cat")
    }

    func test_wrongHabitID_withNoMatchingName_isUnlinked() {
        let r = HoloTodayBriefLinkGuard.reconcile(item("出门走走", habitID: "h_vitamin"), habits: habits, tasks: tasks)
        XCTAssertNil(r.habitID)
    }

    func test_unknownHabitID_isUnlinked() {
        let r = HoloTodayBriefLinkGuard.reconcile(item("出门走走", habitID: "h_ghost"), habits: habits, tasks: tasks)
        XCTAssertNil(r.habitID)
    }

    func test_habitKindWithoutID_isBoundWhenTitleNamesHabit() {
        let r = HoloTodayBriefLinkGuard.reconcile(item("别忘了维生素"), habits: habits, tasks: tasks)
        XCTAssertEqual(r.habitID, "h_vitamin")
    }

    func test_wrongTaskID_isReboundOrUnlinked() {
        let rebound = HoloTodayBriefLinkGuard.reconcile(
            item("先把提交周报搞定", kind: .task, taskID: "t_other"), habits: habits, tasks: tasks)
        XCTAssertEqual(rebound.taskID, "t_report")
        let unlinked = HoloTodayBriefLinkGuard.reconcile(
            item("整理桌面", kind: .task, taskID: "t_report"), habits: habits, tasks: tasks)
        XCTAssertNil(unlinked.taskID)
    }

    func test_reorderedTaskTitle_remainsLinkedAndDifferentQuarterDoesNotCollide() {
        let deskTasks: [HoloTodayBriefLinkGuard.Candidate] = [
            .init(id: "t_desk", name: "小房间电脑桌整理与 Mac mini 中转站搭建"),
            .init(id: "t_q3", name: "提交第3季度周报"),
            .init(id: "t_q4", name: "提交第4季度周报")
        ]
        let reordered = HoloTodayBriefLinkGuard.reconcile(
            item("整理小房间电脑桌与 Mac mini 中转站", kind: .task, taskID: nil),
            habits: habits, tasks: deskTasks)
        XCTAssertEqual(reordered.taskID, "t_desk")

        let q3 = HoloTodayBriefLinkGuard.reconcile(
            item("先把第3季度周报提交掉", kind: .task, taskID: "t_q4"),
            habits: habits, tasks: deskTasks)
        XCTAssertEqual(q3.taskID, "t_q3")
    }
}
