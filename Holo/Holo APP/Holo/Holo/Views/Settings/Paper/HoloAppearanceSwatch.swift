//
//  HoloAppearanceSwatch.swift
//  Holo
//
//  外观子页（R2 B3）：三张迷你页面缩略图（跟随系统 / 浅色 / 深色）与 24 小时「今天的纸色」色带。
//  迷你页面描绘固定的浅/深纸面预览，不受当前系统明暗模式翻转，故此文件使用设计例外的固定预览色值。
//

import SwiftUI

struct HoloAppearanceSwatch: View {
    let setting: DarkModeSetting
    let isSelected: Bool
    let action: () -> Void

    // 固定预览纸面与文字条色（描绘「浅/深」本身的结果，不随当前外观翻转）
    private static let lightPaper = Color(red: 253 / 255, green: 252 / 255, blue: 248 / 255)   // #FDFCF8
    private static let lightInk = Color(red: 47 / 255, green: 43 / 255, blue: 38 / 255)        // #2F2B26
    private static let darkPaper = Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255)       // #0E0E10
    private static let darkInk = Color(red: 236 / 255, green: 231 / 255, blue: 221 / 255)      // #ECE7DD
    private static let systemBar = Color(red: 138 / 255, green: 131 / 255, blue: 120 / 255)    // #8A8378

    var body: some View {
        Button {
            HapticManager.selection()
            action()
        } label: {
            VStack(spacing: 8) {
                thumbnail
                    .frame(maxWidth: .infinity)
                    .frame(height: 104)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.holoRuleStrong, lineWidth: HoloPaperMetrics.hairline)
                    )
                    .padding(3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isSelected ? Color.holoInkDeep : Color.clear, lineWidth: 1.5)
                    )

                Text(SettingsRowValues.appearanceSwatchTitle(setting))
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.holoInkDeep : Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var thumbnail: some View {
        ZStack(alignment: .topLeading) {
            backgroundSurface
            VStack(alignment: .leading, spacing: 0) {
                bar(widthFraction: 0.70, height: 7, opacity: titleBarOpacity)
                    .padding(.bottom, 11)
                bar(widthFraction: 1.0, height: 3, opacity: bodyBarOpacity)
                    .padding(.bottom, 7)
                bar(widthFraction: 0.55, height: 3, opacity: bodyBarOpacity)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 10)
        }
    }

    @ViewBuilder
    private var backgroundSurface: some View {
        switch setting {
        case .light:
            Self.lightPaper
        case .dark:
            Self.darkPaper
        case .system:
            HStack(spacing: 0) {
                Self.lightPaper
                Self.darkPaper
            }
        }
    }

    private var barColor: Color {
        switch setting {
        case .light: return Self.lightInk
        case .dark: return Self.darkInk
        case .system: return Self.systemBar
        }
    }

    private var titleBarOpacity: Double {
        setting == .system ? 0.70 : 0.90
    }

    private var bodyBarOpacity: Double {
        switch setting {
        case .light: return 0.55
        case .dark: return 0.50
        case .system: return 0.70
        }
    }

    private func bar(widthFraction: CGFloat, height: CGFloat, opacity: Double) -> some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(barColor.opacity(opacity))
                .frame(width: max(0, proxy.size.width * widthFraction), height: height)
        }
        .frame(height: height)
    }
}

/// 24 小时纸色色带（外观子页）：复用 HoloPaperPalette 真源，实时标记当前时刻。
/// 深色模式下纸色不变（HoloPaperPalette 规范），整条按单色暗纸呈现，不造假渐变。
struct SettingsPaperToneBand: View {
    private let hexes = PaperToneBand.cellHexes()
    private let axisTicks = ["00:00", "06:00", "12:00", "18:00", "24:00"]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let calendar = Calendar.current
            let fraction = PaperToneBand.markerFraction(at: now, calendar: calendar)
            let label = PaperToneBand.nowLabel(at: now, calendar: calendar)

            VStack(alignment: .leading, spacing: 0) {
                Text("今天的纸色（此刻 \(label)）")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.top, 14)

                GeometryReader { proxy in
                    let markerX = min(max(proxy.size.width * fraction, 1), max(1, proxy.size.width - 1))
                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            ForEach(Array(hexes.enumerated()), id: \.offset) { _, hex in
                                dynamicCellColor(lightHex: hex)
                            }
                        }
                        .frame(height: 22)
                        .overlay(
                            Rectangle()
                                .strokeBorder(Color.holoRuleStrong, lineWidth: HoloPaperMetrics.hairline)
                        )

                        Rectangle()
                            .fill(Color.holoInkDeep)
                            .frame(width: 1.5, height: 34)
                            .offset(x: markerX - 0.75)
                            .accessibilityHidden(true)
                    }
                }
                .frame(height: 34)
                .padding(.top, 6)

                HStack {
                    ForEach(Array(axisTicks.enumerated()), id: \.offset) { idx, tick in
                        if idx > 0 { Spacer(minLength: 0) }
                        Text(tick)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color.holoInkSoft)
                    }
                }
                .padding(.top, 5)
            }
        }
    }

    private func dynamicCellColor(lightHex: String) -> Color {
        let rgb = HoloPaperPalette.RGB(hex: lightHex)
        let light = HoloDynamicColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        let dark = HoloDynamicColor(red: 14 / 255, green: 14 / 255, blue: 16 / 255, alpha: 1)
        return Color.holoDynamic(light: light, dark: dark)
    }
}
