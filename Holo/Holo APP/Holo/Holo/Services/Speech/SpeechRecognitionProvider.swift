//
//  SpeechRecognitionProvider.swift
//  Holo
//
//  语音识别 Provider 协议
//

import Foundation

protocol SpeechRecognitionProvider {
    func transcribe(
        audioFileURL: URL,
        locale: String?
    ) async throws -> SpeechRecognitionResult

    func transcribe(
        audioFileURL: URL,
        locale: String?,
        contextHint: String?
    ) async throws -> SpeechRecognitionResult
}

extension SpeechRecognitionProvider {
    func transcribe(
        audioFileURL: URL,
        locale: String?,
        contextHint: String?
    ) async throws -> SpeechRecognitionResult {
        try await transcribe(audioFileURL: audioFileURL, locale: locale)
    }
}

/// 语音输入的入口标识，随转写请求上报后端。
/// 后端据此决定是否做中文数字归一化（「一个」→「1个」）——只有 HoloAI 对话需要，
/// 想法/任务是记录原文的场景，转写结果必须保持用户口述原样。
enum SpeechRecognitionSource: String {
    case chat      // HoloAI 对话框
    case thought   // 想法编辑器
    case task      // 任务详情
}

protocol StreamingSpeechRecognitionProvider: SpeechRecognitionProvider {
    /// 流式端侧识别的短语音时长上限（秒）；非 nil 表示流式识别失败/空结果/超时长时可无缝回退 `transcribe(audioFileURL:locale:)`。
    var streamingFallbackMaxDuration: TimeInterval? { get }
    func makeStreamingSession(locale: String?) async throws -> SpeechRecognitionStreamingSession
}

extension StreamingSpeechRecognitionProvider {
    var streamingFallbackMaxDuration: TimeInterval? { nil }
}

protocol SpeechRecognitionStreamingSession: AnyObject {
    var onPartialTranscript: ((String) -> Void)? { get set }
    func appendAudio(_ data: Data) async throws
    func pause()
    func resume()
    func finish() async throws -> SpeechRecognitionResult
    func cancel()
}

extension SpeechRecognitionStreamingSession {
    func pause() {}
    func resume() {}
}

struct SpeechRecognitionResult: Equatable {
    let text: String
    let duration: TimeInterval?
    let confidence: Double?
}

enum SpeechRecognitionError: LocalizedError, Equatable {
    case transcriptionTimedOut
    case emptyTranscript
    case networkFailure
    case serverMessage(String)
    /// 识别额度（asr 池）耗尽：档位终态，不提供「重试识别」（重置前必再失败）。
    case quotaExhausted(String)

    var errorDescription: String? {
        switch self {
        case .transcriptionTimedOut:
            return String(localized: "识别超时，请稍后重试")
        case .emptyTranscript:
            return String(localized: "没听清楚，可以再说一次")
        case .networkFailure:
            return String(localized: "识别失败，请检查网络后重试")
        case .serverMessage(let message):
            return message
        case .quotaExhausted(let message):
            return message
        }
    }
}

struct MockSpeechRecognitionProvider: SpeechRecognitionProvider {
    var transcript: String = "今天午饭花了 32 元"
    var delayNanoseconds: UInt64 = 800_000_000

    func transcribe(audioFileURL: URL, locale: String?) async throws -> SpeechRecognitionResult {
        try await Task.sleep(nanoseconds: delayNanoseconds)
        return SpeechRecognitionResult(text: transcript, duration: nil, confidence: nil)
    }
}
