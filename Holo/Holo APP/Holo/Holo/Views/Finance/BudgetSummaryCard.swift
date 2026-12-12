//
//  BudgetSummaryCard.swift
//  Holo
//
//  记账首页月度预算行（2026-11-30 财务首页 v2：两行无卡，上行文字、下行 4pt 圆角细条）
//  整行点击进预算详情（行为不变）。
//

import SwiftUI

/// 预算进度颜色（预算详情、账户详情等页面共用）
func budgetProgressColor(_ progress: Double) -> Color {
    if progress >= 1.0 { return .holoError }
    else if progress >= 0.8 { return .holoPrimary }
    else if progress >= 0.6 { return .holoChart8 }
    else { return .holoSuccess }
}

private enum BudgetSummaryRowMetrics {
    static let barHeight: CGFloat = 4
    static let labelSize: CGFloat = 11
    static let captionToBar: CGFloat = 6
}

/// 记账首页月度预算行（名称沿用 BudgetSummaryCard，调用方不变）
/// 2026-11-30 财务首页 v2：上行左「预算 ¥20,000」右「已用 86% · 还剩 ¥2,778」，
/// 下行 4pt 圆角细条；颜色沿用 budgetProgressColor 用量色阶（不是涨跌色）
struct BudgetSummaryCard: View {

    let summary: GlobalBudgetSummary
    let warnings: [CategoryBudgetWarning]
    /// 整行点击直达预算详情页（2026-09-27 方案一期入口）；nil = 不可点（保持兼容）
    var onTap: (() -> Void)? = nil

    /// 整数货币：¥20,000（预算行不写分）
    private static let wholeCurrency: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "CNY"
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private static func whole(_ value: Decimal) -> String {
        wholeCurrency.string(from: value as NSDecimalNumber) ?? "¥0"
    }

    /// 进度条颜色分档（沿用全 App 预算色阶：<60% 绿、60–80% 麦金、80–100% 朱砂、超支红）
    private var fillColor: Color {
        summary.isOverBudget ? .holoToolError : budgetProgressColor(summary.progress)
    }

    private var usedPercentText: String {
        "\(Int((max(summary.progress, 0) * 100).rounded()))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BudgetSummaryRowMetrics.captionToBar) {
            captionRow
            progressBar

            // 严格预算模式：额度被上月超支结转扣减时说明来源
            if summary.totalCarryoverDeduction > 0 {
                Text("含上月超支结转 −\(NumberFormatter.compactCurrency(summary.totalCarryoverDeduction))")
                    .font(.system(size: 11))
                    .foregroundColor(.holoToolTextSecondary)
            }
        }
        .padding(.vertical, HoloSpacing.sm)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .contentShape(Rectangle())
        .onTapGesture {
            onTap?()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(onTap == nil ? [] : .isButton)
    }

    // MARK: - 子视图

    /// 左「预算 ¥20,000」右「已用 86% · 还剩 ¥2,778」（超支：「已用 112% · 超支 ¥X」）
    private var captionRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.sm) {
            (
                Text("预算 ")
                    .foregroundColor(.holoToolTextSecondary)
                + Text(verbatim: Self.whole(summary.totalBudgetAmount))
                    .foregroundColor(.holoToolText)
                    .fontWeight(.medium)
            )
            .lineLimit(1)

            Spacer(minLength: HoloSpacing.sm)

            remainingText
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .font(.system(size: BudgetSummaryRowMetrics.labelSize))
        .monospacedDigit()
    }

    private var remainingText: Text {
        let used = Text(verbatim: String(localized: "已用 \(usedPercentText)"))
            .foregroundColor(summary.isOverBudget ? .holoToolError : .holoToolText)
            .fontWeight(.medium)
        let separator = Text(verbatim: " · ").foregroundColor(.holoToolTextSecondary)
        if summary.isOverBudget {
            let over = max(summary.totalSpentAmount - summary.totalBudgetAmount, 0)
            return used + separator
                + Text("超支 ").foregroundColor(.holoToolError)
                + Text(verbatim: Self.whole(over)).foregroundColor(.holoToolError).fontWeight(.medium)
        }
        return used + separator
            + Text("还剩 ").foregroundColor(.holoToolTextSecondary)
            + Text(verbatim: Self.whole(max(summary.totalRemainingAmount, 0)))
                .foregroundColor(.holoToolText)
                .fontWeight(.medium)
    }

    /// 4pt 圆角细条：浅轨道 + 用量色填充，不再画「今天」竖线与端点刻度
    private var progressBar: some View {
        GeometryReader { proxy in
            let progress = min(max(summary.progress, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.holoToolBorder.opacity(0.6))
                Capsule()
                    .fill(fillColor.opacity(0.85))
                    .frame(width: max(proxy.size.width * progress, progress > 0 ? BudgetSummaryRowMetrics.barHeight : 0))
            }
        }
        .frame(height: BudgetSummaryRowMetrics.barHeight)
        .accessibilityHidden(true)
    }
}
