//
//  ThoughtVoiceSummaryProcessor.swift
//  Holo
//
//  口述整理处理器
//  调用后端 AI 轻度编辑转写原文
//

import Foundation
import os.log

protocol VoiceTranscriptPostProcessing: Sendable {
    func process(_ text: String) async throws -> String
}

enum ThoughtVoiceContextBuilder {
    /// 构造给语音识别与口述精修用的紧凑参考上下文（≤400 字）。
    /// 仅包含固定品牌词、常用标签名与当前想法正文尾部，用于提升中英混说专名和同音词准确率。
    static func build(currentContent: String, tags: [String]) -> String? {
        var parts: [String] = []

        var vocab: [String] = ["Holo"]
        var seen = Set<String>(["holo"])
        for rawTag in tags {
            let clean = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let key = clean.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            vocab.append(clean)
            if vocab.count >= 16 { break }
        }
        parts.append("常用词：\(vocab.joined(separator: "、"))")

        let collapsedContent = currentContent
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !collapsedContent.isEmpty {
            let tail = collapsedContent.count > 200
                ? String(collapsedContent.suffix(200))
                : collapsedContent
            parts.append("前文：\(tail)")
        }

        let joined = parts.joined(separator: "\n")
        let bounded = joined.count > 400 ? String(joined.prefix(400)) : joined
        return bounded.isEmpty ? nil : bounded
    }
}

@MainActor
final class ThoughtVoiceSummaryProcessor: VoiceTranscriptPostProcessing {

    private let logger = Logger(subsystem: "com.holo.app", category: "ThoughtVoiceSummaryProcessor")
    private let aiProvider: HoloBackendAIProvider
    private let promptManager: PromptManager
    private let contextHint: String?

    init(
        aiProvider: HoloBackendAIProvider,
        promptManager: PromptManager? = nil,
        contextHint: String? = nil
    ) {
        self.aiProvider = aiProvider
        self.promptManager = promptManager ?? .shared
        let trimmed = contextHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.contextHint = trimmed.isEmpty ? nil : String(trimmed.prefix(400))
    }

    convenience init(contextHint: String? = nil) {
        self.init(aiProvider: HoloBackendAIProvider(), contextHint: contextHint)
    }

    func process(_ text: String) async throws -> String {
        let systemPrompt = (try? promptManager.loadPrompt(.thoughtVoiceSummary))
            ?? promptManager.loadDefaultTemplate(.thoughtVoiceSummary)

        let userPayload: String
        if let contextHint {
            userPayload = "<context>\n\(contextHint)\n</context>\n<transcript>\n\(text)\n</transcript>"
        } else {
            userPayload = text
        }

        var messages: [ChatMessageDTO] = [.user(userPayload)]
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
            throw SummaryError.emptyResult
        }

        return trimmed
    }
}

enum SummaryError: LocalizedError {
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
