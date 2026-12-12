//
//  MarkdownEditingRules.swift
//  Holo
//
//  想法编辑器共享的实时 Markdown 编辑规则（纯函数，无 UI 依赖）：
//  - 空格块级触发（- / * / + / 1. / [ ] / [x] / # / ## / ### / >）
//  - 回车分割线触发（--- / *** / ___）
//  - 行内实时闭合触发（**粗体** / *斜体* / ++下划线++ / ~~删除线~~ / `代码`）
//  - 统一列表前缀解析与有序列表自动重编号
//

import Foundation

nonisolated enum MarkdownEditingRules {

    // MARK: - 空格块级触发

    enum BlockSpaceTrigger: Equatable {
        case unorderedList(replaceUTF16Length: Int)
        case orderedList(startNumber: Int, replaceUTF16Length: Int)
        case checklist(isChecked: Bool, indentLevel: Int, replaceUTF16Length: Int)
        case heading(level: Int, replaceUTF16Length: Int)
        case blockquote(replaceUTF16Length: Int)
    }

    private static let checklistSpaceRegex = try? NSRegularExpression(
        pattern: "^([ \\t]*)(?:[\\-\\*\\+\u{2022}◦▪] )?\\[([ xX]?)\\]$"
    )
    private static let orderedSpaceRegex = try? NSRegularExpression(pattern: "^(\\d+)\\.$")
    private static let horizontalRuleRegex = try? NSRegularExpression(
        pattern: "^[ \\t]*(?:-{3,}|\\*{3,}|_{3,})[ \\t]*$"
    )
    private static let rawChecklistLineRegex = try? NSRegularExpression(
        pattern: "^([ \\t]*)[\\-\\*\\+\u{2022}◦▪] \\[([ xX])\\] (.*)$"
    )
    private static let visibleOrderedLineRegex = try? NSRegularExpression(pattern: "^(\\d+)\\. (.*)$")

    /// 检测光标所在行「即将键入空格」前的文本是否命中 Markdown 块级前缀
    static func detectBlockSpaceTrigger(lineBeforeCaret: String) -> BlockSpaceTrigger? {
        guard !lineBeforeCaret.isEmpty else { return nil }
        let ns = lineBeforeCaret as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        // 1. 待办复选框：[] / [ ] / [x] / • [] / • [ ] / • [x] 等（先于普通无序列表）
        if let regex = checklistSpaceRegex,
           let match = regex.firstMatch(in: lineBeforeCaret, range: fullRange),
           match.range.location == 0,
           match.range.length == ns.length,
           let indentRange = Range(match.range(at: 1), in: lineBeforeCaret),
           let stateRange = Range(match.range(at: 2), in: lineBeforeCaret) {
            let indent = computeIndentLevel(from: String(lineBeforeCaret[indentRange]))
            let state = lineBeforeCaret[stateRange]
            let isChecked = state == "x" || state == "X"
            return .checklist(isChecked: isChecked, indentLevel: indent, replaceUTF16Length: ns.length)
        }

        // 2. 无序列表：行首 - / * / +
        if lineBeforeCaret == "-" || lineBeforeCaret == "*" || lineBeforeCaret == "+" {
            return .unorderedList(replaceUTF16Length: 1)
        }

        // 3. 有序列表：行首 1. .. 999.
        if let regex = orderedSpaceRegex,
           let match = regex.firstMatch(in: lineBeforeCaret, range: fullRange),
           match.range.location == 0,
           match.range.length == ns.length,
           let numRange = Range(match.range(at: 1), in: lineBeforeCaret),
           let num = Int(lineBeforeCaret[numRange]),
           (1...999).contains(num) {
            return .orderedList(startNumber: num, replaceUTF16Length: ns.length)
        }

        // 4. 标题：# / ## / ###
        if lineBeforeCaret == "#" || lineBeforeCaret == "##" || lineBeforeCaret == "###" {
            return .heading(level: lineBeforeCaret.count, replaceUTF16Length: ns.length)
        }

        // 5. 引用块：>
        if lineBeforeCaret == ">" {
            return .blockquote(replaceUTF16Length: 1)
        }

        return nil
    }

    /// 检测回车前整行是否为分割线触发（--- / *** / ___）
    static func isHorizontalRuleTrigger(line: String) -> Bool {
        let ns = line as NSString
        guard ns.length > 0, let regex = horizontalRuleRegex else { return false }
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: line, range: range) else { return false }
        return match.range.location == 0 && match.range.length == ns.length
    }

    // MARK: - 行内实时闭合触发

    enum InlineMarkdownTrigger: Equatable {
        case bold(replaceUTF16Length: Int, content: String)
        case italic(replaceUTF16Length: Int, content: String)
        case underline(replaceUTF16Length: Int, content: String)
        case strikethrough(replaceUTF16Length: Int, content: String)
        case inlineCode(replaceUTF16Length: Int, content: String)
    }

    /// 检测刚输入的闭合字符是否与同行前文配对成行内 Markdown 语法
    static func detectInlineTrigger(lineBeforeCaret: String, insertedChar: String) -> InlineMarkdownTrigger? {
        switch insertedChar {
        case "*":
            // 先查 **内容* + * → 加粗
            if lineBeforeCaret.hasSuffix("*") {
                let beforeClosing = String(lineBeforeCaret.dropLast())
                if let content = extractDelimitedContent(in: beforeClosing, openMarker: "**", disallowSingleMarkerInside: false),
                   !content.allSatisfy({ $0 == "*" }) {
                    let replaceLen = ("**" + content + "*") as NSString
                    return .bold(replaceUTF16Length: replaceLen.length, content: content)
                }
            }
            // 再查单 *内容 + * → 斜体（不拦截 ** 的第二个 *）
            if !lineBeforeCaret.hasSuffix("*"),
               let content = extractSingleStarItalicContent(in: lineBeforeCaret) {
                let replaceLen = ("*" + content) as NSString
                return .italic(replaceUTF16Length: replaceLen.length, content: content)
            }
            return nil

        case "~":
            guard lineBeforeCaret.hasSuffix("~") else { return nil }
            let beforeClosing = String(lineBeforeCaret.dropLast())
            guard let content = extractDelimitedContent(in: beforeClosing, openMarker: "~~", disallowSingleMarkerInside: false),
                  !content.allSatisfy({ $0 == "~" }) else { return nil }
            let replaceLen = ("~~" + content + "~") as NSString
            return .strikethrough(replaceUTF16Length: replaceLen.length, content: content)

        case "+":
            guard lineBeforeCaret.hasSuffix("+") else { return nil }
            let beforeClosing = String(lineBeforeCaret.dropLast())
            guard let content = extractDelimitedContent(in: beforeClosing, openMarker: "++", disallowSingleMarkerInside: false),
                  !content.allSatisfy({ $0 == "+" }) else { return nil }
            let replaceLen = ("++" + content + "+") as NSString
            return .underline(replaceUTF16Length: replaceLen.length, content: content)

        case "`":
            // 避免拦 ``` 代码块围栏
            guard !lineBeforeCaret.hasSuffix("`") else { return nil }
            guard let content = extractDelimitedContent(in: lineBeforeCaret, openMarker: "`", disallowSingleMarkerInside: true) else {
                return nil
            }
            let replaceLen = ("`" + content) as NSString
            return .inlineCode(replaceUTF16Length: replaceLen.length, content: content)

        default:
            return nil
        }
    }

    private static func extractDelimitedContent(
        in text: String,
        openMarker: String,
        disallowSingleMarkerInside: Bool
    ) -> String? {
        guard let openRange = text.range(of: openMarker, options: .backwards) else { return nil }
        let content = String(text[openRange.upperBound...])
        guard !content.isEmpty,
              let first = content.first, !first.isWhitespace,
              let last = content.last, !last.isWhitespace else {
            return nil
        }
        if disallowSingleMarkerInside, content.contains(openMarker) {
            return nil
        }
        return content
    }

    private static func extractSingleStarItalicContent(in text: String) -> String? {
        guard let last = text.last, !last.isWhitespace, last != "*" else { return nil }
        var searchEnd = text.endIndex
        while let starRange = text[..<searchEnd].range(of: "*", options: .backwards) {
            let beforeStar: Character? = starRange.lowerBound > text.startIndex
                ? text[text.index(before: starRange.lowerBound)]
                : nil
            let afterStar: Character? = starRange.upperBound < text.endIndex
                ? text[starRange.upperBound]
                : nil
            if beforeStar == "*" {
                // 属于 ** 开头，停止向前查找避免跨越加粗边界
                return nil
            }
            if let afterStar, !afterStar.isWhitespace, afterStar != "*" {
                let content = String(text[starRange.upperBound...])
                guard !content.isEmpty, !content.contains("*") else { return nil }
                return content
            }
            searchEnd = starRange.lowerBound
        }
        return nil
    }

    // MARK: - 列表前缀解析

    enum ParsedListKind: Equatable {
        case unordered
        case ordered
        case checklist(isChecked: Bool)
    }

    struct ParsedListLine: Equatable {
        let kind: ParsedListKind
        let indentLevel: Int
        let prefixUTF16Length: Int
        let numberValue: Int?
        let content: String
    }

    /// 统一解析编辑态或文本态列表行（不含物理前导空格的编辑行也可传入属性缩进级别）
    static func parseListLine(
        _ line: String,
        attributeIndentLevel: Int? = nil,
        attributeChecklistState: Bool? = nil
    ) -> ParsedListLine? {
        let ns = line as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        // 1. 编辑态复选框前缀 ☐ / ☑
        if line.hasPrefix("☐ ") || line.hasPrefix("☑ ") {
            let checked = attributeChecklistState ?? line.hasPrefix("☑ ")
            let prefixLen = ("☐ " as NSString).length
            let content = ns.substring(from: prefixLen)
            return ParsedListLine(
                kind: .checklist(isChecked: checked),
                indentLevel: max(0, min(4, attributeIndentLevel ?? 0)),
                prefixUTF16Length: prefixLen,
                numberValue: nil,
                content: content
            )
        }

        // 2. 原始文本复选框 - [ ] / - [x]
        if let regex = rawChecklistLineRegex,
           let match = regex.firstMatch(in: line, range: fullRange),
           match.range.location == 0,
           let indentRange = Range(match.range(at: 1), in: line),
           let stateRange = Range(match.range(at: 2), in: line),
           let contentRange = Range(match.range(at: 3), in: line) {
            let state = line[stateRange]
            let indent = attributeIndentLevel ?? computeIndentLevel(from: String(line[indentRange]))
            let prefixLen = match.range(at: 3).location
            return ParsedListLine(
                kind: .checklist(isChecked: state == "x" || state == "X"),
                indentLevel: max(0, min(4, indent)),
                prefixUTF16Length: prefixLen,
                numberValue: nil,
                content: String(line[contentRange])
            )
        }

        // 3. 无序列表：• / ◦ / ▪ / - / * / +
        for prefix in ["• ", "◦ ", "▪ ", "- ", "* ", "+ "] where line.hasPrefix(prefix) {
            let prefixLen = (prefix as NSString).length
            let content = ns.substring(from: prefixLen)
            return ParsedListLine(
                kind: .unordered,
                indentLevel: max(0, min(4, attributeIndentLevel ?? 0)),
                prefixUTF16Length: prefixLen,
                numberValue: nil,
                content: content
            )
        }

        // 4. 有序列表：\d+. 
        if let regex = visibleOrderedLineRegex,
           let match = regex.firstMatch(in: line, range: fullRange),
           match.range.location == 0,
           let numRange = Range(match.range(at: 1), in: line),
           let contentRange = Range(match.range(at: 2), in: line),
           let number = Int(line[numRange]) {
            let prefixLen = match.range(at: 2).location
            return ParsedListLine(
                kind: .ordered,
                indentLevel: max(0, min(4, attributeIndentLevel ?? 0)),
                prefixUTF16Length: prefixLen,
                numberValue: number,
                content: String(line[contentRange])
            )
        }

        return nil
    }

    /// 根据缩进级别返回无序列表显示符号
    static func unorderedBulletPrefix(for indentLevel: Int) -> String {
        switch max(0, min(4, indentLevel)) {
        case 0: return "\u{2022} "
        case 1: return "◦ "
        default: return "▪ "
        }
    }

    // MARK: - 有序列表自动重编号

    struct OrderedListLineInfo: Equatable {
        let prefixRange: NSRange
        let kind: ParsedListKind?
        let indentLevel: Int
        let currentNumber: Int?
    }

    struct OrderedListNumberEdit: Equatable {
        let range: NSRange
        let replacement: String
    }

    /// 计算需要重编号的有序列表前缀修改列表（从前向后编号，返回原序列表供调用方逆序应用）
    static func renumberedOrderedListEdits(
        lines: [OrderedListLineInfo],
        preserveFirstNumber: Bool = true
    ) -> [OrderedListNumberEdit] {
        var counters: [Int: Int] = [:]
        var edits: [OrderedListNumberEdit] = []

        for line in lines {
            guard let kind = line.kind else {
                counters.removeAll()
                continue
            }

            switch kind {
            case .ordered:
                for key in counters.keys where key > line.indentLevel {
                    counters.removeValue(forKey: key)
                }
                let expected: Int
                if let previous = counters[line.indentLevel] {
                    expected = previous + 1
                } else if preserveFirstNumber, let current = line.currentNumber, current >= 1 {
                    expected = current
                } else {
                    expected = 1
                }
                counters[line.indentLevel] = expected
                if line.currentNumber != expected {
                    edits.append(OrderedListNumberEdit(range: line.prefixRange, replacement: "\(expected). "))
                }

            case .unordered, .checklist:
                // 同级或更外层的非有序列表会打断当前层级的有序计数；更深层子列表保留父级计数
                for key in counters.keys where key >= line.indentLevel {
                    counters.removeValue(forKey: key)
                }
            }
        }

        return edits
    }

    private static func computeIndentLevel(from leadingWhitespace: String) -> Int {
        var spaces = 0
        for ch in leadingWhitespace {
            spaces += (ch == "\t") ? 2 : 1
        }
        return min(4, spaces / 2)
    }

    // MARK: - 智能粘贴辅助规则

    /// 统一将 CRLF / CR 换行规范化为 LF，避免粘贴文本出现双换行或游标偏移
    static func normalizeLineEndings(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    /// 识别剪贴板纯文本是否为独立网页链接（http/https），并对括号做百分比编码以兼容 Markdown 链接往返
    static func detectWebURL(in rawText: String) -> String? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        let escaped = trimmed
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
        guard let components = URLComponents(string: escaped),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        let isValidHost = host.lowercased() == "localhost"
            || (host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix("."))
        guard isValidHost else { return nil }
        return escaped
    }

    /// 判断当前选中文字是否适合被智能包裹为 `[选中文字](url)` 链接
    static func canWrapSelectionAsLink(selectedText: String) -> Bool {
        let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !selectedText.contains("\n")
            && !selectedText.contains("\r")
            && !selectedText.contains("[")
            && !selectedText.contains("]")
    }
}
