import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import Foundation

/// 想法页面与口述稿共用的排版。纸张模板可以替换字形，正文节奏保持一致。
enum ThoughtLayout {
    static let title = Font.title3.weight(.semibold)
    static let sectionTitle = Font.headline
    static let body = Font.callout
    static let secondary = Font.subheadline
    static let metadata = Font.caption
    static let bodySize: CGFloat = 16
    static let bodyLineHeight: CGFloat = 1.68
    static let bodyLineSpacing: CGFloat = 7
    static let pageInset: CGFloat = HoloSpacing.page
    static let contentInset: CGFloat = HoloSpacing.md
    static let cardGap: CGFloat = 12
    static let itemGap: CGFloat = HoloSpacing.sm
    static let detailGap: CGFloat = HoloSpacing.xs
}

/// 字体只用于想法纸面；按钮、导航与其他模块继续使用全局字体。
enum ThoughtTypography {
    static func font(_ role: ThoughtFontRole, size: CGFloat = ThoughtLayout.bodySize, bold: Bool = false, relativeTo textStyle: Font.TextStyle = .callout) -> Font {
        if role == .system { return .system(textStyle, design: .default, weight: bold ? .semibold : .regular) }
        return .custom(fontName(role, bold: bold), size: size, relativeTo: textStyle)
    }

    private static let uiFontCache = NSCache<NSString, UIFont>()

    /// 编辑器每次按键都会经 applyTypingAttributes 取一次字体；按名字创建自定义字体
    /// （衬线 / 手写）要走字体查找，结果不可变，按 角色+字号+特征 缓存即可。
    static func uiFont(_ role: ThoughtFontRole, size: CGFloat, traits: UIFontDescriptor.SymbolicTraits = []) -> UIFont {
        let key = "\(role)|\(size)|\(traits.rawValue)" as NSString
        if let cached = uiFontCache.object(forKey: key) { return cached }
        let font = makeUIFont(role, size: size, traits: traits)
        uiFontCache.setObject(font, forKey: key)
        return font
    }

    private static func makeUIFont(_ role: ThoughtFontRole, size: CGFloat, traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        #if canImport(UIKit)
        let isBold = traits.contains(.traitBold)
        #else
        let isBold = traits.contains(.bold)
        #endif
        let base = role == .system
            ? UIFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
            : UIFont(name: fontName(role, bold: isBold), size: size) ?? UIFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
        #if canImport(UIKit)
        guard traits.contains(.traitItalic) else { return base }
        #else
        guard traits.contains(.italic) else { return base }
        #endif
        #if canImport(UIKit)
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.traitItalic)) else { return base }
        return UIFont(descriptor: descriptor, size: size)
        #else
        // macOS：保留既有粗体等特征再叠加斜体，避免粗斜体丢失粗体
        let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: descriptor, size: size) ?? base
        #endif
    }

    static func fontName(_ role: ThoughtFontRole, bold: Bool = false) -> String {
        let weight = bold ? "Bold" : "Regular"
        switch role {
        case .system: return UIFont.systemFont(ofSize: 17).fontName
        case .serif: return "HoloNoteSerif-\(weight)"
        case .handwritten: return "HoloNoteHand-\(weight)"
        }
    }

    /// 分享使用同一套 Markdown 解析和用户格式，转成可被 ImageRenderer 绘制的字体。
    static func exportText(_ text: String, style: ThoughtStyle) -> AttributedString {
        let source = ThoughtEditorAppearance.attributed(
            MarkdownTextView.makeAttributedText(from: text), style: style
        )
        var result = AttributedString()
        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attributes, range, _ in
            var part = AttributedString((source.string as NSString).substring(with: range))
            if let current = attributes[.font] as? UIFont {
                if style.fontRole == .system {
                    #if canImport(UIKit)
                    let isBold = current.fontDescriptor.symbolicTraits.contains(.traitBold)
                    #else
                    let isBold = current.fontDescriptor.symbolicTraits.contains(.bold)
                    #endif
                    part.font = .system(size: current.pointSize, weight: isBold ? .bold : .regular)
                } else {
                    // UIKit 已按 Dynamic Type 得到实际字号，转 SwiftUI 时不再重复放大。
                    part.font = .custom(current.fontName, fixedSize: current.pointSize)
                }
                #if canImport(UIKit)
                let isItalic = current.fontDescriptor.symbolicTraits.contains(.traitItalic)
                #else
                let isItalic = current.fontDescriptor.symbolicTraits.contains(.italic)
                #endif
                if isItalic { part.font = part.font?.italic() }
            }
            if let color = attributes[.foregroundColor] as? UIColor { part.foregroundColor = Color(color) }
            if let value = attributes[.underlineStyle] as? Int, value != 0 { part.underlineStyle = .single }
            if let value = attributes[.strikethroughStyle] as? Int, value != 0 { part.strikethroughStyle = .single }
            result += part
        }
        return result
    }
}
