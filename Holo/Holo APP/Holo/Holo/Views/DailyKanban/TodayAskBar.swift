//
//  TodayAskBar.swift
//  Holo
//
//  「今天」悬浮快记入口与半屏抽屉（2026-12-07 方向 A · 纸本主舞台）：
//  - 取消厚重的常驻底部输入条，把完整屏面还给内容；
//  - 右下角克制悬浮胶囊「记一句 / 问 Holo」，点开弹出半屏抽屉；
//  - 支持「就地存下」（待办/想法直接落库不跳走）与「交给 Holo」；
//  - 降级铁律（对抗评审 #7）：AI 未授权时点「交给 Holo」自动降级为本地存下并回执，绝不吞掉用户的话。
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct TodayFloatingCaptureButton: View {
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 7) {
                Image(systemName: "smallcircle.filled.circle")
                    .holoIconSize(.sm, weight: .medium)
                Text("记一句 / 问 Holo")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.holoToolBackground)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Color.holoToolText, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("today-fab-capture")
    }
}

struct TodayQuickCaptureSheet: View {
    /// AI 已授权时：把文字交给 HoloAI（直接自动发送）。
    let onSendToHolo: (String) -> Void
    /// AI 已授权时：把选中的图片与可选附言交给 HoloAI 直接识别。
    let onSendImageToHolo: (Data, String) -> Void
    /// 本地存下（待办/想法），返回给用户的回执（nil = 没存）。
    let onSaveLocally: (String) -> String?
    let onVoice: () -> Void
    /// 保存成功回执透传给「今天」页显示。
    let onReceipt: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var consent = HoloAIDataProcessingConsent.shared
    @State private var draft = ""
    @State private var localError: String?
    @State private var showPhotoPicker = false
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var showMacImageImporter = false
    @FocusState private var isFocused: Bool

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HStack {
                Text("记一句或问 Holo")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Button("关闭") {
                    dismiss()
                }
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
                .buttonStyle(.plain)
            }

            TextField("记待办、记想法，或对 Holo 说…", text: $draft, axis: .vertical)
                .lineLimit(1...3)
                .focused($isFocused)
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolText)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minHeight: 44, alignment: .topLeading)
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                }
                .accessibilityIdentifier("today-capture-input")
                #if os(macOS)
                .macReturnToSubmit(
                    isFocused: isFocused,
                    canSubmit: { !trimmed.isEmpty },
                    onSubmit: { saveLocallyAction() }
                )
                #endif

            Text("以「待办」「记得」开头会直接收入今日待办，其余记为想法。")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.holoToolTextSecondary)

            if let localError {
                Text(localError)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolError)
            }

            HStack(spacing: HoloSpacing.xs + 2) {
                Button("就地存下") {
                    saveLocallyAction()
                }
                .buttonStyle(.holoPrimaryFullWidth)
                .disabled(trimmed.isEmpty)

                Button("交给 Holo") {
                    sendToHoloAction()
                }
                .buttonStyle(.holoSecondary)
                .disabled(trimmed.isEmpty)

                Button {
                    isFocused = false
                    if !consent.isGranted {
                        localError = String(localized: "请先开启 AI 数据授权后再发图识图")
                        return
                    }
                    #if os(macOS)
                    showMacImageImporter = true
                    #else
                    showPhotoPicker = true
                    #endif
                } label: {
                    Image(systemName: "photo")
                        .holoIconSize(.md, weight: .medium)
                        .foregroundStyle(Color.holoToolText)
                        .frame(width: 44, height: 44)
                        .background(Color.holoToolInset, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "发图给 Holo"))

                Button {
                    isFocused = false
                    onVoice()
                    dismiss()
                } label: {
                    Image(systemName: "mic")
                        .holoIconSize(.md, weight: .medium)
                        .foregroundStyle(Color.holoToolText)
                        .frame(width: 44, height: 44)
                        .background(Color.holoToolInset, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("语音输入")
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.top, HoloSpacing.lg)
        .padding(.bottom, HoloSpacing.md)
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 230)
        #endif
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .onAppear {
            isFocused = true
        }
        #if os(macOS)
        .fileImporter(
            isPresented: $showMacImageImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let secured = url.startAccessingSecurityScopedResource()
            defer { if secured { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                localError = String(localized: "无法读取这张图片，请换一张再试")
                return
            }
            onSendImageToHolo(data, trimmed)
            dismiss()
        }
        #else
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $pickedPhotoItem,
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: pickedPhotoItem) { _, newItem in
            guard let newItem else { return }
            pickedPhotoItem = nil
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    await MainActor.run {
                        onSendImageToHolo(data, trimmed)
                        dismiss()
                    }
                } else {
                    await MainActor.run {
                        localError = String(localized: "无法读取这张图片，请换一张再试")
                    }
                }
            }
        }
        #endif
    }

    private func saveLocallyAction() {
        let text = trimmed
        guard !text.isEmpty else { return }
        localError = nil
        guard let message = onSaveLocally(text) else {
            localError = "没有保存成功，再试一次"
            return
        }
        isFocused = false
        onReceipt(message)
        dismiss()
    }

    private func sendToHoloAction() {
        let text = trimmed
        guard !text.isEmpty else { return }
        localError = nil
        isFocused = false
        if consent.isGranted {
            onSendToHolo(text)
            dismiss()
            return
        }
        guard let message = onSaveLocally(text) else {
            localError = "没有保存成功，再试一次"
            return
        }
        onReceipt("AI 未开启，\(message)")
        dismiss()
    }
}
