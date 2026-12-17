//
//  TaskStarterService.swift
//  Holo
//
//  任务「帮我起个头」协调服务：
//  - 按需调用后端 task_starter 通道，未变时优先复用本机缓存。
//  - 最小取材：仅发送本条任务 + 已绑定或本次手选的 1 条想法/口述背景。
//

import Foundation

@MainActor
final class TaskStarterService {
    static let shared = TaskStarterService()

    struct MaterialInput {
        let taskID: UUID
        let title: String
        let notes: String
        let ageDays: Int
        let sourceThoughtID: UUID?
        let sourceThoughtUpdatedAt: Date?
        let sourceThoughtText: String?
        let extraContext: String?
    }

    private let store: TaskStarterStore
    private let provider: AIProvider

    init(
        store: TaskStarterStore = .shared,
        provider: AIProvider? = nil
    ) {
        self.store = store
        self.provider = provider ?? HoloBackendAIProvider()
    }

    /// 读取当前有效缓存（指纹不匹配会自动失效返回 nil）
    func loadCached(for input: MaterialInput) -> TaskStarterResponse? {
        let fp = fingerprint(for: input)
        return store.cachedResponse(for: input.taskID, expectedFingerprint: fp)
    }

    /// 按需生成起头建议。`requestSmaller == true` 时绕过缓存并要求模型切出更小动作。
    func generate(
        for input: MaterialInput,
        requestSmaller: Bool = false,
        previousSuggestion: String? = nil,
        forceRefresh: Bool = false
    ) async throws -> TaskStarterResponse {
        let fp = fingerprint(for: input)
        if !requestSmaller && !forceRefresh,
           let cached = store.cachedResponse(for: input.taskID, expectedFingerprint: fp) {
            return cached
        }

        let payload = TaskStarterRequestPayload(
            title: input.title.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: input.notes.trimmingCharacters(in: .whitespacesAndNewlines),
            ageDays: max(0, input.ageDays),
            sourceThought: input.sourceThoughtText?.trimmingCharacters(in: .whitespacesAndNewlines),
            extraContext: input.extraContext?.trimmingCharacters(in: .whitespacesAndNewlines),
            requestSmaller: requestSmaller,
            previousSuggestion: previousSuggestion?.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(payload)
        let prompt = String(data: data, encoding: .utf8) ?? "{}"

        let actionID = "task-starter-\(input.taskID.uuidString)-\(UUID().uuidString.prefix(8))"
        let raw = try await provider.generateTaskStarter(prompt: prompt, usageActionId: actionID)
        let response = try TaskStarterResponseParser.parse(raw)

        // 仅缓存有效起头结果（need_context 不落缓存，方便用户补充后立刻重跑）
        if response.kind != .needContext {
            store.saveCachedResponse(
                response,
                for: input.taskID,
                fingerprint: fp,
                sourceThoughtID: input.sourceThoughtID
            )
        }
        return response
    }

    func invalidate(taskID: UUID) {
        store.invalidateCache(for: taskID)
    }

    private func fingerprint(for input: MaterialInput) -> String {
        TaskStarterStore.fingerprint(
            title: input.title,
            notes: input.notes,
            sourceThoughtID: input.sourceThoughtID,
            sourceThoughtUpdatedAt: input.sourceThoughtUpdatedAt,
            sourceThoughtText: input.sourceThoughtText,
            extraContext: input.extraContext
        )
    }
}
