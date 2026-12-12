//
//  DayCellView.swift
//  Holo
//
//  单日格子 — 周条 / 账本下拉月历 / 弹窗月历 复用
//  2026-11-30 财务首页 v2：格子无底色、无描边；选中 = 墨色实心圆 + 反色字，
//  今天 = 朱砂数字，当月外 / 未来 = 淡色。日期下方是迷你柱（规则见 LedgerBarScale），
//  账本月历同样只画迷你柱，不写金额。
//

import SwiftUI

// MARK: - 样式枚举

/// 格子样式
enum DayCellStyle {
    /// 账本周条：16pt 日期 + 最高 18pt 迷你柱
    case week
    /// 弹窗月历（PopupCalendarSheet）：墨色圆选中 + 有记录小点
    case calendar
    /// 账本下拉月历：15pt 日期 + 12pt 高的柱
    case ledgerMonth
}

enum DayCellMetrics {
    /// 账本月历行高：真源在 LedgerCalendarLayout（账本页算展开高度共用）
    static let monthRowHeight: CGFloat = LedgerCalendarLayout.monthRowHeight
    /// 弹窗月历行高（弹窗 detent 固定 480，保持原值）
    static let popupRowHeight: CGFloat = 48
    /// 周条格高：30 圆 + 5 间距 + 18 柱区 + 1 余量
    static let weekCellHeight: CGFloat = 54

    static let weekCircle: CGFloat = 30
    static let monthCircle: CGFloat = 26
    static let weekBarMax: CGFloat = 18
    static let monthBarMax: CGFloat = 12
    /// 月历日期下方柱 / 金额区高度（11pt 金额单行需要 13pt）
    static let monthSubHeight: CGFloat = 13
    static let barWidth: CGFloat = 6
    static let barMinHeight: CGFloat = 3
    /// 按本项目 ≥11pt 规则，原型 10pt 的金额字号按 11pt 写
    static let amountSize: CGFloat = 11
}

// MARK: - DayCellView

/// 日期格子视图
/// - Parameters:
///   - date: 日期
///   - summary: 当日汇总（nil = 无数据）
///   - isSelected: 是否选中
///   - isCurrentMonth: 是否属于当前显示月
///   - style: 显示样式
///   - mark: 迷你柱判定（周条 / 账本月历用；nil = 不画柱）
///   - onTap: 点击回调
///   - onLongPress: 长按回调（用于快速记账，nil = 不支持长按）
struct DayCellView: View {
    let date: Date
    let summary: DailySummary?
    let isSelected: Bool
    let isCurrentMonth: Bool
    let style: DayCellStyle
    var mark: LedgerBarScale.Mark? = nil
    let onTap: () -> Void
    var onLongPress: (() -> Void)? = nil

    /// 长按缩放反馈
    @State private var isLongPressing: Bool = false

    private var dayString: String {
        "\(Calendar.current.component(.day, from: date))"
    }

    private var hasRecords: Bool {
        summary?.hasTransactions ?? false
    }

    private var expense: Decimal {
        summary?.totalExpense ?? 0
    }

    private var isFuture: Bool {
        date.startOfDay > Date().startOfDay
    }

    /// 当月外 / 未来日 → 淡色，不画柱
    private var isFaded: Bool {
        !isCurrentMonth || isFuture
    }

    var body: some View {
        cellContent
            .frame(maxWidth: .infinity)
            .frame(height: cellHeight, alignment: .top)
            .contentShape(Rectangle())
            .scaleEffect(isLongPressing ? 0.9 : 1.0)
            .animation(HoloAnimation.quick, value: isLongPressing)
            .onTapGesture { onTap() }
            .onLongPressGesture(
                minimumDuration: 0.5,
                pressing: { pressing in isLongPressing = pressing },
                perform: {
                    HapticManager.medium()
                    onLongPress?()
                }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: accessibilityText))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var cellHeight: CGFloat {
        switch style {
        case .week: return DayCellMetrics.weekCellHeight
        case .calendar: return DayCellMetrics.popupRowHeight
        case .ledgerMonth: return DayCellMetrics.monthRowHeight
        }
    }

    @ViewBuilder
    private var cellContent: some View {
        switch style {
        case .week:
            VStack(spacing: 5) {
                dateBadge(size: 16, circle: DayCellMetrics.weekCircle)
                selectedAmountOrBar(maxHeight: DayCellMetrics.weekBarMax, inkOpacity: 0.55)
            }
        case .calendar:
            VStack(spacing: 4) {
                dateBadge(size: 17, circle: 34)
                Circle()
                    .fill(Color.holoToolTextSecondary)
                    .frame(width: 4, height: 4)
                    .opacity(hasRecords && isCurrentMonth ? 0.6 : 0)
            }
            .padding(.top, 4)
        case .ledgerMonth:
            VStack(spacing: 2) {
                dateBadge(size: 15, circle: DayCellMetrics.monthCircle)
                selectedAmountOrBar(maxHeight: DayCellMetrics.monthBarMax, inkOpacity: 0.5)
                    .frame(height: DayCellMetrics.monthSubHeight, alignment: .bottom)
            }
            .padding(.top, 3)
        }
    }

    // MARK: - 日期数字

    private func dateBadge(size: CGFloat, circle: CGFloat) -> some View {
        Text(verbatim: dayString)
            .font(.system(size: size, weight: dayWeight))
            .monospacedDigit()
            .foregroundColor(textColor)
            .frame(width: circle, height: circle)
            .background {
                if isSelected {
                    Circle().fill(Color.holoToolText)
                }
            }
    }

    private var dayWeight: Font.Weight {
        if isSelected { return .semibold }
        if date.isToday { return .bold }
        return .regular
    }

    private var textColor: Color {
        if isSelected { return .holoToolBackground }
        if !isCurrentMonth { return .holoToolTextSecondary.opacity(0.35) }
        // 今天的日期数字是本区唯一一处朱砂
        if date.isToday { return .holoToolAction }
        if isFuture { return .holoToolTextSecondary.opacity(0.45) }
        return .holoToolText
    }

    // MARK: - 迷你柱 / 金额

    /// 柱区：固定高度、底对齐；无支出 / 淡色日留空占位
    private func barSlot(maxHeight: CGFloat, inkOpacity: Double) -> some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if !isFaded, let mark, mark.ratio > 0 {
                miniBar(mark: mark, maxHeight: maxHeight, inkOpacity: inkOpacity)
            }
        }
        .frame(height: maxHeight)
    }

    /// 选中日：柱换成当日支出数字；挪走后恢复柱
    @ViewBuilder
    private func selectedAmountOrBar(maxHeight: CGFloat, inkOpacity: Double) -> some View {
        if isSelected, !isFaded, expense > 0 {
            Text(verbatim: CalendarDateFormatter.compactAmount(expense))
                .font(.system(size: DayCellMetrics.amountSize, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(.holoToolText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(height: maxHeight, alignment: .bottom)
        } else {
            barSlot(maxHeight: maxHeight, inkOpacity: inkOpacity)
        }
    }

    private func miniBar(mark: LedgerBarScale.Mark, maxHeight: CGFloat, inkOpacity: Double) -> some View {
        let height = LedgerBarScale.barHeight(
            ratio: mark.ratio,
            maxHeight: Double(maxHeight),
            minHeight: Double(DayCellMetrics.barMinHeight)
        )
        return UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2, style: .continuous)
            .fill(mark.isHigh ? Color.holoTrendUp.opacity(0.85) : Color.holoToolText.opacity(inkOpacity))
            .frame(width: DayCellMetrics.barWidth, height: CGFloat(height))
    }

    // MARK: - 无障碍

    private var accessibilityText: String {
        var parts = [String(localized: "\(dayString)日")]
        if date.isToday { parts.append(String(localized: "今天")) }
        if expense > 0 {
            parts.append(String(localized: "支出 \(CalendarDateFormatter.compactAmount(expense))"))
        }
        return parts.joined(separator: "，")
    }
}
