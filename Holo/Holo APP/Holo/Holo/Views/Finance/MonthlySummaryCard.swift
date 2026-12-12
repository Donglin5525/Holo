//
//  MonthlySummaryCard.swift
//  Holo
//
//  账本首页扁平读数（2026-11-30 财务首页 v2）：
//  左：小标签「本月支出 · 11 月 ▾」（月份点开弹窗月历）+ 衬线 35pt 大数字（小数 17pt 次要墨）
//  右：单独一列涨跌（▲/▼ 百分数，红涨绿跌）+「较上月同期」；无基准写「—」+「上月同期无记录」
//  选中日合计在流水日期头里，不放读数区。无底色、无阴影。
//

import SwiftUI

enum FinanceMonthReadoutMetrics {
    /// 主角数字（衬线 35pt），小数部分 17pt
    static let heroSize: CGFloat = 35
    static let fractionSize: CGFloat = 17
    static let labelSize: CGFloat = 12
    static let linkSize: CGFloat = 12
    static let trendSize: CGFloat = 14
    /// 原型 10.5pt，按本项目 ≥11pt 规则写 11pt
    static let trendCaptionSize: CGFloat = 11
    /// 右列与大数字底部对齐时的上抬量（与原型 padding-bottom:5 对应）
    static let trendBottomInset: CGFloat = 5
    /// 落定标记的有效窗口（手动记账后金额刷新通常在 1 秒内到达）
    static let settleWindow: Duration = .seconds(5)
}

struct FinanceMonthReadout: View {
    enum ReadoutKind { case expense, income }

    /// nil = 支出/收入两项都关，只保留月份与「今」入口
    let kind: ReadoutKind?
    /// 「11 月」
    let monthTitle: String
    let amount: Decimal
    let previousAmount: Decimal?
    /// 支出、收入两项都开时附带「本月收入 ¥X」（右列下方小字）
    let monthIncome: Decimal?
    let showsBackToToday: Bool
    let onMonthTap: () -> Void
    let onBackToToday: () -> Void

    // MARK: 数字逐位落定（2026-11-23 审美七项 P3，沿用原卡片口径）

    @State private var settleWindowTask: Task<Void, Never>?
    /// 渲染用金额：只有手动记账后的那一次变化走落定动画，切月/同步直接换值
    @State private var displayedAmount: Decimal?
    /// 收到手动记账通知后为 true，被随后那次金额变化消耗
    @State private var settlesAmountChange = false
    /// 落定被记账弹层挡住：金额已在弹层下更新、等回到账本可见再播
    @State private var deferredAmountSettle = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.holoMotionSurfaceIsActive) private var surfaceActive
    @AppStorage(HoloMotionRollout.recordKey) private var recordMotionEnabled = true

    private var allowsSettle: Bool {
        recordMotionEnabled && !reduceMotion
    }

    private var effectiveAmount: Decimal { displayedAmount ?? amount }

    private var kindLabel: String {
        switch kind {
        case .expense: return String(localized: "本月支出")
        case .income: return String(localized: "本月收入")
        case nil: return String(localized: "本月")
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: HoloSpacing.md) {
            VStack(alignment: .leading, spacing: 0) {
                labelRow
                if kind != nil {
                    heroNumber
                        .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if kind != nil {
                trendColumn
                    .padding(.bottom, FinanceMonthReadoutMetrics.trendBottomInset)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onAppear { displayedAmount = amount }
        .onReceive(NotificationCenter.default.publisher(for: .holoManualFinanceRecordSaved)) { _ in
            armSettle()
        }
        .onChange(of: amount) { _, newValue in handleAmountChange(newValue) }
        .onChange(of: surfaceActive) { _, active in
            guard active, deferredAmountSettle else { return }
            // 等弹层真正退出后再播，避免数字在遮罩下滑过（同 HoloRecordArrival 的等待口径）
            Task { @MainActor in
                do { try await Task.sleep(for: .seconds(HoloScreenTransitionMetrics.duration)) } catch { return }
                playDeferredSettle()
            }
        }
    }

    // MARK: - 子视图

    /// 「本月支出 · 11 月 ▾」……「今」
    private var labelRow: some View {
        HStack(alignment: .center, spacing: 4) {
            Text(verbatim: "\(kindLabel) ·")
                .font(.system(size: FinanceMonthReadoutMetrics.labelSize))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineLimit(1)

            Button(action: onMonthTap) {
                HStack(spacing: 2) {
                    Text(verbatim: monthTitle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                }
                .font(.system(size: FinanceMonthReadoutMetrics.labelSize, weight: .medium))
                .foregroundStyle(Color.holoToolText)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityLabel(Text("日历"))

            if showsBackToToday {
                Button(action: onBackToToday) {
                    Text("今")
                        .font(.system(size: FinanceMonthReadoutMetrics.linkSize, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .padding(.bottom, 1)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(Color.holoToolTextSecondary)
                                .frame(height: 0.5)
                        }
                        .frame(minWidth: 44, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityLabel(Text("返回今天"))
                .transition(.opacity)
            }
        }
    }

    /// 衬线大数字：整数部分 35pt 粗体，小数部分 17pt 次要墨
    private var heroNumber: some View {
        let parts = Self.splitCurrency(effectiveAmount)
        return (
            Text(verbatim: parts.integer)
                .font(.holoEditorialSerif(size: FinanceMonthReadoutMetrics.heroSize, bold: true))
                .foregroundColor(.holoToolText)
            + Text(verbatim: parts.fraction)
                .font(.holoEditorialSerif(size: FinanceMonthReadoutMetrics.fractionSize))
                .foregroundColor(.holoToolTextSecondary)
        )
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .contentTransition(.numericText(value: Double(truncating: effectiveAmount as NSDecimalNumber)))
        .accessibilityLabel(Text(verbatim: "\(kindLabel) \(parts.integer)\(parts.fraction)"))
    }

    /// 右列：涨跌（14pt semibold，红涨绿跌）/「较上月同期」/ 可选「本月收入 ¥X」
    private var trendColumn: some View {
        let trend = comparison
        return VStack(alignment: .trailing, spacing: 2) {
            Text(verbatim: trend.value)
                .font(.system(size: FinanceMonthReadoutMetrics.trendSize, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(trend.color)
            Text(verbatim: trend.caption)
                .font(.system(size: FinanceMonthReadoutMetrics.trendCaptionSize))
                .foregroundColor(.holoToolTextSecondary)
            if let monthIncome {
                Text(verbatim: String(localized: "本月收入 \(NumberFormatter.compactCurrency(monthIncome))"))
                    .font(.system(size: FinanceMonthReadoutMetrics.trendCaptionSize))
                    .monospacedDigit()
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.top, 2)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    /// 环比：方向写进 ▲/▼，颜色按「红涨绿跌」加强（2026-11-30 东林拍板）
    private var comparison: (value: String, caption: String, color: Color) {
        let caption = String(localized: "较上月同期")
        guard let previous = previousAmount, previous > 0 else {
            return ("—", String(localized: "上月同期无记录"), .holoToolTextSecondary)
        }
        let change = amount - previous
        if change == 0 { return (String(localized: "持平"), caption, .holoTrendFlat) }
        let percentage = Double(truncating: (abs(change) / previous * 100) as NSDecimalNumber)
        let arrow = change > 0 ? "▲" : "▼"
        let value = "\(arrow) \(String(format: "%.1f", percentage))%"
        return (value, caption, change > 0 ? .holoTrendUp : .holoTrendDown)
    }

    // MARK: - 落定

    private func armSettle() {
        // 只有手动记账成功才发这条通知；切月/同步刷新不会发
        guard allowsSettle else { return }
        settlesAmountChange = true
        // 标记只在这段窗口内有效：记的是别的月份等情况金额不会变，到期作废
        settleWindowTask?.cancel()
        settleWindowTask = Task { @MainActor in
            try? await Task.sleep(for: FinanceMonthReadoutMetrics.settleWindow)
            settlesAmountChange = false
        }
    }

    private func handleAmountChange(_ newValue: Decimal) {
        let settles = settlesAmountChange
        settlesAmountChange = false
        if settles, surfaceActive {
            withAnimation(HoloAnimation.recordSettle) { displayedAmount = newValue }
        } else if settles {
            // 记账弹层还盖着：保持旧值，回到账本可见后再落定
            deferredAmountSettle = true
        } else {
            deferredAmountSettle = false
            displayedAmount = newValue
        }
    }

    /// 弹层退出后补播被挡住的落定
    private func playDeferredSettle() {
        guard deferredAmountSettle else { return }
        deferredAmountSettle = false
        withAnimation(HoloAnimation.recordSettle) { displayedAmount = amount }
    }

    // MARK: - 格式化

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月"
        return f
    }()

    /// 读数标签里的月份：「11 月」
    static func monthTitle(for month: Date) -> String {
        monthFormatter.string(from: month)
    }

    private static func currencyString(_ value: Decimal) -> String {
        NumberFormatter.currency.string(from: value as NSDecimalNumber) ?? "¥0.00"
    }

    /// 「¥3,280.40」→（「¥3,280」,「.40」）；无小数分隔符时小数部分为空
    static func splitCurrency(_ value: Decimal) -> (integer: String, fraction: String) {
        let full = currencyString(value)
        let separator = NumberFormatter.currency.decimalSeparator ?? "."
        guard let range = full.range(of: separator, options: .backwards) else {
            return (full, "")
        }
        return (String(full[..<range.lowerBound]), String(full[range.lowerBound...]))
    }
}
