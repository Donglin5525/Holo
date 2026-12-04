import SwiftUI
import XCTest
@testable import Holo

/// 验证 `MemoryInsightContextBuilder.effectivePeriodRange` 的周期回退范围正确性。
///
/// 背景：当本周期天数不足阈值（周 3 天、月 7 天）时会回退到上一周期。
/// 旧实现里 `periodRange` 用 `min(start.addingDays(N), referenceDate)` 截断 end，
/// 本意是「本期不超过今天」。但回退逻辑传入的 `referenceDate` 是上一周期内的日期，
/// 会把上一周期的 end 错误截断到上一周期起点，导致回退后的范围只剩 1 天。
/// 星图、AI 洞察、首页日程都依赖此 range，错配时表现为「周期内无数据」。
///
/// 修复后 `periodRange` 的截断上限改为 `now`（默认今天），与 `referenceDate` 解耦，
/// 回退到历史周期时能返回完整的历史周期范围。这里通过显式注入 `now` 让测试确定、
/// 不依赖真实运行日。
final class MemoryInsightContextBuilderPeriodRangeTests: XCTestCase {

    // MARK: - Weekly 回退（核心：周一触发，星图空白根因）

    func testWeeklyFallbackOnMondayCoversFullPreviousWeek() {
        // 假设今天是 2026-06-22（周一）：本周 daySpan=0 < 阈值 3，应回退到上一周
        let monday = makeDate(year: 2026, month: 6, day: 22)
        let result = MemoryInsightContextBuilder.effectivePeriodRange(
            periodType: .weekly,
            referenceDate: monday,
            now: monday
        )

        XCTAssertTrue(result.isFallback, "周一当周天数不足，应回退到上一周")

        // 上一周应为 06-15(周一) ~ 06-21(周日)，完整 7 天
        XCTAssertEqual(result.start, makeDate(year: 2026, month: 6, day: 15))
        XCTAssertEqual(
            result.end,
            makeDate(year: 2026, month: 6, day: 21),
            "回退后的上一周应覆盖到周日，而非被截断到上周一"
        )

        let span = Calendar.current.dateComponents([.day], from: result.start, to: result.end).day
        XCTAssertEqual(span, 6, "上一周 start→end 应间隔 6 天（覆盖 7 个自然日），而非 0 天")
    }

    func testWeeklyNoFallbackOnThursday() {
        // 假设今天是 2026-06-25（周四）：本周 daySpan=3 >= 阈值 3，不应回退
        let thursday = makeDate(year: 2026, month: 6, day: 25)
        let result = MemoryInsightContextBuilder.effectivePeriodRange(
            periodType: .weekly,
            referenceDate: thursday,
            now: thursday
        )

        XCTAssertFalse(result.isFallback, "周四当周天数足够，不应回退")
        XCTAssertEqual(result.start, makeDate(year: 2026, month: 6, day: 22))
        XCTAssertEqual(result.end, makeDate(year: 2026, month: 6, day: 25))
    }

    // MARK: - Monthly 回退（同 bug 在月度的体现）

    func testMonthlyFallbackOnFirstDayCoversFullPreviousMonth() {
        // 假设今天是 2026-06-01（月初）：本月 daySpan=0 < 阈值 7，应回退到 5 月
        let firstDay = makeDate(year: 2026, month: 6, day: 1)
        let result = MemoryInsightContextBuilder.effectivePeriodRange(
            periodType: .monthly,
            referenceDate: firstDay,
            now: firstDay
        )

        XCTAssertTrue(result.isFallback, "月初本月天数不足，应回退到上月")

        // 上月（5 月）应为 05-01 ~ 05-31，完整覆盖
        XCTAssertEqual(result.start, makeDate(year: 2026, month: 5, day: 1))
        XCTAssertEqual(
            result.end,
            makeDate(year: 2026, month: 5, day: 31),
            "回退后的上月应覆盖到月末，而非被截断到 05-01"
        )
    }

    func testMonthlyNoFallbackMidMonth() {
        // 假设今天是 2026-06-15：本月 daySpan=14 >= 阈值 7，不应回退
        let midMonth = makeDate(year: 2026, month: 6, day: 15)
        let result = MemoryInsightContextBuilder.effectivePeriodRange(
            periodType: .monthly,
            referenceDate: midMonth,
            now: midMonth
        )

        XCTAssertFalse(result.isFallback)
        XCTAssertEqual(result.start, makeDate(year: 2026, month: 6, day: 1))
        XCTAssertEqual(result.end, makeDate(year: 2026, month: 6, day: 15))
    }

    // MARK: - 辅助

    /// 构造确定性的本地时区当天 0 点日期，避免依赖「今天」。
    private func makeDate(year: Int, month: Int, day: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = Calendar.current.date(from: components) else {
            XCTFail("无法构造测试日期 \(year)-\(month)-\(day)")
            return Date()
        }
        return Calendar.current.startOfDay(for: date)
    }
}

// MARK: - 健康信号（就寝折算口径）

/// lateBedtime 信号回归：均值曾做 %1440 还原后与 >1500 比较，值域压回 0-1439
/// 恒假，信号自上线从未触发（10-14 东林实锤天天 1 点后睡仍无健康解读）。
/// 本组锁死「折算口径均值（凌晨 1:00=1500）」与信号门槛的对应关系。
final class MemoryInsightHealthSignalTests: XCTestCase {

    private let cal = Calendar.current

    private func bedTime(_ hour: Int, _ minute: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 10, day: 8, hour: hour, minute: minute))
            ?? Date(timeIntervalSince1970: 0)
    }

    private func detail(bedtime hour: Int, _ minute: Int) -> HealthSleepDetail {
        HealthSleepDetail(
            date: bedTime(12, 0),
            totalHours: 7,
            coreHours: nil, deepHours: nil, remHours: nil, awakeHours: nil,
            inBedHours: 7.5,
            bedtime: bedTime(hour, minute),
            wakeTime: bedTime(8, 0),
            interruptionCount: nil
        )
    }

    func testFoldConvertsPostMidnightBedtimeTo1440Plus() {
        let minutes = MemoryInsightContextBuilder.bedtimeFoldMinutes(
            from: [detail(bedtime: 1, 30)], calendar: cal
        )
        XCTAssertEqual(minutes, [1530], "凌晨 1:30 应折算为 24 点 + 90 = 1530")
    }

    func testFoldKeepsEveningBedtimeAsIs() {
        let minutes = MemoryInsightContextBuilder.bedtimeFoldMinutes(
            from: [detail(bedtime: 23, 30)], calendar: cal
        )
        XCTAssertEqual(minutes, [1410], "23:30 保持 1410 不折算")
    }

    func testFoldExcludesDaytimeNapSamples() {
        let minutes = MemoryInsightContextBuilder.bedtimeFoldMinutes(
            from: [detail(bedtime: 14, 0), detail(bedtime: 0, 30)], calendar: cal
        )
        XCTAssertEqual(minutes, [1470], "白天小睡样本剔除，只留凌晨 0:30 → 1470")
    }

    func testFoldSkipsNightsWithoutBedtime() {
        let noBedtime = HealthSleepDetail(
            date: bedTime(12, 0), totalHours: 7,
            coreHours: nil, deepHours: nil, remHours: nil, awakeHours: nil,
            inBedHours: nil, bedtime: nil, wakeTime: nil, interruptionCount: nil
        )
        XCTAssertTrue(
            MemoryInsightContextBuilder.bedtimeFoldMinutes(from: [noBedtime], calendar: cal).isEmpty,
            "无就寝时刻数据（如无 Apple Watch）不产出样本"
        )
    }

    func testLateBedtimeSignalFiresForAveragePastOneAM() {
        // 天天凌晨 1:30 睡：均值 1530（修复前 %1440 还原为 90，90 > 1500 恒假）
        let signal = MemoryInsightContextBuilder.lateBedtimeSignal(averageBedtimeMinutes: 1530)
        XCTAssertEqual(signal?.type, "lateBedtime")
        XCTAssertEqual(signal?.title, "就寝偏晚")
        XCTAssertEqual(signal?.evidence, ["平均就寝约 1 点30 分"])
    }

    func testLateBedtimeSignalFiresJustPastThreshold() {
        XCTAssertNotNil(MemoryInsightContextBuilder.lateBedtimeSignal(averageBedtimeMinutes: 1_501))
    }

    func testLateBedtimeSignalSilentAtOneAMOrEarlier() {
        XCTAssertNil(MemoryInsightContextBuilder.lateBedtimeSignal(averageBedtimeMinutes: 1_500), "凌晨 1:00 整是门槛内")
        XCTAssertNil(MemoryInsightContextBuilder.lateBedtimeSignal(averageBedtimeMinutes: 1_410), "23:30 就寝不触发")
        XCTAssertNil(MemoryInsightContextBuilder.lateBedtimeSignal(averageBedtimeMinutes: 1_470), "平均凌晨 0:30 不触发")
        XCTAssertNil(MemoryInsightContextBuilder.lateBedtimeSignal(averageBedtimeMinutes: nil))
    }

    func testMixedScheduleAveragesAcrossMidnight() {
        // 23:30（1410）与 凌晨 3:00（180+1440=1620）平均 = 1515 → 触发；
        // 若不做折算直接算术平均会得约 12:00 的假象（跨午夜平均失真的原始动机）
        let minutes = MemoryInsightContextBuilder.bedtimeFoldMinutes(
            from: [detail(bedtime: 23, 30), detail(bedtime: 3, 0)], calendar: cal
        )
        let avg = minutes.reduce(0, +) / minutes.count
        XCTAssertEqual(avg, 1_515)
        XCTAssertNotNil(MemoryInsightContextBuilder.lateBedtimeSignal(averageBedtimeMinutes: avg))
    }
}

@MainActor
final class HoloMemoryPendingMergerTests: XCTestCase {

    private let baseNow = Date(timeIntervalSince1970: 1_764_600_000)

    func testEmptyInputsReturnZeroAndNoMore() {
        let merged = HoloMemoryPendingMerger.merge(
            portraitStore: PortraitStore(),
            worthConfirming: [],
            now: baseNow
        )
        XCTAssertTrue(merged.recommendedItems.isEmpty)
        XCTAssertTrue(merged.allItems.isEmpty)
        XCTAssertNil(merged.clarification)
        XCTAssertEqual(merged.badgeCount, 0)
        XCTAssertFalse(merged.hasMore)
    }

    func testMergeOrdersCrossDomainPortraitFirstAndSeparatesCooledKnowledge() {
        var store = PortraitStore()
        store.entries["recent_work"] = makePortrait(
            key: "recent_work",
            dimension: .recentState,
            statement: "近期高频加班",
            updatedAt: baseNow.addingTimeInterval(-100)
        )
        store.entries["cross_coffee"] = makePortrait(
            key: "cross_coffee",
            dimension: .crossDomainInsight,
            statement: "下午喝咖啡常伴随晚睡",
            updatedAt: baseNow.addingTimeInterval(-500)
        )
        store.entries["confirmed_cat"] = makePortrait(
            key: "confirmed_cat",
            dimension: .identity,
            confidence: .confirmed,
            statement: "养猫",
            isUserConfirmed: true,
            updatedAt: baseNow
        )
        store.clarifications["gift_drop"] = PortraitClarification(
            key: "gift_drop",
            question: "最近减少了送礼支出，是社交圈子变了，还是单纯想省点钱？",
            reason: "消费变化",
            createdAt: baseNow
        )

        let activeKnowledge = makeKnowledge(
            id: "k_active",
            statement: "「猫咪换水」习惯进行中，期间有反复",
            lastUpdatedAt: baseNow.addingTimeInterval(-50)
        )
        let cooledKnowledge = makeKnowledge(
            id: "k_cooled",
            statement: "「健身」习惯进行中，期间有反复",
            cooldownUntil: baseNow.addingTimeInterval(86_400),
            lastUpdatedAt: baseNow.addingTimeInterval(-20)
        )

        let merged = HoloMemoryPendingMerger.merge(
            portraitStore: store,
            worthConfirming: [activeKnowledge, cooledKnowledge],
            recommendationLimit: 3,
            now: baseNow
        )

        XCTAssertEqual(
            merged.recommendedItems.map(\.id),
            ["portrait:cross_coffee", "portrait:recent_work", "knowledge:k_active"],
            "跨模块洞察排最前，其次其他推测画像，再次未冷却的知识候选；已确认画像与冷却中知识不进入推荐区"
        )
        XCTAssertEqual(
            merged.allItems.map(\.id),
            ["portrait:cross_coffee", "portrait:recent_work", "knowledge:k_active", "knowledge:k_cooled"]
        )
        XCTAssertTrue(merged.hasMore)
        XCTAssertEqual(merged.clarification?.key, "gift_drop")
        XCTAssertEqual(merged.badgeCount, 5, "4 条待确认卡片 + 1 条追问 = 5")
    }

    func testDeduplicatesPortraitAlreadyBridgedIntoWorthConfirming() {
        var store = PortraitStore()
        store.entries["sleep_late"] = makePortrait(
            key: "sleep_late",
            dimension: .recentState,
            statement: "近期晚睡偏多",
            updatedAt: baseNow
        )
        store.entries["night_snack"] = makePortrait(
            key: "night_snack",
            dimension: .longTermPattern,
            statement: "加班后常在深夜点外卖",
            updatedAt: baseNow.addingTimeInterval(-10)
        )

        let bridgedByAlias = makeKnowledge(
            id: "k_bridged",
            statement: "另一套说法但同别名",
            legacyAliases: ["portrait-sleep_late"],
            lastUpdatedAt: baseNow
        )
        let bridgedByStatement = makeKnowledge(
            id: "k_same_text",
            statement: "加班后常在深夜点外卖",
            lastUpdatedAt: baseNow.addingTimeInterval(-20)
        )

        let merged = HoloMemoryPendingMerger.merge(
            portraitStore: store,
            worthConfirming: [bridgedByAlias, bridgedByStatement],
            now: baseNow
        )

        XCTAssertEqual(merged.allItems.map(\.id), ["knowledge:k_bridged", "knowledge:k_same_text"])
        XCTAssertEqual(merged.badgeCount, 2, "已桥接进知识库的画像不重复计入卡片或角标")
    }

    func testUnifiedWorthConfirmingCardsRenderInMixedState() throws {
        let portrait = makePortrait(
            key: "cross_coffee",
            dimension: .crossDomainInsight,
            statement: "下午喝咖啡的日子里，入睡时间普遍推迟约一小时",
            evidenceSummary: "近 4 周 11 次下午咖啡消费后有 9 晚超过零点入睡",
            updatedAt: baseNow
        )
        let knowledge = makeKnowledge(
            id: "k_overtime",
            statement: "用户近期处于高强度加班阶段，且该状态已持续一段时间并伴随明显的生理与心理疲惫感。",
            eventCount: 47,
            windowWeeks: 15,
            lastUpdatedAt: baseNow
        )
        let clarification = PortraitClarification(
            key: "gift_drop",
            question: "最近减少了送礼支出，是社交圈子变了，还是单纯想省点钱？",
            reason: "近 60 天送礼支出明显下降",
            createdAt: baseNow
        )

        let preview = VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HoloMemoryWorthConfirmingCard(
                portrait: portrait,
                onConfirm: {},
                onInaccurate: {}
            )
            HoloMemoryWorthConfirmingCard(
                knowledge: knowledge,
                onConfirm: {},
                onCorrect: {},
                onInaccurate: {},
                onDefer: {}
            )
            HoloMemoryClarificationCard(
                clarification: clarification,
                onOpenChat: {},
                onIgnore: {}
            )
        }
        .padding(HoloSpacing.page)
        .frame(width: 393)
        .background(Color.holoToolBackground)

        #if canImport(UIKit)
        let renderer = ImageRenderer(content: preview)
        renderer.scale = 2.0
        let image = try XCTUnwrap(renderer.uiImage, "统一待确认卡片混合态必须正常渲染")
        XCTAssertGreaterThan(image.size.width, 300)
        XCTAssertGreaterThan(image.size.height, 300)
        #endif
    }

    // MARK: - Fixtures

    private func makePortrait(
        key: String,
        dimension: PortraitDimension,
        confidence: PortraitConfidence = .inferred,
        statement: String,
        evidenceSummary: String = "近 3 周多条记录一致",
        isUserConfirmed: Bool = false,
        updatedAt: Date
    ) -> PortraitEntry {
        PortraitEntry(
            key: key,
            dimension: dimension,
            confidence: confidence,
            statement: statement,
            evidenceSummary: evidenceSummary,
            sourceDomains: ["finance", "health"],
            usageHint: "",
            updatedAt: updatedAt,
            isUserConfirmed: isUserConfirmed
        )
    }

    private func makeKnowledge(
        id: String,
        statement: String,
        eventCount: Int = 12,
        windowWeeks: Int = 4,
        cooldownUntil: Date? = nil,
        legacyAliases: [String] = [],
        lastUpdatedAt: Date
    ) -> HoloResolvedKnowledge {
        let semantic = HoloKnowledgeSemantic(
            subjectRef: "self",
            objectRef: id,
            relation: "trend",
            polarity: true,
            objectValue: nil,
            dimension: "habit",
            qualifiers: [],
            applicability: HoloKnowledgeApplicability(windowRule: .ongoing, conditionText: nil, exceptions: []),
            allowedUses: [.backgroundUnderstanding],
            formation: .behavioralInference,
            evidenceForm: .independentEventSet,
            displayText: statement,
            aiUseText: statement,
            prohibitedInferences: []
        )
        let snapshot = HoloKnowledgeEvidenceSnapshot(
            supportRefs: [],
            counterRefs: [],
            observationWindowFrom: lastUpdatedAt.addingTimeInterval(-Double(windowWeeks) * 7 * 86_400),
            observationWindowTo: lastUpdatedAt,
            independentEventCount: eventCount,
            coveragePercent: nil,
            counterexampleSearch: .notSearched,
            templateID: nil,
            completePeriods: nil,
            statsSummary: nil,
            sourceRevisions: [:],
            holdoutValidatedPeriods: 0,
            capturedAt: lastUpdatedAt
        )
        let revision = HoloKnowledgeRevision.make(
            semantic: semantic,
            topicLabel: statement,
            domains: [.habit],
            sensitivity: .normal,
            partition: .normal,
            evidenceSnapshot: snapshot,
            sourceAliases: legacyAliases,
            origin: HoloKnowledgeOrigin(kind: .producer, producer: "test"),
            createdAt: lastUpdatedAt
        )
        return HoloResolvedKnowledge(
            propositionID: id,
            topicID: revision.topicID,
            topicLabel: statement,
            domains: [.habit],
            partition: .normal,
            sensitivity: .normal,
            currentRevision: nil,
            proposedRevision: revision,
            confirmedSemanticDigest: nil,
            latestEvidenceSnapshot: snapshot,
            decision: .worthConfirming,
            decisionReasons: ["matureInference"],
            sourceStatus: .verified,
            allowedUses: [.sourceLinkForPreciseQuery],
            controlGeneration: 1,
            restrictingOperationIDs: [],
            cooldownUntil: cooldownUntil,
            formation: .behavioralInference,
            confirmedAt: nil,
            lastUpdatedAt: lastUpdatedAt,
            legacyAliases: legacyAliases,
            isLegacyRestricted: false
        )
    }
}
