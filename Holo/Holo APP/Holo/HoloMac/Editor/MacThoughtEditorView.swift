//
//  MacThoughtEditorView.swift
//  HoloMac
//
//  想法模块 Mac 编辑器主视图（Phase C+D）
//
//  与 iOS ThoughtEditorView 同一条保存管线：
//  - 保存全部走 ThoughtRepository+EditorCommit.commitEditorContent
//    （richContentJSON + 行内标签差异 + 引用全量对齐 + firstLine + organizedStatus），
//    不存在 Mac 私有写入口，iPhone/Mac 双向读写同一节点模型与同一 JSON；
//  - 草稿恢复复用 ThoughtEditorRecoveryStore（本机恢复日志，与 iOS 同一存储）；
//  - 图片附件走 AttachmentFileManager 压缩管线 + ThoughtRepository+Attachments
//    （新建会话先 staged 暂存、首次落库后转正，与 iOS 同口径）。
//  Mac 特有：心情选择（复用 ThoughtRepository.update 的 mood 通道）、
//  纸感样式选择（复用 ThoughtStylePicker）、macOS 文件选择器插图。
//  Phase E：接入「转为任务」（「…」菜单 → ThoughtTaskExtractionSheet 批量确认，
//  创建后经 .insertTaskMarks 写入任务关系标记，与 iOS 同管线）。
//  「…」菜单的「删除想法」与 iOS deleteCurrentThought 同链路：二次确认后软删
//  进 30 天回收站、清恢复记录、关闭编辑器；仅已落库会话显示。
//  本阶段不做：语音输入、相机、分享卡。
//

import SwiftUI
import AppKit
import CoreData
import os.log
import UniformTypeIdentifiers

// MARK: - 编辑请求（sheet(item:) 载荷）

/// 打开编辑器的请求：thoughtId == nil 表示新建会话
struct MacThoughtEditorRequest: Identifiable {
    let id = UUID()
    let thoughtId: UUID?
}

// MARK: - MacThoughtEditorView

struct MacThoughtEditorView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let thoughtRepository = ThoughtRepository()

    /// 保存完成回调（刷新列表由 .thoughtDataDidChange 通知承担，这里供宿主联动选中）
    var onSave: (() -> Void)?
    /// 新建会话首次落库：回传新想法的 ID（就地编辑的宿主据此让列表选中这条）
    var onCreated: ((UUID) -> Void)?
    /// 点 Token 菜单「查看标签」：切到该标签浏览范围（由工作台接）
    var onBrowseTag: ((String) -> Void)?
    /// 「…」菜单删除成功：宿主联动选中态（删除的正是右栏选中时收掉，由工作台接）
    var onDeleteThought: ((UUID) -> Void)?
    /// 嵌在右栏就地编辑时的结束回调：完成 / Esc / 删除 / 查看标签之后由宿主切回阅读态。
    /// nil = 作为弹窗打开，走系统 dismiss
    var onFinish: (() -> Void)?
    var onArchiveThought: ((Thought) -> Void)?
    /// 编辑模式（传入已有想法 ID）
    let editingThoughtId: UUID?
    /// 进入时是否自动把光标聚焦到正文（新建=true，列表点击=false，回车/双击=true）
    var autoFocusOnAppear: Bool? = nil
    /// 是否嵌在想法工作台右侧直接编辑（保存留在当前页，不退出）
    var isInlineWorkspace: Bool = false
    /// flomo 风格紧凑卡片模式（顶部快记输入框 / 信息流内就地编辑卡片）
    var isCompactCard: Bool = false
    /// 紧凑顶部输入框发布成功回调（宿主据此清空重置输入框并刷新信息流）
    var onSubmitted: ((UUID) -> Void)?
    /// 紧凑就地编辑点「取消」回调（放弃本次未提交修改并收起卡片）
    var onCancel: (() -> Void)?

    private static let logger = Logger(subsystem: "com.holo.app", category: "MacThoughtEditor")

    init(
        editingThoughtId: UUID?,
        autoFocusOnAppear: Bool? = nil,
        isInlineWorkspace: Bool = false,
        isCompactCard: Bool = false,
        onSave: (() -> Void)? = nil,
        onCreated: ((UUID) -> Void)? = nil,
        onSubmitted: ((UUID) -> Void)? = nil,
        onCancel: (() -> Void)? = nil,
        onBrowseTag: ((String) -> Void)? = nil,
        onArchiveThought: ((Thought) -> Void)? = nil,
        onDeleteThought: ((UUID) -> Void)? = nil,
        onFinish: (() -> Void)? = nil
    ) {
        self.editingThoughtId = editingThoughtId
        self.autoFocusOnAppear = autoFocusOnAppear
        self.isInlineWorkspace = isInlineWorkspace
        self.isCompactCard = isCompactCard
        self.onSave = onSave
        self.onCreated = onCreated
        self.onSubmitted = onSubmitted
        self.onCancel = onCancel
        self.onBrowseTag = onBrowseTag
        self.onArchiveThought = onArchiveThought
        self.onDeleteThought = onDeleteThought
        self.onFinish = onFinish
    }

    // 作为独立弹窗打开时的尺寸（就地编辑与紧凑卡片模式下绝不设限高，避免上下出现黑边）
    private var isModalSheet: Bool { !isInlineWorkspace && !isCompactCard && onFinish == nil }
    private var sheetMinWidth: CGFloat? { isModalSheet ? 560 : nil }
    private var sheetIdealWidth: CGFloat? { isModalSheet ? 720 : nil }
    private var sheetMaxWidth: CGFloat? { isModalSheet ? 880 : nil }
    private var sheetMinHeight: CGFloat? { isModalSheet ? 420 : nil }
    private var sheetIdealHeight: CGFloat? { isModalSheet ? 560 : nil }
    private var sheetMaxHeight: CGFloat? { isModalSheet ? 680 : nil }

    /// 结束本次编辑：弹窗宿主关弹窗，就地编辑宿主切回阅读态
    private func closeEditor() {
        if let onFinish {
            onFinish()
        } else {
            dismiss()
        }
    }

    // MARK: - 正文与元数据

    @State private var content: String = ""
    @State private var originalContent: String = ""
    @State private var selectedStyle: ThoughtStyle = .plain
    @State private var styleNeedsSaving = false
    /// 心情（nil = 未设置；与 Thought.mood 同一存储值）
    @State private var selectedMood: ThoughtMoodType? = nil
    @State private var originalMoodRaw: String? = nil

    // MARK: - 结构化编辑状态（#/@ Token）

    @State private var triggerContext: EditorTriggerContext? = nil
    @State private var selectedToken: HoloContentNode? = nil
    @State private var tokenMenuRect: CGRect? = nil
    @State private var editorNodes: [HoloContentNode] = []
    @State private var editorNodesLoaded: Bool = false
    @State private var initialRichJSON: String? = nil
    @StateObject private var suggestionViewModel = SuggestionPanelViewModel()

    // MARK: - 编辑器 UI 状态

    @State private var pendingEditorAction: MarkdownEditorAction? = nil
    @State private var typingFormatState: TypingFormatState = TypingFormatState()
    @State private var caretRect: CGRect = .zero
    @State private var editorReloadToken = 0
    @State private var showStylePicker = false
    /// 格式工具栏默认折叠（点击顶部「Aa」一键展开，让正文写字保持苹果备忘录式的克制留白）
    @State private var showFormatToolbar = false
    /// 正文文档高度与图片缩略条高度：缩略条排在正文下方（短文紧跟，长文贴底）
    @State private var editorDocumentHeight: CGFloat = 0
    @State private var attachmentStripHeight: CGFloat = 0

    // MARK: - Mac 内联提示（HoloToastCenter 在 macOS 无 overlay window，不可见）

    @State private var statusMessage: String? = nil
    @State private var statusIsError = false
    @State private var statusDismissTask: Task<Void, Never>? = nil

    // MARK: - 自动保存 / 恢复日志（G1 保存可信，与 iOS 同机制）

    @State private var draftThoughtId: UUID? = nil
    @State private var autoSaveTask: Task<Void, Never>? = nil
    @State private var isComposingIME = false
    @State private var autoSaveDeferredByComposition = false
    @State private var didEnqueueAIClassification = false
    @State private var didCreateThoughtInSession = false
    @State private var sessionId = UUID()
    @State private var newSessionThoughtId: UUID? = nil
    @State private var recoveryTask: Task<Void, Never>? = nil
    @State private var recoverableDraft: ThoughtEditorRecoveryDraft? = nil
    @State private var finishAfterUploadCompletes = false

    // MARK: - 附件

    @State private var pendingImageItems: [MacPendingImageItem] = []
    @State private var isUploadingPendingImages = false
    @State private var editingAttachments: [ThoughtAttachmentGridItem] = []
    @State private var showImagePicker = false
    // 语音输入（与 iOS ThoughtEditorView 同一套直出语音与原文对照机制）
    @State private var showVoiceInput = false
    @State private var pendingVoiceTranscriptToInsert: VoiceTranscriptSubmission? = nil
    @State private var voiceNoticeMode: ThoughtVoiceNoticeMode? = nil
    @State private var voiceRetryTask: Task<Void, Never>? = nil
    @State private var showAttachmentGallery = false
    @State private var galleryStartIndex = 0

    // MARK: - 转为任务（Phase E）

    /// 提取确认面板的参数（用 item 模式确保弹窗拿到的参数是一次性写好的、自洽的）
    @State private var taskExtractionRequest: MacTaskExtractionRequest? = nil

    // MARK: - 删除想法（「…」菜单，对齐 iOS deleteCurrentThought）

    /// 删除二次确认（文案与 iOS 编辑器同一口径）
    @State private var showDeleteConfirm = false
    /// 弹窗形态取消/关闭二次确认（空内容直关，有内容才弹）
    @State private var showModalDiscardConfirm = false
    /// 删除路径收口标志：onDisappear 兜底保存跳过，防止删除后凭内容重建一条
    @State private var didDeleteCurrentThought = false
    /// 紧凑卡片模式：已主动发布或取消时，onDisappear 不重复写库
    @State private var skipPersistOnDisappear = false

    /// 最大可插入数量（已落库附件 + 暂存图共用 9 张上限，与 iOS 同口径）
    private var remainingAttachmentSlots: Int {
        max(0, 9 - editingAttachments.count - pendingImageItems.count)
    }

    private var currentThoughtId: UUID? { editingThoughtId ?? draftThoughtId }
    private var isEditing: Bool { currentThoughtId != nil }
    private var isComposingSession: Bool { editingThoughtId == nil }

    /// 是否有实质内容：过滤空白、换行及零宽不可见字符后文字非空或已有图片（纯图片想法同样合法）
    private var hasContent: Bool {
        // 找到第一个非空白/非零宽字符即停，不再每次重绘都把整篇正文复制一遍去 trim
        let hasText = content.unicodeScalars.contains { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && scalar != "\u{200B}"
                && scalar != "\u{FEFF}"
        }
        return hasText || !pendingImageItems.isEmpty || !editingAttachments.isEmpty
    }

    private var currentThoughtObject: Thought? {
        guard let thoughtId = currentThoughtId else { return nil }
        return (try? thoughtRepository.fetchById(thoughtId))
            ?? (try? thoughtRepository.fetchByIdInternal(thoughtId))
    }

    private var isDirty: Bool {
        content != originalContent || styleNeedsSaving || selectedMood?.rawValue != originalMoodRaw
    }

    // MARK: - Body

    var body: some View {
        Group {
            if isCompactCard {
                compactCardBody
            } else {
                fullEditorBody
            }
        }
        .onExitCommand {
            if isCompactCard {
                if editingThoughtId != nil {
                    cancelCompactEdit()
                }
            } else if isInlineWorkspace {
                persistContent(shouldDismiss: false, notifyDataChange: true)
            } else if isModalSheet {
                requestCloseModalSheet()
            } else if onFinish != nil {
                finishEditing()
            }
        }
        .onAppear {
            loadEditingData()
            Task { await ThoughtEditorRecoveryStore.shared.cleanupOrphans() }
        }
        .onDisappear {
            // 兜底：退出时落库当前内容（防抖任务可能还没触发）
            autoSaveTask?.cancel()
            autoSaveTask = nil
            recoveryTask?.cancel()
            recoveryTask = nil
            // 顶部新想法输入卡未点发布前不偷偷入库，但切走模块时立刻落一份可恢复草稿，防止正文静默丢失（DA2-01）
            guard !didDeleteCurrentThought, !skipPersistOnDisappear else { return }
            if isCompactCard, editingThoughtId == nil {
                saveCompactNewDraftSnapshot()
                return
            }
            if editingThoughtId == nil, !hasContent, !isUploadingPendingImages, let ownedDraftId = draftThoughtId {
                try? thoughtRepository.delete(ownedDraftId)
                let sid = sessionId
                Task { await ThoughtEditorRecoveryStore.shared.clear(sessionId: sid) }
                NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                return
            }
            let outcome = persistContent(shouldDismiss: false, notifyDataChange: true)
            if case .failed = outcome {
                Task { @MainActor in await writeRecoverySnapshot() }
            }
        }
        .onChange(of: content) { _, newValue in
            guard newValue != originalContent else { return }
            if !(isCompactCard && editingThoughtId == nil) {
                scheduleAutoSave()
            }
            scheduleRecoverySnapshot()
        }
        .onChange(of: pendingImageItems) { _, _ in
            if !(isCompactCard && editingThoughtId == nil) {
                scheduleAutoSave()
            }
            scheduleRecoverySnapshot()
        }
        .onChange(of: triggerContext) { _, newValue in
            suggestionViewModel.search(context: newValue, excludingThoughtId: currentThoughtId)
        }
        .fileImporter(
            isPresented: $showImagePicker,
            allowedContentTypes: [.image],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                loadSelectedImageFiles(urls)
            case .failure(let error):
                Self.logger.error("选择图片失败：\(error.localizedDescription)")
            }
        }
        .sheet(item: unifiedEditorSheetBinding, onDismiss: insertPendingVoiceTranscript) { sheet in
            unifiedEditorSheetContent(sheet)
                .buttonStyle(.plain)
        }
        // 删除想法二次确认（标题/按钮/正文与 iOS 编辑器 confirmationDialog 同一文案）
        .confirmationDialog(
            "删除这条想法？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                deleteCurrentThought()
            }
            Button("取消", role: .cancel) {}
        } message: {
            // 单条删除已建批次进回收站（2026-09-06 拍板），30 天内可在最近删除自助恢复
            Text(String(localized: "删除后将进入回收站并保留 30 天，可在「设置 → 数据管理 → 最近删除」中恢复。"))
        }
    }

    // MARK: - 紧凑卡片形态（flomo 风格顶部快记盒 / 流内就地编辑卡片）

    private var compactCardBody: some View {
        let minHeight: CGFloat = editingThoughtId == nil ? 96 : 116
        let dynamicHeight = min(max(editorDocumentHeight + 24, minHeight), 300)
        return VStack(alignment: .leading, spacing: 0) {
            if statusMessage != nil {
                statusBanner
            }
            recoveryBanner

            MacRichTextEditor(
                text: $content,
                pendingAction: $pendingEditorAction,
                formatState: $typingFormatState,
                triggerContext: $triggerContext,
                selectedToken: $selectedToken,
                tokenMenuRect: $tokenMenuRect,
                caretRect: $caretRect,
                initialRichJSON: initialRichJSON,
                presentationStyle: selectedStyle,
                autoFocus: autoFocusOnAppear ?? (editingThoughtId != nil),
                placeholder: editingThoughtId == nil
                    ? String(localized: "现在的想法是…（输入 # 加标签，⌘↩ 直接记录）")
                    : String(localized: "写点什么吧…"),
                reloadToken: editorReloadToken,
                onNodesChange: { newNodes in
                    editorNodes = newNodes
                    editorNodesLoaded = true
                },
                onVoiceNoticeChange: { voiceNoticeMode = $0 },
                onSuggestionCommand: handleSuggestionKeyboardCommand,
                suggestionKeyboardEnabled: triggerContext != nil,
                suggestionKeyboardHasItems: !suggestionViewModel.visibleItems.isEmpty,
                onCompositionChange: handleCompositionChange,
                onDocumentHeightChange: { height in
                    if editorDocumentHeight != height { editorDocumentHeight = height }
                },
                bottomContentInset: 4,
                onConvertToTask: { selectedText, selectedRange in
                    startTaskExtraction(selectedText: selectedText, selectedRange: selectedRange)
                },
                onPasteImages: handlePastedImages)
            .frame(height: dynamicHeight)
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)
            .overlay(alignment: .topLeading) {
                suggestionOverlay
            }
            .overlay(alignment: .topLeading) {
                tokenMenuOverlay
            }

            if !paperPhotoSources.isEmpty {
                attachmentStrip
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }

            if let voiceNoticeMode {
                ThoughtVoiceInsertionNotice(
                    mode: voiceNoticeMode,
                    onSwap: { pendingEditorAction = .swapVoiceTranscript },
                    onCopy: { text in copyVoiceAlternate(text) },
                    onRetrySummary: { retryVoiceSummary() },
                    onDismiss: {
                        voiceRetryTask?.cancel()
                        voiceRetryTask = nil
                        pendingEditorAction = .dismissVoiceReplacement
                    }
                )
            }

            if showFormatToolbar {
                MacEditorFormatToolbar(
                    onAction: { action in pendingEditorAction = action },
                    onPickImage: {
                        guard remainingAttachmentSlots > 0 else {
                            showStatus(String(localized: "最多添加 9 张图片"), isError: true)
                            return
                        }
                        showImagePicker = true
                    },
                    onDone: { submitCompactCard() },
                    isComposingSession: false,
                    formatState: typingFormatState,
                    canDeleteThought: false,
                    onDeleteThought: {},
                    showsDoneButton: false,
                    showsMoreMenu: false)
                .transition(.opacity)
            }

            MacThoughtCompactFooterBar(
                isEditingExisting: editingThoughtId != nil,
                characterCount: content.count,
                canSubmit: hasContent,
                showFormatToolbar: $showFormatToolbar,
                selectedMood: $selectedMood,
                selectedStyle: selectedStyle,
                onAction: { action in pendingEditorAction = action },
                onPickImage: {
                    guard remainingAttachmentSlots > 0 else {
                        showStatus(String(localized: "最多添加 9 张图片"), isError: true)
                        return
                    }
                    showImagePicker = true
                },
                onOpenStyle: { showStylePicker = true },
                onSelectMood: { mood in selectedMood = mood },
                onVoiceInput: { showVoiceInput = true },
                onCancel: { cancelCompactEdit() },
                onSubmit: { submitCompactCard() }
            )
        }
        .background {
            if selectedStyle == .plain {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.holoToolSurface)
            } else {
                ThoughtStationeryBackground(style: selectedStyle)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    (editingThoughtId != nil || hasContent)
                        ? Color.holoToolAction.opacity(0.6)
                        : Color.holoToolBorder,
                    lineWidth: 1
                )
        )
    }

    private func submitCompactCard() {
        guard hasContent || editingThoughtId != nil else { return }
        autoSaveTask?.cancel()
        autoSaveTask = nil
        if currentThoughtId == nil, !pendingImageItems.isEmpty {
            guard case .saved = persistContent(shouldDismiss: false, notifyDataChange: false) else { return }
        }
        if !pendingImageItems.isEmpty, !isUploadingPendingImages {
            startPendingImageUpload()
        }
        let outcome = persistContent(shouldDismiss: false, notifyDataChange: true)
        if case .saved(let savedId) = outcome {
            skipPersistOnDisappear = true
            if editingThoughtId == nil {
                onSubmitted?(savedId)
            } else {
                onFinish?()
            }
        }
    }

    private func cancelCompactEdit() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        skipPersistOnDisappear = true
        onCancel?()
    }

    // MARK: - 独立弹窗完整编辑器形态

    private var fullEditorBody: some View {
        VStack(spacing: 0) {
            if statusMessage != nil {
                statusBanner
            }
            recoveryBanner

            MacThoughtEditorHeader(
                dateText: currentThoughtObject?.formattedDate ?? String(localized: "新想法"),
                isArchived: currentThoughtObject?.isArchived == true,
                isDirty: isDirty,
                isInlineWorkspace: isInlineWorkspace,
                isComposingSession: isComposingSession && onFinish == nil,
                showFormatToolbar: $showFormatToolbar,
                selectedMood: $selectedMood,
                selectedStyle: selectedStyle,
                canManageThought: currentThoughtId != nil,
                canArchiveThought: currentThoughtObject != nil && onArchiveThought != nil,
                onSelectMood: { mood in
                    selectedMood = mood
                    if isInlineWorkspace {
                        persistContent(shouldDismiss: false, notifyDataChange: true)
                    } else {
                        scheduleAutoSave()
                    }
                },
                onOpenStyle: { showStylePicker = true },
                onPickImage: {
                    guard remainingAttachmentSlots > 0 else {
                        showStatus(String(localized: "最多添加 9 张图片"), isError: true)
                        return
                    }
                    showImagePicker = true
                },
                onAction: { action in
                    pendingEditorAction = action
                },
                onVoiceInput: { showVoiceInput = true },
                onSaveOrDone: {
                    if isInlineWorkspace {
                        saveInlineNow()
                    } else {
                        finishEditing()
                    }
                },
                onClose: isModalSheet ? { requestCloseModalSheet() } : nil,
                onArchive: {
                    if let thought = currentThoughtObject {
                        onArchiveThought?(thought)
                    }
                },
                onCopy: copyCurrentThought,
                onDelete: { showDeleteConfirm = true })

            if showFormatToolbar {
                MacEditorFormatToolbar(
                    onAction: { action in
                        pendingEditorAction = action
                    },
                    onPickImage: {
                        guard remainingAttachmentSlots > 0 else {
                            showStatus(String(localized: "最多添加 9 张图片"), isError: true)
                            return
                        }
                        showImagePicker = true
                    },
                    onDone: { saveInlineNow() },
                    isComposingSession: false,
                    formatState: typingFormatState,
                    canDeleteThought: false,
                    onDeleteThought: {},
                    showsDoneButton: false,
                    showsMoreMenu: false)
                .transition(.opacity)
            }

            editorPaper
        }
        .frame(
            minWidth: sheetMinWidth, idealWidth: sheetIdealWidth, maxWidth: sheetMaxWidth,
            minHeight: sheetMinHeight, idealHeight: sheetIdealHeight, maxHeight: sheetMaxHeight,
            alignment: .top)
        .background(Color.holoToolBackground)
        .background {
            Button("") {
                if isInlineWorkspace {
                    saveInlineNow()
                } else {
                    finishEditing()
                }
            }
            .keyboardShortcut("s", modifiers: .command)
            .frame(width: 0, height: 0)
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .holoBottomConfirm(
            isPresented: $showModalDiscardConfirm,
            title: String(localized: "放弃未保存的内容？"),
            message: String(localized: "关闭后本次编辑的内容将不会保留。"),
            cancelTitle: String(localized: "继续编辑"),
            confirmTitle: String(localized: "放弃"),
            confirmRole: .destructive,
            onConfirm: {
                discardAndCloseModalSheet()
            }
        )
    }

    // MARK: - 纸面（编辑器主体）

    private var editorPaper: some View {
        let stripGap: CGFloat = 10
        return ZStack {
            ThoughtStationeryBackground(style: selectedStyle)
            VStack(spacing: 0) {
                ThoughtPaperHeader(style: selectedStyle, date: currentThoughtObject?.createdAt ?? Date())
                GeometryReader { proxy in
                    let topOffset = editorDocumentHeight + stripGap
                    let stripHeight = attachmentStripHeight + stripGap
                    // 正文已撑满可视高度：缩略条贴底，并让滚动区底部留出同样的空白，
                    // 使最后几行能滚到缩略条上方（短文时缩略条紧跟正文，不留白）
                    let bottomInset = max(0, stripHeight - (proxy.size.height - topOffset))
                    MacRichTextEditor(
                        text: $content,
                        pendingAction: $pendingEditorAction,
                        formatState: $typingFormatState,
                        triggerContext: $triggerContext,
                        selectedToken: $selectedToken,
                        tokenMenuRect: $tokenMenuRect,
                        caretRect: $caretRect,
                        initialRichJSON: initialRichJSON,
                        presentationStyle: selectedStyle,
                        autoFocus: autoFocusOnAppear ?? !isEditing,
                        placeholder: String(localized: "写点什么吧…"),
                        reloadToken: editorReloadToken,
                        onNodesChange: { newNodes in
                            editorNodes = newNodes
                            editorNodesLoaded = true
                        },
                        onVoiceNoticeChange: { voiceNoticeMode = $0 },
                        onSuggestionCommand: handleSuggestionKeyboardCommand,
                        suggestionKeyboardEnabled: triggerContext != nil,
                        suggestionKeyboardHasItems: !suggestionViewModel.visibleItems.isEmpty,
                        onCompositionChange: handleCompositionChange,
                        onDocumentHeightChange: { height in
                            if editorDocumentHeight != height { editorDocumentHeight = height }
                        },
                        bottomContentInset: bottomInset,
                        onConvertToTask: { selectedText, selectedRange in
                            startTaskExtraction(selectedText: selectedText, selectedRange: selectedRange)
                        },
                        onPasteImages: handlePastedImages)
                    // 候选浮层 + Token 操作菜单挂在纸面上（编辑器容器坐标）
                    .overlay(alignment: .topLeading) {
                        suggestionOverlay
                    }
                    .overlay(alignment: .topLeading) {
                        tokenMenuOverlay
                    }
                    // 图片缩略条：叠在编辑器上方、排在正文之下。原来是纵向排里的一个
                    // 兄弟节点，就地编辑的整栏高度下会被推到最底部，离正文很远
                    .overlay(alignment: .top) {
                        if !paperPhotoSources.isEmpty {
                            attachmentStrip
                                .padding(.horizontal, selectedStyle == .plain ? 16 : selectedStyle.textInset)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                    if attachmentStripHeight != height { attachmentStripHeight = height }
                                }
                                .offset(y: min(topOffset, max(0, proxy.size.height - stripHeight)))
                        }
                    }
                }
                if selectedStyle != .plain {
                    ThoughtPaperFooter(style: selectedStyle)
                }
                if let voiceNoticeMode {
                    ThoughtVoiceInsertionNotice(
                        mode: voiceNoticeMode,
                        onSwap: { pendingEditorAction = .swapVoiceTranscript },
                        onCopy: { text in copyVoiceAlternate(text) },
                        onRetrySummary: { retryVoiceSummary() },
                        onDismiss: {
                            voiceRetryTask?.cancel()
                            voiceRetryTask = nil
                            pendingEditorAction = .dismissVoiceReplacement
                        }
                    )
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, selectedStyle == .plain ? 32 : selectedStyle.textInset)
            .padding(.top, selectedStyle == .plain ? 14 : 0)
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(selectedStyle.editorPaper)
        .frame(maxHeight: .infinity)
    }

    /// 编辑中图片缩略条（已落库附件 + 暂存图，删除/查看与 iOS 同交互）
    @ViewBuilder
    private var attachmentStrip: some View {
        if !paperPhotoSources.isEmpty {
            ThoughtEditorPaperPhotos(
                sources: paperPhotoSources,
                style: selectedStyle,
                onOpen: openPaperPhoto,
                onRemove: removePaperPhoto)
        }
    }

    // MARK: - 顶部状态与复制（心情/样式/菜单已收敛到 MacThoughtEditorHeader）

    private var statusBanner: some View {
        HStack(spacing: HoloSpacing.sm) {
            Image(systemName: statusIsError ? "xmark.octagon.fill" : "checkmark.circle.fill")
                .foregroundColor(statusIsError ? Color.holoError : Color.holoSuccessText)
            Text(statusMessage ?? "")
                .holoText(.supporting)
                .foregroundColor(.holoToolText)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.vertical, 6)
        .background(statusIsError ? Color.holoError.opacity(0.08) : Color.holoSuccessText.opacity(0.08))
    }

    private func showStatus(_ text: String, isError: Bool) {
        statusDismissTask?.cancel()
        withAnimation(HoloAnimation.quick) {
            statusMessage = text
            statusIsError = isError
        }
        statusDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(HoloAnimation.quick) {
                statusMessage = nil
            }
        }
    }

    // MARK: - 恢复横幅（G1）

    @ViewBuilder
    private var recoveryBanner: some View {
        if let draft = recoverableDraft {
            HStack(spacing: HoloSpacing.sm) {
                Image(systemName: "arrow.counterclockwise.circle.fill")
                    .foregroundColor(.holoPrimary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("检测到上次未保存的内容")
                        .holoText(.body)
                    Text("保存于 \(draft.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                }
                Spacer()
                Button {
                    restoreRecoverableDraft(draft)
                } label: {
                    Text("恢复")
                        .holoText(.body)
                        .foregroundColor(.holoPrimary)
                }
                .buttonStyle(.plain)
                Button {
                    discardRecoverableDraft(draft)
                } label: {
                    Text("丢弃")
                        .holoText(.body)
                        .foregroundColor(.holoError)
                }
                .buttonStyle(.plain)
            }
            .padding(HoloSpacing.md)
            .background(Color.holoToolSurface)
            .overlay(RoundedRectangle(cornerRadius: HoloRadius.md).stroke(Color.holoToolBorder, lineWidth: 1))
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.top, HoloSpacing.sm)
        }
    }

    // MARK: - 候选浮层（复用 SuggestionPanelView，光标吸附）

    @ViewBuilder
    private var suggestionOverlay: some View {
        if let triggerContext {
            GeometryReader { proxy in
                let gap: CGFloat = 6
                let horizontalInset: CGFloat = 8
                let panelWidth: CGFloat = 280
                let availableBelow = max(0, proxy.size.height - caretRect.maxY - gap)
                let showBelow = availableBelow >= SuggestionPanelView.tagRowHeight * 2
                    || caretRect.minY < gap + SuggestionPanelView.tagRowHeight * 2
                let panelHeight = SuggestionPanelView.preferredHeight(
                    for: triggerContext,
                    itemCount: suggestionViewModel.visibleItems.count,
                    maxHeight: SuggestionPanelView.referenceRowHeight * 4)
                let rawY = showBelow
                    ? caretRect.maxY + gap
                    : caretRect.minY - panelHeight - gap
                let offsetY = max(horizontalInset, min(rawY, proxy.size.height - panelHeight - horizontalInset))
                let offsetX = min(
                    max(horizontalInset, caretRect.minX),
                    max(horizontalInset, proxy.size.width - panelWidth - horizontalInset))

                SuggestionPanelView(
                    context: triggerContext,
                    viewModel: suggestionViewModel,
                    maxHeight: panelHeight,
                    onSelectTag: { tagId, path in
                        applySuggestion(.tag(id: tagId, path: path))
                    },
                    onCreateTag: { path in
                        applySuggestion(.createTag(path: path))
                    },
                    onSelectReference: { thoughtId, title, snapshot in
                        applyReferenceSuggestion(id: thoughtId, title: title, snapshot: snapshot)
                    })
                .frame(width: panelWidth, alignment: .topLeading)
                .offset(x: offsetX, y: offsetY)
                .transition(
                    .asymmetric(
                        insertion: (reduceMotion ? AnyTransition.opacity : .opacity.combined(with: .scale(scale: 0.96)))
                            .animation(HoloAnimation.quick),
                        removal: .opacity.animation(HoloAnimation.quick)))
            }
        }
    }

    private func applySuggestion(_ item: SuggestionPanelViewModel.Item) {
        suggestionViewModel.clearSelection()
        switch item {
        case .tag(let id, let path):
            pendingEditorAction = .insertTagToken(id: id, displayPath: path)
        case .createTag(let path):
            if let tag = suggestionViewModel.createTag(path: path) {
                pendingEditorAction = .insertTagToken(id: tag.id, displayPath: tag.name)
            }
        case .reference(let id, let title, _, let snapshot, _):
            applyReferenceSuggestion(id: id, title: title, snapshot: snapshot)
        }
    }

    private func applyReferenceSuggestion(id: UUID, title: String, snapshot: String) {
        // displayText 契约是「不含 @ 前缀」的纯展示文字（makeTokenAttributedText 会补 @）
        pendingEditorAction = .insertReferenceToken(
            id: id,
            displayText: RichContentSerializer.normalizedReferenceDisplayText(
                displayText: title, snapshot: snapshot),
            snapshot: snapshot)
    }

    private func handleSuggestionKeyboardCommand(_ command: SuggestionKeyboardCommand) {
        guard triggerContext != nil else { return }
        switch command {
        case .moveSelection(let offset):
            suggestionViewModel.moveSelection(by: offset)
        case .commitSelection:
            guard let item = suggestionViewModel.defaultCommitItem else { return }
            applySuggestion(item)
        case .dismiss:
            suggestionViewModel.clearSelection()
            pendingEditorAction = .dismissSuggestion
        }
    }

    // MARK: - Token 操作菜单

    @ViewBuilder
    private var tokenMenuOverlay: some View {
        if let token = selectedToken, let rect = tokenMenuRect {
            VStack(alignment: .leading, spacing: 0) {
                Text(tokenMenuTitle(token))
                    .font(.holoLabel)
                    .foregroundColor(.holoToolText)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                Divider()
                switch token {
                case .tag:
                    tokenMenuButton(String(localized: "复制标签"), icon: "doc.on.doc") {
                        MarkdownTextView.copyNodesToPasteboard([token])
                        selectedToken = nil
                    }
                    tokenMenuButton(String(localized: "查看标签"), icon: "tag") {
                        let displayPath: String
                        if case .tag(_, let path) = token { displayPath = path } else { displayPath = "" }
                        selectedToken = nil
                        viewTagThoughts(displayPath)
                    }
                    tokenMenuButton(String(localized: "移除标签"), icon: "trash", isDestructive: true) {
                        selectedToken = nil
                        pendingEditorAction = .removeSelectedToken
                    }
                case .reference:
                    tokenMenuButton(String(localized: "复制引用"), icon: "doc.on.doc") {
                        MarkdownTextView.copyNodesToPasteboard([token])
                        selectedToken = nil
                    }
                    tokenMenuButton(String(localized: "取消引用"), icon: "link.badge.minus", isDestructive: true) {
                        selectedToken = nil
                        pendingEditorAction = .removeSelectedToken
                    }
                case .taskMark:
                    tokenMenuButton(String(localized: "取消标记"), icon: "xmark.circle", isDestructive: true) {
                        selectedToken = nil
                        pendingEditorAction = .removeSelectedToken
                    }
                case .text:
                    EmptyView()
                }
            }
            .frame(minWidth: 160, alignment: .leading)
            .padding(.bottom, 8)
            .background(
                RoundedRectangle(cornerRadius: HoloRadius.md)
                    .fill(Color.holoToolSurface)
                    .shadow(color: Color.black.opacity(0.15), radius: 12, x: 0, y: 4))
            .overlay(
                RoundedRectangle(cornerRadius: HoloRadius.md)
                    .stroke(Color.holoToolBorder, lineWidth: 0.5))
            .offset(x: rect.minX, y: rect.minY + rect.height + 4)
            .transition(.opacity.animation(HoloAnimation.quick))
        }
    }

    private func tokenMenuTitle(_ token: HoloContentNode) -> String {
        switch token {
        case .tag(_, let displayPath):
            return "#\(displayPath)"
        case .reference(_, let displayText, _):
            return "@\(displayText)"
        case .taskMark(_, _, let displayText, _):
            return String(localized: "已转任务：\(displayText)")
        case .text:
            return String(localized: "操作")
        }
    }

    private func tokenMenuButton(
        _ title: String, icon: String, isDestructive: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .frame(width: 20)
                Text(title)
                    .holoText(.supporting)
                Spacer(minLength: 0)
            }
            .foregroundColor(isDestructive ? .holoError : .holoToolText)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 查看标签：保存当前内容后切到该标签的浏览范围并关闭编辑器
    private func viewTagThoughts(_ path: String) {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        persistContent(shouldDismiss: false, notifyDataChange: false)
        onBrowseTag?(path)
        closeEditor()
    }

    // MARK: - 自动保存

    /// 防抖自动保存：内容变化后停顿 2 秒落库一次；组字期间推迟到组字结束
    private func scheduleAutoSave() {
        guard !isComposingIME else {
            autoSaveDeferredByComposition = true
            return
        }
        autoSaveTask?.cancel()
        autoSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            persistContent(shouldDismiss: false, notifyDataChange: false)
        }
    }

    private func handleCompositionChange(_ composing: Bool) {
        isComposingIME = composing
        guard !composing, autoSaveDeferredByComposition else { return }
        autoSaveDeferredByComposition = false
        scheduleAutoSave()
    }

    private enum SaveOutcome: Equatable {
        case saved(UUID)
        case nothingToSave
        case failed
    }

    /// 核心持久化：与 iOS persistContent 同一条链路
    /// - richContentJSON 的写入条件与 iOS 完全一致：结构化内容（Token 或格式）存在才写，
    ///   纯文本想法保持 richContentJSON == nil（iPhone 卡片回退显示 content）
    @discardableResult
    private func persistContent(shouldDismiss: Bool, notifyDataChange: Bool) -> SaveOutcome {
        // 无文字且无图片
        if !hasContent {
            guard !isUploadingPendingImages else { return .nothingToSave }
            // 新建会话中途曾自动保存创建草稿、后来被删空：不覆盖写空正文
            if editingThoughtId == nil, draftThoughtId != nil {
                return .nothingToSave
            }
            if let thoughtId = currentThoughtId {
                // 清空已落库想法是合法编辑：落库空正文，不硬删除
                do {
                    _ = try thoughtRepository.commitEditorContent(
                        thoughtId: thoughtId,
                        content: "",
                        inlineTags: [],
                        richContentJSON: .some(nil),
                        references: [],
                        style: styleNeedsSaving ? selectedStyle : nil,
                        createIfMissing: false)
                    styleNeedsSaving = false
                    applyMoodChangeIfAny(thoughtId: thoughtId)
                    clearRecoveryRecordAfterCommit()
                    if notifyDataChange {
                        NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                        onSave?()
                    }
                    if shouldDismiss { closeEditor() }
                    return .saved(thoughtId)
                } catch {
                    Self.logger.error("清空想法保存失败：\(error.localizedDescription)")
                    if notifyDataChange {
                        showStatus(String(localized: "保存失败，请重试"), isError: true)
                    }
                    return .failed
                }
            }
            // 从未落库的新空会话：不创建空记录，直接收口
            if shouldDismiss { closeEditor() }
            return .nothingToSave
        }

        let nodes = editorNodesLoaded
            ? editorNodes
            : RichContentSerializer.nodes(richJSON: initialRichJSON, fallbackPlainText: content)
        // 结构化内容包括颜色、粗体、斜体和下划线；只按 Token 判断会把纯格式想法
        // 退回 content 字符串路径，下次编辑无法共享同一份可恢复事实源
        let hasStructuredContent = nodes.contains { node in
            if case .text = node { return false }
            return true
        } || content != MarkdownTextView.visiblePlainText(from: nodes)
        let richJSON = hasStructuredContent ? try? RichContentSerializer.jsonString(from: nodes) : nil
        let referenceSnapshots: [ThoughtRepository.ReferenceSnapshot] = nodes.compactMap { node in
            guard case .reference(let noteId, let displayText, let snapshot) = node else { return nil }
            return ThoughtRepository.ReferenceSnapshot(targetId: noteId, displayText: displayText, snapshot: snapshot)
        }
        let inlineTags = InlineTagDetector.extractTags(from: content)

        // 新建会话的稳定草稿 ID 首次落库前固定，保存重试永远复用同一 ID
        if editingThoughtId == nil, newSessionThoughtId == nil {
            newSessionThoughtId = UUID()
        }
        let commitThoughtId = currentThoughtId ?? newSessionThoughtId!
        let createIfMissing = editingThoughtId == nil

        let persistedThoughtId: UUID
        do {
            let receipt = try thoughtRepository.commitEditorContent(
                thoughtId: commitThoughtId,
                content: content,
                inlineTags: inlineTags,
                richContentJSON: .some(richJSON),
                references: referenceSnapshots,
                style: styleNeedsSaving ? selectedStyle : nil,
                createIfMissing: createIfMissing)
            persistedThoughtId = receipt.thoughtId
            if currentThoughtId == nil {
                draftThoughtId = receipt.thoughtId
                didCreateThoughtInSession = true
                onCreated?(receipt.thoughtId)
                // AI 自动分类：每个草稿仅首次创建时触发一次（与 iOS 同口径）
                if !didEnqueueAIClassification,
                   ThoughtAIClassificationPolicy.isEnabled(), content.count >= 10 {
                    didEnqueueAIClassification = true
                    Task { @MainActor in
                        ThoughtOrganizationQueue.shared.enqueue(thoughtId: receipt.thoughtId)
                    }
                }
            }
            applyMoodChangeIfAny(thoughtId: persistedThoughtId)

            // 离开编辑器（notifyDataChange=true）且正文已变 → commit 已回 pending，重新排队整理
            if notifyDataChange, originalContent != content,
               let updated = try? thoughtRepository.fetchById(persistedThoughtId),
               updated.organizedStatus == "pending" {
                Task { @MainActor in
                    ThoughtOrganizationQueue.shared.enqueue(thoughtId: persistedThoughtId)
                }
            }
        } catch {
            Self.logger.error("自动保存失败：\(error.localizedDescription)")
            if notifyDataChange {
                showStatus(String(localized: "保存失败，继续编辑会自动重试"), isError: true)
            }
            return .failed
        }

        clearRecoveryRecordAfterCommit()

        // 暂存图转正（新建首次落库后 / 失败重试共用一条路径）
        if !pendingImageItems.isEmpty, !isUploadingPendingImages,
           pendingImageItems.contains(where: { $0.retryCount < 3 }) {
            startPendingImageUpload()
        }

        originalContent = content
        styleNeedsSaving = false

        if notifyDataChange {
            NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
            onSave?()
            if didCreateThoughtInSession {
                didCreateThoughtInSession = false
                showStatus(String(localized: "已记录"), isError: false)
            }
        }

        if shouldDismiss {
            closeEditor()
        }
        return .saved(persistedThoughtId)
    }

    /// 心情写入：复用 ThoughtRepository.update 的 mood 通道（commit 管线不承载心情字段）。
    /// 只在用户改动过时写一次，避免自动保存反复刷新 updatedAt。
    private func applyMoodChangeIfAny(thoughtId: UUID) {
        guard selectedMood?.rawValue != originalMoodRaw else { return }
        do {
            if let mood = selectedMood {
                _ = try thoughtRepository.update(thoughtId, mood: mood.rawValue)
            } else {
                _ = try thoughtRepository.update(thoughtId, mood: "")
            }
            originalMoodRaw = selectedMood?.rawValue
        } catch {
            Self.logger.error("保存心情失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 转为任务（Phase E，与 iOS startTaskExtraction 同管线）

    /// 触发「转为任务」：先落库（含草稿首次创建），再弹确认面板。
    /// 整篇转化（selectedText=nil）和选中文字转化共用此入口。
    private func startTaskExtraction(selectedText: String? = nil, selectedRange: NSRange? = nil) {
        guard hasContent else { return }
        // 转任务是用户主动动作：先冲刷防抖中的自动保存，保证面板拿到最新正文
        autoSaveTask?.cancel()
        autoSaveTask = nil
        guard case .saved(let thoughtId) = persistContent(shouldDismiss: false, notifyDataChange: false),
              let thought = try? thoughtRepository.fetchById(thoughtId) else {
            showStatus(String(localized: "保存未完成，暂时无法转为任务"), isError: true)
            return
        }
        // 一次性构建完整请求，避免 sheet 闭包分两步读状态导致拿到中间态
        taskExtractionRequest = MacTaskExtractionRequest(
            content: selectedText ?? thought.content,
            sourceThought: thought,
            isFromSelection: selectedText != nil,
            isAIExcluded: ThoughtAIAudience.isExcluded(thought),
            sourceRange: selectedRange
        )
    }

    /// 任务范围必须以编辑器当前的可见文本为基准：Markdown 原文中的 `**`、列表符号
    /// 与编辑器实际下划线位置并不等长，直接按 Thought.content 计算会标错字符。
    private func visibleEditorText(for thought: Thought) -> String {
        let nodes = editorNodesLoaded
            ? editorNodes
            : RichContentSerializer.nodes(
                richJSON: thought.richContentJSON,
                fallbackPlainText: thought.content
            )
        // 任务关系附件在 attributed string 中占一个 U+FFFC，但不属于正文，
        // 不能参与整篇任务的偏移计算（与 iOS visibleEditorText 同注释口径）
        return MarkdownTextView.visiblePlainText(from: nodes)
    }

    /// 删除当前想法：软删进 30 天回收站后关闭编辑器（与 iOS deleteCurrentThought 同链路）。
    /// didDeleteCurrentThought 置位让 onDisappear 兜底保存跳过，防止删除后凭内容重建一条。
    private func deleteCurrentThought() {
        guard let thoughtId = currentThoughtId else { return }
        autoSaveTask?.cancel()
        autoSaveTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        didDeleteCurrentThought = true
        // 恢复记录随删除一并清理（记录里引用的 staged 文件也删）
        let sid = sessionId
        Task { await ThoughtEditorRecoveryStore.shared.clear(sessionId: sid) }
        do {
            try thoughtRepository.delete(thoughtId)
        } catch {
            Self.logger.error("删除想法失败：\(error.localizedDescription)")
            didDeleteCurrentThought = false
            return
        }
        NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
        onDeleteThought?(thoughtId)
        closeEditor()
    }

    /// 工作台就地保存（⌘S / ⌘↩ / 点「保存」）：立即落库但不关闭右侧编辑画布
    private func saveInlineNow() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        if currentThoughtId == nil, !pendingImageItems.isEmpty {
            guard case .saved = persistContent(shouldDismiss: false, notifyDataChange: false) else { return }
        }
        if !pendingImageItems.isEmpty, !isUploadingPendingImages {
            startPendingImageUpload()
        }
        let outcome = persistContent(shouldDismiss: false, notifyDataChange: true)
        if case .saved = outcome {
            showStatus(String(localized: "已保存"), isError: false)
        }
    }

    private func copyCurrentThought() {
        let plain = visibleEditorTextIfLoaded()
        let textToCopy = plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? content : plain
        guard !textToCopy.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textToCopy, forType: .string)
        showStatus(String(localized: "已复制文字"), isError: false)
    }

    private func visibleEditorTextIfLoaded() -> String {
        let nodes = editorNodesLoaded
            ? editorNodes
            : RichContentSerializer.nodes(richJSON: initialRichJSON, fallbackPlainText: content)
        return MarkdownTextView.visiblePlainText(from: nodes)
    }

    /// 「完成」主动作：先落库并核对附件，成功才关闭；失败留在页面
    private func finishEditing() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        if currentThoughtId == nil, !pendingImageItems.isEmpty {
            // 新建想法可能尚未自动保存，先创建记录才能保存暂存照片。
            guard case .saved = persistContent(shouldDismiss: false, notifyDataChange: false) else { return }
        }
        if isUploadingPendingImages {
            finishAfterUploadCompletes = true
            return
        }
        if !pendingImageItems.isEmpty {
            finishAfterUploadCompletes = true
            startPendingImageUpload()
            return
        }
        if editingThoughtId == nil, !hasContent, !isUploadingPendingImages {
            if let ownedDraftId = draftThoughtId {
                try? thoughtRepository.delete(ownedDraftId)
                didDeleteCurrentThought = true
                didCreateThoughtInSession = false
                let sid = sessionId
                Task { await ThoughtEditorRecoveryStore.shared.clear(sessionId: sid) }
                NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                onDeleteThought?(ownedDraftId)
                onSave?()
            } else {
                skipPersistOnDisappear = true
                let sid = sessionId
                Task { await ThoughtEditorRecoveryStore.shared.clear(sessionId: sid) }
            }
            closeEditor()
            return
        }
        let outcome = persistContent(shouldDismiss: false, notifyDataChange: true)
        if outcome != .failed {
            closeEditor()
        }
    }

    /// 弹窗形态点击关闭或按 Esc：空内容直关，有未保存内容弹确认（R02-01 / R10-01 / DA2-21）
    private func requestCloseModalSheet() {
        // 新建会话（flomo 口径）：关闭即保存，写过的字永不丢；不弹「放弃」确认，
        // 也避开「2 秒自动保存已把 isDirty 清零 → 误走直接丢弃」的竞态（N-01）
        let liveText = MarkdownTextView.visiblePlainText(from: editorNodes)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if isComposingSession, hasContent || !liveText.isEmpty {
            autoSaveTask?.cancel()
            autoSaveTask = nil
            let outcome = persistContent(shouldDismiss: false, notifyDataChange: true)
            if outcome != .failed { closeEditor() } else { showModalDiscardConfirm = true }
            return
        }
        if !hasContent || !isDirty {
            discardAndCloseModalSheet()
        } else {
            showModalDiscardConfirm = true
        }
    }

    private func discardAndCloseModalSheet() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        skipPersistOnDisappear = true
        let clearId = sessionId
        Task { @MainActor in
            await ThoughtEditorRecoveryStore.shared.clear(sessionId: clearId)
        }
        closeEditor()
    }

    private func saveCompactNewDraftSnapshot() {
        guard hasContent else { return }
        let snapshotContent = content
        let snapshotStyle = selectedStyle
        let snapshotMood = selectedMood?.rawValue
        let snapshotSessionId = sessionId
        let nodes = editorNodesLoaded
            ? editorNodes
            : RichContentSerializer.nodes(richJSON: initialRichJSON, fallbackPlainText: snapshotContent)
        let hasStructuredContent = nodes.contains { node in
            if case .text = node { return false }
            return true
        } || snapshotContent != MarkdownTextView.visiblePlainText(from: nodes)
        let richJSON = hasStructuredContent ? try? RichContentSerializer.jsonString(from: nodes) : nil
        let draft = ThoughtEditorRecoveryDraft(
            sessionId: snapshotSessionId,
            thoughtId: nil,
            content: snapshotContent,
            richContentJSON: richJSON,
            stagedImageFiles: pendingImageItems.compactMap(\.stagedFileName),
            updatedAt: Date(),
            styleRaw: snapshotStyle.rawValue
        )
        Task { @MainActor in
            await ThoughtEditorRecoveryStore.shared.save(draft)
        }
    }

    // MARK: - 恢复日志

    private func scheduleRecoverySnapshot() {
        guard !isComposingIME else { return }
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await writeRecoverySnapshot()
        }
    }

    private func writeRecoverySnapshot() async {
        guard hasContent || editingThoughtId != nil else { return }
        let nodes = editorNodesLoaded
            ? editorNodes
            : RichContentSerializer.nodes(richJSON: initialRichJSON, fallbackPlainText: content)
        let hasStructuredContent = nodes.contains { node in
            if case .text = node { return false }
            return true
        } || content != MarkdownTextView.visiblePlainText(from: nodes)
        let richJSON = hasStructuredContent ? try? RichContentSerializer.jsonString(from: nodes) : nil
        let draft = ThoughtEditorRecoveryDraft(
            sessionId: sessionId,
            thoughtId: currentThoughtId,
            content: content,
            richContentJSON: richJSON,
            stagedImageFiles: pendingImageItems.compactMap(\.stagedFileName),
            updatedAt: Date(),
            styleRaw: selectedStyle.rawValue)
        await ThoughtEditorRecoveryStore.shared.save(draft)
    }

    private func clearRecoveryRecordAfterCommit() {
        guard pendingImageItems.isEmpty else { return }
        recoveryTask?.cancel()
        recoveryTask = nil
        let sid = sessionId
        Task { await ThoughtEditorRecoveryStore.shared.clear(sessionId: sid) }
    }

    private func restoreRecoverableDraft(_ draft: ThoughtEditorRecoveryDraft) {
        recoverableDraft = nil
        content = draft.content
        originalContent = draft.content
        if let styleRaw = draft.styleRaw {
            selectedStyle = ThoughtStyle(storedValue: styleRaw)
            styleNeedsSaving = true
        }
        if draft.richContentJSON != nil {
            initialRichJSON = draft.richContentJSON
        }
        editorNodesLoaded = false
        voiceRetryTask?.cancel()
        voiceRetryTask = nil
        voiceNoticeMode = nil
        editorReloadToken += 1
        // 旧记录由当前会话接管身份（staged 图片保留给新记录引用）
        let oldSessionId = draft.sessionId
        Task { await ThoughtEditorRecoveryStore.shared.clear(sessionId: oldSessionId) }
        Task { @MainActor in
            var restored: [MacPendingImageItem] = []
            for file in draft.stagedImageFiles {
                if let data = await ThoughtEditorRecoveryStore.shared.stagedImageData(file),
                   let image = UIImage(data: data) {
                    let preview = await AttachmentFileManager.previewImageInBackground(image, maxDimension: 1024)
                    if let preview {
                        restored.append(MacPendingImageItem(data: data, preview: preview, stagedFileName: file))
                        continue
                    }
                }
                await ThoughtEditorRecoveryStore.shared.removeStagedImage(file)
            }
            pendingImageItems.append(contentsOf: restored)
            scheduleRecoverySnapshot()
        }
    }

    private func discardRecoverableDraft(_ draft: ThoughtEditorRecoveryDraft) {
        recoverableDraft = nil
        let sid = draft.sessionId
        let files = draft.stagedImageFiles
        Task {
            let store = ThoughtEditorRecoveryStore.shared
            await store.clear(sessionId: sid)
            for file in files {
                await store.removeStagedImage(file)
            }
        }
    }

    // MARK: - 暂存图转正（与 iOS startPendingImageUpload 同链路）

    private func startPendingImageUpload() {
        let retryable = pendingImageItems.filter { $0.retryCount < 3 }
        guard !retryable.isEmpty,
              let thoughtId = currentThoughtId,
              let thought = try? thoughtRepository.fetchById(thoughtId) else {
            if finishAfterUploadCompletes {
                finishAfterUploadCompletes = false
                if !pendingImageItems.isEmpty {
                    showStatus(String(localized: "图片保存失败，请重试或删除后再退出"), isError: true)
                }
            }
            return
        }
        pendingImageItems = []
        isUploadingPendingImages = true
        Task { @MainActor in
            var failed: [MacPendingImageItem] = []
            for var item in retryable {
                do {
                    _ = try await thoughtRepository.addAttachment(imageData: item.data, to: thought, sourceType: "filePicker")
                    if let staged = item.stagedFileName {
                        await ThoughtEditorRecoveryStore.shared.removeStagedImage(staged)
                        item.stagedFileName = nil
                    }
                } catch {
                    Self.logger.error("保存图片失败：\(error.localizedDescription)")
                    item.retryCount += 1
                    failed.append(item)
                }
            }
            if !failed.isEmpty {
                pendingImageItems.append(contentsOf: failed)
            }
            refreshEditingAttachments()
            isUploadingPendingImages = false
            if !failed.isEmpty {
                showStatus(
                    failed.allSatisfy { $0.retryCount >= 3 }
                        ? String(localized: "图片保存失败，请重试或删除后再退出")
                        : String(localized: "有 \(failed.count) 张图片未保存成功，稍后自动重试"),
                    isError: true)
            }
            if finishAfterUploadCompletes {
                finishAfterUploadCompletes = false
                if pendingImageItems.isEmpty {
                    finishEditing()
                } else {
                    showStatus(String(localized: "图片尚未保存成功，请重试或删除后再退出"), isError: true)
                }
            }
        }
    }

    // MARK: - 加载编辑数据

    /// onAppear 可重入标志：macOS 14 SwiftUI 的 onAppear 会在同一视图上二次触发
    /// （IME 自检 harness 实测复现）。loadEditingData 会整体重写
    /// content / initialRichJSON / selectedStyle——编辑会话中途重跑等于用打开时
    /// 快照回滚宿主状态，是组字事故的帮凶；一个会话只允许加载一次。
    @State private var didLoadEditingData = false

    private func loadEditingData() {
        guard !didLoadEditingData else { return }
        didLoadEditingData = true
        guard let thoughtId = editingThoughtId else {
            // 新建会话查孤儿草稿（从未落库就被杀的会话）
            Task { @MainActor in
                let orphans = await ThoughtEditorRecoveryStore.shared.orphanDrafts()
                guard let latest = orphans.first,
                      content.isEmpty, pendingImageItems.isEmpty else { return }
                recoverableDraft = latest
            }
            return
        }
        do {
            let repo = ThoughtRepository()
            guard let thought = try repo.fetchById(thoughtId) ?? repo.fetchByIdInternal(thoughtId) else {
                return
            }
            content = thought.content
            initialRichJSON = thought.richContentJSON
            selectedStyle = thought.appearanceStyle
            selectedMood = ThoughtMoodType(from: thought.mood)
            originalMoodRaw = thought.mood
            originalContent = thought.content
            editingAttachments = thought.sortedAttachments.map { attachment in
                ThoughtAttachmentGridItem(
                    id: attachment.id,
                    objectID: attachment.objectID,
                    thumbnailFileName: attachment.thumbnailFileName,
                    thumbnailData: attachment.thumbnailData)
            }
            // 查该想法的未提交修改：恢复记录比实体新才提示
            let entityUpdatedAt = thought.updatedAt
            Task { @MainActor in
                let drafts = await ThoughtEditorRecoveryStore.shared.drafts(forThoughtId: thoughtId)
                guard let latest = drafts.first,
                      latest.updatedAt > entityUpdatedAt,
                      content == thought.content else { return }
                recoverableDraft = latest
            }
        } catch {
            Self.logger.error("加载编辑数据失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 图片附件

    /// 展示层快照（与 iOS paperPhotoSources 同口径）
    private var paperPhotoSources: [ThoughtPaperPhotoSource] {
        let saved = editingAttachments.map {
            ThoughtPaperPhotoSource(
                id: $0.id,
                thumbnailData: $0.thumbnailData,
                fileName: $0.thumbnailFileName,
                thoughtId: currentThoughtId)
        }
        let pending = pendingImageItems.map {
            ThoughtPaperPhotoSource(
                id: $0.id,
                image: $0.preview,
                status: $0.retryCount > 0 ? .failed : .ready)
        }
        return saved + pending
    }

    /// 文件选择器回调：统一走 ingestImageDatas（已保存正文直接入库，新建正文暂存落盘）
    private func loadSelectedImageFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var rawDatas: [Data] = []
        for url in urls {
            // 沙盒外文件需要安全作用域访问；fileImporter 给出的 URL 按此约定读取
            let didStart = url.startAccessingSecurityScopedResource()
            defer {
                if didStart { url.stopAccessingSecurityScopedResource() }
            }
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                rawDatas.append(data)
            }
        }
        guard !rawDatas.isEmpty else {
            showStatus(String(localized: "无法读取所选图片"), isError: true)
            return
        }
        ingestImageDatas(rawDatas, sourceType: "filePicker")
    }

    private func handlePastedImages(_ datas: [Data]) {
        ingestImageDatas(datas, sourceType: "paste")
    }

    private func ingestImageDatas(_ rawDatas: [Data], sourceType: String) {
        let remaining = remainingAttachmentSlots
        guard remaining > 0 else {
            showStatus(String(localized: "最多可添加 9 张图片"), isError: true)
            return
        }
        let accepted = Array(rawDatas.prefix(remaining))
        let overflowCount = rawDatas.count - accepted.count

        Task { @MainActor in
            var loaded: [(Data, UIImage)] = []
            for data in accepted {
                guard let image = UIImage(data: data) else { continue }
                // macOS 压缩管线在转正时统一执行（processRawImageData），此处仅取展示预览
                let preview = (await AttachmentFileManager.previewImageInBackground(
                    image, maxDimension: 1024)) ?? image
                loaded.append((data, preview))
            }
            guard !loaded.isEmpty else {
                showStatus(String(localized: "无法读取所选图片"), isError: true)
                return
            }

            if let thoughtId = currentThoughtId,
               let thought = try? thoughtRepository.fetchById(thoughtId) {
                var successCount = 0
                for (data, _) in loaded {
                    do {
                        _ = try await thoughtRepository.addAttachment(
                            imageData: data, to: thought, sourceType: sourceType)
                        successCount += 1
                    } catch {
                        Self.logger.error("添加附件失败：\(error.localizedDescription)")
                    }
                }
                refreshEditingAttachments()
                if successCount < loaded.count {
                    showStatus(String(localized: "有 \(loaded.count - successCount) 张图片未保存成功"), isError: true)
                } else {
                    notifyImageIngested(count: successCount, overflowCount: overflowCount, sourceType: sourceType)
                }
            } else {
                for (data, preview) in loaded {
                    let stagedName = UUID().uuidString + ".jpg"
                    await ThoughtEditorRecoveryStore.shared.writeStagedImage(data, fileName: stagedName)
                    pendingImageItems.append(
                        MacPendingImageItem(data: data, preview: preview, stagedFileName: stagedName))
                }
                notifyImageIngested(count: loaded.count, overflowCount: overflowCount, sourceType: sourceType)
            }
        }
    }

    private func notifyImageIngested(count: Int, overflowCount: Int, sourceType: String) {
        if overflowCount > 0 {
            showStatus(String(localized: "已添加 \(count) 张图片（最多 9 张）"), isError: false)
        } else if sourceType == "paste" {
            let msg = count > 1
                ? String(localized: "已粘贴 \(count) 张图片")
                : String(localized: "已粘贴图片")
            showStatus(msg, isError: false)
        }
    }

    private func openPaperPhoto(_ id: UUID) {
        if let index = editingAttachments.firstIndex(where: { $0.id == id }) {
            galleryStartIndex = index
            showAttachmentGallery = true
        } else if let item = pendingImageItems.first(where: { $0.id == id }), item.retryCount > 0 {
            retryPendingImage(item)
        }
    }

    private func removePaperPhoto(_ id: UUID) {
        if let item = editingAttachments.first(where: { $0.id == id }) {
            deleteEditingAttachment(item.objectID)
        } else if let item = pendingImageItems.first(where: { $0.id == id }) {
            removePendingImage(item)
        }
    }

    private func removePendingImage(_ item: MacPendingImageItem) {
        pendingImageItems.removeAll { $0.id == item.id }
        if let staged = item.stagedFileName {
            Task { await ThoughtEditorRecoveryStore.shared.removeStagedImage(staged) }
        }
    }

    private func retryPendingImage(_ item: MacPendingImageItem) {
        guard let index = pendingImageItems.firstIndex(where: { $0.id == item.id }) else { return }
        pendingImageItems[index].retryCount = 0
        if !isUploadingPendingImages {
            startPendingImageUpload()
        }
    }

    private func refreshEditingAttachments() {
        guard let thoughtId = currentThoughtId else { return }
        let thought = (try? thoughtRepository.fetchById(thoughtId))
            ?? (try? thoughtRepository.fetchByIdInternal(thoughtId))
        guard let thought else { return }
        editingAttachments = thought.sortedAttachments.map { attachment in
            ThoughtAttachmentGridItem(
                id: attachment.id,
                objectID: attachment.objectID,
                thumbnailFileName: attachment.thumbnailFileName,
                thumbnailData: attachment.thumbnailData)
        }
    }

    private func deleteEditingAttachment(_ objectID: NSManagedObjectID) {
        do {
            try thoughtRepository.deleteAttachment(with: objectID)
            refreshEditingAttachments()
        } catch {
            Self.logger.error("删除附件失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - MacTaskExtractionRequest

/// 转任务面板所需参数（content + sourceThought 一次性确定，避免 sheet 闭包读到中间态；
/// 与 iOS ThoughtEditorView.TaskExtractionRequest 同结构）
private struct MacTaskExtractionRequest: Identifiable {
    let id = UUID()
    let content: String
    let sourceThought: Thought
    let isFromSelection: Bool
    let isAIExcluded: Bool
    let sourceRange: NSRange?
}

// MARK: - MacPendingImageItem

/// 暂存图（Mac）：data 是持久化来源，preview 仅用于缩略条展示；
/// stagedFileName 指向本机恢复目录的原图副本（落库失败不丢原图）。
/// iOS 版 PendingImageItem 定义在 UIKit 守卫内，Mac 端按同一字段重新声明。
private struct MacPendingImageItem: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let preview: UIImage
    var stagedFileName: String?
    var retryCount: Int = 0

    init(data: Data, preview: UIImage, stagedFileName: String? = nil) {
        self.data = data
        self.preview = preview
        self.stagedFileName = stagedFileName
    }

    static func == (lhs: MacPendingImageItem, rhs: MacPendingImageItem) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - MacThoughtEditorHeader（克制纸本编辑顶栏，与正文画布分结构体隔离体量）

private struct MacThoughtEditorHeader: View {
    let dateText: String
    let isArchived: Bool
    let isDirty: Bool
    let isInlineWorkspace: Bool
    let isComposingSession: Bool
    @Binding var showFormatToolbar: Bool
    @Binding var selectedMood: ThoughtMoodType?
    let selectedStyle: ThoughtStyle
    let canManageThought: Bool
    let canArchiveThought: Bool
    let onSelectMood: (ThoughtMoodType?) -> Void
    let onOpenStyle: () -> Void
    let onPickImage: () -> Void
    let onAction: (MarkdownEditorAction) -> Void
    let onVoiceInput: () -> Void
    let onSaveOrDone: () -> Void
    let onClose: (() -> Void)?
    let onArchive: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle()
                                .fill(Color.holoToolText.opacity(0.06))
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .holoHover()
                .keyboardShortcut(.cancelAction)
                .help(String(localized: "关闭 (Esc)"))
                .accessibilityLabel(String(localized: "关闭"))
                .accessibilityIdentifier("mac.thoughtEditor.closeButton")
            }

            Text(dateText)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundColor(.holoToolTextSecondary)
                .lineLimit(1)

            if isArchived {
                Text(String(localized: "已归档"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.holoTextPlaceholder)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.holoToolText.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }

            if isInlineWorkspace {
                Text(isDirty ? String(localized: "· 未保存") : String(localized: "· 已保存"))
                    .font(.system(size: 11.5))
                    .foregroundColor(isDirty ? .holoToolAction : .holoTextPlaceholder)
            }

            Spacer(minLength: 12)

            // 心情选择器
            Menu {
                Button {
                    onSelectMood(nil)
                } label: {
                    if selectedMood == nil {
                        Label(String(localized: "无"), systemImage: "checkmark")
                    } else {
                        Text(String(localized: "无"))
                    }
                }
                Divider()
                ForEach(ThoughtMoodType.allCases, id: \.self) { mood in
                    Button {
                        onSelectMood(mood)
                    } label: {
                        if selectedMood == mood {
                            Label("\(mood.emoji) \(mood.displayName)", systemImage: "checkmark")
                        } else {
                            Text("\(mood.emoji) \(mood.displayName)")
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    if let mood = selectedMood {
                        Text(mood.emoji)
                        Text(mood.displayName)
                            .font(.system(size: 12))
                            .foregroundColor(.holoToolTextSecondary)
                    } else {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .holoHover()
            .help(String(localized: "心情"))

            // 纸张样式
            Button(action: onOpenStyle) {
                HStack(spacing: 4) {
                    ThoughtStyleSignature(style: selectedStyle)
                    if selectedStyle != .plain {
                        Text(selectedStyle.title)
                            .font(.system(size: 12))
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .holoHover()
            .help(String(localized: "纸张样式"))

            // 插图
            Button(action: onPickImage) {
                Image(systemName: "photo")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .holoHover()
            .help(String(localized: "插入图片"))

            // 语音输入
            Button(action: onVoiceInput) {
                Image(systemName: "mic")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .holoHover()
            .help(String(localized: "语音输入"))
            .accessibilityLabel(String(localized: "语音输入"))
            .accessibilityIdentifier("mac.thoughtEditor.voiceButton")

            // Aa 格式工具条开关
            Button {
                withAnimation(HoloAnimation.quick) {
                    showFormatToolbar.toggle()
                }
            } label: {
                Text("Aa")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(showFormatToolbar ? .holoToolAction : .holoToolTextSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(showFormatToolbar ? Color.holoToolAction.opacity(0.12) : .clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .holoHover()
            .help(showFormatToolbar ? String(localized: "收起格式工具栏") : String(localized: "展开格式工具栏"))

            // 保存 / 完成
            Button(action: onSaveOrDone) {
                let buttonTitle = isInlineWorkspace
                    ? String(localized: "保存")
                    : (isComposingSession ? String(localized: "记录") : String(localized: "完成"))
                let emphasize = !isInlineWorkspace || isDirty
                Text(buttonTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(emphasize ? .holoToolOnAction : .holoToolTextSecondary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(
                        Capsule().fill(emphasize ? Color.holoToolAction : Color.holoToolText.opacity(0.06))
                    )
            }
            .buttonStyle(.plain)
            .holoHover()
            .keyboardShortcut(.return, modifiers: .command)
            .help(isInlineWorkspace ? String(localized: "立即保存 (⌘S / ⌘↩)") : String(localized: "完成 (⌘↩)"))

            // 更多动作
            Menu {
                Button {
                    onAction(.insertTriggerCharacter("#"))
                } label: {
                    Label(String(localized: "插入 # 标签"), systemImage: "number")
                }
                Button {
                    onAction(.insertTriggerCharacter("@"))
                } label: {
                    Label(String(localized: "插入 @ 引用"), systemImage: "at")
                }
                Button {
                    onAction(.clearFormatting)
                } label: {
                    Label(String(localized: "清除格式（⌘\\）"), systemImage: "textformat")
                }
                Divider()
                Button {
                    onAction(.convertToTask)
                } label: {
                    Label(String(localized: "转为任务"), systemImage: "checklist")
                }
                .accessibilityIdentifier("mac.thought.convertToTask")

                Button(action: onCopy) {
                    Label(String(localized: "复制文字"), systemImage: "doc.on.doc")
                }

                if canArchiveThought {
                    Button(action: onArchive) {
                        Label(
                            isArchived ? String(localized: "移出归档") : String(localized: "归档"),
                            systemImage: "archivebox"
                        )
                    }
                }

                if canManageThought {
                    Divider()
                    Button(role: .destructive, action: onDelete) {
                        Label(String(localized: "删除想法"), systemImage: "trash")
                    }
                    .accessibilityIdentifier("mac.thought.deleteThoughtMenuItem")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .holoHover()
            .accessibilityLabel(String(localized: "更多操作"))
        }
        .padding(.horizontal, 18)
        .frame(height: 46)
        .background(Color.holoToolBackground)
        .overlay(alignment: .bottom) {
            HoloHairlineDivider()
        }
    }
}

// MARK: - MacThoughtCompactFooterBar（flomo 风格紧凑输入框底部单行工具栏）

private struct MacThoughtCompactFooterBar: View {
    let isEditingExisting: Bool
    let characterCount: Int
    let canSubmit: Bool
    @Binding var showFormatToolbar: Bool
    @Binding var selectedMood: ThoughtMoodType?
    let selectedStyle: ThoughtStyle
    let onAction: (MarkdownEditorAction) -> Void
    let onPickImage: () -> Void
    let onOpenStyle: () -> Void
    let onSelectMood: (ThoughtMoodType?) -> Void
    let onVoiceInput: () -> Void
    let onCancel: () -> Void
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            iconButton("number", help: String(localized: "插入 # 标签")) {
                onAction(.insertTriggerCharacter("#"))
            }
            iconButton("photo", help: String(localized: "插入图片")) {
                onPickImage()
            }
            iconButton("mic", help: String(localized: "语音输入")) {
                onVoiceInput()
            }
            .accessibilityIdentifier("mac.thoughtCompact.voiceButton")
            Button(action: onOpenStyle) {
                HStack(spacing: 3) {
                    ThoughtStyleSignature(style: selectedStyle)
                    if selectedStyle != .plain {
                        Text(selectedStyle.title)
                            .font(.system(size: 11))
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .holoHover()
            .help(String(localized: "纸张样式"))

            divider

            Button {
                withAnimation(HoloAnimation.quick) {
                    showFormatToolbar.toggle()
                }
            } label: {
                Text("Aa")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(showFormatToolbar ? .holoToolAction : .holoToolTextSecondary)
                    .frame(width: 28, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(showFormatToolbar ? Color.holoToolAction.opacity(0.12) : .clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .holoHover()
            .help(showFormatToolbar ? String(localized: "收起格式条") : String(localized: "展开格式条"))

            iconButton("list.bullet", help: String(localized: "无序列表")) {
                onAction(.insertUnorderedList)
            }
            iconButton("list.number", help: String(localized: "有序列表")) {
                onAction(.insertOrderedList)
            }

            divider

            iconButton("at", help: String(localized: "引用想法")) {
                onAction(.insertTriggerCharacter("@"))
            }

            Menu {
                Button {
                    onSelectMood(nil)
                } label: {
                    if selectedMood == nil {
                        Label(String(localized: "无"), systemImage: "checkmark")
                    } else {
                        Text(String(localized: "无"))
                    }
                }
                Divider()
                ForEach(ThoughtMoodType.allCases, id: \.self) { mood in
                    Button {
                        onSelectMood(mood)
                    } label: {
                        if selectedMood == mood {
                            Label("\(mood.emoji) \(mood.displayName)", systemImage: "checkmark")
                        } else {
                            Text("\(mood.emoji) \(mood.displayName)")
                        }
                    }
                }
            } label: {
                Group {
                    if let mood = selectedMood {
                        Text(mood.emoji)
                            .font(.system(size: 13))
                    } else {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .holoHover()
            .help(String(localized: "心情"))

            Spacer(minLength: 8)

            if isEditingExisting {
                Button(action: onCancel) {
                    Text(String(localized: "取消"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                }
                .buttonStyle(.plain)
                .holoHover()
                .help(String(localized: "放弃修改 (Esc)"))

                Button(action: onSubmit) {
                    Text(String(localized: "保存 ⌘↩"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.holoToolOnAction)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.holoToolAction)
                        )
                }
                .buttonStyle(.plain)
                .holoHover()
                .keyboardShortcut(.return, modifiers: .command)
                .help(String(localized: "保存修改 (⌘↩)"))
            } else {
                if characterCount > 0 {
                    Text("\(characterCount)")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundColor(.holoTextPlaceholder)
                        .padding(.trailing, 4)
                }

                Button(action: onSubmit) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(canSubmit ? .holoToolOnAction : .holoTextPlaceholder)
                        .frame(width: 38, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(canSubmit ? Color.holoToolAction : Color.holoToolText.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)
                .holoHover()
                .disabled(!canSubmit)
                .keyboardShortcut(.return, modifiers: .command)
                .help(String(localized: "记录想法 (⌘↩)"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func iconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .holoHover()
        .help(help)
    }

    private var divider: some View {
        Color.holoToolBorder.opacity(0.7)
            .frame(width: 0.5, height: 14)
            .padding(.horizontal, 3)
    }
}

private extension MacThoughtEditorView {
    enum MacEditorUnifiedSheet: Identifiable {
        case stylePicker
        case attachmentGallery
        case voiceInput
        case taskExtraction(MacTaskExtractionRequest)

        var id: String {
            switch self {
            case .stylePicker: return "stylePicker"
            case .attachmentGallery: return "attachmentGallery"
            case .voiceInput: return "voiceInput"
            case .taskExtraction(let req): return "taskExtraction-\(req.id)"
            }
        }
    }

    var unifiedEditorSheetBinding: Binding<MacEditorUnifiedSheet?> {
        Binding(
            get: {
                if showStylePicker { return .stylePicker }
                if showAttachmentGallery { return .attachmentGallery }
                if showVoiceInput { return .voiceInput }
                if let req = taskExtractionRequest { return .taskExtraction(req) }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showStylePicker { showStylePicker = false; return }
                if showAttachmentGallery { showAttachmentGallery = false; return }
                if showVoiceInput { showVoiceInput = false; return }
                if taskExtractionRequest != nil { taskExtractionRequest = nil; return }
            }
        )
    }

    /// 与 iOS ThoughtEditorView 同口径：直出正文不弹中间确认页，底部保留可展开原文对照条
    @ViewBuilder
    var voiceInputSheet: some View {
        let aiExcluded = currentThoughtObject.map { ThoughtAIAudience.isExcluded($0) } ?? false
        let contextHint = currentVoiceContextHint
        // 常规想法默认全开自动精修；仅被排除出 AI 的想法直出原文。
        if !aiExcluded {
            VoiceInputSheet(
                thoughtReview: true,
                autoSubmitOnComplete: true,
                speechProvider: SpeechRecognitionProviderFactory.makeConfiguredProvider(source: .thought),
                postProcessor: ThoughtVoiceSummaryProcessor(contextHint: contextHint),
                contextHint: contextHint
            ) { draft in
                pendingVoiceTranscriptToInsert = draft
                showVoiceInput = false
            }
        } else {
            VoiceInputSheet(
                thoughtReview: true,
                autoSubmitOnComplete: true,
                speechProvider: SpeechRecognitionProviderFactory.makeConfiguredProvider(source: .thought),
                contextHint: contextHint,
                transcriptFormatter: { transcript in
                    ThoughtVoiceTranscriptInsertion.makeInsertionText(
                        transcript: transcript,
                        currentContent: content,
                        selectedRange: NSRange(location: content.count, length: 0)
                    )
                }
            ) { draft in
                pendingVoiceTranscriptToInsert = draft
                showVoiceInput = false
            }
        }
    }

    private var currentVoiceContextHint: String? {
        ThoughtVoiceContextBuilder.build(
            currentContent: content,
            tags: thoughtRepository.fetchUserRecognizedTagNames(limit: 15)
        )
    }

    private func copyVoiceAlternate(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let message: String
        if case .restored = voiceNoticeMode {
            message = String(localized: "已复制整理稿")
        } else {
            message = String(localized: "已复制转写原文")
        }
        showStatus(message, isError: false)
    }

    private func retryVoiceSummary() {
        guard case .summaryFailed(let originalText, false) = voiceNoticeMode else { return }
        voiceNoticeMode = .summaryFailed(originalText: originalText, isRetrying: true)
        let contextHint = currentVoiceContextHint
        voiceRetryTask?.cancel()
        voiceRetryTask = Task { @MainActor in
            do {
                let processor = ThoughtVoiceSummaryProcessor(contextHint: contextHint)
                let polished = try await processor.process(originalText)
                guard !Task.isCancelled else { return }
                let formatted = ThoughtVoiceTranscriptInsertion.makeInsertionText(
                    transcript: polished,
                    currentContent: content,
                    selectedRange: NSRange(location: content.count, length: 0)
                )
                pendingEditorAction = .replaceVoiceTranscriptWithPolished(formatted)
            } catch {
                guard !Task.isCancelled else { return }
                voiceNoticeMode = .summaryFailed(originalText: originalText, isRetrying: false)
                showStatus(String(localized: "整理仍未完成，原文已保留"), isError: true)
            }
        }
    }

    /// sheet 完全收起后再把转写交给编辑器（与 iOS 一致：dismiss 与数据处理解耦）
    func insertPendingVoiceTranscript() {
        guard let draft = pendingVoiceTranscriptToInsert else { return }
        pendingVoiceTranscriptToInsert = nil
        DispatchQueue.main.async {
            pendingEditorAction = .insertVoiceTranscript(draft)
        }
    }

    @ViewBuilder
    func unifiedEditorSheetContent(_ sheet: MacEditorUnifiedSheet) -> some View {
        switch sheet {
        case .stylePicker:
            ThoughtStylePicker(
                style: selectedStyle,
                content: content,
                photoCount: editingAttachments.count + pendingImageItems.count,
                createdAt: currentThoughtObject?.createdAt ?? Date(),
                nodes: editorNodesLoaded ? editorNodes : nil,
                photos: paperPhotoSources
            ) { style in
                guard selectedStyle != style else { return }
                selectedStyle = style
                styleNeedsSaving = true
                scheduleAutoSave()
                scheduleRecoverySnapshot()
            }
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .attachmentGallery:
            if let thought = currentThoughtObject {
                ThoughtGalleryView(
                    attachments: thought.sortedAttachments,
                    startIndex: galleryStartIndex)
                    .frame(minWidth: 640, minHeight: 520)
            }
        case .voiceInput:
            voiceInputSheet
        case .taskExtraction(let request):
            ThoughtTaskExtractionSheet(
                content: request.content,
                sourceThought: request.sourceThought,
                isFromSelection: request.isFromSelection,
                isAIExcluded: request.isAIExcluded,
                visibleSourceText: visibleEditorText(for: request.sourceThought),
                sourceRange: request.sourceRange,
                onDismiss: { taskExtractionRequest = nil },
                onCreated: { createdTasks in
                    taskExtractionRequest = nil
                    let insertions = createdTasks.compactMap { task -> TaskMarkInsertion? in
                        guard let sourceRange = task.sourceRange else { return nil }
                        return TaskMarkInsertion(
                            taskId: task.id,
                            displayText: task.title,
                            sourceRange: sourceRange
                        )
                    }
                    if !insertions.isEmpty {
                        pendingEditorAction = .insertTaskMarks(insertions)
                    }
                    NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                })
                .frame(minWidth: 480, minHeight: 540)
        }
    }
}
