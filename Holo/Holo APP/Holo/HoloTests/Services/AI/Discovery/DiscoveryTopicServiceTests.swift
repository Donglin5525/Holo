import XCTest
@testable import Holo

// 2026-12-14：旧版 DiscoveryTopicService / HoloRecordedPatternMiner / DiscoveryMemoryReviewService
// 已全面退役，本套件升级为统一理解底座与新版发现契约的核心回归测试。
final class DiscoveryTopicServiceTests: XCTestCase {

    func testQuantitativeNumeralDisciplineAllowsNaturalChinese() {
        let natural = [
            "一个人待着反而更专注",
            "一会儿就忘了打卡",
            "周二和周三晚间常断签",
            "一般都在饭后买咖啡",
            "一直想早睡但总推迟",
            "一半心思还在工作上",
        ]
        for sentence in natural {
            XCTAssertFalse(
                InsightNumberDiscipline.containsNumerals(in: sentence),
                "不应误杀自然中文：\(sentence)"
            )
        }

        let quantitative = [
            "最近三周都在晚睡",
            "昨晚只睡了六小时",
            "多喝了两杯咖啡",
            "本月多花了500元",
            "占了几分之几",
        ]
        for sentence in quantitative {
            XCTAssertTrue(
                InsightNumberDiscipline.containsNumerals(in: sentence),
                "应拦截统计数字：\(sentence)"
            )
        }
    }

    func testDistillerPreservesFullDatedThoughtsWithoutKeywordDeletion() {
        let now = Date()
        let thoughts = [
            ThoughtFeatureInput(id: "t1", text: "今天加班好累", createdAt: now.addingTimeInterval(-3600)),
            ThoughtFeatureInput(id: "t2", text: "又熬夜了，头疼", createdAt: now.addingTimeInterval(-2 * 86_400)),
            ThoughtFeatureInput(id: "t3", text: "没睡好，有点烦躁", createdAt: now.addingTimeInterval(-4 * 86_400)),
        ]
        let packet = HoloLifeFeatureDistiller.distill(
            now: now,
            finance: [],
            sleep: [],
            steps: [],
            activeMinutes: [],
            habits: [],
            thoughts: thoughts,
            tasks: [],
            goals: [],
            profileMarkdown: nil
        )
        XCTAssertEqual(packet.thoughts.count, 3)
        XCTAssertEqual(packet.thoughts.map(\.excerpt), ["今天加班好累", "又熬夜了，头疼", "没睡好，有点烦躁"])
    }

    func testDistillerUsesAuthoritativeSleepRoutineReviewWithoutHardcodedThresholds() {
        let now = Date()
        // 即使平时 00:30 睡、6.5h，只要相对个人常态无显著偏移，就不误报睡眠异常。
        let stableReview = SleepRoutineReviewInput(
            recentNightsTotal: 12,
            durationMedianHours: 6.5,
            typicalOnsetHHMM: "00:30",
            typicalWakeHHMM: "07:00",
            changes: []
        )
        let stablePacket = HoloLifeFeatureDistiller.distill(
            now: now,
            finance: [],
            sleep: [],
            steps: [],
            activeMinutes: [],
            habits: [],
            thoughts: [],
            tasks: [],
            goals: [],
            profileMarkdown: nil,
            sleepRoutineReview: stableReview
        )
        XCTAssertTrue(stablePacket.anomalies.filter { $0.domain == "health" }.isEmpty)

        // 当作息回顾检测到相对个人基线推迟 42 分钟时，精准输出 sleep_onset_later。
        let shiftedReview = SleepRoutineReviewInput(
            recentNightsTotal: 12,
            durationMedianHours: 6.8,
            typicalOnsetHHMM: "00:35",
            typicalWakeHHMM: "07:20",
            changes: [
                .init(metric: "onset", deltaMinutes: 42, recentMedian: 35, referenceMedian: 1433, sustained: true)
            ]
        )
        let shiftedPacket = HoloLifeFeatureDistiller.distill(
            now: now,
            finance: [],
            sleep: [],
            steps: [],
            activeMinutes: [],
            habits: [],
            thoughts: [],
            tasks: [],
            goals: [],
            profileMarkdown: nil,
            sleepRoutineReview: shiftedReview
        )
        XCTAssertTrue(shiftedPacket.anomalies.contains { $0.code == "sleep_onset_later" })
    }

    func testDistillerIngestsFinanceTagsAndTaskOverdueBacklog() {
        let now = Date()
        let finance = [
            FinanceFeatureInput(id: "f1", note: "下午提神", categoryName: "餐饮", occurredAt: now.addingTimeInterval(-86_400), isMidnightDefault: false, amount: 28, tags: ["瑞幸咖啡"]),
            FinanceFeatureInput(id: "f2", note: "开会前买的", categoryName: "餐饮", occurredAt: now.addingTimeInterval(-3 * 86_400), isMidnightDefault: false, amount: 29, tags: ["瑞幸咖啡"]),
            FinanceFeatureInput(id: "f3", note: "加班", categoryName: "餐饮", occurredAt: now.addingTimeInterval(-5 * 86_400), isMidnightDefault: false, amount: 32, tags: ["瑞幸咖啡"]),
        ]
        let tasks = [
            TaskFeatureInput(title: "整理季度复盘", isCompleted: false, updatedAt: now, dueDate: now.addingTimeInterval(-86_400), postponedCount: 3, listName: "工作"),
            TaskFeatureInput(title: "核对报销单", isCompleted: false, updatedAt: now, dueDate: now.addingTimeInterval(-2 * 86_400), postponedCount: 1, listName: "工作"),
            TaskFeatureInput(title: "预约体检", isCompleted: false, updatedAt: now, dueDate: now.addingTimeInterval(-3 * 86_400), postponedCount: 2, listName: "生活"),
        ]
        let packet = HoloLifeFeatureDistiller.distill(
            now: now,
            finance: finance,
            sleep: [],
            steps: [],
            activeMinutes: [],
            habits: [],
            thoughts: [],
            tasks: tasks,
            goals: [],
            profileMarkdown: nil
        )
        XCTAssertTrue(packet.finance.recurringConcepts.contains { $0.concept == "瑞幸咖啡" && $0.count == 3 })
        XCTAssertEqual(packet.taskSummary?.openOverdueCount, 3)
        XCTAssertEqual(packet.taskSummary?.topOverdueList, "工作")
        XCTAssertTrue(packet.anomalies.contains { $0.code == "task_overdue_backlog" })
    }

    func testStripNumeralsPreservesNaturalChineseGoalsAndThoughts() {
        XCTAssertEqual(DiscoveryInsightCandidateBuilder.stripNumerals("每周二去健身"), "每周二去健身")
        XCTAssertEqual(DiscoveryInsightCandidateBuilder.stripNumerals("一个人学会做饭"), "一个人学会做饭")
        XCTAssertEqual(DiscoveryInsightCandidateBuilder.stripNumerals("最近三周多花了500元"), "最近多花了")
    }

    func testAllowedDomainsFiltersFeaturesPortraitAndUserIntents() throws {
        let now = Date()
        var store = PortraitStore()
        store.entries["p_fin"] = PortraitEntry(
            key: "p_fin", dimension: .preference, confidence: .confirmed,
            statement: "偏好手冲咖啡", evidenceSummary: "高频买咖啡",
            sourceDomains: ["finance"], usageHint: "", updatedAt: now, isUserConfirmed: true
        )
        store.entries["p_hab"] = PortraitEntry(
            key: "p_hab", dimension: .longTermPattern, confidence: .confirmed,
            statement: "习惯晚间阅读", evidenceSummary: "晚间打卡",
            sourceDomains: ["habit"], usageHint: "", updatedAt: now, isUserConfirmed: true
        )
        let packet = CrossDomainFeaturePacket(
            schemaVersion: 1,
            generatedAtISO: "2026-12-14T00:00:00Z",
            finance: FinanceFeatureSummary(
                windowDays: 180, totalTransactions: 10, excludedProxyOrOrgCount: 0,
                recurringConcepts: [FinanceConceptFeature(concept: "咖啡", count: 5, spanDays: 20, recent30dCount: 5, timeOfDay: nil, dominantBand: "下午")]
            ),
            health: HealthFeatureSummary(
                sleep: SleepFeatureSummary(coverage: .none, recentDaysWithData: 0, recentWindowDays: 14, recentAvgHours: nil, baselineAvgHours: nil, durationDeltaMinutes: nil, recentAvgBedtimeHHMM: nil, baselineAvgBedtimeHHMM: nil, bedtimeShiftMinutes: nil, lateSleepRatio: nil, shortSleepRatio: nil),
                activity: ActivityFeatureSummary(coverage: .none, recentDaysWithData: 0, recentWindowDays: 14, recentAvgSteps: nil, baselineAvgSteps: nil, stepsChangePercent: nil, recentAvgActiveMinutes: nil, baselineAvgActiveMinutes: nil, activeMinutesChangePercent: nil)
            ),
            habits: HabitFeatureSummary(
                checkins: [
                    CheckinHabitTrend(name: "阅读", recent21dCount: 2, baseline21dCount: 10, total90dCount: 30, direction: "down"),
                    CheckinHabitTrend(name: "拉伸", recent21dCount: 3, baseline21dCount: 10, total90dCount: 30, direction: "down"),
                ],
                numerics: []
            ),
            thoughts: [ThoughtExcerptFeature(daysAgo: 1, excerpt: "想坚持早睡")],
            recentTasks: [],
            activeGoals: [GoalFeatureItem(title: "年底存钱", status: "active", desiredOutcome: "控制开销")],
            profileSummary: nil,
            confirmedLegacyMemories: [],
            anomalies: []
        )

        // 只授权 habit 域：finance 特征与画像、thought/goal 意图都必须被严格过滤
        let built = try XCTUnwrap(DiscoveryInsightCandidateBuilder.build(
            portraitStore: store,
            featurePacket: packet,
            recentTopics: [],
            rejectedAngles: [],
            now: now,
            allowedDomains: ["habit"]
        ))
        XCTAssertTrue(built.packet.features.allSatisfy { $0.domain == "habit" })
        XCTAssertEqual(built.packet.portrait.map(\.id), ["p_hab"])
        XCTAssertTrue(built.packet.userIntents.allSatisfy { $0.source == "habit" })
    }
}
