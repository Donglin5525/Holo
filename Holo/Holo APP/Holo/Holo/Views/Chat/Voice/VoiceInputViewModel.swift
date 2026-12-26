//
//  VoiceInputViewModel.swift
//  Holo
//
//  语音输入状态机
//

import Combine
import Foundation
import SwiftUI

enum VoiceInputState: Equatable {
    case idle
    case requestingPermission
    case recording
    case paused
    case interrupted
    case transcribing
    case summarizing(String)
    case transcriptReady(String)
    case failed(VoiceInputError)
}

enum TranscriptDisplayMode: Equatable {
    case summary
    case original
}

enum VoiceSummaryPhase: Equatable {
    case idle, processing, ready, failed
}

struct VoiceTranscriptSubmission: Equatable {
    let text: String
    let originalToRestore: String?
    /// 识别成功但整理失败/超时时携带原始 ASR 文本，供编辑器底栏「重试整理」使用。
    let failedSummarySource: String?

    init(
        text: String,
        originalToRestore: String?,
        failedSummarySource: String? = nil
    ) {
        self.text = text
        self.originalToRestore = originalToRestore
        self.failedSummarySource = failedSummarySource
    }
}

enum VoiceInputError: Equatable {
    case microphonePermissionDenied
    case recordingTooShort
    case recordingFailed(String)
    case transcriptionTimedOut
    case emptyTranscript
    case networkFailure
    case interrupted
    case serverMessage(String)
    /// 识别额度（asr 池）耗尽：档位终态，不提供重试（重置前必再失败）。
    case quotaExhausted(String)

    var message: String {
        switch self {
        case .microphonePermissionDenied:
            return String(localized: "麦克风权限未开启")
        case .recordingTooShort:
            return String(localized: "说得有点短，可以再试一次")
        case .recordingFailed:
            return String(localized: "暂时无法录音")
        case .transcriptionTimedOut:
            return String(localized: "识别超时，请稍后重试")
        case .emptyTranscript:
            return String(localized: "没听清楚，可以再说一次")
        case .networkFailure:
            return String(localized: "识别失败，请检查网络后重试")
        case .interrupted:
            return String(localized: "录音被中断，可以继续或完成")
        case .serverMessage(let message):
            return message
        case .quotaExhausted(let message):
            return message
        }
    }

    var allowsRetryTranscription: Bool {
        switch self {
        case .networkFailure, .transcriptionTimedOut, .serverMessage:
            return true
        case .quotaExhausted, .microphonePermissionDenied, .recordingTooShort, .recordingFailed, .emptyTranscript, .interrupted:
            return false
        }
    }
}

@MainActor
final class VoiceInputViewModel: ObservableObject {
    @Published private(set) var state: VoiceInputState = .idle
    @Published private(set) var recordingDuration: TimeInterval = 0
    @Published private(set) var didAutoFinishBecauseOfLimit = false
    @Published private(set) var didReceiveRecoverableInterruption = false
    @Published private(set) var liveTranscript: String = ""
    @Published var editableTranscript: String = ""

    // 智能总结相关属性（可选，nil 时不启用）
    @Published private(set) var originalTranscript: String?
    @Published private(set) var summaryTranscript: String?
    @Published private(set) var transcriptDisplayMode: TranscriptDisplayMode = .summary
    @Published private(set) var summaryNotice: String?
    @Published private(set) var summaryPhase: VoiceSummaryPhase = .idle
    private(set) var summaryQualityNotice: String?

    private var summaryInput: String?
    private var originalDraft: String?
    private var summaryDraft: String?
    private var keepsOriginalVisible = false

    var isTranscriptEdited: Bool {
        guard let baseline = transcriptDisplayMode == .summary ? summaryTranscript : originalTranscript else {
            return false
        }
        return editableTranscript != baseline
    }

    var submission: VoiceTranscriptSubmission {
        if autoSubmitOnComplete, let failedSummarySource {
            return VoiceTranscriptSubmission(
                text: editableTranscript,
                originalToRestore: nil,
                failedSummarySource: failedSummarySource
            )
        }
        let original: String?
        if transcriptDisplayMode == .summary && editableTranscript != originalTranscript {
            original = originalTranscript
        } else {
            original = nil
        }
        return VoiceTranscriptSubmission(
            text: editableTranscript,
            originalToRestore: original,
            failedSummarySource: nil
        )
    }

    let postProcessor: (any VoiceTranscriptPostProcessing)?
    private var summaryTask: Task<Void, Never>?
    private var failedSummarySource: String?

    let recordingService: VoiceRecordingServiceProviding
    let autoSubmitOnComplete: Bool
    private let contextHint: String?

    /// 录音前是否必须先拿到 AI 数据处理授权（纯云端 ASR 或带 AI 摘要后处理时为 true；
    /// 混合模式优先端侧识别，只在回退云端失败时按需弹授权）。
    var requiresConsentBeforeRecording: Bool {
        speechProvider is HoloBackendSpeechRecognitionProvider || postProcessor != nil
    }

    private let speechProvider: SpeechRecognitionProvider
    private let transcriptFormatter: (String) -> String
    private var transcriptionTask: Task<Void, Never>?
    private var streamingSession: SpeechRecognitionStreamingSession?
    private var audioAppendTask: Task<Void, Never>?
    private var durationTask: Task<Void, Never>?
    private var currentAudioFileURL: URL?
    private let minimumDuration: TimeInterval
    let maximumDuration: TimeInterval
    private var pendingAudioBuffers: [Data] = []
    private var streamingConnectionTask: Task<Void, Never>?
    private var isSessionReady = false

    init(
        speechProvider: SpeechRecognitionProvider,
        recordingService: VoiceRecordingServiceProviding? = nil,
        minimumDuration: TimeInterval = 0.8,
        maximumDuration: TimeInterval? = nil,
        postProcessor: (any VoiceTranscriptPostProcessing)? = nil,
        contextHint: String? = nil,
        autoSubmitOnComplete: Bool = false,
        transcriptFormatter: @escaping (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    ) {
        self.speechProvider = speechProvider
        self.recordingService = recordingService ?? VoiceRecordingService()
        self.minimumDuration = minimumDuration
        // nil → 按当前会员档位决定（免费 60 秒 / Plus 300 秒）。
        // 走默认参数无法直接读 @MainActor 的权益状态，故在 init 内解析。
        self.maximumDuration = maximumDuration ?? HoloEntitlementState.shared.currentAsrMaxSeconds
        self.postProcessor = postProcessor
        let trimmedHint = contextHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.contextHint = trimmedHint.isEmpty ? nil : String(trimmedHint.prefix(600))
        self.autoSubmitOnComplete = autoSubmitOnComplete
        self.transcriptFormatter = transcriptFormatter

        self.recordingService.onInterruptionBegan = { [weak self] in
            self?.handleInterruptionBegan()
        }
        self.recordingService.onInterruptionEnded = { [weak self] in
            self?.handleInterruptionEnded()
        }
        self.recordingService.onAudioPCMData = { [weak self] data in
            self?.enqueueStreamingAudio(data)
        }
    }

    deinit {
        transcriptionTask?.cancel()
        audioAppendTask?.cancel()
        durationTask?.cancel()
    }

    func startRecording() async {
        // asr 次数预检：纯云端 Provider 额度用完时直接失败，避免录满整段才被拒；
        // 端侧优先的混合 Provider 允许先开始端侧实时识别（仅真正回退云端时再走额度拦截）。
        let prefersOnDevice = (speechProvider as? StreamingSpeechRecognitionProvider)?.streamingFallbackMaxDuration != nil
        if !prefersOnDevice,
           let remaining = HoloEntitlementState.shared.quotas["asr"]?.remaining,
           remaining <= 0 {
            state = .failed(.quotaExhausted(
                HoloQuotaError.asrExhaustedMessage(isPlusActive: HoloEntitlementState.shared.isPlusActive)
            ))
            return
        }
        transcriptionTask?.cancel()
        audioAppendTask?.cancel()
        streamingSession?.cancel()
        streamingSession = nil
        streamingConnectionTask?.cancel()
        cancelSummary()
        pendingAudioBuffers = []
        isSessionReady = false
        state = .requestingPermission
        liveTranscript = ""
        editableTranscript = ""
        recordingDuration = 0
        didAutoFinishBecauseOfLimit = false
        didReceiveRecoverableInterruption = false
        resetSummaryDrafts()

        let granted = await recordingService.requestPermission()
        guard granted else {
            state = .failed(.microphonePermissionDenied)
            return
        }

        do {
            try recordingService.startRecording()
            currentAudioFileURL = recordingService.currentFileURL
            state = .recording
            didReceiveRecoverableInterruption = false
            startDurationUpdates()
            connectStreamingSession()
        } catch {
            state = .failed(.recordingFailed(error.localizedDescription))
        }
    }

    private func connectStreamingSession() {
        guard let streamingProvider = speechProvider as? StreamingSpeechRecognitionProvider else {
            return
        }

        streamingConnectionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await streamingProvider.makeStreamingSession(locale: Self.currentLocale)
                guard !Task.isCancelled else {
                    session.cancel()
                    return
                }

                session.onPartialTranscript = { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self, self.state == .recording || self.state == .paused else { return }
                        let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        self.liveTranscript = trimmed
                    }
                }
                self.streamingSession = session

                for buffer in self.pendingAudioBuffers {
                    guard !Task.isCancelled else { return }
                    try? await session.appendAudio(buffer)
                }
                self.pendingAudioBuffers.removeAll(keepingCapacity: true)
                if self.state == .paused {
                    session.pause()
                }
                self.isSessionReady = true
            } catch {
                guard !Task.isCancelled else { return }
            }
        }
    }

    func pauseRecording() {
        guard state == .recording else { return }
        recordingService.pauseRecording()
        streamingSession?.pause()
        state = .paused
    }

    func resumeRecording() {
        guard state == .paused || state == .interrupted else { return }
        let wasPaused = (state == .paused)
        recordingService.resumeRecording()
        if wasPaused {
            streamingSession?.resume()
        }
        state = .recording
        startDurationUpdates()
    }

    func finishRecording() async {
        await finishRecording(autoCompleted: false)
    }

    private func finishRecording(autoCompleted: Bool) async {
        guard state == .recording || state == .paused || state == .interrupted else { return }
        durationTask?.cancel()
        didAutoFinishBecauseOfLimit = autoCompleted
        recordingDuration = recordingService.currentTime

        if let connectionTask = streamingConnectionTask {
            await connectionTask.value
        }

        guard let result = recordingService.stopRecording() else {
            streamingSession?.cancel()
            streamingSession = nil
            state = .failed(.recordingFailed(String(localized: "录音文件不可用")))
            return
        }

        currentAudioFileURL = result.fileURL
        recordingDuration = result.duration

        guard result.duration >= minimumDuration else {
            streamingSession?.cancel()
            streamingSession = nil
            recordingService.deleteCurrentRecording()
            currentAudioFileURL = nil
            state = .failed(.recordingTooShort)
            return
        }

        let streamingMaxDuration = (speechProvider as? StreamingSpeechRecognitionProvider)?.streamingFallbackMaxDuration
        let exceededShortSpeechLimit = streamingMaxDuration.map { result.duration > $0 } ?? false

        if streamingSession != nil && !exceededShortSpeechLimit {
            finishStreamingTranscription()
        } else if let currentAudioFileURL {
            streamingSession?.cancel()
            streamingSession = nil
            transcribeAudio(at: currentAudioFileURL)
        } else {
            state = .failed(.networkFailure)
        }
    }

    func cancel() {
        transcriptionTask?.cancel()
        audioAppendTask?.cancel()
        streamingSession?.cancel()
        streamingSession = nil
        streamingConnectionTask?.cancel()
        durationTask?.cancel()
        cancelSummary()
        pendingAudioBuffers = []
        isSessionReady = false
        recordingService.cancelRecording()
        currentAudioFileURL = nil
        liveTranscript = ""
        editableTranscript = ""
        recordingDuration = 0
        didAutoFinishBecauseOfLimit = false
        didReceiveRecoverableInterruption = false
        resetSummaryDrafts()
        state = .idle
    }

    func reRecord() {
        transcriptionTask?.cancel()
        audioAppendTask?.cancel()
        streamingSession?.cancel()
        streamingSession = nil
        streamingConnectionTask?.cancel()
        durationTask?.cancel()
        cancelSummary()
        pendingAudioBuffers = []
        isSessionReady = false
        recordingService.cancelRecording()
        currentAudioFileURL = nil
        liveTranscript = ""
        editableTranscript = ""
        recordingDuration = 0
        didAutoFinishBecauseOfLimit = false
        didReceiveRecoverableInterruption = false
        resetSummaryDrafts()

        Task {
            await startRecording()
        }
    }

    func retryTranscription() {
        guard let currentAudioFileURL else { return }
        transcribeAudio(at: currentAudioFileURL)
    }

    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        if newPhase == .background, state == .recording {
            pauseRecording()
        }
    }

    func cleanupAfterDismiss() {
        transcriptionTask?.cancel()
        audioAppendTask?.cancel()
        streamingSession?.cancel()
        streamingSession = nil
        streamingConnectionTask?.cancel()
        durationTask?.cancel()
        cancelSummary()
        pendingAudioBuffers = []
        isSessionReady = false
        recordingService.cancelRecording()
        currentAudioFileURL = nil
    }

    private func handleInterruptionBegan() {
        guard state == .recording else { return }
        durationTask?.cancel()
        audioAppendTask?.cancel()
        streamingSession?.cancel()
        streamingSession = nil
        streamingConnectionTask?.cancel()
        cancelSummary()
        pendingAudioBuffers = []
        isSessionReady = false
        didReceiveRecoverableInterruption = false
        state = .interrupted
    }

    private func enqueueStreamingAudio(_ data: Data) {
        guard !data.isEmpty, state == .recording else { return }

        if isSessionReady, let streamingSession {
            let previousTask = audioAppendTask
            audioAppendTask = Task {
                await previousTask?.value
                guard !Task.isCancelled else { return }
                try? await streamingSession.appendAudio(data)
            }
        } else {
            pendingAudioBuffers.append(data)
        }
    }

    private func finishStreamingTranscription() {
        guard let streamingSession else {
            state = .failed(.networkFailure)
            return
        }

        transcriptionTask?.cancel()
        state = .transcribing

        let pendingAudioTask = audioAppendTask
        transcriptionTask = Task { [weak self] in
            guard let self else { return }

            do {
                await pendingAudioTask?.value
                let result = try await streamingSession.finish()
                guard !Task.isCancelled else { return }

                self.streamingSession = nil
                self.audioAppendTask = nil

                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    if self.shouldFallbackToCloudAfterStreamingFailure(),
                       let audioURL = self.currentAudioFileURL {
                        self.transcribeAudio(at: audioURL)
                        return
                    }
                    self.state = .failed(.emptyTranscript)
                    return
                }

                self.handleTranscriptionResult(text)
            } catch {
                guard !Task.isCancelled else { return }
                self.streamingSession = nil
                self.audioAppendTask = nil
                if self.shouldFallbackToCloudAfterStreamingFailure(),
                   let audioURL = self.currentAudioFileURL {
                    self.transcribeAudio(at: audioURL)
                    return
                }
                self.state = .failed(Self.mapSpeechError(error))
            }
        }
    }

    private func shouldFallbackToCloudAfterStreamingFailure() -> Bool {
        (speechProvider as? StreamingSpeechRecognitionProvider)?.streamingFallbackMaxDuration != nil
    }

    private func handleInterruptionEnded() {
        guard state == .interrupted else { return }
        didReceiveRecoverableInterruption = true
    }

    private func transcribeAudio(at url: URL) {
        transcriptionTask?.cancel()
        state = .transcribing

        transcriptionTask = Task { [weak self] in
            guard let self else { return }

            do {
                let result = try await self.speechProvider.transcribe(
                    audioFileURL: url,
                    locale: Self.currentLocale,
                    contextHint: self.contextHint
                )
                guard !Task.isCancelled else { return }

                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    self.state = .failed(.emptyTranscript)
                    return
                }

                self.handleTranscriptionResult(text)
            } catch {
                guard !Task.isCancelled else { return }
                self.state = .failed(Self.mapSpeechError(error))
            }
        }
    }

    // MARK: - 智能总结

    /// ASR 成功后，根据是否有 postProcessor 及 autoSubmitOnComplete 决定直出或整理路径
    private func handleTranscriptionResult(_ text: String) {
        let formattedText = formatTranscript(text)
        failedSummarySource = nil
        if let postProcessor {
            originalTranscript = formattedText
            summaryTranscript = nil
            editableTranscript = formattedText
            transcriptDisplayMode = .original
            summaryInput = text
            if autoSubmitOnComplete {
                state = .summarizing(formattedText)
            } else {
                state = .transcriptReady(formattedText)
            }
            startSummary(text, processor: postProcessor)
        } else {
            originalTranscript = formattedText
            summaryTranscript = nil
            editableTranscript = formattedText
            transcriptDisplayMode = .original
            state = .transcriptReady(formattedText)
        }
    }

    private func startSummary(_ asrText: String, processor: any VoiceTranscriptPostProcessing) {
        summaryPhase = .processing
        summaryNotice = autoSubmitOnComplete
            ? String(localized: "正在整理表达…")
            : String(localized: "正在智能总结，可先确认原文")
        summaryTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await withThrowingTaskGroup(of: String.self) { group in
                    group.addTask {
                        try await processor.process(asrText)
                    }
                    group.addTask {
                        try await Task.sleep(nanoseconds: 15_000_000_000)
                        throw SummaryError.timeout
                    }
                    guard let first = try await group.next() else { throw SummaryError.emptyResult }
                    group.cancelAll()
                    return first
                }
                guard !Task.isCancelled else { return }

                let formattedResult = self.formatTranscript(result)
                guard !formattedResult.isEmpty else { throw SummaryError.emptyResult }
                self.failedSummarySource = nil
                self.summaryQualityNotice = Self.qualityNotice(summary: formattedResult, original: self.originalTranscript ?? asrText)
                self.summaryNotice = self.summaryQualityNotice
                let shouldApplySummary = self.transcriptDisplayMode == .original
                    && !self.keepsOriginalVisible
                    && !self.isTranscriptEdited
                    && (self.autoSubmitOnComplete || self.summaryNotice == nil)
                self.summaryTranscript = formattedResult
                self.summaryPhase = .ready
                if shouldApplySummary {
                    self.editableTranscript = formattedResult
                    self.transcriptDisplayMode = .summary
                    self.state = .transcriptReady(formattedResult)
                } else {
                    self.summaryNotice = self.summaryNotice ?? String(localized: "智能总结已完成，可还原总结")
                    self.state = .transcriptReady(self.editableTranscript)
                }
            } catch {
                guard !Task.isCancelled else { return }
                // 原文已可编辑，失败只更新状态，避免覆盖用户手改。
                self.summaryPhase = .failed
                self.summaryNotice = String(localized: "整理失败，当前文字已保留")
                if self.autoSubmitOnComplete {
                    self.failedSummarySource = asrText
                }
                self.state = .transcriptReady(self.editableTranscript)
            }
        }
    }

    func cancelSummary() {
        summaryTask?.cancel()
        summaryTask = nil
    }

    func showOriginalTranscript() {
        keepsOriginalVisible = true
        guard let originalTranscript, transcriptDisplayMode != .original else { return }
        summaryDraft = editableTranscript
        editableTranscript = originalDraft ?? originalTranscript
        transcriptDisplayMode = .original
    }

    func restoreSummaryTranscript() {
        guard let summaryTranscript, transcriptDisplayMode != .summary else { return }
        originalDraft = editableTranscript
        editableTranscript = summaryDraft ?? summaryTranscript
        transcriptDisplayMode = .summary
    }

    func retrySummary() {
        guard summaryPhase == .failed, let summaryInput, let postProcessor else { return }
        startSummary(summaryInput, processor: postProcessor)
    }

    private func resetSummaryDrafts() {
        originalTranscript = nil
        summaryTranscript = nil
        transcriptDisplayMode = .summary
        summaryNotice = nil
        summaryQualityNotice = nil
        summaryPhase = .idle
        summaryInput = nil
        originalDraft = nil
        summaryDraft = nil
        failedSummarySource = nil
        keepsOriginalVisible = false
    }

    private func formatTranscript(_ text: String) -> String {
        transcriptFormatter(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 质量兜底：长度异常时生成提示文案
    private static func qualityNotice(summary: String, original: String) -> String? {
        let ratio = Double(summary.count) / Double(max(original.count, 1))
        if ratio < 0.1 {
            return String(localized: "整理稿较原文大幅缩短，可对照原文")
        }
        if ratio > 1.5 {
            return String(localized: "整理稿比原文更长，可对照原文")
        }
        return nil
    }

    private func startDurationUpdates() {
        durationTask?.cancel()
        durationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.recordingDuration = self.recordingService.currentTime
                if self.recordingDuration >= self.maximumDuration {
                    await self.finishRecording(autoCompleted: true)
                    return
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private static var currentLocale: String {
        Locale.current.language.languageCode?.identifier ?? "zh"
    }

    private static func mapSpeechError(_ error: Error) -> VoiceInputError {
        if let speechError = error as? SpeechRecognitionError {
            switch speechError {
            case .transcriptionTimedOut:
                return .transcriptionTimedOut
            case .emptyTranscript:
                return .emptyTranscript
            case .networkFailure:
                return .networkFailure
            case .serverMessage(let message):
                return .serverMessage(message)
            case .quotaExhausted(let message):
                return .quotaExhausted(message)
            }
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if nsError.code == NSURLErrorTimedOut {
                return .transcriptionTimedOut
            }
            return .networkFailure
        }

        return .serverMessage(error.localizedDescription)
    }
}
