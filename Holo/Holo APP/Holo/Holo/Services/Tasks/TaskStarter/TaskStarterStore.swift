//
//  TaskStarterStore.swift
//  Holo
//
//  本机持久化缓存与积灰静默记录（不触碰 CoreData/CloudKit 共享模型）
//  - 缓存按「任务 + 材料指纹」严格校验，源想法修改/删除/解除关联时立即失效。
//  - 积灰静默默认 3 天，支持一键撤回。
//

import Foundation
import CryptoKit

/// 积灰任务轻提示候选（纯值类型，供「今天」2 行轻提示渲染，零模型调用）
nonisolated struct StaleTaskRescueCandidate: Identifiable, Equatable, Sendable {
    let taskID: UUID
    let title: String
    let staleDays: Int
    let hasSourceThought: Bool
    let hasCachedStarter: Bool
    let cachedActionHint: String?

    var id: UUID { taskID }

    /// 本地零成本生成的行动提示文案
    var actionLinkText: String {
        if let cachedActionHint, !cachedActionHint.isEmpty {
            return cachedActionHint
        }
        if hasSourceThought {
            return "结合想法起个头 · 查看 →"
        }
        return "帮我起个头 · 查看 →"
    }
}

/// 纯函数：从任务快照中筛选「今天」顶部展示的积灰小事（最多 2 条）
nonisolated enum StaleTaskPicker {
    struct TaskInput: Equatable, Sendable {
        let id: UUID
        let title: String
        let isCompleted: Bool
        let isArchived: Bool
        let isDeleted: Bool
        let isRepeating: Bool
        let lastTouchedAt: Date
        let hasSourceThought: Bool
    }

    static let defaultStaleDaysThreshold = 3
    static let defaultMaxCount = 2

    static func pick(
        from inputs: [TaskInput],
        now: Date = Date(),
        snoozedTaskIDs: Set<UUID> = [],
        cachedHintsByTaskID: [UUID: String] = [:],
        staleDaysThreshold: Int = defaultStaleDaysThreshold,
        maxCount: Int = defaultMaxCount,
        calendar: Calendar = .current
    ) -> [StaleTaskRescueCandidate] {
        guard maxCount > 0 else { return [] }
        let startOfToday = calendar.startOfDay(for: now)

        let eligible: [StaleTaskRescueCandidate] = inputs.compactMap { item in
            let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty,
                  !item.isCompleted,
                  !item.isArchived,
                  !item.isDeleted,
                  !item.isRepeating,
                  !snoozedTaskIDs.contains(item.id) else {
                return nil
            }
            let startOfTouched = calendar.startOfDay(for: item.lastTouchedAt)
            let days = calendar.dateComponents([.day], from: startOfTouched, to: startOfToday).day ?? 0
            guard days >= staleDaysThreshold else { return nil }

            let cachedHint = cachedHintsByTaskID[item.id]
            return StaleTaskRescueCandidate(
                taskID: item.id,
                title: trimmedTitle,
                staleDays: days,
                hasSourceThought: item.hasSourceThought,
                hasCachedStarter: cachedHint != nil,
                cachedActionHint: cachedHint
            )
        }

        // 排序策略：有来源想法或已有有效缓存的优先，其次按积灰天数更久优先，最后按 ID 稳定排序
        let sorted = eligible.sorted { lhs, rhs in
            let lhsBoost = (lhs.hasCachedStarter ? 2 : 0) + (lhs.hasSourceThought ? 1 : 0)
            let rhsBoost = (rhs.hasCachedStarter ? 2 : 0) + (rhs.hasSourceThought ? 1 : 0)
            if lhsBoost != rhsBoost { return lhsBoost > rhsBoost }
            if lhs.staleDays != rhs.staleDays { return lhs.staleDays > rhs.staleDays }
            return lhs.taskID.uuidString < rhs.taskID.uuidString
        }

        return Array(sorted.prefix(maxCount))
    }
}

/// 本机存储：任务起头缓存 + 积灰静默状态（按用户数据空间隔离）
nonisolated final class TaskStarterStore: @unchecked Sendable {
    static let shared = TaskStarterStore()

    nonisolated struct CachedEntry: Codable, Equatable {
        let taskID: UUID
        let fingerprint: String
        let sourceThoughtID: UUID?
        let response: TaskStarterResponse
        let updatedAt: Date
    }

    private nonisolated struct PersistedState: Codable {
        var caches: [String: CachedEntry] = [:]
        var snoozedUntil: [String: Date] = [:]
    }

    private let defaults: UserDefaults
    private let namespaceProvider: () -> String
    private let lock = NSLock()

    init(
        defaults: UserDefaults = .standard,
        namespaceProvider: @escaping () -> String = { "default" }
    ) {
        self.defaults = defaults
        self.namespaceProvider = namespaceProvider
    }

    private var storageKey: String {
        "com.holo.taskStarter.state.v1.\(namespaceProvider())"
    }

    // MARK: - 指纹计算（源想法改动/删除/解除关联时必然变化，自动失效）

    static func fingerprint(
        title: String,
        notes: String,
        sourceThoughtID: UUID?,
        sourceThoughtUpdatedAt: Date?,
        sourceThoughtText: String?,
        extraContext: String?
    ) -> String {
        let parts: [String] = [
            title.trimmingCharacters(in: .whitespacesAndNewlines),
            notes.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceThoughtID?.uuidString ?? "none",
            sourceThoughtUpdatedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "0",
            sourceThoughtText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            extraContext?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
        ]
        let joined = parts.joined(separator: "\u{1F}")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 缓存读写与隐私清理

    func cachedResponse(for taskID: UUID, expectedFingerprint: String) -> TaskStarterResponse? {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let key = taskID.uuidString
        guard let entry = state.caches[key] else { return nil }
        if entry.fingerprint != expectedFingerprint {
            // 指纹变化（任务或关联想法已改/删除）→ 立即清除旧缓存，不留隐私残余
            state.caches.removeValue(forKey: key)
            saveStateLocked(state)
            return nil
        }
        return entry.response
    }

    func saveCachedResponse(
        _ response: TaskStarterResponse,
        for taskID: UUID,
        fingerprint: String,
        sourceThoughtID: UUID?,
        now: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        state.caches[taskID.uuidString] = CachedEntry(
            taskID: taskID,
            fingerprint: fingerprint,
            sourceThoughtID: sourceThoughtID,
            response: response,
            updatedAt: now
        )
        saveStateLocked(state)
    }

    func invalidateCache(for taskID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        if state.caches.removeValue(forKey: taskID.uuidString) != nil {
            saveStateLocked(state)
        }
    }

    /// 当某条想法被修改或删除时，立刻清理所有引用过该想法的衍生草稿缓存
    func invalidateCachesReferencingThought(_ thoughtID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let beforeCount = state.caches.count
        state.caches = state.caches.filter { $0.value.sourceThoughtID != thoughtID }
        if state.caches.count != beforeCount {
            saveStateLocked(state)
        }
    }

    /// 关闭 AI、切换数据空间或登出时清空全部本机缓存
    func clearAllCaches() {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        state.caches.removeAll()
        saveStateLocked(state)
    }

    func cachedActionHintsByTaskID() -> [UUID: String] {
        lock.lock()
        defer { lock.unlock() }
        let state = loadStateLocked()
        var result: [UUID: String] = [:]
        for (_, entry) in state.caches {
            switch entry.response.kind {
            case .draft:
                result[entry.taskID] = "已拟好草稿 · 查看 →"
            case .microStep:
                result[entry.taskID] = "切好了 \(entry.response.normalizedMinutes) 分钟第一步 · 开始 →"
            case .needContext:
                break
            }
        }
        return result
    }

    // MARK: - 积灰静默（「改天」3 天内不复现，支持撤回）

    func snooze(taskID: UUID, days: Int = 3, now: Date = Date(), calendar: Calendar = .current) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let target = calendar.date(byAdding: .day, value: max(1, days), to: now) ?? now.addingTimeInterval(Double(max(1, days)) * 86400)
        state.snoozedUntil[taskID.uuidString] = target
        saveStateLocked(state)
    }

    func unsnooze(taskID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        if state.snoozedUntil.removeValue(forKey: taskID.uuidString) != nil {
            saveStateLocked(state)
        }
    }

    func activeSnoozedTaskIDs(now: Date = Date()) -> Set<UUID> {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        var active = Set<UUID>()
        var expiredKeys: [String] = []

        for (key, until) in state.snoozedUntil {
            if until > now, let uuid = UUID(uuidString: key) {
                active.insert(uuid)
            } else {
                expiredKeys.append(key)
            }
        }
        if !expiredKeys.isEmpty {
            for key in expiredKeys {
                state.snoozedUntil.removeValue(forKey: key)
            }
            saveStateLocked(state)
        }
        return active
    }

    // MARK: - Persistence Helpers

    private func loadStateLocked() -> PersistedState {
        guard let data = defaults.data(forKey: storageKey),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return PersistedState()
        }
        return state
    }

    private func saveStateLocked(_ state: PersistedState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
