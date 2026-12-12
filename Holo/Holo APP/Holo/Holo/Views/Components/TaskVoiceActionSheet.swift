//
//  TaskVoiceActionSheet.swift
//  Holo
//
//  通用对象原地语音操控浮层（HoloObjectVoiceSheet，位于 Views/Components，零横向耦合）：
//  - 整张 sheet 100% 实底纸面覆盖（.presentationBackground + 全高撑满，杜绝露底）
//  - 内置 36 柱实时音频电平声纹波形 + 2.2s 静音自动停录（开口前 3s 不提前断）
//  - 三档门控：
//    * 绿灯（单条明确轻改）：识别完自动直接执行 + 底部 5 秒「改前→改后 · 撤销」回执条
//    * 黄灯（意图不清 / 残缺句 / 找不到目标 / 批量改动）：停留在浮层展示预览清单（支持勾选剔除）或补说
//    * 红灯（单条/批量删除）：底锚定红色强二次确认
//

import SwiftUI
import Combine
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 36 柱实时音频声纹波形

private struct HoloObjectVoiceWaveform: View {
    let recordingService: VoiceRecordingServiceProviding
    let isRecording: Bool
    let isLoading: Bool
    var onPowerSample: ((Float) -> Void)? = nil

    @State private var samples: [CGFloat] = Array(repeating: 0, count: 36)
    @State private var smoothedAmplitude: CGFloat = 0
    @State private var samplePhase: CGFloat = 0
    @State private var loadingPhase: CGFloat = 0

    private let timer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(samples.indices, id: \.self) { index in
                Capsule()
                    .fill(barColor(for: index))
                    .frame(width: 4, height: 4 + samples[index] * 60)
                    .animation(.interpolatingSpring(stiffness: 170, damping: 24), value: samples[index])
            }
        }
        .frame(height: 72)
        .frame(maxWidth: .infinity)
        .onReceive(timer) { _ in
            updateSamples()
        }
    }

    private func updateSamples() {
        if isLoading {
            loadingPhase += 0.35
            samples = samples.indices.map { index in
                let value = (sin(CGFloat(index) * 0.55 + loadingPhase) + 1) / 2
                return 0.16 + value * 0.72
            }
            return
        }

        guard isRecording else {
            smoothedAmplitude *= 0.82
            appendSample(smoothedAmplitude)
            return
        }

        let power = recordingService.currentPowerLevel()
        onPowerSample?(power)
        let clamped = max(-60, min(0, power))
        let linear = CGFloat((clamped + 60) / 60)
        let target: CGFloat = linear > 0.04 ? min(1, pow(linear, 0.58) * 1.18) : 0
        smoothedAmplitude = smoothedAmplitude * 0.68 + target * 0.32
        appendSample(smoothedAmplitude)
    }

    private func barColor(for index: Int) -> Color {
        if isLoading {
            return Color.holoToolAction.opacity(index.isMultiple(of: 2) ? 0.45 : 0.82)
        }
        return Color.holoToolAction.opacity(0.26 + Double(samples[index]) * 0.72)
    }

    private func appendSample(_ amplitude: CGFloat) {
        samplePhase += 0.42
        let shimmer = 0.92 + (sin(samplePhase) + 1) * 0.08
        let nextSample = min(1, max(0, amplitude * shimmer))
        samples.append(nextSample)
        if samples.count > 36 {
            samples.removeFirst()
        }
    }
}

// MARK: - 通用对象原地语音操控浮层（领域无关，支持单条与批量）

struct HoloObjectVoiceSheet: View {
    let handler: any HoloObjectVoiceActionHandler
    var placeholderText: String = String(localized: "直接说你想怎么改…")
    var onOpenConsult: ((HoloConsultContext) -> Void)? = nil

    private enum RecordingPhase: Equatable {
        case idle
        case recording
        case transcribing
        case ready
        case preview
        case executing
        case error(String)
    }

    private struct PendingConfirmation {
        let title: String
        let message: String
        let confirmTitle: String
        let isDestructive: Bool
        let onConfirm: @MainActor () async throws -> String
    }

    private struct PendingPreview {
        let summary: String
        var items: [HoloVoicePreviewItem]
        let confirmTitle: String
        let onConfirm: @MainActor ([UUID]) async throws -> HoloVoiceReceipt
    }

    @Environment(\.dismiss) private var dismiss
    @State private var phase: RecordingPhase = .idle
    @State private var transcript: String = ""
    @State private var pendingConfirm: PendingConfirmation? = nil
    @State private var pendingPreview: PendingPreview? = nil
    @State private var unclearMessage: String? = nil
    @State private var unclearFallbackQuestion: String = ""
    @State private var elapsedSeconds: Int = 0
    @State private var recordingService = VoiceRecordingService()
    @State private var timerTask: Task<Void, Never>? = nil

    // 静音自动停录状态（开口前 3 秒不提前断；开口后连续静音 2.2 秒自动停录）
    @State private var recordingStartedAt: Date? = nil
    @State private var hasDetectedSpeech: Bool = false
    @State private var silenceStartedAt: Date? = nil

    private var descriptor: HoloVoiceTargetDescriptor? {
        handler.currentDescriptor()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let descriptor {
                HStack(spacing: 8) {
                    Text(String(localized: "锁定：\(descriptor.title)"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)

                    if let subtitle = descriptor.subtitle, !subtitle.isEmpty {
                        Text("·")
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Text(subtitle)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    statusBadge
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 12)
                .background(Color.holoToolInset.opacity(0.55))
                .overlay(alignment: .bottom) {
                    HoloHairlineDivider()
                }
            }

            VStack(alignment: .leading, spacing: HoloSpacing.md) {
                if let unclearMessage {
                    HStack(spacing: 8) {
                        Text(unclearMessage)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoToolWarning)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if handler.makeConsultContext(question: unclearFallbackQuestion) != nil {
                            Button(String(localized: "去对话聊")) {
                                let q = unclearFallbackQuestion.isEmpty ? transcript : unclearFallbackQuestion
                                if let ctx = handler.makeConsultContext(question: q) {
                                    openConsult(ctx)
                                }
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolAction)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.holoToolWarning.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                mainStageView

                if case .error(let msg) = phase {
                    Text(msg)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoToolError)
                }

                Spacer(minLength: 4)

                bottomActionsBar
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationBackground(Color.holoToolBackground)
        .presentationDetents(phase == .preview ? [.medium, .large] : [.height(340), .medium])
        .presentationDragIndicator(.visible)
        .holoBottomConfirm(
            isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            ),
            title: pendingConfirm?.title ?? "",
            message: pendingConfirm?.message,
            confirmTitle: pendingConfirm?.confirmTitle ?? String(localized: "确认"),
            confirmRole: (pendingConfirm?.isDestructive ?? true) ? .destructive : .normal
        ) {
            guard let action = pendingConfirm?.onConfirm else { return }
            Task { @MainActor in
                do {
                    let message = try await action()
                    dismiss()
                    HoloToastCenter.shared.show(message, type: .info)
                } catch {
                    HoloToastCenter.shared.show(String(localized: "操作失败，请重试"), type: .error)
                }
            }
        }
        .task {
            await beginRecording()
        }
        .onDisappear {
            stopTimerAndCleanup()
        }
    }

    @ViewBuilder
    private var mainStageView: some View {
        switch phase {
        case .recording, .transcribing:
            VStack(spacing: 10) {
                HoloObjectVoiceWaveform(
                    recordingService: recordingService,
                    isRecording: phase == .recording,
                    isLoading: phase == .transcribing,
                    onPowerSample: { power in
                        handleSilenceAutoStop(power: power)
                    }
                )

                Text(
                    phase == .recording
                        ? String(localized: "正在聆听，说完停顿片刻将自动执行")
                        : String(localized: "正在识别你说的话…")
                )
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)

        case .executing:
            VStack(spacing: 12) {
                ProgressView()
                Text(String(localized: "正在理解并原地修改…"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                if !transcript.isEmpty {
                    Text("「\(transcript)」")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 112)

        case .preview:
            if let preview = pendingPreview {
                VStack(alignment: .leading, spacing: 10) {
                    Text(preview.summary)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)

                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(preview.items.enumerated()), id: \.element.id) { idx, item in
                                Button {
                                    HapticManager.selection()
                                    pendingPreview?.items[idx].isSelected.toggle()
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                                            .holoIconSize(.md)
                                            .foregroundStyle(item.isSelected ? Color.holoToolAction : Color.holoToolBorder)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 14.5, weight: .medium))
                                                .foregroundStyle(Color.holoToolText)
                                                .lineLimit(1)
                                            if !item.detail.isEmpty {
                                                Text(item.detail)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(Color.holoToolTextSecondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if idx < preview.items.count - 1 {
                                    HoloHairlineDivider(leadingInset: 12, trailingInset: 12)
                                }
                            }
                        }
                        .background(Color.holoToolSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                        }
                    }
                    .frame(maxHeight: 210)
                }
            }

        case .idle, .ready, .error:
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "识别内容（可微调或点麦克风补说）"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)

                ZStack(alignment: .topLeading) {
                    if transcript.isEmpty {
                        Text(placeholderText)
                            .font(.system(size: 15))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .padding(.top, 10)
                            .padding(.leading, 8)
                    }
                    TextEditor(text: $transcript)
                        .font(.system(size: 16))
                        .foregroundStyle(Color.holoToolText)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .frame(minHeight: 88, maxHeight: 116)
                }
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                }
            }
        }
    }

    @ViewBuilder
    private var bottomActionsBar: some View {
        HStack(spacing: 10) {
            Button(String(localized: "取消")) {
                stopTimerAndCleanup()
                dismiss()
            }
            .buttonStyle(.holoSecondary)
            .disabled(phase == .executing)

            if phase == .recording {
                Button {
                    stopAndTranscribe()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.fill")
                            .holoIconSize(.xs)
                        Text(String(localized: "说完了 (\(formatDuration(elapsedSeconds)))"))
                            .monospacedDigit()
                    }
                }
                .buttonStyle(.holoPrimaryFullWidth)
            } else if phase == .transcribing || phase == .executing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(phase == .transcribing ? String(localized: "识别中…") : String(localized: "修改中…"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.holoToolInset)
                .clipShape(Capsule())
            } else if phase == .preview, let preview = pendingPreview {
                let selectedIDs = preview.items.filter(\.isSelected).map(\.id)
                Button(String(localized: "\(preview.confirmTitle) (\(selectedIDs.count))")) {
                    confirmPreview(selectedIDs: selectedIDs, action: preview.onConfirm)
                }
                .buttonStyle(.holoPrimaryFullWidth)
                .disabled(selectedIDs.isEmpty)
            } else {
                Button {
                    Task { await beginRecording() }
                } label: {
                    Image(systemName: "mic")
                        .holoIconSize(.md, weight: .medium)
                }
                .buttonStyle(.holoSecondary)
                .accessibilityLabel(String(localized: "重新录音"))

                Button(String(localized: "立即修改")) {
                    executeTranscript(transcript)
                }
                .buttonStyle(.holoPrimaryFullWidth)
                .disabled(transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch phase {
        case .recording:
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.holoToolAction)
                    .frame(width: 6, height: 6)
                Text(formatDuration(elapsedSeconds))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolAction)
            }
        case .transcribing:
            Text(String(localized: "识别中"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
        case .executing:
            Text(String(localized: "执行中"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.holoToolAction)
        case .preview:
            Text(String(localized: "待确认"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.holoToolWarning)
        default:
            EmptyView()
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    /// 静音自动停录检测：开口前 3 秒不提前断；检测到人声后连续静音 2.2 秒自动停录
    private func handleSilenceAutoStop(power: Float) {
        guard phase == .recording, let startedAt = recordingStartedAt else { return }
        let now = Date()
        let speechThreshold: Float = -36.0
        if power > speechThreshold {
            hasDetectedSpeech = true
            silenceStartedAt = nil
        } else if hasDetectedSpeech {
            // 开口后：确保总录音至少 1.2 秒且连续静音满 2.2 秒才自动结束
            guard now.timeIntervalSince(startedAt) >= 1.2 else { return }
            if let silenceStart = silenceStartedAt {
                if now.timeIntervalSince(silenceStart) >= 2.2 {
                    stopAndTranscribe()
                }
            } else {
                silenceStartedAt = now
            }
        } else {
            // 未开口前：前 3 秒绝不提前断
            _ = now.timeIntervalSince(startedAt)
        }
    }

    private func beginRecording() async {
        unclearMessage = nil
        pendingPreview = nil
        hasDetectedSpeech = false
        silenceStartedAt = nil
        let granted = await requestMicPermission()
        guard granted else {
            phase = .error(String(localized: "未开启麦克风权限，可直接输入文字或在系统设置中开启"))
            return
        }
        do {
            try recordingService.startRecording()
            phase = .recording
            recordingStartedAt = Date()
            elapsedSeconds = 0
            HapticManager.light()
            timerTask?.cancel()
            timerTask = Task { @MainActor in
                while !Task.isCancelled && phase == .recording {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled && phase == .recording else { break }
                    elapsedSeconds += 1
                    if elapsedSeconds >= 60 {
                        stopAndTranscribe()
                        break
                    }
                }
            }
        } catch {
            phase = .error(String(localized: "无法启动录音，请直接输入文字或重试"))
        }
    }

    private func stopAndTranscribe() {
        guard phase == .recording else { return }
        timerTask?.cancel()
        guard let result = recordingService.stopRecording() else {
            phase = .ready
            return
        }
        phase = .transcribing
        let provider = SpeechRecognitionProviderFactory.makeConfiguredProvider(source: .task)
        Task { @MainActor in
            defer { try? FileManager.default.removeItem(at: result.fileURL) }
            do {
                let recognized = try await provider.transcribe(audioFileURL: result.fileURL, locale: nil)
                let text = recognized.text.trimmingCharacters(in: .whitespacesAndNewlines)
                transcript = text
                if text.isEmpty {
                    // 识别为空 → 黄灯停留提示，绝不乱执行
                    phase = .ready
                    unclearMessage = String(localized: "没听到说话内容，请点下方麦克风重新说一次")
                } else {
                    // 识别完成直接进入三档门控：绿灯直出带撤销；黄灯停预览/微调；红灯强确认
                    executeTranscript(text)
                }
            } catch {
                phase = .error(String(localized: "语音识别失败，可重试或直接输入文字"))
            }
        }
    }

    private func stopTimerAndCleanup() {
        timerTask?.cancel()
        if phase == .recording {
            if let result = recordingService.stopRecording() {
                try? FileManager.default.removeItem(at: result.fileURL)
            }
        }
    }

    private func requestMicPermission() async -> Bool {
        #if os(iOS)
        return await AVAudioApplication.requestRecordPermission()
        #else
        return true
        #endif
    }

    private func executeTranscript(_ text: String) {
        unclearMessage = nil
        pendingPreview = nil
        phase = .executing
        Task { @MainActor in
            do {
                let outcome = try await handler.handle(transcript: text)
                switch outcome {
                case .applied(let receipt):
                    dismiss()
                    HoloVoiceActionCenter.shared.show(receipt)
                case .needsPreview(let summary, let items, let confirmTitle, let onConfirm):
                    pendingPreview = PendingPreview(
                        summary: summary,
                        items: items,
                        confirmTitle: confirmTitle,
                        onConfirm: onConfirm
                    )
                    phase = .preview
                case .needsConfirmation(let title, let message, let confirmTitle, let isDestructive, let onConfirm):
                    phase = .ready
                    pendingConfirm = PendingConfirmation(
                        title: title,
                        message: message,
                        confirmTitle: confirmTitle,
                        isDestructive: isDestructive,
                        onConfirm: onConfirm
                    )
                case .openConsult(let ctx):
                    openConsult(ctx)
                case .unclear(let message, let fallback):
                    phase = .ready
                    unclearMessage = message
                    unclearFallbackQuestion = fallback
                }
            } catch {
                phase = .ready
                HoloToastCenter.shared.show(String(localized: "修改失败，请重试"), type: .error)
            }
        }
    }

    private func confirmPreview(
        selectedIDs: [UUID],
        action: @escaping @MainActor ([UUID]) async throws -> HoloVoiceReceipt
    ) {
        phase = .executing
        Task { @MainActor in
            do {
                let receipt = try await action(selectedIDs)
                dismiss()
                HoloVoiceActionCenter.shared.show(receipt)
            } catch {
                phase = .preview
                HoloToastCenter.shared.show(String(localized: "批量修改失败，请重试"), type: .error)
            }
        }
    }

    private func openConsult(_ ctx: HoloConsultContext) {
        dismiss()
        if let onOpenConsult {
            onOpenConsult(ctx)
        } else {
            DeepLinkState.shared.openTaskConsult(ctx)
        }
    }
}

// MARK: - 任务模块便捷入口包装（单条 & 批量）

struct TaskVoiceActionSheet: View {
    let taskID: UUID
    var onOpenConsult: ((HoloConsultContext) -> Void)? = nil

    var body: some View {
        HoloObjectVoiceSheet(
            handler: TaskObjectVoiceActionHandler(taskID: taskID),
            placeholderText: String(localized: "直接说「改到周日」「改成优先处理」「标记完成」或「移到工作清单」"),
            onOpenConsult: onOpenConsult
        )
    }
}

struct TaskBatchVoiceActionSheet: View {
    let taskIDs: [UUID]
    let groupLabel: String

    var body: some View {
        HoloObjectVoiceSheet(
            handler: TaskBatchVoiceActionHandler(taskIDs: taskIDs, groupLabel: groupLabel),
            placeholderText: String(localized: "例如「全部推到下周一」「全标为优先处理」或「把洗车挪到周日」")
        )
    }
}

// MARK: - 财务账单模块便捷入口包装

struct TransactionVoiceActionSheet: View {
    let transactionID: UUID

    var body: some View {
        HoloObjectVoiceSheet(
            handler: TransactionObjectVoiceActionHandler(transactionID: transactionID),
            placeholderText: String(localized: "直接说「金额改成 38」「改到昨天」「用招行卡付的」或「分类改餐饮」")
        )
    }
}

// MARK: - 通用底部可撤销回执条（5 秒停留，安全承载于 SwiftUI 视图树）

struct TaskVoiceUndoBannerModifier: ViewModifier {
    @ObservedObject private var center = HoloVoiceActionCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let receipt = center.activeReceipt {
                bannerView(receipt)
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.bottom, HoloSpacing.md)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : HoloAnimation.snappy, value: center.activeReceipt?.id)
    }

    private func bannerView(_ receipt: HoloVoiceReceipt) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(receipt.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.holoToolBackground)
                    .lineLimit(2)

                if let sub = receipt.subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolBackground.opacity(0.75))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 4)

            if receipt.suggestsNotificationSettings {
                #if canImport(UIKit)
                Button(String(localized: "去设置")) {
                    center.dismiss()
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.holoToolAction)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.holoToolBackground.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                #endif
            }

            if receipt.canUndo {
                Button(String(localized: "撤销")) {
                    center.undoCurrent()
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.holoToolAction)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.holoToolBackground.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.holoToolText)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

extension View {
    func taskVoiceUndoBanner() -> some View {
        modifier(TaskVoiceUndoBannerModifier())
    }
}
