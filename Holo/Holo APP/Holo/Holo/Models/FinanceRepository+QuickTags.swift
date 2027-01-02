//
//  FinanceRepository+QuickTags.swift
//  Holo
//
//  智能快捷标签数据查询
//  按科目查询历史金额和名称，用于 Quick Tag Bar 展示与边打字边联想
//

import Foundation
import CoreData

// MARK: - Quick Tag Types

/// 快捷标签类型
enum QuickTagKind: Equatable {
    case amount
    case note
}

/// 快捷标签数据项
struct QuickTagItem: Identifiable, Equatable {
    let value: String
    let kind: QuickTagKind
    let frequency: Int
    /// 是否为兜底来源（如当前分类无/少记录时，由同大类或全账本常用补齐）
    let isFallback: Bool

    var id: String {
        "\(kind == .amount ? "a" : "n"):\(value)"
    }

    init(value: String, kind: QuickTagKind, frequency: Int, isFallback: Bool = false) {
        self.value = value
        self.kind = kind
        self.frequency = frequency
        self.isFallback = isFallback
    }
}

// MARK: - 输入联想过滤

/// 历史名称输入联想匹配器（纯内存过滤，避免每次敲字查库影响中文输入法流畅度）
enum QuickTagNoteMatcher {

    /// 按输入关键词从已排序的历史名称池中筛选匹配项（前缀命中优先，其次子串包含）
    static func filter(
        query: String,
        candidates: [String],
        limit: Int = 8
    ) -> [QuickTagItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let needle = trimmed.lowercased()

        var prefixMatches: [String] = []
        var containsMatches: [String] = []

        for name in candidates {
            let lower = name.lowercased()
            if lower.hasPrefix(needle) {
                prefixMatches.append(name)
            } else if lower.contains(needle) {
                containsMatches.append(name)
            }
            if prefixMatches.count >= limit {
                break
            }
        }

        let combined = (prefixMatches + containsMatches).prefix(limit)
        return combined.map {
            QuickTagItem(value: $0, kind: .note, frequency: 1, isFallback: false)
        }
    }
}

// MARK: - Repository Extension

extension FinanceRepository {

    /// 近期使用权重窗口（90 天内权重更高，避免一两年前的老高频名称长期霸榜）
    private static let quickTagRecentWindowDays: Double = 90
    private static let quickTagRecentWeight: Int = 3
    private static let quickTagOlderWeight: Int = 1

    /// 查询历史不同金额值
    /// - Parameters:
    ///   - category: 目标科目，nil 时查询所有科目
    ///   - limit: 最多返回多少个不同金额，默认 8
    /// - Returns: 按（频次降序, 金额降序）排序的 (金额, 频次) 数组
    func getHistoricalAmounts(
        for category: Category?,
        limit: Int = 8
    ) -> [(amount: Decimal, frequency: Int)] {
        let request = Transaction.fetchRequest()
        if let category = category {
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "category == %@", category),
                Transaction.notDeletedPredicate
            ])
        } else {
            request.predicate = Transaction.notDeletedPredicate
        }

        guard let transactions = try? context.fetch(request) else {
            return []
        }

        var frequencyMap: [Decimal: Int] = [:]
        for tx in transactions {
            let decimal = tx.amount.decimalValue
            let rounded = (decimal as NSDecimalNumber).rounding(
                accordingToBehavior: NSDecimalNumberHandler(
                    roundingMode: .plain,
                    scale: 2,
                    raiseOnExactness: false,
                    raiseOnOverflow: false,
                    raiseOnUnderflow: false,
                    raiseOnDivideByZero: false
                )
            ).decimalValue
            frequencyMap[rounded, default: 0] += 1
        }

        return frequencyMap
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key > rhs.key
            }
            .prefix(limit)
            .map { (amount: $0.key, frequency: $0.value) }
    }

    /// 查询历史不同名称值（近 90 天权重优先，自动清理分期尾缀）
    /// - Parameters:
    ///   - category: 目标科目，nil 时查询所有科目
    ///   - limit: 最多返回多少个不同名称，默认 8
    ///   - now: 当前参考时间（供单测注入）
    /// - Returns: 按（近 90 天加权分降序, 最近使用时间降序, 频次降序）排序的 (名称, 频次) 数组
    func getHistoricalNotes(
        for category: Category?,
        limit: Int = 8,
        now: Date = Date()
    ) -> [(note: String, frequency: Int)] {
        let predicate: NSPredicate
        if let category = category {
            predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "category == %@ AND note != nil AND note != ''", category),
                Transaction.notDeletedPredicate
            ])
        } else {
            predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "note != nil AND note != ''"),
                Transaction.notDeletedPredicate
            ])
        }

        return fetchRankedNotes(matching: predicate, limit: limit, now: now)
            .map { (note: $0.note, frequency: $0.frequency) }
    }

    /// 智能名称推荐（分层兜底：当前分类 → 同大类常用 → 全账本常用，去重补齐至 limit）
    func getSmartNoteSuggestions(
        for category: Category?,
        limit: Int = 8,
        now: Date = Date()
    ) -> [QuickTagItem] {
        guard limit > 0 else { return [] }

        // 未选分类：直接按全账本近期常用返回
        guard let category = category else {
            return getHistoricalNotes(for: nil, limit: limit, now: now).map {
                QuickTagItem(value: $0.note, kind: .note, frequency: $0.frequency, isFallback: false)
            }
        }

        var result: [QuickTagItem] = []
        var seen = Set<String>()

        func appendItems(_ entries: [(note: String, frequency: Int)], isFallback: Bool) {
            for entry in entries {
                guard result.count < limit else { break }
                let key = entry.note.lowercased()
                guard seen.insert(key).inserted else { continue }
                result.append(
                    QuickTagItem(
                        value: entry.note,
                        kind: .note,
                        frequency: entry.frequency,
                        isFallback: isFallback
                    )
                )
            }
        }

        // 1. 当前分类优先
        appendItems(getHistoricalNotes(for: category, limit: limit, now: now), isFallback: false)

        // 2. 同大类兜底（当前为二级分类时，查同一 parentId 下的所有同级分类与父分类）
        if result.count < limit, let parentId = category.parentId {
            let siblingPredicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(
                    format: "(category.parentId == %@ OR category.id == %@) AND category != %@ AND note != nil AND note != ''",
                    parentId as CVarArg,
                    parentId as CVarArg,
                    category
                ),
                Transaction.notDeletedPredicate
            ])
            let siblingEntries = fetchRankedNotes(matching: siblingPredicate, limit: limit, now: now)
                .map { (note: $0.note, frequency: $0.frequency) }
            appendItems(siblingEntries, isFallback: true)
        }

        // 3. 全账本常用兜底
        if result.count < limit {
            let globalEntries = getHistoricalNotes(for: nil, limit: limit * 2, now: now)
            appendItems(globalEntries, isFallback: true)
        }

        return result
    }

    /// 获取全账本排序后的历史名称池（用于边打字边联想，打开表单时缓存一次）
    func getAllHistoricalNotesRanked(
        limit: Int = 150,
        now: Date = Date()
    ) -> [String] {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "note != nil AND note != ''"),
            Transaction.notDeletedPredicate
        ])
        return fetchRankedNotes(matching: predicate, limit: limit, now: now).map(\.note)
    }

    // MARK: - Private Ranking Helper

    private struct RankedNoteStats {
        let note: String
        var score: Int
        var frequency: Int
        var latestDate: Date
    }

    private func fetchRankedNotes(
        matching predicate: NSPredicate,
        limit: Int,
        now: Date
    ) -> [RankedNoteStats] {
        let request = Transaction.fetchRequest()
        request.predicate = predicate

        guard let transactions = try? context.fetch(request) else {
            return []
        }

        let recentCutoff = now.addingTimeInterval(-Self.quickTagRecentWindowDays * 86_400)
        var statsByKey: [String: RankedNoteStats] = [:]

        for tx in transactions {
            guard let cleaned = InstallmentNoteSanitizer.clean(tx.note)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !cleaned.isEmpty else { continue }

            let key = cleaned.lowercased()
            let weight = tx.date >= recentCutoff ? Self.quickTagRecentWeight : Self.quickTagOlderWeight

            if var existing = statsByKey[key] {
                existing.score += weight
                existing.frequency += 1
                if tx.date > existing.latestDate {
                    existing.latestDate = tx.date
                    // 以最近一次使用的大小写展示
                    statsByKey[key] = RankedNoteStats(
                        note: cleaned,
                        score: existing.score,
                        frequency: existing.frequency,
                        latestDate: tx.date
                    )
                } else {
                    statsByKey[key] = existing
                }
            } else {
                statsByKey[key] = RankedNoteStats(
                    note: cleaned,
                    score: weight,
                    frequency: 1,
                    latestDate: tx.date
                )
            }
        }

        return statsByKey.values
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.latestDate != rhs.latestDate { return lhs.latestDate > rhs.latestDate }
                if lhs.frequency != rhs.frequency { return lhs.frequency > rhs.frequency }
                return lhs.note < rhs.note
            }
            .prefix(limit)
            .map { $0 }
    }

    /// 格式化金额为标签显示文本（整数或最多2位小数，不带 ¥）
    func formatAmountTag(_ amount: Decimal) -> String {
        let rounded = (amount as NSDecimalNumber).rounding(
            accordingToBehavior: NSDecimalNumberHandler(
                roundingMode: .plain,
                scale: 2,
                raiseOnExactness: false,
                raiseOnOverflow: false,
                raiseOnUnderflow: false,
                raiseOnDivideByZero: false
            )
        )
        let stringValue = rounded.stringValue
        if stringValue.hasSuffix(".00") {
            return String(stringValue.dropLast(3))
        }
        if stringValue.hasSuffix("0") && stringValue.contains(".") {
            return String(stringValue.dropLast())
        }
        return stringValue
    }
}
