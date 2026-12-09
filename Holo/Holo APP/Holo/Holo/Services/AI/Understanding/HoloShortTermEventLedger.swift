//
//  HoloShortTermEventLedger.swift
//  Holo
//
//  共享理解底座 Phase 1：短期事件生命周期账本与用户反馈分流器（本地 JSON 存储）。
//
//  设计原则：
//  - 严禁修改 CoreData/CloudKit 开发库，短期状态、去重锁与临时跳过完全保存在本地 JSON。
//  - 瞬时状态（18h）与日常便签（24h）永不进入「记忆萃取」长期画像或「一个发现」。
//  - 开放反思（72h）一旦在 Today 承接，72h 内不在「一个发现」重复，也不在 Today 跨天重复。
//  - 用户「今天不做」只写当日有效临时跳过；「不适用我」才写入长期画像黑名单。
//

import Foundation

nonisolated enum ShortTermEventKind: String, Codable, Sendable, Equatable {
    case transientState   // 18h TTL：一次性疲劳、加班、情绪/通勤波动
    case openReflection   // 72h TTL：反思、冲动复盘、开放想法
    case routineNote      // 24h TTL：普通日常流水摘录

    var defaultTTLSeconds: TimeInterval {
        switch self {
        case .transientState: return 18 * 3600
        case .openReflection: return 72 * 3600
        case .routineNote: return 24 * 3600
        }
    }
}

nonisolated enum ShortTermEventSurface: String, Codable, Sendable, Equatable {
    case today
    case discovery
    case memory
}

nonisolated struct SurfaceAddressRecord: Codable, Equatable, Sendable {
    var surface: ShortTermEventSurface
    var dayKey: String
    var addressedAt: Date
}

nonisolated struct ShortTermEvent: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var sourceDomain: String
    var sourceRecordID: String?
    var kind: ShortTermEventKind
    var summary: String
    var occurredAt: Date
    var expiresAt: Date
    var addressedRecords: [SurfaceAddressRecord]

    /// 生成明确钟点表达（如「今晨 01:10」「昨晚 21:30」），严禁输出「X小时前」避免模型跨天误算。
    func humanTimeLabel(relativeTo now: Date, calendar: Calendar = .current) -> String {
        let clock = Self.formatHHMM(occurredAt, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)
        let twoDaysAgoStart = calendar.date(byAdding: .day, value: -2, to: todayStart) ?? todayStart.addingTimeInterval(-2 * 86_400)
        let hour = calendar.component(.hour, from: occurredAt)

        if calendar.isDate(occurredAt, inSameDayAs: now) {
            switch hour {
            case 0..<6: return "今晨 \(clock)"
            case 6..<12: return "今日上午 \(clock)"
            case 12..<18: return "今日下午 \(clock)"
            default: return "今晚 \(clock)"
            }
        }
        if calendar.isDate(occurredAt, inSameDayAs: yesterdayStart) {
            return hour >= 18 ? "昨晚 \(clock)" : "昨日 \(clock)"
        }
        if calendar.isDate(occurredAt, inSameDayAs: twoDaysAgoStart) {
            return "前天 \(clock)"
        }
        let month = calendar.component(.month, from: occurredAt)
        let day = calendar.component(.day, from: occurredAt)
        return "\(month)月\(day)日 \(clock)"
    }

    private static func formatHHMM(_ date: Date, calendar: Calendar) -> String {
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        return String(format: "%02d:%02d", hour, minute)
    }
}

nonisolated struct TemporarySkipRecord: Codable, Equatable, Sendable {
    var itemKey: String
    var dayKey: String
    var expiresAt: Date
}

nonisolated struct HoloShortTermEventLedger: Codable, Equatable, Sendable {
    var schemaVersion: Int = 1
    var events: [String: ShortTermEvent] = [:]
    var temporarySkips: [String: TemporarySkipRecord] = [:]

    static let fileName = "short_term_event_ledger.json"

    static func load(directory: URL, now: Date = Date()) -> HoloShortTermEventLedger {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode(HoloShortTermEventLedger.self, from: data) else {
            return HoloShortTermEventLedger()
        }
        decoded.pruneExpired(now: now)
        return decoded
    }

    func save(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(self)
        try data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// 返回固定英文星期名（Sunday...Saturday），避免依赖设备 Locale 影响跨端 Prompt 与核对。
    static func weekdayName(for date: Date, calendar: Calendar = .current) -> String {
        switch calendar.component(.weekday, from: date) {
        case 1: return "Sunday"
        case 2: return "Monday"
        case 3: return "Tuesday"
        case 4: return "Wednesday"
        case 5: return "Thursday"
        case 6: return "Friday"
        case 7: return "Saturday"
        default: return ""
        }
    }

    static func weekdayName(fromDayKey dayKey: String) -> String? {
        let parts = dayKey.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]) else {
            return nil
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) else {
            return nil
        }
        return weekdayName(for: date, calendar: cal)
    }

    mutating func upsertEvent(
        id: String,
        sourceDomain: String,
        sourceRecordID: String? = nil,
        kind: ShortTermEventKind,
        summary: String,
        occurredAt: Date,
        customTTL: TimeInterval? = nil
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSummary = String(
            summary.replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(220)
        )
        guard !trimmedID.isEmpty, !trimmedSummary.isEmpty else { return }

        let ttl = min(max(60, customTTL ?? kind.defaultTTLSeconds), kind.defaultTTLSeconds)
        let existingRecords = events[trimmedID]?.addressedRecords ?? []
        events[trimmedID] = ShortTermEvent(
            id: trimmedID,
            sourceDomain: sourceDomain,
            sourceRecordID: sourceRecordID,
            kind: kind,
            summary: trimmedSummary,
            occurredAt: occurredAt,
            expiresAt: occurredAt.addingTimeInterval(ttl),
            addressedRecords: existingRecords
        )
    }

    mutating func pruneExpired(now: Date) {
        events = events.filter { $0.value.expiresAt > now }
        temporarySkips = temporarySkips.filter { $0.value.expiresAt > now }
    }

    mutating func markAddressed(
        eventID: String,
        surface: ShortTermEventSurface,
        now: Date,
        calendar: Calendar = .current
    ) {
        guard var event = events[eventID] else { return }
        let key = Self.dayKey(for: now, calendar: calendar)
        if let idx = event.addressedRecords.firstIndex(where: { $0.surface == surface && $0.dayKey == key }) {
            event.addressedRecords[idx].addressedAt = now
        } else {
            event.addressedRecords.append(SurfaceAddressRecord(
                surface: surface,
                dayKey: key,
                addressedAt: now
            ))
        }
        events[eventID] = event
    }

    func activeEvents(
        for surface: ShortTermEventSurface,
        now: Date,
        calendar: Calendar = .current
    ) -> [ShortTermEvent] {
        let todayKey = Self.dayKey(for: now, calendar: calendar)
        let filtered = events.values.filter { event in
            guard event.expiresAt > now else { return false }

            switch surface {
            case .memory:
                // 记忆萃取仅关注 30-90 天稳定特征，不吸入短期状态/瞬时波峰。
                return false

            case .discovery:
                guard event.kind == .openReflection else { return false }
                let recentlyHandledOnToday = event.addressedRecords.contains { rec in
                    rec.surface == .today && now.timeIntervalSince(rec.addressedAt) < 72 * 3600
                }
                return !recentlyHandledOnToday

            case .today:
                let addressedEarlierDayOnToday = event.addressedRecords.contains { rec in
                    rec.surface == .today && rec.dayKey < todayKey
                }
                let recentlyHandledOnDiscovery = event.addressedRecords.contains { rec in
                    rec.surface == .discovery && now.timeIntervalSince(rec.addressedAt) < 72 * 3600
                }
                return !addressedEarlierDayOnToday && !recentlyHandledOnDiscovery
            }
        }
        return filtered.sorted { $0.occurredAt > $1.occurredAt }
    }

    mutating func recordTemporarySkip(
        itemKey: String,
        now: Date,
        calendar: Calendar = .current
    ) {
        let trimmed = itemKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let todayStart = calendar.startOfDay(for: now)
        let nextDayStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        temporarySkips[trimmed] = TemporarySkipRecord(
            itemKey: trimmed,
            dayKey: Self.dayKey(for: now, calendar: calendar),
            expiresAt: nextDayStart
        )
    }

    func isTemporarilySkipped(
        itemKey: String,
        now: Date,
        calendar: Calendar = .current
    ) -> Bool {
        let trimmed = itemKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rec = temporarySkips[trimmed] else { return false }
        let todayKey = Self.dayKey(for: now, calendar: calendar)
        return rec.dayKey == todayKey && rec.expiresAt > now
    }

    private static let genericReferenceBigrams: Set<String> = [
        "今天", "今日", "昨天", "昨日", "昨晚", "今早", "最近", "这周", "本周", "周末",
        "自己", "一下", "一点", "有点", "比较", "还是", "但是", "因为", "所以", "可以",
        "不要", "没有", "觉得", "感觉", "时候", "事情", "节奏", "状态"
    ]

    /// 跨消费面文本引用判定（供「今天」与「一个发现」共用）：
    /// 支持前缀直匹配或至少 2 个有效实义双字中文片语（剔除常见时间/虚词）的改写同源识别。
    static func text(_ copy: String, referencesSummary summary: String) -> Bool {
        let cleanedCopy = copy.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanedCopy.count >= 2, cleanedSummary.count >= 2 else { return false }

        let probeLength = min(6, cleanedSummary.count)
        if probeLength >= 4 {
            let probe = String(cleanedSummary.prefix(probeLength))
            if cleanedCopy.contains(probe) {
                return true
            }
        } else if cleanedCopy.contains(cleanedSummary) {
            return true
        }

        let summaryBigrams = cjkBigrams(in: cleanedSummary).subtracting(genericReferenceBigrams)
        guard summaryBigrams.count >= 2 else { return false }
        let copyBigrams = cjkBigrams(in: cleanedCopy).subtracting(genericReferenceBigrams)
        return summaryBigrams.intersection(copyBigrams).count >= 2
    }

    private static func cjkBigrams(in text: String) -> Set<String> {
        let hanChars = text.unicodeScalars
            .filter { (0x4E00...0x9FFF).contains($0.value) }
            .map { Character($0) }
        guard hanChars.count >= 2 else { return [] }
        var set = Set<String>()
        for i in 0..<(hanChars.count - 1) {
            set.insert(String([hanChars[i], hanChars[i + 1]]))
        }
        return set
    }
}

// MARK: - 反馈分流路由

nonisolated enum UnderstandingUserFeedback: Equatable, Sendable {
    /// 「今天不做 / 跳过」：仅写当日有效的短期跳过，不污染长期画像。
    case temporarySkip(itemKey: String)
    /// 「不适用我」：永久写入长期画像黑名单，防止以后复现相同误判。
    case notApplicableToMe(key: String, statement: String, reason: String? = nil)
    /// 「准 / 确认」：升级长期画像条目为已确认。
    case confirmRule(key: String)
}

nonisolated enum UnderstandingFeedbackRouter {
    static func apply(
        _ feedback: UnderstandingUserFeedback,
        ledger: inout HoloShortTermEventLedger,
        portraitStore: inout PortraitStore,
        now: Date,
        calendar: Calendar = .current
    ) {
        switch feedback {
        case .temporarySkip(let itemKey):
            ledger.recordTemporarySkip(itemKey: itemKey, now: now, calendar: calendar)

        case .notApplicableToMe(let key, let statement, let reason):
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { return }
            let trimmedStatement = statement.trimmingCharacters(in: .whitespacesAndNewlines)
            if portraitStore.entries[trimmedKey] != nil || portraitStore.clarifications[trimmedKey] != nil {
                portraitStore.reject(key: trimmedKey, reason: reason, now: now)
            } else {
                portraitStore.entries.removeValue(forKey: trimmedKey)
                portraitStore.clarifications.removeValue(forKey: trimmedKey)
                if !portraitStore.rejectedBlacklist.contains(where: { $0.key.lowercased() == trimmedKey.lowercased() }) {
                    portraitStore.rejectedBlacklist.append(PortraitRejectedItem(
                        key: trimmedKey,
                        statement: trimmedStatement.isEmpty ? trimmedKey : trimmedStatement,
                        reason: reason,
                        rejectedAt: now
                    ))
                }
            }

        case .confirmRule(let key):
            portraitStore.confirm(key: key, now: now)
        }
    }
}
