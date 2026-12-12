//
//  AnniversaryRing.swift
//  Holo
//
//  纪念日「年轮」：每个周年写下的一句话（+可选一张照片）。
//  一圈 = 一年；cycleIndex 0 = 起点，n = 第 n 个周年（生日即 n 岁）。
//  纯加新表：不碰 Anniversary 实体，anniversaryId 是逻辑外键（不建 relationship）。
//

import Foundation
import CoreData
import os.log

// MARK: - 实体类

@objc(AnniversaryRing)
class AnniversaryRing: NSManagedObject, Identifiable {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<AnniversaryRing> {
        NSFetchRequest<AnniversaryRing>(entityName: "AnniversaryRing")
    }

    @NSManaged var id: UUID
    @NSManaged var anniversaryId: UUID
    @NSManaged var cycleIndex: Int16
    @NSManaged var text: String
    @NSManaged var photoData: Data?
    @NSManaged var createdAt: Date
    @NSManaged var updatedAt: Date
}

// MARK: - 仪式分量档位

/// 当天开场的分量：稀缺才有仪式感，只有首个周年与逢五的整年才隆重
nonisolated enum AnniversaryCeremonyTier: Equatable {
    case standard
    case major

    static func tier(forCycle cycle: Int) -> AnniversaryCeremonyTier {
        cycle == 1 || (cycle > 0 && cycle % 5 == 0) ? .major : .standard
    }
}

// MARK: - 圈序计算

extension Anniversary {

    /// 「现在可写的那一圈」的序号：今天正是周年 → 今天这一圈；否则停在最近一个已过的周年（允许补写）。
    /// 非每年重复、或第一个周年还没到（只有起点）时为 nil。
    func currentCycleIndex(reference: Date = Date()) -> Int? {
        guard repeatYearly else { return nil }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: reference)
        let next = calendar.startOfDay(for: nextOccurrenceDate(reference: reference))
        let occurrence = next == today ? next : calendar.startOfDay(for: previousOccurrenceDate(reference: reference))
        let years = calendar.component(.year, from: occurrence) - calendar.component(.year, from: date)
        return years >= 1 ? years : nil
    }
}

// MARK: - 仓库

/// 年轮读写。主线程 viewContext，与 AnniversaryRepository 同口径。
@MainActor
final class AnniversaryRingStore {

    static let shared = AnniversaryRingStore()

    private let logger = Logger(subsystem: "com.holo.app", category: "AnniversaryRingStore")
    private let contextOverride: NSManagedObjectContext?

    private var context: NSManagedObjectContext {
        contextOverride ?? CoreDataStack.shared.viewContext
    }

    private init() { contextOverride = nil }

    /// 模块内测试入口
    init(context: NSManagedObjectContext) { contextOverride = context }

    /// 某纪念日的全部年轮，按圈序升序。同圈多条（多端并发创建）只留 updatedAt 最新的一条。
    func rings(for anniversaryId: UUID) -> [AnniversaryRing] {
        let request = AnniversaryRing.fetchRequest()
        request.predicate = NSPredicate(format: "anniversaryId == %@", anniversaryId as CVarArg)
        request.sortDescriptors = [NSSortDescriptor(key: "cycleIndex", ascending: true)]
        let all: [AnniversaryRing]
        do {
            all = try context.fetch(request)
        } catch {
            logger.error("读取年轮失败：\(error.localizedDescription)")
            return []
        }
        var latest: [Int16: AnniversaryRing] = [:]
        for ring in all {
            if let kept = latest[ring.cycleIndex], kept.updatedAt >= ring.updatedAt { continue }
            latest[ring.cycleIndex] = ring
        }
        return latest.values.sorted { $0.cycleIndex < $1.cycleIndex }
    }

    func ring(for anniversaryId: UUID, cycleIndex: Int) -> AnniversaryRing? {
        rings(for: anniversaryId).first { Int($0.cycleIndex) == cycleIndex }
    }

    /// 严格早于 cycle 的最近 limit 圈，近的在前（去年在前、前年在后）
    func previousRings(for anniversaryId: UUID, before cycle: Int, limit: Int) -> [AnniversaryRing] {
        Array(rings(for: anniversaryId)
            .filter { Int($0.cycleIndex) < cycle }
            .sorted { $0.cycleIndex > $1.cycleIndex }
            .prefix(limit))
    }

    /// 写入（幂等）：同 (纪念日, 圈序) 只有一条。文字与照片都为空 = 撤回这一圈。
    @discardableResult
    func upsertRing(anniversaryId: UUID, cycleIndex: Int16, text: String, photoData: Data?) throws -> AnniversaryRing? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = rings(for: anniversaryId).first { $0.cycleIndex == cycleIndex }

        if trimmed.isEmpty && photoData == nil {
            if let existing { context.delete(existing) }
            try saveAndNotify()
            return nil
        }

        let now = Date()
        let ring = existing ?? AnniversaryRing(context: context)
        if existing == nil {
            ring.id = UUID()
            ring.anniversaryId = anniversaryId
            ring.cycleIndex = cycleIndex
            ring.createdAt = now
        }
        ring.text = trimmed
        ring.photoData = photoData
        ring.updatedAt = now
        try saveAndNotify()
        return ring
    }

    func deleteRings(for anniversaryId: UUID) throws {
        let request = AnniversaryRing.fetchRequest()
        request.predicate = NSPredicate(format: "anniversaryId == %@", anniversaryId as CVarArg)
        for ring in try context.fetch(request) { context.delete(ring) }
        try saveAndNotify()
    }

    private func saveAndNotify() throws {
        if context.hasChanges { try context.save() }
        NotificationCenter.default.post(name: .anniversaryDataDidChange, object: nil)
    }
}
