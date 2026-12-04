//
//  HoloPaperControls.swift
//  Holo
//
//  纸感控件（2026-12-02 精简通用底座）：开关、步进器、按钮、下划线文字链接。
//  开启态与主按钮均为暖墨而非橙（原型 R2 / R5）；一页朱砂 ≤ 2，由页面自己约束。
//

import SwiftUI

/// 纸感开关：46×28 药丸。关 = 暖墨 20% 轨道 + 白拇指；开 = 暖墨深轨道 + 纸色拇指。
struct HoloPaperToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        // 不在内部放贪婪 Spacer：绝大多数调用方将 .labelsHidden() 开关放进 HoloPropertyRow 右槽，
        // 若此处再放 Spacer 会与行内 Spacer 抢占 50% 宽度，把左侧副标题挤成半屏孤字折行。
        HStack(spacing: 8) {
            configuration.label
            Button {
                HapticManager.selection()
                configuration.isOn.toggle()
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? Color.holoInkDeep : Color.holoToggleTrackOff)
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    configuration.isOn ? Color.clear : Color.holoRuleStrong,
                                    lineWidth: HoloPaperMetrics.hairline
                                )
                        )
                        .frame(width: HoloPaperMetrics.toggleWidth, height: HoloPaperMetrics.toggleHeight)
                    Circle()
                        .fill(configuration.isOn ? Color.holoToolBackground : Color.holoToggleThumbOff)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    configuration.isOn ? Color.clear : Color.holoRule,
                                    lineWidth: HoloPaperMetrics.hairline
                                )
                        )
                        .frame(width: HoloPaperMetrics.toggleThumb, height: HoloPaperMetrics.toggleThumb)
                        .padding(2)
                }
                .frame(width: HoloPaperMetrics.toggleWidth + 8, height: HoloPaperMetrics.hitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.72)
            .animation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion), value: configuration.isOn)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(configuration.isOn ? "开" : "关"))
            .accessibilityAddTraits(.isButton)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

extension ToggleStyle where Self == HoloPaperToggleStyle {
    static var holoPaper: HoloPaperToggleStyle { HoloPaperToggleStyle() }
}

/// 纸感步进器：「− 3 ＋」两个 30pt 细线圆钮（热区 44pt）+ 16pt 等宽数字。
/// 点数字可触发 onTapValue（如弹原生时间滚轮）。到边界该侧按钮禁用。
struct HoloPaperStepper: View {
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step: Int = 1
    var format: (Int) -> String = { String($0) }
    var onTapValue: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: HoloPaperMetrics.stepperGap) {
            stepButton("minus", enabled: value - step >= range.lowerBound) {
                value = max(value - step, range.lowerBound)
            }
            valueText
            stepButton("plus", enabled: value + step <= range.upperBound) {
                value = min(value + step, range.upperBound)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(Text(format(value)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + step, range.upperBound)
            case .decrement: value = max(value - step, range.lowerBound)
            @unknown default: break
            }
        }
    }

    @ViewBuilder
    private var valueText: some View {
        let label = Text(format(value))
            .font(.system(size: 16))
            .monospacedDigit()
            .foregroundStyle(Color.holoInkDeep)
        if let onTapValue {
            Button(action: onTapValue) {
                label.frame(minWidth: HoloPaperMetrics.hitTarget, minHeight: HoloPaperMetrics.hitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
        } else {
            label.frame(minWidth: 28)
        }
    }

    private func stepButton(_ systemName: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            HapticManager.selection()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(width: HoloPaperMetrics.stepperButton, height: HoloPaperMetrics.stepperButton)
                .overlay(Circle().strokeBorder(Color.holoRuleStrong, lineWidth: HoloPaperMetrics.hairline))
                .frame(width: HoloPaperMetrics.hitTarget, height: HoloPaperMetrics.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .disabled(!enabled)
    }
}

/// 纸感按钮（原型 R5 .btn / R2 .btn-ink）。一页只允许 1 个 .accent。
/// 形状规则：fillsWidth = true → 圆角矩形 10；自适应宽度 → 胶囊。
/// 与既有 HoloPrimaryButtonStyle / HoloSecondaryButtonStyle 并存，旧页面不迁移。
struct HoloPaperButtonStyle: ButtonStyle {
    enum PaperButtonKind { case accent, ink, line, danger, dangerSolid }
    enum PaperButtonSize { case regular, small }

    var kind: PaperButtonKind = .ink
    var size: PaperButtonSize = .regular
    var fillsWidth: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let height = size == .regular ? HoloPaperMetrics.regularButtonHeight : HoloPaperMetrics.smallButtonHeight
        let shape = fillsWidth
            ? AnyShape(RoundedRectangle(cornerRadius: HoloPaperMetrics.fullWidthButtonRadius, style: .continuous))
            : AnyShape(Capsule())
        configuration.label
            .font(.system(size: size == .regular ? 15.5 : 13.5, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, size == .regular ? 24 : 16)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: height)
            .foregroundStyle(foreground)
            .background(shape.fill(background))
            .overlay(shape.stroke(border, lineWidth: 0.8))
            .frame(minHeight: HoloPaperMetrics.hitTarget)
            .contentShape(Rectangle())
            .opacity(isEnabled && configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : HoloAnimation.quick, value: configuration.isPressed)
    }

    private var foreground: Color {
        guard isEnabled else { return .holoInkSoft }
        switch kind {
        case .accent: return .holoToolOnAction
        case .ink: return .holoToolBackground
        case .line: return .holoInkDeep
        case .danger: return .holoToolError
        case .dangerSolid: return .white
        }
    }

    private var background: Color {
        guard isEnabled else { return Color.holoAlmanacInk.opacity(0.08) }
        switch kind {
        case .accent: return .holoToolAction
        case .ink: return .holoInkDeep
        case .line, .danger: return .clear
        case .dangerSolid: return .holoErrorDark
        }
    }

    private var border: Color {
        guard isEnabled else { return .clear }
        switch kind {
        case .line: return .holoInkDeep
        case .danger: return .holoToolError
        default: return .clear
        }
    }
}

extension ButtonStyle where Self == HoloPaperButtonStyle {
    static var holoPaperAccent: HoloPaperButtonStyle { .init(kind: .accent) }
    static var holoPaperAccentFull: HoloPaperButtonStyle { .init(kind: .accent, fillsWidth: true) }
    static var holoPaperInk: HoloPaperButtonStyle { .init(kind: .ink) }
    static var holoPaperInkSmall: HoloPaperButtonStyle { .init(kind: .ink, size: .small) }
    static var holoPaperLine: HoloPaperButtonStyle { .init(kind: .line) }
    static var holoPaperLineSmall: HoloPaperButtonStyle { .init(kind: .line, size: .small) }
    static var holoPaperDanger: HoloPaperButtonStyle { .init(kind: .danger) }
    static var holoPaperDangerSolid: HoloPaperButtonStyle { .init(kind: .dangerSolid) }
}

/// 下划线文字链接按钮（原型 R5 .btn.txtb）：暖墨字 + 0.8pt 下划线，44pt 热区。
struct HoloTextLinkButtonStyle: ButtonStyle {
    var fontSize: CGFloat = 13.5
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .regular))
            .foregroundStyle(isEnabled ? Color.holoInkDeep : Color.holoInkSoft)
            .padding(.bottom, 1)
            .overlay(alignment: .bottom) {
                Rectangle().fill(isEnabled ? Color.holoInkDeep : Color.holoInkSoft).frame(height: 0.8)
            }
            .frame(minHeight: HoloPaperMetrics.hitTarget)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension ButtonStyle where Self == HoloTextLinkButtonStyle {
    static var holoTextLink: HoloTextLinkButtonStyle { .init() }
}

/// 下划线文字页签（原型 R2 .segt「趋势·构成·对比」式）：等宽铺满 + 整行强发丝线，选中项下划线压在线上。
struct HoloSegmentItem<SegmentKey: Hashable>: Identifiable {
    let key: SegmentKey
    let title: String
    var id: SegmentKey { key }

    init(tag: SegmentKey, title: String) {
        self.key = tag
        self.title = title
    }
}

struct HoloUnderlineSegment<SegmentKey: Hashable>: View {
    enum UnderlineSegmentStyle { case inline, compact, filled }

    let items: [HoloSegmentItem<SegmentKey>]
    @Binding var selection: SegmentKey
    var style: UnderlineSegmentStyle = .inline
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: gap) {
            ForEach(items) { item in
                Button {
                    guard selection != item.key else { return }
                    HapticManager.selection()
                    selection = item.key
                } label: {
                    label(for: item)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == item.key ? [.isButton, .isSelected] : .isButton)
            }
        }
        .animation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion), value: selection)
        .overlay(alignment: .bottom) {
            if style == .filled {
                Rectangle().fill(Color.holoRuleStrong).frame(height: HoloPaperMetrics.hairline)
            }
        }
    }

    private var gap: CGFloat {
        switch style {
        case .inline: return 20
        case .compact: return 16
        case .filled: return 0
        }
    }

    private var fontSize: CGFloat {
        switch style {
        case .inline: return 14
        case .compact: return 12
        case .filled: return 14
        }
    }

    private var bottomPadding: CGFloat {
        switch style {
        case .inline: return 4
        case .compact: return 1
        case .filled: return 0
        }
    }

    @ViewBuilder
    private func label(for item: HoloSegmentItem<SegmentKey>) -> some View {
        let isOn = selection == item.key
        Text(item.title)
            .font(.system(size: fontSize, weight: isOn ? .semibold : .regular))
            .foregroundStyle(isOn ? Color.holoInkDeep : Color.holoInkSoft)
            .padding(.vertical, style == .filled ? 9 : 0)
            .padding(.bottom, bottomPadding)
            .frame(maxWidth: style == .filled ? .infinity : nil)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.holoInkDeep)
                    .frame(height: HoloPaperMetrics.underlineThickness)
                    .opacity(isOn ? 1 : 0)
            }
            .frame(minHeight: style == .filled ? HoloPaperMetrics.hitTarget : HoloPaperMetrics.hitTarget - 20)
            .contentShape(Rectangle())
    }
}
