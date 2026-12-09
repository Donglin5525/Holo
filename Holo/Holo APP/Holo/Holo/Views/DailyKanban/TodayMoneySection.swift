//
//  TodayMoneySection.swift
//  Holo
//
//  「今天」钱脉搏卡（2026-12-07 方向 A · 纸本主舞台）：
//  - 暖沙摘要卡（16pt 圆角）与「目标」脉搏卡保持同一套视觉语言；
//  - 衬线今日支出金额 + 7 日极简迷你柱条 + 一句确定性对比；
//  - 数字与柱图同源同口径（统计口径，退款冲减），取数失败显示 --，不误报 ¥0。
//

import SwiftUI

struct TodayMoneySection: View {
    let overview: HoloTodayOverview
    let onOpenFinance: () -> Void

    static func hasDisplayableData(overview: HoloTodayOverview) -> Bool {
        let series = overview.recentDailySpend ?? []
        return series.contains { $0 > 0 } || (overview.spentToday ?? 0) > 0
    }

    private var series: [Decimal] { overview.recentDailySpend ?? [] }
    private var miniSeries: [Decimal] { Array(series.suffix(7)) }
    private var hasHistory: Bool { series.contains { $0 > 0 } }

    var body: some View {
        if Self.hasDisplayableData(overview: overview) {
            Button(action: onOpenFinance) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("今日消费")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Spacer(minLength: 4)
                        Text("账本 ›")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }

                    Spacer(minLength: 2)

                    Text(spentText)
                        .font(.holoEditorialSerifFixed(size: 26, bold: true))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(overview.budgetAtRisk ? Color.holoToolError : Color.holoToolText)

                    if miniSeries.count >= 2 && hasHistory {
                        miniBars
                    }

                    if let footer = footerNote {
                        Text(footer)
                            .font(.system(size: 11.5))
                            .foregroundStyle(overview.budgetAtRisk ? Color.holoToolError : Color.holoToolTextSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
        }
    }

    private var spentText: String {
        guard let spent = overview.spentToday else { return "--" }
        let formatted = NumberFormatter.currencyGrouping.string(from: NSDecimalNumber(decimal: spent)) ?? "\(spent)"
        return "¥\(formatted)"
    }

    private var footerNote: String? {
        if overview.budgetAtRisk { return "预算超支" }
        if let note = HoloTodaySpendInsight.note(series: series) { return note }
        if (overview.spentToday ?? 0) <= 0 { return "今日暂未记账" }
        return nil
    }

    private var miniBars: some View {
        let values = miniSeries.map { max(($0 as NSDecimalNumber).doubleValue, 0) }
        let peak = max(values.max() ?? 1, 1)
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(index == values.count - 1 ? Color.holoToolAction : Color.holoToolTextSecondary.opacity(0.28))
                    .frame(height: max(4, 20 * value / peak))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 20, alignment: .bottom)
        .padding(.vertical, 2)
        .accessibilityHidden(true)
    }
}
