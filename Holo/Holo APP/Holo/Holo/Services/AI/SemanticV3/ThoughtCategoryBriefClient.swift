//
//  ThoughtCategoryBriefClient.swift
//  Holo
//
//  归档类别理解器客户端（2026-10-12 主题双通道·零打扰）
//
//  成员证据（用户确认优先）+ 用户移出反证 → 类别定义/排除边界，存本机语义库
//  （AI 派生不进 CloudKit）。与 verifier/summary 同纪律：客户端二次校验
//  （definition 界限/exclusions 界限/evidence 逐字）后才落库。
//
//  铁律（对抗性审查 R1-1）：边界只由用户动作改写——
//  · 排除项只增不减：新版本 exclusions ⊇ 旧版本；
//  · 新增排除只允许发生在「用户有新移出」时；无新移出时 AI 提议的新排除一律丢弃。
//

import CryptoKit
import Foundation

// MARK: - 传输 DTO（与后端 categoryBriefSchema 契约对齐）

nonisolated struct ThoughtCategoryBriefRequestDTO: Codable {
    struct Member: Codable { let ref: String; let text: String; let source: String }
    struct Removal: Codable { let ref: String; let text: String }
    struct Topic: Codable {
        let title: String
        var userDefinition: String? = nil
        var currentBrief: String? = nil
    }
    let schemaVersion: Int
    let operationId: String
    let engineVersion: String
    let topic: Topic
    let members: [Member]
    let removals: [Removal]

    /// 参与「是不是同一份输入」判断的内容（不含 operationId）
    var evidenceFingerprint: String {
        ([topic.title, topic.userDefinition ?? "", topic.currentBrief ?? ""]
            + members.map { "\($0.ref)|\($0.source)|\($0.text)" }
            + removals.map { "\($0.ref)|\($0.text)" }).joined(separator: "\u{1E}")
    }
}

nonisolated struct ThoughtCategoryBriefResponseDTO: Codable {
    struct Evidence: Codable { let ref: String; let quote: String }
    struct Brief: Codable { let definition: String; let exclusions: [String] }
    let schemaVersion: Int
    let operationId: String
    var brief: Brief? = nil
    var evidence: [Evidence]? = nil
    var outcome: String? = nil
    var reasonCode: String? = nil
}

/// 落库前的干净结果（逐字校验通过）
nonisolated struct ThoughtCategoryBriefContent: Equatable {
    var definition: String
    var exclusions: [String]
}

nonisolated enum ThoughtCategoryBriefClient {
    static let engineVersion = ThoughtTopicVerifier.engineVersion
    // 与后端 categoryBriefSchema.js BRIEF_LIMITS 一致，长度一律按 UTF-16 单位
    static let titleMaxUTF16 = 32
    static let definitionMaxUTF16 = 240
    static let memberTextMaxUTF16 = 240
    static let memberMinCount = 3
    static let memberMaxCount = 10
    static let removalMaxCount = 3
    static let exclusionMaxUTF16 = 40
    static let exclusionMaxCount = 6
    static let quoteMaxUTF16 = 80

    enum BriefError: Error {
        case notEnoughEvidence
        case contractViolation(reason: String)
        /// 请求期间上下文已变（用户写了定义 / 撤销授权），结果不落库
        case contextChanged
    }

    /// 本地判定的输入不合规原因（固定枚举，可安全落日志；不含任何内容）
    enum InputViolation: String {
        case titleBlank = "title_blank"
        case membersBelowMinimum = "members_below_minimum"
    }

    /// 在本地按后端边界收口后再组装请求（B3，2026-12-19）。
    ///
    /// 线上 7,208 次 category-brief 请求零成功的直接来源：标题按字素 `prefix(32)` 截断，
    /// 「31 个汉字 + 📝」留到 33 个 UTF-16 单位被后端 400；维护者每拍又只选标题序第一个主题，
    /// 同一个坏主题每拍重发、后面的主题永远轮不到。这里保证：发出去的请求一定落在后端限制内；
    /// 本地就不合规的输入直接不出网，并给出原因供维护者记录。
    static func buildRequest(title: String,
                             userDefinition: String?,
                             currentBrief: String?,
                             members: [(ref: String, text: String, source: String)],
                             removals: [(ref: String, text: String)]) -> (request: ThoughtCategoryBriefRequestDTO?, violation: String?) {
        let clippedTitle = ThoughtSemanticText.uploadText(title, maxUTF16: titleMaxUTF16)
        guard !clippedTitle.isEmpty else { return (nil, InputViolation.titleBlank.rawValue) }

        // 成员：ref 唯一（保留首个）、来源只认三个枚举值、清洗后为空的剔除、最多 10 条
        var seenRefs = Set<String>()
        var validMembers: [ThoughtCategoryBriefRequestDTO.Member] = []
        for member in members.prefix(memberMaxCount) {
            let text = ThoughtSemanticText.uploadText(member.text, maxUTF16: memberTextMaxUTF16)
            guard !text.isEmpty, seenRefs.insert(member.ref).inserted, ["user", "ai", "legacy"].contains(member.source) else { continue }
            validMembers.append(.init(ref: member.ref, text: text, source: member.source))
        }
        guard validMembers.count >= memberMinCount else { return (nil, InputViolation.membersBelowMinimum.rawValue) }

        let validRemovals = removals.prefix(removalMaxCount).compactMap { removal -> ThoughtCategoryBriefRequestDTO.Removal? in
            let text = ThoughtSemanticText.uploadText(removal.text, maxUTF16: memberTextMaxUTF16)
            return text.isEmpty ? nil : .init(ref: removal.ref, text: text)
        }
        // 用户定义与已有定义：出现时 1–240；空串按契约应缺省
        func definition(_ value: String?) -> String? {
            guard let value else { return nil }
            let text = ThoughtSemanticText.uploadText(value, maxUTF16: definitionMaxUTF16)
            return text.isEmpty ? nil : text
        }
        let request = ThoughtCategoryBriefRequestDTO(
            schemaVersion: 1,
            operationId: UUID().uuidString.lowercased(),
            engineVersion: engineVersion,
            topic: .init(title: clippedTitle,
                         userDefinition: definition(userDefinition),
                         currentBrief: definition(currentBrief)),
            members: validMembers,
            removals: validRemovals)
        return (request, nil)
    }

    static func makeRequest(title: String,
                            userDefinition: String?,
                            currentBrief: String?,
                            members: [(ref: String, text: String, source: String)],
                            removals: [(ref: String, text: String)]) -> ThoughtCategoryBriefRequestDTO? {
        buildRequest(title: title, userDefinition: userDefinition, currentBrief: currentBrief,
                     members: members, removals: removals).request
    }

    /// 实际规范化后的证据摘要：用于识别「同一份输入」。不含每次重建都变的 operationId。
    static func inputDigest(of request: ThoughtCategoryBriefRequestDTO) -> String {
        SHA256.hash(data: Data(request.evidenceFingerprint.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// 证据的稳定文本指纹（标题、定义、成员、移出样例的语义顺序；不含 operationId）
    static func evidenceDigest(title: String,
                               userDefinition: String?,
                               currentBrief: String?,
                               members: [(ref: String, text: String, source: String)],
                               removals: [(ref: String, text: String)]) -> String {
        let parts = [title, userDefinition ?? "", currentBrief ?? ""]
            + members.map { "\($0.ref)|\($0.source)|\($0.text)" }
            + removals.map { "\($0.ref)|\($0.text)" }
        return SHA256.hash(data: Data(parts.joined(separator: "\u{1E}").utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// 客户端二次校验（不信任网络层）：definition 界限、exclusions 界限、evidence 逐字回源。
    static func validatedContent(from response: ThoughtCategoryBriefResponseDTO,
                                 request: ThoughtCategoryBriefRequestDTO) -> ThoughtCategoryBriefContent? {
        guard response.schemaVersion == 1, response.operationId == request.operationId,
              let brief = response.brief else { return nil }
        let definition = brief.definition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !definition.isEmpty, definition.utf16.count <= definitionMaxUTF16 else { return nil }
        var exclusions: [String] = []
        for raw in brief.exclusions {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.utf16.count <= exclusionMaxUTF16 else { return nil }
            if !trimmed.isEmpty, !exclusions.contains(trimmed) { exclusions.append(trimmed) }
        }
        guard exclusions.count <= exclusionMaxCount else { return nil }
        let evidence = response.evidence ?? []
        guard (1...4).contains(evidence.count) else { return nil }
        let textByRef = Dictionary(request.members.map { ($0.ref, $0.text) },
                                   uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        for item in evidence {
            guard seen.insert(item.ref).inserted, let text = textByRef[item.ref],
                  !item.quote.isEmpty, item.quote.utf16.count <= quoteMaxUTF16,
                  text.contains(item.quote) else { return nil }
        }
        return .init(definition: definition, exclusions: exclusions)
    }

    /// 铁律合并（边界只由用户动作改写）：
    /// · 恒等：结果 ⊇ 旧排除项（永不删除、永不改写措辞）；
    /// · 无新移出（newRemovals == 0）→ 只保留旧排除项，AI 提议的新排除全部丢弃；
    /// · 有新移出 → 允许追加 AI 从移出反证归纳的新排除。
    static func mergedExclusions(previous: [String], proposed: [String], newRemovalCount: Int) -> [String] {
        var merged = previous
        guard newRemovalCount > 0 else { return merged }
        for item in proposed where !merged.contains(item) {
            if merged.count >= exclusionMaxCount { break }
            merged.append(item)
        }
        return merged
    }

    /// 端到端：请求 → 校验 → 铁律合并 → 落本机语义库（version 递增）。
    /// totalMemberCount/totalRemovalCount 是主题当前的证据总量（非样本数），
    /// 与上一版基数之差决定「是否有新移出」（新排除的唯一合法来源）。
    /// 任何失败抛错由调用方静默跳过本次维护（下一个节拍再试）。
    @discardableResult
    static func refreshBrief(topicID: UUID,
                             record: ThoughtSemanticStore.CategoryBriefRecord?,
                             title: String,
                             userDefinition: String?,
                             members: [(ref: String, text: String, source: String)],
                             removals: [(ref: String, text: String)],
                             totalMemberCount: Int,
                             totalRemovalCount: Int,
                             provider: HoloBackendAIProvider,
                             store: ThoughtSemanticStore,
                             beforePersist: (() async -> Bool)? = nil) async throws -> ThoughtSemanticStore.CategoryBriefRecord {
        guard let request = makeRequest(title: title,
                                        userDefinition: userDefinition,
                                        currentBrief: record?.definition,
                                        members: members,
                                        removals: removals) else {
            throw BriefError.notEnoughEvidence
        }
        let newRemovalCount = max(0, totalRemovalCount - (record?.basisRemovalCount ?? 0))
        let response = try await provider.categoryBrief(request)
        guard let content = validatedContent(from: response, request: request) else {
            throw BriefError.contractViolation(reason: "content")
        }
        let merged = mergedExclusions(previous: record?.exclusions ?? [],
                                      proposed: content.exclusions,
                                      newRemovalCount: newRemovalCount)
        let saved = ThoughtSemanticStore.CategoryBriefRecord(
            topicID: topicID,
            version: (record?.version ?? 0) + 1,
            definition: content.definition,
            exclusions: merged,
            basisMemberCount: totalMemberCount,
            basisRemovalCount: totalRemovalCount,
            updatedAt: Date())
        // 落库前的最后核对：请求在途期间用户可能已经写了定义或撤销了授权
        if let beforePersist, await !beforePersist() { throw BriefError.contextChanged }
        try await store.saveCategoryBrief(saved)
        return saved
    }
}
