//
//  MacRichTextEditor.swift
//  HoloMac
//
//  想法模块 Mac 编辑核心：NSTextView（AppKit）封装
//
//  与 iOS MarkdownTextView 同一条数据管线的 Mac 端实现：
//  - 打开渲染 / 序列化回写全部复用 MarkdownTextView 共享扩展，
//    节点模型（HoloContentNode）与富文本属性键两端同一份；
//  - 完整经典笔记交互：实时 Markdown 块级/行内语法触发、列表续行与回车换行、
//    Backspace 一键退出列表/标题/引用、Tab/Shift+Tab 多级缩进、有序列表自动重排、
//    点击切换待办复选框、引用左竖线与分割线绘制、全套桌面快捷键；
//  - 禁用 macOS 自动替换/文本补全/行内预测/数学表达式/写作工具浮标，避免干扰输入；
//  - IME 组字（marked text）期间不做任何程序化重写与触发检测。
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 存储访问辅助

extension NSTextView {
    /// macOS 的 textStorage 声明为可选；init(frame:) 创建的 NSTextView 恒有存储
    var editorStorage: NSTextStorage {
        guard let textStorage else {
            fatalError("NSTextView 缺少 textStorage")
        }
        return textStorage
    }
}

// MARK: - NSTextView 子类

/// 编辑器正文视图：快捷键、自定义块级绘制、复选框点击、链接点击与语义剪贴板挂点。
final class MacEditorTextView: NSTextView {

    /// ⌘B/⌘I/⌘U 等格式命令：与工具栏按钮走同一条 pendingAction 管线
    var onFormatCommand: ((MarkdownEditorAction) -> Void)?
    /// 语义复制（copy/cut）：选区触碰 Token 时展开到整段并写入 Holo 节点 JSON；返回 true 表示已接管
    var onSemanticCopy: ((NSRange, Bool) -> Bool)?
    /// 语义粘贴（paste）：优先恢复 Holo 节点身份，其次图片/链接/Markdown 智能粘贴；返回 true 表示已接管
    var onPaste: (() -> Bool)?
    /// 纯文本粘贴（⌘⇧V / ⌥⌘⇧V）：忽略剪贴板图片、链接包装与 Markdown 解析，只粘贴纯文字
    var onPastePlainText: (() -> Bool)?
    /// 点按待办复选框字符：传入字符偏移，返回 true 表示已消费点击
    var onToggleCheckbox: ((Int) -> Bool)?
    /// 非组字态下，在按键送入输入法（IMK）前拦截行首 Markdown 列表/块级相关按键，
    /// 避免微信输入法等第三方 IME 捕获「-」「*」「1.」「空格」「回车」「退格」后弹出「12/34 >」自动编号浮标或重复续号
    var onInterceptBlockSpaceKey: (() -> Bool)?
    var onInterceptReturnKey: (() -> Bool)?
    var onInterceptBackspaceKey: (() -> Bool)?
    var onInterceptListPrefixCharKey: ((String) -> Bool)?

    @available(macOS 15.0, *)
    override var supportsAdaptiveImageGlyph: Bool {
        get { false }
        set {}
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // IME 组字期间绝不拦截快捷键，避免改写 textStorage 打断中文拼音输入
        guard !hasMarkedText() else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = (event.charactersIgnoringModifiers ?? "").lowercased()
        let keyCode = event.keyCode

        if flags == .command {
            switch key {
            case "b":
                onFormatCommand?(.toggleBold)
                return true
            case "i":
                onFormatCommand?(.toggleItalic)
                return true
            case "u":
                onFormatCommand?(.toggleUnderline)
                return true
            case "e":
                onFormatCommand?(.toggleInlineCode)
                return true
            case "]":
                onFormatCommand?(.indentList)
                return true
            case "[":
                onFormatCommand?(.outdentList)
                return true
            case "\\":
                onFormatCommand?(.clearFormatting)
                return true
            default:
                break
            }
        } else if flags == [.command, .shift] {
            if key == "x" {
                onFormatCommand?(.toggleStrikethrough)
                return true
            } else if key == "7" || keyCode == 26 {
                onFormatCommand?(.insertOrderedList)
                return true
            } else if key == "8" || keyCode == 28 {
                onFormatCommand?(.insertUnorderedList)
                return true
            } else if key == "9" || keyCode == 25 {
                onFormatCommand?(.toggleChecklist)
                return true
            } else if key == "." || key == ">" {
                onFormatCommand?(.toggleBlockquote)
                return true
            } else if key == "v" {
                if onPastePlainText?() == true { return true }
            }
        } else if flags == [.command, .option, .shift] {
            if key == "v" {
                if onPastePlainText?() == true { return true }
            }
        } else if flags == [.command, .option] {
            if key == "0" || keyCode == 29 {
                onFormatCommand?(.setHeading(level: nil))
                return true
            } else if key == "1" || keyCode == 18 {
                onFormatCommand?(.setHeading(level: 1))
                return true
            } else if key == "2" || keyCode == 19 {
                onFormatCommand?(.setHeading(level: 2))
                return true
            } else if key == "3" || keyCode == 20 {
                onFormatCommand?(.setHeading(level: 3))
                return true
            }
        }

        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers.isEmpty {
                // 49 = Space：命中行首块级 Markdown 触发（- / * / + / 1. / [] / # / >）时直截
                if event.keyCode == 49, onInterceptBlockSpaceKey?() == true {
                    return
                }
                // 36 = Return, 76 = Numpad Enter：命中列表续行/退出/分割线/标题回车规则时直截
                if (event.keyCode == 36 || event.keyCode == 76), onInterceptReturnKey?() == true {
                    return
                }
                // 51 = Backspace：命中退出列表/标题/引用规则时直截，避免 IME 自动删前缀冲突
                if event.keyCode == 51, onInterceptBackspaceKey?() == true {
                    return
                }
                // 47 = '.'（含小键盘 65）：行首 1..999 或单字母后按句点直插 ASCII '.'，防止微信输入法在「1.」直接弹 12/34 角标
                if (event.keyCode == 47 || event.keyCode == 65), onInterceptListPrefixCharKey?(".") == true {
                    return
                }
                // 27 = '-'（含小键盘 78）：行首（或连打 --- 分割线）直插 '-'
                if (event.keyCode == 27 || event.keyCode == 78), onInterceptListPrefixCharKey?("-") == true {
                    return
                }
            } else if modifiers == .shift {
                // 28 = '*'（Shift+8）、24 = '+'（Shift+=）：行首直插，避免触发 IME 列表浮标
                if event.keyCode == 28, onInterceptListPrefixCharKey?("*") == true {
                    return
                }
                if event.keyCode == 24, onInterceptListPrefixCharKey?("+") == true {
                    return
                }
            }
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let storage = editorStorage
        if storage.length > 0 {
            let charIndex = characterIndexForInsertion(at: point)
            let probes = [charIndex, max(0, charIndex - 1)]
            for probe in probes where probe >= 0 && probe < storage.length {
                if let onToggleCheckbox {
                    let ns = storage.string as NSString
                    let ch = ns.substring(with: NSRange(location: probe, length: 1))
                    if (ch == "☐" || ch == "☑"),
                       storage.attribute(.holoChecklistState, at: probe, effectiveRange: nil) != nil,
                       onToggleCheckbox(probe) {
                        return
                    }
                }
                if event.modifierFlags.contains(.command),
                   let urlString = storage.attribute(.holoLinkURL, at: probe, effectiveRange: nil) as? String,
                   let url = URL(string: urlString) {
                    NSWorkspace.shared.open(url)
                    return
                }
            }
        }
        super.mouseDown(with: event)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        Self.drawBlockDecorations(in: self, dirtyRect: rect)
    }

    /// 供编辑态与只读态共用的块级装饰绘制（引用左竖线 + 分割线细线）
    static func drawBlockDecorations(in textView: NSTextView, dirtyRect: NSRect) {
        let storage = textView.editorStorage
        guard storage.length > 0,
              let tlm = textView.textLayoutManager,
              let cm = tlm.textContentManager else { return }

        tlm.ensureLayout(for: tlm.documentRange)
        let origin = textView.textContainerOrigin
        let containerWidth = textView.textContainer?.containerSize.width ?? textView.bounds.width
        let quoteColor = (NSColor(named: "Primary") ?? NSColor(Color.holoPrimary)).withAlphaComponent(0.6)
        let hrColor = (NSColor(named: "Divider") ?? NSColor.separatorColor).withAlphaComponent(0.75)

        tlm.enumerateTextLayoutFragments(from: cm.documentRange.location, options: [.ensuresLayout]) { fragment in
            var frame = fragment.layoutFragmentFrame
            frame.origin.x += origin.x
            frame.origin.y += origin.y
            if frame.maxY < dirtyRect.minY { return true }
            if frame.minY > dirtyRect.maxY { return false }

            let charLocation = cm.offset(from: cm.documentRange.location, to: fragment.rangeInElement.location)
            guard charLocation >= 0 && charLocation < storage.length else { return true }

            let attrs = storage.attributes(at: charLocation, effectiveRange: nil)
            if (attrs[.holoBlockquote] as? Bool) == true {
                quoteColor.setFill()
                let barRect = NSRect(x: origin.x + 2, y: frame.minY + 2, width: 2.5, height: max(8, frame.height - 4))
                NSBezierPath(roundedRect: barRect, xRadius: 1.25, yRadius: 1.25).fill()
            } else if (attrs[.holoHorizontalRule] as? Bool) == true {
                hrColor.setFill()
                let lineRect = NSRect(x: origin.x, y: floor(frame.midY), width: max(40, containerWidth), height: 1)
                lineRect.fill()
            }
            return true
        }
    }

    override func copy(_ sender: Any?) {
        if let onSemanticCopy, onSemanticCopy(selectedRange(), false) { return }
        super.copy(sender)
    }

    override func cut(_ sender: Any?) {
        if let onSemanticCopy, onSemanticCopy(selectedRange(), true) { return }
        super.cut(sender)
    }

    override func paste(_ sender: Any?) {
        if let onPaste, onPaste() { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if let onPastePlainText, onPastePlainText() { return }
        super.pasteAsPlainText(sender)
    }

    /// 向输入法暴露光标前文上下文时，隐藏当前行的列表前缀（• / ◦ / ▪ / 1. / ☐ / ☑ / 待触发的 - * + 1.）：
    /// 与 Web/Electron 编辑器把列表符号放进 CSS ::marker 而非正文节点一致，
    /// 避免微信输入法等第三方 IME 读到列表前缀后弹出「12/34 >」自动编号浮标或与编辑器续行冲突；
    /// 列表正文及中文组字（markedRange）保持完整返回，不影响联想与选词。
    override func attributedSubstring(
        forProposedRange range: NSRange,
        actualRange: NSRangePointer?
    ) -> NSAttributedString? {
        let storage = editorStorage
        let totalLength = storage.length
        guard totalLength > 0,
              range.location != NSNotFound,
              range.location < totalLength else {
            return super.attributedSubstring(forProposedRange: range, actualRange: actualRange)
        }

        // 用户主动框选文字（如查词/系统服务）时保持原样返回
        let selection = selectedRange()
        if selection.length > 0 && range == selection {
            return super.attributedSubstring(forProposedRange: range, actualRange: actualRange)
        }

        let ns = storage.string as NSString
        let endLoc = min(totalLength, NSMaxRange(range))
        let lineStart = MarkdownTextView.lineStart(in: ns, before: endLoc)
        let lineRange = ns.lineRange(for: NSRange(location: lineStart, length: 0))
        var lineContentEnd = NSMaxRange(lineRange)
        while lineContentEnd > lineStart {
            let ch = ns.character(at: lineContentEnd - 1)
            if ch == 0x0A || ch == 0x0D {
                lineContentEnd -= 1
            } else {
                break
            }
        }
        let fullLine = ns.substring(with: NSRange(location: lineStart, length: lineContentEnd - lineStart))

        let maskedPrefixLength: Int? = {
            if let parsed = MarkdownEditingRules.parseListLine(fullLine) {
                return parsed.prefixUTF16Length
            }
            let beforeCaret = ns.substring(with: NSRange(location: lineStart, length: max(0, endLoc - lineStart)))
            if let trigger = MarkdownEditingRules.detectBlockSpaceTrigger(lineBeforeCaret: beforeCaret) {
                switch trigger {
                case .unorderedList(let len), .orderedList(_, let len), .checklist(_, _, let len):
                    return len
                case .heading, .blockquote:
                    return nil
                }
            }
            return nil
        }()

        guard let prefixLen = maskedPrefixLength else {
            return super.attributedSubstring(forProposedRange: range, actualRange: actualRange)
        }

        var contentStart = min(totalLength, lineStart + prefixLen)
        if hasMarkedText() {
            let marked = markedRange()
            if marked.location != NSNotFound {
                contentStart = min(contentStart, marked.location)
            }
        }

        guard endLoc >= contentStart, range.location < contentStart else {
            return super.attributedSubstring(forProposedRange: range, actualRange: actualRange)
        }

        let adjustedLength = endLoc - contentStart
        let adjustedRange = NSRange(location: contentStart, length: adjustedLength)
        if adjustedLength == 0 {
            actualRange?.pointee = adjustedRange
            return NSAttributedString(string: "")
        }
        return super.attributedSubstring(forProposedRange: adjustedRange, actualRange: actualRange)
    }
}

// MARK: - MacRichTextEditor（NSViewRepresentable）

/// Mac 富文本编辑器：能力对齐并超越 iOS MarkdownTextView
struct MacRichTextEditor: NSViewRepresentable {

    @Binding var text: String
    @Binding var pendingAction: MarkdownEditorAction?
    @Binding var formatState: TypingFormatState
    @Binding var triggerContext: EditorTriggerContext?
    @Binding var selectedToken: HoloContentNode?
    @Binding var tokenMenuRect: CGRect?
    @Binding var caretRect: CGRect

    var initialRichJSON: String? = nil
    var presentationStyle: ThoughtStyle = .plain
    var autoFocus: Bool = false
    var placeholder: String? = nil
    var reloadToken: Int = 0
    var onNodesChange: (([HoloContentNode]) -> Void)? = nil
    var onVoiceNoticeChange: ((ThoughtVoiceNoticeMode?) -> Void)? = nil
    var onSuggestionCommand: ((SuggestionKeyboardCommand) -> Void)? = nil
    var suggestionKeyboardEnabled: Bool = false
    var suggestionKeyboardHasItems: Bool = false
    var onCompositionChange: ((Bool) -> Void)? = nil
    /// 正文文档高度变化回调（就地编辑时，父视图据此把图片缩略条排在正文下方）
    var onDocumentHeightChange: ((CGFloat) -> Void)? = nil
    /// 滚动区底部留白（长文时给贴底的图片缩略条让位，避免盖住最后几行）
    var bottomContentInset: CGFloat = 0
    var onConvertToTask: ((String?, NSRange?) -> Void)? = nil
    /// 粘贴截图/图片文件回调（收到原始图片 Data 数组，交由上层纳入附件/暂存条）
    var onPasteImages: (([Data]) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            formatState: $formatState,
            triggerContext: $triggerContext,
            selectedToken: $selectedToken,
            tokenMenuRect: $tokenMenuRect,
            caretRect: $caretRect)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = MacEditorTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.font = MarkdownTextView.baseFont
        textView.typingAttributes = MarkdownTextView.baseAttributes
        textView.textColor = MarkdownTextView.baseTextColor
        textView.drawsBackground = false
        textView.isRichText = true
        textView.isSelectable = true
        textView.isEditable = true
        textView.allowsUndo = true

        // 全面禁用 macOS 自动替换/智能破折号/预测/数学表达式/写作工具浮标，
        // 避免输入「- 」或「---」时被系统弹窗（如数字/符号浮标）或自动替字符打断。
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.usesRuler = false
        textView.allowsCharacterPickerTouchBarItem = false
        if #available(macOS 14.0, *) {
            textView.inlinePredictionType = .no
        }
        if #available(macOS 15.0, *) {
            textView.writingToolsBehavior = .none
            textView.mathExpressionCompletionType = .no
        }

        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: 16, height: 14)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        textView.onFormatCommand = { action in
            self.pendingAction = action
        }
        textView.onSemanticCopy = { [weak textView] range, deletes in
            guard let textView else { return false }
            return context.coordinator.performSemanticCopy(in: textView, range: range, deletes: deletes)
        }
        textView.onPaste = { [weak textView] in
            guard let textView else { return false }
            return context.coordinator.performPaste(in: textView)
        }
        textView.onPastePlainText = { [weak textView] in
            guard let textView else { return false }
            return context.coordinator.performPastePlainText(in: textView)
        }
        textView.onToggleCheckbox = { [weak textView] charIndex in
            guard let textView else { return false }
            return context.coordinator.toggleCheckbox(at: charIndex, in: textView)
        }
        textView.onInterceptBlockSpaceKey = { [weak textView] in
            guard let textView else { return false }
            return context.coordinator.interceptBlockSpaceKey(in: textView)
        }
        textView.onInterceptReturnKey = { [weak textView] in
            guard let textView else { return false }
            return context.coordinator.interceptReturnKey(in: textView)
        }
        textView.onInterceptBackspaceKey = { [weak textView] in
            guard let textView else { return false }
            return context.coordinator.interceptBackspaceKey(in: textView)
        }
        textView.onInterceptListPrefixCharKey = { [weak textView] char in
            guard let textView else { return false }
            return context.coordinator.interceptListPrefixCharKey(char, in: textView)
        }

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let initialNodes = RichContentSerializer.nodes(richJSON: initialRichJSON, fallbackPlainText: text)
        let initialAttributed = MarkdownTextView.makeAttributedText(from: initialNodes)
        textView.editorStorage.setAttributedString(
            Self.applyingMacHorizontalRuleAppearance(
                to: MarkdownTextView.applyingEditorLineSpacing(to: initialAttributed)))

        let canonicalMarkdown = RichContentSerializer.plainText(from: initialNodes)
        context.coordinator.lastKnownMarkdown = canonicalMarkdown
        context.coordinator.lastAppliedRichJSON = initialRichJSON
        context.coordinator.lastAppliedReloadToken = reloadToken
        context.coordinator.lastKnownTextLength = textView.editorStorage.length
        context.coordinator.nodes = initialNodes
        context.coordinator.presentationStyle = presentationStyle
        context.coordinator.onNodesChange = onNodesChange
        context.coordinator.onVoiceNoticeChange = onVoiceNoticeChange
        context.coordinator.onSuggestionCommand = onSuggestionCommand
        context.coordinator.onCompositionChange = onCompositionChange
        context.coordinator.onConvertToTask = onConvertToTask
        context.coordinator.onPasteImages = onPasteImages
        context.coordinator.attachPlaceholder(
            text: placeholder, font: MarkdownTextView.baseFont, in: textView)
        ThoughtEditorAppearance.apply(presentationStyle, to: textView)
        context.coordinator.refreshTypingAttributes(for: textView)
        context.coordinator.observeScrollViewClipView(scrollView)
        context.coordinator.observeDocumentHeight(of: textView)
        context.coordinator.observeStorageGeneration(of: textView)

        if initialRichJSON != nil, canonicalMarkdown != text {
            let coordinator = context.coordinator
            DispatchQueue.main.async {
                if coordinator.boundText == text {
                    coordinator.setBoundText(canonicalMarkdown)
                }
            }
        }

        if autoFocus {
            context.coordinator.pendingFocus = true
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MacEditorTextView else { return }
        context.coordinator.onNodesChange = onNodesChange
        context.coordinator.onVoiceNoticeChange = onVoiceNoticeChange
        context.coordinator.onSuggestionCommand = onSuggestionCommand
        context.coordinator.onCompositionChange = onCompositionChange
        context.coordinator.onConvertToTask = onConvertToTask
        context.coordinator.onPasteImages = onPasteImages
        context.coordinator.suggestionKeyboardEnabled = suggestionKeyboardEnabled
        context.coordinator.suggestionKeyboardHasItems = suggestionKeyboardHasItems
        context.coordinator.onDocumentHeightChange = onDocumentHeightChange
        let targetBottomInset = bottomContentInset
        if scrollView.contentInsets.bottom != targetBottomInset {
            scrollView.contentInsets.bottom = targetBottomInset
            scrollView.scrollerInsets.bottom = targetBottomInset
        }

        // 展示区宽度变化会让正文重新换行：高度可能变了，重报一次
        DispatchQueue.main.async { [weak textView] in
            guard let textView, textView.window != nil else { return }
            MainActor.assumeIsolated {
                // 只有展示区宽度变了才会重新换行；每次 updateNSView 都量一遍高度是纯浪费
                let width = textView.bounds.width
                guard width != context.coordinator.lastHeightProbeWidth else { return }
                context.coordinator.lastHeightProbeWidth = width
                context.coordinator.reportDocumentHeight(of: textView)
            }
        }

        if context.coordinator.presentationStyle != presentationStyle {
            context.coordinator.presentationStyle = presentationStyle
            if !textView.hasMarkedText() {
                ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                context.coordinator.refreshTypingAttributes(for: textView)
            }
        }

        if context.coordinator.pendingFocus, textView.window != nil {
            context.coordinator.pendingFocus = false
            textView.window?.makeFirstResponder(textView)
        }

        if context.coordinator.lastAppliedReloadToken != reloadToken {
            context.coordinator.lastAppliedReloadToken = reloadToken
            guard !context.coordinator.hasLocalEdits, !textView.hasMarkedText() else { return }
            context.coordinator.rehydrateContent(
                in: textView, richJSON: initialRichJSON, fallbackText: text)
            return
        }

        if let protectedMarkdown = context.coordinator.replacementForHostText(text) {
            let coordinator = context.coordinator
            DispatchQueue.main.async {
                if coordinator.boundText != protectedMarkdown {
                    coordinator.restoreBoundText(protectedMarkdown)
                }
            }
            return
        }

        if let action = pendingAction {
            guard !context.coordinator.isPendingActionScheduled else { return }
            context.coordinator.isPendingActionScheduled = true
            let coordinator = context.coordinator
            let actionBinding = $pendingAction
            DispatchQueue.main.async {
                coordinator.perform(action: action, on: textView)
                if actionBinding.wrappedValue == action {
                    actionBinding.wrappedValue = nil
                }
                coordinator.isPendingActionScheduled = false
            }
            return
        }

        if !context.coordinator.hasLocalEdits,
           initialRichJSON != context.coordinator.lastAppliedRichJSON,
           !textView.hasMarkedText() {
            context.coordinator.rehydrateContent(
                in: textView, richJSON: initialRichJSON, fallbackText: text)
            return
        }

        if !context.coordinator.hasLocalEdits,
           !context.coordinator.isProgrammaticChange,
           !textView.hasMarkedText(),
           context.coordinator.pendingCanonicalBinding == nil,
           text != context.coordinator.lastKnownMarkdown {
            let preservedSelection = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)
            let newNodes = RichContentSerializer.nodes(fromPlainText: text)
            let attributedText = Self.applyingMacHorizontalRuleAppearance(
                to: MarkdownTextView.applyingEditorLineSpacing(
                    to: MarkdownTextView.makeAttributedText(from: newNodes)))
            context.coordinator.isProgrammaticChange = true
            textView.editorStorage.setAttributedString(attributedText)
            textView.setSelectedRange(MarkdownTextView.clampedRange(
                preservedSelection, for: attributedText.length))
            context.coordinator.isProgrammaticChange = false
            context.coordinator.lastKnownMarkdown = text
            context.coordinator.lastKnownTextLength = textView.editorStorage.length
            context.coordinator.nodes = newNodes
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            context.coordinator.refreshTypingAttributes(for: textView)
        }
        context.coordinator.updatePlaceholderVisibility(in: textView)
    }

    /// Mac 编辑态由 drawBackground 绘制通栏发丝分割线，占位字符置透明避免与细线重叠
    static func applyingMacHorizontalRuleAppearance(to source: NSAttributedString) -> NSAttributedString {
        guard source.length > 0 else { return source }
        let mutable = NSMutableAttributedString(attributedString: source)
        let fullRange = NSRange(location: 0, length: mutable.length)
        mutable.enumerateAttribute(.holoHorizontalRule, in: fullRange, options: []) { value, range, _ in
            guard (value as? Bool) == true else { return }
            mutable.addAttribute(.foregroundColor, value: NSColor.clear, range: range)
        }
        return mutable
    }
}

// MARK: - Coordinator（NSTextViewDelegate）

extension MacRichTextEditor {

    final class Coordinator: NSObject, NSTextViewDelegate {

        @Binding var text: String
        @Binding var formatState: TypingFormatState
        @Binding var triggerContext: EditorTriggerContext?
        @Binding var selectedToken: HoloContentNode?
        @Binding var tokenMenuRect: CGRect?
        @Binding var caretRect: CGRect

        var isProgrammaticChange = false
        var lastKnownMarkdown = ""
        var lastKnownTextLength = 0
        private(set) var hasLocalEdits = false
        var isPendingActionScheduled = false
        var nodes: [HoloContentNode] = []
        var lastAppliedRichJSON: String? = nil
        var lastAppliedReloadToken = 0
        var presentationStyle: ThoughtStyle = .plain

        var onNodesChange: (([HoloContentNode]) -> Void)?
        var onVoiceNoticeChange: ((ThoughtVoiceNoticeMode?) -> Void)?
        private var voiceReplacement: ThoughtVoiceReplacement?
        private var voiceSegment: [HoloContentNode] = []
        private var voiceFailedSource: String?
        private var voiceFailedRange: NSRange?
        private var voiceFailedExpectedDocument: String?
        private var voiceFailedSegment: [HoloContentNode] = []
        private var activeVoiceNotice: ThoughtVoiceNoticeMode?
        var onSuggestionCommand: ((SuggestionKeyboardCommand) -> Void)?
        var onCompositionChange: ((Bool) -> Void)?
        var onConvertToTask: ((String?, NSRange?) -> Void)?
        var onPasteImages: (([Data]) -> Void)?
        var onDocumentHeightChange: ((CGFloat) -> Void)?
        var suggestionKeyboardEnabled = false
        var suggestionKeyboardHasItems = false
        var pendingFocus = false

        private var activeTrigger: EditorTriggerContext?
        var pendingCanonicalBinding: String?
        private var selectedTokenRange: NSRange?
        private var lastSelectionLocation = 0
        /// 防重入闸：防止 selectionChange 内部间接改动属性/选区时再次触发 textViewDidChangeSelection 导致栈溢出
        private var isHandlingSelectionChange = false
        private var lastPublishedTrigger: EditorTriggerContext?
        private var suppressedTriggerLocation: Int?
        private var lastReportedComposing = false

        // 用户显式切换的格式状态（sticky toggle）
        var explicitBold: Bool? = nil
        var explicitItalic: Bool? = nil
        var explicitUnderline: Bool? = nil
        var explicitStrikethrough: Bool? = nil
        var explicitInlineCode: Bool? = nil
        var explicitColorHex: String? = nil

        private var placeholderLabel: NSTextField?
        private var clipViewObserver: NSObjectProtocol?
        /// 正文存储的编辑代数：任何字符/属性改动（含程序化改动）都会 +1，用于缓存整篇扫描结果
        private var storageGeneration = 0
        private var storageObserver: NSObjectProtocol?
        private weak var liveStorage: NSTextStorage?
        private var taskSpanCache: (generation: Int, spans: [TaskSourceSpan])?
        /// 最近一次上报给宿主的正文高度（去重，避免每次按键都触发宿主状态写入）
        private var lastReportedDocumentHeight: CGFloat = -1
        var lastHeightProbeWidth: CGFloat = -1
        /// 正文文档高度（随内容增减 / 换行）变化的观察者
        private var documentHeightObserver: NSObjectProtocol?

        init(
            text: Binding<String>,
            formatState: Binding<TypingFormatState>,
            triggerContext: Binding<EditorTriggerContext?>,
            selectedToken: Binding<HoloContentNode?>,
            tokenMenuRect: Binding<CGRect?>,
            caretRect: Binding<CGRect>
        ) {
            self._text = text
            self._formatState = formatState
            self._triggerContext = triggerContext
            self._selectedToken = selectedToken
            self._tokenMenuRect = tokenMenuRect
            self._caretRect = caretRect
        }

        deinit {
            if let clipViewObserver {
                NotificationCenter.default.removeObserver(clipViewObserver)
            }
            if let documentHeightObserver {
                NotificationCenter.default.removeObserver(documentHeightObserver)
            }
            if let storageObserver {
                NotificationCenter.default.removeObserver(storageObserver)
            }
        }

        // MARK: - 正文绑定（会话所有权）

        var boundText: String { text }

        func setBoundText(_ value: String) {
            guard text != value else { return }
            text = value
        }

        func publishLocalMarkdown(_ value: String) {
            hasLocalEdits = true
            lastKnownMarkdown = value
            if text != value {
                text = value
            }
        }

        func replacementForHostText(_ incoming: String) -> String? {
            guard hasLocalEdits, incoming != lastKnownMarkdown else { return nil }
            return lastKnownMarkdown
        }

        func restoreBoundText(_ value: String) {
            text = value
        }

        private func clearExplicitOverrides() {
            explicitBold = nil
            explicitItalic = nil
            explicitUnderline = nil
            explicitStrikethrough = nil
            explicitInlineCode = nil
            explicitColorHex = nil
        }

        // MARK: - 内容水合

        func rehydrateContent(in textView: NSTextView, richJSON: String?, fallbackText: String) {
            guard !hasLocalEdits, !textView.hasMarkedText() else { return }
            let hydratedNodes = RichContentSerializer.nodes(richJSON: richJSON, fallbackPlainText: fallbackText)
            let attributed = MacRichTextEditor.applyingMacHorizontalRuleAppearance(
                to: MarkdownTextView.applyingEditorLineSpacing(
                    to: MarkdownTextView.makeAttributedText(from: hydratedNodes)))
            let preservedSelection = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: attributed.length)
            isProgrammaticChange = true
            textView.editorStorage.setAttributedString(attributed)
            textView.setSelectedRange(preservedSelection)
            isProgrammaticChange = false
            nodes = hydratedNodes
            let canonicalMarkdown = RichContentSerializer.plainText(from: hydratedNodes)
            lastKnownMarkdown = canonicalMarkdown
            lastKnownTextLength = textView.editorStorage.length
            lastSelectionLocation = preservedSelection.location
            lastAppliedRichJSON = richJSON
            hasLocalEdits = false
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
            updatePlaceholderVisibility(in: textView)
            activeTrigger = nil
            publishTrigger(nil)
            publishSelectedToken(nil)
            onNodesChange?(hydratedNodes)

            pendingCanonicalBinding = canonicalMarkdown
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingCanonicalBinding = nil
                guard self.boundText != canonicalMarkdown else { return }
                self.setBoundText(canonicalMarkdown)
            }
        }

        // MARK: - NSTextViewDelegate

        func textView(
            _ textView: NSTextView,
            completions words: [String],
            forPartialWordRange charRange: NSRange,
            indexOfSelectedItem index: UnsafeMutablePointer<Int>?
        ) -> [String] {
            // 禁用系统词句补全候选窗
            []
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            reportCompositionState(textView)
            updatePlaceholderVisibility(in: textView)
            guard !isProgrammaticChange else { return }
            guard !textView.hasMarkedText() else { return }
            let newLength = textView.editorStorage.length
            if newLength == 0 {
                // 整篇被清空（如 ⌘A + 退格）：彻底复位行内与块级 typingAttributes，避免残留标题/引用/粗体
                clearExplicitOverrides()
                textView.typingAttributes = MarkdownTextView.baseAttributes
            } else if newLength < lastKnownTextLength {
                // 发生删除回退（如行内格式闭合后按退格回到格式内部）：清除粘滞开关，跟随真实上下文
                clearExplicitOverrides()
            }
            cleanupOrphanedListParagraphStyles(in: textView)
            normalizeTaskMetadata(after: textView)
            lastKnownTextLength = newLength
            lastSelectionLocation = textView.selectedRange().location
            syncMarkdown(from: textView)
            updateTriggerState(textView)
            reportCaretRect(textView)
            refreshTypingAttributes(for: textView)
            reportDocumentHeight(of: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isHandlingSelectionChange else { return }
            isHandlingSelectionChange = true
            defer { isHandlingSelectionChange = false }

            guard let textView = notification.object as? NSTextView else { return }
            reportCompositionState(textView)
            guard !textView.hasMarkedText() else { return }

            if !isProgrammaticChange, let menuRange = selectedTokenRange {
                let selection = textView.selectedRange()
                if NSIntersectionRange(selection, menuRange).length == 0 {
                    publishSelectedToken(nil)
                }
            }

            if !isProgrammaticChange, adjustSelectionForTokenAtomicity(textView) {
                return
            }

            let selectionLocation = textView.selectedRange().location
            if !isProgrammaticChange,
               textView.editorStorage.length == lastKnownTextLength,
               selectionLocation != lastSelectionLocation {
                // 纯光标移动（未发生打字改字）→ 清除 sticky 格式开关与空行残留块级属性，跟随新位置上下文
                clearExplicitOverrides()
                var cleanedTyping = textView.typingAttributes
                cleanedTyping.removeValue(forKey: .holoHeadingLevel)
                cleanedTyping.removeValue(forKey: .holoBlockquote)
                textView.typingAttributes = cleanedTyping
            }
            lastKnownTextLength = textView.editorStorage.length
            lastSelectionLocation = selectionLocation

            refreshTypingAttributes(for: textView)
            updateTriggerState(textView)
            reportCaretRect(textView)
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard !isProgrammaticChange else { return true }
            guard let replacement = replacementString else { return true }
            guard !textView.hasMarkedText() else { return true }

            if handleTokenEditInterception(textView, range: affectedCharRange, replacementText: replacement) {
                return false
            }

            let taskId = taskIdForTextChange(range: affectedCharRange, in: textView.editorStorage)
            if let taskId {
                prepareTaskTypingAttributes(taskId: taskId, on: textView)
            }

            // 1. 空格触发块级 Markdown（- / * / + / 1. / [ ] / # / ## / ### / >）
            if replacement == " ",
               affectedCharRange.length == 0,
               handleBlockSpaceTrigger(in: textView, insertLocation: affectedCharRange.location, taskId: taskId) {
                return false
            }

            // 2. 闭合符号触发行内 Markdown（**粗体** / *斜体* / ++下划线++ / ~~删除线~~ / `代码`）
            if affectedCharRange.length == 0,
               (replacement == "*" || replacement == "~" || replacement == "+" || replacement == "`"),
               handleInlineMarkdownTrigger(in: textView, insertLocation: affectedCharRange.location, insertedChar: replacement, taskId: taskId) {
                return false
            }

            // 3. 回车键：块级续行 / 退出列表 / 分割线 / 标题回正文（拦截则返回 false，放行返回 true）
            if replacement == "\n" || replacement == "\r" {
                return !handleReturnKey(in: textView, affectedRange: affectedCharRange, taskId: taskId)
            }

            return true
        }

        func interceptBlockSpaceKey(in textView: NSTextView) -> Bool {
            guard !isProgrammaticChange, !textView.hasMarkedText() else { return false }
            let selection = textView.selectedRange()
            guard selection.length == 0 else { return false }
            let taskId = taskIdForTextChange(range: selection, in: textView.editorStorage)
            if let taskId {
                prepareTaskTypingAttributes(taskId: taskId, on: textView)
            }
            let handled = handleBlockSpaceTrigger(in: textView, insertLocation: selection.location, taskId: taskId)
            if handled {
                reportDocumentHeight(of: textView)
            }
            return handled
        }

        func interceptReturnKey(in textView: NSTextView) -> Bool {
            guard !isProgrammaticChange,
                  !textView.hasMarkedText(),
                  !suggestionKeyboardEnabled else { return false }
            let selection = textView.selectedRange()
            let taskId = taskIdForTextChange(range: selection, in: textView.editorStorage)
            if let taskId {
                prepareTaskTypingAttributes(taskId: taskId, on: textView)
            }
            let handled = handleReturnKey(in: textView, affectedRange: selection, taskId: taskId)
            if handled {
                reportDocumentHeight(of: textView)
            }
            return handled
        }

        func interceptBackspaceKey(in textView: NSTextView) -> Bool {
            guard !isProgrammaticChange, !textView.hasMarkedText() else { return false }
            let handled = handleBackspaceCommand(in: textView)
            if handled {
                reportDocumentHeight(of: textView)
            }
            return handled
        }

        /// 拦截行首可能触发微信输入法「12/34 >」列表浮标的符号键（`.` 紧跟行首数字/单字母，以及空行首的 `-` / `*` / `+`）
        func interceptListPrefixCharKey(_ char: String, in textView: NSTextView) -> Bool {
            guard !isProgrammaticChange,
                  !textView.hasMarkedText(),
                  !suggestionKeyboardEnabled else { return false }
            let selection = textView.selectedRange()
            guard selection.length == 0 else { return false }

            let ns = textView.editorStorage.string as NSString
            let lineStart = MarkdownTextView.lineStart(in: ns, before: selection.location)
            let beforeCaret = ns.substring(with: NSRange(location: lineStart, length: max(0, selection.location - lineStart)))

            let shouldIntercept: Bool
            switch char {
            case ".":
                // 行首 1..999（如 1. / 12.）或单字母（如 a. / A.）后按句点：直插 ASCII "."，阻止 IME 弹 12/34 浮标，且中文标点态也能顺手打 1.
                if let num = Int(beforeCaret), (1...999).contains(num), beforeCaret.allSatisfy(\.isASCII) {
                    shouldIntercept = true
                } else if beforeCaret.count == 1, let scalar = beforeCaret.unicodeScalars.first,
                          CharacterSet.letters.contains(scalar), beforeCaret.allSatisfy(\.isASCII) {
                    shouldIntercept = true
                } else {
                    shouldIntercept = false
                }
            case "-":
                // 空行首或正在连打分割线「---」时直插 "-"
                shouldIntercept = beforeCaret.isEmpty || beforeCaret == "-" || beforeCaret == "--"
            case "*":
                // 空行首或正在连打分割线「***」时直插 "*"
                shouldIntercept = beforeCaret.isEmpty || beforeCaret == "*" || beforeCaret == "**"
            case "+":
                shouldIntercept = beforeCaret.isEmpty
            default:
                shouldIntercept = false
            }

            guard shouldIntercept else { return false }
            insertPlain(char, on: textView)
            syncMarkdown(from: textView)
            updateTriggerState(textView)
            reportDocumentHeight(of: textView)
            return true
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if suggestionKeyboardEnabled {
                switch commandSelector {
                case #selector(NSResponder.moveUp(_:)):
                    if suggestionKeyboardHasItems {
                        onSuggestionCommand?(.moveSelection(offset: -1))
                        return true
                    }
                case #selector(NSResponder.moveDown(_:)):
                    if suggestionKeyboardHasItems {
                        onSuggestionCommand?(.moveSelection(offset: 1))
                        return true
                    }
                case #selector(NSResponder.insertNewline(_:)):
                    if suggestionKeyboardHasItems {
                        onSuggestionCommand?(.commitSelection)
                        return true
                    }
                case #selector(NSResponder.cancelOperation(_:)):
                    guard !textView.hasMarkedText() else { return false }
                    onSuggestionCommand?(.dismiss)
                    return true
                default:
                    break
                }
            }

            guard !textView.hasMarkedText(), !isProgrammaticChange else { return false }

            switch commandSelector {
            case #selector(NSResponder.deleteBackward(_:)):
                return handleBackspaceCommand(in: textView)
            case #selector(NSResponder.insertTab(_:)):
                if isSelectionInList(textView) {
                    adjustListIndentation(delta: 1, on: textView)
                    syncMarkdown(from: textView)
                    return true
                }
            case #selector(NSResponder.insertBacktab(_:)):
                if isSelectionInList(textView) {
                    adjustListIndentation(delta: -1, on: textView)
                    syncMarkdown(from: textView)
                    return true
                }
            default:
                break
            }
            return false
        }

        // MARK: - 组字状态

        private func reportCompositionState(_ textView: NSTextView) {
            let composing = textView.hasMarkedText()
            updatePlaceholderVisibility(in: textView)
            guard composing != lastReportedComposing else { return }
            lastReportedComposing = composing
            onCompositionChange?(composing)
        }

        // MARK: - 占位提示与光标 rect

        func attachPlaceholder(text: String?, font: NSFont, in textView: NSTextView) {
            guard let text, !text.isEmpty else { return }
            let label = NSTextField(labelWithString: text)
            label.font = font
            label.textColor = NSColor(named: "TextPlaceholder") ?? .secondaryLabelColor
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
            label.translatesAutoresizingMaskIntoConstraints = false
            label.isBezeled = false
            label.isEditable = false
            label.allowsEditingTextAttributes = false
            textView.addSubview(label)
            let inset = textView.textContainerInset
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: textView.topAnchor, constant: inset.height),
                label.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: inset.width),
                label.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor)
            ])
            placeholderLabel = label
            updatePlaceholderVisibility(in: textView)
        }

        func updatePlaceholderVisibility(in textView: NSTextView) {
            placeholderLabel?.isHidden = textView.editorStorage.length > 0 || textView.hasMarkedText()
        }

        func observeScrollViewClipView(_ scrollView: NSScrollView) {
            let clipView = scrollView.contentView
            clipViewObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] notification in
                guard let clipView = notification.object as? NSClipView,
                      let documentView = clipView.documentView as? NSTextView else { return }
                MainActor.assumeIsolated {
                    self?.reportCaretRect(documentView)
                }
            }
            clipView.postsBoundsChangedNotifications = true
        }

        /// 正文内容高度（排版实际用掉的高度 + 上下留白）。不用 frame：被放进展示区时
        /// NSTextView 的 frame 可能比内容高，拿 frame 当「正文有多长」会偏大
        static func documentHeight(of textView: NSTextView) -> CGFloat {
            let inset = textView.textContainerInset.height
            let used = textView.layoutManager?.usedRect(for: textView.textContainer ?? NSTextContainer())
                .height ?? 0
            return used + inset * 2
        }

        /// 去重上报：高度没变（绝大多数按键）就不打扰宿主，省掉一次 SwiftUI 状态写入
        func reportDocumentHeight(of textView: NSTextView) {
            let height = Self.documentHeight(of: textView)
            guard abs(height - lastReportedDocumentHeight) > 0.5 else { return }
            lastReportedDocumentHeight = height
            onDocumentHeightChange?(height)
        }

        /// 监听存储编辑代数，给整篇扫描类结果（任务来源区间）做缓存失效
        func observeStorageGeneration(of textView: NSTextView) {
            liveStorage = textView.editorStorage
            storageObserver = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification,
                object: textView.editorStorage,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.storageGeneration += 1 }
            }
        }

        /// 正文高度变化即上报：frame 变化（内容增减 / 重新换行）与每次输入后各报一次
        func observeDocumentHeight(of textView: NSTextView) {
            textView.postsFrameChangedNotifications = true
            documentHeightObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: textView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reportDocumentHeight(of: textView)
                }
            }
            reportDocumentHeight(of: textView)
        }

        func reportCaretRect(_ textView: NSTextView) {
            // caretRect 只用来给 #/@ 联想面板定位；面板没开时每个字符都做一次
            // firstRect（强制排版）+ 写绑定（整页重算）纯属浪费
            guard activeTrigger != nil else { return }
            caretRect = Self.rectInViewContainer(
                NSRange(location: min(textView.selectedRange().location, textView.editorStorage.length), length: 0),
                of: textView)
        }

        private static func rectInViewContainer(_ range: NSRange, of textView: NSTextView) -> CGRect {
            var actual = NSRange(location: 0, length: 0)
            let screenRect = textView.firstRect(
                forCharacterRange: NSRange(location: range.location, length: max(0, range.length)),
                actualRange: &actual)
            guard let container = textView.enclosingScrollView else {
                return CGRect(origin: .zero, size: CGSize(width: 1, height: 16))
            }
            let windowRect = textView.window?.convertFromScreen(screenRect) ?? screenRect
            let local = container.convert(windowRect, from: nil)
            let flipped = container.isFlipped
            let originY = flipped ? local.minY : container.bounds.height - local.maxY
            return CGRect(
                x: local.minX,
                y: originY,
                width: max(1, local.width),
                height: local.height)
        }

        // MARK: - 同步节点与 Markdown

        private func syncMarkdown(from textView: NSTextView) {
            markVoiceNoticeReadOnlyIfEdited(in: textView.editorStorage)
            let serializedNodes = MarkdownTextView.serializeNodes(from: textView.editorStorage)
            nodes = serializedNodes
            let markdown = RichContentSerializer.plainText(from: serializedNodes)
            publishLocalMarkdown(markdown)
            onNodesChange?(serializedNodes)
        }

        // MARK: - 触发检测与 Token 操作

        private func updateTriggerState(_ textView: NSTextView) {
            guard !textView.hasMarkedText() else { return }
            let detected = TriggerDetector.detect(
                text: textView.editorStorage.string as NSString,
                cursor: textView.selectedRange().location)

            if let detected,
               MarkdownTextView.triggerIntersectsToken(detected, in: textView.editorStorage) {
                activeTrigger = nil
                publishTrigger(nil)
                return
            }

            if let detected {
                if detected.range.location == suppressedTriggerLocation {
                    activeTrigger = nil
                    publishTrigger(nil)
                    return
                }
            } else {
                suppressedTriggerLocation = nil
            }

            activeTrigger = detected
            publishTrigger(detected)
        }

        private func dismissSuggestion() {
            suppressedTriggerLocation = activeTrigger?.range.location
            activeTrigger = nil
            publishTrigger(nil)
        }

        private func publishTrigger(_ context: EditorTriggerContext?) {
            guard context != lastPublishedTrigger else { return }
            lastPublishedTrigger = context
            DispatchQueue.main.async { [weak self] in
                self?.triggerContext = context
            }
        }

        private func publishSelectedToken(_ node: HoloContentNode?, range: NSRange? = nil) {
            if node == nil {
                selectedTokenRange = nil
                tokenMenuRect = nil
            } else if node == selectedToken, range == selectedTokenRange {
                return
            } else {
                selectedTokenRange = range
            }
            DispatchQueue.main.async { [weak self] in
                self?.selectedToken = node
            }
        }

        private func insertTriggerCharacter(_ character: String, on textView: NSTextView) {
            let safeRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)
            let currentText = textView.editorStorage.string as NSString
            let needsLeadingSpace = safeRange.location > 0
                && !InlineTagDetector.isTriggerPosition(safeRange.location, in: currentText as String)
            let insertionText = (needsLeadingSpace ? " " : "") + character
            let insertion = makeTaskAwareReplacement(
                insertionText, range: safeRange, in: textView)

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "插入触发字符"),
                newSelection: NSRange(location: safeRange.location + insertion.length, length: 0)
            ) { storage in
                storage.replaceCharacters(in: safeRange, with: insertion)
            }
            refreshTypingAttributes(for: textView)
            updateTriggerState(textView)
        }

        private func insertToken(
            type: HoloTokenType,
            id: UUID,
            displayText: String,
            snapshot: String?,
            on textView: NSTextView
        ) {
            guard let trigger = activeTrigger else { return }
            let tokenText = MarkdownTextView.applyingEditorLineSpacing(
                to: MarkdownTextView.makeTokenAttributedText(
                    type: type, id: id, displayText: displayText, snapshot: snapshot))
            let safeRange = MarkdownTextView.clampedRange(trigger.range, for: textView.editorStorage.length)
            let taskAwareToken = NSMutableAttributedString(attributedString: tokenText)
            let destinationTaskId = taskIdForTextChange(range: safeRange, in: textView.editorStorage)
            if let destinationTaskId {
                applyTaskScope(taskId: destinationTaskId, to: taskAwareToken)
            }
            let spaceLocation = safeRange.location + taskAwareToken.length
            let space = makeTaskAwareReplacement(
                " ", range: NSRange(location: NSMaxRange(safeRange), length: 0), in: textView)

            performTargetedEdit(
                on: textView,
                actionName: type == .reference ? String(localized: "插入引用") : String(localized: "插入标签"),
                newSelection: NSRange(location: spaceLocation + 1, length: 0)
            ) { storage in
                storage.replaceCharacters(in: safeRange, with: taskAwareToken)
                storage.insert(space, at: spaceLocation)
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }

            activeTrigger = nil
            publishTrigger(nil)
            refreshTypingAttributes(for: textView)
        }

        private func removeSelectedToken(on textView: NSTextView) {
            let tokenRanges = MarkdownTextView.tokenRanges(in: textView.editorStorage)
            let selection = textView.selectedRange()
            let lookupRange = selectedTokenRange ?? selection
            guard let tokenRange = tokenRanges.first(where: {
                lookupRange.length == 0
                    ? $0.location == lookupRange.location
                    : NSIntersectionRange($0, lookupRange).length > 0
            }),
                let node = MarkdownTextView.makeTokenNode(
                    from: textView.editorStorage.attributes(
                        at: tokenRange.location, effectiveRange: nil)) else { return }

            let plainText: String?
            var taskIdToRemove: UUID?
            var taskSourceLength: Int?
            var actionName = String(localized: "移除 Token")
            switch node {
            case .tag(_, let displayPath):
                plainText = displayPath
                actionName = String(localized: "移除标签")
            case .reference(_, let displayText, _):
                plainText = displayText
                actionName = String(localized: "取消引用")
            case .taskMark(_, let taskId, _, let sourceLength):
                taskIdToRemove = taskId
                taskSourceLength = sourceLength
                plainText = nil
                actionName = String(localized: "取消任务标记")
            case .text:
                return
            }

            let replacementLength = plainText.map { ($0 as NSString).length } ?? 0
            let tokenAttributes = textView.editorStorage.attributes(
                at: tokenRange.location, effectiveRange: nil)

            performTargetedEdit(
                on: textView,
                actionName: actionName,
                newSelection: NSRange(location: tokenRange.location + replacementLength, length: 0)
            ) { storage in
                if let taskIdToRemove {
                    let sourceLength = max(0, taskSourceLength ?? 0)
                    let sourceRange = NSRange(
                        location: max(0, tokenRange.location - sourceLength),
                        length: min(sourceLength, tokenRange.location))
                    removeTaskSourceDecoration(taskId: taskIdToRemove, sourceRange: sourceRange, from: storage)
                }
                if let plainText {
                    storage.replaceCharacters(
                        in: tokenRange,
                        with: NSAttributedString(
                            string: plainText,
                            attributes: MarkdownTextView.plainTextAttributes(afterRemovingToken: tokenAttributes)))
                } else {
                    storage.deleteCharacters(in: tokenRange)
                }
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }
            publishSelectedToken(nil)
            refreshTypingAttributes(for: textView)
        }

        // MARK: - Token 原子化

        private func handleTokenEditInterception(
            _ textView: NSTextView, range: NSRange, replacementText text: String
        ) -> Bool {
            let tokenRanges = MarkdownTextView.tokenRanges(in: textView.editorStorage)
            guard !tokenRanges.isEmpty else { return false }

            if range.length == 0 {
                return tokenRanges.contains {
                    range.location > $0.location && range.location < $0.location + $0.length
                }
            }

            let intersecting = tokenRanges.filter { NSIntersectionRange($0, range).length > 0 }
            guard !intersecting.isEmpty else { return false }

            var unionRange = range
            for tokenRange in intersecting {
                unionRange = NSUnionRange(unionRange, tokenRange)
            }

            var replacementAttributes = MarkdownTextView.resolvedAttributes(from: textView.typingAttributes)
            let replacesTaskMarker = intersecting.contains { tokenRange in
                guard let node = MarkdownTextView.makeTokenNode(
                    from: textView.editorStorage.attributes(
                        at: tokenRange.location, effectiveRange: nil)) else { return false }
                if case .taskMark = node { return true }
                return false
            }
            if !replacesTaskMarker,
               let taskId = taskIdForTextChange(range: unionRange, in: textView.editorStorage) {
                replacementAttributes[.holoTaskId] = taskId
                replacementAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            let replacement = NSAttributedString(string: text, attributes: replacementAttributes)
            let snapshotSource = NSAttributedString(attributedString: textView.editorStorage)

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "编辑引用"),
                newSelection: NSRange(location: unionRange.location + replacement.length, length: 0)
            ) { storage in
                removeTaskDecorations(for: intersecting, from: snapshotSource, in: storage)
                storage.replaceCharacters(in: unionRange, with: replacement)
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }

            syncMarkdown(from: textView)
            updateTriggerState(textView)
            refreshTypingAttributes(for: textView)
            return true
        }

        private func adjustSelectionForTokenAtomicity(_ textView: NSTextView) -> Bool {
            let tokenRanges = MarkdownTextView.tokenRanges(in: textView.editorStorage)
            guard !tokenRanges.isEmpty else { return false }

            let selection = textView.selectedRange()

            if selection.length == 0 {
                let isTap = abs(selection.location - lastSelectionLocation) > 1
                guard let token = tokenRanges.first(where: {
                    let start = $0.location
                    let end = NSMaxRange($0)
                    return selection.location > start && selection.location < end
                        || (isTap && selection.location == start)
                }) else { return false }

                let distanceToStart = selection.location - token.location
                let distanceToEnd = token.location + token.length - selection.location
                let snappedLocation: Int
                if isTap {
                    snappedLocation = distanceToStart <= distanceToEnd
                        ? token.location
                        : token.location + token.length
                } else {
                    snappedLocation = selection.location > lastSelectionLocation
                        ? token.location + token.length
                        : token.location
                }

                if isTap,
                   let node = MarkdownTextView.makeTokenNode(
                    from: textView.editorStorage.attributes(at: token.location, effectiveRange: nil)) {
                    publishSelectedToken(node, range: token)
                    tokenMenuRect = Self.rectInViewContainer(token, of: textView)
                }

                lastSelectionLocation = snappedLocation
                textView.setSelectedRange(NSRange(location: snappedLocation, length: 0))
                return true
            }

            var unionRange = selection
            var didExpand = false
            for token in tokenRanges where NSIntersectionRange(unionRange, token).length > 0 {
                let newUnion = NSUnionRange(unionRange, token)
                if newUnion.location != unionRange.location || newUnion.length != unionRange.length {
                    unionRange = newUnion
                    didExpand = true
                }
            }
            guard didExpand else { return false }
            lastSelectionLocation = unionRange.location
            textView.setSelectedRange(unionRange)
            return true
        }

        private func expandedTokenRange(_ range: NSRange, in textView: NSTextView) -> NSRange? {
            let tokenRanges = MarkdownTextView.tokenRanges(in: textView.editorStorage)
            if range.length == 0,
               tokenRanges.contains(where: {
                   range.location > $0.location && range.location < NSMaxRange($0)
               }) {
                return nil
            }
            var expanded = range
            for tokenRange in tokenRanges where NSIntersectionRange(expanded, tokenRange).length > 0 {
                expanded = NSUnionRange(expanded, tokenRange)
            }
            return expanded
        }

        // MARK: - 任务作用范围维护

        private struct TaskSourceSpan {
            let taskId: String
            let range: NSRange
            let markerRange: NSRange
        }

        private func taskSourceSpans(in attributedText: NSAttributedString) -> [TaskSourceSpan] {
            // 每次按键会被调用 5~6 次且都是整篇扫描：对实时正文按编辑代数缓存
            let isLiveStorage = (attributedText as? NSTextStorage).map { $0 === liveStorage } ?? false
            if isLiveStorage, let cache = taskSpanCache, cache.generation == storageGeneration {
                return cache.spans
            }
            let spans = computeTaskSourceSpans(in: attributedText)
            if isLiveStorage { taskSpanCache = (storageGeneration, spans) }
            return spans
        }

        private func computeTaskSourceSpans(in attributedText: NSAttributedString) -> [TaskSourceSpan] {
            // 任务标记必带 holoTaskId；整篇都没有该属性（绝大多数想法）就不必逐 run 解析 Token
            var hasTaskId = false
            attributedText.enumerateAttribute(
                .holoTaskId, in: NSRange(location: 0, length: attributedText.length), options: []
            ) { value, _, stop in
                if value != nil { hasTaskId = true; stop.pointee = true }
            }
            guard hasTaskId else { return [] }
            return MarkdownTextView.tokenRanges(in: attributedText).compactMap { markerRange in
                guard markerRange.location < attributedText.length,
                      attributedText.attribute(
                        .holoTokenType, at: markerRange.location, effectiveRange: nil
                      ) as? String == HoloTokenType.taskMark.rawValue,
                      let taskId = attributedText.attribute(
                        .holoTaskId, at: markerRange.location, effectiveRange: nil) as? String else {
                    return nil
                }
                var sourceStart = markerRange.location
                var cursor = markerRange.location
                while cursor > 0 {
                    var effectiveRange = NSRange(location: 0, length: 0)
                    let value = attributedText.attribute(
                        .holoTaskId, at: cursor - 1, effectiveRange: &effectiveRange) as? String
                    guard value == taskId, effectiveRange.location < cursor else { break }
                    sourceStart = effectiveRange.location
                    cursor = effectiveRange.location
                }
                return TaskSourceSpan(
                    taskId: taskId,
                    range: NSRange(location: sourceStart, length: markerRange.location - sourceStart),
                    markerRange: markerRange)
            }
        }

        private func taskIdForTextChange(
            range: NSRange, in attributedText: NSAttributedString
        ) -> String? {
            let spans = taskSourceSpans(in: attributedText)
            guard !spans.isEmpty else { return nil }

            let candidates: [TaskSourceSpan]
            if range.length == 0 {
                candidates = spans.filter {
                    range.location >= $0.range.location
                        && range.location <= NSMaxRange($0.range)
                }
            } else {
                candidates = spans.filter {
                    NSIntersectionRange(range, $0.range).length > 0
                }
            }
            let taskIds = Set(candidates.map(\.taskId)).union(
                MarkdownTextView.taskScopeIDsTouchingRange(range, in: attributedText))
            guard taskIds.count == 1 else { return nil }
            return taskIds.first
        }

        private func prepareTaskTypingAttributes(taskId: String, on textView: NSTextView) {
            var attributes = MarkdownTextView.resolvedAttributes(from: textView.typingAttributes)
            attributes.removeValue(forKey: .holoTaskSourceLength)
            attributes[.holoTaskId] = taskId
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            textView.typingAttributes = attributes
        }

        private func refreshTaskSourceLengths(in attributedText: NSMutableAttributedString) {
            for span in taskSourceSpans(in: attributedText) {
                let sourceLength = max(0, span.range.length)
                let currentLength = (attributedText.attribute(
                    .holoTaskSourceLength,
                    at: span.markerRange.location,
                    effectiveRange: nil) as? NSNumber)?.intValue
                guard currentLength != sourceLength else { continue }
                attributedText.addAttribute(
                    .holoTaskSourceLength,
                    value: sourceLength,
                    range: span.markerRange)
            }
        }

        private func normalizeTaskMetadata(after textView: NSTextView) {
            let previousSelection = textView.selectedRange()
            isProgrammaticChange = true
            refreshTaskSourceLengths(in: textView.editorStorage)
            let removedMarkerRanges = removeEmptyTaskMarkers(in: textView.editorStorage)
            isProgrammaticChange = false

            let removedBeforeCaret = removedMarkerRanges
                .filter { $0.location < previousSelection.location }
                .reduce(0) { $0 + $1.length }
            let adjusted = NSRange(
                location: max(0, previousSelection.location - removedBeforeCaret),
                length: previousSelection.length)
            let clampedSelection = MarkdownTextView.clampedRange(
                adjusted, for: textView.editorStorage.length)
            // 绝大多数按键没有删任何空标记：重设同一选区只会白白多触发一轮选区回调
            if clampedSelection != previousSelection {
                textView.setSelectedRange(clampedSelection)
            }
            lastSelectionLocation = textView.selectedRange().location
        }

        private func applyTaskScope(taskId: String, to attributedText: NSMutableAttributedString) {
            guard attributedText.length > 0 else { return }
            let range = NSRange(location: 0, length: attributedText.length)
            attributedText.addAttribute(.holoTaskId, value: taskId, range: range)
            attributedText.addAttribute(
                .underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }

        @discardableResult
        private func removeEmptyTaskMarkers(in attributedText: NSMutableAttributedString) -> [NSRange] {
            let emptyMarkerRanges = taskSourceSpans(in: attributedText)
                .filter { $0.range.length == 0 }
                .map(\.markerRange)
                .sorted { $0.location > $1.location }

            var removedRanges: [NSRange] = []
            for markerRange in emptyMarkerRanges {
                let safeRange = MarkdownTextView.clampedRange(markerRange, for: attributedText.length)
                guard safeRange.length > 0 else { continue }
                attributedText.deleteCharacters(in: safeRange)
                removedRanges.append(safeRange)
            }
            return removedRanges
        }

        // MARK: - 转为任务

        private func insertTaskMarks(_ insertions: [TaskMarkInsertion], on textView: NSTextView) {
            guard let mutable = MarkdownTextView.attributedTextByInsertingTaskMarks(
                insertions,
                into: textView.editorStorage
            ) else { return }

            refreshTaskSourceLengths(in: mutable)
            removeEmptyTaskMarkers(in: mutable)

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "转为任务"),
                newSelection: NSRange(location: mutable.length, length: 0)
            ) { storage in
                storage.setAttributedString(mutable)
            }
            refreshTypingAttributes(for: textView)
        }

        private func convertToTask(on textView: NSTextView) {
            let selection = textView.selectedRange()
            guard selection.length > 0 else {
                onConvertToTask?(nil, nil)
                return
            }
            let safeRange = MarkdownTextView.clampedRange(selection, for: textView.editorStorage.length)
            let selectedText = (textView.editorStorage.string as NSString).substring(with: safeRange)
            guard safeRange.length > 0,
                  !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                onConvertToTask?(nil, nil)
                return
            }
            onConvertToTask?(selectedText, safeRange)
        }

        private func removeTaskDecorations(
            for tokenRanges: [NSRange],
            from source: NSAttributedString,
            in mutable: NSMutableAttributedString
        ) {
            for tokenRange in tokenRanges {
                guard tokenRange.location < source.length,
                      let node = MarkdownTextView.makeTokenNode(
                        from: source.attributes(at: tokenRange.location, effectiveRange: nil)) else { continue }
                guard case .taskMark(_, let taskId, _, let sourceLength) = node else { continue }
                let sourceRange = NSRange(
                    location: max(0, tokenRange.location - max(0, sourceLength)),
                    length: min(max(0, sourceLength), tokenRange.location))
                removeTaskSourceDecoration(taskId: taskId, sourceRange: sourceRange, from: mutable)
            }
        }

        private func removeTaskSourceDecoration(
            taskId: UUID,
            sourceRange: NSRange,
            from attributedText: NSMutableAttributedString
        ) {
            let safeRange = MarkdownTextView.clampedRange(sourceRange, for: attributedText.length)
            guard safeRange.length > 0 else { return }
            var sourceRanges: [NSRange] = []
            attributedText.enumerateAttribute(.holoTaskId, in: safeRange, options: []) { value, range, _ in
                guard let value = value as? String, value == taskId.uuidString else { return }
                sourceRanges.append(range)
            }
            for range in sourceRanges {
                var userUnderlineRanges: [NSRange] = []
                attributedText.enumerateAttribute(.holoUnderline, in: range, options: []) { value, subrange, _ in
                    guard (value as? Bool) == true else { return }
                    userUnderlineRanges.append(subrange)
                }
                attributedText.removeAttribute(.holoTaskId, range: range)
                attributedText.removeAttribute(.underlineStyle, range: range)
                for userUnderlineRange in userUnderlineRanges {
                    attributedText.addAttribute(
                        .underlineStyle,
                        value: NSUnderlineStyle.single.rawValue,
                        range: userUnderlineRange)
                }
            }
        }

        private func makeTaskAwareReplacement(
            _ string: String, range: NSRange, in textView: NSTextView
        ) -> NSAttributedString {
            var attributes = MarkdownTextView.resolvedAttributes(from: textView.typingAttributes)
            attributes.removeValue(forKey: .holoTaskId)
            attributes.removeValue(forKey: .holoTaskSourceLength)
            if let taskId = taskIdForTextChange(range: range, in: textView.editorStorage) {
                attributes[.holoTaskId] = taskId
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            return NSAttributedString(string: string, attributes: attributes)
        }

        // MARK: - 编辑器撤销桥（局部区间变更 + 整体快照撤销）

        private func registerUndo(
            on textView: NSTextView,
            restoring attributedText: NSAttributedString,
            selectedRange: NSRange,
            actionName: String
        ) {
            let beforeText = NSAttributedString(attributedString: textView.editorStorage)
            let beforeSelection = textView.selectedRange()
            guard !beforeText.isEqual(to: attributedText) || beforeSelection != selectedRange else { return }

            textView.undoManager?.registerUndo(withTarget: self) { [weak textView] coordinator in
                guard let textView else { return }
                coordinator.restoreEditorState(
                    in: textView,
                    attributedText: attributedText,
                    selectedRange: selectedRange,
                    actionName: actionName)
            }
            textView.undoManager?.setActionName(actionName)
        }

        private func restoreEditorState(
            in textView: NSTextView,
            attributedText: NSAttributedString,
            selectedRange: NSRange,
            actionName: String
        ) {
            let currentText = NSAttributedString(attributedString: textView.editorStorage)
            let currentSelection = textView.selectedRange()
            textView.undoManager?.registerUndo(withTarget: self) { [weak textView] coordinator in
                guard let textView else { return }
                coordinator.restoreEditorState(
                    in: textView,
                    attributedText: currentText,
                    selectedRange: currentSelection,
                    actionName: actionName)
            }
            textView.undoManager?.setActionName(actionName)

            let undoManager = textView.undoManager
            undoManager?.disableUndoRegistration()
            isProgrammaticChange = true
            textView.editorStorage.setAttributedString(attributedText)
            let safeSel = MarkdownTextView.clampedRange(selectedRange, for: attributedText.length)
            textView.setSelectedRange(safeSel)
            lastSelectionLocation = safeSel.location
            lastKnownTextLength = textView.editorStorage.length
            isProgrammaticChange = false
            undoManager?.enableUndoRegistration()

            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
            syncMarkdown(from: textView)
            updateTriggerState(textView)
            reportCaretRect(textView)
        }

        /// 对 `textView.editorStorage` 做局部区间修改并登记单步撤销，避免整篇 `setAttributedString`
        /// 重建 TextKit 2 布局或触发系统光标浮标。
        private func performTargetedEdit(
            on textView: NSTextView,
            actionName: String,
            newSelection: NSRange,
            _ mutation: (NSTextStorage) -> Void
        ) {
            let previousText = NSAttributedString(attributedString: textView.editorStorage)
            let previousSelection = textView.selectedRange()
            let undoManager = textView.undoManager

            undoManager?.disableUndoRegistration()
            isProgrammaticChange = true
            textView.editorStorage.beginEditing()
            mutation(textView.editorStorage)
            textView.editorStorage.endEditing()
            let clamped = MarkdownTextView.clampedRange(newSelection, for: textView.editorStorage.length)
            textView.setSelectedRange(clamped)
            lastSelectionLocation = clamped.location
            lastKnownTextLength = textView.editorStorage.length
            isProgrammaticChange = false
            undoManager?.enableUndoRegistration()

            textView.scrollRangeToVisible(clamped)
            registerUndo(
                on: textView,
                restoring: previousText,
                selectedRange: previousSelection,
                actionName: actionName)
            updatePlaceholderVisibility(in: textView)
        }

        private func registerTypingUndo(
            on textView: NSTextView,
            restoring typingAttributes: [NSAttributedString.Key: Any],
            actionName: String
        ) {
            let previousExplicitBold = explicitBold
            let previousExplicitItalic = explicitItalic
            let previousExplicitUnderline = explicitUnderline
            let previousExplicitStrikethrough = explicitStrikethrough
            let previousExplicitInlineCode = explicitInlineCode
            let previousExplicitColorHex = explicitColorHex
            textView.undoManager?.registerUndo(withTarget: self) { [weak textView] coordinator in
                guard let textView else { return }
                coordinator.restoreTypingState(
                    in: textView,
                    typingAttributes: typingAttributes,
                    explicitBold: previousExplicitBold,
                    explicitItalic: previousExplicitItalic,
                    explicitUnderline: previousExplicitUnderline,
                    explicitStrikethrough: previousExplicitStrikethrough,
                    explicitInlineCode: previousExplicitInlineCode,
                    explicitColorHex: previousExplicitColorHex,
                    actionName: actionName)
            }
            textView.undoManager?.setActionName(actionName)
        }

        private func restoreTypingState(
            in textView: NSTextView,
            typingAttributes: [NSAttributedString.Key: Any],
            explicitBold: Bool?,
            explicitItalic: Bool?,
            explicitUnderline: Bool?,
            explicitStrikethrough: Bool?,
            explicitInlineCode: Bool?,
            explicitColorHex: String?,
            actionName: String
        ) {
            let currentTypingAttributes = textView.typingAttributes
            let currentExplicitBold = self.explicitBold
            let currentExplicitItalic = self.explicitItalic
            let currentExplicitUnderline = self.explicitUnderline
            let currentExplicitStrikethrough = self.explicitStrikethrough
            let currentExplicitInlineCode = self.explicitInlineCode
            let currentExplicitColorHex = self.explicitColorHex

            textView.undoManager?.registerUndo(withTarget: self) { [weak textView] coordinator in
                guard let textView else { return }
                coordinator.restoreTypingState(
                    in: textView,
                    typingAttributes: currentTypingAttributes,
                    explicitBold: currentExplicitBold,
                    explicitItalic: currentExplicitItalic,
                    explicitUnderline: currentExplicitUnderline,
                    explicitStrikethrough: currentExplicitStrikethrough,
                    explicitInlineCode: currentExplicitInlineCode,
                    explicitColorHex: currentExplicitColorHex,
                    actionName: actionName)
            }
            textView.undoManager?.setActionName(actionName)

            let undoManager = textView.undoManager
            undoManager?.disableUndoRegistration()
            self.explicitBold = explicitBold
            self.explicitItalic = explicitItalic
            self.explicitUnderline = explicitUnderline
            self.explicitStrikethrough = explicitStrikethrough
            self.explicitInlineCode = explicitInlineCode
            self.explicitColorHex = explicitColorHex
            textView.typingAttributes = typingAttributes
            undoManager?.enableUndoRegistration()
            notifyFormatState(typingAttributes, textView: textView)
        }

        // MARK: - 语义剪贴板

        func performSemanticCopy(in textView: NSTextView, range: NSRange, deletes: Bool) -> Bool {
            guard let expanded = expandedTokenRange(range, in: textView),
                  expanded.length > 0,
                  MarkdownTextView.tokenRanges(in: textView.editorStorage).contains(where: {
                      NSIntersectionRange($0, expanded).length > 0
                  }) else {
                return false
            }
            let selectedText = textView.editorStorage.attributedSubstring(from: expanded)
            let nodes = MarkdownTextView.clipboardSafeNodes(
                from: MarkdownTextView.serializeNodes(from: selectedText))
            guard !nodes.isEmpty else { return false }
            MarkdownTextView.copyNodesToPasteboard(nodes)
            if deletes {
                textView.insertText("", replacementRange: expanded)
            }
            return true
        }

        func performPaste(in textView: NSTextView) -> Bool {
            let pasteboard = NSPasteboard.general
            if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(
                MarkdownTextView.semanticPasteboardType)),
               let json = String(data: data, encoding: .utf8),
               let nodes = try? RichContentSerializer.nodes(fromJSONString: json),
               pasteSemanticContent(nodes, in: textView) {
                return true
            }

            let imageDatas = extractPastedImageDatas(from: pasteboard)
            if !imageDatas.isEmpty, let onPasteImages {
                onPasteImages(imageDatas)
                return true
            }

            guard let rawString = pasteboard.string(forType: .string), !rawString.isEmpty else {
                return false
            }
            let normalized = MarkdownEditingRules.normalizeLineEndings(rawString)
            let requestedRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)

            // 代码块或行内代码内粘贴始终保留字面纯文本，不做链接包裹或 Markdown 重渲染
            if isSelectionInsideCode(requestedRange, in: textView) {
                return pastePlainText(normalized, in: textView)
            }

            if let urlString = MarkdownEditingRules.detectWebURL(in: normalized) {
                return pasteSmartURL(urlString, in: textView)
            }

            switch MarkdownParser.classifyPasteMarkdown(normalized) {
            case .plainText:
                return pastePlainText(normalized, in: textView)
            case .inlineMarkdown:
                return pasteMarkdown(normalized, isBlock: false, in: textView)
            case .blockMarkdown:
                return pasteMarkdown(normalized, isBlock: true, in: textView)
            }
        }

        func performPastePlainText(in textView: NSTextView) -> Bool {
            let pasteboard = NSPasteboard.general
            guard let rawString = pasteboard.string(forType: .string), !rawString.isEmpty else {
                return false
            }
            return pastePlainText(
                MarkdownEditingRules.normalizeLineEndings(rawString),
                in: textView
            )
        }

        /// 从剪贴板提取真实图片数据：优先本地图片文件，其次纯图像剪贴板（避开 Finder 图标与表格富文本缩略图）
        private func extractPastedImageDatas(from pasteboard: NSPasteboard) -> [Data] {
            if let fileURLs = pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL], !fileURLs.isEmpty {
                let allImages = fileURLs.allSatisfy { url in
                    if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
                        return type.conforms(to: .image)
                    }
                    return UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
                }
                if allImages {
                    let datas = fileURLs.compactMap { try? Data(contentsOf: $0) }.filter { !$0.isEmpty }
                    if !datas.isEmpty { return datas }
                }
                return []
            }

            let hasText = !(pasteboard.string(forType: .string)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty ?? true)
            guard !hasText else { return [] }

            let imageTypes: [NSPasteboard.PasteboardType] = [
                .png,
                NSPasteboard.PasteboardType(UTType.jpeg.identifier),
                NSPasteboard.PasteboardType(UTType.heic.identifier)
            ]
            for type in imageTypes {
                if let data = pasteboard.data(forType: type), !data.isEmpty {
                    return [data]
                }
            }
            if let tiffData = pasteboard.data(forType: .tiff), !tiffData.isEmpty {
                if let pngData = NSBitmapImageRep(data: tiffData)?
                    .representation(using: .png, properties: [:]) {
                    return [pngData]
                }
                return [tiffData]
            }
            return []
        }

        private func isSelectionInsideCode(_ range: NSRange, in textView: NSTextView) -> Bool {
            let storage = textView.editorStorage
            if (textView.typingAttributes[.holoCodeBlock] as? Bool) == true
                || (textView.typingAttributes[.holoInlineCode] as? Bool) == true {
                return true
            }
            guard storage.length > 0 else { return false }
            if range.length > 0 {
                var foundCode = false
                storage.enumerateAttributes(in: range, options: []) { attrs, _, stop in
                    if (attrs[.holoCodeBlock] as? Bool) == true
                        || (attrs[.holoInlineCode] as? Bool) == true {
                        foundCode = true
                        stop.pointee = true
                    }
                }
                return foundCode
            }
            let probes = [range.location, max(0, range.location - 1)]
            for probe in probes where probe >= 0 && probe < storage.length {
                let attrs = storage.attributes(at: probe, effectiveRange: nil)
                if (attrs[.holoCodeBlock] as? Bool) == true {
                    return true
                }
            }
            return false
        }

        private func pasteSmartURL(_ urlString: String, in textView: NSTextView) -> Bool {
            let requestedRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)
            let storage = textView.editorStorage

            let canWrapSelection: Bool = {
                guard requestedRange.length > 0 else { return false }
                let overlapsToken = MarkdownTextView.tokenRanges(in: storage).contains {
                    NSIntersectionRange($0, requestedRange).length > 0
                }
                if overlapsToken { return false }
                var hasAttachment = false
                storage.enumerateAttribute(.attachment, in: requestedRange, options: []) { value, _, stop in
                    if value != nil {
                        hasAttachment = true
                        stop.pointee = true
                    }
                }
                guard !hasAttachment else { return false }
                let selectedText = (storage.string as NSString).substring(with: requestedRange)
                return MarkdownEditingRules.canWrapSelectionAsLink(selectedText: selectedText)
            }()

            if canWrapSelection {
                let selectedText = (storage.string as NSString).substring(with: requestedRange)
                var attrs = storage.attributes(at: requestedRange.location, effectiveRange: nil)
                attrs.removeValue(forKey: .holoColorHex)
                attrs[.holoLinkURL] = urlString
                if let taskId = taskIdForTextChange(range: requestedRange, in: storage) {
                    attrs[.holoTaskId] = taskId
                }
                let resolved = MarkdownTextView.resolvedAttributes(from: attrs)
                let replacement = NSAttributedString(string: selectedText, attributes: resolved)
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "粘贴链接"),
                    newSelection: NSRange(location: requestedRange.location + replacement.length, length: 0)
                ) { mutableStorage in
                    mutableStorage.replaceCharacters(in: requestedRange, with: replacement)
                    refreshTaskSourceLengths(in: mutableStorage)
                    removeEmptyTaskMarkers(in: mutableStorage)
                }
            } else {
                if handleTokenEditInterception(
                    textView, range: requestedRange, replacementText: urlString) {
                    return true
                }
                var attrs = textView.typingAttributes
                attrs.removeValue(forKey: .holoColorHex)
                attrs[.holoLinkURL] = urlString
                if let taskId = taskIdForTextChange(range: requestedRange, in: storage) {
                    attrs[.holoTaskId] = taskId
                }
                let resolved = MarkdownTextView.resolvedAttributes(from: attrs)
                let replacement = NSAttributedString(string: urlString, attributes: resolved)
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "粘贴链接"),
                    newSelection: NSRange(location: requestedRange.location + replacement.length, length: 0)
                ) { mutableStorage in
                    mutableStorage.replaceCharacters(in: requestedRange, with: replacement)
                    refreshTaskSourceLengths(in: mutableStorage)
                    removeEmptyTaskMarkers(in: mutableStorage)
                }
            }

            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
            syncMarkdown(from: textView)
            updateTriggerState(textView)
            return true
        }

        private func pasteMarkdown(_ markdown: String, isBlock: Bool, in textView: NSTextView) -> Bool {
            let pasteNodes = RichContentSerializer.nodes(fromPlainText: markdown)
            let raw = MarkdownTextView.makeAttributedText(from: pasteNodes)
            let styled = MacRichTextEditor.applyingMacHorizontalRuleAppearance(
                to: MarkdownTextView.applyingEditorLineSpacing(to: raw))
            guard styled.length > 0 else {
                return pastePlainText(markdown, in: textView)
            }

            let mutable = NSMutableAttributedString(attributedString: styled)
            let requestedRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)
            guard let baseTargetRange = expandedTokenRange(requestedRange, in: textView) else {
                return true
            }
            var targetRange = baseTargetRange

            let ns = textView.editorStorage.string as NSString
            let lineStart = MarkdownTextView.lineStart(in: ns, before: requestedRange.location)
            if isBlock,
               requestedRange.length == 0,
               let parsed = parseEditorListLine(at: lineStart, in: textView.editorStorage),
               parsed.content.isEmpty,
               requestedRange.location == lineStart + parsed.prefixUTF16Length,
               !(MarkdownParser.parse(markdown).children.first is ParagraphNode) {
                targetRange = NSRange(location: lineStart, length: requestedRange.location - lineStart)
            }

            if !isBlock, lineStart < textView.editorStorage.length {
                let lineAttrs = textView.editorStorage.attributes(at: lineStart, effectiveRange: nil)
                let blockKeys: [NSAttributedString.Key] = [
                    .holoHeadingLevel,
                    .holoBlockquote,
                    .holoChecklistState,
                    .holoListIndentLevel,
                    .paragraphStyle
                ]
                var inheritedBlock: [NSAttributedString.Key: Any] = [:]
                for key in blockKeys {
                    if let value = lineAttrs[key] {
                        inheritedBlock[key] = value
                    }
                }
                if !inheritedBlock.isEmpty {
                    mutable.enumerateAttributes(
                        in: NSRange(location: 0, length: mutable.length),
                        options: []
                    ) { attrs, subrange, _ in
                        guard attrs[.holoTokenType] == nil else { return }
                        var merged = attrs
                        for (key, value) in inheritedBlock {
                            merged[key] = value
                        }
                        mutable.setAttributes(
                            MarkdownTextView.resolvedAttributes(from: merged),
                            range: subrange
                        )
                    }
                }
            }

            let intersectingTokens = MarkdownTextView.tokenRanges(in: textView.editorStorage).filter {
                NSIntersectionRange($0, targetRange).length > 0
            }
            let replacesTaskMarker = intersectingTokens.contains { tokenRange in
                guard let node = MarkdownTextView.makeTokenNode(
                    from: textView.editorStorage.attributes(
                        at: tokenRange.location, effectiveRange: nil)) else { return false }
                if case .taskMark = node { return true }
                return false
            }
            let destinationTaskId: String? = replacesTaskMarker
                ? nil
                : taskIdForTextChange(range: targetRange, in: textView.editorStorage)
            if let destinationTaskId {
                applyTaskScope(taskId: destinationTaskId, to: mutable)
            }

            let snapshotSource = NSAttributedString(attributedString: textView.editorStorage)
            let expectedLengthAfterReplace = max(
                0,
                textView.editorStorage.length - targetRange.length + mutable.length
            )
            let baseEndLocation = targetRange.location + mutable.length
            performTargetedEdit(
                on: textView,
                actionName: String(localized: "粘贴 Markdown"),
                newSelection: NSRange(location: baseEndLocation, length: 0)
            ) { storage in
                removeTaskDecorations(for: intersectingTokens, from: snapshotSource, in: storage)
                storage.replaceCharacters(in: targetRange, with: mutable)
                if isBlock {
                    renumberOrderedLists(in: storage, preserveFirstNumber: true)
                }
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }
            let lengthDelta = textView.editorStorage.length - expectedLengthAfterReplace
            if lengthDelta != 0 {
                textView.setSelectedRange(MarkdownTextView.clampedRange(
                    NSRange(location: baseEndLocation + lengthDelta, length: 0),
                    for: textView.editorStorage.length
                ))
            }
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
            syncMarkdown(from: textView)
            updateTriggerState(textView)
            return true
        }

        private func pasteSemanticContent(_ nodes: [HoloContentNode], in textView: NSTextView) -> Bool {
            let pasteNodes = MarkdownTextView.clipboardSafeNodes(from: nodes)
            guard !pasteNodes.isEmpty else { return false }

            let replacement = MacRichTextEditor.applyingMacHorizontalRuleAppearance(
                to: MarkdownTextView.applyingEditorLineSpacing(
                    to: MarkdownTextView.makeAttributedText(from: pasteNodes)))
            let requestedRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)
            guard let targetRange = expandedTokenRange(requestedRange, in: textView) else {
                return true
            }

            let intersectingTokens = MarkdownTextView.tokenRanges(in: textView.editorStorage).filter {
                NSIntersectionRange($0, targetRange).length > 0
            }
            let replacesTaskMarker = intersectingTokens.contains { tokenRange in
                guard let node = MarkdownTextView.makeTokenNode(
                    from: textView.editorStorage.attributes(
                        at: tokenRange.location, effectiveRange: nil)) else { return false }
                if case .taskMark = node { return true }
                return false
            }
            let destinationTaskId: String? = replacesTaskMarker
                ? nil
                : taskIdForTextChange(range: targetRange, in: textView.editorStorage)
            let taskAwareReplacement = NSMutableAttributedString(attributedString: replacement)
            if let destinationTaskId {
                applyTaskScope(taskId: destinationTaskId, to: taskAwareReplacement)
            }

            let snapshotSource = NSAttributedString(attributedString: textView.editorStorage)
            performTargetedEdit(
                on: textView,
                actionName: String(localized: "粘贴 Holo 内容"),
                newSelection: NSRange(location: targetRange.location + taskAwareReplacement.length, length: 0)
            ) { storage in
                removeTaskDecorations(for: intersectingTokens, from: snapshotSource, in: storage)
                storage.replaceCharacters(in: targetRange, with: taskAwareReplacement)
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
            syncMarkdown(from: textView)
            updateTriggerState(textView)
            return true
        }

        private func pastePlainText(_ string: String, in textView: NSTextView) -> Bool {
            let requestedRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)
            if handleTokenEditInterception(
                textView, range: requestedRange, replacementText: string) {
                return true
            }
            let replacement = makeTaskAwareReplacement(string, range: requestedRange, in: textView)
            performTargetedEdit(
                on: textView,
                actionName: String(localized: "粘贴文字"),
                newSelection: NSRange(location: requestedRange.location + replacement.length, length: 0)
            ) { storage in
                storage.replaceCharacters(in: requestedRange, with: replacement)
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }
            refreshTypingAttributes(for: textView)
            syncMarkdown(from: textView)
            updateTriggerState(textView)
            return true
        }

        // MARK: - 动作管线（工具栏 / 快捷键）

        func perform(action: MarkdownEditorAction, on textView: NSTextView) {
            if textView.hasMarkedText() { return }
            if textView.window?.firstResponder != textView {
                textView.window?.makeFirstResponder(textView)
            }

            switch action {
            case .toggleBold:
                toggleInlineStyle(on: textView, attribute: .holoBold, value: true)
            case .toggleItalic:
                toggleInlineStyle(on: textView, attribute: .holoItalic, value: true)
            case .toggleUnderline:
                toggleInlineStyle(on: textView, attribute: .holoUnderline, value: true)
            case .toggleStrikethrough:
                toggleInlineStyle(on: textView, attribute: .holoStrikethrough, value: true)
            case .toggleInlineCode:
                toggleInlineStyle(on: textView, attribute: .holoInlineCode, value: true)
            case .setColor(let hex):
                setInlineColor(hex: hex, on: textView)
            case .setHeading(let level):
                applyHeading(level: level, on: textView)
            case .insertUnorderedList:
                toggleBlockList(.unordered, on: textView)
            case .insertOrderedList:
                toggleBlockList(.ordered, on: textView)
            case .toggleChecklist:
                toggleBlockList(.checklist(isChecked: false), on: textView)
            case .toggleBlockquote:
                toggleBlockquote(on: textView)
            case .insertHorizontalRule:
                insertHorizontalRule(on: textView)
            case .indentList:
                adjustListIndentation(delta: 1, on: textView)
            case .outdentList:
                adjustListIndentation(delta: -1, on: textView)
            case .clearFormatting:
                clearFormatting(on: textView)
            case .insertText(let text):
                insertPlain(text, on: textView)
            case .insertVoiceTranscript(let submission):
                insertVoiceTranscript(submission, on: textView)
            case .swapVoiceTranscript:
                swapVoiceTranscript(on: textView)
            case .replaceVoiceTranscriptWithPolished(let polished):
                replaceVoiceTranscriptWithPolished(polished, on: textView)
            case .dismissVoiceReplacement:
                clearVoiceTracking(notify: true)
            case .insertTriggerCharacter(let character):
                insertTriggerCharacter(character, on: textView)
            case .insertTagToken(let id, let displayPath):
                insertToken(type: .tag, id: id, displayText: displayPath, snapshot: nil, on: textView)
            case .insertReferenceToken(let id, let displayText, let snapshot):
                insertToken(type: .reference, id: id, displayText: displayText, snapshot: snapshot, on: textView)
            case .insertTaskMark(let taskId, let displayText, let sourceRange):
                insertTaskMarks(
                    [TaskMarkInsertion(taskId: taskId, displayText: displayText, sourceRange: sourceRange)],
                    on: textView)
            case .insertTaskMarks(let insertions):
                insertTaskMarks(insertions, on: textView)
            case .convertToTask:
                convertToTask(on: textView)
            case .removeSelectedToken:
                removeSelectedToken(on: textView)
            case .dismissSuggestion, .dismissTrigger:
                dismissSuggestion()
            }

            if !textView.hasMarkedText() {
                syncMarkdown(from: textView)
            }
            updatePlaceholderVisibility(in: textView)
        }

        // MARK: - 输入属性

        func refreshTypingAttributes(for textView: NSTextView) {
            var typingAttributes = MarkdownTextView.baseAttributes
            let location = max(0, min(textView.selectedRange().location, textView.editorStorage.length))

            if textView.selectedRange().length > 0, location < textView.editorStorage.length {
                typingAttributes.merge(
                    MarkdownTextView.inlineAttributes(at: location, in: textView.editorStorage)
                ) { _, new in new }
            } else if location > 0, location - 1 < textView.editorStorage.length {
                typingAttributes.merge(
                    MarkdownTextView.inlineAttributes(at: location - 1, in: textView.editorStorage)
                ) { _, new in new }
            }

            // 光标位于非空行时继承该行既有段落块级属性；空行不越界读行尾 \n，仅保留当前空行显式块级状态
            let ns = textView.editorStorage.string as NSString
            let lineStart = MarkdownTextView.lineStart(in: ns, before: location)
            let lineRange = fullLineRange(at: lineStart, in: ns)
            if lineRange.length > 0 {
                let lineAttrs = textView.editorStorage.attributes(at: lineStart, effectiveRange: nil)
                if let headingLevel = lineAttrs[.holoHeadingLevel] as? Int, (1...3).contains(headingLevel) {
                    typingAttributes[.holoHeadingLevel] = headingLevel
                }
                if (lineAttrs[.holoBlockquote] as? Bool) == true {
                    typingAttributes[.holoBlockquote] = true
                }
                if let isChecked = lineAttrs[.holoChecklistState] as? Bool {
                    typingAttributes[.holoChecklistState] = isChecked
                }
                if let indentLevel = lineAttrs[.holoListIndentLevel] as? Int, indentLevel > 0 {
                    typingAttributes[.holoListIndentLevel] = indentLevel
                }
                if let pStyle = lineAttrs[.paragraphStyle] as? NSParagraphStyle {
                    typingAttributes[.paragraphStyle] = pStyle
                }
            } else {
                let currentTyping = textView.typingAttributes
                if let headingLevel = currentTyping[.holoHeadingLevel] as? Int, (1...3).contains(headingLevel) {
                    typingAttributes[.holoHeadingLevel] = headingLevel
                    typingAttributes[.paragraphStyle] = MarkdownTextView.paragraphStyle(forHeadingLevel: headingLevel)
                } else if (currentTyping[.holoBlockquote] as? Bool) == true {
                    typingAttributes[.holoBlockquote] = true
                    typingAttributes[.paragraphStyle] = MarkdownTextView.paragraphStyle(forBlockquote: true)
                }
            }

            applyExplicitBool(explicitBold, key: .holoBold, to: &typingAttributes)
            applyExplicitBool(explicitItalic, key: .holoItalic, to: &typingAttributes)
            applyExplicitBool(explicitUnderline, key: .holoUnderline, to: &typingAttributes)
            applyExplicitBool(explicitStrikethrough, key: .holoStrikethrough, to: &typingAttributes)
            applyExplicitBool(explicitInlineCode, key: .holoInlineCode, to: &typingAttributes)
            if let colorHex = explicitColorHex {
                typingAttributes[.holoColorHex] = colorHex
            }

            typingAttributes.removeValue(forKey: .holoTaskId)
            typingAttributes.removeValue(forKey: .holoTaskSourceLength)
            if let taskId = taskIdForTextChange(
                range: NSRange(location: location, length: 0), in: textView.editorStorage) {
                typingAttributes[.holoTaskId] = taskId
                typingAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }

            typingAttributes = MarkdownTextView.resolvedAttributes(from: typingAttributes)
            if let paragraphStyle = typingAttributes[.paragraphStyle] as? NSParagraphStyle,
               let mutableStyle = paragraphStyle.mutableCopy() as? NSMutableParagraphStyle,
               let typingFont = typingAttributes[.font] as? NSFont {
                mutableStyle.lineSpacing = MarkdownTextView.editorLineSpacing(for: typingFont)
                typingAttributes[.paragraphStyle] = mutableStyle
            }
            textView.typingAttributes = typingAttributes
            ThoughtEditorAppearance.applyTypingAttributes(presentationStyle, to: textView)
            notifyFormatState(textView.typingAttributes, textView: textView)
        }

        private func applyExplicitBool(
            _ value: Bool?,
            key: NSAttributedString.Key,
            to attrs: inout [NSAttributedString.Key: Any]
        ) {
            guard let value else { return }
            if value {
                attrs[key] = true
            } else {
                attrs.removeValue(forKey: key)
            }
        }

        private func notifyFormatState(
            _ typingAttributes: [NSAttributedString.Key: Any],
            textView: NSTextView? = nil
        ) {
            var activeListKind: ActiveListKind? = nil
            var headingLevel = typingAttributes[.holoHeadingLevel] as? Int
            var isBlockquote = (typingAttributes[.holoBlockquote] as? Bool) == true

            if let textView {
                let ns = textView.editorStorage.string as NSString
                let loc = min(textView.selectedRange().location, ns.length)
                let lineStart = MarkdownTextView.lineStart(in: ns, before: loc)
                let lineRange = fullLineRange(at: lineStart, in: ns)
                if lineRange.length > 0 {
                    let lineAttrs = textView.editorStorage.attributes(at: lineStart, effectiveRange: nil)
                    if let h = lineAttrs[.holoHeadingLevel] as? Int { headingLevel = h }
                    if (lineAttrs[.holoBlockquote] as? Bool) == true { isBlockquote = true }
                    if let parsed = parseEditorListLine(at: lineStart, in: textView.editorStorage) {
                        switch parsed.kind {
                        case .unordered: activeListKind = .unordered
                        case .ordered: activeListKind = .ordered
                        case .checklist: activeListKind = .checklist
                        }
                    } else if lineAttrs[.holoChecklistState] != nil {
                        activeListKind = .checklist
                    }
                }
            }

            let newFormatState = TypingFormatState(
                isBold: (typingAttributes[.holoBold] as? Bool) == true,
                isItalic: (typingAttributes[.holoItalic] as? Bool) == true,
                isUnderline: (typingAttributes[.holoUnderline] as? Bool) == true,
                isStrikethrough: (typingAttributes[.holoStrikethrough] as? Bool) == true,
                isInlineCode: (typingAttributes[.holoInlineCode] as? Bool) == true,
                colorHex: typingAttributes[.holoColorHex] as? String,
                headingLevel: headingLevel,
                activeListKind: activeListKind,
                isBlockquote: isBlockquote
            )
            // 光标在同一格式里连续打字时状态不变：不写绑定，免得每个字符都让宿主整页重算
            if formatState != newFormatState {
                formatState = newFormatState
            }
        }

        // MARK: - 行内格式（修多 run 串味 + 粘滞修复）

        private func toggleInlineStyle(
            on textView: NSTextView, attribute: NSAttributedString.Key, value: Bool
        ) {
            let safeRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)

            if safeRange.length == 0 {
                let previousTypingAttributes = textView.typingAttributes
                var typingAttributes = textView.typingAttributes
                let isActive = (typingAttributes[attribute] as? Bool) == true
                if isActive {
                    typingAttributes.removeValue(forKey: attribute)
                } else {
                    typingAttributes[attribute] = value
                }
                typingAttributes = MarkdownTextView.resolvedAttributes(from: typingAttributes)
                textView.typingAttributes = typingAttributes

                if attribute == .holoBold { explicitBold = !isActive }
                if attribute == .holoItalic { explicitItalic = !isActive }
                if attribute == .holoUnderline { explicitUnderline = !isActive }
                if attribute == .holoStrikethrough { explicitStrikethrough = !isActive }
                if attribute == .holoInlineCode { explicitInlineCode = !isActive }
                notifyFormatState(typingAttributes, textView: textView)
                registerTypingUndo(
                    on: textView,
                    restoring: previousTypingAttributes,
                    actionName: String(localized: "修改输入样式"))
                return
            }

            let editableRanges = MarkdownTextView.nonTokenRanges(
                in: safeRange, attributedText: textView.editorStorage)
            guard !editableRanges.isEmpty else {
                refreshTypingAttributes(for: textView)
                return
            }
            let shouldEnable = editableRanges.contains {
                !MarkdownTextView.rangeHasAttribute(attribute, in: textView.editorStorage, range: $0)
            }

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "修改文字样式"),
                newSelection: safeRange
            ) { storage in
                for range in editableRanges {
                    storage.enumerateAttributes(in: range, options: []) { attrs, subrange, _ in
                        var updated = attrs
                        if shouldEnable {
                            updated[attribute] = value
                        } else {
                            updated.removeValue(forKey: attribute)
                        }
                        MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                    }
                }
            }
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
        }

        private func setInlineColor(hex: String, on textView: NSTextView) {
            let safeRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)

            if safeRange.length == 0 {
                let previousTypingAttributes = textView.typingAttributes
                explicitColorHex = hex
                refreshTypingAttributes(for: textView)
                registerTypingUndo(
                    on: textView,
                    restoring: previousTypingAttributes,
                    actionName: String(localized: "修改输入颜色"))
                return
            }

            let editableRanges = MarkdownTextView.nonTokenRanges(
                in: safeRange, attributedText: textView.editorStorage)
            guard !editableRanges.isEmpty else {
                refreshTypingAttributes(for: textView)
                return
            }
            explicitColorHex = nil

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "修改文字颜色"),
                newSelection: safeRange
            ) { storage in
                for range in editableRanges {
                    storage.enumerateAttributes(in: range, options: []) { attrs, subrange, _ in
                        var updated = attrs
                        updated[.holoColorHex] = hex
                        MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                    }
                }
            }
            refreshTypingAttributes(for: textView)
        }

        private func clearFormatting(on textView: NSTextView) {
            let safeRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)
            if safeRange.length == 0 {
                clearExplicitOverrides()
                let cleared = MarkdownTextView.resolvedAttributes(from: MarkdownTextView.baseAttributes)
                textView.typingAttributes = cleared
                ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                notifyFormatState(textView.typingAttributes, textView: textView)
                return
            }

            let editableRanges = MarkdownTextView.nonTokenRanges(
                in: safeRange, attributedText: textView.editorStorage)
            guard !editableRanges.isEmpty else { return }

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "清除格式"),
                newSelection: safeRange
            ) { storage in
                for range in editableRanges {
                    storage.enumerateAttributes(in: range, options: []) { attrs, subrange, _ in
                        var updated = attrs
                        for key in [
                            NSAttributedString.Key.holoBold,
                            .holoItalic,
                            .holoUnderline,
                            .holoStrikethrough,
                            .holoInlineCode,
                            .holoColorHex,
                            .holoHeadingLevel,
                            .holoBlockquote
                        ] {
                            updated.removeValue(forKey: key)
                        }
                        MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                    }
                }
            }
            clearExplicitOverrides()
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
        }

        private func insertPlain(_ string: String, on textView: NSTextView) {
            let safeRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)
            let insertion = makeTaskAwareReplacement(string, range: safeRange, in: textView)
            performTargetedEdit(
                on: textView,
                actionName: String(localized: "插入文字"),
                newSelection: NSRange(location: safeRange.location + insertion.length, length: 0)
            ) { storage in
                storage.replaceCharacters(in: safeRange, with: insertion)
            }
            refreshTypingAttributes(for: textView)
        }

        private func insertVoiceTranscript(_ draft: VoiceTranscriptSubmission, on textView: NSTextView) {
            let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let safeRange = MarkdownTextView.clampedRange(
                textView.selectedRange(), for: textView.editorStorage.length)
            let insertion = makeTaskAwareReplacement(text, range: safeRange, in: textView)
            performTargetedEdit(
                on: textView,
                actionName: String(localized: "插入语音文字"),
                newSelection: NSRange(location: safeRange.location + insertion.length, length: 0)
            ) { storage in
                storage.replaceCharacters(in: safeRange, with: insertion)
            }
            refreshTypingAttributes(for: textView)

            let insertedRange = NSRange(location: safeRange.location, length: insertion.length)
            if let failedSource = draft.failedSummarySource, !failedSource.isEmpty {
                voiceReplacement = nil
                voiceSegment = []
                voiceFailedSource = failedSource
                voiceFailedRange = insertedRange
                voiceFailedExpectedDocument = textView.editorStorage.string
                voiceFailedSegment = NSMaxRange(insertedRange) <= textView.editorStorage.length
                    ? MarkdownTextView.serializeNodes(from: textView.editorStorage.attributedSubstring(from: insertedRange))
                    : []
                publishVoiceNotice(.summaryFailed(originalText: text, isRetrying: false))
                return
            }

            voiceFailedSource = nil
            voiceFailedRange = nil
            voiceFailedExpectedDocument = nil
            voiceFailedSegment = []
            if let original = draft.originalToRestore, original != text {
                let receipt = ThoughtVoiceReplacement(
                    expectedDocument: textView.editorStorage.string,
                    range: insertedRange,
                    alternate: original,
                    status: .polished
                )
                updateVoiceReplacement(receipt, in: textView.editorStorage)
            } else {
                clearVoiceTracking(notify: true)
            }
        }

        private func swapVoiceTranscript(on textView: NSTextView) {
            guard let receipt = voiceReplacement,
                  matchesVoiceSegment(receipt, in: textView.editorStorage),
                  let next = receipt.reversing(in: textView.editorStorage.string) else {
                markVoiceNoticeReadOnlyIfEdited(in: textView.editorStorage)
                return
            }
            let attributes = receipt.range.location < textView.editorStorage.length
                ? textView.editorStorage.attributes(at: receipt.range.location, effectiveRange: nil)
                : MarkdownTextView.baseAttributes
            let replacement = NSAttributedString(string: receipt.alternate, attributes: attributes)
            let actionName = next.status == .restored ? String(localized: "换回原文") : String(localized: "还原整理稿")
            performTargetedEdit(
                on: textView,
                actionName: actionName,
                newSelection: NSRange(location: receipt.range.location + replacement.length, length: 0)
            ) { storage in
                storage.replaceCharacters(in: receipt.range, with: replacement)
            }
            refreshTypingAttributes(for: textView)
            updateVoiceReplacement(next, in: textView.editorStorage)
        }

        private func replaceVoiceTranscriptWithPolished(_ polished: String, on textView: NSTextView) {
            let trimmedPolished = polished.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPolished.isEmpty,
                  let failedRange = voiceFailedRange,
                  let expectedDoc = voiceFailedExpectedDocument else { return }

            let originalDisplay: String
            if case .summaryFailed(let originalText, _) = activeVoiceNotice {
                originalDisplay = originalText
            } else {
                originalDisplay = voiceFailedSource ?? trimmedPolished
            }

            let canReplace = textView.editorStorage.string.utf16.elementsEqual(expectedDoc.utf16)
                && NSMaxRange(failedRange) <= textView.editorStorage.length
                && MarkdownTextView.serializeNodes(from: textView.editorStorage.attributedSubstring(from: failedRange)) == voiceFailedSegment

            voiceFailedSource = nil
            voiceFailedRange = nil
            voiceFailedExpectedDocument = nil
            voiceFailedSegment = []

            if trimmedPolished == originalDisplay {
                clearVoiceTracking(notify: true)
                return
            }

            if canReplace {
                let attributes = failedRange.location < textView.editorStorage.length
                    ? textView.editorStorage.attributes(at: failedRange.location, effectiveRange: nil)
                    : MarkdownTextView.baseAttributes
                let replacement = NSAttributedString(string: trimmedPolished, attributes: attributes)
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "替换为整理稿"),
                    newSelection: NSRange(location: failedRange.location + replacement.length, length: 0)
                ) { storage in
                    storage.replaceCharacters(in: failedRange, with: replacement)
                }
                refreshTypingAttributes(for: textView)
                let receipt = ThoughtVoiceReplacement(
                    expectedDocument: textView.editorStorage.string,
                    range: NSRange(location: failedRange.location, length: replacement.length),
                    alternate: originalDisplay,
                    status: .polished
                )
                updateVoiceReplacement(receipt, in: textView.editorStorage)
            } else {
                voiceReplacement = nil
                voiceSegment = []
                publishVoiceNotice(.restored(polishedText: trimmedPolished, canSwap: false))
            }
        }

        private func matchesVoiceSegment(_ receipt: ThoughtVoiceReplacement, in document: NSAttributedString) -> Bool {
            guard document.string.utf16.elementsEqual(receipt.expectedDocument.utf16),
                  NSMaxRange(receipt.range) <= document.length else { return false }
            return MarkdownTextView.serializeNodes(from: document.attributedSubstring(from: receipt.range)) == voiceSegment
        }

        private func markVoiceNoticeReadOnlyIfEdited(in document: NSAttributedString) {
            guard let receipt = voiceReplacement, !matchesVoiceSegment(receipt, in: document) else { return }
            voiceReplacement = nil
            voiceSegment = []
            switch activeVoiceNotice {
            case .polished(let originalText, true):
                publishVoiceNotice(.polished(originalText: originalText, canSwap: false))
            case .restored(let polishedText, true):
                publishVoiceNotice(.restored(polishedText: polishedText, canSwap: false))
            default:
                break
            }
        }

        private func updateVoiceReplacement(_ receipt: ThoughtVoiceReplacement?, in document: NSAttributedString) {
            voiceReplacement = receipt
            voiceSegment = receipt.map {
                MarkdownTextView.serializeNodes(from: document.attributedSubstring(from: $0.range))
            } ?? []
            publishVoiceNotice(receipt?.noticeMode)
        }

        private func clearVoiceTracking(notify: Bool) {
            let hadNotice = activeVoiceNotice != nil || voiceReplacement != nil || voiceFailedSource != nil
            voiceReplacement = nil
            voiceSegment = []
            voiceFailedSource = nil
            voiceFailedRange = nil
            voiceFailedExpectedDocument = nil
            voiceFailedSegment = []
            activeVoiceNotice = nil
            if notify && hadNotice {
                onVoiceNoticeChange?(nil)
            }
        }

        private func publishVoiceNotice(_ mode: ThoughtVoiceNoticeMode?) {
            guard activeVoiceNotice != mode else { return }
            activeVoiceNotice = mode
            onVoiceNoticeChange?(mode)
        }

        // MARK: - 实时 Markdown 块级 / 行内触发

        private func handleBlockSpaceTrigger(
            in textView: NSTextView,
            insertLocation: Int,
            taskId: String?
        ) -> Bool {
            let ns = textView.editorStorage.string as NSString
            let lineStart = MarkdownTextView.lineStart(in: ns, before: insertLocation)
            let lineRange = fullLineRange(at: lineStart, in: ns)
            // 代码块内禁止触发块级 Markdown 转换
            if (textView.typingAttributes[.holoCodeBlock] as? Bool) == true {
                return false
            }
            if lineRange.length > 0,
               (textView.editorStorage.attribute(.holoCodeBlock, at: lineStart, effectiveRange: nil) as? Bool) == true {
                return false
            }
            let beforeLength = max(0, insertLocation - lineStart)
            let lineBeforeCaret = ns.substring(with: NSRange(location: lineStart, length: beforeLength))

            guard let trigger = MarkdownEditingRules.detectBlockSpaceTrigger(lineBeforeCaret: lineBeforeCaret) else {
                return false
            }

            switch trigger {
            case .unorderedList(let len):
                let replaceRange = NSRange(location: insertLocation - len, length: len)
                var prefixAttrs = MarkdownTextView.resolvedAttributes(from: textView.typingAttributes)
                prefixAttrs[.foregroundColor] = MarkdownTextView.baseSecondaryColor
                prefixAttrs[.holoListIndentLevel] = 0
                prefixAttrs[.paragraphStyle] = MarkdownTextView.paragraphStyle(forList: true, indentLevel: 0)
                if let taskId {
                    prefixAttrs[.holoTaskId] = taskId
                    prefixAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "无序列表"),
                    newSelection: NSRange(location: replaceRange.location + 2, length: 0)
                ) { storage in
                    storage.replaceCharacters(
                        in: replaceRange,
                        with: NSAttributedString(string: "\u{2022} ", attributes: prefixAttrs))
                    let updatedLine = fullLineRange(at: lineStart, in: storage.string as NSString)
                    storage.addAttributes([
                        .holoListIndentLevel: 0,
                        .paragraphStyle: MarkdownTextView.paragraphStyle(forList: true, indentLevel: 0)
                    ], range: updatedLine)
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }

            case .orderedList(let startNumber, let len):
                let replaceRange = NSRange(location: insertLocation - len, length: len)
                let visiblePrefix = "\(startNumber). "
                var prefixAttrs = MarkdownTextView.resolvedAttributes(from: textView.typingAttributes)
                prefixAttrs[.foregroundColor] = MarkdownTextView.baseSecondaryColor
                prefixAttrs[.holoListIndentLevel] = 0
                prefixAttrs[.paragraphStyle] = MarkdownTextView.paragraphStyle(forList: true, indentLevel: 0)
                if let taskId {
                    prefixAttrs[.holoTaskId] = taskId
                    prefixAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "有序列表"),
                    newSelection: NSRange(location: replaceRange.location + (visiblePrefix as NSString).length, length: 0)
                ) { storage in
                    storage.replaceCharacters(
                        in: replaceRange,
                        with: NSAttributedString(string: visiblePrefix, attributes: prefixAttrs))
                    let updatedLine = fullLineRange(at: lineStart, in: storage.string as NSString)
                    storage.addAttributes([
                        .holoListIndentLevel: 0,
                        .paragraphStyle: MarkdownTextView.paragraphStyle(forList: true, indentLevel: 0)
                    ], range: updatedLine)
                    renumberOrderedLists(in: storage, preserveFirstNumber: true)
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }

            case .checklist(let isChecked, let indentLevel, let len):
                let replaceRange = NSRange(location: insertLocation - len, length: len)
                let boxPrefix = isChecked ? "☑ " : "☐ "
                let existingIndent = (lineStart < textView.editorStorage.length
                    ? (textView.editorStorage.attribute(.holoListIndentLevel, at: lineStart, effectiveRange: nil) as? Int)
                    : nil) ?? 0
                let effectiveIndent = max(indentLevel, existingIndent)
                let pStyle = MarkdownTextView.paragraphStyle(forList: true, indentLevel: effectiveIndent)
                var boxAttrs = MarkdownTextView.resolvedAttributes(from: textView.typingAttributes)
                boxAttrs[.holoChecklistState] = isChecked
                boxAttrs[.holoListIndentLevel] = effectiveIndent
                boxAttrs[.paragraphStyle] = pStyle
                boxAttrs[.strikethroughStyle] = 0
                boxAttrs[.foregroundColor] = isChecked ? MarkdownTextView.linkTextColor : MarkdownTextView.baseSecondaryColor
                if let taskId {
                    boxAttrs[.holoTaskId] = taskId
                    boxAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "待办列表"),
                    newSelection: NSRange(location: replaceRange.location + (boxPrefix as NSString).length, length: 0)
                ) { storage in
                    storage.replaceCharacters(
                        in: replaceRange,
                        with: NSAttributedString(string: boxPrefix, attributes: boxAttrs))
                    let updatedLine = fullLineRange(at: lineStart, in: storage.string as NSString)
                    storage.addAttributes([
                        .holoChecklistState: isChecked,
                        .holoListIndentLevel: effectiveIndent,
                        .paragraphStyle: pStyle
                    ], range: updatedLine)
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }

            case .heading(let level, let len):
                let replaceRange = NSRange(location: insertLocation - len, length: len)
                let pStyle = MarkdownTextView.paragraphStyle(forHeadingLevel: level)
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "设置标题"),
                    newSelection: NSRange(location: replaceRange.location, length: 0)
                ) { storage in
                    storage.deleteCharacters(in: replaceRange)
                    let updatedLine = fullLineRange(at: lineStart, in: storage.string as NSString)
                    if updatedLine.length > 0 {
                        storage.enumerateAttributes(in: updatedLine, options: []) { attrs, subrange, _ in
                            var updated = attrs
                            updated[.holoHeadingLevel] = level
                            updated[.paragraphStyle] = pStyle
                            updated.removeValue(forKey: .holoBlockquote)
                            updated.removeValue(forKey: .holoListIndentLevel)
                            updated.removeValue(forKey: .holoChecklistState)
                            MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                        }
                    }
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }
                // # 触发过标签浮层时立即收起
                activeTrigger = nil
                publishTrigger(nil)
                var typing = textView.typingAttributes
                typing[.holoHeadingLevel] = level
                typing[.paragraphStyle] = pStyle
                typing.removeValue(forKey: .holoBlockquote)
                typing.removeValue(forKey: .holoListIndentLevel)
                typing.removeValue(forKey: .holoChecklistState)
                typing = MarkdownTextView.resolvedAttributes(from: typing)
                textView.typingAttributes = typing
                ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                notifyFormatState(textView.typingAttributes, textView: textView)
                syncMarkdown(from: textView)
                return true

            case .blockquote(let len):
                let replaceRange = NSRange(location: insertLocation - len, length: len)
                let pStyle = MarkdownTextView.paragraphStyle(forBlockquote: true)
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "引用块"),
                    newSelection: NSRange(location: replaceRange.location, length: 0)
                ) { storage in
                    storage.deleteCharacters(in: replaceRange)
                    let updatedLine = fullLineRange(at: lineStart, in: storage.string as NSString)
                    if updatedLine.length > 0 {
                        storage.enumerateAttributes(in: updatedLine, options: []) { attrs, subrange, _ in
                            var updated = attrs
                            updated[.holoBlockquote] = true
                            updated[.paragraphStyle] = pStyle
                            updated.removeValue(forKey: .holoHeadingLevel)
                            updated.removeValue(forKey: .holoListIndentLevel)
                            updated.removeValue(forKey: .holoChecklistState)
                            MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                        }
                    }
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }
                var typing = textView.typingAttributes
                typing[.holoBlockquote] = true
                typing[.paragraphStyle] = pStyle
                typing.removeValue(forKey: .holoHeadingLevel)
                typing.removeValue(forKey: .holoListIndentLevel)
                typing.removeValue(forKey: .holoChecklistState)
                typing = MarkdownTextView.resolvedAttributes(from: typing)
                textView.typingAttributes = typing
                ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                notifyFormatState(textView.typingAttributes, textView: textView)
                syncMarkdown(from: textView)
                return true
            }

            // 列表触发时也清理空行残留样式并同步
            if lineRange.length == 0 {
                clearExplicitOverrides()
            }
            refreshTypingAttributes(for: textView)
            syncMarkdown(from: textView)
            updateTriggerState(textView)
            return true
        }

        private func handleInlineMarkdownTrigger(
            in textView: NSTextView,
            insertLocation: Int,
            insertedChar: String,
            taskId: String?
        ) -> Bool {
            let typing = textView.typingAttributes
            if (typing[.holoInlineCode] as? Bool) == true || (typing[.holoCodeBlock] as? Bool) == true {
                return false
            }

            let ns = textView.editorStorage.string as NSString
            let lineStart = MarkdownTextView.lineStart(in: ns, before: insertLocation)
            let beforeLength = max(0, insertLocation - lineStart)
            let lineBeforeCaret = ns.substring(with: NSRange(location: lineStart, length: beforeLength))

            guard let trigger = MarkdownEditingRules.detectInlineTrigger(
                lineBeforeCaret: lineBeforeCaret,
                insertedChar: insertedChar
            ) else {
                return false
            }

            let replaceUTF16Length: Int
            let content: String
            let formatKey: NSAttributedString.Key
            switch trigger {
            case .bold(let len, let text):
                replaceUTF16Length = len; content = text; formatKey = .holoBold
            case .italic(let len, let text):
                replaceUTF16Length = len; content = text; formatKey = .holoItalic
            case .underline(let len, let text):
                replaceUTF16Length = len; content = text; formatKey = .holoUnderline
            case .strikethrough(let len, let text):
                replaceUTF16Length = len; content = text; formatKey = .holoStrikethrough
            case .inlineCode(let len, let text):
                replaceUTF16Length = len; content = text; formatKey = .holoInlineCode
            }

            let replaceStart = insertLocation - replaceUTF16Length
            guard replaceStart >= lineStart else { return false }
            let replaceRange = NSRange(location: replaceStart, length: replaceUTF16Length)

            var attrs = textView.typingAttributes
            attrs[formatKey] = true
            if let taskId {
                attrs[.holoTaskId] = taskId
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            let styled = NSAttributedString(string: content, attributes: MarkdownTextView.resolvedAttributes(from: attrs))
            let newCaret = replaceStart + styled.length

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "行内格式"),
                newSelection: NSRange(location: newCaret, length: 0)
            ) { storage in
                storage.replaceCharacters(in: replaceRange, with: styled)
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }

            // 闭合后关闭后续输入态的该格式开关，避免把用户困在粗体/代码里
            var nextTyping = textView.typingAttributes
            nextTyping.removeValue(forKey: formatKey)
            if formatKey == .holoBold { explicitBold = false }
            if formatKey == .holoItalic { explicitItalic = false }
            if formatKey == .holoUnderline { explicitUnderline = false }
            if formatKey == .holoStrikethrough { explicitStrikethrough = false }
            if formatKey == .holoInlineCode { explicitInlineCode = false }
            textView.typingAttributes = MarkdownTextView.resolvedAttributes(from: nextTyping)
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            notifyFormatState(textView.typingAttributes, textView: textView)
            syncMarkdown(from: textView)
            return true
        }

        // MARK: - 回车续行 / 退出块 / 分割线

        /// 返回 true 表示已接管回车（调用方应拦截原生换行）；返回 false 表示放行普通换行。
        private func handleReturnKey(
            in textView: NSTextView,
            affectedRange: NSRange,
            taskId: String?
        ) -> Bool {
            let ns = textView.editorStorage.string as NSString
            let insertLocation = affectedRange.location
            let lineStart = MarkdownTextView.lineStart(in: ns, before: insertLocation)
            let lineRange = fullLineRange(at: lineStart, in: ns)
            let fullLineText = ns.substring(with: lineRange)

            // 1. 分割线 --- / *** / ___ + 回车
            if affectedRange.length == 0,
               insertLocation == NSMaxRange(lineRange),
               MarkdownEditingRules.isHorizontalRuleTrigger(line: fullLineText) {
                var hrAttrs = MarkdownTextView.baseAttributes
                hrAttrs[.holoHorizontalRule] = true
                hrAttrs[.foregroundColor] = NSColor.clear
                let replacement = NSMutableAttributedString(string: "────────────", attributes: hrAttrs)
                replacement.append(NSAttributedString(string: "\n", attributes: MarkdownTextView.baseAttributes))

                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "插入分割线"),
                    newSelection: NSRange(location: lineRange.location + replacement.length, length: 0)
                ) { storage in
                    storage.replaceCharacters(in: lineRange, with: replacement)
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }
                clearExplicitOverrides()
                ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                refreshTypingAttributes(for: textView)
                syncMarkdown(from: textView)
                return true
            }

            let lineAttrs: [NSAttributedString.Key: Any] = lineRange.length > 0
                ? textView.editorStorage.attributes(at: lineStart, effectiveRange: nil)
                : textView.typingAttributes

            // 2. 标题行回车 → 行首在上方插空行保持标题；行中拆分时下半行转正文；行尾新行复位为正文
            let isHeading = (lineAttrs[.holoHeadingLevel] as? Int) != nil
                || (lineRange.length == 0 && (textView.typingAttributes[.holoHeadingLevel] as? Int) != nil)
            if isHeading {
                let isAtNonEmptyLineStart = affectedRange.location == lineStart
                    && affectedRange.length == 0
                    && lineRange.length > 0
                var newAttrs = MarkdownTextView.baseAttributes
                if let taskId {
                    newAttrs[.holoTaskId] = taskId
                    newAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                let newline = NSAttributedString(string: "\n", attributes: MarkdownTextView.resolvedAttributes(from: newAttrs))
                let normalStyle = MarkdownTextView.paragraphStyle(forList: false)
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "换行"),
                    newSelection: NSRange(location: affectedRange.location + 1, length: 0)
                ) { storage in
                    storage.replaceCharacters(in: affectedRange, with: newline)
                    if !isAtNonEmptyLineStart {
                        let newLineStart = affectedRange.location + 1
                        let newLineRange = fullLineRange(at: newLineStart, in: storage.string as NSString)
                        if newLineRange.length > 0 {
                            storage.enumerateAttributes(in: newLineRange, options: []) { subAttrs, subrange, _ in
                                var updated = subAttrs
                                updated.removeValue(forKey: .holoHeadingLevel)
                                updated[.paragraphStyle] = normalStyle
                                MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                            }
                        }
                    }
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }
                clearExplicitOverrides()
                if isAtNonEmptyLineStart {
                    ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                    refreshTypingAttributes(for: textView)
                } else {
                    var nextTyping = MarkdownTextView.resolvedAttributes(from: newAttrs)
                    nextTyping.removeValue(forKey: .holoHeadingLevel)
                    nextTyping[.paragraphStyle] = normalStyle
                    textView.typingAttributes = nextTyping
                    ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                    notifyFormatState(textView.typingAttributes, textView: textView)
                }
                syncMarkdown(from: textView)
                return true
            }

            // 3. 引用块回车 → 非空续写引用；空引用退出引用块
            let isBlockquote = (lineAttrs[.holoBlockquote] as? Bool) == true
                || (lineRange.length == 0 && (textView.typingAttributes[.holoBlockquote] as? Bool) == true)
            if isBlockquote {
                if fullLineText.trimmingCharacters(in: .whitespaces).isEmpty {
                    let normalStyle = MarkdownTextView.paragraphStyle(forBlockquote: false)
                    var resetTyping = MarkdownTextView.baseAttributes
                    resetTyping[.paragraphStyle] = normalStyle
                    performTargetedEdit(
                        on: textView,
                        actionName: String(localized: "退出引用"),
                        newSelection: NSRange(location: lineStart, length: 0)
                    ) { storage in
                        if lineRange.length > 0 {
                            storage.removeAttribute(.holoBlockquote, range: lineRange)
                            storage.addAttribute(.paragraphStyle, value: normalStyle, range: lineRange)
                            storage.addAttribute(.foregroundColor, value: MarkdownTextView.baseTextColor, range: lineRange)
                        }
                    }
                    clearExplicitOverrides()
                    textView.typingAttributes = resetTyping
                    ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                    notifyFormatState(textView.typingAttributes, textView: textView)
                    syncMarkdown(from: textView)
                    return true
                }

                var quoteAttrs = MarkdownTextView.baseAttributes
                quoteAttrs[.holoBlockquote] = true
                quoteAttrs[.paragraphStyle] = MarkdownTextView.paragraphStyle(forBlockquote: true)
                if let taskId {
                    quoteAttrs[.holoTaskId] = taskId
                    quoteAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                let newline = NSAttributedString(string: "\n", attributes: MarkdownTextView.resolvedAttributes(from: quoteAttrs))
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "续写引用"),
                    newSelection: NSRange(location: affectedRange.location + 1, length: 0)
                ) { storage in
                    storage.replaceCharacters(in: affectedRange, with: newline)
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }
                refreshTypingAttributes(for: textView)
                syncMarkdown(from: textView)
                return true
            }

            // 4. 列表 / 复选框回车续行与退出
            guard let parsed = parseEditorListLine(at: lineStart, in: textView.editorStorage) else {
                return false
            }

            let prefixEnd = lineStart + parsed.prefixUTF16Length
            // 光标在前缀本身内部时放行普通换行，避免意外删错位置
            if affectedRange.location < prefixEnd && affectedRange.length == 0 {
                return false
            }

            if parsed.content.trimmingCharacters(in: .whitespaces).isEmpty {
                // 空列表项：有缩进先退一级；无缩进原地清空前缀退出列表
                if parsed.indentLevel > 0 {
                    adjustListIndentation(delta: -1, on: textView)
                    syncMarkdown(from: textView)
                    return true
                }
                let normalStyle = MarkdownTextView.paragraphStyle(forList: false)
                let deleteRange = NSRange(location: lineStart, length: min(parsed.prefixUTF16Length, lineRange.length))
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "退出列表"),
                    newSelection: NSRange(location: lineStart, length: 0)
                ) { storage in
                    storage.deleteCharacters(in: deleteRange)
                    let updatedLine = fullLineRange(at: lineStart, in: storage.string as NSString)
                    if updatedLine.length > 0 {
                        storage.removeAttribute(.holoListIndentLevel, range: updatedLine)
                        storage.removeAttribute(.holoChecklistState, range: updatedLine)
                        storage.addAttribute(.paragraphStyle, value: normalStyle, range: updatedLine)
                        MarkdownTextView.applyResolvedAttributes(
                            storage.attributes(at: updatedLine.location, effectiveRange: nil),
                            to: storage,
                            range: updatedLine)
                    }
                    renumberOrderedLists(in: storage, preserveFirstNumber: false)
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }
                clearExplicitOverrides()
                var nextTyping = MarkdownTextView.baseAttributes
                nextTyping[.paragraphStyle] = normalStyle
                textView.typingAttributes = nextTyping
                ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                notifyFormatState(textView.typingAttributes, textView: textView)
                syncMarkdown(from: textView)
                return true
            }

            // 有内容：续写同类型列表（复选框永远生成未完成 ☐）
            let pStyle = MarkdownTextView.paragraphStyle(forList: true, indentLevel: parsed.indentLevel)
            let newPrefixText: String
            var isNewChecklist = false
            switch parsed.kind {
            case .unordered:
                newPrefixText = "\n" + MarkdownEditingRules.unorderedBulletPrefix(for: parsed.indentLevel)
            case .ordered:
                newPrefixText = "\n\((parsed.numberValue ?? 0) + 1). "
            case .checklist:
                newPrefixText = "\n☐ "
                isNewChecklist = true
            }

            var prefixAttrs = MarkdownTextView.baseAttributes
            prefixAttrs[.holoListIndentLevel] = parsed.indentLevel
            prefixAttrs[.paragraphStyle] = pStyle
            prefixAttrs[.foregroundColor] = MarkdownTextView.baseSecondaryColor
            if isNewChecklist {
                prefixAttrs[.holoChecklistState] = false
            }
            if let taskId {
                prefixAttrs[.holoTaskId] = taskId
                prefixAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }

            let insertion = NSAttributedString(string: newPrefixText, attributes: prefixAttrs)
            let newCaret = affectedRange.location + insertion.length

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "续写列表"),
                newSelection: NSRange(location: newCaret, length: 0)
            ) { storage in
                storage.replaceCharacters(in: affectedRange, with: insertion)
                let newLineStart = affectedRange.location + 1
                let newLineRange = fullLineRange(at: newLineStart, in: storage.string as NSString)
                storage.addAttributes([
                    .holoListIndentLevel: parsed.indentLevel,
                    .paragraphStyle: pStyle
                ], range: newLineRange)
                if isNewChecklist {
                    let prefixLen = ("☐ " as NSString).length
                    let bodyStart = min(NSMaxRange(newLineRange), newLineStart + prefixLen)
                    let bodyRange = NSRange(location: bodyStart, length: max(0, NSMaxRange(newLineRange) - bodyStart))
                    if bodyRange.length > 0 {
                        storage.enumerateAttributes(in: bodyRange, options: []) { subAttrs, subrange, _ in
                            var updated = subAttrs
                            updated[.holoChecklistState] = false
                            updated[.holoListIndentLevel] = parsed.indentLevel
                            updated[.paragraphStyle] = pStyle
                            MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                        }
                    }
                }
                if parsed.kind == .ordered {
                    renumberOrderedLists(in: storage, preserveFirstNumber: true)
                }
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }
            if isNewChecklist {
                explicitStrikethrough = nil
            }
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
            syncMarkdown(from: textView)
            return true
        }

        // MARK: - Backspace 与 Tab 缩进

        private func handleBackspaceCommand(in textView: NSTextView) -> Bool {
            let selection = textView.selectedRange()
            guard selection.length == 0 else { return false }
            let loc = selection.location
            let ns = textView.editorStorage.string as NSString
            let lineStart = MarkdownTextView.lineStart(in: ns, before: loc)
            let lineRange = fullLineRange(at: lineStart, in: ns)

            // 行首按退格：清除标题或引用块样式（含空标题行 / 空引用行，先退出格式再允许删换行）
            if loc == lineStart {
                if lineRange.length == 0 {
                    let typing = textView.typingAttributes
                    if typing[.holoHeadingLevel] != nil || (typing[.holoBlockquote] as? Bool) == true {
                        let normalStyle = MarkdownTextView.paragraphStyle(forList: false)
                        var resetTyping = MarkdownTextView.baseAttributes
                        resetTyping[.paragraphStyle] = normalStyle
                        clearExplicitOverrides()
                        textView.typingAttributes = resetTyping
                        ThoughtEditorAppearance.applyTypingAttributes(presentationStyle, to: textView)
                        notifyFormatState(textView.typingAttributes, textView: textView)
                        return true
                    }
                } else {
                    let attrs = textView.editorStorage.attributes(at: lineStart, effectiveRange: nil)
                    if attrs[.holoHeadingLevel] != nil {
                        performTargetedEdit(
                            on: textView,
                            actionName: String(localized: "取消标题"),
                            newSelection: NSRange(location: lineStart, length: 0)
                        ) { storage in
                            storage.enumerateAttributes(in: lineRange, options: []) { subAttrs, subrange, _ in
                                var updated = subAttrs
                                updated.removeValue(forKey: .holoHeadingLevel)
                                updated[.paragraphStyle] = MarkdownTextView.paragraphStyle(forList: false)
                                MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                            }
                        }
                        ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                        refreshTypingAttributes(for: textView)
                        syncMarkdown(from: textView)
                        return true
                    }
                    if (attrs[.holoBlockquote] as? Bool) == true {
                        performTargetedEdit(
                            on: textView,
                            actionName: String(localized: "取消引用块"),
                            newSelection: NSRange(location: lineStart, length: 0)
                        ) { storage in
                            storage.enumerateAttributes(in: lineRange, options: []) { subAttrs, subrange, _ in
                                var updated = subAttrs
                                updated.removeValue(forKey: .holoBlockquote)
                                updated[.paragraphStyle] = MarkdownTextView.paragraphStyle(forBlockquote: false)
                                MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                            }
                        }
                        ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                        refreshTypingAttributes(for: textView)
                        syncMarkdown(from: textView)
                        return true
                    }
                }
            }

            // 光标位于列表/复选框前缀末尾 → 退一级缩进或一键移除整段前缀
            if let parsed = parseEditorListLine(at: lineStart, in: textView.editorStorage),
               loc == lineStart + parsed.prefixUTF16Length {
                if parsed.indentLevel > 0 {
                    adjustListIndentation(delta: -1, on: textView)
                    syncMarkdown(from: textView)
                    return true
                }
                let prefixRange = NSRange(location: lineStart, length: parsed.prefixUTF16Length)
                let normalStyle = MarkdownTextView.paragraphStyle(forList: false)
                performTargetedEdit(
                    on: textView,
                    actionName: String(localized: "移除列表"),
                    newSelection: NSRange(location: lineStart, length: 0)
                ) { storage in
                    storage.deleteCharacters(in: prefixRange)
                    let updatedLine = fullLineRange(at: lineStart, in: storage.string as NSString)
                    if updatedLine.length > 0 {
                        storage.enumerateAttributes(in: updatedLine, options: []) { attrs, subrange, _ in
                            var updated = attrs
                            updated.removeValue(forKey: .holoListIndentLevel)
                            updated.removeValue(forKey: .holoChecklistState)
                            updated[.paragraphStyle] = normalStyle
                            MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                        }
                    }
                    renumberOrderedLists(in: storage, preserveFirstNumber: false)
                    refreshTaskSourceLengths(in: storage)
                    removeEmptyTaskMarkers(in: storage)
                }
                var nextTyping = MarkdownTextView.baseAttributes
                nextTyping[.paragraphStyle] = normalStyle
                textView.typingAttributes = nextTyping
                ThoughtEditorAppearance.apply(presentationStyle, to: textView)
                refreshTypingAttributes(for: textView)
                syncMarkdown(from: textView)
                return true
            }

            return false
        }

        private func cleanupOrphanedListParagraphStyles(in textView: NSTextView) {
            let storage = textView.editorStorage
            let ns = storage.string as NSString
            guard ns.length > 0 else { return }
            let loc = min(textView.selectedRange().location, ns.length)
            let lineStart = MarkdownTextView.lineStart(in: ns, before: loc)
            let lineRange = fullLineRange(at: lineStart, in: ns)
            guard lineRange.length > 0 else { return }

            let attrs = storage.attributes(at: lineStart, effectiveRange: nil)
            if (attrs[.holoBlockquote] as? Bool) == true
                || (attrs[.holoCodeBlock] as? Bool) == true
                || (attrs[.holoHorizontalRule] as? Bool) == true
                || attrs[.holoHeadingLevel] != nil {
                return
            }
            if parseEditorListLine(at: lineStart, in: storage) == nil,
               let pStyle = attrs[.paragraphStyle] as? NSParagraphStyle,
               pStyle.headIndent > 0 || pStyle.firstLineHeadIndent > 0 || attrs[.holoChecklistState] != nil {
                isProgrammaticChange = true
                storage.enumerateAttributes(in: lineRange, options: []) { subAttrs, subrange, _ in
                    var updated = subAttrs
                    updated.removeValue(forKey: .holoListIndentLevel)
                    updated.removeValue(forKey: .holoChecklistState)
                    updated[.paragraphStyle] = MarkdownTextView.paragraphStyle(forList: false)
                    MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                }
                isProgrammaticChange = false
            }
        }

        // MARK: - 列表 / 复选框 / 标题 / 引用 工具栏动作

        private func applyHeading(level: Int?, on textView: NSTextView) {
            let ns = textView.editorStorage.string as NSString
            let safeRange = MarkdownTextView.clampedRange(textView.selectedRange(), for: ns.length)
            let lineStarts = MarkdownTextView.lineStartLocations(in: ns, for: safeRange)

            let targetLevel: Int?
            if let level {
                let allAlreadySame = !lineStarts.isEmpty && lineStarts.allSatisfy { start in
                    start < ns.length && (textView.editorStorage.attribute(.holoHeadingLevel, at: start, effectiveRange: nil) as? Int) == level
                }
                targetLevel = allAlreadySame ? nil : level
            } else {
                targetLevel = nil
            }

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "设置标题"),
                newSelection: safeRange
            ) { storage in
                for lineStart in lineStarts.reversed() {
                    // 先剥离既有列表前缀（标题与列表互斥）
                    if let parsed = parseEditorListLine(at: lineStart, in: storage) {
                        storage.deleteCharacters(in: NSRange(location: lineStart, length: parsed.prefixUTF16Length))
                    }
                    let lineRange = fullLineRange(at: lineStart, in: storage.string as NSString)
                    guard lineRange.length > 0 else { continue }
                    let pStyle = targetLevel.map { MarkdownTextView.paragraphStyle(forHeadingLevel: $0) }
                        ?? MarkdownTextView.paragraphStyle(forList: false)
                    storage.enumerateAttributes(in: lineRange, options: []) { attrs, subrange, _ in
                        var updated = attrs
                        updated.removeValue(forKey: .holoBlockquote)
                        updated.removeValue(forKey: .holoListIndentLevel)
                        updated.removeValue(forKey: .holoChecklistState)
                        if let targetLevel {
                            updated[.holoHeadingLevel] = targetLevel
                        } else {
                            updated.removeValue(forKey: .holoHeadingLevel)
                        }
                        updated[.paragraphStyle] = pStyle
                        MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                    }
                }
                renumberOrderedLists(in: storage, preserveFirstNumber: false)
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }

            if safeRange.length == 0 {
                var typing = textView.typingAttributes
                if let targetLevel {
                    typing[.holoHeadingLevel] = targetLevel
                    typing[.paragraphStyle] = MarkdownTextView.paragraphStyle(forHeadingLevel: targetLevel)
                } else {
                    typing.removeValue(forKey: .holoHeadingLevel)
                    typing[.paragraphStyle] = MarkdownTextView.paragraphStyle(forList: false)
                }
                textView.typingAttributes = MarkdownTextView.resolvedAttributes(from: typing)
            }
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
        }

        private func toggleBlockquote(on textView: NSTextView) {
            let ns = textView.editorStorage.string as NSString
            let safeRange = MarkdownTextView.clampedRange(textView.selectedRange(), for: ns.length)
            let lineStarts = MarkdownTextView.lineStartLocations(in: ns, for: safeRange)
            let allQuote = !lineStarts.isEmpty && lineStarts.allSatisfy { start in
                start < ns.length && (textView.editorStorage.attribute(.holoBlockquote, at: start, effectiveRange: nil) as? Bool) == true
            }
            let enableQuote = !allQuote
            let pStyle = MarkdownTextView.paragraphStyle(forBlockquote: enableQuote)

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "切换引用"),
                newSelection: safeRange
            ) { storage in
                for lineStart in lineStarts {
                    let lineRange = fullLineRange(at: lineStart, in: storage.string as NSString)
                    guard lineRange.length > 0 else { continue }
                    storage.enumerateAttributes(in: lineRange, options: []) { attrs, subrange, _ in
                        var updated = attrs
                        updated.removeValue(forKey: .holoHeadingLevel)
                        if enableQuote {
                            updated[.holoBlockquote] = true
                        } else {
                            updated.removeValue(forKey: .holoBlockquote)
                        }
                        updated[.paragraphStyle] = pStyle
                        MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                    }
                }
            }
            var typing = textView.typingAttributes
            if enableQuote {
                typing[.holoBlockquote] = true
            } else {
                typing.removeValue(forKey: .holoBlockquote)
            }
            typing[.paragraphStyle] = pStyle
            textView.typingAttributes = MarkdownTextView.resolvedAttributes(from: typing)
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
        }

        private func insertHorizontalRule(on textView: NSTextView) {
            let ns = textView.editorStorage.string as NSString
            let safeRange = MarkdownTextView.clampedRange(textView.selectedRange(), for: ns.length)
            let lineStart = MarkdownTextView.lineStart(in: ns, before: safeRange.location)
            let lineRange = fullLineRange(at: lineStart, in: ns)
            let needsLeadingNewline = lineRange.length > 0

            var hrAttrs = MarkdownTextView.baseAttributes
            hrAttrs[.holoHorizontalRule] = true
            hrAttrs[.foregroundColor] = NSColor.clear

            let insertion = NSMutableAttributedString()
            if needsLeadingNewline {
                insertion.append(NSAttributedString(string: "\n", attributes: MarkdownTextView.baseAttributes))
            }
            insertion.append(NSAttributedString(string: "────────────", attributes: hrAttrs))
            insertion.append(NSAttributedString(string: "\n", attributes: MarkdownTextView.baseAttributes))

            let insertPos = needsLeadingNewline ? NSMaxRange(lineRange) : safeRange.location
            let replaceRange = needsLeadingNewline ? NSRange(location: insertPos, length: 0) : safeRange
            performTargetedEdit(
                on: textView,
                actionName: String(localized: "插入分割线"),
                newSelection: NSRange(location: insertPos + insertion.length, length: 0)
            ) { storage in
                storage.replaceCharacters(in: replaceRange, with: insertion)
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
        }

        private func toggleBlockList(_ targetKind: MarkdownEditingRules.ParsedListKind, on textView: NSTextView) {
            let currentText = textView.editorStorage.string as NSString
            let safeRange = MarkdownTextView.clampedRange(textView.selectedRange(), for: currentText.length)
            let lineStarts = MarkdownTextView.lineStartLocations(in: currentText, for: safeRange)
            let existing = lineStarts.map { parseEditorListLine(at: $0, in: textView.editorStorage) }

            let shouldRemove = !existing.isEmpty && existing.allSatisfy { item in
                guard let item else { return false }
                switch (item.kind, targetKind) {
                case (.unordered, .unordered), (.ordered, .ordered), (.checklist, .checklist):
                    return true
                default:
                    return false
                }
            }

            var locationDelta = 0
            var selectionLengthDelta = 0
            let selectionStart = safeRange.location
            let selectionEnd = NSMaxRange(safeRange)

            performTargetedEdit(
                on: textView,
                actionName: String(localized: "切换列表"),
                newSelection: safeRange
            ) { storage in
                for (index, lineStart) in lineStarts.enumerated().reversed() {
                    let parsed = existing[index]
                    let indent = parsed?.indentLevel ?? 0
                    if shouldRemove {
                        guard let parsed else { continue }
                        let prefixRange = NSRange(location: lineStart, length: parsed.prefixUTF16Length)
                        storage.deleteCharacters(in: prefixRange)
                        if prefixRange.location <= selectionStart { locationDelta -= prefixRange.length }
                        else if prefixRange.location < selectionEnd { selectionLengthDelta -= prefixRange.length }

                        let updatedLine = fullLineRange(at: lineStart, in: storage.string as NSString)
                        if updatedLine.length > 0 {
                            let normalStyle = MarkdownTextView.paragraphStyle(forList: false)
                            storage.enumerateAttributes(in: updatedLine, options: []) { attrs, subrange, _ in
                                var updated = attrs
                                updated.removeValue(forKey: .holoListIndentLevel)
                                updated.removeValue(forKey: .holoChecklistState)
                                updated[.paragraphStyle] = normalStyle
                                MarkdownTextView.applyResolvedAttributes(updated, to: storage, range: subrange)
                            }
                        }
                        continue
                    }

                    let newPrefix: String
                    let isChecklist: Bool
                    switch targetKind {
                    case .unordered:
                        newPrefix = MarkdownEditingRules.unorderedBulletPrefix(for: indent)
                        isChecklist = false
                    case .ordered:
                        newPrefix = "\(index + 1). "
                        isChecklist = false
                    case .checklist(let checked):
                        newPrefix = checked ? "☑ " : "☐ "
                        isChecklist = true
                    }

                    let pStyle = MarkdownTextView.paragraphStyle(forList: true, indentLevel: indent)
                    var prefixAttrs = MarkdownTextView.resolvedAttributes(from: textView.typingAttributes)
                    prefixAttrs.removeValue(forKey: .holoHeadingLevel)
                    prefixAttrs.removeValue(forKey: .holoBlockquote)
                    prefixAttrs[.holoListIndentLevel] = indent
                    prefixAttrs[.paragraphStyle] = pStyle
                    if isChecklist {
                        prefixAttrs[.holoChecklistState] = false
                        prefixAttrs[.strikethroughStyle] = 0
                        prefixAttrs[.foregroundColor] = MarkdownTextView.baseSecondaryColor
                    } else {
                        prefixAttrs.removeValue(forKey: .holoChecklistState)
                        prefixAttrs[.foregroundColor] = MarkdownTextView.baseSecondaryColor
                    }

                    let replaceRange: NSRange
                    if let parsed {
                        replaceRange = NSRange(location: lineStart, length: parsed.prefixUTF16Length)
                    } else {
                        replaceRange = NSRange(location: lineStart, length: 0)
                    }
                    let replacement = NSAttributedString(string: newPrefix, attributes: prefixAttrs)
                    storage.replaceCharacters(in: replaceRange, with: replacement)

                    let delta = replacement.length - replaceRange.length
                    if replaceRange.location <= selectionStart { locationDelta += delta }
                    else if replaceRange.location < selectionEnd { selectionLengthDelta += delta }

                    let updatedLine = fullLineRange(at: lineStart, in: storage.string as NSString)
                    if updatedLine.length > 0 {
                        storage.enumerateAttributes(in: updatedLine, options: []) { attrs, subrange, _ in
                            var updated = attrs
                            updated.removeValue(forKey: .holoHeadingLevel)
                            updated.removeValue(forKey: .holoBlockquote)
                            updated[.holoListIndentLevel] = indent
                            updated[.paragraphStyle] = pStyle
                            if isChecklist {
                                updated[.holoChecklistState] = false
                            } else {
                                updated.removeValue(forKey: .holoChecklistState)
                            }
                            storage.setAttributes(updated, range: subrange)
                        }
                        let prefixLength = min(updatedLine.length, (newPrefix as NSString).length)
                        if prefixLength > 0 {
                            storage.addAttributes([
                                .foregroundColor: MarkdownTextView.baseSecondaryColor,
                                .strikethroughStyle: 0
                            ], range: NSRange(location: lineStart, length: prefixLength))
                        }
                    }
                }

                renumberOrderedLists(in: storage, preserveFirstNumber: false)
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }

            let newSel = MarkdownTextView.clampedRange(
                NSRange(
                    location: max(0, selectionStart + locationDelta),
                    length: max(0, safeRange.length + selectionLengthDelta)
                ),
                for: textView.editorStorage.length)
            textView.setSelectedRange(newSel)
            lastSelectionLocation = newSel.location
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
        }

        private func isSelectionInList(_ textView: NSTextView) -> Bool {
            let ns = textView.editorStorage.string as NSString
            let safeRange = MarkdownTextView.clampedRange(textView.selectedRange(), for: ns.length)
            let lineStarts = MarkdownTextView.lineStartLocations(in: ns, for: safeRange)
            return lineStarts.contains { parseEditorListLine(at: $0, in: textView.editorStorage) != nil }
        }

        private func adjustListIndentation(delta: Int, on textView: NSTextView) {
            let ns = textView.editorStorage.string as NSString
            let safeRange = MarkdownTextView.clampedRange(textView.selectedRange(), for: ns.length)
            let lineStarts = MarkdownTextView.lineStartLocations(in: ns, for: safeRange)
            let parsedLines = lineStarts.map { parseEditorListLine(at: $0, in: textView.editorStorage) }
            guard parsedLines.contains(where: { $0 != nil }) else { return }

            let originalLength = ns.length
            let caretLineIndex: Int? = safeRange.length == 0 ? 0 : nil
            let caretDistanceFromLineEnd: Int? = {
                guard safeRange.length == 0, let firstStart = lineStarts.first else { return nil }
                let firstRange = fullLineRange(at: firstStart, in: ns)
                return max(0, NSMaxRange(firstRange) - safeRange.location)
            }()
            let linesBeforeFirstStart: Int = {
                guard let firstStart = lineStarts.first, firstStart > 0 else { return 0 }
                return ns.substring(to: firstStart).components(separatedBy: "\n").count - 1
            }()

            performTargetedEdit(
                on: textView,
                actionName: delta > 0 ? String(localized: "增加缩进") : String(localized: "减少缩进"),
                newSelection: safeRange
            ) { storage in
                for (index, lineStart) in lineStarts.enumerated().reversed() {
                    guard let parsed = parsedLines[index] else { continue }
                    let newIndent = max(0, min(4, parsed.indentLevel + delta))
                    guard newIndent != parsed.indentLevel else { continue }
                    let pStyle = MarkdownTextView.paragraphStyle(forList: true, indentLevel: newIndent)

                    if parsed.kind == .unordered {
                        let newBullet = MarkdownEditingRules.unorderedBulletPrefix(for: newIndent)
                        let prefixRange = NSRange(location: lineStart, length: parsed.prefixUTF16Length)
                        var bulletAttrs = storage.attributes(at: lineStart, effectiveRange: nil)
                        bulletAttrs[.holoListIndentLevel] = newIndent
                        bulletAttrs[.paragraphStyle] = pStyle
                        bulletAttrs[.foregroundColor] = MarkdownTextView.baseSecondaryColor
                        storage.replaceCharacters(
                            in: prefixRange,
                            with: NSAttributedString(string: newBullet, attributes: bulletAttrs))
                    }

                    let lineRange = fullLineRange(at: lineStart, in: storage.string as NSString)
                    if lineRange.length > 0 {
                        storage.addAttributes([
                            .holoListIndentLevel: newIndent,
                            .paragraphStyle: pStyle
                        ], range: lineRange)
                    }
                }
                renumberOrderedLists(in: storage, preserveFirstNumber: false)
                refreshTaskSourceLengths(in: storage)
                removeEmptyTaskMarkers(in: storage)
            }

            // 有序列表重编号可能改变前缀位数（如 10. ↔ 1.），按行尾相对偏移精准回算光标
            let updatedNS = textView.editorStorage.string as NSString
            if caretLineIndex != nil, let distFromEnd = caretDistanceFromLineEnd {
                var targetLineStart = 0
                var seenNewlines = 0
                while seenNewlines < linesBeforeFirstStart && targetLineStart < updatedNS.length {
                    let nl = updatedNS.range(
                        of: "\n",
                        options: [],
                        range: NSRange(location: targetLineStart, length: updatedNS.length - targetLineStart))
                    guard nl.location != NSNotFound else { break }
                    targetLineStart = nl.location + 1
                    seenNewlines += 1
                }
                let updatedLineRange = fullLineRange(at: targetLineStart, in: updatedNS)
                let adjustedLoc = max(updatedLineRange.location, NSMaxRange(updatedLineRange) - distFromEnd)
                let adjustedSel = MarkdownTextView.clampedRange(
                    NSRange(location: adjustedLoc, length: 0), for: updatedNS.length)
                textView.setSelectedRange(adjustedSel)
                lastSelectionLocation = adjustedSel.location
            } else {
                let totalDelta = updatedNS.length - originalLength
                if totalDelta != 0 {
                    let adjustedSel = MarkdownTextView.clampedRange(
                        NSRange(location: safeRange.location, length: max(0, safeRange.length + totalDelta)),
                        for: updatedNS.length)
                    textView.setSelectedRange(adjustedSel)
                    lastSelectionLocation = adjustedSel.location
                }
            }

            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
        }

        /// 点按复选框字符切换勾选状态
        func toggleCheckbox(at charIndex: Int, in textView: NSTextView) -> Bool {
            let storage = textView.editorStorage
            let ns = storage.string as NSString
            guard charIndex >= 0, charIndex < ns.length else { return false }
            let lineStart = MarkdownTextView.lineStart(in: ns, before: charIndex)
            guard let parsed = parseEditorListLine(at: lineStart, in: storage),
                  case .checklist(let currentChecked) = parsed.kind else {
                return false
            }

            let newChecked = !currentChecked
            let newBox = newChecked ? "☑ " : "☐ "
            let prefixRange = NSRange(location: lineStart, length: parsed.prefixUTF16Length)
            let preservedSelection = textView.selectedRange()

            performTargetedEdit(
                on: textView,
                actionName: newChecked ? String(localized: "完成待办") : String(localized: "取消完成待办"),
                newSelection: preservedSelection
            ) { mutableStorage in
                var boxAttrs = mutableStorage.attributes(at: lineStart, effectiveRange: nil)
                boxAttrs[.holoChecklistState] = newChecked
                boxAttrs[.strikethroughStyle] = 0
                boxAttrs[.foregroundColor] = newChecked
                    ? MarkdownTextView.linkTextColor
                    : MarkdownTextView.baseSecondaryColor
                mutableStorage.replaceCharacters(
                    in: prefixRange,
                    with: NSAttributedString(string: newBox, attributes: boxAttrs))

                let updatedLine = fullLineRange(at: lineStart, in: mutableStorage.string as NSString)
                let bodyLocation = min(NSMaxRange(updatedLine), lineStart + (newBox as NSString).length)
                let bodyRange = NSRange(
                    location: bodyLocation,
                    length: max(0, NSMaxRange(updatedLine) - bodyLocation))
                if bodyRange.length > 0 {
                    mutableStorage.enumerateAttributes(in: bodyRange, options: []) { attrs, subrange, _ in
                        var updated = attrs
                        updated[.holoChecklistState] = newChecked
                        MarkdownTextView.applyResolvedAttributes(updated, to: mutableStorage, range: subrange)
                    }
                }
            }
            ThoughtEditorAppearance.apply(presentationStyle, to: textView)
            refreshTypingAttributes(for: textView)
            syncMarkdown(from: textView)
            return true
        }

        // MARK: - 列表解析与重编号辅助

        private func fullLineRange(at lineStart: Int, in text: NSString) -> NSRange {
            let safeStart = max(0, min(lineStart, text.length))
            let remaining = text.length - safeStart
            let newline = remaining > 0
                ? text.range(of: "\n", options: [], range: NSRange(location: safeStart, length: remaining))
                : NSRange(location: NSNotFound, length: 0)
            let lineEnd = newline.location == NSNotFound ? text.length : newline.location
            return NSRange(location: safeStart, length: max(0, lineEnd - safeStart))
        }

        private func parseEditorListLine(at lineStart: Int, in storage: NSAttributedString) -> MarkdownEditingRules.ParsedListLine? {
            let ns = storage.string as NSString
            let range = fullLineRange(at: lineStart, in: ns)
            guard range.length > 0 else { return nil }
            let line = ns.substring(with: range)
            let attrs = storage.attributes(at: lineStart, effectiveRange: nil)
            let indentAttr = attrs[.holoListIndentLevel] as? Int
            let checkAttr = attrs[.holoChecklistState] as? Bool
            return MarkdownEditingRules.parseListLine(
                line,
                attributeIndentLevel: indentAttr,
                attributeChecklistState: checkAttr)
        }

        private func renumberOrderedLists(in storage: NSMutableAttributedString, preserveFirstNumber: Bool) {
            let ns = storage.string as NSString
            guard ns.length > 0 else { return }
            let fullRange = NSRange(location: 0, length: ns.length)
            var infos: [MarkdownEditingRules.OrderedListLineInfo] = []

            for lineStart in MarkdownTextView.lineStartLocations(in: ns, for: fullRange) {
                if let parsed = parseEditorListLine(at: lineStart, in: storage) {
                    infos.append(MarkdownEditingRules.OrderedListLineInfo(
                        prefixRange: NSRange(location: lineStart, length: parsed.prefixUTF16Length),
                        kind: parsed.kind,
                        indentLevel: parsed.indentLevel,
                        currentNumber: parsed.numberValue))
                } else {
                    infos.append(MarkdownEditingRules.OrderedListLineInfo(
                        prefixRange: NSRange(location: lineStart, length: 0),
                        kind: nil,
                        indentLevel: 0,
                        currentNumber: nil))
                }
            }

            let edits = MarkdownEditingRules.renumberedOrderedListEdits(
                lines: infos,
                preserveFirstNumber: preserveFirstNumber)
            guard !edits.isEmpty else { return }

            for edit in edits.reversed() {
                let attrs = storage.attributes(at: edit.range.location, effectiveRange: nil)
                storage.replaceCharacters(
                    in: edit.range,
                    with: NSAttributedString(string: edit.replacement, attributes: attrs))
            }
        }
    }
}
