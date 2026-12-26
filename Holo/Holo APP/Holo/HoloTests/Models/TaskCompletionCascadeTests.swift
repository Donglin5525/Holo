//
//  TaskCompletionCascadeTests.swift
//  HoloTests
//
//  主任务完成 ⇔ 子任务全完成的级联不变式单测
//

import XCTest
import CoreData
@testable import Holo

final class TaskCompletionCascadeTests: XCTestCase {

    private func makeRepo() throws -> (TodoRepository, NSManagedObjectContext) {
        let model = CoreDataTestSupport.sharedModel
        let container = NSPersistentContainer(name: "CompletionCascadeTest", managedObjectModel: model)
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        container.persistentStoreDescriptions = [description]
        var storeError: Error?
        container.loadPersistentStores { _, error in storeError = error }
        if let storeError { throw storeError }
        let ctx = container.viewContext
        let repository = TodoRepository(context: ctx)
        CoreDataTestSupport.retain(container, ctx, repository)
        return (repository, ctx)
    }

    /// 造一个带 3 条子任务（第 1 条已勾、其余未勾）的任务
    private func makeTaskWithChecklist(_ repo: TodoRepository) throws -> TodoTask {
        let task = try repo.createTask(title: "整理房间")
        _ = try repo.addCheckItem(title: "桌面", to: task, order: 0)
        _ = try repo.addCheckItem(title: "地面", to: task, order: 1)
        _ = try repo.addCheckItem(title: "衣柜", to: task, order: 2)
        let first = (task.checkItems?.allObjects as? [CheckItem] ?? [])
            .sorted { $0.order < $1.order }.first
        if let first { try repo.toggleCheckItem(first) }
        return task
    }

    private func checkItems(of task: TodoTask) -> [CheckItem] {
        (task.checkItems?.allObjects as? [CheckItem] ?? []).sorted { $0.order < $1.order }
    }

    // MARK: - 级联勾选

    func test_完成主任务_未勾子任务全部级联勾上() throws {
        let (repo, _) = try makeRepo()
        let task = try makeTaskWithChecklist(repo)

        _ = try repo.toggleTaskCompletion(task)

        XCTAssertTrue(task.completed)
        XCTAssertEqual(checkItems(of: task).count, 3)
        XCTAssertTrue(checkItems(of: task).allSatisfy(\.isChecked), "主任务完成后子任务应全部勾上")
    }

    func test_取消完成_子任务勾选进度保留() throws {
        let (repo, _) = try makeRepo()
        let task = try makeTaskWithChecklist(repo)
        _ = try repo.toggleTaskCompletion(task)

        _ = try repo.toggleTaskCompletion(task)

        XCTAssertFalse(task.completed)
        XCTAssertTrue(checkItems(of: task).allSatisfy(\.isChecked), "取消完成后子任务进度不应被清掉")
    }

    func test_completeTask入口_同样级联勾选() throws {
        let (repo, _) = try makeRepo()
        let task = try makeTaskWithChecklist(repo)

        try repo.completeTask(task)

        XCTAssertTrue(task.completed)
        XCTAssertTrue(checkItems(of: task).allSatisfy(\.isChecked))
    }

    func test_无子任务任务_完成不受级联影响() throws {
        let (repo, _) = try makeRepo()
        let task = try repo.createTask(title: "纯待办")

        _ = try repo.toggleTaskCompletion(task)

        XCTAssertTrue(task.completed)
        XCTAssertTrue(checkItems(of: task).isEmpty)
    }

    // MARK: - 重复任务「跳过这一次」（2026-12-22 功能完整性审计 TASK-001/002）
    // 此前删除重复任务的当前期会把规则一起送进回收站，整条重复静默终止。

    /// 每天重复、还剩 3 期的任务，截止今天
    private func makeDailyRepeatingTask(_ repo: TodoRepository, untilDate: Date? = nil) throws -> TodoTask {
        let today = Calendar.current.startOfDay(for: Date())
        let task = try repo.createTask(title: "晨会", dueDate: today)
        _ = try repo.createRepeatRule(type: .daily, for: task, untilDate: untilDate, untilCount: untilDate == nil ? 3 : nil)
        return task
    }

    func test_重复任务_跳过这一次_下一期生成规则接力_本期进回收站不算完成() throws {
        let (repo, _) = try makeRepo()
        let today = Calendar.current.startOfDay(for: Date())
        let task = try makeDailyRepeatingTask(repo)
        _ = try repo.addCheckItem(title: "准备材料", to: task, order: 0)

        let next = try repo.skipCurrentOccurrence(of: task)

        let nextTask = try XCTUnwrap(next, "还有后续期数，应生成下一期")
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: today))
        XCTAssertEqual(nextTask.dueDate.map { Calendar.current.startOfDay(for: $0) }, tomorrow, "下一期截止日按每天规则推进一天")
        XCTAssertEqual(nextTask.title, "晨会")
        XCTAssertFalse(nextTask.completed, "跳过不等于完成：下一期是待办")
        let nextRule = try XCTUnwrap(nextTask.repeatRule, "重复规则应接力到下一期")
        XCTAssertEqual(nextRule.untilCount, 2, "「重复 N 次」的剩余期数随规则递减")
        XCTAssertNil(task.repeatRule, "规则不再挂在被跳过的这一期上")
        XCTAssertTrue(task.deletedFlag, "被跳过的这一期应进回收站（软删）")
        XCTAssertFalse(task.completed, "被跳过的这一期不应被标成已完成")
        let nextItems = (nextTask.checkItems?.allObjects as? [CheckItem] ?? [])
        XCTAssertEqual(nextItems.map(\.title), ["准备材料"], "子任务整份带到下一期")
        XCTAssertTrue(nextItems.allSatisfy { !$0.isChecked }, "下一期的子任务重建为待办")

        repo.loadActiveTasks()
        XCTAssertTrue(repo.activeTasks.contains { $0.id == nextTask.id }, "下一期应出现在活动任务里")
        XCTAssertFalse(repo.activeTasks.contains { $0.id == task.id }, "被跳过的这一期不应再出现在活动任务里")
    }

    func test_重复任务_跳过已达结束条件的最后一期_不再生成下一期() throws {
        let (repo, _) = try makeRepo()
        let today = Calendar.current.startOfDay(for: Date())
        let task = try makeDailyRepeatingTask(repo, untilDate: today)

        let next = try repo.skipCurrentOccurrence(of: task)

        XCTAssertNil(next, "结束日期就是今天，没有下一期")
        XCTAssertTrue(task.deletedFlag, "最后一期照常进回收站")
        repo.loadActiveTasks()
        XCTAssertTrue(repo.activeTasks.isEmpty, "不应凭空多出一条任务")
    }

    func test_普通任务_跳过入口等同普通删除() throws {
        let (repo, _) = try makeRepo()
        let task = try repo.createTask(title: "买牛奶")

        let next = try repo.skipCurrentOccurrence(of: task)

        XCTAssertNil(next)
        XCTAssertTrue(task.deletedFlag)
    }
}
