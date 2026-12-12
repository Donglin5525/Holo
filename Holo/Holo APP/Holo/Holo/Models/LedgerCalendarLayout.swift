//
//  LedgerCalendarLayout.swift
//  Holo
//
//  账本下拉月历的模式与布局常量（2026-11-30 财务首页 v2）。
//  放在 Models：账本页（Views/Finance）算展开高度、月历（Views/Calendar）画格子共用一份，
//  避免两个功能界面直接互相引用类型。
//

import Foundation

/// 下拉月历布局常量：FinanceLedgerView 用 contentHeight 精确算展开高度，
/// ExpandedCalendarView / DayCellView 按同一组常量布局
nonisolated enum LedgerCalendarLayout {
    /// 月历格行高
    static let monthRowHeight: CGFloat = 44
    /// 月历头一行（「2026 年 11 月」）
    static let headerHeight: CGFloat = 28
    static let headerTopPadding: CGFloat = 4
    /// 星期行：11pt 字 + 上 6 / 下 3
    static let weekdayRowHeight: CGFloat = 22
    static let bottomPadding: CGFloat = 4

    /// 完全展开高度 = 头 + 星期行 + 行数 × 行高 + 底距（格子之间无行距）
    /// 6 行月：4 + 28 + 22 + 6×44 + 4 = 322
    static func contentHeight(rows: Int) -> CGFloat {
        headerTopPadding + headerHeight + weekdayRowHeight
            + CGFloat(rows) * monthRowHeight
            + bottomPadding
    }
}
