//
//  MarkdownAttributedStringRenderer.swift
//  Holo
//
//  Markdown → AttributedString 解析工具
//  从 StreamingTextView 提取，供 Sheet 等场景共享
//

import Foundation

nonisolated enum MarkdownAttributedStringRenderer {

    /// 判断文本是否值得尝试 Markdown 渲染
    static func shouldRender(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 2_000 else { return false }
        let indicators = ["**", "`", "#", "- ", "* ", "[", "> "]
        return indicators.contains { text.contains($0) }
    }

    /// 将 AI 回复里常见的块级 Markdown 转成 App 端更自然的文本。
    static func normalizeConsumerText(_ text: String) -> String {
        text.components(separatedBy: "\n")
            .compactMap(normalizeConsumerLine)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 清理模型偶发输出的脏行内 Markdown（如 `**标题 **` 末尾带空格导致 CommonMark 无法闭合）。
    /// streaming=true 时额外处理末尾尚未闭合的 `**` / `*`，避免吐字期间裸露星号。
    static func sanitizeInlineMarkdown(_ text: String, streaming: Bool = false) -> String {
        guard text.contains("*") else { return text }

        // 1. 修复成对 `** ... **` 内部首尾多余空格（如 `**主要花费在哪些地方？ **` → `**主要花费在哪些地方？**`）
        var result = normalizeSpacedBoldPairs(text)

        if streaming {
            // 2. 流式吐字末尾如果刚好停在半个星号（如 `我把*`），先隐藏该悬挂星号
            if result.hasSuffix("*"), !result.hasSuffix("**") {
                let withoutLast = result.dropLast()
                if !withoutLast.hasSuffix("*") {
                    result = String(withoutLast)
                }
            }
            // 3. 若 `**` 数量为奇数（尚未吐出闭合 `**`），自动补齐闭合，让正在吐出的词直接呈粗体而非裸露 `**`
            let boldMarkerCount = countOccurrences(of: "**", in: result)
            if boldMarkerCount % 2 == 1 {
                if result.hasSuffix("**") {
                    // 刚吐出起始 `**`、后面还没字：直接隐藏起始 `**`
                    result = String(result.dropLast(2))
                } else {
                    result += "**"
                }
            }
        }
        return result
    }

    /// 清理流式吐字末尾尚未成形的块级前缀（如刚吐出 `#` / `##` / `###` / `*` / `-`）
    static func sanitizeStreamingBlockTail(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        if let last = lines.last {
            let trimmed = last.trimmingCharacters(in: .whitespaces)
            let isIncompleteHeading = !trimmed.isEmpty && trimmed.count <= 6 && trimmed.allSatisfy { $0 == "#" }
            let isIncompleteBullet = trimmed == "*" || trimmed == "-" || trimmed == "+" || trimmed == ">"
            if isIncompleteHeading || isIncompleteBullet {
                lines.removeLast()
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 异步解析 Markdown 文本为 AttributedString
    static func parse(_ text: String) async -> AttributedString? {
        await Task.detached(priority: .utility) {
            let normalized = sanitizeInlineMarkdown(normalizeConsumerText(text))
            return try? AttributedString(
                markdown: normalized,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            )
        }.value
    }

    /// 同步解析（短文本可用，不在热路径上使用）
    static func parseSync(_ text: String) -> AttributedString? {
        let normalized = sanitizeInlineMarkdown(normalizeConsumerText(text))
        return try? AttributedString(
            markdown: normalized,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
    }

    /// 只解析行内强调和链接，不改写由阅读视图已经拆好的块结构。
    static func parseInlineSync(_ text: String, streaming: Bool = false) -> AttributedString? {
        let cleaned = sanitizeInlineMarkdown(text, streaming: streaming)
        return try? AttributedString(
            markdown: cleaned,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
    }

    private static func normalizeSpacedBoldPairs(_ text: String) -> String {
        guard text.contains("**") else { return text }
        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex

        while cursor < text.endIndex {
            guard let openRange = text.range(of: "**", range: cursor..<text.endIndex) else {
                output.append(contentsOf: text[cursor...])
                break
            }
            output.append(contentsOf: text[cursor..<openRange.lowerBound])
            let afterOpen = openRange.upperBound
            guard let closeRange = text.range(of: "**", range: afterOpen..<text.endIndex) else {
                output.append(contentsOf: text[openRange.lowerBound...])
                break
            }
            let inner = text[afterOpen..<closeRange.lowerBound]
            if inner.contains("\n") {
                // 跨行不视为同一对粗体，原样保留前半截并继续扫描
                output.append("**")
                cursor = afterOpen
                continue
            }
            let trimmedInner = inner.trimmingCharacters(in: .whitespaces)
            if trimmedInner.isEmpty {
                cursor = closeRange.upperBound
                continue
            }
            let leadingSpace = inner.prefix(while: { $0 == " " || $0 == "\t" })
            let trailingSpace = String(inner.reversed().prefix(while: { $0 == " " || $0 == "\t" }).reversed())
            output.append(contentsOf: leadingSpace)
            output.append("**")
            output.append(trimmedInner)
            output.append("**")
            output.append(trailingSpace)
            cursor = closeRange.upperBound
        }
        return output
    }

    private static func countOccurrences(of needle: String, in haystack: String) -> Int {
        var count = 0
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    private static func normalizeConsumerLine(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix("{{card:"), trimmed.hasSuffix("}}") {
            return nil
        }

        if let heading = headingText(from: trimmed) {
            return heading
        }

        if let bullet = unorderedBulletText(from: trimmed) {
            return "• \(bullet)"
        }

        if let numbered = numberedBulletText(from: trimmed) {
            return "• \(numbered)"
        }

        if trimmed.hasPrefix("> ") {
            return String(trimmed.dropFirst(2))
        }

        return line
    }

    private static func headingText(from line: String) -> String? {
        var hashCount = 0
        for character in line {
            guard character == "#" else { break }
            hashCount += 1
        }

        guard (1...6).contains(hashCount) else { return nil }
        let rest = line.dropFirst(hashCount)
        guard rest.first == " " else { return nil }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    private static func unorderedBulletText(from line: String) -> String? {
        guard line.count > 2 else { return nil }
        let marker = line.first
        guard marker == "*" || marker == "-" || marker == "+" else { return nil }
        let rest = line.dropFirst()
        guard rest.first == " " else { return nil }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    private static func numberedBulletText(from line: String) -> String? {
        var digits = ""
        var index = line.startIndex

        while index < line.endIndex, line[index].isNumber {
            digits.append(line[index])
            index = line.index(after: index)
        }

        guard !digits.isEmpty,
              index < line.endIndex,
              line[index] == "." else {
            return nil
        }

        let afterDot = line.index(after: index)
        guard afterDot < line.endIndex, line[afterDot] == " " else {
            return nil
        }

        return line[line.index(after: afterDot)...].trimmingCharacters(in: .whitespaces)
    }
}
