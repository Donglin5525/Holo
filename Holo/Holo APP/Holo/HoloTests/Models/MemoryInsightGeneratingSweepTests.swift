import XCTest
import CoreData
@testable import Holo

/// 「生成中」僵尸记录清理（2026-12-04 洞察可信度方案 P0-3）。
/// 生产里 63 条洞察永远停在 generating：App 被系统挂起/杀掉时没人把它收口，
/// 而旧的 cleanupFailed 只清 failed，同周期重试还会再叠一条。
@MainActor
final class MemoryInsightGeneratingSweepTests: XCTestCase {

    private var repo: MemoryInsightRepository!

    override func setUp() async throws {
        await CoreDataStack.shared.waitUntilReady()
        repo = MemoryInsightRepository()
    }

    private func uniquePeriod() -> (start: Date, end: Date) {
        let start = Date(timeIntervalSinceNow: -30 * 86_400 - TimeInterval.random(in: 0...100_000))
        return (start, start.addingTimeInterval(6 * 86_400))
    }

    private func makeGenerating(startedAgo seconds: TimeInterval) throws -> MemoryInsight {
        let period = uniquePeriod()
        let insight = try repo.saveGenerating(
            periodType: .weekly, start: period.start, end: period.end,
            snapshotHash: "sweep-\(UUID().uuidString)"
        )
        insight.generatedAt = Date().addingTimeInterval(-seconds)
        try insight.managedObjectContext?.save()
        return insight
    }

    func test超时的生成中记录被收口为failed_abandoned() throws {
        let stale = try makeGenerating(startedAgo: 600)
        let swept = repo.sweepAbandonedGenerating()
        XCTAssertGreaterThanOrEqual(swept, 1)
        XCTAssertEqual(stale.insightStatus, .failed)
        XCTAssertEqual(stale.errorCategory, "abandoned")
    }

    func test刚开始的生成中记录不被误杀() throws {
        let live = try makeGenerating(startedAgo: 5)
        repo.sweepAbandonedGenerating()
        XCTAssertEqual(live.insightStatus, .generating, "还在 70s 超时窗口内的真实生成不能被收口")
    }

    func test同周期重新发起时旧的生成中记录被清掉_不再叠加() throws {
        let period = uniquePeriod()
        let first = try repo.saveGenerating(
            periodType: .weekly, start: period.start, end: period.end, snapshotHash: "a-\(UUID().uuidString)"
        )
        let firstID = first.id
        _ = try repo.saveGenerating(
            periodType: .weekly, start: period.start, end: period.end, snapshotHash: "b-\(UUID().uuidString)"
        )
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSPredicate(format: "periodStart == %@ AND periodType == %@",
                                        period.start as NSDate, MemoryInsightPeriodType.weekly.rawValue)
        let rows = try CoreDataStack.shared.viewContext.fetch(request)
        XCTAssertEqual(rows.count, 1, "同周期只应保留最新一条生成中记录")
        XCTAssertNotEqual(rows.first?.id, firstID)
    }
}
