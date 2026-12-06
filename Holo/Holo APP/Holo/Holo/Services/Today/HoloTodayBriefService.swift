//
//  HoloTodayBriefService.swift
//  Holo
//
//  Phase 2：「今天」每日编排调度器。
//  - 每日首开走缓存；首次或主动重排时调用 Flash 通道 today_daily_brief；
//  - 所有输出强制经过 HoloUnderstandingOutputVerifier（无睡眠禁猜作息 + 无编造数字 + 中文时间词清洗）；
//  - 失败/未发版/核验不通过自动走本地确定性兜底；
//  - 同批维护 HoloShortTermEventLedger 跨端去重标记与反馈分流。
//

import Foundation

nonisolated protocol HoloTodayBriefModelClient: Sendable {
    func generateBrief(requestJSON: String) async throws -> String
}

struct RealHoloTodayBriefModelClient: HoloTodayBriefModelClient {
    func generateBrief(requestJSON: String) async throws -> String {
        let provider = await MainActor.run { HoloBackendAIProvider() }
        return try await provider.chat(messages: [.user(requestJSON)], purpose: .todayDailyBrief)
    }
}

@MainActor
final class HoloTodayBriefService {

    static let shared = HoloTodayBriefService()

    func loadOrGenerate(
        now: Date = Date(),
        calendar: Calendar = .current,
        userNote: String? = nil,
        forceRefresh: Bool = false,
        storageDirectory: URL? = nil,
        snapshotOverride: HoloSharedUnderstandingSnapshot? = nil,
        client: HoloTodayBriefModelClient = RealHoloTodayBriefModelClient(),
        aiEnabledOverride: Bool? = nil
    ) async -> (record: HoloTodayBriefRecord, snapshot: HoloSharedUnderstandingSnapshot) {
        let dir = storageDirectory ?? UnderstandingShadowRunner.storageDirectory()
        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: calendar)

        let snapshot: HoloSharedUnderstandingSnapshot
        if let snapshotOverride {
            snapshot = snapshotOverride
        } else if let built = await HoloLifeFeatureDataSource.buildSharedSnapshot(now: now, storageDirectory: dir) {
            snapshot = built
        } else {
            // 未开启 AI 数据处理授权时，仅基于本地无远端账本/画像构建安全兜底快照
            let ledger = HoloShortTermEventLedger.load(directory: dir, now: now)
            let store = PortraitStore.load(directory: dir)
            snapshot = HoloSharedUnderstandingSnapshotBuilder.build(
                now: now,
                calendar: calendar,
                finance: [],
                sleep: [],
                habits: [],
                ledger: ledger,
                portraitStore: store
            )
        }

        let cacheKey = HoloTodayBriefCacheStore.cacheKey(dayKey: dayKey, userNote: userNote)
        if !forceRefresh {
            let cache = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey)
            let lookupKey: String
            if trimmedNonEmpty(userNote) == nil, let rememberedKey = cache.activeKeyByDay[dayKey] {
                lookupKey = rememberedKey
            } else {
                lookupKey = cacheKey
            }
            if let existing = cache.recordsByKey[lookupKey] {
                return (existing, snapshot)
            }
        }

        let aiAllowed = aiEnabledOverride ?? HoloAIDataProcessingConsent.shared.isGranted
        var resolvedSource: HoloTodayBriefSource = .deterministicFallback
        var resolvedPayload: HoloTodayBriefPayload?

        if aiAllowed,
           let requestJSON = HoloTodayBriefRequestPayload(snapshot: snapshot, userNote: userNote).encodeCompactJSON() {
            if let raw = try? await client.generateBrief(requestJSON: requestJSON),
               let parsed = try? HoloTodayBriefParser.parse(from: raw),
               let verified = verifyAllTexts(parsed, snapshot: snapshot) {
                resolvedPayload = verified
                resolvedSource = .aiFlash
            }
        }

        let finalPayload = resolvedPayload
            ?? HoloTodayBriefDeterministicBuilder.build(from: snapshot, userNote: userNote)

        let referencedIDs = findReferencedEventIDs(in: finalPayload, events: snapshot.activeTodayEvents)
        let record = HoloTodayBriefRecord(
            dayKey: dayKey,
            userNote: trimmedNonEmpty(userNote),
            source: resolvedSource,
            generatedAt: now,
            payload: finalPayload,
            referencedEventIDs: referencedIDs
        )

        var cache = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey)
        cache.recordsByKey[cacheKey] = record
        cache.activeKeyByDay[dayKey] = cacheKey
        try? cache.save(to: dir)

        if !referencedIDs.isEmpty {
            var ledger = HoloShortTermEventLedger.load(directory: dir, now: now)
            for eventID in referencedIDs {
                ledger.markAddressed(eventID: eventID, surface: .today, now: now, calendar: calendar)
            }
            try? ledger.save(to: dir)
        }

        return (record, snapshot)
    }

    func skipItemToday(
        itemKey: String,
        now: Date = Date(),
        calendar: Calendar = .current,
        storageDirectory: URL? = nil
    ) {
        let dir = storageDirectory ?? UnderstandingShadowRunner.storageDirectory()
        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: calendar)
        var ledger = HoloShortTermEventLedger.load(directory: dir, now: now)
        var portraitStore = PortraitStore.load(directory: dir)

        UnderstandingFeedbackRouter.apply(
            .temporarySkip(itemKey: itemKey),
            ledger: &ledger,
            portraitStore: &portraitStore,
            now: now,
            calendar: calendar
        )
        try? ledger.save(to: dir)

        pruneCachedItem(matchingKey: itemKey, currentDayKey: dayKey, directory: dir)
    }

    func markItemNotApplicable(
        key: String,
        statement: String,
        reason: String? = nil,
        itemKeyToRemove: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current,
        storageDirectory: URL? = nil
    ) {
        let dir = storageDirectory ?? UnderstandingShadowRunner.storageDirectory()
        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: calendar)
        var ledger = HoloShortTermEventLedger.load(directory: dir, now: now)
        var portraitStore = PortraitStore.load(directory: dir)

        UnderstandingFeedbackRouter.apply(
            .notApplicableToMe(key: key, statement: statement, reason: reason),
            ledger: &ledger,
            portraitStore: &portraitStore,
            now: now,
            calendar: calendar
        )
        try? portraitStore.save(to: dir)

        if let removeKey = itemKeyToRemove ?? trimmedNonEmpty(key) {
            pruneCachedItem(matchingKey: removeKey, currentDayKey: dayKey, directory: dir)
        }
    }

    // MARK: - Helpers

    private func verifyAllTexts(
        _ payload: HoloTodayBriefPayload,
        snapshot: HoloSharedUnderstandingSnapshot
    ) -> HoloTodayBriefPayload? {
        let openingCheck = HoloUnderstandingOutputVerifier.verify(text: payload.openingLine, snapshot: snapshot)
        guard openingCheck.isValid,
              !matchesRejectedStatement(openingCheck.sanitizedText, rejected: snapshot.rejectedPortraitStatements) else {
            return nil
        }

        let completedHabitIDs = Set(
            snapshot.habitRhythms
                .filter(\.completedToday)
                .map { $0.habitID.lowercased() }
        )
        let activeTaskIDs = Set(snapshot.todayTasks.map { $0.taskID.lowercased() })
        let skippedKeys = Set(snapshot.temporarilySkippedKeys.map { $0.lowercased() })

        let habitCandidates = snapshot.habitRhythms.map { HoloTodayBriefLinkGuard.Candidate(id: $0.habitID, name: $0.habitName) }
        let taskCandidates = snapshot.todayTasks.map { HoloTodayBriefLinkGuard.Candidate(id: $0.taskID, name: $0.title) }

        var verifiedItems: [HoloTodayBriefActionItem] = []
        for rawItem in payload.items {
            // 先对齐「文字 ↔ 勾选对象」，再做已完成/跳过过滤，避免用错的 ID 过滤或展示
            var item = HoloTodayBriefLinkGuard.reconcile(rawItem, habits: habitCandidates, tasks: taskCandidates)
            if let habitID = item.habitID?.lowercased(), completedHabitIDs.contains(habitID) {
                continue
            }
            if let taskID = item.taskID?.lowercased(), !activeTaskIDs.isEmpty, !activeTaskIDs.contains(taskID) {
                continue
            }
            if isSkippedItem(item, skippedKeys: skippedKeys) {
                continue
            }

            let titleCheck = HoloUnderstandingOutputVerifier.verify(text: item.title, snapshot: snapshot)
            let reasonCheck = HoloUnderstandingOutputVerifier.verify(text: item.reason, snapshot: snapshot)
            guard titleCheck.isValid, reasonCheck.isValid else { return nil }

            if matchesRejectedStatement(titleCheck.sanitizedText, rejected: snapshot.rejectedPortraitStatements)
                || matchesRejectedStatement(reasonCheck.sanitizedText, rejected: snapshot.rejectedPortraitStatements) {
                continue
            }

            item.title = titleCheck.sanitizedText
            item.reason = reasonCheck.sanitizedText
            verifiedItems.append(item)
        }

        if verifiedItems.isEmpty {
            let positiveHabits = snapshot.habitRhythms.filter { !$0.isBadHabit }
            let allDone = !positiveHabits.isEmpty && positiveHabits.allSatisfy(\.completedToday) && snapshot.todayTasks.isEmpty
            verifiedItems.append(HoloTodayBriefActionItem(
                id: "rest:pace",
                title: allDone ? "今天的日常习惯都完成了" : "今天按自己的节奏慢慢来",
                reason: allDone ? "剩下的时间留给自己，安心休息" : "手头没有必须赶着处理的日常项",
                kind: .rest,
                habitID: nil
            ))
        }

        var verifiedAvoid: String?
        if let avoid = payload.avoidNote {
            let avoidCheck = HoloUnderstandingOutputVerifier.verify(text: avoid, snapshot: snapshot)
            guard avoidCheck.isValid else { return nil }
            if !matchesRejectedStatement(avoidCheck.sanitizedText, rejected: snapshot.rejectedPortraitStatements) {
                verifiedAvoid = avoidCheck.sanitizedText
            }
        }

        return HoloTodayBriefPayload(
            schemaVersion: payload.schemaVersion,
            openingLine: openingCheck.sanitizedText,
            items: verifiedItems,
            avoidNote: verifiedAvoid,
            // 事实短句只保留站得住的（逐字在正文、实体存在且仍待做、数字属于该实体），其余当普通文字
            claims: HoloTodayBriefClaimResolver.sanitize(
                claims: payload.claims,
                openingLine: openingCheck.sanitizedText,
                facts: HoloTodayBriefFactBook(snapshot: snapshot)
            )
        )
    }

    private func isSkippedItem(_ item: HoloTodayBriefActionItem, skippedKeys: Set<String>) -> Bool {
        let lowerID = item.id.lowercased()
        if skippedKeys.contains(lowerID) { return true }
        if lowerID.hasPrefix("event:") {
            let bare = String(lowerID.dropFirst("event:".count))
            if skippedKeys.contains(bare) { return true }
        } else if skippedKeys.contains("event:\(lowerID)") {
            return true
        }
        if let habitID = item.habitID?.lowercased(), skippedKeys.contains("habit:\(habitID)") {
            return true
        }
        if let taskID = item.taskID?.lowercased(),
           (skippedKeys.contains("task:\(taskID)") || skippedKeys.contains(taskID)) {
            return true
        }
        return false
    }

    private func matchesRejectedStatement(_ text: String, rejected: [String]) -> Bool {
        let candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return false }
        return rejected.contains { raw in
            let blocked = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !blocked.isEmpty else { return false }
            if candidate == blocked { return true }
            guard candidate.count >= 3 && blocked.count >= 3 else { return false }
            return candidate.contains(blocked) || blocked.contains(candidate)
        }
    }

    private func findReferencedEventIDs(
        in payload: HoloTodayBriefPayload,
        events: [TodayEventPromptItem]
    ) -> [String] {
        guard !events.isEmpty else { return [] }
        let itemIDs = Set(payload.items.map { $0.id.lowercased() })
        let combinedCopy = ([payload.openingLine] + payload.items.flatMap { [$0.title, $0.reason] })
            .joined(separator: " ")

        var referenced: [String] = []
        for event in events {
            let lowerID = event.eventID.lowercased()
            let explicitHit = itemIDs.contains(lowerID) || itemIDs.contains("event:\(lowerID)")
            let semanticHit = HoloShortTermEventLedger.text(combinedCopy, referencesSummary: event.summary)
            if explicitHit || semanticHit {
                referenced.append(event.eventID)
            }
        }
        return referenced
    }

    private func pruneCachedItem(matchingKey: String, currentDayKey: String, directory: URL) {
        var cache = HoloTodayBriefCacheStore.load(directory: directory, currentDayKey: currentDayKey)
        guard !cache.recordsByKey.isEmpty else { return }
        for (cacheKey, var record) in cache.recordsByKey {
            record.payload.items.removeAll { item in
                item.id == matchingKey
                    || (item.habitID.map { "habit:\($0)" == matchingKey } ?? false)
                    || (item.taskID.map { "task:\($0)" == matchingKey || $0 == matchingKey } ?? false)
                    || "today_rule_\(item.id)" == matchingKey
            }
            // 同一实体被纠错/略过后，判断正文里指向它的事实短句也要摘掉（不再可点、不再当事实陈述）
            record.payload.claims.removeAll { $0.fact.lowercased() == matchingKey.lowercased() }
            cache.recordsByKey[cacheKey] = record
        }
        try? cache.save(to: directory)
    }

    private func trimmedNonEmpty(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
