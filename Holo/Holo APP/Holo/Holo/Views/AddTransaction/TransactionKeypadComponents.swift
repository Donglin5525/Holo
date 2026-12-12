//
//  TransactionKeypadComponents.swift
//  Holo
//
//  记账页面键盘组件 — KeypadButton + KeypadButtonStyle
//

import SwiftUI

// MARK: - Keypad Button

/// 键盘按钮
struct KeypadButton: View {
    let key: String
    /// 键帽高度：默认 56（原布局），记一笔瘦身态传 46
    var keyHeight: CGFloat = 56
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                switch key {
                case "AC":
                    Text("AC")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)

                case "⌫":
                    Image(systemName: "delete.left")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundColor(.holoToolTextSecondary)

                case "✓":
                    Image(systemName: "checkmark")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.white)

                case "+", "-", "×", "÷":
                    Text(key)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundColor(.holoTextSecondary)

                case "↩︎":
                    Image(systemName: "arrow.turn.down.left")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundColor(.holoToolTextSecondary)

                case "00":
                    Text("00")
                        .font(.system(size: 22))
                        .foregroundColor(.holoToolText)

                default:
                    Text(key)
                        // 瘦身态（46 高）配 22pt（原型 key 字阶），默认 56 高保持 24
                        .font(.system(size: keyHeight < 50 ? 22 : 24))
                        .foregroundColor(.holoToolText)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: keyHeight)
            .background(buttonBackgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        }
        .buttonStyle(KeypadButtonStyle(pressedTint: pressedTint))
        .accessibilityIdentifier(key == "✓" ? "transactionSheet.keypadConfirm" : "keypad.\(key)")
    }

    /// 根据按键类型返回背景颜色
    private var buttonBackgroundColor: Color {
        switch key {
        case "✓":
            return Color.holoToolAction
        default:
            return Color.clear   // 纸色键面：数字/功能键不画色块
        }
    }

    /// 按压叠层色：✓ 已是品牌橙底，按压改用黑色遮罩变深；其余按键叠加品牌橙半透明
    private var pressedTint: Color {
        key == "✓" ? Color.black.opacity(0.12) : Color.holoToolText.opacity(0.07)
    }
}

// MARK: - Keypad Button Press Animation

/// 键盘按钮按压缩放动画 + 品牌色按压反馈
struct KeypadButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HoloMotionRollout.interactionKey) private var motionEnabled = true
    /// 按压时叠加的颜色（默认品牌橙，✓ 用黑色遮罩模拟按下变深）
    var pressedTint: Color = Color.holoToolText.opacity(0.07)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                RoundedRectangle(cornerRadius: HoloRadius.md)
                    .fill(pressedTint)
                    .opacity(configuration.isPressed ? 1 : 0)
            }
            .scaleEffect(configuration.isPressed && motionEnabled && !reduceMotion ? HoloAnimation.pressScale : 1)
            .animation(motionEnabled && !reduceMotion ? HoloAnimation.quick : nil, value: configuration.isPressed)
    }
}
