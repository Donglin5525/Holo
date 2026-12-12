//
//  BodyLoadContextService.swift
//  Holo
//
//  身体负荷跨模块上下文服务：
//  1. 本地 UserDefaults 持久化每日体感校准标签（零 CoreData 迁移风险）；
//  2. 查询同日可核对的生活记录线索（睡眠作息、财务饮品消费、今日待办密度）；
//  3. 复用 ThoughtRepository().create(content:) 将体感校准顺手记入「想法」。
//

import Foundation
import CoreData

// MARK: - 体感校准持久化记录

struct BodyLoadCalibrationRecord: Codable, Equatable, Sendable {
    var dateKey: String
    var tagRaw: String
    var savedToThought: Bool = false
    var updatedAt: Date = Date()

    var tag: BodyLoadCalibrationTag? {
        BodyLoadCalibrationTag(rawValue: tagRaw)
    }
}

// MARK: - 同日生活记录线索

struct BodyLoadLifeClue: Identifiable, Equatable, Sendable {
    let id: String
    let timeText: String
    let summary: String
    let moduleLabel: String
}

// MARK: - BodyLoadContextService

@MainActor
enum BodyLoadContextService {

    private static let storageKey = "Health.bodyLoad.calibrations.v1"

    private static let dateKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let lifeClueDrinkKeywords: [String] = [
        "咖啡", "coffee", "拿铁", "美式", "瑞幸", "manner", "星巴克", "奶茶", "茶", "酒"
    ]

    static func dateKey(for date: Date, calendar: Calendar = .current) -> String {
        dateKeyFormatter.string(from: calendar.startOfDay(for: date))
    }

    // MARK: - 本地校准存取

    static func loadCalibration(for date: Date, defaults: UserDefaults = .standard) -> BodyLoadCalibrationRecord? {
        let key = dateKey(for: date)
        return loadAll(defaults: defaults)[key]
    }

    @discardableResult
    static func saveCalibration(
        tag: BodyLoadCalibrationTag,
        savedToThought: Bool = false,
        for date: Date,
        defaults: UserDefaults = .standard
    ) -> BodyLoadCalibrationRecord {
        let key = dateKey(for: date)
        var map = loadAll(defaults: defaults)
        let previouslySaved = map[key]?.savedToThought ?? false
        let record = BodyLoadCalibrationRecord(
            dateKey: key,
            tagRaw: tag.rawValue,
            savedToThought: savedToThought || previouslySaved,
            updatedAt: Date()
        )
        map[key] = record
        persistAll(map, defaults: defaults)
        return record
    }

    private static func loadAll(defaults: UserDefaults) -> [String: BodyLoadCalibrationRecord] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: BodyLoadCalibrationRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func persistAll(_ map: [String: BodyLoadCalibrationRecord], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: storageKey)
    }

    // MARK: - 同日生活记录对照

    static func fetchLifeClues(
        for date: Date,
        nightRecord: HealthNightSleepRecord?,
        routineReview: HealthRoutineReview?
    ) async -> [BodyLoadLifeClue] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        var clues: [BodyLoadLifeClue] = []

        // 1. 睡眠作息线索（晚睡 ≥ 25 分钟，或睡眠不足 6.5 小时）
        if let main = nightRecord?.mainSession {
            let onsetTime = clockFormatter.string(from: main.start)
            if let typical = routineReview?.onsetSummary.typical {
                let comps = calendar.dateComponents([.hour, .minute], from: main.start)
                let onsetMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
                // 跨午夜差值（归到 -720...+720 分钟区间）
                var diff = onsetMinutes - typical.minutes
                if diff < -720 { diff += 1440 }
                if diff > 720 { diff -= 1440 }
                if diff >= 25 {
                    clues.append(BodyLoadLifeClue(
                        id: "sleep-late-\(dateKey(for: date))",
                        timeText: onsetTime,
                        summary: String(localized: "昨晚入睡比近两周常态晚 \(diff) 分钟"),
                        moduleLabel: String(localized: "睡眠")
                    ))
                } else if main.asleepHours < HealthThresholds.sleepInsightLowHours {
                    let hoursText = String(format: "%.1f", main.asleepHours)
                    clues.append(BodyLoadLifeClue(
                        id: "sleep-short-\(dateKey(for: date))",
                        timeText: onsetTime,
                        summary: String(localized: "昨晚主睡眠 \(hoursText) 小时，低于 6.5 小时"),
                        moduleLabel: String(localized: "睡眠")
                    ))
                }
            } else if main.asleepHours < HealthThresholds.sleepInsightLowHours {
                let hoursText = String(format: "%.1f", main.asleepHours)
                clues.append(BodyLoadLifeClue(
                    id: "sleep-short-\(dateKey(for: date))",
                    timeText: onsetTime,
                    summary: String(localized: "昨晚主睡眠 \(hoursText) 小时"),
                    moduleLabel: String(localized: "睡眠")
                ))
            }
        }

        // 2. 财务线索（当日咖啡 / 茶饮 / 酒精消费，最多 2 笔）
        if let transactions = try? await FinanceRepository.shared.getTransactionsForDay(date) {
            let drinkMatches = transactions.filter { tx in
                guard !tx.isRefund, tx.statisticsType == .expense else { return false }
                let text = [
                    tx.note,
                    tx.remark,
                    tx.category?.name,
                    tx.tags?.joined(separator: " ")
                ].compactMap { $0 }.joined(separator: " ").lowercased()
                return lifeClueDrinkKeywords.contains { text.contains($0.lowercased()) }
            }
            for tx in drinkMatches.prefix(2) {
                let title = [tx.note, tx.remark, tx.category?.name]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first(where: { !$0.isEmpty }) ?? String(localized: "饮品消费")
                let amount = NumberFormatter.compactCurrency(tx.amountAsDecimal)
                clues.append(BodyLoadLifeClue(
                    id: "finance-\(tx.id.uuidString)",
                    timeText: clockFormatter.string(from: tx.date),
                    summary: String(localized: "账本记入「\(title) \(amount)」"),
                    moduleLabel: String(localized: "财务")
                ))
            }
        }

        // 3. 任务线索（当日排期或到期的待办总数与已完成数）
        let todoRequest = TodoTask.fetchRequest()
        todoRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "deletedFlag == NO AND deletedAt == nil AND archived == NO"),
            NSPredicate(
                format: "(dueDate >= %@ AND dueDate < %@) OR (plannedStart >= %@ AND plannedStart < %@)",
                dayStart as NSDate, dayEnd as NSDate,
                dayStart as NSDate, dayEnd as NSDate
            )
        ])
        if let tasks = try? CoreDataStack.shared.viewContext.fetch(todoRequest) {
            let deduped = DuplicateRowFilter.deduplicatingCopies(tasks)
            if !deduped.isEmpty {
                let doneCount = deduped.filter(\.completed).count
                clues.append(BodyLoadLifeClue(
                    id: "todo-\(dateKey(for: date))",
                    timeText: String(localized: "全天"),
                    summary: String(localized: "今日排期 \(deduped.count) 项待办，已完成 \(doneCount) 项"),
                    moduleLabel: String(localized: "任务")
                ))
            }
        }

        return clues
    }

    // MARK: - 顺手记入「想法」

    static func defaultThoughtDraft(for snapshot: BodyLoadDaySnapshot, tag: BodyLoadCalibrationTag) -> String {
        let peak = snapshot.peakWindowText ?? String(localized: "今天")
        let levelText = snapshot.phase.heroTitle
        return String(localized: "\(peak) 手表记录到身体\(levelText)（\(tag.title)）。")
    }

    static func saveCalibrationAsThought(
        date: Date,
        snapshot: BodyLoadDaySnapshot,
        tag: BodyLoadCalibrationTag,
        draftText: String
    ) throws {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = trimmed.isEmpty ? defaultThoughtDraft(for: snapshot, tag: tag) : trimmed
        _ = try ThoughtRepository().create(content: content)
        NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
        saveCalibration(tag: tag, savedToThought: true, for: date)
    }
}
