//
//  HoloPaperText.swift
//  Holo
//
//  纸感文字层级件（2026-12-02 精简通用底座）：衬线净化、元信息行、主角大数字、结论句。
//  全部固定字号、无 @ScaledMetric，深浅色走令牌。
//

import SwiftUI

extension String {
    /// 随包宋体不含数学减号 U+2212；进入衬线 Text 之前统一换成半角 "-"（U+002D）。
    var holoSerifSafe: String { replacingOccurrences(of: "\u{2212}", with: "-") }
}

/// 元信息行（「11 月 · 周六 28 日」之类）：11.5pt，字距 0.3，文字级次要墨。
struct HoloMetaLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .tracking(0.3)
            .foregroundStyle(Color.holoInkSoft)
            .lineLimit(1)
    }
}

/// 主角大数字（≥28pt）：标签 + 前缀/整数/小数/单位，使用系统 New York 衬线并支持等宽数字。
struct HoloHeroFigure: View {
    var label: String? = nil
    var prefix: String? = nil
    let integer: String
    var decimal: String? = nil
    var unit: String? = nil
    var size: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let label {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                if let prefix {
                    Text(prefix.holoSerifSafe)
                        .font(.system(size: size * 0.5, weight: .regular, design: .serif))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                Text(integer.holoSerifSafe)
                    .font(.holoHeroNumber(size: size))
                    .foregroundStyle(Color.holoInkDeep)
                if let decimal {
                    Text(decimal.holoSerifSafe)
                        .font(.system(size: size * 0.5, weight: .regular, design: .serif))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                if let unit {
                    Text(unit.holoSerifSafe)
                        .font(.system(size: size * 0.5, weight: .regular, design: .serif))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .padding(.leading, 2)
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 结论句片段（原型 R5 .sent）：支持下划线强调与粗体。
struct HoloVerdictSegment: Equatable {
    enum VerdictSegmentStyle: Equatable { case plain, emphasis, accentEmphasis, bold }
    let text: String
    let style: VerdictSegmentStyle

    static func plain(_ text: String) -> HoloVerdictSegment { .init(text: text, style: .plain) }
    static func emphasis(_ text: String) -> HoloVerdictSegment { .init(text: text, style: .emphasis) }
    static func accentEmphasis(_ text: String) -> HoloVerdictSegment { .init(text: text, style: .accentEmphasis) }
    static func bold(_ text: String) -> HoloVerdictSegment { .init(text: text, style: .bold) }
}

/// 结论句（衬线固定字号，含下划线强调片段）。
struct HoloVerdictLine: View {
    let segments: [HoloVerdictSegment]
    var size: CGFloat = 16.5

    var body: some View {
        Text(attributedContent)
            .lineSpacing(size * 0.65)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var attributedContent: AttributedString {
        var combined = AttributedString()
        for segment in segments {
            var part = AttributedString(segment.text.holoSerifSafe)
            part.font = .holoEditorialSerifFixed(size: size, bold: segment.style == .bold)
            part.foregroundColor = Color.holoAlmanacInk
            switch segment.style {
            case .emphasis:
                part.underlineStyle = Text.LineStyle(pattern: .solid, color: Color.holoAlmanacInk)
            case .accentEmphasis:
                part.underlineStyle = Text.LineStyle(pattern: .solid, color: Color.holoToolAction)
            case .plain, .bold:
                break
            }
            combined.append(part)
        }
        return combined
    }
}
