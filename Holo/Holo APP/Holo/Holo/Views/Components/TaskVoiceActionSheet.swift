//
//  TaskVoiceActionSheet.swift
//  Holo
//
//  任务原地语音操控浮层（公共组件，位于 Views/Components，零横向耦合）：
//  - 顶部显示锁定的任务锚点，100% 绑定当前任务，杜绝重名误改
//  - 直接使用 Services/Speech 的 VoiceRecordingService 与 SpeechRecognitionProviderFactory
//  - 明确改写 → 落库 + 底部可撤销回执条；高损删除 → 底锚定二次确认；开放式求助 → 顺滑带入 Holo 自然对话
//

import SwiftUI
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif

struct TaskVoiceActionSheet: View {
    let taskID: UUID
    var onOpenConsult: ((TaskConsultContext) -> Void)? = nil

    private enum RecordingPhase: Equatable {
        case idle
        case recording
        case transcribing
        case ready
        case error(String)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var phase: RecordingPhase = .idle
    @State private var transcript: String = ""
    @State private var showDeleteConfirm = false
    @State private var pendingDeleteTitle = ""
    @State private var unclearMessage: String? = nil
    @State private var elapsedSeconds: Int = 0
    @State private var recordingService = VoiceRecordingService()
    @State private var timerTask: Task<Void, Never>? = nil

    private var liveTask: TodoTask? {
        TodoRepository.shared.findTask(by: taskID)
    }

    private var anchorSubtitle: String {
        guard let task = liveTask else { return "" }
        guard let due = task.dueDate else { return String(localized: "无截止日期") }
        let cal = Calendar.current
        if cal.isDateInToday(due) {
            return task.isAllDay ? String(localized: "今天 · 全天") : String(localized: "今天 \(Self.formatHHmm(due))")
        }
        if cal.isDateInTomorrow(due) {
            return task.isAllDay ? String(localized: "明天 · 全天") : String(localized: "明天 \(Self.formatHHmm(due))")
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = task.isAllDay ? "M月d日" : "M月d日 HH:mm"
        return f.string(from: due)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 锁定任务锚点顶栏
            if let task = liveTask {
                HStack(spacing: 8) {
                    Text(String(localized: "锁定：\(task.title)"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)

                    if !anchorSubtitle.isEmpty {
                        Text("·")
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Text(anchorSubtitle)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    statusLabel
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color.holoToolInset.opacity(0.6))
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
                        Spacer()
                        Button(String(localized: "去对话聊")) {
                            openConsultWithCurrentTask(question: transcript.isEmpty ? unclearMessage : transcript)
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolAction)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.holoToolWarning.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                // 识别/输入文本区
                ZStack(alignment: .topLeading) {
                    if transcript.isEmpty && phase != .recording {
                        Text(String(localized: "直接说「改到周日」「这个很重要，开提醒」或「这个怎么处理」…"))
                            .font(.system(size: 15))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .padding(.top, 8)
                            .padding(.leading, 4)
                    }
                    TextEditor(text: $transcript)
                        .font(.system(size: 16))
                        .foregroundStyle(Color.holoToolText)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 74, maxHeight: 110)
                        .disabled(phase == .recording || phase == .transcribing)
                }

                if case .error(let msg) = phase {
                    Text(msg)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoToolError)
                }

                // 底部操作栏
                HStack(spacing: 10) {
                    Button(String(localized: "取消")) {
                        stopTimerAndCleanup()
                        dismiss()
                    }
                    .buttonStyle(.holoSecondary)

                    if phase == .recording {
                        Button {
                            stopAndTranscribe()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "stop.fill")
                                    .holoIconSize(.xs)
                                Text(String(localized: "说完了 (\(elapsedSeconds)s)"))
                                    .monospacedDigit()
                            }
                        }
                        .buttonStyle(.holoPrimaryFullWidth)
                    } else if phase == .transcribing {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(String(localized: "正在识别语音…"))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Color.holoToolTextSecondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.holoToolInset)
                        .clipShape(Capsule())
                    } else {
                        Button {
                            Task { await beginRecording() }
                        } label: {
                            Image(systemName: "mic")
                                .holoIconSize(.md, weight: .medium)
                        }
                        .buttonStyle(.holoSecondary)
                        .accessibilityLabel(String(localized: "重新录音"))

                        Button(String(localized: "执行")) {
                            handleTranscript(transcript)
                        }
                        .buttonStyle(.holoPrimaryFullWidth)
                        .disabled(transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 22)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents([.height(290), .medium])
        .presentationDragIndicator(.visible)
        .holoBottomConfirm(
            isPresented: $showDeleteConfirm,
            title: String(localized: "确定要删除「\(pendingDeleteTitle)」吗？"),
            message: String(localized: "删除属于高损操作，确认后将移入回收站。"),
            confirmTitle: String(localized: "确认删除"),
            confirmRole: .destructive
        ) {
            performConfirmedDelete()
        }
        .task {
            await beginRecording()
        }
        .onDisappear {
            stopTimerAndCleanup()
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch phase {
        case .recording:
            Text(String(localized: "正在聆听"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.holoToolAction)
        case .transcribing:
            Text(String(localized: "识别中"))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.holoToolTextSecondary)
        default:
            EmptyView()
        }
    }

    // MARK: - 录音与识别流程

    private func beginRecording() async {
        unclearMessage = nil
        let granted = await requestMicPermission()
        guard granted else {
            phase = .error(String(localized: "未开启麦克风权限，可直接打字输入或在系统设置中开启"))
            return
        }
        do {
            try recordingService.startRecording()
            phase = .recording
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
                let cleaned = recognized.text.trimmingCharacters(in: .whitespacesAndNewlines)
                transcript = cleaned
                phase = .ready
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

    // MARK: - 意图分发与执行

    private func handleTranscript(_ text: String) {
        guard let task = liveTask else {
            dismiss()
            return
        }
        let target = TaskVoiceTargetSnapshot(
            id: task.id,
            title: task.title,
            desc: task.desc,
            dueDate: task.dueDate,
            isAllDay: task.isAllDay,
            isImportant: task.importance == .p1 || task.taskPriority == .high,
            hasReminders: !task.remindersArray.isEmpty
        )
        let plan = TaskVoiceActionEngine.plan(transcript: text, target: target)

        switch plan {
        case .confirmDelete(_, let title):
            pendingDeleteTitle = title
            showDeleteConfirm = true

        case .openEndedConsult(let question):
            openConsultWithCurrentTask(question: question)

        case .mutate(let mutation):
            Task { @MainActor in
                do {
                    let receipt = try await TaskVoiceActionEngine.executeMutation(mutation, on: task)
                    dismiss()
                    TaskVoiceActionCenter.shared.show(receipt)
                } catch {
                    HoloToastCenter.shared.show(String(localized: "修改失败，请重试"), type: .error)
                }
            }

        case .unclear:
            unclearMessage = String(localized: "没听清具体修改，可再说一次或直接去对话聊")
        }
    }

    private func openConsultWithCurrentTask(question: String) {
        guard let task = liveTask else {
            dismiss()
            return
        }
        let ctx = TaskConsultContext(
            taskID: task.id,
            taskTitle: task.title,
            taskDescription: task.desc,
            dueDateText: anchorSubtitle.isEmpty ? nil : anchorSubtitle,
            userQuestion: question
        )
        dismiss()
        if let onOpenConsult {
            onOpenConsult(ctx)
        } else {
            DeepLinkState.shared.openTaskConsult(ctx)
        }
    }

    private func performConfirmedDelete() {
        guard let task = liveTask else {
            dismiss()
            return
        }
        let title = task.title
        do {
            try TodoRepository.shared.deleteTask(task)
            dismiss()
            HoloToastCenter.shared.show(String(localized: "已删除「\(title)」"), type: .info)
        } catch {
            HoloToastCenter.shared.show(String(localized: "删除失败，请重试"), type: .error)
        }
    }

    private static func formatHHmm(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}

// MARK: - 底部可撤销回执条（安全承载于 SwiftUI 视图树，零 UIWindow 触摸拦截风险）

struct TaskVoiceUndoBannerModifier: ViewModifier {
    @ObservedObject private var center = TaskVoiceActionCenter.shared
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

    private func bannerView(_ receipt: TaskVoiceReceipt) -> some View {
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

            if receipt.undoSnapshot != nil {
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
