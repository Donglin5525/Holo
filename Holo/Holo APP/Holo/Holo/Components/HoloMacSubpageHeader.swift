//
//  HoloMacSubpageHeader.swift
//  Holo
//
//  macOS 模块内「推入子页」统一纸本子页头（2026-12-15 Mac 全页面调性统一）
//
//  病灶：子页沿用 iOS 的 navigationTitle + .toolbar。Mac 主窗口隐藏了系统标题栏，
//  子页一推入就会长出一条系统工具栏，把模块的纸本顶栏（含财务五页签等）整条盖住，
//  返回钮和「⋯」挤到红黄绿灯旁，进了子页连页签都切不了。
//
//  做法：子页隐藏窗口工具栏，在内容顶部画一行 40pt 子页头（返回 + 标题 + 右侧动作），
//  与任务页 TaskMacSubHeader 同高、同底线、同字号；模块顶栏留在上方不动。
//  ⌘[ 返回（macOS 通行的「后退」快捷键）。iOS / iPadOS 完全不受影响（修饰器原样透传）。
//

import SwiftUI

extension View {
    /// macOS：把当前推入子页的系统工具栏换成纸本子页头；其它平台原样返回。
    /// - Parameters:
    ///   - title: 子页标题
    ///   - trailing: 子页头右侧动作（原 `.toolbar` 里的按钮 / 菜单迁到这里）
    func holoMacSubpage<Trailing: View>(
        _ title: String,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) -> some View {
        modifier(HoloMacSubpageModifier(title: title, trailing: trailing))
    }

    /// 无右侧动作的推入子页
    func holoMacSubpage(_ title: String) -> some View {
        holoMacSubpage(title) { EmptyView() }
    }

    /// macOS 弹层：自带 NavigationStack 的弹层在 Mac 上会画一条系统灰色标题栏 + 底部白色按钮条，
    /// 与下方纸底断成三截。这里隐藏弹层工具栏，改画与「记一笔」同款的纸本弹层头
    /// （左 ✕ 关闭 / 居中标题 / 右侧动作，Esc 关闭）。其它平台原样返回。
    /// - Parameters:
    ///   - onClose: nil = 用 `@Environment(\.dismiss)` 关闭
    ///   - trailing: 原 `.toolbar` 的确认类动作（「保存」「完成」等真有语义的按钮）
    func holoMacSheetHeader<Trailing: View>(
        _ title: String,
        onClose: (() -> Void)? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) -> some View {
        modifier(HoloMacSheetHeaderModifier(title: title, onClose: onClose, trailing: trailing))
    }

    /// 只有关闭、没有确认动作的弹层（原「完成」只是关掉的，Mac 上由 ✕ / Esc 承担）
    func holoMacSheetHeader(_ title: String, onClose: (() -> Void)? = nil) -> some View {
        holoMacSheetHeader(title, onClose: onClose) { EmptyView() }
    }
}

private struct HoloMacSheetHeaderModifier<Trailing: View>: ViewModifier {
    let title: String
    let onClose: (() -> Void)?
    let trailing: () -> Trailing

    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HoloMacSheetHeaderBar(
                title: title,
                onClose: { (onClose ?? { dismiss() })() },
                trailing: trailing
            )
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.holoToolBackground)
        .toolbar(.hidden, for: .windowToolbar)
        #else
        content
        #endif
    }
}

private struct HoloMacSubpageModifier<Trailing: View>: ViewModifier {
    let title: String
    let trailing: () -> Trailing

    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HoloMacSubpageHeader(title: title, onBack: { dismiss() }, trailing: trailing)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.holoToolBackground)
        .toolbar(.hidden, for: .windowToolbar)
        .navigationBarBackButtonHidden(true)
        #else
        content
        #endif
    }
}

#if os(macOS)
/// 子页头本体：也可在不走 NavigationStack 推入、但需要同款「返回 + 标题」的地方直接使用
struct HoloMacSubpageHeader<Trailing: View>: View {
    let title: String
    let onBack: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
            HoloMacHeaderIconButton(
                systemName: "chevron.left",
                title: String(localized: "返回"),
                accessibilityId: "mac.subpage.back",
                action: onBack
            )
            .keyboardShortcut("[", modifiers: .command)

            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.holoToolText)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: HoloSpacing.sm)

            trailing()
        }
        .padding(.leading, 12)
        .padding(.trailing, HoloMacHeaderMetrics.horizontalPadding)
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        .background(Color.holoToolBackground)
        .overlay(alignment: .bottom) { HoloHairlineDivider() }
    }
}

/// 顶栏 / 子页头「⋯ 更多」菜单的统一图标（与 HoloMacHeaderIconButton 同尺寸同色）
struct HoloMacHeaderMenuGlyph: View {
    var systemName: String = "ellipsis"

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundColor(.holoToolTextSecondary)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
    }
}

extension View {
    /// 顶栏内 Menu 的统一外观：无系统按钮底、无下拉三角
    func holoMacHeaderMenuStyle(help: String = String(localized: "更多")) -> some View {
        self
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(help)
    }
}

/// 弹层头本体：48pt，左 ✕、居中标题、右侧动作，底部发丝线（与 HoloSheetScaffold 的 iOS 弹层头同构）
struct HoloMacSheetHeaderBar<Trailing: View>: View {
    let title: String
    let onClose: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.holoToolText)
                .lineLimit(1)
                .padding(.horizontal, 96)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 8) {
                HoloMacHeaderIconButton(
                    systemName: "xmark",
                    title: String(localized: "关闭"),
                    accessibilityId: "mac.sheet.close",
                    action: onClose
                )
                .keyboardShortcut(.cancelAction)
                Spacer(minLength: 8)
                trailing()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .frame(maxWidth: .infinity)
        .background(Color.holoToolBackground)
        .overlay(alignment: .bottom) { HoloHairlineDivider() }
    }
}

/// 弹层头右侧主动作（「保存」「完成」）：暖墨实底小按钮，⌘↩ 触发；禁用时降为描边灰
struct HoloMacSheetPrimaryButton: View {
    let title: String
    var isEnabled: Bool = true
    var accessibilityId: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(isEnabled ? .holoToolBackground : .holoToolTextSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isEnabled ? Color.holoToolText : Color.holoToolInset)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .keyboardShortcut(.defaultAction)
        .help(title)
        .accessibilityIdentifier(accessibilityId ?? "")
    }
}
#endif
