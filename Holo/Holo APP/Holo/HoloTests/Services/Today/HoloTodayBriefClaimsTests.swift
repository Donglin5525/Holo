//
//  HoloTodayBriefClaimsTests.swift
//  HoloTests
//
//  今日判断「事实短句 ↔ 真实实体」绑定、过期判定与依据生成（2026-12-06 今天页重做 · 对抗评审 #1/#2）。
//  原则：屏幕上说的必须是此刻为真的；依据由本地真值生成，绝不采信模型文字。
//

import XCTest
@testable import Holo

final class HoloTodayBriefClaimsTests: XCTestCase {

    private func facts(
        habitDone: Bool = false,
        taskActive: Bool = true
    ) -> HoloTodayBriefFactBook {
        HoloTodayBriefFactBook(
            habits: [
                "h_vit": .init(name: "维生素", completedToday: habitDone, isBadHabit: false,
                               weekToDateCount: 3, otherNumbers: [20]),
                "h_cat": .init(name: "给猫换水", completedToday: false, isBadHabit: false,
                               weekToDateCount: 5, otherNumbers: [])
            ],
            tasks: taskActive ? ["t_report": .init(title: "提交周报", isOverdue: false)] : [:],
            events: ["e1": .init(summary: "15:00 与房东通电话")]
        )
    }

    private let opening = "周报今天截止，维生素这周只吃了3天，其余顺手就好。"

    // MARK: - 解析

    func test_payloadWithoutClaimsKey_decodesToEmpty() throws {
        let old = #"{"schemaVersion":1,"openingLine":"今天慢慢来","items":[],"avoidNote":null}"#
        let payload = try JSONDecoder().decode(HoloTodayBriefPayload.self, from: Data(old.utf8))
        XCTAssertEqual(payload.claims, [])
    }

    func test_parser_readsClaims() throws {
        let raw = #"{"schemaVersion":2,"openingLine":"周报今天截止","items":[],"claims":[{"text":"周报今天截止","fact":"task:t_report"}]}"#
        let payload = try HoloTodayBriefParser.parse(from: raw)
        XCTAssertEqual(payload.claims, [.init(text: "周报今天截止", fact: "task:t_report")])
    }

    // MARK: - 生成时校验（sanitize）

    func test_sanitize_dropsClaimWhoseTextIsNotInOpeningLine() {
        let r = HoloTodayBriefClaimResolver.sanitize(
            claims: [.init(text: "你今天很忙", fact: "task:t_report")], openingLine: opening, facts: facts())
        XCTAssertTrue(r.isEmpty)
    }

    func test_sanitize_dropsClaimWithUnknownEntity() {
        let r = HoloTodayBriefClaimResolver.sanitize(
            claims: [.init(text: "周报今天截止", fact: "task:ghost")], openingLine: opening, facts: facts())
        XCTAssertTrue(r.isEmpty)
    }

    func test_sanitize_dropsClaimWhoseNumberDoesNotBelongToEntity() {
        // 「3 天」属于维生素；若绑到给猫换水（本周 5 次）就是张冠李戴
        let r = HoloTodayBriefClaimResolver.sanitize(
            claims: [.init(text: "维生素这周只吃了3天", fact: "habit:h_cat")], openingLine: opening, facts: facts())
        XCTAssertTrue(r.isEmpty)
    }

    func test_sanitize_keepsClaimWhoseNumberMatchesEntity() {
        let r = HoloTodayBriefClaimResolver.sanitize(
            claims: [.init(text: "维生素这周只吃了3天", fact: "habit:h_vit")], openingLine: opening, facts: facts())
        XCTAssertEqual(r.count, 1)
    }

    func test_sanitize_dropsClaimOnAlreadyDoneHabit() {
        let r = HoloTodayBriefClaimResolver.sanitize(
            claims: [.init(text: "维生素这周只吃了3天", fact: "habit:h_vit")], openingLine: opening, facts: facts(habitDone: true))
        XCTAssertTrue(r.isEmpty)
    }

    func test_sanitize_dropsDuplicateAndOverlappingAndCapsAtThree() {
        let claims: [HoloTodayBriefClaim] = [
            .init(text: "周报今天截止", fact: "task:t_report"),
            .init(text: "周报今天截止", fact: "task:t_report"),
            .init(text: "周报今天", fact: "task:t_report")
        ]
        XCTAssertEqual(HoloTodayBriefClaimResolver.sanitize(claims: claims, openingLine: opening, facts: facts()).count, 1)
    }

    func test_sanitize_dropsEventClaims_becauseTheyCannotBeVerifiedLive() {
        let r = HoloTodayBriefClaimResolver.sanitize(
            claims: [.init(text: "15:00 与房东通电话", fact: "event:e1")],
            openingLine: "今天15:00 与房东通电话，其余随意。", facts: facts())
        XCTAssertTrue(r.isEmpty)
    }

    func test_sanitize_fillsEvidenceAndEntityNameFromLocalFacts() {
        let r = HoloTodayBriefClaimResolver.sanitize(
            claims: [.init(text: "周报今天截止", fact: "task:t_report")], openingLine: opening, facts: facts())
        XCTAssertEqual(r.first?.entityName, "提交周报")
        XCTAssertEqual(r.first?.evidence?.source, "任务")
    }

    func test_parser_ignoresModelSuppliedEvidence() throws {
        let raw = #"{"schemaVersion":2,"openingLine":"周报今天截止","items":[],"claims":[{"text":"周报今天截止","fact":"task:t_report","evidence":{"detail":"模型瞎编的依据","source":"系统"},"entityName":"假名字"}]}"#
        let payload = try HoloTodayBriefParser.parse(from: raw)
        XCTAssertNil(payload.claims.first?.evidence)
        XCTAssertNil(payload.claims.first?.entityName)
    }

    func test_resolve_prefersStoredEvidence_whenLive() {
        let stored = HoloTodayBriefClaimEvidence(detail: "「维生素」本周已记录 3 次", source: "习惯记录")
        let claims = [HoloTodayBriefClaim(text: "维生素这周只吃了3天", fact: "habit:h_vit", evidence: stored, entityName: "维生素")]
        // 实时事实簿里没有周计数（来自今天快照）也不影响展示生成时的依据
        let live = HoloTodayBriefFactBook(habits: ["h_vit": .init(name: "维生素", completedToday: false, isBadHabit: false, weekToDateCount: nil, otherNumbers: [])])
        let r = HoloTodayBriefClaimResolver.resolve(openingLine: opening, claims: claims, facts: live)
        XCTAssertEqual(r.first?.state, .live(stored))
    }

    // MARK: - 渲染时解析（resolve）：事实变了必须过期

    func test_resolve_liveClaimCarriesDeterministicEvidence() {
        let claims = [HoloTodayBriefClaim(text: "维生素这周只吃了3天", fact: "habit:h_vit")]
        let r = HoloTodayBriefClaimResolver.resolve(openingLine: opening, claims: claims, facts: facts())
        XCTAssertEqual(r.count, 1)
        guard case .live(let ev) = r[0].state else { return XCTFail("应为 live") }
        XCTAssertTrue(ev.detail.contains("维生素"))
        XCTAssertTrue(ev.detail.contains("3"))
        XCTAssertEqual(ev.source, "习惯记录")
    }

    func test_resolve_habitDoneAfterGeneration_becomesStale() {
        let claims = [HoloTodayBriefClaim(text: "维生素这周只吃了3天", fact: "habit:h_vit")]
        let r = HoloTodayBriefClaimResolver.resolve(openingLine: opening, claims: claims, facts: facts(habitDone: true))
        XCTAssertEqual(r.first?.state, .stale)
    }

    func test_resolve_taskGoneAfterGeneration_becomesStale() {
        let claims = [HoloTodayBriefClaim(text: "周报今天截止", fact: "task:t_report")]
        let r = HoloTodayBriefClaimResolver.resolve(openingLine: opening, claims: claims, facts: facts(taskActive: false))
        XCTAssertEqual(r.first?.state, .stale)
    }

    func test_resolve_rangeCoversExactlyTheClaimText() {
        let claims = [HoloTodayBriefClaim(text: "周报今天截止", fact: "task:t_report")]
        let r = HoloTodayBriefClaimResolver.resolve(openingLine: opening, claims: claims, facts: facts())
        let ns = opening as NSString
        XCTAssertEqual(ns.substring(with: r[0].range), "周报今天截止")
    }

    func test_openingIsFullyStale_onlyWhenEveryClaimStale() {
        let claims: [HoloTodayBriefClaim] = [
            .init(text: "周报今天截止", fact: "task:t_report"),
            .init(text: "维生素这周只吃了3天", fact: "habit:h_vit")
        ]
        let none = HoloTodayBriefClaimResolver.resolve(openingLine: opening, claims: claims, facts: facts())
        XCTAssertFalse(HoloTodayBriefClaimResolver.isFullyStale(none))
        let all = HoloTodayBriefClaimResolver.resolve(openingLine: opening, claims: claims, facts: facts(habitDone: true, taskActive: false))
        XCTAssertTrue(HoloTodayBriefClaimResolver.isFullyStale(all))
        XCTAssertFalse(HoloTodayBriefClaimResolver.isFullyStale([]))
    }

    // MARK: - 实时事实簿（来自「今天」快照）：2026-12-06 模拟器走查实锤过的坑

    private func todaySnapshot(tasks: [HoloTodayTaskCandidate], agenda: [HoloTodayAgendaItem] = []) -> HoloTodaySnapshot {
        let base = Date(timeIntervalSince1970: 1_796_000_000)
        let dayStart = Calendar.current.startOfDay(for: base)
        let input = HoloTodayFocusInput(referenceTime: base, dayStart: dayStart, dayEnd: dayStart.addingTimeInterval(86_400), tasks: tasks)
        return HoloTodaySnapshot(
            referenceTime: base, dayStart: dayStart, dayEnd: dayStart.addingTimeInterval(86_400),
            timeZoneIdentifier: "Asia/Shanghai", generatedAt: base, freshness: .fresh,
            primaryFocus: HoloTodayFocusResolver.resolve(input: input), matters: [], agenda: agenda, routine: .empty,
            overview: .unavailable, sectionStates: [:],
            plan: HoloTodayPlanProjection(state: .inheritBase, selectionRows: [], constraintRows: [], deferredRows: []),
            focusInput: input)
    }

    /// 被提为「首要焦点」的任务不在 agenda 里；曾因此把仍待办的任务误判成已完成。
    func test_liveFacts_keepPrimaryFocusTask_evenWhenAgendaIsEmpty() {
        let id = UUID()
        let task = HoloTodayTaskCandidate(id: id, title: "提交周报", dueAt: Date(timeIntervalSince1970: 1_796_000_000).addingTimeInterval(3600))
        let book = HoloTodayBriefFactBook(todaySnapshot: todaySnapshot(tasks: [task], agenda: []))
        XCTAssertNotNil(book.tasks[id.uuidString.lowercased()])
        let claims = [HoloTodayBriefClaim(text: "周报今天截止", fact: "task:\(id.uuidString)")]
        let r = HoloTodayBriefClaimResolver.resolve(openingLine: "周报今天截止。", claims: claims, facts: book)
        XCTAssertNotEqual(r.first?.state, .stale)
    }

    func test_liveFacts_dropCompletedTask() {
        let id = UUID()
        let done = HoloTodayTaskCandidate(id: id, title: "提交周报", dueAt: nil, isCompleted: true)
        let book = HoloTodayBriefFactBook(todaySnapshot: todaySnapshot(tasks: [done]))
        XCTAssertNil(book.tasks[id.uuidString.lowercased()])
    }
}
