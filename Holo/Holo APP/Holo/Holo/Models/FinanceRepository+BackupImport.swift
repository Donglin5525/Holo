//
//  FinanceRepository+BackupImport.swift
//  Holo
//
//  Holo 备份（JSON）导入恢复：账户期初余额 / 分类样式 / 财务项目 / 退款·转账·分期关系 / 小票图片原样带回。
//  与 CSV 导入（FinanceRepository+Import）同一套纪律：按交易 id 幂等、带 importBatchId 可整批撤回、
//  「预览页显示的新建 / 复用数字」与「导入落库」走同一个判定（resolveBackupStructure）。
//

import CoreData
import Foundation
import os

private let backupImportLogger = Logger(subsystem: "com.holo.app", category: "FinanceBackupImport")

// MARK: - 结构判定

/// 备份里的账户 / 分类 / 项目在本机的去向（只含 id 与计数，可在任意上下文使用）
struct BackupStructureResolution {
    enum Verdict: Equatable {
        /// 本机没有：按备份原样新建（沿用备份里的 id，交易挂得回去）
        case create
        /// 本机有同名的预置 / 空对象：按备份更新属性（期初余额、样式、备注）
        case adopt(UUID)
        /// 本机已有：保持本机设置不变
        case reuse(UUID)
    }

    /// key = 备份里的 id 字符串
    var accounts: [String: Verdict] = [:]
    var categories: [String: Verdict] = [:]
    var projects: [String: Verdict] = [:]
    /// 备份 id → 本机 id（新建时就是备份 id 本身）
    var accountIDs: [String: UUID] = [:]
    var categoryIDs: [String: UUID] = [:]
    var projectIDs: [String: UUID] = [:]
    var accountsToCreate = 0
    var accountsToAdopt = 0
    var accountsToReuse = 0
    var categoriesToCreate = 0
    var categoriesToReuse = 0
    var projectsToCreate = 0
}

// MARK: - 判定（预览与落库共用）

extension FinanceRepository {

    /// 备份里的账户 / 分类 / 项目在本机是「新建」「按备份更新」还是「复用」——预览数字与导入落库都从这里出，只读不写。
    ///
    /// - 账户：先按 id（上次导入留下的同一个对象），再按名称。同名且本机还没有任何账目 → 按备份更新
    ///   （新设备预置的「现金」就是这样被备份里的期初余额、样式替换掉的，也不会出现两个「现金」）；
    ///   已有账目 → 复用，本机设置不动。
    /// - 分类：先按 id，再按「类型 | 上级名 | 名称」（预置分类每台设备 id 不同，只能按名字对上）。
    ///   预置分类（isSystem）的图标颜色按备份更新——旧设备上改过的样式要带得回来；用户自建的不动。
    /// - 项目：先按 id，再按名称。
    nonisolated static func resolveBackupStructure(
        _ backup: HoloBackup, in context: NSManagedObjectContext
    ) throws -> BackupStructureResolution {
        var resolution = BackupStructureResolution()

        let accountRequest = Account.fetchRequest()
        accountRequest.predicate = NSPredicate(format: "deletedAt == nil")
        let liveAccounts = try context.fetch(accountRequest)
        var accountsByID: [UUID: Account] = [:]
        var accountsByName: [String: Account] = [:]
        for account in liveAccounts {
            accountsByID[account.id] = account
            if accountsByName[account.name] == nil { accountsByName[account.name] = account }
        }
        for dto in backup.accounts {
            guard let sourceID = UUID(uuidString: dto.id) else { continue }
            if let same = accountsByID[sourceID] {
                resolution.accounts[dto.id] = .reuse(same.id)
                resolution.accountIDs[dto.id] = same.id
                resolution.accountsToReuse += 1
            } else if let same = accountsByName[dto.name] {
                resolution.accountIDs[dto.id] = same.id
                if hasLiveTransactions(same) {
                    resolution.accounts[dto.id] = .reuse(same.id)
                    resolution.accountsToReuse += 1
                } else {
                    resolution.accounts[dto.id] = .adopt(same.id)
                    resolution.accountsToAdopt += 1
                }
            } else {
                resolution.accounts[dto.id] = .create
                resolution.accountIDs[dto.id] = sourceID
                resolution.accountsToCreate += 1
            }
        }

        let categoryRequest = Category.fetchRequest()
        categoryRequest.predicate = NSPredicate(format: "deletedAt == nil")
        let liveCategories = try context.fetch(categoryRequest)
        var categoriesByID: [UUID: Category] = [:]
        for category in liveCategories { categoriesByID[category.id] = category }
        var categoriesByKey: [String: Category] = [:]
        for category in liveCategories {
            let parentName = category.parentId.flatMap { categoriesByID[$0]?.name }
            let key = categoryKey(type: category.type, parentName: parentName, name: category.name)
            if categoriesByKey[key] == nil { categoriesByKey[key] = category }
        }
        var namesByID: [UUID: String] = [:]
        for category in liveCategories { namesByID[category.id] = category.name }
        // 一级在前、二级在后（保持备份内原有顺序）：二级要等上级解析完才知道挂在谁下面
        for dto in topLevelFirst(backup.categories) {
            guard let sourceID = UUID(uuidString: dto.id) else { continue }
            if let same = categoriesByID[sourceID] {
                resolution.categories[dto.id] = .reuse(same.id)
                resolution.categoryIDs[dto.id] = same.id
                resolution.categoriesToReuse += 1
                continue
            }
            let parentID = dto.parentId.flatMap { resolution.categoryIDs[$0] }
            let key = categoryKey(type: dto.type, parentName: parentID.flatMap { namesByID[$0] }, name: dto.name)
            if let same = categoriesByKey[key] {
                resolution.categoryIDs[dto.id] = same.id
                resolution.categoriesToReuse += 1
                // 预置分类的图标颜色只是默认样式，旧设备上改过的按备份换回来；用户自建的不动
                resolution.categories[dto.id] = same.isSystem ? .adopt(same.id) : .reuse(same.id)
            } else {
                resolution.categories[dto.id] = .create
                resolution.categoryIDs[dto.id] = sourceID
                namesByID[sourceID] = dto.name
                resolution.categoriesToCreate += 1
            }
        }

        let projectRequest = FinanceProject.fetchRequest()
        projectRequest.predicate = NSPredicate(format: "deletedAt == nil")
        let liveProjects = try context.fetch(projectRequest)
        var projectsByID: [UUID: FinanceProject] = [:]
        var projectsByName: [String: FinanceProject] = [:]
        for project in liveProjects {
            projectsByID[project.id] = project
            if projectsByName[project.name] == nil { projectsByName[project.name] = project }
        }
        for dto in backup.financeProjects ?? [] {
            guard let sourceID = UUID(uuidString: dto.id) else { continue }
            if let same = projectsByID[sourceID] ?? projectsByName[dto.name] {
                resolution.projects[dto.id] = .reuse(same.id)
                resolution.projectIDs[dto.id] = same.id
            } else {
                resolution.projects[dto.id] = .create
                resolution.projectIDs[dto.id] = sourceID
                resolution.projectsToCreate += 1
            }
        }
        return resolution
    }

    /// 预览用：与导入落库同一个判定，只读不写
    func previewBackupStructure(_ backup: HoloBackup) async throws -> BackupStructureResolution {
        let bgContext = CoreDataStack.shared.newBackgroundContext()
        return try await bgContext.perform {
            try FinanceRepository.resolveBackupStructure(backup, in: bgContext)
        }
    }

    nonisolated private static func hasLiveTransactions(_ account: Account) -> Bool {
        (account.transactions ?? []).contains { $0.deletedAt == nil }
    }

    nonisolated private static func categoryKey(type: String, parentName: String?, name: String) -> String {
        "\(type)|\(parentName ?? "")|\(name)"
    }

    nonisolated private static func topLevelFirst(_ categories: [CategoryDTO]) -> [CategoryDTO] {
        categories.filter { $0.parentId == nil } + categories.filter { $0.parentId != nil }
    }

    nonisolated private static func applyCreditCardFields(_ dto: AccountDTO, to account: Account) {
        account.billingDay = dto.billingDay.map { NSNumber(value: $0) }
        account.dueDay = dto.dueDay.map { NSNumber(value: $0) }
        account.creditLimit = dto.creditLimit.map { NSDecimalNumber(decimal: BackupAmount.roundedToCents($0)) }
        account.dueReminderEnabled = dto.dueReminderEnabled ?? false
        account.dueReminderLeadDays = Int16(clamping: dto.dueReminderLeadDays ?? 0)
    }
}

// MARK: - 导入落库

extension FinanceRepository {

    /// 导入 Holo 备份（JSON）。交易按 id 幂等（同一份备份重导不翻倍）、整批可撤回；
    /// 账户 / 分类 / 项目先按 resolveBackupStructure 的结论落位，再写交易，最后挂小票。
    func importBackup(
        _ backup: HoloBackup,
        receiptImagesDirectory: URL? = nil,
        onProgress: @escaping (Int, Int) -> Void
    ) async throws -> BatchImportResult {
        let bgContext = CoreDataStack.shared.newBackgroundContext()
        let batchId = UUID()
        let guessAccountType = self.guessAccountType
        let (outcome, receiptPairs) = try await bgContext.perform {
            try FinanceRepository.applyBackup(
                backup, batchId: batchId, in: bgContext, guessAccountType: guessAccountType
            ) { current, total in
                DispatchQueue.main.async { onProgress(current, total) }
            }
        }
        var result = outcome
        result.isBackupImport = true
        if let receiptImagesDirectory, !receiptPairs.isEmpty {
            result.receiptsRestoredCount = await FinanceRepository.restoreReceipts(
                receiptPairs, from: receiptImagesDirectory, in: bgContext
            )
        }
        return result
    }

    /// 备份落库的主体：在调用方给定的后台上下文里同步执行。
    /// 返回导入结果与「哪笔交易要挂哪些小票」（小票的解码压缩是异步的，由调用方在上下文之外分块做）
    nonisolated static func applyBackup(
        _ backup: HoloBackup,
        batchId: UUID,
        in context: NSManagedObjectContext,
        guessAccountType: (String) -> AccountType,
        onProgress: (Int, Int) -> Void
    ) throws -> (BatchImportResult, [(transactionID: UUID, fileNames: [String])]) {
        let resolution = try resolveBackupStructure(backup, in: context)
        var newAccountsCount = 0
        var newCategoriesCount = 0
        // 本机 id → 对象。分批保存后上下文会 reset，缓存随之清空、再按 id 重新取
        var accountObjects: [UUID: Account] = [:]
        var categoryObjects: [UUID: Category] = [:]

        func accountObject(_ id: UUID) throws -> Account? {
            if let cached = accountObjects[id] { return cached }
            let request = Account.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "id == %@", id as CVarArg),
                NSPredicate(format: "deletedAt == nil")
            ])
            request.fetchLimit = 1
            guard let account = try context.fetch(request).first else { return nil }
            accountObjects[id] = account
            return account
        }

        func categoryObject(_ id: UUID) throws -> Category? {
            if let cached = categoryObjects[id] { return cached }
            let request = Category.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "id == %@", id as CVarArg),
                NSPredicate(format: "deletedAt == nil")
            ])
            request.fetchLimit = 1
            guard let category = try context.fetch(request).first else { return nil }
            categoryObjects[id] = category
            return category
        }

        // MARK: 1. 财务项目（交易挂靠在后面，先建好）

        for dto in backup.financeProjects ?? [] {
            guard case .create = resolution.projects[dto.id], let id = UUID(uuidString: dto.id) else { continue }
            let project = FinanceProject(context: context)
            project.id = id
            project.name = dto.name
            project.icon = dto.icon
            project.color = dto.color
            project.note = dto.note
            project.startDate = dto.startDate
            project.endDate = dto.endDate
            project.budgetAmount = dto.budgetAmount.map { NSDecimalNumber(decimal: BackupAmount.roundedToCents($0)) }
            project.status = dto.status ?? FinanceProjectStatus.active.rawValue
            project.createdAt = dto.createdAt ?? Date()
            project.updatedAt = dto.updatedAt ?? project.createdAt
        }

        // MARK: 2. 账户

        for dto in backup.accounts {
            guard let verdict = resolution.accounts[dto.id] else { continue }
            switch verdict {
            case .create:
                guard let id = UUID(uuidString: dto.id) else { continue }
                let account = Account.create(
                    in: context, name: dto.name, type: dto.type, isDefault: false,
                    initialBalance: NSDecimalNumber(decimal: BackupAmount.roundedToCents(dto.initialBalance ?? 0)),
                    icon: dto.icon ?? "", color: dto.color ?? "#64748B",
                    sortOrder: Int16(clamping: dto.sortOrder ?? 0), notes: dto.notes
                )
                account.id = id
                account.isArchived = dto.isArchived ?? false
                account.createdAt = dto.createdAt ?? account.createdAt
                account.updatedAt = dto.updatedAt ?? account.updatedAt
                applyCreditCardFields(dto, to: account)
                account.importBatchId = batchId
                accountObjects[id] = account
                newAccountsCount += 1
            case .adopt(let id):
                // 同名、本机还没有任何账目（新设备预置的账户）：整份按备份更新。
                // 「是否默认账户」不动——那只决定记一笔默认选哪个账户，是本机设置
                guard let account = try accountObject(id) else { continue }
                account.type = dto.type
                account.initialBalance = NSDecimalNumber(decimal: BackupAmount.roundedToCents(dto.initialBalance ?? 0))
                if let icon = dto.icon { account.customIcon = icon }
                if let color = dto.color { account.color = color }
                if let order = dto.sortOrder { account.sortOrder = Int16(clamping: order) }
                if let archived = dto.isArchived { account.isArchived = archived }
                account.notes = dto.notes
                applyCreditCardFields(dto, to: account)
                account.updatedAt = Date()
            case .reuse(let id):
                _ = try accountObject(id)
            }
        }

        // MARK: 3. 分类（一级在前、二级在后，与判定同序）

        var defaultTakenTypes = Set<String>()
        let defaultRequest = Category.fetchRequest()
        defaultRequest.predicate = NSPredicate(format: "isDefault == true AND deletedAt == nil")
        for category in try context.fetch(defaultRequest) { defaultTakenTypes.insert(category.type) }

        for dto in topLevelFirst(backup.categories) {
            guard let verdict = resolution.categories[dto.id] else { continue }
            switch verdict {
            case .create:
                guard let id = UUID(uuidString: dto.id) else { continue }
                let parentID = dto.parentId.flatMap { resolution.categoryIDs[$0] }
                // 每种交易类型只能有一个默认分类：本机已有就不抢
                let isDefault = dto.isDefault && !defaultTakenTypes.contains(dto.type)
                let category = Category.create(
                    in: context, name: dto.name, icon: dto.icon, color: dto.color, type: dto.type,
                    isDefault: isDefault, sortOrder: Int16(clamping: dto.sortOrder), parentId: parentID,
                    isSystem: dto.isSystem ?? false
                )
                category.id = id
                category.importBatchId = batchId
                if isDefault { defaultTakenTypes.insert(dto.type) }
                categoryObjects[id] = category
                newCategoriesCount += 1
            case .adopt(let id):
                guard let category = try categoryObject(id) else { continue }
                category.icon = dto.icon
                category.color = dto.color
            case .reuse(let id):
                _ = try categoryObject(id)
            }
        }

        // MARK: 4. 交易

        var successCount = 0
        var skippedDuplicateCount = 0
        var refundLinkedCount = 0
        var refundUnmatchedCount = 0
        var failedItems: [(index: Int, error: String)] = []
        var receiptPairs: [(transactionID: UUID, fileNames: [String])] = []
        var batchCount = 0
        let batchSize = 500
        let total = backup.transactions.count

        // 身份幂等：一次把「库里已存在」的 id 全查出来（分块 IN），之后逐笔只查集合
        var knownIDs = try liveTransactionIDs(backup.transactions.compactMap { UUID(uuidString: $0.id) }, in: context)

        func saveBatchIfFull() throws {
            guard batchCount >= batchSize else { return }
            try context.save()
            context.reset()
            batchCount = 0
            accountObjects.removeAll()
            categoryObjects.removeAll()
        }

        /// 备份的账户清单里对不上时（清单缺失或 id 已变）：按名称找，再没有就按名称新建——不因账户缺失丢掉一笔账
        func account(for dto: TransactionDTO) throws -> Account {
            if let targetID = dto.accountId.flatMap({ resolution.accountIDs[$0] }),
               let account = try accountObject(targetID) {
                return account
            }
            let name = dto.accountName.isEmpty ? "现金" : dto.accountName
            let request = Account.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "name == %@", name),
                NSPredicate(format: "deletedAt == nil")
            ])
            request.fetchLimit = 1
            if let existing = try context.fetch(request).first {
                accountObjects[existing.id] = existing
                return existing
            }
            let type = guessAccountType(name)
            let created = Account.create(
                in: context, name: name, type: type.rawValue, isDefault: false,
                icon: type.icon, color: type.defaultColor
            )
            created.importBatchId = batchId
            accountObjects[created.id] = created
            newAccountsCount += 1
            return created
        }

        /// 转账腿没有分类（id 与名称都为空）→ nil；其余先按 id，再按「类型 + 名称」，最后按名称新建到「其他」下（与 CSV 导入同口径）。
        /// 旧版（1.1）备份只带分类名、不带 id，全靠后两步——此前一上来就按「没有 id = 没有分类」返回，旧版备份的账全部变成无分类
        func category(for dto: TransactionDTO, type: TransactionType) throws -> Category? {
            let sourceID = dto.categoryId.flatMap { $0.isEmpty ? nil : $0 }
            guard sourceID != nil || !dto.categoryName.isEmpty else { return nil }
            if let sourceID, let targetID = resolution.categoryIDs[sourceID],
               let category = try categoryObject(targetID) {
                return category
            }
            let name = dto.categoryName.isEmpty ? (type == .income ? "其他收入" : "其他") : dto.categoryName
            let typeRaw = type.rawValue
            let request = Category.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "name == %@", name),
                NSPredicate(format: "type == %@", typeRaw),
                NSPredicate(format: "deletedAt == nil")
            ])
            request.fetchLimit = 1
            if let existing = try context.fetch(request).first {
                categoryObjects[existing.id] = existing
                return existing
            }
            let parentName = type == .income ? "其他收入" : "其他"
            let parentRequest = Category.fetchRequest()
            parentRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "name == %@", parentName),
                NSPredicate(format: "type == %@", typeRaw),
                NSPredicate(format: "parentId == nil"),
                NSPredicate(format: "deletedAt == nil")
            ])
            parentRequest.fetchLimit = 1
            let parent: Category
            if let existing = try context.fetch(parentRequest).first {
                parent = existing
            } else {
                let created = Category.create(
                    in: context, name: parentName, icon: "cat_other_exp", color: "#64748B",
                    type: typeRaw, isDefault: false, sortOrder: 0, parentId: nil
                )
                created.importBatchId = batchId
                newCategoriesCount += 1
                parent = created
            }
            let created = Category.create(
                in: context, name: name, icon: "cat_other_exp", color: parent.color,
                type: typeRaw, isDefault: false, sortOrder: 0, parentId: parent.id
            )
            created.importBatchId = batchId
            categoryObjects[created.id] = created
            newCategoriesCount += 1
            return created
        }

        /// 按备份写一笔交易。original 非空 = 这是退款：分类与项目挂靠跟随原消费（与 addRefundTransaction 同形）
        @discardableResult
        func write(_ dto: TransactionDTO, id: UUID, type: TransactionType, original: Transaction? = nil) throws -> Transaction {
            let transaction = Transaction(context: context)
            transaction.id = id
            transaction.amount = NSDecimalNumber(decimal: BackupAmount.roundedToCents(dto.amount))
            transaction.type = type.rawValue
            transaction.category = try category(for: dto, type: type) ?? original?.category
            transaction.account = try account(for: dto)
            transaction.date = dto.date
            transaction.note = dto.note
            transaction.remark = dto.remark
            transaction.tags = dto.tags
            transaction.createdAt = dto.createdAt
            transaction.updatedAt = dto.updatedAt
            transaction.installmentGroupId = dto.installmentGroupId.flatMap(UUID.init(uuidString:))
            transaction.installmentIndex = Int16(clamping: dto.installmentIndex ?? 0)
            transaction.installmentTotal = Int16(clamping: dto.installmentTotal ?? 0)
            transaction.financeProjectId = original?.financeProjectId
                ?? dto.financeProjectId.flatMap { resolution.projectIDs[$0] }
            transaction.transferGroupId = dto.transferGroupId.flatMap(UUID.init(uuidString:))
            transaction.transferFeeOfGroupId = dto.transferFeeOfGroupId.flatMap(UUID.init(uuidString:))
            transaction.isReconciliationAdjustment = dto.isReconciliationAdjustment ?? false
            transaction.importBatchId = batchId
            // 「导入时快照」= 备份里的最后编辑时间：撤回导入靠它判断「导入后有没有被编辑过」
            transaction.importOriginalUpdatedAt = dto.updatedAt
            transaction.importSource = dto.importSource
            transaction.importSourceRef = dto.importSourceRef
            transaction.importBalance = dto.importBalance.map { NSDecimalNumber(decimal: BackupAmount.roundedToCents($0)) }
            transaction.importFingerprint = DataImportService.makeFingerprint(from: transaction)
            return transaction
        }

        var lastProgressTime = Date()
        func reportProgress(_ processed: Int) {
            let now = Date()
            guard processed <= 20 || processed % 50 == 0 || now.timeIntervalSince(lastProgressTime) > 0.2 else { return }
            lastProgressTime = now
            onProgress(processed, total)
        }

        // 退款留到普通交易都写完再关联：原消费在备份里可能排在退款之后
        var pendingRefunds: [(index: Int, dto: TransactionDTO)] = []
        for (index, dto) in backup.transactions.enumerated() {
            guard let id = UUID(uuidString: dto.id), let type = TransactionType(rawValue: dto.type) else {
                failedItems.append((index: index + 1, error: FinanceError.invalidData.localizedDescription))
                continue
            }
            if dto.refundOfTransactionId != nil {
                pendingRefunds.append((index, dto))
                continue
            }
            guard !knownIDs.contains(id) else {
                skippedDuplicateCount += 1
                continue
            }
            try write(dto, id: id, type: type)
            knownIDs.insert(id)
            successCount += 1
            batchCount += 1
            if let receipts = dto.receipts, !receipts.isEmpty {
                receiptPairs.append((id, receipts))
            }
            try saveBatchIfFull()
            reportProgress(index + 1)
        }

        for pending in pendingRefunds {
            let dto = pending.dto
            guard let refundId = UUID(uuidString: dto.id),
                  let originalId = dto.refundOfTransactionId.flatMap(UUID.init(uuidString:)) else {
                failedItems.append((index: pending.index + 1, error: FinanceError.invalidData.localizedDescription))
                continue
            }
            if knownIDs.contains(refundId) {
                skippedDuplicateCount += 1
                continue
            }
            // 与 CSV 导入同一道护栏：只有普通支出能被退（分期、转账腿不行）；配不上的如实计数，绝不退化成收入
            guard let original = liveTransaction(id: originalId, in: context),
                  original.transactionType == .expense,
                  original.installmentGroupId == nil, !original.isTransfer else {
                refundUnmatchedCount += 1
                continue
            }
            let refunded = refundedTotal(of: original, in: context)
            guard dto.amount <= original.amountAsDecimal - refunded else {
                failedItems.append((index: pending.index + 1, error: FinanceError.refundExceedsOriginal.localizedDescription))
                continue
            }
            let refund = try write(dto, id: refundId, type: .income, original: original)
            refund.refundOfTransactionId = originalId
            knownIDs.insert(refundId)
            successCount += 1
            refundLinkedCount += 1
            batchCount += 1
            if let receipts = dto.receipts, !receipts.isEmpty {
                receiptPairs.append((refundId, receipts))
            }
            try saveBatchIfFull()
        }

        try context.save()

        var result = BatchImportResult(
            successCount: successCount,
            failedItems: failedItems,
            newCategoriesCount: newCategoriesCount,
            newAccountsCount: newAccountsCount,
            skippedDuplicateCount: skippedDuplicateCount,
            batchId: batchId
        )
        result.refundLinkedCount = refundLinkedCount
        result.refundUnmatchedCount = refundUnmatchedCount
        onProgress(total, total)
        return (result, receiptPairs)
    }

    /// 一批 id 里哪些在库里仍有效（分块 IN 查询；SQLite 单条语句绑定的变量个数有上限）——备份导入的身份幂等判据
    nonisolated static func liveTransactionIDs(_ ids: [UUID], in context: NSManagedObjectContext) throws -> Set<UUID> {
        var result = Set<UUID>()
        let unique = Array(Set(ids))
        var start = 0
        while start < unique.count {
            let chunk = Array(unique[start..<min(start + 400, unique.count)])
            let request = Transaction.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "id IN %@", chunk),
                Transaction.notDeletedPredicate
            ])
            result.formUnion(try context.fetch(request).map(\.id))
            start += 400
        }
        return result
    }

    /// 把压缩包里带回来的小票挂到刚导入的交易上（CSV 与备份两条导入路径共用）。
    /// 图片分块处理：读文件与落库在上下文队列上做、解码压缩在上下文之外做，内存峰值 = 一小块图片。
    /// 只写附件、不动交易的 updatedAt——这笔账在用户眼里仍是「刚导入、没编辑过」，撤回导入照常可用
    nonisolated static func restoreReceipts(
        _ pairs: [(transactionID: UUID, fileNames: [String])],
        from directory: URL,
        in context: NSManagedObjectContext,
        pairsPerChunk: Int = 40
    ) async -> Int {
        var restored = 0
        var cursor = 0
        while cursor < pairs.count {
            let end = min(cursor + pairsPerChunk, pairs.count)
            let slice = Array(pairs[cursor..<end])
            cursor = end

            let files: [(transactionID: UUID, data: Data)] = await context.perform {
                var files: [(transactionID: UUID, data: Data)] = []
                for pair in slice {
                    for fileName in pair.fileNames.prefix(Transaction.maxReceiptCount) {
                        // 只取文件名本身拼路径：不让备份里带目录的「文件名」读到包外
                        let fileURL = directory.appendingPathComponent((fileName as NSString).lastPathComponent)
                        if let data = try? Data(contentsOf: fileURL) {
                            files.append((pair.transactionID, data))
                        }
                    }
                }
                return files
            }

            var processed: [(transactionID: UUID, image: AttachmentFileManager.ProcessedImageData)] = []
            for (transactionID, data) in files {
                if let image = await AttachmentFileManager.processRawImageData(data, attachmentId: UUID()) {
                    processed.append((transactionID, image))
                }
            }
            guard !processed.isEmpty else { continue }

            let saved = await context.perform {
                var count = 0
                for (transactionID, image) in processed {
                    guard let transaction = liveTransaction(id: transactionID, in: context),
                          transaction.receiptAttachments.count < Transaction.maxReceiptCount else { continue }
                    let attachment = TransactionAttachment(context: context)
                    attachment.id = UUID()
                    attachment.fileName = image.fileName
                    attachment.thumbnailFileName = image.thumbnailFileName
                    attachment.sortOrder = (transaction.receiptAttachments.map(\.sortOrder).max() ?? -1) + 1
                    // 恢复的小票按「相册来源」记：receiptBooking 是「截图记账待确认」的标记，不能混
                    attachment.sourceType = TransactionAttachment.AttachmentSource.photoLibrary.rawValue
                    attachment.createdAt = Date()
                    attachment.imageData = image.imageData
                    attachment.thumbnailData = image.thumbnailData
                    attachment.transaction = transaction
                    count += 1
                }
                do {
                    try context.save()
                } catch {
                    backupImportLogger.error("小票保存失败: \(error.localizedDescription)")
                }
                return count
            }
            restored += saved
        }
        return restored
    }
}
