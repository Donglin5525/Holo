//
//  FirstStepActionBubble.swift
//  Holo
//
//  新用户「先逛逛」后在首页承接的独立轻提示条（V6 选一扇门）：
//  不指向底栏 AI 按钮，iPhone 与 iPad 通用；点击重新打开四扇门首屏，
//  产生任意首条记录后自动消失，点 × 手动关闭落盘。
//

import SwiftUI

struct FirstStepActionBubble: View {

    var onTap: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "今天想先记点什么？"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.holoToolText)
                    Text(String(localized: "选一件顺手的开始"))
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityIdentifier("firstStepBubble.main")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.holoToolTextSecondary.opacity(0.7))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityLabel(String(localized: "关闭新手引导"))
            .accessibilityIdentifier("firstStepBubble.dismiss")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 8)
        .holoSurface(.floating)
    }
}

#Preview {
    FirstStepActionBubble(onTap: {}, onDismiss: {})
        .padding()
        .background(Color.holoBackground)
}
