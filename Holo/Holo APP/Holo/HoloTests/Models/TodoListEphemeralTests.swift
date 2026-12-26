//
//  TodoListEphemeralTests.swift
//  HoloTests
//
//  一次性清单退场机制单测（2026-10-11）
//
//  覆盖：reconcile 退场扫描各分支（全完成/有未完成/长期/宽限期/空清单）、
//  创建来源赋值（AI 归组新建标一次性、匹配已有不改）、恢复即转正、
//  存量迁移口径（做完的收/有任务不收/空清单不收）、completeTask 端到端收口、
//  删除清单进回收站（DeleteListRecycleTests，2026-12-22 审计 H-006）
//

import XCTest
import CoreData
import UserNotifications
@testable import Holo

@MainActor
final class TodoListEphemeralTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: TodoRepository!

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearAllEntities(context)
        repo = TodoRepository(context: context)
    }

    // MARK: - 构造

    /// 造清单；createdMinutesAgo 传 nil 表示现在创建（宽限期内），传分钟数则回拨
    @discardableResult
    private func makeList(
        name: String,
        isEphemeral: Bool,
        archived: Bool = false,
        createdMinutesAgo: Double? = 60
    ) throws -> TodoList {
        let list = TodoList.create(in: context, name: name, isEphemeral: isEphemeral)
        if let minutes = createdMinutesAgo {
            list.createdAt = Date().addingTimeInterval(-minutes * 60)
        }
        list.archived = archived
        try context.save()
        return list
    }

    @discardableResult
    private func makeTask(
        in list: TodoList,
        title: String = "任务",
        completed: Bool = false
    ) throws -> TodoTask {
        let task = try repo.createTask(title: title, list: list)
        if completed {
            task.completed = true
            task.completedAt = Date()
            try context.save()
        }
        return task
    }

    // MARK: - reconcile 退场扫描

    func test_一次性清单全完成_自动归档() throws {
        let list = try makeList(name: "小房间收拾", isEphemeral: true)
        try makeTask(in: list, title: "桌面", completed: true)
        try makeTask(in: list, title: "地面", completed: true)

        let retired = repo.reconcileEphemeralLists()

        XCTAssertEqual(retired, 1)
        XCTAssertTrue(list.archived, "做完的一次性清单应被自动归档")
    }

    func test_一次性清单还有未完成任务_不动() throws {
        let list = try makeList(name: "2026东京", isEphemeral: true)
        try makeTask(in: list, title: "订机票", completed: true)
        try makeTask(in: list, title: "订酒店")

        let retired = repo.reconcileEphemeralLists()

        XCTAssertEqual(retired, 0)
        XCTAssertFalse(list.archived)
    }

    func test_长期清单全完成_绝不自动归档() throws {
        let list = try makeList(name: "工作", isEphemeral: false)
        try makeTask(in: list, title: "周报", completed: true)

        let retired = repo.reconcileEphemeralLists()

        XCTAssertEqual(retired, 0)
        XCTAssertFalse(list.archived, "手建的长期清单哪怕全做完也只许手动归档")
    }

    func test_新建十分钟内的一次性清单_宽限不收() throws {
        // AI 归组是「先建空清单、随后建任务」两步，宽限期内不收
        let list = try makeList(name: "刚建的归组", isEphemeral: true, createdMinutesAgo: nil)

        let retired = repo.reconcileEphemeralLists()

        XCTAssertEqual(retired, 0)
        XCTAssertFalse(list.archived)
    }

    func test_老的一次性空清单_照收() throws {
        let list = try makeList(name: "任务没建成的归组", isEphemeral: true, createdMinutesAgo: 60)

        let retired = repo.reconcileEphemeralLists()

        XCTAssertEqual(retired, 1)
        XCTAssertTrue(list.archived)
    }

    // MARK: - 创建来源赋值

    func test_AI归组新建清单_默认一次性() throws {
        let outcome = try repo.matchOrCreateList(named: "东京旅行")

        XCTAssertEqual(outcome?.created, true)
        XCTAssertEqual(outcome?.list.isEphemeral, true)
    }

    func test_AI归组匹配已有长期清单_不改其类型() throws {
        let existing = try makeList(name: "工作", isEphemeral: false)

        let outcome = try repo.matchOrCreateList(named: "工作")

        XCTAssertEqual(outcome?.created, false)
        XCTAssertIdentical(outcome?.list, existing)
        XCTAssertEqual(existing.isEphemeral, false, "匹配复用不应改已有清单的一次性标记")
    }

    // MARK: - 恢复即转正

    func test_恢复归档清单_自动转长期() throws {
        let list = try makeList(name: "又活过来的项目", isEphemeral: true, archived: true)

        try repo.unarchiveList(list)

        XCTAssertFalse(list.archived)
        XCTAssertEqual(list.isEphemeral, false, "手动恢复是还要用的信号，应转长期防反复收走")
    }

    // MARK: - 存量迁移口径

    func test_存量迁移_只收做完的不分来源() throws {
        let finished = try makeList(name: "做完的一次性项目", isEphemeral: false)
        try makeTask(in: finished, title: "步骤", completed: true)
        let ongoing = try makeList(name: "还有任务", isEphemeral: false)
        try makeTask(in: ongoing, title: "未完成")
        let neverUsed = try makeList(name: "手建还没用", isEphemeral: false)
        _ = neverUsed
        let alreadyArchived = try makeList(name: "已在归档", isEphemeral: false, archived: true)
        try makeTask(in: alreadyArchived, title: "旧任务", completed: true)

        let archived = try TodoListEphemeralMigration.archiveEmptiedLists(in: context)

        XCTAssertEqual(archived, 1)
        XCTAssertTrue(finished.archived, "有已完成任务且无未完成的存量清单应收")
        XCTAssertFalse(ongoing.archived)
        XCTAssertFalse(neverUsed.archived, "从未有任务的空清单不收（可能是手建未启用）")
        XCTAssertTrue(alreadyArchived.archived, "已归档保持原状")
    }

    // MARK: - 端到端收口

    func test_完成任务经仓库落库_清单自动退场() throws {
        let list = try makeList(name: "收尾项目", isEphemeral: true)
        let task = try makeTask(in: list, title: "最后一步")

        try repo.completeTask(task)

        XCTAssertTrue(task.completed)
        XCTAssertTrue(list.archived, "completeTask → notifyDataChange → reconcile 收口应自动退场")
    }
}

// MARK: - 删除清单进回收站（2026-12-22 审计 H-006 回归锁定）
//
// 东林 2026-12-22 拍板：删除清单不再级联硬删——清单下未在回收站的任务（含已完成、已归档）
// 与清单本体同批软删进回收站，可整批恢复；已在回收站里的任务保持原批次不动。
// 独立 XCTestCase 追加在本文件（HoloTests 逐文件挂 pbxproj，并行会话在途改动 pbxproj 时不新增文件挂载）。

@MainActor
final class DeleteListRecycleTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: TodoRepository!

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["TodoTask", "CheckItem", "RepeatRule", "TodoList", "TodoFolder", "RecycleBinBatch"])
        repo = TodoRepository(context: context)
        CoreDataTestSupport.retain(repo)
    }

    /// 「家」文件夹下的「装修」清单，含三种状态的任务各一条：未完成 / 已完成 / 已归档
    private func makeFurnishedList() throws -> (list: TodoList, open: TodoTask, done: TodoTask, archived: TodoTask) {
        let folder = try repo.createFolder(name: "家")
        let list = try repo.createList(name: "装修", folder: folder)
        let open = try repo.createTask(title: "选瓷砖", list: list)
        let done = try repo.createTask(title: "定方案", list: list)
        try repo.completeTask(done)
        let archived = try repo.createTask(title: "量尺寸", list: list)
        try repo.archiveTask(archived)
        return (list, open, done, archived)
    }

    // MARK: - 软删与归属

    func test删除清单_任务与清单同批进回收站_归属保留() throws {
        let (list, open, done, archived) = try makeFurnishedList()

        try repo.deleteList(list)

        let batchID = list.deletedBatchId
        XCTAssertNotNil(batchID, "清单本体带批次号进回收站（界面隐藏，等恢复）")
        for task in [open, done, archived] {
            XCTAssertNotNil(task.deletedAt, "\(task.title)：应进回收站")
            XCTAssertEqual(task.deletedBatchId, batchID, "\(task.title)：与清单同一批次")
            XCTAssertTrue(task.deletedFlag, "\(task.title)：删除标记与单条删除一致")
            XCTAssertTrue(task.list === list, "\(task.title)：对清单的归属保留")
        }
        XCTAssertTrue(done.completed, "已完成历史原样进回收站")
        XCTAssertEqual(try repo.getTasks(for: list).count, 0, "清单下不再有在用任务")
        XCTAssertFalse(repo.allActiveLists().contains { $0.id == list.id }, "已删清单不再出现在清单列表")
        XCTAssertEqual(list.folder?.name, "家", "清单仍挂在原文件夹下，恢复后回到原位")
    }

    func test删除空清单_清单本体进回收站() throws {
        let list = try repo.createList(name: "空清单")

        try repo.deleteList(list)

        XCTAssertNotNil(list.deletedBatchId)
        XCTAssertFalse(repo.allActiveLists().contains { $0.id == list.id })
    }

    func test删除清单_已在回收站的任务保持原批次() throws {
        let list = try repo.createList(name: "装修")
        let trashedEarlier = try repo.createTask(title: "上周就删了", list: list)
        try repo.deleteTask(trashedEarlier)
        let earlierBatchID = trashedEarlier.deletedBatchId
        let live = try repo.createTask(title: "还在用", list: list)

        try repo.deleteList(list)

        XCTAssertEqual(trashedEarlier.deletedBatchId, earlierBatchID, "已在回收站的任务保持原批次不动")
        XCTAssertNotEqual(live.deletedBatchId, earlierBatchID, "本次删除的任务进新批次")
        XCTAssertEqual(live.deletedBatchId, list.deletedBatchId)
    }

    // MARK: - 恢复

    func test整批恢复_清单随任务一起回来() throws {
        let (list, open, done, archived) = try makeFurnishedList()
        try repo.deleteList(list)
        let batchID = try XCTUnwrap(list.deletedBatchId)

        // 与 RecycleBinRestoreEngine.restoreBatch 同一个恢复动作：按批次清标记 + 联动恢复父清单。
        // 这里不显式恢复清单，验证的是「恢复任务时把清单一起带回来」
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(format: "deletedBatchId == %@", batchID as CVarArg)
        let trashed = try context.fetch(request)
        XCTAssertEqual(trashed.count, 3, "三种状态的任务都在批次里")
        for task in trashed {
            task.clearDeletedMark()
            RecycleBinService.restoreLinkedParents(of: task, in: context)
        }
        try context.save()

        XCTAssertNil(list.deletedAt, "清单随任务一起恢复")
        XCTAssertTrue(repo.allActiveLists().contains { $0.id == list.id }, "恢复后清单重新出现在清单列表")
        XCTAssertEqual(
            Set(try repo.getTasks(for: list).map(\.title)), ["选瓷砖", "定方案"],
            "未完成与已完成的任务回到清单；已归档的按原状态保留"
        )
        XCTAssertNil(archived.deletedAt)
        XCTAssertTrue(archived.archived)
        XCTAssertTrue(done.completed, "恢复不改完成状态")
    }

    // MARK: - 提醒与界面

    /// 记录仓库发起的「按任务 id 取消提醒」请求（真实通知中心需要系统授权，测试宿主验证不了）
    private final class RecordingRepository: TodoRepository {
        private(set) var cancelledTaskIDs: [UUID] = []

        override func cancelReminders(taskIDs: [UUID]) {
            cancelledTaskIDs.append(contentsOf: taskIDs)
        }
    }

    /// 不依赖系统通知授权的确定性验证：删清单时对清单下全部在用任务（含已完成、已归档）发起提醒取消
    func test删除清单_对清单下全部在用任务发起取消提醒() throws {
        let recording = RecordingRepository(context: context)
        CoreDataTestSupport.retain(recording)
        let list = try recording.createList(name: "装修")
        let open = try recording.createTask(title: "选瓷砖", list: list)
        let done = try recording.createTask(title: "定方案", list: list)
        try recording.completeTask(done)
        let archived = try recording.createTask(title: "量尺寸", list: list)
        try recording.archiveTask(archived)
        let trashedEarlier = try recording.createTask(title: "上周就删了", list: list)
        try recording.deleteTask(trashedEarlier)
        XCTAssertTrue(recording.cancelledTaskIDs.isEmpty, "前置：以上操作都不经按 id 批量取消")

        try recording.deleteList(list)

        XCTAssertEqual(
            Set(recording.cancelledTaskIDs), [open.id, done.id, archived.id],
            "应对清单下全部在用任务（含已完成、已归档）发起取消；已在回收站的不重复取消"
        )
    }

    /// 走真实通知中心：先排两条挂在任务 id 前缀下的待发通知（与 TodoNotificationService 的标识规则一致），
    /// 删清单后应被取消。测试宿主未获通知授权时排不进待发列表，跳过并在结果里如实体现。
    func test删除清单_取消清单下任务的待发提醒() async throws {
        let center = UNUserNotificationCenter.current()
        let (list, open, _, archived) = try makeFurnishedList()
        let identifiers = [open, archived].map { "\($0.id.uuidString)-\(UUID().uuidString)" }
        defer {
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
        }
        for identifier in identifiers {
            try await center.add(UNNotificationRequest(
                identifier: identifier,
                content: UNNotificationContent(),
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3_600, repeats: false)
            ))
        }
        let pendingBefore = await center.pendingNotificationRequests().map(\.identifier)
        try XCTSkipIf(!identifiers.allSatisfy(pendingBefore.contains), "测试宿主未获通知授权，排不进待发列表")

        try repo.deleteList(list)

        // 取消由仓库异步发起，等它落地
        var stillPending = identifiers
        for _ in 0..<40 where !stillPending.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            let pending = await center.pendingNotificationRequests().map(\.identifier)
            stillPending = identifiers.filter { pending.contains($0) }
        }
        XCTAssertTrue(stillPending.isEmpty, "清单下任务的待发提醒应全部取消，仍在待发：\(stillPending)")
    }

    func test确认文案写明将移除的任务数与已完成数() throws {
        let (list, _, _, _) = try makeFurnishedList()

        let message = repo.listDeletionConfirmation(for: list)

        XCTAssertTrue(message.contains("3") && message.contains("1"), "应写明将移除 3 个任务（含 1 个已完成）：\(message)")
        XCTAssertTrue(message.contains("回收站") || message.contains("Recently Deleted"), "应说明可在回收站恢复：\(message)")
    }

    func test已删清单不再被按名匹配与语音找清单命中() throws {
        let (list, _, _, _) = try makeFurnishedList()
        try repo.deleteList(list)

        XCTAssertNil(repo.matchList(named: "装修"), "AI 建任务不应再按名命中已删清单")
        XCTAssertNil(TaskVoiceActionEngine.findList(named: "装修", in: repo), "语音移清单不应再命中已删清单")
    }
}
