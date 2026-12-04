//
//  HoloCommandPaletteView.swift
//  Holo
//
//  iPadOS 纸本工作台 v3：全局快速命令面板（⌘K）
//  支持模糊过滤跳转任意模块、快速新建、当前模块搜索与侧边栏开关。
//

import SwiftUI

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
            Color.black.opacity(0.28)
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
                    filteredItems.first?.action()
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

    private var commandList: some View {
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
    }
}
