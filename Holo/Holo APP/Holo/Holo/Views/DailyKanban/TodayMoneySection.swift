//
//  TodayMoneySection.swift
//  Holo
//
//  「今天」钱区块（2026-12-06 今天页重做）：今日支出 + 14 天柱图 + 一句确定性对比。
//  - 数字与柱图同源同口径（统计口径，退款冲减），取数失败显示 --，不误报 ¥0；
//  - 没有任何支出历史就整块不显示（不放空壳）；
//  - 对比句由程序判断，样本不足不输出；不画「日均预算线」——预算口径与这里不同，宁缺勿错。
//

import SwiftUI

struct TodayMoneySection: View {
    let overview: HoloTodayOverview
    let onOpenFinance: () -> Void

    private var series: [Decimal] { overview.recentDailySpend ?? [] }
    private var hasHistory: Bool { series.contains { $0 > 0 } }

    var body: some View {
        if hasHistory || (overview.spentToday ?? 0) > 0 {
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                HoloSectionHeader("钱", showTopDivider: true) {
                    Button("账本") { onOpenFinance() }
                        .buttonStyle(.holoGhostInk)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(spentText)
                        .holoText(.sectionTitle)
                        .monospacedDigit()
                        .foregroundStyle(overview.budgetAtRisk ? Color.holoToolError : Color.holoToolText)
                    Text("今天已花")
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    if overview.budgetAtRisk {
                        Text("预算超支")
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolError)
                    }
                }
                if series.count >= 2, hasHistory { bars }
                if let note = HoloTodaySpendInsight.note(series: series) {
                    Text(note)
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { onOpenFinance() }
            .accessibilityElement(children: .combine)
        }
    }

    private var spentText: String {
        guard let spent = overview.spentToday else { return "--" }
        let formatted = NumberFormatter.currencyGrouping.string(from: NSDecimalNumber(decimal: spent)) ?? "\(spent)"
        return "¥\(formatted)"
    }

    private var bars: some View {
        let values = series.map { max(($0 as NSDecimalNumber).doubleValue, 0) }
        let peak = max(values.max() ?? 1, 1)
        return HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(index == values.count - 1 ? Color.holoPrimary : Color.holoToolBorder)
                    .frame(height: max(3, 56 * value / peak))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 56, alignment: .bottom)
        .padding(.top, HoloSpacing.xs)
        .accessibilityHidden(true)
    }
}
