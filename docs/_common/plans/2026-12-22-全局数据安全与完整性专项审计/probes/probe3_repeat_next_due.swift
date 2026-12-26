// probe3_repeat_next_due.swift —— 独立复现重复任务「下一期」的三个日期结论
// 运行：swift probe3_repeat_next_due.swift
// 逻辑抄自：
//   Holo/Holo APP/Holo/Holo/Models/TodoCompletionCore.swift:62-104   completeRepeating（fromDate = task.dueDate）
//   Holo/Holo APP/Holo/Holo/Models/RepeatRule+CoreDataProperties.swift:81-91  nextDueDate
//   同文件 :99-106（daily）, :126-137（monthly fixed day → nextFixedDayOfMonth）, :140-150（DateComponents 无 hour）
//   同文件 :152-170（nextFixedDayOfMonth）
// 未抄：与日期无关的字段复制、Core Data 保存。Calendar 固定公历 + Asia/Shanghai。

import Foundation

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
let df = DateFormatter(); df.calendar = cal; df.timeZone = cal.timeZone; df.dateFormat = "yyyy-MM-dd HH:mm"

enum RepeatType { case daily, weekly, monthly, yearly }

struct RepeatRule {
    var repeatType: RepeatType
    var repeatInterval = 1
    var monthDay: Int = 0        // 0 = 旧数据「无固定日」
    var monthWeekOrdinal = 0
    var untilDate: Date? = nil

    /// RepeatRule+CoreDataProperties.swift:81-91
    func nextDueDate(from fromDate: Date) -> Date? {
        let calendar = Calendar.current
        if let untilDate {
            let nextDate = calculateNextRawDate(from: fromDate, calendar: calendar)
            if let next = nextDate, next > untilDate { return nil }
            return nextDate
        }
        return calculateNextRawDate(from: fromDate, calendar: calendar)
    }

    /// 同文件 :99-124
    private func calculateNextRawDate(from fromDate: Date, calendar: Calendar) -> Date? {
        switch repeatType {
        case .daily: return calendar.date(byAdding: .day, value: repeatInterval, to: fromDate)
        case .weekly: return calendar.date(byAdding: .weekOfYear, value: repeatInterval, to: fromDate)
        case .monthly:
            if monthWeekOrdinal > 0 { return nil }   // nth-weekday 分支与本探针无关，略
            else if monthDay > 0 { return nextFixedDayOfMonth(from: fromDate, day: Int(monthDay), calendar: calendar) }
            else { return calendar.date(byAdding: .month, value: repeatInterval, to: fromDate) }
        case .yearly: return calendar.date(byAdding: .year, value: repeatInterval, to: fromDate)
        }
    }

    /// 同文件 :152-170（源码返回的是 calendar.date(from: DateComponents(year:month:day:)) —— 不带时分）
    private func nextFixedDayOfMonth(from fromDate: Date, day: Int, calendar: Calendar) -> Date? {
        let step = max(1, repeatInterval)
        let startComponents = calendar.dateComponents([.year, .month], from: fromDate)
        func occurrence(year: Int?, month: Int?) -> Date? {
            guard let firstOfMonth = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let daysInMonth = calendar.range(of: .day, in: .month, for: firstOfMonth)?.count else { return nil }
            return calendar.date(from: DateComponents(year: year, month: month, day: min(day, daysInMonth)))
        }
        if let sameMonth = occurrence(year: startComponents.year, month: startComponents.month), sameMonth > fromDate { return sameMonth }
        guard let anchor = calendar.date(byAdding: .month, value: step, to: fromDate) else { return nil }
        let nextComponents = calendar.dateComponents([.year, .month], from: anchor)
        return occurrence(year: nextComponents.year, month: nextComponents.month)
    }
}

func d(_ y: Int, _ m: Int, _ dd: Int, _ h: Int = 18, _ mi: Int = 0) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: dd, hour: h, minute: mi))!
}

// ── 1. M05-Q3：逾期很久才完成，下一期仍落在过去 ──
let today = d(2026, 6, 15, 9)
let overdueDue = d(2026, 6, 5, 9)                       // 「每天」任务，截止日已是 10 天前
var rule = RepeatRule(repeatType: .daily)
var due = overdueDue; var taps = 0; var nextDates: [String] = []
while taps < 12 {
    guard let n = rule.nextDueDate(from: due) else { break }   // TodoCompletionCore.swift:69-70
    nextDates.append(df.string(from: n)); due = n; taps += 1
    if n >= cal.startOfDay(for: today) { break }
}
print("1. 「每天」任务截止 2026-06-05，今天 06-15 才完成：")
print("   依次生成的下一期：\(nextDates.joined(separator: " , "))")
print("   要连点 \(taps) 次才追到今天之后（复现 M05-Q3）")

// ── 2. M05-Q7：每月 15 日 18:00 的任务，下一期时间变成 00:00 ──
rule = RepeatRule(repeatType: .monthly); rule.monthDay = 15
let n1 = rule.nextDueDate(from: d(2026, 5, 15, 18, 0))!
let n2 = rule.nextDueDate(from: n1)!
print("\n2. 「每月 15 日 18:00」：")
print("   第 1 期 2026-05-15 18:00 → 下一期 \(df.string(from: n1)) → 再下一期 \(df.string(from: n2))（钟点丢失，复现 M05-Q7）")

// ── 3. 对照：每天/每年用 byAdding，钟点保留 ──
print("\n3. 对照「每周」「每年」：\(df.string(from: RepeatRule(repeatType: .weekly).nextDueDate(from: d(2026, 5, 15, 18, 0))!)) / \(df.string(from: RepeatRule(repeatType: .yearly).nextDueDate(from: d(2026, 5, 15, 18, 0))!))（钟点保留）")
