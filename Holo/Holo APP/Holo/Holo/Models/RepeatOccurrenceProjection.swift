//
//  RepeatOccurrenceProjection.swift
//  Holo
//
//  重复任务「未来期」投影（纯函数：不读写 Core Data、不生成真实记录）。
//  重复任务是「完成一期才生成下一期」的滚动模型，未来的期数在数据里不存在，
//  日历和今天页因此看不到「下下周的例会」。这里按重复规则把未来期推算出来，只供展示。
//  - 推进规则与 RepeatRule.nextDueDate / TodoCompletionCore.makeNextOccurrence 完全一致：
//    真实会生成什么日期，这里就画什么日期。真实实现挂在托管对象上，这里以纯值复刻一份，
//    由 RepeatOccurrenceProjectionTests 逐条规则与真实实现对拍，防止两套规则漂移。
//  - 只画「今天起（含）」的期数：早于今天的期数在真实生成时会被跳过（H-026），画出来是假的。
//  - 往前最多 8 周；单任务另设期数与推进步数上限，规则异常也不会空转。
//  - 不进 snapshots、不参与任何统计口径；调用方拿到的是独立的只读值。
//

import Foundation
import CoreData

// MARK: - 重复规则纯值

/// 重复规则的纯值快照：在读取上下文内取一次，之后不再反查 Core Data。
/// 字段口径与 RepeatRule 一致（「重复 N 次」记的是含当前期在内还剩多少期）。
nonisolated struct RepeatRuleSpec: Equatable, Sendable {
    let type: RepeatType
    /// 重复间隔（天 / 周 / 月 / 年），最小 1
    let interval: Int
    /// 「自定义」选中的星期几
    let weekdays: [Weekday]
    /// 每月固定日（1–31）；0 = 未使用
    let monthDay: Int
    /// 每月「第 N 个周 X」的 N（1–5）；0 = 未使用
    let monthWeekOrdinal: Int
    /// 每月「第 N 个周 X」的星期
    let monthWeekday: Weekday?
    /// 结束条件「重复 N 次」：含当前期在内还剩多少期；0 = 不按次数结束
    let untilCount: Int
    /// 结束条件「指定日期」：结束日当天的那一期仍算在内
    let untilDate: Date?

    init(
        type: RepeatType,
        interval: Int,
        weekdays: [Weekday] = [],
        monthDay: Int = 0,
        monthWeekOrdinal: Int = 0,
        monthWeekday: Weekday? = nil,
        untilCount: Int = 0,
        untilDate: Date? = nil
    ) {
        self.type = type
        self.interval = interval
        self.weekdays = weekdays
        self.monthDay = monthDay
        self.monthWeekOrdinal = monthWeekOrdinal
        self.monthWeekday = monthWeekday
        self.untilCount = untilCount
        self.untilDate = untilDate
    }

    init(rule: RepeatRule) {
        self.init(
            type: rule.repeatType,
            interval: rule.repeatInterval,
            weekdays: rule.weekdaysArray,
            monthDay: Int(rule.monthDay),
            monthWeekOrdinal: Int(rule.monthWeekOrdinal),
            monthWeekday: rule.monthWeekdayValue,
            untilCount: Int(rule.untilCount),
            untilDate: rule.untilDate
        )
    }
}

// MARK: - 未来期

/// 按重复规则推算出的一期（虚拟实例，不是真实记录）。
/// 只读展示用：不能在它上面完成、编辑或删除——那些动作只属于真实任务。
nonisolated struct RepeatOccurrence: Identifiable, Hashable, Sendable {
    /// 所属的真实任务（当前这一期）
    let taskID: UUID
    let title: String
    let dueDate: Date
    let isAllDay: Bool
    /// 计划时段：随截止日整体平移，保持「周几的几点到几点」（与真实生成下一期同一规则）
    let plannedStart: Date?
    let plannedEnd: Date?
    let listID: UUID?
    let listName: String?
    let listColorHex: String?
    /// 外层轻标注短词（每周 / 工作日……），与真实任务行同一来源
    let repeatLabel: String
    /// 重复规则完整描述（如「每周，直到2027年1月1日」）
    let repeatDescription: String

    /// 同一条重复任务的同一期恒定不变：数据刷新重算后 SwiftUI 据此复用视图
    var id: String { "\(taskID.uuidString)#\(dueDate.timeIntervalSince1970)" }
}

// MARK: - 投影

nonisolated enum RepeatOccurrenceProjector {

    /// 往前最多投影多少天（8 周，从今天起算）
    static let horizonDays = 56
    /// 单条任务最多产出多少期
    static let maxOccurrencesPerTask = 64
    /// 单条任务最多推进多少步（含跨过今天之前的逾期期），规则异常也不会空转
    static let maxStepsPerTask = 1000

    /// 枚举一条重复任务在日期区间内的未来期（不含真实存在的当前期）。
    /// 非重复任务、已完成 / 已删除 / 已归档、没有截止时间的任务没有未来期。
    /// - Parameters:
    ///   - window: 展示区间（闭开区间，按本地自然日对齐）；nil = 只受 8 周上限约束
    ///   - now: 「今天」的基准时刻
    static func futureOccurrences(
        of task: TaskRecordSnapshot,
        window: DateInterval? = nil,
        now: Date,
        calendar: Calendar
    ) -> [RepeatOccurrence] {
        guard !task.completed, !task.deleted, !task.archived,
              let spec = task.repeatRuleSpec, let anchor = task.dueDate else { return [] }

        let todayStart = calendar.startOfDay(for: now)
        guard let horizonEnd = calendar.date(byAdding: .day, value: horizonDays, to: todayStart) else {
            return []
        }
        let upperBound = min(window?.end ?? horizonEnd, horizonEnd)
        let lowerBound = max(window.map { calendar.startOfDay(for: $0.start) } ?? todayStart, todayStart)
        guard lowerBound < upperBound else { return [] }

        var occurrences: [RepeatOccurrence] = []
        var cursor = anchor
        var remaining = spec.untilCount
        for _ in 0..<maxStepsPerTask {
            guard occurrences.count < maxOccurrencesPerTask,
                  let next = nextDueDate(after: cursor, spec: spec, remaining: remaining, calendar: calendar),
                  next > cursor else { break }
            cursor = next
            // 早于今天的期数在真实生成时会被跳过，也不消耗「重复 N 次」的次数
            guard next >= todayStart else { continue }
            if remaining > 0 { remaining -= 1 }
            guard next >= lowerBound else { continue }
            guard next < upperBound else { break }
            occurrences.append(makeOccurrence(from: task, anchor: anchor, dueDate: next, calendar: calendar))
        }
        return occurrences
    }

    /// 全部任务一次投影（往后 8 周，按截止时间升序）。日历与今天页共用这一份，
    /// 各自再按要展示的日期挑取——超出 8 周的日期本来就没有未来期。
    static func futureOccurrences(
        of snapshots: [TaskRecordSnapshot],
        now: Date,
        calendar: Calendar
    ) -> [RepeatOccurrence] {
        snapshots
            .filter { $0.repeatRuleSpec != nil }
            .flatMap { futureOccurrences(of: $0, now: now, calendar: calendar) }
            .sorted { lhs, rhs in
                if lhs.dueDate != rhs.dueDate { return lhs.dueDate < rhs.dueDate }
                return lhs.taskID.uuidString < rhs.taskID.uuidString
            }
    }

    /// 按本地自然日归组（日历逐日取用）
    static func occurrencesByDay(
        _ occurrences: [RepeatOccurrence],
        calendar: Calendar
    ) -> [Date: [RepeatOccurrence]] {
        var byDay: [Date: [RepeatOccurrence]] = [:]
        for occurrence in occurrences {
            byDay[calendar.startOfDay(for: occurrence.dueDate), default: []].append(occurrence)
        }
        return byDay
    }

    /// 按规则推进一期并核对结束条件（与 RepeatRule.nextDueDate 同一规则）。
    /// - Parameter remaining: 含当前期在内还剩多少期；只剩 1 期说明当前期就是最后一期
    static func nextDueDate(
        after date: Date,
        spec: RepeatRuleSpec,
        remaining: Int,
        calendar: Calendar
    ) -> Date? {
        if remaining == 1 { return nil }
        guard let next = nextRawDate(after: date, spec: spec, calendar: calendar) else { return nil }
        // 结束日可能带时分，按日历日比：结束日当天的那一期仍算在内
        if let untilDate = spec.untilDate,
           calendar.compare(next, to: untilDate, toGranularity: .day) == .orderedDescending {
            return nil
        }
        return next
    }

    // MARK: - 推进规则（与 RepeatRule.calculateNextRawDate 逐分支一致）

    static func nextRawDate(after date: Date, spec: RepeatRuleSpec, calendar: Calendar) -> Date? {
        let interval = max(1, spec.interval)
        switch spec.type {
        case .daily:
            return calendar.date(byAdding: .day, value: interval, to: date)

        case .weekly:
            // 每周：从当前期整体加 N 周（星期由当前期的截止日决定，不读 weekdays）
            return calendar.date(byAdding: .weekOfYear, value: interval, to: date)

        case .monthly:
            if spec.monthWeekOrdinal > 0, let weekday = spec.monthWeekday {
                return nextNthWeekdayOfMonth(after: date, ordinal: spec.monthWeekOrdinal, weekday: weekday, calendar: calendar)
            } else if spec.monthDay > 0 {
                return nextFixedDayOfMonth(after: date, day: spec.monthDay, interval: interval, calendar: calendar)
            } else {
                // 无固定日配置的旧数据：保持原「加一个月」行为
                return calendar.date(byAdding: .month, value: interval, to: date)
            }

        case .yearly:
            return calendar.date(byAdding: .year, value: interval, to: date)

        case .custom:
            return nextCustomDate(after: date, weekdays: spec.weekdays, calendar: calendar)
        }
    }

    /// 「每月第 N 个周 X」：落在下个月
    private static func nextNthWeekdayOfMonth(
        after date: Date,
        ordinal: Int,
        weekday: Weekday,
        calendar: Calendar
    ) -> Date? {
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: date) else { return nil }
        var components = calendar.dateComponents([.year, .month], from: nextMonth)
        components.weekday = weekday.rawValue
        components.weekdayOrdinal = ordinal
        guard let dayStart = calendar.date(from: components) else { return nil }
        return applyingTimeOfDay(of: date, to: dayStart, calendar: calendar)
    }

    /// 「每月 day 日」严格晚于 date 的下一次出现：当月该日尚未过则落在当月，否则顺延 interval 个月。
    /// 目标日在某月不存在时（如 31 日遇小月）钳到当月最后一天。
    private static func nextFixedDayOfMonth(
        after date: Date,
        day: Int,
        interval: Int,
        calendar: Calendar
    ) -> Date? {
        let startComponents = calendar.dateComponents([.year, .month], from: date)

        func occurrence(year: Int?, month: Int?) -> Date? {
            guard let firstOfMonth = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let daysInMonth = calendar.range(of: .day, in: .month, for: firstOfMonth)?.count,
                  let dayStart = calendar.date(from: DateComponents(year: year, month: month, day: min(day, daysInMonth))) else { return nil }
            return applyingTimeOfDay(of: date, to: dayStart, calendar: calendar)
        }

        if let sameMonth = occurrence(year: startComponents.year, month: startComponents.month), sameMonth > date {
            return sameMonth
        }
        guard let anchor = calendar.date(byAdding: .month, value: max(1, interval), to: date) else { return nil }
        let nextComponents = calendar.dateComponents([.year, .month], from: anchor)
        return occurrence(year: nextComponents.year, month: nextComponents.month)
    }

    /// 自定义：从次日起 7 天内第一个匹配的星期几
    private static func nextCustomDate(after date: Date, weekdays: [Weekday], calendar: Calendar) -> Date? {
        guard !weekdays.isEmpty else { return nil }
        for dayOffset in 1...7 {
            guard let candidate = calendar.date(byAdding: .day, value: dayOffset, to: date) else { continue }
            if weekdays.contains(where: { $0.rawValue == calendar.component(.weekday, from: candidate) }) {
                return candidate
            }
        }
        return nil
    }

    /// 把原截止时间的钟点贴到目标日上（月度两类算法按日重建日期、不带时分）
    private static func applyingTimeOfDay(of original: Date, to day: Date, calendar: Calendar) -> Date? {
        let time = calendar.dateComponents([.hour, .minute, .second], from: original)
        return calendar.date(
            bySettingHour: time.hour ?? 0,
            minute: time.minute ?? 0,
            second: time.second ?? 0,
            of: day,
            matchingPolicy: .nextTime
        )
    }

    // MARK: - 组装

    private static func makeOccurrence(
        from task: TaskRecordSnapshot,
        anchor: Date,
        dueDate: Date,
        calendar: Calendar
    ) -> RepeatOccurrence {
        var plannedStart: Date?
        var plannedEnd: Date?
        if task.hasValidPlannedRange, let start = task.plannedStart, let end = task.plannedEnd {
            let shift = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: anchor),
                to: calendar.startOfDay(for: dueDate)
            ).day ?? 0
            plannedStart = calendar.date(byAdding: .day, value: shift, to: start)
            plannedEnd = calendar.date(byAdding: .day, value: shift, to: end)
        }
        let label = task.repeatShortSummary ?? String(localized: "重复")
        return RepeatOccurrence(
            taskID: task.id,
            title: task.title,
            dueDate: dueDate,
            isAllDay: task.isAllDay,
            plannedStart: plannedStart,
            plannedEnd: plannedEnd,
            listID: task.listAvailable ? task.listID : nil,
            listName: task.listName,
            listColorHex: task.listColorHex,
            repeatLabel: label,
            repeatDescription: task.repeatDescription ?? label
        )
    }
}
