//
//  FinanceRepository+FinanceFacts.swift
//  Holo
//
//  财务事实快照的唯一读取入口（2026-12-27 财务可信度专项）。
//  - 一次读取、同一稳定版本：原单、退款、分类、账户、项目全部在同一同步段内取齐；
//  - 任何一步读取失败都向上抛错（FinanceFactReadError），绝不默认「没有退款」；
//  - 退款与原单一样遵守 asOf 截断：截至查询时刻尚未发生的退款不提前扣；
//  - 退款按原单 ID 归集，不要求退款自身命中查询关键词；
//  - 只读查询窗口：退款按「窗口内的原单」走索引取，孤儿退款只看「窗口内到账」的，
//    账本再大也不扫描全账本（全量读取只保留给统计页等既有调用方）。
//
//  读取实现放在 FinanceFactReader：只依赖传入的上下文，既能在主线程上下文上执行，
//  也能在账本的后台上下文上执行（聊天查账走后台，不占主线程）。
//

import CoreData
import Foundation

nonisolated enum FinanceFactReader {
    /// 单条 IN 查询的 ID 上限：远低于 SQLite 参数上限，也避免一次拼出过长的语句
    static let queryChunkSize = 400

    static func chunks<T>(_ items: [T]) -> [[T]] {
        guard !items.isEmpty else { return [] }
        return stride(from: 0, to: items.count, by: queryChunkSize).map { Array(items[$0 ..< Swift.min($0 + queryChunkSize, items.count)]) }
    }

    // MARK: - 退款（全账本）

    /// 账本里截至 asOf 已发生的全部有效退款，按原单 ID 归集（同 ID 多副本只取一条）。
    /// 这是全账本读取，只给统计页等本来就要看全账的调用方；按窗口查询走 makeSnapshot。
    static func refundsByOriginal(context: NSManagedObjectContext, asOf snapshotDate: Date) throws -> [UUID: [Transaction]] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "refundOfTransactionId != nil"),
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: snapshotDate),
            FinanceTransactionOccurrencePolicy.reconciliationExclusionPredicate(),
            NSPredicate(format: "deletedAt == nil"),
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        let rows: [Transaction]
        do {
            rows = DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
        } catch {
            throw FinanceFactReadError.refundReadFailed
        }
        var grouped: [UUID: [Transaction]] = [:]
        for refund in rows {
            guard let originalID = refund.refundOfTransactionId else { continue }
            grouped[originalID, default: []].append(refund)
        }
        return grouped
    }

    // MARK: - 分类名称表

    /// 一次读取，供逐行查「分类名 / 父分类名」使用。
    /// 此前每查一笔交易的父分类都要单独访问一次数据库，几万笔就是几万次。
    static func categoryNameMaps(context: NSManagedObjectContext) -> (namesByID: [UUID: String], parentNamesByCategoryID: [UUID: String]) {
        let request = Category.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        let categories = (try? context.fetch(request)) ?? []
        var namesByID: [UUID: String] = [:]
        for category in categories {
            namesByID[category.id] = category.name
        }
        var parentNames: [UUID: String] = [:]
        for category in categories {
            if let parentID = category.parentId, let parentName = namesByID[parentID], !parentName.isEmpty {
                parentNames[category.id] = parentName
            }
        }
        return (namesByID, parentNames)
    }

    // MARK: - 查询窗口内的流水

    /// 窗口内的有效流水（截至 asOf 已发生、非对账调整、未软删、日期落在窗口内），最新在前。
    /// 退款笔与转账腿都在其中（调用方各取所需），与原有读取范围一致。
    static func windowRows(
        context: NSManagedObjectContext,
        from startDate: Date?,
        to endDate: Date,
        asOf snapshotDate: Date
    ) throws -> [Transaction] {
        var predicates = [
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: snapshotDate),
            FinanceTransactionOccurrencePolicy.reconciliationExclusionPredicate(),
            NSPredicate(format: "deletedAt == nil"),
            NSPredicate(format: "date <= %@", min(endDate, snapshotDate) as NSDate),
        ]
        if let startDate {
            predicates.append(NSPredicate(format: "date >= %@", startDate as NSDate))
        }
        return try fetchRows(context: context, predicates: predicates)
    }

    /// 按 ID 取一笔流水（截至 asOf 已发生、未软删）
    static func transactionRow(id: UUID, context: NSManagedObjectContext, asOf snapshotDate: Date) throws -> [Transaction] {
        try fetchRows(context: context, predicates: [
            NSPredicate(format: "id == %@", id as CVarArg),
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: snapshotDate),
            NSPredicate(format: "deletedAt == nil"),
        ])
    }

    /// (after, through] 内有没有流水（含退款）：没有的话，两个时刻之间取到的账本内容完全相同
    static func hasRows(context: NSManagedObjectContext, after: Date, through: Date) throws -> Bool {
        guard through > after else { return false }
        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(format: "date > %@ AND date <= %@", after as NSDate, through as NSDate)
        return try context.count(for: request) > 0
    }

    private static func fetchRows(context: NSManagedObjectContext, predicates: [NSPredicate]) throws -> [Transaction] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.relationshipKeyPathsForPrefetching = ["category", "account"]
        do {
            return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
        } catch {
            throw FinanceFactReadError.transactionReadFailed
        }
    }

    // MARK: - 快照

    /// 用已经取齐的窗口行构建快照：聊天查账的明细与金额核算共用同一次读取，不重复读盘。
    /// 入参行须已满足「截至 asOf 已发生、未软删」；其余口径（窗口、非对账调整）在这里统一收口。
    /// - parentCategoryNames: 调用方已取好的「分类 ID → 父分类名」；不传则在这里取一次
    static func makeSnapshot(
        context: NSManagedObjectContext,
        windowRows: [Transaction],
        from startDate: Date?,
        to endDate: Date,
        asOf snapshotDate: Date,
        projectNameByID: [UUID: String] = [:],
        parentCategoryNames: [UUID: String]? = nil
    ) throws -> FinanceFactSnapshot {
        let cappedEnd = min(endDate, snapshotDate)
        let eligibleRows = windowRows.filter { tx in
            tx.deletedAt == nil
                && tx.date <= cappedEnd
                && (startDate.map { tx.date >= $0 } ?? true)
                && !tx.isReconciliationAdjustment
        }

        // 原单核对：挂在窗口外原单上的退款归原消费期，不属于本窗口；
        // 原单在账本里已不存在的退款是孤儿，必须暴露给上层提示核对。
        let liveOriginalIDs = eligibleRows
            .filter { $0.transactionType == .expense && $0.refundOfTransactionId == nil && $0.transferGroupId == nil }
            .map(\.id)
        let liveOriginalIDSet = Set(liveOriginalIDs)

        // ① 窗口内原单的退款：按原单 ID 分块走索引，退款日期不限（跨月退款仍归原消费期）
        var refundsByOriginal: [UUID: [FinanceFactRefund]] = [:]
        for chunk in chunks(liveOriginalIDs) {
            let request = Transaction.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "refundOfTransactionId IN %@", NSArray(array: chunk)),
                FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: snapshotDate),
                FinanceTransactionOccurrencePolicy.reconciliationExclusionPredicate(),
                NSPredicate(format: "deletedAt == nil"),
            ])
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            let rows: [Transaction]
            do {
                rows = DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
            } catch {
                throw FinanceFactReadError.refundReadFailed
            }
            for refund in rows {
                guard let originalID = refund.refundOfTransactionId else { continue }
                refundsByOriginal[originalID, default: []].append(
                    FinanceFactRefund(id: refund.id, originalID: originalID, amount: refund.amountAsDecimal, date: refund.date)
                )
            }
        }

        // ② 窗口内到账、原单却不在账本里的退款 = 孤儿退款
        let orphanRefunds = try orphanRefundsDatedInWindow(
            context: context, from: startDate, to: cappedEnd, asOf: snapshotDate, liveOriginalIDSet: liveOriginalIDSet
        )

        let parentNames = parentCategoryNames ?? categoryNameMaps(context: context).parentNamesByCategoryID
        var expenses: [FinanceFactExpense] = []
        var incomes: [FinanceFactIncome] = []
        for tx in eligibleRows {
            if tx.isTransfer || tx.isRefund { continue }
            let categoryID = tx.category?.id
            let categoryName = tx.category?.name ?? "其他"
            let account = tx.account
            switch tx.transactionType {
            case .expense:
                expenses.append(FinanceFactExpense(
                    id: tx.id,
                    date: tx.date,
                    amount: tx.amountAsDecimal,
                    categoryID: categoryID,
                    categoryName: categoryName,
                    parentCategoryName: categoryID.flatMap { parentNames[$0] },
                    note: tx.note,
                    remark: tx.remark,
                    accountID: account?.id,
                    accountName: account?.name,
                    projectID: tx.financeProjectId,
                    projectName: tx.financeProjectId.flatMap { projectNameByID[$0] },
                    tags: tx.tags ?? [],
                    refunds: refundsByOriginal[tx.id] ?? []
                ))
            case .income:
                incomes.append(FinanceFactIncome(
                    id: tx.id,
                    date: tx.date,
                    amount: tx.amountAsDecimal,
                    categoryID: categoryID,
                    categoryName: categoryName,
                    note: tx.note,
                    remark: tx.remark,
                    accountID: account?.id,
                    accountName: account?.name
                ))
            }
        }

        return FinanceFactSnapshot(
            expenses: expenses,
            incomes: incomes,
            orphanRefunds: orphanRefunds,
            asOf: snapshotDate
        )
    }

    /// 窗口内到账、原单已不在账本里（被删 / 未同步）的退款。
    /// 只查窗口内到账的退款，再分块核对这几笔的原单是否存在——不扫描全账本的退款。
    static func orphanRefundsDatedInWindow(
        context: NSManagedObjectContext,
        from startDate: Date?,
        to cappedEnd: Date,
        asOf snapshotDate: Date,
        liveOriginalIDSet: Set<UUID>
    ) throws -> [FinanceFactRefund] {
        var predicates = [
            NSPredicate(format: "refundOfTransactionId != nil"),
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: snapshotDate),
            FinanceTransactionOccurrencePolicy.reconciliationExclusionPredicate(),
            NSPredicate(format: "deletedAt == nil"),
            NSPredicate(format: "date <= %@", cappedEnd as NSDate),
        ]
        if let startDate {
            predicates.append(NSPredicate(format: "date >= %@", startDate as NSDate))
        }
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        let windowRefunds: [Transaction]
        do {
            windowRefunds = DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
        } catch {
            throw FinanceFactReadError.refundReadFailed
        }

        var candidateOriginals: Set<UUID> = []
        for refund in windowRefunds {
            guard let originalID = refund.refundOfTransactionId, !liveOriginalIDSet.contains(originalID) else { continue }
            candidateOriginals.insert(originalID)
        }
        guard !candidateOriginals.isEmpty else { return [] }

        var missing = candidateOriginals
        for chunk in chunks(Array(candidateOriginals)) {
            let lookup = Transaction.fetchRequest()
            lookup.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "id IN %@", NSArray(array: chunk)),
                NSPredicate(format: "deletedAt == nil"),
            ])
            lookup.propertiesToFetch = ["id"]
            let found: [Transaction]
            do {
                found = try context.fetch(lookup)
            } catch {
                throw FinanceFactReadError.refundLinkageCheckFailed
            }
            missing.subtract(found.map(\.id))
        }
        guard !missing.isEmpty else { return [] }
        return windowRefunds
            .filter { refund in refund.refundOfTransactionId.map { missing.contains($0) } ?? false }
            .map { refund in
                FinanceFactRefund(
                    id: refund.id, originalID: refund.refundOfTransactionId!, amount: refund.amountAsDecimal, date: refund.date
                )
            }
            .sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
    }

    // MARK: - 账户净流入（与账户余额同口径）

    /// 每个账户截至 asOf 的净流入（收入 − 支出，退款笔按收入侧加回）：已发生、未软删的全部流水，
    /// 一次读取、按账户精确累加。与 `getAccountBalance` 的口径一致；放在账本上下文的队列上执行，不占主线程。
    static func netByAccount(context: NSManagedObjectContext, asOf snapshotDate: Date) throws -> [NSManagedObjectID: Decimal] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: snapshotDate),
            NSPredicate(format: "deletedAt == nil"),
        ])
        request.propertiesToFetch = ["account", "type", "amount"]
        var nets: [NSManagedObjectID: Decimal] = [:]
        for row in try context.fetch(request) {
            guard let account = row.account else { continue }
            let amount = row.amountAsDecimal
            nets[account.objectID, default: 0] += row.transactionType == .income ? amount : -amount
        }
        return nets
    }

    // MARK: - 小票明细与元数据（分块 IN，账本再大也不会超过参数上限）

    static func lineItemsByTransaction(context: NSManagedObjectContext, ids: [UUID]) throws -> [UUID: [TransactionLineItemSnapshot]] {
        var map: [UUID: [TransactionLineItemSnapshot]] = [:]
        for chunk in chunks(ids) {
            let request = TransactionLineItem.fetchRequest()
            request.predicate = NSPredicate(format: "transactionId IN %@", NSArray(array: chunk))
            request.sortDescriptors = [
                NSSortDescriptor(key: "transactionId", ascending: true),
                NSSortDescriptor(key: "sortOrder", ascending: true)
            ]
            for row in try context.fetch(request) {
                let snapshot = TransactionLineItemSnapshot(managedObject: row)
                map[snapshot.transactionId, default: []].append(snapshot)
            }
        }
        return map
    }

    static func receiptMetasByTransaction(context: NSManagedObjectContext, ids: [UUID]) throws -> [UUID: TransactionReceiptMetaSnapshot] {
        var map: [UUID: TransactionReceiptMetaSnapshot] = [:]
        for chunk in chunks(ids) {
            let request = TransactionReceiptMeta.fetchRequest()
            request.predicate = NSPredicate(format: "transactionId IN %@", NSArray(array: chunk))
            request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
            for row in try context.fetch(request) where map[row.transactionId] == nil {
                map[row.transactionId] = TransactionReceiptMetaSnapshot(managedObject: row)
            }
        }
        return map
    }
}

// MARK: - 仓库入口（主线程调用方）

extension FinanceRepository {
    /// 账本里截至 asOf 已发生的全部有效退款，按原单 ID 归集（全账本；统计页等既有调用方使用）。
    /// 读失败抛错，调用方必须显式处理——退款读不到时不能当作零退款继续算合计。
    func refundsByOriginal(asOf snapshotDate: Date = Date()) throws -> [UUID: [Transaction]] {
        try FinanceFactReader.refundsByOriginal(context: context, asOf: snapshotDate)
    }

    /// 分类名称表：一次读取，供逐行查「分类名 / 父分类名」使用
    func financeCategoryNameMaps() -> (namesByID: [UUID: String], parentNamesByCategoryID: [UUID: String]) {
        FinanceFactReader.categoryNameMaps(context: context)
    }

    /// (after, through] 内有没有流水（含退款）
    func hasTransactionsDated(after: Date, through: Date) throws -> Bool {
        try FinanceFactReader.hasRows(context: context, after: after, through: through)
    }

    /// 一次性读取财务事实快照（查询窗口内）。
    func loadFinanceFactSnapshotSync(
        from startDate: Date?,
        to endDate: Date,
        asOf snapshotDate: Date,
        projectNameByID: [UUID: String] = [:]
    ) throws -> FinanceFactSnapshot {
        let rows = try FinanceFactReader.windowRows(context: context, from: startDate, to: endDate, asOf: snapshotDate)
        return try FinanceFactReader.makeSnapshot(
            context: context, windowRows: rows, from: startDate, to: endDate, asOf: snapshotDate, projectNameByID: projectNameByID
        )
    }

    /// 用已经取齐的窗口行构建快照
    func makeFinanceFactSnapshot(
        windowRows: [Transaction],
        from startDate: Date?,
        to endDate: Date,
        asOf snapshotDate: Date,
        projectNameByID: [UUID: String] = [:]
    ) throws -> FinanceFactSnapshot {
        try FinanceFactReader.makeSnapshot(
            context: context, windowRows: windowRows, from: startDate, to: endDate, asOf: snapshotDate, projectNameByID: projectNameByID
        )
    }

    func loadFinanceFactSnapshot(
        from startDate: Date?,
        to endDate: Date,
        asOf snapshotDate: Date,
        projectNameByID: [UUID: String] = [:]
    ) async throws -> FinanceFactSnapshot {
        try loadFinanceFactSnapshotSync(from: startDate, to: endDate, asOf: snapshotDate, projectNameByID: projectNameByID)
    }
}
