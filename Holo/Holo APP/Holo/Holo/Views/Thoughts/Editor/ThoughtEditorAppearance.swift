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
            textView.selectedRange = selection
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
            textView.setSelectedRange(MarkdownTextView.clampedRange(selection, for: storage.length))
        }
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
            typing[.font] = ThoughtTypography.uiFont(style.fontRole, size: current.pointSize, traits: current.fontDescriptor.symbolicTraits)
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
                let proposed = ThoughtTypography.uiFont(style.fontRole, size: current.pointSize, traits: current.fontDescriptor.symbolicTraits)
                if proposed != current { replacement[.font] = proposed }
                if let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
                    let spacing = MarkdownTextView.editorLineSpacing(for: proposed)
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
