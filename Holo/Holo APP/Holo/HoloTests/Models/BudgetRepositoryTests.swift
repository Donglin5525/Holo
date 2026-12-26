//
//  BudgetRepositoryTests.swift
//  HoloTests
//
//  预算口径回归套件（2026-10 预算不动 BUG 收口）：
//  - 口径：挂项目的支出计入总预算/分类预算（计算层从不排除项目交易）
//  - 口径：预算绑账户——他账户消费不进本账户预算；全局汇总只含有预算账户
//  - 口径：退款负冲、老 startDate 周期推进、未来流水不计入（与统计入口同源 occurredPredicate）
//  - 通知契约：交易写方法落库后广播 .financeDataDidChange 恰好一次（单一水龙头）
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class BudgetRepositoryTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: FinanceRepository!
    private var projectRepo: FinanceProjectRepository!
    private var budgetRepo: BudgetRepository!
    private var cashAccount: Account!
    private var wechatAccount: Account!
    private var parentCategory: Holo.Category!
    private var lunchCategory: Holo.Category!

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Category", "Account", "Budget", "FinanceProject"])

        repo = FinanceRepository(context: context)
        projectRepo = FinanceProjectRepository(finance: repo)
        budgetRepo = BudgetRepository(testContext: context)
        // 全局聚合默认走生产单例账户清单，测试替换为内存栈仓库以隔离
        let testRepo = repo!
        budgetRepo.accountsProvider = { testRepo.getAccounts(includeArchived: false) }

        cashAccount = try repo.addAccount(name: "现金", type: .cash, initialBalance: 0)
        wechatAccount = try repo.addAccount(name: "微信支付", type: .digital, initialBalance: 0)

        parentCategory = Holo.Category.create(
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
        date: Date = Date()
    ) async throws -> Transaction {
        try await repo.addTransaction(
            amount: amount, type: .expense, category: lunchCategory,
            account: account, date: date, note: nil, financeProject: project
        )
    }

    /// 当月总预算的已花金额
    private func spentOfTotalBudget(account: Account) -> Decimal {
        let budget = budgetRepo.getTotalBudget(forAccount: account.id, period: .month)
        XCTAssertNotNil(budget, "setUp 里应已设置月度总预算")
        return budgetRepo.computeBudgetStatus(budget: budget!)!.spentAmount
    }

    /// 监听 .financeDataDidChange 的计数器（post 与 await 边界同步，计数无需额外等待）
    private final class ChangeNotificationCounter {
        private(set) var count = 0
        private var token: NSObjectProtocol?

        init() {
            token = NotificationCenter.default.addObserver(
                forName: .financeDataDidChange, object: nil, queue: nil
            ) { [weak self] _ in
                self?.count += 1
            }
        }

        deinit {
            if let token {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }

    // MARK: - 口径：项目交易参与预算（本 BUG 的核心钉子）

    func test_projectExpense_countsInTotalBudget() async throws {
        try budgetRepo.addBudget(accountId: cashAccount.id, amount: 10_000, period: .month, startDate: monthStart())
        let project = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")

        try await addExpense(3_500, account: cashAccount, project: project)
        try await addExpense(1_200, account: cashAccount, project: project)
        try await addExpense(80, account: cashAccount)

        XCTAssertEqual(spentOfTotalBudget(account: cashAccount), 4_780, "挂项目的支出必须按普通消费计入总预算已花")
    }

    func test_projectExpense_countsInCategoryBudget() async throws {
        // 分类预算挂在父分类（餐饮），项目消费记在子分类（午餐）——父子匹配必须命中
        try budgetRepo.addCategoryBudget(
            accountId: cashAccount.id, categoryId: parentCategory.id,
            amount: 5_000, period: .month, startDate: monthStart()
        )
        let project = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")

        try await addExpense(2_600, account: cashAccount, project: project)

        let budget = budgetRepo.getCategoryBudget(
            forAccount: cashAccount.id, categoryId: parentCategory.id, period: .month
        )
        XCTAssertNotNil(budget)
        XCTAssertEqual(budgetRepo.computeBudgetStatus(budget: budget!)!.spentAmount, 2_600, "挂项目的支出必须计入分类预算（含父子分类匹配）")
    }

    func test_projectRefund_offsetsBudgetSpent() async throws {
        try budgetRepo.addBudget(accountId: cashAccount.id, amount: 10_000, period: .month, startDate: monthStart())
        let project = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")

        let original = try await addExpense(1_000, account: cashAccount, project: project)
        _ = try await repo.addRefundTransaction(original: original, amount: 400)

        XCTAssertEqual(spentOfTotalBudget(account: cashAccount), 600, "挂项目交易的退款应负冲预算已花（退款挂靠继承原交易）")
    }

    // MARK: - 口径：预算绑账户

    func test_expenseOnOtherAccount_doesNotAffectBudget() async throws {
        try budgetRepo.addBudget(accountId: cashAccount.id, amount: 10_000, period: .month, startDate: monthStart())
        let project = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")

        // 微信账户没有预算：记在上面的项目消费不进现金账户预算（产品口径：预算绑账户）
        try await addExpense(9_999, account: wechatAccount, project: project)
        try await addExpense(100, account: cashAccount)

        XCTAssertEqual(spentOfTotalBudget(account: cashAccount), 100, "他账户消费不得计入本账户预算")
    }

    func test_globalSummary_sumsOnlyAccountsWithBudget() async throws {
        try budgetRepo.addBudget(accountId: cashAccount.id, amount: 5_000, period: .month, startDate: monthStart())
        let project = try projectRepo.create(name: "东京旅行", icon: "🗾", color: "#FF9500")

        try await addExpense(1_000, account: cashAccount, project: project)
        try await addExpense(2_000, account: wechatAccount) // 无预算账户的消费

        let summary = budgetRepo.computeGlobalTotalBudgetStatus(period: .month)
        XCTAssertNotNil(summary)
        XCTAssertEqual(summary!.totalBudgetAmount, 5_000, "全局额度只含有预算账户")
        XCTAssertEqual(summary!.totalSpentAmount, 1_000, "全局已花只统计有预算账户内的消费")
    }

    // MARK: - 口径：周期窗口与已发生边界

    func test_budgetWithLegacyStartDate_coversCurrentMonth() async throws {
        // startDate 在半年前：周期应循环推进到包含今天，而不是停在旧周期
        let legacyStart = Calendar.current.date(byAdding: .month, value: -6, to: monthStart())!
        try budgetRepo.addBudget(accountId: cashAccount.id, amount: 10_000, period: .month, startDate: legacyStart)

        try await addExpense(300, account: cashAccount)

        XCTAssertEqual(spentOfTotalBudget(account: cashAccount), 300, "老 startDate 的月预算必须推进到当月并统计今天的支出")
    }

    func test_futureDatedExpense_excludedFromBudget() async throws {
        try budgetRepo.addBudget(accountId: cashAccount.id, amount: 10_000, period: .month, startDate: monthStart())

        let tomorrow = Date().addingTimeInterval(86_400)
        try await addExpense(500, account: cashAccount, date: tomorrow)
        try await addExpense(90, account: cashAccount, date: Date().addingTimeInterval(-3_600))

        XCTAssertEqual(spentOfTotalBudget(account: cashAccount), 90, "未来日期的预记账不计入预算已花（与统计入口同源 occurredPredicate）")
    }

    func test_installment_onlyOccurredPeriodsCountInBudget() async throws {
        try budgetRepo.addBudget(accountId: cashAccount.id, amount: 10_000, period: .month, startDate: monthStart())

        // 3 期分期从当月开始：第 1 期今天已发生，第 2、3 期在未来月份（也不在当月周期窗内）
        _ = try await repo.addInstallmentTransactions(
            totalAmount: 3_000, feePerPeriod: 0, periods: 3, type: .expense,
            category: lunchCategory, account: cashAccount,
            startDate: monthStart(), note: "相机分期"
        )

        XCTAssertEqual(spentOfTotalBudget(account: cashAccount), 1_000, "分期组只有已发生且落在当期周期内的期数计入预算已花")
    }

    // MARK: - 通知契约（单一水龙头：写方法落库后恰好广播一次）

    func test_addTransaction_broadcastsExactlyOnce() async throws {
        let counter = ChangeNotificationCounter()
        _ = try await addExpense(30, account: cashAccount)
        XCTAssertEqual(counter.count, 1, "新增交易落库后应恰好广播一次（多了浪费重算，少了全 App 不刷新）")
    }

    func test_updateTransaction_broadcastsOnce() async throws {
        let tx = try await addExpense(30, account: cashAccount)

        let counter = ChangeNotificationCounter()
        var updates = TransactionUpdates()
        updates.amount = 45
        try await repo.updateTransaction(tx, updates: updates)
        XCTAssertEqual(counter.count, 1, "编辑交易落库后应广播一次")
    }

    // MARK: - 备注改写清空 AI 候选词

    func test_noteRewrite_clearsAICandidate() async throws {
        let tx = try await repo.addTransaction(
            amount: 30, type: .expense, category: lunchCategory,
            account: cashAccount, note: "咖啡",
            aiSourceMessageId: "msg-1", aiCandidate: "咖啡"
        )
        XCTAssertEqual(tx.aiCandidate, "咖啡")

        try await repo.updateTransaction(tx, updates: TransactionUpdates(note: "同事请客"))

        XCTAssertNil(tx.aiCandidate, "备注被改写后旧 AI 候选词不再代表这笔：应一并清空")
    }

    func test_noteRewriteToSameText_keepsAICandidate() async throws {
        let tx = try await repo.addTransaction(
            amount: 30, type: .expense, category: lunchCategory,
            account: cashAccount, note: "咖啡",
            aiSourceMessageId: "msg-2", aiCandidate: "咖啡"
        )

        try await repo.updateTransaction(tx, updates: TransactionUpdates(note: "咖啡"))

        XCTAssertEqual(tx.aiCandidate, "咖啡", "备注原样保存不算改写：候选词保留")
    }

    func test_deleteTransaction_broadcastsOnce() async throws {
        let tx = try await addExpense(30, account: cashAccount)

        let counter = ChangeNotificationCounter()
        try await repo.deleteTransaction(tx)
        XCTAssertEqual(counter.count, 1, "删除交易落库后应广播一次")
    }

    func test_addRefundTransaction_broadcastsOnce() async throws {
        let original = try await addExpense(100, account: cashAccount)

        let counter = ChangeNotificationCounter()
        _ = try await repo.addRefundTransaction(original: original, amount: 20)
        XCTAssertEqual(counter.count, 1, "记退款落库后应广播一次")
    }

    func test_addInstallmentTransactions_broadcastsOnceForWholeGroup() async throws {
        let counter = ChangeNotificationCounter()
        _ = try await repo.addInstallmentTransactions(
            totalAmount: 3_000, feePerPeriod: 0, periods: 12, type: .expense,
            category: lunchCategory, account: cashAccount,
            startDate: monthStart(), note: "12 期分期"
        )
        XCTAssertEqual(counter.count, 1, "分期组逐笔落库不得逐笔广播，整组恰好一次")
    }

    func test_bookTransactionAtomically_skipsBroadcastOnIdempotentHit() async throws {
        let counter = ChangeNotificationCounter()
        let first = try repo.bookTransactionAtomically(
            amount: 66, type: .expense, category: lunchCategory, account: cashAccount,
            date: Date(), note: nil, remark: nil, financeProjectId: nil,
            aiCandidate: nil, aiSourceMessageId: "msg-1", aiSourceItemId: "item-1"
        )
        XCTAssertTrue(first.created)

        // 同一 AI 消息条目重放：幂等命中，不落新库也不广播
        let second = try repo.bookTransactionAtomically(
            amount: 66, type: .expense, category: lunchCategory, account: cashAccount,
            date: Date(), note: nil, remark: nil, financeProjectId: nil,
            aiCandidate: nil, aiSourceMessageId: "msg-1", aiSourceItemId: "item-1"
        )
        XCTAssertFalse(second.created)
        XCTAssertEqual(counter.count, 1, "幂等命中不产生新数据，不得重复广播")
    }

    // MARK: - 科目预算明细与合并总览（预算详情页科目预算区，2026-10 预算中心改造）

    func test_detailNetAmount_equalsSpentAmount() async throws {
        // 支出 2 笔 + 退款 1 笔 + 分期（仅当月第 1 期计入）：明细净额必须与已花金额一笔不差
        try budgetRepo.addCategoryBudget(
            accountId: cashAccount.id, categoryId: parentCategory.id,
            amount: 5_000, period: .month, startDate: monthStart()
        )
        let original = try await addExpense(1_000, account: cashAccount)
        try await addExpense(300, account: cashAccount)
        _ = try await repo.addRefundTransaction(original: original, amount: 400)
        _ = try await repo.addInstallmentTransactions(
            totalAmount: 2_000, feePerPeriod: 0, periods: 2, type: .expense,
            category: lunchCategory, account: cashAccount,
            startDate: monthStart(), note: "相机分期"
        )

        let budget = budgetRepo.getCategoryBudget(
            forAccount: cashAccount.id, categoryId: parentCategory.id, period: .month
        )!
        let status = budgetRepo.computeBudgetStatus(budget: budget)!
        let range = (start: status.periodStartDate, end: status.periodEndDate)
        let expenses = budgetRepo.fetchBudgetExpenseTransactions(
            range: range, accountId: cashAccount.id, categoryId: parentCategory.id
        )
        let refunds = budgetRepo.fetchBudgetRefundTransactions(
            range: range, accountId: cashAccount.id, categoryId: parentCategory.id
        )

        XCTAssertEqual(expenses.count, 3, "2 笔普通支出 + 1 笔当月分期；未来分期与对账流水不入明细")
        XCTAssertEqual(refunds.count, 1, "退款笔随明细展示，供日汇总按净额冲减")
        let net = expenses.reduce(Decimal(0)) { $0 + $1.amount.decimalValue }
            - refunds.reduce(Decimal(0)) { $0 + $1.amount.decimalValue }
        XCTAssertEqual(net, status.spentAmount, "明细净额合计必须等于已花金额（同源同谓词，对账不差一笔）")
        XCTAssertEqual(status.spentAmount, 1_900)
    }

    func test_overviews_mergeSameCategoryAcrossAccounts() async throws {
        // 餐饮在现金、微信两账户各设月度预算：全部账户视角合并成一行，额度/已花相加
        try budgetRepo.addCategoryBudget(
            accountId: cashAccount.id, categoryId: parentCategory.id,
            amount: 1_000, period: .month, startDate: monthStart()
        )
        try budgetRepo.addCategoryBudget(
            accountId: wechatAccount.id, categoryId: parentCategory.id,
            amount: 3_000, period: .month, startDate: monthStart()
        )
        try await addExpense(400, account: cashAccount)
        try await addExpense(1_200, account: wechatAccount)

        let overviews = budgetRepo.computeMonthlyCategoryBudgetOverviews(accountId: nil)
        XCTAssertEqual(overviews.count, 1, "同科目跨账户合并成一行")
        XCTAssertEqual(overviews[0].statuses.count, 2)
        XCTAssertEqual(overviews[0].totalBudgetAmount, 4_000)
        XCTAssertEqual(overviews[0].totalSpentAmount, 1_600)
        XCTAssertEqual(overviews[0].progress, 0.4, accuracy: 0.001)

        // 单账户视角只看该账户
        let single = budgetRepo.computeMonthlyCategoryBudgetOverviews(accountId: cashAccount.id)
        XCTAssertEqual(single.count, 1)
        XCTAssertEqual(single[0].totalBudgetAmount, 1_000)
        XCTAssertEqual(single[0].totalSpentAmount, 400)
    }

    func test_overviews_keepParentAndChildBudgetsSeparate() async throws {
        // 父（餐饮）与子（午餐）各设预算 = 两条独立预算各自一行；子分类支出同时计入两者（既定重叠语义）
        try budgetRepo.addCategoryBudget(
            accountId: cashAccount.id, categoryId: parentCategory.id,
            amount: 2_000, period: .month, startDate: monthStart()
        )
        try budgetRepo.addCategoryBudget(
            accountId: cashAccount.id, categoryId: lunchCategory.id,
            amount: 800, period: .month, startDate: monthStart()
        )
        try await addExpense(500, account: cashAccount) // 记在午餐（子分类）

        let overviews = budgetRepo.computeMonthlyCategoryBudgetOverviews(accountId: cashAccount.id)
        XCTAssertEqual(overviews.count, 2, "父子科目预算不合并，各自一行")
        let parent = overviews.first { $0.categoryId == parentCategory.id }!
        let child = overviews.first { $0.categoryId == lunchCategory.id }!
        XCTAssertEqual(parent.totalSpentAmount, 500, "子分类支出计入父科目预算（含子分类口径）")
        XCTAssertEqual(child.totalSpentAmount, 500, "子科目预算自身也统计该笔")
    }

    func test_overviews_excludeNonMonthlyBudgets() async throws {
        try budgetRepo.addCategoryBudget(
            accountId: cashAccount.id, categoryId: parentCategory.id,
            amount: 500, period: .week, startDate: monthStart()
        )
        let overviews = budgetRepo.computeMonthlyCategoryBudgetOverviews(accountId: nil)
        XCTAssertTrue(overviews.isEmpty, "周/年周期分类预算不上月度总览（详情页只管月度，周/年在账户详情页管理）")
    }

    func test_categoryBudgetSave_broadcastsChangeNotification() async throws {
        let counter = ChangeNotificationCounter()
        try budgetRepo.addCategoryBudget(
            accountId: cashAccount.id, categoryId: parentCategory.id,
            amount: 500, period: .month, startDate: monthStart()
        )
        XCTAssertEqual(counter.count, 1, "预算写落库后应广播一次（预算详情页科目区与明细弹层的自动刷新依赖此通知）")
    }

    // MARK: - 周期锚定（2026-12-22 全局审计 H-020：起始日 29–31 号时预算月漂到 28 号）

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// probes/probe1：起始日 31 号的月预算，逐期起点锚在当月最后一天，与统计「月」口径一致
    func test_periodRange_monthlyStartOn31st_staysAnchoredToEndOfMonth() throws {
        let budget = try budgetRepo.addBudget(
            accountId: cashAccount.id, amount: 10_000, period: .month, startDate: date(2026, 1, 31)
        )
        let cal = Calendar.current
        // 2026 年各月天数；参考日取月中，所在期的起点 = 上个月最后一天
        let monthLengths = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]

        for offset in 1...12 {
            let reference = cal.date(byAdding: .month, value: offset, to: date(2026, 1, 15))!
            let range = budgetRepo.periodRange(containing: reference, for: budget)
            XCTAssertEqual(cal.component(.day, from: range.start), monthLengths[offset - 1],
                           "第 \(offset + 1) 期起点应是上个月最后一天，而不是一路停在 28 号")
            XCTAssertEqual(range.start, BillingCycleCalculator.currentCycleRange(startDay: 31, reference: reference).start,
                           "预算月必须与统计页按 31 号锚定的月同区间")
        }

        // probe1 点名的错位：3 月 15 日所在的预算月是 2/28 ~ 3/31，而不是 3/28 ~ 4/28
        let march = budgetRepo.periodRange(containing: date(2026, 3, 15), for: budget)
        XCTAssertEqual(march.start, date(2026, 2, 28))
        XCTAssertEqual(march.end, date(2026, 3, 31))
        let april = budgetRepo.periodRange(containing: date(2026, 4, 15), for: budget)
        XCTAssertEqual(april.start, date(2026, 3, 31))
        XCTAssertEqual(april.end, date(2026, 4, 30))

        // 参考日早于起始日：首个周期从起始日起算
        let beforeStart = budgetRepo.periodRange(containing: date(2026, 1, 15), for: budget)
        XCTAssertEqual(beforeStart.start, date(2026, 1, 31))
        XCTAssertEqual(beforeStart.end, date(2026, 2, 28))
    }

    func test_periodRange_monthlyStartOn29thAnd30th_capsOnlyInShortMonths() throws {
        let cal = Calendar.current
        let on29th = try budgetRepo.addBudget(
            accountId: cashAccount.id, amount: 10_000, period: .month, startDate: date(2026, 1, 29)
        )
        let on30th = try budgetRepo.addBudget(
            accountId: wechatAccount.id, amount: 10_000, period: .month, startDate: date(2026, 1, 30)
        )

        // 2 月封顶到 28 号，3 月回到各自的锚点日
        let feb29 = budgetRepo.periodRange(containing: date(2026, 2, 10), for: on29th)
        XCTAssertEqual(feb29.start, date(2026, 1, 29))
        XCTAssertEqual(feb29.end, date(2026, 2, 28))
        XCTAssertEqual(budgetRepo.periodRange(containing: date(2026, 3, 10), for: on29th).end, date(2026, 3, 29))
        XCTAssertEqual(budgetRepo.periodRange(containing: date(2026, 3, 10), for: on30th).start, date(2026, 2, 28))
        XCTAssertEqual(budgetRepo.periodRange(containing: date(2026, 3, 10), for: on30th).end, date(2026, 3, 30))

        // 闰年：2028 年 2 月有 29 天，29 / 30 / 31 号锚点分别封顶到 29 / 29 / 29
        //（同一账户同周期只能有一个总预算，换一个账户建）
        let spareAccount = try repo.addAccount(name: "备用金", type: .other, initialBalance: 0)
        let leap = try budgetRepo.addBudget(
            accountId: spareAccount.id, amount: 10_000, period: .month, startDate: date(2027, 3, 31)
        )
        XCTAssertEqual(budgetRepo.periodRange(containing: date(2028, 2, 10), for: leap).end, date(2028, 2, 29))
        XCTAssertEqual(budgetRepo.periodRange(containing: date(2028, 3, 10), for: leap).start, date(2028, 2, 29))
        XCTAssertEqual(cal.component(.day, from: budgetRepo.periodRange(containing: date(2028, 3, 10), for: leap).end), 31)
    }

    func test_periodRange_yearlyStartOnLeapDay_returnsToLeapDay() throws {
        let yearly = try budgetRepo.addBudget(
            accountId: cashAccount.id, amount: 10_000, period: .year, startDate: date(2028, 2, 29)
        )
        for (reference, expectedStart) in [
            (date(2028, 3, 1), date(2028, 2, 29)),
            (date(2029, 3, 1), date(2029, 2, 28)),
            (date(2030, 3, 1), date(2030, 2, 28)),
            (date(2031, 3, 1), date(2031, 2, 28)),
            (date(2032, 3, 1), date(2032, 2, 29))
        ] {
            XCTAssertEqual(budgetRepo.periodRange(containing: reference, for: yearly).start, expectedStart)
        }
        XCTAssertEqual(budgetRepo.periodRange(containing: date(2032, 3, 1), for: yearly).end, date(2033, 2, 28))
    }

    func test_periodRange_weekly_advancesBySevenDays() throws {
        let weekly = try budgetRepo.addBudget(
            accountId: cashAccount.id, amount: 1_000, period: .week, startDate: date(2026, 1, 15)
        )
        let range = budgetRepo.periodRange(containing: date(2026, 2, 18), for: weekly)
        XCTAssertEqual(range.start, date(2026, 2, 12))
        XCTAssertEqual(range.end, date(2026, 2, 19))
    }

    /// 上一期与当前周期同锚点：衔接处恒有 previous.end == current.start，且上一期起点同样锚在月末
    func test_previousPeriodRange_joinsCurrentRangeAndStaysAnchored() throws {
        let budget = try budgetRepo.addBudget(
            accountId: cashAccount.id, amount: 10_000, period: .month, startDate: date(2026, 1, 31)
        )
        let cal = Calendar.current

        let current = budgetRepo.currentPeriodRange(for: budget)
        let previous = budgetRepo.previousPeriodRange(for: budget)
        XCTAssertNotNil(previous, "起始日早已过去，一定有上一期")
        XCTAssertEqual(previous?.end, current.start, "上一期终点必须接上当前周期起点（结转不重不漏）")
        XCTAssertEqual(previous?.start, BillingCycleCalculator.shiftedCycleStart(current.start, startDay: 31, offset: -1))
        XCTAssertEqual(cal.component(.day, from: current.start), cal.range(of: .day, in: .month, for: current.start)?.count,
                       "当前周期起点锚在当月最后一天")
    }

    func test_previousPeriodRange_isNilWhileInFirstPeriod() throws {
        let budget = try budgetRepo.addBudget(
            accountId: cashAccount.id, amount: 10_000, period: .month, startDate: Date()
        )
        XCTAssertNil(budgetRepo.previousPeriodRange(for: budget), "预算起始周期即当前周期，没有上一期可结转")
    }

    // MARK: - 工具

    private func monthStart() -> Date {
        let cal = Calendar.current
        return cal.date(from: cal.dateComponents([.year, .month], from: Date()))!
    }
}
