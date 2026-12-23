import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import Foundation

/// 模板只改显示属性，文字、Token、选色与语义格式仍由原编辑管线保存。
enum ThoughtEditorAppearance {
    #if canImport(UIKit)
    static func apply(_ style: ThoughtStyle, to textView: UITextView) {
        guard textView.markedTextRange == nil else { return }
        let selection = textView.selectedRange
        let updates = updates(in: textView.attributedText, style: style)
        if !updates.isEmpty {
            textView.textStorage.beginEditing()
            for (range, attributes) in updates { textView.textStorage.addAttributes(attributes, range: range) }
            textView.textStorage.endEditing()
            let clamped = MarkdownTextView.clampedRange(selection, for: textView.attributedText.length)
            if textView.selectedRange != clamped {
                textView.selectedRange = clamped
            }
        }
        var typing = textView.typingAttributes
        if typing[.holoColorHex] == nil { typing[.foregroundColor] = UIColor(style.editorInk) }
        if let current = typing[.font] as? UIFont {
            typing[.font] = ThoughtTypography.uiFont(style.fontRole, size: current.pointSize, traits: current.fontDescriptor.symbolicTraits)
        }
        textView.typingAttributes = typing
        textView.tintColor = UIColor(style == .plain ? Color.holoToolAction : style.accent)
    }
    #else
    static func apply(_ style: ThoughtStyle, to textView: NSTextView) {
        guard !textView.hasMarkedText(), let storage = textView.textStorage else { return }
        let selection = textView.selectedRange()
        let updates = updates(in: storage, style: style)
        if !updates.isEmpty {
            storage.beginEditing()
            for (range, attributes) in updates {
                storage.addAttributes(attributes, range: range)
            }
            storage.endEditing()
            let clamped = MarkdownTextView.clampedRange(selection, for: storage.length)
            if textView.selectedRange() != clamped {
                textView.setSelectedRange(clamped)
            }
        }
        applyTypingAttributes(style, to: textView)
    }

    /// 仅更新输入光标属性与光标色，不重扫整篇 textStorage、也不重设选区（避免触发 textViewDidChangeSelection 递归）。
    static func applyTypingAttributes(_ style: ThoughtStyle, to textView: NSTextView) {
        var typing = textView.typingAttributes
        if typing[.holoColorHex] == nil,
           typing[.holoLinkURL] == nil,
           (typing[.holoBlockquote] as? Bool) != true,
           (typing[.holoChecklistState] as? Bool) != true {
            typing[.foregroundColor] = resolvedInkColor(for: style)
        }
        if let current = typing[.font] as? NSFont,
           (typing[.holoInlineCode] as? Bool) != true,
           (typing[.holoCodeBlock] as? Bool) != true {
            #if os(macOS)
            if style.fontRole != .system || current.fontName.hasPrefix("HoloNote") {
                typing[.font] = ThoughtTypography.uiFont(style.fontRole, size: current.pointSize, traits: current.fontDescriptor.symbolicTraits)
            }
            #else
            typing[.font] = ThoughtTypography.uiFont(style.fontRole, size: current.pointSize, traits: current.fontDescriptor.symbolicTraits)
            #endif
        }
        textView.typingAttributes = typing
        textView.insertionPointColor = resolvedAccentColor(for: style)
    }
    #endif

    /// 只读测量、卡片与导出复用同样的显示转换，不触碰绑定或数据库。
    static func attributed(_ source: NSAttributedString, style: ThoughtStyle) -> NSAttributedString {
        guard style != .plain else { return source }
        let result = NSMutableAttributedString(attributedString: source)
        for (range, attributes) in updates(in: source, style: style) { result.addAttributes(attributes, range: range) }
        return result
    }

    private static func resolvedInkColor(for style: ThoughtStyle) -> UIColor {
        #if canImport(UIKit)
        return UIColor(style.editorInk)
        #else
        if style == .plain {
            return NSColor(named: "ToolText") ?? MarkdownTextView.baseTextColor
        }
        let assetName = style.rawValue.prefix(1).uppercased() + style.rawValue.dropFirst()
        return NSColor(named: "Thought\(assetName)Ink") ?? NSColor(style.editorInk)
        #endif
    }

    private static func resolvedAccentColor(for style: ThoughtStyle) -> UIColor {
        #if canImport(UIKit)
        return UIColor(style == .plain ? Color.holoToolAction : style.accent)
        #else
        if style == .plain {
            return NSColor(named: "ToolAction") ?? NSColor(Color.holoToolAction)
        }
        let assetName = style.rawValue.prefix(1).uppercased() + style.rawValue.dropFirst()
        return NSColor(named: "Thought\(assetName)Accent") ?? NSColor(style.accent)
        #endif
    }

    private static func updates(in source: NSAttributedString, style: ThoughtStyle) -> [(NSRange, [NSAttributedString.Key: Any])] {
        let color = resolvedInkColor(for: style)
        var updates: [(NSRange, [NSAttributedString.Key: Any])] = []
        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attributes, range, _ in
            guard attributes[.holoTokenType] == nil, attributes[.attachment] == nil else { return }
            var replacement: [NSAttributedString.Key: Any] = [:]
            let preserveColor = attributes[.holoColorHex] != nil
                || attributes[.holoLinkURL] != nil
                || (attributes[.holoHorizontalRule] as? Bool) == true
                || (attributes[.holoBlockquote] as? Bool) == true
                || (attributes[.holoChecklistState] as? Bool) == true
            if !preserveColor,
               (attributes[.foregroundColor] as? UIColor)?.isEqual(color) != true {
                replacement[.foregroundColor] = color
            }
            let isCode = (attributes[.holoInlineCode] as? Bool) == true
                || (attributes[.holoCodeBlock] as? Bool) == true
            if !isCode, let current = attributes[.font] as? UIFont {
                #if os(macOS)
                // macOS 的 NSTextStorage 会自动将系统字体下的中文回退到 PingFangSC；
                // 对系统字体样式不覆写非 HoloNote 字体，且对不支持当前字符的字体保持原样，避免与 fixAttributesInRange 死循环。
                let shouldCheckProposal = style.fontRole != .system || current.fontName.hasPrefix("HoloNote")
                let targetFont: UIFont
                if shouldCheckProposal {
                    let proposed = ThoughtTypography.uiFont(style.fontRole, size: current.pointSize, traits: current.fontDescriptor.symbolicTraits)
                    let sampleRange = NSRange(location: range.location, length: 1)
                    var firstChar = (source.string as NSString).character(at: sampleRange.location)
                    var glyph: CGGlyph = 0
                    let canRender = CTFontGetGlyphsForCharacters(proposed as CTFont, &firstChar, &glyph, 1)
                    if canRender, proposed.fontName != current.fontName || abs(proposed.pointSize - current.pointSize) > 0.1 {
                        replacement[.font] = proposed
                        targetFont = proposed
                    } else {
                        targetFont = current
                    }
                } else {
                    targetFont = current
                }
                #else
                let targetFont = ThoughtTypography.uiFont(style.fontRole, size: current.pointSize, traits: current.fontDescriptor.symbolicTraits)
                if targetFont != current { replacement[.font] = targetFont }
                #endif
                if let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
                    let spacing = MarkdownTextView.editorLineSpacing(for: targetFont)
                    if abs(paragraph.lineSpacing - spacing) > 0.1,
                       let adjusted = paragraph.mutableCopy() as? NSMutableParagraphStyle {
                        adjusted.lineSpacing = spacing
                        replacement[.paragraphStyle] = adjusted
                    }
                }
            }
            if !replacement.isEmpty { updates.append((range, replacement)) }
        }
        return updates
    }
}
