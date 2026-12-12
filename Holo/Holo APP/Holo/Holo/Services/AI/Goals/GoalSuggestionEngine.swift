//
//  GoalSuggestionEngine.swift
//  Holo
//
//  从已有数据里长出目标（首批 S5 / S6 + 第二批补齐累计类习惯）：用户已经在记的东西，Holo 问一句「要不要定个目标？」
//  - 测量类习惯（体重等）：近 60 天至少 8 条有值记录、跨度 ≥21 天，且还不是任何目标的进度数据 → 习惯单项页
//  - 累计类习惯（阅读、跑步距离等）：近 30 天有值打卡至少 15 天，且还不是任何目标的进度数据 → 习惯单项页
//  - 储蓄：最近 2 个完整月结余都为正，且没有进行中的储蓄目标 → 每周回顾末尾
//  克制：只出现在用户自己打开的页面；「不用了」永不再问；全 App 每 7 天最多出现 2 条不同的建议。
//

import CoreData
import Foundation

enum GoalCumulativePeriod: String, CaseIterable, Identifiable, Equatable {
    case weekly
    case monthly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .weekly: return String(localized: "每周")
        case .monthly: return String(localized: "每月")
        }
    }

    var titlePrefix: String {
        switch self {
        case .weekly: return String(localized: "本周")
        case .monthly: return String(localized: "本月")
        }
    }

    var approxDays: Double {
        switch self {
        case .weekly: return 7
        case .monthly: return 30
        }
    }

    func bounds(containing now: Date, calendar: Calendar = .current) -> (start: Date, deadline: Date)? {
        switch self {
        case .weekly:
            guard let interval = calendar.dateInterval(of: .weekOfYear, for: now),
                  let end = calendar.date(byAdding: .day, value: -1, to: interval.end) else { return nil }
            return (interval.start, end)
        case .monthly:
            guard let interval = calendar.dateInterval(of: .month, for: now),
                  let end = calendar.date(byAdding: .day, value: -1, to: interval.end) else { return nil }
            return (interval.start, end)
        }
    }
}

struct GoalHabitSuggestion: Equatable {
    enum Kind: Equatable {
        case measure(firstValue: Double, latestValue: Double, weeks: Int, slopePerDay: Double?)
        case cumulative(activeDaysIn30Days: Int, totalIn30Days: Double)
    }

    let habitID: UUID
    let habitName: String
    let unit: String?
    let kind: Kind

    init(habitID: UUID, habitName: String, unit: String?, kind: Kind) {
        self.habitID = habitID
        self.habitName = habitName
        self.unit = unit
        self.kind = kind
    }

    init(habitID: UUID, habitName: String, unit: String?, firstValue: Double, latestValue: Double, weeks: Int, slopePerDay: Double?) {
        self.init(
            habitID: habitID, habitName: habitName, unit: unit,
            kind: .measure(firstValue: firstValue, latestValue: latestValue, weeks: weeks, slopePerDay: slopePerDay)
        )
    }

    var isMeasure: Bool {
        if case .measure = kind { return true }
        return false
    }

    var firstValue: Double {
        if case .measure(let first, _, _, _) = kind { return first }
        return 0
    }

    var latestValue: Double {
        if case .measure(_, let latest, _, _) = kind { return latest }
        return 0
    }

    var weeks: Int {
        if case .measure(_, _, let weeks, _) = kind { return weeks }
        return 0
    }

    /// 最近 28 天的每日斜率（仅测量类，可能为 nil：拿不准）
    var slopePerDay: Double? {
        if case .measure(_, _, _, let slope) = kind { return slope }
        return nil
    }

    var isDecreasing: Bool { latestValue < firstValue }
}

struct GoalSavingSuggestion: Equatable {
    let monthlyAverage: Double
}

@MainActor
enum GoalSuggestionEngine {

    static let minRecords = 8
    static let minSpanDays = 21
    static let lookbackDays = 60
    static let cumulativeMinActiveDays = 15
    static let cumulativeLookbackDays = 30
    static let weeklyCap = 2
    private static let dismissedKey = "holo.goal.suggestion.dismissed"
    private static let shownKey = "holo.goal.suggestion.shown"
    private static let day: TimeInterval = 86_400

    // MARK: - 测量类 & 累计类习惯

    static func habitSuggestion(for habit: Habit, now: Date = Date(), calendar: Calendar = .current,
                                defaults: UserDefaults = .standard) -> GoalHabitSuggestion? {
        guard habit.isNumericType, !habit.isBadHabit, !habit.isArchived, habit.deletedAt == nil,
              GoalHabitSourceLink.goals(usingHabit: habit.id).isEmpty,
              let context = habit.managedObjectContext else { return nil }
        let key = habitKey(habit.id)
        guard !isDismissed(key, defaults: defaults) else { return nil }

        let unit = HoloQuantityUnit.label(habit.unit) ?? HoloQuantityUnit.label(habit.unitText)
        if habit.isMeasureType {
            let request = HabitRecord.fetchRequest()
            request.predicate = NSPredicate(format: "habitId == %@ AND value != nil AND deletedAt == nil AND date >= %@ AND date <= %@",
                                            habit.id as CVarArg, now.addingTimeInterval(-Double(lookbackDays) * day) as NSDate, now as NSDate)
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            let points = ((try? context.fetch(request)) ?? []).compactMap { record in
                record.valueDouble.map { GoalPacePoint(date: record.date, value: $0) }
            }
            guard let first = points.first, let last = points.last,
                  shouldSuggestMeasure(recordCount: points.count, spanDays: last.date.timeIntervalSince(first.date) / day) else { return nil }
            guard canShow(key, now: now, defaults: defaults) else { return nil }
            let recent = points.filter { $0.date >= now.addingTimeInterval(-Double(GoalPaceJudge.measureWindowDays) * day) }
            return GoalHabitSuggestion(
                habitID: habit.id, habitName: habit.name, unit: unit,
                kind: .measure(
                    firstValue: first.value, latestValue: last.value,
                    weeks: max(3, Int((last.date.timeIntervalSince(first.date) / day / 7).rounded())),
                    slopePerDay: recent.count >= GoalPaceJudge.measureMinPoints ? GoalPaceJudge.regressionSlopePerDay(recent) : nil
                )
            )
        } else if habit.isCountType {
            let request = HabitRecord.fetchRequest()
            request.predicate = NSPredicate(format: "habitId == %@ AND value != nil AND deletedAt == nil AND date >= %@ AND date <= %@",
                                            habit.id as CVarArg, now.addingTimeInterval(-Double(cumulativeLookbackDays) * day) as NSDate, now as NSDate)
            let records = ((try? context.fetch(request)) ?? []).compactMap { record -> (Date, Double)? in
                guard let value = record.valueDouble, value > 0 else { return nil }
                return (record.date, value)
            }
            let activeDays = Set(records.map { calendar.startOfDay(for: $0.0) }).count
            let total = records.reduce(0.0) { $0 + $1.1 }
            guard total > 0, shouldSuggestCumulative(activeDays: activeDays) else { return nil }
            guard canShow(key, now: now, defaults: defaults) else { return nil }
            return GoalHabitSuggestion(
                habitID: habit.id, habitName: habit.name, unit: unit,
                kind: .cumulative(activeDaysIn30Days: activeDays, totalIn30Days: total)
            )
        }
        return nil
    }

    /// 纯判定（可单测）
    static func shouldSuggestMeasure(recordCount: Int, spanDays: Double) -> Bool {
        recordCount >= minRecords && spanDays >= Double(minSpanDays)
    }

    static func shouldSuggestCumulative(activeDays: Int) -> Bool {
        activeDays >= cumulativeMinActiveDays
    }

    /// 测量类目标值三档：近一点 / 中间 / 远一点（约 4% / 7% / 11%），取整到 1
    static func targetOptions(latest: Double, decreasing: Bool) -> [Double] {
        [0.04, 0.07, 0.11].map { ratio in
            let raw = decreasing ? latest * (1 - ratio) : latest * (1 + ratio)
            return raw.rounded()
        }
        .reduce(into: [Double]()) { result, value in if !result.contains(value) && value != latest.rounded() { result.append(value) } }
    }

    /// 累计类目标值三档：按最近 30 天实际速度（×1.0 / ×1.15 / ×1.35）推算到每周或每月并取整
    static func cumulativeTargetOptions(totalIn30Days: Double, period: GoalCumulativePeriod) -> [Double] {
        guard totalIn30Days > 0 else { return [] }
        let base = totalIn30Days * (period.approxDays / Double(cumulativeLookbackDays))
        return [1.0, 1.15, 1.35].map { ratio in
            roundNiceCumulative(base * ratio)
        }
        .reduce(into: [Double]()) { result, value in
            if value > 0 && !result.contains(value) { result.append(value) }
        }
    }

    private static func roundNiceCumulative(_ value: Double) -> Double {
        let step: Double
        if value >= 500 { step = 50 }
        else if value >= 100 { step = 10 }
        else if value >= 20 { step = 5 }
        else { step = 1 }
        return max(step, (value / step).rounded() * step)
    }

    /// 照最近速度到某个值大约哪天（方向不对 / 没有斜率时 nil）
    static func eta(to target: Double, latest: Double, slopePerDay: Double?, now: Date = Date()) -> Date? {
        guard let slopePerDay, slopePerDay != 0, (target - latest) / slopePerDay > 0 else { return nil }
        return now.addingTimeInterval((target - latest) / slopePerDay * day)
    }

    // MARK: - 储蓄（每周回顾）

    static func savingSuggestion(now: Date = Date(), finance: FinanceRepository? = nil,
                                 calendar: Calendar = .current, defaults: UserDefaults = .standard) -> GoalSavingSuggestion? {
        let finance = finance ?? .shared
        let key = "saving"
        guard !isDismissed(key, defaults: defaults) else { return nil }
        GoalRepository.shared.loadIfNeeded()
        let hasSavingGoal = GoalRepository.shared.goals.contains { goal in
            guard goal.deletedAt == nil, goal.goalStatus == .active, let context = goal.managedObjectContext else { return false }
            return GoalPlanResolver.resultConfiguration(goal: goal, in: context).source?.sourceType == .ledger
        }
        guard !hasSavingGoal, let thisMonth = calendar.dateInterval(of: .month, for: now)?.start,
              let lastMonth = calendar.date(byAdding: .month, value: -1, to: thisMonth),
              let twoMonthsAgo = calendar.date(byAdding: .month, value: -2, to: thisMonth) else { return nil }
        let balance: (Date) -> Double = { NSDecimalNumber(decimal: finance.getCumulativeBalance(before: $0)).doubleValue }
        let older = balance(lastMonth) - balance(twoMonthsAgo)
        let recent = balance(thisMonth) - balance(lastMonth)
        guard older > 0, recent > 0, canShow(key, now: now, defaults: defaults) else { return nil }
        return GoalSavingSuggestion(monthlyAverage: (older + recent) / 2)
    }

    // MARK: - 克制

    static func dismiss(_ key: String, defaults: UserDefaults = .standard) {
        var keys = Set(defaults.stringArray(forKey: dismissedKey) ?? [])
        keys.insert(key)
        defaults.set(Array(keys), forKey: dismissedKey)
    }

    static func habitKey(_ habitID: UUID) -> String { "habit:" + habitID.uuidString }

    private static func isDismissed(_ key: String, defaults: UserDefaults) -> Bool {
        (defaults.stringArray(forKey: dismissedKey) ?? []).contains(key)
    }

    /// 每 7 天最多 2 条不同建议；已经在这 7 天内出现过的同一条可以继续出现（同一页面反复打开不算新的一条）
    static func canShow(_ key: String, now: Date, defaults: UserDefaults) -> Bool {
        let cutoff = now.addingTimeInterval(-7 * day)
        var shown = (defaults.dictionary(forKey: shownKey) as? [String: Date] ?? [:]).filter { $0.value > cutoff }
        if shown[key] != nil { return true }
        guard shown.count < weeklyCap else { return false }
        shown[key] = now
        defaults.set(shown, forKey: shownKey)
        return true
    }
}
