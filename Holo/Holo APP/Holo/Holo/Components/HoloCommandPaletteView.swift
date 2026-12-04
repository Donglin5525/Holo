//
//  HoloCommandPaletteView.swift
//  Holo
//
//  iPadOS 纸本工作台 v3：全局快速命令面板（⌘K）
//  支持模糊过滤跳转任意模块、快速新建、当前模块搜索与侧边栏开关。
//
//  macOS 桌面增强（2026-12-05）：↑↓ 在结果间移动、回车执行当前选中项、首项默认选中——
//  命令面板是键盘优先的入口，不能只能用鼠标点；条目收成单行（分类退到右侧灰字）。
//  iPad 版的形态（双行条目、遮罩浓度、间距）逐字保留。
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct HoloCommandPaletteView: View {

    struct CommandItem: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let shortcutHint: String?
        let keywords: [String]
        let action: () -> Void
    }

    let onSelectDestination: (HoloSidebarDestination) -> Void
    let onToggleSidebar: () -> Void
    let onDismiss: () -> Void

    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    /// macOS：键盘选中项在过滤结果里的下标（输入变化回到首项）
    @State private var selectionIndex = 0
    #if os(macOS)
    @State private var arrowKeyMonitor: Any?
    #endif

    private var allItems: [CommandItem] {
        var items: [CommandItem] = [
            CommandItem(
                id: "action.new",
                title: String(localized: "在当前模块新建 / 记一笔"),
                subtitle: String(localized: "快捷动作"),
                icon: "plus",
                shortcutHint: "⌘N",
                keywords: ["新建", "记一笔", "记账", "任务", "想法", "new", "add"],
                action: {
                    onDismiss()
                    HoloShortcutBus.shared.post(.newItemAtCurrentModule)
                }
            ),
            CommandItem(
                id: "action.search",
                title: String(localized: "在当前模块搜索"),
                subtitle: String(localized: "快捷动作"),
                icon: "magnifyingglass",
                shortcutHint: "⌘F",
                keywords: ["搜索", "查找", "search", "find"],
                action: {
                    onDismiss()
                    HoloShortcutBus.shared.post(.searchInCurrentModule)
                }
            ),
            CommandItem(
                id: "action.sidebar",
                title: String(localized: "展开 / 收起侧边栏"),
                subtitle: String(localized: "窗口与布局"),
                icon: "sidebar.left",
                shortcutHint: "⌘⌥S",
                keywords: ["侧边栏", "收起", "展开", "sidebar"],
                action: {
                    onDismiss()
                    onToggleSidebar()
                }
            )
        ]

        for dest in HoloSidebarDestination.platformCases {
            let hint: String? = dest.shortcutNumber.map { "⌘\($0)" } ?? (dest == .settings ? "⌘," : nil)
            items.append(
                CommandItem(
                    id: "nav.\(dest.rawValue)",
                    title: String(localized: "前往 ") + dest.title,
                    subtitle: String(localized: "模块导航"),
                    icon: dest.icon,
                    shortcutHint: hint,
                    keywords: [dest.title, dest.rawValue],
                    action: {
                        onDismiss()
                        onSelectDestination(dest)
                    }
                )
            )
        }
        return items
    }

    private var filteredItems: [CommandItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return allItems }
        return allItems.filter { item in
            item.title.lowercased().contains(trimmed)
                || item.subtitle.lowercased().contains(trimmed)
                || item.keywords.contains(where: { $0.lowercased().contains(trimmed) })
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            scrim
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

            VStack(spacing: 0) {
                searchHeader
                HoloHairlineDivider()
                commandList
            }
            .frame(maxWidth: 540)
            .holoSurface(.floating)
            .padding(.horizontal, HoloSpacing.md)
            .padding(.top, 64)
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isSearchFocused = true
            }
        }
        .accessibilityIdentifier("holo.commandPalette")
        #if os(macOS)
        // 输入变化后结果列表整体换了一批：选中项回到首项
        .onChange(of: query) { _, _ in
            selectionIndex = 0
        }
        .onAppear {
            installArrowKeyMonitor()
        }
        .onDisappear {
            if let monitor = arrowKeyMonitor {
                NSEvent.removeMonitor(monitor)
                arrowKeyMonitor = nil
            }
        }
        #endif
    }

    #if os(macOS)
    /// ↑↓ 移动选中项。输入框自己会消费方向键（挪焦点），onMoveCommand 收不到，
    /// 只能在事件到达控件之前接住。只拦不带修饰键的方向键，不碰输入法组字与 ⌘ 组合键。
    private func installArrowKeyMonitor() {
        arrowKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
                return event
            }
            switch event.keyCode {
            case 125:  // ↓
                moveSelection(1)
                return nil
            case 126:  // ↑
                moveSelection(-1)
                return nil
            default:
                return event
            }
        }
    }
    #endif

    /// 面板背后的压暗层
    private var scrim: Color {
        #if os(macOS)
        // 深色纸底下 28% 的黑几乎看不出层次；桌面端加深到足以把注意力收进面板
        return Color.black.opacity(0.5)
        #else
        return Color.black.opacity(0.28)
        #endif
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)

            TextField(String(localized: "跳转模块、新建记录或搜索…"), text: $query)
                .font(.system(size: 15))
                .foregroundColor(.holoToolText)
                .focused($isSearchFocused)
                .submitLabel(.go)
                .onSubmit {
                    #if os(macOS)
                    runSelectedItem()
                    #else
                    filteredItems.first?.action()
                    #endif
                }
                .accessibilityIdentifier("commandPalette.input")

            Button(action: onDismiss) {
                Text("Esc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(Color.holoToolBorder, lineWidth: 0.5)
                    )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
            .accessibilityLabel(String(localized: "关闭命令面板"))
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.vertical, 14)
    }

    #if os(macOS)
    /// 回车执行当前选中项（无结果时不动）
    private func runSelectedItem() {
        let items = filteredItems
        guard !items.isEmpty else { return }
        let index = min(max(selectionIndex, 0), items.count - 1)
        selectionIndex = index
        items[index].action()
    }

    private func moveSelection(_ delta: Int) {
        let count = filteredItems.count
        guard count > 0 else { return }
        selectionIndex = ((selectionIndex + delta) % count + count) % count
    }
    #endif

    private var commandList: some View {
        #if os(macOS)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if filteredItems.isEmpty {
                        Text(String(localized: "没有找到匹配的命令"))
                            .font(.holoEditorialSerif(size: 15))
                            .foregroundColor(.holoToolTextSecondary)
                            .padding(.vertical, 28)
                    } else {
                        ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                            macCommandRow(item, index: index)
                                .id(item.id)
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 380)
            .onChange(of: selectionIndex) { _, newValue in
                guard filteredItems.indices.contains(newValue) else { return }
                proxy.scrollTo(filteredItems[newValue].id)
            }
        }
        #else
        ScrollView {
            LazyVStack(spacing: 2) {
                if filteredItems.isEmpty {
                    Text(String(localized: "没有找到匹配的命令"))
                        .font(.holoEditorialSerif(size: 15))
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.vertical, 28)
                } else {
                    ForEach(filteredItems) { item in
                        Button(action: item.action) {
                            HStack(spacing: 12) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.holoToolTextSecondary)
                                    .frame(width: 20)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(.holoToolText)
                                    Text(item.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundColor(.holoToolTextSecondary)
                                }

                                Spacer(minLength: 0)

                                if let hint = item.shortcutHint {
                                    Text(hint)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.holoToolTextSecondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .stroke(Color.holoToolBorder, lineWidth: 0.5)
                                        )
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(HoloPressStyle())
                        .holoHover()
                    }
                }
            }
            .padding(8)
        }
        .frame(maxHeight: 340)
        #endif
    }

    #if os(macOS)
    /// 桌面单行条目：分类退到右侧灰字；键盘选中项铺一层暖墨底
    private func macCommandRow(_ item: CommandItem, index: Int) -> some View {
        let isSelected = index == selectionIndex
        return Button(action: item.action) {
            HStack(spacing: 12) {
                Image(systemName: item.icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                    .frame(width: 20)

                Text(item.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)

                Spacer(minLength: 12)

                Text(item.subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.holoTextPlaceholder)
                    .lineLimit(1)

                if let hint = item.shortcutHint {
                    Text(hint)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(Color.holoToolBorder, lineWidth: 0.5)
                        )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                        .fill(Color.holoToolText.opacity(0.07))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        // 指针扫过即跟随选中：键盘与鼠标指向同一个「当前项」，回车执行的就是眼看着的那条
        .onHover { hovering in
            if hovering, selectionIndex != index {
                selectionIndex = index
            }
        }
    }
    #endif
}
