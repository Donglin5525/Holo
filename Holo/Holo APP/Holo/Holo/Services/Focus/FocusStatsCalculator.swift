//
//  FocusStatsCalculator.swift
//  Holo
//
//  专注统计计算（纯逻辑）：周 / 月 / 年区间、走势柱、花在哪排行、一天里的时段、连续天数。
//  输入值类型快照，输出值类型结果；日期标签留给视图层按 zh_CN DateFormatter 生成。
//  版式对齐财务统计：一个衬线大数字 + 三读数、走势图、排行。
//

import Foundation

nonisolated enum FocusPeriod: String, CaseIterable, Sendable {
    case week
    case month
    case year
}

/// 走势图的一根柱：week/month 为一天，year 为一个月
nonisolated struct FocusBar: Identifiable, Equatable, Sendable {
    var id: Int
    var start: Date
    /// 该柱内的全部会话，按开始时间升序（视图层按「一块 = 一次专注」堆叠；放下为空心虚线块）
    var sessions: [FocusSessionSnapshot]
    var isFuture: Bool
    var isCurrent: Bool

    var completedSessions: [FocusSessionSnapshot] { sessions.filter(\.completed) }
    var completedCount: Int { completedSessions.count }
    var abandonedCount: Int { sessions.count - completedCount }
    var completedMinutes: Int { completedSessions.reduce(0) { $0 + $1.countedMinutes } }
}

/// 「花在哪」一行
nonisolated struct FocusSourceRow: Identifiable, Equatable, Sendable {
    var binding: FocusBinding
    var minutes: Int
    /// 占本期总专注时长的比例 0...1
    var share: Double

    var id: String { "\(binding.kind.rawValue):\(binding.id?.uuidString ?? "-")" }
}

nonisolated struct FocusStatsResult: Equatable, Sendable {
    var period: FocusPeriod
    var offset: Int
    var start: Date
    /// 区间最后一天（含）
    var endInclusive: Date
    var bars: [FocusBar]
    var totalMinutes: Int
    var completedCount: Int
    var abandonedCount: Int
    /// 区间总天数
    var totalDays: Int
    /// 已过天数（当前期为截止今日；历史期 = 总天数）
    var passedDays: Int
    /// 日均专注分钟（按已过天数）
    var averageMinutesPerDay: Int
    /// 花在哪（不受 filter 影响，永远展示完整分布，点一项才切换 filter）
    var sources: [FocusSourceRow]
    /// 一天 24 个小时各自的专注分钟
    var hourMinutes: [Int]
    var bestHour: Int?
}

nonisolated enum FocusStatsCalculator {

    // MARK: - 区间

    /// 区间起点与终点（含）。offset 0 = 当前期，-1 = 上一期；不允许未来期，offset > 0 当作 0。
    static func range(
        period: FocusPeriod,
        offset: Int,
        now: Date,
        calendar: Calendar
    ) -> (start: Date, endInclusive: Date) {
        let off = min(0, offset)
        let component: Calendar.Component
        let shifted: Date
        switch period {
        case .week:
            component = .weekOfYear
            shifted = calendar.date(byAdding: .weekOfYear, value: off, to: now) ?? now
        case .month:
            component = .month
            shifted = calendar.date(byAdding: .month, value: off, to: now) ?? now
        case .year:
            component = .year
            shifted = calendar.date(byAdding: .year, value: off, to: now) ?? now
        }
        let interval = calendar.dateInterval(of: component, for: shifted)
            ?? DateInterval(start: calendar.startOfDay(for: shifted), duration: 86_400)
        let end = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
        return (calendar.startOfDay(for: interval.start), calendar.startOfDay(for: end))
    }

    // MARK: - 统计

    /// - Parameters:
    ///   - filter: nil = 全部；`.none` 关联 = 只看未关联；其余 = 只看该对象。只影响走势与总览，不影响 sources。
    static func compute(
        sessions: [FocusSessionSnapshot],
        period: FocusPeriod,
        offset: Int,
        filter: FocusBinding? = nil,
        now: Date,
        calendar: Calendar
    ) -> FocusStatsResult {
        let (start, endInclusive) = range(period: period, offset: offset, now: now, calendar: calendar)
        let today = calendar.startOfDay(for: now)
        let endExclusive = calendar.date(byAdding: .day, value: 1, to: endInclusive) ?? endInclusive

        let inRange = sessions
            .filter { $0.startedAt >= start && $0.startedAt < endExclusive }
            .sorted { $0.startedAt < $1.startedAt }
        let filtered = inRange.filter { matches($0.binding, filter: filter) }

        let totalDays = (calendar.dateComponents([.day], from: start, to: endInclusive).day ?? 0) + 1
        let passedDays: Int
        if today < start {
            passedDays = 0
        } else if today >= endInclusive {
            passedDays = totalDays
        } else {
            passedDays = (calendar.dateComponents([.day], from: start, to: today).day ?? 0) + 1
        }

        let bars = makeBars(filtered, period: period, start: start, totalDays: totalDays, today: today, calendar: calendar)
        let completed = filtered.filter(\.completed)
        let totalMinutes = completed.reduce(0) { $0 + $1.countedMinutes }
        let average = passedDays > 0 ? Int((Double(totalMinutes) / Double(passedDays)).rounded()) : 0

        var hours = Array(repeating: 0, count: 24)
        for s in completed {
            hours[calendar.component(.hour, from: s.startedAt)] += s.countedMinutes
        }
        let hourSum = hours.reduce(0, +)
        let best: Int? = hourSum > 0 ? hours.firstIndex(of: hours.max() ?? 0) : nil

        return FocusStatsResult(
            period: period,
            offset: min(0, offset),
            start: start,
            endInclusive: endInclusive,
            bars: bars,
            totalMinutes: totalMinutes,
            completedCount: completed.count,
            abandonedCount: filtered.count - completed.count,
            totalDays: totalDays,
            passedDays: passedDays,
            averageMinutesPerDay: average,
            sources: makeSources(inRange.filter(\.completed)),
            hourMinutes: hours,
            bestHour: best
        )
    }

    // MARK: - 今日 / 连续

    static func completedCount(on day: Date, sessions: [FocusSessionSnapshot], calendar: Calendar) -> Int {
        sessions.filter { $0.completed && calendar.isDate($0.startedAt, inSameDayAs: day) }.count
    }

    /// 连续专注天数：至少完成一次算当天有专注。今天还没专注不算断（从昨天往回数）。
    static func streakDays(sessions: [FocusSessionSnapshot], now: Date, calendar: Calendar) -> Int {
        let days = Set(sessions.filter(\.completed).map { calendar.startOfDay(for: $0.startedAt) })
        var cursor = calendar.startOfDay(for: now)
        if !days.contains(cursor) {
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        var count = 0
        while days.contains(cursor) {
            count += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        return count
    }

    // MARK: - 内部

    private static func matches(_ binding: FocusBinding, filter: FocusBinding?) -> Bool {
        guard let filter else { return true }
        if filter.kind == .none { return !binding.isBound }
        return binding.isSameTarget(as: filter)
    }

    private static func makeBars(
        _ sessions: [FocusSessionSnapshot],
        period: FocusPeriod,
        start: Date,
        totalDays: Int,
        today: Date,
        calendar: Calendar
    ) -> [FocusBar] {
        switch period {
        case .week, .month:
            return (0..<totalDays).map { i in
                let day = calendar.date(byAdding: .day, value: i, to: start) ?? start
                let list = sessions.filter { calendar.isDate($0.startedAt, inSameDayAs: day) }
                return FocusBar(id: i, start: day, sessions: list, isFuture: day > today, isCurrent: day == today)
            }
        case .year:
            let thisMonth = calendar.dateInterval(of: .month, for: today)?.start
            return (0..<12).map { i in
                let monthStart = calendar.date(byAdding: .month, value: i, to: start) ?? start
                let list = sessions.filter { calendar.isDate($0.startedAt, equalTo: monthStart, toGranularity: .month) }
                return FocusBar(id: i, start: monthStart, sessions: list, isFuture: monthStart > today, isCurrent: monthStart == thisMonth)
            }
        }
    }

    private static func makeSources(_ completed: [FocusSessionSnapshot]) -> [FocusSourceRow] {
        var minutes: [String: Int] = [:]
        var rep: [String: FocusBinding] = [:]
        for s in completed {
            let key = "\(s.binding.kind.rawValue):\(s.binding.id?.uuidString ?? "-")"
            minutes[key, default: 0] += s.countedMinutes
            // 标题快照取最近一次（completed 已按时间升序，后写覆盖前写）
            rep[key] = s.binding.isBound ? s.binding : .none
        }
        let total = max(1, minutes.values.reduce(0, +))
        return minutes
            .map { FocusSourceRow(binding: rep[$0.key] ?? .none, minutes: $0.value, share: Double($0.value) / Double(total)) }
            .sorted { lhs, rhs in
                lhs.minutes != rhs.minutes ? lhs.minutes > rhs.minutes : (lhs.binding.title ?? "") < (rhs.binding.title ?? "")
            }
    }
}

// MARK: - 专注 × 习惯 洞察

/// 「有专注的日子，习惯完成率更高」的对照结果（百分比 0...100）
nonisolated struct FocusHabitContrast: Equatable, Sendable {
    var withFocusPercent: Int
    var withoutFocusPercent: Int
    var daysWithFocus: Int
    var daysWithoutFocus: Int
}

nonisolated enum FocusInsightCalculator {

    /// - Parameters:
    ///   - focusDays: 至少完成一次专注的日子（startOfDay）
    ///   - completionByDay: 当天习惯完成比例 0...1（缺失的日子按 0 算）
    ///   - window: 参与对比的日子（不含今天：今天还没过完，会拉低「没专注」组）
    ///   - minDays: 两组各自至少多少天才有说服力，不足不出结论
    ///   - minGap: 两组至少差几个百分点才展示；差距不明显或反过来时不说话（不夸大、不贬低）
    static func habitContrast(
        focusDays: Set<Date>,
        completionByDay: [Date: Double],
        window: [Date],
        minDays: Int = 5,
        minGap: Double = 0.05
    ) -> FocusHabitContrast? {
        var with: [Double] = []
        var without: [Double] = []
        for day in window {
            let rate = completionByDay[day] ?? 0
            if focusDays.contains(day) { with.append(rate) } else { without.append(rate) }
        }
        guard with.count >= minDays, without.count >= minDays else { return nil }
        let a = with.reduce(0, +) / Double(with.count)
        let b = without.reduce(0, +) / Double(without.count)
        guard a - b >= minGap else { return nil }
        return FocusHabitContrast(
            withFocusPercent: Int((a * 100).rounded()),
            withoutFocusPercent: Int((b * 100).rounded()),
            daysWithFocus: with.count,
            daysWithoutFocus: without.count
        )
    }
}
