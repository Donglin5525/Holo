//
//  HoloPaperRows.swift
//  Holo
//
//  纸感行件（2026-12-02 精简通用底座）：属性行、属性行列表、细线框印记、单选行。
//  全部固定字号、无卡片、无图标底座；深浅色走令牌。对应原型 R2 .prow / .plist / .radio、R5 .tag-box。
//

import SwiftUI

/// 双栏分栏下右栏正打开的那一行标题：左列同名属性行给一层淡底（Mail / 系统设置同例）。窄屏不设置。
private struct HoloSelectedPropertyRowTitleKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var holoSelectedPropertyRowTitle: String? {
        get { self[HoloSelectedPropertyRowTitleKey.self] }
        set { self[HoloSelectedPropertyRowTitleKey.self] = newValue }
    }
}

/// 属性行：左标题（可带一行副标题）、右当前值（文字或任意控件）、可选右箭头。
/// 默认 52pt 高（带副标题 62pt）、顶部 0.5pt 发丝线；整行一个 Button 时 action 传入即可。
struct HoloPropertyRow<RowValue: View>: View {
    enum PaperRowTone { case normal, destructive, dimmed }

    let title: String
    var subtitle: String? = nil
    var tone: PaperRowTone = .normal
    var showsChevron: Bool = true
    var showsTopRule: Bool = true
    var action: (() -> Void)? = nil
    let valueContent: RowValue
    @Environment(\.holoSelectedPropertyRowTitle) private var selectedRowTitle

    init(
        title: String,
        subtitle: String? = nil,
        tone: PaperRowTone = .normal,
        showsChevron: Bool = true,
        showsTopRule: Bool = true,
        action: (() -> Void)? = nil,
        @ViewBuilder value: () -> RowValue
    ) {
        self.title = title
        self.subtitle = subtitle
        self.tone = tone
        self.showsChevron = showsChevron
        self.showsTopRule = showsTopRule
        self.action = action
        self.valueContent = value()
    }

    var body: some View {
        if let action {
            Button(action: action) { row }
                .buttonStyle(HoloPressStyle())
        } else {
            row
        }
    }

    private var row: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(titleColor)
                    .lineLimit(2)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkSoft)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 7) {
                valueContent
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.holoInkSoft)
                if showsChevron {
                    chevron
                }
            }
        }
        .padding(.vertical, subtitle == nil ? 0 : 8)
        .frame(maxWidth: .infinity,
               minHeight: subtitle == nil ? HoloPaperMetrics.propertyRowHeight : HoloPaperMetrics.propertyRowTwoLineHeight)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                .fill(Color.holoInkDeep.opacity(selectedRowTitle == title ? 0.06 : 0))
                .padding(.horizontal, -8)
        )
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            if showsTopRule {
                Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
            }
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(Color.holoInkSoft)
            .accessibilityHidden(true)
    }

    private var titleColor: Color {
        switch tone {
        case .normal: return .holoInkDeep
        case .destructive: return .holoToolError
        case .dimmed: return .holoInkSoft
        }
    }
}

extension HoloPropertyRow where RowValue == EmptyView {
    init(title: String, subtitle: String? = nil, tone: PaperRowTone = .normal, showsChevron: Bool = true,
         showsTopRule: Bool = true, action: (() -> Void)? = nil) {
        self.init(title: title, subtitle: subtitle, tone: tone, showsChevron: showsChevron,
                  showsTopRule: showsTopRule, action: action, value: { EmptyView() })
    }
}

extension HoloPropertyRow where RowValue == Text {
    /// 右侧放一段文字值的便捷构造（行值/当前状态）。
    init(title: String, value: String, subtitle: String? = nil, tone: PaperRowTone = .normal,
         showsChevron: Bool = true, showsTopRule: Bool = true, action: (() -> Void)? = nil) {
        self.init(title: title, subtitle: subtitle, tone: tone, showsChevron: showsChevron,
                  showsTopRule: showsTopRule, action: action, value: { Text(value) })
    }
}

/// 属性行列表：行与行之间由各行的顶部发丝线分隔，列表末尾补一条底部发丝线。
struct HoloPropertyList<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
            Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
        }
    }
}

/// 细线框小印记：状态用它，不用药丸（R5「标签是文字，不是药丸」）。
struct HoloInlineStamp: View {
    enum PaperStampTone { case alert, ok, neutral }

    let text: String
    var tone: PaperStampTone = .alert
    var fontSize: CGFloat = 10          // R1 .pend 10pt；R5 .tag-box 11pt

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .overlay(RoundedRectangle(cornerRadius: HoloPaperMetrics.stampRadius, style: .continuous)
                .strokeBorder(color, lineWidth: HoloPaperMetrics.hairline))
            .fixedSize()
    }

    private var color: Color {
        switch tone {
        case .alert: return .holoToolError
        case .ok: return .holoToolSuccess
        case .neutral: return .holoToolTextSecondary
        }
    }
}

/// 单选行：右侧暖墨对勾表示已选（原型 R2 .radio）。
struct HoloCheckRow: View {
    let title: String
    var subtitle: String? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            guard !isSelected else { return }
            HapticManager.selection()
            action()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.holoInkDeep)
                        .lineLimit(2)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoInkSoft)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(Color.holoInkDeep)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: HoloPaperMetrics.propertyRowHeight, alignment: .leading)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
            }
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([title, subtitle].compactMap { $0 }.joined(separator: "，")))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// 区块小标题（原型 R2「小标题」）：11pt 半粗、字距 1.8、暖灰、无图标。
struct HoloSectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.8)
            .foregroundStyle(Color.holoInkSoft)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 脚注（原型 R2 .note-s）：11.5pt 暖灰、行距 5。
struct HoloFootnote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Color.holoInkSoft)
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 状态大字 + 副句（原型 R2 .stat-big / .stat-sub）：先说结论，再说细节。
struct HoloStatusHeadline: View {
    enum PaperHeadlineTone { case normal, muted, problem }

    let title: String
    var detail: String? = nil
    var tone: PaperHeadlineTone = .normal

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.holoEditorialSerifFixed(size: 26, bold: true))
                .foregroundStyle(tone == .muted ? Color.holoToolTextSecondary : Color.holoInkDeep)
            if let detail {
                Text(detail)
                    .font(.system(size: 12.5))
                    .lineSpacing(5.5)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
