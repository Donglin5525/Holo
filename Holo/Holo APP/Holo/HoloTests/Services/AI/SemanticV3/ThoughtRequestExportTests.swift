//
//  ThoughtRequestExportTests.swift
//  HoloTests
//
//  想法后台三入口请求的跨端对拍导出（B3，2026-12-19）。
//
//  把 Swift 实际编码的请求体写成夹具，交后端逐条验证：
//  HoloBackend/tests/thought-swift-requests-parity.test.js
//    · 新逻辑发出的每个请求，后端校验器必须接受；
//    · 旧逻辑会发出的请求，后端校验器必须拒绝——复现历史上的 400。
//  一条命令重跑：scripts/export-thought-requests-from-swift.sh
//
//  本用例同时在 Swift 侧断言「客户端结论」，后端侧断言「服务端结论」，两端写入同一份夹具的期望必须一致。
//

import XCTest
@testable import Holo

final class ThoughtRequestExportTests: XCTestCase {
    private struct Exported {
        let name: String
        let kind: String        // 后端 THOUGHT_REQUEST_KINDS 的键
        let expect: String      // accept | reject | too_large
        let note: String
        var body: [String: Any]? = nil
        var encodedBytes: Int = 0
    }

    static let exportPath = "/tmp/holo-thought-requests-from-swift.json"

    private func encoded<T: Encodable>(_ value: T) throws -> (object: [String: Any], bytes: Int) {
        let data = try JSONEncoder().encode(value)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "ThoughtRequestExport", code: 1, userInfo: [NSLocalizedDescriptionKey: "编码结果不是 JSON 对象"])
        }
        return (object, data.count)
    }

    private func ref(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", n) }
    private func han(_ n: Int) -> String { String(repeating: "字", count: n) }
    private func members(_ texts: [String]) -> [ThoughtCategoryBriefRequestDTO.Member] {
        texts.enumerated().map { .init(ref: ref($0.offset), text: $0.element, source: "user") }
    }
    private func representatives(_ texts: [String]) -> [ThoughtTopicNameRequestDTO.Representative] {
        texts.enumerated().map { .init(ref: ref($0.offset), text: $0.element) }
    }
    /// 确定性的操作标识：夹具重跑后不产生无意义差异（真实运行时是随机 UUID）
    private var operationCounter = 0
    private func operation() -> String {
        operationCounter += 1
        return String(format: "00000000-0000-4000-8000-%012d", operationCounter)
    }

    /// 旧版 makeRequest 的行为：标题按字素 prefix(32)，定义与成员原样发出，不清洗、不去重
    private func legacyBrief(title: String, userDefinition: String? = nil,
                             members rawMembers: [ThoughtCategoryBriefRequestDTO.Member]) -> ThoughtCategoryBriefRequestDTO {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(
            schemaVersion: 1, operationId: operation(), engineVersion: ThoughtTopicVerifier.engineVersion,
            topic: .init(title: String(trimmed.prefix(32)), userDefinition: userDefinition, currentBrief: nil),
            members: rawMembers, removals: [])
    }

    func testExportEncodedRequestsForBackendValidation() throws {
        let engine = ThoughtTopicVerifier.engineVersion
        var cases: [Exported] = []
        func add<T: Encodable>(_ name: String, _ kind: String, expect: String, note: String, _ dto: T) throws {
            let (object, bytes) = try encoded(dto)
            cases.append(Exported(name: name, kind: kind, expect: expect, note: note, body: object, encodedBytes: bytes))
        }

        // MARK: 类别定义（category-brief）
        let overlongTitle = han(31) + "📝"
        let builtEmoji = try XCTUnwrap(ThoughtCategoryBriefClient.buildRequest(
            title: overlongTitle, userDefinition: nil, currentBrief: nil,
            members: [("a", "片段一", "user"), ("b", "片段二", "ai"), ("c", "片段三", "legacy")], removals: []).request)
        try add("brief_new_title_31_han_plus_emoji_clipped", "category_brief", expect: "accept",
                note: "新逻辑：📝 占 2 个单位放不下，标题截成 31 个单位", builtEmoji)
        try add("brief_legacy_title_31_han_plus_emoji", "category_brief", expect: "reject",
                note: "旧逻辑：按字素 prefix(32) 留下 33 个 UTF-16 单位", legacyBrief(title: overlongTitle, members: members(["一", "二", "三"])))

        let longDefinition = String(repeating: "定", count: 300)
        let builtDefinition = try XCTUnwrap(ThoughtCategoryBriefClient.buildRequest(
            title: "标题", userDefinition: longDefinition, currentBrief: nil,
            members: [("a", "片段一", "user"), ("b", "片段二", "ai"), ("c", "片段三", "legacy")], removals: []).request)
        XCTAssertEqual(builtDefinition.topic.userDefinition?.utf16.count, 240)
        try add("brief_new_definition_300_clipped", "category_brief", expect: "accept", note: "新逻辑：定义截到 240", builtDefinition)
        try add("brief_legacy_definition_300_raw", "category_brief", expect: "reject",
                note: "旧逻辑：用户定义原样发出 300 个单位", legacyBrief(title: "标题", userDefinition: longDefinition, members: members(["一", "二", "三"])))

        let controlTitle = "标\u{0001}题\t保留制表"
        let builtControl = try XCTUnwrap(ThoughtCategoryBriefClient.buildRequest(
            title: controlTitle, userDefinition: nil, currentBrief: nil,
            members: [("a", "一\u{000B}二", "user"), ("b", "二", "ai"), ("c", "三", "legacy")], removals: []).request)
        try add("brief_new_control_char_sanitized", "category_brief", expect: "accept",
                note: "新逻辑：后端拒绝的控制字符替换为空格，Tab 保留", builtControl)
        try add("brief_legacy_control_char_raw", "category_brief", expect: "reject",
                note: "旧逻辑：控制字符原样发出",
                legacyBrief(title: controlTitle, members: members(["一\u{000B}二", "二", "三"])))

        try add("brief_new_combining_title", "category_brief", expect: "accept",
                note: "新逻辑：组合字素不被拆开，恰好 32 个单位",
                try XCTUnwrap(ThoughtCategoryBriefClient.buildRequest(
                    title: String(repeating: "e", count: 31) + "\u{0301}", userDefinition: nil, currentBrief: nil,
                    members: [("a", "一", "user"), ("b", "二", "ai"), ("c", "三", "legacy")], removals: []).request))

        let duplicateRefs = [ThoughtCategoryBriefRequestDTO.Member(ref: ref(9), text: "一", source: "user"),
                             .init(ref: ref(9), text: "二", source: "user"),
                             .init(ref: ref(3), text: "三", source: "ai"),
                             .init(ref: ref(4), text: "四", source: "legacy")]
        let builtDuplicates = try XCTUnwrap(ThoughtCategoryBriefClient.buildRequest(
            title: "标题", userDefinition: nil, currentBrief: nil,
            members: duplicateRefs.map { ($0.ref, $0.text, $0.source) }, removals: []).request)
        XCTAssertEqual(builtDuplicates.members.count, 3, "重复 ref 只保留首个")
        try add("brief_new_duplicate_refs_deduped", "category_brief", expect: "accept", note: "新逻辑：重复 ref 去重", builtDuplicates)
        try add("brief_legacy_duplicate_refs_raw", "category_brief", expect: "reject",
                note: "旧逻辑：重复 ref 原样发出", legacyBrief(title: "标题", members: duplicateRefs))

        let full = try XCTUnwrap(ThoughtCategoryBriefClient.buildRequest(
            title: han(40) + "📝📝", userDefinition: han(300), currentBrief: han(300),
            members: (0..<12).map { (ref($0), han(260) + "\($0)", "user") }, removals: (0..<5).map { (ref(100 + $0), han(260)) }).request)
        let fullBytes = try JSONEncoder().encode(full).count
        XCTAssertLessThan(fullBytes, 64 * 1024)
        try add("brief_new_max_payload", "category_brief", expect: "accept", note: "新逻辑：成员、移出样例、定义都在上限内", full)

        // MARK: 主题摘要（topic-summary v1）
        func summary(_ title: String, representatives reps: [ThoughtTopicSummaryRequestDTO.Representative]) -> ThoughtTopicSummaryRequestDTO {
            ThoughtTopicSummaryRequestDTO(schemaVersion: 1, operationId: operation(), engineVersion: engine,
                                          topic: .init(title: title), representatives: reps)
        }
        // 新逻辑产物：标题单行收口、片段按 UTF-16 截断
        let newSummaryTitle = ThoughtSemanticText.singleLineUploadText(han(32), maxUTF16: 32)
        let newSummaryReps = [ThoughtTopicSummaryRequestDTO.Representative(ref: ref(1), text: han(239) + "📝"),
                              .init(ref: ref(2), text: "片段二"), .init(ref: ref(3), text: "片段三")]
            .map { ThoughtTopicSummaryRequestDTO.Representative(ref: $0.ref, text: ThoughtSemanticText.uploadText($0.text, maxUTF16: 240)) }
        XCTAssertEqual(newSummaryReps.first?.text.utf16.count, 239)
        // 旧逻辑产物：标题按字素 prefix(32)、片段按字素 prefix(240)
        let legacySummaryTitle = String(overlongTitle.prefix(32))
        let legacySummaryReps = [ThoughtTopicSummaryRequestDTO.Representative(ref: ref(1), text: String((han(239) + "📝").prefix(240))),
                                 .init(ref: ref(2), text: "片段二"), .init(ref: ref(3), text: "片段三")]
        XCTAssertEqual(legacySummaryTitle.utf16.count, 33)
        XCTAssertEqual(legacySummaryReps.first?.text.utf16.count, 241)

        try add("summary_new_title_32_han", "topic_summary", expect: "accept", note: "新逻辑：标题 32 个单位原样",
                summary(newSummaryTitle, representatives: newSummaryReps))
        try add("summary_new_rep_emoji_clipped", "topic_summary", expect: "accept", note: "新逻辑：代表片段截到 239 个单位",
                summary(newSummaryTitle, representatives: newSummaryReps))
        // 每条旧用例只含一个违规原因，后端拒绝原因才能与之一一对应
        try add("summary_legacy_title_33_units", "topic_summary", expect: "reject", note: "旧逻辑：标题 33 个单位",
                summary(legacySummaryTitle, representatives: newSummaryReps))
        try add("summary_legacy_rep_241_units", "topic_summary", expect: "reject", note: "旧逻辑：代表片段 241 个单位",
                summary(newSummaryTitle, representatives: legacySummaryReps))
        try add("summary_legacy_title_with_linebreak", "topic_summary", expect: "reject", note: "旧逻辑：标题里的换行原样发出",
                summary("多行\n标题" + han(26), representatives: newSummaryReps))
        let flattenedTitle = ThoughtSemanticText.singleLineUploadText("多行\r\n标题\t带制表", maxUTF16: 32)
        XCTAssertFalse(flattenedTitle.contains("\n"), "摘要标题后端禁止换行")
        try add("summary_new_title_with_linebreak_flattened", "topic_summary", expect: "accept",
                note: "新逻辑：摘要标题的换行与制表符归一为空格（后端禁止任何换行）",
                summary(flattenedTitle, representatives: newSummaryReps))

        // MARK: 主题命名（topic-name v1）
        let newNameV1Reps = [han(239) + "📝", "片段二", "片段三"]
            .map { ThoughtSemanticText.uploadText($0, maxUTF16: 240) }
        let legacyNameV1Reps = [String((han(239) + "📝").prefix(240)), "片段二", "片段三"]
        try add("name_v1_new_rep_240", "topic_name", expect: "accept", note: "新逻辑：代表片段按 UTF-16 收口",
                ThoughtTopicNameRequestDTO(schemaVersion: 1, operationId: operation(), engineVersion: engine,
                                           representatives: representatives(newNameV1Reps)))
        try add("name_v1_legacy_rep_241_units", "topic_name", expect: "reject", note: "旧逻辑：代表片段 241 个单位",
                ThoughtTopicNameRequestDTO(schemaVersion: 1, operationId: operation(), engineVersion: engine,
                                           representatives: representatives(legacyNameV1Reps)))

        // MARK: 主题命名 v2（自动发现）：整批字节预算，只导出元数据
        let longMembers = (0..<8).map { "编号\($0)。" + han(8_000) }
        let legacyV2 = ThoughtTopicNameRequestDTO(schemaVersion: 2, operationId: operation(), engineVersion: engine,
                                                  representatives: representatives(longMembers))
        let legacyV2Bytes = try JSONEncoder().encode(legacyV2).count
        XCTAssertGreaterThan(legacyV2Bytes, 96 * 1024, "旧逻辑：8 条 × 8000 单位远超入口 96 KiB")
        cases.append(Exported(name: "name_v2_legacy_over_ingress_budget", kind: "topic_name", expect: "too_large",
                              note: "旧逻辑：单条都在 8000 单位内，但整批超过入口字节上限，稳定收到 413", encodedBytes: legacyV2Bytes))

        let byteBudgetPerItem = (96 * 1024 - 2_048) / 8
        let newV2 = ThoughtTopicNameRequestDTO(schemaVersion: 2, operationId: operation(), engineVersion: engine,
                                               representatives: representatives(longMembers.map {
            ThoughtSemanticText.prefixWithinBytes(ThoughtSemanticText.uploadText($0, maxUTF16: 8_000), maxBytes: byteBudgetPerItem)
        }))
        let newV2Bytes = try JSONEncoder().encode(newV2).count
        XCTAssertLessThanOrEqual(newV2Bytes, 96 * 1024, "新逻辑：整批控制在入口上限内")
        XCTAssertFalse(newV2.representatives.contains { $0.text.utf16.count > 8_000 })
        cases.append(Exported(name: "name_v2_new_within_ingress_budget", kind: "topic_name", expect: "within_budget",
                              note: "新逻辑：字节额度按条数均分", body: try encoded(newV2).object, encodedBytes: newV2Bytes))

        // MARK: 写出夹具
        let root: [String: Any] = [
            "source": "HoloTests/Services/AI/SemanticV3/ThoughtRequestExportTests.swift",
            "note": "Swift 实际编码的请求。重跑 scripts/export-thought-requests-from-swift.sh 重新生成；勿手改。",
            "cases": cases.map { item -> [String: Any] in
                var entry: [String: Any] = ["name": item.name, "kind": item.kind, "expect": item.expect,
                                            "note": item.note, "encodedBytes": item.encodedBytes]
                if let body = item.body { entry["body"] = body }
                return entry
            },
        ]
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: Self.exportPath), options: .atomic)
        XCTAssertEqual(cases.filter { $0.expect == "reject" }.count, 8, "旧行为产物 8 条，后端都应拒绝")
        XCTAssertEqual(cases.filter { $0.expect == "accept" }.count, 10, "新行为产物 10 条，后端都应接受")
        XCTAssertEqual(cases.filter { $0.name.hasPrefix("brief_") }.count, 10)
    }
}
