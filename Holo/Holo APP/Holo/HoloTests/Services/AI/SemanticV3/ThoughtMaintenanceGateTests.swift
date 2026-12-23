//
//  ThoughtMaintenanceGateTests.swift
//  HoloTests
//
//  后台维护的「哪个主题值得再试」决策（B3，2026-12-19）。
//
//  对应验收 B23-02：主题 A 的请求稳定 400，主题 B 正常。连续十轮加一次重启，
//  A 最多外发一次，B 在下一次可用机会完成；改 A 的证据后 A 只新增一次尝试。
//
//  决策不依赖数据库与网络，全部状态可注入，重启 = 用同一份落盘新建一个闸门。
//

import XCTest
@testable import Holo

final class ThoughtMaintenanceGateTests: XCTestCase {
    private final class MemoryStore: ThoughtMaintenanceRejectionStore, @unchecked Sendable {
        var stored: [String: ThoughtMaintenanceRejection] = [:]
        func loadAll() -> [String: ThoughtMaintenanceRejection] { stored }
        func save(_ rejection: ThoughtMaintenanceRejection, forKey key: String) { stored[key] = rejection }
        func removeValue(forKey key: String) { stored[key] = nil }
    }

    private var store: MemoryStore!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        store = MemoryStore()
        clock = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func makeGate() -> ThoughtMaintenanceGate {
        let store = self.store!
        return ThoughtMaintenanceGate(store: store, now: { [unowned self] in self.clock })
    }

    private let topicA = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000001")!
    private let topicB = UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000002")!

    func testRejectedTopicIsAttemptedOnceAcrossTenRoundsAndRestartWhileNextTopicProceeds() {
        var gate = makeGate()
        var attempts: [UUID] = []

        // 十轮：A 的输入始终是同一份（摘要不变）且每轮被服务端 400；B 每轮正常。
        // 每轮按候选顺序问闸门「这个主题现在值得尝试吗」，值得的就算一次外发。
        let digestA = "same-invalid-input", digestB = "valid-input"
        for round in 0..<10 {
            for (topic, digest) in [(topicA, digestA), (topicB, digestB)] {
                guard gate.shouldAttempt(topicID: topic, digest: digest) else { continue }
                attempts.append(topic)
                if topic == topicA {
                    gate.recordRejected(topicID: topic, digest: digest, reason: "server:400")
                } else {
                    gate.recordSuccess(topicID: topic)
                }
            }
            // 每隔几轮重启一次：新进程、同一份落盘
            if round == 4 { gate = makeGate() }
        }

        XCTAssertEqual(attempts.filter { $0 == topicA }.count, 1, "A 的同一份输入十轮最多外发一次")
        XCTAssertEqual(attempts.filter { $0 == topicB }.count, 10, "B 不受 A 影响，每轮都能处理")
    }

    func testChangingEvidenceAllowsExactlyOneMoreAttempt() {
        let gate = makeGate()
        XCTAssertTrue(gate.shouldAttempt(topicID: topicA, digest: "evidence-v1"))
        gate.recordRejected(topicID: topicA, digest: "evidence-v1", reason: "server:400")
        XCTAssertFalse(gate.shouldAttempt(topicID: topicA, digest: "evidence-v1"))

        XCTAssertTrue(gate.shouldAttempt(topicID: topicA, digest: "evidence-v2"), "证据变了：放行一次验证")
        gate.recordRejected(topicID: topicA, digest: "evidence-v2", reason: "server:400")
        XCTAssertFalse(gate.shouldAttempt(topicID: topicA, digest: "evidence-v2"))
    }

    func testRuleVersionChangeAllowsOneVerification() {
        var gate = makeGate()
        XCTAssertTrue(gate.shouldAttempt(topicID: topicA, digest: "same"))
        gate.recordRejected(topicID: topicA, digest: "same", reason: "local:title_length")
        XCTAssertFalse(gate.shouldAttempt(topicID: topicA, digest: "same"))

        gate = ThoughtMaintenanceGate(store: store, now: { [unowned self] in self.clock },
                                      ruleVersion: ThoughtMaintenanceGate.ruleVersion + 1)
        XCTAssertTrue(gate.shouldAttempt(topicID: topicA, digest: "same"), "本地截断规则升版后允许再验证一次")
    }

    func testLocalRejectionNeverCountsAsAnOutboundAttempt() {
        let gate = makeGate()
        // 本地就能判定不合规的输入：闸门直接拒绝，不产生任何外发，也记下原因便于排查
        for _ in 0..<10 {
            XCTAssertFalse(gate.shouldAttempt(topicID: topicA, digest: "bad", localViolation: "member_text_blank"))
        }
        XCTAssertEqual(store.stored[topicA.uuidString]?.reason, "local:member_text_blank")
        XCTAssertTrue(gate.shouldAttempt(topicID: topicB, digest: "fine"))
    }

    func testTransientFailureIsRememberedUntilItExpiresNotForever() {
        let gate = makeGate()
        XCTAssertTrue(gate.shouldAttempt(topicID: topicA, digest: "same"))
        gate.recordDeferred(topicID: topicA, digest: "same", reason: "deferred:rate_limited", until: clock.addingTimeInterval(3600))
        XCTAssertFalse(gate.shouldAttempt(topicID: topicA, digest: "same"), "冷却期内不重复尝试")
        XCTAssertTrue(gate.shouldAttempt(topicID: topicB, digest: "same"), "冷却只影响这一个主题")

        // 冷却到期：即使输入没变也允许再跑一次（不能因为签名没变永久跳过）
        clock = clock.addingTimeInterval(3601)
        XCTAssertTrue(gate.shouldAttempt(topicID: topicA, digest: "same"))
    }

    func testSuccessClearsRejectionAndRotationKeepsOneTopicFromBlockingTheRest() {
        let gate = makeGate()
        let ordered = gate.orderForSweep(candidates: [topicA, topicB])
        XCTAssertEqual(ordered.first, topicA)
        gate.noteHandled(topicA)
        XCTAssertEqual(gate.orderForSweep(candidates: [topicA, topicB]).first, topicB, "上一拍处理过 A，这一拍先轮到 B")

        XCTAssertTrue(gate.shouldAttempt(topicID: topicB, digest: "x"))
        gate.recordRejected(topicID: topicB, digest: "x", reason: "server:413")
        gate.recordSuccess(topicID: topicB)
        XCTAssertTrue(gate.shouldAttempt(topicID: topicB, digest: "x"), "成功后清除拒绝记录")
    }

    // MARK: - 并发入口只有一个执行者（B23-04）

    func testSingleFlightGateHoldsOffEveryConcurrentCallerThenReopens() async throws {
        let gate = ThoughtSingleFlightGate()
        let leave = try XCTUnwrap(gate.enter())
        XCTAssertTrue(gate.isHeld)

        // 第一个执行者还持有闸门时，并发到达的调用全部直接返回、不排队
        let turnedAway = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
            for _ in 0..<64 { group.addTask { gate.enter() == nil } }
            var count = 0
            for await wasTurnedAway in group where wasTurnedAway { count += 1 }
            return count
        }
        XCTAssertEqual(turnedAway, 64, "已有执行者在跑时，其余入口一个都不放行")
        XCTAssertTrue(gate.isHeld, "被拒的调用不得改变闸门状态")

        leave()
        XCTAssertFalse(gate.isHeld)
        let again = try XCTUnwrap(gate.enter(), "释放后可以再次进入")
        again()
        XCTAssertFalse(gate.isHeld)
    }

    // MARK: - 不可运行的候选不占名额（B23-03）

    func testRunnablePickerSkipsUnrunnableCandidatesWithoutSpendingTheQuota() async {
        let probes = ProbeCounter()
        // 前两个簇不可运行（可见成员不足），第三、四、五个可运行；每轮最多两个
        let picked = await ThoughtRunnablePicker.first([1, 2, 3, 4, 5], limit: 2) { value -> String? in
            await probes.record(value)
            return value >= 3 ? "可运行\(value)" : nil
        }
        XCTAssertEqual(picked.map(\.candidate), [3, 4], "旧逻辑「先取前两个」会得到 0 个可运行簇")
        let probed = await probes.values
        XCTAssertEqual(probed, [1, 2, 3, 4], "取满两个即停：第 5 个不再判定（不白查库）")

        // 全部不可运行：得到空，而不是把不可运行的塞进去
        let none = await ThoughtRunnablePicker.first([1, 2, 3], limit: 2) { (_: Int) -> String? in nil }
        XCTAssertTrue(none.isEmpty)
        // 名额为 0：不判定任何候选
        let zero = await ThoughtRunnablePicker.first([1, 2, 3], limit: 0) { (value: Int) -> String? in
            await probes.record(100 + value)
            return "x"
        }
        XCTAssertTrue(zero.isEmpty)
        let allProbes = await probes.values
        XCTAssertEqual(allProbes, [1, 2, 3, 4])
    }

    private actor ProbeCounter {
        private var seen: [Int] = []
        func record(_ value: Int) { seen.append(value) }
        var values: [Int] { seen }
    }

    func testDiscoverySkipsTwoRejectedClustersAndScansPastEightAfterRestart() async {
        var gate = makeGate()
        var sent: [Int] = []
        for round in 0..<10 {
            if round == 3 { gate = makeGate() }
            let picks = await ThoughtRunnablePicker.first(Array(1...9), limit: 2) { n -> Int? in
                guard n <= 2 || n == 9 else { return nil }
                return gate.shouldAttemptCluster(String(n), digest: "v1") ? n : nil
            }
            for (n, _) in picks {
                sent.append(n)
                if n <= 2 {
                    gate.recordClusterFailure(String(n), digest: "v1", error: APIError.httpError(statusCode: 400, message: "invalid"))
                }
            }
        }
        XCTAssertEqual(sent.filter { $0 <= 2 }, [1, 2])
        XCTAssertEqual(sent.dropFirst(2).first, 9)
        XCTAssertTrue(gate.shouldAttemptCluster("1", digest: "v2"))
    }

    func testBudgetPersistsAcrossRestartButEvidenceCooldownOnlyAffectsItsInput() {
        let gate = makeGate()
        let reset = clock.addingTimeInterval(120)
        gate.recordClusterFailure("a", digest: "same", error: APIError.thoughtRateLimited(
            code: "BACKGROUND_RETRY_DEFERRED", reason: nil, scope: nil, resetAt: reset, message: nil))
        XCTAssertFalse(gate.shouldAttemptCluster("a", digest: "same"))
        XCTAssertTrue(gate.shouldAttemptCluster("b", digest: "same"))
        gate.pauseIfLimited(APIError.thoughtRateLimited(code: "RATE_LIMITED", reason: "minute_limit",
            scope: nil, resetAt: reset, message: nil), bucket: .relation)
        XCTAssertFalse(makeGate().shouldAttempt(topicID: topicB, digest: "changed"))
        XCTAssertTrue(gate.shouldAttemptCluster("b", digest: "same"))
        gate.pauseIfLimited(APIError.thoughtRateLimited(code: "BACKGROUND_BUDGET_EXCEEDED", reason: nil,
            scope: "global_day", resetAt: reset, message: nil), bucket: .relation)
        XCTAssertFalse(makeGate().shouldAttemptCluster("b", digest: "changed"))
        clock.addTimeInterval(121)
        XCTAssertTrue(makeGate().shouldAttemptCluster("a", digest: "same"))
        XCTAssertTrue(makeGate().shouldAttempt(topicID: topicB, digest: "changed"))
    }

    func testInvalidOutputPauseIsIsolatedAndSurvivesRestart() {
        let gate = makeGate()
        let reset = clock.addingTimeInterval(900)
        func pause(_ scope: String?) -> APIError {
            .thoughtRateLimited(code: "BACKGROUND_RETRY_DEFERRED", reason: nil, scope: scope, resetAt: reset, message: nil)
        }
        XCTAssertFalse(gate.pauseIfLimited(pause(nil), bucket: .relate))
        XCTAssertFalse(gate.isPaused(.relate), "单条证据冷却（无 scope）不应暂停整桶")
        let expectedDelay = ThoughtSemanticRetryPolicy.waitLimitDelay(
            code: "BACKGROUND_RETRY_DEFERRED", reason: nil, scope: nil, resetAt: reset, attempt: 1, now: clock
        )
        XCTAssertEqual(expectedDelay, 900, accuracy: 0.001, "单条证据冷却应按服务端 resetAt 推迟")
        let resetDelay = ThoughtSemanticRetryPolicy.delay(pause(nil), attempt: 1)
        XCTAssertGreaterThan(resetDelay, 0)
        XCTAssertTrue(gate.pauseIfLimited(pause("category_brief"), bucket: .brief))
        XCTAssertFalse(makeGate().shouldAttempt(topicID: topicB, digest: "new"))
        XCTAssertFalse(makeGate().isPaused(.relate))
        XCTAssertTrue(gate.pauseIfLimited(pause("semantic_relate"), bucket: .relate))
        XCTAssertTrue(makeGate().isPaused(.relate))
        XCTAssertFalse(makeGate().isPaused(.naming))
        clock.addTimeInterval(901)
        XCTAssertFalse(makeGate().isPaused(.relate))
        XCTAssertTrue(makeGate().shouldAttempt(topicID: topicB, digest: "new"))
    }

    func testTransientFailureStopsAfterThreeAutomaticRetries() {
        for _ in 0..<4 {
            let gate = makeGate()
            XCTAssertTrue(gate.shouldAttemptCluster("a", digest: "same"))
            gate.recordClusterFailure("a", digest: "same", error: APIError.networkUnavailable)
            clock.addTimeInterval(3600)
        }
        XCTAssertFalse(makeGate().shouldAttemptCluster("a", digest: "same"))
        XCTAssertTrue(makeGate().shouldAttemptCluster("a", digest: "new"))
    }

    func testStaleRejectionsArePrunedOnLoad() {
        var gate = makeGate()
        gate.recordRejected(topicID: topicA, digest: "old", reason: "server:400")
        clock = clock.addingTimeInterval(45 * 24 * 3600)
        // 重启：新闸门加载落盘时丢弃过期的拒绝记录
        gate = makeGate()
        XCTAssertTrue(gate.shouldAttempt(topicID: topicA, digest: "old"), "拒绝记录保留期满后自动清理，不会永久封死一个主题")
        XCTAssertNil(store.stored[topicA.uuidString])
    }
}
