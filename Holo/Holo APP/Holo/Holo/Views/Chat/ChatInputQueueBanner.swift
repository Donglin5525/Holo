//
//  ChatInputQueueBanner.swift
//  Holo
//
//  输入舱顶部轻提示条（方向 A · 纸面一体舱 1:1 契约）：
//  1. 生成中排队发送的单行暖灰轻胶囊（待发送 + 立即插话 + 撤回）
//  2. 重新编辑上一条用户消息的轻量提示条
//

import SwiftUI

/// 排队消息条：收进一体舱顶部，下方 0.5pt 暖灰细分隔线
struct ChatInputQueueBanner: View {
    let queuedText: String
    let queueCount: Int
    let onInterruptNow: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(queueCount > 1
                     ? String(localized: "待发送(\(queueCount))")
                     : String(localized: "待发送"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.holoToolAI)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.holoToolAI.opacity(0.11), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text(queuedText)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onInterruptNow) {
                    Text(String(localized: "立即插话"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.holoToolAction)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "立即插话发送排队消息"))

                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "撤回排队消息"))
            }
            .padding(.top, 6)
            .padding(.bottom, 8)
            .padding(.trailing, 2)

            HoloHairlineDivider()
                .padding(.trailing, 2)
                .padding(.bottom, 2)
        }
    }
}

/// 正在重新编辑上一条用户消息的轻量提示条
struct ChatInputEditingBanner: View {
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "pencil")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.holoToolAction)

                Text(String(localized: "正在重新编辑上一条消息"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.holoToolAction)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "取消重新编辑"))
            }
            .padding(.top, 6)
            .padding(.bottom, 7)
            .padding(.trailing, 2)

            HoloHairlineDivider()
                .padding(.trailing, 2)
                .padding(.bottom, 2)
        }
    }
}
