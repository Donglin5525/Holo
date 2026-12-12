//
//  MacEditorFormatToolbar.swift
//  HoloMac
//
//  想法模块 Mac 编辑器格式工具条
//
//  能力覆盖：# 标签 / @ 引用 / 插入图片 / 标题层级（H1-H3）/
//  加粗 / 斜体 / 下划线 / 删除线 / 行内代码 / 文字颜色（带色块与中文名）/
//  无序列表 / 有序列表 / 待办复选框 / 引用 / 分割线 / 更多操作 / 完成键。
//

import SwiftUI
import AppKit

struct MacEditorFormatToolbar: View {

    var onAction: (MarkdownEditorAction) -> Void
    var onPickImage: () -> Void
    var onDone: () -> Void
    var isComposingSession: Bool
    var formatState: TypingFormatState
    var canDeleteThought: Bool
    var onDeleteThought: () -> Void
    var showsDoneButton: Bool = true
    var showsMoreMenu: Bool = true

    private var hasCustomColor: Bool {
        guard let hex = formatState.colorHex?.uppercased() else { return false }
        return hex != "#000000" && hex != "000000"
    }

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    toolButton("number", String(localized: "标签"), help: String(localized: "插入 # 标签")) {
                        onAction(.insertTriggerCharacter("#"))
                    }
                    toolButton("at", String(localized: "引用想法"), help: String(localized: "插入 @ 引用")) {
                        onAction(.insertTriggerCharacter("@"))
                    }
                    toolButton("photo", String(localized: "插入图片"), help: String(localized: "从文件选择图片")) {
                        onPickImage()
                    }

                    separator

                    headingMenuButton

                    toolButton(
                        "bold",
                        String(localized: "加粗"),
                        help: String(localized: "加粗（⌘B）"),
                        active: formatState.isBold
                    ) {
                        onAction(.toggleBold)
                    }
                    toolButton(
                        "italic",
                        String(localized: "斜体"),
                        help: String(localized: "斜体（⌘I）"),
                        active: formatState.isItalic
                    ) {
                        onAction(.toggleItalic)
                    }
                    toolButton(
                        "underline",
                        String(localized: "下划线"),
                        help: String(localized: "下划线（⌘U）"),
                        active: formatState.isUnderline
                    ) {
                        onAction(.toggleUnderline)
                    }
                    toolButton(
                        "strikethrough",
                        String(localized: "删除线"),
                        help: String(localized: "删除线（⌘⇧X）"),
                        active: formatState.isStrikethrough
                    ) {
                        onAction(.toggleStrikethrough)
                    }
                    toolButton(
                        "chevron.left.forwardslash.chevron.right",
                        String(localized: "行内代码"),
                        help: String(localized: "行内代码（⌘E）"),
                        active: formatState.isInlineCode
                    ) {
                        onAction(.toggleInlineCode)
                    }
                    colorMenuButton

                    separator

                    toolButton(
                        "list.bullet",
                        String(localized: "无序列表"),
                        help: String(localized: "无序列表（⌘⇧8）"),
                        active: formatState.activeListKind == .unordered
                    ) {
                        onAction(.insertUnorderedList)
                    }
                    toolButton(
                        "list.number",
                        String(localized: "有序列表"),
                        help: String(localized: "有序列表（⌘⇧7）"),
                        active: formatState.activeListKind == .ordered
                    ) {
                        onAction(.insertOrderedList)
                    }
                    toolButton(
                        "checklist",
                        String(localized: "待办列表"),
                        help: String(localized: "待办列表（⌘⇧9）"),
                        active: formatState.activeListKind == .checklist
                    ) {
                        onAction(.toggleChecklist)
                    }
                    toolButton(
                        "text.quote",
                        String(localized: "引用"),
                        help: String(localized: "引用（⌘⇧.）"),
                        active: formatState.isBlockquote
                    ) {
                        onAction(.toggleBlockquote)
                    }
                    toolButton(
                        "minus",
                        String(localized: "分割线"),
                        help: String(localized: "插入分割线")
                    ) {
                        onAction(.insertHorizontalRule)
                    }
                }
                .padding(.vertical, 4)
            }

            if showsMoreMenu || showsDoneButton {
                Spacer(minLength: 8)
            }
            if showsMoreMenu {
                moreMenu
            }
            if showsDoneButton {
                doneButton
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .frame(maxWidth: .infinity)
        .background(Color.holoToolBackground)
        .overlay(alignment: .bottom) {
            HoloHairlineDivider()
        }
    }

    // MARK: - 标题层级菜单

    private var headingMenuButton: some View {
        Menu {
            Button {
                onAction(.setHeading(level: 1))
            } label: {
                HStack {
                    Text(String(localized: "一级标题（⌘⌥1）"))
                    if formatState.headingLevel == 1 { Image(systemName: "checkmark") }
                }
            }
            Button {
                onAction(.setHeading(level: 2))
            } label: {
                HStack {
                    Text(String(localized: "二级标题（⌘⌥2）"))
                    if formatState.headingLevel == 2 { Image(systemName: "checkmark") }
                }
            }
            Button {
                onAction(.setHeading(level: 3))
            } label: {
                HStack {
                    Text(String(localized: "三级标题（⌘⌥3）"))
                    if formatState.headingLevel == 3 { Image(systemName: "checkmark") }
                }
            }
            Divider()
            Button {
                onAction(.setHeading(level: nil))
            } label: {
                HStack {
                    Text(String(localized: "正文（⌘⌥0）"))
                    if formatState.headingLevel == nil { Image(systemName: "checkmark") }
                }
            }
        } label: {
            Text(formatState.headingLevel.map { "H\($0)" } ?? "H")
                .font(.system(size: 13, weight: formatState.headingLevel != nil ? .bold : .medium))
                .foregroundColor(formatState.headingLevel != nil ? .holoPrimary : .holoToolTextSecondary)
                .frame(width: 32, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(formatState.headingLevel != nil ? Color.holoPrimary.opacity(0.1) : .clear))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "标题层级（⌘⌥1/2/3）"))
        .accessibilityLabel(String(localized: "标题层级"))
    }

    // MARK: - 文字颜色

    private struct PresetColorOption: Identifiable {
        let hex: String
        let name: String
        var id: String { hex }
    }

    private static let presetColors: [PresetColorOption] = [
        PresetColorOption(hex: "#000000", name: String(localized: "默认黑色")),
        PresetColorOption(hex: "#F46D38", name: String(localized: "暖橙")),
        PresetColorOption(hex: "#60A5FA", name: String(localized: "晴蓝")),
        PresetColorOption(hex: "#22C55E", name: String(localized: "翠绿")),
        PresetColorOption(hex: "#EF4444", name: String(localized: "绯红")),
        PresetColorOption(hex: "#C084FC", name: String(localized: "浅紫")),
        PresetColorOption(hex: "#EC4899", name: String(localized: "玫粉")),
        PresetColorOption(hex: "#10B981", name: String(localized: "青碧")),
        PresetColorOption(hex: "#8B5CF6", name: String(localized: "靛紫"))
    ]

    private static func swatchImage(for hex: String) -> NSImage {
        let size = NSSize(width: 14, height: 14)
        return NSImage(size: size, flipped: false) { rect in
            let insetRect = rect.insetBy(dx: 1.5, dy: 1.5)
            let path = NSBezierPath(ovalIn: insetRect)
            NSColor(Color(hex: hex)).setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.18).setStroke()
            path.lineWidth = 0.75
            path.stroke()
            return true
        }
    }

    private var colorMenuButton: some View {
        Menu {
            ForEach(Self.presetColors) { option in
                Button {
                    onAction(.setColor(hex: option.hex))
                } label: {
                    HStack {
                        Image(nsImage: Self.swatchImage(for: option.hex))
                        Text(option.name)
                        if formatState.colorHex?.uppercased() == option.hex {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "paintpalette")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(hasCustomColor ? .holoPrimary : .holoToolTextSecondary)
                .frame(width: 32, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(hasCustomColor ? Color.holoPrimary.opacity(0.1) : .clear))
                .overlay(alignment: .bottomTrailing) {
                    if let colorHex = formatState.colorHex, hasCustomColor {
                        Circle()
                            .fill(Color(hex: colorHex))
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(Color.holoToolSurface, lineWidth: 1))
                            .offset(x: -2, y: -2)
                    }
                }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "文字颜色"))
        .accessibilityLabel(String(localized: "文字颜色"))
    }

    // MARK: - 更多操作菜单

    private var moreMenu: some View {
        Menu {
            Button {
                onAction(.clearFormatting)
            } label: {
                Label(String(localized: "清除格式（⌘\\）"), systemImage: "textformat")
            }

            Divider()

            Button {
                onAction(.convertToTask)
            } label: {
                Label(String(localized: "转为任务"), systemImage: "checklist")
            }
            .accessibilityIdentifier("mac.thought.convertToTask")

            if canDeleteThought {
                Divider()
                Button(role: .destructive) {
                    onDeleteThought()
                } label: {
                    Label(String(localized: "删除想法"), systemImage: "trash")
                }
                .accessibilityIdentifier("mac.thought.deleteThoughtMenuItem")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Color.holoToolTextSecondary)
                .frame(width: 32, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(String(localized: "更多操作"))
    }

    // MARK: - 完成键

    private var doneButton: some View {
        Button {
            onDone()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isComposingSession ? "paperplane.fill" : "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                Text(isComposingSession ? String(localized: "记录") : String(localized: "完成"))
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(Capsule().fill(Color.holoPrimary))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityLabel(isComposingSession ? String(localized: "记录") : String(localized: "完成"))
    }

    // MARK: - 基础元素

    private func toolButton(
        _ icon: String,
        _ label: String,
        help: String,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            HapticManager.light()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(active ? .holoPrimary : .holoToolTextSecondary)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(active ? Color.holoPrimary.opacity(0.1) : .clear))
        }
        .buttonStyle(.plain)
        .holoHover()
        .help(help)
        .accessibilityLabel(label)
    }

    private var separator: some View {
        Color.holoToolBorder.opacity(0.5)
            .frame(width: 0.5, height: 18)
            .padding(.horizontal, 3)
    }
}
