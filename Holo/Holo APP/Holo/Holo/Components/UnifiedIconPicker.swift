//
//  UnifiedIconPicker.swift
//  Holo
//
//  用户自建实体统一图标选择器（习惯/财务项目/记账分类共用）。
//  - UnifiedIconGrid：双页签网格内容（经典单色精选 + Emoji 库），可直接嵌入 Form 或弹层
//  - UnifiedIconPickerSheet：sheet 弹层壳，选完即关；footer 插槽供模块附加常驻内容（如习惯色点行）
//  经典页磁贴 52pt + 标签，整体热区 ≥ 44pt；当前图标不在精选集且非 emoji 时顶部单独展示（存量兜底）
//

import SwiftUI

// MARK: - 网格内容

struct UnifiedIconGrid: View {

    /// 当前已选图标（传实际展示值，用于高亮与页签落点）
    var currentIcon: String

    /// 选中回调；是否关闭容器由调用方决定
    let onSelect: (String) -> Void

    /// Emoji 页最大高度。嵌入 Form/List 行时必须给定（行对 ScrollView 的高度提议无界，
    /// 几千个 emoji 会被全量展开渲染）；放在 sheet 壳等有界容器里传 nil 即可
    var emojiPaneMaxHeight: CGFloat? = nil

    enum PickerTab: String, CaseIterable, Identifiable {
        case classic
        case emoji = "Emoji"
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .classic: String(localized: "经典")
            case .emoji: "Emoji"
            }
        }
    }

    @State private var tab: PickerTab

    init(currentIcon: String, emojiPaneMaxHeight: CGFloat? = nil, onSelect: @escaping (String) -> Void) {
        self.currentIcon = currentIcon
        self.emojiPaneMaxHeight = emojiPaneMaxHeight
        self.onSelect = onSelect
        self._tab = State(initialValue: EmojiCatalog.isEmojiIcon(currentIcon) ? .emoji : .classic)
    }

    /// 自适应列宽：iPhone 竖屏自然 5 列，iPad 宽屏/分屏自动扩展至 7–10 列，避免宽屏下图标磁贴被拉稀
    private let columns = [GridItem(.adaptive(minimum: 56, maximum: 72), spacing: 12)]

    /// 当前图标既不是 emoji 也不在精选集（存量未收录 SF Symbol / 历史资产），顶部单独展示避免「看不见自己选了什么」
    private var resolvedCurrentIcon: String {
        UnifiedIconCatalog.resolvedIconName(currentIcon)
    }

    private var needsFallback: Bool {
        !resolvedCurrentIcon.isEmpty
            && !EmojiCatalog.isEmojiIcon(resolvedCurrentIcon)
            && !UnifiedIconCatalog.contains(resolvedCurrentIcon)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("图标类型", selection: $tab) {
                ForEach(PickerTab.allCases) { tab in
                    Text(tab.displayName).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, HoloSpacing.sm)

            if tab == .emoji {
                if let maxHeight = emojiPaneMaxHeight {
                    // 限高嵌入场景：底部渐隐提示下方还能滚，否则最后一行磁贴被拦腰裁切像到底了
                    emojiGrid
                        .frame(maxHeight: maxHeight)
                        .mask(
                            VStack(spacing: 0) {
                                Rectangle()
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 28)
                            }
                        )
                } else {
                    emojiGrid
                }
            } else {
                classicGrid
            }
        }
    }

    private var emojiGrid: some View {
        EmojiCatalogGrid(currentIcon: currentIcon, embedded: emojiPaneMaxHeight != nil) { emoji in
            onSelect(emoji)
        }
    }

    // MARK: 经典页

    private var classicGrid: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: HoloSpacing.xl, pinnedViews: []) {
                if needsFallback {
                    VStack(alignment: .leading, spacing: HoloSpacing.md) {
                        sectionHeader(title: String(localized: "当前图标"), icon: "circle.dashed")
                        LazyVGrid(columns: columns, spacing: 10) {
                            iconCell(name: resolvedCurrentIcon, label: String(localized: "当前"), isAsset: UnifiedIconCatalog.isAssetIcon(resolvedCurrentIcon))
                        }
                    }
                }

                ForEach(UnifiedIconCatalog.sections) { section in
                    VStack(alignment: .leading, spacing: HoloSpacing.md) {
                        sectionHeader(title: section.title, icon: section.icon)
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(section.items) { item in
                                iconCell(name: item.name, label: item.label, isAsset: item.isAsset)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, HoloSpacing.md)
        }
    }

    private func sectionHeader(title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(.holoPrimary)
            Text(title)
                .font(.holoLabel)
                .foregroundColor(.holoTextSecondary)
        }
    }

    private func iconCell(name: String, label: String, isAsset: Bool) -> some View {
        let isSelected = resolvedCurrentIcon == name
        return Button {
            onSelect(name)
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: HoloRadius.md)
                        .fill(isSelected ? Color.holoPrimary.opacity(0.14) : Color.holoCardBackground)
                        .frame(width: 52, height: 52)

                    entityIconGlyph(name, size: 25, color: isSelected ? .holoPrimary : .holoTextPrimary)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: HoloRadius.md)
                        .stroke(isSelected ? Color.holoPrimary : Color.holoBorder, lineWidth: isSelected ? 2 : 1)
                )

                Text(label)
                    .font(.system(size: 10))
                    .foregroundColor(.holoTextSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

// MARK: - 弹层壳

/// 图标选择 sheet：选中即回调并关闭；`footer` 为常驻底部区（如习惯的 12 色点行），默认无
struct UnifiedIconPickerSheet<Footer: View>: View {

    var currentIcon: String
    let onSelect: (String) -> Void
    @ViewBuilder let footer: () -> Footer

    @Environment(\.dismiss) private var dismiss

    init(
        currentIcon: String,
        onSelect: @escaping (String) -> Void,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.currentIcon = currentIcon
        self.onSelect = onSelect
        self.footer = footer
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                UnifiedIconGrid(currentIcon: currentIcon) { icon in
                    onSelect(icon)
                    dismiss()
                }
                footer()
            }
            .background(Color.holoToolBackground)
            .navigationTitle("选择图标")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)
                    }
                    .accessibilityLabel(Text("关闭"))
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

extension UnifiedIconPickerSheet where Footer == EmptyView {
    init(currentIcon: String, onSelect: @escaping (String) -> Void) {
        self.init(currentIcon: currentIcon, onSelect: onSelect) { EmptyView() }
    }
}

// MARK: - 统一 12 色纸本双模调色盘（iPhone 6×2 / iPad 宽屏自适应不拉稀）

/// 全 App 实体共用的 12 色精选双模调色盘网格。
/// - iPhone 紧凑宽：固定 6 列 × 2 行，左右饱满对齐；
/// - iPad 常规宽 / 分屏：自适应列宽（42–50pt），宽屏下 12 色舒展排布、绝不拉出巨型空隙；
/// - 每个色点保底 44pt 触控热区，附中文色名无障碍标签。
struct HoloColorPaletteGrid: View {
    let selectedHex: String
    var dotSize: CGFloat = 34
    let onSelect: (String) -> Void

    #if canImport(UIKit)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private var columns: [GridItem] {
        #if canImport(UIKit)
        if horizontalSizeClass == .regular {
            return [GridItem(.adaptive(minimum: max(dotSize + 10, 44), maximum: 52), spacing: 10)]
        }
        #endif
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)
    }

    var body: some View {
        let normalizedSelected = HoloEntityPalette.normalizedHex(selectedHex)
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(HoloEntityPalette.swatches) { swatch in
                let isSelected = normalizedSelected == swatch.lightHex
                Button {
                    HapticManager.selection()
                    onSelect(swatch.lightHex)
                } label: {
                    ZStack {
                        Circle()
                            .fill(swatch.color)
                            .frame(width: dotSize, height: dotSize)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: max(12, dotSize * 0.4), weight: .bold))
                                .foregroundColor(.white)
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(swatch.name))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

#Preview {
    UnifiedIconPickerSheet(currentIcon: "figure.run") { _ in }
}
