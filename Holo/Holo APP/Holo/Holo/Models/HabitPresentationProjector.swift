//
//  HabitPresentationProjector.swift
//  Holo
//
//  批量只读投影：把已去重的记录一次性聚合为行快照 / 单日快照。
//  数据获取固定批量执行（1 次全量记录字典查询），不随习惯数、格子数、
//  连续天数线性增加 fetch；纯界面 body 重算不触发任何 fetch。
//
//  连续口径：打卡型与 repository.calculateStreakInfo 完全同源（含部分冻结
//  折算，2026-10-06 84aacb01e 口径）；数值型为本轮新增只读投影（方案 §9.4），
//  不修改旧对外 streak 语义。
//

import Foundation

// MARK: - 轻量记录值

/// 投影用的记录值快照（不持有 NSManagedObject）
/// - date: 归属时刻。进投影底座（buildData）后已按该习惯的结算时间平移到日界坐标，
///   所有按天切桶、排序、「今天」判定都用它；
/// - recordedAt: 真实记录时刻（展示「几点记的」用，不参与归属）。
struct HabitRecordFact: Equatable {
    let id: UUID
    let habitId: UUID
    let date: Date
    let isCompleted: Bool
    let value: Double?
    let isRetroactive: Bool
    let recordedAt: Date

    init(id: UUID, habitId: UUID, date: Date, isCompleted: Bool, value: Double?,
         isRetroactive: Bool, recordedAt: Date? = nil) {
        self.id = id
        self.habitId = habitId
        self.date = date
        self.isCompleted = isCompleted
        self.value = value
        self.isRetroactive = isRetroactive
        self.recordedAt = recordedAt ?? date
    }

    var finiteValue: Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    /// 按结算时间平移到日界坐标的副本（补签/整日坐标记录不平移，见 HabitDayAttribution）
    func attributed(dayEndMinutes: Int, calendar: Calendar) -> HabitRecordFact {
        guard dayEndMinutes != 0 else { return self }
        let moment = HabitDayAttribution.attributedMoment(
            recordDate: date, isRetroactive: isRetroactive, dayEndMinutes: dayEndMinutes, calendar: calendar
        )
        guard moment != date else { return self }
        return HabitRecordFact(id: id, habitId: habitId, date: moment, isCompleted: isCompleted,
                               value: value, isRetroactive: isRetroactive, recordedAt: recordedAt)
    }
}

// MARK: - 投影数据底座

/// 一次批量取数后的内存聚合结果，跨页共享。
struct HabitProjectionData {
    /// habitId -> 记录值（按日期升序；date 已平移为归属时刻）
    let recordsByHabit: [UUID: [HabitRecordFact]]
    /// habitId -> 有完成打卡的不同日集合（打卡型连续与周期判定用）
    let completedDaysByHabit: [UUID: Set<Date>]
    /// habitId -> 逐日数值聚合（计数 SUM / 测量 LATEST，复用既有聚合真源；含真实 0）
    let dailyNumericByHabit: [UUID: [HabitDailyNumericValue]]
    /// habitId -> 暂停窗口（解码一次，判定复用）
    let pauseWindowsByHabit: [UUID: [HabitPauseWindow]]
    /// habitId -> 每日结算时间（分钟；缺省 0 = 自然日）
    let dayEndMinutesByHabit: [UUID: Int]
    let now: Date
    let calendar: Calendar

    init(recordsByHabit: [UUID: [HabitRecordFact]],
         completedDaysByHabit: [UUID: Set<Date>],
         dailyNumericByHabit: [UUID: [HabitDailyNumericValue]],
         pauseWindowsByHabit: [UUID: [HabitPauseWindow]],
         dayEndMinutesByHabit: [UUID: Int] = [:],
         now: Date,
         calendar: Calendar) {
        self.recordsByHabit = recordsByHabit
        self.completedDaysByHabit = completedDaysByHabit
        self.dailyNumericByHabit = dailyNumericByHabit
        self.pauseWindowsByHabit = pauseWindowsByHabit
        self.dayEndMinutesByHabit = dayEndMinutesByHabit
        self.now = now
        self.calendar = calendar
    }

    /// 指定日的 startOfDay
    func dayStart(_ date: Date) -> Date { calendar.startOfDay(for: date) }

    /// 自然日的今天 0 点（跨习惯的日历排布用；单习惯判定请用 today(for:)）
    var today: Date { dayStart(now) }

    func dayEndMinutes(for habitId: UUID) -> Int { dayEndMinutesByHabit[habitId] ?? 0 }

    /// 「此刻」在该习惯日界坐标里的位置
    func now(for habitId: UUID) -> Date {
        HabitDayAttribution.attributedMoment(now, dayEndMinutes: dayEndMinutes(for: habitId))
    }

    /// 该习惯此刻所处的「今天」：结算时间前仍是前一天
    func today(for habitId: UUID) -> Date { dayStart(now(for: habitId)) }

    /// 该习惯的创建日（习惯口径）
    func creationDay(_ habit: Habit) -> Date {
        dayStart(HabitDayAttribution.attributedMoment(habit.createdAt, dayEndMinutes: dayEndMinutes(for: habit.id)))
    }

    /// 某习惯某天是否冻结（语义与 Habit.isDayPaused 一致：开放窗口延伸至今天）
    func isDayPaused(_ windows: [HabitPauseWindow], on day: Date) -> Bool {
        let target = dayStart(day)
        let todayStart = today
        return windows.contains { window in
            let start = dayStart(window.startDate)
            guard target >= start else { return false }
            guard let end = window.endDate else { return target <= todayStart }
            return target <= dayStart(end)
        }
    }

    /// 该习惯某天的有效记录（按给定日界）
    func records(_ facts: [HabitRecordFact], on day: Date) -> [HabitRecordFact] {
        let start = dayStart(day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        return facts.filter { $0.date >= start && $0.date < end }
    }

    /// 增量更新单个习惯的记录投影（打卡/加减数值时只重算本习惯，避免全库扫描数千条历史记录）。
    func updatingHabit(_ habitId: UUID, records: [HabitRecordFact], now: Date) -> HabitProjectionData {
        let dayEndMinutes = dayEndMinutesByHabit[habitId] ?? 0
        var habitFacts: [HabitRecordFact] = []
        habitFacts.reserveCapacity(records.count)
        for raw in records where raw.date <= now {
            habitFacts.append(raw.attributed(dayEndMinutes: dayEndMinutes, calendar: calendar))
        }
        habitFacts.sort { $0.date < $1.date }

        var days: Set<Date> = []
        for fact in habitFacts where fact.isCompleted {
            days.insert(calendar.startOfDay(for: fact.date))
        }

        let numericFacts = habitFacts.filter { $0.value != nil }
        let numericDaily = HabitNumericAggregator.aggregateDaily(
            samples: numericFacts.map { HabitNumericSample(date: $0.date, value: $0.value) },
            isCountType: true,
            calendar: calendar
        )

        var nextRecords = recordsByHabit
        nextRecords[habitId] = habitFacts
        var nextCompleted = completedDaysByHabit
        nextCompleted[habitId] = days
        var nextNumeric = dailyNumericByHabit
        nextNumeric[habitId] = numericDaily

        return HabitProjectionData(
            recordsByHabit: nextRecords,
            completedDaysByHabit: nextCompleted,
            dailyNumericByHabit: nextNumeric,
            pauseWindowsByHabit: pauseWindowsByHabit,
            dayEndMinutesByHabit: dayEndMinutesByHabit,
            now: now,
            calendar: calendar
        )
    }
}

// MARK: - 投影器

enum HabitPresentationProjector {

    /// 从原始记录构建投影数据底座（一次调用、内存聚合）。
    /// 记录按各习惯的结算时间平移到日界坐标；未提供结算时间的习惯按自然日。
    static func buildData(
        records: [HabitRecordFact],
        pauseWindowsByHabit: [UUID: [HabitPauseWindow]],
        dayEndMinutesByHabit: [UUID: Int] = [:],
        now: Date,
        calendar: Calendar = .current
    ) -> HabitProjectionData {
        var grouped: [UUID: [HabitRecordFact]] = [:]
        for raw in records where raw.date <= now {
            let fact = raw.attributed(dayEndMinutes: dayEndMinutesByHabit[raw.habitId] ?? 0, calendar: calendar)
            grouped[fact.habitId, default: []].append(fact)
        }
        for key in grouped.keys {
            grouped[key]?.sort { $0.date < $1.date }
        }

        var completedDays: [UUID: Set<Date>] = [:]
        var dailyNumeric: [UUID: [HabitDailyNumericValue]] = [:]
        for (habitId, facts) in grouped {
            var days: Set<Date> = []
            for fact in facts where fact.isCompleted {
                days.insert(calendar.startOfDay(for: fact.date))
            }
            completedDays[habitId] = days

            // 数值日聚合复用既有聚合真源（保留真实 0，过滤 nil/NaN/无穷）
            let numericFacts = facts.filter { $0.value != nil }
            dailyNumeric[habitId] = HabitNumericAggregator.aggregateDaily(
                samples: numericFacts.map { HabitNumericSample(date: $0.date, value: $0.value) },
                isCountType: true,
                calendar: calendar
            )
        }

        return HabitProjectionData(
            recordsByHabit: grouped,
            completedDaysByHabit: completedDays,
            dailyNumericByHabit: dailyNumeric,
            pauseWindowsByHabit: pauseWindowsByHabit,
            dayEndMinutesByHabit: dayEndMinutesByHabit,
            now: now,
            calendar: calendar
        )
    }

    /// 滚动七天（今天-6 … 今天，升序）。截至今天，不含未来。
    static func rollingSevenDays(_ data: HabitProjectionData, today: Date? = nil) -> [Date] {
        let anchor = today ?? data.today
        return (0..<7).compactMap { data.calendar.date(byAdding: .day, value: $0 - 6, to: anchor) }
    }

    /// 当月逐日（1 号 … 月末，升序）。含月末前的未来日子（isFuture 由渲染层退后），
    /// 月初累加视角的缝线窗口（2026-10-07 东林定稿：今天 10.7 就是 31 格走到第 7 格）。
    static func currentMonthDays(_ data: HabitProjectionData, today: Date? = nil) -> [Date] {
        let calendar = data.calendar
        let anchor = today ?? data.today
        guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: anchor)),
              let nextMonthStart = calendar.date(byAdding: .month, value: 1, to: monthStart) else { return [] }
        var days: [Date] = []
        var day = monthStart
        while day < nextMonthStart {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }

    // MARK: 行快照

    static func rowSnapshot(
        habit: Habit,
        lifecycle: HabitLifecycle,
        data: HabitProjectionData
    ) -> HabitRowSnapshot {
        let facts = data.recordsByHabit[habit.id] ?? []
        let windows = data.pauseWindowsByHabit[habit.id] ?? []
        let habitToday = data.today(for: habit.id)

        let isCheckIn = habit.isCheckInType
        let kind: HabitRowKind = isCheckIn ? .checkIn : (habit.isCountType(on: habitToday) ? .count : .measure)

        // 今日状态
        let todayFacts = data.records(facts, on: habitToday)
        let isCheckInDone = isCheckIn && todayFacts.contains { $0.isCompleted }
        let isRecorded: Bool
        if isCheckIn {
            isRecorded = isCheckInDone
        } else {
            isRecorded = todayFacts.contains { $0.finiteValue != nil }
        }

        // 目标与周期
        let target = targetSummary(for: habit)
        let isTargetMet = isTargetMet(habit: habit, target: target, isBadHabit: habit.isBadHabit, data: data)
        let numericToday = habit.isNumericType ? dailyAggregate(habit: habit, facts: todayFacts, data: data) : nil
        let periodInfo = periodProgressText(for: habit, target: target, facts: facts, data: data)

        // 坏习惯超限（当日聚合 > 控制上限；与日快照 isOverLimit 同口径）
        var isOverLimit = false
        if habit.isBadHabit, let limit = target?.value, let value = numericToday {
            isOverLimit = value > limit
        }

        let today = HabitTodayProgress(
            isCheckInDone: isCheckInDone,
            isRecorded: isRecorded,
            isTargetMet: isTargetMet,
            todayValue: numericToday,
            periodValueText: periodInfo.text,
            periodRangeText: periodInfo.rangeText,
            isOverLimit: isOverLimit
        )

        // 连续积累
        let streak = streakLabel(for: habit, data: data)

        // 当月缝线痕迹：记录/补录/暂停/创建前空位/未来空位，今天带指针
        let creationDay = data.creationDay(habit)
        let trail = currentMonthDays(data, today: habitToday).map { day -> HabitTrailDay in
            let dayFacts = data.records(facts, on: day)
            let recorded: Bool
            if isCheckIn {
                recorded = dayFacts.contains { $0.isCompleted }
            } else {
                recorded = dayFacts.contains { $0.finiteValue != nil }
            }
            let dayStart = data.dayStart(day)
            return HabitTrailDay(
                day: day,
                isRecorded: recorded,
                isRetroactive: dayFacts.contains { $0.isRetroactive },
                isPaused: data.isDayPaused(windows, on: day),
                isToday: dayStart == habitToday,
                isBeforeCreation: dayStart < creationDay,
                isFuture: dayStart > habitToday
            )
        }

        // 暂停说明
        let pauseText: String? = {
            guard lifecycle == .paused else { return nil }
            if let until = habit.pausedUntil {
                let text = Self.dateText(until, data: data)
                return String(localized: "暂停至 \(text)")
            }
            return String(localized: "无限期暂停")
        }()

        return HabitRowSnapshot(
            id: habit.id,
            name: habit.name,
            habitDescription: habit.habitDescription,
            icon: habit.icon,
            isCustomIcon: habit.isCustomIcon,
            colorHex: habit.color,
            kind: kind,
            frequency: habit.habitFrequency,
            isBadHabit: habit.isBadHabit,
            lifecycle: lifecycle,
            pauseSummaryText: pauseText,
            target: target,
            today: today,
            streak: streak,
            trail: trail,
            allowsTodayRecord: lifecycle == .active,
            folderID: habit.folderID,
            prefersQuantityInput: habit.prefersQuantityInput?.boolValue ?? false,
            unit: habit.unit ?? (kind == .count ? String(localized: "次") : ""),
            isSoloReminder: habit.habitReminderMode == .solo,
            soloReminderTimeText: habit.habitReminderMode == .solo
                ? String(format: "%02d:%02d", habit.reminderTime.hour, habit.reminderTime.minute)
                : nil
        )
    }

    // MARK: 目标摘要

    static func targetSummary(for habit: Habit) -> HabitTargetSummary? {
        if habit.isCheckInType {
            guard let count = habit.targetCountValue else { return nil }
            return HabitTargetSummary(count: max(count, 1), value: nil, unit: nil, isControlTarget: habit.isBadHabit)
        }
        // 数值型：targetValue 优先，历史数值习惯 targetCount 兜底兼容（方案 §9.2）
        let value = habit.targetValueDouble ?? habit.targetCountValue.map(Double.init)
        guard let value else { return nil }
        return HabitTargetSummary(
            count: nil,
            value: value,
            unit: habit.unit,
            isControlTarget: habit.isBadHabit
        )
    }

    // MARK: 周期进展文本

    /// 返回（进展文本, 周期范围文本）。daily 用「今天 x」；weekly/monthly 用「本周/本月 x」。
    private static func periodProgressText(
        for habit: Habit,
        target: HabitTargetSummary?,
        facts: [HabitRecordFact],
        data: HabitProjectionData
    ) -> (text: String?, rangeText: String?) {
        let calendar = data.calendar
        let unit = habit.unitText
        let habitNow = data.now(for: habit.id)

        switch habit.habitFrequency {
        case .daily:
            if habit.isCheckInType { return (nil, nil) }
            let todayFacts = data.records(facts, on: data.today(for: habit.id))
            let value = dailyAggregate(habit: habit, facts: todayFacts, data: data)
            guard let value else { return (nil, nil) }
            let valueText = formatValue(value)
            if !habit.isCountType(on: data.today(for: habit.id)) {
                return (String(localized: "最新 \(valueText) \(unit)"), nil)
            }
            if let target {
                let targetText = formatValue(target.value ?? 0)
                return (String(localized: "今天 \(valueText) / \(targetText) \(unit)"), nil)
            }
            return (String(localized: "今天 \(valueText) \(unit)"), nil)

        case .weekly:
            guard let interval = calendar.dateInterval(of: .weekOfYear, for: habitNow) else { return (nil, nil) }
            return periodText(habit: habit, target: target, facts: facts,
                              in: interval, unitName: String(localized: "本周"), data: data)

        case .monthly:
            guard let interval = calendar.dateInterval(of: .month, for: habitNow) else { return (nil, nil) }
            return periodText(habit: habit, target: target, facts: facts,
                              in: interval, unitName: String(localized: "本月"), data: data)
        }
    }

    private static func periodText(
        habit: Habit,
        target: HabitTargetSummary?,
        facts: [HabitRecordFact],
        in interval: DateInterval,
        unitName: String,
        data: HabitProjectionData
    ) -> (text: String?, rangeText: String?) {
        let periodFacts = facts.filter { $0.date >= interval.start && $0.date < interval.end }
        let rangeText = periodRangeText(interval, data: data)

        if habit.isCheckInType {
            let days = distinctDays(periodFacts.filter(\.isCompleted), data: data).count
            if let target, let count = target.count {
                return (String(localized: "\(unitName) \(days) / \(count) 次"), rangeText)
            }
            return (String(localized: "\(unitName)已记录 \(days) 天"), rangeText)
        }

        let value = periodNumericValue(habit: habit, facts: periodFacts, data: data)
        guard let value else { return (nil, rangeText) }
        let unit = habit.unitText
        let valueText = formatValue(value)
        if let target, let targetValue = target.value, habit.isCountType(on: data.today(for: habit.id)) {
            let targetText = formatValue(targetValue)
            return (String(localized: "\(unitName) \(valueText) / \(targetText) \(unit)"), rangeText)
        }
        return (String(localized: "\(unitName) \(valueText) \(unit)"), rangeText)
    }

    private static func periodRangeText(_ interval: DateInterval, data: HabitProjectionData) -> String? {
        let endDay = data.calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.end
        return "\(shortDateText(interval.start, data: data)) – \(shortDateText(endDay, data: data))"
    }

    // MARK: 达标判定（当前周期）

    /// 当前周期是否达标。坏习惯恒 false（表现由控制/超标表达，不叫达标）。
    static func isTargetMet(
        habit: Habit,
        target: HabitTargetSummary?,
        isBadHabit: Bool,
        data: HabitProjectionData
    ) -> Bool {
        guard !isBadHabit, let target else { return false }
        let calendar = data.calendar
        let habitNow = data.now(for: habit.id)

        switch habit.habitFrequency {
        case .daily:
            let habitToday = data.today(for: habit.id)
            if habit.isCheckInType {
                let facts = data.recordsByHabit[habit.id] ?? []
                return data.records(facts, on: habitToday).contains { $0.isCompleted }
            }
            guard let targetValue = target.value else { return false }
            let daily = data.dailyNumericByHabit[habit.id] ?? []
            let todayValue = daily.last { $0.date == habitToday }?.value
            if !habit.isCountType(on: habitToday) { return false } // 测量参考目标不做自动达标
            return (todayValue ?? 0) >= targetValue

        case .weekly:
            guard let interval = calendar.dateInterval(of: .weekOfYear, for: habitNow) else { return false }
            return periodTargetMet(habit: habit, target: target, in: interval, data: data)

        case .monthly:
            guard let interval = calendar.dateInterval(of: .month, for: habitNow) else { return false }
            return periodTargetMet(habit: habit, target: target, in: interval, data: data)
        }
    }

    private static func periodTargetMet(
        habit: Habit,
        target: HabitTargetSummary,
        in interval: DateInterval,
        data: HabitProjectionData
    ) -> Bool {
        let facts = (data.recordsByHabit[habit.id] ?? []).filter { $0.date >= interval.start && $0.date < interval.end }
        if habit.isCheckInType {
            guard let count = target.count else { return false }
            return distinctDays(facts.filter(\.isCompleted), data: data).count >= count
        }
        guard let targetValue = target.value, habit.isCountType(on: data.today(for: habit.id)) else { return false }
        let value = periodNumericValue(habit: habit, facts: facts, data: data) ?? 0
        return value >= targetValue
    }

    // MARK: 连续积累

    /// 打卡型 / 数值型统一入口。数值坏习惯不出连续（方案 §9.4：避免伪造）。
    static func streakLabel(for habit: Habit, data: HabitProjectionData) -> HabitStreakLabel? {
        if habit.isBadHabit {
            if habit.isCheckInType {
                // 坏习惯打卡：沿用既有「连续控制住」口径
                let days = checkInControlStreak(habit: habit, data: data)
                return HabitStreakLabel(value: days, unitName: String(localized: "天"),
                                        kindName: String(localized: "连续控制"))
            }
            return nil
        }

        if habit.isCheckInType {
            return checkInStreakLabel(habit: habit, data: data)
        }
        return numericStreakLabel(habit: habit, data: data)
    }

    /// 打卡型连续（与 repository.calculateStreakInfo 同口径）
    static func checkInStreakLabel(habit: Habit, data: HabitProjectionData,
                                   todayCompleted: Bool? = nil) -> HabitStreakLabel {
        let frequency = habit.habitFrequency
        let target = max(habit.targetCountValue ?? 1, 1)
        let completedDays = data.completedDaysByHabit[habit.id] ?? []
        let windows = data.pauseWindowsByHabit[habit.id] ?? []
        let creationDay = data.creationDay(habit)
        let habitToday = data.today(for: habit.id)
        let habitNow = data.now(for: habit.id)
        // 有目标→连续达标；无目标→连续记录（方案 §9.4）
        let dailyKindName = habit.targetCountValue == nil
            ? String(localized: "连续记录")
            : String(localized: "连续达标")

        switch frequency {
        case .daily:
            let days = dailyCompletionStreak(
                completedDays: completedDays, isBadHabit: false,
                windows: windows, creationDay: creationDay, today: habitToday,
                data: data, todayCompleted: todayCompleted)
            return HabitStreakLabel(value: days, unitName: String(localized: "天"),
                                    kindName: dailyKindName)

        case .weekly:
            let weeks = periodicCompletionStreak(
                habit: habit, target: target, completedDays: completedDays,
                windows: windows, creationDay: creationDay, now: habitNow,
                component: .weekOfYear, partialFrozenProrates: true, data: data)
            return HabitStreakLabel(value: weeks, unitName: String(localized: "周"),
                                    kindName: String(localized: "连续达标"))

        case .monthly:
            let months = periodicCompletionStreak(
                habit: habit, target: target, completedDays: completedDays,
                windows: windows, creationDay: creationDay, now: habitNow,
                component: .month, partialFrozenProrates: true, data: data)
            return HabitStreakLabel(value: months, unitName: String(localized: "月"),
                                    kindName: String(localized: "连续达标"))
        }
    }

    /// 坏习惯打卡「连续控制住」：与 repository.calculateStreak 坏习惯分支同口径
    static func checkInControlStreak(habit: Habit, data: HabitProjectionData,
                                     todayCompleted: Bool? = nil) -> Int {
        let completedDays = data.completedDaysByHabit[habit.id] ?? []
        return dailyCompletionStreak(
            completedDays: completedDays, isBadHabit: true,
            windows: data.pauseWindowsByHabit[habit.id] ?? [],
            creationDay: data.creationDay(habit), today: data.today(for: habit.id),
            data: data, todayCompleted: todayCompleted)
    }

    /// daily 逐日倒查（好习惯 = 连续完成天数；坏习惯 = 连续无记录控制天数）
    /// - today: 该习惯口径的今天（结算时间前仍是前一天）
    private static func dailyCompletionStreak(
        completedDays: Set<Date>,
        isBadHabit: Bool,
        windows: [HabitPauseWindow],
        creationDay: Date,
        today: Date,
        data: HabitProjectionData,
        todayCompleted: Bool? = nil
    ) -> Int {
        let calendar = data.calendar
        var checkDate = today
        // 旧仓库以今日最新记录决定倒查起点；成就快照显式传入，其他展示保持原口径。
        let todayHasCompletion = todayCompleted ?? completedDays.contains(today)

        if isBadHabit {
            if todayHasCompletion {
                guard let yesterday = calendar.date(byAdding: .day, value: -1, to: checkDate) else { return 0 }
                checkDate = yesterday
            }
        } else if !todayHasCompletion {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: checkDate) else { return 0 }
            checkDate = yesterday
        }

        var streak = 0
        let maxLookback = 3650
        for _ in 0..<maxLookback {
            let day = checkDate
            guard day >= creationDay else { break }

            let hasCompletion = completedDays.contains(day)
            if isBadHabit {
                if hasCompletion { break }
                if data.isDayPaused(windows, on: day) {
                    // 冻结日：不算克制、不计数，继续向前
                } else {
                    streak += 1
                }
            } else {
                if hasCompletion {
                    streak += 1
                } else if data.isDayPaused(windows, on: day) {
                    // 冻结日：不算断、不计数，继续向前
                } else {
                    break
                }
            }

            guard let previous = calendar.date(byAdding: .day, value: -1, to: checkDate) else { break }
            checkDate = previous
        }
        return streak
    }

    /// 周/月打卡连续（与 repository.calculatePeriodicStreak 同口径，含部分冻结折算）
    /// - now: 该习惯日界坐标里的「此刻」（决定当前周期）
    private static func periodicCompletionStreak(
        habit: Habit,
        target: Int,
        completedDays: Set<Date>,
        windows: [HabitPauseWindow],
        creationDay: Date,
        now: Date,
        component: Calendar.Component,
        partialFrozenProrates: Bool,
        data: HabitProjectionData
    ) -> Int {
        let calendar = data.calendar
        guard let currentStart = periodStart(for: now, component: component, calendar: calendar) else { return 0 }

        let currentDays = completedDaysIn(completedDays, from: currentStart, component: component, calendar: calendar)
        var checkStart: Date
        if currentDays >= target {
            checkStart = currentStart
        } else {
            guard let prev = previousPeriod(currentStart, component: component, calendar: calendar) else { return 0 }
            checkStart = prev
        }

        var streak = 0
        let maxLookback = component == .weekOfYear ? 520 : 120

        for _ in 0..<maxLookback {
            guard let periodEnd = nextPeriod(checkStart, component: component, calendar: calendar) else { break }
            guard periodEnd > creationDay else { break }

            if isPeriodFullyPaused(windows, from: checkStart, to: periodEnd, data: data) {
                checkStart = previousPeriod(checkStart, component: component, calendar: calendar) ?? checkStart
                continue
            }

            let effectiveTarget: Int
            if partialFrozenProrates {
                let frozenDays = pausedDayCount(windows, from: checkStart, to: periodEnd, data: data)
                if frozenDays > 0 {
                    let periodDays = component == .weekOfYear ? HabitFrequency.weekly.periodDays
                        : calendar.dateComponents([.day], from: checkStart, to: periodEnd).day ?? 0
                    if periodDays > 0 {
                        effectiveTarget = max(1, Int((Double(target) * Double(periodDays - frozenDays) / Double(periodDays)).rounded(.up)))
                    } else {
                        effectiveTarget = target
                    }
                } else {
                    effectiveTarget = target
                }
            } else {
                effectiveTarget = target
            }

            let count = completedDaysIn(completedDays, from: checkStart, component: component, calendar: calendar)
            guard count >= effectiveTarget else { break }

            streak += 1
            guard let prev = previousPeriod(checkStart, component: component, calendar: calendar) else { break }
            checkStart = prev
        }
        return streak
    }

    /// 数值型连续（新只读投影，方案 §9.4）
    /// - daily：连续有有效数值的不同日（真实 0 有效；冻结空日跳过不断）
    /// - weekly/monthly 有目标计数：按周期 SUM 达标 →「连续达标 N 周/月」
    /// - weekly/monthly 无目标 / 测量：周期至少一次有效记录 →「连续记录 N 周/月」
    /// - 当前未达成周期不立即截断（从上一完整周期起算）；完整冻结周期跳过；
    ///   部分冻结周期不折算数值目标（满额判定）。
    static func numericStreakLabel(habit: Habit, data: HabitProjectionData) -> HabitStreakLabel? {
        let daily = data.dailyNumericByHabit[habit.id] ?? []
        let windows = data.pauseWindowsByHabit[habit.id] ?? []
        let creationDay = data.creationDay(habit)
        let habitToday = data.today(for: habit.id)
        let habitNow = data.now(for: habit.id)
        let calendar = data.calendar
        let target = targetSummary(for: habit)

        switch habit.habitFrequency {
        case .daily:
            var recordedDays: Set<Date> = []
            for entry in daily where entry.value.isFinite {
                recordedDays.insert(entry.date)
            }
            var checkDate = habitToday
            if !recordedDays.contains(habitToday) {
                guard let yesterday = calendar.date(byAdding: .day, value: -1, to: checkDate) else { return nil }
                checkDate = yesterday
            }
            var streak = 0
            for _ in 0..<3650 {
                guard checkDate >= creationDay else { break }
                if recordedDays.contains(checkDate) {
                    streak += 1
                } else if data.isDayPaused(windows, on: checkDate) {
                    // 冻结空日：跳过且不断
                } else {
                    break
                }
                guard let prev = calendar.date(byAdding: .day, value: -1, to: checkDate) else { break }
                checkDate = prev
            }
            return HabitStreakLabel(value: streak, unitName: String(localized: "天"),
                                    kindName: String(localized: "连续记录"))

        case .weekly, .monthly:
            let component: Calendar.Component = habit.habitFrequency == .weekly ? .weekOfYear : .month
            guard let currentStart = periodStart(for: habitNow, component: component, calendar: calendar) else { return nil }

            let hasTargetValue = target?.value
            let kindName: String
            if !habit.isCountType(on: habitToday) || hasTargetValue == nil {
                kindName = String(localized: "连续记录")
            } else {
                kindName = String(localized: "连续达标")
            }
            let targetValue = hasTargetValue

            var checkStart = currentStart
            var currentSatisfied = false
            if let tv = targetValue, habit.isCountType(on: habitToday) {
                currentSatisfied = numericPeriodSatisfied(daily: daily, habit: habit, from: checkStart,
                                                          component: component, target: tv, data: data)
            } else {
                currentSatisfied = numericPeriodHasRecord(daily: daily, from: checkStart, component: component, data: data)
            }
            if !currentSatisfied {
                guard let prev = previousPeriod(checkStart, component: component, calendar: calendar) else { return nil }
                checkStart = prev
            }

            var streak = 0
            let maxLookback = component == .weekOfYear ? 520 : 120
            for _ in 0..<maxLookback {
                guard let periodEnd = nextPeriod(checkStart, component: component, calendar: calendar) else { break }
                guard periodEnd > creationDay else { break }
                if isPeriodFullyPaused(windows, from: checkStart, to: periodEnd, data: data) {
                    checkStart = previousPeriod(checkStart, component: component, calendar: calendar) ?? checkStart
                    continue
                }
                let satisfied: Bool
                if let tv = targetValue, habit.isCountType(on: data.dayStart(periodEnd.addingTimeInterval(-1))) {
                    // 部分冻结不折算数值目标：满额判定
                    satisfied = numericPeriodSatisfied(daily: daily, habit: habit, from: checkStart,
                                                       component: component, target: tv, data: data)
                } else {
                    satisfied = numericPeriodHasRecord(daily: daily, from: checkStart, component: component, data: data)
                }
                guard satisfied else { break }
                streak += 1
                guard let prev = previousPeriod(checkStart, component: component, calendar: calendar) else { break }
                checkStart = prev
            }

            let unitName = habit.habitFrequency == .weekly ? String(localized: "周") : String(localized: "月")
            return HabitStreakLabel(value: streak, unitName: unitName, kindName: kindName)
        }
    }

    /// 数值周期是否达标（周期内日值 SUM >= target）
    private static func numericPeriodSatisfied(
        daily: [HabitDailyNumericValue],
        habit: Habit,
        from periodStart: Date,
        component: Calendar.Component,
        target: Double,
        data: HabitProjectionData
    ) -> Bool {
        guard let periodEnd = nextPeriod(periodStart, component: component, calendar: data.calendar) else { return false }
        let sum = daily
            .filter { $0.date >= periodStart && $0.date < periodEnd && habit.isCountType(on: $0.date) }
            .reduce(0.0) { $0 + $1.value }
        return sum >= target
    }

    /// 数值周期是否至少一次有效记录
    private static func numericPeriodHasRecord(
        daily: [HabitDailyNumericValue],
        from periodStart: Date,
        component: Calendar.Component,
        data: HabitProjectionData
    ) -> Bool {
        guard let periodEnd = nextPeriod(periodStart, component: component, calendar: data.calendar) else { return false }
        return daily.contains { $0.date >= periodStart && $0.date < periodEnd && $0.value.isFinite }
    }

    // MARK: - 单日快照

    static func daySnapshot(
        habit: Habit,
        day: Date,
        data: HabitProjectionData
    ) -> HabitDaySnapshot {
        let facts = data.recordsByHabit[habit.id] ?? []
        let dayFacts = data.records(facts, on: day)
        let windows = data.pauseWindowsByHabit[habit.id] ?? []
        let dayStart = data.dayStart(day)

        let isCheckInDone = habit.isCheckInType && dayFacts.contains { $0.isCompleted }
        let isRecorded: Bool
        if habit.isCheckInType {
            isRecorded = isCheckInDone
        } else {
            isRecorded = dayFacts.contains { $0.finiteValue != nil }
        }

        var numericValue: Double?
        if habit.isNumericType {
            numericValue = dailyAggregate(habit: habit, facts: dayFacts, data: data)
        }

        var isOverLimit = false
        if habit.isBadHabit, let target = targetSummary(for: habit), let limit = target.value,
           let value = numericValue {
            isOverLimit = value > limit
        }

        return HabitDaySnapshot(
            habitId: habit.id,
            day: dayStart,
            isRecorded: isRecorded,
            isCheckInDone: isCheckInDone,
            isPausedDay: data.isDayPaused(windows, on: day),
            isBeforeCreation: dayStart < data.creationDay(habit),
            isFuture: dayStart > data.today(for: habit.id),
            hasRetroactive: dayFacts.contains { $0.isRetroactive },
            isOverLimit: isOverLimit,
            numericValue: numericValue,
            recordCount: dayFacts.count,
            allowedRetroactiveMode: nil
        )
    }

    // MARK: - 补录资格（方案 §10.1）

    /// 判定某天对某习惯的补录模式。返回 nil 表示不可补（原因见 daySnapshot 状态字段组合）。
    static func retroactiveMode(
        habit: Habit,
        day: Date,
        data: HabitProjectionData,
        lookbackDays: Int = HabitRetroactivePolicy.lookbackDays
    ) -> HabitRetroactiveMode? {
        guard !habit.isBadHabit else { return nil }
        guard habit.isCheckInType || habit.isNumericType else { return nil }
        let dayStart = data.dayStart(day)
        let habitToday = data.today(for: habit.id)
        guard dayStart < habitToday else { return nil }            // 今天/未来不可补
        guard dayStart >= data.creationDay(habit) else { return nil } // 创建前不可补

        let facts = data.recordsByHabit[habit.id] ?? []
        let dayFacts = data.records(facts, on: day)
        if habit.isCheckInType {
            // 已完成日幂等，不需要补
            if dayFacts.contains(where: \.isCompleted) { return nil }
        } else {
            // 数值型补记允许追加（多次有效记录），窗口外历史走 fullHistory
        }

        guard let earliest = data.calendar.date(byAdding: .day, value: -(lookbackDays - 1), to: habitToday) else { return nil }
        if dayStart >= earliest {
            // 补签窗口内：打卡漏签日或数值无记录日
            if habit.isNumericType {
                let hasRecord = dayFacts.contains { $0.finiteValue != nil }
                return hasRecord ? .backfill : .sign
            }
            return .sign
        }
        return .backfill
    }

    // MARK: - 工具

    private static func distinctDays(_ facts: [HabitRecordFact], data: HabitProjectionData) -> Set<Date> {
        Set(facts.map { data.dayStart($0.date) })
    }

    private static func completedDaysIn(
        _ completedDays: Set<Date>,
        from periodStart: Date,
        component: Calendar.Component,
        calendar: Calendar
    ) -> Int {
        guard let periodEnd = nextPeriod(periodStart, component: component, calendar: calendar) else { return 0 }
        return completedDays.filter { $0 >= periodStart && $0 < periodEnd }.count
    }

    private static func pausedDayCount(
        _ windows: [HabitPauseWindow],
        from periodStart: Date,
        to periodEnd: Date,
        data: HabitProjectionData
    ) -> Int {
        var count = 0
        var day = data.dayStart(periodStart)
        let lastDay = data.dayStart(data.calendar.date(byAdding: .day, value: -1, to: periodEnd) ?? periodStart)
        while day <= lastDay {
            if data.isDayPaused(windows, on: day) { count += 1 }
            guard let next = data.calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return count
    }

    private static func isPeriodFullyPaused(
        _ windows: [HabitPauseWindow],
        from periodStart: Date,
        to periodEnd: Date,
        data: HabitProjectionData
    ) -> Bool {
        var day = data.dayStart(periodStart)
        let end = data.dayStart(periodEnd)
        while day < end {
            if !data.isDayPaused(windows, on: day) { return false }
            guard let next = data.calendar.date(byAdding: .day, value: 1, to: day) else { return false }
            day = next
        }
        return true
    }

    static func periodStart(for date: Date, component: Calendar.Component, calendar: Calendar) -> Date? {
        if component == .weekOfYear {
            return calendar.dateInterval(of: .weekOfYear, for: date)?.start
        }
        if component == .month {
            return calendar.date(from: calendar.dateComponents([.year, .month], from: date))
        }
        return calendar.startOfDay(for: date)
    }

    private static func nextPeriod(_ start: Date, component: Calendar.Component, calendar: Calendar) -> Date? {
        if component == .weekOfYear {
            return calendar.dateInterval(of: .weekOfYear, for: start)?.end
        }
        return calendar.date(byAdding: component, value: 1, to: start)
    }

    private static func previousPeriod(_ start: Date, component: Calendar.Component, calendar: Calendar) -> Date? {
        if component == .weekOfYear {
            return calendar.dateInterval(of: .weekOfYear, for: start.addingTimeInterval(-1))?.start
        }
        return calendar.date(byAdding: component, value: -1, to: start)
    }

    /// 当日数值聚合值（计数 SUM / 测量 LATEST，复用既有聚合器口径）
    static func dailyAggregate(habit: Habit, facts: [HabitRecordFact], data: HabitProjectionData) -> Double? {
        guard let first = facts.first else { return nil }
        if habit.isCountType(on: data.dayStart(first.date)) {
            let values = facts.compactMap(\.finiteValue)
            return values.isEmpty ? nil : values.reduce(0, +)
        }
        return facts.lazy.filter { $0.finiteValue != nil }
            .max { ($0.date, $0.recordedAt) < ($1.date, $1.recordedAt) }?.finiteValue
    }

    /// 周期内数值（计数 SUM / 测量 LATEST-of-day 再取周期内最后一天）
    static func periodNumericValue(habit: Habit, facts: [HabitRecordFact], data: HabitProjectionData) -> Double? {
        let daily = HabitNumericAggregator.aggregateDaily(
            samples: facts.map { HabitNumericSample(date: $0.date, value: $0.value, recordedAt: $0.recordedAt) },
            calendar: data.calendar, isCountOnDay: habit.isCountType(on:)
        )
        if habit.isCountType(on: data.today(for: habit.id)) {
            let cumulative = daily.filter { habit.isCountType(on: $0.date) }
            return cumulative.isEmpty ? nil : cumulative.reduce(0.0) { $0 + $1.value }
        }
        return daily.last?.value
    }

    static func formatValue(_ value: Double) -> String {
        if value.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }

    static func dateText(_ date: Date, data: HabitProjectionData) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.calendar = data.calendar
        formatter.setLocalizedDateFormatFromTemplate("Md")
        return formatter.string(from: date)
    }

    static func shortDateText(_ date: Date, data: HabitProjectionData) -> String {
        dateText(date, data: data)
    }
}
