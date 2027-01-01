//
//  CategoryDuplicateRepairTests.swift
//  HoloTests
//
//  覆盖记账分类重复根治方案的全量回归与对抗性场景：
//  - 确定性固定 UUID 零碰撞与跨语言一致性
//  - 存量双套预设分类安全合并（账单/回收站/预算/固定支出/小账明细全量改挂）
//  - 双端并发确定性防互删
//  - 未建立同步身份延迟处理
//  - 用户自定义外观与排序择优继承
//  - 真预算冲突保守跳过
//  - 跨语言（中/英）预设分类合并
//  - 跨父级同名与纯用户自建分类不误伤
//  - 重装误种精准让位与「删过的预设绝不复活」
//  - 真新用户新建自定义分类零误伤
//  - 同级重名校验
//

import CoreData
import XCTest
@testable import Holo

@MainActor
final class CategoryDuplicateRepairTests: XCTestCase {

    private typealias Category = Holo.Category

    private var context: NSManagedObjectContext!
    private var testDefaults: UserDefaults!
    private var defaultsSuiteName: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearAllEntities(context)
        defaultsSuiteName = "com.holo.tests.categoryDuplicateRepair.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: defaultsSuiteName)!
        SeedRevivalRepair.clearRecordedState(defaults: testDefaults)
    }

    override func tearDownWithError() throws {
        try? CoreDataTestSupport.clearAllEntities(context)
        SeedRevivalRepair.clearRecordedState(defaults: testDefaults)
        testDefaults.removePersistentDomain(forName: defaultsSuiteName)
        testDefaults = nil
        defaultsSuiteName = nil
        context = nil
        try super.tearDownWithError()
    }

    // MARK: - 1. 确定性固定 UUID 零碰撞与跨语言一致性

    func test_deterministicSeedUUIDs_uniqueAndLanguageIndependent() {
        var allIDs = Set<UUID>()
        var totalExpected = 0

        for group in Category.localizedExpenseHierarchy {
            let pID = FinanceSeedIdentity.primaryCategoryID(
                typeRaw: TransactionType.expense.rawValue,
                canonicalHansName: group.term.hans
            )
            XCTAssertTrue(allIDs.insert(pID).inserted, "支出主分类固定 UUID 冲突：\(group.term.hans)")
            totalExpected += 1
            for child in group.children {
                let sID = FinanceSeedIdentity.subCategoryID(
                    typeRaw: TransactionType.expense.rawValue,
                    parentHansName: group.term.hans,
                    childHansName: child.term.hans,
                    icon: child.icon
                )
                XCTAssertTrue(allIDs.insert(sID).inserted, "支出子分类固定 UUID 冲突：\(group.term.hans)/\(child.term.hans)")
                totalExpected += 1
            }
        }

        for group in Category.localizedIncomeHierarchy {
            let pID = FinanceSeedIdentity.primaryCategoryID(
                typeRaw: TransactionType.income.rawValue,
                canonicalHansName: group.term.hans
            )
            XCTAssertTrue(allIDs.insert(pID).inserted, "收入主分类固定 UUID 冲突：\(group.term.hans)")
            totalExpected += 1
            for child in group.children {
                let sID = FinanceSeedIdentity.subCategoryID(
                    typeRaw: TransactionType.income.rawValue,
                    parentHansName: group.term.hans,
                    childHansName: child.term.hans,
                    icon: child.icon
                )
                XCTAssertTrue(allIDs.insert(sID).inserted, "收入子分类固定 UUID 冲突：\(group.term.hans)/\(child.term.hans)")
                totalExpected += 1
            }
        }

        let systemIDs: [UUID] = [
            FinanceSeedIdentity.balanceAdjustmentPrimaryID(),
            FinanceSeedIdentity.balanceAdjustmentSubID(typeRaw: TransactionType.expense.rawValue),
            FinanceSeedIdentity.balanceAdjustmentSubID(typeRaw: TransactionType.income.rawValue),
            FinanceSeedIdentity.pendingCategoryID(typeRaw: TransactionType.expense.rawValue),
            FinanceSeedIdentity.pendingCategoryID(typeRaw: TransactionType.income.rawValue),
            FinanceSeedIdentity.transferFeeCategoryID(),
        ]
        for id in systemIDs {
            XCTAssertTrue(allIDs.insert(id).inserted, "系统分类固定 UUID 冲突")
            totalExpected += 1
        }

        for acc in Account.localizedDefaultAccounts {
            let aID = FinanceSeedIdentity.defaultAccountID(
                typeRaw: acc.type.rawValue,
                canonicalHansName: acc.term.hans
            )
            XCTAssertTrue(allIDs.insert(aID).inserted, "默认账户固定 UUID 冲突：\(acc.term.hans)")
            totalExpected += 1
        }

        XCTAssertEqual(allIDs.count, totalExpected)

        // 跨语言语义键一致
        XCTAssertEqual(
            FinanceSeedIdentity.primaryCanonicalKey(typeRaw: "expense", name: "餐饮"),
            FinanceSeedIdentity.primaryCanonicalKey(typeRaw: "expense", name: "Food & Drink")
        )
        XCTAssertEqual(
            FinanceSeedIdentity.primaryCanonicalKey(typeRaw: "expense", name: "餐饮"),
            FinanceSeedIdentity.primaryCanonicalKey(typeRaw: "expense", name: "餐飲")
        )
    }

    // MARK: - 2. 存量双套预设分类完整安全合并（全外键改挂含回收站）

    func test_duplicatePresetTree_mergesSafelyAndReassignsAllReferences() throws {
        let account = Account.create(in: context, name: "现金", type: AccountType.cash.rawValue, isDefault: true)

        // 第一套（云端记录名 rec-01，应保留）
        let diningA = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense",
            isDefault: true, sortOrder: 0, parentId: nil
        )
        let lunchA = Category.create(
            in: context, name: "午餐", icon: "finance_lunch",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense",
            isDefault: true, sortOrder: 1, parentId: diningA.id
        )

        // 第二套（云端记录名 rec-02，应合并到第一套）
        let diningB = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense",
            isDefault: true, sortOrder: 0, parentId: nil
        )
        let lunchB = Category.create(
            in: context, name: "午餐", icon: "finance_lunch",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense",
            isDefault: true, sortOrder: 1, parentId: diningB.id
        )
        // 第二套底下用户自建的独有子分类：必须改挂保留，绝不丢失
        let customSubB = Category.create(
            in: context, name: "公司食堂", icon: "tag.fill",
            color: "#112233", type: "expense",
            isDefault: false, sortOrder: 20, parentId: diningB.id
        )

        // 正常账单 + 回收站软删账单挂在淘汰子分类 lunchB
        let liveTx = makeTransaction(amount: 35, category: lunchB, account: account)
        let deletedTx = makeTransaction(amount: 28, category: lunchB, account: account)
        deletedTx.deletedAt = Date()

        // 预算挂在淘汰子分类 lunchB
        let budget = Budget(context: context)
        budget.id = UUID()
        budget.accountId = account.id
        budget.categoryId = lunchB.id
        budget.amount = NSDecimalNumber(value: 800)
        budget.period = "monthly"
        budget.createdAt = Date()
        budget.updatedAt = Date()

        // 固定支出挂在淘汰子分类 lunchB
        let project = NSEntityDescription.insertNewObject(forEntityName: "SpendingProject", into: context)
        project.setValue(UUID(), forKey: "id")
        project.setValue("工作餐卡", forKey: "name")
        project.setValue(lunchB.id, forKey: "categoryId")
        project.setValue(account.id, forKey: "accountId")

        // 购物小账明细挂在淘汰子分类 lunchB
        let lineItem = NSEntityDescription.insertNewObject(forEntityName: "TransactionLineItem", into: context)
        lineItem.setValue(UUID(), forKey: "id")
        lineItem.setValue(liveTx.id, forKey: "transactionId")
        lineItem.setValue(lunchB.id, forKey: "categoryId")

        try context.save()

        let recordNames: [NSManagedObjectID: String] = [
            diningA.objectID: "rec-primary-01",
            diningB.objectID: "rec-primary-02",
            lunchA.objectID: "rec-sub-01",
            lunchB.objectID: "rec-sub-02",
            customSubB.objectID: "rec-custom-01",
        ]

        let result = try CategoryDuplicateRepair.repair(in: context) { recordNames[$0] }
        XCTAssertEqual(result.removedPrimary, 1)
        XCTAssertEqual(result.removedSecondary, 1)
        XCTAssertEqual(result.mergedGroups, 2)
        XCTAssertEqual(result.remappedTransactions, 2)
        XCTAssertEqual(result.remappedBudgets, 1)
        XCTAssertEqual(result.remappedProjects, 1)
        XCTAssertEqual(result.remappedLineItems, 1)

        // 验证全部外键已原子改挂至保留项
        XCTAssertEqual(liveTx.category?.id, lunchA.id)
        XCTAssertEqual(deletedTx.category?.id, lunchA.id)
        XCTAssertEqual(budget.categoryId, lunchA.id)
        XCTAssertEqual(project.value(forKey: "categoryId") as? UUID, lunchA.id)
        XCTAssertEqual(lineItem.value(forKey: "categoryId") as? UUID, lunchA.id)
        XCTAssertEqual(customSubB.parentId, diningA.id)

        // 幂等校验
        let again = try CategoryDuplicateRepair.repair(in: context) { recordNames[$0] }
        XCTAssertEqual(again.totalRemoved, 0)
    }

    // MARK: - 3. 双端并发确定性防互删

    func test_dualDeviceConcurrentRepair_selectsIdenticalSurvivorRegardlessOfLocalTransactionCount() throws {
        // 设备 A：餐饮 B 有 5 笔账，餐饮 A 有 0 笔账；但餐饮 A 的 recordName 更小
        let account = Account.create(in: context, name: "现金", type: AccountType.cash.rawValue, isDefault: true)
        let diningA = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense",
            isDefault: true, sortOrder: 0
        )
        let diningB = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense",
            isDefault: true, sortOrder: 0
        )
        for _ in 0..<5 {
            _ = makeTransaction(amount: 10, category: diningB, account: account)
        }
        try context.save()

        let recordNames: [NSManagedObjectID: String] = [
            diningA.objectID: "ck-record-A",
            diningB.objectID: "ck-record-B",
        ]
        let resA = try CategoryDuplicateRepair.repair(in: context) { recordNames[$0] }
        XCTAssertEqual(resA.removedPrimary, 1)

        let remaining = try context.fetch(Category.fetchRequest())
        XCTAssertEqual(remaining.count, 1)
        // 必须保留 ck-record-A（不因 B 账单多而选 B），且 5 笔账全部改挂到 A
        XCTAssertEqual(remaining.first?.id, diningA.id)
        let txs = try context.fetch(Transaction.fetchRequest())
        XCTAssertEqual(txs.count, 5)
        XCTAssertTrue(txs.allSatisfy { $0.category?.id == diningA.id })
    }

    // MARK: - 4. 未建立同步身份延迟处理

    func test_missingCloudRecordName_defersMerge() throws {
        let diningA = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true
        )
        _ = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true
        )
        try context.save()

        let result = try CategoryDuplicateRepair.repair(in: context) { oid in
            oid == diningA.objectID ? "ck-only-one" : nil
        }
        XCTAssertEqual(result.totalRemoved, 0)
        XCTAssertEqual(result.deferredGroups, 1)
    }

    // MARK: - 5. 用户自定义外观与排序择优继承

    func test_customizedAppearanceOnDuplicate_inheritedBySurvivor() throws {
        // 保留项保持默认外观；淘汰项被用户改了图标、颜色和排序
        let survivor = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense",
            isDefault: true, sortOrder: 0
        )
        let customizedDuplicate = Category.create(
            in: context, name: "餐饮", icon: "star.fill",
            color: "#123456", type: "expense",
            isDefault: true, sortOrder: 7
        )
        try context.save()

        let names: [NSManagedObjectID: String] = [
            survivor.objectID: "rec-01",
            customizedDuplicate.objectID: "rec-02",
        ]
        let result = try CategoryDuplicateRepair.repair(in: context) { names[$0] }
        XCTAssertEqual(result.removedPrimary, 1)
        XCTAssertEqual(survivor.icon, "star.fill")
        XCTAssertEqual(survivor.color, "#123456")
        XCTAssertEqual(survivor.sortOrder, 7)
    }

    // MARK: - 6. 真预算冲突保守跳过

    func test_conflictingActiveBudgets_skipsGroupConservatively() throws {
        let account = Account.create(in: context, name: "现金", type: AccountType.cash.rawValue, isDefault: true)
        let diningA = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true
        )
        let diningB = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true
        )

        let b1 = Budget(context: context)
        b1.id = UUID(); b1.accountId = account.id; b1.categoryId = diningA.id
        b1.amount = NSDecimalNumber(value: 1000); b1.period = "monthly"
        b1.createdAt = Date(); b1.updatedAt = Date()

        let b2 = Budget(context: context)
        b2.id = UUID(); b2.accountId = account.id; b2.categoryId = diningB.id
        b2.amount = NSDecimalNumber(value: 2000); b2.period = "monthly"
        b2.createdAt = Date(); b2.updatedAt = Date()

        try context.save()

        let names: [NSManagedObjectID: String] = [
            diningA.objectID: "rec-01",
            diningB.objectID: "rec-02",
        ]
        let result = try CategoryDuplicateRepair.repair(in: context) { names[$0] }
        XCTAssertEqual(result.totalRemoved, 0)
        XCTAssertEqual(result.conflictingGroups, 1)
    }

    // MARK: - 7. 跨语言（中/英）预设分类合并

    func test_crossLanguagePresetCategories_mergeIntoSingleTree() throws {
        let cnDining = Category.create(
            in: context, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true
        )
        let cnLunch = Category.create(
            in: context, name: "午餐", icon: "finance_lunch",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true, parentId: cnDining.id
        )
        let enDining = Category.create(
            in: context, name: "Food & Drink", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true
        )
        let enLunch = Category.create(
            in: context, name: "Lunch", icon: "finance_lunch",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true, parentId: enDining.id
        )
        try context.save()

        let names: [NSManagedObjectID: String] = [
            cnDining.objectID: "rec-01",
            enDining.objectID: "rec-02",
            cnLunch.objectID: "rec-03",
            enLunch.objectID: "rec-04",
        ]
        let result = try CategoryDuplicateRepair.repair(in: context) { names[$0] }
        XCTAssertEqual(result.removedPrimary, 1)
        XCTAssertEqual(result.removedSecondary, 1)
    }

    // MARK: - 8. 跨父级同名与纯用户自建分类不误伤

    func test_crossParentSameNameAndUserCustomCategories_neverAutoMerged() throws {
        let shopping = Category.create(in: context, name: "购物", icon: "cat_shopping", color: "#C46E66", type: "expense", isDefault: true)
        let giftInShopping = Category.create(in: context, name: "礼物", icon: "finance_gift", color: "#C46E66", type: "expense", isDefault: true, parentId: shopping.id)

        let relation = Category.create(in: context, name: "人情", icon: "cat_relation", color: "#C48A28", type: "expense", isDefault: true)
        let giftInRelation = Category.create(in: context, name: "礼物", icon: "finance_present", color: "#C48A28", type: "expense", isDefault: true, parentId: relation.id)

        let customA = Category.create(in: context, name: "我的私房钱", icon: "tag.fill", color: "#111111", type: "expense", isDefault: false)
        let customB = Category.create(in: context, name: "我的私房钱", icon: "tag.fill", color: "#222222", type: "expense", isDefault: false)
        try context.save()

        let names: [NSManagedObjectID: String] = [
            shopping.objectID: "r1", giftInShopping.objectID: "r2",
            relation.objectID: "r3", giftInRelation.objectID: "r4",
            customA.objectID: "r5", customB.objectID: "r6",
        ]
        let result = try CategoryDuplicateRepair.repair(in: context) { names[$0] }
        XCTAssertEqual(result.totalRemoved, 0)
    }

    // MARK: - 9. 重装误种精准让位 + 删过的预设绝不复活

    func test_seedRevivalRepair_yieldsFreshCategoriesAndNeverRevivesDeletedPresets() throws {
        SeedRevivalRepair.recordSeedMoment(defaults: testDefaults)

        // 本次重装抢跑种下的固定 UUID 分类：餐饮 + 娱乐
        let diningID = FinanceSeedIdentity.primaryCategoryID(typeRaw: "expense", canonicalHansName: "餐饮")
        let entertainID = FinanceSeedIdentity.primaryCategoryID(typeRaw: "expense", canonicalHansName: "娱乐")

        let freshDining = Category.create(
            in: context, id: diningID, name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true
        )
        let freshEntertain = Category.create(
            in: context, id: entertainID, name: "娱乐", icon: "cat_entertain",
            color: HoloEntityPalette.plumRose.lightHex, type: "expense", isDefault: true
        )
        try context.save()
        SeedRevivalRepair.recordFreshSeededCategories(
            [freshDining.objectID, freshEntertain.objectID],
            defaults: testDefaults
        )

        // 随后 iCloud 回流了老用户的真实数据：改过颜色的餐饮 + 已软删进回收站的娱乐
        let cloudDining = Category.create(
            in: context, id: diningID, name: "餐饮", icon: "star.fill",
            color: "#ABCDEF", type: "expense", isDefault: true
        )
        let cloudDeletedEntertain = Category.create(
            in: context, id: entertainID, name: "娱乐", icon: "cat_entertain",
            color: HoloEntityPalette.plumRose.lightHex, type: "expense", isDefault: true
        )
        cloudDeletedEntertain.deletedAt = Date().addingTimeInterval(-86400)
        try context.save()

        SeedRevivalRepair.repairIfNeeded(context: context, defaults: testDefaults)

        let remaining = try context.fetch(Category.fetchRequest())
        let liveDining = remaining.filter { $0.name == "餐饮" && $0.deletedAt == nil }
        let liveEntertain = remaining.filter { $0.name == "娱乐" && $0.deletedAt == nil }

        XCTAssertEqual(liveDining.count, 1)
        XCTAssertEqual(liveDining.first?.objectID, cloudDining.objectID)
        XCTAssertEqual(liveDining.first?.color, "#ABCDEF", "云端用户自定义颜色绝不被新种默认行覆盖")
        XCTAssertEqual(liveEntertain.count, 0, "用户以前删掉的预设分类绝不复活")
    }

    // MARK: - 10. 真新用户新建自定义分类零误伤

    func test_seedRevivalRepair_genuineNewUserAddingCustomCategory_zeroDeletion() throws {
        SeedRevivalRepair.recordSeedMoment(defaults: testDefaults)

        let freshDining = Category.create(
            in: context,
            id: FinanceSeedIdentity.primaryCategoryID(typeRaw: "expense", canonicalHansName: "餐饮"),
            name: "餐饮", icon: "cat_food",
            color: HoloEntityPalette.terracotta.lightHex, type: "expense", isDefault: true
        )
        try context.save()
        SeedRevivalRepair.recordFreshSeededCategories([freshDining.objectID], defaults: testDefaults)

        // 真新用户手动新建自定义分类（isDefault == false）
        _ = Category.create(
            in: context, name: "奶茶专项", icon: "cup.and.saucer",
            color: "#998877", type: "expense", isDefault: false, parentId: freshDining.id
        )
        try context.save()

        SeedRevivalRepair.repairIfNeeded(context: context, defaults: testDefaults)

        let all = try context.fetch(Category.fetchRequest())
        XCTAssertEqual(all.count, 2, "真新用户的默认分类与自定义分类必须零误伤")
    }

    // MARK: - 11. 同级重名校验

    func test_hasDuplicateSiblingCategoryName_respectsScopeAndExclusion() async throws {
        let repo = FinanceRepository(context: context)
        let dining = Category.create(in: context, name: "餐饮", icon: "cat_food", color: "#D96838", type: "expense", isDefault: true)
        let shopping = Category.create(in: context, name: "购物", icon: "cat_shopping", color: "#C46E66", type: "expense", isDefault: true)
        let lunch = Category.create(in: context, name: "午餐", icon: "finance_lunch", color: "#D96838", type: "expense", isDefault: true, parentId: dining.id)
        try context.save()

        // 同级重名（含首尾空格）拦截
        let dupTop = await repo.hasDuplicateSiblingCategoryName(" 餐饮 ", type: .expense, parentId: nil)
        XCTAssertTrue(dupTop)

        // 排除自身时放行（编辑改图标不改名）
        let selfEdit = await repo.hasDuplicateSiblingCategoryName("餐饮", type: .expense, parentId: nil, excludingCategoryId: dining.id)
        XCTAssertFalse(selfEdit)

        // 跨收支类型不冲突
        let otherType = await repo.hasDuplicateSiblingCategoryName("餐饮", type: .income, parentId: nil)
        XCTAssertFalse(otherType)

        // 跨父级不冲突
        let otherParent = await repo.hasDuplicateSiblingCategoryName("午餐", type: .expense, parentId: shopping.id)
        XCTAssertFalse(otherParent)

        // 同父级重名拦截
        let sameParent = await repo.hasDuplicateSiblingCategoryName("午餐", type: .expense, parentId: dining.id)
        XCTAssertTrue(sameParent)
        _ = lunch
    }

    // MARK: - Helpers

    private func makeTransaction(amount: Decimal, category: Category, account: Account) -> Transaction {
        let tx = Transaction(context: context)
        tx.id = UUID()
        tx.amount = NSDecimalNumber(decimal: amount)
        tx.type = category.type
        tx.category = category
        tx.account = account
        tx.date = Date()
        tx.createdAt = Date()
        tx.updatedAt = Date()
        return tx
    }
}
