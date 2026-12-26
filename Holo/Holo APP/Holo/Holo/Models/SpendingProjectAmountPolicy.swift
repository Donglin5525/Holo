//
//  SpendingProjectAmountPolicy.swift
//  Holo
//
//  周期项目金额口径与每期入账金额的唯一真相源。
//

import Foundation

nonisolated enum SpendingProjectFrequency: String, CaseIterable, Sendable {
    case weekly
    case monthly
    case quarterly
    case yearly

    var title: String {
        switch self {
        case .weekly: return String(localized: "每周")
        case .monthly: return String(localized: "每月")
        case .quarterly: return String(localized: "每季")
        case .yearly: return String(localized: "每年")
        }
    }

    var shortUnitTitle: String {
        switch self {
        case .weekly: return String(localized: "周")
        case .monthly: return String(localized: "月")
        case .quarterly: return String(localized: "季")
        case .yearly: return String(localized: "年")
        }
    }

    /// 折合月均金额的换算倍率（周按 52/12 ≈ 4.3333，季按 1/3，年按 1/12）
    func monthlyAmount(from perOccurrence: Decimal) -> Decimal {
        switch self {
        case .weekly:
            return perOccurrence * Decimal(52) / Decimal(12)
        case .monthly:
            return perOccurrence
        case .quarterly:
            return perOccurrence / Decimal(3)
        case .yearly:
            return perOccurrence / Decimal(12)
        }
    }

    /// 按当前周期向后推进 1 期
    func advancing(_ date: Date, by periods: Int = 1, calendar: Calendar = .current) -> Date? {
        occurrenceDate(anchor: date, index: periods, calendar: calendar)
    }

    /// 以 `anchor` 为基准、第 `index` 期（从 0 起）的日期。每一期都从锚点一次算出：
    /// 月 / 季 / 年 = 锚点年月 + index 个周期月，「日」取锚点日、短板月落到当月最后一天；周 = 锚点 + 7 × index 天。
    ///
    /// 要排出一串期次时必须用它，不能拿上一期的结果再 `advancing`：链式相加会在第一个小月
    /// 丢掉锚点日（1/31 → 2/28 → 3/28 → 4/28 …，此后永远回不到月底；年频 2/29 同理）。
    func occurrenceDate(anchor: Date, index: Int, calendar: Calendar = .current) -> Date? {
        switch self {
        case .weekly:
            return calendar.date(byAdding: .day, value: 7 * index, to: anchor)
        case .monthly:
            return calendar.date(byAdding: .month, value: index, to: anchor)
        case .quarterly:
            return calendar.date(byAdding: .month, value: 3 * index, to: anchor)
        case .yearly:
            return calendar.date(byAdding: .year, value: index, to: anchor)
        }
    }

    /// 不早于 `date` 的第一期序号（`date` 不晚于锚点时为 0）。
    /// 先按锚点到 `date` 已走过的整期数估一个起点（最多差一两期），再顺着期次向后找；
    /// 期次日期随序号单调递增，超出可表示范围时为 nil，循环必然结束。
    func firstIndex(onOrAfter date: Date, anchor: Date, calendar: Calendar = .current) -> Int {
        let elapsed: Int
        switch self {
        case .weekly:
            elapsed = max(0, calendar.dateComponents([.day], from: anchor, to: date).day ?? 0) / 7
        case .monthly:
            elapsed = max(0, calendar.dateComponents([.month], from: anchor, to: date).month ?? 0)
        case .quarterly:
            elapsed = max(0, calendar.dateComponents([.month], from: anchor, to: date).month ?? 0) / 3
        case .yearly:
            elapsed = max(0, calendar.dateComponents([.year], from: anchor, to: date).year ?? 0)
        }
        var index = max(0, elapsed - 1)
        while let candidate = occurrenceDate(anchor: anchor, index: index, calendar: calendar), candidate < date {
            index += 1
        }
        return index
    }
}

nonisolated enum SpendingProjectAmountMode: String, CaseIterable, Sendable {
    /// 输入金额就是每次实际发生时的扣款金额，例如每月 20 元的订阅。
    case perOccurrence
    /// 输入金额是整个项目总额，例如 20 万元、36 期的购车分期。
    case projectTotal

    var title: String {
        switch self {
        case .perOccurrence: return String(localized: "每期金额")
        case .projectTotal: return String(localized: "项目总额")
        }
    }
}

nonisolated enum SpendingProjectAmountPolicy {
    /// 返回第 `occurrenceIndex` 期真正应写入账本的金额；索引从 0 开始。
    /// 项目总额按分精确拆分，最后一期吸收四舍五入尾差。
    static func occurrenceAmount(
        enteredAmount: Decimal,
        mode: SpendingProjectAmountMode,
        totalOccurrences: Int,
        occurrenceIndex: Int
    ) -> Decimal? {
        guard enteredAmount > 0, occurrenceIndex >= 0 else { return nil }

        switch mode {
        case .perOccurrence:
            return enteredAmount
        case .projectTotal:
            guard totalOccurrences > 0, occurrenceIndex < totalOccurrences else { return nil }
            let regularAmount = roundedCurrency(enteredAmount / Decimal(totalOccurrences))
            if occurrenceIndex == totalOccurrences - 1 {
                return enteredAmount - regularAmount * Decimal(totalOccurrences - 1)
            }
            return regularAmount
        }
    }

    static func monthlyCommitment(
        enteredAmount: Decimal,
        mode: SpendingProjectAmountMode,
        totalOccurrences: Int,
        frequency: SpendingProjectFrequency
    ) -> Decimal? {
        guard let perOccurrence = occurrenceAmount(
            enteredAmount: enteredAmount,
            mode: mode,
            totalOccurrences: totalOccurrences,
            occurrenceIndex: 0
        ) else { return nil }
        return frequency.monthlyAmount(from: perOccurrence)
    }

    private static func roundedCurrency(_ value: Decimal) -> Decimal {
        var source = value
        var result = Decimal()
        NSDecimalRound(&result, &source, 2, .plain)
        return result
    }
}
