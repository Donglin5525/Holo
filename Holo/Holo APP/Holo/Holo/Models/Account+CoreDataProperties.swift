//
//  Account+CoreDataProperties.swift
//  Holo
//
//  账户扩展 - 静态方法和预设数据
//

import Foundation
import CoreData

extension Account {

    /// 创建 fetch request
    @nonobjc nonisolated public class func fetchRequest() -> NSFetchRequest<Account> {
        return NSFetchRequest<Account>(entityName: "Account")
    }

    // MARK: - Factory Methods

    /// 创建新的账户
    static func create(
        in context: NSManagedObjectContext,
        id: UUID = UUID(),
        name: String,
        type: String,
        isDefault: Bool = false,
        initialBalance: NSDecimalNumber = NSDecimalNumber(value: 0),
        icon: String = "",
        color: String = "#64748B",
        sortOrder: Int16 = 0,
        notes: String? = nil
    ) -> Account {
        let account = Account(context: context)
        account.id = id
        account.name = name
        account.type = type
        account.isDefault = isDefault
        account.initialBalance = initialBalance
        account.customIcon = icon
        account.color = color
        account.sortOrder = sortOrder
        account.isArchived = false
        account.notes = notes
        account.createdAt = Date()
        account.updatedAt = Date()

        return account
    }

    // MARK: - Default Accounts

    /// 预设账户列表（新用户种子数据，词条形态：名字三语按固化种子语言落库）
    nonisolated static let localizedDefaultAccounts: [(term: SeedTerm, type: AccountType, icon: String, color: String)] = [
        (FinanceSeedVocabulary.cash, .cash, "dollarsign", "#22C55E"),
        (FinanceSeedVocabulary.weChatPay, .digital, "wallet.pass", "#07C160"),
        (FinanceSeedVocabulary.alipay, .digital, "wallet.pass", "#1677FF"),
        (FinanceSeedVocabulary.savingsCard, .bank, "building.columns", "#6366F1"),
        (FinanceSeedVocabulary.creditCard, .creditCard, "creditcard.fill", "#F59E0B")
    ]

    /// 按固化种子语言解析后的预设账户（种子与 SeedRevivalRepair 保留名单同一数据源）
    nonisolated static var defaultAccounts: [(name: String, type: AccountType, icon: String, color: String)] {
        let language = SeedLanguage.seedLanguage
        return localizedDefaultAccounts.map { ($0.term.value(for: language), $0.type, $0.icon, $0.color) }
    }

    /// 初始化默认账户数据
    /// 在首次启动时调用，确保用户有可用的账户
    static func seedDefaultAccounts(in context: NSManagedObjectContext) {
        // 检查是否已存在账户
        let fetchRequest = Account.fetchRequest()
        fetchRequest.fetchLimit = 1
        let accountCount = (try? context.count(for: fetchRequest)) ?? 0

        // 先固化种子语言再取预设名单：已有账户 = 老用户，其数据是简体种的 → 固化简体
        _ = SeedLanguage.resolveSeedLanguage(hasExistingSeedData: accountCount > 0)

        if accountCount > 0 {
            return // 已有账户，跳过初始化
        }

        // 真正种了数据才记录种子时刻（SeedRevivalRepair 的老用户铁证判定基准）
        SeedRevivalRepair.recordSeedMoment()

        // 创建默认账户（第一个设为默认账户，使用确定性固定 ID 防多端重复）
        let language = SeedLanguage.seedLanguage
        for (index, accountData) in localizedDefaultAccounts.enumerated() {
            let fixedID = FinanceSeedIdentity.defaultAccountID(
                typeRaw: accountData.type.rawValue,
                canonicalHansName: accountData.term.hans
            )
            _ = create(
                in: context,
                id: fixedID,
                name: accountData.term.value(for: language),
                type: accountData.type.rawValue,
                isDefault: index == 0,
                icon: accountData.icon,
                color: accountData.color,
                sortOrder: Int16(index)
            )
        }

        // 保存上下文
        try? context.save()
    }

    /// 获取默认账户
    static func getDefaultAccount(in context: NSManagedObjectContext) -> Account? {
        let fetchRequest = Account.fetchRequest()
        fetchRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "isDefault == true"),
            NSPredicate(format: "deletedAt == nil")
        ])
        fetchRequest.fetchLimit = 1

        return try? context.fetch(fetchRequest).first
    }

    // MARK: - 存量数据迁移

    /// 确保系统中始终有且仅有一个默认账户
    /// 若无默认账户，自动将第一个未归档账户设为默认
    static func ensureDefaultAccount(in context: NSManagedObjectContext) {
        // 检查是否已有默认账户
        if getDefaultAccount(in: context) != nil {
            return
        }

        // 查找第一个未归档账户（排除已在回收站的账户）
        let fetchRequest = Account.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "isArchived == false AND deletedAt == nil")
        fetchRequest.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]
        fetchRequest.fetchLimit = 1

        if let firstAccount = try? context.fetch(fetchRequest).first {
            // 取消所有默认标记（安全措施）
            let allRequest = Account.fetchRequest()
            allRequest.predicate = NSPredicate(format: "isDefault == true")
            if let existingDefaults = try? context.fetch(allRequest) {
                for account in existingDefaults {
                    account.isDefault = false
                }
            }
            firstAccount.isDefault = true
            try? context.save()
        }
    }

    /// 旧用户升级后补齐账户数据
    /// 1. 补齐 sortOrder
    /// 2. 修复默认账户唯一性（多个默认只保留排序最靠前的）
    static func backfillAccounts(in context: NSManagedObjectContext) {
        let fetchRequest = Account.fetchRequest()
        fetchRequest.sortDescriptors = [
            NSSortDescriptor(key: "isDefault", ascending: false),
            NSSortDescriptor(key: "sortOrder", ascending: true)
        ]

        guard let accounts = try? context.fetch(fetchRequest), !accounts.isEmpty else {
            return
        }

        var hasSeenDefault = false
        for (index, account) in accounts.enumerated() {
            // 补齐 sortOrder
            if account.sortOrder == 0 && index > 0 {
                account.sortOrder = Int16(index)
            }

            // 修复默认账户唯一性
            if account.isDefault {
                if hasSeenDefault {
                    account.isDefault = false
                } else {
                    hasSeenDefault = true
                }
            }
        }

        // 确保 sortOrder 连续
        let sorted = accounts.sorted { $0.sortOrder < $1.sortOrder }
        for (index, account) in sorted.enumerated() {
            account.sortOrder = Int16(index)
        }

        try? context.save()

        // 兜底：确保有默认账户
        ensureDefaultAccount(in: context)
    }

    // MARK: - 云同步重复修复

    /**
     修复「首启动种子 + CloudKit 恢复旧数据」并存造成的重复默认账户

     卸载重装（或新设备首启）时，种子先写入本地，iCloud 随后把原来的账户同步回来，
     同名同类型的默认账户出现两份。
     修复规则：按（类型 + 名称）分组，保留 createdAt 最早的一行，其余行里**原封未动的种子行**
     （isUntouchedSeedRow）把交易改挂到保留行后删除；预算/支出项目的 accountId 属性引用一并改挂。
     用户自建的账户、被用户改过的种子账户一律不动——它们是用户自己的数据，同名也是用户的本意
     （两个同名自建账户 / 归档一个再建同名，都不该被悄悄合并）。
     默认账户唯一性由 backfillAccounts 兜底。回收站里已软删的行不动。数据干净时零写入。
     */
    static func repairDuplicateAccounts(in context: NSManagedObjectContext) {
        let request = Account.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        guard let all = try? context.fetch(request), !all.isEmpty else { return }

        struct GroupKey: Hashable {
            let type: String
            let name: String
        }

        var grouped: [GroupKey: [Account]] = [:]
        for account in all {
            let key = GroupKey(type: account.type, name: account.name)
            grouped[key, default: []].append(account)
        }

        var didChange = false
        for group in grouped.values where group.count > 1 {
            let sorted = group.sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            let canonical = sorted[0]
            for duplicate in sorted.dropFirst() where isUntouchedSeedRow(duplicate) {
                (duplicate.transactions ?? []).forEach { $0.account = canonical }

                let budgetRequest = Budget.fetchRequest()
                budgetRequest.predicate = NSPredicate(format: "accountId == %@", duplicate.id as CVarArg)
                (try? context.fetch(budgetRequest))?.forEach { $0.accountId = canonical.id }

                let projectRequest = NSFetchRequest<SpendingProject>(entityName: "SpendingProject")
                projectRequest.predicate = NSPredicate(format: "accountId == %@", duplicate.id as CVarArg)
                (try? context.fetch(projectRequest))?.forEach { $0.accountId = canonical.id }

                context.delete(duplicate)
                didChange = true
            }
        }

        if didChange {
            try? context.save()
        }
    }

    /// 是否为「原封未动的种子行」：与 seedDefaultAccounts 种下时完全一致、用户没在上面留过任何东西。
    ///
    /// 账户实体没有「是否种子」字段，只能靠种子落库时写入的四元组（名称 / 类型 / 图标 / 颜色）认出来：
    /// 用户自建账户的图标恒为空串（添加账户页与 AI 记账都不传图标），导入自动建的账户用的是调色板默认色，
    /// 都不会与种子四元组撞车。四元组之外，期初余额、备注、账单日、还款日、额度、对账锚点、归档状态
    /// 只要有一项不是种子落库时的空值，就说明用户把它当自己的账户在用，不再当成可清理的种子行。
    private static func isUntouchedSeedRow(_ account: Account) -> Bool {
        let matchesSeedTemplate = localizedDefaultAccounts.contains { template in
            template.type.rawValue == account.type
                && template.icon == account.customIcon
                && template.color == account.color
                && template.term.allValues.contains(account.name)
        }
        return matchesSeedTemplate
            && account.initialBalance.decimalValue == 0
            && account.notes == nil
            && account.billingDay == nil
            && account.dueDay == nil
            && account.creditLimit == nil
            && account.lastReconciledAt == nil
            && !account.isArchived
    }
}
