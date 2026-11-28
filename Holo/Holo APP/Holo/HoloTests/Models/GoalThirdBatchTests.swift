//
//  GoalThirdBatchTests.swift
//  HoloTests
//
//  目标「用起来」第三批单元测试：
//  - ⑥ 目标收尾回顾卡：停滞期平台识别、达成/主动结束文案、走势降采样
//  - ⑤ 想法接住目标：意图规则正负样本、连续 3 次点 × 自动关闭、接受清零、标题提炼
//

import XCTest
@testable import Holo

@MainActor
final class GoalThirdBatchTests: XCTestCase {

    private let calendar = Calendar(identifier: .gregorian)

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var c = DateComponents(year: y, month: m, day: d, hour: 12)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return calendar.date(from: c) ?? Date(timeIntervalSince1970: 0)
    }

    // MARK: - ⑥ 收尾回顾卡

    func testLongestPlateauFindsStallSegment() {
        // 1 月中旬 12 天卡在 70.1–70.2，2 月继续降到 65
        let points: [GoalPacePoint] = [
            .init(date: date(2026, 12, 1), value: 75.0),
            .init(date: date(2026, 12, 20), value: 72.0),
            .init(date: date(2027, 1, 10), value: 70.2),
            .init(date: date(2027, 1, 16), value: 70.1),
            .init(date: date(2027, 1, 22), value: 70.2),
            .init(date: date(2027, 2, 10), value: 67.0),
            .init(date: date(2027, 2, 25), value: 65.0)
        ]
        let plateau = GoalClosureService.longestPlateauSegment(points: points, calendar: calendar)
        XCTAssertNotNil(plateau)
        XCTAssertEqual(plateau?.days, 12)
        XCTAssertEqual(calendar.component(.month, from: plateau!.startDate), 1)
    }

    func testEarlyStopNarrativeStaysWarmAndFactual() {
        let text = GoalClosureService.makeNarrative(
            goalTitle: "减重到 65 kg",
            isEarlyStop: true,
            daysElapsed: 64,
            recordCount: 31,
            startValue: 75.0,
            endValue: 70.2,
            unit: "kg",
            isMoney: false,
            points: [],
            calendar: calendar
        )
        XCTAssertTrue(text.contains("70.2"))
        XCTAssertTrue(text.contains("4.8"))
        XCTAssertFalse(text.contains("放弃"))
    }

    func testSparklineDownsampleRespectsLimit() {
        let raw = (0..<40).map { Double($0) }
        let sampled = GoalClosureService.downsample(raw, maxPoints: 16)
        XCTAssertEqual(sampled.count, 16)
        XCTAssertEqual(sampled.first, 0)
        XCTAssertEqual(sampled.last, 39)
    }

    func testMaintainGoalKindExists() {
        XCTAssertEqual(GoalKind(rawValue: "maintain"), .maintain)
        XCTAssertFalse(GoalMetricSource.selectable(for: .maintain).isEmpty)
    }

    // MARK: - ⑤ 想法接住目标

    func testThoughtGoalIntentPositiveCases() {
        XCTAssertTrue(ThoughtGoalDetector.looksLikeGoalIntent("今天又被同事用日语问住了。明年一定要把日语考到 N2，每天至少背 20 个单词。"))
        XCTAssertTrue(ThoughtGoalDetector.looksLikeGoalIntent("打算今年年底前减到 65 kg，每周跑三次"))
        XCTAssertTrue(ThoughtGoalDetector.looksLikeGoalIntent("计划半年内攒 3 万块去北海道旅行"))
    }

    func testThoughtGoalIntentNegativeCases() {
        XCTAssertFalse(ThoughtGoalDetector.looksLikeGoalIntent("今天天气不错，去公园散了步"))
        XCTAssertFalse(ThoughtGoalDetector.looksLikeGoalIntent("想吃火锅"))
        XCTAssertFalse(ThoughtGoalDetector.looksLikeGoalIntent("去年已经考过了日语 N2，太开心了"))
        XCTAssertFalse(ThoughtGoalDetector.looksLikeGoalIntent("最近工作有点累，想休息一下"))
    }

    func testThoughtGoalThreeConsecutiveDismissalsAutoDisable() {
        let suiteName = "GoalThirdBatchTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let text = "明年一定要考过日语 N2，每天背 20 个单词"
        let id1 = UUID(), id2 = UUID(), id3 = UUID(), id4 = UUID()

        XCTAssertTrue(ThoughtGoalDetector.shouldOffer(thoughtID: id1, text: text, createdAt: now, now: now, defaults: defaults))
        ThoughtGoalDetector.dismiss(thoughtID: id1, defaults: defaults)
        XCTAssertFalse(ThoughtGoalDetector.shouldOffer(thoughtID: id1, text: text, createdAt: now, now: now, defaults: defaults))

        XCTAssertTrue(ThoughtGoalDetector.shouldOffer(thoughtID: id2, text: text, createdAt: now, now: now, defaults: defaults))
        ThoughtGoalDetector.dismiss(thoughtID: id2, defaults: defaults)

        XCTAssertTrue(ThoughtGoalDetector.shouldOffer(thoughtID: id3, text: text, createdAt: now, now: now, defaults: defaults))
        ThoughtGoalDetector.dismiss(thoughtID: id3, defaults: defaults)

        // 连续 3 次点 × 后，第 4 条新想法自动不再提示
        XCTAssertFalse(ThoughtGoalDetector.shouldOffer(thoughtID: id4, text: text, createdAt: now, now: now, defaults: defaults))
    }

    func testThoughtGoalSkipsOldThoughts() {
        let suiteName = "GoalThirdBatchTests.old.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)
        XCTAssertFalse(ThoughtGoalDetector.shouldOffer(
            thoughtID: UUID(),
            text: "明年一定要考过日语 N2，每天背 20 个单词",
            createdAt: tenDaysAgo,
            now: now,
            defaults: defaults
        ))
    }

    func testSuggestedTitleExtractsFirstSentence() {
        let title = ThoughtGoalDetector.suggestedTitle(from: "明年一定要把日语考到 N2。每天背 20 个单词，周末做一套真题。")
        XCTAssertEqual(title, "明年一定要把日语考到 N2")
    }
}
