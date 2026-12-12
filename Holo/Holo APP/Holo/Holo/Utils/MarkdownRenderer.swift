//
//  MarkdownRenderer.swift
//  Holo
//
//  观点模块 - Markdown 渲染器
//  将 AST 节点树转换为 SwiftUI 视图
//

import SwiftUI

// MARK: - MarkdownRenderer

/// Markdown AST → SwiftUI View 转换器
struct MarkdownRenderer {

    /// 想法正文统一阅读基线：与编辑器、结构化详情和卡片保持一致。
    static let bodyLineSpacing: CGFloat = 6

    // MARK: - 公共接口

    /// 渲染完整 Markdown 内容为 SwiftUI 视图
    static func render(_ markdown: String) -> some View {
        let document = MarkdownParser.parse(markdown)
        return renderDocument(document)
    }

    /// 紧凑预览：去除格式和换行，原文超过 N 字符时以省略号收尾。
    static func previewText(_ markdown: String, maxLength: Int = 80) -> String {
        previewText(plainText: MarkdownParser.stripFormatting(markdown), maxLength: maxLength)
    }

    static func previewText(plainText: String, maxLength: Int = 80) -> String {
        let stripped = plainText
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard stripped.count > maxLength else { return stripped }
        return String(stripped.prefix(maxLength)) + "…"
    }

    /// 提取内容中的 # 标签名称
    static func extractTags(_ markdown: String) -> [String] {
        MarkdownParser.extractTags(from: markdown)
    }

    // MARK: - 文档渲染

    /// 渲染文档根节点
    private static func renderDocument(_ document: DocumentNode) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            ForEach(Array(document.children.enumerated()), id: \.offset) { index, node in
                renderNode(node)
            }
            }
        )
    }

    // MARK: - 节点渲染

    /// 渲染单个 AST 节点
    private static func renderNode(_ node: MarkdownNode) -> AnyView {
        switch node {
        case let textNode as TextNode:
            return AnyView(
                Text(textNode.text)
                    .font(.body)
                    .foregroundColor(.holoTextPrimary)
                    .lineSpacing(bodyLineSpacing)
            )

        case let paragraph as ParagraphNode:
            return AnyView(
                renderInlineNodes(paragraph.children)
                    .font(.body)
                    .foregroundColor(.holoTextPrimary)
                    .lineSpacing(bodyLineSpacing)
            )

        case let bold as BoldNode:
            return AnyView(
                renderInlineNodes(bold.children)
                    .fontWeight(.bold)
            )

        case let italic as ItalicNode:
            return AnyView(
                renderInlineNodes(italic.children)
                    .italic()
            )

        case let underline as UnderlineNode:
            return AnyView(
                renderInlineNodes(underline.children)
                    .underline()
            )

        case let strike as StrikethroughNode:
            return AnyView(
                renderInlineNodes(strike.children)
                    .strikethrough()
            )

        case let code as InlineCodeNode:
            return AnyView(
                Text(code.code)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundColor(.holoTextPrimary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.holoToolInset)
                    .cornerRadius(4)
            )

        case let link as LinkNode:
            return AnyView(
                Text(link.title)
                    .underline()
                    .foregroundColor(.holoPrimary)
            )

        case let colored as ColoredNode:
            return AnyView(
                renderInlineNodes(colored.children)
                    .foregroundColor(Color(hex: colored.colorHex))
            )

        case let tag as InlineTagNode:
            return AnyView(InlineTagChip(tagName: tag.tagName))

        case let heading as HeadingNode:
            return AnyView(
                renderInlineNodes(heading.children)
                    .font(heading.level == 1 ? .title2.bold() : (heading.level == 2 ? .title3.bold() : .headline))
                    .foregroundColor(.holoTextPrimary)
                    .lineSpacing(bodyLineSpacing)
            )

        case let item as UnorderedListItemNode:
            let bullet = item.indentLevel == 0 ? "\u{2022}" : (item.indentLevel == 1 ? "◦" : "▪")
            return AnyView(
                HStack(alignment: .top, spacing: HoloSpacing.xs) {
                    Text(bullet)
                        .font(.body)
                        .foregroundColor(.holoTextSecondary)
                        .frame(width: 16)
                    renderInlineNodes(item.children)
                        .font(.body)
                        .foregroundColor(.holoTextPrimary)
                        .lineSpacing(bodyLineSpacing)
                }
                .padding(.leading, CGFloat(item.indentLevel) * 16)
            )

        case let item as OrderedListItemNode:
            return AnyView(
                HStack(alignment: .top, spacing: HoloSpacing.xs) {
                    Text("\(item.index).")
                        .font(.body)
                        .foregroundColor(.holoTextSecondary)
                        .frame(width: 20, alignment: .trailing)
                    renderInlineNodes(item.children)
                        .font(.body)
                        .foregroundColor(.holoTextPrimary)
                        .lineSpacing(bodyLineSpacing)
                }
                .padding(.leading, CGFloat(item.indentLevel) * 16)
            )

        case let item as ChecklistItemNode:
            return AnyView(
                HStack(alignment: .top, spacing: HoloSpacing.xs) {
                    Image(systemName: item.isChecked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14))
                        .foregroundColor(item.isChecked ? .holoPrimary : .holoTextSecondary)
                        .frame(width: 16, height: 22)
                    renderInlineNodes(item.children)
                        .font(.body)
                        .foregroundColor(item.isChecked ? .holoTextSecondary : .holoTextPrimary)
                        .strikethrough(item.isChecked)
                        .lineSpacing(bodyLineSpacing)
                }
                .padding(.leading, CGFloat(item.indentLevel) * 16)
            )

        case let quote as BlockquoteNode:
            return AnyView(
                HStack(spacing: HoloSpacing.sm) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.holoPrimary.opacity(0.6))
                        .frame(width: 3)
                    renderInlineNodes(quote.children)
                        .font(.body)
                        .foregroundColor(.holoTextSecondary)
                        .lineSpacing(bodyLineSpacing)
                }
                .fixedSize(horizontal: false, vertical: true)
            )

        case is HorizontalRuleNode:
            return AnyView(
                Rectangle()
                    .fill(Color.holoDivider)
                    .frame(height: 1)
                    .padding(.vertical, 6)
            )

        case let codeBlock as CodeBlockNode:
            return AnyView(
                Text(codeBlock.code)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundColor(.holoTextPrimary)
                    .padding(HoloSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.holoToolInset)
                    .cornerRadius(HoloRadius.sm)
            )

        default:
            return AnyView(EmptyView())
        }
    }

    // MARK: - 内联节点拼接渲染

    /// 将多个内联节点拼接为单个 Text（利用 SwiftUI Text 拼接特性实现高效渲染）
    private static func renderInlineNodes(_ nodes: [MarkdownNode]) -> AnyView {
        if let combinedText = buildCombinedText(nodes) {
            return AnyView(combinedText)
        } else {
            // 降级：逐个渲染（当包含非 Text 节点时）
            return AnyView(
                ForEach(Array(nodes.enumerated()), id: \.offset) { _, node in
                    renderNode(node)
                }
            )
        }
    }

    /// 尝试将内联节点构建为单个拼接的 Text
    private static func buildCombinedText(_ nodes: [MarkdownNode]) -> Text? {
        var result: Text?
        var hasNonText = false

        for node in nodes {
            switch node {
            case let textNode as TextNode:
                let segment = Text(textNode.text)
                result = result.map { $0 + segment } ?? segment

            case let bold as BoldNode:
                guard let inner = buildCombinedText(bold.children) else {
                    hasNonText = true
                    continue
                }
                let segment = inner.bold()
                result = result.map { $0 + segment } ?? segment

            case let italic as ItalicNode:
                guard let inner = buildCombinedText(italic.children) else {
                    hasNonText = true
                    continue
                }
                let segment = inner.italic()
                result = result.map { $0 + segment } ?? segment

            case let underline as UnderlineNode:
                guard let inner = buildCombinedText(underline.children) else {
                    hasNonText = true
                    continue
                }
                let segment = inner.underline()
                result = result.map { $0 + segment } ?? segment

            case let strike as StrikethroughNode:
                guard let inner = buildCombinedText(strike.children) else {
                    hasNonText = true
                    continue
                }
                let segment = inner.strikethrough()
                result = result.map { $0 + segment } ?? segment

            case let code as InlineCodeNode:
                let segment = Text(code.code)
                    .font(.system(.callout, design: .monospaced))
                result = result.map { $0 + segment } ?? segment

            case let link as LinkNode:
                let segment = Text(link.title)
                    .underline()
                    .foregroundColor(.holoPrimary)
                result = result.map { $0 + segment } ?? segment

            case let colored as ColoredNode:
                guard let inner = buildCombinedText(colored.children) else {
                    hasNonText = true
                    continue
                }
                let segment = inner.foregroundColor(Color(hex: colored.colorHex))
                result = result.map { $0 + segment } ?? segment

            case let tag as InlineTagNode:
                let segment = Text("#\(tag.tagName)")
                    .font(.holoLabel)
                    .foregroundColor(.holoPrimary)
                result = result.map { $0 + segment } ?? segment

            default:
                hasNonText = true
            }
        }

        return hasNonText ? nil : result
    }
}

// MARK: - InlineTagChip

/// 内联标签的独立视图组件（当无法用 Text 拼接时使用）
private struct InlineTagChip: View {
    let tagName: String

    var body: some View {
        Text("#\(tagName)")
            .font(.holoLabel)
            .foregroundColor(.holoPrimary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.holoPrimary.opacity(0.1))
            .cornerRadius(HoloRadius.sm)
    }
}
