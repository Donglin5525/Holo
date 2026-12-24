//
//  HybridSpeechRecognitionProvider.swift
//  Holo
//
//  混合语音识别 Provider：短语音优先端侧实时识别（零上传、边说边出字），
//  权限拒绝 / 无离线模型 / 超时长（>30s）/ 端侧空结果或出错时无缝回退云端 ASR。
//

import Foundation

final class HybridSpeechRecognitionProvider: StreamingSpeechRecognitionProvider {

    let streamingFallbackMaxDuration: TimeInterval?
    private let onDeviceProvider: StreamingSpeechRecognitionProvider
    private let cloudProvider: SpeechRecognitionProvider

    init(
        onDeviceProvider: StreamingSpeechRecognitionProvider = AppleOnDeviceSpeechRecognitionProvider(),
        cloudProvider: SpeechRecognitionProvider,
        shortSpeechMaxSeconds: TimeInterval = 30
    ) {
        self.onDeviceProvider = onDeviceProvider
        self.cloudProvider = cloudProvider
        self.streamingFallbackMaxDuration = shortSpeechMaxSeconds
    }

    func makeStreamingSession(locale: String?) async throws -> SpeechRecognitionStreamingSession {
        try await onDeviceProvider.makeStreamingSession(locale: locale)
    }

    func transcribe(audioFileURL: URL, locale: String?) async throws -> SpeechRecognitionResult {
        try await cloudProvider.transcribe(audioFileURL: audioFileURL, locale: locale, contextHint: nil)
    }

    func transcribe(audioFileURL: URL, locale: String?, contextHint: String?) async throws -> SpeechRecognitionResult {
        try await cloudProvider.transcribe(audioFileURL: audioFileURL, locale: locale, contextHint: contextHint)
    }
}
