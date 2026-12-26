//
//  CategoryInductionSchedulerTests.swift
//  HoloTests
//
//  分类规律归纳的调度（2026-12-22 P2-08）：在途合并、失败退避、前后台判断、新样本重算、取消。
//  用注入的时钟、前台状态与可控的假网络验证，不连接任何真实模型。
//

import XCTest
@testable import Holo

@MainActor
final class CategoryInductionSchedulerTests: XCTestCase {
    private typealias Target = CategoryInductionScheduler.Target
    private typealias Sample = CategoryInductionScheduler.InductionSampleRef

    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }

    /// 可控的假网络：默认立刻返回；挂起时等测试放行
    private final class FakeNetwork {
        var calls: [[Sample]] = []
        var outcome: Result<CategoryInductionScheduler.Outcome, Error> = .success(.ruleSaved)
        /// 挂起第 n 次调用，直到 release() 被调用
        var suspendAtCall: Set<Int> = []
        private var continuations: [CheckedContinuation<Void, Never>] = []

        func call(_ samples: [Sample]) async throws -> CategoryInductionScheduler.Outcome {
            calls.append(samples)
            if suspendAtCall.contains(calls.count) {
                await withCheckedContinuation { continuations.append($0) }
            }
            return try outcome.get()
        }

        var isSuspended: Bool { !continuations.isEmpty }

        /// 等到挂起的那次调用真的进入网络层：在此之前 release() 什么也放行不了，测试会一直等
        func waitUntilSuspended() async {
            while continuations.isEmpty { await Task.yield() }
        }

        func release() {
            let pending = continuations
            continuations = []
            pending.forEach { $0.resume() }
        }
    }

    private final class ActiveBox { var value = true }
    private final class ValidBox { var value = true }

    private struct Harness {
        let scheduler: CategoryInductionScheduler
        let clock: Clock
        let network: FakeNetwork
        let active: ActiveBox
        let valid: ValidBox
    }

    private func makeHarness() -> Harness {
        let clock = Clock()
        let network = FakeNetwork()
        let active = ActiveBox()
        let valid = ValidBox()
        let scheduler = CategoryInductionScheduler(dependencies: .init(
            now: { clock.now },
            isApplicationActive: { active.value },
            isTargetValid: { _ in valid.value },
            perform: { samples, _ in try await network.call(samples) }
        ))
        return Harness(scheduler: scheduler, clock: clock, network: network, active: active, valid: valid)
    }

    private let target = Target(targetPrimary: "餐饮", targetSub: "早餐", transactionType: .expense)
    private let otherTarget = Target(targetPrimary: "交通", targetSub: "地铁", transactionType: .expense)
    private let samplesA = [
        Sample(candidate: "豆浆油条", targetSub: "早餐"),
        Sample(candidate: "包子铺", targetSub: "早餐"),
        Sample(candidate: "粥店", targetSub: "早餐"),
    ]
    private var samplesB: [Sample] { samplesA + [Sample(candidate: "肠粉店", targetSub: "早餐")] }

    func testConcurrentTriggersForSameCategoryProduceOneCall() async {
        let h = makeHarness()
        h.network.suspendAtCall = [1]
        XCTAssertTrue(h.scheduler.trigger(target, samples: samplesA))
        XCTAssertFalse(h.scheduler.trigger(target, samples: samplesA), "同一样本、同一分类、在途中：合并")
        XCTAssertFalse(h.scheduler.trigger(target, samples: samplesA))
        await h.network.waitUntilSuspended()
        h.network.release()
        await h.scheduler.drain()
        XCTAssertEqual(h.network.calls.count, 1, "三次触发只发一次请求")
        XCTAssertEqual(h.scheduler.statistics.mergedInFlight, 2)
        XCTAssertEqual(h.scheduler.statistics.started, 1)
        XCTAssertEqual(h.scheduler.statistics.ruleSaved, 1)
    }

    func testUnchangedSamplesAreNotSentAgainAfterAnyConclusion() async {
        let saved = makeHarness()
        saved.scheduler.trigger(target, samples: samplesA)
        await saved.scheduler.drain()
        XCTAssertEqual(saved.network.calls.count, 1)
        XCTAssertFalse(saved.scheduler.trigger(target, samples: samplesA))
        await saved.scheduler.drain()
        XCTAssertEqual(saved.network.calls.count, 1, "已有结论的样本版本不再重发")
        XCTAssertEqual(saved.scheduler.statistics.awaitingNewSamples, 1)

        // 归纳不出规则同样算有结论：同一批样本不反复请求
        let noRule = makeHarness()
        noRule.network.outcome = .success(.noRule)
        noRule.scheduler.trigger(target, samples: samplesA)
        await noRule.scheduler.drain()
        noRule.scheduler.trigger(target, samples: samplesA)
        await noRule.scheduler.drain()
        XCTAssertEqual(noRule.network.calls.count, 1, "低置信度结论不触发同一批样本的反复请求")
        XCTAssertEqual(noRule.scheduler.statistics.noRule, 1)
        XCTAssertEqual(noRule.scheduler.statistics.awaitingNewSamples, 1)
    }

    func testFailureBacksOffAndEscalates() async {
        let h = makeHarness()
        h.network.outcome = .failure(URLError(.notConnectedToInternet))
        h.scheduler.trigger(target, samples: samplesA)
        await h.scheduler.drain()
        XCTAssertEqual(h.scheduler.statistics.failed, 1)

        XCTAssertFalse(h.scheduler.trigger(target, samples: samplesA), "刚失败立刻再触发：按住")
        XCTAssertEqual(h.scheduler.statistics.suppressedByBackoff, 1)
        h.clock.advance(30)
        XCTAssertFalse(h.scheduler.trigger(target, samples: samplesA), "1 分钟内仍按住")
        h.clock.advance(31)
        XCTAssertTrue(h.scheduler.trigger(target, samples: samplesA), "过了 1 分钟可以再试")
        await h.scheduler.drain()
        XCTAssertEqual(h.network.calls.count, 2)

        // 第二次失败后退避拉长到 5 分钟
        h.clock.advance(60)
        XCTAssertFalse(h.scheduler.trigger(target, samples: samplesA), "第二次失败后 1 分钟还不够")
        h.clock.advance(241)
        XCTAssertTrue(h.scheduler.trigger(target, samples: samplesA))
        await h.scheduler.drain()
        XCTAssertEqual(h.network.calls.count, 3)
        XCTAssertEqual(h.scheduler.statistics.failed, 3)
    }

    func testNewSamplesDuringFlightTriggerOneRerun() async {
        let h = makeHarness()
        h.network.suspendAtCall = [1]
        h.scheduler.trigger(target, samples: samplesA)
        XCTAssertFalse(h.scheduler.trigger(target, samples: samplesB), "在途中来了新样本：先合并")
        await h.network.waitUntilSuspended()
        h.network.release()
        await h.scheduler.drain()
        XCTAssertEqual(h.network.calls.count, 2, "发完第一轮后按新样本补发一轮")
        XCTAssertEqual(h.network.calls.last?.count, 4, "补发用的是新样本")
    }

    func testDeferredWhileInBackgroundAndSentOnForeground() async {
        let h = makeHarness()
        h.active.value = false
        XCTAssertFalse(h.scheduler.trigger(target, samples: samplesA), "后台不发请求")
        XCTAssertEqual(h.scheduler.statistics.deferredToForeground, 1)
        XCTAssertEqual(h.network.calls.count, 0)

        h.active.value = true
        h.scheduler.applicationDidBecomeActive()
        await h.scheduler.drain()
        XCTAssertEqual(h.network.calls.count, 1, "回前台后补发")
    }

    func testDifferentCategoriesRunIndependently() async {
        let h = makeHarness()
        h.scheduler.trigger(target, samples: samplesA)
        h.scheduler.trigger(otherTarget, samples: [Sample(candidate: "地铁", targetSub: "地铁"), Sample(candidate: "公交", targetSub: "地铁"), Sample(candidate: "打车", targetSub: "地铁")])
        await h.scheduler.drain()
        XCTAssertEqual(h.network.calls.count, 2, "不同分类互不合并")
    }

    func testCancelStopsInFlightAndForgetsHistory() async {
        let h = makeHarness()
        h.network.suspendAtCall = [1]
        h.scheduler.trigger(target, samples: samplesA)
        await h.network.waitUntilSuspended()
        h.scheduler.cancel(target)
        h.network.release()
        await h.scheduler.drain()
        XCTAssertEqual(h.scheduler.statistics.cancelled, 1)
        XCTAssertEqual(h.scheduler.statistics.failed, 0, "取消不算失败")

        XCTAssertTrue(h.scheduler.trigger(target, samples: samplesA), "取消后样本仍在：可以重新发起")
        await h.scheduler.drain()
        XCTAssertEqual(h.network.calls.count, 2)
    }

    func testInvalidTargetIsNeverSent() async {
        let h = makeHarness()
        h.valid.value = false
        XCTAssertFalse(h.scheduler.trigger(target, samples: samplesA))
        XCTAssertEqual(h.scheduler.statistics.discardedStaleTarget, 1)
        XCTAssertEqual(h.network.calls.count, 0, "分类已删除或改名时不发请求")
        await h.scheduler.drain()
    }

    func testBackoffScheduleIsBounded() {
        XCTAssertEqual(CategoryInductionScheduler.backoff(afterFailures: 0), 60)
        XCTAssertEqual(CategoryInductionScheduler.backoff(afterFailures: 1), 60)
        XCTAssertEqual(CategoryInductionScheduler.backoff(afterFailures: 2), 300)
        XCTAssertEqual(CategoryInductionScheduler.backoff(afterFailures: 3), 1800)
        XCTAssertEqual(CategoryInductionScheduler.backoff(afterFailures: 4), 7200)
        XCTAssertEqual(CategoryInductionScheduler.backoff(afterFailures: 40), 7200)
    }

    func testFingerprintIgnoresSampleOrder() {
        let reversed = Array(samplesA.reversed())
        XCTAssertEqual(CategoryInductionScheduler.fingerprint(samplesA), CategoryInductionScheduler.fingerprint(reversed))
        XCTAssertNotEqual(CategoryInductionScheduler.fingerprint(samplesA), CategoryInductionScheduler.fingerprint(samplesB))
    }
}
