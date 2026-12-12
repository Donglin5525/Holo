//
//  FocusSession+CoreDataClass.swift
//  Holo
//
//  一次专注（完成或放下）的持久化记录。统计层只读 FocusSessionSnapshot，不直接碰本类。
//

import Foundation
import CoreData

@objc(FocusSession)
final class FocusSession: NSManagedObject, Identifiable {

    @nonobjc public class func fetchRequest() -> NSFetchRequest<FocusSession> {
        NSFetchRequest<FocusSession>(entityName: "FocusSession")
    }

    @NSManaged var id: UUID
    @NSManaged var startedAt: Date
    @NSManaged var endedAt: Date?
    @NSManaged var plannedSeconds: Int32
    @NSManaged var spentSeconds: Int32
    @NSManaged var completed: Bool
    @NSManaged var boundKindRaw: String
    @NSManaged var boundID: UUID?
    @NSManaged var boundTitle: String?
    @NSManaged var themeRaw: String
    @NSManaged var createdAt: Date
    @NSManaged var updatedAt: Date
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?

    // MARK: - 类型化访问

    var theme: FocusTheme { FocusTheme.resolve(themeRaw) }

    var binding: FocusBinding {
        FocusBinding(
            kind: FocusBindingKind(rawValue: boundKindRaw) ?? .none,
            id: boundID,
            title: boundTitle
        )
    }

    var snapshot: FocusSessionSnapshot {
        FocusSessionSnapshot(
            id: id,
            startedAt: startedAt,
            plannedSeconds: Int(plannedSeconds),
            spentSeconds: Int(spentSeconds),
            completed: completed,
            binding: binding,
            theme: theme
        )
    }
}
