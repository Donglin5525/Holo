//
//  LedgerBarScale.swift
//  Holo
//
//  账本首页迷你柱规则（2026-11-30 财务首页 v2）：周条 / 下拉月历共用的唯一口径。
//  - 柱高比例 = sqrt(当日支出 / 本月最大单日支出)，开方压缩单日巨额对其他天的挤压
//  - 红柱 = 当日支出 ≥ 本月「有记录日」日均（总支出 ÷ 有支出的天数）
//  - 重点 = 当日支出 ≥ 日均 × 2（月历「重点」模式把柱换成金额）
//  - 有支出的天数不足 3 天时日均不可信，不标红也不标重点
//

import Foundation

nonisolated struct LedgerBarScale: Equatable {

    /// 单日柱的判定结果
    nonisolated struct Mark: Equatable {
        /// 柱高比例 0~1（0 = 无支出，不画柱）
        let ratio: Double
        /// 当日支出 ≥ 本月日均 → 红柱
        let isHigh: Bool
        /// 当日支出 ≥ 本月日均 × 2 → 「重点」模式写金额
        let isKey: Bool

        static let none = Mark(ratio: 0, isHigh: false, isKey: false)
    }

    /// 日均可信所需的最少有支出天数
    static let minimumRecordedDays = 3
    /// 「重点」倍数
    static let keyMultiplier: Double = 2

    /// 本月最大单日支出（≤0 视为无数据）
    let maxExpense: Double
    /// 有记录日的日均支出；有支出天数不足 3 天时为 nil
    let average: Double?

    /// - Parameter dailyExpenses: 当月每日支出（含 0 / 负数，负数与 0 都按无支出处理）
    init(dailyExpenses: [Decimal]) {
        let positives = dailyExpenses
            .map { NSDecimalNumber(decimal: $0).doubleValue }
            .filter { $0 > 0 }
        maxExpense = positives.max() ?? 0
        if positives.count >= Self.minimumRecordedDays {
            average = positives.reduce(0, +) / Double(positives.count)
        } else {
            average = nil
        }
    }

    /// 某日支出对应的柱信息
    func mark(for expense: Decimal) -> Mark {
        let value = NSDecimalNumber(decimal: expense).doubleValue
        guard value > 0, maxExpense > 0 else { return .none }
        let ratio = min(sqrt(value / maxExpense), 1)
        guard let average, average > 0 else {
            return Mark(ratio: ratio, isHigh: false, isKey: false)
        }
        return Mark(
            ratio: ratio,
            isHigh: value >= average,
            isKey: value >= average * Self.keyMultiplier
        )
    }

    /// 柱高：最矮 minHeight，最高 maxHeight，按比例线性插值；ratio = 0 返回 0（不画）
    static func barHeight(ratio: Double, maxHeight: Double, minHeight: Double = 3) -> Double {
        guard ratio > 0 else { return 0 }
        let clamped = min(ratio, 1)
        return minHeight + (maxHeight - minHeight) * clamped
    }

    /// 流水日期头比例线：当日支出 / 本月最大单日（线性，不开方）
    func linearRatio(for expense: Decimal) -> Double {
        let value = NSDecimalNumber(decimal: expense).doubleValue
        guard value > 0, maxExpense > 0 else { return 0 }
        return min(value / maxExpense, 1)
    }
}

// MARK: - 从日汇总构建

@MainActor
extension LedgerBarScale {
    /// 取 `month` 所在月的日汇总构建（dailySummaries 可能含相邻月补位数据，按月过滤）
    init(summaries: [Date: DailySummary], month: Date) {
        let calendar = Calendar.current
        let expenses = summaries.values
            .filter { calendar.isDate($0.date, equalTo: month, toGranularity: .month) }
            .map(\.totalExpense)
        self.init(dailyExpenses: expenses)
    }
}
