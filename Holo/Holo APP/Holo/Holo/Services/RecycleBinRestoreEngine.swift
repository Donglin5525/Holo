//
//  RecycleBinRestoreEngine.swift
//  Holo
//
//  回收站恢复流程：冲突预检 + 批量/单条恢复 + 依赖联动
//
//  冲突规则（方案 §7）：
//  - 软删除下同 id 唯一，无主键冲突；冲突只发生在「内容撞车」——
//    删除后用户重新记了/导入了相似数据。
//  - 指纹判定按模块：财务复用导入去重指纹（日期|金额|类型|分类|账户），
//    任务=标题+截止日，习惯=名字+类型，想法=内容全文。
//  - 疑似重复默认跳过（保留现有数据），预览页可强制恢复。
//
//  联动规则：恢复子对象时若其同模块父对象仍处于软删状态（如交易的账户、
//    打卡记录的习惯、任务的清单、进度记录的目标、二级分类的一级分组），一并恢复父对象。
//
//  根与随行（2026-12-23「删除要进回收站」）：
//  一次删除事件带进回收站的往往不止一个对象——习惯带着全部打卡记录，目标带着进度记录和
//  它创建的任务 / 习惯，纪念日带着关联任务。随行对象没有独立意义：根被跳过（疑似重复）
//  或不在本次恢复范围内时，随行一并留在回收站。预检与执行共用同一份判定，说恢复几条就恢复几条。
//  判定与落库收在只认 context 的静态核心里（内存库可直接单测）；主线程入口只负责
//  接共享库、通知重排与广播。
//

import Foundation
import CoreData
import OSLog

// MARK: - 恢复数据模型

struct RestoreConflictItem: Identifiable, Equatable {
    /// 回收站对象的 id（恢复时据此跳过）
    let id: UUID
    let module: RecycleBinModule
    /// 回收站侧摘要
    let title: String
    let detail: String
    /// 现有数据侧摘要（撞车的对象）
    let existingDetail: String
}

struct RestorePreviewReport {
    var restorableCount = 0
    var conflicts: [RestoreConflictItem] = []
    var totalInBatch: Int { restorableCount + conflicts.count }
    var hasConflicts: Bool { !conflicts.isEmpty }
}

struct RestoreOutcomeReport {
    var restored = 0
    var skippedConflicts = 0
    var linkedRestored = 0
}

// MARK: - 批次内容与恢复判定（只认 context）

/// 批次内一个对象的身份
nonisolated struct RecycleBinTrashKey: Hashable {
    let entityName: String
    let id: UUID
}

/// 一个回收站批次里的全部对象：按实体分组，并建好 (实体, id) 索引。
/// 预检与恢复执行共用，保证「预检说恢复几条、实际就恢复几条」。
nonisolated struct RecycleBinBatchContents {
    /// 有对象的实体，顺序沿用传入的实体清单（父对象在前）
    let entityOrder: [String]
    private let objectsByEntity: [String: [NSManagedObject]]
    private let index: [RecycleBinTrashKey: NSManagedObject]

    init(batchId: UUID, entityNames: [String], in context: NSManagedObjectContext) throws {
        var order: [String] = []
        var byEntity: [String: [NSManagedObject]] = [:]
        var index: [RecycleBinTrashKey: NSManagedObject] = [:]
        for entityName in entityNames {
            let objects = try RecycleBinService.fetchBatchObjects(entityName: entityName, batchId: batchId, in: context)
            guard !objects.isEmpty else { continue }
            order.append(entityName)
            byEntity[entityName] = objects
            for object in objects {
                if let key = Self.key(of: object) { index[key] = object }
            }
        }
        entityOrder = order
        objectsByEntity = byEntity
        self.index = index
    }

    /// 批次内全部对象（按实体清单顺序）
    var allObjects: [NSManagedObject] {
        entityOrder.flatMap { objectsByEntity[$0] ?? [] }
    }

    func object(_ key: RecycleBinTrashKey) -> NSManagedObject? {
        index[key]
    }

    static func key(of object: NSManagedObject) -> RecycleBinTrashKey? {
        guard let entityName = object.entity.name, let id = object.value(forKey: "id") as? UUID else { return nil }
        return RecycleBinTrashKey(entityName: entityName, id: id)
    }
}

/// 恢复判定：批次内每个对象「恢复」还是「留在回收站」
///
/// 三个条件依次成立才恢复——在本次恢复范围内（整批 / 指定模块 / 以某个对象为根的一组）→
/// 自身不在跳过名单（预检查出的疑似重复）→ 根对象（若同在本批次）同样恢复。
/// 随行数据由此跟着根走。
nonisolated struct RecycleBinRestoreDecision {
    private let decisions: [RecycleBinTrashKey: Bool]
    private let skipConflictIds: Set<UUID>

    /// 整批或按模块恢复
    /// - Parameter requestedEntityNames: nil = 整批；否则只恢复这些实体的对象
    init(_ contents: RecycleBinBatchContents, requestedEntityNames: Set<String>? = nil, skipConflictIds: Set<UUID> = []) {
        self.skipConflictIds = skipConflictIds
        decisions = Self.decideAll(contents, skipConflictIds: skipConflictIds) { object in
            guard let requestedEntityNames, let entityName = object.entity.name else { return true }
            return requestedEntityNames.contains(entityName)
        }
    }

    /// 单条恢复：root 及它在批次内的随行数据
    init(_ contents: RecycleBinBatchContents, root: NSManagedObject) {
        skipConflictIds = []
        decisions = Self.decideAll(contents, skipConflictIds: []) { object in
            var current = object
            while true {
                if current === root { return true }
                guard let ownerKey = RecycleBinService.ownerKey(of: current),
                      let owner = contents.object(ownerKey) else { return false }
                current = owner
            }
        }
    }

    private static func decideAll(_ contents: RecycleBinBatchContents, skipConflictIds: Set<UUID>,
                                  isRequested: (NSManagedObject) -> Bool) -> [RecycleBinTrashKey: Bool] {
        var memo: [RecycleBinTrashKey: Bool] = [:]
        func decide(_ object: NSManagedObject) -> Bool {
            guard let key = RecycleBinBatchContents.key(of: object) else { return false }
            if let cached = memo[key] { return cached }
            var decision = isRequested(object) && !skipConflictIds.contains(key.id)
            if decision, let ownerKey = RecycleBinService.ownerKey(of: object), let owner = contents.object(ownerKey) {
                decision = decide(owner)
            }
            memo[key] = decision
            return decision
        }
        for object in contents.allObjects {
            _ = decide(object)
        }
        return memo
    }

    func willRestore(_ object: NSManagedObject) -> Bool {
        guard let key = RecycleBinBatchContents.key(of: object) else { return false }
        return decisions[key] ?? false
    }

    /// 是否「因自身疑似重复」被跳过：在跳过名单里，且它到根的链路上没有别的对象也在名单里。
    /// 恢复结果里「因疑似重复被跳过」的条数只数这些——随行数据跟着被跳过的根留在回收站，不重复计数。
    func isSkippedForOwnConflict(_ object: NSManagedObject, in contents: RecycleBinBatchContents) -> Bool {
        guard let key = RecycleBinBatchContents.key(of: object), skipConflictIds.contains(key.id) else { return false }
        var current = object
        while let ownerKey = RecycleBinService.ownerKey(of: current), let owner = contents.object(ownerKey) {
            if let ownerID = owner.value(forKey: "id") as? UUID, skipConflictIds.contains(ownerID) { return false }
            current = owner
        }
        return true
    }
}

/// 批次恢复的落地结果（纯数据）。通知重排、界面广播等副作用由调用方按 id 施加
nonisolated struct RecycleBinBatchRestoreResult {
    var restored = 0
    /// 因自身疑似重复被跳过的对象数
    var skippedConflicts = 0
    var linkedRestored = 0
    /// 恢复的任务：需重排提醒
    var restoredTaskIDs: [UUID] = []
    /// 恢复的纪念日：需重排提醒与里程碑通知
    var restoredAnniversaryIDs: [UUID] = []
}

// MARK: - 恢复核心（只认 context）

extension RecycleBinService {

    /// 随行对象在批次内的根（按实体类型）；nil = 自己就是根。
    /// 返回的根未必在本批次里，调用方用 RecycleBinBatchContents.object(_:) 确认。
    nonisolated static func ownerKey(of object: NSManagedObject) -> RecycleBinTrashKey? {
        switch object {
        case let record as HabitRecord:
            return RecycleBinTrashKey(entityName: "Habit", id: record.habitId)
        case let log as GoalMetricLog:
            return RecycleBinTrashKey(entityName: "Goal", id: log.goalId)
        case let task as TodoTask:
            // 目标 / 纪念日删除时带走的任务。清单本身不做冲突判定，清单内的任务仍各自独立
            if let goal = task.goal { return RecycleBinTrashKey(entityName: "Goal", id: goal.id) }
            if let sourceID = task.sourceAnniversaryId {
                return RecycleBinTrashKey(entityName: "Anniversary", id: sourceID)
            }
            return nil
        case let habit as Habit:
            return habit.goal.map { RecycleBinTrashKey(entityName: "Goal", id: $0.id) }
        default:
            return nil
        }
    }

    /// 按判定把对象恢复出回收站（清统一标记 + 重置旧版标记），并联动恢复批次外仍处于软删的父对象。
    /// 只改内存不保存，由调用方 save。
    @discardableResult
    nonisolated static func restore(_ contents: RecycleBinBatchContents,
                                    by decision: RecycleBinRestoreDecision,
                                    in context: NSManagedObjectContext) -> RecycleBinBatchRestoreResult {
        var result = RecycleBinBatchRestoreResult()
        var restoredObjects: [NSManagedObject] = []
        for object in contents.allObjects {
            if decision.willRestore(object) {
                (object as? SoftDeletable)?.clearDeletedMark()
                resetLegacyDeletedFlag(of: object)
                restoredObjects.append(object)
                if let key = RecycleBinBatchContents.key(of: object) {
                    if key.entityName == "TodoTask" { result.restoredTaskIDs.append(key.id) }
                    if key.entityName == "Anniversary" { result.restoredAnniversaryIDs.append(key.id) }
                }
            } else if decision.isSkippedForOwnConflict(object, in: contents) {
                result.skippedConflicts += 1
            }
        }
        // 两遍走：选中的对象先全部恢复，再看批次外仍处于软删的父对象——联动计数不依赖实体遍历顺序
        for object in restoredObjects {
            result.linkedRestored += restoreLinkedParents(of: object, in: context)
        }
        result.restored = restoredObjects.count
        return result
    }

    /// 旧版软删标记随统一标记一起清除：只清 deletedAt 的话，任务 / 想法 / 纪念日会被仍为真的
    /// deletedFlag / isSoftDeleted 继续判成「已删除」（任务列表与 AI 上下文、想法引用选择器、
    /// 纪念日详情页读的都是旧字段），表现为「恢复回来了却到处看不见、也删不了第二次」
    nonisolated static func resetLegacyDeletedFlag(of object: NSManagedObject) {
        switch object {
        case let task as TodoTask: task.deletedFlag = false
        case let tag as TodoTag: tag.deletedFlag = false
        case let anniversary as Anniversary: anniversary.isSoftDeleted = false
        case let thought as Thought: thought.isSoftDeleted = false
        default: break
        }
    }

    /// 恢复子对象时，若其同模块父对象仍处于软删状态则一并恢复（返回联动恢复数量）
    nonisolated static func restoreLinkedParents(of object: NSManagedObject, in context: NSManagedObjectContext) -> Int {
        var restored = 0

        func restoreIfDeleted(_ parent: NSManagedObject?) {
            guard let parent,
                  let softDeletable = parent as? SoftDeletable,
                  softDeletable.deletedAt != nil else { return }
            softDeletable.clearDeletedMark()
            restored += 1
        }

        switch object {
        case let transaction as Transaction:
            restoreIfDeleted(transaction.account)
            restoreIfDeleted(transaction.category)
        case let record as HabitRecord:
            // 优先走关系；导入与旧记录可能只有 habitId 没建关系
            restoreIfDeleted(record.habit ?? objectNamed("Habit", id: record.habitId, in: context))
        case let task as TodoTask:
            // 清单为容器（同模块），联动恢复；sourceThought 跨模块不联动（查询层已过滤兜底）
            restoreIfDeleted(task.list)
        case let category as Category:
            // 二级分类恢复时父一级必须一起活：留「活子+死父」孤儿会让二级分类
            // 在统计分析聚合中冒充一级，混入饼图第一层。分类父引用是 parentId
            // (UUID) 字段而非托管关系，需按 id 查父行。
            restoreIfDeleted(parentCategory(of: category, in: context))
        case let log as GoalMetricLog:
            // 进度记录与目标是 goalId 逻辑外键，按 id 查父行
            restoreIfDeleted(objectNamed("Goal", id: log.goalId, in: context))
        default:
            break
        }
        return restored
    }

    private nonisolated static func objectNamed(_ entityName: String, id: UUID,
                                                in context: NSManagedObjectContext) -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    private nonisolated static func parentCategory(of category: Category, in context: NSManagedObjectContext) -> NSManagedObject? {
        guard let parentId = category.parentId else { return nil }
        return objectNamed("Category", id: parentId, in: context)
    }

    // MARK: 冲突预检

    /// 恢复预览：统计无冲突条数 + 列出与现有数据疑似重复的条目
    func restorePreview(batchId: UUID, moduleFilter: RecycleBinModule? = nil) async throws -> RestorePreviewReport {
        guard let batch = findBatch(id: batchId) else { throw RecycleBinError.batchNotFound }
        let context = CoreDataStack.shared.viewContext
        let contents = try RecycleBinBatchContents(
            batchId: batchId, entityNames: Self.restorableEntityNames(modules: batch.modules), in: context)
        return try Self.makePreview(
            contents, requestedEntityNames: moduleFilter.map { Set($0.entityNames) }, in: context)
    }

    static func makePreview(_ contents: RecycleBinBatchContents, requestedEntityNames: Set<String>?,
                            in context: NSManagedObjectContext) throws -> RestorePreviewReport {
        // 随行数据不单独查重：只有会被恢复的对象（根）参与撞车检测
        let requested = RecycleBinRestoreDecision(contents, requestedEntityNames: requestedEntityNames)
        var detector = RestoreConflictDetector(context: context)
        var conflictIDs = Set<UUID>()
        var report = RestorePreviewReport()
        for object in contents.allObjects where requested.willRestore(object) {
            if let conflict = try detector.conflictItem(for: object) {
                conflictIDs.insert(conflict.id)
                report.conflicts.append(conflict)
            }
        }
        let final = RecycleBinRestoreDecision(
            contents, requestedEntityNames: requestedEntityNames, skipConflictIds: conflictIDs)
        report.restorableCount = contents.allObjects.filter { final.willRestore($0) }.count
        return report
    }

    // MARK: 恢复执行

    /// 恢复批次（整批或按模块）。跳过冲突 id（预览页用户默认跳过、可改判强制恢复）。
    @discardableResult
    func restoreBatch(batchId: UUID,
                      skipConflictIds: Set<UUID> = [],
                      moduleFilter: RecycleBinModule? = nil) async throws -> RestoreOutcomeReport {
        guard let batch = findBatch(id: batchId) else { throw RecycleBinError.batchNotFound }
        let modules = moduleFilter.map { [$0] } ?? batch.modules
        let requestedEntityNames = moduleFilter.map { Set($0.entityNames) }
        let auxEntityNames = modules.flatMap(\.auxiliaryEntityNames)

        let result = try await CoreDataStack.shared.performBackgroundTask { context in
            let contents = try RecycleBinBatchContents(
                batchId: batchId, entityNames: Self.restorableEntityNames(modules: batch.modules), in: context)
            let outcome = Self.restore(
                contents,
                by: RecycleBinRestoreDecision(contents, requestedEntityNames: requestedEntityNames,
                                              skipConflictIds: skipConflictIds),
                in: context)
            // 辅助实体跟随模块恢复（「今天减负」§8.5）：同批软删的计划版本一并还原，
            // 不计入用户可见恢复数量；部分任务被跳过时计划仍整体还原，读取端按任务可见性自然过滤。
            for auxEntityName in auxEntityNames {
                for object in try Self.fetchBatchObjects(entityName: auxEntityName, batchId: batchId, in: context) {
                    (object as? SoftDeletable)?.clearDeletedMark()
                }
            }
            try context.save()
            return outcome
        }

        // 记忆模块：敏感库同批恢复
        if modules.contains(.memory) {
            try await restoreSensitiveMemory(batchId: batchId)
        }

        // 恢复后的提醒：任务逐个重排；纪念日按当前配置重排提醒与里程碑
        await rescheduleTaskNotifications(taskIDs: result.restoredTaskIDs)
        rescheduleAnniversaryNotifications(ids: result.restoredAnniversaryIDs)
        Self.reloadModuleRepositories(for: Set(modules))

        Self.broadcastDataChange(for: Set(modules))
        await reloadBatches()
        return RestoreOutcomeReport(restored: result.restored,
                                    skippedConflicts: result.skippedConflicts,
                                    linkedRestored: result.linkedRestored)
    }

    /// 单条恢复：以该对象为根的一组一起回来（如习惯 + 全部打卡记录），含批次外仍软删的父对象
    @discardableResult
    func restoreSingleObject(id: UUID, entityName: String, module: RecycleBinModule) async throws -> RestoreOutcomeReport {
        let result = try await CoreDataStack.shared.performBackgroundTask { context in
            let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
            request.predicate = NSPredicate(format: "id == %@ AND deletedAt != nil", id as CVarArg)
            request.fetchLimit = 1
            guard let target = try context.fetch(request).first else {
                return RecycleBinBatchRestoreResult()
            }
            guard let batchId = (target as? SoftDeletable)?.deletedBatchId else {
                // 旧版单条软删没有批次：只恢复它自己（含联动父对象）
                (target as? SoftDeletable)?.clearDeletedMark()
                Self.resetLegacyDeletedFlag(of: target)
                var result = RecycleBinBatchRestoreResult()
                result.restored = 1
                result.linkedRestored = Self.restoreLinkedParents(of: target, in: context)
                if entityName == "TodoTask" { result.restoredTaskIDs = [id] }
                if entityName == "Anniversary" { result.restoredAnniversaryIDs = [id] }
                try context.save()
                return result
            }
            let batchRequest = NSFetchRequest<RecycleBinBatch>(entityName: "RecycleBinBatch")
            batchRequest.predicate = NSPredicate(format: "id == %@", batchId as CVarArg)
            batchRequest.fetchLimit = 1
            let entityNames = (try context.fetch(batchRequest).first?.moduleList ?? [])
                .compactMap { RecycleBinModule(rawValue: $0) }
                .flatMap { RecycleBinModule.entityNamesForRestore(module: $0) }
            let contents = try RecycleBinBatchContents(batchId: batchId, entityNames: entityNames, in: context)
            let outcome = Self.restore(contents, by: RecycleBinRestoreDecision(contents, root: target), in: context)
            try context.save()
            return outcome
        }

        await rescheduleTaskNotifications(taskIDs: result.restoredTaskIDs)
        rescheduleAnniversaryNotifications(ids: result.restoredAnniversaryIDs)
        Self.reloadModuleRepositories(for: [module])
        Self.broadcastDataChange(for: [module])
        await reloadBatches()
        return RestoreOutcomeReport(restored: result.restored,
                                    skippedConflicts: result.skippedConflicts,
                                    linkedRestored: result.linkedRestored)
    }

    // MARK: 内部工具

    /// 恢复等于从回收站往各模块写回数据：各仓库的内存列表同步重载，
    /// 直接读这些列表的入口（AI 上下文、今天页快照）不必等下一次进页才看到恢复回来的数据
    private static func reloadModuleRepositories(for modules: Set<RecycleBinModule>) {
        if modules.contains(.habit) { HabitRepository.shared.loadActiveHabits() }
        if modules.contains(.goal) { GoalRepository.shared.loadGoals() }
        if modules.contains(.anniversary) { AnniversaryRepository.shared.loadActiveAnniversaries() }
        if modules.contains(.task) {
            TodoRepository.shared.loadActiveTasks()
            TodoRepository.shared.loadTrashedTasks()
        }
    }

    private func findBatch(id: UUID) -> RecycleBinBatchInfo? {
        batches.first { $0.id == id }
    }

    /// 批次各模块的恢复实体清单（模块顺序 × 实体顺序，父对象在前）
    private static func restorableEntityNames(modules: [RecycleBinModule]) -> [String] {
        modules.flatMap { RecycleBinModule.entityNamesForRestore(module: $0) }
    }

    nonisolated static func fetchBatchObjects(entityName: String, batchId: UUID, in context: NSManagedObjectContext) throws -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = NSPredicate(format: "deletedBatchId == %@", batchId as CVarArg)
        return try context.fetch(request)
    }

    /// 恢复后重排任务提醒（主线程 fetch 恢复的任务，逐个调度）
    private func rescheduleTaskNotifications(taskIDs: [UUID]) async {
        guard !taskIDs.isEmpty else { return }
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<TodoTask>(entityName: "TodoTask")
        request.predicate = NSPredicate(format: "id IN %@ AND deletedAt == nil", taskIDs)
        let tasks = (try? context.fetch(request)) ?? []
        for task in tasks where !task.completed {
            TodoNotificationService.shared.scheduleReminders(for: task)
        }
    }

    /// 恢复后重排纪念日提醒与里程碑通知（删除时已取消；恢复的纪念日按当前配置重新排上）
    private func rescheduleAnniversaryNotifications(ids: [UUID]) {
        let repository = AnniversaryRepository.shared
        for id in ids {
            if let item = repository.anniversary(by: id) {
                repository.rescheduleNotifications(for: item)
            }
        }
    }

    /// 敏感记忆库同批恢复
    private func restoreSensitiveMemory(batchId: UUID) async throws {
        guard let context = await Self.sensitiveMemoryContext() else { return }
        try await context.perform {
            for entityName in RecycleBinModule.memory.entityNames {
                let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
                request.predicate = NSPredicate(format: "deletedBatchId == %@", batchId as CVarArg)
                for object in try context.fetch(request) {
                    (object as? SoftDeletable)?.clearDeletedMark()
                }
            }
            try context.save()
        }
    }
}

// MARK: - 与现有数据的撞车检测

/// 现有（未删除）数据的指纹集合按需加载：批次里没有该实体就不查库
private struct RestoreConflictDetector {
    private let context: NSManagedObjectContext
    private var transactionFingerprints: Set<String>?
    private var taskKeys: Set<String>?
    private var habitKeys: Set<String>?
    private var thoughtContents: Set<String>?

    init(context: NSManagedObjectContext) {
        self.context = context
    }

    mutating func conflictItem(for object: NSManagedObject) throws -> RestoreConflictItem? {
        guard let key = RecycleBinBatchContents.key(of: object),
              let module = RecycleBinModule.module(forEntityName: key.entityName) else { return nil }
        switch object {
        case let transaction as Transaction:
            guard let fingerprint = DataImportService.makeFingerprint(from: transaction) else { return nil }
            if try !existingTransactionFingerprints().contains(fingerprint) { return nil }
            return RestoreConflictItem(
                id: key.id, module: module,
                title: transaction.note ?? transaction.type,
                detail: Self.transactionSummary(transaction),
                existingDetail: String(localized: "已存在同日同额同分类的交易")
            )
        case let task as TodoTask:
            guard try existingTaskKeys().contains(Self.taskKey(title: task.title, dueDate: task.dueDate)) else { return nil }
            return RestoreConflictItem(
                id: key.id, module: module,
                title: task.title,
                detail: Self.taskSummary(task),
                existingDetail: String(localized: "已存在同名同截止日的任务")
            )
        case let habit as Habit:
            guard try existingHabitKeys().contains("\(habit.name.trimmed)|\(habit.type)") else { return nil }
            let typeText = habit.type == 0 ? String(localized: "打卡型") : String(localized: "数值型")
            return RestoreConflictItem(
                id: key.id, module: module,
                title: habit.name,
                detail: String(localized: "习惯 · \(typeText)"),
                existingDetail: String(localized: "已存在同名习惯")
            )
        case let thought as Thought:
            let content = thought.content.trimmed
            guard try existingThoughtContents().contains(content) else { return nil }
            return RestoreConflictItem(
                id: key.id, module: module,
                title: String(content.prefix(24)),
                detail: String(localized: "想法 · \(thought.createdAt.formatted(.dateTime.month().day()))"),
                existingDetail: String(localized: "已存在相同内容的想法")
            )
        default:
            return nil
        }
    }

    private mutating func existingTransactionFingerprints() throws -> Set<String> {
        if let cached = transactionFingerprints { return cached }
        let request = NSFetchRequest<Transaction>(entityName: "Transaction")
        request.predicate = NSPredicate(format: "deletedAt == nil")
        let fingerprints = Set(try context.fetch(request).compactMap { DataImportService.makeFingerprint(from: $0) })
        transactionFingerprints = fingerprints
        return fingerprints
    }

    private mutating func existingTaskKeys() throws -> Set<String> {
        if let cached = taskKeys { return cached }
        let request = NSFetchRequest<TodoTask>(entityName: "TodoTask")
        request.predicate = NSPredicate(format: "deletedAt == nil")
        let keys = Set(try context.fetch(request).map { Self.taskKey(title: $0.title, dueDate: $0.dueDate) })
        taskKeys = keys
        return keys
    }

    private mutating func existingHabitKeys() throws -> Set<String> {
        if let cached = habitKeys { return cached }
        let request = NSFetchRequest<Habit>(entityName: "Habit")
        request.predicate = NSPredicate(format: "deletedAt == nil")
        let keys = Set(try context.fetch(request).map { "\($0.name.trimmed)|\($0.type)" })
        habitKeys = keys
        return keys
    }

    private mutating func existingThoughtContents() throws -> Set<String> {
        if let cached = thoughtContents { return cached }
        let request = NSFetchRequest<Thought>(entityName: "Thought")
        request.predicate = NSPredicate(format: "deletedAt == nil")
        let contents = Set(try context.fetch(request).map { $0.content.trimmed })
        thoughtContents = contents
        return contents
    }

    private static func taskKey(title: String, dueDate: Date?) -> String {
        let dayStamp: String
        if let dueDate {
            dayStamp = dueDate.formatted(.dateTime.year().month().day())
        } else {
            dayStamp = "-"
        }
        return "\(title.trimmed)|\(dayStamp)"
    }

    private static func transactionSummary(_ transaction: Transaction) -> String {
        let amount = transaction.amount as Decimal
        let day = transaction.date.formatted(.dateTime.month().day())
        let categoryName = transaction.category?.name ?? String(localized: "未分类")
        let typeText = transaction.type == "income" ? String(localized: "收入") : String(localized: "支出")
        return String(localized: "\(typeText) ¥\(String(describing: amount)) · \(day) · \(categoryName)")
    }

    private static func taskSummary(_ task: TodoTask) -> String {
        if let dueDate = task.dueDate {
            return String(localized: "截止 \(dueDate.formatted(.dateTime.month().day()))")
        }
        return String(localized: "无截止日")
    }
}

// MARK: - 恢复结果提示

/// 恢复完成后的提示：把「恢复了多少、多少条因为什么被跳过、被跳过的会怎样」说清楚。
/// 跳过规则本身不变（与现有数据疑似重复的默认跳过，预览页可勾选强制恢复），这里只负责如实表达——
/// 此前全部跳过时也提示「已恢复 0 条，跳过 N 条重复」，用户看不出为什么、也不知道数据还在。
enum RecycleBinRestoreNotice {

    /// 被跳过的原因。只有一种时用冲突明细里的原话（如「已存在同名习惯」）；
    /// 多种原因混合、或拿不到明细时退回通用说法。
    static func skippedReason(conflicts: [RestoreConflictItem], skipIds: Set<UUID>) -> String {
        let reasons = Set(conflicts.filter { skipIds.contains($0.id) }.map(\.existingDetail))
        if reasons.count == 1, let only = reasons.first { return only }
        return String(localized: "与现有数据重复")
    }

    /// - Parameters:
    ///   - skippedConflicts: 因疑似重复被跳过的条数（来自恢复结果）
    ///   - conflicts / skipIds: 预检查出的冲突明细与本次实际跳过的名单，用来给出原因
    static func message(restored: Int, linkedRestored: Int, skippedConflicts: Int,
                        conflicts: [RestoreConflictItem], skipIds: Set<UUID>) -> String {
        var message: String
        if skippedConflicts > 0 {
            let reason = skippedReason(conflicts: conflicts, skipIds: skipIds)
            if restored > 0 {
                message = String(localized: "已恢复 \(restored) 条")
                    + String(localized: "，\(skippedConflicts) 条已跳过：\(reason)（仍留在最近删除，到期后清除）")
            } else {
                message = String(localized: "没有恢复任何，\(skippedConflicts) 条已跳过：\(reason)（仍留在最近删除，到期后清除）")
            }
        } else {
            message = String(localized: "已恢复 \(restored) 条")
        }
        if linkedRestored > 0 {
            message += String(localized: "，连带恢复 \(linkedRestored) 条关联数据")
        }
        return message
    }
}

// MARK: - 模块恢复实体映射

extension RecycleBinModule {

    /// 恢复时逐实体处理的顺序无关紧要（软删=清标记，关系未断）；
    /// 该清单与 entityNames 一致，独立方法便于恢复侧单独调整
    static func entityNamesForRestore(module: RecycleBinModule) -> [String] {
        module.entityNames
    }

    /// 实体所属的模块（辅助实体视同其所属模块）；不属于任何模块时为 nil
    static func module(forEntityName entityName: String) -> RecycleBinModule? {
        allCases.first {
            $0.entityNames.contains(entityName) || $0.auxiliaryEntityNames.contains(entityName)
        }
    }
}

// MARK: - String 便捷

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
