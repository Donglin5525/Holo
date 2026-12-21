//
//  AppleDeviceLinkCoordinatorTests.swift
//  HoloTests
//
//  Apple 设备绑定状态机（B1，2026-12-19）的行为测试。
//
//  对应线上问题：保存的登录凭证在每次冷启动 / 回前台被重提，服务端一律 401。
//  这里用注入的发送闭包、可控时钟与内存落盘，验证：同一张失效凭证最多外发一次；
//  十轮前后台切换与重启都不会重新进入重试；切换账号时旧账号的迟到结果不写入新状态。
//

import XCTest
@testable import Holo

@MainActor
final class AppleDeviceLinkCoordinatorTests: XCTestCase {
    private final class MemoryProgressStore: AppleDeviceLinkProgressStore, @unchecked Sendable {
        var stored = AppleDeviceLinkProgress()
        func load() -> AppleDeviceLinkProgress { stored }
        func save(_ progress: AppleDeviceLinkProgress) { stored = progress }
    }

    /// 记录每次外发的操作与写入代次；按脚本决定成功或抛错，或把请求挂起等测试放行
    private final class Transport: @unchecked Sendable {
        struct Sent: Equatable {
            let isLink: Bool
            let source: AppleDeviceLinkSource
            let generation: Int
            let token: String?
        }
        var sent: [Sent] = []
        var outcomes: [Result<Void, Error>] = []
        /// 把某一次外发挂起：把 continuation 交给调用方，由调用方择机 resume
        var hold: (@Sendable (Int, CheckedContinuation<Void, Never>) -> Void)?
        var linkedRefreshCount = 0
        var unlinkedRefreshCount = 0

        func send(_ operation: AppleDeviceLinkCoordinator.Operation, _ generation: Int) async throws {
            let token = operation.identityToken
            sent.append(Sent(isLink: token != nil, source: operation.source, generation: generation, token: token))
            let index = sent.count - 1
            if let hold {
                await withCheckedContinuation { continuation in hold(index, continuation) }
            }
            if !outcomes.isEmpty {
                let outcome = outcomes.removeFirst()
                if case .failure(let error) = outcome { throw error }
            }
        }
    }

    /// 被挂起的 continuation 盒子：挂起闭包要逃逸，局部变量不能被它直接捕获修改
    private final class ReleaseBox: @unchecked Sendable {
        var continuation: CheckedContinuation<Void, Never>?
        var isHeld: Bool { continuation != nil }
        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var store: MemoryProgressStore!
    private var transport: Transport!

    override func setUp() async throws {
        clock = Date(timeIntervalSince1970: 1_800_000_000)
        store = MemoryProgressStore()
        transport = Transport()
    }

    private func makeCoordinator() -> AppleDeviceLinkCoordinator {
        let transport = self.transport!
        let store = self.store!
        return AppleDeviceLinkCoordinator(
            send: { operation, generation in try await transport.send(operation, generation) },
            store: store,
            now: { [unowned self] in self.clock },
            onLinked: { [unowned self] in self.transport.linkedRefreshCount += 1 },
            onUnlinked: { [unowned self] in self.transport.unlinkedRefreshCount += 1 }
        )
    }

    /// 一张只用于测试的 JWT 形状凭证：签名随意，状态机只读其中的到期时间
    private func token(expiringIn seconds: TimeInterval, marker: String = UUID().uuidString) -> String {
        let header = Data(#"{"alg":"RS256"}"#.utf8).base64URLEncoded()
        let payload = Data(#"{"sub":"apple-user","exp":\#(Int(clock.timeIntervalSince1970) + Int(seconds)),"nonce":"\#(marker)"}"#.utf8).base64URLEncoded()
        return "\(header).\(payload).c2ln"
    }

    private func tenRoundsOfResume(_ coordinator: AppleDeviceLinkCoordinator, token: String) async {
        for _ in 0..<10 {
            await resumeAndSettle(coordinator, token: token)
            clock = clock.addingTimeInterval(600)
        }
    }

    /// 恢复入口 + 等队列排空：入队的写操作是异步启动的，不排空就断言请求数会漏计
    private func resumeAndSettle(_ coordinator: AppleDeviceLinkCoordinator, token: String) async {
        await coordinator.resume(identityToken: token)
        await coordinator.drainQueue()
    }

    /// 等待某个条件成立（用真实时间做超时，与可控时钟无关）。排队中的写操作是异步启动的，
    /// 断言「某请求已发出」之前必须先等它真的进入发送闭包。
    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            await Task.yield()
        }
        XCTAssertTrue(condition(), "等待条件超时")
    }

    // MARK: - 成功后不再重提

    func testNewAuthorizationLinksOnceThenTenResumesAndRestartSendNothing() async {
        let coordinator = makeCoordinator()
        let token = self.token(expiringIn: 300)
        coordinator.newAuthorization(identityToken: token)
        await coordinator.drainQueue()
        XCTAssertEqual(coordinator.state, .linked)
        XCTAssertEqual(transport.sent.count, 1)
        XCTAssertEqual(transport.sent[0].source, .newAuthorization)
        XCTAssertEqual(transport.linkedRefreshCount, 1, "绑定确认后只重取一次权益状态")

        await tenRoundsOfResume(coordinator, token: token)
        XCTAssertEqual(transport.sent.count, 1, "已绑定后前后台切换不再外发")
        XCTAssertEqual(transport.linkedRefreshCount, 1, "不重复触发权益刷新")

        // 重启：新进程、同一份落盘进度
        let restarted = makeCoordinator()
        XCTAssertEqual(restarted.state, .linked, "冷启动按落盘进度恢复为已绑定")
        await tenRoundsOfResume(restarted, token: token)
        XCTAssertEqual(transport.sent.count, 1, "重启后仍不重提")
    }

    // MARK: - 被拒的凭证（B1-03）

    func testRejectedCredentialIsNeverResubmittedAcrossTenResumesAndRestart() async {
        let coordinator = makeCoordinator()
        let token = self.token(expiringIn: 300)
        transport.outcomes = [.failure(APIError.appleIdentityRejected)]
        coordinator.newAuthorization(identityToken: token)
        await coordinator.drainQueue()
        XCTAssertEqual(coordinator.state, .needsReauthorization)
        XCTAssertTrue(coordinator.state.needsUserAction)
        XCTAssertEqual(transport.sent.count, 1)

        await tenRoundsOfResume(coordinator, token: token)
        XCTAssertEqual(transport.sent.count, 1, "服务端拒绝后，十轮前后台切换不得再提交同一凭证")
        XCTAssertEqual(transport.linkedRefreshCount, 0, "绑定失败不触发任何权益变更")

        // 重启：拒绝记录已落盘，不因进程重启而重新提交
        let restarted = makeCoordinator()
        await tenRoundsOfResume(restarted, token: token)
        XCTAssertEqual(transport.sent.count, 1, "重启后仍不重提")

        // 新授权（新凭证）可以恢复
        transport.outcomes = []
        restarted.newAuthorization(identityToken: self.token(expiringIn: 300))
        await restarted.drainQueue()
        XCTAssertEqual(transport.sent.count, 2)
        XCTAssertEqual(transport.sent.last?.source, .newAuthorization)
        XCTAssertEqual(restarted.state, .linked)
    }

    func testLocallyExpiredSavedCredentialIsNotSubmitted() async {
        // 登录时凭证有效，用户隔天再打开：保存的凭证早已过期
        let coordinator = makeCoordinator()
        let token = self.token(expiringIn: 300)
        clock = clock.addingTimeInterval(24 * 3600)
        await tenRoundsOfResume(coordinator, token: token)
        XCTAssertEqual(transport.sent.count, 0, "本地能看出已过期的凭证不外发")
        XCTAssertEqual(coordinator.state, .needsReauthorization)
    }

    func testCredentialWithoutReadableExpiryIsLeftToTheServer() async {
        // 解析不出到期时间：不据此拦截，交给服务端判定（过期时间只是停止重提的提示，不是授权依据）
        let coordinator = makeCoordinator()
        await coordinator.resume(identityToken: "opaque-token-without-expiry")
        await coordinator.drainQueue()
        XCTAssertEqual(transport.sent.count, 1)
    }

    func testSameRejectedTokenViaNewAuthorizationIsNotSubmitted() async {
        let coordinator = makeCoordinator()
        let token = self.token(expiringIn: 300)
        transport.outcomes = [.failure(APIError.appleIdentityRejected)]
        coordinator.newAuthorization(identityToken: token)
        await coordinator.drainQueue()
        coordinator.newAuthorization(identityToken: token)
        await coordinator.drainQueue()
        XCTAssertEqual(transport.sent.count, 1, "同一张被拒的凭证不能经「新登录」入口洗白")
        XCTAssertEqual(coordinator.state, .needsReauthorization)
    }

    // MARK: - 临时故障与退避

    func testTransientFailureBacksOffOneFiveThirtyMinutesThenStopsAndSurvivesRestart() async {
        let coordinator = makeCoordinator()
        // 有效期要盖过本用例推进的全部时间（含末尾的 3 天），否则会先被判为本地过期
        let token = self.token(expiringIn: 30 * 24 * 3600)
        transport.outcomes = [
            .failure(APIError.networkUnavailable),
            .failure(APIError.appleIdentityUnavailable),
            .failure(APIError.timeout),
            .failure(APIError.networkUnavailable),
        ]
        coordinator.newAuthorization(identityToken: token)
        await coordinator.drainQueue()
        XCTAssertEqual(transport.sent.count, 1)
        XCTAssertEqual(coordinator.state, .deferred(until: clock.addingTimeInterval(60)))
        XCTAssertFalse(coordinator.state.needsUserAction, "临时故障不是凭证失效，不提示重新授权")

        // 未到 1 分钟：反复切前后台零外发
        for _ in 0..<5 {
            clock = clock.addingTimeInterval(10)
            await resumeAndSettle(coordinator, token: token)
        }
        XCTAssertEqual(transport.sent.count, 1)
        // 到点：补发一次，进入 5 分钟退避
        clock = clock.addingTimeInterval(30)
        await resumeAndSettle(coordinator, token: token)
        XCTAssertEqual(transport.sent.count, 2)
        XCTAssertEqual(coordinator.state, .deferred(until: clock.addingTimeInterval(300)))

        // 重启：退避计划已落盘，不立即重试
        let restarted = makeCoordinator()
        XCTAssertEqual(restarted.state, .deferred(until: clock.addingTimeInterval(300)))
        await resumeAndSettle(restarted, token: token)
        XCTAssertEqual(transport.sent.count, 2, "重启不清零退避计划")

        // 到点第二次补发 → 30 分钟退避；第三次补发仍失败 → 用尽，停止自动重试
        clock = clock.addingTimeInterval(301)
        await resumeAndSettle(restarted, token: token)
        XCTAssertEqual(transport.sent.count, 3)
        XCTAssertEqual(restarted.state, .deferred(until: clock.addingTimeInterval(1800)))
        clock = clock.addingTimeInterval(1801)
        await resumeAndSettle(restarted, token: token)
        XCTAssertEqual(transport.sent.count, 4)
        XCTAssertEqual(restarted.state, .exhausted)

        // 用尽后：时间再走、再重启，都不再自动补发
        clock = clock.addingTimeInterval(3 * 24 * 3600)
        await resumeAndSettle(restarted, token: token)
        XCTAssertEqual(transport.sent.count, 4)
        let restartedAgain = makeCoordinator()
        XCTAssertEqual(restartedAgain.state, .exhausted)
        await resumeAndSettle(restartedAgain, token: token)
        XCTAssertEqual(transport.sent.count, 4, "退避三次后不再自动重试，等新凭证或用户主动恢复")

        // 用户主动恢复：重置退避，立即再试一次；这次成功
        transport.outcomes = []
        await restartedAgain.userRestore(identityToken: token)
        await restartedAgain.drainQueue()
        XCTAssertEqual(transport.sent.count, 5)
        XCTAssertEqual(restartedAgain.state, .linked)
    }

    func testUnlinkFailureIsRetriedAfterBackoffAndSurvivesRestart() async {
        // B1-08 离线解绑后恢复：设备离线时退出，解绑没发出去；恢复联网后必须补发
        let coordinator = makeCoordinator()
        coordinator.newAuthorization(identityToken: self.token(expiringIn: 300))
        await coordinator.drainQueue()
        transport.outcomes = [.failure(APIError.networkUnavailable)]
        coordinator.signOut()
        await coordinator.drainQueue()
        XCTAssertEqual(coordinator.state, .deferred(until: clock.addingTimeInterval(60)), "解绑未确认：不显示已同步")
        XCTAssertEqual(transport.sent.last?.isLink, false)

        // 未到点：不补发
        clock = clock.addingTimeInterval(30)
        await resumeAndSettle(coordinator, token: self.token(expiringIn: 300))
        XCTAssertEqual(transport.sent.count, 2, "未到重试时间不补发")

        // 重启后退避计划仍在；到点后由「补发搁置解绑」入口发出，不依赖登录态
        let restarted = makeCoordinator()
        XCTAssertEqual(restarted.state, .deferred(until: clock.addingTimeInterval(30)))
        clock = clock.addingTimeInterval(31)
        transport.outcomes = []
        restarted.resumePendingWrites()
        await restarted.drainQueue()
        XCTAssertEqual(transport.sent.map(\.isLink), [true, false, false])
        XCTAssertEqual(transport.sent.last?.source, .signOut)
        XCTAssertEqual(transport.unlinkedRefreshCount, 1)
        XCTAssertEqual(restarted.state, .idle)
        XCTAssertNil(store.stored.pendingUnlinkSource)

        // 已退出：即使恢复入口被喂入凭证也不再绑定
        await resumeAndSettle(restarted, token: self.token(expiringIn: 300))
        XCTAssertEqual(transport.sent.count, 3)
    }

    func testDeviceSessionRejectionIsTransientNotCredentialRejection() async {
        let coordinator = makeCoordinator()
        transport.outcomes = [.failure(APIError.deviceSessionRejected), .failure(APIError.appleLinkStale(currentGeneration: nil))]
        coordinator.newAuthorization(identityToken: self.token(expiringIn: 24 * 3600))
        await coordinator.drainQueue()
        XCTAssertEqual(coordinator.state, .deferred(until: clock.addingTimeInterval(60)), "设备会话问题退避后可恢复")
        XCTAssertNotEqual(coordinator.state, .needsReauthorization)
    }

    func testStaleResponseRealignsGenerationAndResendsOnlyOnce() async {
        let coordinator = makeCoordinator()
        // 服务端代次 9 高于本地（卸载重装后本地计数从头开始）
        transport.outcomes = [.failure(APIError.appleLinkStale(currentGeneration: 9))]
        coordinator.newAuthorization(identityToken: self.token(expiringIn: 300))
        await coordinator.drainQueue()
        XCTAssertEqual(transport.sent.map(\.generation), [1, 10], "对齐到服务端代次之后只重发一次")
        XCTAssertEqual(coordinator.state, .linked)

        // 连续两次冲突：不再重发，交由权益状态刷新对账
        transport.outcomes = [
            .failure(APIError.appleLinkStale(currentGeneration: 20)),
            .failure(APIError.appleLinkStale(currentGeneration: 20)),
        ]
        let next = makeCoordinator()
        await resumeAndSettle(next, token: self.token(expiringIn: 300))
        await next.drainQueue()
        XCTAssertEqual(transport.sent.count, 4)
        XCTAssertEqual(next.state, .idle)
    }

    // MARK: - 切换账号与迟到结果（B1-07）

    func testAccountSwitchDiscardsLateResultOfPreviousAccount() async {
        let coordinator = makeCoordinator()
        let tokenA = self.token(expiringIn: 300, marker: "account-a")
        let tokenB = self.token(expiringIn: 300, marker: "account-b")

        // A 的绑定请求挂在网上
        let heldA = ReleaseBox()
        transport.hold = { index, continuation in
            if index == 0 { heldA.continuation = continuation } else { continuation.resume() }
        }
        coordinator.newAuthorization(identityToken: tokenA)
        await waitUntil { heldA.isHeld }

        // 用户退出、B 登录——A 的请求还挂在网络上
        coordinator.signOut()
        coordinator.newAuthorization(identityToken: tokenB)
        await Task.yield()
        XCTAssertEqual(transport.sent.map(\.isLink), [true], "解绑与 B 的绑定排在 A 的在途请求之后")
        XCTAssertEqual(coordinator.state, .syncing)

        // A 的请求这时才返回成功
        heldA.release()
        await coordinator.drainQueue()

        XCTAssertEqual(
            transport.sent.map(\.source),
            [.newAuthorization, .signOut, .newAuthorization],
            "外发顺序：A 绑定 → 解绑 → B 绑定"
        )
        XCTAssertEqual(transport.sent.map(\.generation), [1, 2, 3], "同一设备的写操作代次递增")
        XCTAssertEqual(coordinator.state, .linked, "最终状态由 B 的绑定决定")
        XCTAssertEqual(transport.sent.last?.token, tokenB)
        XCTAssertEqual(transport.linkedRefreshCount, 1, "A 的迟到成功不触发权益刷新")
        XCTAssertEqual(store.stored.linkedTokenFingerprint, AppleDeviceLinkCoordinator.fingerprint(of: tokenB), "落盘的是 B 的指纹，不是 A 的")
    }

    func testLateFailureOfPreviousAccountDoesNotChangeCurrentState() async {
        let coordinator = makeCoordinator()
        let heldA = ReleaseBox()
        transport.hold = { index, continuation in
            if index == 0 { heldA.continuation = continuation } else { continuation.resume() }
        }
        transport.outcomes = [.failure(APIError.appleIdentityRejected)]
        coordinator.newAuthorization(identityToken: self.token(expiringIn: 300, marker: "account-a"))
        await waitUntil { heldA.isHeld }
        coordinator.signOut()
        coordinator.newAuthorization(identityToken: self.token(expiringIn: 300, marker: "account-b"))
        heldA.release()
        await coordinator.drainQueue()

        XCTAssertEqual(coordinator.state, .linked, "A 的迟到拒绝不会被记成 B 的凭证被拒")
        XCTAssertNil(store.stored.rejectedTokenFingerprint)
    }

    func testSignOutUnlinksOnceAndResumeAfterSignOutSendsNothing() async {
        let coordinator = makeCoordinator()
        coordinator.newAuthorization(identityToken: self.token(expiringIn: 300))
        await coordinator.drainQueue()
        coordinator.signOut()
        XCTAssertEqual(coordinator.state, .syncing, "解绑未确认前不显示已同步")
        await coordinator.drainQueue()
        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertEqual(transport.sent.map(\.isLink), [true, false])
        XCTAssertEqual(transport.sent.last?.source, .signOut)
        XCTAssertEqual(transport.unlinkedRefreshCount, 1)
        XCTAssertNil(store.stored.linkedTokenFingerprint)

        // 退出后哪怕再被喂入旧凭证，也没有待同步的绑定
        await resumeAndSettle(coordinator, token: self.token(expiringIn: 300))
        XCTAssertEqual(transport.sent.count, 2, "退出后恢复入口不再发起绑定")
    }

    func testUserRestoreDoesNotBypassRejection() async {
        let coordinator = makeCoordinator()
        let token = self.token(expiringIn: 300)
        transport.outcomes = [.failure(APIError.appleIdentityRejected)]
        coordinator.newAuthorization(identityToken: token)
        await coordinator.drainQueue()
        await coordinator.userRestore(identityToken: token)
        await coordinator.drainQueue()
        XCTAssertEqual(transport.sent.count, 1, "手动重试不得绕过服务端对同一凭证的拒绝")
        XCTAssertEqual(coordinator.state, .needsReauthorization)
    }

    // MARK: - 凭证工具

    func testPendingUnlinkSurvivesTerminationBeforeFirstResponse() async {
        store.stored.signedOut = true
        store.stored.pendingUnlinkSource = AppleDeviceLinkSource.signOut.rawValue
        let restarted = makeCoordinator()
        restarted.resumePendingWrites()
        restarted.resumePendingWrites()
        await restarted.drainQueue()
        XCTAssertEqual(transport.sent.map(\.isLink), [false])
        XCTAssertNil(store.stored.pendingUnlinkSource)
    }

    func testOfflineLogoutBlocksSharedStatusAndNewLoginSupersedesUnlink() async {
        let coordinator = makeCoordinator()
        let a = token(expiringIn: 300)
        coordinator.newAuthorization(identityToken: a)
        await coordinator.drainQueue()
        let old = AppleMembershipContext(epoch: coordinator.sessionEpoch, generation: coordinator.sharingGeneration(for: a))
        XCTAssertTrue(old.acceptsPlus(origin: "shared", verifiedLocal: false))
        transport.outcomes = [.failure(APIError.networkUnavailable)]
        coordinator.signOut()
        await coordinator.drainQueue()
        let current = AppleMembershipContext(epoch: coordinator.sessionEpoch, generation: coordinator.sharingGeneration(for: a))
        XCTAssertNotEqual(current, old)
        XCTAssertFalse(current.acceptsPlus(origin: "shared", verifiedLocal: false))
        XCTAssertFalse(current.acceptsPlus(origin: nil, verifiedLocal: false))
        XCTAssertTrue(current.acceptsPlus(origin: "direct", verifiedLocal: false))
        XCTAssertTrue(current.acceptsPlus(origin: nil, verifiedLocal: true))
        let b = token(expiringIn: 300)
        coordinator.newAuthorization(identityToken: b)
        await coordinator.drainQueue()
        clock.addTimeInterval(61)
        coordinator.resumePendingWrites()
        await coordinator.drainQueue()
        XCTAssertNil(store.stored.pendingUnlinkSource)
        XCTAssertEqual(coordinator.sharingGeneration(for: a), 0)
        XCTAssertEqual(coordinator.sharingGeneration(for: b), 3)
        XCTAssertEqual(transport.sent.map(\.isLink), [true, false, true])
    }

    func testUserRestoreRetriesTransientLinkWithoutWaitingOrDuplicating() async {
        let coordinator = makeCoordinator()
        let credential = token(expiringIn: 300)
        transport.outcomes = [.failure(APIError.networkUnavailable)]
        coordinator.newAuthorization(identityToken: credential)
        await coordinator.drainQueue()
        await coordinator.userRestore(identityToken: credential)
        await coordinator.drainQueue()
        XCTAssertEqual(transport.sent.map(\.source), [.newAuthorization, .userRestore])
        XCTAssertEqual(coordinator.state, .linked)
    }

    func testExhaustedUnlinkRequiresExplicitRecovery() async {
        store.stored.signedOut = true
        store.stored.pendingUnlinkSource = AppleDeviceLinkSource.accountDeletion.rawValue
        store.stored.exhausted = true
        let coordinator = makeCoordinator()
        coordinator.resumePendingWrites()
        XCTAssertEqual(coordinator.state, .exhausted)
        coordinator.retryPendingUnlink()
        await coordinator.drainQueue()
        XCTAssertEqual(transport.sent.map(\.source), [.accountDeletion])
        XCTAssertNil(store.stored.pendingUnlinkSource)
    }

    func testFingerprintIsStableOpaqueAndDistinct() {
        let token = self.token(expiringIn: 300, marker: "fingerprint-me")
        let fingerprint = AppleDeviceLinkCoordinator.fingerprint(of: token)
        XCTAssertEqual(fingerprint, AppleDeviceLinkCoordinator.fingerprint(of: token))
        XCTAssertEqual(fingerprint.count, 32)
        XCTAssertNotEqual(fingerprint, AppleDeviceLinkCoordinator.fingerprint(of: self.token(expiringIn: 300, marker: "other")))
        XCTAssertFalse(fingerprint.contains("apple-user"), "指纹不含凭证内容")
    }

    func testLocalExpiryReading() {
        let live = self.token(expiringIn: 60)
        XCTAssertFalse(AppleDeviceLinkCoordinator.isLocallyExpired(live, now: clock))
        XCTAssertTrue(AppleDeviceLinkCoordinator.isLocallyExpired(live, now: clock.addingTimeInterval(61)))
        XCTAssertFalse(AppleDeviceLinkCoordinator.isLocallyExpired("not-a-jwt", now: clock), "解析不出到期时间不判过期")
    }
}

private extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
