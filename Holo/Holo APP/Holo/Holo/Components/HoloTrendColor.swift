//
//  HoloTrendColor.swift
//  Holo
//
//  同环比涨跌色（2026-11-30，东林拍板「红涨绿跌」）：
//  数字上涨 = 红，下跌 = 绿，**不论涨跌对用户是好是坏**（支出涨也是红，收入涨也是红）。
//  方向同时写进符号（+ / - / ▲ / ▼），颜色只是加强，不单独承担语义。
//

import SwiftUI

extension Color {
    /// 上涨（印泥红）
    static let holoTrendUp = Color.holoChart4
    /// 下跌（苔绿）
    static let holoTrendDown = Color.holoChart3
    /// 持平
    static let holoTrendFlat = Color.holoToolTextSecondary

    /// 按变化量取色：> 0 红，< 0 绿，= 0 持平
    static func holoTrend(forChange change: Double) -> Color {
        if change > 0 { return .holoTrendUp }
        if change < 0 { return .holoTrendDown }
        return .holoTrendFlat
    }
}
