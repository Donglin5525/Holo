//
//  AppleOnDeviceSpeechRecognitionProvider.swift
//  Holo
//
//  iOS 端侧实时语音识别 Provider（基于 Speech 框架 SFSpeechRecognizer）
//  特点：边说边出字、零上传、停录即出结果（<200ms）；不可用或拒权时抛错供外层无缝回退云端 ASR。
//

import AVFoundation
import Foundation
#if canImport(Speech)
import Speech
#endif

enum OnDeviceSpeechError: LocalizedError, Equatable {
    case unavailable
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "端侧语音识别不可用")
        case .permissionDenied:
            return String(localized: "未授权系统语音识别")
        }
    }
}

final class AppleOnDeviceSpeechRecognitionProvider: StreamingSpeechRecognitionProvider {

    private let sampleRate: Double

    init(sampleRate: Double = 16_000) {
        self.sampleRate = sampleRate
    }

    func transcribe(audioFileURL: URL, locale: String?) async throws -> SpeechRecognitionResult {
        // 离线文件转写不走端侧（由 HybridSpeechRecognitionProvider 统一交云端处理）
        throw OnDeviceSpeechError.unavailable
    }

    func makeStreamingSession(locale: String?) async throws -> SpeechRecognitionStreamingSession {
        #if canImport(Speech)
        let speechLocale = Self.resolveLocale(locale)
        guard let recognizer = SFSpeechRecognizer(locale: speechLocale),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw OnDeviceSpeechError.unavailable
        }

        let authorized = await Self.ensureAuthorization()
        guard authorized else {
            throw OnDeviceSpeechError.permissionDenied
        }

        return try AppleOnDeviceStreamingSession(
            recognizer: recognizer,
            sampleRate: sampleRate
        )
        #else
        throw OnDeviceSpeechError.unavailable
        #endif
    }

    #if canImport(Speech)
    private static func resolveLocale(_ raw: String?) -> Locale {
        let code = (raw ?? "zh").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if code.hasPrefix("zh") {
            return Locale(identifier: "zh-CN")
        }
        if code.hasPrefix("en") {
            return Locale(identifier: "en-US")
        }
        return Locale(identifier: code.isEmpty ? "zh-CN" : code)
    }

    private static func ensureAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        @unknown default:
            return false
        }
    }
    #endif
}

#if canImport(Speech)
private final class AppleOnDeviceStreamingSession: SpeechRecognitionStreamingSession {

    var onPartialTranscript: ((String) -> Void)?

    private let lock = NSLock()
    private let pcmFormat: AVAudioFormat
    private let request: SFSpeechAudioBufferRecognitionRequest
    private var recognitionTask: SFSpeechRecognitionTask?
    private var latestTranscript: String = ""
    private var isFinalReceived = false
    private var terminalError: Error?
    private var finishContinuation: CheckedContinuation<SpeechRecognitionResult, Error>?
    private var isCancelled = false

    init(recognizer: SFSpeechRecognizer, sampleRate: Double) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw OnDeviceSpeechError.unavailable
        }
        self.pcmFormat = format

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        if #available(iOS 16.0, macOS 13.0, *) {
            request.addsPunctuation = true
        }
        self.request = request

        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handleRecognitionCallback(result: result, error: error)
        }
    }

    deinit {
        recognitionTask?.cancel()
    }

    func appendAudio(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        let frameCount = UInt32(data.count / MemoryLayout<Int16>.size)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount),
              let channelData = buffer.int16ChannelData else {
            return
        }
        buffer.frameLength = frameCount
        data.withUnsafeBytes { rawBytes in
            guard let src = rawBytes.bindMemory(to: Int16.self).baseAddress else { return }
            channelData[0].update(from: src, count: Int(frameCount))
        }
        request.append(buffer)
    }

    func finish() async throws -> SpeechRecognitionResult {
        request.endAudio()

        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if isCancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            if isFinalReceived {
                let text = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                lock.unlock()
                if text.isEmpty {
                    continuation.resume(throwing: SpeechRecognitionError.emptyTranscript)
                } else {
                    continuation.resume(returning: SpeechRecognitionResult(text: text, duration: nil, confidence: nil))
                }
                return
            }
            if let error = terminalError {
                let fallbackText = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                lock.unlock()
                if !fallbackText.isEmpty {
                    continuation.resume(returning: SpeechRecognitionResult(text: fallbackText, duration: nil, confidence: nil))
                } else {
                    continuation.resume(throwing: error)
                }
                return
            }
            finishContinuation = continuation
            lock.unlock()

            // 短超时保护（1.2s）：若系统未及时发 isFinal 但已有非空最新识别文本，立即返回秒出结果
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.resolveOnTimeout()
            }
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let pending = finishContinuation
        finishContinuation = nil
        lock.unlock()

        request.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        pending?.resume(throwing: CancellationError())
    }

    private func handleRecognitionCallback(result: SFSpeechRecognitionResult?, error: Error?) {
        var partialToEmit: String?
        var continuationToResume: CheckedContinuation<SpeechRecognitionResult, Error>?
        var outcome: Result<SpeechRecognitionResult, Error>?

        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            return
        }

        if let result {
            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                latestTranscript = text
                partialToEmit = text
            }
            if result.isFinal {
                isFinalReceived = true
                if let pending = finishContinuation {
                    finishContinuation = nil
                    continuationToResume = pending
                    if latestTranscript.isEmpty {
                        outcome = .failure(SpeechRecognitionError.emptyTranscript)
                    } else {
                        outcome = .success(SpeechRecognitionResult(text: latestTranscript, duration: nil, confidence: nil))
                    }
                }
            }
        }

        if let error {
            terminalError = error
            if let pending = finishContinuation {
                finishContinuation = nil
                continuationToResume = pending
                if !latestTranscript.isEmpty {
                    outcome = .success(SpeechRecognitionResult(text: latestTranscript, duration: nil, confidence: nil))
                } else {
                    outcome = .failure(error)
                }
            }
        }
        lock.unlock()

        if let partialToEmit {
            onPartialTranscript?(partialToEmit)
        }
        if let continuationToResume, let outcome {
            continuationToResume.resume(with: outcome)
        }
    }

    private func resolveOnTimeout() {
        lock.lock()
        guard let pending = finishContinuation else {
            lock.unlock()
            return
        }
        finishContinuation = nil
        let text = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.unlock()

        recognitionTask?.finish()
        if text.isEmpty {
            pending.resume(throwing: SpeechRecognitionError.emptyTranscript)
        } else {
            pending.resume(returning: SpeechRecognitionResult(text: text, duration: nil, confidence: nil))
        }
    }
}
#endif
