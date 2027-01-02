//
//  HoloIMESafeTextField.swift
//  Holo
//
//  双端输入法安全单行输入框（iOS UITextField / macOS NSTextField 桥接）：
//  解决 SwiftUI 原生 TextField 在微信输入法（WeType）等第三方拼音输入法下，
//  敲下首字第一个拼音字母时（如「为什么」的 `w`）由于未确认拼音立刻回写 @Binding
//  引发外层视图重排/状态跳变，从而打断组字导致首字母落定为英文的根因问题。
//
//  核心铁律：
//  1. 组字期隔离：iOS `markedTextRange != nil` / macOS `editor.hasMarkedText()` 期间，
//     绝不将未确认的拼音字母回写给 SwiftUI `@Binding`，也不允许 `updateUIView/updateNSView`
//     回写文本或重置选区，让输入法完整独占文本框直到选词上屏。
//  2. 关闭自动首字母大写与自动纠错（iOS），防止第三方输入法将拼音首字母误切为英文大写态。
//  3. 结束编辑 / 提交时补做一次最终同步，确保未显式按候选词的纯英文输入也不会丢字。
//

import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 输入法安全单行输入框回车键样式
enum HoloIMEReturnKeyType {
    case `default`
    case done
    case search
    case next
}

/// 跨平台输入法安全单行输入框
struct HoloIMESafeTextField: View {
    let placeholder: String
    @Binding var text: String
    var isFocused: Binding<Bool>? = nil
    var fontSize: CGFloat = 16
    var fontWeight: Font.Weight = .regular
    var textColor: Color = .holoToolText
    var placeholderColor: Color = .holoTextPlaceholder
    var isDisabled: Bool = false
    var returnKeyType: HoloIMEReturnKeyType = .done
    var onBeginEditing: (() -> Void)? = nil
    var onSubmit: (() -> Void)? = nil
    var onDownArrow: (() -> Bool)? = nil

    var body: some View {
        #if canImport(UIKit)
        HoloIOSIMESafeTextField(
            placeholder: placeholder,
            text: $text,
            isFocused: isFocused,
            fontSize: fontSize,
            fontWeight: fontWeight,
            textColor: textColor,
            placeholderColor: placeholderColor,
            isDisabled: isDisabled,
            returnKeyType: returnKeyType,
            onBeginEditing: onBeginEditing,
            onSubmit: onSubmit
        )
        #elseif canImport(AppKit)
        HoloMacIMESafeTextField(
            placeholder: placeholder,
            text: $text,
            isFocused: isFocused,
            fontSize: fontSize,
            fontWeight: fontWeight,
            textColor: textColor,
            placeholderColor: placeholderColor,
            isDisabled: isDisabled,
            onBeginEditing: onBeginEditing,
            onSubmit: onSubmit,
            onDownArrow: onDownArrow
        )
        #endif
    }
}

// MARK: - iOS 实现（UIKit UITextField）

#if canImport(UIKit)
struct HoloIOSIMESafeTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var isFocused: Binding<Bool>?
    var fontSize: CGFloat
    var fontWeight: Font.Weight
    var textColor: Color
    var placeholderColor: Color
    var isDisabled: Bool
    var returnKeyType: HoloIMEReturnKeyType
    var onBeginEditing: (() -> Void)?
    var onSubmit: (() -> Void)?

    func makeCoordinator() -> IMEFieldBridge {
        IMEFieldBridge(parent: self)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.borderStyle = .none
        field.backgroundColor = .clear
        // 关键：关闭自动首字母大写与自动纠错，避免微信输入法首字母误入英文大写态
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = uiReturnKeyType(returnKeyType)
        field.font = uiFont(size: fontSize, weight: fontWeight)
        field.textColor = UIColor(textColor)
        field.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: UIColor(placeholderColor),
                .font: uiFont(size: fontSize, weight: fontWeight),
            ]
        )
        field.isEnabled = !isDisabled
        field.text = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.addTarget(
            context.coordinator,
            action: #selector(IMEFieldBridge.editingChanged(_:)),
            for: .editingChanged
        )
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self

        // 先处理外部显式收焦请求（即使用户正处于组字中，点击页面空白也应能收起键盘）
        if let desiredFocus = isFocused?.wrappedValue {
            if let pending = context.coordinator.pendingFocusFromUIKit {
                if desiredFocus == pending {
                    context.coordinator.pendingFocusFromUIKit = nil
                }
            } else if !desiredFocus && uiView.isFirstResponder {
                DispatchQueue.main.async {
                    if uiView.isFirstResponder {
                        uiView.resignFirstResponder()
                    }
                }
                return
            } else if desiredFocus && !uiView.isFirstResponder && !isDisabled {
                DispatchQueue.main.async {
                    if uiView.window != nil, !uiView.isFirstResponder {
                        uiView.becomeFirstResponder()
                    }
                }
            }
        }

        applyExternalUpdates(to: uiView)
    }

    /// 供 `updateUIView` 与单测共用的外部同步路径：组字期（markedTextRange != nil）严格静默。
    func applyExternalUpdates(to uiView: UITextField) {
        // 铁律：组字期间（markedTextRange != nil）绝不碰文本框内容与样式，
        // 避免打断微信输入法等第三方键盘的拼音组字会话。
        guard uiView.markedTextRange == nil else { return }

        if uiView.text != text {
            uiView.text = text
        }
        if uiView.isEnabled == isDisabled {
            uiView.isEnabled = !isDisabled
        }
        if uiView.placeholder != placeholder {
            uiView.attributedPlaceholder = NSAttributedString(
                string: placeholder,
                attributes: [
                    .foregroundColor: UIColor(placeholderColor),
                    .font: uiFont(size: fontSize, weight: fontWeight),
                ]
            )
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let intrinsic = uiView.intrinsicContentSize
        let width = proposal.width ?? max(intrinsic.width, 40)
        let height = ceil(max(intrinsic.height, fontSize * 1.35))
        return CGSize(width: width, height: height)
    }

    private func uiFont(size: CGFloat, weight: Font.Weight) -> UIFont {
        let uiWeight: UIFont.Weight = switch weight {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
        return .systemFont(ofSize: size, weight: uiWeight)
    }

    private func uiReturnKeyType(_ type: HoloIMEReturnKeyType) -> UIReturnKeyType {
        switch type {
        case .default: return .default
        case .done: return .done
        case .search: return .search
        case .next: return .next
        }
    }

    final class IMEFieldBridge: NSObject, UITextFieldDelegate {
        var parent: HoloIOSIMESafeTextField
        /// 记录由 UIKit 侧主动触发的焦点变化，防止 SwiftUI 下一帧陈旧值回弹把键盘踢掉
        var pendingFocusFromUIKit: Bool?

        init(parent: HoloIOSIMESafeTextField) {
            self.parent = parent
        }

        @objc func editingChanged(_ sender: UITextField) {
            // 铁律：中文拼音组字期（markedTextRange != nil）绝不把半截拼音写给 SwiftUI 状态
            guard sender.markedTextRange == nil else { return }
            let current = sender.text ?? ""
            if parent.text != current {
                parent.text = current
            }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.onBeginEditing?()
            if parent.isFocused?.wrappedValue != true {
                pendingFocusFromUIKit = true
                parent.isFocused?.wrappedValue = true
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            let current = textField.text ?? ""
            if textField.markedTextRange == nil && parent.text != current {
                parent.text = current
            }
            if parent.isFocused?.wrappedValue != false {
                pendingFocusFromUIKit = false
                parent.isFocused?.wrappedValue = false
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            // 组字期间按回车交给输入法确认上屏，不抢回车
            if textField.markedTextRange != nil {
                return true
            }
            let current = textField.text ?? ""
            if parent.text != current {
                parent.text = current
            }
            parent.onSubmit?()
            return true
        }
    }
}
#endif

// MARK: - macOS 实现（AppKit NSTextField）

#if canImport(AppKit)
struct HoloMacIMESafeTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var isFocused: Binding<Bool>?
    var fontSize: CGFloat
    var fontWeight: Font.Weight
    var textColor: Color
    var placeholderColor: Color
    var isDisabled: Bool
    var onBeginEditing: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onDownArrow: (() -> Bool)?

    func makeCoordinator() -> IMEFieldBridge {
        IMEFieldBridge(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.font = nsFont(size: fontSize, weight: fontWeight)
        field.textColor = NSColor(textColor)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor(placeholderColor),
                .font: nsFont(size: fontSize, weight: fontWeight),
            ]
        )
        field.isEnabled = !isDisabled
        field.stringValue = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self

        let isEditing = nsView.currentEditor() != nil && nsView.window?.firstResponder === nsView.currentEditor()
        if let desiredFocus = isFocused?.wrappedValue {
            if let pending = context.coordinator.pendingFocusFromAppKit {
                if desiredFocus == pending {
                    context.coordinator.pendingFocusFromAppKit = nil
                }
            } else if !desiredFocus && isEditing {
                DispatchQueue.main.async {
                    if let window = nsView.window, window.firstResponder === nsView.currentEditor() {
                        window.makeFirstResponder(nil)
                    }
                }
                return
            } else if desiredFocus && !isEditing && !isDisabled {
                DispatchQueue.main.async {
                    if let window = nsView.window, window.firstResponder !== nsView.currentEditor() {
                        window.makeFirstResponder(nsView)
                    }
                }
            }
        }

        // 铁律：macOS 组字期间（field editor hasMarkedText）绝不回写 stringValue，
        // 避免打断微信输入法等第三方输入法的拼音组字。
        if let editor = nsView.currentEditor() as? NSTextView, editor.hasMarkedText() {
            return
        }

        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.isEnabled == isDisabled {
            nsView.isEnabled = !isDisabled
        }
        if nsView.placeholderAttributedString?.string != placeholder {
            nsView.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [
                    .foregroundColor: NSColor(placeholderColor),
                    .font: nsFont(size: fontSize, weight: fontWeight),
                ]
            )
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        let width = proposal.width ?? max(intrinsic.width, 40)
        let height = ceil(max(intrinsic.height, fontSize * 1.35))
        return CGSize(width: width, height: height)
    }

    private func nsFont(size: CGFloat, weight: Font.Weight) -> NSFont {
        let nsWeight: NSFont.Weight = switch weight {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
        return .systemFont(ofSize: size, weight: nsWeight)
    }

    final class IMEFieldBridge: NSObject, NSTextFieldDelegate {
        var parent: HoloMacIMESafeTextField
        var pendingFocusFromAppKit: Bool?

        init(parent: HoloMacIMESafeTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onBeginEditing?()
            if parent.isFocused?.wrappedValue != true {
                pendingFocusFromAppKit = true
                parent.isFocused?.wrappedValue = true
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            // 铁律：组字期间不把未确认拼音同步给 SwiftUI 状态
            if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
                return
            }
            let current = field.stringValue
            if parent.text != current {
                parent.text = current
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
                let current = field.stringValue
                if parent.text != current {
                    parent.text = current
                }
            }
            if parent.isFocused?.wrappedValue != false {
                pendingFocusFromAppKit = false
                parent.isFocused?.wrappedValue = false
            }
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                // 组字期间回车放行给输入法
                if textView.hasMarkedText() {
                    return false
                }
                if let field = control as? NSTextField {
                    let current = field.stringValue
                    if parent.text != current {
                        parent.text = current
                    }
                }
                parent.onSubmit?()
                return true
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                if !textView.hasMarkedText(), parent.onDownArrow?() == true {
                    return true
                }
            }
            return false
        }
    }
}
#endif
