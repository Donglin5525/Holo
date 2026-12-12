//
//  HoloTodaySpendInsight.swift
//  Holo
//
//  「今天」钱区块的纯逻辑：14 天支出序列 + 确定性对比句（2026-12-06 今天页重做）。
//  - 序列用「统计口径金额」（退款笔为负，自然冲减），与记账页统计同源；
//  - 对比句只在历史样本足够时输出，数字判断由程序做，不经 AI。
//

import Foundation

nonisolated struct HoloTodaySpendEntry: Sendable, Equatable {
    let date: Date
    /// 统计口径金额（退款为负）。
    let amount: Decimal
    /// 统计口径是否算支出（退款笔也算支出侧）。
    let isExpense: Bool
}

nonisolated enum HoloTodaySpendSeries {

    /// 返回 days 个值，最旧→今天；无支出的日子补 0。
    static func buckets(
        entries: [HoloTodaySpendEntry],
        endingOn end: Date,
        days: Int,
        calendar: Calendar
    ) -> [Decimal] {
        let endDay = calendar.startOfDay(for: end)
        var totals: [Date: Decimal] = [:]
        for entry in entries where entry.isExpense {
            totals[calendar.startOfDay(for: entry.date), default: 0] += entry.amount
        }
        return (0..<days).map { offset in
            let day = calendar.date(byAdding: .day, value: offset - (days - 1), to: endDay) ?? endDay
            return totals[day] ?? 0
        }
    }
}

nonisolated enum HoloTodaySpendInsight {

    /// 至少有这么多「有支出的前几天」才敢下判断，避免小样本乱说。
    static let minimumHistoryDays = 7

    static func note(series: [Decimal]) -> String? {
        guard let today = series.last else { return nil }
        let history = series.dropLast().filter { $0 > 0 }
        guard history.count >= minimumHistoryDays else { return nil }
        if today <= 0 { return "今天还没有支出。" }
        let sorted = history.sorted()
        let median = sorted[sorted.count / 2]
        guard median > 0 else { return nil }
        let ratio = (today as NSDecimalNumber).doubleValue / (median as NSDecimalNumber).doubleValue
        if ratio < 0.5 { return "比最近两周的常态低不少。" }
        if ratio > 1.5 { return "比最近两周的常态高不少。" }
        return "和最近两周的常态差不多。"
    }
}
