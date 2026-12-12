//
//  AnniversaryWriteRingSheet.swift
//  Holo
//
//  「写下这一圈」：给某个周年留一句话 + 可选一张照片。落笔后这一圈在年轮里长出来。
//

import SwiftUI
import PhotosUI
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

struct AnniversaryWriteRingSheet: View {

    let anniversaryId: UUID
    let cycle: Int
    let heading: String
    var onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var photoData: Data?
    @State private var pickerItem: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    private static let maxLength = 120

    private var canSave: Bool {
        !isSaving && !isLoadingPhoto && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || photoData != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.holoToolText)
                        .frame(width: 44, height: 44)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(String(localized: "第 \(cycle) 圈"))
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(2.2)
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.top, HoloSpacing.md)

                    Text(heading)
                        .font(.holoEditorialSerif(size: 26))
                        .lineSpacing(6)
                        .foregroundColor(.holoToolText)
                        .padding(.top, 10)

                    editor
                        .padding(.top, HoloSpacing.xl)

                    photoBlock
                        .padding(.top, HoloSpacing.lg)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundColor(.holoToolTextSecondary)
                            .padding(.top, HoloSpacing.md)
                    }
                }
                .padding(.horizontal, 4)
            }

            Button(action: save) {
                Text(String(localized: "落进年轮"))
            }
            .buttonStyle(.holoPrimaryFullWidth)
            .disabled(!canSave)
            .padding(.bottom, HoloSpacing.md)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents([.large])
        .onAppear(perform: prefill)
        .onChange(of: pickerItem) { _, item in loadPhoto(item) }
    }

    // MARK: 文字

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "写一句就好"))
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.6)
                .foregroundColor(.holoToolTextSecondary)

            TextEditor(text: $text)
                .font(.holoEditorialSerif(size: 18))
                .lineSpacing(6)
                .foregroundColor(.holoToolText)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .frame(minHeight: 110, maxHeight: 160)
                .onChange(of: text) { _, newValue in
                    if newValue.count > Self.maxLength { text = String(newValue.prefix(Self.maxLength)) }
                }

            HoloHairlineDivider()

            HStack {
                Spacer()
                Text("\(text.count)/\(Self.maxLength)")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundColor(.holoToolTextSecondary)
            }
        }
    }

    // MARK: 照片

    @ViewBuilder
    private var photoBlock: some View {
        #if canImport(UIKit)
        if let photoData, let image = UIImage(data: photoData) {
            ZStack(alignment: .topTrailing) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 170)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                Button {
                    self.photoData = nil
                    pickerItem = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(String(localized: "移除照片"))
            }
        } else {
            PhotosPicker(selection: $pickerItem, matching: .images) {
                HStack {
                    Text(isLoadingPhoto ? String(localized: "正在处理照片…") : String(localized: "放一张照片（可选）"))
                        .font(.system(size: 14))
                        .foregroundColor(.holoToolTextSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 96)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            }
        }
        #endif
    }

    // MARK: 动作

    private func prefill() {
        if let ring = AnniversaryRingStore.shared.ring(for: anniversaryId, cycleIndex: cycle) {
            text = ring.text
            photoData = ring.photoData
        }
        focused = true
    }

    private func loadPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        isLoadingPhoto = true
        errorMessage = nil
        Task {
            let compressed: Data?
            do {
                if let raw = try await item.loadTransferable(type: Data.self) {
                    compressed = await Task.detached(priority: .userInitiated) { Self.compress(raw) }.value
                } else {
                    compressed = nil
                }
            } catch {
                compressed = nil
            }
            isLoadingPhoto = false
            if let compressed {
                photoData = compressed
            } else {
                errorMessage = String(localized: "这张照片读取失败，换一张试试")
            }
        }
    }

    private func save() {
        isSaving = true
        do {
            try AnniversaryRingStore.shared.upsertRing(
                anniversaryId: anniversaryId,
                cycleIndex: Int16(cycle),
                text: text,
                photoData: photoData)
            HapticManager.success()
            onSaved()
            dismiss()
        } catch {
            isSaving = false
            errorMessage = String(localized: "保存失败，请再试一次")
        }
    }

    /// 长边压到 1600、JPEG 0.8；用 ImageIO 缩略解码，避免整张大图进内存
    nonisolated private static func compress(_ data: Data) -> Data? {
        #if canImport(UIKit)
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.8)
        #else
        return nil
        #endif
    }
}
