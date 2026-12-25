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

        let aiAllowed = aiEnabledOverride ?? (HoloAIDataProcessingConsent.shared.isGranted && HoloAIModuleSettings.isTodayBriefEnabled)

        let cacheKey = HoloTodayBriefCacheStore.cacheKey(dayKey: dayKey, userNote: userNote)
        if !forceRefresh {
            let cache = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey)
            let lookupKey: String
            if trimmedNonEmpty(userNote) == nil, let rememberedKey = cache.activeKeyByDay[dayKey] {
                lookupKey = rememberedKey
            } else {
                lookupKey = cacheKey
            }
            if let existing = cache.recordsByKey[lookupKey],
               !(existing.source == .aiFlash && !aiAllowed) {
                return (existing, snapshot)
            }
        }

        var resolvedSource: HoloTodayBriefSource = .deterministicFallback
        var resolvedPayload: HoloTodayBriefPayload?

        if aiAllowed,
           let requestJSON = HoloTodayBriefRequestPayload(snapshot: snapshot, userNote: userNote).encodeCompactJSON() {
            if let raw = try? await client.generateBrief(requestJSON: requestJSON),
               let parsed = try? HoloTodayBriefParser.parse(from: raw),
               let verified = verifyAllTexts(parsed, snapshot: snapshot, userNote: userNote) {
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
        snapshot: HoloSharedUnderstandingSnapshot,
        userNote: String? = nil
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
        let tasksByID = Dictionary(
            snapshot.todayTasks.map { ($0.taskID.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let activeTaskIDs = Set(tasksByID.keys)
        let skippedKeys = Set(snapshot.temporarilySkippedKeys.map { $0.lowercased() })

        // 构建事件评估索引与取消传播（activeTodayEvents 已按 occurredAt 从新到旧排列）
        let eventsByID = Dictionary(
            snapshot.activeTodayEvents.map { ($0.eventID.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let eventOrder = Dictionary(
            snapshot.activeTodayEvents.enumerated().map { ($0.element.eventID.lowercased(), $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        let assessmentsByID = Dictionary(
            payload.eventAssessments.map { ($0.eventID.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var cancelledEventIDs = Set<String>()
        for assessment in payload.eventAssessments {
            let sourceLower = assessment.eventID.lowercased()
            let sourceRank = eventOrder[sourceLower] ?? 0
            for targetRaw in assessment.cancelsEventIDs {
                let targetLower = targetRaw.lowercased()
                guard targetLower != sourceLower else { continue }
                let targetRank = eventOrder[targetLower] ?? Int.max
                if sourceRank <= targetRank {
                    cancelledEventIDs.insert(targetLower)
                }
            }
        }

        func normalizedTargetDate(_ raw: String?) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  trimmed.lowercased() != "null",
                  trimmed.lowercased() != "nil" else {
                return nil
            }
            return trimmed
        }

        let targetWeekday = snapshot.weekday ?? HoloShortTermEventLedger.weekdayName(fromDayKey: snapshot.dayKey) ?? ""

        func isEventBlockedForAction(_ eventLowerID: String) -> Bool {
            guard let event = eventsByID[eventLowerID] else { return true }
            if skippedKeys.contains(eventLowerID) || skippedKeys.contains("event:\(eventLowerID)") {
                return true
            }
            if matchesRejectedStatement(event.summary, rejected: snapshot.rejectedPortraitStatements) {
                return true
            }
            if cancelledEventIDs.contains(eventLowerID) {
                return true
            }
            if !payload.eventAssessments.isEmpty {
                guard let assessment = assessmentsByID[eventLowerID],
                      assessment.category == .commitment else {
                    return true
                }
                if let targetDate = normalizedTargetDate(assessment.targetDate) {
                    if targetDate != snapshot.dayKey {
                        return true
                    }
                } else if hasUnresolvedFutureOrDifferentWeekday(
                    event: event,
                    assessment: assessment,
                    dayKey: snapshot.dayKey,
                    targetWeekday: targetWeekday
                ) {
                    return true
                }
            }
            return false
        }

        let allowedCommitmentEvents = snapshot.activeTodayEvents.filter {
            !isEventBlockedForAction($0.eventID.lowercased())
        }
        // openingLine 中禁止重提的阻塞事件（past/wish/cancelled/非今日承诺；constraint 允许温和共情）
        let blockedEventsForOpening = snapshot.activeTodayEvents.filter { event in
            let lowerID = event.eventID.lowercased()
            guard isEventBlockedForAction(lowerID) else { return false }
            if let assessment = assessmentsByID[lowerID], assessment.category == .constraint {
                return false
            }
            return true
        }
        let blockedEventsForRestItems = snapshot.activeTodayEvents.filter {
            isEventBlockedForAction($0.eventID.lowercased())
        }

        let habitCandidates = snapshot.habitRhythms.map { HoloTodayBriefLinkGuard.Candidate(id: $0.habitID, name: $0.habitName) }
        let taskCandidates = snapshot.todayTasks.map { HoloTodayBriefLinkGuard.Candidate(id: $0.taskID, name: $0.title) }

        var verifiedItems: [HoloTodayBriefActionItem] = []
        var seenTaskIDs = Set<String>()
        var seenEventIDs = Set<String>()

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

            // 真实待办守门：按 taskID 去重、锁定真实任务标题、拦截无依据天气/空闲臆测理由
            if let taskID = item.taskID?.lowercased(), let realTask = tasksByID[taskID] {
                guard seenTaskIDs.insert(taskID).inserted else { continue }
                item.id = "task:\(realTask.taskID)"
                item.taskID = realTask.taskID
                if !item.title.localizedCaseInsensitiveContains(realTask.title) {
                    item.title = String(realTask.title.prefix(32))
                }
                if containsUnbackedWeatherPhrase(item.reason)
                    || containsUnbackedScheduleAssumption(item.reason, isWeekend: snapshot.isWeekend) {
                    item.reason = realTask.isOverdue ? "已逾期，优先处理" : "今天到期"
                }
            }

            // 来自想法的事件守门：v3 必须绑定真实 commitment 且未被取消且日期匹配今日
            let isEventItem = item.kind == .event
                || item.sourceEventID != nil
                || item.id.lowercased().hasPrefix("event:")
            if isEventItem && item.taskID == nil && item.habitID == nil {
                guard !snapshot.activeTodayEvents.isEmpty else { continue }
                let rawEventKey: String = {
                    if let source = item.sourceEventID?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty {
                        return source.lowercased()
                    }
                    let lowerID = item.id.lowercased()
                    if lowerID.hasPrefix("event:") {
                        return String(lowerID.dropFirst("event:".count))
                    }
                    return lowerID
                }()

                var matchedEvent = eventsByID[rawEventKey]
                if matchedEvent == nil {
                    let combined = "\(item.title) \(item.reason)"
                    matchedEvent = allowedCommitmentEvents.first {
                        HoloShortTermEventLedger.text(combined, referencesSummary: $0.summary)
                    }
                }
                guard let event = matchedEvent,
                      !isEventBlockedForAction(event.eventID.lowercased()),
                      seenEventIDs.insert(event.eventID.lowercased()).inserted else {
                    continue
                }
                item.kind = .event
                item.sourceEventID = event.eventID
                item.id = "event:\(event.eventID)"
                if (containsUnbackedWeatherPhrase(item.reason) && !containsUnbackedWeatherPhrase(event.summary))
                    || (containsUnbackedScheduleAssumption(item.reason, isWeekend: snapshot.isWeekend)
                        && !containsUnbackedScheduleAssumption(event.summary, isWeekend: snapshot.isWeekend)) {
                    item.reason = "\(event.timeLabel)记下的安排"
                }
            } else if item.habitID == nil && item.taskID == nil && item.sourceEventID == nil {
                // 纯占位提示（rest）或自由生成项：不绑定真实实体时，rest 直接剥离留空；其余不得引用被拦事件或编造天气/空闲假设
                if item.kind == .rest {
                    continue
                }
                let combined = "\(item.title) \(item.reason)"
                if !blockedEventsForRestItems.isEmpty && referencesAnyEvent(combined, in: blockedEventsForRestItems) {
                    continue
                }
                if containsUnbackedWeatherPhrase(combined)
                    || containsUnbackedScheduleAssumption(combined, isWeekend: snapshot.isWeekend) {
                    continue
                }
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

        var verifiedAvoid: String?
        if let avoid = payload.avoidNote {
            let avoidCheck = HoloUnderstandingOutputVerifier.verify(text: avoid, snapshot: snapshot)
            guard avoidCheck.isValid else { return nil }
            if !matchesRejectedStatement(avoidCheck.sanitizedText, rejected: snapshot.rejectedPortraitStatements)
                && !containsUnbackedWeatherPhrase(avoidCheck.sanitizedText)
                && !containsUnbackedScheduleAssumption(avoidCheck.sanitizedText, isWeekend: snapshot.isWeekend) {
                verifiedAvoid = avoidCheck.sanitizedText
            }
        }

        // openingLine 一致性守门：若引用了已拦游记/愿望/取消事件，或编造天气/工作日周末空闲，安全降级开场白
        let rawOpening = openingCheck.sanitizedText
        let allowWeatherInOpening = allowedCommitmentEvents.contains(where: { containsUnbackedWeatherPhrase($0.summary) })
            || snapshot.todayTasks.contains(where: { containsUnbackedWeatherPhrase($0.title) })
        let mentionsUnbackedWeather = containsUnbackedWeatherPhrase(rawOpening) && !allowWeatherInOpening
        let mentionsFalseSchedule = containsUnbackedScheduleAssumption(rawOpening, isWeekend: snapshot.isWeekend)
            && !allowedCommitmentEvents.contains(where: { containsUnbackedScheduleAssumption($0.summary, isWeekend: snapshot.isWeekend) })
        let mentionsBlockedEvent = !payload.eventAssessments.isEmpty
            && referencesAnyEvent(rawOpening, in: blockedEventsForOpening)
            && !referencesAnyEvent(rawOpening, in: allowedCommitmentEvents)

        let finalOpening: String
        let finalClaims: [HoloTodayBriefClaim]
        if mentionsUnbackedWeather || mentionsFalseSchedule || mentionsBlockedEvent {
            finalOpening = HoloTodayBriefDeterministicBuilder.buildOpeningLine(from: snapshot, userNote: userNote)
            finalClaims = []
        } else {
            finalOpening = rawOpening
            // 事实短句只保留站得住的（逐字在正文、实体存在且仍待做、数字属于该实体），其余当普通文字
            finalClaims = HoloTodayBriefClaimResolver.sanitize(
                claims: payload.claims,
                openingLine: rawOpening,
                facts: HoloTodayBriefFactBook(snapshot: snapshot)
            )
        }

        return HoloTodayBriefPayload(
            schemaVersion: payload.schemaVersion,
            eventAssessments: payload.eventAssessments,
            openingLine: finalOpening,
            items: verifiedItems,
            avoidNote: verifiedAvoid,
            claims: finalClaims
        )
    }

    private func referencesAnyEvent(_ text: String, in events: [TodayEventPromptItem]) -> Bool {
        guard !events.isEmpty else { return false }
        return events.contains { HoloShortTermEventLedger.text(text, referencesSummary: $0.summary) }
    }

    private func containsUnbackedWeatherPhrase(_ text: String) -> Bool {
        let cues = [
            "天气不错", "天气真好", "天气很好", "趁着天气", "趁天气",
            "天气好", "阳光正好", "阳光不错", "天公作美"
        ]
        return cues.contains { text.contains($0) }
    }

    private func containsUnbackedScheduleAssumption(_ text: String, isWeekend: Bool) -> Bool {
        let alwaysBlocked = ["值班间隙", "趁值班", "趁着值班", "趁工作间隙"]
        if alwaysBlocked.contains(where: { text.contains($0) }) {
            return true
        }
        guard !isWeekend else { return false }
        let weekdayWeekendCues = ["趁周末", "趁着周末", "周末有空", "周末再", "趁双休", "双休的日子"]
        return weekdayWeekendCues.contains { text.contains($0) }
    }

    /// 当模型省略了 targetDate 时，对仍带有明确星期或未来相对词（如「这周五」「下周」「今天记明天」）的承诺做安全拦阻。
    private func hasUnresolvedFutureOrDifferentWeekday(
        event: TodayEventPromptItem,
        assessment: HoloTodayBriefEventAssessment,
        dayKey: String,
        targetWeekday: String
    ) -> Bool {
        let combined = "\(event.summary) \(assessment.timeConstraint ?? "")"
        let lower = combined.lowercased()
        if combined.contains("下周") || combined.contains("下週") || lower.contains("next week") {
            return true
        }
        if event.recordedDay == dayKey || event.recordedDay == nil {
            let tomorrowCues = ["明天", "明日", "明早", "明晚", "后天", "後天", "tomorrow"]
            if tomorrowCues.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        let weekdayMap: [(String, [String])] = [
            ("Monday", ["周一", "星期一", "週一", "monday"]),
            ("Tuesday", ["周二", "星期二", "週二", "tuesday"]),
            ("Wednesday", ["周三", "星期三", "週三", "wednesday"]),
            ("Thursday", ["周四", "星期四", "週四", "thursday"]),
            ("Friday", ["周五", "星期五", "週五", "friday"]),
            ("Saturday", ["周六", "星期六", "週六", "saturday"]),
            ("Sunday", ["周日", "周天", "星期日", "星期天", "週日", "sunday"])
        ]
        var mentionedWeekdays = Set<String>()
        for (english, cues) in weekdayMap {
            if cues.contains(where: { lower.contains($0) }) {
                mentionedWeekdays.insert(english)
            }
        }
        if !mentionedWeekdays.isEmpty && !targetWeekday.isEmpty && !mentionedWeekdays.contains(targetWeekday) {
            return true
        }
        return false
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
        if let sourceEventID = item.sourceEventID?.lowercased(),
           (skippedKeys.contains(sourceEventID) || skippedKeys.contains("event:\(sourceEventID)")) {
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
                    || (item.sourceEventID.map { "event:\($0)" == matchingKey || $0 == matchingKey } ?? false)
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
