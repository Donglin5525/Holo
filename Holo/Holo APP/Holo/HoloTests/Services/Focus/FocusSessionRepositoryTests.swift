//
//  FocusSessionRepositoryTests.swift
//  HoloTests
//
//  专注会话仓库：写入、幂等、软删除、按关联对象读取。
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class FocusSessionRepositoryTests: XCTestCase {

    private var context: NSManagedObjectContext { CoreDataTestSupport.sharedTestContainer.viewContext }

    private func makeRepo() throws -> FocusSessionRepository {
        // 共享容器跨用例复用：每个用例开头清空本实体，避免互相污染
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "FocusSession")
        for obj in try context.fetch(request) { context.delete(obj as! NSManagedObject) }
        try context.save()
        let repo = FocusSessionRepository(context: context)
        // @MainActor 类在测试里反复 dealloc 会触发 swift_task_deinit 崩溃，统一常驻（见 CoreDataTestSupport.retain）
        CoreDataTestSupport.retain(repo)
        return repo
    }

    private func snapshot(
        id: UUID = UUID(),
        at offset: TimeInterval = 0,
        completed: Bool = true,
        binding: FocusBinding = .none,
        theme: FocusTheme = .moon
    ) -> FocusSessionSnapshot {
        FocusSessionSnapshot(
            id: id,
            startedAt: Date(timeIntervalSince1970: 1_800_000_000 + offset),
            plannedSeconds: 1500,
            spentSeconds: completed ? 1500 : 420,
            completed: completed,
            binding: binding,
            theme: theme
        )
    }

    func testSaveAndReadBackRoundTrip() throws {
        let repo = try makeRepo()
        let habitID = UUID()
        let s = snapshot(binding: .habit(id: habitID, title: "阅读 30 分钟"), theme: .ink)
        try repo.save(s)

        let all = try repo.allSnapshots()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0], s)
    }

    func testAbandonedRecordKeepsSpentSecondsAndFlag() throws {
        let repo = try makeRepo()
        try repo.save(snapshot(completed: false))
        let got = try repo.allSnapshots()[0]
        XCTAssertFalse(got.completed)
        XCTAssertEqual(got.spentSeconds, 420)
        XCTAssertEqual(got.countedMinutes, 0)
    }

    func testSaveSameIDTwiceIsIdempotent() throws {
        let repo = try makeRepo()
        let id = UUID()
        try repo.save(snapshot(id: id, completed: false))
        try repo.save(snapshot(id: id, completed: true))
        let all = try repo.allSnapshots()
        XCTAssertEqual(all.count, 1, "重放结算不得产生第二条")
        XCTAssertTrue(all[0].completed)
    }

    func testSnapshotsAreSortedByStartTimeAscending() throws {
        let repo = try makeRepo()
        try repo.save(snapshot(at: 300))
        try repo.save(snapshot(at: 100))
        try repo.save(snapshot(at: 200))
        let times = try repo.allSnapshots().map(\.startedAt.timeIntervalSince1970)
        XCTAssertEqual(times, times.sorted())
    }

    func testSoftDeleteHidesRecord() throws {
        let repo = try makeRepo()
        let id = UUID()
        try repo.save(snapshot(id: id))
        try repo.save(snapshot(at: 10))
        try repo.delete(id: id)
        let all = try repo.allSnapshots()
        XCTAssertEqual(all.count, 1)
        XCTAssertNotEqual(all[0].id, id)
    }

    func testFetchByBoundObject() throws {
        let repo = try makeRepo()
        let a = UUID(), b = UUID()
        try repo.save(snapshot(at: 0, binding: .task(id: a, title: "写周报")))
        try repo.save(snapshot(at: 10, binding: .task(id: a, title: "写周报")))
        try repo.save(snapshot(at: 20, binding: .task(id: b, title: "整理发票")))
        try repo.save(snapshot(at: 30, binding: .habit(id: a, title: "同 ID 不同类")))

        XCTAssertEqual(try repo.snapshots(boundTo: .task, id: a).count, 2)
        XCTAssertEqual(try repo.snapshots(boundTo: .task, id: b).count, 1)
        XCTAssertEqual(try repo.snapshots(boundTo: .habit, id: a).count, 1)
    }

    func testUnknownThemeRawFallsBackWhenReadingOldRow() throws {
        let repo = try makeRepo()
        let record = try repo.save(snapshot())
        record.themeRaw = "from-the-future"
        try context.save()
        XCTAssertEqual(try repo.allSnapshots()[0].theme, .moon)
    }
}
