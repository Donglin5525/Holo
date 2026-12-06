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

nonisolated struct HoloTodayBriefActionItem: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var title: String
    var reason: String
    var kind: HoloTodayBriefItemKind
    var habitID: String?
    var taskID: String?

    init(
        id: String,
        title: String,
        reason: String,
        kind: HoloTodayBriefItemKind,
        habitID: String? = nil,
        taskID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.reason = reason
        self.kind = kind
        self.habitID = habitID
        self.taskID = taskID
    }
}

nonisolated struct HoloTodayBriefPayload: Codable, Sendable, Equatable {
    var schemaVersion: Int
    var openingLine: String
    var items: [HoloTodayBriefActionItem]
    var avoidNote: String?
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
        var openingLine: String?
        var items: [RawItem]?
        var avoidNote: String?
    }

    private struct RawItem: Decodable {
        var id: String?
        var title: String?
        var reason: String?
        var kind: String?
        var habitID: String?
        var taskID: String?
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
            parsedItems.append(HoloTodayBriefActionItem(
                id: finalID,
                title: String(title.prefix(32)),
                reason: String(reason.prefix(48)),
                kind: kind,
                habitID: (habitID?.isEmpty == false) ? habitID : nil,
                taskID: (taskID?.isEmpty == false) ? taskID : nil
            ))
            if parsedItems.count >= 3 { break }
        }

        let rawAvoid = envelope.avoidNote?.trimmingCharacters(in: .whitespacesAndNewlines)
        let avoid = (rawAvoid?.isEmpty == false)
            ? PortraitTextSanitizer.sanitize(String((rawAvoid ?? "").prefix(40)))
            : nil

        return HoloTodayBriefPayload(
            schemaVersion: envelope.schemaVersion ?? 1,
            openingLine: String(opening.prefix(80)),
            items: parsedItems,
            avoidNote: avoid
        )
    }
}

nonisolated struct HoloTodayBriefCacheStore: Codable, Sendable, Equatable {
    var schemaVersion: Int = 1
    var recordsByKey: [String: HoloTodayBriefRecord] = [:]
    var activeKeyByDay: [String: String] = [:]

    static let fileName = "today_daily_brief_cache.json"

    init(
        schemaVersion: Int = 1,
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
              var decoded = try? JSONDecoder().decode(HoloTodayBriefCacheStore.self, from: data) else {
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
