//
//  TaskDetailAttachmentSection.swift
//  Holo
//
//  任务详情附件区（纸感无卡重构）：
//  - 空态彻底去掉占半屏的大正方形虚线框，收敛为 44pt 极简一行（「附件」|「添加附件」）。
//  - 有附件时横向展示 68×68 紧凑缩略图 + 右端轻虚线「+」按钮。
//

import SwiftUI
#if canImport(UIKit)
#else
import AppKit
#endif
import CoreData
import AVFoundation
import OSLog

struct TaskDetailAttachmentSection: View {

    @ObservedObject var repository: TodoRepository
    let existingTask: TodoTask?
    @Binding var pendingImages: [UIImage]
    @Binding var showAttachmentGallery: Bool
    @Binding var galleryStartIndex: Int
    @Binding var showAttachmentCamera: Bool
    @Binding var showAttachmentPhotoPicker: Bool
    @Binding var attachmentsRevision: Int

    @State private var showAttachmentSourceChoice = false
    @State private var showCameraPermissionAlert = false

    private static let logger = Logger(subsystem: "com.holo.app", category: "TaskDetailView")

    private var totalCount: Int {
        let _ = attachmentsRevision
        return existingTask != nil ? (existingTask?.sortedAttachments.count ?? 0) : pendingImages.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if totalCount == 0 {
                Button(action: triggerAdd) {
                    HStack {
                        Text(String(localized: "附件"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer()
                        Text(String(localized: "添加附件"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 6) {
                    Text(String(localized: "附件"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text("\(totalCount)")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                }
                .padding(.top, 12)
                .padding(.bottom, 8)

                if let task = existingTask {
                    existingStrip(task)
                        .padding(.bottom, 12)
                } else {
                    pendingStrip
                        .padding(.bottom, 12)
                }
            }

            HoloHairlineDivider()
        }
        .holoBottomActionSheet(
            isPresented: $showAttachmentSourceChoice,
            title: String(localized: "添加附件"),
            presentation: .sheet
        ) {
            [
                HoloBottomAction(String(localized: "拍照")) {
                    requestCameraAccess()
                },
                HoloBottomAction(String(localized: "从相册选择")) {
                    Task { @MainActor in
                        await PhotoLibraryImageLoader.requestLibraryAccessIfNeeded()
                        showAttachmentPhotoPicker = true
                    }
                }
            ]
        }
        .alert("无法访问", isPresented: $showCameraPermissionAlert) {
            Button("取消", role: .cancel) {}
            Button("去设置") {
                #if canImport(UIKit)
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
                #else
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                    NSWorkspace.shared.open(url)
                }
                #endif
            }
        } message: {
            Text(String(localized: "请在系统设置中允许 Holo 访问相机"))
        }
    }

    @ViewBuilder
    private func existingStrip(_ task: TodoTask) -> some View {
        let _ = attachmentsRevision
        let attachments = task.sortedAttachments

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(attachments.enumerated()), id: \.element.id) { index, attachment in
                    ZStack(alignment: .topTrailing) {
                        AttachmentThumbnailView(
                            fileName: attachment.thumbnailFileName,
                            taskId: task.id,
                            thumbnailData: attachment.thumbnailData
                        )
                        .frame(width: 68, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .onTapGesture {
                            galleryStartIndex = index
                            showAttachmentGallery = true
                        }

                        Button {
                            do {
                                try repository.deleteAttachment(with: attachment.objectID)
                                attachmentsRevision += 1
                            } catch {
                                Self.logger.error("删除附件失败：\(error.localizedDescription)")
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.black.opacity(0.65)))
                        }
                        .buttonStyle(.plain)
                        .padding(3)
                    }
                }

                if attachments.count < 9 {
                    addMiniSquare
                }
            }
        }
    }

    private var pendingStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(pendingImages.enumerated()), id: \.offset) { index, image in
                    ZStack(alignment: .topTrailing) {
                        #if canImport(UIKit)
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        #else
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        #endif

                        Button {
                            pendingImages.remove(at: index)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.black.opacity(0.65)))
                        }
                        .buttonStyle(.plain)
                        .padding(3)
                    }
                }

                if pendingImages.count < 9 {
                    addMiniSquare
                }
            }
        }
    }

    private var addMiniSquare: some View {
        Button(action: triggerAdd) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(Color.holoToolBorder)
                .frame(width: 68, height: 68)
                .overlay(
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                )
        }
        .buttonStyle(.plain)
    }

    private func triggerAdd() {
        #if os(macOS)
        showAttachmentPhotoPicker = true
        #else
        showAttachmentSourceChoice = true
        #endif
    }

    private func requestCameraAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showAttachmentCamera = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        showAttachmentCamera = true
                    }
                }
            }
        default:
            showCameraPermissionAlert = true
        }
    }
}
