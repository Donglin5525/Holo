//
//  AIReadableResponseView.swift
//  Holo
//
//  AI 普通回答的通用阅读视图：文字为底座，结构按需增强。
//

import SwiftUI

// MARK: - 进程级解析缓存
//
// @State 只在单元格存活期间有效：LazyVStack 把滑出屏幕的消息回收后，再次滑入会
// 重新走「纯文本秒开→异步解析→升级结构化」，两种排版高度不同，表现为滚动中的
// 内容跳动；上下反复滑动时每条消息反复重演。进程级缓存让第二次进屏同步命中、
// 首帧即结构化，消除重复解析与高度跳变。聊天消息文本定稿后不可变，按全文做键。

nonisolated struct AIResponseParsedContent: Sendable {
    let document: AIReadableResponseDocument
    let inline: [String: AttributedString]
}

nonisolated final class AIResponseParsedContentBox: @unchecked Sendable {
    let content: AIResponseParsedContent
    init(_ content: AIResponseParsedContent) { self.content = content }
}

nonisolated final class AIAttributedStringBox: @unchecked Sendable {
    let value: AttributedString
    init(_ value: AttributedString) { self.value = value }
}

nonisolated final class AIReadableBlocksBox: @unchecked Sendable {
    let blocks: [AIReadableResponseBlock]
    init(_ blocks: [AIReadableResponseBlock]) { self.blocks = blocks }
}

/// 行内 Markdown 富文本进程缓存（流式已定型段落 & 首帧回退共用，O(1) 命中）
nonisolated enum AIInlineMarkdownCache {
    private static let cache: NSCache<NSString, AIAttributedStringBox> = {
        let c = NSCache<NSString, AIAttributedStringBox>()
        c.countLimit = 600
        return c
    }()

    static func getOrParse(_ text: String) -> AttributedString {
        guard !text.isEmpty else { return AttributedString() }
        let key = text as NSString
        if let hit = cache.object(forKey: key) {
            return hit.value
        }
        let parsed = MarkdownAttributedStringRenderer.parseInlineSync(text) ?? AttributedString(text)
        cache.setObject(AIAttributedStringBox(parsed), forKey: key)
        return parsed
    }

    static func store(_ value: AttributedString, for text: String) {
        guard !text.isEmpty else { return }
        cache.setObject(AIAttributedStringBox(value), forKey: text as NSString)
    }
}

/// 流式已换行定型前缀的块解析缓存：每次吐字只重算最后一段，避免 O(N²) 反复解析整篇
nonisolated enum AIStreamingBlockPrefixCache {
    private static let cache: NSCache<NSString, AIReadableBlocksBox> = {
        let c = NSCache<NSString, AIReadableBlocksBox>()
        c.countLimit = 64
        return c
    }()

    static func blocks(for prefix: String) -> [AIReadableResponseBlock] {
        guard !prefix.isEmpty else { return [] }
        let key = prefix as NSString
        if let hit = cache.object(forKey: key) {
            return hit.blocks
        }
        let parsed = AIReadableResponseParser.parse(prefix).blocks
        cache.setObject(AIReadableBlocksBox(parsed), forKey: key)
        return parsed
    }
}

nonisolated enum AIResponseParsedContentCache {
    /// 条数上限覆盖长会话的滚动区间；内存压力下系统自动逐出，逐出后最多退回
    /// 「一次后台解析」的行为，不影响正确性。
    static let cache: NSCache<NSString, AIResponseParsedContentBox> = {
        let cache = NSCache<NSString, AIResponseParsedContentBox>()
        cache.countLimit = 300
        return cache
    }()

    static func object(for text: String) -> AIResponseParsedContent? {
        cache.object(forKey: text as NSString)?.content
    }

    static func store(document: AIReadableResponseDocument, inline: [String: AttributedString], for text: String) {
        guard !text.isEmpty else { return }
        cache.setObject(
            AIResponseParsedContentBox(AIResponseParsedContent(document: document, inline: inline)),
            forKey: text as NSString
        )
    }

    static func buildContent(for text: String) -> AIResponseParsedContent {
        let doc = AIReadableResponseParser.parse(text)
        var inline: [String: AttributedString] = [:]
        func cacheInline(_ s: String) {
            guard !s.isEmpty, inline[s] == nil else { return }
            inline[s] = AIInlineMarkdownCache.getOrParse(s)
        }
        for block in doc.blocks + doc.detailBlocks {
            switch block {
            case .lead(let s), .paragraph(let s), .heading(let s):
                cacheInline(s)
            case .unorderedList(let items), .orderedList(let items):
                items.forEach(cacheInline)
            case .table(let header, let rows):
                header.forEach(cacheInline)
                rows.forEach { $0.forEach(cacheInline) }
            }
        }
        return AIResponseParsedContent(document: doc, inline: inline)
    }

    /// 后台预热历史 AI 回复排版结果：首次上屏直接命中缓存，零主线程解析与高度跳变
    static func prewarm(texts: [String]) {
        for text in texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, object(for: text) == nil else { continue }
            let built = buildContent(for: text)
            store(document: built.document, inline: built.inline, for: text)
        }
    }
}

struct AIReadableResponseView: View {
    let text: String
    let isStreaming: Bool
    var isError: Bool = false
    var onRetry: (() -> Void)? = nil

    @State private var isShowingDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 解析后的文档结构（异步解析一次，缓存复用，避免每次 body 都全文重算）
    @State private var document: AIReadableResponseDocument?
    /// 每个 block 文本对应的富文本结果缓存（避免每次 body 重复同步解析 Markdown）
    @State private var inlineCache: [String: AttributedString] = [:]

    /// 本条消息文本在进程缓存中的解析结果（未解析过为 nil）
    private var cachedContent: AIResponseParsedContent? {
        AIResponseParsedContentCache.object(for: text)
    }

    /// 纯函数：将流式文本按最后一个双换行拆为「已定型前缀」和「正在吐字的尾段」
    nonisolated static func splitStreamingText(_ sanitized: String) -> (stablePrefix: String, activeTail: String) {
        guard let range = sanitized.range(of: "\n\n", options: .backwards) else {
            return ("", sanitized)
        }
        let prefix = String(sanitized[..<range.lowerBound])
        let tail = String(sanitized[range.upperBound...])
        return (prefix, tail)
    }

    private struct ParseTaskKey: Hashable {
        let text: String
        let isStreaming: Bool
        let isError: Bool
    }

    var body: some View {
        Group {
            if isStreaming && text.isEmpty {
                typingIndicator
            } else if isStreaming {
                streamingContent
            } else if isError {
                errorContent
            } else {
                readableContent
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 必须同时绑定 text + isStreaming + isError：
        // 此前只绑 text，流式结束时 text 未变导致 .task 不重跑，原始 Markdown 永久卡在屏幕上。
        .task(id: ParseTaskKey(text: text, isStreaming: isStreaming, isError: isError)) {
            guard !isStreaming, !isError, !text.isEmpty else {
                if isError || text.isEmpty {
                    document = nil
                    inlineCache.removeAll(keepingCapacity: true)
                }
                return
            }
            // 进程缓存命中（第二次及以后进屏）：直接复用，不再后台解析
            if let cached = cachedContent {
                document = cached.document
                inlineCache = cached.inline
                return
            }
            let source = text
            let (parsedDoc, parsedInline) = await Self.parseDocumentAndInline(source)
            guard source == text else { return }
            AIResponseParsedContentCache.store(document: parsedDoc, inline: parsedInline, for: source)
            document = parsedDoc
            inlineCache = parsedInline
        }
    }

    /// 后台解析文档结构 + 预解析所有 block 的行内富文本，一次性返回缓存结果。
    private static func parseDocumentAndInline(
        _ text: String
    ) async -> (AIReadableResponseDocument, [String: AttributedString]) {
        await Task.detached(priority: .utility) {
            let built = AIResponseParsedContentCache.buildContent(for: text)
            return (built.document, built.inline)
        }.value
    }

    private var typingIndicator: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color.holoToolTextSecondary.opacity(0.55))
                    .frame(width: 6, height: 6)
                    .modifier(AIReadingDotAnimation(delay: Double(index) * 0.18))
            }
        }
        .padding(.vertical, 8)
        .accessibilityLabel(String(localized: "Holo 正在回复"))
    }

    private static func resolvedStableBlocks(for prefix: String, hasActiveTail: Bool) -> [AIReadableResponseBlock] {
        var blocks = AIStreamingBlockPrefixCache.blocks(for: prefix)
        if let first = blocks.first,
           case .paragraph(let firstText) = first,
           firstText.count <= 80,
           blocks.count > 1 || hasActiveTail {
            blocks[0] = .lead(firstText)
        }
        return blocks
    }

    /// 流式阶段分段锁缓存排版：已双换行定型的前缀走块缓存与行内缓存（O(1)），
    /// 每帧仅重算末尾正在吐字的最后一段，彻底解决长回复越吐越卡与机身发热。
    @ViewBuilder
    private var streamingContent: some View {
        let sanitized = MarkdownAttributedStringRenderer.sanitizeStreamingBlockTail(text)
        let (stablePrefix, activeTail) = Self.splitStreamingText(sanitized)
        let hasTail = !activeTail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let settled = Self.resolvedStableBlocks(for: stablePrefix, hasActiveTail: hasTail)
        let tailDoc = hasTail
            ? AIReadableResponseParser.parse(activeTail)
            : AIReadableResponseDocument(blocks: [], detailBlocks: [])

        if settled.isEmpty && tailDoc.blocks.isEmpty {
            typingIndicator
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if !settled.isEmpty {
                    blockList(settled, isStreamingContext: false)
                }
                if !tailDoc.blocks.isEmpty {
                    blockList(tailDoc.blocks, isStreamingContext: true)
                }
            }
        }
    }

    @ViewBuilder
    private var readableContent: some View {
        // 首帧未命中进程缓存时，一次同步解析并立即写入缓存，
        // 避免后续 .task 再次触发后台重算与整页二次刷新。
        if let document {
            structuredContent(document)
        } else if let cached = cachedContent {
            structuredContent(cached.document)
        } else {
            let built = Self.buildAndCacheIfNeeded(for: text)
            if built.document.blocks.isEmpty {
                Text(inlineAttributedString(text))
                    .font(.body)
                    .foregroundColor(.holoToolText)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                structuredContent(built.document)
            }
        }
    }

    private static func buildAndCacheIfNeeded(for text: String) -> AIResponseParsedContent {
        if let hit = AIResponseParsedContentCache.object(for: text) {
            return hit
        }
        let built = AIResponseParsedContentCache.buildContent(for: text)
        AIResponseParsedContentCache.store(document: built.document, inline: built.inline, for: text)
        return built
    }

    @ViewBuilder
    private func structuredContent(_ document: AIReadableResponseDocument) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            blockList(document.blocks)

            if document.hasDetails {
                detailDisclosure(detailBlocks: document.detailBlocks)
            }
        }
    }

    private var errorContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(inlineAttributedString(text))
                .font(.body)
                .foregroundColor(.holoToolText)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)

            if let onRetry {
                Button(action: onRetry) {
                    Label("重新发送", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.holoToolError)
                }
                .buttonStyle(.plain)
                .accessibilityHint(String(localized: "重新发送上一条消息"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.holoError.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.holoError.opacity(0.22), lineWidth: 1)
        }
    }

    private func detailDisclosure(detailBlocks: [AIReadableResponseBlock]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                withAnimation(HoloAnimation.standard) {
                    isShowingDetails.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(isShowingDetails ? String(localized: "收起详细分析") : String(localized: "展开更多分析"))
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(isShowingDetails ? 180 : 0))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.holoPrimary)
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isShowingDetails ? String(localized: "已展开") : String(localized: "已收起"))

            if isShowingDetails {
                blockList(detailBlocks)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func blockList(_ blocks: [AIReadableResponseBlock], isStreamingContext: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block, isStreamingContext: isStreamingContext)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: AIReadableResponseBlock, isStreamingContext: Bool = false) -> some View {
        switch block {
        case .lead(let text):
            Text(inlineAttributedString(text, streaming: isStreamingContext))
                .font(.body.weight(.semibold))
                .foregroundColor(.holoToolText)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)

        case .paragraph(let text):
            Text(inlineAttributedString(text, streaming: isStreamingContext))
                .font(.body)
                .foregroundColor(.holoToolText)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)

        case .heading(let text):
            Text(inlineAttributedString(text, streaming: isStreamingContext))
                .font(.headline)
                .foregroundColor(.holoToolText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

        case .unorderedList(let items):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle()
                            .fill(Color.holoPrimary)
                            .frame(width: 5, height: 5)
                        listText(item, streaming: isStreamingContext)
                    }
                }
            }

        case .orderedList(let items):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1).")
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                            .foregroundColor(.holoPrimary)
                            .frame(minWidth: 20, alignment: .trailing)
                        listText(item, streaming: isStreamingContext)
                    }
                }
            }

        case .table(let header, let rows):
            tableBlock(header: header, rows: rows)
        }
    }

    /// AI 表格：竖线表格的自绘卡片。≤4 列均分占满气泡宽度；更宽时横向滚动兜底。
    @ViewBuilder
    private func tableBlock(header: [String], rows: [[String]]) -> some View {
        let columnCount = max(header.count, rows.map(\.count).max() ?? 0)

        if columnCount > 4 {
            ScrollView(.horizontal, showsIndicators: false) {
                tableRows(header: header, rows: rows, columnCount: columnCount, fillsWidth: false)
            }
        } else if columnCount > 0 {
            tableRows(header: header, rows: rows, columnCount: columnCount, fillsWidth: true)
        }
    }

    private func tableRows(
        header: [String],
        rows: [[String]],
        columnCount: Int,
        fillsWidth: Bool
    ) -> some View {
        // Grid 让所有行共享列宽：横滚模式下各行动态内容也不会列错位
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(0..<columnCount, id: \.self) { column in
                    tableCell(
                        column < header.count ? header[column] : "",
                        isHeader: true,
                        fillsWidth: fillsWidth
                    )
                    .background(Color.holoToolText.opacity(0.045))
                }
            }

            tableDividerRow(columnCount: columnCount, color: Color.holoToolText.opacity(0.14))

            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    tableDividerRow(columnCount: columnCount, color: Color.holoDivider.opacity(0.75))
                }

                GridRow {
                    ForEach(0..<columnCount, id: \.self) { column in
                        tableCell(
                            column < row.count ? row[column] : "",
                            isHeader: false,
                            fillsWidth: fillsWidth
                        )
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.holoToolBorder.opacity(0.5), lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func tableDividerRow(columnCount: Int, color: Color) -> some View {
        GridRow {
            ForEach(0..<columnCount, id: \.self) { _ in
                Rectangle()
                    .fill(color)
                    .frame(height: 0.5)
            }
        }
    }

    @ViewBuilder
    private func tableCell(_ text: String, isHeader: Bool, fillsWidth: Bool) -> some View {
        let content = Text(inlineAttributedString(text))
            .font(isHeader ? .caption.weight(.semibold) : .caption)
            .foregroundColor(isHeader ? .holoToolTextSecondary : .holoToolText)
            .lineSpacing(3)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

        if fillsWidth {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            // 横滚模式：单元格按内容单行展开决定列宽，再拉伸铺满列轨道，
            // 让表头背景在列内无缝连续
            content
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func listText(_ text: String, streaming: Bool = false) -> some View {
        Text(inlineAttributedString(text, streaming: streaming))
            .font(.body)
            .foregroundColor(.holoToolText)
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func inlineAttributedString(_ text: String, streaming: Bool = false) -> AttributedString {
        // 三级缓存：非流式优先读预填缓存 → 文档进程缓存 → 行内进程缓存；流式仅实时解析尾段。
        if !streaming {
            if let cached = inlineCache[text] {
                return cached
            }
            if let cached = cachedContent?.inline[text] {
                return cached
            }
            return AIInlineMarkdownCache.getOrParse(text)
        }
        return MarkdownAttributedStringRenderer.parseInlineSync(text, streaming: true)
            ?? AttributedString(text)
    }
}

private struct AIReadingDotAnimation: ViewModifier {
    let delay: Double
    func body(content: Content) -> some View {
        content.holoAmbientOpacity(dimmed: 0.3, duration: 0.65, delay: delay)
    }
}
