//
//  FinanceRepository+Accounts.swift
//  Holo
//
//  账户相关操作
//

import Foundation
import CoreData

/// 单账户余额观测结果（目标闭环 §6.2）：缺失/软删/查询失败与「余额为 0」严格区分
enum FinanceAccountBalanceObservation: Equatable {
    case observed(balance: Decimal, asOf: Date, accountName: String, accountType: AccountType)
    case accountMissing
    case accountDeleted
    case queryFailed

    var balance: Decimal? {
        if case .observed(let balance, _, _, _) = self { return balance }
        return nil
    }
}

extension FinanceRepository {

    // MARK: - Account Operations

    func getAllAccounts() async throws -> [Account] {
        let request = Account.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [
            NSSortDescriptor(key: "isDefault", ascending: false),
            NSSortDescriptor(key: "sortOrder", ascending: true)
        ]
        return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
    }

    /// 获取账户列表（可选是否包含归档）
    func getAccounts(includeArchived: Bool = false) -> [Account] {
        let request = Account.fetchRequest()
        if !includeArchived {
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "isArchived == false"),
                NSPredicate(format: "deletedAt == nil")
            ])
        } else {
            request.predicate = NSPredicate(format: "deletedAt == nil")
        }
        request.sortDescriptors = [
            NSSortDescriptor(key: "isDefault", ascending: false),
            NSSortDescriptor(key: "sortOrder", ascending: true)
        ]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    func getDefaultAccount() async throws -> Account? {
        Account.getDefaultAccount(in: context)
    }

    /// 同步版本获取默认账户
    func getDefaultAccountSync() -> Account? {
        Account.getDefaultAccount(in: context)
    }

    /// 根据 ID 查找账户，供长期成本自动生成流水使用
    func findAccount(by id: UUID) -> Account? {
        let request = Account.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    // MARK: 账户 CRUD

    /// 账户重名校验（新建 / 改名共用）：同类型、同名、未删除、未归档的账户已在用则拒绝。
    /// 已归档的同名账户不占名字——「把旧的『现金』归档，再建一个新的『现金』」是正常用法。
    /// - Parameter excluding: 改名时传自己
    private func validateAccountNameAvailable(
        _ name: String,
        type: AccountType,
        excluding excludedID: UUID? = nil
    ) throws {
        let request = Account.fetchRequest()
        request.predicate = NSPredicate(
            format: "type == %@ AND name == %@ AND deletedAt == nil AND isArchived == NO",
            type.rawValue, name.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        if try context.fetch(request).contains(where: { $0.id != excludedID }) {
            throw AccountError.duplicateName
        }
    }

    /// 创建新账户
    /// - Throws: 同类型同名账户已存在抛 `duplicateName`；持久化失败抛错（D01：保存失败不得静默走成功路径——
    ///   磁盘/数据库异常时调用方必须让用户看到失败并保留输入）
    @discardableResult
    func addAccount(
        name: String,
        type: AccountType,
        icon: String = "",
        color: String? = nil,
        initialBalance: Decimal = 0,
        notes: String? = nil,
        billingDay: Int? = nil,
        dueDay: Int? = nil,
        creditLimit: Decimal? = nil,
        dueReminderEnabled: Bool? = nil,
        dueReminderLeadDays: Int? = nil
    ) throws -> Account {
        try validateAccountNameAvailable(name, type: type)

        let accountColor = color ?? type.defaultColor
        let sortOrder = Int16(getAccounts(includeArchived: true).count)

        let account = Account.create(
            in: context,
            name: name,
            type: type.rawValue,
            initialBalance: NSDecimalNumber(decimal: initialBalance),
            icon: icon,
            color: accountColor,
            sortOrder: sortOrder,
            notes: notes
        )
        // 信用卡账单信息
        if type.isCreditCard {
            if let billingDay = billingDay { account.billingDay = NSNumber(value: billingDay) }
            if let dueDay = dueDay { account.dueDay = NSNumber(value: dueDay) }
            if let creditLimit = creditLimit { account.creditLimit = NSDecimalNumber(decimal: creditLimit) }
            account.dueReminderEnabled = dueReminderEnabled ?? false
            if let leadDays = dueReminderLeadDays { account.dueReminderLeadDays = Int16(leadDays) }
        }
        try context.save()
        // 账户写入不广播 financeDataDidChange，还款提醒在此显式重排（下同）
        CreditCardDueReminderScheduler.shared.refresh()
        // 产品埋点：新建账户（唯一调用方=添加账户页，种子不走此函数）
        HoloProductAnalytics.shared.track(.accountCreated, ["type": type.rawValue])
        return account
    }

    /// 更新账户信息
    /// - Parameter initialBalance: 双层 Optional 区分「不改」（nil）与「改为某值/0」（.some）；修改会使余额直接跳变，并使已有对账锚点失效
    /// - Throws: 持久化失败抛错（同 D01 口径）
    func updateAccount(
        _ account: Account,
        name: String? = nil,
        icon: String? = nil,
        color: String? = nil,
        notes: String? = nil,
        billingDay: Int? = nil,
        dueDay: Int? = nil,
        creditLimit: Decimal?? = nil,
        initialBalance: Decimal?? = nil,
        dueReminderEnabled: Bool? = nil,
        dueReminderLeadDays: Int? = nil
    ) throws {
        if let name = name {
            // 名称真的变了才查重（原名保存、只改首尾空白都放行）
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != account.name.trimmingCharacters(in: .whitespacesAndNewlines) {
                try validateAccountNameAvailable(trimmed, type: account.accountType, excluding: account.id)
            }
            account.name = name
        }
        if let icon = icon { account.customIcon = icon }
        if let color = color { account.color = color }
        if let notes = notes { account.notes = notes }
        // 信用卡账单信息（传值则更新）
        if let billingDay = billingDay { account.billingDay = NSNumber(value: billingDay) }
        if let dueDay = dueDay { account.dueDay = NSNumber(value: dueDay) }
        if case .some(let limit) = creditLimit { account.creditLimit = limit.map { NSDecimalNumber(decimal: $0) } }
        // 还款提醒（nil = 不改）
        if let enabled = dueReminderEnabled { account.dueReminderEnabled = enabled }
        if let leadDays = dueReminderLeadDays { account.dueReminderLeadDays = Int16(leadDays) }
        if case .some(.some(let balance)) = initialBalance { account.initialBalance = NSDecimalNumber(decimal: balance) }
        account.updatedAt = Date()
        try context.save()
        CreditCardDueReminderScheduler.shared.refresh()
        broadcastFinanceDataDidChange()
    }

    /// 删除账户前的业务守卫（有交易的账户不可删除、默认账户不可删除）。
    /// 单独暴露：删除延后到详情页离场后执行时，页面退场前先用它预检并向用户提示。
    func validateAccountDeletable(_ account: Account) throws {
        let transactionCount = getTransactionCount(for: account)
        guard transactionCount == 0 else {
            throw AccountError.hasTransactions(count: transactionCount)
        }
        guard !account.isDefault else {
            throw AccountError.cannotDeleteDefault
        }
    }

    /// 删除账户（有交易的账户不可删除）
    func deleteAccount(_ account: Account) throws {
        try validateAccountDeletable(account)
        // 清理该账户的所有预算记录
        Budget.deleteAllForAccount(account.id, in: context)
        context.delete(account)
        try context.save()
        CreditCardDueReminderScheduler.shared.refresh()
        broadcastFinanceDataDidChange()
    }

    /// 归档账户（默认账户不可归档）
    func archiveAccount(_ account: Account) throws {
        guard !account.isDefault else {
            throw AccountError.cannotArchiveDefault
        }
        account.isArchived = true
        account.updatedAt = Date()
        try context.save()
        CreditCardDueReminderScheduler.shared.refresh()
        broadcastFinanceDataDidChange()
    }

    /// 取消归档
    func unarchiveAccount(_ account: Account) {
        account.isArchived = false
        account.updatedAt = Date()
        try? context.save()
        CreditCardDueReminderScheduler.shared.refresh()
        broadcastFinanceDataDidChange()
    }

    // MARK: 默认账户管理

    /// 设置默认账户（旧默认取消，新默认设置）
    func setDefaultAccount(_ account: Account) {
        // 取消当前默认
        if let currentDefault = Account.getDefaultAccount(in: context) {
            currentDefault.isDefault = false
        }
        account.isDefault = true
        account.updatedAt = Date()
        try? context.save()
    }

    /// 确保有默认账户（兜底）
    func ensureDefaultAccount() {
        Account.ensureDefaultAccount(in: context)
    }

    // MARK: 余额计算

    /// 收支净额的轻量计算：两列投影（type + amount，不物化托管对象、不触发关系故障）
    /// + 内存 Decimal 精确累加。口径与旧的逐笔累加完全一致（type 非 income 的行
    /// 含非法取值，均按支出侧减去——`TransactionType(rawValue:) ?? .expense` 同语义）。
    /// 返回 nil = 查询失败（调用方按各自失败语义回退，如余额观测的 queryFailed）。
    /// 此前三个余额函数都是全量物化 NSManagedObject 逐笔累加：上万账单时账户页/
    /// 净资产/余额曲线每次打开都在主线程把全库账单搬一遍（2026-10-30 性能审计 C1/C2）。
    /// 注：不走 NSExpression 的 sum: 聚合——Decimal 属性上实测抛 NSInvalidArgumentException
    /// （FinanceReconciliationTests），且 SQL 浮点求和伤金额精度，故投影后精确累加。
    private func netAmount(basePredicate: NSPredicate) -> Decimal? {
        let request = NSFetchRequest<NSDictionary>(entityName: "Transaction")
        request.resultType = .dictionaryResultType
        request.predicate = basePredicate
        request.propertiesToFetch = ["type", "amount"]
        guard let rows = try? context.fetch(request) as? [[String: Any]] else { return nil }
        var net = Decimal.zero
        for row in rows {
            let isIncome = (row["type"] as? String) == TransactionType.income.rawValue
            let amount = (row["amount"] as? NSDecimalNumber)?.decimalValue ?? .zero
            net += isIncome ? amount : -amount
        }
        return net
    }

    /// 获取账户当前余额（实时计算：initialBalance + 收入 - 支出）
    func getAccountBalance(_ account: Account) -> Decimal {
        let base = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "account == %@", account),
            FinanceTransactionOccurrencePolicy.occurredPredicate(),
            NSPredicate(format: "deletedAt == nil")
        ])
        guard let net = netAmount(basePredicate: base) else {
            return account.initialBalance.decimalValue
        }
        return account.initialBalance.decimalValue + net
    }

    /// 获取截止到指定日期的累计余额（initialBalance + 该日期之前的全部收入-支出）
    func getCumulativeBalance(before date: Date) -> Decimal {
        let accounts = getAccounts(includeArchived: false)

        // 所有账户的初始余额之和（交易查询不过滤账户：无账户的交易同样参与，与旧行为一致）
        let initialTotal = accounts.reduce(Decimal(0)) { $0 + $1.initialBalance.decimalValue }

        let base = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "date < %@", date as NSDate),
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: min(date, Date())),
            NSPredicate(format: "deletedAt == nil")
        ])
        guard let net = netAmount(basePredicate: base) else {
            return initialTotal
        }
        return initialTotal + net
    }

    /// 截止到指定日期、单个账户的累计余额（该账户 initialBalance + 此前收支净额，含对账调整）。
    /// 统计页按账户下钻时作余额曲线起点；与 getCumulativeBalance 同口径，仅圈定到所选账户。
    /// 账户缺失返回 0 是统计页旧行为；目标结果读取必须用 `accountBalanceObservation`，缺失 ≠ 0 元。
    func getAccountCumulativeBalance(accountId: UUID, before date: Date) -> Decimal {
        let accountRequest = Account.fetchRequest()
        accountRequest.predicate = NSPredicate(format: "id == %@", accountId as CVarArg)
        accountRequest.fetchLimit = 1
        guard let account = try? context.fetch(accountRequest).first else { return 0 }
        return accumulatedBalance(for: account, before: date) ?? account.initialBalance.decimalValue
    }

    /// 单账户余额的类型化读取（2026-10-20 目标闭环 §6.2）：
    /// 账户不存在 / 已软删 / 查询失败各自有明确状态，不能被当成 0 元观测。
    /// 余额算法与 getAccountCumulativeBalance 同源，不另写一份财务计算器。
    func accountBalanceObservation(accountId: UUID, before date: Date) -> FinanceAccountBalanceObservation {
        let accountRequest = Account.fetchRequest()
        accountRequest.predicate = NSPredicate(format: "id == %@", accountId as CVarArg)
        accountRequest.fetchLimit = 1
        let fetched: [Account]
        do {
            fetched = try context.fetch(accountRequest)
        } catch {
            return .queryFailed
        }
        guard let account = fetched.first else { return .accountMissing }
        guard account.deletedAt == nil else { return .accountDeleted }
        guard let balance = accumulatedBalance(for: account, before: date) else { return .queryFailed }
        return .observed(balance: balance,
                         asOf: min(date, Date()),
                         accountName: account.name,
                         accountType: account.accountType)
    }

    /// initialBalance + date 之前已发生收支净额（含对账调整）；交易查询失败返回 nil
    private func accumulatedBalance(for account: Account, before date: Date) -> Decimal? {
        let base = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "account.id == %@", account.id as CVarArg),
            NSPredicate(format: "date < %@", date as NSDate),
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: min(date, Date())),
            NSPredicate(format: "deletedAt == nil")
        ])
        guard let net = netAmount(basePredicate: base) else { return nil }
        return account.initialBalance.decimalValue + net
    }

    /// 获取净资产信息（总资产、总负债、净资产）
    func getTotalNetWorth() -> (assets: Decimal, liabilities: Decimal, netWorth: Decimal) {
        let accounts = getAccounts(includeArchived: false)
        var totalAssets: Decimal = 0
        var totalLiabilities: Decimal = 0

        for account in accounts {
            let balance = getAccountBalance(account)
            if balance >= 0 {
                totalAssets += balance
            } else {
                totalLiabilities += abs(balance)
            }
        }

        return (totalAssets, totalLiabilities, totalAssets - totalLiabilities)
    }

    // MARK: 余额调整与对账

    /// 余额调整（创建 income/expense 交易 + "余额调整"分类）
    /// 生成的交易带 isReconciliationAdjustment 标记：参与余额，不计入收支统计。
    @discardableResult
    func adjustBalance(
        account: Account,
        newBalance: Decimal,
        note: String?,
        date: Date = Date()
    ) throws -> Transaction {
        let currentBalance = getAccountBalance(account)
        let difference = newBalance - currentBalance

        guard difference != 0 else {
            throw AccountError.noBalanceChange
        }

        let isIncome = difference > 0
        let absoluteAmount = abs(difference)
        let transactionType: TransactionType = isIncome ? .income : .expense
        let adjustCategory = try ensureBalanceAdjustmentCategory(type: transactionType)

        let transaction = Transaction(context: context)
        transaction.id = UUID()
        transaction.amount = NSDecimalNumber(decimal: absoluteAmount)
        transaction.type = transactionType.rawValue
        transaction.category = adjustCategory
        transaction.account = account
        transaction.date = date
        transaction.note = note ?? "[对账调整]"
        transaction.remark = nil
        transaction.tags = nil
        transaction.isReconciliationAdjustment = true
        transaction.createdAt = Date()
        transaction.updatedAt = Date()
        try context.save()
        return transaction
    }

    /// 写入对账锚点：调用前提是「当前实时余额 == 用户确认的真实余额」。
    /// 只在对账页内达成对平时调用；用户选择去修历史账单时不调用。
    func markReconciled(_ account: Account, balance: Decimal) {
        account.lastReconciledAt = Date()
        account.lastReconciledBalance = NSDecimalNumber(decimal: balance)
        account.updatedAt = Date()
        try? context.save()
    }

    /// 对账状态（余额可信度）
    enum ReconciliationStatus: Equatable {
        /// 从未对账
        case neverReconciled
        /// 已对平（可信）
        case reconciled(date: Date, balance: Decimal)
        /// 已对平，其后有 N 笔新账（仍可信，新账未验证）
        case reconciledWithActivity(date: Date, balance: Decimal, newCount: Int)
        /// 基准已变动（锚点前的账被动过：改/删/软删/撤回导入），建议重新对账
        case broken(date: Date)
    }

    /// 账户对账状态：锚点自洽检测 + 锚点后新增笔数。
    /// 自洽 = 期初 + 锚点时刻之前已发生流水净额 == lastReconciledBalance；
    /// 对账调整流水 date 恒为「现在」，回溯锚点前净额时天然不被污染。
    func getReconciliationStatus(_ account: Account) -> ReconciliationStatus {
        guard let anchorDate = account.lastReconciledAt,
              let anchorBalance = account.lastReconciledBalance?.decimalValue else {
            return .neverReconciled
        }

        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "account == %@", account),
            NSPredicate(format: "date <= %@", anchorDate as NSDate),
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: anchorDate),
            NSPredicate(format: "deletedAt == nil")
        ])
        guard let beforeAnchor = try? context.fetch(request) else {
            return .broken(date: anchorDate)
        }

        var theoretical = account.initialBalance.decimalValue
        for tx in beforeAnchor {
            if tx.transactionType == .income {
                theoretical += tx.amount.decimalValue
            } else {
                theoretical -= tx.amount.decimalValue
            }
        }
        guard theoretical == anchorBalance else {
            return .broken(date: anchorDate)
        }

        let countRequest = Transaction.fetchRequest()
        countRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "account == %@", account),
            NSPredicate(format: "date > %@", anchorDate as NSDate),
            FinanceTransactionOccurrencePolicy.occurredPredicate(),
            NSPredicate(format: "deletedAt == nil")
        ])
        let newCount = (try? context.count(for: countRequest)) ?? 0

        if newCount > 0 {
            return .reconciledWithActivity(date: anchorDate, balance: anchorBalance, newCount: newCount)
        }
        return .reconciled(date: anchorDate, balance: anchorBalance)
    }

    private func ensureBalanceAdjustmentCategory(type: TransactionType) throws -> Category {
        // 「余额调整」是种子数据：查重/父级挂靠/创建统一走三语词表 + 固化种子语言，
        // 与 Category.seedDefaultCategories 种下去的名字保持同一语言
        let adjustmentName = FinanceSeedVocabulary.balanceAdjustment.value(for: .seedLanguage)
        let categoryRequest = Category.fetchRequest()
        categoryRequest.predicate = NSPredicate(
            format: "isSystem == true AND name == %@ AND type == %@ AND parentId != nil",
            adjustmentName,
            type.rawValue
        )
        categoryRequest.fetchLimit = 1
        if let existing = try context.fetch(categoryRequest).first {
            return existing
        }

        let parentName = type == .income
            ? FinanceSeedVocabulary.otherIncome.value(for: .seedLanguage)
            : FinanceSeedVocabulary.other.value(for: .seedLanguage)
        let parentRequest = Category.fetchRequest()
        parentRequest.predicate = NSPredicate(
            format: "name == %@ AND type == %@ AND parentId == nil",
            parentName,
            type.rawValue
        )
        parentRequest.fetchLimit = 1
        guard let parent = try context.fetch(parentRequest).first else {
            throw AccountError.systemCategoryNotFound
        }

        let category = Category.create(
            in: context,
            id: FinanceSeedIdentity.balanceAdjustmentSubID(typeRaw: type.rawValue),
            name: adjustmentName,
            icon: "arrow.triangle.2.circlepath",
            color: "#94A3B8",
            type: type.rawValue,
            isDefault: true,
            sortOrder: 999,
            parentId: parent.id,
            isSystem: true
        )
        try context.save()
        return category
    }

    // MARK: 账户详情查询

    /// 获取账户在某时间范围内的收支统计（用于账单周期统计；与账本/统计同口径：已发生 + 排对账 + 去重 + 退款冲减支出）
    func getAccountSummary(accountId: UUID, from start: Date, to end: Date) -> (income: Decimal, expense: Decimal, net: Decimal) {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "account.id == %@ AND date >= %@ AND date < %@",
                accountId as CVarArg,
                start as NSDate,
                end as NSDate
            ),
            FinanceTransactionOccurrencePolicy.occurredPredicate(),
            FinanceTransactionOccurrencePolicy.reconciliationExclusionPredicate(),
            NSPredicate(format: "deletedAt == nil")
        ])

        guard let fetched = try? context.fetch(request) else {
            return (0, 0, 0)
        }
        let transactions = DuplicateRowFilter.deduplicatingCopies(fetched)

        var income: Decimal = 0
        var expense: Decimal = 0
        for tx in transactions {
            if tx.statisticsType == .income {
                income += tx.statisticsAmount
            } else {
                expense += tx.statisticsAmount
            }
        }

        return (income, expense, income - expense)
    }

    /// 获取账户月度收支统计（兼容旧调用，内部按全局账单周期计算）
    func getAccountMonthlySummary(accountId: UUID, month: Date) -> (income: Decimal, expense: Decimal, net: Decimal) {
        let range = FinancePeriodSettings.shared.currentCycleRange(reference: month)
        return getAccountSummary(accountId: accountId, from: range.start, to: range.end)
    }

    /// 获取账户的交易列表（只含已发生流水：未来分期期次不展示，与余额口径一致）
    func getAccountTransactions(accountId: UUID, from: Date? = nil, to: Date? = nil) -> [Transaction] {
        let request = Transaction.fetchRequest()
        var predicates = [
            NSPredicate(format: "account.id == %@", accountId as CVarArg),
            FinanceTransactionOccurrencePolicy.occurredPredicate(),
            NSPredicate(format: "deletedAt == nil")
        ]

        if let from = from {
            predicates.append(NSPredicate(format: "date >= %@", from as NSDate))
        }
        if let to = to {
            predicates.append(NSPredicate(format: "date < %@", to as NSDate))
        }

        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 获取账户最近一笔交易的日期
    func getAccountLastTransactionDate(_ account: Account) -> Date? {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "account == %@", account),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first?.date
    }

    /// 获取账户的交易数量（只数有效交易：软删行不算，否则删空账户后 30 天内都删不掉账户）
    func getTransactionCount(for account: Account) -> Int {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "account == %@", account),
            Transaction.notDeletedPredicate
        ])
        return (try? context.count(for: request)) ?? 0
    }

    /// 更新账户排序
    func updateAccountSortOrders(_ accounts: [Account]) {
        for (index, account) in accounts.enumerated() {
            account.sortOrder = Int16(index)
        }
        try? context.save()
    }

    // MARK: - 账户间转账

    /// 聚合后的账户间转账视图模型（由转出腿、转入腿与可选手续费支出组成）
    struct TransferRecord: Identifiable {
        let groupId: UUID
        let outTransaction: Transaction
        let inTransaction: Transaction
        let feeTransaction: Transaction?

        var id: UUID { groupId }
        var fromAccount: Account? { outTransaction.account }
        var toAccount: Account? { inTransaction.account }
        var amount: Decimal { outTransaction.amountAsDecimal }
        var fee: Decimal { feeTransaction?.amountAsDecimal ?? 0 }
        var date: Date { outTransaction.date }
        var createdAt: Date { outTransaction.createdAt }
        var note: String? { outTransaction.note }
    }

    enum TransferError: LocalizedError {
        case sameAccount
        case invalidAmount
        case invalidFee
        case notFound

        var errorDescription: String? {
            switch self {
            case .sameAccount: return String(localized: "转出与转入账户不能相同")
            case .invalidAmount: return String(localized: "转账金额必须大于 0")
            case .invalidFee: return String(localized: "手续费不能为负数")
            case .notFound: return String(localized: "未找到对应的转账记录")
            }
        }
    }

    /// 新建一笔账户间转账（原子写入转出腿 + 转入腿 + 可选手续费支出）
    /// - 转出/转入两条腿均标记 isReconciliationAdjustment=true 与同一 transferGroupId：
    ///   双向精准联动余额，同时天然排除出全 App 所有收支统计与预算。
    /// - 若 fee > 0，额外记录一笔普通支出流水（归属「财务费用」，计入支出统计并从转出账户扣除）。
    @discardableResult
    func createTransfer(
        from fromAccount: Account,
        to toAccount: Account,
        amount: Decimal,
        fee: Decimal = 0,
        date: Date = Date(),
        note: String? = nil
    ) throws -> TransferRecord {
        guard fromAccount.id != toAccount.id else { throw TransferError.sameAccount }
        guard amount > 0 else { throw TransferError.invalidAmount }
        guard fee >= 0 else { throw TransferError.invalidFee }

        let legs = try FinanceRepository.makeTransferTransactions(
            in: context, from: fromAccount, to: toAccount, amount: amount, fee: fee, date: date, note: note,
            feeCategory: fee > 0 ? try ensureTransferFeeCategory() : nil
        )

        try context.save()
        CreditCardDueReminderScheduler.shared.refresh()
        broadcastFinanceDataDidChange()
        return TransferRecord(groupId: legs.groupId, outTransaction: legs.out, inTransaction: legs.in, feeTransaction: legs.fee)
    }

    /// 转账三腿的唯一写法：手动记账与「HOLO 自家导出文件导回」共用，两处的腿永远同形。
    /// 不保存、不发通知——调用方决定何时落盘（导入在后台上下文按批保存）。
    /// feeCategory：手续费分类，fee > 0 时必须给（调用方按自己的上下文取/建）。
    nonisolated static func makeTransferTransactions(
        in context: NSManagedObjectContext,
        from fromAccount: Account,
        to toAccount: Account,
        amount: Decimal,
        fee: Decimal,
        date: Date,
        note: String?,
        groupId: UUID = UUID(),
        outId: UUID = UUID(),
        inId: UUID = UUID(),
        feeId: UUID = UUID(),
        feeCategory: Category?
    ) throws -> (groupId: UUID, out: Transaction, in: Transaction, fee: Transaction?) {
        let now = Date()
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = (trimmedNote?.isEmpty == false) ? trimmedNote : nil

        let outTx = Transaction(context: context)
        outTx.id = outId
        outTx.amount = NSDecimalNumber(decimal: amount)
        outTx.type = TransactionType.expense.rawValue
        outTx.account = fromAccount
        outTx.date = date
        outTx.note = normalizedNote
        outTx.isReconciliationAdjustment = true
        outTx.transferGroupId = groupId
        outTx.createdAt = now
        outTx.updatedAt = now

        let inTx = Transaction(context: context)
        inTx.id = inId
        inTx.amount = NSDecimalNumber(decimal: amount)
        inTx.type = TransactionType.income.rawValue
        inTx.account = toAccount
        inTx.date = date
        inTx.note = normalizedNote
        inTx.isReconciliationAdjustment = true
        inTx.transferGroupId = groupId
        inTx.createdAt = now
        inTx.updatedAt = now

        var feeTx: Transaction?
        if fee > 0 {
            guard let feeCategory else { throw FinanceError.invalidData }
            let tx = Transaction(context: context)
            tx.id = feeId
            tx.amount = NSDecimalNumber(decimal: fee)
            tx.type = TransactionType.expense.rawValue
            tx.category = feeCategory
            tx.account = fromAccount
            tx.date = date
            tx.note = String(localized: "转账手续费")
            tx.remark = normalizedNote
            tx.isReconciliationAdjustment = false
            tx.transferFeeOfGroupId = groupId
            tx.createdAt = now
            tx.updatedAt = now
            feeTx = tx
        }
        return (groupId, outTx, inTx, feeTx)
    }

    /// 更新一笔已有转账（原子同步更新转出腿、转入腿以及手续费的新增/修改/移除）
    @discardableResult
    func updateTransfer(
        groupId: UUID,
        from fromAccount: Account,
        to toAccount: Account,
        amount: Decimal,
        fee: Decimal,
        date: Date,
        note: String?
    ) throws -> TransferRecord {
        guard fromAccount.id != toAccount.id else { throw TransferError.sameAccount }
        guard amount > 0 else { throw TransferError.invalidAmount }
        guard fee >= 0 else { throw TransferError.invalidFee }
        guard let existing = fetchTransferRecord(groupId: groupId) else {
            throw TransferError.notFound
        }

        let now = Date()
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNote = (trimmedNote?.isEmpty == false) ? trimmedNote : nil

        let outTx = existing.outTransaction
        outTx.account = fromAccount
        outTx.amount = NSDecimalNumber(decimal: amount)
        outTx.date = date
        outTx.note = normalizedNote
        outTx.updatedAt = now

        let inTx = existing.inTransaction
        inTx.account = toAccount
        inTx.amount = NSDecimalNumber(decimal: amount)
        inTx.date = date
        inTx.note = normalizedNote
        inTx.updatedAt = now

        var feeTx = existing.feeTransaction
        if fee > 0 {
            if let existingFee = feeTx {
                existingFee.account = fromAccount
                existingFee.amount = NSDecimalNumber(decimal: fee)
                existingFee.date = date
                existingFee.remark = normalizedNote
                existingFee.updatedAt = now
            } else {
                let feeCategory = try ensureTransferFeeCategory()
                let tx = Transaction(context: context)
                tx.id = UUID()
                tx.amount = NSDecimalNumber(decimal: fee)
                tx.type = TransactionType.expense.rawValue
                tx.category = feeCategory
                tx.account = fromAccount
                tx.date = date
                tx.note = String(localized: "转账手续费")
                tx.remark = normalizedNote
                tx.isReconciliationAdjustment = false
                tx.transferFeeOfGroupId = groupId
                tx.createdAt = now
                tx.updatedAt = now
                feeTx = tx
            }
        } else if let existingFee = feeTx {
            // 手续费是一笔真实发生过的支出：移除 = 带批次软删进回收站，与 deleteTransaction 同口径。
            // 物理销毁不可恢复，行又可能正被某个列表持有，还会触发读已死对象的闪退。
            let batch = makeFinanceRecycleBatch(
                summary: FinanceRepository.transactionRecycleSummary(existingFee),
                now: now
            )
            existingFee.markDeleted(batchId: batch.id, at: now)
            feeTx = nil
        }

        try context.save()
        CreditCardDueReminderScheduler.shared.refresh()
        broadcastFinanceDataDidChange()
        return TransferRecord(groupId: groupId, outTransaction: outTx, inTransaction: inTx, feeTransaction: feeTx)
    }

    /// 删除整笔转账（转出腿 + 转入腿 + 关联手续费打包进同一回收站批次原子软删，恢复时也一起恢复）
    func deleteTransfer(groupId: UUID) throws {
        let legsRequest = Transaction.fetchRequest()
        legsRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "transferGroupId == %@ OR transferFeeOfGroupId == %@", groupId as CVarArg, groupId as CVarArg),
            Transaction.notDeletedPredicate
        ])
        let items = DuplicateRowFilter.deduplicatingCopies(try context.fetch(legsRequest))
        guard !items.isEmpty else { return }

        let now = Date()
        let summary: String
        if let record = buildTransferRecord(groupId: groupId, transactions: items) {
            let fromName = record.fromAccount?.name ?? String(localized: "账户")
            let toName = record.toAccount?.name ?? String(localized: "账户")
            summary = String(localized: "转账 ¥\(String(describing: record.amount)) · \(fromName) → \(toName)")
        } else {
            summary = String(localized: "账户间转账")
        }

        let batch = makeFinanceRecycleBatch(summary: summary, now: now)
        for tx in items {
            tx.markDeleted(batchId: batch.id, at: now)
        }
        try context.save()
        CreditCardDueReminderScheduler.shared.refresh()
        broadcastFinanceDataDidChange()
    }

    /// 按 transferGroupId 查询单笔转账聚合记录
    func fetchTransferRecord(groupId: UUID) -> TransferRecord? {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "transferGroupId == %@ OR transferFeeOfGroupId == %@", groupId as CVarArg, groupId as CVarArg),
            Transaction.notDeletedPredicate
        ])
        let items = DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
        return buildTransferRecord(groupId: groupId, transactions: items)
    }

    /// 批量按 transferGroupId 查询转账聚合记录（避免账本列表 N+1 查询）
    func fetchTransferRecordsByGroupId(_ groupIds: [UUID]) -> [UUID: TransferRecord] {
        let uniqueIds = Array(Set(groupIds))
        guard !uniqueIds.isEmpty else { return [:] }
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "transferGroupId IN %@ OR transferFeeOfGroupId IN %@", uniqueIds, uniqueIds),
            Transaction.notDeletedPredicate
        ])
        let items = DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
        var grouped: [UUID: [Transaction]] = [:]
        for tx in items {
            if let gid = tx.transferGroupId {
                grouped[gid, default: []].append(tx)
            } else if let gid = tx.transferFeeOfGroupId {
                grouped[gid, default: []].append(tx)
            }
        }
        var result: [UUID: TransferRecord] = [:]
        for (gid, txs) in grouped {
            if let record = buildTransferRecord(groupId: gid, transactions: txs) {
                result[gid] = record
            }
        }
        return result
    }

    /// 批量按原交易 ID 查询累计退款总额（两列字典投影，不物化托管对象，消除列表逐行 .task N+1 查库）
    func fetchRefundTotalsByOriginalID(_ originalIDs: [UUID]) -> [UUID: Decimal] {
        let uniqueIDs = Array(Set(originalIDs))
        guard !uniqueIDs.isEmpty else { return [:] }
        let request = NSFetchRequest<NSDictionary>(entityName: "Transaction")
        request.resultType = .dictionaryResultType
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "refundOfTransactionId IN %@", uniqueIDs),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.propertiesToFetch = ["refundOfTransactionId", "amount"]
        guard let rows = try? context.fetch(request) as? [[String: Any]] else { return [:] }
        var totals: [UUID: Decimal] = [:]
        for row in rows {
            guard let origID = row["refundOfTransactionId"] as? UUID,
                  let amount = (row["amount"] as? NSDecimalNumber)?.decimalValue,
                  amount > 0 else { continue }
            totals[origID, default: 0] += amount
        }
        return totals
    }

    private func buildTransferRecord(groupId: UUID, transactions: [Transaction]) -> TransferRecord? {
        guard let outTx = transactions.first(where: { $0.transferGroupId == groupId && $0.transactionType == .expense }),
              let inTx = transactions.first(where: { $0.transferGroupId == groupId && $0.transactionType == .income }) else {
            return nil
        }
        let feeTx = transactions.first(where: { $0.transferFeeOfGroupId == groupId })
        return TransferRecord(groupId: groupId, outTransaction: outTx, inTransaction: inTx, feeTransaction: feeTx)
    }

    /// 确保「财务费用」支出二级分类存在（供转账手续费归类，挂在「其他」支出父分类下）
    private func ensureTransferFeeCategory() throws -> Category {
        try FinanceRepository.transferFeeCategory(in: context, batchId: nil)
    }

    /// 「财务费用」分类的唯一写法：手动转账与导入还原共用。batchId 非空时新建的分类归属该导入批次（撤回时一并清理）
    nonisolated static func transferFeeCategory(in context: NSManagedObjectContext, batchId: UUID?) throws -> Category {
        let feeName = String(localized: "财务费用")
        let req = NSFetchRequest<Category>(entityName: "Category")
        req.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "name == %@", feeName),
            NSPredicate(format: "type == %@", TransactionType.expense.rawValue),
            NSPredicate(format: "deletedAt == nil")
        ])
        req.fetchLimit = 1
        if let existing = try context.fetch(req).first {
            return existing
        }

        let parentName = FinanceSeedVocabulary.other.value(for: .seedLanguage)
        let parentReq = NSFetchRequest<Category>(entityName: "Category")
        parentReq.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "name == %@", parentName),
            NSPredicate(format: "type == %@", TransactionType.expense.rawValue),
            NSPredicate(format: "parentId == nil"),
            NSPredicate(format: "deletedAt == nil")
        ])
        parentReq.fetchLimit = 1
        let parent = try context.fetch(parentReq).first

        let category = Category(context: context)
        category.id = FinanceSeedIdentity.transferFeeCategoryID()
        category.name = feeName
        category.icon = "banknote"
        category.color = parent?.color ?? "#6E6E6E"
        category.type = TransactionType.expense.rawValue
        category.isSystem = true
        category.sortOrder = 98
        category.parentId = parent?.id
        category.importBatchId = batchId
        return category
    }
    
}
