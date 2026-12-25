import XCTest
@testable import Holo

final class CrossSurfaceFusionTests: XCTestCase {

    private func makeCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        return cal
    }

    private func makeDate(day: Int, hour: Int = 10, minute: Int = 0, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(
            year: 2026, month: 12, day: day, hour: hour, minute: minute, second: 0
        )) ?? Date()
    }

    // 1. 短期事件入账分类：单次瞬时疲惫 vs 长期频次表达 vs 开放反思
    func testIngestor_ClassifiesTransientVsRecurringVsReflection() {
        XCTAssertTrue(HoloShortTermEventIngestor.isSingleShotTransient("昨晚堵车心累，今晚想早点休息"))
        XCTAssertEqual(HoloShortTermEventIngestor.classify(text: "今天加班很累"), .transientState)

        // 含长期频次词（最近/总/一直）不得被误归入单次瞬时状态
        XCTAssertFalse(HoloShortTermEventIngestor.isSingleShotTransient("最近晚上总睡不着，白天特别困"))
        XCTAssertEqual(HoloShortTermEventIngestor.classify(text: "最近晚上总睡不着，白天特别困"), .openReflection)

        XCTAssertEqual(HoloShortTermEventIngestor.classify(text: "想整理下周末安排"), .openReflection)
    }

    // 2. 幂等同步：重复同步同一批想法不得擦除已有跨端触达锁定记录
    func testIngestor_SyncIsIdempotentAndPreservesAddressedRecords() {
        let cal = makeCalendar()
        let t0 = makeDate(day: 5, hour: 21, calendar: cal)
        let now = makeDate(day: 6, hour: 9, calendar: cal)

        let thought = ThoughtFeatureInput(id: "t-refl", text: "决定控制一下午后咖啡预算", createdAt: t0)
        var ledger = HoloShortTermEventLedger()
        HoloShortTermEventIngestor.syncRecentThoughts([thought], into: &ledger, now: t0.addingTimeInterval(3600))
        ledger.markAddressed(eventID: "thought:t-refl", surface: .today, now: now, calendar: cal)

        // 再次同步同一想法
        HoloShortTermEventIngestor.syncRecentThoughts([thought], into: &ledger, now: now.addingTimeInterval(600))
        let stored = ledger.events["thought:t-refl"]
        XCTAssertEqual(stored?.addressedRecords.count, 1)
        XCTAssertEqual(stored?.addressedRecords.first?.surface, .today)
        XCTAssertTrue(ledger.activeEvents(for: .discovery, now: now, calendar: cal).isEmpty)
    }

    // 3. 共用蒸馏底座：隔离房租等刚性固定支出，并过滤单次瞬时想法
    func testDistiller_ExcludesRigidBillsAndSingleShotTransientThoughts() {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 10, calendar: cal)

        let finance = [
            FinanceFeatureInput(id: "r1", note: "房租", categoryName: "居住", occurredAt: makeDate(day: 1, calendar: cal), isMidnightDefault: false, amount: 5000),
            FinanceFeatureInput(id: "r2", note: "房租", categoryName: "居住", occurredAt: now.addingTimeInterval(-35 * 86_400), isMidnightDefault: false, amount: 5000),
            FinanceFeatureInput(id: "c1", note: "咖啡", categoryName: "饮品", occurredAt: makeDate(day: 2, hour: 15, calendar: cal), isMidnightDefault: false, amount: 25),
            FinanceFeatureInput(id: "c2", note: "咖啡", categoryName: "饮品", occurredAt: makeDate(day: 4, hour: 15, calendar: cal), isMidnightDefault: false, amount: 28),
            FinanceFeatureInput(id: "p1", note: "帮同事代买", categoryName: "餐饮", occurredAt: makeDate(day: 5, hour: 12, calendar: cal), isMidnightDefault: false, amount: 60),
        ]
        let thoughts = [
            ThoughtFeatureInput(id: "t_transient", text: "今天堵车好累", createdAt: makeDate(day: 5, hour: 20, calendar: cal)),
            ThoughtFeatureInput(id: "t_refl", text: "计划周末把桌面整理一遍", createdAt: makeDate(day: 4, hour: 21, calendar: cal)),
        ]

        let packet = HoloLifeFeatureDistiller.distill(
            now: now, calendar: cal, finance: finance, sleep: [], steps: [], activeMinutes: [],
            habits: [], thoughts: thoughts, tasks: [], goals: [], profileMarkdown: nil
        )
        XCTAssertEqual(packet.finance.excludedProxyOrOrgCount, 1)
        XCTAssertFalse(packet.finance.recurringConcepts.contains { $0.concept == "房租" })
        XCTAssertTrue(packet.finance.recurringConcepts.contains { $0.concept == "咖啡" })
        // 2026-12-14 取消关键词硬删想法：保留完整带日期时间轴交给 AI 语义区分偶发吐槽与反复模式
        XCTAssertTrue(packet.thoughts.contains { $0.excerpt.contains("堵车好累") })
        XCTAssertTrue(packet.thoughts.contains { $0.excerpt.contains("桌面整理") })
    }

    // 4. 共用蒸馏底座：保留带有长期频次特征的想法进入长期画像与发现
    func testDistiller_PreservesRecurringPatternThoughtForLongTermPortrait() {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 10, calendar: cal)
        let packet = HoloLifeFeatureDistiller.distill(
            now: now, calendar: cal, finance: [], sleep: [], steps: [], activeMinutes: [],
            habits: [],
            thoughts: [
                ThoughtFeatureInput(id: "t_rec", text: "最近晚上总睡不着，白天特别困", createdAt: makeDate(day: 4, calendar: cal))
            ],
            tasks: [], goals: [], profileMarkdown: nil
        )
        XCTAssertEqual(packet.thoughts.count, 1)
        XCTAssertTrue(packet.thoughts.first?.excerpt.contains("总睡不着") == true)
    }

    // 5. 「一个发现」防撞车：已在 Today 72h 内承接过的开放反思不进入 Discovery userIntents
    func testDiscoveryCandidateBuilder_SkipsEventsAlreadyAddressedOnToday() throws {
        let cal = makeCalendar()
        let eventAt = makeDate(day: 5, hour: 21, calendar: cal)
        let now = makeDate(day: 6, hour: 10, calendar: cal)

        var ledger = HoloShortTermEventLedger()
        ledger.upsertEvent(
            id: "thought:t1",
            sourceDomain: "thought",
            kind: .openReflection,
            summary: "想把晚上玩手机的时间收一收",
            occurredAt: eventAt
        )
        ledger.markAddressed(eventID: "thought:t1", surface: .today, now: now, calendar: cal)

        let packet = CrossDomainFeaturePacket(
            schemaVersion: 1,
            generatedAtISO: "2026-12-06T02:00:00Z",
            finance: FinanceFeatureSummary(windowDays: 180, totalTransactions: 5, excludedProxyOrOrgCount: 0, recurringConcepts: []),
            health: HealthFeatureSummary(
                sleep: SleepFeatureSummary(coverage: .none, recentDaysWithData: 0, recentWindowDays: 14, recentAvgHours: nil, baselineAvgHours: nil, durationDeltaMinutes: nil, recentAvgBedtimeHHMM: nil, baselineAvgBedtimeHHMM: nil, bedtimeShiftMinutes: nil, lateSleepRatio: nil, shortSleepRatio: nil),
                activity: ActivityFeatureSummary(coverage: .none, recentDaysWithData: 0, recentWindowDays: 14, recentAvgSteps: nil, baselineAvgSteps: nil, stepsChangePercent: nil, recentAvgActiveMinutes: nil, baselineAvgActiveMinutes: nil, activeMinutesChangePercent: nil)
            ),
            habits: HabitFeatureSummary(checkins: [], numerics: []),
            thoughts: [
                ThoughtExcerptFeature(daysAgo: 1, excerpt: "想把晚上玩手机的时间收一收"),
                ThoughtExcerptFeature(daysAgo: 5, excerpt: "准备下周恢复慢跑习惯")
            ],
            recentTasks: [],
            activeGoals: [],
            profileSummary: nil,
            confirmedLegacyMemories: [],
            anomalies: [
                CrossDomainAnomalySignal(code: "habit_drop", domain: "habit", summary: "习惯「阅读」近21天打卡回落（10次→2次）")
            ]
        )

        var portrait = PortraitStore()
        portrait.entries["p1"] = PortraitEntry(key: "p1", dimension: .identity, confidence: .confirmed, statement: "工作日早起", evidenceSummary: "记录", sourceDomains: ["habit"], usageHint: "", updatedAt: now, isUserConfirmed: true)
        portrait.entries["p2"] = PortraitEntry(key: "p2", dimension: .longTermPattern, confidence: .confirmed, statement: "下午常买咖啡", evidenceSummary: "记录", sourceDomains: ["finance"], usageHint: "", updatedAt: now, isUserConfirmed: true)

        let out = try XCTUnwrap(DiscoveryInsightCandidateBuilder.build(
            portraitStore: portrait,
            featurePacket: packet,
            proposals: [],
            recentTopics: [],
            rejectedAngles: [],
            now: now,
            shortTermLedger: ledger
        ))

        XCTAssertFalse(out.packet.userIntents.contains { $0.text.contains("玩手机") })
        XCTAssertTrue(out.packet.userIntents.contains { $0.text.contains("恢复慢跑") })
    }

    // 6. 长期黑名单跨端透传：「今天」用户点过「不适用我」后，「一个发现」自动带入 rejectedAngles
    func testDiscoveryCandidateBuilder_InheritsRejectedPortraitStatementsFromToday() throws {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 10, calendar: cal)

        var portrait = PortraitStore()
        portrait.entries["p1"] = PortraitEntry(key: "p1", dimension: .identity, confidence: .confirmed, statement: "习惯早起", evidenceSummary: "记录", sourceDomains: ["habit"], usageHint: "", updatedAt: now, isUserConfirmed: true)
        portrait.entries["p2"] = PortraitEntry(key: "p2", dimension: .longTermPattern, confidence: .confirmed, statement: "每周运动", evidenceSummary: "记录", sourceDomains: ["habit"], usageHint: "", updatedAt: now, isUserConfirmed: true)
        portrait.entries["p3"] = PortraitEntry(key: "p3", dimension: .preference, confidence: .confirmed, statement: "偏好安静", evidenceSummary: "记录", sourceDomains: ["profile"], usageHint: "", updatedAt: now, isUserConfirmed: true)
        portrait.rejectedBlacklist.append(PortraitRejectedItem(
            key: "today_rule_vit",
            statement: "午间补服 2 粒维生素",
            reason: "物品在家",
            rejectedAt: now
        ))

        let emptyPacket = CrossDomainFeaturePacket(
            schemaVersion: 1, generatedAtISO: "2026-12-06T02:00:00Z",
            finance: FinanceFeatureSummary(windowDays: 180, totalTransactions: 0, excludedProxyOrOrgCount: 0, recurringConcepts: []),
            health: HealthFeatureSummary(
                sleep: SleepFeatureSummary(coverage: .none, recentDaysWithData: 0, recentWindowDays: 14, recentAvgHours: nil, baselineAvgHours: nil, durationDeltaMinutes: nil, recentAvgBedtimeHHMM: nil, baselineAvgBedtimeHHMM: nil, bedtimeShiftMinutes: nil, lateSleepRatio: nil, shortSleepRatio: nil),
                activity: ActivityFeatureSummary(coverage: .none, recentDaysWithData: 0, recentWindowDays: 14, recentAvgSteps: nil, baselineAvgSteps: nil, stepsChangePercent: nil, recentAvgActiveMinutes: nil, baselineAvgActiveMinutes: nil, activeMinutesChangePercent: nil)
            ),
            habits: HabitFeatureSummary(checkins: [], numerics: []),
            thoughts: [], recentTasks: [], activeGoals: [], profileSummary: nil, confirmedLegacyMemories: [], anomalies: []
        )

        let out = try XCTUnwrap(DiscoveryInsightCandidateBuilder.build(
            portraitStore: portrait,
            featurePacket: emptyPacket,
            proposals: [],
            recentTopics: [],
            rejectedAngles: ["old-angle"],
            now: now
        ))

        XCTAssertTrue(out.packet.rejectedAngles.contains("old-angle"))
        XCTAssertTrue(out.packet.rejectedAngles.contains("午间补服  粒维生素"))
    }

    // 7. 双向反馈同步：画像页或「今天」否决规则后，失效今日缓存确保同步清理
    func testBidirectionalFeedback_PortraitRejectInvalidatesTodayCache() throws {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 10, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FusionCacheSync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: cal)
        var cache = HoloTodayBriefCacheStore()
        cache.recordsByKey["\(dayKey)|default"] = HoloTodayBriefRecord(
            dayKey: dayKey, userNote: nil, source: .aiFlash, generatedAt: now,
            payload: HoloTodayBriefPayload(schemaVersion: 1, openingLine: "测试", items: [], avoidNote: nil),
            referencedEventIDs: []
        )
        try cache.save(to: dir)

        HoloTodayBriefCacheStore.invalidateToday(directory: dir, now: now, calendar: cal)
        let after = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey)
        XCTAssertTrue(after.recordsByKey.isEmpty)
    }

    // 8. 发现卡点「不太准」并成功写入画像黑名单时，同步失效当日 Today 缓存
    @MainActor
    func testDiscoveryReject_InvalidatesTodayCacheWhenPortraitSaved() throws {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 10, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiscoveryCacheInvalidate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var portrait = PortraitStore()
        portrait.entries["p_ref"] = PortraitEntry(
            key: "p_ref", dimension: .crossDomainInsight, confidence: .inferred,
            statement: "推测习惯", evidenceSummary: "记录", sourceDomains: ["habit"],
            usageHint: "", updatedAt: now, isUserConfirmed: false
        )
        try portrait.save(to: dir)

        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: cal)
        var cache = HoloTodayBriefCacheStore()
        cache.recordsByKey["\(dayKey)|default"] = HoloTodayBriefRecord(
            dayKey: dayKey, userNote: nil, source: .aiFlash, generatedAt: now,
            payload: HoloTodayBriefPayload(schemaVersion: 1, openingLine: "旧编排", items: [], avoidNote: nil),
            referencedEventIDs: []
        )
        try cache.save(to: dir)

        let suite = "fusion-discovery-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let topicStore = DiscoveryTopicStore(defaults: defaults)

        let draft = InsightDraft.Selected(
            angleKey: "angle-1",
            headline: "顺便看看作息变化",
            insight: "推测习惯需要调整，近期记录出现了明显波动。",
            evidence: [.init(refId: "p_ref", template: "来自长期观察线索")],
            prompt: "要不要调整一下节奏",
            criteria: ["D1", "D2"],
            sourceDomains: ["habit"]
        )
        var card = try DiscoveryInsightCardBuilder.build(
            selected: draft, slots: SlotValueTable(), portraitIds: ["p_ref"], now: now
        )
        card.topicKey = "angle-1"
        card.angleKey = "angle-1"
        card.portraitRefs = ["p_ref"]
        topicStore.enqueue(card)

        let outcome = DiscoveryInsightFeedbackBridge.reject(card: card, now: now, directory: dir, topicStore: topicStore)
        XCTAssertEqual(outcome, DiscoveryInsightFeedbackBridge.Outcome.rejected(angleKey: "angle-1", portraitKeys: ["p_ref"]))

        let cacheAfter = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey)
        XCTAssertTrue(cacheAfter.recordsByKey.isEmpty)
    }

    // 9. 坏习惯下降不触发"想坚持坏习惯"意图 + 纯特征发现卡否决也写黑名单且失效 Today 缓存
    @MainActor
    func testHardening_BadHabitDropIgnoredAndPureFeatureDiscoveryRejectClosesLoop() throws {
        let cal = makeCalendar()
        let now = makeDate(day: 6, hour: 10, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FusionPureReject-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 坏习惯「熬夜刷手机」近21天次数从 12 次降到 2 次（这是好转，绝不能当成"想坚持熬夜刷手机"）
        var habitInputs: [HabitFeatureInput] = []
        for idx in 0..<12 {
            let dt = cal.date(byAdding: .day, value: -(25 + idx), to: now) ?? now
            habitInputs.append(HabitFeatureInput(
                habitID: "h_bad_phone", habitName: "熬夜刷手机", isNumeric: false, unit: nil,
                isPaused: false, date: dt, isCompleted: true, numericValue: nil, isBadHabit: true
            ))
        }
        for idx in 0..<2 {
            let dt = cal.date(byAdding: .day, value: -(2 + idx), to: now) ?? now
            habitInputs.append(HabitFeatureInput(
                habitID: "h_bad_phone", habitName: "熬夜刷手机", isNumeric: false, unit: nil,
                isPaused: false, date: dt, isCompleted: true, numericValue: nil, isBadHabit: true
            ))
        }
        let distilledPacket = HoloLifeFeatureDistiller.distill(
            now: now, calendar: cal, finance: [], sleep: [], steps: [], activeMinutes: [],
            habits: habitInputs, thoughts: [], tasks: [], goals: [], profileMarkdown: nil
        )
        XCTAssertFalse(distilledPacket.anomalies.contains { $0.code == "habit_drop" })

        var portrait = PortraitStore()
        portrait.entries["p1"] = PortraitEntry(key: "p1", dimension: .identity, confidence: .confirmed, statement: "规律记录", evidenceSummary: "记录", sourceDomains: ["habit"], usageHint: "", updatedAt: now, isUserConfirmed: true)
        portrait.entries["p2"] = PortraitEntry(key: "p2", dimension: .preference, confidence: .confirmed, statement: "喜欢早睡", evidenceSummary: "记录", sourceDomains: ["habit"], usageHint: "", updatedAt: now, isUserConfirmed: true)
        try portrait.save(to: dir)

        if let built = DiscoveryInsightCandidateBuilder.build(
            portraitStore: portrait, featurePacket: distilledPacket,
            proposals: [], recentTopics: [], rejectedAngles: [], now: now
        ) {
            XCTAssertFalse(built.packet.userIntents.contains { $0.text.contains("熬夜刷手机") })
        }

        // 纯特征发现卡（无 portraitRefs）点「不太准」→ 同样写黑名单并失效 Today 缓存
        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: cal)
        var cache = HoloTodayBriefCacheStore()
        cache.recordsByKey["\(dayKey)|default"] = HoloTodayBriefRecord(
            dayKey: dayKey, userNote: nil, source: .aiFlash, generatedAt: now,
            payload: HoloTodayBriefPayload(schemaVersion: 1, openingLine: "旧编排", items: [], avoidNote: nil),
            referencedEventIDs: []
        )
        try cache.save(to: dir)

        let suite = "fusion-pure-reject-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let topicStore = DiscoveryTopicStore(defaults: defaults)

        let pureDraft = InsightDraft.Selected(
            angleKey: "pure-feature-angle",
            headline: "午后常喝冰美式",
            insight: "每次工作一忙就会想点一杯冰美式。",
            evidence: [.init(refId: "f_coffee", template: "近期工作日下午多次购入冰美式")],
            prompt: "明天试试先喝一杯温水",
            criteria: ["D1"],
            sourceDomains: ["finance"]
        )
        var card = try DiscoveryInsightCardBuilder.build(
            selected: pureDraft, slots: SlotValueTable(), portraitIds: [], now: now
        )
        card.topicKey = "pure-feature-angle"
        card.angleKey = "pure-feature-angle"
        card.portraitRefs = nil
        topicStore.enqueue(card)
        let outcome = DiscoveryInsightFeedbackBridge.reject(card: card, now: now, directory: dir, topicStore: topicStore)
        XCTAssertEqual(outcome, .rejected(angleKey: "pure-feature-angle", portraitKeys: []))

        let reloadedPortrait = PortraitStore.load(directory: dir)
        XCTAssertTrue(reloadedPortrait.rejectedBlacklist.contains { $0.statement.contains("冰美式") })
        XCTAssertTrue(HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey).recordsByKey.isEmpty)
    }

    // 10. 跨消费面同源改写匹配：Discovery 改写后的文案仍能精准触发 72h 短期事件防重锁
    func testCrossSurfaceTextMatcher_DetectsParaphrasedReflection() {
        let summary = "昨晚加班堵车回家心情特别累，今天不想硬撑"
        let paraphrased = "昨夜加班路上堵车折腾了一晚，今天先放慢节奏"
        let unrelated = "周末想约朋友去公园逛一逛"
        XCTAssertTrue(HoloShortTermEventLedger.text(paraphrased, referencesSummary: summary))
        XCTAssertFalse(HoloShortTermEventLedger.text(unrelated, referencesSummary: summary))
    }

    // 11. 删除想法或设「不参与 AI」后全量同步即刻清出本地短期账本，单条快记则不覆盖其他想法
    func testIngestor_PurgesDeletedOrHiddenThoughtsAndSingleIngestPreservesOthers() {
        let cal = makeCalendar()
        let t1 = makeDate(day: 5, hour: 20, calendar: cal)
        let t2 = makeDate(day: 6, hour: 9, calendar: cal)
        let now = makeDate(day: 6, hour: 10, calendar: cal)

        var ledger = HoloShortTermEventLedger()
        let first = ThoughtFeatureInput(id: "keep_1", text: "想把书桌重新理顺", createdAt: t1)
        let hidden = ThoughtFeatureInput(id: "hidden_2", text: "一条后来设为不参与AI的想法", createdAt: t1)
        HoloShortTermEventIngestor.syncRecentThoughts([first, hidden], into: &ledger, now: now)
        XCTAssertNotNil(ledger.events["thought:keep_1"])
        XCTAssertNotNil(ledger.events["thought:hidden_2"])

        // 底部快记单条写入不得误删已有 keep_1 / hidden_2
        let quick = ThoughtFeatureInput(id: "quick_3", text: "准备晚上试试新的呼吸练习", createdAt: t2)
        HoloShortTermEventIngestor.ingestSingleThought(quick, into: &ledger, now: now)
        XCTAssertNotNil(ledger.events["thought:keep_1"])
        XCTAssertNotNil(ledger.events["thought:quick_3"])

        // 下一次全量同步可见列表不再含 hidden_2（已删除或设不参与AI）→ 即刻清出账本
        HoloShortTermEventIngestor.syncRecentThoughts([first, quick], into: &ledger, now: now)
        XCTAssertNil(ledger.events["thought:hidden_2"])
        XCTAssertNotNil(ledger.events["thought:keep_1"])
        XCTAssertNotNil(ledger.events["thought:quick_3"])
    }
}
