//
//  ThoughtCategoryBriefBoundaryTests.swift
//  HoloTests
//
//  想法后台整理的输入边界与失败记忆（B3，2026-12-19）。
//
//  线上问题：category-brief 七天 7,208 次请求零成功，几乎全是 400。机制是
//  维护者每拍只处理「标题序第一个符合条件的主题」，该主题的请求稳定 400 时
//  每拍都选中它、失败、下一拍再选它——后面的主题永远轮不到。
//
//  后端契约真源：HoloBackend/src/thoughts/categoryBriefSchema.js（长度一律按 UTF-16 单位），
//  约定见 交接/AI4-B2-接口约定.md §1。客户端发出的每个请求都必须落在这些限制内。
//

import XCTest
@testable import Holo

final class ThoughtCategoryBriefBoundaryTests: XCTestCase {
    private func han(_ count: Int) -> String { String(repeating: "字", count: count) }

    private func title(_ count: Int, suffix: String = "") -> String {
        String(repeating: "字", count: count) + suffix
    }

    private func members(_ texts: [String], source: String = "user") -> [(ref: String, text: String, source: String)] {
        texts.enumerated().map { ("00000000-0000-4000-8000-\(String(format: "%012d", $0.offset))", $0.element, source) }
    }

    private func build(_ title: String,
                       userDefinition: String? = nil,
                       currentBrief: String? = nil,
                       memberTexts: [String] = ["片段一", "片段二", "片段三"],
                       memberSource: String = "user",
                       refs: [String]? = nil) -> (request: ThoughtCategoryBriefRequestDTO?, violation: String?) {
        let sample = zip(refs ?? members(memberTexts).map(\.ref), members(memberTexts, source: memberSource))
            .map { (ref: $0.0, text: $0.1.text, source: $0.1.source) }
        return ThoughtCategoryBriefClient.buildRequest(
            title: title, userDefinition: userDefinition, currentBrief: currentBrief,
            members: sample, removals: [])
    }

    // MARK: - 旧行为复现（B23-01）

    func testLegacyPrefixByCharactersLetAnOverlongTitleThrough() {
        // 旧写法 String(title.prefix(32))：按字素截 32 个「字符」。📝 是一个字素但占 2 个 UTF-16 单位，
        // 所以「31 个汉字 + 📝」原样留下，长度 33 个单位——后端按 UTF-16 计数判超长，返回 400。
        let overlong = title(31, suffix: "📝")
        XCTAssertEqual(overlong.count, 32, "字素数不超 32：旧写法看不出问题")
        XCTAssertEqual(String(overlong.prefix(32)).utf16.count, 33, "旧写法留下的标题是 33 个 UTF-16 单位")
        // 📝 占 2 个单位放不下，整个字素不留：结果 31 个单位，不超限
        XCTAssertEqual(ThoughtSemanticText.prefix(overlong, maxUTF16: 32).utf16.count, 31, "按 UTF-16 截断后不超 32 个单位")
    }

    // MARK: - 标题

    func testTitleIsClippedTo32UTF16UnitsWithoutSplittingCharacters() {
        XCTAssertEqual(build(title(32)).request?.topic.title.utf16.count, 32, "32 个汉字原样保留")
        let emojiTitle = build(title(31, suffix: "📝")).request?.topic.title
        XCTAssertEqual(emojiTitle?.utf16.count, 31, "放不下整个 📝 时不留半个字素：只保留 31 个汉字")
        // 组合字符：e + U+0301 是 2 个单位、1 个字素。31 个 e 接 1 个组合标记时，
        // 末尾的 e 与标记合成一个字素，共 32 个单位——恰好到上限，字素完整保留
        let combiningInput = String(repeating: "e", count: 31) + "\u{0301}"
        XCTAssertEqual(ThoughtSemanticText.sanitizedForUpload(combiningInput).count, 31, "清洗不拆散组合字素")
        let combining = build(combiningInput).request?.topic.title
        XCTAssertEqual(combining?.utf16.count, 32, "不超 32 个单位")
        XCTAssertEqual(combining?.count, 31, "字素完整：30 个 e 加一个带组合标记的 e，没有被拆成孤立标记")
        // 再多一个字母就放不下整个组合字素：只保留 30 个 e
        XCTAssertEqual(build(String(repeating: "e", count: 32) + "\u{0301}").request?.topic.title.utf16.count, 31)
    }

    func testBlankTitleIsRejectedLocally() {
        XCTAssertNil(build("   \n\t ").request, "纯空白标题后端必拒，本地直接拒绝")
        XCTAssertNil(build(title(3).replacingOccurrences(of: "字", with: "\u{0001}")).request, "清洗后只剩空白：本地拒绝")
    }

    // MARK: - 定义

    func testOverlongDefinitionIsClippedTo240() {
        let long = String(repeating: "定", count: 240) + "义"
        let request = build("标题", userDefinition: long, currentBrief: long).request
        XCTAssertEqual(request?.topic.userDefinition?.utf16.count, 240)
        XCTAssertEqual(request?.topic.currentBrief?.utf16.count, 240)
        // 空定义按契约可缺省：置 nil 而不是发空串（后端把空串判非法）
        let blank = build("标题", userDefinition: "   ").request
        XCTAssertNil(blank?.topic.userDefinition)
    }

    // MARK: - 成员

    func testMemberTextOver240IsClippedAndBlankAfterSanitizingIsDropped() {
        let long = String(repeating: "长", count: 239) + "📝"
        let request = build("标题", memberTexts: [long, "片段二", "片段三"]).request
        XCTAssertEqual(request?.members.first?.text.utf16.count, 239, "成员正文按 UTF-16 截断：📝 放不下，留 239 个单位")
        // 脱敏 / 清洗后只剩空白的成员剔除；不足 3 个则整个请求本地拒绝
        XCTAssertNil(build("标题", memberTexts: ["\u{0001}\u{0002}", "片段二", "片段三"]).request)
        let kept = build("标题", memberTexts: ["\u{0001}", "片段二", "片段三", "片段四"]).request
        XCTAssertEqual(kept?.members.count, 3, "剔除空白成员后仍有 3 个：其余照常发出")
    }

    func testControlCharactersAreReplacedButTabNewlineCarriageReturnAreKept() {
        let request = build("标\u{0001}题\t行一\n行二\r", memberTexts: ["一\u{000B}二", "二", "三"]).request
        XCTAssertEqual(request?.topic.title, "标 题\t行一\n行二", "后端拒绝的控制字符替换为空格；Tab/LF 保留，尾部空白去掉")
        XCTAssertEqual(request?.members.first?.text, "一 二")
        XCTAssertEqual(ThoughtSemanticText.sanitizedForUpload("a\u{007F}b\u{0000}c"), "a b c")
    }

    func testDuplicateRefsInvalidSourceAndTooFewMembersAreRejectedLocally() {
        let base = ["片段一", "片段二", "片段三", "片段四"]
        let refs = ["00000000-0000-4000-8000-000000000009", "00000000-0000-4000-8000-000000000009",
                    "00000000-0000-4000-8000-000000000003", "00000000-0000-4000-8000-000000000004"]
        // 重复 ref 只保留首个
        XCTAssertEqual(build("标题", memberTexts: base, refs: refs).request?.members.count, 3)
        XCTAssertNil(build("标题", memberTexts: base, memberSource: "User").request, "来源区分大小写，只认 user / ai / legacy")
        XCTAssertNil(build("标题", memberTexts: ["一", "二"]).request, "不足 3 个成员：本地拒绝")
        // 11 个成员截到后端上限 10
        XCTAssertEqual(build("标题", memberTexts: (0..<11).map { "片段\($0)" }).request?.members.count, 10)
    }

    func testEveryEmittedRequestStaysWithinBackendLimits() throws {
        let stress = build(title(40, suffix: "📝📝"),
                           userDefinition: String(repeating: "定", count: 300),
                           currentBrief: String(repeating: "简", count: 300),
                           memberTexts: (0..<12).map { String(repeating: "文", count: 260) + "\($0)" }).request
        let request = try XCTUnwrap(stress)
        XCTAssertTrue((1...32).contains(request.topic.title.utf16.count))
        for definition in [request.topic.userDefinition, request.topic.currentBrief].compactMap({ $0 }) {
            XCTAssertTrue((1...240).contains(definition.utf16.count))
        }
        XCTAssertTrue((3...10).contains(request.members.count))
        XCTAssertEqual(Set(request.members.map(\.ref)).count, request.members.count, "ref 唯一")
        for member in request.members {
            XCTAssertTrue((1...240).contains(member.text.utf16.count), "成员正文长度")
            XCTAssertTrue(["user", "ai", "legacy"].contains(member.source))
        }
        let encoded = try JSONEncoder().encode(request)
        XCTAssertLessThan(encoded.count, 64 * 1024, "请求体远低于后端 64 KiB 上限")
    }

    // MARK: - 主题命名 v2 的单条上限与多字节

    func testTopicNameV2SingleItemBoundaryAndByteBudgetNeverSplitsCharacters() {
        XCTAssertEqual(ThoughtSemanticText.uploadText(String(repeating: "字", count: 8_001), maxUTF16: 8_000).utf16.count, 8_000)
        XCTAssertEqual(ThoughtSemanticText.uploadText(String(repeating: "字", count: 7_999) + "📝", maxUTF16: 8_000).utf16.count, 7_999,
                       "📝 占 2 个单位放不下：7999")
        // 字节预算按 UTF-8 字节算（汉字 3 字节、📝 4 字节），不切断字素
        let whole = ThoughtSemanticText.prefixWithinBytes(String(repeating: "字", count: 100), maxBytes: 301)
        XCTAssertEqual(whole.count, 100)
        XCTAssertEqual(whole.utf8.count, 300)
        XCTAssertEqual(ThoughtSemanticText.prefixWithinBytes(String(repeating: "字", count: 100), maxBytes: 299).count, 99)
        XCTAssertEqual(ThoughtSemanticText.prefixWithinBytes("📝📝", maxBytes: 3), "", "放不下整个字素就一个都不发")
        XCTAssertEqual(ThoughtSemanticText.prefixWithinBytes("📝📝", maxBytes: 4), "📝")
        XCTAssertEqual(ThoughtSemanticText.prefixWithinBytes("任意", maxBytes: 0), "", "预算为 0 得到空串")
        // 整批：8 条各 8000 单位的汉字，按条数均分 96 KiB 额度后总体在上限内
        let perItem = (96 * 1024 - 2_048) / 8
        let member = String(repeating: "字", count: 8_000)
        let total = (0..<8).reduce(0) { sum, index in
            sum + ThoughtSemanticText.prefixWithinBytes("编号\(index)。" + member, maxBytes: perItem).utf8.count
        }
        XCTAssertLessThanOrEqual(total, 96 * 1024 - 2_048)
        XCTAssertGreaterThan(total, 90 * 1024, "额度基本用满，不至于把长笔记过度截短")
    }

    func testSingleLineUploadTextFlattensLineBreaksForSummaryTitle() {
        let title = ThoughtSemanticText.singleLineUploadText("多行\r\n标题\t带制表\u{0001}去控制", maxUTF16: 32)
        XCTAssertEqual(title, "多行 标题 带制表 去控制")
        XCTAssertFalse(title.contains("\n") || title.contains("\r") || title.contains("\t") || title.contains("\u{0001}"))
        XCTAssertEqual(ThoughtSemanticText.singleLineUploadText(han(31) + "📝", maxUTF16: 32).utf16.count, 31, "单行收口同样按 UTF-16 截断")
    }

    // MARK: - 输入摘要

    func testInputDigestIgnoresOperationIdAndFollowsEvidence() {
        let first = build("标题").request!
        let regenerated = build("标题").request!
        XCTAssertNotEqual(first.operationId, regenerated.operationId, "每次重建都会换 operationId")
        XCTAssertEqual(ThoughtCategoryBriefClient.inputDigest(of: first), ThoughtCategoryBriefClient.inputDigest(of: regenerated),
                       "摘要只看证据，不看每次重建都变的 operationId")
        XCTAssertNotEqual(ThoughtCategoryBriefClient.inputDigest(of: first),
                          ThoughtCategoryBriefClient.inputDigest(of: build("另一个标题").request!),
                          "证据变了摘要就变")
    }
}
