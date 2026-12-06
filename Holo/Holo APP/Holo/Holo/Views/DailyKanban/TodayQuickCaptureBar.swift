//
//  TodayQuickCaptureBar.swift
//  Holo
//
//  新版「今天」底部常驻快捷输入条：纯本地零成本分流为今日待办或想法，
//  同时提供一键跳记账与问 Holo 的入口。
//

import SwiftUI

struct TodayQuickCaptureBar: View {
    let onSubmit: (String) -> String?
    let onOpenFinance: () -> Void
    let onOpenAI: () -> Void

    @State private var draft = ""
    @State private var feedbackText: String?
    @FocusState private var isFocused: Bool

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

            HStack(spacing: HoloSpacing.xs + 2) {
                HStack(spacing: HoloSpacing.xs) {
                    TextField("记个想法，或写「待办 …」", text: $draft)
                        .focused($isFocused)
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolText)
                        .submitLabel(.send)
                        .onSubmit(submitDraft)

                    if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(action: submitDraft) {
                            Image(systemName: "arrow.up.circle.fill")
                                .holoIconSize(.lg, weight: .medium)
                                .foregroundStyle(Color.holoToolAction)
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("保存")
                    }
                }
                .padding(.horizontal, HoloSpacing.sm + 4)
                .frame(minHeight: 42)
                .background(Color.holoToolSurface)
                .clipShape(Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                }

                Button("记账") {
                    onOpenFinance()
                }
                .buttonStyle(.holoSecondary)

                Button("问 Holo") {
                    onOpenAI()
                }
                .buttonStyle(.holoGhostInk)
            }
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, HoloSpacing.sm)
            .background(Color.holoToolBackground)
        }
        .animation(HoloAnimation.quick, value: feedbackText)
    }

    private func submitDraft() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isFocused = false
        draft = ""
        if let message = onSubmit(trimmed) {
            feedbackText = message
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if feedbackText == message {
                    feedbackText = nil
                }
            }
        }
    }
}
