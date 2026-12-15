//
//  ChatInputP1Accessories.swift
//  Holo
//
//  手机端对话输入舱 P1 叶子组件（方向 A · 纸面一体舱 1:1 契约）：
//  - ChatMentionPopoverList：@ 引用真实生活对象无卡纸面轻选单（最多 5 行）
//  - ChatInputP1AttachmentBar：舱内顶部 @ 对象锚点胶囊 + 48×48 图片缩略图预览（最多 3 张）
//  - ChatClipboardImageHintBar：剪贴板截屏轻提示条（一键贴入）
//  - ChatFollowUpChipsBar：动态上下文轻追问短胶囊（最多 3 个，打字自动收起）
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension ChatMentionKind {
    var dotColor: Color {
        switch self {
        case .task: return .holoToolAction
        case .goal: return .holoSuccessText
        case .budget: return .holoInfo
        case .thought: return .holoToolAI
        }
    }
}

/// 1. @ 引用生活对象无卡纸面轻选单（输入舱正上方浮出，最多 5 行）
struct ChatMentionPopoverList: View {
    let candidates: [ChatMentionCandidate]
    let onSelect: (ChatMentionCandidate) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "引用我的生活记录"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                Spacer()
                Button(action: onDismiss) {
                    Text(String(localized: "关闭"))
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(.holoToolTextSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            HoloHairlineDivider()

            if candidates.isEmpty {
                Text(String(localized: "没有找到匹配的记录"))
                    .font(.system(size: 13))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            } else {
                ForEach(Array(candidates.prefix(5).enumerated()), id: \.element.id) { index, item in
                    Button {
                        HapticManager.selection()
                        onSelect(item)
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(item.kind.dotColor)
                                .frame(width: 6, height: 6)

                            Text(item.title)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundColor(.holoToolText)
                                .lineLimit(1)

                            Spacer(minLength: 8)

                            Text("\(item.kind.displayLabel) · \(item.subtitle)")
                                .font(.system(size: 11.5))
                                .foregroundColor(.holoToolTextSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < min(candidates.count, 5) - 1 {
                        HoloHairlineDivider()
                    }
                }
            }
        }
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
        )
    }
}

/// 2. 舱内顶部：@ 对象锚点胶囊 + 48×48 图片缩略图预览区
struct ChatInputP1AttachmentBar: View {
    let mentions: [ChatMentionCandidate]
    let attachments: [ChatPendingImageAttachment]
    let onRemoveMention: (ChatMentionCandidate) -> Void
    let onRemoveAttachment: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !mentions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(mentions) { item in
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(item.kind.dotColor)
                                    .frame(width: 5, height: 5)

                                Text("@\(item.title)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.holoToolText)
                                    .lineLimit(1)

                                Button {
                                    HapticManager.light()
                                    onRemoveMention(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(.holoToolTextSecondary)
                                        .frame(width: 16, height: 16)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(String(localized: "移除引用 \(item.title)"))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }

            if !attachments.isEmpty {
                HStack(spacing: 8) {
                    ForEach(attachments) { item in
                        ZStack(alignment: .topTrailing) {
                            ChatThumbnailImage(data: item.data)
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                                )

                            Button {
                                HapticManager.light()
                                onRemoveAttachment(item.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundColor(.holoToolOnAction)
                                    .frame(width: 18, height: 18)
                                    .background(Color.holoToolText.opacity(0.82), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .offset(x: 5, y: -5)
                            .accessibilityLabel(String(localized: "移除待发送图片"))
                        }
                    }
                }
                .padding(.top, 2)
            }

            HoloHairlineDivider()
                .padding(.trailing, 2)
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

/// 3. 剪贴板图片轻提示条（零系统隐私弹窗：仅凭 hasImages 元数据提示，用户点「贴入」时才读取图片）
struct ChatClipboardImageHintBar: View {
    let onPaste: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 24, height: 24)
                .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            Text(String(localized: "检测到剪贴板有图片"))
                .font(.system(size: 12.5, weight: .regular))
                .foregroundColor(.holoToolText)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button(action: onPaste) {
                Text(String(localized: "贴入"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.holoToolAction)
            }
            .buttonStyle(.plain)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "忽略剪贴板图片"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// 4. 动态上下文轻追问短胶囊（最多 3 个，≤10 字，打字自动收起）
struct ChatFollowUpChipsBar: View {
    let chips: [String]
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(chips, id: \.self) { chip in
                    Button {
                        HapticManager.light()
                        onSelect(chip)
                    } label: {
                        Text(chip)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundColor(.holoToolText)
                            .lineLimit(1)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.holoToolBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// 5. 长文本一键全屏编辑弹层（P2-3：纸面极简写作区，收起保留草稿，发送直达输入舱）
struct ChatInputFullscreenEditorSheet: View {
    @Binding var text: String
    let canSend: Bool
    let isStreaming: Bool
    let onSend: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Text(String(localized: "收起"))
                        .font(.system(size: 15, weight: .regular))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)

                Spacer()

                VStack(spacing: 1) {
                    Text(String(localized: "编辑消息"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.holoToolText)
                    if !text.isEmpty {
                        Text(String(localized: "\(text.count) 字"))
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }

                Spacer()

                Button {
                    HapticManager.light()
                    dismiss()
                    onSend()
                } label: {
                    Text(isStreaming ? String(localized: "排队发") : String(localized: "发送"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(canSend ? .holoToolOnAction : .holoToolTextSecondary.opacity(0.45))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            canSend ? (isStreaming ? Color.holoToolAI : Color.holoPrimary) : Color.holoToolInset,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            HoloHairlineDivider()

            TextEditor(text: $text)
                .focused($isFocused)
                .holoText(.body)
                .tint(Color.holoPrimary)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isFocused = true
            }
        }
    }
}

/// 跨端缩略图解码渲染器（iOS / macOS 兼容）
private struct ChatThumbnailImage: View {
    let data: Data

    var body: some View {
        #if canImport(UIKit)
        if let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
        } else {
            Color.holoToolInset
        }
        #elseif canImport(AppKit)
        if let nsImage = NSImage(data: data) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFill()
        } else {
            Color.holoToolInset
        }
        #else
        Color.holoToolInset
        #endif
    }
}
