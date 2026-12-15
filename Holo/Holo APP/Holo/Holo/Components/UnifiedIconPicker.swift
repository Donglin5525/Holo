//
//  UnifiedIconPicker.swift
//  Holo
//
//  用户自建实体统一图标选择器（习惯/财务项目/记账分类共用）。
//  - UnifiedIconPickerContent：选择页主体（大预览 + 分组标签 + 单组网格），推入页与弹层壳共用
//  - UnifiedIconPickerPage：推入形态（分类表单这类本身已是弹层的场景，按口径推入不叠第二抽屉）
//  - UnifiedIconPickerSheet：sheet 弹层壳；footer 插槽供模块附加常驻内容（如习惯色点行）
//  一次只看一组：经典精选 12 组 + Emoji 库 9 组收进一排可横滑标签，点标签切组（2026-12-13 重设计；
//  页内左右滑切组已试过自定义手势与原生翻页两版，快速连滑均不稳，故不采用）。
//

import SwiftUI

// MARK: - 分组

struct UnifiedIconGroup: Identifiable {
    struct Icon: Identifiable {
        let name: String
        let label: String
        var id: String { name }
    }

    let id: String
    let title: String
    let icons: [Icon]
    /// Emoji 库分组：排在经典分组之后、与经典分组之间带分隔线；支持关键词搜索
    let isEmoji: Bool
    /// 由当前图标兜底生成的「当前图标」组（存量未收录图标）
    var isFallback: Bool = false
}

extension UnifiedIconGroup {
    /// 完整分组列表：[当前图标（仅未收录时）] + 最近使用（仅有记录时）+ 经典 12 组 + Emoji 9 组。
    /// `currentIcon` 传实际展示值；找不到归属时置顶一个单图标组，保证「看得见自己选了什么」。
    static func resolve(currentIcon: String, recentEmojis: [String] = EmojiCatalog.loadRecent()) -> [UnifiedIconGroup] {
        let resolved = UnifiedIconCatalog.resolvedIconName(currentIcon)
        let isEmoji = EmojiCatalog.isEmojiIcon(resolved)

        let isCurated = isEmoji
            ? EmojiCatalog.categories.contains { $0.emojis.contains(resolved) }
            : UnifiedIconCatalog.contains(resolved)
        var groups: [UnifiedIconGroup] = []
        if !resolved.isEmpty, !isCurated {
            groups.append(UnifiedIconGroup(
                id: "fallback", title: String(localized: "当前图标"),
                icons: [.init(name: resolved, label: String(localized: "当前"))],
                isEmoji: isEmoji, isFallback: true
            ))
        }
        if !recentEmojis.isEmpty {
            groups.append(UnifiedIconGroup(
                id: "recent", title: String(localized: "最近使用"),
                icons: recentEmojis.map { .init(name: $0, label: $0) }, isEmoji: true
            ))
        }
        groups += UnifiedIconCatalog.sections.map {
            UnifiedIconGroup(id: $0.id, title: $0.title,
                             icons: $0.items.map { .init(name: $0.name, label: $0.label) }, isEmoji: false)
        }
        groups += EmojiCatalog.categories.enumerated().map { index, category in
            UnifiedIconGroup(id: "emoji-\(index)", title: category.title,
                             icons: category.emojis.map { .init(name: $0, label: $0) }, isEmoji: true)
        }
        return groups
    }

    /// 图标的中文名（经典精选）；emoji 与未收录图标返回 nil
    static func label(for iconName: String) -> String? {
        let resolved = UnifiedIconCatalog.resolvedIconName(iconName)
        return UnifiedIconCatalog.sections
            .flatMap(\.items)
            .first { $0.name == resolved }?
            .label
    }
}

/// 表单里的图标入口行：当前图标徽章 + 图标名（由外层 NavigationLink 补箭头）
struct UnifiedIconEntryRow: View {
    let iconName: String
    let color: Color

    /// 行内显示名：精选图标中文名 → emoji → 未收录的图标（存量自绘资产等，没有可读名）
    static func displayName(for iconName: String) -> String {
        let resolved = UnifiedIconCatalog.resolvedIconName(iconName)
        if let label = UnifiedIconGroup.label(for: resolved) { return label }
        return EmojiCatalog.isEmojiIcon(resolved)
            ? String(localized: "Emoji")
            : String(localized: "当前图标")
    }

    var body: some View {
        HStack(spacing: HoloSpacing.md) {
            CategoryIconBadge(iconName: iconName, color: color, diameter: 36)
            Text(Self.displayName(for: iconName))
                .foregroundColor(.holoTextPrimary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("图标"))
        .accessibilityValue(Text(Self.displayName(for: iconName)))
    }
}

// MARK: - 选择页主体

struct UnifiedIconPickerContent<Footer: View>: View {

    /// 当前已选图标（传实际展示值，含默认回退）
    var currentIcon: String
    /// 预览与选中态的着色（分类/习惯传实体色；无实体色的场景用品牌色）
    var tint: Color
    /// 选中回调；是否关闭容器由调用方决定
    let onSelect: (String) -> Void
    @ViewBuilder let footer: () -> Footer

    @State private var selectedGroupID: String
    @State private var searchText = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)

    init(
        currentIcon: String,
        tint: Color = .holoPrimary,
        onSelect: @escaping (String) -> Void,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.currentIcon = currentIcon
        self.tint = tint
        self.onSelect = onSelect
        self.footer = footer
        // 默认落在当前图标所在组；当前图标未收录时落在置顶的「当前图标」组
        let resolved = UnifiedIconCatalog.resolvedIconName(currentIcon)
        let owner = UnifiedIconGroup.resolve(currentIcon: currentIcon, recentEmojis: [])
            .first { $0.icons.contains { $0.name == resolved } }
        _selectedGroupID = State(initialValue: owner?.id ?? UnifiedIconCatalog.sections[0].id)
    }

    private var groups: [UnifiedIconGroup] { UnifiedIconGroup.resolve(currentIcon: currentIcon) }

    private var selectedGroup: UnifiedIconGroup {
        // 组列表在会话内稳定，选中组越界（如最近使用被清空）时回到首组
        groups.first { $0.id == selectedGroupID } ?? groups[0]
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleIcons: [UnifiedIconGroup.Icon] {
        guard selectedGroup.isEmoji, !trimmedQuery.isEmpty else { return selectedGroup.icons }
        return EmojiCatalog.search(matching: trimmedQuery).map { .init(name: $0, label: $0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            preview
            groupChips
            if selectedGroup.isEmoji {
                emojiSearchBar
            }
            iconGrid
            footer()
        }
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        .background(Color.holoToolBackground)
    }

    // MARK: 大预览

    private var preview: some View {
        let resolved = UnifiedIconCatalog.resolvedIconName(currentIcon)
        // 当前图标所属组（切到别的组浏览时，预览仍指向已选图标自己的组）
        let owner = groups.first { $0.icons.contains { $0.name == resolved } }
        let label = owner?.isEmoji == false ? owner?.icons.first { $0.name == resolved }?.label : nil
        return HStack(spacing: HoloSpacing.lg) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.14))
                    .frame(width: 84, height: 84)
                glyph(resolved, size: 42, color: tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let label, !label.isEmpty {
                    Text(label)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(.holoToolText)
                }
                Text(owner?.title ?? "")
                    .font(.system(size: 14))
                    .foregroundColor(.holoToolTextSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, HoloSpacing.sm + 4)
        .padding(.bottom, HoloSpacing.md + 2)
        .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(label.map { "\($0)，\(owner?.title ?? "")" } ?? (owner?.title ?? "")))
    }

    // MARK: 分组标签

    private var groupChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            ScrollViewReader { proxy in
                HStack(spacing: 8) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        if group.isEmoji, !groups[..<index].contains { $0.isEmoji } {
                            Rectangle()
                                .fill(Color.holoToolBorder)
                                .frame(width: 1, height: 20)
                        }
                        groupChip(group)
                            .id(group.id)
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, 2)
                .onAppear { proxy.scrollTo(selectedGroupID, anchor: .center) }
                .onChange(of: selectedGroupID) { _, id in
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
        .padding(.bottom, HoloSpacing.sm + 4)
    }

    private func groupChip(_ group: UnifiedIconGroup) -> some View {
        let isSelected = group.id == selectedGroupID
        return Button {
            searchText = ""
            withAnimation(HoloAnimation.snappy) { selectedGroupID = group.id }
        } label: {
            Text(group.title)
                .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected
                    ? (group.isEmoji ? Color.holoToolText : Color.holoToolBackground)
                    : Color.holoToolText)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .frame(minHeight: 36)
                .background(
                    Capsule().fill(isSelected
                        ? (group.isEmoji ? Color.holoToolInset : Color.holoToolText)
                        : Color.holoToolSurface)
                )
                .overlay(
                    Capsule().stroke(
                        isSelected
                            ? (group.isEmoji ? tint : Color.holoToolText)
                            : Color.holoToolBorder,
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Emoji 搜索

    private var emojiSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .holoIconSize(.sm)
                .foregroundColor(.holoToolTextSecondary)
            TextField(String(localized: "搜索 Emoji"), text: $searchText)
                .font(.system(size: 15))
                .foregroundColor(.holoToolText)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .background(RoundedRectangle(cornerRadius: HoloRadius.md).fill(Color.holoToolInset))
        .padding(.horizontal, HoloSpacing.page)
        .padding(.bottom, HoloSpacing.sm + 4)
    }

    // MARK: 图标网格

    /// 当前分组的图标网格（单页纵向滚动；分组切换只走顶部标签，不在页内叠加横向手势）
    private var iconGrid: some View {
        ScrollView(showsIndicators: false) { grid(visibleIcons) }
    }

    private func grid(_ icons: [UnifiedIconGroup.Icon]) -> some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(icons) { icon in
                iconTile(icon)
            }
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, 8)
        .padding(.bottom, HoloSpacing.lg)
    }

    private func iconTile(_ icon: UnifiedIconGroup.Icon) -> some View {
        let isSelected = UnifiedIconCatalog.resolvedIconName(currentIcon) == icon.name
        let shape = RoundedRectangle(cornerRadius: HoloRadius.lg)
        return Button {
            HapticManager.selection()
            if EmojiCatalog.isEmojiIcon(icon.name) {
                EmojiCatalog.pushRecent(icon.name)
            }
            onSelect(icon.name)
        } label: {
            ZStack {
                shape.fill(isSelected ? tint.opacity(0.16) : Color.holoToolInset)
                shape.stroke(isSelected ? tint : Color.clear, lineWidth: 1.5)
                glyph(icon.name, size: 26, color: isSelected ? tint : Color.holoToolText)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 56)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(icon.label))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// emoji 走彩色文本（与 EmojiCatalogGrid 同写法），其余走统一线性渲染
    @ViewBuilder
    private func glyph(_ name: String, size: CGFloat, color: Color) -> some View {
        if EmojiCatalog.isEmojiIcon(name) {
            Text(name)
                .font(.system(size: size))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        } else {
            entityIconGlyph(name, size: size, color: color)
        }
    }
}

extension UnifiedIconPickerContent where Footer == EmptyView {
    init(currentIcon: String, tint: Color = .holoPrimary, onSelect: @escaping (String) -> Void) {
        self.init(currentIcon: currentIcon, tint: tint, onSelect: onSelect) { EmptyView() }
    }
}

// MARK: - 推入页

/// 推入形态的选择页：调用方用 NavigationLink 推入 `UnifiedIconPickerRoute.iconPicker`；
/// 右上「完成」返回上一页，选中结果通过 `onSelect` 实时回写。
struct UnifiedIconPickerPage: View {
    var currentIcon: String
    var tint: Color
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        UnifiedIconPickerContent(currentIcon: currentIcon, tint: tint, onSelect: onSelect)
            .navigationTitle("选择图标")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：推入子页头（「完成」= 返回上一页，由 ‹ 返回承担）
            .holoMacSubpage(String(localized: "选择图标"))
            #else
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("iconPicker.done")
                }
            }
            #endif
    }
}

enum UnifiedIconPickerRoute: Hashable {
    case iconPicker
}

// MARK: - 弹层壳

/// 图标选择 sheet：选完即回调；`footer` 为常驻底部区（如习惯的 12 色点行），默认无
struct UnifiedIconPickerSheet<Footer: View>: View {

    var currentIcon: String
    var tint: Color
    let onSelect: (String) -> Void
    @ViewBuilder let footer: () -> Footer

    @Environment(\.dismiss) private var dismiss

    init(
        currentIcon: String,
        tint: Color = .holoPrimary,
        onSelect: @escaping (String) -> Void,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.currentIcon = currentIcon
        self.tint = tint
        self.onSelect = onSelect
        self.footer = footer
    }

    var body: some View {
        NavigationStack {
            UnifiedIconPickerContent(currentIcon: currentIcon, tint: tint,
                                     onSelect: { icon in
                                         onSelect(icon)
                                         dismiss()
                                     }, footer: footer)
                .navigationTitle("选择图标")
                #if canImport(UIKit)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                #if os(macOS)
                // Mac：纸本弹层头（只有关闭）
                .holoMacSheetHeader(String(localized: "选择图标"))
                #else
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
                #endif
        }
        .holoSheetShell()
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

extension UnifiedIconPickerSheet where Footer == EmptyView {
    init(currentIcon: String, tint: Color = .holoPrimary, onSelect: @escaping (String) -> Void) {
        self.init(currentIcon: currentIcon, tint: tint, onSelect: onSelect) { EmptyView() }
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
    UnifiedIconPickerSheet(currentIcon: "finance_coffee") { _ in }
}
