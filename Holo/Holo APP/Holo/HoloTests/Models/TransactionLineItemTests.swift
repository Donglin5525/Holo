//
//  TransactionLineItemTests.swift
//  HoloTests
//
//  购物小账一期 M2/M3 单元测试（2026-12-20）
//  覆盖：规格单位换算、三级分类回落（绝不新建分类）、分配守恒（差额/部分退款/防孤儿/软删隐身）、
//       内存 CoreData 仓库 CRUD 与幂等、行内编辑重算、一键拆为独立账单总额守恒、超长图切片。
//

import XCTest
import CoreData
import CoreGraphics
import ImageIO
@testable import Holo

@MainActor
final class TransactionLineItemTests: XCTestCase {

    // MARK: - 规格换算与单位价

    func testSpecParserAndUnitPrice() {
        let milk = ReceiptSpecUnitCalculator.parseSpec("2L", quantity: 1)
        XCTAssertEqual(milk?.standardAmount, 2000)
        XCTAssertEqual(milk?.standardUnit, "ml")
        let milkPrice = ReceiptSpecUnitCalculator.computeUnitPrice(paidAmount: Decimal(string: "22.90")!, parsed: milk)
        XCTAssertEqual(milkPrice?.unitPriceLabel, "¥11.45/L")

        let soda = ReceiptSpecUnitCalculator.parseSpec("330ml×24", quantity: 1)
        XCTAssertEqual(soda?.standardAmount, 7920)
        XCTAssertEqual(soda?.standardUnit, "ml")

        let tofu = ReceiptSpecUnitCalculator.parseSpec("400g", quantity: 2)
        XCTAssertEqual(tofu?.standardAmount, 800)
        XCTAssertEqual(tofu?.standardUnit, "g")
        let tofuPrice = ReceiptSpecUnitCalculator.computeUnitPrice(paidAmount: Decimal(string: "12.80")!, parsed: tofu)
        XCTAssertEqual(tofuPrice?.unitPriceLabel, "¥16.00/kg")

        let eggs = ReceiptSpecUnitCalculator.parseSpec("30枚", quantity: 1)
        XCTAssertEqual(eggs?.standardAmount, 30)
        XCTAssertEqual(eggs?.standardUnit, "pcs")
        let eggsPrice = ReceiptSpecUnitCalculator.computeUnitPrice(paidAmount: Decimal(string: "25.90")!, parsed: eggs)
        XCTAssertEqual(eggsPrice?.unitPriceLabel, "¥0.86/枚")

        XCTAssertNil(ReceiptSpecUnitCalculator.parseSpec("大份", quantity: 1))
    }

    // MARK: - 三级分类回落（绝不新建分类）

    func testCategoryMatcherThreeTierFallback() {
        let diningID = UUID()
        let shoppingID = UUID()
        let drinkSubID = UUID()
        let grocerySubID = UUID()
        let supermarketSubID = UUID()

        let fullTree: [ReceiptLineItemCategoryMatcher.CategoryEntry] = [
            .init(id: diningID, name: "餐饮", parentId: nil),
            .init(id: drinkSubID, name: "饮品", parentId: diningID),
            .init(id: shoppingID, name: "购物", parentId: nil),
            .init(id: grocerySubID, name: "买菜", parentId: shoppingID),
            .init(id: supermarketSubID, name: "超市", parentId: shoppingID)
        ]

        // 级 1：命中二级分类
        let milkCat = ReceiptLineItemCategoryMatcher.matchCategoryID(
            for: .init(rawName: "MM鲜牛奶", normalizedName: "鲜牛奶", categoryCandidate: "牛奶", normalizedCategoryCandidate: "饮品", semanticCategoryHint: "餐饮", attributeTags: ["fresh_dairy"]),
            in: fullTree,
            parentCategoryID: supermarketSubID
        )
        XCTAssertEqual(milkCat, drinkSubID)

        // 级 2：用户删掉了所有二级，只留一级 → 回落一级「餐饮」
        let topOnly: [ReceiptLineItemCategoryMatcher.CategoryEntry] = [
            .init(id: diningID, name: "餐饮", parentId: nil),
            .init(id: shoppingID, name: "购物", parentId: nil)
        ]
        let milkTop = ReceiptLineItemCategoryMatcher.matchCategoryID(
            for: .init(rawName: "MM鲜牛奶", normalizedName: "鲜牛奶", categoryCandidate: "牛奶", normalizedCategoryCandidate: "饮品", semanticCategoryHint: "餐饮", attributeTags: ["fresh_dairy"]),
            in: topOnly,
            parentCategoryID: shoppingID
        )
        XCTAssertEqual(milkTop, diningID)

        // 级 3：极简自定义分类完全对不上 → 继承主账单分类
        let customID = UUID()
        let customOnly: [ReceiptLineItemCategoryMatcher.CategoryEntry] = [
            .init(id: customID, name: "生活开支", parentId: nil)
        ]
        let milkFallback = ReceiptLineItemCategoryMatcher.matchCategoryID(
            for: .init(rawName: "MM鲜牛奶", normalizedName: "鲜牛奶", categoryCandidate: "牛奶", normalizedCategoryCandidate: "饮品", semanticCategoryHint: "餐饮", attributeTags: ["fresh_dairy"]),
            in: customOnly,
            parentCategoryID: customID
        )
        XCTAssertEqual(milkFallback, customID)
    }

    // MARK: - 分配守恒不变量（差额/退款/防孤儿/回收站）

    func testAllocatorConservationAndOrphanProtection() {
        let txId = UUID()
        let supermarketId = UUID()
        let drinkId = UUID()
        let deletedSnackId = UUID()

        // 1. 差额归入主账单 + 已删分类回落主账单
        let buckets = FinanceLineItemLedgerAllocator.allocate(
            transactions: [
                .init(transactionId: txId, grossAmount: 800, refundedAmount: 0, primaryOrSubCategoryId: supermarketId)
            ],
            lineItemsByTransaction: [
                txId: [
                    .init(categoryId: drinkId, paidAmount: 200),
                    .init(categoryId: deletedSnackId, paidAmount: 100) // 已删，必须回落 supermarketId
                ]
            ],
            validCategoryIDs: [supermarketId, drinkId]
        )
        let total = buckets.reduce(Decimal(0)) { $0 + $1.amount }
        XCTAssertEqual(total, 800, "总额必须严格等于主账单 800")
        XCTAssertEqual(buckets.first { $0.categoryId == drinkId }?.amount, 200)
        XCTAssertEqual(buckets.first { $0.categoryId == supermarketId }?.amount, 600, "100 孤儿 + 500 差额均应归入主账单分类")
        XCTAssertNil(buckets.first { $0.categoryId == deletedSnackId }, "绝不允许已删分类进入统计")

        // 2. 部分退款按比例守恒扣减（800 退 200 → 净 600）
        let refundedBuckets = FinanceLineItemLedgerAllocator.allocate(
            transactions: [
                .init(transactionId: txId, grossAmount: 800, refundedAmount: 200, primaryOrSubCategoryId: supermarketId)
            ],
            lineItemsByTransaction: [
                txId: [
                    .init(categoryId: drinkId, paidAmount: 200),
                    .init(categoryId: supermarketId, paidAmount: 600)
                ]
            ],
            validCategoryIDs: [supermarketId, drinkId]
        )
        XCTAssertEqual(refundedBuckets.reduce(Decimal(0)) { $0 + $1.amount }, 600)
        XCTAssertEqual(refundedBuckets.first { $0.categoryId == drinkId }?.amount, 150)
        XCTAssertEqual(refundedBuckets.first { $0.categoryId == supermarketId }?.amount, 450)

        // 3. 全额退款跳过
        let fullRefund = FinanceLineItemLedgerAllocator.allocate(
            transactions: [
                .init(transactionId: txId, grossAmount: 800, refundedAmount: 800, primaryOrSubCategoryId: supermarketId)
            ],
            lineItemsByTransaction: [txId: [.init(categoryId: drinkId, paidAmount: 800)]],
            validCategoryIDs: [supermarketId, drinkId]
        )
        XCTAssertTrue(fullRefund.isEmpty)
    }

    // MARK: - 仓库 CRUD、幂等覆盖、行内编辑与一键拆为独立账单

    func testRepositoryCRUDAndSplitConservation() throws {
        let ctx = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(ctx, ["TransactionLineItem", "TransactionReceiptMeta", "Transaction", "Budget", "Category", "Account", "RecycleBinBatch"])
        let itemRepo = TransactionLineItemRepository(context: ctx)
        let finRepo = FinanceRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo, finRepo)

        let now = Date()
        let catSuper = ctx.insertTestObject(Category.self)
        catSuper.id = UUID(); catSuper.name = "超市"; catSuper.type = "expense"; catSuper.icon = "cart"; catSuper.color = "#C96A3B"; catSuper.sortOrder = 0

        let catDrink = ctx.insertTestObject(Category.self)
        catDrink.id = UUID(); catDrink.name = "饮品"; catDrink.type = "expense"; catDrink.icon = "cup"; catDrink.color = "#4A6583"; catDrink.sortOrder = 1

        let account = ctx.insertTestObject(Account.self)
        account.id = UUID(); account.name = "招商信用卡"; account.type = "credit"; account.color = "#333333"; account.initialBalance = 0; account.isDefault = true; account.sortOrder = 0; account.createdAt = now; account.updatedAt = now

        let mainTx = ctx.insertTestObject(Transaction.self)
        mainTx.id = UUID(); mainTx.amount = NSDecimalNumber(string: "100.00"); mainTx.type = "expense"; mainTx.date = now; mainTx.note = "山姆会员店"; mainTx.category = catSuper; mainTx.account = account; mainTx.createdAt = now; mainTx.updatedAt = now
        try ctx.save()

        let meta = TransactionReceiptMetaSnapshot(transactionId: mainTx.id, merchant: "山姆会员店", listTotal: 80, shippingFee: 0, discountTotal: 0, paidTotal: 100, allocationModeRaw: "partial_with_residual", residualAmount: 20)
        let items = [
            TransactionLineItemSnapshot(transactionId: mainTx.id, sortOrder: 0, rawName: "MM鲜牛奶", normalizedName: "鲜牛奶", specText: nil, quantity: 1, listAmount: 30, paidAmount: 30, categoryId: catDrink.id, needsReview: true, reviewHint: "规格待核对", purchasedAt: now),
            TransactionLineItemSnapshot(transactionId: mainTx.id, sortOrder: 1, rawName: "牛排", normalizedName: "牛排", specText: "500g", standardAmount: 500, standardUnit: "g", quantity: 1, listAmount: 50, paidAmount: 50, unitPricePerStandard: 100, unitPriceLabel: "¥100.00/kg", categoryId: catSuper.id, purchasedAt: now)
        ]

        // 幂等保存两次，不重复产生 4 行
        try itemRepo.saveReceiptDetail(for: mainTx.id, purchasedAt: now, meta: meta, items: items, postNotification: false)
        try itemRepo.saveReceiptDetail(for: mainTx.id, purchasedAt: now, meta: meta, items: items, postNotification: false)
        let loaded = itemRepo.fetchItems(for: mainTx.id)
        XCTAssertEqual(loaded.count, 2)

        // 行内补规格自动重算单位价并清除待核对
        try itemRepo.updateLineItem(id: loaded[0].id, specText: "2L", categoryId: catDrink.id, paidAmount: 30, markReviewed: true, postNotification: false)
        let reloadedMilk = try XCTUnwrap(itemRepo.fetchItems(for: mainTx.id).first { $0.id == loaded[0].id })
        XCTAssertFalse(reloadedMilk.needsReview)
        XCTAssertEqual(reloadedMilk.unitPriceLabel, "¥15.00/L")

        // 一键拆为独立账单：30 + 50 + 20 差额 = 100，原总账进入回收站
        let splitIDs = try itemRepo.splitTransactionIntoStandalone(transactionId: mainTx.id, financeRepo: finRepo)
        XCTAssertEqual(splitIDs.count, 3)
        XCTAssertNotNil(mainTx.deletedAt, "原总账应软删进回收站")
        let req = Transaction.fetchRequest()
        req.predicate = NSPredicate(format: "deletedAt == nil")
        let liveTxs = try ctx.fetch(req)
        XCTAssertEqual(liveTxs.count, 3)
        XCTAssertEqual(liveTxs.reduce(Decimal(0)) { $0 + $1.amount.decimalValue }, 100, "拆分后活流水总额必须严格守恒")
    }

    func testBudgetCategorySplitAndTotalBudgetUnchanged() throws {
        let ctx = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(ctx, ["TransactionLineItem", "TransactionReceiptMeta", "Transaction", "Budget", "Category", "Account", "RecycleBinBatch"])
        let itemRepo = TransactionLineItemRepository(context: ctx)
        let budgetRepo = BudgetRepository(testContext: ctx)
        CoreDataTestSupport.retain(itemRepo, budgetRepo)

        let now = Date()
        let catSuper = ctx.insertTestObject(Category.self)
        catSuper.id = UUID(); catSuper.name = "超市"; catSuper.type = "expense"; catSuper.icon = "cart"; catSuper.color = "#C96A3B"; catSuper.sortOrder = 0

        let catDrink = ctx.insertTestObject(Category.self)
        catDrink.id = UUID(); catDrink.name = "饮品"; catDrink.type = "expense"; catDrink.icon = "cup"; catDrink.color = "#4A6583"; catDrink.sortOrder = 1

        let account = ctx.insertTestObject(Account.self)
        account.id = UUID(); account.name = "招商信用卡"; account.type = "credit"; account.color = "#333333"; account.initialBalance = 0; account.isDefault = true; account.sortOrder = 0; account.createdAt = now; account.updatedAt = now

        let tx = ctx.insertTestObject(Transaction.self)
        tx.id = UUID(); tx.amount = NSDecimalNumber(string: "800.00"); tx.type = "expense"; tx.date = now; tx.note = "山姆会员店"; tx.category = catSuper; tx.account = account; tx.createdAt = now; tx.updatedAt = now

        let drinkBudget = ctx.insertTestObject(Budget.self)
        drinkBudget.id = UUID(); drinkBudget.accountId = account.id; drinkBudget.categoryId = catDrink.id; drinkBudget.amount = NSDecimalNumber(string: "500.00"); drinkBudget.period = BudgetPeriod.month.rawValue; drinkBudget.createdAt = now; drinkBudget.updatedAt = now

        let totalBudget = ctx.insertTestObject(Budget.self)
        totalBudget.id = UUID(); totalBudget.accountId = account.id; totalBudget.categoryId = nil; totalBudget.amount = NSDecimalNumber(string: "2000.00"); totalBudget.period = BudgetPeriod.month.rawValue; totalBudget.createdAt = now; totalBudget.updatedAt = now
        try ctx.save()

        let meta = TransactionReceiptMetaSnapshot(transactionId: tx.id, merchant: "山姆会员店", listTotal: 800, shippingFee: 0, discountTotal: 0, paidTotal: 800, allocationModeRaw: "exact", residualAmount: 0)
        let items = [
            TransactionLineItemSnapshot(transactionId: tx.id, sortOrder: 0, rawName: "牛奶", normalizedName: "牛奶", specText: "2L", quantity: 1, listAmount: 300, paidAmount: 300, categoryId: catDrink.id, purchasedAt: now),
            TransactionLineItemSnapshot(transactionId: tx.id, sortOrder: 1, rawName: "日用品", normalizedName: "日用品", specText: nil, quantity: 1, listAmount: 500, paidAmount: 500, categoryId: catSuper.id, purchasedAt: now)
        ]
        try itemRepo.saveReceiptDetail(for: tx.id, purchasedAt: now, meta: meta, items: items, postNotification: false)

        let drinkStatus = try XCTUnwrap(budgetRepo.computeBudgetStatus(budget: drinkBudget))
        let totalStatus = try XCTUnwrap(budgetRepo.computeBudgetStatus(budget: totalBudget))
        XCTAssertEqual(drinkStatus.spentAmount, 300, "分类预算必须按购物小账拆类计算")
        XCTAssertEqual(totalStatus.spentAmount, 800, "总预算必须保持以主账单为准")
    }

    // MARK: - 超长图自动分段切片 vs 普通单图

    func testTallImageSlicingAndNormalImagePassthrough() throws {
        let tallData = try XCTUnwrap(makeSyntheticJPEG(width: 400, height: 2600))
        let tallSlices = HoloVisionImagePipeline.preparedVisionJPEGPayloads(from: [tallData])
        XCTAssertGreaterThanOrEqual(tallSlices.count, 2, "高宽比≥2.2且高度>2200的超长图应自动切片")
        XCTAssertLessThanOrEqual(tallSlices.count, HoloVisionImagePipeline.maxMultiImageCount)

        let normalData = try XCTUnwrap(makeSyntheticJPEG(width: 800, height: 1000))
        let normalOut = HoloVisionImagePipeline.preparedVisionJPEGPayloads(from: [normalData])
        XCTAssertEqual(normalOut.count, 1, "普通单图应保持单张上传")
    }

    // MARK: - 方案 A 草稿落盘、去二段 LLM 与预确认分类覆盖

    func testDraftStorePersistsAcrossMemoryClear() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("holo-draft-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ReceiptLineItemDraftStore(baseDirectory: tempDir)
        CoreDataTestSupport.retain(store)
        let msgID = UUID()
        let selectedCat = UUID()
        let detail = HoloVisionReceiptDetail(
            merchant: "山姆会员店",
            listTotal: 48.8,
            shippingFee: 0,
            discountTotal: 0,
            paidTotal: 48.8,
            allocationMode: "exact",
            residualAmount: 0,
            warningReason: nil,
            items: [
                .init(index: 0, rawName: "MM鲜牛奶", normalizedName: "鲜牛奶", brand: "MM", specText: "2L", standardAmount: 2000, standardUnit: "ml", quantity: 1, listAmount: 22.9, paidAmount: 22.9, unitPricePerStandard: 11.45, unitPriceLabel: "¥11.45/L", categoryCandidate: "乳品", normalizedCategoryCandidate: "乳品", semanticCategoryHint: "餐饮", attributeTags: ["fresh_dairy"], needsReview: false, reviewHint: nil, userSelectedCategoryId: selectedCat),
                .init(index: 1, rawName: "鲜鸡蛋", normalizedName: "鲜鸡蛋", brand: nil, specText: "30枚", standardAmount: 30, standardUnit: "pcs", quantity: 1, listAmount: 25.9, paidAmount: 25.9, unitPricePerStandard: 0.86, unitPriceLabel: "¥0.86/枚", categoryCandidate: "蛋豆", normalizedCategoryCandidate: "蛋豆", semanticCategoryHint: "餐饮", attributeTags: ["egg_tofu"], needsReview: false, reviewHint: nil, userSelectedCategoryId: nil),
            ]
        )

        store.save(detail, forMessageID: msgID)
        store.clearMemoryCache()
        let loaded = try XCTUnwrap(store.load(forMessageID: msgID))
        XCTAssertEqual(loaded.items.count, 2)
        XCTAssertEqual(loaded.items[0].userSelectedCategoryId, selectedCat)

        store.remove(forMessageID: msgID)
        store.clearMemoryCache()
        XCTAssertNil(store.load(forMessageID: msgID))
    }

    func testVisionChatExecutionBuilderOnlyEmitsFinanceAndMarksLoading() async throws {
        let ctx = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(ctx, ["TransactionLineItem", "TransactionReceiptMeta", "Transaction", "Category", "Account"])
        let finRepo = FinanceRepository(context: ctx)
        CoreDataTestSupport.retain(finRepo)

        let now = Date()
        let catSuper = ctx.insertTestObject(Category.self)
        catSuper.id = UUID(); catSuper.name = "超市"; catSuper.type = "expense"; catSuper.icon = "cart"; catSuper.color = "#C96A3B"; catSuper.sortOrder = 0
        let account = ctx.insertTestObject(Account.self)
        account.id = UUID(); account.name = "招商银行"; account.type = "bank"; account.color = "#333333"; account.initialBalance = 0; account.isDefault = false; account.sortOrder = 0; account.createdAt = now; account.updatedAt = now
        try ctx.save()

        let understanding = HoloVisionUnderstanding(
            imageType: "receipt",
            confidence: 0.96,
            schemaVersion: 4,
            paymentStatus: "completed",
            paymentStatusOriginalText: "支付成功",
            currency: "CNY",
            summary: "山姆采购并提醒明天取货",
            merchant: "山姆会员店",
            paidAt: "2026-12-20",
            paymentChannel: "招商银行",
            amountOriginalText: "¥800.00",
            items: [],
            transactions: [
                HoloVisionTransaction(
                    type: "expense",
                    amount: 800,
                    note: "山姆会员店",
                    date: "2026-12-20",
                    amountOriginalText: "¥800.00",
                    confidence: nil,
                    categoryCandidate: "山姆会员店",
                    normalizedCategoryCandidate: "超市",
                    semanticCategoryHint: "购物",
                    paymentChannel: "招商银行",
                    transfer: nil,
                    receiptDetail: nil
                )
            ],
            hasLineItems: true,
            rejectReason: nil
        )

        let built = await VisionChatExecutionBuilder.build(
            understanding: understanding,
            caption: "明天记得取货",
            expectsAsyncLineItems: true,
            financeRepository: finRepo
        )
        XCTAssertEqual(built.executionBatch.items.count, 1)
        XCTAssertTrue(built.executionBatch.items.allSatisfy { $0.intent.isFinance }, "截图记账绝不得生成任务/想法")
        let rd = try XCTUnwrap(built.executionBatch.items.first?.renderData)
        XCTAssertEqual(rd["receiptLineItemsStatus"], "loading")
        XCTAssertEqual(rd["visionAccountId"], account.id.uuidString)
    }

    func testPersistVisionDetailHonorsPreConfirmUserCategoryOverride() throws {
        let ctx = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(ctx, ["TransactionLineItem", "TransactionReceiptMeta", "Transaction", "Category", "Account"])
        let itemRepo = TransactionLineItemRepository(context: ctx)
        let finRepo = FinanceRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo, finRepo)

        let now = Date()
        let catSuper = ctx.insertTestObject(Category.self)
        catSuper.id = UUID(); catSuper.name = "超市"; catSuper.type = "expense"; catSuper.icon = "cart"; catSuper.color = "#C96A3B"; catSuper.sortOrder = 0
        let catDrink = ctx.insertTestObject(Category.self)
        catDrink.id = UUID(); catDrink.name = "咖啡饮品"; catDrink.type = "expense"; catDrink.icon = "cup"; catDrink.color = "#4A6583"; catDrink.sortOrder = 1
        let tx = ctx.insertTestObject(Transaction.self)
        tx.id = UUID(); tx.amount = NSDecimalNumber(string: "50.00"); tx.type = "expense"; tx.date = now; tx.category = catSuper; tx.createdAt = now; tx.updatedAt = now
        try ctx.save()

        let detail = HoloVisionReceiptDetail(
            merchant: "山姆",
            listTotal: 50,
            shippingFee: 0,
            discountTotal: 0,
            paidTotal: 50,
            allocationMode: "exact",
            residualAmount: 0,
            warningReason: nil,
            items: [
                .init(index: 0, rawName: "鲜牛奶", normalizedName: "鲜牛奶", brand: nil, specText: "2L", standardAmount: 2000, standardUnit: "ml", quantity: 1, listAmount: 25, paidAmount: 25, unitPricePerStandard: 12.5, unitPriceLabel: "¥12.50/L", categoryCandidate: "超市", normalizedCategoryCandidate: "超市", semanticCategoryHint: "购物", attributeTags: [], needsReview: false, reviewHint: nil, userSelectedCategoryId: catDrink.id),
                .init(index: 1, rawName: "抽纸", normalizedName: "抽纸", brand: nil, specText: nil, standardAmount: nil, standardUnit: nil, quantity: 1, listAmount: 25, paidAmount: 25, unitPricePerStandard: nil, unitPriceLabel: nil, categoryCandidate: "日用", normalizedCategoryCandidate: "日用", semanticCategoryHint: "购物", attributeTags: [], needsReview: true, reviewHint: "规格待核对", userSelectedCategoryId: nil),
            ]
        )

        let summary = ReceiptLineItemAttachmentService.persistVisionDetail(
            detail,
            forTransactionID: tx.id,
            parentCategoryID: catSuper.id,
            purchasedAt: now,
            repository: itemRepo,
            financeRepository: finRepo,
            postNotification: false
        )
        XCTAssertEqual(summary?.itemCount, 2)
        let savedItems = itemRepo.fetchItems(for: tx.id)
        XCTAssertEqual(savedItems.first(where: { $0.normalizedName == "鲜牛奶" })?.categoryId, catDrink.id)
    }

    func testCanonicalItemPersistHintAndLedgerSearch() async throws {
        let ctx = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(ctx, ["TransactionLineItem", "TransactionReceiptMeta", "Transaction", "Category", "Account"])
        let itemRepo = TransactionLineItemRepository(context: ctx)
        let finRepo = FinanceRepository(context: ctx)
        CoreDataTestSupport.retain(itemRepo, finRepo)

        let now = Date()
        let catDaily = ctx.insertTestObject(Category.self)
        catDaily.id = UUID(); catDaily.name = "日用"; catDaily.type = "expense"; catDaily.icon = "cart"; catDaily.color = "#C96A3B"; catDaily.sortOrder = 0
        let tx = ctx.insertTestObject(Transaction.self)
        tx.id = UUID(); tx.amount = NSDecimalNumber(string: "5.60"); tx.type = "expense"; tx.date = now; tx.note = "千屿双头棒"; tx.category = catDaily; tx.createdAt = now; tx.updatedAt = now
        try ctx.save()

        ReceiptLineItemAttachmentService.persistCanonicalItemIfNeeded(
            canonicalItem: "棉签",
            rawDisplayName: tx.note,
            merchant: "天猫超市",
            amount: Decimal(string: "5.60")!,
            forTransactionID: tx.id,
            parentCategoryID: catDaily.id,
            purchasedAt: now,
            repository: itemRepo,
            postNotification: false
        )

        let items = itemRepo.fetchItems(for: tx.id)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.normalizedName, "棉签")
        XCTAssertEqual(items.first?.rawName, "千屿双头棒")

        // 历史高频物品词提示包含已沉淀的「棉签」
        let hint = itemRepo.fetchTopNormalizedItemNamesHint(limit: 10)
        XCTAssertEqual(hint, "棉签")

        // 账本搜索按「棉签」即使主名称不含该词也能经标准物品词命中
        let searched = try await finRepo.searchTransactions(keyword: "棉签")
        XCTAssertEqual(searched.map(\.id), [tx.id])
    }

    private func makeSyntheticJPEG(width: Int, height: Int) -> Data? {
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(red: 0.98, green: 0.97, blue: 0.95, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cg = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
