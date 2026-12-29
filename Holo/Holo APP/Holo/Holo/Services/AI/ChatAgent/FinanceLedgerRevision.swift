//
//  FinanceLedgerRevision.swift
//  Holo
//
//  账本版本号（2026-12-27 财务可信度专项）。
//  任何财务数据的保存、iCloud 同步到达、显式的账本变更通知，都会让版本号 +1。
//  聊天查账的结果缓存靠它判断「上一次读到的账本还能不能复用」——
//  账本新增、修改、删除、退款、恢复、同步之后，旧结果一律作废，不会拿旧账本回答新问题。
//

import CoreData
import Foundation

nonisolated final class FinanceLedgerRevisionTracker: @unchecked Sendable {
    static let shared = FinanceLedgerRevisionTracker()

    /// 会改变财务查询结果的实体：流水（含退款、转账腿）、分类、账户、预算、项目、小票明细、回收站批次
    static let financeEntityNames: Set<String> = [
        "Transaction", "Category", "Account", "Budget", "SpendingProject", "FinanceProject",
        "TransactionLineItem", "TransactionReceiptMeta", "RecycleBinBatch", "TransactionAttachment",
        "CategoryMappingRecordEntity", "CategoryInductionRuleEntity",
    ]

    private let lock = NSLock()
    private var counter: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    init(notificationCenter: NotificationCenter = .default) {
        // 显式广播：仓库改动账本后会发（新增 / 修改 / 删除 / 退款 / 恢复）
        observers.append(notificationCenter.addObserver(forName: .financeDataDidChange, object: nil, queue: nil) { [weak self] _ in
            self?.bump()
        })
        // 任何上下文的保存：主线程的编辑、后台的导入与修复
        observers.append(notificationCenter.addObserver(forName: .NSManagedObjectContextDidSave, object: nil, queue: nil) { [weak self] note in
            if Self.touchesFinance(note) { self?.bump() }
        })
        // iCloud 同步到达：后台上下文合并进主上下文时只发「对象变化」通知，不发「已保存」
        observers.append(notificationCenter.addObserver(forName: .NSManagedObjectContextObjectsDidChange, object: nil, queue: nil) { [weak self] note in
            if Self.touchesFinance(note) { self?.bump() }
        })
        // 其他进程 / 扩展写入了同一个账本库
        observers.append(notificationCenter.addObserver(forName: .NSPersistentStoreRemoteChange, object: nil, queue: nil) { [weak self] _ in
            self?.bump()
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    var current: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return counter
    }

    private func bump() {
        lock.lock(); counter &+= 1; lock.unlock()
    }

    /// 只看新增 / 修改 / 删除：自己读账时 Core Data 发出的「对象被刷新」不算账本变化
    private static func touchesFinance(_ note: Notification) -> Bool {
        for key in [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey] {
            guard let objects = note.userInfo?[key] as? Set<NSManagedObject> else { continue }
            for object in objects where financeEntityNames.contains(object.entity.name ?? "") {
                return true
            }
        }
        return false
    }
}
