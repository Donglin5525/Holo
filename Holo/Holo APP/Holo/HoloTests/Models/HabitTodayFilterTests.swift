//
//  HabitTodayFilterTests.swift
//  HoloTests
//
//  2026-10-07 今天页「全部/未记录」筛选回归（东林实报点击不生效）：
//  「未记录」进入时只固定当时还没记录的集合；本次记录的原位保留；
//  离开再进按当下重算。历史坑：旧实现把全部行收进集合 = 筛选恒等于全部。
//

import Combine
import CoreData
import XCTest
@testable import Holo

@MainActor
final class HabitTodayFilterTests: XCTestCase {

    private func makeStack() throws -> HabitRepository {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Habit", "HabitRecord"])
        return HabitRepository(context: context, observesRemoteChanges: false, readinessGateOverride: { false })
    }

    private func makeHabit(in context: NSManagedObjectContext, name: String) throws -> Habit {
        let habit = context.insertTestObject(Habit.self)
        habit.id = UUID()
        habit.name = name
        habit.icon = "drop.fill"
        habit.color = "#3B76C9"
        habit.type = HabitType.checkIn.rawValue
        habit.frequency = HabitFrequency.daily.rawValue
        habit.aggregationType = HabitAggregationType.sum.rawValue
        habit.isBadHabit = false
        habit.isArchived = false
        habit.sortOrder = 0
        habit.createdAt = Date()
        habit.updatedAt = Date()
        return habit
    }

    private func seedCheckIn(in context: NSManagedObjectContext, habitId: UUID, date: Date) throws {
        let record = context.insertTestObject(HabitRecord.self)
        record.id = UUID()
        record.habitId = habitId
        record.date = date
        record.isCompleted = true
        record.isRetroactive = false
    }

    func test_未记录筛选_只留进入时未记录的习惯_原位保留_重进重算() throws {
        let repo = try makeStack()
        let context = repo.context
        let recorded = try makeHabit(in: context, name: "已记录习惯")
        let pending = try makeHabit(in: context, name: "未记录习惯")
        try seedCheckIn(in: context, habitId: recorded.id, date: Date())
        try context.save()
        repo.setup()

        let model = HabitModuleViewModel(repository: repo)
        // iOS 26.3 hosted XCTest 坑（在档）：局部 ObservableObject 测试结束销毁触发
        // malloc 非法释放——VM 与栈对象一并 retain 到进程结束
        CoreDataTestSupport.retain(repo, model)
        model.warmUp()
        XCTAssertEqual(model.filteredTodayRows.count, 2, "默认「全部」不筛")

        model.todayFilter = .unrecorded
        XCTAssertEqual(model.filteredTodayRows.map(\.name), ["未记录习惯"],
                       "「未记录」只留进入时还没记录的习惯，已记录行不得出现")

        // 固定集合语义：筛选不动，本次记录成功的行原位保留变成已记录
        try seedCheckIn(in: context, habitId: pending.id, date: Date())
        try context.save()
        model.refresh()
        XCTAssertEqual(model.filteredTodayRows.map(\.name), ["未记录习惯"],
                       "筛选中记录成功，该行原位保留")

        // 离开再进：集合按当下重算，全部已记录 → 空（空态接管）
        model.todayFilter = .all
        XCTAssertEqual(model.filteredTodayRows.count, 2)
        model.todayFilter = .unrecorded
        XCTAssertTrue(model.filteredTodayRows.isEmpty, "重进筛选按当下重算")
    }

    func testRefreshAfterStoreChangesProjectsCurrentHabits() async throws {
        let repo = try makeStack()
        let context = repo.context
        let staleActive = try makeHabit(in: context, name: "已移除的活跃习惯")
        let stalePaused = try makeHabit(in: context, name: "已移除的暂停习惯")
        stalePaused.isPaused = true
        let softDeleted = try makeHabit(in: context, name: "放入回收站")
        let restoreID = softDeleted.id
        try context.save()
        repo.setup()

        let model = HabitModuleViewModel(repository: repo)
        CoreDataTestSupport.retain(repo, model)
        model.warmUp()
        XCTAssertEqual(model.todayRows.count, 2)
        XCTAssertEqual(model.pausedRows.count, 1)

        // 模拟底层存储先变，习惯仓库缓存和延迟刷新的通知还没对齐。
        context.delete(staleActive)
        context.delete(stalePaused)
        softDeleted.deletedAt = Date()
        let latest = try makeHabit(in: context, name: "同步新出现的习惯")
        let latestID = latest.id
        let archived = try makeHabit(in: context, name: "归档习惯")
        archived.isArchived = true
        let archivedID = archived.id
        try context.save()
        XCTAssertNil(staleActive.managedObjectContext)
        XCTAssertNil(stalePaused.managedObjectContext)

        model.refresh()
        XCTAssertEqual(model.todayRows.map(\.id), [latestID])
        XCTAssertTrue(model.pausedRows.isEmpty)
        XCTAssertEqual(model.archivedRows.map(\.id), [archivedID])

        softDeleted.deletedAt = nil
        softDeleted.isPaused = true
        try context.save()
        let restored = expectation(description: "习惯变更通知刷新回收站恢复后的暂停分组")
        let subscription = model.$pausedRows
            .first { $0.map(\.id) == [restoreID] }
            .sink { _ in restored.fulfill() }
        defer { subscription.cancel() }
        NotificationCenter.default.post(name: .habitDataDidChange, object: nil)
        await fulfillment(of: [restored], timeout: 3)
        XCTAssertEqual(model.todayRows.map(\.id), [latestID])
        XCTAssertEqual(model.pausedRows.map(\.id), [restoreID])
    }
}

/// 2026-10-09 触觉回归锁（东林实报打卡无震动）：V1 重构把触觉随旧磁贴留在
/// HabitTileView，协调器只接了视觉暖光。此矩阵钉死「写库成功必有对应档位触觉」，
/// 再重构不得静默丢档。
final class HabitHapticPolicyTests: XCTestCase {

    private func receipt(newState: Bool? = nil, firstCompletion: Bool = false) -> HabitActionReceipt {
        HabitActionReceipt(
            operationID: UUID(), habitId: UUID(), kind: .toggleCheckIn,
            recordId: nil, previousCheckInState: nil, newCheckInState: newState,
            isTodayFirstCompletion: firstCompletion
        )
    }

    func test_打卡_勾上success_取消light() {
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .toggleCheckIn, result: .confirmed(receipt(newState: true))), .success)
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .toggleCheckIn, result: .confirmed(receipt(newState: false))), .light)
    }

    func test_数值与计数_当日首笔success_追加light() {
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .addNumeric(value: 3), result: .confirmed(receipt(firstCompletion: true))), .success)
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .addNumeric(value: 3), result: .confirmed(receipt(firstCompletion: false))), .light)
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .increment(amount: 1), result: .confirmed(receipt(firstCompletion: true))), .success)
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .increment(amount: 1), result: .confirmed(receipt(firstCompletion: false))), .light)
    }

    func test_计数撤回与补录明细操作_恒light() {
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .removeLatestNumeric, result: .confirmed(receipt())), .light)
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .retroactive(mode: .sign, day: Date(), value: nil), result: .confirmed(receipt())), .light)
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .updateRecord(recordId: UUID(), value: nil, note: nil), result: .confirmed(receipt())), .light)
        XCTAssertEqual(HabitHapticPolicy.haptic(for: .deleteRecord(recordId: UUID()), result: .confirmed(receipt())), .light)
    }

    func test_失败无变化与需权益_不震() {
        XCTAssertNil(HabitHapticPolicy.haptic(for: .toggleCheckIn, result: .invalidated(.habitPaused)))
        XCTAssertNil(HabitHapticPolicy.haptic(for: .toggleCheckIn, result: .unchanged(.alreadyRecorded)))
        XCTAssertNil(HabitHapticPolicy.haptic(for: .toggleCheckIn, result: .failed("网络中断")))
        XCTAssertNil(HabitHapticPolicy.haptic(for: .retroactive(mode: .sign, day: Date(), value: nil), result: .requiresEntitlement(.retroactiveQuotaExhausted)))
    }
}
