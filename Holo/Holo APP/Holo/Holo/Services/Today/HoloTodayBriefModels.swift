//
//  HoloTodayBriefModels.swift
//  Holo
//
//  Phase 2：「今天」每日编排纯值模型、脱敏请求体、JSON 解析器与本地日缓存仓。
//

import Foundation

nonisolated enum HoloTodayBriefItemKind: String, Codable, Sendable, Equatable {
    case habit
    case event
    case budget
    case task
    case rest
}

nonisolated enum HoloTodayBriefSource: String, Codable, Sendable, Equatable {
    case aiFlash
    case deterministicFallback
}

nonisolated enum HoloTodayBriefEventCategory: String, Codable, Sendable, Equatable {
    case past
    case wish
    case constraint
    case commitment
    case cancelled
}

nonisolated struct HoloTodayBriefEventAssessment: Codable, Sendable, Equatable {
    var eventID: String
    var category: HoloTodayBriefEventCategory
    var targetDate: String?
    var timeConstraint: String?
    var cancelsEventIDs: [String]

    init(
        eventID: String,
        category: HoloTodayBriefEventCategory,
        targetDate: String? = nil,
        timeConstraint: String? = nil,
        cancelsEventIDs: [String] = []
    ) {
        self.eventID = eventID
        self.category = category
        self.targetDate = targetDate
        self.timeConstraint = timeConstraint
        self.cancelsEventIDs = cancelsEventIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eventID = try c.decode(String.self, forKey: .eventID)
        let rawCategory = try c.decode(String.self, forKey: .category).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        category = HoloTodayBriefEventCategory(rawValue: rawCategory) ?? .past
        targetDate = try c.decodeIfPresent(String.self, forKey: .targetDate)
        timeConstraint = try c.decodeIfPresent(String.self, forKey: .timeConstraint)
        cancelsEventIDs = try c.decodeIfPresent([String].self, forKey: .cancelsEventIDs) ?? []
    }
}

nonisolated struct HoloTodayBriefActionItem: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var title: String
    var reason: String
    var kind: HoloTodayBriefItemKind
    var habitID: String?
    var taskID: String?
    var sourceEventID: String?

    init(
        id: String,
        title: String,
        reason: String,
        kind: HoloTodayBriefItemKind,
        habitID: String? = nil,
        taskID: String? = nil,
        sourceEventID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.reason = reason
        self.kind = kind
        self.habitID = habitID
        self.taskID = taskID
        self.sourceEventID = sourceEventID
    }
}

nonisolated struct HoloTodayBriefPayload: Codable, Sendable, Equatable {
    var schemaVersion: Int
    var eventAssessments: [HoloTodayBriefEventAssessment]
    var openingLine: String
    var items: [HoloTodayBriefActionItem]
    var avoidNote: String?
    /// openingLine 中可点开看依据/纠错的事实短句（后端 today_daily_brief v2）。旧缓存没有该键 → 空数组。
    var claims: [HoloTodayBriefClaim]

    init(
        schemaVersion: Int,
        eventAssessments: [HoloTodayBriefEventAssessment] = [],
        openingLine: String,
        items: [HoloTodayBriefActionItem],
        avoidNote: String?,
        claims: [HoloTodayBriefClaim] = []
    ) {
        self.schemaVersion = schemaVersion
        self.eventAssessments = eventAssessments
        self.openingLine = openingLine
        self.items = items
        self.avoidNote = avoidNote
        self.claims = claims
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, eventAssessments, openingLine, items, avoidNote, claims
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        eventAssessments = try c.decodeIfPresent([HoloTodayBriefEventAssessment].self, forKey: .eventAssessments) ?? []
        openingLine = try c.decode(String.self, forKey: .openingLine)
        items = try c.decode([HoloTodayBriefActionItem].self, forKey: .items)
        avoidNote = try c.decodeIfPresent(String.self, forKey: .avoidNote)
        claims = try c.decodeIfPresent([HoloTodayBriefClaim].self, forKey: .claims) ?? []
    }
}

nonisolated struct HoloTodayBriefClaim: Codable, Sendable, Equatable {
    /// 必须逐字出现在 openingLine 中。
    var text: String
    /// "habit:<id>" / "task:<id>"（event 暂不支持：页面渲染时无法对照实时状态）。
    var fact: String
    /// 以下两项由本地在生成时从真值写入（绝不来自模型）：依据与实体名。
    var evidence: HoloTodayBriefClaimEvidence? = nil
    var entityName: String? = nil

    init(text: String, fact: String, evidence: HoloTodayBriefClaimEvidence? = nil, entityName: String? = nil) {
        self.text = text
        self.fact = fact
        self.evidence = evidence
        self.entityName = entityName
    }

    /// 模型返回里只认 text/fact；evidence/entityName 若被模型塞进来也一律不采信。
    private enum CodingKeys: String, CodingKey { case text, fact, evidence, entityName }
}

nonisolated struct HoloTodayBriefRecord: Codable, Sendable, Equatable {
    var dayKey: String
    var userNote: String?
    var source: HoloTodayBriefSource
    var generatedAt: Date
    var payload: HoloTodayBriefPayload
    var referencedEventIDs: [String]
}

/// 上送给后端 today_daily_brief 通道的脱敏载荷：显式不携带本机真实金额 localSlots。
nonisolated struct HoloTodayBriefRequestPayload: Codable, Sendable, Equatable {
    var schemaVersion: Int
    var dayKey: String
    var weekday: String
    var isWeekend: Bool
    var sleepCoverage: FeatureCoverage
    var financeDiscretionary: FinanceDiscretionarySummary
    var habitRhythms: [HabitRhythmProfile]
    var activeTodayEvents: [TodayEventPromptItem]
    var todayTasks: [TodayTaskPromptItem]
    var temporarilySkippedKeys: [String]
    var confirmedPortraitHints: [String]
    var rejectedPortraitStatements: [String]
    var userNote: String?

    init(snapshot: HoloSharedUnderstandingSnapshot, userNote: String? = nil) {
        self.schemaVersion = 1
        self.dayKey = snapshot.dayKey
        self.weekday = snapshot.weekday ?? HoloShortTermEventLedger.weekdayName(fromDayKey: snapshot.dayKey) ?? ""
        self.isWeekend = snapshot.isWeekend
        self.sleepCoverage = snapshot.sleepCoverage
        self.financeDiscretionary = snapshot.financeDiscretionary
        self.habitRhythms = snapshot.habitRhythms
        self.activeTodayEvents = snapshot.activeTodayEvents
        self.todayTasks = snapshot.todayTasks
        self.temporarilySkippedKeys = snapshot.temporarilySkippedKeys
        self.confirmedPortraitHints = snapshot.confirmedPortraitHints
        self.rejectedPortraitStatements = snapshot.rejectedPortraitStatements
        let trimmed = userNote?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.userNote = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    func encodeCompactJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

nonisolated enum HoloTodayBriefParseError: Error, Equatable {
    case emptyResponse
    case invalidJSON
    case emptyContent
}

nonisolated enum HoloTodayBriefParser {

    private struct RawEnvelope: Decodable {
        var schemaVersion: Int?
        var eventAssessments: [RawAssessment]?
        var openingLine: String?
        var items: [RawItem]?
        var avoidNote: String?
        var claims: [HoloTodayBriefClaim]?
    }

    private struct RawAssessment: Decodable {
        var eventID: String?
        var category: String?
        var targetDate: String?
        var timeConstraint: String?
        var cancelsEventIDs: [String]?
    }

    private struct RawItem: Decodable {
        var id: String?
        var title: String?
        var reason: String?
        var kind: String?
        var habitID: String?
        var taskID: String?
        var sourceEventID: String?
    }

    static func parse(from raw: String) throws -> HoloTodayBriefPayload {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HoloTodayBriefParseError.emptyResponse }

        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start <= end else {
            throw HoloTodayBriefParseError.invalidJSON
        }
        let cleaned = String(trimmed[start...end])
        guard let data = cleaned.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(RawEnvelope.self, from: data) else {
            throw HoloTodayBriefParseError.invalidJSON
        }

        let opening = PortraitTextSanitizer.sanitize(
            (envelope.openingLine ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !opening.isEmpty else { throw HoloTodayBriefParseError.emptyContent }

        var parsedItems: [HoloTodayBriefActionItem] = []
        var seenIDs = Set<String>()
        for (index, rawItem) in (envelope.items ?? []).enumerated() {
            let title = PortraitTextSanitizer.sanitize(
                (rawItem.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            )
            guard !title.isEmpty else { continue }
            let rawID = (rawItem.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let finalID = rawID.isEmpty ? "item_\(index + 1)" : rawID
            guard seenIDs.insert(finalID).inserted else { continue }
            let reason = PortraitTextSanitizer.sanitize(
                (rawItem.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            )
            let kind = HoloTodayBriefItemKind(rawValue: rawItem.kind ?? "") ?? .habit
            let habitID = rawItem.habitID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let taskID = rawItem.taskID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceEventID = rawItem.sourceEventID?.trimmingCharacters(in: .whitespacesAndNewlines)
            parsedItems.append(HoloTodayBriefActionItem(
                id: finalID,
                title: String(title.prefix(32)),
                reason: String(reason.prefix(48)),
                kind: kind,
                habitID: (habitID?.isEmpty == false) ? habitID : nil,
                taskID: (taskID?.isEmpty == false) ? taskID : nil,
                sourceEventID: (sourceEventID?.isEmpty == false) ? sourceEventID : nil
            ))
            if parsedItems.count >= 3 { break }
        }

        let parsedAssessments: [HoloTodayBriefEventAssessment] = (envelope.eventAssessments ?? []).compactMap { raw in
            guard let eventID = raw.eventID?.trimmingCharacters(in: .whitespacesAndNewlines), !eventID.isEmpty else {
                return nil
            }
            let rawCat = raw.category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "past"
            let category = HoloTodayBriefEventCategory(rawValue: rawCat) ?? .past
            let targetDate = raw.targetDate?.trimmingCharacters(in: .whitespacesAndNewlines)
            let timeConstraint = raw.timeConstraint?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cancels = (raw.cancelsEventIDs ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return HoloTodayBriefEventAssessment(
                eventID: eventID,
                category: category,
                targetDate: (targetDate?.isEmpty == false) ? targetDate : nil,
                timeConstraint: (timeConstraint?.isEmpty == false) ? timeConstraint : nil,
                cancelsEventIDs: cancels
            )
        }

        let rawAvoid = envelope.avoidNote?.trimmingCharacters(in: .whitespacesAndNewlines)
        let avoid = (rawAvoid?.isEmpty == false)
            ? PortraitTextSanitizer.sanitize(String((rawAvoid ?? "").prefix(40)))
            : nil

        return HoloTodayBriefPayload(
            schemaVersion: envelope.schemaVersion ?? 1,
            eventAssessments: parsedAssessments,
            openingLine: String(opening.prefix(80)),
            items: parsedItems,
            avoidNote: avoid,
            claims: Array((envelope.claims ?? []).prefix(8)).map { HoloTodayBriefClaim(text: $0.text, fact: $0.fact) }
        )
    }
}

nonisolated struct HoloTodayBriefCacheStore: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 2

    var schemaVersion: Int = Self.currentSchemaVersion
    var recordsByKey: [String: HoloTodayBriefRecord] = [:]
    var activeKeyByDay: [String: String] = [:]

    static let fileName = "today_daily_brief_cache.json"

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        recordsByKey: [String: HoloTodayBriefRecord] = [:],
        activeKeyByDay: [String: String] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.recordsByKey = recordsByKey
        self.activeKeyByDay = activeKeyByDay
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.recordsByKey = try container.decodeIfPresent([String: HoloTodayBriefRecord].self, forKey: .recordsByKey) ?? [:]
        self.activeKeyByDay = try container.decodeIfPresent([String: String].self, forKey: .activeKeyByDay) ?? [:]
    }

    static func cacheKey(dayKey: String, userNote: String?) -> String {
        let trimmed = userNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "\(dayKey)|default" : "\(dayKey)|\(trimmed)"
    }

    static func load(directory: URL, currentDayKey: String) -> HoloTodayBriefCacheStore {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode(HoloTodayBriefCacheStore.self, from: data),
              decoded.schemaVersion >= Self.currentSchemaVersion else {
            return HoloTodayBriefCacheStore()
        }
        decoded.recordsByKey = decoded.recordsByKey.filter { $0.value.dayKey == currentDayKey }
        decoded.activeKeyByDay = decoded.activeKeyByDay.filter { $0.key == currentDayKey }
        return decoded
    }

    func save(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(self)
        try data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// 跨消费面规则否决/更新时失效今日缓存，保证下次打开「今天」不再展示被否定项。
    static func invalidateToday(
        directory: URL,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: calendar)
        var store = load(directory: directory, currentDayKey: dayKey)
        guard !store.recordsByKey.isEmpty || !store.activeKeyByDay.isEmpty else { return }
        store.recordsByKey = [:]
        store.activeKeyByDay = [:]
        try? store.save(to: directory)
    }
}

/// 建议条目的「文字 ↔ 勾选对象」一致性守卫。
/// AI 自己写标题、又自己填 habitID/taskID，两者可能对不上（点「给猫换水」却勾掉「维生素」）。
/// 规则：绑定对象的名字必须出现在标题里；对不上就改绑标题里真正提到的那一项，找不到就解除绑定（只当建议文字，不可勾选）。
nonisolated enum HoloTodayBriefLinkGuard {

    struct Candidate: Equatable, Sendable {
        let id: String
        let name: String
    }

    static func reconcile(
        _ item: HoloTodayBriefActionItem,
        habits: [Candidate],
        tasks: [Candidate]
    ) -> HoloTodayBriefActionItem {
        var result = item
        if item.habitID != nil || item.kind == .habit {
            result.habitID = resolve(title: item.title, currentID: item.habitID, in: habits)
        }
        if item.taskID != nil || item.kind == .task {
            result.taskID = resolve(title: item.title, currentID: item.taskID, in: tasks)
        }
        return result
    }

    private static func resolve(title: String, currentID: String?, in candidates: [Candidate]) -> String? {
        let current = currentID?.lowercased()
        if let current,
           let hit = candidates.first(where: { $0.id.lowercased() == current }),
           mentions(title, hit.name) {
            return hit.id
        }
        // 取标题里匹配度最高、且名称最具体的候选（先看精确包含，再看中英文词片重合）
        let matches = candidates.compactMap { candidate -> (id: String, score: Int, nameCount: Int)? in
            let score = matchScore(title, candidate.name)
            guard score > 0 else { return nil }
            return (candidate.id, score, candidate.name.count)
        }
        return matches.max { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.nameCount < rhs.nameCount
        }?.id
    }

    private static func mentions(_ title: String, _ name: String) -> Bool {
        matchScore(title, name) > 0
    }

    private static func matchScore(_ title: String, _ name: String) -> Int {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard n.count >= 2, !t.isEmpty else { return 0 }
        if t.localizedCaseInsensitiveContains(n) || n.localizedCaseInsensitiveContains(t) {
            return 1000 + n.count
        }
        guard t.count >= 4, n.count >= 4 else { return 0 }

        // 若两侧都带阿拉伯数字且数字集合不一致（如第3季度 vs 第4季度），禁止模糊匹配
        let tDigits = extractDigitTokens(t)
        let nDigits = extractDigitTokens(n)
        if !tDigits.isEmpty, !nDigits.isEmpty, tDigits != nDigits {
            return 0
        }

        let tTokens = matchingTokens(in: t)
        let nTokens = matchingTokens(in: n)
        let minCount = min(tTokens.count, nTokens.count)
        guard minCount >= 2 else { return 0 }
        let overlap = tTokens.intersection(nTokens).count
        let ratio = Double(overlap) / Double(minCount)
        guard (overlap >= 2 && ratio >= 0.45) || overlap >= 3 else { return 0 }
        return overlap * 100 + Int((ratio * 100).rounded())
    }

    private static func matchingTokens(in text: String) -> Set<String> {
        var tokens = Set<String>()
        var hanRun: [Character] = []
        var asciiRun: [Character] = []

        func flushHan() {
            if hanRun.count >= 2 {
                for i in 0..<(hanRun.count - 1) {
                    tokens.insert(String([hanRun[i], hanRun[i + 1]]))
                }
            }
            hanRun.removeAll(keepingCapacity: true)
        }

        func flushASCII() {
            if asciiRun.count >= 2 {
                tokens.insert(String(asciiRun).lowercased())
            }
            asciiRun.removeAll(keepingCapacity: true)
        }

        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) {
                flushASCII()
                hanRun.append(Character(scalar))
            } else if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII {
                flushHan()
                asciiRun.append(Character(scalar))
            } else {
                flushHan()
                flushASCII()
            }
        }
        flushHan()
        flushASCII()
        return tokens
    }

    private static func extractDigitTokens(_ text: String) -> Set<String> {
        var digits = Set<String>()
        var current: [Character] = []
        for scalar in text.unicodeScalars {
            if CharacterSet.decimalDigits.contains(scalar) {
                current.append(Character(scalar))
            } else if !current.isEmpty {
                digits.insert(String(current))
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            digits.insert(String(current))
        }
        return digits
    }
}
