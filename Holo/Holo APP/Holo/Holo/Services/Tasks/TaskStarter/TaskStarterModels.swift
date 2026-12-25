//
//  TaskStarterModels.swift
//  Holo
//
//  任务「帮我起个头」跨端契约与模型（2026-12-13 个人小事与破拖延助理）
//  响应形状真源：HoloBackend/src/prompts/defaultPrompts.json（task_starter）
//

import Foundation

/// 发送给后端 task_starter 通道的结构化请求体（纯材料，不可执行）
nonisolated struct TaskStarterRequestPayload: Codable, Equatable, Sendable {
    let title: String
    let notes: String
    let ageDays: Int
    let sourceThought: String?
    let extraContext: String?
    let requestSmaller: Bool
    let previousSuggestion: String?
}

/// 任务起头返回类型（顶层专属命名，避免与通用短名冲突）
nonisolated enum TaskStarterKind: String, Codable, Sendable {
    case draft
    case microStep = "micro_step"
    case needContext = "need_context"
}

/// 后端 task_starter 通道返回的强类型响应契约
nonisolated struct TaskStarterResponse: Codable, Equatable, Sendable {
    let kind: TaskStarterKind
    let headline: String
    let bulletPoints: [String]
    let draftLabel: String?
    let draftText: String?
    let microStep: String?
    let estimatedMinutes: Int?
    let missingReason: String?

    /// 归一化后的有效预计分钟数（仅 micro_step 有意义，默认 5 分钟）
    var normalizedMinutes: Int {
        guard let estimatedMinutes, (1...15).contains(estimatedMinutes) else { return 5 }
        return estimatedMinutes
    }
}

/// 强类型解析器：仅剥离模型偶发的 Markdown 代码围栏，字段类型严格按后端契约解码
nonisolated enum TaskStarterResponseParser {
    enum TaskStarterParseError: Error, Equatable {
        case emptyResponse
        case invalidJSON
        case missingRequiredContent(TaskStarterKind)
    }

    static func parse(_ raw: String) throws -> TaskStarterResponse {
        let cleaned = stripCodeFence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw TaskStarterParseError.emptyResponse }

        guard let data = extractJSONObject(from: cleaned).data(using: .utf8) else {
            throw TaskStarterParseError.invalidJSON
        }

        let decoded: TaskStarterResponse
        do {
            decoded = try JSONDecoder().decode(TaskStarterResponse.self, from: data)
        } catch {
            throw TaskStarterParseError.invalidJSON
        }

        let headline = decoded.headline.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !headline.isEmpty else {
            throw TaskStarterParseError.missingRequiredContent(decoded.kind)
        }

        switch decoded.kind {
        case .draft:
            let points = decoded.bulletPoints
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let draftText = decoded.draftText?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !points.isEmpty || (draftText?.isEmpty == false) else {
                throw TaskStarterParseError.missingRequiredContent(.draft)
            }
            return TaskStarterResponse(
                kind: .draft,
                headline: headline,
                bulletPoints: Array(points.prefix(3)),
                draftLabel: decoded.draftLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
                draftText: draftText,
                microStep: nil,
                estimatedMinutes: nil,
                missingReason: nil
            )

        case .microStep:
            let step = decoded.microStep?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !step.isEmpty else {
                throw TaskStarterParseError.missingRequiredContent(.microStep)
            }
            return TaskStarterResponse(
                kind: .microStep,
                headline: headline,
                bulletPoints: [],
                draftLabel: nil,
                draftText: nil,
                microStep: step,
                estimatedMinutes: decoded.normalizedMinutes,
                missingReason: nil
            )

        case .needContext:
            let reason = decoded.missingReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !reason.isEmpty else {
                throw TaskStarterParseError.missingRequiredContent(.needContext)
            }
            return TaskStarterResponse(
                kind: .needContext,
                headline: headline,
                bulletPoints: [],
                draftLabel: nil,
                draftText: nil,
                microStep: nil,
                estimatedMinutes: nil,
                missingReason: reason
            )
        }
    }

    private static func stripCodeFence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        if !lines.isEmpty { lines.removeFirst() }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    private static func extractJSONObject(from text: String) -> String {
        guard let firstBrace = text.firstIndex(of: "{"),
              let lastBrace = text.lastIndex(of: "}"),
              firstBrace <= lastBrace else {
            return text
        }
        return String(text[firstBrace...lastBrace])
    }
}
