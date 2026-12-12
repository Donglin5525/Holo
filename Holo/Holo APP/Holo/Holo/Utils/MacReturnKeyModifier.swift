//
//  MacReturnKeyModifier.swift
//  Holo
//
//  macOS 桌面回车提交修饰符：
//  - 纯回车触发提交（前提：当前输入框持有焦点、输入法未处于组字态 marked text）；
//  - Shift+回车放行，保留多行输入换行能力；
//  - 通过引用盒子持有最新状态与回调，避免 NSEvent 监听器闭包捕获陈旧的 SwiftUI 值副本。
//

import SwiftUI

#if os(macOS)
import AppKit

private final class MacReturnHandlerBox {
    var isFocused: Bool = false
    var canSubmit: () -> Bool = { false }
    var onSubmit: () -> Void = {}
}

private struct MacReturnToSubmitModifier: ViewModifier {
    let isFocused: Bool
    let canSubmit: () -> Bool
    let onSubmit: () -> Void

    @State private var box = MacReturnHandlerBox()
    @State private var keyMonitor: Any?

    func body(content: Content) -> some View {
        box.isFocused = isFocused
        box.canSubmit = canSubmit
        box.onSubmit = onSubmit
        return content
            .onAppear { installMonitor() }
            .onDisappear { removeMonitor() }
    }

    private func installMonitor() {
        guard keyMonitor == nil else { return }
        let handlerBox = box
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard handlerBox.isFocused else { return event }
            // 36 = Return, 76 = Keypad Enter
            guard event.keyCode == 36 || event.keyCode == 76 else { return event }

            let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
            // Shift+回车：放行换行
            if modifiers == .shift {
                return event
            }
            // 其他组合键（如 ⌘+回车）交由各自的 .keyboardShortcut 处理
            guard modifiers.isEmpty else { return event }

            // 正在中文/日文输入法组字期间绝不抢回车
            if let textView = event.window?.firstResponder as? NSTextView,
               textView.hasMarkedText() {
                return event
            }

            if handlerBox.canSubmit() {
                handlerBox.onSubmit()
            }
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}

extension View {
    /// macOS 输入框纯回车提交（Shift+回车换行，IME 组字态不拦截）
    func macReturnToSubmit(
        isFocused: Bool,
        canSubmit: @escaping () -> Bool,
        onSubmit: @escaping () -> Void
    ) -> some View {
        modifier(MacReturnToSubmitModifier(
            isFocused: isFocused,
            canSubmit: canSubmit,
            onSubmit: onSubmit
        ))
    }
}
#endif
