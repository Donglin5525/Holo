//
//  HoloAILifecycleInvalidator.swift
//  Holo
//
//  HoloAI 统一记忆、画像与缓存生命周期协调中心（2026-12-27 全局个人数据可信度统一改造）：
//  解决三大跨存储割裂问题：
//  1. 删除原始想法/任务/习惯或标为「不参与 AI」时，统一调用 HoloMemoryForgettingService.invalidateMemories
//     级联失效所有引用该来源的长期记忆与下游派生记忆（根治 NF-003）；
//  2. 用户在对话中执行遗忘/停用/标错/更正记忆时，同步在 PortraitStore 拒绝同主题画像条目，
//     并失效今日简报缓存（根治 NF-010）；
//  3. 核心生活数据变更（完成任务、打卡、删改记录）时，自动失效当日 HoloTodayBriefCacheStore（根治 NF-016）。
//

import Foundation

enum HoloAILifecycleInvalidator {

    static let sourceInvalidatedNotification = Notification.Name("HoloAILifeDataSourceInvalidated")
    static let coreDataMutatedNotification = Notification.Name("HoloAILifeDataMutated")

    @MainActor private static var installed = false

    /// App 启动时安装全局监听（解耦 Model/Widget 与 Services/AI，零反向依赖）
    @MainActor
    static func installObservers() {
        guard !installed else { return }
        installed = true
        NotificationCenter.default.addObserver(
            forName: sourceInvalidatedNotification,
            object: nil,
            queue: .main
        ) { note in
            if let sourceID = note.userInfo?["sourceID"] as? String {
                onSourceDeletedOrExcluded(sourceID: sourceID)
            }
        }
        NotificationCenter.default.addObserver(
            forName: coreDataMutatedNotification,
            object: nil,
            queue: .main
        ) { _ in
            onCoreLifeDataMutated()
        }
        // 监听任务、习惯与财务全域变更通知（涵盖本地写入、打卡、补卡、删改退款与 iCloud 同步刷新），自动失效当日简报缓存
        for name in [Notification.Name.todoDataDidChange, Notification.Name.habitDataDidChange, Notification.Name.financeDataDidChange] {
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { _ in
                onCoreLifeDataMutated()
            }
        }
    }

    static let staleInsightWatermarkKey = "holo.ai.lastLifeDataMutationTimestamp"

    /// 记录最近一次数据源变更时间，用于判定历史周月报是否已过时（P0-7 MEM-008：禁止过时旧报告继续作为上期回顾回灌）
    static func markLifeDataMutatedForInsights(now: Date = Date()) {
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: staleInsightWatermarkKey)
    }

    /// 判断某份历史周月报是否在数据源变更前生成（已过时）
    static func isInsightStale(generatedAt: Date) -> Bool {
        let ts = UserDefaults.standard.double(forKey: staleInsightWatermarkKey)
        guard ts > 0 else { return false }
        return generatedAt.timeIntervalSince1970 < ts
    }

    /// 原始个人记录被删除、编辑或标记「不参与 AI」时调用：
    /// 同步清理 PortraitStore 关联画像 + 失效今日简报缓存 + 标记历史周月报过时 + 异步级联失效 HoloMemoryRepository。
    static func onSourceDeletedOrExcluded(
        sourceID: String,
        storageDirectory: URL? = nil,
        now: Date = Date()
    ) {
        let trimmed = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // 1. 立即失效今日简报缓存并标记历史周月报过时水位
        let dir = storageDirectory ?? UnderstandingShadowRunner.storageDirectory()
        HoloTodayBriefCacheStore.invalidateToday(directory: dir, now: now)
        markLifeDataMutatedForInsights(now: now)

        // 2. 同步清理 PortraitStore 中引用该 sourceID 的动态画像条目（P0-7 MEM-005/009 根治）
        var portraitStore = PortraitStore.load(directory: dir)
        let removedPortraitCount = portraitStore.removeEntries(dependingOnSourceID: trimmed, now: now)
        if removedPortraitCount > 0 {
            try? portraitStore.save(to: dir)
        }

        // 3. 异步级联失效 HoloMemoryRepository 中引用该来源的全部记忆与派生记忆
        Task.detached(priority: .utility) {
            guard let repo = try? await HoloMemoryRuntime.shared.repository() else { return }
            let service = HoloMemoryForgettingService(store: repo)
            _ = try? await service.invalidateMemories(
                dependingOnSourceID: trimmed,
                currentRevisionDigest: nil,
                now: now
            )
        }
    }

    /// 用户执行遗忘 / 停用 / 标错 / 更正记忆后调用：
    /// 同步清理 PortraitStore 中与该记忆同主题/高重叠的画像条目（写入拒绝黑名单永不复活），并失效今日简报缓存。
    @discardableResult
    static func onMemoryUserControlled(
        summary: String,
        subjectKey: String,
        reason: String,
        storageDirectory: URL? = nil,
        now: Date = Date()
    ) -> Int {
        let dir = storageDirectory ?? UnderstandingShadowRunner.storageDirectory()
        HoloTodayBriefCacheStore.invalidateToday(directory: dir, now: now)

        var store = PortraitStore.load(directory: dir)
        guard !store.entries.isEmpty else { return 0 }

        let matchedKeys = matchingPortraitKeys(in: store, summary: summary, subjectKey: subjectKey)
        guard !matchedKeys.isEmpty else { return 0 }

        for key in matchedKeys {
            store.reject(key: key, reason: reason, now: now)
        }
        try? store.save(to: dir)
        return matchedKeys.count
    }

    /// 核心生活数据发生变更（任务完成、习惯打卡/补卡、记录修改）时调用：
    /// 立即失效当日今日简报缓存，确保下次打开看到最新状态。
    static func onCoreLifeDataMutated(
        storageDirectory: URL? = nil,
        now: Date = Date()
    ) {
        let dir = storageDirectory ?? UnderstandingShadowRunner.storageDirectory()
        HoloTodayBriefCacheStore.invalidateToday(directory: dir, now: now)
    }

    /// 找出 PortraitStore 中与被遗忘/停用记忆高度相关的画像键（纯函数，便于单测）。
    nonisolated static func matchingPortraitKeys(
        in store: PortraitStore,
        summary: String,
        subjectKey: String
    ) -> [String] {
        let normSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normSubject = subjectKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tokens = extractMatchTokens(from: normSummary)

        return store.entries.values.compactMap { entry -> String? in
            let hay = "\(entry.key) \(entry.statement) \(entry.evidenceSummary)".lowercased()
            if !normSubject.isEmpty && normSubject.count >= 2 && hay.contains(normSubject) {
                return entry.key
            }
            if !normSummary.isEmpty && normSummary.count >= 4 &&
                (hay.contains(normSummary) || normSummary.contains(entry.statement.lowercased())) {
                return entry.key
            }
            if tokens.count >= 2 {
                let hitCount = tokens.filter { hay.contains($0) }.count
                if Double(hitCount) / Double(tokens.count) >= 0.5 {
                    return entry.key
                }
            }
            return nil
        }
    }

    nonisolated private static func extractMatchTokens(from text: String) -> [String] {
        let cleaned = text.components(separatedBy: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }
        var bigrams: [String] = []
        var seen = Set<String>()
        for seg in cleaned {
            let chars = Array(seg)
            if chars.count <= 3 {
                if chars.count >= 2, seen.insert(seg).inserted { bigrams.append(seg) }
            } else {
                for i in stride(from: 0, to: chars.count - 1, by: 2) {
                    let pair = String(chars[i...min(i + 1, chars.count - 1)])
                    if pair.count >= 2, seen.insert(pair).inserted { bigrams.append(pair) }
                }
            }
        }
        return Array(bigrams.prefix(12))
    }
}
