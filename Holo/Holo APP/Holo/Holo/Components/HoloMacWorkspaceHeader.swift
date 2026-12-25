//
//  HoloMacWorkspaceHeader.swift
//  Holo
//
//  HoloMac 全模块统一纸本单行顶栏（方向 A · 2026-12-13 东林拍板）：
//  - 配合窗口 .windowStyle(.hiddenTitleBar)，彻底取消 macOS 系统白色工具栏条；
//  - 全 9 个模块共用固定 46pt 高度、暖纸同色底、0.5pt 暖灰底线与空白区拖拽窗口能力；
//  - 提供统一标题、下划线页签、纯图标钮、轻边框按钮、无边框文字按钮及子页右侧槽位协议，
//    保证全站切换模块零高度跳动、视觉气质完全一致。
//

#if os(macOS)
import SwiftUI
import AppKit

// MARK: - 统一度量

enum HoloMacHeaderMetrics {
    /// 全模块顶栏统一高度（切模块零跳动）
    static let height: CGFloat = 46
    /// 顶栏左右内边距
    static let horizontalPadding: CGFloat = 20
    /// 隐藏系统标题栏后，侧边栏顶部为系统红黄绿交通灯留出的呼吸空间
    static let sidebarTrafficLightInset: CGFloat = 34
}

// MARK: - 窗口拖拽背景（支持按住顶栏空白处拖动窗口）

struct HoloMacWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView {
        DragNSView()
    }

    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

// MARK: - 统一纸本单行顶栏

struct HoloMacWorkspaceHeader<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    init(
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.leading = leading
        self.trailing = trailing
    }

    var body: some View {
        ZStack {
            HoloMacWindowDragArea()

            HStack(spacing: 12) {
                leading()
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, HoloMacHeaderMetrics.horizontalPadding)
        }
        .frame(maxWidth: .infinity)
        .frame(height: HoloMacHeaderMetrics.height)
        .background(Color.holoToolBackground)
        .overlay(alignment: .bottom) {
            HoloHairlineDivider()
        }
    }
}

extension HoloMacWorkspaceHeader where Trailing == EmptyView {
    init(@ViewBuilder leading: @escaping () -> Leading) {
        self.leading = leading
        self.trailing = { EmptyView() }
    }
}

// MARK: - 顶栏标题

struct HoloMacHeaderTitle: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.holoToolText)
                .lineLimit(1)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - 顶栏轻量下划线页签（任务 / 财务 / 习惯共用）

struct HoloMacHeaderUnderlineTabs<HeaderTabID: Hashable>: View {
    let items: [(item: HeaderTabID, title: String)]
    @Binding var selection: HeaderTabID
    var accessibilityIdPrefix: String? = nil

    @State private var hoveredTab: HeaderTabID?

    var body: some View {
        HStack(spacing: 20) {
            ForEach(items, id: \.item) { entry in
                let isSelected = selection == entry.item
                let isHovered = hoveredTab == entry.item
                Button {
                    selection = entry.item
                } label: {
                    Text(entry.title)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                        .foregroundColor(
                            isSelected || isHovered ? .holoToolText : .holoToolTextSecondary
                        )
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 2)
                        .frame(height: HoloMacHeaderMetrics.height)
                        .overlay(alignment: .bottom) {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(Color.holoToolText)
                                    .frame(height: 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering {
                        hoveredTab = entry.item
                    } else if hoveredTab == entry.item {
                        hoveredTab = nil
                    }
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier(
                    accessibilityIdPrefix.map { "\($0).\(entry.title)" } ?? ""
                )
            }
        }
    }
}

// MARK: - 顶栏纯图标按钮（搜索 / 更多 / 侧栏 / 关闭）

struct HoloMacHeaderIconButton: View {
    let systemName: String
    let title: String
    var isActive: Bool = false
    var accessibilityId: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(isActive || isHovered ? .holoToolText : .holoToolTextSecondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? Color.holoToolInset : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityId ?? "")
    }
}

// MARK: - 顶栏轻边框纸本动作按钮（如「记一句 / 问 Holo」「新建纪念日」）

struct HoloMacHeaderActionButton: View {
    let title: String
    var systemName: String? = nil
    var accessibilityId: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemName {
                    Image(systemName: systemName)
                        .font(.system(size: 12, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(.holoToolText)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? Color.holoToolInset : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityId ?? "")
    }
}

// MARK: - 顶栏无边框轻量图文按钮（如「随机漫步」「找日期」「记忆」）

struct HoloMacHeaderGhostButton: View {
    let title: String
    var systemName: String? = nil
    var foregroundColor: Color = .holoToolTextSecondary
    var accessibilityId: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemName {
                    Image(systemName: systemName)
                        .font(.system(size: 12, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(isHovered ? .holoToolText : foregroundColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? Color.holoToolInset : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityId ?? "")
    }
}

// MARK: - 子页右侧槽位 Preference（让多页签模块的子页将操作注入到父级统一顶栏右侧）

struct HoloMacHeaderTrailingPayload: Equatable {
    let token: AnyHashable
    let content: () -> AnyView

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.token == rhs.token
    }
}

struct HoloMacHeaderTrailingPreferenceKey: PreferenceKey {
    static let defaultValue: HoloMacHeaderTrailingPayload? = nil

    static func reduce(value: inout HoloMacHeaderTrailingPayload?, nextValue: () -> HoloMacHeaderTrailingPayload?) {
        if let next = nextValue() {
            value = next
        }
    }
}

extension View {
    /// 子页面向最近的 HoloMacWorkspaceHeaderContainer 声明顶栏右侧动作（替代系统 .toolbar）
    func holoMacHeaderTrailing<Content: View>(
        token: AnyHashable = "default",
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        preference(
            key: HoloMacHeaderTrailingPreferenceKey.self,
            value: HoloMacHeaderTrailingPayload(token: token) { AnyView(content()) }
        )
    }
}

/// 宿主容器：自动承接子页面通过 `.holoMacHeaderTrailing(...)` 注入的右侧动作，渲染统一单行纸本顶栏
struct HoloMacWorkspaceHeaderContainer<Leading: View, FallbackTrailing: View, Content: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let fallbackTrailing: () -> FallbackTrailing
    @ViewBuilder let content: () -> Content

    @State private var childTrailing: HoloMacHeaderTrailingPayload?

    var body: some View {
        VStack(spacing: 0) {
            HoloMacWorkspaceHeader(leading: leading) {
                if let childTrailing {
                    childTrailing.content()
                } else {
                    fallbackTrailing()
                }
            }

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onPreferenceChange(HoloMacHeaderTrailingPreferenceKey.self) { payload in
            childTrailing = payload
        }
    }
}

// MARK: - 双栏左列选中高亮（个人 / 设置等双栏纸本页统一复用）

extension View {
    /// macOS 双栏左列选中态：暖纸柔和底 + 左侧 2.5pt 朱砂竖条，与侧边栏选中语言一致
    func holoMacSplitRowSelected(_ isSelected: Bool) -> some View {
        self
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.holoToolInset : Color.clear)
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 1.25)
                        .fill(Color.holoToolAction)
                        .frame(width: 2.5)
                        .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, -8)
    }
}
#endif
