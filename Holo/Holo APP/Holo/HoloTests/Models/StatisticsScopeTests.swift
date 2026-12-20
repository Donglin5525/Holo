//
//  StatisticsScopeTests.swift
//  HoloTests
//
//  统计维度筛选（账户/项目/对象/标签下钻）数据层单测：
//  - scope 谓词：单账户 / 单项目 / 交集 / 默认全量（既有消费点零回归）
//  - 归档账户可选可筛（历史交易不消失）
//  - 账户/项目排行聚合：降序、占比、退款负冲、已删项目剔除
//  - 单账户累计余额（账户维度余额线起点）
//  - 对象 / 标签条件：TagScopeFilter 包含与排除、空选择不筛、与项目条件取「且」、取数后内存过滤、tagStats 带 scope
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class StatisticsScopeTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: FinanceRepository!
    private var projectRepo: FinanceProjectRepository!
    private var cashAccount: Account!
    private var wechatAccount: Account!
    private var lunchCategory: Holo.Category!

    /// 统计时间窗：过去 1 小时 ~ 未来 1 小时（造数都落在「已发生」口径内）
    private var window: (start: Date, end: Date) {
        (Date().addingTimeInterval(-3600), Date().addingTimeInterval(3600))
    }

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Category", "Account", "Budget", "FinanceProject"])

        repo = FinanceRepository(context: context)
        projectRepo = FinanceProjectRepository(finance: repo)
        cashAccount = try repo.addAccount(name: "现金", type: .cash, initialBalance: 0)
        wechatAccount = try repo.addAccount(name: "微信支付", type: .digital, initialBalance: 0)

        let parentCategory = Holo.Category.create(
            in: context, name: "餐饮", icon: "fork.knife", color: "#FF9500",
            type: TransactionType.expense.rawValue
        )
        lunchCategory = Holo.Category.create(
            in: context, name: "午餐", icon: "fork.knife", color: "#FF9500",
            type: TransactionType.expense.rawValue, parentId: parentCategory.id
        )
        try? context.save()
    }

    // MARK: - Helpers

    @discardableResult
    private func addExpense(
        _ amount: Decimal,
        account: Account,
        project: FinanceProject? = nil,
        date: Date = Date(),
        tags: [String]? = nil
    ) async throws -> Transaction {
        try await repo.addTransaction(
            amount: amount, type: .expense, category: lunchCategory,
            account: account, date: date, note: nil, tags: tags, financeProject: project
        )
    }

    private func statisticsIds(scope: StatisticsScope) async throws -> [UUID] {
        let w = window
        let txns = try await repo.getStatisticsTransactions(from: w.start, to: w.end, scope: scope)
        return txns.map { $0.id }
    }

    // MARK: - scope 谓词

    func test_scope_accountFilter_returnsOnlyThatAccount() async throws {
        let t1 = try await addExpense(30, account: cashAccount)
        let t2 = try await addExpense(50, account: wechatAccount)

        let ids = try await statisticsIds(scope: StatisticsScope(accountId: cashAccount.id, financeProjectId: nil))
        XCTAssertEqual(Set(ids), [t1.id], "账户筛选只应收该账户的交易")
    }

    func test_scope_projectFilter_returnsOnlyProjectTransactions() async throws {
        let project = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")
        let t1 = try await addExpense(100, account: cashAccount, project: project)
        _ = try await addExpense(20, account: cashAccount)

        let ids = try await statisticsIds(scope: StatisticsScope(accountId: nil, financeProjectId: project.id))
        XCTAssertEqual(Set(ids), [t1.id], "项目筛选只收回挂靠该项目的交易")
    }

    func test_scope_accountAndProject_intersect() async throws {
        let project = try projectRepo.create(name: "装修", icon: "🔨", color: "#8B5CF6")
        let t1 = try await addExpense(100, account: cashAccount, project: project)     // 命中交集
        _ = try await addExpense(80, account: cashAccount)                              // 只命中账户
        _ = try await addExpense(60, account: wechatAccount, project: project)          // 只命中项目

        let scope = StatisticsScope(accountId: cashAccount.id, financeProjectId: project.id)
        let ids = try await statisticsIds(scope: scope)
        XCTAssertEqual(Set(ids), [t1.id], "账户+项目同时筛选应取交集")
    }

    func test_scope_defaultAll_returnsEverything_zeroRegression() async throws {
        let t1 = try await addExpense(30, account: cashAccount)
        let t2 = try await addExpense(50, account: wechatAccount)

        // 不传 scope（既有消费点的调用形态）必须等价于全量
        let w = window
        let defaultTxns = try await repo.getStatisticsTransactions(from: w.start, to: w.end)
        XCTAssertEqual(Set(defaultTxns.map { $0.id }), [t1.id, t2.id])
        let allTxns = try await repo.getStatisticsTransactions(from: w.start, to: w.end, scope: .all)
        XCTAssertEqual(Set(allTxns.map { $0.id }), [t1.id, t2.id])
    }

    func test_scope_archivedAccount_stillSelectable() async throws {
        let oldCard = try repo.addAccount(name: "旧储蓄卡", type: .bank, initialBalance: 0)
        let t1 = try await addExpense(120, account: oldCard)
        try repo.archiveAccount(oldCard)

        let ids = try await statisticsIds(scope: StatisticsScope(accountId: oldCard.id, financeProjectId: nil))
        XCTAssertEqual(Set(ids), [t1.id], "归档账户的历史交易在选中它时必须可见")
    }

    // MARK: - 排行聚合

    func test_accountAggregations_rankByExpenseDescending() async throws {
        try await addExpense(30, account: cashAccount)
        try await addExpense(80, account: wechatAccount)
        try await addExpense(20, account: cashAccount)

        let w = window
        let rankings = try await repo.getAccountAggregations(from: w.start, to: w.end)

        XCTAssertEqual(rankings.count, 2)
        XCTAssertEqual(rankings[0].account.id, wechatAccount.id, "微信 80 应排第一")
        XCTAssertEqual(rankings[0].expense, 80)
        XCTAssertEqual(rankings[0].income, 0)
        XCTAssertEqual(rankings[1].account.id, cashAccount.id, "现金 30+20=50 第二")
        XCTAssertEqual(rankings[1].expense, 50)
        // 占比 = 占本期总支出（130），与汇总卡口径一致
        XCTAssertEqual(rankings[0].percentage, 80.0 * 100 / 130, accuracy: 0.01)
        XCTAssertEqual(rankings[1].percentage, 50.0 * 100 / 130, accuracy: 0.01)
    }

    func test_accountAggregations_refundOffsetsExpense() async throws {
        let t1 = try await addExpense(100, account: wechatAccount)
        // 退款笔：物理上是 income，但统计口径按负支出冲减该账户
        let refund = Transaction(context: context)
        refund.id = UUID()
        refund.amount = NSDecimalNumber(decimal: 40)
        refund.type = TransactionType.income.rawValue
        refund.category = lunchCategory
        refund.account = wechatAccount
        refund.date = Date()
        refund.refundOfTransactionId = t1.id
        try context.save()

        let w = window
        let rankings = try await repo.getAccountAggregations(from: w.start, to: w.end)

        XCTAssertEqual(rankings.first { $0.account.id == wechatAccount.id }?.expense, 60, "退款应负冲该账户支出：100-40=60")
    }

    func test_financeProjectAggregations_excludeDeletedProject() async throws {
        let tokyo = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")
        let decor = try projectRepo.create(name: "装修", icon: "🔨", color: "#8B5CF6")
        try await addExpense(100, account: cashAccount, project: tokyo)
        try await addExpense(80, account: cashAccount, project: decor)
        try await addExpense(20, account: cashAccount)

        try projectRepo.deleteProject(decor)

        let w = window
        let rankings = try await repo.getFinanceProjectAggregations(from: w.start, to: w.end)

        XCTAssertEqual(rankings.count, 1, "已删项目的挂靠交易不计入排行")
        XCTAssertEqual(rankings[0].project.id, tokyo.id)
        XCTAssertEqual(rankings[0].expense, 100)
        // 占比分母 = 本期总支出（200，含挂已删项目的 80 与未挂项目的 20），
        // 与汇总卡口径一致；排行只展示仍存在的项目
        XCTAssertEqual(rankings[0].percentage, 50, accuracy: 0.01)
    }

    func test_financeProjectAggregations_scopeSlicedByAccount() async throws {
        let tokyo = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")
        try await addExpense(100, account: cashAccount, project: tokyo)
        try await addExpense(60, account: wechatAccount, project: tokyo)

        let w = window
        let rankings = try await repo.getFinanceProjectAggregations(
            from: w.start, to: w.end,
            scope: StatisticsScope(accountId: wechatAccount.id, financeProjectId: nil)
        )

        XCTAssertEqual(rankings.first?.expense, 60, "账户切片下的项目排行只算该账户支出")
    }

    // MARK: - 分类聚合带维度

    func test_topLevelCategoryAggregations_respectScope() async throws {
        try await addExpense(30, account: cashAccount)
        try await addExpense(50, account: wechatAccount)

        let w = window
        let aggAll = try await repo.getTopLevelCategoryAggregations(from: w.start, to: w.end, type: .expense)
        let aggScoped = try await repo.getTopLevelCategoryAggregations(
            from: w.start, to: w.end, type: .expense,
            scope: StatisticsScope(accountId: wechatAccount.id, financeProjectId: nil)
        )

        XCTAssertEqual(aggAll.first?.amount, 80)
        XCTAssertEqual(aggScoped.first?.amount, 50, "维度筛选下的分类聚合只算该维度金额")
    }

    // MARK: - 项目内分类下钻（2026-10-04 项目×分类交叉查看）

    /// 项目子视图「点分类横条展开二级」的数据通道：二级聚合带项目范围，
    /// 退款负冲到二级、范围外交易不计入（记账规则要求交易挂二级科目，不造直挂一级数据）
    func test_subCategoryAggregations_respectProjectScope() async throws {
        let transport = Holo.Category.create(
            in: context, name: "交通", icon: "airplane", color: "#5856D6",
            type: TransactionType.expense.rawValue
        )
        let flight = Holo.Category.create(
            in: context, name: "机票", icon: "airplane", color: "#5856D6",
            type: TransactionType.expense.rawValue, parentId: transport.id
        )
        let train = Holo.Category.create(
            in: context, name: "火车", icon: "tram.fill", color: "#5856D6",
            type: TransactionType.expense.rawValue, parentId: transport.id
        )
        try? context.save()

        let tokyo = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")
        let w = window

        // 挂项目：机票 100 + 火车 30
        let flightTxn = try await repo.addTransaction(
            amount: 100, type: .expense, category: flight,
            account: cashAccount, date: Date(), note: nil, financeProject: tokyo
        )
        try await repo.addTransaction(
            amount: 30, type: .expense, category: train,
            account: cashAccount, date: Date(), note: nil, financeProject: tokyo
        )
        // 挂项目的机票退款 40（统计口径按负支出冲减机票二级）
        let refund = Transaction(context: context)
        refund.id = UUID()
        refund.amount = NSDecimalNumber(decimal: 40)
        refund.type = TransactionType.income.rawValue
        refund.category = flight
        refund.account = cashAccount
        refund.date = Date()
        refund.refundOfTransactionId = flightTxn.id
        refund.financeProjectId = tokyo.id
        try context.save()
        // 不挂项目的机票 20（不该进项目口径）
        try await repo.addTransaction(
            amount: 20, type: .expense, category: flight,
            account: cashAccount, date: Date(), note: nil
        )

        let scope = StatisticsScope(accountId: nil, financeProjectId: tokyo.id)
        let scoped = try await repo.getSubCategoryAggregations(
            parentId: transport.id, from: w.start, to: w.end, scope: scope
        )
        let all = try await repo.getSubCategoryAggregations(
            parentId: transport.id, from: w.start, to: w.end
        )

        XCTAssertEqual(scoped.count, 2, "项目内交通二级构成 = 机票 + 火车两行")
        XCTAssertEqual(scoped.first { $0.category.id == flight.id }?.amount, 60, "机票 100 - 退款 40 = 60")
        XCTAssertEqual(scoped.first { $0.category.id == train.id }?.amount, 30)
        XCTAssertEqual(all.first { $0.category.id == flight.id }?.amount, 80, "全量口径含不挂项目的 20")
    }

    /// 类别页签项目筛选器的数据通道：一级聚合按项目切片，全量口径不受影响
    func test_topLevelCategoryAggregations_projectScopeSlicesByProject() async throws {
        let tokyo = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")
        try await addExpense(100, account: cashAccount, project: tokyo)
        try await addExpense(20, account: cashAccount)

        let w = window
        let diningId = try XCTUnwrap(lunchCategory.parentId, "setUp 的午餐应挂在餐饮下")
        let scoped = try await repo.getTopLevelCategoryAggregations(
            from: w.start, to: w.end, type: .expense,
            scope: StatisticsScope(accountId: nil, financeProjectId: tokyo.id)
        )
        let all = try await repo.getTopLevelCategoryAggregations(
            from: w.start, to: w.end, type: .expense
        )

        XCTAssertEqual(scoped.first { $0.category.id == diningId }?.amount, 100, "项目筛选下只算挂项目的交易（二级归并一级）")
        XCTAssertEqual(all.first { $0.category.id == diningId }?.amount, 120, "全量口径不受筛选影响")
    }

    // 788d05361 将 ScopeCategoryFilterModel 从主 target 移除（统计四交互重构），
    // 此处原 test_scopeCategoryFilterModel_topThenSubFiltering 随类型一并退役，保持测试 target 可编译。

    // MARK: - 账户维度余额线起点

    func test_accountCumulativeBalance_initialPlusPriorFlow() async throws {
        let card = try repo.addAccount(name: "储蓄卡", type: .bank, initialBalance: 1000)
        // 时间窗起点之前的交易：+200
        try await repo.addTransaction(
            amount: 200, type: .income, category: lunchCategory,
            account: card, date: Date().addingTimeInterval(-86400 * 10), note: nil
        )
        // 窗内交易（不应计入起点）
        try await addExpense(30, account: card)

        let start = Date().addingTimeInterval(-3600)
        let balance = repo.getAccountCumulativeBalance(accountId: card.id, before: start)
        XCTAssertEqual(balance, 1200, "账户余额线起点 = initialBalance + 窗口前净流，窗内交易不计入")
    }

    func test_accountCumulativeBalance_unknownAccountIsZero() {
        let balance = repo.getAccountCumulativeBalance(accountId: UUID(), before: Date())
        XCTAssertEqual(balance, 0)
    }

    // MARK: - 项目全程区间（「看项目全程」）

    func test_projectSpan_prefersStoredDates() throws {
        let cal = Calendar.current
        let start = cal.date(from: DateComponents(year: 2026, month: 9, day: 18))!
        let end = cal.date(from: DateComponents(year: 2026, month: 9, day: 26))!
        let project = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500", note: nil, startDate: start, endDate: end, budgetAmount: nil)

        // 存储起止日齐全：直接采用（不依赖交易）
        let span = projectRepo.projectSpan(of: project)
        XCTAssertNotNil(span)
        XCTAssertEqual(span?.start, cal.startOfDay(for: start))
        // end 为排他上界：endDate 当天的次日零点
        XCTAssertEqual(span?.end, cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: end)))
    }

    func test_projectSpan_backfillsFromTransactionsWhenDatesMissing() async throws {
        // AI/手动建的项目常没填期间：按首末笔支出日期补齐
        let project = try projectRepo.create(name: "装修", icon: "🔨", color: "#8B5CF6")
        let cal = Calendar.current
        let first = cal.date(byAdding: .day, value: -20, to: Date())!
        let last = cal.date(byAdding: .day, value: -2, to: Date())!
        try await addExpense(100, account: cashAccount, project: project, date: first)
        try await addExpense(80, account: cashAccount, project: project, date: last)

        let span = projectRepo.projectSpan(of: project)
        XCTAssertEqual(span?.start, cal.startOfDay(for: first))
        XCTAssertEqual(span?.end, cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: last)))
    }

    func test_projectSpan_emptyProjectReturnsNil() throws {
        // 无交易且无期间：没有全程可言
        let project = try projectRepo.create(name: "空项目", icon: "🫙", color: "#64748B")
        XCTAssertNil(projectRepo.projectSpan(of: project))
    }

    // MARK: - 全局筛选：多项目仅看 / 排除

    func test_scope_multiProjectInclude_returnsOnlySelectedProjects() async throws {
        let p1 = try projectRepo.create(name: "保险报销开支", icon: "🩺", color: "#D4622B")
        let p2 = try projectRepo.create(name: "回家看爷爷", icon: "🚄", color: "#3E526A")
        let p3 = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#CCA04A")

        let t1 = try await addExpense(500, account: cashAccount, project: p1)
        let t2 = try await addExpense(200, account: cashAccount, project: p2)
        _ = try await addExpense(300, account: cashAccount, project: p3)
        _ = try await addExpense(50, account: cashAccount, project: nil)

        let filter = ProjectScopeFilter(mode: .include, projectIds: [p1.id, p2.id])
        let ids = try await statisticsIds(scope: StatisticsScope(accountId: nil, projectFilter: filter))
        XCTAssertEqual(Set(ids), [t1.id, t2.id], "仅看多个项目时应只返回所选项目的交易，不含未挂项目和其他项目")
    }

    func test_scope_multiProjectExclude_keepsUntaggedAndOtherProjects() async throws {
        let p1 = try projectRepo.create(name: "保险报销开支", icon: "🩺", color: "#D4622B")
        let p2 = try projectRepo.create(name: "回家看爷爷", icon: "🚄", color: "#3E526A")
        let p3 = try projectRepo.create(name: "日常宠物", icon: "🐾", color: "#CCA04A")

        _ = try await addExpense(500, account: cashAccount, project: p1)
        _ = try await addExpense(200, account: cashAccount, project: p2)
        let keptProjectTx = try await addExpense(120, account: cashAccount, project: p3)
        let keptDailyTx = try await addExpense(50, account: cashAccount, project: nil)

        let filter = ProjectScopeFilter(mode: .exclude, projectIds: [p1.id, p2.id])
        let ids = try await statisticsIds(scope: StatisticsScope(accountId: nil, projectFilter: filter))
        XCTAssertEqual(
            Set(ids),
            [keptProjectTx.id, keptDailyTx.id],
            "排除多个项目时必须保留未挂项目的日常消费（financeProjectId == nil）以及其他未被排除的项目"
        )
    }

    func test_scope_accountAndExcludeProjects_intersect() async throws {
        let p1 = try projectRepo.create(name: "保险报销开支", icon: "🩺", color: "#D4622B")
        _ = try await addExpense(500, account: cashAccount, project: p1)            // 同账户但项目被排除
        let kept = try await addExpense(45, account: cashAccount, project: nil)      // 同账户且日常消费
        _ = try await addExpense(60, account: wechatAccount, project: nil)           // 其他账户

        let filter = ProjectScopeFilter(mode: .exclude, projectIds: [p1.id])
        let ids = try await statisticsIds(scope: StatisticsScope(accountId: cashAccount.id, projectFilter: filter))
        XCTAssertEqual(Set(ids), [kept.id], "账户维度与项目排除叠加应取交集")
    }

    func test_financeAnalysisFilter_stateAndMemoryMatching() {
        let p1 = UUID()
        let p2 = UUID()
        let p3 = UUID()

        var filter = FinanceAnalysisFilter.empty
        XCTAssertFalse(filter.isActive)
        XCTAssertEqual(filter.activeConditionCount, 0)
        XCTAssertTrue(filter.statisticsScope.isUnfiltered)

        filter.projectFilter = ProjectScopeFilter(mode: .exclude, projectIds: [p1, p2])
        XCTAssertTrue(filter.isActive)
        XCTAssertEqual(filter.activeConditionCount, 1)
        XCTAssertFalse(filter.projectFilter.matches(projectId: p1))
        XCTAssertFalse(filter.projectFilter.matches(projectId: p2))
        XCTAssertTrue(filter.projectFilter.matches(projectId: p3))
        XCTAssertTrue(filter.projectFilter.matches(projectId: nil))

        filter.projectFilter.mode = .include
        XCTAssertTrue(filter.projectFilter.matches(projectId: p1))
        XCTAssertFalse(filter.projectFilter.matches(projectId: p3))
        XCTAssertFalse(filter.projectFilter.matches(projectId: nil))

        filter.reset()
        XCTAssertFalse(filter.isActive)
        XCTAssertEqual(filter.activeConditionCount, 0)
    }

    // MARK: - 全局筛选：对象 / 标签条件（2026-12-19）

    func test_tagScopeFilter_includeExcludeAndEmpty() {
        let include = TagScopeFilter(mode: .include, names: ["妈妈", "孩子"])
        XCTAssertFalse(include.isEmpty)
        XCTAssertTrue(include.matches(tags: ["妈妈", "出差"]), "仅看：带任一所选标签即命中")
        XCTAssertFalse(include.matches(tags: ["出差"]))
        XCTAssertFalse(include.matches(tags: []), "仅看：没带标签的账不算")

        let exclude = TagScopeFilter(mode: .exclude, names: ["妈妈", "孩子"])
        XCTAssertFalse(exclude.matches(tags: ["妈妈", "出差"]), "排除：带任一所选标签即剔除")
        XCTAssertTrue(exclude.matches(tags: ["出差"]))
        XCTAssertTrue(exclude.matches(tags: []), "排除：没带标签的账保留")

        // names 为空：两种模式都不筛
        XCTAssertTrue(TagScopeFilter(mode: .include).isEmpty)
        XCTAssertTrue(TagScopeFilter(mode: .include).matches(tags: []))
        XCTAssertTrue(TagScopeFilter(mode: .exclude).matches(tags: ["妈妈"]))
    }

    func test_statisticsScope_tagFiltersNormalizeAndMatch() {
        // 空选择归一成 nil：等价于不筛选
        XCTAssertTrue(StatisticsScope().isUnfiltered)
        let emptySelected = StatisticsScope(
            objectFilter: TagScopeFilter(mode: .include, names: []),
            tagFilter: TagScopeFilter(mode: .exclude, names: [])
        )
        XCTAssertNil(emptySelected.objectFilter)
        XCTAssertNil(emptySelected.tagFilter)
        XCTAssertFalse(emptySelected.hasTagFilters)
        XCTAssertEqual(emptySelected, .all)

        let scoped = StatisticsScope(objectFilter: TagScopeFilter(names: ["妈妈"]))
        XCTAssertFalse(scoped.isUnfiltered)
        XCTAssertTrue(scoped.hasTagFilters)
        XCTAssertTrue(scoped.matches(accountId: nil, projectId: nil, tags: ["妈妈"]))
        XCTAssertFalse(scoped.matches(accountId: nil, projectId: nil, tags: ["出差"]))
        // tags 传 nil（及两参旧写法）：该调用方不按标签过滤
        XCTAssertTrue(scoped.matches(accountId: nil, projectId: nil, tags: nil))
        XCTAssertTrue(scoped.matches(accountId: nil, projectId: nil))
    }

    func test_financeAnalysisFilter_tagDimensionsCountResetAndScope() {
        var filter = FinanceAnalysisFilter.empty
        filter.objectFilter.names = ["妈妈"]
        XCTAssertTrue(filter.isActive)
        XCTAssertEqual(filter.activeConditionCount, 1, "对象条件算一个维度")

        filter.tagFilter.names = ["出差"]
        filter.projectFilter.projectIds = [UUID()]
        XCTAssertEqual(filter.activeConditionCount, 3, "项目 / 对象 / 标签各算一个维度")

        XCTAssertEqual(filter.statisticsScope.objectFilter, TagScopeFilter(mode: .include, names: ["妈妈"]))
        XCTAssertEqual(filter.statisticsScope.tagFilter, TagScopeFilter(mode: .include, names: ["出差"]))
        XCTAssertNotNil(filter.statisticsScope.projectFilter)

        filter.reset()
        XCTAssertFalse(filter.isActive)
        XCTAssertEqual(filter.activeConditionCount, 0)
        XCTAssertEqual(filter.statisticsScope, .all, "清空后三个维度都归一成 nil")
    }

    func test_transactions_respectTagFilterIncludeAndExclude() async throws {
        let trip = try await addExpense(100, account: cashAccount, tags: ["出差", "旅行"])
        let grocery = try await addExpense(50, account: cashAccount, tags: ["买菜"])
        let plain = try await addExpense(30, account: cashAccount)
        let w = window

        // 仅看「出差 / 买菜」：带其中任一标签的账才算，没带标签的不算
        let include = StatisticsScope(tagFilter: TagScopeFilter(mode: .include, names: ["出差", "买菜"]))
        let included = try await repo.getStatisticsTransactions(from: w.start, to: w.end, scope: include)
        XCTAssertEqual(Set(included.map(\.id)), [trip.id, grocery.id])

        // 排除「出差」：带出差的账去掉，其余（含没带标签的）保留
        let exclude = StatisticsScope(tagFilter: TagScopeFilter(mode: .exclude, names: ["出差"]))
        let kept = try await repo.getStatisticsTransactions(from: w.start, to: w.end, scope: exclude)
        XCTAssertEqual(Set(kept.map(\.id)), [grocery.id, plain.id])

        // 两个条件之间是「且」：只看「出差」且排除「旅行」→ 带出差的账同时带了旅行，一笔不剩
        let both = StatisticsScope(
            objectFilter: TagScopeFilter(mode: .include, names: ["出差"]),
            tagFilter: TagScopeFilter(mode: .exclude, names: ["旅行"])
        )
        let intersected = try await repo.getStatisticsTransactions(from: w.start, to: w.end, scope: both)
        XCTAssertTrue(intersected.isEmpty)

        // 明细口径入口同样过滤（统计页当前交易集合走它）
        let ledger = try await repo.getTransactions(from: w.start, to: w.end, scope: include)
        XCTAssertEqual(Set(ledger.map(\.id)), [trip.id, grocery.id])
    }

    func test_scope_projectAndTagFilters_intersect() async throws {
        let project = try projectRepo.create(name: "日本行", icon: "🗾", color: "#FF9500")
        let inProjectWithTag = try await addExpense(100, account: cashAccount, project: project, tags: ["出差"])
        let inProjectOtherTag = try await addExpense(80, account: cashAccount, project: project, tags: ["买菜"])
        let outProjectWithTag = try await addExpense(60, account: cashAccount, tags: ["出差"])

        let scope = StatisticsScope(
            accountId: nil,
            projectFilter: ProjectScopeFilter(mode: .include, projectIds: [project.id]),
            tagFilter: TagScopeFilter(mode: .include, names: ["出差"])
        )
        let ids = try await statisticsIds(scope: scope)
        XCTAssertEqual(Set(ids), [inProjectWithTag.id], "项目条件与标签条件同时生效是「且」：只算既在项目里、又带了出差的账")
        XCTAssertFalse(ids.contains(inProjectOtherTag.id), "在项目里但没带出差的账不算")
        XCTAssertFalse(ids.contains(outProjectWithTag.id), "带了出差但不在项目里的账不算")
    }

    func test_tagStats_respectsProjectAndTagScope() async throws {
        let project = try projectRepo.create(name: "日本行", icon: "🗾", color: "#FF9500")
        let now = Date()
        var catalog = FinanceTagCatalog.makeDefault()
        catalog.tags = [
            FinanceTagItem(
                id: UUID(), name: "妈妈", groupId: FinanceTagGroup.objectGroupId,
                aliases: [], isArchived: false, sortOrder: 0, createdAt: now, updatedAt: now
            ),
            FinanceTagItem(
                id: UUID(), name: "出差", groupId: FinanceTagGroup.generalGroupId,
                aliases: [], isArchived: false, sortOrder: 0, createdAt: now, updatedAt: now
            )
        ]
        // 独立上下文 + 内存目录：不碰 UserDefaults 与云端偏好
        let tagRepository = FinanceTagRepository(context: context, catalog: catalog)

        _ = try await addExpense(100, account: cashAccount, project: project, tags: ["妈妈"])
        _ = try await addExpense(60, account: cashAccount, tags: ["妈妈"])
        _ = try await addExpense(80, account: cashAccount, project: project, tags: ["出差"])
        _ = try await addExpense(20, account: cashAccount)

        // 项目切片：只算挂「日本行」的账（妈妈 100、出差 80）
        let projectScope = StatisticsScope(accountId: nil, financeProjectId: project.id)
        var stats = tagRepository.tagStats(scope: projectScope)
        XCTAssertEqual(stats.first { $0.name == "妈妈" }?.netExpense, 100)
        XCTAssertEqual(stats.first { $0.name == "妈妈" }?.isObject, true)
        XCTAssertEqual(stats.first { $0.name == "出差" }?.netExpense, 80)

        // 标签条件：只看「出差」→ 那笔账上只有出差一个标签，排行只剩出差一行
        let onlyTrip = StatisticsScope(tagFilter: TagScopeFilter(mode: .include, names: ["出差"]))
        stats = tagRepository.tagStats(scope: onlyTrip)
        XCTAssertEqual(stats.map(\.name), ["出差"])
        XCTAssertEqual(stats.first?.netExpense, 80)

        // 排除对象「妈妈」：妈妈名下的账都不算
        let noMom = StatisticsScope(objectFilter: TagScopeFilter(mode: .exclude, names: ["妈妈"]))
        stats = tagRepository.tagStats(scope: noMom)
        XCTAssertEqual(stats.map(\.name), ["出差"])

        // 不带条件：按净额从多到少
        stats = tagRepository.tagStats()
        XCTAssertEqual(stats.map(\.name), ["妈妈", "出差"])
        XCTAssertEqual(stats.first?.netExpense, 160)
    }
}

// MARK: - 退款净额口径（深度分析：支出 1000、退款 300 → 实际支出 700）

final class RefundNettingTests: XCTestCase {

    func test_net_subtractsRefunded() {
        XCTAssertEqual(RefundNetting.net(gross: 1000, refunded: 300), 700)
    }

    func test_net_neverNegative() {
        XCTAssertEqual(RefundNetting.net(gross: 100, refunded: 150), 0)
    }

    func test_isStillConsumption_falseOnlyWhenFullyRefunded() {
        XCTAssertTrue(RefundNetting.isStillConsumption(gross: 1000, refunded: 0))
        XCTAssertTrue(RefundNetting.isStillConsumption(gross: 1000, refunded: 300))
        XCTAssertFalse(RefundNetting.isStillConsumption(gross: 1000, refunded: 1000))
    }

    func test_narration_withRefund() {
        XCTAssertEqual(
            RefundNetting.narration(gross: 1000, refunded: 300),
            "支出 1000 元，退款 300 元，实际支出 700 元"
        )
    }

    func test_narration_decimalAmounts() {
        XCTAssertEqual(
            RefundNetting.narration(gross: Decimal(string: "99.9") ?? 0, refunded: Decimal(string: "20.5") ?? 0),
            "支出 99.90 元，退款 20.50 元，实际支出 79.40 元"
        )
    }

    func test_narration_withoutRefund() {
        XCTAssertEqual(RefundNetting.narration(gross: 88, refunded: 0), "支出 88 元")
    }
}

// MARK: - 账单导入退款识别

final class BillRefundParserTests: XCTestCase {

    func test_partialRefundAmount_wechatStatus() {
        XCTAssertEqual(BillRefundParser.partialRefundAmount(status: "已退款(¥50.00)"), 50)
        XCTAssertEqual(BillRefundParser.partialRefundAmount(status: "已退款（￥1,200）"), 1200)
        XCTAssertEqual(BillRefundParser.partialRefundAmount(status: "部分退款(¥9.9)"), Decimal(string: "9.9"))
    }

    func test_partialRefundAmount_nilForFullOrBare() {
        XCTAssertNil(BillRefundParser.partialRefundAmount(status: "已全额退款"))
        XCTAssertNil(BillRefundParser.partialRefundAmount(status: "退款"))
        XCTAssertNil(BillRefundParser.partialRefundAmount(status: "退款成功"))
        XCTAssertNil(BillRefundParser.partialRefundAmount(status: "支付成功"))
    }

    func test_skipReason_partialRefundKept_fullRefundSkipped() {
        var mapping = FieldMapping()
        mapping.statusIndex = 0
        XCTAssertNil(BillTemplateDetector.skipReason(forRow: ["已退款(¥50.00)"], mapping: mapping))
        XCTAssertNotNil(BillTemplateDetector.skipReason(forRow: ["已全额退款"], mapping: mapping))
        XCTAssertNotNil(BillTemplateDetector.skipReason(forRow: ["退款成功"], mapping: mapping))
        XCTAssertNotNil(BillTemplateDetector.skipReason(forRow: ["交易关闭"], mapping: mapping))
    }

    func test_pairingKey_stripsRefundPrefix() {
        XCTAssertEqual(
            BillRefundParser.pairingKey(counterparty: "优衣库", product: "退款-羽绒服"),
            BillRefundParser.pairingKey(counterparty: "优衣库", product: "羽绒服")
        )
    }

    func test_candidate_readsAmountAndCounterparty() {
        var mapping = FieldMapping()
        mapping.counterpartyIndex = 0
        mapping.merchantIndex = 1
        mapping.amountIndex = 2
        let row = ["优衣库", "退款-羽绒服", "（300.00）"]
        let candidate = BillRefundParser.candidate(row: row, mapping: mapping, date: nil)
        XCTAssertEqual(candidate?.amount, 300)
        XCTAssertEqual(candidate?.product, "羽绒服")
        XCTAssertNil(BillRefundParser.candidate(row: ["", "x", "10"], mapping: mapping, date: nil))
    }
}

// MARK: - 退款分类明细与排行一致性

@MainActor
final class RefundCategoryConsistencyTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: FinanceRepository!
    private var account: Account!
    private var otherParent: Holo.Category!
    private var otherSub: Holo.Category!
    private var incomeParent: Holo.Category!
    private var incomeSub: Holo.Category!

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Category", "Account", "Budget", "FinanceProject"])

        repo = FinanceRepository(context: context)
        account = try repo.addAccount(name: "测试账户", type: .bank, initialBalance: 5000)

        otherParent = Holo.Category.create(
            in: context, name: "其他", icon: "circle", color: "#8E8E93",
            type: TransactionType.expense.rawValue
        )
        otherSub = Holo.Category.create(
            in: context, name: "宠物医疗", icon: "pawprint", color: "#8E8E93",
            type: TransactionType.expense.rawValue, parentId: otherParent.id
        )
        incomeParent = Holo.Category.create(
            in: context, name: "其他收入", icon: "circle", color: "#34C759",
            type: TransactionType.income.rawValue
        )
        incomeSub = Holo.Category.create(
            in: context, name: "工资", icon: "banknote", color: "#34C759",
            type: TransactionType.income.rawValue, parentId: incomeParent.id
        )
        try? context.save()
    }

    override func tearDown() async throws {
        context = nil
        repo = nil
    }

    func test_matchesDetailCategory_includesRefundAndExcludesReconciliation() async throws {
        let day = Date().addingTimeInterval(-3600)
        let petTx = try await repo.addTransaction(
            amount: 1659, type: .expense, category: otherSub, account: account, date: day, note: "大福治病"
        )
        _ = try await repo.addTransaction(
            amount: 235, type: .expense, category: otherSub, account: account, date: day, note: "兴悦超市"
        )
        _ = try await repo.addTransaction(
            amount: 135, type: .expense, category: otherSub, account: account, date: day, note: "初心宠物医院"
        )
        let refundTx = try await repo.addRefundTransaction(
            original: petTx, amount: 1343, date: day, account: account, remark: "部分退款"
        )
        let reconTx = try repo.adjustBalance(account: account, newBalance: 4000, note: "对账调整")

        let state = FinanceAnalysisState()
        XCTAssertTrue(state.transaction(petTx, matchesDetailCategory: otherParent))
        XCTAssertTrue(state.transaction(refundTx, matchesDetailCategory: otherParent), "退款笔必须归入原消费一级分类明细")
        XCTAssertTrue(state.transaction(refundTx, matchesDetailCategory: otherSub), "退款笔必须归入原消费二级分类明细")
        XCTAssertFalse(state.transaction(reconTx, matchesDetailCategory: otherParent), "对账调整流水不得进入分类统计明细")
    }

    func test_categoryStatisticsTotal_equalsTopLevelAggregation_withSameDayAndCrossDayRefund() async throws {
        let cal = Calendar.current
        // 统一落在已发生的历史窗口内：前 5 天与前 2 天，避免未来时间被 occurredPredicate 排除
        let spendDay = cal.startOfDay(for: Date()).addingTimeInterval(-5 * 86400 + 3600)
        let laterRefundDay = cal.startOfDay(for: Date()).addingTimeInterval(-2 * 86400 + 3600)
        let windowStart = spendDay.addingTimeInterval(-3600)
        let windowEnd = laterRefundDay.addingTimeInterval(3600)

        // 场景 1：同日部分退款
        let petSameDay = try await repo.addTransaction(
            amount: 1659, type: .expense, category: otherSub, account: account, date: spendDay, note: "大福治病"
        )
        _ = try await repo.addTransaction(
            amount: 235, type: .expense, category: otherSub, account: account, date: spendDay, note: "兴悦超市"
        )
        _ = try await repo.addTransaction(
            amount: 135, type: .expense, category: otherSub, account: account, date: spendDay, note: "初心宠物医院"
        )
        _ = try await repo.addRefundTransaction(
            original: petSameDay, amount: 1343, date: spendDay, account: account, remark: "同日退款"
        )

        let sameDayTxns = try await repo.getTransactions(from: windowStart, to: windowEnd)
        let sameDayMatched = sameDayTxns.filter { $0.matchesStatisticsCategory(otherParent) }
        let sameDayTotals = sameDayMatched.statisticsTotals()
        let sameDayAggs = try await repo.getTopLevelCategoryAggregations(
            from: windowStart, to: windowEnd, type: .expense
        )

        XCTAssertEqual(sameDayMatched.categoryStatisticsTotal(), 686)
        XCTAssertEqual(sameDayTotals.expense, 686)
        XCTAssertEqual(sameDayTotals.income, 0)
        XCTAssertEqual(sameDayAggs.first?.amount, 686, "同日退款场景：分类明细总额必须与分类排行完全一致")

        // 场景 2：隔日退款（清空重造）
        try CoreDataTestSupport.clearEntities(context, ["Transaction"])
        let petCrossDay = try await repo.addTransaction(
            amount: 1659, type: .expense, category: otherSub, account: account, date: spendDay, note: "大福治病"
        )
        _ = try await repo.addTransaction(
            amount: 235, type: .expense, category: otherSub, account: account, date: spendDay, note: "兴悦超市"
        )
        _ = try await repo.addTransaction(
            amount: 135, type: .expense, category: otherSub, account: account, date: spendDay, note: "初心宠物医院"
        )
        _ = try await repo.addRefundTransaction(
            original: petCrossDay, amount: 1343, date: laterRefundDay, account: account, remark: "隔日退款"
        )

        let crossDayTxns = try await repo.getTransactions(from: windowStart, to: windowEnd)
        let crossDayMatched = crossDayTxns.filter { $0.matchesStatisticsCategory(otherParent) }
        let spendDayOnly = crossDayMatched.filter { cal.isDate($0.date, inSameDayAs: spendDay) }
        let refundDayOnly = crossDayMatched.filter { cal.isDate($0.date, inSameDayAs: laterRefundDay) }
        let crossDayAggs = try await repo.getTopLevelCategoryAggregations(
            from: windowStart, to: windowEnd, type: .expense
        )

        XCTAssertEqual(spendDayOnly.statisticsTotals().expense, 2029, "消费日小计保持原支出总额")
        XCTAssertEqual(refundDayOnly.statisticsTotals().expense, -1343, "纯退款日小计为负支出（净退回日）")
        XCTAssertEqual(crossDayMatched.categoryStatisticsTotal(), 686)
        XCTAssertEqual(crossDayAggs.first?.amount, 686, "隔日退款场景：周期内分类明细总额必须与分类排行完全一致")
    }

    func test_categoryStatisticsTotal_forIncomeCategory_remainsPositive() async throws {
        let day = Date().addingTimeInterval(-3600)
        let salary = try await repo.addTransaction(
            amount: 5000, type: .income, category: incomeSub, account: account, date: day, note: "工资"
        )

        XCTAssertTrue(salary.matchesStatisticsCategory(incomeParent))
        XCTAssertTrue(salary.matchesStatisticsCategory(incomeSub))
        XCTAssertEqual([salary].categoryStatisticsTotal(), 5000)
        XCTAssertEqual([salary].statisticsTotals().income, 5000)
        XCTAssertEqual([salary].statisticsTotals().expense, 0)
    }
}
