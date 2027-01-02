//
//  MatchCategoryResilienceTests.swift
//  HoloTests
//
//  分类匹配必须有完整父链；同名一级的健康分类可以复用，孤儿不能继续入账。
//  与 CategoryOrphanRepairTests 互补：父链恢复前保留历史，但拒绝新的孤儿引用。
//

import XCTest
import CoreData
@testable import Holo

// iOS 26 SDK 的某模块也导出 Category 名字，与 Holo.Category 冲突；
// 显式指回被测类型
private typealias Category = Holo.Category

@MainActor
final class MatchCategoryResilienceTests: XCTestCase {

    private var context: NSManagedObjectContext!

    override func setUp() {
        super.setUp()
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try? CoreDataTestSupport.clearAllEntities(context)
    }

    override func tearDown() {
        try? CoreDataTestSupport.clearAllEntities(context)
        context = nil
        super.tearDown()
    }

    // MARK: - Helpers

    @discardableResult
    private func makeCategory(
        name: String,
        type: String = "expense",
        parentId: UUID? = nil,
        id: UUID = UUID()
    ) -> Category {
        let category = Category.create(
            in: context,
            name: name,
            icon: "tag",
            color: "#13A4EC",
            type: type,
            isDefault: false,
            parentId: parentId,
            isSystem: false
        )
        category.id = id
        return category
    }

    private var currentMealSub: String {
        let hour = Calendar.current.component(.hour, from: Date())
        return CategoryCandidateResolver.mealSubCategoryForHour(hour)
    }

    private func match(
        primary: String?,
        sub: String?,
        candidate: String?,
        hint: String?,
        categories: [Category]
    ) async -> Category? {
        await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: primary,
            subCategory: sub,
            categoryCandidate: candidate,
            normalizedCategoryCandidate: nil,
            semanticCategoryHint: hint,
            note: candidate ?? "",
            type: .expense,
            categories: categories
        )
    }

    // MARK: - 场景A：孤儿子分类不可作为新账目候选

    func test孤儿库_语义提示餐饮_拒绝孤儿() async throws {
        let dining = makeCategory(name: "餐饮")
        let meal = makeCategory(name: currentMealSub, parentId: UUID()) // 悬空父
        try context.save()

        let matched = await match(
            primary: nil, sub: nil, candidate: "酸汤肥牛", hint: "餐饮",
            categories: [dining, meal]
        )

        XCTAssertNil(matched, "缺失父级的二级分类不得继续入账")
    }

    // MARK: - 场景B：一级分类重复（first 命中无子类的那条），兜底仍能落位

    func test一级重复_语义提示餐饮_落当前餐次() async throws {
        let diningGhost = makeCategory(name: "餐饮")            // 无子类挂靠
        let diningReal = makeCategory(name: "餐饮")             // 子类实际挂这条
        let meal = makeCategory(name: currentMealSub, parentId: diningReal.id)
        try context.save()

        let matched = await match(
            primary: nil, sub: nil, candidate: "酸汤肥牛", hint: "餐饮",
            categories: [diningGhost, diningReal, meal]         // ghost 在前，first 拿到它
        )

        XCTAssertEqual(matched?.id, meal.id, "一级重复时按名字退化查找，不落待分类")
    }

    // MARK: - 场景C：AI 直选也不能绕过父链校验

    func testAI直选_孤儿子类_拒绝匹配() async throws {
        let dining = makeCategory(name: "餐饮")
        let meal = makeCategory(name: currentMealSub, parentId: UUID()) // 悬空父
        try context.save()

        let matched = await match(
            primary: "餐饮", sub: currentMealSub, candidate: "酸汤肥牛", hint: "餐饮",
            categories: [dining, meal]
        )

        XCTAssertNil(matched, "AI 给出名字不能代替真实父级身份")
    }

    // MARK: - 场景D（回归）：健康库 + AI 直选，正常挂接命中

    func test健康库_AI直选_挂接正常的子类命中() async throws {
        let dining = makeCategory(name: "餐饮")
        let meal = makeCategory(name: currentMealSub, parentId: dining.id)
        try context.save()

        let matched = await match(
            primary: "餐饮", sub: currentMealSub, candidate: "酸汤肥牛", hint: "餐饮",
            categories: [dining, meal]
        )

        XCTAssertEqual(matched?.id, meal.id)
    }
    func test同名二级_先出现错误父级_仍命中正确父级() throws {
        let shopping = makeCategory(name: "购物")
        let dining = makeCategory(name: "餐饮")
        let wrong = makeCategory(name: "饮品", parentId: shopping.id)
        let correct = makeCategory(name: "饮品", parentId: dining.id)
        try context.save()
        let matched = CategoryMatcherService.shared.matchSingle(primaryCategory: "餐饮", subCategory: "饮品",
            type: .expense, categories: [shopping, dining, wrong, correct])
        XCTAssertEqual(matched.matchedCategory?.id, correct.id)
    }

    func test缺省一级_同名二级分属不同父级_不猜归属() throws {
        let dining = makeCategory(name: "餐饮")
        let shopping = makeCategory(name: "购物")
        let a = makeCategory(name: "饮品", parentId: dining.id)
        let b = makeCategory(name: "饮品", parentId: shopping.id)
        try context.save()
        XCTAssertNil(CategoryMatcherService.shared.matchExistingCategoryByCandidate("饮品",
            primaryCategory: "", type: .expense, categories: [dining, shopping, a, b]))
    }

    func test语义提示_其他一级下同名餐次_不能跨父级兜底() async throws {
        let dining = makeCategory(name: "餐饮")
        let shopping = makeCategory(name: "购物")
        let wrong = makeCategory(name: currentMealSub, parentId: shopping.id)
        try context.save()
        let matched = await match(primary: nil, sub: nil, candidate: "酸汤肥牛", hint: "餐饮",
            categories: [dining, shopping, wrong])
        XCTAssertNil(matched)
    }

    func test默认目录_三语名称与历史图标均可识别() throws {
        let catalog = FinanceCategoryRepairCatalog.standardHierarchies()
        let dining = try XCTUnwrap(catalog.first { $0.type == "expense" && $0.parentNames.contains("餐饮") })
        XCTAssertTrue(dining.parentNames.contains("food & drink"))
        XCTAssertTrue(Set(["午餐", "晚餐", "饮品", "咖啡", "水果", "啤酒", "夜宵"]).isSubset(of: dining.childNames))
        XCTAssertEqual(dining.childIcons["饮品"], ["finance_drink"])
        XCTAssertEqual(dining.childIcons["飲品"], ["finance_drink"])
        XCTAssertEqual(dining.childIcons["drinks"], ["finance_drink"])
    }

    func test后台恢复_单个默认饮品无需用户确认() throws {
        let parent = makeCategory(name: "餐饮"); parent.isDefault = true
        let child = makeCategory(name: "饮品", parentId: UUID())
        child.isDefault = true; child.icon = "finance_drink"
        try context.save()
        let auditDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("category-automatic-" + UUID().uuidString)
        let result = try CategoryParentRepairService.repairAutomatically(in: context,
            hierarchies: FinanceCategoryRepairCatalog.standardHierarchies(), receiptDirectory: auditDirectory)
        XCTAssertEqual(result.repairedCategories, 1)
        XCTAssertEqual(child.parentId, parent.id)
        XCTAssertEqual(try CategoryParentRepairService.repairAutomatically(in: context,
            hierarchies: FinanceCategoryRepairCatalog.standardHierarchies(), receiptDirectory: auditDirectory).repairedCategories, 0)
    }

    // MARK: - 截图记账转账/红包默认科目（2026-11-06 转账开放方案 §2.3）

    private func makeTransferSeedTree() -> [Category] {
        let other = makeCategory(name: "其他")
        let social = makeCategory(name: "人情")
        let socialIncome = makeCategory(name: "人情来往", type: "income")
        return [
            other, social, socialIncome,
            makeCategory(name: "转账", parentId: other.id),
            makeCategory(name: "红包礼金", parentId: social.id),
            makeCategory(name: "转入", type: "income", parentId: socialIncome.id),
            makeCategory(name: "红包", type: "income", parentId: socialIncome.id),
        ]
    }

    /// 对方名是唯一线索（没有说明、没有语义大类）：只剩转账兜底能接住
    private func matchTransfer(kind: String?, type: TransactionType, categories: [Category]) async -> Category? {
        await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: nil, subCategory: nil,
            categoryCandidate: "王小明", normalizedCategoryCandidate: nil, semanticCategoryHint: nil,
            note: "王小明", type: type, categories: categories, transferKind: kind
        )
    }

    func test转账兜底_方向乘类型落种子科目() async throws {
        let categories = makeTransferSeedTree()
        try context.save()
        let sentTransfer = await matchTransfer(kind: "transfer", type: .expense, categories: categories)
        let sentRedPacket = await matchTransfer(kind: "red_packet", type: .expense, categories: categories)
        let receivedTransfer = await matchTransfer(kind: "transfer", type: .income, categories: categories)
        let receivedRedPacket = await matchTransfer(kind: "red_packet", type: .income, categories: categories)
        let notTransfer = await matchTransfer(kind: nil, type: .expense, categories: categories)
        XCTAssertEqual(sentTransfer?.name, "转账")
        XCTAssertEqual(sentRedPacket?.name, "红包礼金")
        XCTAssertEqual(receivedTransfer?.name, "转入")
        XCTAssertEqual(receivedRedPacket?.name, "红包")
        XCTAssertNil(notTransfer, "非转账交易不走转账兜底，仍交调用方落待分类")
    }

    func test转账兜底_英文种子库按三语名命中() async throws {
        let socialIncome = makeCategory(name: "Social Income", type: "income")
        let transferIn = makeCategory(name: "Transfer In", type: "income", parentId: socialIncome.id)
        try context.save()
        let matched = await matchTransfer(kind: "transfer", type: .income, categories: [socialIncome, transferIn])
        XCTAssertEqual(matched?.id, transferIn.id, "英文种子语言的库也要落到「转入」")
    }

    func test转账兜底_转账说明看得出用途时用途优先() async throws {
        let housing = makeCategory(name: "居住")
        let rent = makeCategory(name: "房租", parentId: housing.id)
        let categories = makeTransferSeedTree() + [housing, rent]
        try context.save()
        let matched = await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: nil, subCategory: nil,
            categoryCandidate: "王小明", normalizedCategoryCandidate: "房租", semanticCategoryHint: "居住",
            note: "王小明", type: .expense, categories: categories, transferKind: "transfer"
        )
        XCTAssertEqual(matched?.id, rent.id, "兜底只在全部线索落空时生效，不抢用途科目")
    }

    func test数据驱动纯度检验_自动拦掉任意跨分类多义词且放行高纯度专属词() {
        let mixedSamples: [(note: String, subCategory: String)] = [
            ("中国联通手机话费", "话费"),
            ("充手机费", "话费"),
            ("给爸爸买荣耀手机", "送礼"),
            ("买手机膜", "数码"),
            ("给客户买咖啡礼盒", "送礼"),
            ("瑞幸咖啡", "咖啡"),
            ("给孩子买玩具车", "日用"),
            ("洗车", "洗车"),
            ("大福驱虫", "宠物"),
            ("大福猫粮", "宠物"),
            ("大福体检", "宠物"),
        ]

        // 「手机」「咖啡」「车」在真实账本跨多个分类（纯度 < 85%），无需任何硬编码黑名单即自动拒绝
        XCTAssertFalse(
            CategoryLearnedMapping.hasSufficientLedgerPurity(
                pattern: "手机", matchType: .contains, targetSubCategory: "话费", historicalSamples: mixedSamples
            )
        )
        XCTAssertFalse(
            CategoryLearnedMapping.hasSufficientLedgerPurity(
                pattern: "咖啡", matchType: .contains, targetSubCategory: "咖啡", historicalSamples: mixedSamples
            )
        )
        XCTAssertFalse(
            CategoryLearnedMapping.hasSufficientLedgerPurity(
                pattern: "车", matchType: .contains, targetSubCategory: "洗车", historicalSamples: mixedSamples
            )
        )
        // 高纯度专属词（100% 落在宠物）正常放行
        XCTAssertTrue(
            CategoryLearnedMapping.hasSufficientLedgerPurity(
                pattern: "大福", matchType: .contains, targetSubCategory: "宠物", historicalSamples: mixedSamples
            )
        )
    }

    func test自动归纳模糊规则不覆盖AI明确科目_多领域跨语境防劫持矩阵() async throws {
        let social = makeCategory(name: "人情")
        let gift = makeCategory(name: "送礼", parentId: social.id)
        let other = makeCategory(name: "其他")
        let phoneBill = makeCategory(name: "话费", parentId: other.id)
        let shopping = makeCategory(name: "购物")
        let daily = makeCategory(name: "日用", parentId: shopping.id)
        let transport = makeCategory(name: "交通")
        let fuel = makeCategory(name: "加油", parentId: transport.id)
        let dining = makeCategory(name: "餐饮")
        let coffee = makeCategory(name: "咖啡", parentId: dining.id)
        let allCategories = [social, gift, other, phoneBill, shopping, daily, transport, fuel, dining, coffee]
        try context.save()

        let rules = [
            CategoryLearnedMapping.InductionRule(
                pattern: "手机", matchType: .contains, targetPrimary: "其他", targetSub: "话费",
                transactionType: TransactionType.expense.rawValue, sampleCount: 3, createdAt: Date()
            ),
            CategoryLearnedMapping.InductionRule(
                pattern: "车", matchType: .contains, targetPrimary: "交通", targetSub: "加油",
                transactionType: TransactionType.expense.rawValue, sampleCount: 3, createdAt: Date()
            ),
            CategoryLearnedMapping.InductionRule(
                pattern: "咖啡", matchType: .contains, targetPrimary: "餐饮", targetSub: "咖啡",
                transactionType: TransactionType.expense.rawValue, sampleCount: 3, createdAt: Date()
            ),
        ]
        rules.forEach { CategoryLearningStore.shared.upsertRule($0) }
        defer { rules.forEach { CategoryLearningStore.shared.removeRule(matching: $0) } }

        // 场景 1：给爸爸买荣耀手机 → AI 给 人情/送礼，不被「手机→话费」劫持
        let phoneGift = await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: "人情", subCategory: "送礼", categoryCandidate: "送礼",
            normalizedCategoryCandidate: nil, semanticCategoryHint: "人情",
            note: "给爸爸买荣耀手机", type: .expense, categories: allCategories
        )
        XCTAssertEqual(phoneGift?.id, gift.id)

        // 场景 2：给孩子买玩具车 → AI 给 购物/日用，不被「车→加油」劫持
        let toyCar = await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: "购物", subCategory: "日用", categoryCandidate: "日用",
            normalizedCategoryCandidate: nil, semanticCategoryHint: "购物",
            note: "给孩子买玩具车", type: .expense, categories: allCategories
        )
        XCTAssertEqual(toyCar?.id, daily.id)

        // 场景 3：给客户买咖啡礼盒 → AI 给 人情/送礼，不被「咖啡→咖啡」劫持
        let coffeeGift = await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: "人情", subCategory: "送礼", categoryCandidate: "送礼",
            normalizedCategoryCandidate: nil, semanticCategoryHint: "人情",
            note: "给客户买咖啡礼盒", type: .expense, categories: allCategories
        )
        XCTAssertEqual(coffeeGift?.id, gift.id)

        // 场景 4：AI 未给出明确科目时，自动归纳规则仍正常兜底
        let fallback = await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: nil, subCategory: nil, categoryCandidate: nil,
            normalizedCategoryCandidate: nil, semanticCategoryHint: nil,
            note: "联通手机套餐", type: .expense, categories: allCategories
        )
        XCTAssertEqual(fallback?.id, phoneBill.id)
    }

    func test精确映射与用户手动规则仍保持最高优先级_且长句局部短词不误劫持() async throws {
        let dining = makeCategory(name: "餐饮")
        let supermarket = makeCategory(name: "超市", parentId: dining.id)
        let coffee = makeCategory(name: "咖啡", parentId: dining.id)
        let other = makeCategory(name: "其他")
        let tobacco = makeCategory(name: "烟酒", parentId: other.id)
        let social = makeCategory(name: "人情")
        let gift = makeCategory(name: "送礼", parentId: social.id)
        let allCategories = [dining, supermarket, coffee, other, tobacco, social, gift]
        try context.save()

        // 1. 具体商户精确映射（前缀命中分店后缀）：保持高于 AI
        CategoryLearnedMapping.record(
            candidate: "兴悦超市测试店",
            type: .expense,
            targetPrimary: "其他",
            targetSub: "烟酒"
        )
        defer { CategoryLearnedMapping.remove(candidate: "兴悦超市测试店", type: .expense) }

        let merchantMatched = await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: "餐饮", subCategory: "超市", categoryCandidate: "超市",
            normalizedCategoryCandidate: nil, semanticCategoryHint: "餐饮",
            note: "兴悦超市测试店(高新分店)", type: .expense, categories: allCategories
        )
        XCTAssertEqual(merchantMatched?.id, tobacco.id, "前缀命中的具体商户学习映射应继续优先于 AI")

        // 2. 埋在长句中间且占比 < 50% 的 3 字已学词：不应劫持 AI 明确给出的语义分类
        CategoryLearnedMapping.record(
            candidate: "星巴克",
            type: .expense,
            targetPrimary: "餐饮",
            targetSub: "咖啡"
        )
        defer { CategoryLearnedMapping.remove(candidate: "星巴克", type: .expense) }

        let longSentenceGift = await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: "人情", subCategory: "送礼", categoryCandidate: "送礼",
            normalizedCategoryCandidate: nil, semanticCategoryHint: "人情",
            note: "给老客户买星巴克中秋礼盒装", type: .expense, categories: allCategories
        )
        XCTAssertEqual(longSentenceGift?.id, gift.id, "自然语言长句中的局部短词不应压过 AI 语义判断")

        // 3. 用户手动创建的规则（sampleCount == 0）保持最高优先级
        let manualRule = CategoryLearnedMapping.InductionRule(
            pattern: "测试烟草词",
            matchType: .contains,
            targetPrimary: "其他",
            targetSub: "烟酒",
            transactionType: TransactionType.expense.rawValue,
            sampleCount: 0,
            createdAt: Date()
        )
        CategoryLearningStore.shared.upsertRule(manualRule)
        defer { CategoryLearningStore.shared.removeRule(matching: manualRule) }

        let manualMatched = await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: "餐饮", subCategory: "超市", categoryCandidate: "超市",
            normalizedCategoryCandidate: nil, semanticCategoryHint: "餐饮",
            note: "某店测试烟草词消费", type: .expense, categories: allCategories
        )
        XCTAssertEqual(manualMatched?.id, tobacco.id, "用户手动创建的规则应保持高于 AI")
    }

    func test复合分类路径拆解支持无空格短横线和中点且不误拆英文() {
        let hyphen = ChatAgentLocalWriteAdapter.splitCompositeCategoryPath("人情-送礼")
        XCTAssertEqual(hyphen?.primary, "人情")
        XCTAssertEqual(hyphen?.sub, "送礼")

        let dot = ChatAgentLocalWriteAdapter.splitCompositeCategoryPath("人情·送礼")
        XCTAssertEqual(dot?.primary, "人情")
        XCTAssertEqual(dot?.sub, "送礼")

        let colon = ChatAgentLocalWriteAdapter.splitCompositeCategoryPath("其他：话费")
        XCTAssertEqual(colon?.primary, "其他")
        XCTAssertEqual(colon?.sub, "话费")

        XCTAssertNil(ChatAgentLocalWriteAdapter.splitCompositeCategoryPath("T-shirt"))
        XCTAssertNil(ChatAgentLocalWriteAdapter.splitCompositeCategoryPath("Wi-Fi"))
    }

    func test思考轨迹三态文案契约与历史旧消息通用归一化() {
        // 1. 新消息携带结构化 completedTitle：运行中展示进行中，完成后展示结构化完成态
        let structuredStep = ChatThinkingStep(
            id: "s1",
            title: "正在处理账单记录…",
            completedTitle: "已处理账单记录",
            state: .running,
            domainLabel: "账单"
        )
        XCTAssertEqual(structuredStep.displayTitle(traceStatus: .running), "正在处理账单记录…")
        XCTAssertEqual(structuredStep.displayTitle(traceStatus: .completed), "已处理账单记录")

        // 2. 历史旧消息无 completedTitle：对任意未枚举过的动词通用归一化，零硬编码词表
        XCTAssertEqual(ChatThinkingTrace.completedVerb(from: "正在处理账单记录…"), "已处理账单记录")
        XCTAssertEqual(ChatThinkingTrace.completedVerb(from: "正在处理任务日程..."), "已处理任务日程")
        XCTAssertEqual(ChatThinkingTrace.completedVerb(from: "正在同步年度预算…"), "已同步年度预算")
        XCTAssertEqual(ChatThinkingTrace.completedVerb(from: "正在校准账户余额…"), "已校准账户余额")

        var trace = ChatThinkingTrace()
        trace.markToolsStarted([structuredStep])
        trace.markCompleted(memoryReferences: [])
        XCTAssertEqual(trace.status, .completed)
        XCTAssertEqual(trace.steps.first?.state, .done, "轨迹完成时不得残留运行中步骤")
        XCTAssertEqual(trace.collapsedSummaryText, "已处理账单记录")
    }

}
