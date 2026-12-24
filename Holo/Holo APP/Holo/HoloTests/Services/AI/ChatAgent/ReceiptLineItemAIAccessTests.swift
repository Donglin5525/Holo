//
//  ReceiptLineItemAIAccessTests.swift
//  HoloTests
//
//  购物小账接入 Holo AI 端到端合成数据验收测试（2026-12-24）
//  全部使用独立内存 CoreData 测试库与可控通知桩，零触碰个人真实数据。
//  覆盖东林要求的全部验收场景：
//  1. 重启后单笔小票回查（28.60 = 饭团2个共19.60 + 牛奶1份9.00，今日总支出282.60，零双计/不再乘数量/无明细不猜商品）
//  2. 咖啡豆购买频率（1、15、29日，2/1/1袋 → 3次/3天/4袋/间隔14天，建议日期基于最后购买日，未确认不建提醒 + 不确定性边界）
//  3. 肥牛卷历史比价（1kg 96 → 1.5kg 138 → 整盒+42，每公斤96→92，每斤便宜2，-4.17%；去规格后无单位价结论；同名不同款不合并）
//  4. 山姆消费结构（815.32，前三390.80占47.93%，跨月变勤对比，缺项/部分未分配退款/全额退款/软删/拆单守恒/隐私脱敏）
//  5. 补货提醒安全闭环（拒绝/未确认/同轮拦截、确认创建、重复确认防重、日期冲突防静默改期、权限拒绝、排程失败回滚、显式取消）
//  6. 工具契约对拍（保持 6 个工具与 12 个 domain 枚举，可选参数编码对齐后端真源）
//

import XCTest
import CoreData
@testable import Holo

@MainActor
private final class StubReplenishmentScheduler: ReplenishmentReminderNotificationScheduling {
    var authState: ReplenishmentNotificationAuthState = .authorized
    var requestAuthResult: Bool = false
    var shouldThrowOnSchedule: Error?
    private(set) var scheduledCalls: [(taskId: UUID, count: Int)] = []
    private(set) var cancelledTaskIds: [UUID] = []
    private(set) var requestAuthCount = 0

    func authorizationState() async -> ReplenishmentNotificationAuthState { authState }

    func requestAuthorization() async -> Bool {
        requestAuthCount += 1
        return requestAuthResult
    }

    func schedule(for task: TodoTask, reminders: [TaskReminder]) async throws {
        if let err = shouldThrowOnSchedule { throw err }
        scheduledCalls.append((task.id, reminders.count))
    }

    func cancel(for task: TodoTask) async {
        cancelledTaskIds.append(task.id)
    }
}

@MainActor
final class ReceiptLineItemAIAccessTests: XCTestCase {

    private var ctx: NSManagedObjectContext { CoreDataTestSupport.sharedTestContainer.viewContext }

    private func resetStore() throws {
        try CoreDataTestSupport.clearEntities(ctx, [
            "TransactionLineItem",
            "TransactionReceiptMeta",
            "Transaction",
            "Category",
            "Account",
            "RecycleBinBatch",
            "TodoTask",
            "CheckItem",
        ])
    }

    private func makeDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func makeJSON(_ raw: String) throws -> [String: Any] {
        let data = try XCTUnwrap(raw.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @discardableResult
    private func insertCategory(name: String, type: String = "expense") -> Holo.Category {
        let cat = ctx.insertTestObject(Holo.Category.self)
        cat.id = UUID()
        cat.name = name
        cat.type = type
        cat.icon = "cart"
        cat.color = "#C96A3B"
        cat.sortOrder = 0
        return cat
    }

    @discardableResult
    private func insertAccount(name: String, isDefault: Bool = true) -> Account {
        let now = Date()
        let acc = ctx.insertTestObject(Account.self)
        acc.id = UUID()
        acc.name = name
        acc.type = "cash"
        acc.color = "#333333"
        acc.initialBalance = 0
        acc.isDefault = isDefault
        acc.sortOrder = 0
        acc.createdAt = now
        acc.updatedAt = now
        return acc
    }

    @discardableResult
    private func insertExpense(
        amount: String,
        date: Date,
        note: String,
        remark: String? = nil,
        category: Holo.Category,
        account: Account
    ) -> Transaction {
        let tx = ctx.insertTestObject(Transaction.self)
        tx.id = UUID()
        tx.amount = NSDecimalNumber(string: amount)
        tx.type = "expense"
        tx.date = date
        tx.note = note
        tx.remark = remark
        tx.category = category
        tx.account = account
        tx.createdAt = date
        tx.updatedAt = date
        return tx
    }

    @discardableResult
    private func insertRefund(
        amount: String,
        date: Date,
        original: Transaction,
        category: Holo.Category,
        account: Account,
        note: String = "部分退款"
    ) -> Transaction {
        let tx = ctx.insertTestObject(Transaction.self)
        tx.id = UUID()
        tx.amount = NSDecimalNumber(string: amount)
        tx.type = "income"
        tx.date = date
        tx.note = note
        tx.refundOfTransactionId = original.id
        tx.category = category
        tx.account = account
        tx.createdAt = date
        tx.updatedAt = date
        return tx
    }

    // MARK: - 1. 重启后单笔回查：总支出 282.60，便利店 28.60（饭团 2 个共 19.60、牛奶 1 份 9.00），无双计/不再乘数量

    func testRestartRecallSingleReceiptNoDoubleCountAndNoQuantityRemultiply() async throws {
        try resetStore()
        let day = makeDate(2026, 12, 23, 18, 30)
        let now = makeDate(2026, 12, 23, 21, 0)
        let catDining = insertCategory(name: "餐饮")
        let catMarket = insertCategory(name: "超市")
        let cash = insertAccount(name: "现金")

        // 当日另一笔餐饮 254.00（无商品明细）
        insertExpense(amount: "254.00", date: makeDate(2026, 12, 23, 12, 30), note: "午餐和小林", category: catDining, account: cash)
        // 青石街便利店 28.60（饭团 2 个共 19.60 + 牛奶 1 份 9.00）
        let storeTx = insertExpense(amount: "28.60", date: day, note: "青石街便利店", category: catMarket, account: cash)
        try ctx.save()

        let itemRepo = TransactionLineItemRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo)
        try itemRepo.saveReceiptDetail(
            for: storeTx.id,
            purchasedAt: day,
            meta: TransactionReceiptMetaSnapshot(
                transactionId: storeTx.id,
                merchant: "青石街便利店",
                listTotal: Decimal(string: "28.60")!,
                shippingFee: 0,
                discountTotal: 0,
                paidTotal: Decimal(string: "28.60")!,
                allocationModeRaw: "exact",
                residualAmount: 0
            ),
            items: [
                TransactionLineItemSnapshot(
                    transactionId: storeTx.id,
                    sortOrder: 0,
                    rawName: "三角饭团",
                    normalizedName: "饭团",
                    merchant: "青石街便利店",
                    specText: "1个",
                    quantity: 2,
                    listAmount: Decimal(string: "19.60")!,
                    paidAmount: Decimal(string: "19.60")!,
                    categoryId: catDining.id,
                    purchasedAt: day
                ),
                TransactionLineItemSnapshot(
                    transactionId: storeTx.id,
                    sortOrder: 1,
                    rawName: "纯牛奶",
                    normalizedName: "牛奶",
                    merchant: "青石街便利店",
                    specText: "1份",
                    quantity: 1,
                    listAmount: Decimal(string: "9.00")!,
                    paidAmount: Decimal(string: "9.00")!,
                    categoryId: catDining.id,
                    purchasedAt: day
                ),
            ],
            postNotification: false
        )

        // 模拟 App 重启：全新构造数据提供者与调度器，直读持久化上下文
        let restartedProvider = LiveChatAgentLifeDataProvider(financeContext: ctx)
        CoreDataTestSupport.retain(restartedProvider)
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: restartedProvider, nowProvider: { now })

        // 查询今日全部账单 + 覆盖率
        let todayOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "r28_today",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"today","query_mode":"summary"}"#
        ))
        let todayJSON = try makeJSON(todayOut.modelResultJSON)
        XCTAssertEqual(todayJSON["expense_total"] as? Double, 282.60)
        XCTAssertEqual(todayJSON["expense_count"] as? Int, 2)
        // 纸面卡必须保留到分，不再取整成 ¥283
        XCTAssertEqual(todayOut.paperCard?.heroValue, "¥282.60")
        let todayCov = try XCTUnwrap(todayJSON["receipt_coverage"] as? [String: Any])
        XCTAssertEqual(todayCov["transactions_with_line_items"] as? Int, 1)
        XCTAssertEqual(todayCov["transactions_without_line_items"] as? Int, 1)

        // 按商家钻取青石街便利店明细
        let storeOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "r28_store",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"today","query_mode":"list","merchant":"青石街便利店","analysis_focus":"receipt_items"}"#
        ))
        let storeJSON = try makeJSON(storeOut.modelResultJSON)
        XCTAssertEqual(storeJSON["expense_total"] as? Double, 28.60)
        let analytics = try XCTUnwrap(storeJSON["receipt_analytics"] as? [String: Any])
        let receipts = try XCTUnwrap(analytics["receipts"] as? [[String: Any]])
        XCTAssertEqual(receipts.count, 1)
        XCTAssertEqual(receipts[0]["net_amount"] as? Double, 28.60)
        let lineItems = try XCTUnwrap(receipts[0]["line_items"] as? [[String: Any]])
        XCTAssertEqual(lineItems.count, 2)
        let onigiri = try XCTUnwrap(lineItems.first { ($0["name"] as? String) == "饭团" })
        XCTAssertEqual(onigiri["quantity"] as? Double, 2.0)
        XCTAssertEqual(onigiri["paid_amount"] as? Double, 19.60, "实付必须保持 19.60，绝不再乘数量 2")
        XCTAssertEqual(onigiri["per_pack_paid_amount"] as? Double, 9.80)
        let milk = try XCTUnwrap(lineItems.first { ($0["name"] as? String) == "牛奶" })
        XCTAssertEqual(milk["paid_amount"] as? Double, 9.00)

        // 无明细商户：明确覆盖范围为 0，不从商户名猜商品
        let missingOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "r28_missing",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"today","query_mode":"list","merchant":"午餐和小林","analysis_focus":"receipt_items"}"#
        ))
        let missingJSON = try makeJSON(missingOut.modelResultJSON)
        let missingCov = try XCTUnwrap(missingJSON["receipt_coverage"] as? [String: Any])
        XCTAssertEqual(missingCov["transactions_with_line_items"] as? Int, 0)
        XCTAssertEqual(missingCov["transactions_without_line_items"] as? Int, 1)
        let disclaimer = try XCTUnwrap(missingCov["disclaimer"] as? String)
        XCTAssertTrue(disclaimer.contains("无商品明细"))
    }

    // MARK: - 2. 咖啡豆频率与补货建议（1、15、29 日，数量 2、1、1 袋）+ 不确定性边界

    func testCoffeeBeanFrequencyIntervalsAndReplenishmentUncertainty() async throws {
        try resetStore()
        let cat = insertCategory(name: "超市")
        let card = insertAccount(name: "信用卡")
        let itemRepo = TransactionLineItemRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo)

        let d1 = makeDate(2026, 12, 1, 10, 0)
        let d2 = makeDate(2026, 12, 15, 11, 0)
        let d3 = makeDate(2026, 12, 29, 14, 0)
        let now = makeDate(2026, 12, 30, 9, 0)

        let t1 = insertExpense(amount: "160.00", date: d1, note: "山姆", category: cat, account: card)
        let t2 = insertExpense(amount: "80.00", date: d2, note: "山姆", category: cat, account: card)
        let t3 = insertExpense(amount: "80.00", date: d3, note: "山姆", category: cat, account: card)
        try ctx.save()

        for (tx, date, qty, paid) in [(t1, d1, 2.0, "160.00"), (t2, d2, 1.0, "80.00"), (t3, d3, 1.0, "80.00")] {
            try itemRepo.saveReceiptDetail(
                for: tx.id,
                purchasedAt: date,
                meta: TransactionReceiptMetaSnapshot(transactionId: tx.id, merchant: "山姆", listTotal: Decimal(string: paid)!, paidTotal: Decimal(string: paid)!),
                items: [
                    TransactionLineItemSnapshot(
                        transactionId: tx.id,
                        rawName: "意式咖啡豆",
                        normalizedName: "意式咖啡豆",
                        brand: "MM",
                        merchant: "山姆",
                        specText: "500g/袋",
                        quantity: qty,
                        listAmount: Decimal(string: paid)!,
                        paidAmount: Decimal(string: paid)!,
                        categoryId: cat.id,
                        purchasedAt: date
                    )
                ],
                postNotification: false
            )
        }

        let provider = LiveChatAgentLifeDataProvider(financeContext: ctx)
        CoreDataTestSupport.retain(provider)
        final class CallFlag: @unchecked Sendable { var called = false }
        let writeFlag = CallFlag()
        let dispatcher = ChatAgentLocalToolDispatcher(
            writeHandler: { _, _, _ in
                writeFlag.called = true
                return ChatAgentToolExecutionOutput(modelResultJSON: "{\"status\":\"applied\"}")
            },
            dataProvider: provider,
            nowProvider: { now }
        )
        let out = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "freq_coffee",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"recent_90d","query_mode":"summary","item_keyword":"咖啡豆","analysis_focus":"item_replenishment"}"#
        ))
        let json = try makeJSON(out.modelResultJSON)
        let analytics = try XCTUnwrap(json["receipt_analytics"] as? [String: Any])
        let freq = try XCTUnwrap(analytics["frequency"] as? [String: Any])
        XCTAssertEqual(freq["purchase_count"] as? Int, 3)
        XCTAssertEqual(freq["purchase_day_count"] as? Int, 3)
        XCTAssertEqual(freq["total_quantity"] as? Double, 4.0)
        XCTAssertEqual(freq["interval_days"] as? [Int], [14, 14])
        XCTAssertEqual(freq["median_interval_days"] as? Double, 14.0)
        XCTAssertEqual(freq["last_purchased_at"] as? String, "2026-12-29")

        let rep = try XCTUnwrap(analytics["replenishment"] as? [String: Any])
        XCTAssertEqual(rep["can_suggest_default_date"] as? Bool, true)
        XCTAssertEqual(rep["suggested_restock_date"] as? String, "2027-01-12")
        XCTAssertEqual(rep["cannot_assert_inventory"] as? Bool, true)
        XCTAssertEqual(rep["reminder_created"] as? Bool, false)

        // 同轮内刚给出建议，模型即使自填 confirmed:true 也绝不允许自动建提醒
        let blockedOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "auto_remind_blocked",
            name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"咖啡豆","due_date":"2027-01-12 09:00","confirmed":true}"#
        ))
        let blockedJSON = try makeJSON(blockedOut.modelResultJSON)
        XCTAssertEqual(blockedJSON["status"] as? String, "awaiting_user_confirmation")
        XCTAssertEqual(blockedJSON["persisted"] as? Bool, false)
        XCTAssertFalse(writeFlag.called, "同轮未确认绝不得放行至写处理器")

        // 不确定性边界：样本不足 (<3天)、高波动、疑似囤货
        func makeCoffeeTx(date: Date, qty: Double, paid: String) -> ReceiptLedgerTransaction {
            let tid = UUID()
            return ReceiptLedgerTransaction(
                transactionId: tid,
                date: date,
                merchant: "山姆",
                note: "山姆",
                remark: nil,
                categoryName: "超市",
                parentCategoryName: nil,
                accountName: "卡",
                projectName: nil,
                tags: [],
                grossAmount: Decimal(string: paid)!,
                refundedAmount: 0,
                allocationModeRaw: "exact",
                shippingFee: 0,
                discountTotal: 0,
                metaResidualAmount: 0,
                lineItems: [
                    ReceiptLedgerItem(
                        id: UUID(), transactionId: tid, rawName: "咖啡豆", normalizedName: "咖啡豆",
                        brand: "MM", merchant: "山姆", specText: "500g", standardAmount: 500 * qty,
                        standardUnit: "g", displayUnitWord: "kg", quantity: qty,
                        listAmount: Decimal(string: paid)!, paidAmount: Decimal(string: paid)!,
                        categoryId: nil, categoryName: "超市", attributeTags: [],
                        needsReview: false, reviewHint: nil, purchasedAt: date
                    )
                ]
            )
        }
        // 样本不足 2 天
        let sparseFreq = ReceiptLineItemAnalyticsEngine.analyzeFrequency(
            transactions: [makeCoffeeTx(date: d1, qty: 1, paid: "80"), makeCoffeeTx(date: d2, qty: 1, paid: "80")],
            filter: ReceiptQueryFilter(),
            itemKeyword: "咖啡豆"
        )
        let sparseRep = ReceiptLineItemAnalyticsEngine.suggestReplenishment(frequency: sparseFreq)
        XCTAssertFalse(sparseRep.canSuggestDefaultDate)
        XCTAssertNil(sparseRep.suggestedRestockDate)

        // 同天两笔不同交易 → 2 次购买，但只有 1 个购买日；再加 2 天后检查高波动 + 疑似囤货
        let volatileTxs = [
            makeCoffeeTx(date: makeDate(2026, 11, 1), qty: 1, paid: "80"),
            makeCoffeeTx(date: makeDate(2026, 11, 4), qty: 1, paid: "80"),
            makeCoffeeTx(date: makeDate(2026, 11, 4, 18, 0), qty: 1, paid: "80"),
            makeCoffeeTx(date: makeDate(2026, 12, 10), qty: 4, paid: "320"),
        ]
        let vFreq = ReceiptLineItemAnalyticsEngine.analyzeFrequency(transactions: volatileTxs, filter: ReceiptQueryFilter(), itemKeyword: "咖啡豆")
        XCTAssertEqual(vFreq.purchaseCount, 4, "同天两笔不同交易按真实交易计次")
        XCTAssertEqual(vFreq.purchaseDayCount, 3, "间隔按不同购买日计算")
        let vRep = ReceiptLineItemAnalyticsEngine.suggestReplenishment(frequency: vFreq)
        XCTAssertTrue(vRep.isHighVolatility)
        XCTAssertTrue(vRep.isPossibleStockpiling)
        XCTAssertTrue(vRep.cannotAssertInventory)
    }

    // MARK: - 3. 肥牛卷历史比价（1kg 96 → 1.5kg 138）+ 去规格禁止单位价 + 同名不同款不合并

    func testBeefRollsHistoricalPriceUnitConversionMissingSpecAndVariantDisambiguation() async throws {
        try resetStore()
        let cat = insertCategory(name: "超市")
        let card = insertAccount(name: "信用卡")
        let itemRepo = TransactionLineItemRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo)

        let d1 = makeDate(2026, 11, 10)
        let d2 = makeDate(2026, 12, 10)
        let d3 = makeDate(2026, 12, 18)
        let now = makeDate(2026, 12, 20)

        let t1 = insertExpense(amount: "96.00", date: d1, note: "山姆", category: cat, account: card)
        let t2 = insertExpense(amount: "138.00", date: d2, note: "山姆", category: cat, account: card)
        let t3 = insertExpense(amount: "268.00", date: d3, note: "山姆", category: cat, account: card)
        try ctx.save()

        let id1 = UUID()
        let id2 = UUID()
        try itemRepo.saveReceiptDetail(
            for: t1.id,
            purchasedAt: d1,
            meta: TransactionReceiptMetaSnapshot(transactionId: t1.id, merchant: "山姆", listTotal: 96, paidTotal: 96),
            items: [
                TransactionLineItemSnapshot(
                    id: id1, transactionId: t1.id, rawName: "澳洲谷饲肥牛卷 1kg", normalizedName: "肥牛卷",
                    brand: "MM", merchant: "山姆", specText: "1kg", standardAmount: 1000, standardUnit: "g",
                    quantity: 1, listAmount: 96, paidAmount: 96, categoryId: cat.id, purchasedAt: d1
                )
            ],
            postNotification: false
        )
        try itemRepo.saveReceiptDetail(
            for: t2.id,
            purchasedAt: d2,
            meta: TransactionReceiptMetaSnapshot(transactionId: t2.id, merchant: "山姆", listTotal: 138, paidTotal: 138),
            items: [
                TransactionLineItemSnapshot(
                    id: id2, transactionId: t2.id, rawName: "澳洲谷饲肥牛卷 1.5kg", normalizedName: "肥牛卷",
                    brand: "MM", merchant: "山姆", specText: "1.5kg", standardAmount: 1500, standardUnit: "g",
                    quantity: 1, listAmount: 138, paidAmount: 138, categoryId: cat.id, purchasedAt: d2
                )
            ],
            postNotification: false
        )
        // 同名不同款（和牛M9），绝不能与 MM 肥牛卷合并
        try itemRepo.saveReceiptDetail(
            for: t3.id,
            purchasedAt: d3,
            meta: TransactionReceiptMetaSnapshot(transactionId: t3.id, merchant: "山姆", listTotal: 268, paidTotal: 268),
            items: [
                TransactionLineItemSnapshot(
                    transactionId: t3.id, rawName: "和牛M9肥牛卷 1kg", normalizedName: "和牛M9肥牛卷",
                    brand: "极鲜", merchant: "山姆", specText: "1kg", standardAmount: 1000, standardUnit: "g",
                    quantity: 1, listAmount: 268, paidAmount: 268, categoryId: cat.id, purchasedAt: d3
                )
            ],
            postNotification: false
        )

        let provider = LiveChatAgentLifeDataProvider(financeContext: ctx)
        CoreDataTestSupport.retain(provider)
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { now })

        // 宽泛查「肥牛卷」→ 两个不同款不合并，提示用户辨认
        let out = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "price_beef",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"recent_90d","query_mode":"summary","item_keyword":"肥牛卷","analysis_focus":"item_price"}"#
        ))
        let json = try makeJSON(out.modelResultJSON)
        let priceHistory = try XCTUnwrap((json["receipt_analytics"] as? [String: Any])?["price_history"] as? [String: Any])
        XCTAssertEqual(priceHistory["needs_user_disambiguation"] as? Bool, true)
        let groups = try XCTUnwrap(priceHistory["variant_groups"] as? [[String: Any]])
        XCTAssertEqual(groups.count, 2, "不同品牌/等级必须拆开，严禁合并")

        let mmGroup = try XCTUnwrap(groups.first { ($0["brand"] as? String) == "mm" })
        XCTAssertEqual(mmGroup["trend"] as? String, "falling")
        let comp = try XCTUnwrap(mmGroup["latest_comparison"] as? [String: Any])
        XCTAssertEqual(comp["line_paid_diff"] as? Double, 42.0)
        XCTAssertEqual(comp["unit_price_comparable"] as? Bool, true)
        XCTAssertEqual(comp["unit_price_diff_per_standard"] as? Double, -4.0)
        XCTAssertEqual(comp["unit_price_diff_per_jin"] as? Double, -2.0)
        XCTAssertEqual(comp["unit_price_change_percent"] as? Double, -4.17)
        let prev = try XCTUnwrap(comp["previous"] as? [String: Any])
        let latest = try XCTUnwrap(comp["latest"] as? [String: Any])
        XCTAssertEqual(prev["unit_price_per_standard"] as? Double, 96.0)
        XCTAssertEqual(latest["unit_price_per_standard"] as? Double, 92.0)

        // 去掉重量规格后，不能再给单位价结论或百分比涨幅
        try itemRepo.updateLineItem(id: id2, specText: nil, categoryId: cat.id, paidAmount: 138, markReviewed: true, postNotification: false)
        let noSpecOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "price_beef_no_spec",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"recent_90d","query_mode":"summary","item_keyword":"肥牛卷","analysis_focus":"item_price"}"#
        ))
        let noSpecJSON = try makeJSON(noSpecOut.modelResultJSON)
        let noSpecGroups = try XCTUnwrap(((noSpecJSON["receipt_analytics"] as? [String: Any])?["price_history"] as? [String: Any])?["variant_groups"] as? [[String: Any]])
        let mmNoSpec = try XCTUnwrap(noSpecGroups.first { ($0["brand"] as? String) == "mm" })
        let noSpecComp = try XCTUnwrap(mmNoSpec["latest_comparison"] as? [String: Any])
        XCTAssertEqual(noSpecComp["unit_price_comparable"] as? Bool, false)
        XCTAssertNil(noSpecComp["unit_price_change_percent"])
        XCTAssertNotNil(noSpecComp["incomparable_reason"])
    }

    // MARK: - 4. 山姆消费结构 815.32、跨月、退款、软删、拆单与脱敏

    func testSamsClubStructureTop10CrossMonthRefundDeleteSplitAndPrivacy() async throws {
        try resetStore()
        let cat = insertCategory(name: "超市")
        let card = insertAccount(name: "招商银行")
        let itemRepo = TransactionLineItemRepository(context: ctx)
        let finRepo = FinanceRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo, finRepo)

        let novDate = makeDate(2026, 11, 15, 14, 0)
        let decDate = makeDate(2026, 12, 15, 14, 0)
        let now = makeDate(2026, 12, 20, 12, 0)

        // 12 月山姆整单 815.32：肥牛 138 + 咖啡豆 129.90 + 奶粉 122.90 + 其余 9 件合计 424.52（每件 < 122.90）
        let samsDec = insertExpense(amount: "815.32", date: decDate, note: "山姆会员店 会员号:VIP123456789 交易单号:2026121599887766 https://qr.example.com/p/1", category: cat, account: card)
        // 11 月山姆 1 笔咖啡豆（用于跨月对比「买得更勤」）
        let samsNov = insertExpense(amount: "129.90", date: novDate, note: "山姆会员店", category: cat, account: card)
        // 12 月另一笔咖啡豆（同商家买 2 次 vs 上月 1 次）
        let samsDecCoffee = insertExpense(amount: "129.90", date: makeDate(2026, 12, 18), note: "山姆会员店", category: cat, account: card)
        // 12 月一笔带未分配部分退款的超市账单（100 退 30 → 净 70，单品不均摊）
        let refundTx = insertExpense(amount: "100.00", date: makeDate(2026, 12, 19), note: "盒马", category: cat, account: card)
        insertRefund(amount: "30.00", date: makeDate(2026, 12, 19, 18, 0), original: refundTx, category: cat, account: card)
        // 12 月一笔已软删账单（绝不应进入统计）
        let deletedTx = insertExpense(amount: "999.00", date: makeDate(2026, 12, 17), note: "山姆会员店", category: cat, account: card)
        deletedTx.deletedAt = makeDate(2026, 12, 17, 15, 0)
        try ctx.save()

        let others: [(String, String)] = [
            ("鸡蛋", "55.00"), ("酸奶", "52.00"), ("苹果", "49.52"),
            ("抽纸", "48.00"), ("吐司", "46.00"), ("虾仁", "45.00"),
            ("蓝莓", "44.00"), ("黄油", "43.00"), ("苏打水", "42.00"),
        ]
        let sumOthers = others.reduce(Decimal(0)) { $0 + Decimal(string: $1.1)! }
        XCTAssertEqual(sumOthers, Decimal(string: "424.52")!)

        var samsItems: [TransactionLineItemSnapshot] = [
            TransactionLineItemSnapshot(transactionId: samsDec.id, sortOrder: 0, rawName: "肥牛卷", normalizedName: "肥牛卷", merchant: "山姆", specText: "1.5kg", quantity: 1, listAmount: Decimal(string: "138.00")!, paidAmount: Decimal(string: "138.00")!, categoryId: cat.id, purchasedAt: decDate),
            TransactionLineItemSnapshot(transactionId: samsDec.id, sortOrder: 1, rawName: "咖啡豆", normalizedName: "咖啡豆", merchant: "山姆", specText: "1kg", quantity: 1, listAmount: Decimal(string: "129.90")!, paidAmount: Decimal(string: "129.90")!, categoryId: cat.id, purchasedAt: decDate),
            TransactionLineItemSnapshot(transactionId: samsDec.id, sortOrder: 2, rawName: "奶粉", normalizedName: "奶粉", merchant: "山姆", specText: "900g", quantity: 1, listAmount: Decimal(string: "122.90")!, paidAmount: Decimal(string: "122.90")!, categoryId: cat.id, purchasedAt: decDate),
        ]
        for (idx, pair) in others.enumerated() {
            samsItems.append(TransactionLineItemSnapshot(
                transactionId: samsDec.id, sortOrder: idx + 3, rawName: pair.0, normalizedName: pair.0,
                merchant: "山姆", specText: "1份", quantity: 1,
                listAmount: Decimal(string: pair.1)!, paidAmount: Decimal(string: pair.1)!,
                categoryId: cat.id, purchasedAt: decDate
            ))
        }
        try itemRepo.saveReceiptDetail(
            for: samsDec.id, purchasedAt: decDate,
            meta: TransactionReceiptMetaSnapshot(transactionId: samsDec.id, merchant: "山姆会员店", listTotal: Decimal(string: "815.32")!, paidTotal: Decimal(string: "815.32")!),
            items: samsItems, postNotification: false
        )
        try itemRepo.saveReceiptDetail(
            for: samsNov.id, purchasedAt: novDate,
            meta: TransactionReceiptMetaSnapshot(transactionId: samsNov.id, merchant: "山姆会员店", listTotal: Decimal(string: "129.90")!, paidTotal: Decimal(string: "129.90")!),
            items: [
                TransactionLineItemSnapshot(transactionId: samsNov.id, rawName: "咖啡豆", normalizedName: "咖啡豆", merchant: "山姆", specText: "1kg", quantity: 1, listAmount: Decimal(string: "129.90")!, paidAmount: Decimal(string: "129.90")!, categoryId: cat.id, purchasedAt: novDate),
                TransactionLineItemSnapshot(transactionId: samsNov.id, rawName: "盐", normalizedName: "盐", merchant: "山姆", specText: "1袋", quantity: 1, listAmount: 0, paidAmount: 0, categoryId: cat.id, purchasedAt: novDate),
            ],
            postNotification: false
        )
        try itemRepo.saveReceiptDetail(
            for: samsDecCoffee.id, purchasedAt: makeDate(2026, 12, 18),
            meta: TransactionReceiptMetaSnapshot(transactionId: samsDecCoffee.id, merchant: "山姆会员店", listTotal: Decimal(string: "129.90")!, paidTotal: Decimal(string: "129.90")!),
            items: [
                TransactionLineItemSnapshot(transactionId: samsDecCoffee.id, rawName: "咖啡豆", normalizedName: "咖啡豆", merchant: "山姆", specText: "1kg", quantity: 1, listAmount: Decimal(string: "129.90")!, paidAmount: Decimal(string: "129.90")!, categoryId: cat.id, purchasedAt: makeDate(2026, 12, 18)),
            ],
            postNotification: false
        )
        try itemRepo.saveReceiptDetail(
            for: refundTx.id, purchasedAt: makeDate(2026, 12, 19),
            meta: TransactionReceiptMetaSnapshot(transactionId: refundTx.id, merchant: "盒马", listTotal: 100, paidTotal: 100),
            items: [
                TransactionLineItemSnapshot(transactionId: refundTx.id, rawName: "车厘子", normalizedName: "车厘子", merchant: "盒马", specText: "500g", quantity: 1, listAmount: 60, paidAmount: 60, categoryId: cat.id, purchasedAt: makeDate(2026, 12, 19)),
                TransactionLineItemSnapshot(transactionId: refundTx.id, rawName: "橙汁", normalizedName: "橙汁", merchant: "盒马", specText: "1L", quantity: 1, listAmount: 40, paidAmount: 40, categoryId: cat.id, purchasedAt: makeDate(2026, 12, 19)),
            ],
            postNotification: false
        )

        // 先测单张山姆 815.32 精确占比（390.80 / 815.32 = 47.93%）
        let singleDayProvider = LiveChatAgentLifeDataProvider(financeContext: ctx)
        CoreDataTestSupport.retain(singleDayProvider)
        let singleDispatcher = ChatAgentLocalToolDispatcher(dataProvider: singleDayProvider, nowProvider: { now })
        let singleOut = await singleDispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_single",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12-15","query_mode":"summary","merchant":"山姆","analysis_focus":"item_structure","top_n":10}"#
        ))
        let singleJSON = try makeJSON(singleOut.modelResultJSON)
        // 验证隐私脱敏：绝不透传会员号/交易单号/二维码链接
        XCTAssertFalse(singleOut.modelResultJSON.contains("VIP123456789"))
        XCTAssertFalse(singleOut.modelResultJSON.contains("2026121599887766"))
        XCTAssertFalse(singleOut.modelResultJSON.contains("qr.example.com"))
        let structPayload = try XCTUnwrap((singleJSON["receipt_analytics"] as? [String: Any])?["structure"] as? [String: Any])
        XCTAssertEqual(structPayload["denominator_total_expense"] as? Double, 815.32)
        XCTAssertEqual(structPayload["top3_paid_total"] as? Double, 390.80)
        XCTAssertEqual(structPayload["top3_share_of_scoped_expense_percent"] as? Double, 47.93)
        let topItems = try XCTUnwrap(structPayload["top_items"] as? [[String: Any]])
        XCTAssertEqual(topItems.count, 10)
        XCTAssertEqual(topItems[0]["name"] as? String, "肥牛卷")
        XCTAssertEqual(topItems[1]["name"] as? String, "咖啡豆")
        XCTAssertEqual(topItems[2]["name"] as? String, "奶粉")

        // 跨月比较（12 月 vs 11 月）：咖啡豆 2 次 vs 1 次（买得更勤），且已软删的 999 不进入统计
        let monthOut = await singleDispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_month",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12","query_mode":"summary","merchant":"山姆","compare_scope":"2026-11","analysis_focus":"item_structure"}"#
        ))
        let monthJSON = try makeJSON(monthOut.modelResultJSON)
        XCTAssertEqual(monthJSON["expense_total"] as? Double, 945.22, "815.32 + 129.90 = 945.22，已软删 999 不计入")
        let moreFreq = try XCTUnwrap(((monthJSON["receipt_analytics"] as? [String: Any])?["structure"] as? [String: Any])?["more_frequent_items"] as? [[String: Any]])
        let coffeeFreq = try XCTUnwrap(moreFreq.first { ($0["name"] as? String) == "咖啡豆" })
        XCTAssertEqual(coffeeFreq["frequency_delta"] as? Int, 1)

        // 部分未分配退款：盒马净支出 70.00，但车厘子实付保持 60.00 不强行均摊
        let refundOut = await singleDispatcher.execute(toolCall: ChatAgentToolCall(
            id: "hema_refund",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12-19","query_mode":"list","merchant":"盒马","analysis_focus":"receipt_items"}"#
        ))
        let refundJSON = try makeJSON(refundOut.modelResultJSON)
        XCTAssertEqual(refundJSON["expense_total"] as? Double, 70.00)
        let hemaReceipts = try XCTUnwrap((refundJSON["receipt_analytics"] as? [String: Any])?["receipts"] as? [[String: Any]])
        XCTAssertEqual(hemaReceipts[0]["has_unallocated_refund"] as? Bool, true)
        let hemaItems = try XCTUnwrap(hemaReceipts[0]["line_items"] as? [[String: Any]])
        XCTAssertEqual(hemaItems.first { ($0["name"] as? String) == "车厘子" }?["paid_amount"] as? Double, 60.00)

        // 拆单后零双计（原总账软删，拆出的独立账单合计仍严格为 815.32）
        let splitIDs = try itemRepo.splitTransactionIntoStandalone(transactionId: samsDec.id, financeRepo: finRepo)
        XCTAssertEqual(splitIDs.count, 12)
        let afterSplitOut = await singleDispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_after_split",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12-15","query_mode":"summary"}"#
        ))
        let afterSplitJSON = try makeJSON(afterSplitOut.modelResultJSON)
        XCTAssertEqual(afterSplitJSON["expense_total"] as? Double, 815.32, "拆单后绝不能双计")
    }

    // MARK: - 5. 补货提醒安全闭环（拒绝/未确认/查重/冲突防静默改期/权限拒绝/失败回滚/取消）

    func testReplenishmentReminderConfirmationDedupDeclinePermissionDeniedAndFailure() async throws {
        try resetStore()
        let todoRepo = TodoRepository(context: ctx)
        CoreDataTestSupport.retain(todoRepo)
        let scheduler = StubReplenishmentScheduler()
        let targetDate = makeDate(2027, 1, 12, 9, 0)
        let anotherDate = makeDate(2027, 1, 15, 9, 0)

        // 1. 用户拒绝 / 未确认 → 零任务创建、零提醒调度
        let unconfirmed = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: "咖啡豆",
            dueDate: targetDate,
            confirmed: false,
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        if case .awaitingConfirmation = unconfirmed {} else {
            XCTFail("未确认必须返回 awaitingConfirmation，实际：\(unconfirmed)")
        }
        XCTAssertTrue(todoRepo.activeTasks.isEmpty)
        XCTAssertTrue(scheduler.scheduledCalls.isEmpty)

        // 2. 系统通知权限拒绝 → 绝不建任务、绝不假成功
        scheduler.authState = .denied
        let denied = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: "咖啡豆",
            dueDate: targetDate,
            confirmed: true,
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        if case .permissionDenied = denied {} else {
            XCTFail("权限拒绝必须返回 permissionDenied，实际：\(denied)")
        }
        XCTAssertTrue(todoRepo.activeTasks.isEmpty)
        XCTAssertTrue(scheduler.scheduledCalls.isEmpty)

        // 3. 调度抛错 → 回滚任务，绝不保留幽灵任务
        struct MockScheduleError: LocalizedError {
            var errorDescription: String? { "模拟系统调度失败" }
        }
        scheduler.authState = .authorized
        scheduler.shouldThrowOnSchedule = MockScheduleError()
        let failed = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: "咖啡豆",
            dueDate: targetDate,
            confirmed: true,
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        if case .scheduleFailed = failed {} else {
            XCTFail("调度失败必须返回 scheduleFailed，实际：\(failed)")
        }
        todoRepo.loadActiveTasks()
        XCTAssertTrue(todoRepo.activeTasks.filter { !$0.deletedFlag }.isEmpty, "排程失败必须回滚删除任务")

        // 4. 正常确认创建
        scheduler.shouldThrowOnSchedule = nil
        let created = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: "咖啡豆",
            dueDate: targetDate,
            confirmed: true,
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        var createdTaskId: UUID?
        if case .applied(let rec, let rescheduled, _) = created {
            XCTAssertFalse(rescheduled)
            createdTaskId = rec.taskId
        } else {
            XCTFail("正常确认应创建成功，实际：\(created)")
        }
        XCTAssertEqual(scheduler.scheduledCalls.count, 1)

        // 5. 重复确认同一商品同一天 → 防止重复创建
        let dup = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: "咖啡豆 500g",
            dueDate: targetDate,
            confirmed: true,
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        if case .alreadyExists = dup {} else {
            XCTFail("同商品同日重复确认必须返回 alreadyExists，实际：\(dup)")
        }
        XCTAssertEqual(scheduler.scheduledCalls.count, 1)

        // 6. 同一商品不同日期且未确认改期 → 绝不静默改期
        let conflict = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: "咖啡豆",
            dueDate: anotherDate,
            confirmed: true,
            rescheduleConfirmed: false,
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        if case .conflictNeedsRescheduleConfirmation = conflict {} else {
            XCTFail("不同日期冲突必须拦截，实际：\(conflict)")
        }
        XCTAssertEqual(scheduler.scheduledCalls.count, 1)

        // 7. 显式取消 → 删除任务并取消系统通知（第 3 步失败回滚亦取消过 1 次，共 2 次）
        let cancelled = await ReceiptReplenishmentReminderService.cancelReminder(
            itemName: "咖啡豆",
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        if case .cancelled = cancelled {} else {
            XCTFail("取消应成功，实际：\(cancelled)")
        }
        XCTAssertEqual(scheduler.cancelledTaskIds.count, 2)
        XCTAssertEqual(scheduler.cancelledTaskIds.last, createdTaskId)
    }

    // MARK: - 6. 双端工具契约对拍

    func testChatAgentToolSchemaParityForReceiptParams() throws {
        let data = try JSONEncoder().encode(ChatAgentToolCatalog.allTools)
        let tools = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(tools.count, 6)

        let queryTool = try XCTUnwrap(tools.first { ($0["function"] as? [String: Any])?["name"] as? String == "query_life_data" })
        let queryProps = try XCTUnwrap(((queryTool["function"] as? [String: Any])?["parameters"] as? [String: Any])?["properties"] as? [String: Any])
        for key in ["item_keyword", "merchant", "account", "category", "analysis_focus", "compare_scope", "top_n"] {
            XCTAssertNotNil(queryProps[key], "query_life_data 缺少可选参数 \(key)")
        }

        let taskTool = try XCTUnwrap(tools.first { ($0["function"] as? [String: Any])?["name"] as? String == "manage_tasks" })
        let taskProps = try XCTUnwrap(((taskTool["function"] as? [String: Any])?["parameters"] as? [String: Any])?["properties"] as? [String: Any])
        for key in ["reminder_kind", "item_name", "reschedule_confirmed"] {
            XCTAssertNotNil(taskProps[key], "manage_tasks 缺少可选参数 \(key)")
        }

        let finTool = try XCTUnwrap(tools.first { ($0["function"] as? [String: Any])?["name"] as? String == "manage_finance" })
        let finProps = try XCTUnwrap(((finTool["function"] as? [String: Any])?["parameters"] as? [String: Any])?["properties"] as? [String: Any])
        let finActions = try XCTUnwrap((finProps["action"] as? [String: Any])?["enum"] as? [String])
        XCTAssertTrue(finActions.contains("manage_receipt_ai_preferences"))
        for key in ["alias_source", "alias_target", "transaction_id"] {
            XCTAssertNotNil(finProps[key], "manage_finance 缺少可选参数 \(key)")
        }
    }

    // MARK: - 7. P0-1 & P1-7：同票多行同款 + 0 元赠品合并与双视角归因

    func testSameReceiptMultipleRowsAndZeroYuanGiftMergeForPriceComparison() async throws {
        try resetStore()
        let cat = insertCategory(name: "生鲜")
        let card = insertAccount(name: "招商银行")
        let itemRepo = TransactionLineItemRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo)

        let d1 = makeDate(2026, 12, 1)
        let d2 = makeDate(2026, 12, 10)
        let now = makeDate(2026, 12, 15)

        // 第 1 次：1kg 原价 100 实付 100（¥100/kg）
        let tx1 = insertExpense(amount: "100.00", date: d1, note: "盒马", category: cat, account: card)
        // 第 2 次：同票两盒称重肥牛（0.48kg 实付 48 + 0.52kg 实付 42）+ 0 元赠品 0.25kg → 合计 1.25kg 实付 90（¥72/kg），原价合计 125
        let tx2 = insertExpense(amount: "90.00", date: d2, note: "盒马", category: cat, account: card)
        try ctx.save()

        try itemRepo.saveReceiptDetail(
            for: tx1.id, purchasedAt: d1,
            meta: TransactionReceiptMetaSnapshot(transactionId: tx1.id, merchant: "盒马", listTotal: 100, paidTotal: 100),
            items: [
                TransactionLineItemSnapshot(transactionId: tx1.id, rawName: "肥牛卷", normalizedName: "肥牛卷", brand: "盒马", merchant: "盒马", specText: "1kg", quantity: 1, listAmount: 100, paidAmount: 100, categoryId: cat.id, purchasedAt: d1),
                TransactionLineItemSnapshot(transactionId: tx1.id, rawName: "小葱", normalizedName: "小葱", merchant: "盒马", specText: "100g", quantity: 1, listAmount: 0, paidAmount: 0, categoryId: cat.id, purchasedAt: d1),
            ], postNotification: false
        )
        try itemRepo.saveReceiptDetail(
            for: tx2.id, purchasedAt: d2,
            meta: TransactionReceiptMetaSnapshot(transactionId: tx2.id, merchant: "盒马", listTotal: 125, discountTotal: 35, paidTotal: 90),
            items: [
                TransactionLineItemSnapshot(transactionId: tx2.id, sortOrder: 0, rawName: "肥牛卷", normalizedName: "肥牛卷", brand: "盒马", merchant: "盒马", specText: "480g", quantity: 1, listAmount: 60, paidAmount: 48, categoryId: cat.id, purchasedAt: d2),
                TransactionLineItemSnapshot(transactionId: tx2.id, sortOrder: 1, rawName: "肥牛卷", normalizedName: "肥牛卷", brand: "盒马", merchant: "盒马", specText: "520g", quantity: 1, listAmount: 65, paidAmount: 42, categoryId: cat.id, purchasedAt: d2),
                TransactionLineItemSnapshot(transactionId: tx2.id, sortOrder: 2, rawName: "肥牛卷", normalizedName: "肥牛卷", brand: "盒马", merchant: "盒马", specText: "250g", quantity: 1, listAmount: 0, paidAmount: 0, categoryId: cat.id, purchasedAt: d2),
            ], postNotification: false
        )

        let provider = LiveChatAgentLifeDataProvider(financeContext: ctx)
        CoreDataTestSupport.retain(provider)
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { now })
        let out = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "merge_gift_price",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"recent_30d","query_mode":"summary","item_keyword":"肥牛卷","analysis_focus":"item_price"}"#
        ))
        let json = try makeJSON(out.modelResultJSON)
        let groups = try XCTUnwrap(((json["receipt_analytics"] as? [String: Any])?["price_history"] as? [String: Any])?["variant_groups"] as? [[String: Any]])
        XCTAssertEqual(groups.count, 1)
        let comp = try XCTUnwrap(groups[0]["latest_comparison"] as? [String: Any])
        let latest = try XCTUnwrap(comp["latest"] as? [String: Any])
        XCTAssertEqual(latest["merged_line_count"] as? Int, 3, "同票两盒称重 + 0 元赠品必须先合并为 1 次购买")
        XCTAssertEqual(latest["includes_free_gift"] as? Bool, true)
        XCTAssertEqual(latest["paid_amount"] as? Double, 90.0)
        XCTAssertEqual(latest["unit_price_per_standard"] as? Double, 72.0, "90 元 / 1.25kg = 72 元/kg")
        XCTAssertEqual(comp["unit_price_diff_per_standard"] as? Double, -28.0)
        let attr = try XCTUnwrap(comp["price_change_attribution"] as? String)
        XCTAssertTrue(attr.contains("0 元赠品"), "实际归因文案：\(attr)")
        XCTAssertTrue(attr.contains("优惠/满减/赠品"), "实际归因文案：\(attr)")
    }

    // MARK: - 8. P0-5 & P1-6：履约杂费排除（保留垃圾袋白名单）+ 商家中英文别名 + 用户确认商品别名

    func testAncillaryFeesExcludedAndMerchantAndUserItemAliases() async throws {
        try resetStore()
        let cat = insertCategory(name: "超市")
        let card = insertAccount(name: "招商银行")
        let itemRepo = TransactionLineItemRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo)

        let prefStore = ReceiptAIUserPreferenceStore.makeInMemory()
        XCTAssertTrue(prefStore.saveAlias(from: "山姆鲜奶", to: "MM鲜牛奶"))

        let d1 = makeDate(2026, 12, 5)
        let d2 = makeDate(2026, 12, 12)
        let now = makeDate(2026, 12, 20)

        let tx1 = insertExpense(amount: "60.90", date: d1, note: "Sam's Club", category: cat, account: card)
        let tx2 = insertExpense(amount: "22.90", date: d2, note: "山姆会员店", category: cat, account: card)
        try ctx.save()

        try itemRepo.saveReceiptDetail(
            for: tx1.id, purchasedAt: d1,
            meta: TransactionReceiptMetaSnapshot(transactionId: tx1.id, merchant: "Sam's Club", listTotal: 60.90, paidTotal: 60.90),
            items: [
                TransactionLineItemSnapshot(transactionId: tx1.id, sortOrder: 0, rawName: "山姆鲜奶", normalizedName: "山姆鲜奶", merchant: "Sam's Club", specText: "2L", quantity: 1, listAmount: 22.90, paidAmount: 22.90, categoryId: cat.id, purchasedAt: d1),
                TransactionLineItemSnapshot(transactionId: tx1.id, sortOrder: 1, rawName: "垃圾袋", normalizedName: "垃圾袋", merchant: "Sam's Club", specText: "60只", quantity: 1, listAmount: 30.00, paidAmount: 30.00, categoryId: cat.id, purchasedAt: d1),
                TransactionLineItemSnapshot(transactionId: tx1.id, sortOrder: 2, rawName: "购物袋", normalizedName: "购物袋", merchant: "Sam's Club", specText: "1个", quantity: 1, listAmount: 2.00, paidAmount: 2.00, categoryId: cat.id, purchasedAt: d1),
                TransactionLineItemSnapshot(transactionId: tx1.id, sortOrder: 3, rawName: "配送费", normalizedName: "配送费", merchant: "Sam's Club", specText: "1次", quantity: 1, listAmount: 6.00, paidAmount: 6.00, categoryId: cat.id, purchasedAt: d1),
            ], postNotification: false
        )
        try itemRepo.saveReceiptDetail(
            for: tx2.id, purchasedAt: d2,
            meta: TransactionReceiptMetaSnapshot(transactionId: tx2.id, merchant: "山姆会员店", listTotal: 22.90, paidTotal: 22.90),
            items: [
                TransactionLineItemSnapshot(transactionId: tx2.id, sortOrder: 0, rawName: "MM鲜牛奶", normalizedName: "MM鲜牛奶", merchant: "山姆会员店", specText: "2L", quantity: 1, listAmount: 22.90, paidAmount: 22.90, categoryId: cat.id, purchasedAt: d2),
                TransactionLineItemSnapshot(transactionId: tx2.id, sortOrder: 1, rawName: "冰袋", normalizedName: "冰袋", merchant: "山姆会员店", specText: "1个", quantity: 1, listAmount: 0, paidAmount: 0, categoryId: cat.id, purchasedAt: d2),
            ], postNotification: false
        )

        let provider = LiveChatAgentLifeDataProvider(financeContext: ctx, preferenceStore: prefStore)
        CoreDataTestSupport.retain(provider)
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { now })

        // 搜中文「山姆」应同时命中 Sam's Club 与 山姆会员店；购物袋/配送费/冰袋排除出排行，垃圾袋保留
        let out = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_alias_struct",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"recent_30d","query_mode":"summary","merchant":"山姆","analysis_focus":"item_structure"}"#
        ))
        let json = try makeJSON(out.modelResultJSON)
        let structPayload = try XCTUnwrap((json["receipt_analytics"] as? [String: Any])?["structure"] as? [String: Any])
        XCTAssertEqual(structPayload["denominator_total_expense"] as? Double, 83.80)
        XCTAssertEqual(structPayload["excluded_ancillary_count"] as? Int, 3)
        XCTAssertEqual(structPayload["excluded_ancillary_paid"] as? Double, 8.0)

        let topItems = try XCTUnwrap(structPayload["top_items"] as? [[String: Any]])
        let topNames = topItems.compactMap { $0["name"] as? String }
        XCTAssertTrue(topNames.contains("垃圾袋"), "垃圾袋属于真实消耗品白名单，不能误判为杂费")
        XCTAssertFalse(topNames.contains("购物袋"))
        XCTAssertFalse(topNames.contains("配送费"))
        let milk = try XCTUnwrap(topItems.first { ($0["name"] as? String)?.contains("鲜牛奶") == true })
        XCTAssertEqual(milk["purchase_count"] as? Int, 2, "用户确认别名后，山姆鲜奶与 MM鲜牛奶 必须合并为 2 次")

        // 单笔回查仍能看到购物袋与配送费（带 is_ancillary_fee=true）
        let detailOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_single_detail",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12-05","query_mode":"list","merchant":"山姆","analysis_focus":"receipt_items"}"#
        ))
        let detailJSON = try makeJSON(detailOut.modelResultJSON)
        let receipts = try XCTUnwrap((detailJSON["receipt_analytics"] as? [String: Any])?["receipts"] as? [[String: Any]])
        let items = try XCTUnwrap(receipts.first?["line_items"] as? [[String: Any]])
        let bag = try XCTUnwrap(items.first { ($0["name"] as? String) == "购物袋" })
        XCTAssertEqual(bag["is_ancillary_fee"] as? Bool, true)

        // 写工具 manage_receipt_ai_preferences 验证
        let prefOut = ChatAgentLocalWriteAdapter.handleManageReceiptAIPreferences(
            args: ["sub_action": "save_alias", "alias_source": "瑞幸拿铁", "alias_target": "生椰拿铁"],
            store: prefStore
        )
        XCTAssertEqual((try makeJSON(prefOut.modelResultJSON))["status"] as? String, "applied")
        XCTAssertEqual(prefStore.allAliases()["瑞幸拿铁"], "生椰拿铁")
    }

    // MARK: - 9. P0-2 & P0-3 & P1-10：过期补货窗、历史囤货剔除、默认 09:00 与拒绝过去时间

    func testOverdueReplenishmentHistoricalStockpilingAndDefaultDaytimeReminder() async throws {
        try resetStore()
        let todoRepo = TodoRepository(context: ctx)
        let scheduler = StubReplenishmentScheduler()
        CoreDataTestSupport.retain(todoRepo)

        // 历史购买间隔：7, 7, 42（第 3 段为历史囤货）, 7 → 正常中位数 14？不，[7, 7, 7, 42] 排序后中位数 7，此处故意放 [7, 45, 7]
        let now = makeDate(2026, 12, 30, 12, 0)
        let d1 = makeDate(2026, 9, 1)
        let d2 = makeDate(2026, 9, 8)
        let d3 = makeDate(2026, 10, 23) // 间隔 45 天（历史囤货）
        let d4 = makeDate(2026, 10, 30) // 间隔 7 天，距今 61 天（早已过期）

        let makeTx: (Date, Double) -> ReceiptLedgerTransaction = { dt, qty in
            let txId = UUID()
            return ReceiptLedgerTransaction(
                transactionId: txId, date: dt, merchant: "山姆", note: nil, remark: nil,
                categoryName: "食品", parentCategoryName: nil, accountName: nil, projectName: nil,
                tags: [], grossAmount: Decimal(50 * qty), refundedAmount: 0, allocationModeRaw: "exact",
                shippingFee: 0, discountTotal: 0, metaResidualAmount: 0,
                lineItems: [
                    ReceiptLedgerItem(
                        id: UUID(), transactionId: txId, rawName: "纸巾", normalizedName: "纸巾",
                        brand: nil, merchant: "山姆", specText: "10包", standardAmount: 10 * qty, standardUnit: "pcs",
                        displayUnitWord: "包", quantity: qty, listAmount: Decimal(50 * qty), paidAmount: Decimal(50 * qty),
                        categoryId: nil, categoryName: "食品", attributeTags: [], needsReview: false, reviewHint: nil, purchasedAt: dt
                    ),
                ]
            )
        }
        let freq = ReceiptLineItemAnalyticsEngine.analyzeFrequency(
            transactions: [makeTx(d1, 1), makeTx(d2, 3), makeTx(d3, 1), makeTx(d4, 1)],
            filter: ReceiptQueryFilter(),
            itemKeyword: "纸巾"
        )
        let suggestion = ReceiptLineItemAnalyticsEngine.suggestReplenishment(frequency: freq, now: now)
        XCTAssertTrue(suggestion.hasHistoricalStockpilingInterval)
        XCTAssertEqual(suggestion.adjustedMedianIntervalDays, 7.0)
        XCTAssertTrue(suggestion.isOverdueWindow)
        XCTAssertGreaterThan(suggestion.overdueDays, 0)
        XCTAssertNil(suggestion.suggestedRestockDate, "预期窗口已过期时不应直接推荐过去日期")

        // 拒绝过去日期创建补货提醒
        let pastDate = makeDate(2026, 12, 20, 9, 0)
        let pastRes = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: "纸巾",
            dueDate: pastDate,
            confirmed: true,
            now: now,
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        if case .pastDateRejected = pastRes {} else {
            XCTFail("过去时间必须被拒绝，实际：\(pastRes)")
        }

        // 未指定具体钟点（传入 00:00）→ 默认设为当天上午 09:00
        let futureMidnight = makeDate(2027, 1, 5, 0, 0)
        let morningRes = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: "纸巾",
            dueDate: futureMidnight,
            confirmed: true,
            hasExplicitClockTime: false,
            now: now,
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        if case .applied(let rec, _, let summary) = morningRes {
            let hour = Calendar.current.component(.hour, from: rec.dueDate ?? futureMidnight)
            XCTAssertEqual(hour, 9, "未指定具体钟点应默认设为上午 09:00")
            XCTAssertTrue(summary.contains("09:00"))
        } else {
            XCTFail("应创建成功并默认 09:00，实际：\(morningRes)")
        }
    }

    // MARK: - 10. P1-8 & P1-9 & P1-11：跨月退款归回原月、自动摘要、买过新货完成/顺延闭环

    func testCrossMonthRefundAttributionAutoSummaryAndFulfilledReminderRollover() async throws {
        try resetStore()
        let cat = insertCategory(name: "超市")
        let card = insertAccount(name: "招商银行")
        let itemRepo = TransactionLineItemRepository(context: ctx)
        let todoRepo = TodoRepository(context: ctx)
        let scheduler = StubReplenishmentScheduler()
        CoreDataTestSupport.retain(itemRepo, todoRepo)

        // 11 月支出 200，12 月退 50（关联 11 月原单）
        let novTx = insertExpense(amount: "200.00", date: makeDate(2026, 11, 28), note: "盒马", category: cat, account: card)
        insertRefund(amount: "50.00", date: makeDate(2026, 12, 2), original: novTx, category: cat, account: card)
        // 12 月新支出 100（无退款）
        let decTx = insertExpense(amount: "100.00", date: makeDate(2026, 12, 10), note: "山姆", category: cat, account: card)
        try ctx.save()

        try itemRepo.saveReceiptDetail(
            for: decTx.id, purchasedAt: makeDate(2026, 12, 10),
            meta: TransactionReceiptMetaSnapshot(transactionId: decTx.id, merchant: "山姆", listTotal: 100, paidTotal: 100),
            items: [
                TransactionLineItemSnapshot(transactionId: decTx.id, sortOrder: 0, rawName: "咖啡豆", normalizedName: "咖啡豆", merchant: "山姆", specText: "1kg", quantity: 1, listAmount: 60, paidAmount: 60, categoryId: cat.id, purchasedAt: makeDate(2026, 12, 10)),
                TransactionLineItemSnapshot(transactionId: decTx.id, sortOrder: 1, rawName: "牛奶", normalizedName: "牛奶", merchant: "山姆", specText: "2L", quantity: 1, listAmount: 40, paidAmount: 40, categoryId: cat.id, purchasedAt: makeDate(2026, 12, 10)),
            ], postNotification: false
        )

        let now = makeDate(2026, 12, 15)
        let provider = LiveChatAgentLifeDataProvider(financeContext: ctx)
        CoreDataTestSupport.retain(provider)

        // 不传 analysis_focus，也应自动附带 receipt_auto_summary，且 12 月支出不被 11 月关联退款错扣
        let dispatcher = ChatAgentLocalToolDispatcher(
            dataProvider: provider,
            nowProvider: { now },
            fulfilledReminderChecker: { names, _, _ in
                if names.contains("咖啡豆") {
                    return [FulfilledReplenishmentMatch(
                        existingReminder: ReplenishmentReminderRecord(taskId: UUID(), title: "补货咖啡豆", itemKey: "b:_::n:咖啡豆::q:", dueDate: now, reminderDate: now),
                        purchasedItemName: "咖啡豆",
                        purchasedAt: now,
                        promptMessage: "检测到已买咖啡豆"
                    )]
                }
                return []
            }
        )
        let decOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "dec_cross_month_refund",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12","query_mode":"summary"}"#
        ))
        let decJSON = try makeJSON(decOut.modelResultJSON)
        XCTAssertEqual(decJSON["expense_total"] as? Double, 100.0, "上月原单的关联退款不得错扣本月支出")
        XCTAssertEqual(decJSON["refund_total"] as? Double, 0.0)
        XCTAssertNotNil(decJSON["cross_month_refunds_attributed_to_original_month"])
        let autoSummary = try XCTUnwrap(decJSON["receipt_auto_summary"] as? [String: Any])
        XCTAssertNotNil(autoSummary["top_items"])

        // 11 月查询时，50 元关联退款正确归回 11 月（200 - 50 = 150）
        let novOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "nov_cross_month_refund",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-11","query_mode":"summary"}"#
        ))
        let novJSON = try makeJSON(novOut.modelResultJSON)
        XCTAssertEqual(novJSON["expense_total"] as? Double, 150.0)

        // 买过新货后检测活跃提醒 + 确认顺延闭环
        let oldDue = makeDate(2026, 12, 20, 9, 0)
        let nextDue = makeDate(2027, 1, 10, 9, 0)
        _ = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: "咖啡豆", dueDate: oldDue, confirmed: true, now: now, todoRepo: todoRepo, scheduler: scheduler
        )
        let matches = ReceiptReplenishmentReminderService.detectFulfilledReminders(
            forPurchasedItems: ["咖啡豆"], purchasedAt: now, todoRepo: todoRepo
        )
        XCTAssertEqual(matches.count, 1)

        let rollover = await ReceiptReplenishmentReminderService.completeOrRolloverReminder(
            itemName: "咖啡豆", nextDueDate: nextDue, confirmed: true, now: now, todoRepo: todoRepo, scheduler: scheduler
        )
        if case .completed(_, let nextRec, _) = rollover {
            XCTAssertNotNil(nextRec)
            XCTAssertEqual(nextRec?.dueDate.map { Calendar.current.component(.day, from: $0) }, 10)
        } else {
            XCTFail("顺延闭环应成功，实际：\(rollover)")
        }
    }

    // MARK: - 11. P2-12：英制单位、多币种隔离、单票隐私排除与多设备提醒重排

    func testImperialUnitsCurrencyIsolationPrivacyExclusionAndMultiDeviceSync() async throws {
        try resetStore()
        // 英制换算
        let lbSpec = ReceiptSpecUnitCalculator.parseSpec("1.5lb", quantity: 1)
        XCTAssertEqual(lbSpec?.standardUnit, "g")
        XCTAssertEqual(lbSpec?.standardAmount ?? 0, 680.39, accuracy: 0.5)
        let flOzSpec = ReceiptSpecUnitCalculator.parseSpec("12 fl oz", quantity: 2)
        XCTAssertEqual(flOzSpec?.standardUnit, "ml")
        XCTAssertEqual(flOzSpec?.standardAmount ?? 0, 709.76, accuracy: 0.5)

        // 跨币种比价拒绝
        let d1 = makeDate(2026, 11, 1)
        let d2 = makeDate(2026, 12, 1)
        let makeCurrTx: (Date, String, String) -> ReceiptLedgerTransaction = { dt, currency, merchant in
            let id = UUID()
            return ReceiptLedgerTransaction(
                transactionId: id, date: dt, merchant: merchant, note: nil, remark: nil,
                categoryName: "购物", parentCategoryName: nil, accountName: nil, projectName: nil,
                tags: [], grossAmount: 100, refundedAmount: 0, allocationModeRaw: "exact",
                shippingFee: 0, discountTotal: 0, metaResidualAmount: 0,
                lineItems: [
                    ReceiptLedgerItem(
                        id: UUID(), transactionId: id, rawName: "咖啡豆", normalizedName: "咖啡豆",
                        brand: nil, merchant: merchant, specText: "1kg", standardAmount: 1000, standardUnit: "g",
                        displayUnitWord: "kg", quantity: 1, listAmount: 100, paidAmount: 100,
                        categoryId: nil, categoryName: "购物", attributeTags: [], needsReview: false, reviewHint: nil,
                        purchasedAt: dt, currencyCode: currency
                    ),
                ]
            )
        }
        let mixedPrice = ReceiptLineItemAnalyticsEngine.analyzePriceHistory(
            transactions: [makeCurrTx(d1, "CNY", "山姆"), makeCurrTx(d2, "USD", "Costco USD")],
            filter: ReceiptQueryFilter(),
            itemKeyword: "咖啡豆"
        )
        let mixedComp = try XCTUnwrap(mixedPrice.variantGroups.first?.latestComparison)
        XCTAssertFalse(mixedComp.unitPriceComparable)
        XCTAssertNil(mixedComp.unitPriceChangePercent)
        XCTAssertTrue(mixedComp.incomparableReason?.contains("币种") == true)

        // 单张敏感小票隐私排除：保留主账单金额不破坏财务总额，但清空明细
        let cat = insertCategory(name: "超市")
        let card = insertAccount(name: "招商银行")
        let itemRepo = TransactionLineItemRepository(context: ctx)
        let todoRepo = TodoRepository(context: ctx)
        let scheduler = StubReplenishmentScheduler()
        CoreDataTestSupport.retain(itemRepo, todoRepo)

        let privTx = insertExpense(amount: "120.00", date: d2, note: "山姆", category: cat, account: card)
        try ctx.save()
        try itemRepo.saveReceiptDetail(
            for: privTx.id, purchasedAt: d2,
            meta: TransactionReceiptMetaSnapshot(transactionId: privTx.id, merchant: "山姆", listTotal: 120, paidTotal: 120),
            items: [
                TransactionLineItemSnapshot(transactionId: privTx.id, sortOrder: 0, rawName: "私密药品A", normalizedName: "私密药品A", specText: "1盒", quantity: 1, listAmount: 60, paidAmount: 60, categoryId: cat.id, purchasedAt: d2),
                TransactionLineItemSnapshot(transactionId: privTx.id, sortOrder: 1, rawName: "私密药品B", normalizedName: "私密药品B", specText: "1盒", quantity: 1, listAmount: 60, paidAmount: 60, categoryId: cat.id, purchasedAt: d2),
            ], postNotification: false
        )
        let prefStore = ReceiptAIUserPreferenceStore.makeInMemory()
        prefStore.setExcluded(true, for: privTx.id)

        let provider = LiveChatAgentLifeDataProvider(financeContext: ctx, preferenceStore: prefStore)
        CoreDataTestSupport.retain(provider)
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { self.makeDate(2026, 12, 10) })
        let privOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "priv_exclude",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12","query_mode":"summary","analysis_focus":"receipt_items"}"#
        ))
        let privJSON = try makeJSON(privOut.modelResultJSON)
        XCTAssertEqual(privJSON["expense_total"] as? Double, 120.0, "排除明细后主账单金额仍必须保留")
        XCTAssertEqual(privJSON["excluded_receipt_count"] as? Int, 1)
        XCTAssertFalse(privOut.modelResultJSON.contains("私密药品A"))

        // 多设备同步后本地通知自动重排与清理
        let futureDate = makeDate(2027, 2, 1, 9, 0)
        let activeTask = try todoRepo.createTask(
            title: "补货牛奶",
            description: "\(ReceiptReplenishmentReminderService.markerTag(for: "b:_::n:牛奶::q:"))",
            dueDate: futureDate,
            reminders: nil
        )
        let staleTask = try todoRepo.createTask(
            title: "补货旧物",
            description: "\(ReceiptReplenishmentReminderService.markerTag(for: "b:_::n:旧物::q:"))",
            dueDate: makeDate(2026, 11, 1, 9, 0),
            reminders: nil
        )
        let syncSummary = await ReceiptReplenishmentReminderService.syncLocalNotificationsForAllReminders(
            todoRepo: todoRepo,
            scheduler: scheduler,
            now: makeDate(2026, 12, 10)
        )
        XCTAssertEqual(syncSummary.scheduledCount, 1)
        XCTAssertEqual(syncSummary.cancelledCount, 1)
        XCTAssertTrue(scheduler.scheduledCalls.contains { $0.taskId == activeTask.id })
        XCTAssertTrue(scheduler.cancelledTaskIds.contains(staleTask.id))
    }

    // MARK: - 12. P0-4：单件带规格包装放行 vs 普通无规格单品排除

    func testSinglePackagedItemAcceptedWhilePlainCoffeeStillExcluded() {
        let packaged = HoloVisionReceiptDetail(
            merchant: "山姆会员店",
            listTotal: 89,
            shippingFee: 0,
            discountTotal: 0,
            paidTotal: 89,
            allocationMode: "exact",
            residualAmount: 0,
            warningReason: nil,
            items: [
                HoloVisionReceiptLineItem(
                    index: 0,
                    rawName: "精品咖啡豆",
                    normalizedName: "精品咖啡豆",
                    brand: nil,
                    specText: "500g",
                    standardAmount: 500,
                    standardUnit: "g",
                    quantity: 1,
                    listAmount: 89,
                    paidAmount: 89,
                    unitPricePerStandard: 178,
                    unitPriceLabel: "¥178.00/kg",
                    categoryCandidate: "食品",
                    normalizedCategoryCandidate: "食品",
                    semanticCategoryHint: nil,
                    attributeTags: [],
                    needsReview: false,
                    reviewHint: nil
                ),
            ]
        )
        XCTAssertTrue(ReceiptLineItemAttachmentService.acceptsDetail(packaged), "单件但有可换算重量规格的包装商品应放行")

        let plainCoffee = HoloVisionReceiptDetail(
            merchant: "瑞幸咖啡",
            listTotal: 19.9,
            shippingFee: 0,
            discountTotal: 0,
            paidTotal: 19.9,
            allocationMode: "exact",
            residualAmount: 0,
            warningReason: nil,
            items: [
                HoloVisionReceiptLineItem(
                    index: 0,
                    rawName: "生椰拿铁",
                    normalizedName: "生椰拿铁",
                    brand: nil,
                    specText: nil,
                    standardAmount: nil,
                    standardUnit: nil,
                    quantity: 1,
                    listAmount: 19.9,
                    paidAmount: 19.9,
                    unitPricePerStandard: nil,
                    unitPriceLabel: nil,
                    categoryCandidate: "饮品",
                    normalizedCategoryCandidate: "饮品",
                    semanticCategoryHint: nil,
                    attributeTags: [],
                    needsReview: false,
                    reviewHint: nil
                ),
            ]
        )
        XCTAssertFalse(ReceiptLineItemAttachmentService.acceptsDetail(plainCoffee), "普通无规格单品应继续排除")
    }

    // MARK: - 13. AI 记账记忆：同款商品分组归集、来源区分、旧数据兼容与隔离清空

    func testAliasPreferenceStoreGroupingSourceMetadataAndIsolatedClear() {
        final class Box { var map: [String: String] = [:] }
        let backing = Box()
        let store = ReceiptAIUserPreferenceStore(
            getter: { backing.map[$0] },
            setter: { backing.map[$0] = $1 }
        )
        CoreDataTestSupport.retain(store)

        // 模拟存量老数据（只有 aliases 映射字典，无 meta 元数据）
        backing.map[ReceiptAIUserPreferenceStore.itemAliasesKey] = #"{"旧山姆奶":"MM鲜牛奶"}"#
        let legacyGroups = store.groupedAliases()
        XCTAssertEqual(legacyGroups.count, 1)
        XCTAssertEqual(legacyGroups[0].canonicalName, "MM鲜牛奶")
        XCTAssertEqual(legacyGroups[0].entries.first?.source, .chatAI)
        XCTAssertEqual(legacyGroups[0].entries.first?.displaySource, "旧山姆奶")

        // 新增对话记住 & 手动添加（验证保留大小写与多对一分组）
        XCTAssertTrue(store.saveAlias(from: "Member's Mark 鲜奶", to: "MM鲜牛奶", source: .chatAI))
        XCTAssertTrue(store.saveAlias(from: "盒马原切肥牛", to: "肥牛卷", source: .manual))
        XCTAssertEqual(store.totalAliasCount(), 3)

        let grouped = store.groupedAliases()
        XCTAssertEqual(grouped.count, 2)
        let milkGroup = grouped.first { $0.canonicalName == "MM鲜牛奶" }
        XCTAssertEqual(milkGroup?.entries.count, 2)
        XCTAssertTrue(milkGroup?.entries.contains { $0.displaySource == "Member's Mark 鲜奶" && $0.source == .chatAI } == true)
        let beefGroup = grouped.first { $0.canonicalName == "肥牛卷" }
        XCTAssertEqual(beefGroup?.entries.first?.source, .manual)

        // 同票隐私排除与别名存储隔离
        let excludedId = UUID()
        store.setExcluded(true, for: excludedId)
        XCTAssertTrue(store.removeAlias(for: "盒马原切肥牛"))
        XCTAssertEqual(store.totalAliasCount(), 2)
        XCTAssertTrue(store.isExcluded(excludedId))

        // 仅清空同款商品别名，绝不影响隐私排除清单
        store.removeAllAliases()
        XCTAssertEqual(store.totalAliasCount(), 0)
        XCTAssertTrue(store.groupedAliases().isEmpty)
        XCTAssertTrue(store.isExcluded(excludedId))
    }

    // MARK: - 14. 05 图回归：同日同店两张票、双账户、重启追问、单票锁定 vs 歧义先选不合并

    func testSameDaySameStoreTwoReceiptsDifferentAccountsDisambiguationAndSingleLock() async throws {
        try resetStore()
        let cat = insertCategory(name: "超市")
        let personalCard = insertAccount(name: "个人卡", isDefault: true)
        let familyBook = insertAccount(name: "家庭账本", isDefault: false)
        let itemRepo = TransactionLineItemRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo)

        let d1 = makeDate(2026, 12, 19, 14, 0)
        let d2 = makeDate(2026, 12, 19, 18, 30)
        let d3 = makeDate(2026, 12, 19, 20, 0)
        let now = makeDate(2026, 12, 20, 10, 0)

        let samsBig = insertExpense(amount: "815.32", date: d1, note: "山姆会员店", category: cat, account: personalCard)
        let samsSmall = insertExpense(amount: "129.90", date: d2, note: "山姆会员店", category: cat, account: familyBook)
        let samsNoDetail = insertExpense(amount: "55.00", date: d3, note: "山姆会员店", category: cat, account: personalCard)
        try ctx.save()

        let others: [(String, String)] = [
            ("鸡蛋", "55.00"), ("酸奶", "52.00"), ("苹果", "49.52"),
            ("抽纸", "48.00"), ("吐司", "46.00"), ("虾仁", "45.00"),
            ("蓝莓", "44.00"), ("黄油", "43.00"), ("苏打水", "42.00"),
        ]
        var bigItems: [TransactionLineItemSnapshot] = [
            TransactionLineItemSnapshot(transactionId: samsBig.id, sortOrder: 0, rawName: "肥牛卷", normalizedName: "肥牛卷", merchant: "山姆", specText: "1.5kg", quantity: 1, listAmount: Decimal(string: "138.00")!, paidAmount: Decimal(string: "138.00")!, categoryId: cat.id, purchasedAt: d1),
            TransactionLineItemSnapshot(transactionId: samsBig.id, sortOrder: 1, rawName: "咖啡豆", normalizedName: "咖啡豆", merchant: "山姆", specText: "1kg", quantity: 1, listAmount: Decimal(string: "129.90")!, paidAmount: Decimal(string: "129.90")!, categoryId: cat.id, purchasedAt: d1),
            TransactionLineItemSnapshot(transactionId: samsBig.id, sortOrder: 2, rawName: "奶粉", normalizedName: "奶粉", merchant: "山姆", specText: "900g", quantity: 1, listAmount: Decimal(string: "122.90")!, paidAmount: Decimal(string: "122.90")!, categoryId: cat.id, purchasedAt: d1),
        ]
        for (idx, pair) in others.enumerated() {
            bigItems.append(TransactionLineItemSnapshot(
                transactionId: samsBig.id, sortOrder: idx + 3, rawName: pair.0, normalizedName: pair.0,
                merchant: "山姆", specText: "1份", quantity: 1,
                listAmount: Decimal(string: pair.1)!, paidAmount: Decimal(string: pair.1)!,
                categoryId: cat.id, purchasedAt: d1
            ))
        }
        try itemRepo.saveReceiptDetail(
            for: samsBig.id, purchasedAt: d1,
            meta: TransactionReceiptMetaSnapshot(transactionId: samsBig.id, merchant: "山姆会员店", listTotal: Decimal(string: "815.32")!, paidTotal: Decimal(string: "815.32")!),
            items: bigItems, postNotification: false
        )
        try itemRepo.saveReceiptDetail(
            for: samsSmall.id, purchasedAt: d2,
            meta: TransactionReceiptMetaSnapshot(transactionId: samsSmall.id, merchant: "山姆会员店", listTotal: Decimal(string: "129.90")!, paidTotal: Decimal(string: "129.90")!),
            items: [
                TransactionLineItemSnapshot(transactionId: samsSmall.id, sortOrder: 0, rawName: "咖啡豆", normalizedName: "咖啡豆", merchant: "山姆", specText: "1kg", quantity: 1, listAmount: Decimal(string: "129.90")!, paidAmount: Decimal(string: "129.90")!, categoryId: cat.id, purchasedAt: d2),
            ], postNotification: false
        )

        // 模拟重启：全新构建 provider / dispatcher
        let restartedProvider = LiveChatAgentLifeDataProvider(financeContext: ctx)
        CoreDataTestSupport.retain(restartedProvider)
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: restartedProvider, nowProvider: { now })

        // 1. 指代「山姆这单」且未传 transaction_id -> 命中 3 张，严禁默认合并，先返回候选
        let ambigOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_ambig",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12-19","query_mode":"summary","merchant":"山姆","receipt_scope":"single","analysis_focus":"item_structure","top_n":3}"#
        ))
        let ambigJSON = try makeJSON(ambigOut.modelResultJSON)
        XCTAssertEqual(ambigJSON["status"] as? String, "needs_disambiguation")
        XCTAssertEqual(ambigJSON["needs_receipt_disambiguation"] as? Bool, true)
        XCTAssertEqual(ambigJSON["receipt_scope_resolved"] as? String, "ambiguous_single_receipt")
        let candidates = try XCTUnwrap(ambigJSON["candidate_receipts"] as? [[String: Any]])
        XCTAssertEqual(candidates.count, 3)
        XCTAssertNil(ambigJSON["receipt_analytics"], "歧义时严禁输出合并后的单品结构")

        // 2. 用户选定 815.32 那张 -> 传 transaction_id 跨重启精准锁定（即便 time_scope 传默认的 today）
        let lockedOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_locked",
            name: "query_life_data",
            arguments: "{\"domain\":\"finance\",\"time_scope\":\"today\",\"query_mode\":\"summary\",\"transaction_id\":\"\(samsBig.id.uuidString)\",\"analysis_focus\":\"item_structure\",\"top_n\":3}"
        ))
        let lockedJSON = try makeJSON(lockedOut.modelResultJSON)
        XCTAssertEqual(lockedJSON["receipt_scope_resolved"] as? String, "single_receipt")
        XCTAssertEqual(lockedJSON["resolved_transaction_id"] as? String, samsBig.id.uuidString)
        XCTAssertEqual(lockedJSON["expense_total"] as? Double, 815.32)
        let structure = try XCTUnwrap((lockedJSON["receipt_analytics"] as? [String: Any])?["structure"] as? [String: Any])
        XCTAssertEqual(structure["denominator_total_expense"] as? Double, 815.32)
        XCTAssertEqual(structure["top3_paid_total"] as? Double, 390.80)
        XCTAssertEqual(structure["top3_share_of_scoped_expense_percent"] as? Double, 47.93)
        XCTAssertEqual(structure["remaining_line_count"] as? Int, 9)
        XCTAssertEqual(structure["remaining_items_count"] as? Double, 9.0)
        XCTAssertEqual(structure["remaining_items_paid_total"] as? Double, 424.52)

        // 3. 锁定无明细单票 -> 诚实返回无明细覆盖范围
        let noDetailOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_no_detail",
            name: "query_life_data",
            arguments: "{\"domain\":\"finance\",\"time_scope\":\"today\",\"query_mode\":\"list\",\"transaction_id\":\"\(samsNoDetail.id.uuidString)\",\"analysis_focus\":\"receipt_items\"}"
        ))
        let noDetailJSON = try makeJSON(noDetailOut.modelResultJSON)
        XCTAssertEqual(noDetailJSON["has_receipt_line_items"] as? Bool, false)
        let noDetailCov = try XCTUnwrap(noDetailJSON["receipt_coverage"] as? [String: Any])
        XCTAssertEqual(noDetailCov["transactions_without_line_items"] as? Int, 1)

        // 4. 多单汇总仍可用（receipt_scope: aggregate）
        let aggOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_agg",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12-19","query_mode":"summary","merchant":"山姆","receipt_scope":"aggregate","analysis_focus":"item_structure"}"#
        ))
        let aggJSON = try makeJSON(aggOut.modelResultJSON)
        XCTAssertEqual(aggJSON["receipt_scope_resolved"] as? String, "multi_receipt")
        XCTAssertEqual(aggJSON["expense_total"] as? Double, 1000.22)

        // 5. 不存在 ID -> 诚实返回 not_found，不回落合并
        let missingIdOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_missing_id",
            name: "query_life_data",
            arguments: "{\"domain\":\"finance\",\"time_scope\":\"all\",\"query_mode\":\"summary\",\"transaction_id\":\"\(UUID().uuidString)\",\"analysis_focus\":\"item_structure\"}"
        ))
        XCTAssertEqual((try makeJSON(missingIdOut.modelResultJSON))["status"] as? String, "not_found")

        // 6. 模型误把商家名「山姆」填进 account（且账本里无匹配账户/项目）-> 自动回落为商家筛选并拦截歧义
        let wrongAccountOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_wrong_account",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"2026-12-19","query_mode":"summary","account":"山姆","receipt_scope":"single","analysis_focus":"item_structure","top_n":3}"#
        ))
        let wrongAccountJSON = try makeJSON(wrongAccountOut.modelResultJSON)
        XCTAssertEqual(wrongAccountJSON["status"] as? String, "needs_disambiguation")
        XCTAssertEqual(wrongAccountJSON["candidate_count"] as? Int, 3)

        // 7. receipt_items + transaction_id 也同步附带 structure（确保单票 Top3 确定性可用）
        let receiptItemsLockedOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "sams_items_locked",
            name: "query_life_data",
            arguments: "{\"domain\":\"finance\",\"time_scope\":\"today\",\"query_mode\":\"list\",\"transaction_id\":\"\(samsBig.id.uuidString)\",\"analysis_focus\":\"receipt_items\",\"top_n\":3}"
        ))
        let receiptItemsLockedJSON = try makeJSON(receiptItemsLockedOut.modelResultJSON)
        let lockedStruct = try XCTUnwrap((receiptItemsLockedJSON["receipt_analytics"] as? [String: Any])?["structure"] as? [String: Any])
        XCTAssertEqual(lockedStruct["top3_paid_total"] as? Double, 390.80)
        XCTAssertEqual(lockedStruct["remaining_items_paid_total"] as? Double, 424.52)
    }

    // MARK: - 15. 06 图回归：摘要隐私脱敏 + 整单截断不劈裂边界小票

    func testSnapshotPrivacySanitizationAndWholeReceiptTruncation() throws {
        try resetStore()
        let cat = insertCategory(name: "超市")
        let acc = insertAccount(name: "现金")
        let sensitiveTx = insertExpense(
            amount: "128.00",
            date: makeDate(2026, 12, 18),
            note: "山姆会员店 会员号:VIP88889999 交易单号:2026121899001122 https://qr.example.com/abc",
            category: cat,
            account: acc
        )
        let excerpt = HoloDefaultFinanceDataSource.sampleExcerpt(for: sensitiveTx)
        XCTAssertFalse(excerpt.contains("VIP88889999"))
        XCTAssertFalse(excerpt.contains("2026121899001122"))
        XCTAssertFalse(excerpt.contains("qr.example.com"))
        XCTAssertTrue(excerpt.contains("[已脱敏]"))

        // 整单截断：最新单 3 行 + 第二单 3 行 + 最老单 3 行，cap=5 时只保留完整最新单（3 行），绝不劈裂第二单
        func makeRow(txId: String, itemIdx: Int, date: Date) -> HoloQueryRow {
            HoloQueryRow(
                id: "\(txId)-\(itemIdx)",
                occurredAt: date,
                fields: ["transactionId": .text(txId)],
                excerpt: ""
            )
        }
        let sortedRows = [
            makeRow(txId: "tx-1", itemIdx: 0, date: makeDate(2026, 12, 20, 12, 0)),
            makeRow(txId: "tx-1", itemIdx: 1, date: makeDate(2026, 12, 20, 12, 0)),
            makeRow(txId: "tx-1", itemIdx: 2, date: makeDate(2026, 12, 20, 12, 0)),
            makeRow(txId: "tx-2", itemIdx: 0, date: makeDate(2026, 12, 19, 12, 0)),
            makeRow(txId: "tx-2", itemIdx: 1, date: makeDate(2026, 12, 19, 12, 0)),
            makeRow(txId: "tx-2", itemIdx: 2, date: makeDate(2026, 12, 19, 12, 0)),
            makeRow(txId: "tx-3", itemIdx: 0, date: makeDate(2026, 12, 18, 12, 0)),
        ]
        let kept = HoloCloudAnalysisSnapshotBuilder.truncateLineItemRowsPreservingWholeTransactions(sortedRows, cap: 5)
        XCTAssertEqual(kept.count, 3, "cap=5 时不能把 tx-2 劈成 2 行，应整单保留 tx-1 的 3 行")
        XCTAssertTrue(kept.allSatisfy { row in
            if case .text(let tid) = row.fields["transactionId"] { return tid == "tx-1" }
            return false
        })
    }

    // MARK: - 16. 07 图回归：11/21、12/05、12/19 跨年频率与建议（不误报历史囤货）+ 追问上下文恢复

    func testCoffeeBeanCrossYearExactDatesAndHistoryContextRestoration() async throws {
        try resetStore()
        let cat = insertCategory(name: "超市")
        let card = insertAccount(name: "信用卡")
        let itemRepo = TransactionLineItemRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo)

        let d1 = makeDate(2026, 11, 21, 10, 0)
        let d2 = makeDate(2026, 12, 5, 11, 0)
        let d3 = makeDate(2026, 12, 19, 14, 0)
        let now = makeDate(2026, 12, 20, 9, 0)

        let t1 = insertExpense(amount: "259.80", date: d1, note: "山姆", category: cat, account: card)
        let t2 = insertExpense(amount: "129.90", date: d2, note: "山姆", category: cat, account: card)
        let t3 = insertExpense(amount: "129.90", date: d3, note: "山姆", category: cat, account: card)
        try ctx.save()

        for (tx, date, qty, paid) in [(t1, d1, 2.0, "259.80"), (t2, d2, 1.0, "129.90"), (t3, d3, 1.0, "129.90")] {
            try itemRepo.saveReceiptDetail(
                for: tx.id, purchasedAt: date,
                meta: TransactionReceiptMetaSnapshot(transactionId: tx.id, merchant: "山姆", listTotal: Decimal(string: paid)!, paidTotal: Decimal(string: paid)!),
                items: [
                    TransactionLineItemSnapshot(
                        transactionId: tx.id, rawName: "意式咖啡豆", normalizedName: "咖啡豆",
                        brand: "MM", merchant: "山姆", specText: "1kg/袋", quantity: qty,
                        listAmount: Decimal(string: paid)!, paidAmount: Decimal(string: paid)!,
                        categoryId: cat.id, purchasedAt: date
                    )
                ], postNotification: false
            )
        }

        let provider = LiveChatAgentLifeDataProvider(financeContext: ctx)
        CoreDataTestSupport.retain(provider)
        let turn1Id = UUID()
        let dispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { now }, turnId: turn1Id)
        let out = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "coffee_07",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"recent_90d","query_mode":"summary","item_keyword":"咖啡豆","analysis_focus":"item_replenishment"}"#
        ))
        let json = try makeJSON(out.modelResultJSON)
        let freq = try XCTUnwrap((json["receipt_analytics"] as? [String: Any])?["frequency"] as? [String: Any])
        XCTAssertEqual(freq["purchase_count"] as? Int, 3)
        XCTAssertEqual(freq["total_quantity"] as? Double, 4.0)
        XCTAssertEqual(freq["interval_days"] as? [Int], [14, 14])
        XCTAssertEqual(freq["median_interval_days"] as? Double, 14.0)
        let rep = try XCTUnwrap((json["receipt_analytics"] as? [String: Any])?["replenishment"] as? [String: Any])
        XCTAssertEqual(rep["has_historical_stockpiling_interval"] as? Bool, false, "两次间隔都是 14 天，不能误报历史囤货长间隔")
        XCTAssertEqual(rep["suggested_restock_date"] as? String, "2027-01-02")
        XCTAssertEqual(rep["window_start_date"] as? String, "2026-12-31")
        XCTAssertEqual(rep["window_end_date"] as? String, "2027-01-04")
        XCTAssertEqual(rep["cannot_assert_inventory"] as? Bool, true)

        // 验证仅查频率（item_frequency）不会静默武装 pendingReplenishmentProposal，只保留 lastItemKeyword
        let freqOnlyOut = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "coffee_freq_only",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"recent_90d","query_mode":"summary","item_keyword":"咖啡豆","analysis_focus":"item_frequency"}"#
        ))
        XCTAssertEqual(freqOnlyOut.receiptContextUpdate?.lastItemKeyword, "咖啡豆")
        // 新开一个调度器确保不受前一条 item_replenishment 的提案影响
        let cleanFreqDispatcher = ChatAgentLocalToolDispatcher(dataProvider: provider, nowProvider: { now }, turnId: UUID())
        let cleanFreqOut = await cleanFreqDispatcher.execute(toolCall: ChatAgentToolCall(
            id: "coffee_freq_clean",
            name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"recent_90d","query_mode":"summary","item_keyword":"咖啡豆","analysis_focus":"item_frequency"}"#
        ))
        XCTAssertEqual(cleanFreqOut.receiptContextUpdate?.lastItemKeyword, "咖啡豆")
        XCTAssertNil(cleanFreqOut.receiptContextUpdate?.pendingReplenishmentProposal, "纯查频率严禁静默武装补货提醒确认提案")

        // 验证上下文持久化往返（模拟重启后从消息提取上下文注入 system prompt）
        let savedCtx = try XCTUnwrap(out.receiptContextUpdate)
        XCTAssertEqual(savedCtx.lastItemKeyword, "咖啡豆")
        XCTAssertEqual(savedCtx.pendingReplenishmentProposal?.itemName, "咖啡豆")
        let encoded = try XCTUnwrap(savedCtx.toJSONString())
        let decoded = try XCTUnwrap(ChatAgentReceiptContextState.decode(from: encoded))
        let historyMessages = ChatViewModel.buildChatAgentHistoryMessages(from: [
            ChatAgentHistoryEntry(
                role: "assistant",
                content: "照前两次的间隔推算，下次可能在 1 月 2 日前后。",
                intent: AIIntent.queryTasks.rawValue,
                hasExecutionBatch: false,
                hasExecutedBatch: false,
                hasAppliedWriteFlag: false,
                receiptRefs: [],
                receiptContext: decoded
            )
        ])
        let systemMemo = try XCTUnwrap(historyMessages.first?.content)
        XCTAssertTrue(systemMemo.contains("咖啡豆"))
        XCTAssertTrue(systemMemo.contains("2027-01-02 09:00"))
    }

    // MARK: - 17. 08 图回归：补货提醒客户端强绑定确认门控对抗全集

    func testReplenishmentConfirmationGateAdversarialSuite() async throws {
        try resetStore()
        let todoRepo = TodoRepository(context: ctx)
        let scheduler = StubReplenishmentScheduler()
        CoreDataTestSupport.retain(todoRepo)

        let now = makeDate(2026, 12, 20, 10, 0)
        let proposedDue = makeDate(2027, 1, 2, 9, 0)
        let turn1 = UUID()
        let proposal = PendingReplenishmentProposal(
            operation: .create,
            itemName: "咖啡豆",
            normalizedItemKey: ReceiptReplenishmentReminderService.normalizedItemKey(for: "咖啡豆"),
            proposedDueDate: proposedDue,
            hasExplicitClockTime: false,
            offeredInTurnId: turn1,
            offeredAt: now
        )

        let writeHandler: ChatAgentLocalToolDispatcher.WriteHandler = { _, args, _ in
            await ChatAgentLocalWriteAdapter.handleReplenishmentReminderAction(
                action: (args["action"] as? String) ?? "create",
                args: args,
                now: now,
                todoRepo: todoRepo,
                scheduler: scheduler
            )
        }

        // 1) 同轮强行 confirmed=true -> 拦截
        let sameTurnDisp = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            nowProvider: { now },
            currentUserInput: "那我什么时候该补咖啡豆？",
            turnId: turn1,
            initialPendingReplenishmentProposal: proposal
        )
        let sameTurnOut = await sameTurnDisp.execute(toolCall: ChatAgentToolCall(
            id: "g1", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"咖啡豆","due_date":"2027-01-02 09:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(sameTurnOut.modelResultJSON))["status"] as? String, "awaiting_user_confirmation")
        XCTAssertTrue(scheduler.scheduledCalls.isEmpty)

        // 2) 跳过建议直接调（无提案但模型自传 confirmed=true）-> 拦截
        let skipDisp = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            nowProvider: { now },
            currentUserInput: "咖啡豆还有多少？",
            turnId: UUID()
        )
        let skipOut = await skipDisp.execute(toolCall: ChatAgentToolCall(
            id: "g2", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"咖啡豆","due_date":"2027-01-02 09:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(skipOut.modelResultJSON))["status"] as? String, "awaiting_user_confirmation")
        XCTAssertTrue(scheduler.scheduledCalls.isEmpty)

        // 3) 用户拒绝 -> 拦截并作废提案
        let declineDisp = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            nowProvider: { now },
            currentUserInput: "算了，不用提醒",
            turnId: UUID(),
            initialPendingReplenishmentProposal: proposal
        )
        let declineOut = await declineDisp.execute(toolCall: ChatAgentToolCall(
            id: "g3", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"咖啡豆","due_date":"2027-01-02 09:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(declineOut.modelResultJSON))["status"] as? String, "declined_by_user")
        XCTAssertNil(declineOut.receiptContextUpdate?.pendingReplenishmentProposal)
        XCTAssertTrue(scheduler.scheduledCalls.isEmpty)

        // 4) 用户改话题 -> 拦截并作废提案
        let topicDisp = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            nowProvider: { now },
            currentUserInput: "顺便帮我看看明天有什么会",
            turnId: UUID(),
            initialPendingReplenishmentProposal: proposal
        )
        let topicOut = await topicDisp.execute(toolCall: ChatAgentToolCall(
            id: "g4", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"咖啡豆","due_date":"2027-01-02 09:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(topicOut.modelResultJSON))["status"] as? String, "proposal_expired_topic_changed")
        XCTAssertNil(topicOut.receiptContextUpdate?.pendingReplenishmentProposal)

        // 5) 商品偷换（咖啡豆 -> 牛奶）-> 拦截
        let swapItemDisp = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            nowProvider: { now },
            currentUserInput: "好的，提醒我",
            turnId: UUID(),
            initialPendingReplenishmentProposal: proposal
        )
        let swapItemOut = await swapItemDisp.execute(toolCall: ChatAgentToolCall(
            id: "g5", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"牛奶","due_date":"2027-01-02 09:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(swapItemOut.modelResultJSON))["reason"] as? String, "item_mismatch")
        XCTAssertTrue(scheduler.scheduledCalls.isEmpty)

        // 6) 时间偷换（1/2 -> 1/5）-> 拦截
        let swapDateDisp = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            nowProvider: { now },
            currentUserInput: "好，就按你说的提醒我",
            turnId: UUID(),
            initialPendingReplenishmentProposal: proposal
        )
        let swapDateOut = await swapDateDisp.execute(toolCall: ChatAgentToolCall(
            id: "g6", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"咖啡豆","due_date":"2027-01-05 09:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(swapDateOut.modelResultJSON))["reason"] as? String, "date_mismatch")
        XCTAssertTrue(scheduler.scheduledCalls.isEmpty)

        // 7) 正常确认 -> 创建 1 次并消费 proposalId
        let okDisp = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            nowProvider: { now },
            currentUserInput: "好，1月2日早上9点提醒我看咖啡豆。",
            turnId: UUID(),
            initialPendingReplenishmentProposal: proposal
        )
        let okOut = await okDisp.execute(toolCall: ChatAgentToolCall(
            id: "g7", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"咖啡豆","due_date":"2027-01-02 09:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(okOut.modelResultJSON))["status"] as? String, "applied")
        XCTAssertEqual(scheduler.scheduledCalls.count, 1)
        let consumedIds = Set(okOut.receiptContextUpdate?.consumedProposalIds ?? [])
        XCTAssertTrue(consumedIds.contains(proposal.proposalId))
        XCTAssertNil(okOut.receiptContextUpdate?.pendingReplenishmentProposal)

        // 8) 旧确认重放 -> 拦截，不再重复建任务
        let replayDisp = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            nowProvider: { now },
            currentUserInput: "好，1月2日早上9点提醒我看咖啡豆。",
            turnId: UUID(),
            initialPendingReplenishmentProposal: proposal,
            initialConsumedProposalIds: consumedIds
        )
        let replayOut = await replayDisp.execute(toolCall: ChatAgentToolCall(
            id: "g8", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"咖啡豆","due_date":"2027-01-02 09:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(replayOut.modelResultJSON))["status"] as? String, "replay_blocked")
        XCTAssertEqual(scheduler.scheduledCalls.count, 1)

        // 9) 用户亲口改时间（1月3日10点）-> 放行（先测不存在冲突的新商品「燕麦奶」）
        let oatProposal = PendingReplenishmentProposal(
            operation: .create,
            itemName: "燕麦奶",
            normalizedItemKey: ReceiptReplenishmentReminderService.normalizedItemKey(for: "燕麦奶"),
            proposedDueDate: makeDate(2027, 1, 2, 9, 0),
            offeredInTurnId: turn1,
            offeredAt: now
        )
        let userChangedDateDisp = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            nowProvider: { now },
            currentUserInput: "好，改到1月3日早上10点提醒我看燕麦奶",
            turnId: UUID(),
            initialPendingReplenishmentProposal: oatProposal
        )
        let userChangedOut = await userChangedDateDisp.execute(toolCall: ChatAgentToolCall(
            id: "g9", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"燕麦奶","due_date":"2027-01-03 10:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(userChangedOut.modelResultJSON))["status"] as? String, "applied")
        XCTAssertEqual(scheduler.scheduledCalls.count, 2)
    }

    // MARK: - 18. 全链路离线贯通：识图理解单 → 核对卡片 → 落库 → 重启恢复上下文 → 多轮追问 → 确认提醒

    func testFullOfflinePipelineVisionToConfirmToRestartToReminder() async throws {
        try resetStore()
        let cat = insertCategory(name: "超市")
        let card = insertAccount(name: "招商银行")
        let itemRepo = TransactionLineItemRepository(context: ctx)
        let todoRepo = TodoRepository(context: ctx)
        let scheduler = StubReplenishmentScheduler()
        CoreDataTestSupport.retain(itemRepo, todoRepo)

        let d1 = makeDate(2026, 11, 21, 10, 0)
        let d2 = makeDate(2026, 12, 5, 11, 0)
        let d3 = makeDate(2026, 12, 19, 14, 0)
        let now = makeDate(2026, 12, 20, 9, 0)

        for (date, qty, paid) in [(d1, 2.0, "259.80"), (d2, 1.0, "129.90")] {
            let tx = insertExpense(amount: paid, date: date, note: "山姆会员店", category: cat, account: card)
            try ctx.save()
            try itemRepo.saveReceiptDetail(
                for: tx.id, purchasedAt: date,
                meta: TransactionReceiptMetaSnapshot(transactionId: tx.id, merchant: "山姆会员店", listTotal: Decimal(string: paid)!, paidTotal: Decimal(string: paid)!),
                items: [
                    TransactionLineItemSnapshot(transactionId: tx.id, rawName: "咖啡豆", normalizedName: "咖啡豆", brand: "MM", merchant: "山姆", specText: "1kg/袋", quantity: qty, listAmount: Decimal(string: paid)!, paidAmount: Decimal(string: paid)!, categoryId: cat.id, purchasedAt: date)
                ], postNotification: false
            )
        }

        let detail = HoloVisionReceiptDetail(
            merchant: "山姆会员店",
            listTotal: 129.90,
            shippingFee: 0,
            discountTotal: 0,
            paidTotal: 129.90,
            allocationMode: "exact",
            residualAmount: 0,
            warningReason: nil,
            items: [
                HoloVisionReceiptLineItem(
                    index: 0, rawName: "咖啡豆", normalizedName: "咖啡豆", brand: "MM",
                    specText: "1kg/袋", standardAmount: 1000, standardUnit: "g", quantity: 1,
                    listAmount: 129.90, paidAmount: 129.90, unitPricePerStandard: 129.90,
                    unitPriceLabel: "¥129.90/kg", categoryCandidate: "超市",
                    normalizedCategoryCandidate: "超市", semanticCategoryHint: nil,
                    attributeTags: [], needsReview: false, reviewHint: nil
                )
            ]
        )
        XCTAssertTrue(ReceiptLineItemAttachmentService.acceptsDetail(detail))
        let thirdTx = insertExpense(amount: "129.90", date: d3, note: "山姆会员店", category: cat, account: card)
        try ctx.save()
        let savedSummary = ReceiptLineItemAttachmentService.persistVisionDetail(
            detail,
            forTransactionID: thirdTx.id,
            parentCategoryID: cat.id,
            purchasedAt: d3,
            repository: itemRepo,
            financeRepository: FinanceRepository(context: ctx),
            postNotification: false
        )
        XCTAssertEqual(savedSummary?.itemCount, 1)

        let restartedProvider = LiveChatAgentLifeDataProvider(financeContext: ctx)
        CoreDataTestSupport.retain(restartedProvider)
        let writeHandler: ChatAgentLocalToolDispatcher.WriteHandler = { _, args, _ in
            await ChatAgentLocalWriteAdapter.handleReplenishmentReminderAction(
                action: (args["action"] as? String) ?? "create",
                args: args,
                now: now,
                todoRepo: todoRepo,
                scheduler: scheduler
            )
        }
        let dispRound1 = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            dataProvider: restartedProvider,
            nowProvider: { now },
            currentUserInput: "那我什么时候该补咖啡豆？",
            turnId: UUID()
        )
        let suggestOut = await dispRound1.execute(toolCall: ChatAgentToolCall(
            id: "pipe_1", name: "query_life_data",
            arguments: #"{"domain":"finance","time_scope":"recent_90d","query_mode":"summary","item_keyword":"咖啡豆","analysis_focus":"item_replenishment"}"#
        ))
        let persistedCtxJSON = try XCTUnwrap(suggestOut.receiptContextUpdate?.toJSONString())
        let restoredCtx = try XCTUnwrap(ChatAgentReceiptContextState.decode(from: persistedCtxJSON))
        XCTAssertEqual(restoredCtx.pendingReplenishmentProposal?.itemName, "咖啡豆")

        let dispRound2 = ChatAgentLocalToolDispatcher(
            writeHandler: writeHandler,
            dataProvider: restartedProvider,
            nowProvider: { now },
            currentUserInput: "好，1月2日早上9点提醒我看咖啡豆。",
            turnId: UUID(),
            initialReceiptContext: restoredCtx
        )
        let confirmOut = await dispRound2.execute(toolCall: ChatAgentToolCall(
            id: "pipe_2", name: "manage_tasks",
            arguments: #"{"action":"create","reminder_kind":"replenishment","item_name":"咖啡豆","due_date":"2027-01-02 09:00","confirmed":true}"#
        ))
        XCTAssertEqual((try makeJSON(confirmOut.modelResultJSON))["status"] as? String, "applied")
        XCTAssertEqual(scheduler.scheduledCalls.count, 1)
        todoRepo.loadActiveTasks()
        XCTAssertEqual(todoRepo.activeTasks.filter { !$0.deletedFlag }.count, 1)
    }
}
