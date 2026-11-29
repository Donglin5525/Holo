//
//  VoiceTranscriptPostProcessing.swift
//  Holo
//
//  语音入口共用的转写结果和口述整理接口
//

import Foundation
import os.log

struct VoiceTranscriptSubmission: Equatable {
    let text: String
    let originalToRestore: String?
}

protocol VoiceTranscriptPostProcessing: Sendable {
    func process(_ text: String) async throws -> String
}

/// 想法和任务共用同一条既有的口述整理请求。
@MainActor
final class VoiceTranscriptSummaryProcessor: VoiceTranscriptPostProcessing {

    private let logger = Logger(subsystem: "com.holo.app", category: "ThoughtVoiceSummaryProcessor")
    private let aiProvider: HoloBackendAIProvider
    private let promptManager: PromptManager

    init(
        aiProvider: HoloBackendAIProvider,
        promptManager: PromptManager? = nil
    ) {
        self.aiProvider = aiProvider
        self.promptManager = promptManager ?? .shared
    }

    convenience init() {
        self.init(aiProvider: HoloBackendAIProvider())
    }

    func process(_ text: String) async throws -> String {
        let systemPrompt = (try? promptManager.loadPrompt(.thoughtVoiceSummary))
            ?? promptManager.loadDefaultTemplate(.thoughtVoiceSummary)

        var messages: [ChatMessageDTO] = [.user(text)]
        if !systemPrompt.isEmpty {
            messages.insert(.system(systemPrompt), at: 0)
        }

        let result = try await aiProvider.chat(
            messages: messages,
            purpose: .thoughtVoiceSummary
        )

        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            logger.warning("观点语音总结返回空结果")
            throw VoiceTranscriptSummaryError.emptyResult
        }

        return trimmed
    }
}

enum VoiceTranscriptSummaryError: LocalizedError {
    case emptyResult
    case timeout

    var errorDescription: String? {
        switch self {
        case .emptyResult:
            return String(localized: "总结结果为空")
        case .timeout:
            return String(localized: "总结超时")
        }
    }
}
