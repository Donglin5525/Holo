//
//  HoloTodayBriefClaimFeedbackTests.swift
//  HoloTests
//
//  今日判断短句的纠错：三种原因各自只作用于「这一个实体」，并把该短句从当天缓存里摘掉，
//  且回执文案不得许下做不到的承诺（2026-12-06 今天页重做 · 对抗评审 #3）。
//

import XCTest
@testable import Holo

@MainActor
final class HoloTodayBriefClaimFeedbackTests: XCTestCase {

    private var dir: URL!
    private let now = Date(timeIntervalSince1970: 1_796_000_000)
    private let cal = Calendar(identifier: .gregorian)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaimFeedback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private let claim = HoloTodayBriefClaim(text: "维生素这周只吃了3天", fact: "habit:h_vit")

    /// 先在当天缓存里放一条带该 claim 的简报，便于验证被摘除。
    private func seedCache() throws -> String {
        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: cal)
        var cache = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey)
        let payload = HoloTodayBriefPayload(
            schemaVersion: 2, openingLine: "维生素这周只吃了3天，其余随意。", items: [], avoidNote: nil,
            claims: [claim, .init(text: "其余随意", fact: "task:t1")])
        let key = HoloTodayBriefCacheStore.cacheKey(dayKey: dayKey, userNote: nil)
        cache.recordsByKey[key] = HoloTodayBriefRecord(
            dayKey: dayKey, userNote: nil, source: .aiFlash, generatedAt: now, payload: payload, referencedEventIDs: [])
        cache.activeKeyByDay[dayKey] = key
        try cache.save(to: dir)
        return dayKey
    }

    private func cachedClaims(_ dayKey: String) -> [HoloTodayBriefClaim] {
        HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey)
            .recordsByKey.values.first?.payload.claims ?? []
    }

    func test_notToday_skipsOnlyThatEntity_andRemovesClaimFromCache() throws {
        let dayKey = try seedCache()
        let out = HoloTodayBriefClaimFeedback.apply(.notToday, claim: claim, entityName: "维生素",
                                                    now: now, calendar: cal, storageDirectory: dir)
        XCTAssertEqual(out.message, "好，今天不再提「维生素」，明天照常。")
        XCTAssertNil(out.reviewTarget)
        let ledger = HoloShortTermEventLedger.load(directory: dir, now: now)
        XCTAssertTrue(ledger.isTemporarilySkipped(itemKey: "habit:h_vit", now: now, calendar: cal))
        XCTAssertFalse(ledger.isTemporarilySkipped(itemKey: "task:t1", now: now, calendar: cal))
        XCTAssertEqual(cachedClaims(dayKey).map(\.fact), ["task:t1"])
        XCTAssertTrue(PortraitStore.load(directory: dir).rejectedBlacklist.isEmpty, "「今天不合适」不得写长期规则")
    }

    func test_neverAgain_writesScopedLongTermRule() throws {
        let dayKey = try seedCache()
        let out = HoloTodayBriefClaimFeedback.apply(.neverAgain, claim: claim, entityName: "维生素",
                                                    now: now, calendar: cal, storageDirectory: dir)
        XCTAssertEqual(out.message, "好，之后不再就「维生素」提醒你，随时可在记忆中心恢复。")
        let blacklist = PortraitStore.load(directory: dir).rejectedBlacklist
        XCTAssertEqual(blacklist.map(\.key), ["today_rule_habit:h_vit"])
        XCTAssertTrue(blacklist[0].statement.contains("维生素"))
        XCTAssertEqual(cachedClaims(dayKey).map(\.fact), ["task:t1"])
    }

    func test_notAccurate_skipsToday_pointsToSource_andLearnsNothing() throws {
        _ = try seedCache()
        let out = HoloTodayBriefClaimFeedback.apply(.notAccurate, claim: claim, entityName: "维生素",
                                                    now: now, calendar: cal, storageDirectory: dir)
        XCTAssertEqual(out.reviewTarget, .habit("h_vit"))
        XCTAssertTrue(out.message.contains("核对"))
        XCTAssertTrue(PortraitStore.load(directory: dir).rejectedBlacklist.isEmpty,
                      "事实不对多半是记录有缺漏，Holo 不能把它学成偏好")
        XCTAssertTrue(HoloShortTermEventLedger.load(directory: dir, now: now)
            .isTemporarilySkipped(itemKey: "habit:h_vit", now: now, calendar: cal))
    }

    func test_restoreRejectedEntry_removesBlacklistAndInvalidatesTodayCache() throws {
        let dayKey = try seedCache()
        _ = HoloTodayBriefClaimFeedback.apply(.neverAgain, claim: claim, entityName: "维生素",
                                              now: now, calendar: cal, storageDirectory: dir)
        XCTAssertEqual(PortraitStore.load(directory: dir).rejectedBlacklist.count, 1)

        let restored = HoloPortraitSynthesisRuntime.restoreRejectedEntry(
            key: "today_rule_habit:h_vit",
            now: now,
            directory: dir
        )
        XCTAssertEqual(restored?.key, "today_rule_habit:h_vit")
        XCTAssertTrue(PortraitStore.load(directory: dir).rejectedBlacklist.isEmpty)
        XCTAssertTrue(HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey).recordsByKey.isEmpty)
    }
}
