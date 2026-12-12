//
//  FocusSessionRepository.swift
//  Holo
//
//  专注会话仓库：写入完成/放下记录、按区间或按关联对象读取值类型快照。
//  所有 Core Data 操作在主线程 viewContext 执行；init 零 I/O。
//

import Foundation
import CoreData

nonisolated extension Notification.Name {
    /// 专注数据变更（新增/删除）
    static let focusDataDidChange = Notification.Name("focusDataDidChange")
}

@MainActor
final class FocusSessionRepository {

    static let shared = FocusSessionRepository()

    /// 测试可注入独立上下文；生产单例始终使用 CoreDataStack 主上下文
    private let contextOverride: NSManagedObjectContext?

    var context: NSManagedObjectContext {
        contextOverride ?? CoreDataStack.shared.viewContext
    }

    private init() { contextOverride = nil }

    init(context: NSManagedObjectContext) { contextOverride = context }

    // MARK: - 写入

    /// 保存一次专注。同一 id 重复保存按更新处理（幂等：App 被杀后恢复时可能重放结算）。
    @discardableResult
    func save(_ snapshot: FocusSessionSnapshot, endedAt: Date = Date()) throws -> FocusSession {
        let request = FocusSession.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", snapshot.id as CVarArg)
        request.fetchLimit = 1
        let existing = try context.fetch(request).first
        guard let record = existing
            ?? (NSEntityDescription.insertNewObject(forEntityName: "FocusSession", into: context) as? FocusSession)
        else { throw FocusRepositoryError.entityMissing }
        if existing == nil {
            record.id = snapshot.id
            record.createdAt = Date()
        }
        record.startedAt = snapshot.startedAt
        record.endedAt = endedAt
        record.plannedSeconds = Int32(clamping: snapshot.plannedSeconds)
        record.spentSeconds = Int32(clamping: snapshot.spentSeconds)
        record.completed = snapshot.completed
        record.boundKindRaw = snapshot.binding.kind.rawValue
        record.boundID = snapshot.binding.id
        record.boundTitle = snapshot.binding.title
        record.themeRaw = snapshot.theme.rawValue
        record.updatedAt = Date()
        try context.save()
        NotificationCenter.default.post(name: .focusDataDidChange, object: nil)
        return record
    }

    /// 软删除一次专注（沿用回收站语义：只标记 deletedAt）
    func delete(id: UUID) throws {
        let request = FocusSession.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", id as CVarArg)
        guard let record = try context.fetch(request).first else { return }
        record.deletedAt = Date()
        record.deletedBatchId = UUID()
        record.updatedAt = Date()
        try context.save()
        NotificationCenter.default.post(name: .focusDataDidChange, object: nil)
    }

    // MARK: - 读取

    /// 全部有效会话快照（按开始时间升序）。一年量级几百条，直接全量取，统计在内存算。
    func allSnapshots() throws -> [FocusSessionSnapshot] {
        let request = FocusSession.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true)]
        return try context.fetch(request).map(\.snapshot)
    }

    /// 某个习惯/任务的专注记录（按开始时间升序）
    func snapshots(boundTo kind: FocusBindingKind, id: UUID) throws -> [FocusSessionSnapshot] {
        let request = FocusSession.fetchRequest()
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND boundKindRaw == %@ AND boundID == %@",
            kind.rawValue, id as CVarArg
        )
        request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true)]
        return try context.fetch(request).map(\.snapshot)
    }
}

enum FocusRepositoryError: Error {
    /// 模型里找不到 FocusSession 实体（模型装配遗漏）
    case entityMissing
}
