//
//  UserProfileEditorView.swift
//  Holo
//
//  用户头像与昵称的统一编辑入口。
//

import AVFoundation
import PhotosUI
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct UserProfileEditorView: View {

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var avatarRepository = UserAvatarRepository.shared
    @AppStorage(UserDisplayNameSettings.displayNameKey)
    private var displayName = UserDisplayNameSettings.fallbackDisplayName

    /// true = 在外层导航栈内被推入（弹层里「进入页面」，不再叠第二个抽屉）；
    /// false = 自带 NavigationStack 的弹层
    var isPushed = false
    var showsBackButton = true

    @State private var nicknameDraft = ""
    @State private var didInitializeNickname = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showCamera = false
    @State private var showImageSourceMenu = false
    @State private var showRemoveConfirmation = false
    @State private var preparedCropData: Data?
    @State private var showCropEditor = false
    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var showDiscardNicknameAlert = false
    @FocusState private var isNicknameFocused: Bool

    private var savedNickname: String {
        UserDisplayNameSettings.isDisplayNameSet(displayName) ? displayName : ""
    }

    private var normalizedNicknameDraft: String? {
        UserDisplayNameSettings.normalizedDisplayName(nicknameDraft)
    }

    private var hasUnsavedNickname: Bool {
        let current = nicknameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return didInitializeNickname && current != savedNickname
    }

    private var canSaveNickname: Bool {
        guard let normalized = normalizedNicknameDraft else { return false }
        return normalized != savedNickname
    }

    private func requestClose() {
        guard !isProcessing else { return }
        if hasUnsavedNickname {
            showDiscardNicknameAlert = true
        } else {
            dismiss()
        }
    }

    var body: some View {
        // 推入模式复用外层导航栈；弹层模式自带 NavigationStack
        Group {
            if isPushed {
                editorContent
            } else {
                NavigationStack { editorContent }
            }
        }
        .onAppear {
            guard !didInitializeNickname else { return }
            nicknameDraft = UserDisplayNameSettings.isDisplayNameSet(displayName) ? displayName : ""
            didInitializeNickname = true
        }
        .holoBottomActionSheet(
            isPresented: $showImageSourceMenu,
            title: String(localized: "更换头像"),
            message: avatarSheetMessage
        ) {
            var list: [HoloBottomAction] = [
                HoloBottomAction(String(localized: "从相册选择")) { showPhotoPicker = true }
            ]
            #if canImport(UIKit)
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                list.append(HoloBottomAction(String(localized: "拍照")) { requestCamera() })
            }
            #endif
            if avatarRepository.hasCustomAvatar {
                list.append(HoloBottomAction(String(localized: "移除当前头像"), role: .destructive) {
                    showRemoveConfirmation = true
                })
            }
            return list
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $selectedPhotoItem,
            matching: .images
        )
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            Task { await loadSelectedPhoto(item) }
        }
        .sheet(isPresented: $showCamera) {
            CameraView(
                onCapture: { data in
                    showCamera = false
                    Task { await prepareImage(data) }
                },
                onDismiss: { showCamera = false }
            )
            .ignoresSafeArea()
        }
        #if canImport(UIKit)
        .fullScreenCover(isPresented: $showCropEditor) {
            if let preparedCropData {
                UserAvatarCropView(
                    preparedData: preparedCropData,
                    isProcessing: isProcessing,
                    onCancel: {
                        showCropEditor = false
                        self.preparedCropData = nil
                    },
                    onConfirm: { selection in
                        Task { await saveCroppedAvatar(selection) }
                    }
                )
            }
        }
        #else
        // macOS 直接按居中方形头像保存，不弹出不可用的裁剪提示页
        #endif
        .holoBottomConfirm(
            isPresented: $showRemoveConfirmation,
            title: String(localized: "移除头像？"),
            message: String(localized: "移除会同步到你的其他设备，之后仍可重新上传。"),
            confirmTitle: String(localized: "移除"),
            presentation: .sheet
        ) {
            removeAvatar()
        }
        .alert("无法完成", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "请稍后重试")
        }
        .overlay {
            if isProcessing {
                ZStack {
                    Color.black.opacity(0.16).ignoresSafeArea()
                    ProgressView("正在处理头像…")
                        .padding(.horizontal, HoloSpacing.xl)
                        .padding(.vertical, HoloSpacing.lg)
                        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: HoloRadius.lg))
                        .overlay(
                            RoundedRectangle(cornerRadius: HoloRadius.lg)
                                .stroke(Color.holoToolBorder, lineWidth: 0.5)
                        )
                }
            }
        }
        .interactiveDismissDisabled(isProcessing || hasUnsavedNickname)
        .modifier(ConditionalSheetDismissGuard(enabled: !isPushed, onAttempt: requestClose))
        .unsavedChangesAlert(isPresented: $showDiscardNicknameAlert, onConfirmDismiss: { dismiss() })
    }

    private var editorContent: some View {
        VStack(spacing: 0) {
            if isPushed {
                HoloPageHeader(
                    title: String(localized: "个人资料"),
                    style: .compact,
                    onBack: showsBackButton ? { requestClose() } : nil,
                    topInset: 8
                )
            }

            ScrollView(showsIndicators: false) {
                VStack(spacing: HoloSpacing.xl) {
                    avatarEditor
                    nicknameEditor
                    privacyNote
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, HoloSpacing.xl)
                .holoContentColumn(paintsBackground: false)
            }
            .clipped()
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle("个人资料")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isPushed ? .hidden : .visible, for: .navigationBar)
        #endif
        .toolbar { editorToolbar }
        .swipeBackToDismiss(isEnabled: isPushed && showsBackButton, ignoreNavigationStack: true) { requestClose() }
    }

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        if !isPushed {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { requestClose() }
            }
        }
    }

    private var avatarEditor: some View {
        VStack(spacing: HoloSpacing.md) {
            Button {
                showImageSourceMenu = true
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    UserAvatarView(size: 112)

                    Image(systemName: "camera.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.holoToolBackground)
                        .frame(width: 34, height: 34)
                        .background(Color.holoInkDeep, in: Circle())
                        .overlay(Circle().stroke(Color.holoToolBackground, lineWidth: 3))
                }
            }
            .buttonStyle(.plain)
            .disabled(isProcessing)
            .accessibilityLabel(avatarRepository.hasCustomAvatar ? "更换头像" : "上传头像")

            #if os(macOS)
            Text(avatarRepository.hasCustomAvatar ? "点击更换头像" : "添加一张头像")
                .font(.system(size: 13))
                .foregroundStyle(Color.holoInkSoft)
            #else
            Text(avatarRepository.hasCustomAvatar ? "轻点更换头像" : "添加一张头像")
                .font(.system(size: 13))
                .foregroundStyle(Color.holoInkSoft)
            #endif
        }
    }

    private var nicknameEditor: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloSectionLabel(text: "昵称")

            HStack(spacing: HoloSpacing.sm) {
                TextField("怎么称呼你", text: $nicknameDraft)
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(Color.holoInkDeep)
                    .focused($isNicknameFocused)
                    #if canImport(UIKit)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    #endif
                    .onSubmit(saveNickname)

                Button("保存", action: saveNickname)
                    .buttonStyle(.holoTextLink)
                    .disabled(!canSaveNickname)
            }
            .frame(minHeight: HoloPaperMetrics.propertyRowHeight)
            .overlay(alignment: .top) {
                Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
            }

            HoloFootnote(text: "昵称和头像会随你的私人 iCloud 同步。")
                .padding(.top, 10)
        }
    }

    private var privacyNote: some View {
        HoloFootnote(text: "Holo 只保存裁剪后的头像，不保存原图，也不会把头像发送给 AI 或 Holo 后端。")
            .padding(.top, 4)
    }

    private func saveNickname() {
        guard canSaveNickname, let normalized = normalizedNicknameDraft else { return }
        UserPreferenceRepository.shared.setDisplayName(normalized)
        nicknameDraft = normalized
        isNicknameFocused = false
        HapticManager.success()
        HoloToastCenter.shared.show(String(localized: "昵称已保存"), type: .success)
    }

    private func loadSelectedPhoto(_ item: PhotosPickerItem) async {
        selectedPhotoItem = nil
        isProcessing = true
        let outcome = await PhotoLibraryImageLoader.loadImageData(from: item)
        switch outcome {
        case .data(let data):
            await prepareImage(data, managesLoadingState: false)
        case .permissionRequired:
            errorMessage = "需要允许 Holo 读取相册，才能下载并使用这张照片。"
        case .limitedAccess:
            errorMessage = "这张照片不在 Holo 可访问的范围内，请在系统设置中允许访问或换一张照片。"
        case .cloudDownloadFailed:
            errorMessage = "无法从 iCloud 下载原图，请检查网络后重试。"
        case .unavailable:
            errorMessage = "无法读取这张照片，请换一张试试。"
        }
        isProcessing = false
    }

    private var avatarSheetMessage: String {
        #if canImport(UIKit)
        String(localized: "照片会先让你调整圆形裁剪范围，再保存到 Holo。")
        #else
        String(localized: "选择一张图片后，会自动居中裁切为圆形头像。")
        #endif
    }

    private func prepareImage(_ data: Data, managesLoadingState: Bool = true) async {
        if managesLoadingState { isProcessing = true }
        defer { if managesLoadingState { isProcessing = false } }
        do {
            let prepared = try await UserAvatarImageProcessor.prepareForCropping(data)
            #if canImport(UIKit)
            preparedCropData = prepared
            showCropEditor = true
            #else
            let imageSize = UIImage(data: prepared)?.size ?? CGSize(width: 1, height: 1)
            let selection = UserAvatarCropGeometry.selection(
                imageSize: imageSize,
                viewportSide: 320,
                zoom: 1,
                offset: .zero
            )
            let rendered = try await UserAvatarImageProcessor.renderAvatar(
                preparedData: prepared,
                selection: selection
            )
            try avatarRepository.saveAvatarData(rendered)
            HoloToastCenter.shared.show(String(localized: "头像已更新"), type: .success)
            #endif
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveCroppedAvatar(_ selection: UserAvatarCropSelection) async {
        guard let preparedCropData else { return }
        isProcessing = true
        defer { isProcessing = false }
        do {
            let data = try await UserAvatarImageProcessor.renderAvatar(
                preparedData: preparedCropData,
                selection: selection
            )
            try avatarRepository.saveAvatarData(data)
            showCropEditor = false
            self.preparedCropData = nil
            HapticManager.success()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeAvatar() {
        do {
            try avatarRepository.removeAvatar()
            HapticManager.light()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func requestCamera() {
        #if canImport(UIKit)
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            errorMessage = "当前设备没有可用的相机。"
            return
        }
        #else
        // macOS：Mac 相机拍照头像走后续阶段（Phase A 直接提示）
        errorMessage = "Mac 版暂不支持拍照头像，请从图片文件选择。"
        return
        #endif

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            Task {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                if granted {
                    showCamera = true
                } else {
                    errorMessage = "需要允许 Holo 使用相机，才能拍摄头像。"
                }
            }
        default:
            errorMessage = "相机权限未开启，请在系统设置中允许 Holo 使用相机。"
        }
    }
}
