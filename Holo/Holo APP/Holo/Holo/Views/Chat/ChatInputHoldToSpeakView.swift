//
//  ChatInputHoldToSpeakView.swift
//  Holo
//
//  P0-1 零步长按语音（方向 A · 纸面一体舱 1:1 契约）：
//  轻点语音键保持原 VoiceInputSheet；长按语音键原地展开暖纸声纹录音态，
//  支持实时流式出字、松手直发、上滑取消、左滑转文字入框编辑。
//

import Combine
import SwiftUI

/// 长按语音手势分区
enum HoldToSpeakZone: Equatable {
    case send
    case cancel
    case editText
}

/// 纯函数手势分区判定器（单测直接覆盖）
enum HoldToSpeakGestureEvaluator {
    static let cancelVerticalThreshold: CGFloat = -44
    static let editHorizontalThreshold: CGFloat = 44

    static func resolveZone(translation: CGSize) -> HoldToSpeakZone {
        // 上滑取消优先级高于右滑，防误发
        if translation.height <= cancelVerticalThreshold {
            return .cancel
        }
        if translation.width >= editHorizontalThreshold {
            return .editText
        }
        return .send
    }

    static func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

/// 舱内长按语音控制器：桥接现有 VoiceInputViewModel 录音与流式识别底座
@MainActor
final class HoldToSpeakController: ObservableObject {
    @Published private(set) var isActive: Bool = false
    @Published private(set) var zone: HoldToSpeakZone = .send
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isFinishing: Bool = false
    @Published private(set) var errorNotice: String?

    private var voiceVM: VoiceInputViewModel?
    private var cancellables: Set<AnyCancellable> = []
    private var startTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var pendingEndAction: ((String) -> Void, (String) -> Void)?

    var activeRecordingService: VoiceRecordingServiceProviding? {
        voiceVM?.recordingService
    }

    func beginHold() {
        guard !isActive else { return }
        noticeTask?.cancel()
        errorNotice = nil
        liveTranscript = ""
        duration = 0
        zone = .send
        isFinishing = false
        isActive = true

        HapticManager.medium()

        let provider = SpeechRecognitionProviderFactory.makeConfiguredProvider(source: .chat)
        let vm = VoiceInputViewModel(
            speechProvider: provider,
            minimumDuration: 0.4
        )
        voiceVM = vm
        bind(vm)

        startTask?.cancel()
        startTask = Task { @MainActor [weak self, weak vm] in
            guard let self, let vm else { return }
            await vm.startRecording()
            if case .failed(let error) = vm.state {
                self.showTransientError(error.message)
                self.cleanupSession()
            }
        }
    }

    func updateDrag(translation: CGSize) {
        guard isActive, !isFinishing else { return }
        let next = HoldToSpeakGestureEvaluator.resolveZone(translation: translation)
        if next != zone {
            zone = next
            HapticManager.selection()
        }
    }

    func endHold(
        onSend: @escaping (String) -> Void,
        onEdit: @escaping (String) -> Void
    ) {
        guard isActive, !isFinishing else { return }
        let chosenZone = zone

        guard let vm = voiceVM else {
            cleanupSession()
            return
        }

        if chosenZone == .cancel {
            HapticManager.light()
            vm.cancel()
            cleanupSession()
            return
        }

        isFinishing = true
        let fallbackLive = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        Task { @MainActor [weak self, weak vm] in
            guard let self, let vm else { return }
            // 若 startRecording 仍在初始化，先等其落位
            if let startTask = self.startTask {
                await startTask.value
            }

            if vm.state == .recording || vm.state == .paused {
                await vm.finishRecording()
            }

            // 等待流式/批量转写落到终态（最多等 6 秒防挂死）
            let deadline = Date().addingTimeInterval(6.0)
            while self.isTranscribingState(vm.state), Date() < deadline {
                try? await Task.sleep(nanoseconds: 80_000_000)
            }

            let resolvedText: String
            switch vm.state {
            case .transcriptReady(let text):
                resolvedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            case .failed(let err):
                if !fallbackLive.isEmpty {
                    resolvedText = fallbackLive
                } else {
                    self.showTransientError(err.message)
                    self.cleanupSession()
                    return
                }
            default:
                resolvedText = fallbackLive
            }

            self.cleanupSession()

            guard !resolvedText.isEmpty else {
                self.showTransientError(VoiceInputError.emptyTranscript.message)
                return
            }

            HapticManager.light()
            switch chosenZone {
            case .send:
                onSend(resolvedText)
            case .editText:
                onEdit(resolvedText)
            case .cancel:
                break
            }
        }
    }

    func forceCancel() {
        voiceVM?.cancel()
        cleanupSession()
    }

    private func isTranscribingState(_ state: VoiceInputState) -> Bool {
        switch state {
        case .transcribing, .requestingPermission:
            return true
        case .summarizing:
            return true
        default:
            return false
        }
    }

    private func bind(_ vm: VoiceInputViewModel) {
        cancellables.removeAll()
        vm.$liveTranscript
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in
                self?.liveTranscript = text
            }
            .store(in: &cancellables)

        vm.$recordingDuration
            .receive(on: DispatchQueue.main)
            .sink { [weak self] seconds in
                self?.duration = seconds
            }
            .store(in: &cancellables)
    }

    private func cleanupSession() {
        startTask?.cancel()
        startTask = nil
        cancellables.removeAll()
        voiceVM?.cleanupAfterDismiss()
        voiceVM = nil
        isActive = false
        isFinishing = false
        zone = .send
        liveTranscript = ""
        duration = 0
    }

    private func showTransientError(_ message: String) {
        errorNotice = message
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            self?.errorNotice = nil
        }
    }
}

/// 舱内暖纸声纹卡（独立叶子 struct，方向 A 原型 1:1）
struct ChatInputHoldToSpeakCard: View {
    @ObservedObject var controller: HoldToSpeakController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 顶部状态行
            HStack {
                Text(statusPrompt)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(statusColor)

                Spacer()

                Text(HoldToSpeakGestureEvaluator.formattedDuration(controller.duration))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundColor(.holoToolTextSecondary)
            }

            // 实时流式字幕（超 3 行时优先显示最新说出的内容，不隐藏刚说的话）
            Text(displayTranscript)
                .font(.system(size: 15, weight: .regular))
                .foregroundColor(transcriptColor)
                .lineLimit(3)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 24, alignment: .leading)

            HoloHairlineDivider()

            // 底部三向指示 + 实时声纹（手指按在左下麦克风：上滑取消，右滑转文字，避免撞左屏边）
            HStack(spacing: 8) {
                Text(String(localized: "↑ 上滑取消"))
                    .font(.system(size: 11.5, weight: controller.zone == .cancel ? .semibold : .regular))
                    .foregroundColor(controller.zone == .cancel ? .holoToolOnAction : .holoToolTextSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        controller.zone == .cancel
                            ? Color.holoError
                            : Color.holoToolInset,
                        in: Capsule()
                    )

                Spacer(minLength: 4)

                CompactHoldWaveform(
                    recordingService: controller.activeRecordingService,
                    isActive: controller.isActive && !controller.isFinishing,
                    tint: controller.zone == .cancel ? .holoError : .holoToolAction
                )

                Spacer(minLength: 4)

                Text(String(localized: "右滑转文字 →"))
                    .font(.system(size: 11.5, weight: controller.zone == .editText ? .semibold : .regular))
                    .foregroundColor(controller.zone == .editText ? .holoInfo : .holoToolTextSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        controller.zone == .editText
                            ? Color.holoInfo.opacity(0.14)
                            : Color.holoToolInset,
                        in: Capsule()
                    )
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 2)
    }

    private var statusPrompt: String {
        if controller.isFinishing {
            return String(localized: "正在整理语音…")
        }
        switch controller.zone {
        case .send:
            return String(localized: "正在听… 松手直接发送")
        case .cancel:
            return String(localized: "松手取消录音")
        case .editText:
            return String(localized: "松手保留文字到输入框")
        }
    }

    private var statusColor: Color {
        switch controller.zone {
        case .send:
            return .holoToolAction
        case .cancel:
            return .holoError
        case .editText:
            return .holoInfo
        }
    }

    private var displayTranscript: String {
        let trimmed = controller.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return controller.isFinishing
            ? String(localized: "正在识别…")
            : String(localized: "请说话…")
    }

    private var transcriptColor: Color {
        let trimmed = controller.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .holoToolTextSecondary.opacity(0.7)
        }
        return controller.zone == .cancel ? .holoError.opacity(0.75) : .holoToolText
    }
}

/// 紧凑 9 柱舱内声纹条（采样现有 VoiceRecordingService 电平）
private struct CompactHoldWaveform: View {
    let recordingService: VoiceRecordingServiceProviding?
    let isActive: Bool
    let tint: Color

    @State private var bars: [CGFloat] = [0.35, 0.7, 0.5, 0.9, 0.6, 0.85, 0.45, 0.75, 0.4]
    private let timer = Timer.publish(every: 0.08, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(bars.indices, id: \.self) { idx in
                Capsule()
                    .fill(tint)
                    .frame(width: 3, height: max(4, bars[idx] * 20))
                    .animation(.easeOut(duration: 0.08), value: bars[idx])
            }
        }
        .frame(height: 22)
        .onReceive(timer) { _ in
            guard isActive else { return }
            let rawPower = recordingService?.currentPowerLevel() ?? -38
            let amp = max(0.22, WaveformSampleMapper.normalizedAmplitude(fromPower: rawPower))
            bars.removeFirst()
            bars.append(amp)
        }
    }
}
