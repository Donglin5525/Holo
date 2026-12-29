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
    /// 隔离订阅输入草稿容器：逐字打字仅重绘 ChatInputView 自身
    @ObservedObject private var composerStore: ChatComposerStore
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
    @Environment(\.scenePhase) private var scenePhase

    @State private var showImageSourceDialog = false
    @State private var showPhotoPicker = false
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var pendingCameraData: Data?
    @State private var isLoadingPick = false
    @StateObject private var holdVoice = HoldToSpeakController()
    @State private var isHoldGestureEngaged = false
    @State private var mentionCandidates: [ChatMentionCandidate] = []
    @State private var isMentionMenuDismissed = false
    @State private var hasClipboardImageHint = false
    @State private var lastHandledPasteboardChangeCount: Int = -1
    @State private var showFullscreenEditor = false
    @FocusState private var isInputFocused: Bool
    /// 外部入口跳转进入的聚焦信号（看板「对 Holo 说」/第一步行动卡）：
    /// >0 表示需要落焦，消费后立即归零——AI 页每次切换都会重建，
    /// 若用 onChange 检测「变化」，重建视图拿到的已是最新值，永远不触发
    @Binding var inputFocusTrigger: Int
    @Binding var imagePickerTrigger: Int

    init(
        viewModel: ChatViewModel,
        onInputActivated: @escaping () -> Void = {},
        onVoiceInputTap: @escaping () -> Void = {},
        onImagePicked: ((Data) -> Void)? = nil,
        onImagePickFailed: ((String) -> Void)? = nil,
        inputFocusTrigger: Binding<Int> = .constant(0),
        imagePickerTrigger: Binding<Int> = .constant(0)
    ) {
        self.viewModel = viewModel
        self.composerStore = viewModel.composerStore
        self.onInputActivated = onInputActivated
        self.onVoiceInputTap = onVoiceInputTap
        self.onImagePicked = onImagePicked
        self.onImagePickFailed = onImagePickFailed
        self._inputFocusTrigger = inputFocusTrigger
        self._imagePickerTrigger = imagePickerTrigger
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
        VStack(alignment: .leading, spacing: 8) {
            // 舱外上方轻附属区：仅 @ 选单或剪贴板有图轻提示（互斥，绝不与上方能力条叠层）
            if isMentionPopoverVisible {
                ChatMentionPopoverList(
                    candidates: mentionCandidates,
                    onSelect: { item in
                        viewModel.selectMentionCandidate(item)
                        mentionCandidates = []
                    },
                    onDismiss: {
                        isMentionMenuDismissed = true
                    }
                )
                .transition(draftBannerTransition)
            } else if hasClipboardImageHint,
                      !holdVoice.isActive,
                      composerStore.pendingAttachments.count < 3 {
                ChatClipboardImageHintBar(
                    onPaste: {
                        HapticManager.light()
                        pasteClipboardImageIfAvailable()
                    },
                    onDismiss: {
                        hasClipboardImageHint = false
                    }
                )
                .transition(draftBannerTransition)
            }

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

            // 排队待发送胶囊（P0-2：生成中不锁死，按序接棒或立即插话）
            if let queued = viewModel.nextQueuedMessage {
                ChatInputQueueBanner(
                    queuedText: queued,
                    queueCount: viewModel.totalQueuedCount,
                    onInterruptNow: {
                        HapticManager.light()
                        Task { await viewModel.interruptAndSendQueuedMessage() }
                    },
                    onRemove: {
                        HapticManager.light()
                        viewModel.removeQueuedMessage(at: 0)
                    }
                )
                .transition(draftBannerTransition)
            }

            // 重新编辑提示条（P0-3：长按用户气泡重新编辑并重发）
            if composerStore.editingMessageId != nil {
                ChatInputEditingBanner {
                    viewModel.cancelEditingUserMessage()
                }
                .transition(draftBannerTransition)
            }

            // 舱内顶部：@ 生活对象锚点 + 48×48 图片缩略图预览区（P1-4 / P1-5）
            if (!composerStore.selectedMentions.isEmpty || !composerStore.pendingAttachments.isEmpty),
               !holdVoice.isActive {
                ChatInputP1AttachmentBar(
                    mentions: composerStore.selectedMentions,
                    attachments: composerStore.pendingAttachments,
                    onRemoveMention: { item in
                        viewModel.removeMentionCandidate(item)
                    },
                    onRemoveAttachment: { id in
                        viewModel.removePendingAttachment(id: id)
                    }
                )
                .transition(draftBannerTransition)
            }

            // 长按语音失败/过短的轻提示
            if let voiceNotice = holdVoice.errorNotice {
                Text(voiceNotice)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.holoError)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    .transition(.opacity)
            }

            // 长按语音中：舱内原地切换为暖纸声纹态；常态为 1...6 行输入框
            if holdVoice.isActive {
                ChatInputHoldToSpeakCard(controller: holdVoice)
                    .transition(.opacity)
            } else {
            #if canImport(UIKit)
            ZStack(alignment: .topTrailing) {
                TextField(inputPlaceholder, text: $composerStore.text, axis: .vertical)
                    .focused($isInputFocused)
                    .lineLimit(1...6)
                    .textFieldStyle(.plain)
                    .holoText(.body)
                    .tint(Color.holoPrimary)
                    .padding(.top, 10)
                    .padding(.bottom, 10)
                    .padding(.trailing, shouldShowExpandEditorButton ? 34 : 6)
                    .simultaneousGesture(
                        TapGesture().onEnded {
                            onInputActivated()
                        }
                    )

                if shouldShowExpandEditorButton {
                    Button {
                        HapticManager.light()
                        isInputFocused = false
                        showFullscreenEditor = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.holoToolTextSecondary)
                            .frame(width: 26, height: 26)
                            .background(Color.holoToolInset, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                    .padding(.trailing, 2)
                    .accessibilityLabel(String(localized: "全屏编辑长消息"))
                    .transition(.opacity)
                }
            }
            #else
            // macOS：纯回车发送（IME 组字态不拦截），Shift+回车换行；同时保留 ⌘+回车 快捷发送
            // 以隐藏 Text 作为布局底座（1...6 行），TextEditor 放进 overlay 严格锁在底座边界内，
            // 防止 macOS TextEditor 贪婪撑满剩余半屏高度。
            let sizingText: String = {
                if composerStore.text.isEmpty { return " " }
                return composerStore.text.hasSuffix("\n") ? composerStore.text + " " : composerStore.text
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
                        if composerStore.text.isEmpty {
                            Text(String(localized: "告诉 Holo 发生了什么…（↩ 发送 · ⇧↩ 换行）"))
                                .holoText(.body)
                                .foregroundColor(.holoToolTextSecondary.opacity(0.65))
                                .padding(.top, 10)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }

                        TextEditor(text: $composerStore.text)
                            .focused($isInputFocused)
                            .holoText(.body)
                            .scrollContentBackground(.hidden)
                            .padding(.top, 6)
                            .padding(.bottom, 6)
                            .padding(.trailing, 6)
                            .macReturnToSubmit(
                                isFocused: isInputFocused,
                                canSubmit: { canSend },
                                onSubmit: { Task { await viewModel.enqueueOrSendMessage() } }
                            )
                            .simultaneousGesture(
                                TapGesture().onEnded {
                                    onInputActivated()
                                }
                            )
                    }
                }
            #endif
            }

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

                #if !os(macOS)
                // iOS：轻点兼容原语音弹层；长按直接进入舱内暖纸声纹态（松手发 / 上滑取消 / 左滑转文字）
                Image(systemName: holdVoice.isActive ? "mic.fill" : "mic")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(holdVoice.isActive
                                     ? (holdVoice.zone == .cancel ? .holoError : .holoToolAction)
                                     : voiceButtonColor)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !holdVoice.isActive else { return }
                        onVoiceInputTap()
                    }
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.25)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .onChanged { value in
                                switch value {
                                case .first(true):
                                    break
                                case .second(true, let drag):
                                    if !isHoldGestureEngaged {
                                        isHoldGestureEngaged = true
                                        isInputFocused = false
                                        onInputActivated()
                                        holdVoice.beginHold()
                                    }
                                    if let drag {
                                        holdVoice.updateDrag(translation: drag.translation)
                                    }
                                default:
                                    break
                                }
                            }
                            .onEnded { _ in
                                guard isHoldGestureEngaged else { return }
                                isHoldGestureEngaged = false
                                holdVoice.endHold(
                                    onSend: { transcript in
                                        viewModel.inputText = transcript
                                        Task { await viewModel.enqueueOrSendMessage() }
                                    },
                                    onEdit: { transcript in
                                        viewModel.inputText = transcript
                                        viewModel.requestInputFocus()
                                    }
                                )
                            }
                    )
                    .accessibilityLabel(String(localized: "语音输入，长按说话松手即发"))
                #else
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
                .accessibilityLabel(String(localized: "语音输入"))
                #endif

                Spacer(minLength: 0)

                // 发送/停止/排队按钮：流式生成中停止键独立常驻；用户有新输入时并列露出排队发送键，
                // 不再锁死输入框；空闲态恢复经典发送键。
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
                if !viewModel.isStreaming && !viewModel.hasActiveStreamingMessage {
                    Button {
                        Task { await viewModel.enqueueOrSendMessage() }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(canSend ? .holoToolOnAction : .holoToolTextSecondary.opacity(0.4))
                            .frame(width: 40, height: 40)
                            .background(canSend ? Color.holoPrimary : Color.holoToolInset)
                            .clipShape(Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .animation(HoloAnimation.quick, value: canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel(String(localized: "发送消息"))
                    .transition(sendStopSwapTransition)
                } else if canSend {
                    Button {
                        HapticManager.light()
                        Task { await viewModel.enqueueOrSendMessage() }
                    } label: {
                        Image(systemName: viewModel.isStreaming ? "text.append" : "arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.holoToolOnAction)
                            .frame(width: 40, height: 40)
                            .background(viewModel.isStreaming ? Color.holoToolAI : Color.holoPrimary)
                            .clipShape(Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel(viewModel.isStreaming
                                        ? String(localized: "加入排队发送")
                                        : String(localized: "发送消息"))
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
        }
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
        .animation(HoloAnimation.standard, value: viewModel.nextQueuedMessage != nil)
        .animation(HoloAnimation.standard, value: composerStore.editingMessageId != nil)
        .animation(HoloAnimation.standard, value: isMentionPopoverVisible)
        .animation(HoloAnimation.standard, value: composerStore.pendingAttachments.count)
        .animation(HoloAnimation.standard, value: composerStore.selectedMentions.count)
        .animation(HoloAnimation.quick, value: holdVoice.isActive)
        .animation(HoloAnimation.quick, value: holdVoice.zone)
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
            maxSelectionCount: max(1, 3 - composerStore.pendingAttachments.count),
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
            guard !newItems.isEmpty else { return }
            let itemsToLoad = Array(newItems.prefix(max(1, 3 - composerStore.pendingAttachments.count)))
            pickedItems = []
            for item in itemsToLoad {
                loadAndForward(item: item)
            }
        }
        #endif
        .onAppear {
            viewModel.restoreInputDraftIfNeeded()
            consumeInputFocusSignal()
            checkPasteboardForRecentImage()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                checkPasteboardForRecentImage()
            } else {
                viewModel.flushPendingInputDraft()
            }
        }
        .onChange(of: composerStore.text) { _, newValue in
            viewModel.scheduleInputDraftSave(newValue)
            refreshMentionCandidates(for: newValue)
        }
        .sheet(isPresented: $showFullscreenEditor) {
            ChatInputFullscreenEditorSheet(
                text: $composerStore.text,
                canSend: canSend,
                isStreaming: viewModel.isStreaming,
                onSend: {
                    Task { await viewModel.enqueueOrSendMessage() }
                }
            )
            #if os(iOS)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            #endif
        }
        .onChange(of: inputFocusTrigger) { _, _ in consumeInputFocusSignal() }
        .onChange(of: imagePickerTrigger) { _, _ in consumeImagePickerSignal() }
        .onChange(of: composerStore.inputFocusRequestNonce) { _, _ in
            onInputActivated()
            isInputFocused = true
        }
        .onDisappear {
            viewModel.flushPendingInputDraft()
            if holdVoice.isActive {
                holdVoice.forceCancel()
            }
        }
    }

    /// 消费外部聚焦信号：立即归零（防视图重建后误触发），等转场收尾再落焦
    private func consumeInputFocusSignal() {
        guard inputFocusTrigger > 0 else { return }
        inputFocusTrigger = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            isInputFocused = true
        }
    }

    /// 消费外部相册选图信号（首次最佳实践引导「去发一张付款截图」）
    private func consumeImagePickerSignal() {
        guard imagePickerTrigger > 0 else { return }
        imagePickerTrigger = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            showPhotoPicker = true
        }
    }

    // 相册入口按钮：PhotosPicker 本体（样式与图片按钮一致，叠在 dialog 场景之外直接可点）
    // 说明：confirmationDialog 的「从相册选择」无法命令式拉起 PHPicker，
    // 因此相册走这个独立按钮；dialog 只保留拍照入口与说明。
    private var imageButtonColor: Color {
        (viewModel.isStreaming || isLoadingPick) ? .holoToolTextSecondary.opacity(0.3) : .holoToolTextSecondary
    }

    private var voiceButtonColor: Color {
        .holoToolTextSecondary
    }

    private var inputPlaceholder: String {
        viewModel.isStreaming
            ? String(localized: "继续输入，将自动排队发送…")
            : String(localized: "告诉 Holo 发生了什么…")
    }

    /// 有非空白文字、待发缩略图或 @ 引用对象即允许发送；驱动发送键「置灰 ↔ 亮橙」两态
    private var canSend: Bool {
        !composerStore.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !composerStore.pendingAttachments.isEmpty
            || !composerStore.selectedMentions.isEmpty
    }

    private var shouldShowExpandEditorButton: Bool {
        !holdVoice.isActive && ChatInputLongTextPolicy.shouldShowExpandButton(for: composerStore.text)
    }

    private var isMentionPopoverVisible: Bool {
        !holdVoice.isActive
            && !isMentionMenuDismissed
            && ChatMentionQueryParser.activeQuery(in: composerStore.text) != nil
    }

    private func refreshMentionCandidates(for text: String) {
        guard let query = ChatMentionQueryParser.activeQuery(in: text) else {
            isMentionMenuDismissed = false
            if !mentionCandidates.isEmpty { mentionCandidates = [] }
            return
        }
        if text.hasSuffix("@") {
            isMentionMenuDismissed = false
        }
        mentionCandidates = ChatMentionCandidateService.shared.loadCandidates(query: query, limit: 5)
    }

    /// 零系统弹窗探测：仅检查 hasImages 元数据，绝不自动读取图片内容（避免 iOS 反复弹出「允许粘贴」横幅）
    private func checkPasteboardForRecentImage() {
        #if canImport(UIKit)
        let pb = UIPasteboard.general
        guard pb.changeCount != lastHandledPasteboardChangeCount else { return }
        lastHandledPasteboardChangeCount = pb.changeCount
        hasClipboardImageHint = pb.hasImages
        #endif
    }

    /// 仅在用户明确点击「贴入」时才读取剪贴板图片数据
    private func pasteClipboardImageIfAvailable() {
        hasClipboardImageHint = false
        #if canImport(UIKit)
        if let image = UIPasteboard.general.image,
           let data = image.jpegData(compressionQuality: 0.85) {
            viewModel.attachImageData(data)
        }
        #endif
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
