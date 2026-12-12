//
//  MarkdownParser.swift
//  Holo
//
//  观点模块 - Markdown 解析器
//  将 Markdown 文本解析为 AST 节点树
//

import Foundation

// MARK: - AST 节点协议

/// Markdown AST 节点协议
protocol MarkdownNode {
    /// 纯文本内容（去除所有格式标记）
    var plainText: String { get }
}

// MARK: - 内联节点

/// 纯文本节点
struct TextNode: MarkdownNode {
    let text: String
    var plainText: String { text }
}

/// 加粗节点
struct BoldNode: MarkdownNode {
    let children: [MarkdownNode]
    var plainText: String { children.map(\.plainText).joined() }
}

/// 斜体节点
struct ItalicNode: MarkdownNode {
    let children: [MarkdownNode]
    var plainText: String { children.map(\.plainText).joined() }
}

/// 下划线节点（自定义语法 ++text++）
struct UnderlineNode: MarkdownNode {
    let children: [MarkdownNode]
    var plainText: String { children.map(\.plainText).joined() }
}

/// 删除线节点（~~text~~）
struct StrikethroughNode: MarkdownNode {
    let children: [MarkdownNode]
    var plainText: String { children.map(\.plainText).joined() }
}

/// 行内代码节点（`code`）
struct InlineCodeNode: MarkdownNode {
    let code: String
    var plainText: String { code }
}

/// 行内链接节点（[title](url)）
struct LinkNode: MarkdownNode {
    let title: String
    let url: String
    var plainText: String { title }
}

/// 颜色节点（自定义语法 {color:#hex}text{/color}）
struct ColoredNode: MarkdownNode {
    let colorHex: String
    let children: [MarkdownNode]
    var plainText: String { children.map(\.plainText).joined() }
}

/// 内联标签节点（#tagname）
struct InlineTagNode: MarkdownNode {
    let tagName: String
    var plainText: String { "#\(tagName)" }
}

// MARK: - 块级节点

/// 段落节点
struct ParagraphNode: MarkdownNode {
    let children: [MarkdownNode]
    var plainText: String { children.map(\.plainText).joined() }
}

/// 标题节点（# / ## / ###）
struct HeadingNode: MarkdownNode {
    let level: Int
    let children: [MarkdownNode]
    var plainText: String { children.map(\.plainText).joined() }
}

/// 无序列表项节点
struct UnorderedListItemNode: MarkdownNode {
    let indentLevel: Int
    let children: [MarkdownNode]

    init(indentLevel: Int = 0, children: [MarkdownNode]) {
        self.indentLevel = indentLevel
        self.children = children
    }

    var plainText: String { children.map(\.plainText).joined() }
}

/// 有序列表项节点
struct OrderedListItemNode: MarkdownNode {
    let index: Int
    let indentLevel: Int
    let children: [MarkdownNode]

    init(index: Int, indentLevel: Int = 0, children: [MarkdownNode]) {
        self.index = index
        self.indentLevel = indentLevel
        self.children = children
    }

    var plainText: String { children.map(\.plainText).joined() }
}

/// 待办复选框列表项节点
struct ChecklistItemNode: MarkdownNode {
    let isChecked: Bool
    let indentLevel: Int
    let children: [MarkdownNode]

    init(isChecked: Bool, indentLevel: Int = 0, children: [MarkdownNode]) {
        self.isChecked = isChecked
        self.indentLevel = indentLevel
        self.children = children
    }

    var plainText: String { children.map(\.plainText).joined() }
}

/// 引用块节点（> text）
struct BlockquoteNode: MarkdownNode {
    let children: [MarkdownNode]
    var plainText: String { children.map(\.plainText).joined() }
}

/// 分割线节点（--- / *** / ___）
struct HorizontalRuleNode: MarkdownNode {
    var plainText: String { "" }
}

/// 代码块节点（```）
struct CodeBlockNode: MarkdownNode {
    let language: String?
    let code: String
    var plainText: String { code }
}

/// 文档根节点
struct DocumentNode: MarkdownNode {
    let children: [MarkdownNode]
    var plainText: String { children.map(\.plainText).joined() }
}

// MARK: - 正则缓存

/// 预编译正则表达式缓存，避免重复编译
private enum RegexCache {

    // 回车续写列表时，新一行会先处于只有前缀（如「2. 」）的临时状态。
    // 这里允许正文为空，避免下一轮 SwiftUI 回显把刚生成的列表前缀降级成普通段落。
    static let heading = safeRegex("^(#{1,3}) (.*)$")
    static let checklist = safeRegex("^([ \\t]*)(?:[\\-\\*\\+\u{2022}◦▪] \\[([ xX])\\]|([☐☑])) (.*)$")
    static let unorderedList = safeRegex("^([ \\t]*)([\\-\\*\\+\u{2022}◦▪]) (.*)$")
    static let orderedList = safeRegex("^([ \\t]*)(\\d+)\\. (.*)$")
    static let blockquote = safeRegex("^> ?(.*)$")
    static let horizontalRule = safeRegex("^[ \\t]*(?:-{3,}|\\*{3,}|_{3,})[ \\t]*$")
    static let colorOpen = safeRegex("\\{color:(#[0-9A-Fa-f]{3,8}|[0-9A-Fa-f]{3,8})\\}")
    static let colorClose = safeRegex("\\{/color\\}")

    private static func safeRegex(
        _ pattern: String,
        options: NSRegularExpression.Options = []
    ) -> NSRegularExpression {
        if let regex = try? NSRegularExpression(pattern: pattern, options: options) {
            return regex
        }
        assertionFailure("MarkdownParser 正则编译失败: \(pattern)")
        guard let fallback = try? NSRegularExpression(pattern: "^$", options: options) else {
            preconditionFailure("NSRegularExpression init 不可用 — 这在正常 iOS 运行时不可能发生")
        }
        return fallback
    }
}

// MARK: - MarkdownParser

/// 轻量 Markdown 解析器
/// 两阶段解析：块级解析（代码块/分割线/标题/引用/列表/段落）→ 内联解析（格式/链接/标签）
struct MarkdownParser {

    // MARK: - 公共接口

    enum PasteMarkdownKind: Equatable {
        case plainText
        case inlineMarkdown
        case blockMarkdown
    }

    /// 分类待粘贴文本的 Markdown 复杂度，决定走纯文本、单行内联还是块级富文本粘贴
    static func classifyPasteMarkdown(_ text: String) -> PasteMarkdownKind {
        let normalized = MarkdownEditingRules.normalizeLineEndings(text)
        guard !normalized.isEmpty else { return .plainText }

        let doc = parse(normalized)
        let hasBlockSyntax = doc.children.contains { !($0 is ParagraphNode) }
        if hasBlockSyntax {
            return .blockMarkdown
        }

        let hasInlineSyntax = doc.children.contains { block in
            guard let paragraph = block as? ParagraphNode else { return false }
            return paragraph.children.contains { !($0 is TextNode) }
        }
        if !hasInlineSyntax {
            return .plainText
        }

        if !normalized.contains("\n") && doc.children.count == 1 {
            return .inlineMarkdown
        }
        return .blockMarkdown
    }

    /// 解析 Markdown 文本为 AST
    static func parse(_ markdown: String) -> DocumentNode {
        let lines = markdown.components(separatedBy: "\n")
        let blocks = parseBlocks(lines)
        return DocumentNode(children: blocks)
    }

    /// 提取所有 # 标签名称（与编辑器内联标签规则保持一致）
    static func extractTags(from content: String) -> [String] {
        InlineTagDetector.extractTags(from: content)
    }

    /// 去除所有格式标记，返回纯文本（保留原有换行结构）
    static func stripFormatting(_ markdown: String) -> String {
        let lines = markdown.components(separatedBy: "\n")
        var resultLines: [String] = []
        var inCodeFence = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence {
                resultLines.append(line)
                continue
            }
            if trimmed.isEmpty {
                resultLines.append(line)
                continue
            }
            if isHorizontalRule(line) {
                resultLines.append("")
                continue
            }

            let body: String
            if let (_, headingBody) = matchHeading(line) {
                body = headingBody
            } else if let (_, _, checklistBody) = matchChecklist(line) {
                body = checklistBody
            } else if let (_, unorderedBody) = matchUnorderedList(line) {
                body = unorderedBody
            } else if let (_, _, orderedBody) = matchOrderedList(line) {
                body = orderedBody
            } else if let quoteBody = matchBlockquote(line) {
                body = quoteBody
            } else {
                body = line
            }

            let inlineNodes = parseInline(body)
            resultLines.append(inlineNodes.map { strippedInlineText(from: $0) }.joined())
        }

        return resultLines.joined(separator: "\n")
    }

    private static func strippedInlineText(from node: MarkdownNode) -> String {
        switch node {
        case let textNode as TextNode:
            return textNode.text
        case let bold as BoldNode:
            return bold.children.map { strippedInlineText(from: $0) }.joined()
        case let italic as ItalicNode:
            return italic.children.map { strippedInlineText(from: $0) }.joined()
        case let underline as UnderlineNode:
            return underline.children.map { strippedInlineText(from: $0) }.joined()
        case let strike as StrikethroughNode:
            return strike.children.map { strippedInlineText(from: $0) }.joined()
        case let colored as ColoredNode:
            return colored.children.map { strippedInlineText(from: $0) }.joined()
        case let code as InlineCodeNode:
            return code.code
        case let link as LinkNode:
            return link.title
        case let tag as InlineTagNode:
            return tag.tagName
        default:
            return node.plainText
        }
    }

    // MARK: - 块级解析

    private static func parseBlocks(_ lines: [String]) -> [MarkdownNode] {
        var nodes: [MarkdownNode] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]

            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                index += 1
                continue
            }

            // 围栏代码块 ```
            if let fence = matchCodeFenceStart(line) {
                index += 1
                var codeLines: [String] = []
                while index < lines.count {
                    let current = lines[index]
                    if current.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        index += 1
                        break
                    }
                    codeLines.append(current)
                    index += 1
                }
                nodes.append(CodeBlockNode(
                    language: fence.isEmpty ? nil : fence,
                    code: codeLines.joined(separator: "\n")
                ))
                continue
            }

            // 分割线 --- / *** / ___
            if isHorizontalRule(line) {
                nodes.append(HorizontalRuleNode())
                index += 1
                continue
            }

            // 标题 # / ## / ###
            if let (level, content) = matchHeading(line) {
                nodes.append(HeadingNode(level: level, children: parseInline(content)))
                index += 1
                continue
            }

            // 引用块 >
            if let content = matchBlockquote(line) {
                nodes.append(BlockquoteNode(children: parseInline(content)))
                index += 1
                continue
            }

            // 待办复选框（必须先于普通无序列表判定）
            if let (indent, checked, content) = matchChecklist(line) {
                nodes.append(ChecklistItemNode(
                    isChecked: checked,
                    indentLevel: indent,
                    children: parseInline(content)
                ))
                index += 1
                continue
            }

            // 无序列表
            if matchUnorderedList(line) != nil {
                let items = collectUnorderedListItems(lines: lines, from: &index)
                nodes.append(contentsOf: items)
                continue
            }

            // 有序列表
            if matchOrderedList(line) != nil {
                let items = collectOrderedListItems(lines: lines, from: &index)
                nodes.append(contentsOf: items)
                continue
            }

            // 收集连续非空普通行作为段落
            var paragraphLines: [String] = []
            while index < lines.count {
                let currentLine = lines[index]
                if currentLine.trimmingCharacters(in: .whitespaces).isEmpty {
                    break
                }
                if startsSpecialBlock(currentLine) {
                    break
                }
                paragraphLines.append(currentLine)
                index += 1
            }

            if !paragraphLines.isEmpty {
                let paragraphText = paragraphLines.joined(separator: "\n")
                nodes.append(ParagraphNode(children: parseInline(paragraphText)))
            }
        }

        return nodes
    }

    private static func startsSpecialBlock(_ line: String) -> Bool {
        matchCodeFenceStart(line) != nil
            || isHorizontalRule(line)
            || matchHeading(line) != nil
            || matchBlockquote(line) != nil
            || matchChecklist(line) != nil
            || matchUnorderedList(line) != nil
            || matchOrderedList(line) != nil
    }

    private static func matchCodeFenceStart(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("```") else { return nil }
        return String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let nsRange = NSRange(line.startIndex..., in: line)
        guard let match = RegexCache.horizontalRule.firstMatch(in: line, range: nsRange) else {
            return false
        }
        return match.range.location == 0 && match.range.length == nsRange.length
    }

    private static func matchHeading(_ line: String) -> (Int, String)? {
        let nsRange = NSRange(line.startIndex..., in: line)
        guard let match = RegexCache.heading.firstMatch(in: line, range: nsRange),
              match.range.location == 0,
              match.range.length == nsRange.length,
              let hashRange = Range(match.range(at: 1), in: line),
              let contentRange = Range(match.range(at: 2), in: line) else {
            return nil
        }
        return (line[hashRange].count, String(line[contentRange]))
    }

    private static func matchBlockquote(_ line: String) -> String? {
        let nsRange = NSRange(line.startIndex..., in: line)
        guard let match = RegexCache.blockquote.firstMatch(in: line, range: nsRange),
              match.range.location == 0,
              match.range.length == nsRange.length,
              let contentRange = Range(match.range(at: 1), in: line) else {
            return nil
        }
        return String(line[contentRange])
    }

    private static func matchChecklist(_ line: String) -> (Int, Bool, String)? {
        let nsRange = NSRange(line.startIndex..., in: line)
        guard let match = RegexCache.checklist.firstMatch(in: line, range: nsRange),
              match.range.location == 0,
              match.range.length == nsRange.length,
              let indentRange = Range(match.range(at: 1), in: line),
              let contentRange = Range(match.range(at: 4), in: line) else {
            return nil
        }
        let indent = computeIndentLevel(from: String(line[indentRange]))
        let isChecked: Bool
        if let stateRange = Range(match.range(at: 2), in: line) {
            let mark = line[stateRange]
            isChecked = mark == "x" || mark == "X"
        } else if let boxRange = Range(match.range(at: 3), in: line) {
            isChecked = line[boxRange] == "☑"
        } else {
            isChecked = false
        }
        return (indent, isChecked, String(line[contentRange]))
    }

    private static func matchUnorderedList(_ line: String) -> (Int, String)? {
        let nsRange = NSRange(line.startIndex..., in: line)
        guard let match = RegexCache.unorderedList.firstMatch(in: line, range: nsRange),
              match.range.location == 0,
              match.range.length == nsRange.length,
              let indentRange = Range(match.range(at: 1), in: line),
              let contentRange = Range(match.range(at: 3), in: line) else {
            return nil
        }
        let indent = computeIndentLevel(from: String(line[indentRange]))
        return (indent, String(line[contentRange]))
    }

    private static func matchOrderedList(_ line: String) -> (Int, Int, String)? {
        let nsRange = NSRange(line.startIndex..., in: line)
        guard let match = RegexCache.orderedList.firstMatch(in: line, range: nsRange),
              match.range.location == 0,
              match.range.length == nsRange.length,
              let indentRange = Range(match.range(at: 1), in: line),
              let numberRange = Range(match.range(at: 2), in: line),
              let contentRange = Range(match.range(at: 3), in: line) else {
            return nil
        }
        let indent = computeIndentLevel(from: String(line[indentRange]))
        let number = Int(String(line[numberRange])) ?? 1
        return (indent, number, String(line[contentRange]))
    }

    private static func computeIndentLevel(from leadingWhitespace: String) -> Int {
        var spaces = 0
        for ch in leadingWhitespace {
            spaces += (ch == "\t") ? 2 : 1
        }
        return min(4, spaces / 2)
    }

    private static func collectUnorderedListItems(lines: [String], from index: inout Int) -> [MarkdownNode] {
        var items: [MarkdownNode] = []
        while index < lines.count {
            let line = lines[index]
            if matchChecklist(line) != nil {
                break
            }
            if let (indent, content) = matchUnorderedList(line) {
                items.append(UnorderedListItemNode(indentLevel: indent, children: parseInline(content)))
                index += 1
            } else {
                break
            }
        }
        return items
    }

    private static func collectOrderedListItems(lines: [String], from index: inout Int) -> [MarkdownNode] {
        var items: [MarkdownNode] = []
        while index < lines.count {
            let line = lines[index]
            if let (indent, number, content) = matchOrderedList(line) {
                items.append(OrderedListItemNode(index: number, indentLevel: indent, children: parseInline(content)))
                index += 1
            } else {
                break
            }
        }
        return items
    }

    // MARK: - 内联解析

    /// 解析内联格式（颜色、行内代码、链接、粗斜体、加粗、下划线、删除线、斜体、标签）
    private static func parseInline(_ text: String) -> [MarkdownNode] {
        var nodes: [MarkdownNode] = []
        var cursor = text.startIndex
        var plainBuffer = ""

        func flushPlain() {
            guard !plainBuffer.isEmpty else { return }
            nodes.append(TextNode(text: plainBuffer))
            plainBuffer = ""
        }

        while cursor < text.endIndex {
            let sub = text[cursor...]
            let preceding: Character? = cursor > text.startIndex ? text[text.index(before: cursor)] : nil

            if let (node, nextIndex) = tryParseColor(sub) {
                flushPlain()
                nodes.append(node)
                cursor = nextIndex
            } else if let (node, nextIndex) = tryParseInlineCode(sub) {
                flushPlain()
                nodes.append(node)
                cursor = nextIndex
            } else if let (node, nextIndex) = tryParseLink(sub) {
                flushPlain()
                nodes.append(node)
                cursor = nextIndex
            } else if let (node, nextIndex) = tryParseBoldItalic(sub) {
                flushPlain()
                nodes.append(node)
                cursor = nextIndex
            } else if let (node, nextIndex) = tryParseBold(sub, preceding: preceding) {
                flushPlain()
                nodes.append(node)
                cursor = nextIndex
            } else if let (node, nextIndex) = tryParseUnderline(sub) {
                flushPlain()
                nodes.append(node)
                cursor = nextIndex
            } else if let (node, nextIndex) = tryParseStrikethrough(sub) {
                flushPlain()
                nodes.append(node)
                cursor = nextIndex
            } else if let (node, nextIndex) = tryParseItalic(sub, preceding: preceding) {
                flushPlain()
                nodes.append(node)
                cursor = nextIndex
            } else if let (node, nextIndex) = tryParseInlineTag(in: text, at: cursor, preceding: preceding) {
                flushPlain()
                nodes.append(node)
                cursor = nextIndex
            } else {
                plainBuffer.append(text[cursor])
                cursor = text.index(after: cursor)
            }
        }
        flushPlain()
        return nodes
    }

    // MARK: - 单个内联格式解析

    private static func tryParseColor(_ text: Substring) -> (MarkdownNode, String.Index)? {
        guard text.hasPrefix("{color:") else { return nil }
        let fullText = String(text)
        let fullNSRange = NSRange(fullText.startIndex..., in: fullText)
        guard let openMatch = RegexCache.colorOpen.firstMatch(in: fullText, range: fullNSRange),
              openMatch.range.location == 0,
              openMatch.numberOfRanges > 1,
              let hexRange = Range(openMatch.range(at: 1), in: fullText) else {
            return nil
        }

        let colorHex = String(fullText[hexRange])
        let afterOpenStart = openMatch.range.upperBound
        let remainingLength = fullNSRange.length - afterOpenStart
        guard remainingLength > 0,
              let afterOpenRange = Range(NSRange(location: afterOpenStart, length: remainingLength), in: fullText) else {
            return nil
        }

        let afterOpenString = String(fullText[afterOpenRange])
        let afterOpenNSRange = NSRange(afterOpenString.startIndex..., in: afterOpenString)
        guard let closeMatch = RegexCache.colorClose.firstMatch(in: afterOpenString, range: afterOpenNSRange),
              Range(closeMatch.range, in: afterOpenString) != nil else {
            return nil
        }

        let contentEndOffset = afterOpenStart + closeMatch.range.location
        let contentStart = fullText.index(fullText.startIndex, offsetBy: afterOpenStart)
        let contentEnd = fullText.index(fullText.startIndex, offsetBy: contentEndOffset)
        let content = String(fullText[contentStart..<contentEnd])
        let inlineNodes = parseInline(content)

        let restOffset = afterOpenStart + closeMatch.range.upperBound
        let nextIndex = text.index(text.startIndex, offsetBy: restOffset)
        return (ColoredNode(colorHex: colorHex, children: inlineNodes), nextIndex)
    }

    private static func tryParseInlineCode(_ text: Substring) -> (MarkdownNode, String.Index)? {
        guard text.hasPrefix("`") else { return nil }
        let contentStart = text.index(after: text.startIndex)
        guard contentStart < text.endIndex else { return nil }
        guard let closeIndex = text[contentStart...].firstIndex(of: "`") else {
            return nil
        }
        let content = text[contentStart..<closeIndex]
        guard !content.isEmpty, !content.contains("\n") else { return nil }
        let nextIndex = text.index(after: closeIndex)
        return (InlineCodeNode(code: String(content)), nextIndex)
    }

    private static func tryParseLink(_ text: Substring) -> (MarkdownNode, String.Index)? {
        guard text.hasPrefix("[") else { return nil }
        let titleStart = text.index(after: text.startIndex)
        guard let divider = text[titleStart...].range(of: "](") else { return nil }
        let title = text[titleStart..<divider.lowerBound]
        guard !title.isEmpty, !title.contains("\n"), !title.contains("[") else { return nil }
        let urlStart = divider.upperBound
        guard let closeParen = text[urlStart...].firstIndex(of: ")") else { return nil }
        let url = text[urlStart..<closeParen]
        guard !url.isEmpty,
              !url.contains(where: { $0.isWhitespace || $0 == "\n" }) else {
            return nil
        }
        let nextIndex = text.index(after: closeParen)
        return (LinkNode(title: String(title), url: String(url)), nextIndex)
    }

    private static func tryParseBoldItalic(_ text: Substring) -> (MarkdownNode, String.Index)? {
        guard text.hasPrefix("***") else { return nil }
        let contentStart = text.index(text.startIndex, offsetBy: 3)
        guard contentStart < text.endIndex else { return nil }
        guard let first = text[contentStart...].first, !first.isWhitespace, first != "*" else {
            return nil
        }
        guard let closeRange = text[contentStart...].range(of: "***") else {
            return nil
        }
        let content = text[contentStart..<closeRange.lowerBound]
        guard !content.isEmpty,
              let last = content.last, !last.isWhitespace, last != "*" else {
            return nil
        }
        let innerItalic = ItalicNode(children: parseInline(String(content)))
        return (BoldNode(children: [innerItalic]), closeRange.upperBound)
    }

    private static func tryParseBold(_ text: Substring, preceding: Character?) -> (MarkdownNode, String.Index)? {
        if text.hasPrefix("**") {
            let contentStart = text.index(text.startIndex, offsetBy: 2)
            guard contentStart < text.endIndex,
                  let closeRange = text[contentStart...].range(of: "**") else {
                return nil
            }
            let content = String(text[contentStart..<closeRange.lowerBound])
            // 禁止 **** 被吞成空加粗节点
            guard !content.isEmpty, !content.allSatisfy({ $0 == "*" }) else { return nil }
            return (BoldNode(children: parseInline(content)), closeRange.upperBound)
        }
        if text.hasPrefix("__"), !isIdentifierChar(preceding) {
            let contentStart = text.index(text.startIndex, offsetBy: 2)
            guard contentStart < text.endIndex else { return nil }
            var searchIndex = contentStart
            while let closeRange = text[searchIndex...].range(of: "__") {
                let afterClose: Character? = closeRange.upperBound < text.endIndex ? text[closeRange.upperBound] : nil
                if !isIdentifierChar(afterClose) {
                    let content = String(text[contentStart..<closeRange.lowerBound])
                    guard !content.isEmpty, !content.allSatisfy({ $0 == "_" }) else { return nil }
                    return (BoldNode(children: parseInline(content)), closeRange.upperBound)
                }
                searchIndex = text.index(after: closeRange.lowerBound)
            }
        }
        return nil
    }

    private static func tryParseUnderline(_ text: Substring) -> (MarkdownNode, String.Index)? {
        guard text.hasPrefix("++") else { return nil }
        let contentStart = text.index(text.startIndex, offsetBy: 2)
        guard contentStart < text.endIndex,
              let closeRange = text[contentStart...].range(of: "++") else {
            return nil
        }
        let content = String(text[contentStart..<closeRange.lowerBound])
        guard !content.isEmpty, !content.allSatisfy({ $0 == "+" }) else { return nil }
        return (UnderlineNode(children: parseInline(content)), closeRange.upperBound)
    }

    private static func tryParseStrikethrough(_ text: Substring) -> (MarkdownNode, String.Index)? {
        guard text.hasPrefix("~~") else { return nil }
        let contentStart = text.index(text.startIndex, offsetBy: 2)
        guard contentStart < text.endIndex,
              let closeRange = text[contentStart...].range(of: "~~") else {
            return nil
        }
        let content = String(text[contentStart..<closeRange.lowerBound])
        guard !content.isEmpty, !content.allSatisfy({ $0 == "~" }) else { return nil }
        return (StrikethroughNode(children: parseInline(content)), closeRange.upperBound)
    }

    private static func tryParseItalic(_ text: Substring, preceding: Character?) -> (MarkdownNode, String.Index)? {
        if text.hasPrefix("*"), !text.hasPrefix("**") {
            let contentStart = text.index(after: text.startIndex)
            guard contentStart < text.endIndex else { return nil }
            let firstChar = text[contentStart]
            // CommonMark 规则：开 * 后不能紧跟空白或另一个 *（保证 2 * 3 * 4 保留原文）
            guard !firstChar.isWhitespace, firstChar != "*" else { return nil }

            var search = contentStart
            while let closeIndex = text[search...].firstIndex(of: "*") {
                let prevChar = text[text.index(before: closeIndex)]
                let nextIndex = text.index(after: closeIndex)
                let nextChar: Character? = nextIndex < text.endIndex ? text[nextIndex] : nil
                // 跳过 ** 边界与空白前驱
                if nextChar == "*" {
                    search = text.index(after: nextIndex)
                    continue
                }
                if prevChar == "*" || prevChar.isWhitespace {
                    search = nextIndex
                    continue
                }
                let content = String(text[contentStart..<closeIndex])
                guard !content.isEmpty else { return nil }
                return (ItalicNode(children: parseInline(content)), nextIndex)
            }
            return nil
        }

        if text.hasPrefix("_"), !text.hasPrefix("__"), !isIdentifierChar(preceding) {
            let contentStart = text.index(after: text.startIndex)
            guard contentStart < text.endIndex else { return nil }
            let firstChar = text[contentStart]
            guard !firstChar.isWhitespace, firstChar != "_" else { return nil }

            var search = contentStart
            while let closeIndex = text[search...].firstIndex(of: "_") {
                let prevChar = text[text.index(before: closeIndex)]
                let nextIndex = text.index(after: closeIndex)
                let nextChar: Character? = nextIndex < text.endIndex ? text[nextIndex] : nil
                if nextChar == "_" {
                    search = text.index(after: nextIndex)
                    continue
                }
                if !prevChar.isWhitespace, prevChar != "_", !isIdentifierChar(nextChar) {
                    let content = String(text[contentStart..<closeIndex])
                    guard !content.isEmpty else { return nil }
                    return (ItalicNode(children: parseInline(content)), nextIndex)
                }
                search = nextIndex
            }
        }
        return nil
    }

    private static func tryParseInlineTag(
        in fullText: String,
        at cursor: String.Index,
        preceding: Character?
    ) -> (MarkdownNode, String.Index)? {
        guard fullText[cursor] == "#", preceding != "#" else { return nil }
        let utf16Offset = fullText[..<cursor].utf16.count
        guard InlineTagDetector.isTriggerPosition(utf16Offset, in: fullText) else { return nil }

        let nsText = fullText as NSString
        let searchRange = NSRange(location: utf16Offset, length: nsText.length - utf16Offset)
        guard let match = InlineTagDetector.textLevelTagRegex.firstMatch(in: fullText, range: searchRange),
              match.range.location == utf16Offset,
              let swiftRange = Range(match.range, in: fullText) else {
            return nil
        }
        let fullMatch = String(fullText[swiftRange])
        let tagName = String(fullMatch.dropFirst())
        guard !tagName.isEmpty else { return nil }
        return (InlineTagNode(tagName: tagName), swiftRange.upperBound)
    }

    private static func isIdentifierChar(_ character: Character?) -> Bool {
        guard let character else { return false }
        if character == "_" { return true }
        return character.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
        }
    }
}
