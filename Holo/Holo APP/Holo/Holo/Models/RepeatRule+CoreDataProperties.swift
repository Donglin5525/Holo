//
//  RepeatRule+CoreDataProperties.swift
//  Holo
//
//  重复规则实体属性扩展
//

import Foundation
import CoreData

extension RepeatRule {

    // MARK: - 创建方法

    @nonobjc class func create(
        in context: NSManagedObjectContext,
        type: RepeatType,
        task: TodoTask? = nil
    ) -> RepeatRule {
        let rule = RepeatRule(context: context)
        rule.id = UUID()
        rule.type = type.rawValue
        rule.task = task
        rule.createdAt = Date()
        return rule
    }

    // MARK: - 计算属性

    /// 安全间隔值，最小为 1
    var repeatInterval: Int {
        get { max(1, Int(interval)) }
        set { interval = Int16(max(1, newValue)) }
    }

    /// 重复类型枚举值
    var repeatType: RepeatType {
        get { RepeatType(rawValue: type) ?? .daily }
        set { type = newValue.rawValue }
    }

    /// 解析星期数组
    var weekdaysArray: [Weekday] {
        get {
            guard let weekdaysStr = weekdays, !weekdaysStr.isEmpty else { return [] }
            return weekdaysStr.split(separator: ",").compactMap { part in
                Weekday(rawValue: Int(part) ?? 0)
            }
        }
        set {
            weekdays = newValue.map { "\($0.rawValue)" }.joined(separator: ",")
        }
    }

    /// 解析月周 weekday
    var monthWeekdayValue: Weekday? {
        get {
            guard let weekdayStr = monthWeekday, let weekday = Int(weekdayStr) else { return nil }
            return Weekday(rawValue: weekday)
        }
        set {
            monthWeekday = newValue.map { "\($0.rawValue)" }
        }
    }

    /// 结束条件类型
    var endConditionType: EndConditionType {
        if untilDate != nil {
            return .onDate
        } else if untilCount > 0 {
            return .afterCount
        } else {
            return .never
        }
    }

    // MARK: - 下一次重复日期计算

    /// 按规则推进一期（纯日期计算，不感知「今天」）
    /// - Parameter fromDate: 起始日期
    /// - Returns: 下一次重复日期，如果已达到结束条件则返回 nil
    func nextDueDate(from fromDate: Date) -> Date? {
        // 结束条件之一「重复 N 次」：untilCount 记录含当前期在内还剩多少期，
        // 每生成一期随规则递减；只剩 1 期说明当前期就是最后一期
        if untilCount == 1 { return nil }

        guard let nextDate = calculateNextRawDate(from: fromDate, calendar: Calendar.current) else { return nil }
        // 结束条件之一「指定日期」：按日历日比，结束日当天的那一期仍算在内。
        // 结束日可能带时分（日期面板的默认值保留着选规则那一刻的钟点），按秒比会把
        // 当天带钟点的那一期提前截掉——「每月 15 日 18:00，直到 6 月 15 日」会少掉 6 月 15 日这一期。
        if let untilDate, Calendar.current.compare(nextDate, to: untilDate, toGranularity: .day) == .orderedDescending {
            return nil
        }
        return nextDate
    }

    /// 完成当前期时的下一期截止时间：从原定时间按规则推进，取「今天（含）之后」的第一期。
    /// 逾期多期才完成时不再逐期补齐（2026-12-22 审计 H-026：此前落在过去，要连点 N 次才追上今天）。
    /// - Parameters:
    ///   - fromDate: 当前期的原定截止时间
    ///   - now: 完成时刻
    /// - Returns: 下一期截止时间（保留原钟点）；已达结束条件时为 nil
    func nextOccurrence(from fromDate: Date, now: Date = Date()) -> Date? {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)
        var cursor = fromDate
        // 每一步都严格晚于上一步；推不动即终止，不会空转
        while let next = nextDueDate(from: cursor), next > cursor {
            if next >= todayStart { return next }
            cursor = next
        }
        return nil
    }

    /// 与 nextOccurrence 同样的落点，但不看结束条件（指定日期 / 剩余次数），只按规则推进。
    /// 取消完成时用它核对「这条下一期是不是从那一期推进出来的」：下一期生成后规则的剩余次数已递减，
    /// 再用 nextOccurrence 重算会得到不同的结果。
    func nextOccurrenceIgnoringEndCondition(from fromDate: Date, notBefore dayStart: Date) -> Date? {
        var cursor = fromDate
        while let next = calculateNextRawDate(from: cursor, calendar: Calendar.current), next > cursor {
            if next >= dayStart { return next }
            cursor = next
        }
        return nil
    }

    /// 计算原始的下一个日期（不考虑结束条件）
    private func calculateNextRawDate(from fromDate: Date, calendar: Calendar) -> Date? {
        switch repeatType {
        case .daily:
            return calendar.date(byAdding: .day, value: repeatInterval, to: fromDate)

        case .weekly:
            return calendar.date(byAdding: .weekOfYear, value: repeatInterval, to: fromDate)

        case .monthly:
            // 检查是否使用"第N个周X"模式
            if monthWeekOrdinal > 0, let weekday = monthWeekdayValue {
                return nextNthWeekdayOfMonth(from: fromDate, ordinal: Int(monthWeekOrdinal), weekday: weekday, calendar: calendar)
            } else if monthDay > 0 {
                // 固定日期模式：真正落在所选「每月 N 日」上
                // （2026-10-04 修复：此前忽略 monthDay 直接 fromDate+1 个月，
                //  选「每月15日」实际生成「每月4日」）
                return nextFixedDayOfMonth(from: fromDate, day: Int(monthDay), calendar: calendar)
            } else {
                // 无固定日配置的旧数据：保持原「加一个月」行为
                return calendar.date(byAdding: .month, value: repeatInterval, to: fromDate)
            }

        case .yearly:
            return calendar.date(byAdding: .year, value: repeatInterval, to: fromDate)

        case .custom:
            return nextCustomDate(from: fromDate, calendar: calendar)
        }
    }

    /// 计算"每月第N个周X"的下一个日期
    private func nextNthWeekdayOfMonth(from fromDate: Date, ordinal: Int, weekday: Weekday, calendar: Calendar) -> Date? {
        // 获取下个月
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: fromDate) else { return nil }

        // 找到下个月的第N个周X
        return nthWeekdayOfMonth(for: nextMonth, ordinal: ordinal, weekday: weekday, timeOfDay: fromDate, calendar: calendar)
    }

    /// 「每月 day 日」严格晚于 fromDate 的下一次出现。
    /// 当月该日尚未过且存在则落在当月；否则顺延 repeatInterval 个月。
    /// 目标日在某月不存在时（如 31 日遇小月）钳到当月最后一天。
    private func nextFixedDayOfMonth(from fromDate: Date, day: Int, calendar: Calendar) -> Date? {
        let step = max(1, Int(repeatInterval))
        let startComponents = calendar.dateComponents([.year, .month], from: fromDate)

        func occurrence(year: Int?, month: Int?) -> Date? {
            guard let firstOfMonth = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let daysInMonth = calendar.range(of: .day, in: .month, for: firstOfMonth)?.count,
                  let dayStart = calendar.date(from: DateComponents(year: year, month: month, day: min(day, daysInMonth))) else { return nil }
            return applyingTimeOfDay(of: fromDate, to: dayStart, calendar: calendar)
        }

        if let sameMonth = occurrence(year: startComponents.year, month: startComponents.month), sameMonth > fromDate {
            return sameMonth
        }
        // 顺延 step 个月（12 月跨年归位交给 date(from:) 的组件语义）
        guard let anchor = calendar.date(byAdding: .month, value: step, to: fromDate) else { return nil }
        let nextComponents = calendar.dateComponents([.year, .month], from: anchor)
        return occurrence(year: nextComponents.year, month: nextComponents.month)
    }

    /// 找到指定月份的第N个周X
    private func nthWeekdayOfMonth(
        for month: Date,
        ordinal: Int,
        weekday: Weekday,
        timeOfDay: Date,
        calendar: Calendar
    ) -> Date? {
        var components = calendar.dateComponents([.year, .month], from: month)
        components.weekday = weekday.rawValue
        components.weekdayOrdinal = ordinal

        guard let dayStart = calendar.date(from: components) else { return nil }
        return applyingTimeOfDay(of: timeOfDay, to: dayStart, calendar: calendar)
    }

    /// 把原截止时间的钟点贴到目标日上。
    /// 月度两类算法都按「日」重建日期、不带时分，不贴回会让「每月 15 日 18:00」的下一期变成 00:00
    /// （2026-12-22 审计 H-052：凌晨即判逾期、提醒提前到前一天）。
    private func applyingTimeOfDay(of original: Date, to day: Date, calendar: Calendar) -> Date? {
        let time = calendar.dateComponents([.hour, .minute, .second], from: original)
        return calendar.date(
            bySettingHour: time.hour ?? 0,
            minute: time.minute ?? 0,
            second: time.second ?? 0,
            of: day,
            matchingPolicy: .nextTime
        )
    }

    /// 计算自定义重复的下一个日期
    private func nextCustomDate(from fromDate: Date, calendar: Calendar) -> Date? {
        let weekdays = weekdaysArray
        guard !weekdays.isEmpty else { return nil }

        // 从第二天开始查找下一个匹配的星期
        for dayOffset in 1...7 {
            guard let candidateDate = calendar.date(byAdding: .day, value: dayOffset, to: fromDate) else { continue }
            let candidateWeekday = calendar.component(.weekday, from: candidateDate)
            if weekdays.contains(where: { $0.rawValue == candidateWeekday }) {
                return candidateDate
            }
        }

        return nil
    }

    // MARK: - 显示描述

    /// 显示描述文本
    var displayDescription: String {
        let baseDescription: String
        let iv = repeatInterval

        switch repeatType {
        case .daily:
            baseDescription = iv == 1 ? String(localized: "每天") : String(localized: "每隔 \(iv) 天")

        case .weekly:
            let weekdays = weekdaysArray
            if weekdays.isEmpty {
                baseDescription = String(localized: "每周")
            } else if isWeekdays {
                baseDescription = String(localized: "工作日")
            } else {
                let weekdayNames = weekdays.sorted(by: { $0.rawValue < $1.rawValue })
                    .map { $0.displayTitle }
                    .joined(separator: "、")
                baseDescription = String(localized: "每周\(weekdayNames)")
            }

        case .monthly:
            if monthWeekOrdinal > 0, let weekday = monthWeekdayValue {
                let ordinalNames = ["", String(localized: "第一"), String(localized: "第二"), String(localized: "第三"), String(localized: "第四"), String(localized: "第五")]
                let ordinalName = monthWeekOrdinal < ordinalNames.count ? ordinalNames[Int(monthWeekOrdinal)] : String(localized: "第\(monthWeekOrdinal)")
                let prefix = iv == 1 ? String(localized: "每月") : String(localized: "每隔 \(iv) 个月")
                baseDescription = String(localized: "\(prefix)\(ordinalName)个\(weekday.displayTitle)")
            } else if monthDay > 0 {
                let prefix = iv == 1 ? String(localized: "每月") : String(localized: "每隔 \(iv) 个月")
                baseDescription = String(localized: "\(prefix)\(monthDay)日")
            } else {
                baseDescription = iv == 1 ? String(localized: "每月") : String(localized: "每隔 \(iv) 个月")
            }

        case .yearly:
            baseDescription = iv == 1 ? String(localized: "每年") : String(localized: "每隔 \(iv) 年")

        case .custom:
            let weekdays = weekdaysArray
            if weekdays.isEmpty {
                baseDescription = String(localized: "自定义")
            } else if isWeekdays {
                baseDescription = String(localized: "工作日")
            } else {
                let weekdayNames = weekdays.sorted(by: { $0.rawValue < $1.rawValue })
                    .map { $0.displayTitle }
                    .joined(separator: "、")
                baseDescription = String(localized: "每周\(weekdayNames)")
            }
        }

        // 添加结束条件描述
        if let untilDate = untilDate {
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
            return String(localized: "\(baseDescription)，直到\(formatter.string(from: untilDate))")
        } else if untilCount > 0 {
            return String(localized: "\(baseDescription)，重复\(untilCount)次")
        }

        return baseDescription
    }

    /// 外层轻标注短词（严格收敛为 2–4 字，防止外层行拥挤或换行）
    var shortSignalLabel: String {
        let iv = repeatInterval
        switch repeatType {
        case .daily:
            return iv == 1 ? String(localized: "每天") : String(localized: "每\(iv)天")
        case .weekly:
            if isWeekdays { return String(localized: "工作日") }
            if iv == 2 { return String(localized: "每两周") }
            return iv == 1 ? String(localized: "每周") : String(localized: "每\(iv)周")
        case .monthly:
            return iv == 1 ? String(localized: "每月") : String(localized: "每\(iv)月")
        case .yearly:
            return iv == 1 ? String(localized: "每年") : String(localized: "每\(iv)年")
        case .custom:
            if isWeekdays { return String(localized: "工作日") }
            return String(localized: "重复")
        }
    }

    /// 判断是否是工作日重复
    private var isWeekdays: Bool {
        let weekdays = weekdaysArray
        let workdays: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
        return Set(weekdays) == workdays
    }
}
