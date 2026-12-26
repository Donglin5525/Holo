//
//  HoloArchiveModels.swift
//  Holo
//
//  「我的积累 · 案头书案」纯值数据模型与确定性聚合器。
//  100% 本地统计，不依赖 CoreData、UI 或 AI，方便单元测试覆盖。
//

import Foundation

nonisolated enum HoloArchiveScope: Hashable, Sendable {
    case lifetime
    case year(Int)
}

nonisolated enum HoloArchiveSpineStyle: String, CaseIterable, Sendable {
    case expense   // 暖炭封面 + 朱砂腰封
    case thought   // 朱砂封面 + 暖炭腰封
    case habit     // 苔绿封面 + 米白腰封
    case task      // 黛蓝封面 + 暖金腰封
    case balanced  // 浅纸封面 + 苔绿腰封
}

nonisolated enum HoloArchiveTabAccent: String, Sendable {
    case vermilion
    case moss
    case gold
    case indigo
}

nonisolated struct HoloArchivePageHighlight: Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    let dateLabel: String
    let tagLabel: String
    let excerpt: String
    let accent: HoloArchiveTabAccent
    /// 书签在叠页中的相对纵向位置（0 靠近顶部最新页，1 靠近底部较早页）
    let position: Double
}

nonisolated struct HoloArchiveTopicCount: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let count: Int
}

nonisolated struct HoloArchiveMonthVolume: Identifiable, Equatable, Sendable {
    var id: String { "\(year)-\(month)" }
    let year: Int
    let month: Int
    let recordedDays: Int
    let wordCount: Int
    let transactionCount: Int
    let thoughtCount: Int
    let habitCheckInDays: Int
    let completedTaskCount: Int
    let spine: HoloArchiveSpineStyle
    let badgeText: String
    let highlights: [HoloArchivePageHighlight]

    var totalRecords: Int {
        transactionCount + thoughtCount + habitCheckInDays + completedTaskCount
    }
}

nonisolated struct HoloArchiveYearVolume: Identifiable, Equatable, Sendable {
    var id: Int { year }
    let year: Int
    let recordedDays: Int
    let wordCount: Int
    let transactionCount: Int
    let thoughtCount: Int
    let habitCheckInDays: Int
    let completedTaskCount: Int
    let spine: HoloArchiveSpineStyle
    let badgeText: String
    let months: [HoloArchiveMonthVolume]
    let topics: [HoloArchiveTopicCount]
    let pauseCount: Int
    let longestGapDays: Int
    let highlights: [HoloArchivePageHighlight]

    var totalRecords: Int {
        transactionCount + thoughtCount + habitCheckInDays + completedTaskCount
    }
}

nonisolated struct HoloArchiveSnapshot: Equatable, Sendable {
    let firstRecordDate: Date?
    let lifetimeDays: Int
    let lifetimeWordCount: Int
    let lifetimeTransactionCount: Int
    let lifetimeThoughtCount: Int
    let lifetimeHabitDays: Int
    let lifetimeTaskCount: Int
    let lifetimeTopics: [HoloArchiveTopicCount]
    let lifetimePauseCount: Int
    let lifetimeLongestGapDays: Int
    let years: [HoloArchiveYearVolume]
    let updatedAt: Date

    var lifetimeTotalRecords: Int {
        lifetimeTransactionCount + lifetimeThoughtCount + lifetimeHabitDays + lifetimeTaskCount
    }

    func yearVolume(_ year: Int) -> HoloArchiveYearVolume? {
        years.first { $0.year == year }
    }
}

// MARK: - 原始输入（由 CoreData 后台投影而来）

nonisolated struct HoloArchiveRawThought: Sendable {
    let date: Date
    let wordCount: Int
    let excerpt: String
    let topicNames: [String]
}

nonisolated struct HoloArchiveRawInput: Sendable {
    let transactionDates: [Date]
    let thoughts: [HoloArchiveRawThought]
    let habitCheckInDays: [Date]
    let completedTaskDates: [Date]
}

// MARK: - 确定性聚合器

nonisolated enum HoloArchiveBuilder {

    static func build(
        input: HoloArchiveRawInput,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> HoloArchiveSnapshot {
        let today = calendar.startOfDay(for: now)

        let txDays = input.transactionDates
            .map { calendar.startOfDay(for: $0) }
            .filter { $0 <= today }
        let thoughts = input.thoughts
            .filter { calendar.startOfDay(for: $0.date) <= today }
        let habitDays = input.habitCheckInDays
            .map { calendar.startOfDay(for: $0) }
            .filter { $0 <= today }
        let taskDays = input.completedTaskDates
            .map { calendar.startOfDay(for: $0) }
            .filter { $0 <= today }

        struct MonthBucket {
            var allDays = Set<Date>()
            var txCount = 0
            var thoughtCount = 0
            var wordCount = 0
            var habitDays = Set<Date>()
            var taskCount = 0
            var thoughts: [HoloArchiveRawThought] = []
        }

        struct YearKey: Hashable {
            let year: Int
            let month: Int
        }

        var buckets: [YearKey: MonthBucket] = [:]
        var yearTopicCounts: [Int: [String: Int]] = [:]
        var lifetimeTopicCounts: [String: Int] = [:]
        var allRecordedDays = Set<Date>()
        var yearRecordedDays: [Int: Set<Date>] = [:]

        func touchDay(_ day: Date) -> YearKey {
            allRecordedDays.insert(day)
            let comps = calendar.dateComponents([.year, .month], from: day)
            let y = comps.year ?? 2026
            let m = comps.month ?? 1
            yearRecordedDays[y, default: []].insert(day)
            let key = YearKey(year: y, month: m)
            buckets[key, default: MonthBucket()].allDays.insert(day)
            return key
        }

        for day in txDays {
            let key = touchDay(day)
            buckets[key, default: MonthBucket()].txCount += 1
        }

        for item in thoughts {
            let day = calendar.startOfDay(for: item.date)
            let key = touchDay(day)
            buckets[key, default: MonthBucket()].thoughtCount += 1
            buckets[key, default: MonthBucket()].wordCount += item.wordCount
            buckets[key, default: MonthBucket()].thoughts.append(item)
            for rawName in item.topicNames {
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                yearTopicCounts[key.year, default: [:]][name, default: 0] += 1
                lifetimeTopicCounts[name, default: 0] += 1
            }
        }

        for day in habitDays {
            let key = touchDay(day)
            buckets[key, default: MonthBucket()].habitDays.insert(day)
        }

        for day in taskDays {
            let key = touchDay(day)
            buckets[key, default: MonthBucket()].taskCount += 1
        }

        let sortedYears = yearRecordedDays.keys.sorted()
        var yearVolumes: [HoloArchiveYearVolume] = []

        for year in sortedYears {
            let monthNumbers = buckets.keys
                .filter { $0.year == year }
                .map(\.month)
                .sorted()

            let maxMonthDays = monthNumbers
                .compactMap { buckets[YearKey(year: year, month: $0)]?.allDays.count }
                .max() ?? 0

            var monthVolumes: [HoloArchiveMonthVolume] = []
            var yearTx = 0
            var yearThought = 0
            var yearWords = 0
            var yearHabitDays = 0
            var yearTasks = 0

            for month in monthNumbers {
                guard let bucket = buckets[YearKey(year: year, month: month)] else { continue }
                let days = bucket.allDays.count
                let hDays = bucket.habitDays.count
                yearTx += bucket.txCount
                yearThought += bucket.thoughtCount
                yearWords += bucket.wordCount
                yearHabitDays += hDays
                yearTasks += bucket.taskCount

                let spine = dominantSpine(
                    tx: bucket.txCount,
                    thought: bucket.thoughtCount,
                    habit: hDays,
                    task: bucket.taskCount,
                    monthSeed: month
                )
                let badge = monthBadge(
                    days: days,
                    isThickest: days == maxMonthDays && monthNumbers.count >= 2 && days >= 5,
                    spine: spine
                )
                let highlights = buildMonthHighlights(
                    year: year,
                    month: month,
                    days: days,
                    tx: bucket.txCount,
                    habits: hDays,
                    tasks: bucket.taskCount,
                    thoughts: bucket.thoughts,
                    calendar: calendar
                )
                monthVolumes.append(
                    HoloArchiveMonthVolume(
                        year: year,
                        month: month,
                        recordedDays: days,
                        wordCount: bucket.wordCount,
                        transactionCount: bucket.txCount,
                        thoughtCount: bucket.thoughtCount,
                        habitCheckInDays: hDays,
                        completedTaskCount: bucket.taskCount,
                        spine: spine,
                        badgeText: badge,
                        highlights: highlights
                    )
                )
            }

            let yDaysSet = yearRecordedDays[year] ?? []
            let (pauses, longestGap) = computePauses(days: yDaysSet, calendar: calendar)
            let ySpine = dominantSpine(
                tx: yearTx,
                thought: yearThought,
                habit: yearHabitDays,
                task: yearTasks,
                monthSeed: year
            )
            let yTopics = topTopics(from: yearTopicCounts[year] ?? [:], limit: 6)
            let yHighlights = buildYearHighlights(
                year: year,
                months: monthVolumes,
                daysCount: yDaysSet.count,
                calendar: calendar
            )
            let yBadge = yearBadge(
                year: year,
                monthsCount: monthVolumes.count,
                currentYear: calendar.component(.year, from: now)
            )

            yearVolumes.append(
                HoloArchiveYearVolume(
                    year: year,
                    recordedDays: yDaysSet.count,
                    wordCount: yearWords,
                    transactionCount: yearTx,
                    thoughtCount: yearThought,
                    habitCheckInDays: yearHabitDays,
                    completedTaskCount: yearTasks,
                    spine: ySpine,
                    badgeText: yBadge,
                    months: monthVolumes,
                    topics: yTopics,
                    pauseCount: pauses,
                    longestGapDays: longestGap,
                    highlights: yHighlights
                )
            )
        }

        let (lifePauses, lifeLongestGap) = computePauses(days: allRecordedDays, calendar: calendar)

        return HoloArchiveSnapshot(
            firstRecordDate: allRecordedDays.min(),
            lifetimeDays: allRecordedDays.count,
            lifetimeWordCount: yearVolumes.reduce(0) { $0 + $1.wordCount },
            lifetimeTransactionCount: yearVolumes.reduce(0) { $0 + $1.transactionCount },
            lifetimeThoughtCount: yearVolumes.reduce(0) { $0 + $1.thoughtCount },
            lifetimeHabitDays: yearVolumes.reduce(0) { $0 + $1.habitCheckInDays },
            lifetimeTaskCount: yearVolumes.reduce(0) { $0 + $1.completedTaskCount },
            lifetimeTopics: topTopics(from: lifetimeTopicCounts, limit: 6),
            lifetimePauseCount: lifePauses,
            lifetimeLongestGapDays: lifeLongestGap,
            years: yearVolumes,
            updatedAt: now
        )
    }

    // MARK: - 辅助口径

    private static func dominantSpine(
        tx: Int,
        thought: Int,
        habit: Int,
        task: Int,
        monthSeed: Int
    ) -> HoloArchiveSpineStyle {
        let weighted: [(HoloArchiveSpineStyle, Double)] = [
            (.expense, Double(tx) * 0.75),
            (.thought, Double(thought) * 1.35),
            (.habit, Double(habit) * 1.25),
            (.task, Double(task) * 1.15)
        ]
        guard let top = weighted.max(by: { $0.1 < $1.1 }), top.1 > 0 else {
            return .balanced
        }
        let sorted = weighted.sorted { $0.1 > $1.1 }
        if sorted.count >= 2 && sorted[1].1 >= sorted[0].1 * 0.85 && monthSeed % 2 == 0 {
            return .balanced
        }
        return top.0
    }

    private static func monthBadge(days: Int, isThickest: Bool, spine: HoloArchiveSpineStyle) -> String {
        if isThickest { return String(localized: "全年最厚") }
        if days <= 3 { return String(localized: "刚刚起笔") }
        switch spine {
        case .expense: return String(localized: "记账为主")
        case .thought: return String(localized: "想法为主")
        case .habit: return String(localized: "习惯稳步")
        case .task: return String(localized: "清事有成")
        case .balanced: return String(localized: "多维平衡")
        }
    }

    private static func yearBadge(year: Int, monthsCount: Int, currentYear: Int) -> String {
        if monthsCount >= 12 {
            return String(localized: "12 册全齐")
        }
        if year == currentYear {
            return String(localized: "正在续写 · 已满 \(monthsCount) 册")
        }
        return String(localized: "共装订 \(monthsCount) 册")
    }

    private static func topTopics(from counts: [String: Int], limit: Int) -> [HoloArchiveTopicCount] {
        counts
            .map { HoloArchiveTopicCount(name: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name < rhs.name
            }
            .prefix(limit)
            .map { $0 }
    }

    /// 两次记录日之间空档 >= 3 天计为一次停顿（之后又有新记录，即视为一次回归）。
    private static func computePauses(days: Set<Date>, calendar: Calendar) -> (pauseCount: Int, longestGapDays: Int) {
        let sorted = days.sorted()
        guard sorted.count >= 2 else { return (0, 0) }
        var pauses = 0
        var longest = 0
        for idx in 1..<sorted.count {
            let diff = calendar.dateComponents([.day], from: sorted[idx - 1], to: sorted[idx]).day ?? 0
            let gap = max(0, diff - 1)
            if gap >= 3 {
                pauses += 1
                if gap > longest { longest = gap }
            }
        }
        return (pauses, longest)
    }

    private static func buildMonthHighlights(
        year: Int,
        month: Int,
        days: Int,
        tx: Int,
        habits: Int,
        tasks: Int,
        thoughts: [HoloArchiveRawThought],
        calendar: Calendar
    ) -> [HoloArchivePageHighlight] {
        var result: [HoloArchivePageHighlight] = []
        let fallbackDate = calendar.date(from: DateComponents(year: year, month: month, day: 15)) ?? Date()

        // 1) 当月最长一条想法（最有故事感，位置靠近顶部书签）
        let substantiveThoughts = thoughts
            .filter { !$0.excerpt.isEmpty }
            .sorted { lhs, rhs in
                if lhs.wordCount != rhs.wordCount { return lhs.wordCount > rhs.wordCount }
                return lhs.date > rhs.date
            }
        if let longest = substantiveThoughts.first {
            let dayNum = calendar.component(.day, from: longest.date)
            result.append(
                HoloArchivePageHighlight(
                    id: "\(year)-\(month)-thought",
                    date: longest.date,
                    dateLabel: String(localized: "\(month)月\(dayNum)日"),
                    tagLabel: longest.wordCount >= 120 ? String(localized: "长想法") : String(localized: "想法摘录"),
                    excerpt: longest.excerpt,
                    accent: .vermilion,
                    position: 0.14
                )
            )
        }

        // 2) 当月节奏小结（中段书签）
        var parts: [String] = []
        if tx > 0 { parts.append(String(localized: "记账 \(tx) 笔")) }
        if habits > 0 { parts.append(String(localized: "打卡 \(habits) 天")) }
        if tasks > 0 { parts.append(String(localized: "完成 \(tasks) 项待办")) }
        let rhythmText = parts.isEmpty
            ? String(localized: "这个月留下了 \(days) 天的记录痕迹。")
            : String(localized: "这个月一共记了 \(days) 天：\(parts.joined(separator: "，"))。")

        result.append(
            HoloArchivePageHighlight(
                id: "\(year)-\(month)-rhythm",
                date: fallbackDate,
                dateLabel: String(localized: "\(month)月小结"),
                tagLabel: String(localized: "当月节奏"),
                excerpt: rhythmText,
                accent: .moss,
                position: result.isEmpty ? 0.18 : 0.54
            )
        )

        // 3) 若当月有另一条不同日期的想法，补一枚暖金书签
        if substantiveThoughts.count >= 2, let second = substantiveThoughts.dropFirst().first {
            let dayNum = calendar.component(.day, from: second.date)
            result.append(
                HoloArchivePageHighlight(
                    id: "\(year)-\(month)-second",
                    date: second.date,
                    dateLabel: String(localized: "\(month)月\(dayNum)日"),
                    tagLabel: String(localized: "留痕片段"),
                    excerpt: second.excerpt,
                    accent: .gold,
                    position: 0.84
                )
            )
        }

        return result
    }

    private static func buildYearHighlights(
        year: Int,
        months: [HoloArchiveMonthVolume],
        daysCount: Int,
        calendar: Calendar
    ) -> [HoloArchivePageHighlight] {
        var list: [HoloArchivePageHighlight] = []
        let fallback = calendar.date(from: DateComponents(year: year, month: 6, day: 15)) ?? Date()

        if let thickest = months.max(by: { $0.recordedDays < $1.recordedDays }) {
            let monthDate = calendar.date(from: DateComponents(year: year, month: thickest.month, day: 15)) ?? fallback
            let extra = thickest.wordCount > 0
                ? String(localized: "，写下约 \(thickest.wordCount.formatted()) 字。")
                : "。"
            list.append(
                HoloArchivePageHighlight(
                    id: "y-\(year)-thickest",
                    date: monthDate,
                    dateLabel: String(localized: "\(String(year))年\(thickest.month)月"),
                    tagLabel: String(localized: "全年最厚 · \(thickest.recordedDays) 天"),
                    excerpt: String(localized: "这一年最密的一个月，共有 \(thickest.recordedDays) 天留下记录\(extra)"),
                    accent: .vermilion,
                    position: 0.14
                )
            )
        }

        if let bestThoughtMonth = months.max(by: { $0.wordCount < $1.wordCount }), bestThoughtMonth.wordCount > 0 {
            let quote = bestThoughtMonth.highlights.first(where: { $0.accent == .vermilion })?.excerpt
                ?? String(localized: "\(bestThoughtMonth.month) 月一共写下约 \(bestThoughtMonth.wordCount.formatted()) 字想法。")
            let monthDate = calendar.date(from: DateComponents(year: year, month: bestThoughtMonth.month, day: 15)) ?? fallback
            list.append(
                HoloArchivePageHighlight(
                    id: "y-\(year)-words",
                    date: monthDate,
                    dateLabel: String(localized: "\(String(year))年\(bestThoughtMonth.month)月"),
                    tagLabel: String(localized: "文字沉淀"),
                    excerpt: quote,
                    accent: .moss,
                    position: 0.52
                )
            )
        }

        if let firstMonth = months.first {
            let monthDate = calendar.date(from: DateComponents(year: year, month: firstMonth.month, day: 1)) ?? fallback
            list.append(
                HoloArchivePageHighlight(
                    id: "y-\(year)-start",
                    date: monthDate,
                    dateLabel: String(localized: "\(String(year))年\(firstMonth.month)月"),
                    tagLabel: String(localized: "\(String(year)) 卷起笔"),
                    excerpt: String(localized: "从 \(firstMonth.month) 月翻开这一年的第一页，全年一共叠起了 \(daysCount) 页记录。"),
                    accent: .gold,
                    position: 0.84
                )
            )
        }

        return list
    }
}
