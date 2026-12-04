import XCTest
@testable import Holo

/// 洞察完成通知里的 cards（供旧链路 HoloLongTermMemoryCandidateObserver 抽长期记忆候选）。
/// 云端生成的洞察此前不带 cards，会让记忆候选静默丢失（方案审查 R7）；
/// 本地与云端必须共用同一个构造函数，这里守住它的口径。
final class MemoryInsightCardPayloadsTests: XCTestCase {

    private func card(
        id: String, pattern: String?, evidence: Bool, candidate: Bool = false
    ) -> MemoryInsightCard {
        MemoryInsightCard(
            id: id, type: .habit, title: "标题\(id)", body: "正文\(id)",
            evidence: evidence ? [MemoryInsightEvidence(
                id: "e\(id)", label: "摘录\(id)", date: nil, sourceType: "habitRecord",
                matchedSourceId: UUID(uuidString: "11111111-1111-1111-1111-111111111111")
            )] : [],
            suggestedQuestion: nil, patternType: pattern,
            memoryCandidate: candidate ? MemoryCandidatePayload(
                subjectKey: "habit.quit", semanticType: "stablePattern",
                displaySummary: "展示", aiUseSummary: "AI 用"
            ) : nil
        )
    }

    private func payload(_ cards: [MemoryInsightCard]) -> MemoryInsightPayload {
        MemoryInsightPayload(title: "t", summary: "s", cards: cards, suggestedQuestions: [])
    }

    func test只保留有patternType且有证据的卡() {
        let result = MemoryInsightService.cardPayloads(from: payload([
            card(id: "a", pattern: "habit_break", evidence: true),
            card(id: "b", pattern: nil, evidence: true),
            card(id: "c", pattern: "spending_increase", evidence: false),
        ]))
        XCTAssertEqual(result.compactMap { $0["id"] as? String }, ["a"])
    }

    func test字段口径_证据与记忆候选() {
        let result = MemoryInsightService.cardPayloads(from: payload([
            card(id: "a", pattern: "habit_break", evidence: true, candidate: true),
        ]))
        let first = try! XCTUnwrap(result.first)
        XCTAssertEqual(first["title"] as? String, "标题a")
        XCTAssertEqual(first["summary"] as? String, "正文a")
        XCTAssertEqual(first["patternType"] as? String, "habit_break")
        XCTAssertEqual(first["cardType"] as? String, MemoryInsightCardType.habit.rawValue)
        let evidence = first["evidence"] as? [[String: String]]
        XCTAssertEqual(evidence?.first?["excerpt"], "摘录a")
        XCTAssertEqual(evidence?.first?["sourceID"], "11111111-1111-1111-1111-111111111111")
        let candidate = first["memoryCandidate"] as? [String: String]
        XCTAssertEqual(candidate?["subjectKey"], "habit.quit")
        XCTAssertEqual(candidate?["aiUseSummary"], "AI 用")
    }

    func test没有记忆候选的卡不带memoryCandidate键() {
        let result = MemoryInsightService.cardPayloads(from: payload([
            card(id: "a", pattern: "habit_break", evidence: true),
        ]))
        XCTAssertNil(result.first?["memoryCandidate"])
    }
}
