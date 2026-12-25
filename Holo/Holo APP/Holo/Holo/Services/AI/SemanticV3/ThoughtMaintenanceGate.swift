//
//  ThoughtMaintenanceGate.swift
//  Holo
//
//  后台维护的「这个主题现在值得再试吗」决策（B3，2026-12-19）。
//
//  问题：维护者每拍处理一个主题；某个主题的请求稳定失败（最常见是 400）时，
//  每拍都选中它、失败、下一拍再选它——同一份无效输入被无限重发，后面的主题永远轮不到。
//  线上七天 category-brief 7,208 次请求零成功即由此而来。
//
//  三条规则：
//  · 同一份输入被确定性拒绝（本地不合规、服务端 400/413/422）后不再外发；
//    证据变了或本地规则升版后放行一次验证。
//  · 临时性失败（429、502、网络）只推迟到明确的到期时刻，到期后即使输入没变也放行一次。
//  · 轮转：上一拍处理过的主题这一拍排在最后，任何单个主题都堵不住其余主题。
//
//  记录只存本机 UserDefaults，键为主题 ID，内容是输入摘要、原因枚举与时间——
//  不含笔记内容，不上传，不进 CloudKit。拒绝记录 30 天后自动清理，不会永久封死一个主题。
//

import Foundation

/// 一条输入被拒 / 被推迟的记录
nonisolated struct ThoughtMaintenanceRejection: Codable, Equatable {
    /// 实际规范化后的证据摘要：证据变了它就变
    let digest: String
    /// 固定枚举原因：`local:<本地不合规>`、`server:<状态码>`、`deferred:<类别>`，不含任何内容
    let reason: String
    /// 判定时使用的本地规则版本：截断 / 清洗规则升版后允许每个主题再验证一次
    let ruleVersion: Int
    let recordedAt: Date
    /// 非 nil 表示这是有明确到期时间的推迟；nil 表示确定性拒绝
    let deferredUntil: Date?
    // 兼容旧记录。首次失败后允许 3 次自动补发，第 4 次失败封停同输入。
    var attempts: Int? = nil
}

nonisolated protocol ThoughtMaintenanceRejectionStore: AnyObject {
    func loadAll() -> [String: ThoughtMaintenanceRejection]
    func save(_ rejection: ThoughtMaintenanceRejection, forKey key: String)
    func removeValue(forKey key: String)
}

nonisolated final class UserDefaultsThoughtMaintenanceRejectionStore: ThoughtMaintenanceRejectionStore {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "holo.thoughtMaintenance.rejections") {
        self.defaults = defaults
        self.key = key
    }

    func loadAll() -> [String: ThoughtMaintenanceRejection] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: ThoughtMaintenanceRejection].self, from: data)) ?? [:]
    }

    func save(_ rejection: ThoughtMaintenanceRejection, forKey key: String) {
        var all = loadAll()
        all[key] = rejection
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: self.key)
        }
    }

    func removeValue(forKey key: String) {
        var all = loadAll()
        all[key] = nil
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: self.key)
        }
    }
}

nonisolated final class ThoughtMaintenanceGate: @unchecked Sendable {
    static let shared = ThoughtMaintenanceGate(store: UserDefaultsThoughtMaintenanceRejectionStore())

    /// 本地截断 / 清洗规则的版本。规则变化时递增，所有主题各放行一次验证。
    static let ruleVersion = 1
    /// 被拒记录的保留期
    static let retention: TimeInterval = 30 * 24 * 3600

    private let lock = NSLock()
    private let store: ThoughtMaintenanceRejectionStore
    private let now: () -> Date
    private let ruleVersion: Int
    /// 上一拍处理过的主题：用于轮转
    private var lastHandled: UUID?

    init(store: ThoughtMaintenanceRejectionStore,
         now: @escaping () -> Date = Date.init,
         ruleVersion: Int = ThoughtMaintenanceGate.ruleVersion) {
        self.store = store
        self.now = now
        self.ruleVersion = ruleVersion
        // 加载时丢弃过期的记录
        let current = now()
        for (key, record) in store.loadAll() where current.timeIntervalSince(record.recordedAt) > Self.retention &&
                (record.deferredUntil ?? .distantPast) <= current {
            store.removeValue(forKey: key)
        }
    }

    /// 该主题的这一份输入现在是否值得外发。
    /// - localViolation 非空表示本地已判定不合规：不外发，记下原因；证据或规则变化后重新判定一次。
    func shouldAttempt(topicID: UUID, digest: String, localViolation: String? = nil) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let key = topicID.uuidString
        let records = store.loadAll()
        guard !isPaused(.brief, records: records) else { return false }

        if let localViolation {
            let reason = "local:\(localViolation)"
            if let existing = records[key], existing.reason == reason,
               existing.ruleVersion == ruleVersion, existing.digest == digest {
                return false
            }
            store.save(.init(digest: digest, reason: reason, ruleVersion: ruleVersion,
                             recordedAt: now(), deferredUntil: nil), forKey: key)
            return false
        }

        return allows(records[key], digest: digest)
    }

    private func allows(_ record: ThoughtMaintenanceRejection?, digest: String) -> Bool {
        guard let record, record.ruleVersion == ruleVersion, record.digest == digest else { return true }
        return record.deferredUntil.map { now() >= $0 } ?? false
    }

    // 关联和简报共享入口限流，但模型输出连续失败时按各自用途暂停。
    enum Bucket: String { case relation, naming, brief = "category_brief", relate = "semantic_relate" }

    private func isPaused(_ bucket: Bucket, records: [String: ThoughtMaintenanceRejection]) -> Bool {
        let current = now()
        var keys = ["limit.all", "limit." + bucket.rawValue]
        if bucket == .brief || bucket == .relate { keys.append("limit.relation") }
        return keys.contains {
            (records[$0]?.deferredUntil ?? .distantPast) > current
        }
    }

    func isPaused(_ bucket: Bucket) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPaused(bucket, records: store.loadAll())
    }

    /// 证据冷却只影响当前输入。分钟/日次数按接口桶，后台总预算覆盖全部自动整理。
    @discardableResult
    func pauseIfLimited(_ error: Error, bucket: Bucket) -> Bool {
        let delay: TimeInterval
        let all: Bool
        var target = bucket == .brief || bucket == .relate ? Bucket.relation : bucket
        let current = now()
        switch error as? APIError {
        case .thoughtRateLimited(let code, let reason, let scope, let resetAt, _):
            if code == "BACKGROUND_RETRY_DEFERRED" {
                // 不带用途的冷却只约束当前证据，继续处理下一条。
                guard (bucket == .brief || bucket == .relate), scope == bucket.rawValue else { return false }
                target = bucket
            }
            all = code == "BACKGROUND_BUDGET_EXCEEDED" || (scope != nil && code == "BUDGET_EXCEEDED" && reason != "daily_limit")
            delay = ThoughtSemanticRetryPolicy.waitLimitDelay(code: code, reason: reason, scope: scope,
                                                               resetAt: resetAt, attempt: 1, now: current)
        case .backendError(429, let code, _, _):
            all = code == "BACKGROUND_BUDGET_EXCEEDED" || code == "BUDGET_EXCEEDED"
            delay = ThoughtSemanticRetryPolicy.secondsUntilNextDay(offsetFromGMT: all ? 28800 : 0, now: current)
        case .rateLimited:
            all = false
            delay = 60
        default: return false
        }
        let key = all ? "limit.all" : "limit." + target.rawValue
        lock.lock()
        defer { lock.unlock() }
        let until = max(store.loadAll()[key]?.deferredUntil ?? .distantPast, current.addingTimeInterval(delay))
        store.save(.init(digest: "", reason: "rate_limit", ruleVersion: ruleVersion,
                         recordedAt: current, deferredUntil: until), forKey: key)
        return true
    }

    func shouldAttemptCluster(_ fingerprint: String, digest: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let records = store.loadAll()
        return !isPaused(.naming, records: records) && allows(records["cluster." + fingerprint], digest: digest)
    }

    func recordClusterFailure(_ fingerprint: String, digest: String, error: Error) {
        guard !pauseIfLimited(error, bucket: .naming) else { return }
        let outcome = ThoughtCategoryBriefMaintainer.outcome(of: error, now: now())
        put(key: "cluster." + fingerprint, digest: digest, reason: outcome.reason, deferredUntil: outcome.deferredUntil)
    }

    func deferClusterForReview(_ fingerprint: String, digest: String) {
        put(key: "cluster." + fingerprint, digest: digest, reason: "deferred:review",
            deferredUntil: now().addingTimeInterval(24 * 3600))
    }

    func clearCluster(_ fingerprint: String) {
        lock.lock()
        defer { lock.unlock() }
        store.removeValue(forKey: "cluster." + fingerprint)
    }

    /// 确定性拒绝（本地不合规、服务端 400 / 413 / 422）：同一份输入不再外发
    func recordRejected(topicID: UUID, digest: String, reason: String) {
        put(key: topicID.uuidString, digest: digest, reason: reason, deferredUntil: nil)
    }

    /// 临时性失败：只推迟到指定时刻，到期后即使输入没变也放行一次
    func recordDeferred(topicID: UUID, digest: String, reason: String, until: Date) {
        put(key: topicID.uuidString, digest: digest, reason: reason, deferredUntil: until)
    }

    func recordSuccess(topicID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        store.removeValue(forKey: topicID.uuidString)
    }

    /// 轮转：从上一拍处理过的主题之后开始，任何单个主题都堵不住其余主题
    func orderForSweep(candidates: [UUID]) -> [UUID] {
        lock.lock()
        let startAfter = lastHandled
        lock.unlock()
        guard let startAfter, let index = candidates.firstIndex(of: startAfter), index + 1 < candidates.count else {
            return candidates
        }
        return Array(candidates[(index + 1)...]) + Array(candidates[...index])
    }

    func noteHandled(_ topicID: UUID) {
        lock.lock()
        lastHandled = topicID
        lock.unlock()
    }

    private func put(key: String, digest: String, reason: String, deferredUntil: Date?) {
        lock.lock()
        defer { lock.unlock() }
        let prior = store.loadAll()[key]
        let same = prior?.ruleVersion == ruleVersion && prior?.digest == digest
        let attempts = (same ? prior?.attempts ?? 0 : 0) + 1
        let current = now()
        var next = attempts > 3 ? nil : deferredUntil
        if next != nil && (reason == "deferred:transient" || reason.hasPrefix("deferred:http_5")) {
            next = current.addingTimeInterval([60.0, 300, 1800][attempts - 1])
        }
        store.save(.init(digest: digest, reason: reason, ruleVersion: ruleVersion,
                         recordedAt: current, deferredUntil: next, attempts: attempts), forKey: key)
    }
}

/// 单飞闸（B3，B23-04）：同一时刻只放行一个执行者，其余直接返回——不排队、不等待。
///
/// 用在「心跳」与「手动加速」都会触发的后台维护上：管线是 actor，但在 `await` 外部调用期间可重入，
/// 两个入口同时到达会让同一主题并发发出两个请求（后端回 409，或重复付费）。
/// `enter()` 成功时返回释放闸门的闭包，调用方在离开时调用。
nonisolated final class ThoughtSingleFlightGate: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false

    /// 尝试进入。已有执行者在跑时返回 nil。
    func enter() -> (() -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        guard !held else { return nil }
        held = true
        return { [weak self] in self?.release() }
    }

    var isHeld: Bool {
        lock.lock()
        defer { lock.unlock() }
        return held
    }

    private func release() {
        lock.lock()
        held = false
        lock.unlock()
    }
}

/// 从候选里依次判定，取前 limit 个可运行的（B3，B23-03）。
///
/// 用在主题自动发现的簇挑选上：判定一个簇可不可运行需要查库，不可运行的簇不该占掉每轮的名额——
/// 此前「先取前两个再逐个判断」时，排在前面的不可运行簇会把名额占满，后面可运行的簇永远轮不到。
/// 取满即停，其余候选不再判定。
nonisolated enum ThoughtRunnablePicker {
    static func first<T, R>(_ candidates: [T], limit: Int,
                            pick: (T) async -> R?) async -> [(candidate: T, payload: R)] {
        guard limit > 0 else { return [] }
        var picked: [(candidate: T, payload: R)] = []
        for candidate in candidates {
            if let payload = await pick(candidate) {
                picked.append((candidate, payload))
                if picked.count == limit { break }
            }
        }
        return picked
    }
}
