//
//  ChatAgentFinanceReadTests.swift
//  HoloTests
//
//  聊天查账的读取层回归（2026-12-27 财务可信度专项 · 性能与成本要求）。
//  - 按窗口取退款与孤儿退款：结果与「全账本读取后按窗口过滤」的原口径逐笔等价；
//  - 指定单笔只读这一笔；
//  - 同一窗口的查询结果复用，以及账本新增 / 删除 / 退款 / 显式广播 / 新到期流水之后的失效；
//  - 事实包累加器去重、小票明细分块读取。
//  全部使用脱敏合成数据（内存库）。
//

import CoreData
import XCTest
@testable import Holo

final class ChatAgentFinanceReadTests: XCTestCase {

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private func day(_ month: Int, _ day: Int, hour: Int = 12, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    /// 确定性伪随机
    private struct Seed {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func int(_ upper: Int) -> Int { Int(next() % UInt64(max(1, upper))) }
    }

    @MainActor
    private func makeContext() throws -> NSManagedObjectContext {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Category", "Account", "TransactionLineItem", "TransactionReceiptMeta"])
        return context
    }

    @MainActor
    private func insert(
        _ context: NSManagedObjectContext,
        amount: String, date: Date, type: String = "expense", refundOf: UUID? = nil,
        transfer: UUID? = nil, reconciliation: Bool = false, deletedAt: Date? = nil, id: UUID = UUID(), note: String? = nil
    ) -> UUID {
        let tx = context.insertTestObject(Transaction.self)
        tx.id = id
        tx.note = note
        tx.amount = NSDecimalNumber(string: amount)
        tx.type = type
        tx.date = date
        tx.createdAt = date
        tx.updatedAt = date
        tx.isAICreated = false
        tx.isReconciliationAdjustment = reconciliation
        tx.refundOfTransactionId = refundOf
        tx.transferGroupId = transfer
        tx.deletedAt = deletedAt
        tx.installmentIndex = 1
        tx.installmentTotal = 1
        return id
    }

    // MARK: - 按窗口取退款：与全账本读取逐笔等价

    /// 原口径的独立复算：全账本读取退款与原单，再按窗口过滤（不经由被测代码）
    @MainActor
    private func wholeLedgerReference(
        _ context: NSManagedObjectContext, from startDate: Date?, to endDate: Date, asOf: Date
    ) throws -> (amounts: [UUID: Decimal], refunds: [UUID: Decimal], orphans: Set<UUID>) {
        let cappedEnd = min(endDate, asOf)
        let request = Transaction.fetchRequest()
        var predicates = [
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: asOf),
            NSPredicate(format: "deletedAt == nil"),
            NSPredicate(format: "isReconciliationAdjustment == NO"),
            NSPredicate(format: "date <= %@", cappedEnd as NSDate),
        ]
        if let startDate { predicates.append(NSPredicate(format: "date >= %@", startDate as NSDate)) }
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        let rows = try context.fetch(request)

        // 同 ID 副本只取一条
        var byID: [UUID: Transaction] = [:]
        for row in rows where byID[row.id] == nil { byID[row.id] = row }
        let unique = Array(byID.values)

        var amounts: [UUID: Decimal] = [:]
        let originalIDs = Set(unique.filter {
            $0.type == "expense" && $0.refundOfTransactionId == nil && $0.transferGroupId == nil
        }.map(\.id))
        for row in unique where originalIDs.contains(row.id) {
            amounts[row.id] = row.amountAsDecimal
        }

        // 全部退款（截至 asOf），不按窗口
        let refundRequest = Transaction.fetchRequest()
        refundRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "refundOfTransactionId != nil"),
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: asOf),
            NSPredicate(format: "isReconciliationAdjustment == NO"),
            NSPredicate(format: "deletedAt == nil"),
        ])
        let refunds = try context.fetch(refundRequest)
        var seenRefundIDs: Set<UUID> = []
        var refundsByOriginal: [UUID: Decimal] = [:]
        var orphanRefunds: [(id: UUID, original: UUID, date: Date)] = []
        for refund in refunds where seenRefundIDs.insert(refund.id).inserted {
            let originalID = refund.refundOfTransactionId!
            if originalIDs.contains(originalID) {
                refundsByOriginal[originalID, default: 0] += refund.amountAsDecimal
            } else {
                // 原单是否还在账本里（未软删）
                let lookup = Transaction.fetchRequest()
                lookup.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "id == %@", originalID as CVarArg),
                    NSPredicate(format: "deletedAt == nil"),
                ])
                lookup.fetchLimit = 1
                if try context.count(for: lookup) == 0 {
                    orphanRefunds.append((refund.id, originalID, refund.date))
                }
            }
        }
        let orphans = Set(orphanRefunds.filter { refund in
            refund.date <= cappedEnd && (startDate.map { refund.date >= $0 } ?? true)
        }.map(\.id))
        // 窗口内每个原单都有累计退款（没有退款就是 0），与快照逐原单对照
        let refundsForEveryOriginal = Dictionary(uniqueKeysWithValues: amounts.keys.map { ($0, refundsByOriginal[$0] ?? 0) })
        return (amounts, refundsForEveryOriginal, orphans)
    }

    @MainActor
    func testWindowedReaderMatchesWholeLedgerReference() throws {
        let context = try makeContext()
        let repo = FinanceRepository(context: context)
        var seed = Seed(0xC0FFEE)
        let start = calendar.date(from: DateComponents(year: 2025, month: 10, day: 1))!
        var originals: [UUID] = []
        var copied: (id: UUID, amount: String)?

        for index in 0..<320 {
            let date = start.addingTimeInterval(Double(seed.int(150 * 86_400)) + Double(seed.int(86_400)))
            let roll = seed.int(100)
            if roll < 66 {
                let amount = "\(3 + seed.int(900)).\(String(format: "%02d", seed.int(100)))"
                let id = insert(context, amount: amount, date: date)
                originals.append(id)
                if index == 40 { copied = (id, amount) }
            } else if roll < 88 {
                let orphan = originals.isEmpty || seed.int(6) == 0
                let original = orphan ? UUID() : originals[seed.int(originals.count)]
                insert(context, amount: "\(seed.int(300))", date: date.addingTimeInterval(86_400), type: "income", refundOf: original)
            } else if roll < 94 {
                insert(context, amount: "\(500 + seed.int(9000))", date: date, type: "income")
            } else if roll < 98 {
                let group = UUID()
                insert(context, amount: "200", date: date, transfer: group)
                insert(context, amount: "200", date: date, type: "income", transfer: group)
            } else {
                insert(context, amount: "50", date: date, reconciliation: true)
                insert(context, amount: "77", date: date, deletedAt: date)
            }
        }
        if let copied {
            insert(context, amount: copied.amount, date: start, id: copied.id)   // 同 ID 副本
        }
        try context.save()

        let windows: [(start: Date?, end: Date, asOf: Date)] = [
            (day(1, 1, year: 2026), day(1, 31, hour: 23, year: 2026), day(1, 15, year: 2026)),
            (day(1, 1, year: 2026), day(1, 31, hour: 23, year: 2026), day(2, 20, year: 2026)),
            (day(12, 1, year: 2025), day(2, 28, hour: 23, year: 2026), day(3, 1, year: 2026)),
            (nil, day(1, 31, hour: 23, year: 2026), day(2, 5, year: 2026)),
            (day(2, 1, year: 2026), day(2, 28, hour: 23, year: 2026), day(2, 28, hour: 23, year: 2026)),
        ]
        for window in windows {
            let label = "\(String(describing: window.start)) → \(window.end) 截至 \(window.asOf)"
            let snapshot = try repo.loadFinanceFactSnapshotSync(from: window.start, to: window.end, asOf: window.asOf)
            let reference = try wholeLedgerReference(context, from: window.start, to: window.end, asOf: window.asOf)
            XCTAssertEqual(
                Dictionary(snapshot.expenses.map { ($0.id, $0.amount) }, uniquingKeysWith: { first, _ in first }), reference.amounts, label
            )
            XCTAssertEqual(
                Dictionary(snapshot.expenses.map { ($0.id, $0.refundedAmount) }, uniquingKeysWith: { first, _ in first }), reference.refunds, label
            )
            XCTAssertEqual(Set(snapshot.orphanRefunds.map(\.id)), reference.orphans, label)
            XCTAssertTrue(FinanceFactCalculator.verify(expenses: snapshot.expenses, metrics: FinanceFactCalculator.metrics(expenses: snapshot.expenses)).isEmpty, label)
        }
        // 窗口里确实出现过「跨月退款」和「窗口内孤儿」，上面的等价才有覆盖面
        let january = try repo.loadFinanceFactSnapshotSync(from: day(1, 1, year: 2026), to: day(1, 31, hour: 23, year: 2026), asOf: day(2, 20, year: 2026))
        XCTAssertTrue(january.expenses.contains { refund in refund.refunds.contains { $0.date > day(1, 31, hour: 23, year: 2026) } }, "1 月原单挂着 2 月才到账的退款")
        let allTime = try repo.loadFinanceFactSnapshotSync(from: nil, to: day(2, 28, hour: 23, year: 2026), asOf: day(3, 1, year: 2026))
        XCTAssertFalse(allTime.orphanRefunds.isEmpty, "账本里有孤儿退款")
    }

    @MainActor
    func testCrossPeriodRefundStaysWithOriginalAndOnlyWindowDatedOrphansAreReported() throws {
        let context = try makeContext()
        let repo = FinanceRepository(context: context)
        let treatment = insert(context, amount: "1659", date: day(12, 10, year: 2025))
        insert(context, amount: "1343", date: day(12, 20, year: 2025), type: "income", refundOf: treatment)
        insert(context, amount: "100", date: day(1, 5), type: "income", refundOf: treatment)          // 跨年退款：归原消费期
        insert(context, amount: "20", date: day(1, 6), type: "income", refundOf: UUID())             // 1 月到账的孤儿
        insert(context, amount: "30", date: day(12, 21, year: 2025), type: "income", refundOf: UUID()) // 12 月到账的孤儿
        insert(context, amount: "88", date: day(1, 7))
        try context.save()

        let january = try repo.loadFinanceFactSnapshotSync(from: day(1, 1), to: day(1, 31, hour: 23), asOf: day(1, 10))
        XCTAssertEqual(january.expenses.map(\.amount), [Decimal(88)], "1 月窗口只有 1 月的原单；跨年退款不单独成行")
        XCTAssertEqual(january.orphanRefunds.map(\.amount), [Decimal(20)], "只报窗口内到账的孤儿退款")
        let allRefunds = try repo.refundsByOriginal(asOf: day(1, 10))
        XCTAssertEqual(allRefunds[treatment]?.count, 2, "全账本读取仍能看到原单的全部退款")

        let december = try repo.loadFinanceFactSnapshotSync(from: day(12, 1, year: 2025), to: day(12, 31, hour: 23, year: 2025), asOf: day(1, 10))
        let row = try XCTUnwrap(december.expenses.first { $0.id == treatment })
        XCTAssertEqual(row.refundedAmount, Decimal(1443), "跨月退款仍扣在原消费期")
        XCTAssertEqual(row.netAmount, Decimal(216))
        XCTAssertEqual(december.orphanRefunds.map(\.amount), [Decimal(30)])
    }

    // MARK: - 指定单笔

    @MainActor
    func testSingleTransactionReadDoesNotLoadWholeLedger() async throws {
        let context = try makeContext()
        for index in 0..<40 {
            insert(context, amount: "\(10 + index)", date: day(12, 1 + index % 20))
        }
        let target = insert(context, amount: "212", date: day(12, 20), note: "处方粮")
        insert(context, amount: "50", date: day(12, 22), type: "income", refundOf: target)
        insert(context, amount: "165", date: day(12, 21), deletedAt: day(12, 21))
        let item = context.insertTestObject(TransactionLineItem.self)
        item.id = UUID()
        item.transactionId = target
        item.sortOrder = 0
        item.rawName = "处方粮 2kg"
        item.normalizedName = "处方粮"
        item.listAmount = NSDecimalNumber(string: "212")
        item.paidAmount = NSDecimalNumber(string: "212")
        item.quantity = 1
        item.standardAmount = 1
        item.unitPricePerStandard = 212
        item.needsReview = false
        item.purchasedAt = day(12, 20)
        item.createdAt = day(12, 20)
        item.updatedAt = day(12, 20)
        try context.save()

        let provider = LiveChatAgentLifeDataProvider(financeContext: context)
        let dataset = try await provider.fetchFinanceTransaction(id: target, asOf: day(12, 26))
        XCTAssertEqual(dataset.transactions.map(\.id), [target], "只读这一笔")
        let fact = try XCTUnwrap(dataset.financeFacts.expenses.first)
        XCTAssertEqual(fact.refundedAmount, Decimal(50))
        XCTAssertEqual(fact.netAmount, Decimal(162))
        XCTAssertEqual(dataset.transactions.first?.lineItems.map(\.rawName), ["处方粮 2kg"], "这一笔的小票明细照常读到")
        XCTAssertEqual(dataset.transactions.first?.note, "处方粮")

        let missing = try await provider.fetchFinanceTransaction(id: UUID(), asOf: day(12, 26))
        XCTAssertTrue(missing.transactions.isEmpty && missing.financeFacts.expenses.isEmpty, "不存在的单笔返回空结果")
        let before = try await provider.fetchFinanceTransaction(id: target, asOf: day(12, 10))
        XCTAssertTrue(before.transactions.isEmpty, "截至时刻之前还没发生的账单不返回")
    }

    // MARK: - 结果复用与失效

    @MainActor
    private func seedCurrentMonth(_ context: NSManagedObjectContext, now: Date) -> [UUID] {
        var ids: [UUID] = []
        for index in 1...6 {
            ids.append(insert(context, amount: "\(20 * index)", date: calendar.date(byAdding: .day, value: -index, to: now)!))
        }
        return ids
    }

    @MainActor
    func testFinanceDatasetIsReusedUntilLedgerChanges() async throws {
        let context = try makeContext()
        let now = day(12, 26, hour: 18)
        let ids = seedCurrentMonth(context, now: now)
        try context.save()
        let provider = LiveChatAgentLifeDataProvider(financeContext: context)
        let start = day(12, 1, hour: 0)
        let end = day(12, 31, hour: 23)

        let first = try await provider.fetchFinance(startDate: start, endDate: end, asOf: now, budgetKeyword: nil)
        XCTAssertEqual(first.transactions.count, 6)
        XCTAssertEqual(provider.financeDatasetCacheHits, 0)

        // 同一窗口、账本没变：复用（连续追问走这里），截至时刻换成这一次的
        let later = now.addingTimeInterval(8)
        let second = try await provider.fetchFinance(startDate: start, endDate: end, asOf: later, budgetKeyword: nil)
        XCTAssertEqual(provider.financeDatasetCacheHits, 1, "同一窗口且账本未变，应复用上一次的结果")
        XCTAssertEqual(second.transactions, first.transactions)
        XCTAssertEqual(second.financeFacts.expenses, first.financeFacts.expenses)
        XCTAssertEqual(second.financeFacts.asOf, later)

        // 账本新增：保存后必须重新读
        let added = insert(context, amount: "45", date: later.addingTimeInterval(-60))
        try context.save()
        let third = try await provider.fetchFinance(startDate: start, endDate: end, asOf: later, budgetKeyword: nil)
        XCTAssertEqual(provider.financeDatasetCacheHits, 1, "账本变了不能复用")
        XCTAssertEqual(third.transactions.count, 7)
        XCTAssertTrue(third.transactions.contains { $0.id == added })

        // 退款：原单实付随之变化（120 的原单退 20 → 实付 100）
        insert(context, amount: "20", date: later.addingTimeInterval(-30), type: "income", refundOf: ids[5])
        try context.save()
        let refunded = try await provider.fetchFinance(startDate: start, endDate: end, asOf: later, budgetKeyword: nil)
        XCTAssertEqual(provider.financeDatasetCacheHits, 1)
        XCTAssertEqual(refunded.financeFacts.expenses.first { $0.id == ids[5] }?.netAmount, Decimal(100))

        // 删除（软删进回收站）：行消失
        let deletedRow = try XCTUnwrap(context.fetch(Transaction.fetchRequest()).first { $0.id == added })
        deletedRow.deletedAt = later
        try context.save()
        let deleted = try await provider.fetchFinance(startDate: start, endDate: end, asOf: later, budgetKeyword: nil)
        XCTAssertEqual(deleted.transactions.count, 7, "退款笔仍在明细里")
        XCTAssertEqual(deleted.financeFacts.expenses.count, 6, "被删的原单不再进入统计")
        XCTAssertFalse(deleted.financeFacts.expenses.contains { $0.id == added })

        // 恢复：行回来
        deletedRow.deletedAt = nil
        try context.save()
        let restored = try await provider.fetchFinance(startDate: start, endDate: end, asOf: later, budgetKeyword: nil)
        XCTAssertEqual(restored.financeFacts.expenses.count, 7)

        // 不经过保存的改动（批量操作 / 同步合并）：显式广播同样让缓存失效
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        _ = try await provider.fetchFinance(startDate: start, endDate: end, asOf: later, budgetKeyword: nil)
        XCTAssertEqual(provider.financeDatasetCacheHits, 1, "显式广播后不能复用")

        // 窗口不同：各自读取
        _ = try await provider.fetchFinance(startDate: day(11, 1), endDate: end, asOf: later, budgetKeyword: nil)
        XCTAssertEqual(provider.financeDatasetCacheHits, 1, "窗口变了不是同一份结果")
    }

    @MainActor
    func testFinanceDatasetIsNotReusedWhenRowsFallBetweenAsOfMoments() async throws {
        let context = try makeContext()
        let base = day(12, 26, hour: 18)
        _ = seedCurrentMonth(context, now: base)
        insert(context, amount: "300", date: base.addingTimeInterval(3_600))   // 第一次查询的「未来」流水
        try context.save()
        let provider = LiveChatAgentLifeDataProvider(financeContext: context)
        let start = day(12, 1, hour: 0)
        let end = day(12, 31, hour: 23)

        let first = try await provider.fetchFinance(startDate: start, endDate: end, asOf: base, budgetKeyword: nil)
        XCTAssertEqual(first.transactions.count, 6)
        // 没有任何保存、版本号不变，但两次查询之间有流水到期：同样不能复用
        let second = try await provider.fetchFinance(startDate: start, endDate: end, asOf: base.addingTimeInterval(7_200), budgetKeyword: nil)
        XCTAssertEqual(provider.financeDatasetCacheHits, 0)
        XCTAssertEqual(second.transactions.count, 7)
    }

    // MARK: - 累加器去重 / 小票分块

    @MainActor
    func testFactAccumulatorDeduplicatesTokensAndRows() {
        var accumulator = ChatAgentFinanceFactAccumulator()
        let id = UUID()
        accumulator.add(.amount, Decimal(string: "12.34")!)
        accumulator.add(.amount, Decimal(string: "12.34")!)
        let date = day(12, 20)
        let arguments = (id, date, "午饭", "餐饮", Decimal(string: "12.34")!, Decimal(20), Decimal(string: "7.66")!)
        accumulator.addRow(id: arguments.0, date: arguments.1, title: arguments.2, category: arguments.3,
                           net: arguments.4, gross: arguments.5, refunded: arguments.6, scope: .current, calendar: calendar)
        accumulator.addRow(id: arguments.0, date: arguments.1, title: arguments.2, category: arguments.3,
                           net: arguments.4, gross: arguments.5, refunded: arguments.6, scope: .current, calendar: calendar)
        // 「整体的 12.34」与「午饭这一行的 12.34」是两个不同事实；同一事实重复登记只算一次
        XCTAssertEqual(accumulator.tokens.count, 4, "12.34（整体）/ 12.34（午饭行）/ 20 / 7.66 各一个")
        XCTAssertEqual(accumulator.rowBindings.count, 1)

        // 大量重复登记：结果与逐条去重一致（线性去重不改变结果）
        var many = ChatAgentFinanceFactAccumulator()
        var expected: Set<ChatAgentFinanceFactRecord.Token> = []
        for index in 0..<5_000 {
            let value = Decimal(index % 97) + Decimal(index % 7) / 100
            let token = ChatAgentFinanceFactRecord.Token(kind: .amount, value: FinanceFactMoney.rounded(value), scope: .current, subject: "行\(index % 13)", rowID: nil)
            many.add(.amount, value, subject: "行\(index % 13)")
            expected.insert(token)
        }
        XCTAssertEqual(many.tokens.count, expected.count)
        XCTAssertEqual(Set(many.tokens), expected)
    }

    @MainActor
    func testLineItemLookupHandlesMoreIDsThanOneQueryChunk() throws {
        let context = try makeContext()
        var ids: [UUID] = []
        for index in 0..<(FinanceFactReader.queryChunkSize + 50) {
            let id = insert(context, amount: "30", date: day(12, 1 + index % 20))
            ids.append(id)
            let item = context.insertTestObject(TransactionLineItem.self)
            item.id = UUID()
            item.transactionId = id
            item.sortOrder = 0
            item.rawName = "商品\(index)"
            item.normalizedName = "商品\(index)"
            item.listAmount = NSDecimalNumber(string: "30")
            item.paidAmount = NSDecimalNumber(string: "30")
            item.quantity = 1
            item.standardAmount = 1
            item.unitPricePerStandard = 30
            item.needsReview = false
            item.purchasedAt = day(12, 2)
            item.createdAt = day(12, 2)
            item.updatedAt = day(12, 2)
            let meta = context.insertTestObject(TransactionReceiptMeta.self)
            meta.id = UUID()
            meta.transactionId = id
            meta.listTotal = NSDecimalNumber(string: "30")
            meta.shippingFee = NSDecimalNumber(string: "0")
            meta.discountTotal = NSDecimalNumber(string: "0")
            meta.paidTotal = NSDecimalNumber(string: "30")
            meta.allocationModeRaw = "exact"
            meta.residualAmount = NSDecimalNumber(string: "0")
            meta.createdAt = day(12, 2)
            meta.updatedAt = day(12, 2)
        }
        try context.save()
        let items = try FinanceFactReader.lineItemsByTransaction(context: context, ids: ids)
        let metas = try FinanceFactReader.receiptMetasByTransaction(context: context, ids: ids)
        XCTAssertEqual(items.count, ids.count, "超过单块上限的 ID 也要全部读到")
        XCTAssertTrue(items.values.allSatisfy { $0.count == 1 })
        XCTAssertEqual(metas.count, ids.count)
        XCTAssertEqual(TransactionLineItemRepository.fetchItemsByTransaction(for: ids, in: context).count, ids.count, "仓库既有入口同样分块")
    }
}
