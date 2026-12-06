//
//  TodayAskBar.swift
//  Holo
//
//  「今天」底部输入条（2026-12-06 今天页重做）：外观与 HoloAI 对话页一致——
//  「告诉 Holo 发生了什么…」+ 语音 + 发送。写什么都行，由 Holo 判断是想法、待办还是记账。
//
//  降级铁律（对抗评审 #7）：AI 已授权 → 带着这句话进入 HoloAI 对话；
//  未授权 → 本地直接存下（待办前缀存待办，否则存想法）并如实告知，绝不因为 AI 不可用而丢掉用户写的话。
//  不放图片按钮：图片识别在对话页内才能完成，放一个点了到不了的图标会误导。
//

import SwiftUI

struct TodayAskBar: View {
    /// AI 已授权时：把文字交给 HoloAI（预填到对话输入框，不自动发送）。
    let onSendToHolo: (String) -> Void
    /// AI 未授权时：本地存下，返回给用户的回执（nil = 没存）。
    let onSaveLocally: (String) -> String?
    let onVoice: () -> Void

    @State private var draft = ""
    @State private var feedbackText: String?
    @FocusState private var isFocused: Bool
    @ObservedObject private var consent = HoloAIDataProcessingConsent.shared

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            HoloHairlineDivider()

            if let feedbackText {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .holoIconSize(.xs, weight: .medium)
                        .foregroundStyle(Color.holoToolAction)
                    Text(feedbackText)
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolText)
                    Spacer()
                }
                .padding(.horizontal, HoloSpacing.md)
                .padding(.top, HoloSpacing.xs + 2)
                .transition(.opacity)
            }

            HStack(alignment: .center, spacing: HoloSpacing.xs) {
                TextField("告诉 Holo 发生了什么…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($isFocused)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                    .submitLabel(.send)
                    .onSubmit(submit)
                    .padding(.leading, HoloSpacing.sm + 4)

                Button(action: onVoice) {
                    Image(systemName: "mic")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("语音输入")

                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 34, height: 34)
                        .background(trimmed.isEmpty ? Color.holoToolBorder : Color.holoPrimary, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(trimmed.isEmpty)
                .accessibilityLabel("发送")
                .padding(.trailing, 4)
            }
            .padding(.vertical, 4)
            .frame(minHeight: 46)
            .background(Color.holoToolSurface)
            .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 23, style: .continuous)
                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
            }
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, HoloSpacing.sm)
            .background(Color.holoToolBackground)
        }
        .animation(HoloAnimation.quick, value: feedbackText)
    }

    private func submit() {
        let text = trimmed
        guard !text.isEmpty else { return }
        isFocused = false
        if consent.isGranted {
            draft = ""
            onSendToHolo(text)
            return
        }
        guard let message = onSaveLocally(text) else {
            // 没存成：保留输入，不吞用户的话
            feedbackText = "没有保存成功，再试一次"
            return
        }
        draft = ""
        let receipt = "AI 未开启，\(message)"
        feedbackText = receipt
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if feedbackText == receipt { feedbackText = nil }
        }
    }
}
