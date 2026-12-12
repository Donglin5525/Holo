//
//  HoloPaperPlusTokens.swift
//  Holo
//
//  个人页 Holo Plus 纸感入口块专属色阶（亮 #1C1916 / 暗 #2A2622 暖深炭底 + 暖纸白字）。
//  与金线麦穗徽章 HoloPlusEmblem 配合，彻底告别旧版三段焦糖渐变与泛橙描边。
//

import SwiftUI

extension Color {
    /// 个人页 Plus 深墨实心块底与金线麦穗圆形托底（亮 #1C1916；暗 #2A2622）
    static let holoPlusSlabFill = slabColor(light: 0x1C1916, dark: 0x2A2622)
    /// 深墨块内主文字（亮暗同值 #F3EDE2，对深墨底对比度 ≥ 12.8:1）
    static let holoPlusSlabInk = slabColor(light: 0xF3EDE2, dark: 0xF3EDE2)
    /// 深墨块内次文字（亮暗同值 #BDB5A8，对深墨底对比度 ≥ 7.3:1）
    static let holoPlusSlabInkSoft = slabColor(light: 0xBDB5A8, dark: 0xBDB5A8)
    /// 深墨块内分隔线与外描边（#F3EDE2 @ 20%，亮暗统一同一套代码）
    static let holoPlusSlabRule = holoDynamic(
        light: HoloDynamicColor(red: 243 / 255, green: 237 / 255, blue: 226 / 255, alpha: 0.20),
        dark: HoloDynamicColor(red: 243 / 255, green: 237 / 255, blue: 226 / 255, alpha: 0.20)
    )
    /// 金线麦穗托底圆章极细暖金环（#E8C67D @ 38%）
    static let holoPlusMedallionRing = holoDynamic(
        light: HoloDynamicColor(red: 232 / 255, green: 198 / 255, blue: 125 / 255, alpha: 0.42),
        dark: HoloDynamicColor(red: 232 / 255, green: 198 / 255, blue: 125 / 255, alpha: 0.36)
    )

    private static func slabColor(light: UInt32, dark: UInt32) -> Color {
        func make(_ hex: UInt32) -> HoloDynamicColor {
            HoloDynamicColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
        return holoDynamic(light: make(light), dark: make(dark))
    }
}
