//
//  TaskImagePicker.swift
//  Holo
//
//  图片选择器 — confirmationDialog 选择来源，独立呈现拍照/相册
//

import SwiftUI
#if canImport(UIKit)
#else
import AppKit
#endif
import PhotosUI
import AVFoundation

struct TaskImagePicker: View {
    let remainingSlots: Int
    let onSelectImages: ([UIImage]) -> Void

    @State private var showSourceChoice = false
    @State private var showCamera = false
    @State private var showPhotoPicker = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var showPermissionAlert = false
    @State private var permissionMessage = ""

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .holoBottomActionSheet(
                isPresented: $showSourceChoice,
                title: String(localized: "添加附件"),
                presentation: .sheet
            ) {
                var actions: [HoloBottomAction] = []
                #if canImport(UIKit)
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    actions.append(HoloBottomAction(String(localized: "拍照")) {
                        requestCameraAccess()
                    })
                }
                #endif
                actions.append(HoloBottomAction(String(localized: "从相册选择")) {
                    Task { @MainActor in
                        // 相册读取权限前置申请：iCloud 原图自动下载的前提；被拒不阻断选图
                        await PhotoLibraryImageLoader.requestLibraryAccessIfNeeded()
                        showPhotoPicker = true
                    }
                })
                return actions
            }
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $selectedPhotos,
                maxSelectionCount: remainingSlots,
                matching: .images,
                photoLibrary: .shared()
            )
            .onChange(of: selectedPhotos) { _, newItems in
                loadSelectedPhotos(newItems)
            }
            #if canImport(UIKit)
            .fullScreenCover(isPresented: $showCamera) {
                CameraView(onCapture: { imageData in
                    if let image = UIImage(data: imageData) {
                        onSelectImages([image])
                    }
                    showCamera = false
                }, onDismiss: {
                    showCamera = false
                })
            }
            #else
                        .sheet(isPresented: $showCamera) {
                CameraView(onCapture: { imageData in
                    if let image = UIImage(data: imageData) {
                        onSelectImages([image])
                    }
                    showCamera = false
                }, onDismiss: {
                    showCamera = false
                })
            }
            #endif
            .alert("无法访问", isPresented: $showPermissionAlert) {
                Button("取消", role: .cancel) {}
                Button("去设置") {
                    #if canImport(UIKit)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                    #else
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                        NSWorkspace.shared.open(url)
                    }
                    #endif
                }
            } message: {
                Text(permissionMessage)
            }
    }

    /// 外部调用，弹出来源选择（无可用相机或 macOS 直接拉起图片选择器）
    func present() {
        #if canImport(UIKit)
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            showSourceChoice = true
        } else {
            Task { @MainActor in
                await PhotoLibraryImageLoader.requestLibraryAccessIfNeeded()
                showPhotoPicker = true
            }
        }
        #else
        showPhotoPicker = true
        #endif
    }

    // MARK: - 相机权限

    private func requestCameraAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        showCamera = true
                    }
                }
            }
        default:
            permissionMessage = String(localized: "请在系统设置中允许 Holo 访问相机")
            showPermissionAlert = true
        }
    }

    // MARK: - 加载选中图片

    private func loadSelectedPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }

        Task {
            var images: [UIImage] = []
            var failedCount = 0
            var permissionRequired = false
            var limitedAccess = false
            var cloudFailed = false
            for item in items {
                let outcome = await PhotoLibraryImageLoader.loadImageData(from: item)
                if case .data(let data) = outcome, let image = UIImage(data: data) {
                    images.append(image)
                } else {
                    failedCount += 1
                    if case .permissionRequired = outcome { permissionRequired = true }
                    if case .limitedAccess = outcome { limitedAccess = true }
                    if case .cloudDownloadFailed = outcome { cloudFailed = true }
                }
            }
            selectedPhotos = []
            if !images.isEmpty {
                onSelectImages(images)
            }
            PhotoLibraryImageLoader.announceLoadFailure(failedCount: failedCount, totalCount: items.count, permissionRequired: permissionRequired, limitedAccess: limitedAccess, cloudFailed: cloudFailed)
        }
    }
}

// MARK: - Camera View (UIImagePickerController Wrapper)

#if canImport(UIKit)
struct CameraView: UIViewControllerRepresentable {
    let onCapture: (Data) -> Void
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture, onDismiss: onDismiss)
    }

    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onCapture: (Data) -> Void
        let onDismiss: () -> Void

        init(onCapture: @escaping (Data) -> Void, onDismiss: @escaping () -> Void) {
            self.onCapture = onCapture
            self.onDismiss = onDismiss
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 0.85) {
                onCapture(data)
            } else {
                onDismiss()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onDismiss()
        }
    }
}

#else
/// macOS：UIImagePickerController 相机 iOS 专属；占位说明并立即回调退出
struct CameraView: View {
    var onCapture: (Data) -> Void = { _ in }
    var onDismiss: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera")
                .font(.largeTitle)
            Text("Mac 版暂不支持拍照，请从图片文件选择")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { onDismiss() }
    }
}
#endif
