//
//  AppleDeviceLinkCoordinator.swift
//  Holo
//
//  Apple 账号与设备绑定的状态机（B1，2026-12-19）。
//
//  管一件事：本机登录态与服务端的设备绑定是否同步——
//  什么时候可以提交绑定、什么时候必须停、失败了怎么退避、切换账号时旧结果怎么作废。
//  不碰界面与系统框架：网络发送、持久化、时钟、回调全部注入，行为可被完整测试。
//
//  三条硬规则（来自线上 12 次 POST 绑定全 401 的治理要求）：
//  1. 被服务端拒绝过的凭证不再重提；本地能看出已过期的凭证也不提交。拒绝记录与退避计划
//     都落盘——重启、反复切前后台都不会重新进入无限重试。
//  2. 每次登录是一个「代次」。登录 / 退出 / 撤销 / 删除都会换代次；旧代次的在途结果一律丢弃，
//     不写入新状态。同一设备的绑定与解绑串行执行，且每个写请求带持久递增的写入代次，
//     服务端据此拒绝网络上迟到的旧写入。
//  3. 未收到服务端确认不显示已同步；绑定失败、解绑失败都不影响本机已验证的直购。
//

import CryptoKit
import Foundation

/// 写操作的动作来源。随请求头 x-holo-link-source 上送，服务端只用于观测计数。
enum AppleDeviceLinkSource: String {
    case newAuthorization = "new_authorization"
    case resume = "resume"
    case userRestore = "user_restore"
    case signOut = "sign_out"
    case credentialRevoked = "credential_revoked"
    case accountDeletion = "account_deletion"
}

enum AppleDeviceLinkState: Equatable {
    /// 没有待同步的绑定（未登录，或已解绑）
    case idle
    /// 有写操作在途
    case syncing
    /// 服务端已确认绑定
    case linked
    /// 服务端拒绝过当前凭证，或本地凭证已过期：需重新授权 Apple 账号，停止重提
    case needsReauthorization
    /// 临时故障 / 网络中断：到指定时刻再试
    case deferred(until: Date)
    /// 退避三次用尽：等新凭证或用户主动恢复
    case exhausted

    /// 需要提示用户重新验证 Apple 账号的状态
    var needsUserAction: Bool {
        self == .needsReauthorization || self == .exhausted
    }
}

/// 落盘的同步进度。只存令牌的不可逆指纹与退避计划——不复制持久化任何令牌。
nonisolated struct AppleDeviceLinkProgress: Equatable, Codable {
    /// 写入代次：同一设备每个绑定 / 解绑请求递增一次，随请求上送
    var linkGeneration = 0
    /// 最近一次服务端确认绑定的凭证指纹
    var linkedTokenFingerprint: String?
    /// 最近一次被服务端拒绝的凭证指纹
    var rejectedTokenFingerprint: String?
    /// 临时故障的连续退避次数（最多 3）
    var retryAttempt = 0
    var nextEligibleAt: Date?
    var exhausted = false
    /// 因临时故障待补发的解绑（动作来源原始值）。退出后没有凭证可依据，
    /// 靠它记住「解绑还没被服务端确认」，重启后仍会补发
    var pendingUnlinkSource: String? = nil
    /// 上一次账号变更是退出 / 撤销 / 删除且之后没有新登录。重启后据此拒绝恢复入口的凭证——
    /// 这个状态只在内存里的话，重启后就丢了
    var signedOut = false
}

/// 非隔离协议：协调器本身在主线程，只在主线程调用它；存取实现不依赖主线程，
/// 因此可以直接作为登录服务的默认参数（默认参数在非隔离上下文求值）。
nonisolated protocol AppleDeviceLinkProgressStore: AnyObject {
    func load() -> AppleDeviceLinkProgress
    func save(_ progress: AppleDeviceLinkProgress)
}

/// 进度存 UserDefaults（一份 Codable）。与登录态分开放：登录态在 Keychain，这里只有指纹与计数。
nonisolated final class UserDefaultsAppleDeviceLinkProgressStore: AppleDeviceLinkProgressStore {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "holo.appleDeviceLink.progress") {
        self.defaults = defaults
        self.key = key
    }

    func load() -> AppleDeviceLinkProgress {
        guard let data = defaults.data(forKey: key) else { return AppleDeviceLinkProgress() }
        return (try? JSONDecoder().decode(AppleDeviceLinkProgress.self, from: data)) ?? AppleDeviceLinkProgress()
    }

    func save(_ progress: AppleDeviceLinkProgress) {
        if let data = try? JSONEncoder().encode(progress) {
            defaults.set(data, forKey: key)
        }
    }
}

@MainActor
final class AppleDeviceLinkCoordinator {
    enum Operation {
        case link(identityToken: String, source: AppleDeviceLinkSource)
        case unlink(source: AppleDeviceLinkSource)

        var source: AppleDeviceLinkSource {
            switch self {
            case .link(_, let source): return source
            case .unlink(let source): return source
            }
        }

        /// 绑定操作对应的凭证；解绑为 nil
        var identityToken: String? {
            if case .link(let token, _) = self { return token }
            return nil
        }
    }

    typealias Sender = @MainActor (Operation, _ generation: Int) async throws -> Void

    /// 临时故障的退避序列：1 分钟、5 分钟、30 分钟；最多三次自动补发
    static let retryDelays: [TimeInterval] = [60, 300, 1800]

    private let send: Sender
    private let store: AppleDeviceLinkProgressStore
    private let now: () -> Date
    /// 服务端确认绑定后调用：只重取权益状态，不再写绑定
    private let onLinked: () async -> Void
    /// 服务端确认解绑后调用：重取权益状态
    private let onUnlinked: () async -> Void

    private(set) var state: AppleDeviceLinkState {
        didSet { onStateChange?(state) }
    }
    /// 状态变化通知（外观层据此同步可观察属性）
    var onStateChange: ((AppleDeviceLinkState) -> Void)?
    private var progress: AppleDeviceLinkProgress
    /// 登录代次：新登录 / 退出 / 撤销 / 删除时递增。旧代次的回调一律作废
    private(set) var sessionEpoch = 0

    /// 0 表示本机直购可用、禁止从设备历史关联继承会员。
    func sharingGeneration(for token: String?) -> Int {
        guard acceptsResume, let token, state == .linked,
              progress.pendingUnlinkSource == nil,
              progress.linkedTokenFingerprint == Self.fingerprint(of: token) else { return 0 }
        return progress.linkGeneration
    }
    /// 当前登录代次等待同步的凭证。仅驻留内存；持久化的只有它的指纹
    private var pendingToken: String?
    /// 是否处于已登录状态（可以接受恢复入口的凭证）。退出 / 撤销 / 删除后关闭，
    /// 直到下一次新登录才重新打开——否则退出之后恢复入口再被喂入凭证会重新发起绑定。
    /// 随进度落盘，重启后仍成立。
    private var acceptsResume: Bool
    private var queueTail: Task<Void, Never>?
    private var autoRetryTask: Task<Void, Never>?
    /// 已做过一次「代次对齐后重发」的登录代次，防冲突重发成环
    private var realignedEpochs: Set<Int> = []

    init(
        send: @escaping Sender,
        store: AppleDeviceLinkProgressStore,
        now: @escaping () -> Date = Date.init,
        onLinked: @escaping () async -> Void = {},
        onUnlinked: @escaping () async -> Void = {}
    ) {
        self.send = send
        self.store = store
        self.now = now
        self.onLinked = onLinked
        self.onUnlinked = onUnlinked
        self.progress = store.load()
        self.acceptsResume = !progress.signedOut
        // 冷启动按落盘进度恢复：被拒 / 用尽的状态不因进程重启而清零。
        // 初始化期间的赋值不触发 didSet，此时外观层尚未接上通知
        if progress.exhausted {
            state = .exhausted
        } else if let until = progress.nextEligibleAt {
            state = .deferred(until: until)
        } else {
            state = progress.linkedTokenFingerprint == nil ? .idle : .linked
        }
    }

    // MARK: - 对外入口

    /// 新登录成功：用本次凭证发起一次绑定，重置上一轮的退避与拒绝记录。
    func newAuthorization(identityToken: String) {
        sessionEpoch += 1
        acceptsResume = true
        progress.signedOut = false
        progress.pendingUnlinkSource = nil
        progress.linkedTokenFingerprint = nil
        pendingToken = identityToken
        autoRetryTask?.cancel()
        // 同一张被拒过的令牌不再提交：必须真正重新授权拿到新凭证
        if progress.rejectedTokenFingerprint == Self.fingerprint(of: identityToken) {
            persist()
            state = .needsReauthorization
            return
        }
        progress.retryAttempt = 0
        progress.nextEligibleAt = nil
        progress.exhausted = false
        progress.rejectedTokenFingerprint = nil
        persist()
        state = .syncing
        enqueue(.link(identityToken: identityToken, source: .newAuthorization), epoch: sessionEpoch)
    }

    /// 用户主动恢复时，已退出的设备只能重试解绑，绝不重放旧登录。
    func retryPendingUnlink() {
        guard progress.signedOut, progress.pendingUnlinkSource != nil, state != .syncing else { return }
        clearRetry()
        resumePendingWrites()
    }

    /// 冷启动 / 回前台：补发因临时故障搁置的解绑。与登录态无关——
    /// 设备离线时退出，恢复联网后服务端绑定必须被解掉，共享权益才会失效。
    func resumePendingWrites() {
        guard let source = progress.pendingUnlinkSource,
              progress.signedOut, !progress.exhausted, state != .syncing,
              let linkSource = AppleDeviceLinkSource(rawValue: source) else { return }
        if let until = progress.nextEligibleAt, now() < until {
            // 冷启动可能在退避中；即使一直留在前台也要在到期时自动恢复。
            scheduleAutoRetry(at: until)
            return
        }
        state = .syncing
        enqueue(.unlink(source: linkSource), epoch: sessionEpoch)
    }

    /// 冷启动 / 回前台的恢复入口。传入当前保存的登录凭证。
    /// 已退出、已绑定、被拒、本地已过期、未到重试时间、退避用尽——这些情况都不发请求。
    func resume(identityToken: String) async {
        resumePendingWrites()
        guard acceptsResume else { return }
        if pendingToken == nil { pendingToken = identityToken }
        await resumeIfNeeded()
    }

    /// 用户在恢复权益入口主动重试：重置临时故障的退避计数，立即再试一次。
    /// 不绕过固定拒绝——被服务端拒过的同一张凭证仍需重新授权。
    func userRestore(identityToken: String) async {
        guard acceptsResume else { return }
        guard state != .syncing else { return }
        pendingToken = identityToken
        if progress.rejectedTokenFingerprint == Self.fingerprint(of: identityToken)
            || Self.isLocallyExpired(identityToken, now: now()) {
            state = .needsReauthorization
            return
        }
        progress.retryAttempt = 0
        progress.nextEligibleAt = nil
        progress.exhausted = false
        autoRetryTask?.cancel()
        persist()
        state = .syncing
        enqueue(.link(identityToken: identityToken, source: .userRestore), epoch: sessionEpoch)
    }

    /// 主动退出登录：解绑本机。本地立即视为未同步，不等服务端确认。
    func signOut() {
        beginAccountChange(source: .signOut)
    }

    /// Apple 侧撤销了授权（系统通知或凭证状态查询返回 revoked）：同样解绑本机。
    func credentialRevoked() {
        beginAccountChange(source: .credentialRevoked)
    }

    /// 账号删除：解绑本机。
    func accountDeleted() {
        beginAccountChange(source: .accountDeletion)
    }

    // MARK: - 内部

    private func beginAccountChange(source: AppleDeviceLinkSource) {
        sessionEpoch += 1
        acceptsResume = false
        progress.signedOut = true
        pendingToken = nil
        autoRetryTask?.cancel()
        progress.linkedTokenFingerprint = nil
        progress.retryAttempt = 0
        progress.nextEligibleAt = nil
        progress.exhausted = false
        // 新的解绑取代此前搁置的那次（同一设备只需要解一次）
        progress.pendingUnlinkSource = source.rawValue
        persist()
        state = .syncing
        enqueue(.unlink(source: source), epoch: sessionEpoch)
    }

    private func resumeIfNeeded() async {
        if progress.signedOut {
            resumePendingWrites()
            return
        }
        guard let token = pendingToken else { return }
        if state == .syncing { return }
        let fingerprint = Self.fingerprint(of: token)

        // 已绑定凭证过期只影响再次提交，不会撤销已核验的关联。
        if progress.linkedTokenFingerprint == fingerprint {
            state = .linked
            return
        }
        if progress.rejectedTokenFingerprint == fingerprint || Self.isLocallyExpired(token, now: now()) {
            state = .needsReauthorization
            return
        }
        if progress.exhausted {
            state = .exhausted
            return
        }
        if case .deferred(let until) = state, now() < until {
            scheduleAutoRetry(at: until)
            return
        }
        state = .syncing
        enqueue(.link(identityToken: token, source: .resume), epoch: sessionEpoch)
    }

    /// 同一设备的写操作排成一条队：前一个完成（成功、失败或超时）后才发下一个
    private func enqueue(_ operation: Operation, epoch: Int) {
        let previous = queueTail
        queueTail = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await self.perform(operation, epoch: epoch)
        }
    }

    private func perform(_ operation: Operation, epoch: Int) async {
        // 换号 / 退出之后才轮到执行的旧绑定不再外发（已经在外面的拦不住，由服务端代次拒绝）。
        // 解绑是清理动作，只会让状态更安全：无论是否换代次都必须执行——
        // 否则「退出后立刻登录另一账号」时解绑被跳过，新账号绑定一旦失败，设备仍挂在旧账号名下。
        if case .link = operation, epoch != sessionEpoch { return }
        progress.linkGeneration += 1
        persist()
        let generation = progress.linkGeneration

        do {
            try await send(operation, generation)
        } catch {
            // 旧代次的失败不写入新状态
            guard epoch == sessionEpoch else { return }
            handleFailure(error, operation: operation, epoch: epoch)
            return
        }

        // 旧代次的成功也不写入新状态（随后排队的解绑 / 新绑定会给出正确状态）
        guard epoch == sessionEpoch else { return }

        switch operation {
        case .link(let token, _):
            progress.linkedTokenFingerprint = Self.fingerprint(of: token)
            clearRetry()
            state = .linked
            // 绑定已确认：之后只重取状态，不再写绑定
            await onLinked()
        case .unlink:
            progress.linkedTokenFingerprint = nil
            progress.pendingUnlinkSource = nil
            clearRetry()
            state = .idle
            await onUnlinked()
        }
    }

    private func handleFailure(_ error: Error, operation: Operation, epoch: Int) {
        switch error as? APIError {
        case .appleIdentityRejected:
            // 服务端明确拒绝这张凭证：记下指纹，本次登录不再重提
            if let token = operation.identityToken {
                progress.rejectedTokenFingerprint = Self.fingerprint(of: token)
            }
            progress.retryAttempt = 0
            progress.nextEligibleAt = nil
            state = .needsReauthorization
            persist()

        case .appleLinkStale(let currentGeneration):
            // 服务端的写入代次不低于本地（常见于卸载重装后本地计数从头开始）。
            // 对齐后重发一次；若仍冲突则停止，交由前台链路重取权益状态对账。
            progress.linkGeneration = max(progress.linkGeneration, currentGeneration ?? 0)
            persist()
            if !realignedEpochs.contains(epoch) {
                realignedEpochs.insert(epoch)
                enqueue(operation, epoch: epoch)
            } else {
                // 连续冲突：以服务端状态为准，停止重发，交由前台链路重取权益状态对账
                if case .unlink = operation {
                    progress.exhausted = true
                    state = .exhausted
                } else {
                    state = .idle
                }
                persist()
            }

        default:
            // 网络中断、超时、Apple 公钥服务暂不可用、设备会话问题、未知错误：
            // 都不是「凭证无效」，保留待同步、退避后再试，有界
            scheduleRetry(operation: operation)
        }
    }

    private func scheduleRetry(operation: Operation) {
        guard progress.retryAttempt < Self.retryDelays.count else {
            progress.retryAttempt = 0
            progress.nextEligibleAt = nil
            progress.exhausted = true
            persist()
            state = .exhausted
            return
        }
        if case .unlink(let source) = operation {
            progress.pendingUnlinkSource = source.rawValue
        }
        let delay = Self.retryDelays[progress.retryAttempt]
        progress.retryAttempt += 1
        let until = now().addingTimeInterval(delay)
        progress.nextEligibleAt = until
        persist()
        state = .deferred(until: until)
        scheduleAutoRetry(at: until)
    }

    private func clearRetry() {
        progress.retryAttempt = 0
        progress.nextEligibleAt = nil
        progress.exhausted = false
        persist()
    }

    /// 在前台时到点自动补发；App 进后台后系统会挂起计时，回前台的恢复入口会再兜一次
    private func scheduleAutoRetry(at date: Date) {
        autoRetryTask?.cancel()
        let delay = max(0, date.timeIntervalSince(now()))
        autoRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.resumeIfNeeded()
        }
    }

    private func persist() {
        store.save(progress)
    }

    /// 等待排队的写操作全部结束（测试与退出前对账用）
    func drainQueue() async {
        await queueTail?.value
    }

    /// 取消尚未到点的自动重试（测试收尾、进程即将退出时调用）
    func cancelPendingWork() {
        autoRetryTask?.cancel()
    }

    // MARK: - 凭证指纹与有效期

    /// 令牌的不可逆指纹（SHA-256 前 16 字节）。只用于识别「是不是同一张凭证」，不还原内容。
    static func fingerprint(of token: String) -> String {
        let digest = SHA256.hash(data: Data(token.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// 凭证是否已过有效期。只读令牌自带的到期时间，仅用于「何时停止重复提交」，
    /// 不作为授权依据；解析不出到期时间时不据此拦截，交由服务端判定。
    static func isLocallyExpired(_ token: String, now: Date) -> Bool {
        guard let expiry = expiry(of: token) else { return false }
        return expiry <= now.timeIntervalSince1970
    }

    private static func expiry(of jsonWebToken: String) -> TimeInterval? {
        let segments = jsonWebToken.split(separator: ".")
        guard segments.count == 3 else { return nil }
        var base64 = segments[1].replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        guard let payload = Data(base64Encoded: base64),
              let claims = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let expiry = claims["exp"] as? NSNumber else {
            return nil
        }
        return expiry.doubleValue
    }
}
