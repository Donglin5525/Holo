//
//  BudgetRepository.swift
//  Holo
//
//  预算数据仓库 - CRUD、预算状态计算、周期范围管理
//

import Foundation
import CoreData
import os.log

/// 预算管理错误
enum BudgetError: LocalizedError {
    case amountMustBePositive
    case budgetAlreadyExists
    case budgetNotFound
    case invalidAmount

    var errorDescription: String? {
        switch self {
        case .amountMustBePositive:
            return "预算金额必须大于 0"
        case .budgetAlreadyExists:
            return "该账户已存在相同周期的总预算"
        case .budgetNotFound:
            return "未找到预算记录"
        case .invalidAmount:
            return "请输入有效的预算金额"
        }
    }
}

/// 预算数据仓库
@MainActor
class BudgetRepository {

    // MARK: - Singleton

    static let shared = BudgetRepository()

    private var _context: NSManagedObjectContext?

    /// 取数上下文：默认懒加载 CoreDataStack.shared.viewContext；测试注入内存栈
    private var context: NSManagedObjectContext {
        get {
            if let _context { return _context }
            let main = CoreDataStack.shared.viewContext
            _context = main
            return main
        }
        set {
            _context = newValue
        }
    }

    private let logger = Logger(subsystem: "com.holo.app", category: "BudgetRepository")

    /// 账户清单来源（默认生产单例；测试注入内存栈仓库以隔离全局聚合口径）
    var accountsProvider: () -> [Account] = {
        FinanceRepository.shared.getAccounts(includeArchived: false)
    }

    private init() {}

    /// 测试专用：注入隔离 context（内存栈），不触碰 CoreDataStack.shared；
    /// 单例保持 private init，生产路径不受影响
    init(testContext: NSManagedObjectContext) {
        _context = testContext
    }

    // MARK: - CRUD

    /// 获取指定账户的所有预算
    func getBudgets(forAccount accountId: UUID) -> [Budget] {
        DuplicateRowFilter.deduplicatingCopies(Budget.fetchForAccount(accountId, in: context))
    }

    /// 获取指定账户的总预算
    func getTotalBudget(forAccount accountId: UUID, period: BudgetPeriod) -> Budget? {
        Budget.fetchTotalBudget(forAccount: accountId, period: period, in: context)
    }

    /// 新增预算
    func addBudget(
        accountId: UUID,
        amount: Decimal,
        period: BudgetPeriod,
        startDate: Date
    ) throws -> Budget {
        guard amount > 0 else {
            throw BudgetError.amountMustBePositive
        }

        // 检查是否已存在相同账户 + 周期的总预算
        if getTotalBudget(forAccount: accountId, period: period) != nil {
            throw BudgetError.budgetAlreadyExists
        }

        let budget = Budget.create(
            in: context,
            accountId: accountId,
            amount: NSDecimalNumber(decimal: amount),
            period: period,
            startDate: startDate
        )

        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        logger.info("预算已创建：账户=\(accountId.uuidString.prefix(8)), 金额=\(NSDecimalNumber(decimal: amount)), 周期=\(period.rawValue)")

        return budget
    }

    /// 更新预算金额和起始日期（不允许修改周期）
    func updateBudget(_ budget: Budget, amount: Decimal?, startDate: Date?) throws {
        if let amount {
            guard amount > 0 else {
                throw BudgetError.amountMustBePositive
            }
            budget.amount = NSDecimalNumber(decimal: amount)
        }

        if let startDate {
            budget.startDate = startDate
        }

        budget.updatedAt = Date()
        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        logger.info("预算已更新")
    }

    /// 删除预算
    func deleteBudget(_ budget: Budget) throws {
        budget.delete()
        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        logger.info("预算已删除")
    }

    // MARK: - Category Budget CRUD

    /// 新增分类预算
    func addCategoryBudget(
        accountId: UUID,
        categoryId: UUID,
        amount: Decimal,
        period: BudgetPeriod,
        startDate: Date
    ) throws -> Budget {
        guard amount > 0 else {
            throw BudgetError.amountMustBePositive
        }

        // 检查是否已存在相同账户 + 分类 + 周期的预算
        if getCategoryBudget(forAccount: accountId, categoryId: categoryId, period: period) != nil {
            throw BudgetError.budgetAlreadyExists
        }

        let budget = Budget.create(
            in: context,
            accountId: accountId,
            amount: NSDecimalNumber(decimal: amount),
            period: period,
            startDate: startDate,
            categoryId: categoryId
        )

        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        logger.info("分类预算已创建：分类=\(categoryId.uuidString.prefix(8)), 金额=\(NSDecimalNumber(decimal: amount))")

        return budget
    }

    /// 获取指定账户 + 分类的预算
    func getCategoryBudget(
        forAccount accountId: UUID,
        categoryId: UUID,
        period: BudgetPeriod
    ) -> Budget? {
        let request = Budget.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "accountId == %@ AND period == %@ AND categoryId == %@",
                accountId as CVarArg,
                period.rawValue,
                categoryId as CVarArg
            ),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.fetchLimit = 1
        return (try? context.fetch(request)).flatMap { $0.first }
    }

    /// 获取指定账户的所有分类预算
    func getCategoryBudgets(forAccount accountId: UUID) -> [Budget] {
        DuplicateRowFilter.deduplicatingCopies(Budget.fetchCategoryBudgets(forAccount: accountId, in: context))
    }

    // MARK: - Budget Status Computation

    /// 计算指定预算的当前状态（严格预算模式开启时，progress/remaining 基于「原始额度 − 上一期超支结转」的有效额度）
    func computeBudgetStatus(budget: Budget) -> BudgetStatus? {
        let range = currentPeriodRange(for: budget)
        let originalAmount = budget.amount.decimalValue
        let deduction = carryoverDeduction(for: budget)
        let effectiveAmount = max(0, originalAmount - deduction)

        let spentAmount = fetchSpentAmount(
            range: range,
            accountId: budget.accountId,
            categoryId: budget.categoryId
        )
        let remainingAmount = effectiveAmount - spentAmount
        let progress: Double
        if effectiveAmount > 0 {
            progress = Double(truncating: NSDecimalNumber(decimal: spentAmount / effectiveAmount))
        } else {
            progress = spentAmount > 0 ? 1.0 : 0.0
        }

        let cal = Calendar.current
        let remainingDays = max(0, cal.dateComponents([.day], from: Date(), to: range.end).day ?? 0)

        return BudgetStatus(
            id: budget.id,
            budget: budget,
            budgetAmount: originalAmount,
            carryoverDeduction: deduction,
            effectiveAmount: effectiveAmount,
            spentAmount: spentAmount,
            remainingAmount: remainingAmount,
            progress: progress,
            periodStartDate: range.start,
            periodEndDate: range.end,
            isOverBudget: progress >= 1.0,
            isWarning: progress >= 0.8 && progress < 1.0,
            remainingDays: remainingDays
        )
    }

    /// 预算口径交易查询请求：已花金额（fetchSpentAmount）与明细列表共用同一谓词构造，
    /// 保证明细净额合计 ≡ 预算展示的已花金额。口径：
    /// 分类预算含子分类；未到期分期/计划流水不计（occurredPredicate）；
    /// 对账调整流水排除；软删排除；CloudKit 副本去重由调用方处理。
    private func budgetTransactionRequest(
        range: (start: Date, end: Date),
        accountId: UUID,
        categoryId: UUID?,
        refunds: Bool
    ) -> NSFetchRequest<Transaction> {
        let request = Transaction.fetchRequest()
        var format = "account.id == %@ AND date >= %@ AND date < %@ AND type == %@"
        var arguments: [Any] = [
            accountId,
            range.start as NSDate,
            range.end as NSDate,
            (refunds ? TransactionType.income : TransactionType.expense).rawValue
        ]
        if refunds {
            format += " AND refundOfTransactionId != nil"
        }
        if let categoryId {
            format += " AND (category.id == %@ OR category.parentId == %@)"
            arguments.append(categoryId)
            arguments.append(categoryId)
        }
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: format, argumentArray: arguments),
            NSPredicate(format: "deletedAt == nil"),
            FinanceTransactionOccurrencePolicy.occurredPredicate(),
            FinanceTransactionOccurrencePolicy.reconciliationExclusionPredicate()
        ])
        return request
    }

    /// 预算口径的支出明细（与已花金额同源同口径）
    func fetchBudgetExpenseTransactions(
        range: (start: Date, end: Date),
        accountId: UUID,
        categoryId: UUID?
    ) -> [Transaction] {
        let request = budgetTransactionRequest(range: range, accountId: accountId, categoryId: categoryId, refunds: false)
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 预算口径的退款笔：明细列表随支出一并展示，日汇总与合计按净额（支出 − 退款）冲减
    func fetchBudgetRefundTransactions(
        range: (start: Date, end: Date),
        accountId: UUID,
        categoryId: UUID?
    ) -> [Transaction] {
        let request = budgetTransactionRequest(range: range, accountId: accountId, categoryId: categoryId, refunds: true)
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 按预算口径统计指定周期内的支出（总预算 = 账户全部支出；分类预算 = 含子分类，带购物小账时按明细拆类）
    /// 对账调整流水不属于真实消费，不计入预算已花。
    /// 退款笔（type=income + refundOfTransactionId）按负支出冲减已花，与收支统计口径一致。
    /// 已发生口径与统计入口同源（occurredPredicate）：未到期的未来分期/计划流水不计入已花。
    private func fetchSpentAmount(
        range: (start: Date, end: Date),
        accountId: UUID,
        categoryId: UUID?
    ) -> Decimal {
        guard let categoryId else {
            // 总预算口径恒以主账单为准，零改动
            let expenses = fetchBudgetExpenseTransactions(range: range, accountId: accountId, categoryId: nil)
            let refunds = fetchBudgetRefundTransactions(range: range, accountId: accountId, categoryId: nil)
            return expenses.reduce(Decimal(0)) { $0 + $1.amount.decimalValue }
                - refunds.reduce(Decimal(0)) { $0 + $1.amount.decimalValue }
        }

        // 分类预算：若账户周期内有带购物小账的支出交易，按明细实际分类分配（与分类统计严格同口径）
        let allExpenses = fetchBudgetExpenseTransactions(range: range, accountId: accountId, categoryId: nil)
        let lineItemsMap = TransactionLineItemRepository.fetchItemsByTransaction(
            for: allExpenses.map(\.id),
            in: context
        )
        if lineItemsMap.isEmpty {
            let expenses = fetchBudgetExpenseTransactions(range: range, accountId: accountId, categoryId: categoryId)
            let refunds = fetchBudgetRefundTransactions(range: range, accountId: accountId, categoryId: categoryId)
            return expenses.reduce(Decimal(0)) { $0 + $1.amount.decimalValue }
                - refunds.reduce(Decimal(0)) { $0 + $1.amount.decimalValue }
        }

        let catReq = Category.fetchRequest()
        catReq.predicate = NSPredicate(format: "deletedAt == nil")
        let allCats = (try? context.fetch(catReq)) ?? []
        var catParentMap: [UUID: UUID?] = [:]
        for cat in allCats { catParentMap[cat.id] = cat.parentId }
        let validCatIDs = Set(catParentMap.keys)

        let allRefunds = fetchBudgetRefundTransactions(range: range, accountId: accountId, categoryId: nil)
        var refundedByOrigin: [UUID: Decimal] = [:]
        for refund in allRefunds {
            if let originId = refund.refundOfTransactionId {
                refundedByOrigin[originId, default: 0] += refund.amount.decimalValue
            }
        }

        let slices = allExpenses.map { tx in
            FinanceLineItemLedgerAllocator.TransactionSlice(
                transactionId: tx.id,
                grossAmount: tx.amount.decimalValue,
                refundedAmount: refundedByOrigin[tx.id] ?? 0,
                primaryOrSubCategoryId: tx.category?.id
            )
        }
        let itemSlices = lineItemsMap.mapValues { items in
            items.map { FinanceLineItemLedgerAllocator.ItemSlice(categoryId: $0.categoryId, paidAmount: $0.paidAmount) }
        }
        let buckets = FinanceLineItemLedgerAllocator.allocate(
            transactions: slices,
            lineItemsByTransaction: itemSlices,
            validCategoryIDs: validCatIDs
        )
        return buckets.reduce(Decimal(0)) { acc, bucket in
            guard let cid = bucket.categoryId else { return acc }
            let parentId = catParentMap[cid] ?? nil
            if cid == categoryId || parentId == categoryId {
                return acc + bucket.amount
            }
            return acc
        }
    }

    /// 计算指定账户的当前总预算状态（便捷方法）
    func computeTotalBudgetStatus(
        forAccount accountId: UUID,
        period: BudgetPeriod
    ) -> BudgetStatus? {
        guard let budget = getTotalBudget(forAccount: accountId, period: period) else {
            return nil
        }
        return computeBudgetStatus(budget: budget)
    }

    // MARK: - Period Range Calculation

    /// 以预算起始日为锚点、第 `index` 期（从 0 起）的起点：从锚点一次加 `index` 个周期。
    ///
    /// 不能拿上一期的起点接着加：链式相加会在第一个小月丢掉锚点日——起始日 31 号的月预算
    /// 会变成 1/31、2/28、3/28、4/28…，从 3 月起永远停在 28 号，与统计页按 31 号锚定的「月」错开。
    private func anchoredPeriodStart(at index: Int, anchor: Date, component: Calendar.Component, calendar: Calendar) -> Date? {
        calendar.date(byAdding: component, value: index, to: anchor)
    }

    /// 包含 `reference` 的那一期序号。先用「锚点到 reference 已走过的整周期数」估一个起点
    /// （估算至多少算一两期），再顺着期次起点向后找。
    private func periodIndex(containing reference: Date, anchor: Date, component: Calendar.Component, calendar: Calendar) -> Int {
        let elapsed = max(0, calendar.dateComponents([component], from: anchor, to: reference).value(for: component) ?? 0)
        var index = max(0, elapsed - 1)
        while let next = anchoredPeriodStart(at: index + 1, anchor: anchor, component: component, calendar: calendar),
              next <= reference {
            index += 1
        }
        return index
    }

    /// 计算包含 reference 的预算周期日期范围（起始日在未来时 = 从起始日起的首个周期）
    func periodRange(containing reference: Date, for budget: Budget) -> (start: Date, end: Date) {
        let cal = Calendar.current
        let anchor = cal.startOfDay(for: budget.startDate)
        let component = budget.budgetPeriod.calendarComponent
        let index = periodIndex(containing: reference, anchor: anchor, component: component, calendar: cal)

        guard let start = anchoredPeriodStart(at: index, anchor: anchor, component: component, calendar: cal) else {
            return (anchor, reference)
        }
        let end = anchoredPeriodStart(at: index + 1, anchor: anchor, component: component, calendar: cal) ?? reference
        return (start, end)
    }

    /// 计算预算的当前周期日期范围
    func currentPeriodRange(for budget: Budget) -> (start: Date, end: Date) {
        periodRange(containing: Date(), for: budget)
    }

    /// 计算当前周期的上一期范围（严格预算模式结转用）
    /// 与当前周期同锚点、同一套期次，衔接处恒有 previous.end == current.start
    /// 返回 nil 表示预算起始周期即当前周期（无上一期）
    func previousPeriodRange(for budget: Budget) -> (start: Date, end: Date)? {
        let cal = Calendar.current
        let anchor = cal.startOfDay(for: budget.startDate)
        let component = budget.budgetPeriod.calendarComponent
        let currentIndex = periodIndex(containing: Date(), anchor: anchor, component: component, calendar: cal)

        guard currentIndex > 0,
              let start = anchoredPeriodStart(at: currentIndex - 1, anchor: anchor, component: component, calendar: cal),
              let end = anchoredPeriodStart(at: currentIndex, anchor: anchor, component: component, calendar: cal) else {
            return nil
        }
        return (start, end)
    }

    // MARK: - Strict Budget Carryover

    /// 严格预算模式：上一期超支结转额
    /// 只作用于总预算（分类预算不结转）；超支按上一期原始预算判定（不按有效额度），债务只传导一期；
    /// 开关按账户粒度；历史不追溯：上一期起点早于该账户开启时间所在周期时不结转
    func carryoverDeduction(for budget: Budget) -> Decimal {
        guard budget.categoryId == nil,
              let enabledAt = FinanceBudgetSettings.shared.enabledAt(for: budget.accountId),
              let previous = previousPeriodRange(for: budget) else { return 0 }

        let enabledPeriodStart = periodRange(containing: enabledAt, for: budget).start
        guard previous.start >= enabledPeriodStart else { return 0 }

        let previousSpent = fetchSpentAmount(
            range: previous,
            accountId: budget.accountId,
            categoryId: budget.categoryId
        )
        return max(0, previousSpent - budget.amount.decimalValue)
    }

    // MARK: - Global Aggregation（首页卡片）

    /// 计算全局总预算状态（跨所有活跃账户聚合，各账户有效额度各自结转后求和）
    func computeGlobalTotalBudgetStatus(period: BudgetPeriod) -> GlobalBudgetSummary? {
        let accounts = accountsProvider()
        var totalOriginalAmount: Decimal = 0
        var totalEffectiveAmount: Decimal = 0
        var totalCarryoverDeduction: Decimal = 0
        var totalSpentAmount: Decimal = 0
        var minRemainingDays = Int.max
        var hasAnyBudget = false

        for account in accounts {
            guard let budget = getTotalBudget(forAccount: account.id, period: period),
                  let status = computeBudgetStatus(budget: budget) else {
                continue
            }
            hasAnyBudget = true
            totalOriginalAmount += status.budgetAmount
            totalEffectiveAmount += status.effectiveAmount
            totalCarryoverDeduction += status.carryoverDeduction
            totalSpentAmount += status.spentAmount
            minRemainingDays = min(minRemainingDays, status.remainingDays)
        }

        guard hasAnyBudget else { return nil }

        let progress: Double
        if totalEffectiveAmount > 0 {
            progress = Double(truncating: NSDecimalNumber(decimal: totalSpentAmount / totalEffectiveAmount))
        } else {
            progress = totalSpentAmount > 0 ? 1.0 : 0.0
        }

        return GlobalBudgetSummary(
            totalBudgetAmount: totalEffectiveAmount,
            totalOriginalAmount: totalOriginalAmount,
            totalCarryoverDeduction: totalCarryoverDeduction,
            totalSpentAmount: totalSpentAmount,
            totalRemainingAmount: totalEffectiveAmount - totalSpentAmount,
            progress: progress,
            isOverBudget: progress >= 1.0,
            isWarning: progress >= 0.8 && progress < 1.0,
            remainingDays: minRemainingDays == Int.max ? 0 : minRemainingDays
        )
    }

    /// 获取分类预算预警列表（progress >= 0.8，跨所有账户）
    func getWarningCategoryBudgets(period: BudgetPeriod) -> [CategoryBudgetWarning] {
        let accounts = accountsProvider()
        var warnings: [CategoryBudgetWarning] = []

        for account in accounts {
            let categoryBudgets = getCategoryBudgets(forAccount: account.id)
            for budget in categoryBudgets {
                guard let status = computeBudgetStatus(budget: budget),
                      status.progress >= 0.8 else { continue }
                let category = findCategory(by: budget.categoryId)
                warnings.append(CategoryBudgetWarning(
                    categoryId: budget.categoryId,
                    categoryName: category?.name ?? "未知分类",
                    categoryIcon: category?.icon ?? "cat_other_exp",
                    categoryColor: category?.resolvedColorHex ?? HoloEntityPalette.warmStone.lightHex,
                    progress: status.progress,
                    isOverBudget: status.isOverBudget
                ))
            }
        }
        return warnings.sorted { $0.progress > $1.progress }
    }

    // MARK: - Category Budget Overview（预算详情页科目预算区）

    /// 月度分类预算总览列表：全部账户视角（accountId = nil）同科目跨账户合并成一行，
    /// 单账户视角只取该账户；仅含月度周期（周/年预算仍在账户详情页管理，不上预算详情页）。
    /// 排序按进度降序（超支在前）。
    func computeMonthlyCategoryBudgetOverviews(accountId: UUID?) -> [CategoryBudgetOverview] {
        let accounts = accountsProvider().filter { accountId == nil || $0.id == accountId }
        var categoryCache: [UUID: Category] = [:]
        var statusesByCategory: [UUID: [BudgetStatus]] = [:]

        for account in accounts {
            let monthlyBudgets = Budget.fetchCategoryBudgets(forAccount: account.id, in: context)
                .filter { $0.budgetPeriod == .month }
            for budget in monthlyBudgets {
                guard let categoryId = budget.categoryId,
                      let status = computeBudgetStatus(budget: budget) else { continue }
                if categoryCache[categoryId] == nil {
                    categoryCache[categoryId] = findCategory(by: categoryId)
                }
                statusesByCategory[categoryId, default: []].append(status)
            }
        }

        return statusesByCategory.compactMap { categoryId, statuses in
            let category = categoryCache[categoryId]
            let overview = CategoryBudgetOverview(
                categoryId: categoryId,
                categoryName: category?.name ?? "未知分类",
                categoryIcon: category?.icon ?? "cat_other_exp",
                categoryColor: category?.resolvedColorHex ?? HoloEntityPalette.warmStone.lightHex,
                statuses: statuses
            )
            return overview
        }
        .sorted { $0.progress > $1.progress }
    }

    /// 单科目月度预算总览（科目预算明细弹层编辑预算后重拉用；accountId = nil 跨账户合并）
    func computeCategoryBudgetOverview(categoryId: UUID, accountId: UUID?) -> CategoryBudgetOverview? {
        computeMonthlyCategoryBudgetOverviews(accountId: accountId)
            .first { $0.categoryId == categoryId }
    }

    // MARK: - Helpers

    /// 按 UUID 查找分类
    func findCategory(by id: UUID?) -> Category? {
        guard let id else { return nil }
        let request = Category.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "id == %@", id as CVarArg),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }
}
