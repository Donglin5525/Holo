//
//  ThoughtTopicSummaryClient.swift
//  Holo
//
//  主题摘要客户端（语义图谱 V3 Phase 5，方案 §4.5/§5.2）
//
//  一次请求：主题标题 + ≤12 条代表片段（最近优先，脱敏后 ≤240 UTF-16）→
//  摘要 + ≤4 条反复观点。与 verifier 同纪律：客户端二次校验（ref 白名单/
//  quote 逐字/range 对齐）后才落库；失败静默降级为「无摘要区」，不影响详情页。
//  摘要是 AI 派生数据，只存本机语义库（不进 CloudKit，随销毁入口清除）。
//

import Foundation
import OSLog

// MARK: - 传输 DTO（与后端 topicInsightSchema 契约对齐）

nonisolated struct ThoughtTopicSummaryRequestDTO: Codable {
    struct Representative: Codable { let ref: String; let text: String }
    struct Topic: Codable { let title: String }
    let schemaVersion: Int
    let operationId: String
    let engineVersion: String
    let topic: Topic
    let representatives: [Representative]
}

nonisolated struct ThoughtTopicSummaryResponseDTO: Codable {
    struct Viewpoint: Codable {
        let ref: String
        let quote: String
        let rangeUTF16: [Int]?
    }
    let schemaVersion: Int
    let operationId: String
    let summary: String
    let viewpoints: [Viewpoint]?
}

/// 落库前的干净结果（ref 已解析回想法 UUID，逐字校验通过）
nonisolated struct ThoughtTopicSummaryContent: Codable, Equatable {
    struct Viewpoint: Codable, Equatable {
        var thoughtID: UUID
        var quote: String
    }
    var summary: String
    var viewpoints: [Viewpoint]
}

nonisolated enum ThoughtTopicSummaryClient {

    static let engineVersion = ThoughtTopicVerifier.engineVersion
    private static let logger = Logger(subsystem: "com.holo.Holo", category: "ThoughtTopicSummary")
    static let representativeMaxCount = 12
    private static let representativeTextMaxUTF16 = 240

    /// 组装请求（脱敏 + 截断）。代表片段按 createdAt 降序（最近优先，方案 §5.2 分层摘要首版口径）。
    /// 「不参与 AI」标签的想法在此统一剔除——知识树/侧栏/主题详情等所有调用方都经过这里。
    static func makeRequest(title: String, thoughts: [Thought]) -> ThoughtTopicSummaryRequestDTO? {
        // 按 UTF-16 截断且不切断字素（旧写法 prefix(32) 按字素截，「31 个汉字 + 📝」会以 33 个单位发出被后端 400）。
        // 摘要标题后端禁止任何换行与制表符：先归一为空格
        let trimmedTitle = ThoughtSemanticText.singleLineUploadText(title, maxUTF16: 32)
        guard !trimmedTitle.isEmpty else { return nil }
        let representatives: [ThoughtTopicSummaryRequestDTO.Representative] = thoughts
            .filter { !ThoughtAIAudience.isExcluded($0) }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(representativeMaxCount)
            .compactMap { thought in
                let plain = thought.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let redacted = ThoughtIndexV2Policy.redactedText(forUpload: plain)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !redacted.isEmpty else { return nil }
                return .init(ref: thought.id.uuidString,
                             text: ThoughtSemanticText.uploadText(redacted, maxUTF16: representativeTextMaxUTF16))
            }
        guard !representatives.isEmpty else { return nil }
        return ThoughtTopicSummaryRequestDTO(
            schemaVersion: 1,
            operationId: UUID().uuidString.lowercased(),
            engineVersion: engineVersion,
            topic: .init(title: trimmedTitle),
            representatives: representatives)
    }

    /// 客户端二次校验（后端已校验，此处不信任网络层）：ref 必须能解析回请求里的想法，
    /// quote 必须是该想法脱敏原文的逐字子串且 range 对齐。任何一条违反=整体拒绝。
    static func validatedContent(from response: ThoughtTopicSummaryResponseDTO,
                                 request: ThoughtTopicSummaryRequestDTO) -> ThoughtTopicSummaryContent? {
        guard !response.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var textByRef: [String: String] = [:]
        for rep in request.representatives { textByRef[rep.ref] = rep.text }
        var viewpoints: [ThoughtTopicSummaryContent.Viewpoint] = []
        var seenRefs = Set<String>()
        for raw in response.viewpoints ?? [] {
            guard let text = textByRef[raw.ref], !seenRefs.contains(raw.ref),
                  let thoughtID = UUID(uuidString: raw.ref) else { return nil }
            seenRefs.insert(raw.ref)
            let quote = raw.quote
            guard !quote.isEmpty, quote.count <= 120 else { return nil }
            guard let start = text.indexOfUTF16(quote) else { return nil }
            if let range = raw.rangeUTF16 {
                guard range.count == 2, range[0] == start, range[1] == start + quote.utf16.count else { return nil }
            }
            viewpoints.append(.init(thoughtID: thoughtID, quote: quote))
        }
        return .init(summary: response.summary, viewpoints: viewpoints)
    }

    /// 端到端：请求 → 校验 → 落本机语义库。任何失败抛错由调用方降级（隐藏摘要区）。
    @discardableResult
    static func refreshSummary(topicID: UUID,
                               title: String,
                               thoughts: [Thought],
                               basisRevision: Int64,
                               provider: HoloBackendAIProvider,
                               store: ThoughtSemanticStore) async throws -> ThoughtTopicSummaryContent {
        guard let request = makeRequest(title: title, thoughts: thoughts) else {
            throw SummaryError.notEnoughContent
        }
        let response = try await provider.topicSummary(request)
        guard let content = validatedContent(from: response, request: request) else {
            throw SummaryError.contractViolation
        }
        let viewpointsJSON = (try? JSONEncoder().encode(content.viewpoints)).flatMap { data in
            String(data: data, encoding: .utf8)
        } ?? "[]"
        try await store.saveTopicSummary(topicID: topicID,
                                         modelVersion: engineVersion,
                                         basisRevision: basisRevision,
                                         summary: content.summary,
                                         viewpointsJSON: viewpointsJSON)
        return content
    }

    enum SummaryError: Error {
        case notEnoughContent
        case contractViolation
    }
}

nonisolated extension String {
    /// UTF-16 单位下的逐字子串查找（JS indexOf 语义，与后端 rangeUTF16 对齐）。
    func indexOfUTF16(_ needle: String) -> Int? {
        guard let range = range(of: needle),
              let lower = range.lowerBound.samePosition(in: utf16) else { return nil }
        return utf16.distance(from: utf16.startIndex, to: lower)
    }
}

// MARK: - 主题命名（topic-name，方案 §4.4）

nonisolated struct ThoughtTopicNameRequestDTO: Codable {
    struct Representative: Codable { let ref: String; let text: String }
    let schemaVersion: Int
    let operationId: String
    let engineVersion: String
    let representatives: [Representative]
}

nonisolated struct ThoughtTopicNameResponseDTO: Codable {
    let schemaVersion: Int
    let operationId: String
    let name: String
    var outcome: String? = nil
    var definition: String? = nil
    var members: [Member]? = nil
    struct Member: Codable { let ref: String; let quote: String; let rangeUTF16: [Int] }
}

extension ThoughtTopicSummaryClient {

    /// 用簇成员组装命名请求（≤8 条，§5.2 新 Topic 命名上限；脱敏同摘要口径）。
    /// 「不参与 AI」标签的想法在此统一剔除。
    static func makeNameRequest(thoughts: [Thought]) -> ThoughtTopicNameRequestDTO? {
        let representatives: [ThoughtTopicNameRequestDTO.Representative] = thoughts
            .filter { !ThoughtAIAudience.isExcluded($0) }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(8)
            .compactMap { thought in
                let plain = thought.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let redacted = ThoughtIndexV2Policy.redactedText(forUpload: plain)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !redacted.isEmpty else { return nil }
                return .init(ref: thought.id.uuidString,
                             text: ThoughtSemanticText.uploadText(redacted, maxUTF16: representativeTextMaxUTF16))
            }
        guard !representatives.isEmpty else { return nil }
        return ThoughtTopicNameRequestDTO(
            schemaVersion: 1,
            operationId: UUID().uuidString.lowercased(),
            engineVersion: engineVersion,
            representatives: representatives)
    }

    /// 给建议簇起名：无名字时调 topic-name 回填；失败返回 nil（UI 显示占位）。
    @discardableResult
    static func refreshClusterName(fingerprint: String,
                                   thoughts: [Thought],
                                   provider: HoloBackendAIProvider,
                                   store: ThoughtSemanticStore) async -> String? {
        guard let request = makeNameRequest(thoughts: thoughts) else { return nil }
        do {
            let response = try await provider.topicName(request)
            let name = response.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...32).contains(name.count) else { return nil }
            try await store.updateClusterName(fingerprint: fingerprint, name: name)
            return name
        } catch {
            logger.error("cluster naming failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
