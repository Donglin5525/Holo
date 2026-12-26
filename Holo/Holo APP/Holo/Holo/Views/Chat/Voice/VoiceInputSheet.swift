//
//  VoiceInputSheet.swift
//  Holo
//
//  HoloAI 语音输入底部卡片
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

struct VoiceResultConfig: Equatable {
    var title: String = String(localized: "识别结果")
    var subtitle: String? = nil
    var warningSubtitle: String? = nil
    var showsOriginalToggle: Bool = false
}

struct VoiceInputSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel: VoiceInputViewModel
    @ObservedObject private var entitlementState = HoloEntitlementState.shared
    @State private var showReRecordConfirm = false
    @State private var didAutoSubmit = false

    let readySubtitle: String
    let submitButtonTitle: String
    let resultConfig: VoiceResultConfig?
    private let thoughtReview: Bool
    private let autoSubmitOnComplete: Bool
    private let onSubmitDraft: (VoiceTranscriptSubmission) -> Void

    init(
        speechProvider: SpeechRecognitionProvider = MockSpeechRecognitionProvider(),
        recordingService: VoiceRecordingServiceProviding? = nil,
        maximumDuration: TimeInterval? = nil,
        readySubtitle: String = String(localized: "确认后再发送给 HoloAI"),
        submitButtonTitle: String = String(localized: "发送"),
        resultConfig: VoiceResultConfig? = nil,
        postProcessor: (any VoiceTranscriptPostProcessing)? = nil,
        contextHint: String? = nil,
        transcriptFormatter: @escaping (String) -> String = { $0 },
        onSendTranscript: @escaping (String) -> Void
    ) {
        self.init(
            thoughtReview: false,
            autoSubmitOnComplete: false,
            speechProvider: speechProvider,
            recordingService: recordingService,
            maximumDuration: maximumDuration,
            readySubtitle: readySubtitle,
            submitButtonTitle: submitButtonTitle,
            resultConfig: resultConfig,
            postProcessor: postProcessor,
            contextHint: contextHint,
            transcriptFormatter: transcriptFormatter
        ) { draft in
            onSendTranscript(draft.text)
        }
    }

    init(
        thoughtReview: Bool,
        autoSubmitOnComplete: Bool = false,
        speechProvider: SpeechRecognitionProvider,
        recordingService: VoiceRecordingServiceProviding? = nil,
        maximumDuration: TimeInterval? = nil,
        readySubtitle: String = String(localized: "确认后插入到想法内容"),
        submitButtonTitle: String = String(localized: "插入"),
        resultConfig: VoiceResultConfig? = nil,
        postProcessor: (any VoiceTranscriptPostProcessing)? = nil,
        contextHint: String? = nil,
        transcriptFormatter: @escaping (String) -> String = { $0 },
        onSubmitDraft: @escaping (VoiceTranscriptSubmission) -> Void
    ) {
        _viewModel = StateObject(
            wrappedValue: VoiceInputViewModel(
                speechProvider: speechProvider,
                recordingService: recordingService,
                maximumDuration: maximumDuration,
                postProcessor: postProcessor,
                contextHint: contextHint,
                autoSubmitOnComplete: autoSubmitOnComplete,
                transcriptFormatter: transcriptFormatter
            )
        )
        self.readySubtitle = readySubtitle
        self.submitButtonTitle = submitButtonTitle
        self.resultConfig = resultConfig
        self.thoughtReview = thoughtReview
        self.autoSubmitOnComplete = autoSubmitOnComplete
        self.onSubmitDraft = onSubmitDraft
    }

    var body: some View {
        sheetContent
        .frame(maxWidth: .infinity)
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 320)
        #endif
        .background((usesThoughtPalette ? Color.holoToolBackground : Color.holoBackground).ignoresSafeArea())
        .interactiveDismissDisabled(
            viewModel.state == .recording ||
            (!autoSubmitOnComplete && isTranscriptReady && !viewModel.editableTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        )
        .holoBottomConfirm(
            isPresented: $showReRecordConfirm,
            title: String(localized: "重录会覆盖当前已识别的文字，确定重录吗？"),
            confirmTitle: String(localized: "重新录制")
        ) {
            HapticManager.selection()
            viewModel.reRecord()
        }
        // 内容会超出现在的高度：补全屏档，底部不再被切掉
        .presentationDetents([.height(preferredSheetHeight), .medium, .large])
        .presentationDragIndicator(.hidden)
        .task {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
            if viewModel.requiresConsentBeforeRecording {
                guard HoloAIModuleSettings.isCaptureAndVoiceAIEnabled else {
                    HoloToastCenter.shared.show(
                        String(localized: "已在 HoloAI 设置中关闭快捷输入与语音识别，可在 HoloAI 设置中开启"),
                        type: .info
                    )
                    dismiss()
                    return
                }
                let granted = await HoloAIConsentCoordinator.shared.ensureConsent()
                guard granted else {
                    dismiss()
                    return
                }
            }
            await viewModel.startRecording()
        }
        .onDisappear {
            viewModel.cleanupAfterDismiss()
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
        }
        .onChange(of: scenePhase) { _, newPhase in
            viewModel.handleScenePhaseChange(newPhase)
        }
        .onChange(of: viewModel.state) { _, newState in
            handleStateFeedback(newState)
            if autoSubmitOnComplete,
               case .transcriptReady(let text) = newState,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !didAutoSubmit {
                didAutoSubmit = true
                submit()
                return
            }
            if case .failed(.serverMessage(let msg)) = newState,
               msg == HoloAIDataProcessingConsent.requiredMessage {
                Task { @MainActor in
                    if await HoloAIConsentCoordinator.shared.ensureConsent() {
                        viewModel.retryTranscription()
                    }
                }
            }
        }
    }

    private var usesThoughtPalette: Bool {
        thoughtReview || autoSubmitOnComplete
    }

    @ViewBuilder
    private var sheetContent: some View {
        standardSheet
    }

    private var standardSheet: some View {
        VStack(spacing: isTranscriptReady ? 14 : 18) {
            #if !os(macOS)
            Capsule()
                .fill(Color.holoTextSecondary.opacity(0.24))
                .frame(width: 36, height: 4)
                .padding(.top, 8)
            #else
            Spacer().frame(height: 10)
            #endif

            if isTranscriptReady && !autoSubmitOnComplete {
                transcriptReadyHeader
            } else {
                header
                RecordingWaveformView(
                    recordingService: viewModel.recordingService,
                    isRecording: viewModel.state == .recording,
                    isFrozen: viewModel.state == .paused || viewModel.state == .interrupted,
                    isLoading: viewModel.state == .transcribing || isSummarizing
                )
                .padding(.horizontal, 8)

                if !autoSubmitOnComplete,
                   (viewModel.state == .recording || viewModel.state == .paused),
                   !viewModel.liveTranscript.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 0) {
                                Text(viewModel.liveTranscript)
                                    .font(.system(size: 14))
                                    .foregroundColor(.holoToolTextSecondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                                Color.clear
                                    .frame(height: 1)
                                    .id("liveTranscriptBottom")
                            }
                        }
                        .frame(maxHeight: 68)
                        .padding(.horizontal, 12)
                        .onChange(of: viewModel.liveTranscript) { _, _ in
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo("liveTranscriptBottom", anchor: .bottom)
                            }
                        }
                    }
                }
            }

            content

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
    }

    /// 识别完成态紧凑顶栏：去大图标居中仪式感，左标题 + 右轻量重录/原文切换
    private var transcriptReadyHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoToolText)
                if let notice = viewModel.summaryNotice, !notice.isEmpty {
                    Text(notice)
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                }
            }

            Spacer(minLength: 0)

            if resultConfig?.showsOriginalToggle == true && viewModel.originalTranscript != nil {
                if viewModel.transcriptDisplayMode == .summary {
                    Button("查看原文") {
                        HapticManager.selection()
                        viewModel.showOriginalTranscript()
                    }
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .buttonStyle(.plain)
                } else if viewModel.summaryTranscript != nil {
                    Button("还原总结") {
                        HapticManager.selection()
                        viewModel.restoreSummaryTranscript()
                    }
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .buttonStyle(.plain)
                }
            }

            Button("重录") {
                if viewModel.editableTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HapticManager.selection()
                    viewModel.reRecord()
                } else {
                    showReRecordConfirm = true
                }
            }
            .font(.system(size: 13.5, weight: .medium))
            .foregroundColor(.holoToolTextSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
        }
    }

    private var header: some View {
        VStack(spacing: 4) {
            Text(titleText)
                .font(thoughtReview ? ThoughtLayout.title : .system(size: 17, weight: .semibold))
                .foregroundColor(thoughtReview ? .holoToolText : .holoToolText)

            if !subtitleText.isEmpty {
                Text(subtitleText)
                    .font(thoughtReview ? ThoughtLayout.metadata : .system(size: 13))
                    .monospacedDigit()
                    .foregroundColor(.holoToolTextSecondary)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 18)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .idle, .requestingPermission:
            ProgressView()
                .tint(.holoPrimary)
        case .recording, .paused, .interrupted:
            recordingControls
        case .transcribing:
            Button("取消") {
                HapticManager.light()
                viewModel.cancel()
                dismiss()
            }
            .buttonStyle(VoiceSecondaryButtonStyle())
        case .summarizing:
            summarizingControls
        case .transcriptReady:
            if autoSubmitOnComplete {
                ProgressView()
                    .tint(.holoThoughtVoiceAction)
            } else {
                transcriptEditor
            }
        case .failed(let error):
            failedControls(error)
        }
    }

    private var recordingControls: some View {
        HStack(spacing: 14) {
            Button("取消") {
                HapticManager.light()
                viewModel.cancel()
                dismiss()
            }
            .buttonStyle(VoiceSecondaryButtonStyle())

            Button(viewModel.state == .recording ? String(localized: "暂停") : String(localized: "继续")) {
                HapticManager.selection()
                if viewModel.state == .recording {
                    viewModel.pauseRecording()
                } else {
                    viewModel.resumeRecording()
                }
            }
            .buttonStyle(VoiceSecondaryButtonStyle())

            Button("完成") {
                HapticManager.medium()
                Task { await viewModel.finishRecording() }
            }
            .buttonStyle(VoicePrimaryButtonStyle(usesThoughtPalette: usesThoughtPalette))
        }
    }

    private var transcriptEditor: some View {
        VStack(spacing: 14) {
            TextField("识别结果", text: $viewModel.editableTranscript, axis: .vertical)
                .lineLimit(2...8)
                .font(.system(size: 15.5))
                .foregroundColor(.holoToolText)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 76, alignment: .topLeading)
                .background(Color.holoToolInset.opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                )

            HStack(spacing: 12) {
                Button("取消") {
                    HapticManager.light()
                    viewModel.cancel()
                    dismiss()
                }
                .buttonStyle(VoiceSecondaryButtonStyle())

                Button(submitButtonTitle, action: submit)
                    .buttonStyle(VoicePrimaryButtonStyle())
                    .disabled(viewModel.editableTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            plusUpgradeHint
        }
    }

    private func submit() {
        HapticManager.success()
        onSubmitDraft(viewModel.submission)
    }

    @ViewBuilder
    private var plusUpgradeHint: some View {
        if showsPlusUpgradeHint {
            Button {
                HapticManager.selection()
                HoloPlusActionCoordinator.shared.requirePlus(context: .asrDuration)
            } label: {
                HStack(spacing: 4) {
                    Text("升级 Holo Plus，可录制 5 分钟语音")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .font(thoughtReview ? ThoughtLayout.metadata : .system(size: 12, weight: .medium))
                .foregroundColor(.holoTextSecondary)
            }
            .buttonStyle(.plain)
        }
    }

    /// 免费用户 + 因到时长上限自动停止 → 显示升级引导
    private var showsPlusUpgradeHint: Bool {
        !entitlementState.isPlusActive && viewModel.didAutoFinishBecauseOfLimit
    }

    private var summarizingControls: some View {
        VStack(spacing: 16) {
            if !autoSubmitOnComplete {
                ProgressView()
                    .tint(.holoPrimary)
                    .scaleEffect(1.2)
            }

            HStack(spacing: 12) {
                Button("取消") {
                    HapticManager.light()
                    viewModel.cancelSummary()
                    viewModel.cancel()
                    dismiss()
                }
                .buttonStyle(VoiceSecondaryButtonStyle())

                if !autoSubmitOnComplete {
                    Button("重录") {
                        HapticManager.selection()
                        viewModel.cancelSummary()
                        viewModel.reRecord()
                    }
                    .buttonStyle(VoiceSecondaryButtonStyle())
                }
            }
        }
    }

    private func failedControls(_ error: VoiceInputError) -> some View {
        VStack(spacing: 16) {
            Text(error.message)
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

            ViewThatFits(in: .horizontal) {
                failedButtonRow(error)
                failedButtonStack(error)
            }
        }
    }

    private func failedButtonRow(_ error: VoiceInputError) -> some View {
        HStack(spacing: 12) {
            Button("取消") {
                HapticManager.light()
                viewModel.cancel()
                dismiss()
            }
            .buttonStyle(VoiceSecondaryButtonStyle())

            failedPrimaryAction(for: error)
        }
    }

    private func failedButtonStack(_ error: VoiceInputError) -> some View {
        VStack(spacing: 10) {
            Button("取消") {
                HapticManager.light()
                viewModel.cancel()
                dismiss()
            }
            .buttonStyle(VoiceSecondaryButtonStyle())

            failedPrimaryAction(for: error)
        }
    }

    @ViewBuilder
    private func failedPrimaryAction(for error: VoiceInputError) -> some View {
        switch error {
        case .microphonePermissionDenied:
            #if canImport(UIKit)
            Button("去设置") {
                HapticManager.selection()
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(VoicePrimaryButtonStyle())
            #else
            Button("打开系统设置") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(VoicePrimaryButtonStyle())
            #endif
        case .quotaExhausted:
            if !entitlementState.isPlusActive {
                Button("了解 Holo Plus") {
                    HapticManager.selection()
                    dismiss()
                    HoloPlusActionCoordinator.shared.requirePlus(context: .asrDuration)
                }
                .buttonStyle(VoicePrimaryButtonStyle())
            }
        default:
            Button("重录") {
                HapticManager.selection()
                viewModel.reRecord()
            }
            .buttonStyle(VoiceSecondaryButtonStyle())

            if error.allowsRetryTranscription {
                Button("重试识别") {
                    HapticManager.medium()
                    viewModel.retryTranscription()
                }
                .buttonStyle(VoicePrimaryButtonStyle())
            }
        }
    }

    private var titleText: String {
        switch viewModel.state {
        case .idle, .requestingPermission:
            return String(localized: "准备录音")
        case .recording:
            return String(localized: "正在聆听")
        case .paused:
            return String(localized: "已暂停")
        case .interrupted:
            return String(localized: "录音被中断")
        case .transcribing:
            return String(localized: "正在识别")
        case .summarizing:
            return autoSubmitOnComplete ? String(localized: "正在整理") : String(localized: "正在智能总结")
        case .transcriptReady:
            if viewModel.summaryNotice == String(localized: "正在智能总结，可先确认原文") {
                return String(localized: "识别结果")
            }
            return resultConfig?.title ?? String(localized: "识别结果")
        case .failed(.microphonePermissionDenied):
            return String(localized: "需要麦克风权限")
        case .failed(.quotaExhausted):
            return String(localized: "语音次数已用完")
        case .failed:
            return String(localized: "识别失败")
        }
    }

    private var isSummarizing: Bool {
        if case .summarizing = viewModel.state {
            return true
        }
        return false
    }

    private var preferredSheetHeight: CGFloat {
        switch viewModel.state {
        case .transcriptReady:
            return autoSubmitOnComplete ? 310 : 270
        case .summarizing:
            return autoSubmitOnComplete ? 310 : 340
        case .failed:
            return 360
        default:
            return 310
        }
    }

    private var isTranscriptReady: Bool {
        if case .transcriptReady = viewModel.state {
            return true
        }
        return false
    }

    private var subtitleText: String {
        switch viewModel.state {
        case .recording, .paused, .interrupted:
            if viewModel.state == .interrupted {
                return viewModel.didReceiveRecoverableInterruption ? String(localized: "中断已结束，可以继续或完成") : String(localized: "录音被中断，可以继续或完成")
            }
            let maxText = formatDuration(viewModel.maximumDuration)
            return "\(formatDuration(viewModel.recordingDuration)) / \(maxText)"
        case .transcribing:
            if autoSubmitOnComplete {
                return String(localized: "正在转成文字…")
            }
            let maxDesc = viewModel.maximumDuration >= 60 ? String(localized: "\(Int(viewModel.maximumDuration / 60)) 分钟") : String(localized: "\(Int(viewModel.maximumDuration)) 秒")
            return viewModel.didAutoFinishBecauseOfLimit ? String(localized: "已到 \(maxDesc)，正在整理你的语音") : String(localized: "正在整理你的语音")
        case .summarizing:
            return autoSubmitOnComplete
                ? String(localized: "正在整理表达…")
                : String(localized: "正在将语音整理成更适合想法记录的表达")
        case .transcriptReady:
            if let notice = viewModel.summaryNotice {
                return notice
            }
            return resultConfig?.subtitle ?? readySubtitle
        case .failed(.microphonePermissionDenied):
            return String(localized: "需要使用麦克风来记录你的语音")
        case .failed:
            return ""
        case .idle, .requestingPermission:
            return String(localized: "需要使用麦克风来记录你的语音")
        }
    }

    private var headerIconName: String {
        switch viewModel.state {
        case .failed:
            return "exclamationmark.circle.fill"
        case .transcriptReady:
            return "smallcircle.filled.circle"
        case .transcribing:
            return "waveform"
        case .summarizing:
            return "waveform.badge.magnifyingglass"
        default:
            return "mic.circle.fill"
        }
    }

    private var headerColor: Color {
        if case .failed = viewModel.state {
            return .holoError
        }
        return thoughtReview ? .holoThoughtVoiceAction : .holoPrimary
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded(.down)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func handleStateFeedback(_ state: VoiceInputState) {
        switch state {
        case .recording:
            HapticManager.light()
        case .interrupted:
            HapticManager.warning()
        case .transcribing:
            if viewModel.didAutoFinishBecauseOfLimit {
                HapticManager.medium()
            }
        case .summarizing:
            HapticManager.medium()
        case .transcriptReady:
            HapticManager.success()
        case .failed:
            HapticManager.error()
        default:
            break
        }
    }
}

private struct VoicePrimaryButtonStyle: ButtonStyle {
    var usesThoughtPalette = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(usesThoughtPalette ? ThoughtLayout.body.weight(.semibold) : .body.weight(.semibold))
            .foregroundColor(usesThoughtPalette ? .holoToolOnAction : .white)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .padding(.horizontal, 8)
            .background((usesThoughtPalette ? Color.holoThoughtVoiceAction : .holoPrimary).opacity(configuration.isPressed ? 0.78 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct VoiceSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(.holoToolText)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .padding(.horizontal, 8)
            .background(Color.holoToolInset.opacity(configuration.isPressed ? 0.9 : 0.7))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
            )
    }
}
