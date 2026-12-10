//
//  ChatInputView.swift
//  Holo
//
//  对话输入栏「一体舱」（2026-11-01 东林拍板方案 A，原型即契约）
//  承接条 / 输入框 / 工具行（图片·语音·发送）收进同一个浮起容器，
//  多行时工具行始终锚在舱底；发送键空态置灰��有字亮橙、生成中变停止键。
//  图片入口：截图识别记账（docs/plans/2026-09-09-screenshot-receipt-billing-plan.md §4）
//  2026-11-07 放大定稿：可见行数 5→6、按钮热区 44、上下留白对称
//  （docs/_common/plans/2026-11-07-聊天输入舱放大重设计/01-设计方案.md）
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ChatInputView: View {

    @ObservedObject var viewModel: ChatViewModel
    /// 点击输入框代表回到当前对话；由父视图在键盘出现前立即回到最新消息。
    let onInputActivated: () -> Void
    let onVoiceInputTap: () -> Void
    /// 选图完成（已加载原始数据）；附言取发送时的输入框文字
    var onImagePicked: ((Data) -> Void)?
    /// 选图失败（权限/加载），message 为可直接展示的用户文案
    var onImagePickFailed: ((String) -> Void)?

    /// 当前窗口宽度（v2 断点：宽屏输入条收窄居中）
    @Environment(\.holoContentWidth) private var inputWindowWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showImageSourceDialog = false
    @State private var showPhotoPicker = false
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var pendingCameraData: Data?
    @State private var isLoadingPick = false
    @FocusState private var isInputFocused: Bool
    /// 外部入口跳转进入的聚焦信号（看板「对 Holo 说」/第一步行动卡）：
    /// >0 表示需要落焦，消费后立即归零——AI 页每次切换都会重建，
    /// 若用 onChange 检测「变化」，重建视图拿到的已是最新值，永远不触发
    @Binding var inputFocusTrigger: Int

    init(
        viewModel: ChatViewModel,
        onInputActivated: @escaping () -> Void = {},
        onVoiceInputTap: @escaping () -> Void = {},
        onImagePicked: ((Data) -> Void)? = nil,
        onImagePickFailed: ((String) -> Void)? = nil,
        inputFocusTrigger: Binding<Int> = .constant(0)
    ) {
        self.viewModel = viewModel
        self.onInputActivated = onInputActivated
        self.onVoiceInputTap = onVoiceInputTap
        self.onImagePicked = onImagePicked
        self.onImagePickFailed = onImagePickFailed
        self._inputFocusTrigger = inputFocusTrigger
    }

    /// 承接/追问草稿条：从输入框顶部轻落；减少动态效果时只淡入
    private var draftBannerTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
    }

    /// 发送键与停止键原位互换：轻缩放 + 淡入淡出
    private var sendStopSwapTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 承接条：收进舱体顶部，与输入框同容器，下方细分隔线
            if let draft = viewModel.continuationDraft {
                HStack(spacing: 9) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.holoPrimary)
                        .frame(width: 26, height: 26)
                        .background(Color.holoPrimary.opacity(0.10))
                        .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text("继续追问这份分析")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.holoPrimary)
                        Text(draft.rootUserQuestion)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        viewModel.clearContinuationDraft()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.holoToolTextSecondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "取消承接上一份分析"))
                }
                .padding(.top, 7)
                .padding(.bottom, 8)
                .padding(.trailing, 2)
                .transition(draftBannerTransition)

                Rectangle()
                    .fill(Color.holoToolBorder.opacity(0.6))
                    .frame(height: 0.5)
                    .padding(.trailing, 2)
                    .padding(.bottom, 2)
            } else if let insightDraft = viewModel.insightFollowUpDraft {
                HStack(spacing: 9) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.holoPurple)
                        .frame(width: 26, height: 26)
                        .background(Color.holoPurple.opacity(0.12))
                        .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "追问这条发现 · \(insightDraft.periodRange)"))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.holoPurple)
                        Text(insightDraft.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.holoTextPrimary)
                            .lineLimit(1)
                        if !insightDraft.previewBody.isEmpty {
                            Text(insightDraft.previewBody)
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundColor(.holoToolTextSecondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        viewModel.clearInsightFollowUpDraft()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.holoToolTextSecondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "取消追问这条发现"))
                }
                .padding(.top, 7)
                .padding(.bottom, 8)
                .padding(.trailing, 2)
                .transition(draftBannerTransition)

                Rectangle()
                    .fill(Color.holoToolBorder.opacity(0.6))
                    .frame(height: 0.5)
                    .padding(.trailing, 2)
                    .padding(.bottom, 2)
            }

            #if canImport(UIKit)
            TextField(String(localized: "告诉 Holo 发生了什么…"), text: $viewModel.inputText, axis: .vertical)
                .focused($isInputFocused)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .holoText(.body)
                .tint(Color.holoPrimary)
                .padding(.top, 10)
                .padding(.bottom, 10)
                .padding(.trailing, 6)
                .simultaneousGesture(
                    TapGesture().onEnded {
                        onInputActivated()
                    }
                )
            #else
            // macOS：纯回车发送（IME 组字态不拦截），Shift+回车换行；同时保留 ⌘+回车 快捷发送
            // 以隐藏 Text 作为布局底座（1...6 行），TextEditor 放进 overlay 严格锁在底座边界内，
            // 防止 macOS TextEditor 贪婪撑满剩余半屏高度。
            let sizingText: String = {
                if viewModel.inputText.isEmpty { return " " }
                return viewModel.inputText.hasSuffix("\n") ? viewModel.inputText + " " : viewModel.inputText
            }()
            Text(sizingText)
                .holoText(.body)
                .lineLimit(1...6)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .padding(.trailing, 6)
                .opacity(0)
                .accessibilityHidden(true)
                .overlay(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        if viewModel.inputText.isEmpty {
                            Text(String(localized: "告诉 Holo 发生了什么…（↩ 发送 · ⇧↩ 换行）"))
                                .holoText(.body)
                                .foregroundColor(.holoToolTextSecondary.opacity(0.65))
                                .padding(.top, 10)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }

                        TextEditor(text: $viewModel.inputText)
                            .focused($isInputFocused)
                            .holoText(.body)
                            .scrollContentBackground(.hidden)
                            .padding(.top, 6)
                            .padding(.bottom, 6)
                            .padding(.trailing, 6)
                            .macReturnToSubmit(
                                isFocused: isInputFocused,
                                canSubmit: { canSend && !viewModel.isStreaming },
                                onSubmit: { Task { await viewModel.sendMessage() } }
                            )
                            .simultaneousGesture(
                                TapGesture().onEnded {
                                    onInputActivated()
                                }
                            )
                    }
                }
            #endif

            // 工具行：左图片/语音，右发送（生成中切停止键），始终锚在舱底
            HStack(spacing: 4) {
                // Mac 版无截图记账能力，隐藏图片识别入口
                #if !os(macOS)
                // 截图识别入口：拍照或选相册图（小票/支付截图）
                Button {
                    showImageSourceDialog = true
                } label: {
                    if isLoadingPick {
                        ProgressView()
                            .frame(width: 44, height: 44)
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(imageButtonColor)
                            .frame(width: 44, height: 44)
                    }
                }
                .disabled(viewModel.isStreaming || isLoadingPick)
                .accessibilityLabel(String(localized: "图片识别记账"))
                #endif

                Button {
                    onVoiceInputTap()
                } label: {
                    Image(systemName: "mic")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(voiceButtonColor)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isStreaming)
                .accessibilityLabel(String(localized: "语音输入"))

                Spacer(minLength: 0)

                // 发送/停止按钮：普通流式进行中只显停止；若后台有等待/恢复中的 Agent 分析
                // 且输入框已解锁，保留停止入口的同时允许继续发新消息（不因 30 分钟后台任务锁死发送键）。
                if viewModel.isStreaming || viewModel.hasActiveStreamingMessage {
                    Button {
                        viewModel.cancelStreaming()
                    } label: {
                        Image(systemName: "square.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.holoToolAction)
                            .frame(width: 40, height: 40)
                            .background(Color.holoPrimary.opacity(0.09))
                            .clipShape(Circle())
                            .overlay {
                                Circle().strokeBorder(Color.holoToolAction.opacity(0.28), lineWidth: 1)
                            }
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(".", modifiers: .command)
                    .accessibilityLabel(String(localized: "停止生成"))
                    .transition(sendStopSwapTransition)
                }
                if !viewModel.isStreaming && (!viewModel.hasActiveStreamingMessage || canSend) {
                    Button {
                        Task { await viewModel.sendMessage() }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(canSend ? .holoToolOnAction : .holoToolTextSecondary.opacity(0.4))
                            .frame(width: 40, height: 40)
                            .background(canSend ? Color.holoPrimary : Color.holoToolInset)
                            .clipShape(Circle())
                            .shadow(color: canSend ? Color.holoPrimary.opacity(0.38) : .clear, radius: 7, y: 3)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .animation(HoloAnimation.quick, value: canSend)
                    // 外接键盘 Cmd+回车发送。纯回车保留换行（TextField 竖轴默认行为），
                    // 不改 iPhone 软件键盘体验；停止键同样给 Cmd+.（系统标准取消）
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel(String(localized: "发送消息"))
                    .transition(sendStopSwapTransition)
                }
            }
            // 发送⇄停止互换、图片按钮加载态：只在这几个状态翻转时淡入淡出，不随输入逐字触发
            .animation(HoloAnimation.quick, value: viewModel.isStreaming)
            .animation(HoloAnimation.quick, value: viewModel.hasActiveStreamingMessage)
            .animation(HoloAnimation.quick, value: isLoadingPick)
        }
        .padding(.top, 6)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.bottom, 10)
        .contentShape(Rectangle())
        .onTapGesture {
            // 舱体空白处（如输入框右侧留白）也能唤起输入，避免点击死区
            onInputActivated()
            isInputFocused = true
        }
        .holoSurface(.floating)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        #if os(macOS)
        // Mac：输入舱不贴窗口底边，留出呼吸空间
        .padding(.bottom, 10)
        #endif
        .background(Color.holoToolBackground)
        // v2：宽屏输入条收窄居中（修复「一条宽带横在大屏中央」的观感）
        .frame(maxWidth: HoloAdaptiveLayout.isExpandedWidth(inputWindowWidth) ? 720 : .infinity)
        .frame(maxWidth: .infinity)
        .animation(HoloAnimation.standard, value: viewModel.continuationDraft != nil)
        .animation(HoloAnimation.standard, value: viewModel.insightFollowUpDraft != nil)
        #if !os(macOS)
        .holoBottomActionSheet(
            isPresented: $showImageSourceDialog,
            title: String(localized: "识别图片记账"),
            presentation: .sheet
        ) {
            var list: [HoloBottomAction] = []
            #if canImport(UIKit)
            list.append(HoloBottomAction(String(localized: "拍照")) {
                showCamera = true
            })
            #else
            list.append(HoloBottomAction(String(localized: "从本地文件选择")) {
                showCamera = true
            })
            #endif
            list.append(HoloBottomAction(String(localized: "从相册选择")) {
                showPhotoPicker = true
            })
            return list
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $pickedItems,
            maxSelectionCount: 1,
            matching: .images,
            photoLibrary: .shared()
        )
        #if canImport(UIKit)
        .fullScreenCover(
            isPresented: $showCamera,
            onDismiss: {
                // 捕获数据在 dismiss 后处理（任务/想法附件同范式，规避 sheet 竞态）
                guard let data = pendingCameraData else { return }
                pendingCameraData = nil
                onImagePicked?(data)
            }
        ) {
            CameraView(
                onCapture: { data in
                    pendingCameraData = data
                    showCamera = false
                },
                onDismiss: { showCamera = false }
            )
            .ignoresSafeArea()
        }
        #else
        .fileImporter(
            isPresented: $showCamera,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let secured = url.startAccessingSecurityScopedResource()
            defer { if secured { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            onImagePicked?(data)
        }
        #endif
        .onChange(of: pickedItems) { _, newItems in
            guard let newItem = newItems.last else { return }
            pickedItems = []
            loadAndForward(item: newItem)
        }
        #endif
        .onAppear { consumeInputFocusSignal() }
        .onChange(of: inputFocusTrigger) { _, _ in consumeInputFocusSignal() }
    }

    /// 消费外部聚焦信号：立即归零（防视图重建后误触发），等转场收尾再落焦
    private func consumeInputFocusSignal() {
        guard inputFocusTrigger > 0 else { return }
        inputFocusTrigger = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            isInputFocused = true
        }
    }

    // 相册入口按钮：PhotosPicker 本体（样式与图片按钮一致，叠在 dialog 场景之外直接可点）
    // 说明：confirmationDialog 的「从相册选择」无法命令式拉起 PHPicker，
    // 因此相册走这个独立按钮；dialog 只保留拍照入口与说明。
    private var imageButtonColor: Color {
        (viewModel.isStreaming || isLoadingPick) ? .holoToolTextSecondary.opacity(0.3) : .holoToolTextSecondary
    }

    private var voiceButtonColor: Color {
        viewModel.isStreaming ? .holoToolTextSecondary.opacity(0.3) : .holoToolTextSecondary
    }

    /// 有非空白文字才允许发送；驱动发送键「置灰 ↔ 亮橙」两态
    private var canSend: Bool {
        !viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func loadAndForward(item: PhotosPickerItem) {
        isLoadingPick = true
        Task {
            let outcome = await PhotoLibraryImageLoader.loadImageData(from: item)
            await MainActor.run {
                isLoadingPick = false
                switch outcome {
                case .data(let data):
                    onImagePicked?(data)
                case .permissionRequired:
                    onImagePickFailed?(
                        String(localized: "需要相册权限才能选图识别。请在系统设置 > Holo > 照片中允许访问。")
                    )
                case .limitedAccess:
                    onImagePickFailed?(
                        String(localized: "相册权限是「仅限选中的照片」，这张图片不在允许范围内。可在系统设置 > Holo > 照片中改为「所有照片」。")
                    )
                case .cloudDownloadFailed:
                    onImagePickFailed?(
                        String(localized: "图片原图存放在 iCloud，但下载失败。请检查网络后重试，或连上 Wi-Fi 再试。")
                    )
                case .unavailable:
                    onImagePickFailed?(
                        String(localized: "这张图暂时加载不了（可能在 iCloud 里取不到），换一张试试。")
                    )
                }
            }
        }
    }
}
