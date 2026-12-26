//
//  TransactionLineItemRepository.swift
//  Holo
//
//  购物小账明细仓库（一期 M2，2026-12-20）
//  - 纯值 Sendable 快照进出，CoreData 托管对象不出仓库边界；
//  - 支持测试注入自定义 NSManagedObjectContext；
//  - 一键拆为独立账单：按明细生成独立支出 + 差额兜底，软删原总账，总额严格守恒。
//

import Foundation
import CoreData

@MainActor
final class TransactionLineItemRepository {

    static let shared = TransactionLineItemRepository()

    private let contextProvider: () -> NSManagedObjectContext

    init(context: NSManagedObjectContext? = nil) {
        if let context {
            self.contextProvider = { context }
        } else {
            self.contextProvider = { CoreDataStack.shared.viewContext }
        }
    }

    private var context: NSManagedObjectContext {
        contextProvider()
    }

    // MARK: - 读取

    func fetchMeta(for transactionId: UUID) -> TransactionReceiptMetaSnapshot? {
        let req = TransactionReceiptMeta.fetchRequest()
        req.predicate = NSPredicate(format: "transactionId == %@", transactionId as CVarArg)
        req.fetchLimit = 1
        guard let meta = (try? context.fetch(req))?.first else { return nil }
        return TransactionReceiptMetaSnapshot(managedObject: meta)
    }

    func fetchItems(for transactionId: UUID) -> [TransactionLineItemSnapshot] {
        let req = TransactionLineItem.fetchRequest()
        req.predicate = NSPredicate(format: "transactionId == %@", transactionId as CVarArg)
        req.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]
        let rows = (try? context.fetch(req)) ?? []
        return rows.map(TransactionLineItemSnapshot.init(managedObject:))
    }

    static func fetchItemsByTransaction(
        for transactionIds: [UUID],
        in context: NSManagedObjectContext
    ) -> [UUID: [TransactionLineItemSnapshot]] {
        guard !transactionIds.isEmpty else { return [:] }
        let req = TransactionLineItem.fetchRequest()
        req.predicate = NSPredicate(format: "transactionId IN %@", transactionIds)
        req.sortDescriptors = [
            NSSortDescriptor(key: "transactionId", ascending: true),
            NSSortDescriptor(key: "sortOrder", ascending: true)
        ]
        let rows = (try? context.fetch(req)) ?? []
        var map: [UUID: [TransactionLineItemSnapshot]] = [:]
        for row in rows {
            let snap = TransactionLineItemSnapshot(managedObject: row)
            map[snap.transactionId, default: []].append(snap)
        }
        return map
    }

    func fetchItemsByTransaction(for transactionIds: [UUID]) -> [UUID: [TransactionLineItemSnapshot]] {
        Self.fetchItemsByTransaction(for: transactionIds, in: context)
    }

    static func fetchMetasByTransaction(
        for transactionIds: [UUID],
        in context: NSManagedObjectContext
    ) -> [UUID: TransactionReceiptMetaSnapshot] {
        guard !transactionIds.isEmpty else { return [:] }
        let req = TransactionReceiptMeta.fetchRequest()
        req.predicate = NSPredicate(format: "transactionId IN %@", transactionIds)
        req.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
        let rows = (try? context.fetch(req)) ?? []
        var map: [UUID: TransactionReceiptMetaSnapshot] = [:]
        for row in rows {
            if map[row.transactionId] == nil {
                map[row.transactionId] = TransactionReceiptMetaSnapshot(managedObject: row)
            }
        }
        return map
    }

    func fetchMetasByTransaction(for transactionIds: [UUID]) -> [UUID: TransactionReceiptMetaSnapshot] {
        Self.fetchMetasByTransaction(for: transactionIds, in: context)
    }

    /// 汇总用户最近高频标准物品词（供识图请求 `knownItemsHint` 对齐，避免同物不同叫法）。
    /// 仅取有效非空词，按出现次数降序返回顿号分隔字符串；无历史记录时返回 nil。
    func fetchTopNormalizedItemNamesHint(limit: Int = 40, lookbackDays: Int = 180) -> String? {
        guard limit > 0 else { return nil }
        let req = TransactionLineItem.fetchRequest()
        if lookbackDays > 0,
           let cutoff = Calendar.current.date(byAdding: .day, value: -lookbackDays, to: Date()) {
            req.predicate = NSPredicate(format: "purchasedAt >= %@", cutoff as NSDate)
        }
        req.sortDescriptors = [NSSortDescriptor(key: "purchasedAt", ascending: false)]
        req.fetchLimit = 800
        let rows = (try? context.fetch(req)) ?? []
        guard !rows.isEmpty else { return nil }

        var counts: [String: Int] = [:]
        var latestAt: [String: Date] = [:]
        for row in rows {
            let trimmed = row.normalizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 16 else { continue }
            if ReceiptNonProductClassifier.isAncillaryFeeOrBag(name: trimmed, rawName: row.rawName) {
                continue
            }
            counts[trimmed, default: 0] += 1
            if let prev = latestAt[trimmed] {
                if row.purchasedAt > prev { latestAt[trimmed] = row.purchasedAt }
            } else {
                latestAt[trimmed] = row.purchasedAt
            }
        }
        guard !counts.isEmpty else { return nil }

        let ranked = counts.keys.sorted { lhs, rhs in
            let lCount = counts[lhs] ?? 0
            let rCount = counts[rhs] ?? 0
            if lCount != rCount { return lCount > rCount }
            return (latestAt[lhs] ?? .distantPast) > (latestAt[rhs] ?? .distantPast)
        }
        let selected = Array(ranked.prefix(limit))
        return selected.isEmpty ? nil : selected.joined(separator: "、")
    }

    func fetchSummaries(
        for transactionIds: [UUID],
        categoryNamesByID: [UUID: String] = [:]
    ) -> [UUID: TransactionLineItemSummary] {
        let grouped = fetchItemsByTransaction(for: transactionIds)
        guard !grouped.isEmpty else { return [:] }

        var namesMap = categoryNamesByID
        if namesMap.isEmpty {
            let catReq = Category.fetchRequest()
            catReq.predicate = NSPredicate(format: "deletedAt == nil")
            let cats = (try? context.fetch(catReq)) ?? []
            for cat in cats {
                namesMap[cat.id] = cat.name
            }
        }

        var result: [UUID: TransactionLineItemSummary] = [:]
        for (txId, items) in grouped where !items.isEmpty {
            var catTotals: [UUID: Decimal] = [:]
            var uncategorizedTotal: Decimal = 0
            var needsReviewCount = 0
            var totalPaid: Decimal = 0
            for item in items {
                totalPaid += item.paidAmount
                if item.needsReview { needsReviewCount += 1 }
                if let cid = item.categoryId, namesMap[cid] != nil {
                    catTotals[cid, default: 0] += item.paidAmount
                } else {
                    uncategorizedTotal += item.paidAmount
                }
            }
            var distinctCatCount = catTotals.count
            if uncategorizedTotal > 0 { distinctCatCount += 1 }
            let topNames = catTotals
                .sorted { $0.value > $1.value }
                .prefix(3)
                .compactMap { namesMap[$0.key] }
            result[txId] = TransactionLineItemSummary(
                transactionId: txId,
                itemCount: items.count,
                categoryCount: max(1, distinctCatCount),
                needsReviewCount: needsReviewCount,
                totalPaid: totalPaid,
                topCategoryNames: topNames
            )
        }
        return result
    }

    // MARK: - 写入（幂等覆盖）

    func saveReceiptDetail(
        for transactionId: UUID,
        purchasedAt: Date,
        meta: TransactionReceiptMetaSnapshot,
        items: [TransactionLineItemSnapshot],
        postNotification: Bool = true
    ) throws {
        // 先删该交易下的旧小账，保证重识别/补挂幂等不产生重复行
        deleteRecordsInContext(for: [transactionId])

        let now = Date()
        let metaObj = TransactionReceiptMeta(context: context)
        metaObj.id = meta.id
        metaObj.transactionId = transactionId
        metaObj.merchant = meta.merchant
        metaObj.listTotal = NSDecimalNumber(decimal: meta.listTotal)
        metaObj.shippingFee = NSDecimalNumber(decimal: meta.shippingFee)
        metaObj.discountTotal = NSDecimalNumber(decimal: meta.discountTotal)
        metaObj.paidTotal = NSDecimalNumber(decimal: meta.paidTotal)
        metaObj.allocationModeRaw = meta.allocationModeRaw
        metaObj.residualAmount = NSDecimalNumber(decimal: meta.residualAmount)
        metaObj.warningReason = meta.warningReason
        metaObj.createdAt = now
        metaObj.updatedAt = now

        for (index, item) in items.enumerated() {
            let obj = TransactionLineItem(context: context)
            obj.id = item.id
            obj.transactionId = transactionId
            obj.sortOrder = Int32(index)
            obj.rawName = item.rawName
            obj.normalizedName = item.normalizedName
            obj.brand = item.brand
            obj.merchant = item.merchant ?? meta.merchant
            obj.specText = item.specText
            obj.standardAmount = item.standardAmount ?? 0
            obj.standardUnit = item.standardUnit
            obj.quantity = item.quantity
            obj.listAmount = NSDecimalNumber(decimal: item.listAmount)
            obj.paidAmount = NSDecimalNumber(decimal: item.paidAmount)
            obj.unitPricePerStandard = item.unitPricePerStandard ?? 0
            obj.unitPriceLabel = item.unitPriceLabel
            obj.categoryId = item.categoryId
            obj.categoryCandidate = item.categoryCandidate
            obj.attributeTagsRaw = item.attributeTags.isEmpty ? nil : item.attributeTags.joined(separator: ",")
            obj.needsReview = item.needsReview
            obj.reviewHint = item.reviewHint
            obj.purchasedAt = purchasedAt
            obj.createdAt = now
            obj.updatedAt = now
        }

        try context.save()
        if postNotification {
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        }
    }

    // MARK: - 行内轻改（规格 / 分类 / 实付额）

    func updateLineItem(
        id: UUID,
        specText: String?,
        categoryId: UUID?,
        paidAmount: Decimal?,
        markReviewed: Bool = true,
        postNotification: Bool = true
    ) throws {
        let req = TransactionLineItem.fetchRequest()
        req.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        req.fetchLimit = 1
        guard let obj = (try? context.fetch(req))?.first else { return }

        let cleanedSpec = specText?.trimmingCharacters(in: .whitespacesAndNewlines)
        obj.specText = (cleanedSpec?.isEmpty == false) ? cleanedSpec : nil

        if let paidAmount, paidAmount > 0 {
            obj.paidAmount = NSDecimalNumber(decimal: paidAmount)
        }

        obj.categoryId = categoryId

        // 实时重算标准单位与折算单位价
        let parsed = ReceiptSpecUnitCalculator.parseSpec(obj.specText, quantity: obj.quantity)
        obj.standardAmount = parsed?.standardAmount ?? 0
        obj.standardUnit = parsed?.standardUnit
        let unitPrice = ReceiptSpecUnitCalculator.computeUnitPrice(paidAmount: obj.paidAmount.decimalValue, parsed: parsed)
        obj.unitPricePerStandard = unitPrice?.unitPricePerStandard ?? 0
        obj.unitPriceLabel = unitPrice?.unitPriceLabel

        if markReviewed {
            obj.needsReview = false
            obj.reviewHint = nil
        }
        obj.updatedAt = Date()

        try context.save()
        if postNotification {
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        }
    }

    // MARK: - 一键拆为独立账单（总支出与余额严格守恒）

    /// 将挂有小账明细的主支出交易拆为多笔独立支出流水；若明细合计小于主账单金额，
    /// 同步生成一条「未归类差额」支出笔；随后将原主账单软删入回收站。
    func splitTransactionIntoStandalone(
        transactionId: UUID,
        financeRepo: FinanceRepository? = nil
    ) throws -> [UUID] {
        let repo = financeRepo ?? .shared
        guard let original = fetchLiveTransaction(by: transactionId),
              original.transactionType == .expense else {
            return []
        }
        let items = fetchItems(for: transactionId)
        guard !items.isEmpty else { return [] }

        let account = original.account
        let fallbackCategory = original.category
        let txDate = original.date
        let financeProjectId = original.financeProjectId
        let originalTags = original.tags
        let originalGross = original.amount.decimalValue
        let merchant = original.note ?? fetchMeta(for: transactionId)?.merchant

        var createdIDs: [UUID] = []
        var sumItems: Decimal = 0
        let now = Date()

        for item in items {
            let amount = item.paidAmount
            guard amount > 0 else { continue }
            sumItems += amount

            let resolvedCategory = item.categoryId.flatMap { repo.findCategory(by: $0) } ?? fallbackCategory
            let newTx = Transaction(context: context)
            newTx.id = UUID()
            newTx.amount = NSDecimalNumber(decimal: amount)
            newTx.type = TransactionType.expense.rawValue
            newTx.date = txDate
            newTx.note = item.normalizedName
            var remarkParts: [String] = []
            if let merchant, !merchant.isEmpty { remarkParts.append("拆分自：\(merchant)") }
            if let spec = item.specText, !spec.isEmpty { remarkParts.append(spec) }
            newTx.remark = remarkParts.isEmpty ? nil : remarkParts.joined(separator: " · ")
            newTx.tags = originalTags
            newTx.category = resolvedCategory
            newTx.account = account
            newTx.financeProjectId = financeProjectId
            newTx.isAICreated = original.isAICreated
            newTx.createdAt = now
            newTx.updatedAt = now
            createdIDs.append(newTx.id)
        }

        // 若明细合计与主账单之间有差额，单独补一条差额流水保总额严格守恒
        let residual = originalGross - sumItems
        if residual > Decimal(string: "0.005") ?? 0.005 {
            let diffTx = Transaction(context: context)
            diffTx.id = UUID()
            diffTx.amount = NSDecimalNumber(decimal: residual)
            diffTx.type = TransactionType.expense.rawValue
            diffTx.date = txDate
            diffTx.note = merchant.map { "\($0) 未归类差额" } ?? "未归类差额"
            diffTx.remark = "拆分小账时保留的未识别/调整差额"
            diffTx.tags = originalTags
            diffTx.category = fallbackCategory
            diffTx.account = account
            diffTx.financeProjectId = financeProjectId
            diffTx.isAICreated = original.isAICreated
            diffTx.createdAt = now
            diffTx.updatedAt = now
            createdIDs.append(diffTx.id)
        }

        // 原主账单软删入回收站（其小账随主账单隐身，恢复原总账时仍在）
        let batch = repo.makeFinanceRecycleBatch(
            summary: FinanceRepository.transactionRecycleSummary(original),
            now: now
        )
        original.markDeleted(batchId: batch.id, at: now)

        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        return createdIDs
    }

    // MARK: - 物理清理

    func permanentlyDeleteLineItems(for transactionIds: [UUID]) throws {
        guard !transactionIds.isEmpty else { return }
        deleteRecordsInContext(for: transactionIds)
        try context.save()
    }

    private func deleteRecordsInContext(for transactionIds: [UUID]) {
        let metaReq = TransactionReceiptMeta.fetchRequest()
        metaReq.predicate = NSPredicate(format: "transactionId IN %@", transactionIds)
        if let metas = try? context.fetch(metaReq) {
            for meta in metas { context.delete(meta) }
        }

        let itemReq = TransactionLineItem.fetchRequest()
        itemReq.predicate = NSPredicate(format: "transactionId IN %@", transactionIds)
        if let items = try? context.fetch(itemReq) {
            for item in items { context.delete(item) }
        }
    }

    private func fetchLiveTransaction(by id: UUID) -> Transaction? {
        let req = Transaction.fetchRequest()
        req.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "id == %@", id as CVarArg),
            NSPredicate(format: "deletedAt == nil")
        ])
        req.fetchLimit = 1
        return (try? context.fetch(req))?.first
    }
}
