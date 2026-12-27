//
//  FinanceRepository+Import.swift
//  Holo
//
//  批量导入
//

import Foundation
import CoreData
import os.log

private let financeImportLogger = Logger(subsystem: "com.holo.app", category: "FinanceImport")

extension FinanceRepository {

    // MARK: - 批量导入

    /// 这些交易 id 里有多少已在库里（有效行）。
    /// 预览页「导入 N 条」用它扣掉已存在的，与导入的身份幂等（transactionExists）同口径，预览数字 = 实际新增。
    func existingTransactionCount(ids: [UUID]) -> Int {
        guard !ids.isEmpty else { return 0 }
        var count = 0
        for start in stride(from: 0, to: ids.count, by: 500) {
            let request = Transaction.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "id IN %@", Array(ids[start..<min(start + 500, ids.count)])),
                NSPredicate(format: "deletedAt == nil")
            ])
            count += (try? context.count(for: request)) ?? 0
        }
        return count
    }
    
    /**
     批量导入交易记录
     
     处理流程：
     1. 预先缓存所有已有分类和账户（减少查询次数）
     2. 逐条匹配/创建分类和账户
     3. 每 100 条保存一次（控制内存峰值）
     4. 返回导入结果（含成功/失败/新建统计）
     
     - Parameters:
       - items: 待导入的交易条目
       - onProgress: 进度回调 (当前条数, 总条数)
     - Returns: 批量导入结果
     */
    func batchImportTransactions(
        _ items: [ImportTransactionItem],
        onProgress: @escaping (Int, Int) -> Void
    ) async -> BatchImportResult {
        var successCount = 0
        var failedItems: [(index: Int, error: String)] = []
        var newCategoriesCount = 0
        var newAccountsCount = 0
        var saveSucceeded = true
        
        // 缓存已有的分类（key = "type:parentName:childName"）
        var categoryCache: [String: Category] = [:]
        // 缓存一级分类（key = "type:name"）
        var parentCategoryCache: [String: Category] = [:]
        // 缓存已有的账户（key = name）
        var accountCache: [String: Account] = [:]
        
        // 预加载所有分类（排除回收站中的分类——软删分类不参与复用，导入会新建）
        let preloadCategoryRequest = Category.fetchRequest()
        preloadCategoryRequest.predicate = NSPredicate(format: "deletedAt == nil")
        if let allCategories = try? context.fetch(preloadCategoryRequest) {
            for cat in FinanceCategoryIntegrity.selectableCategories(in: allCategories) {
                if cat.isTopLevel {
                    parentCategoryCache["\(cat.type):\(cat.name)"] = cat
                } else if let pid = cat.parentId {
                    // 查找父级名称用于组合 key
                    if let parent = allCategories.first(where: { $0.id == pid && $0.parentId == nil && $0.deletedAt == nil && $0.type == cat.type }) {
                        categoryCache["\(cat.type):\(parent.name):\(cat.name)"] = cat
                    }
                }
            }
        }

        // 预加载所有账户（排除回收站中的账户）
        let preloadAccountRequest = Account.fetchRequest()
        preloadAccountRequest.predicate = NSPredicate(format: "deletedAt == nil")
        if let allAccounts = try? context.fetch(preloadAccountRequest) {
            for acc in allAccounts {
                accountCache[acc.name] = acc
            }
        }
        
        let batchSize = 100
        
        for (index, item) in items.enumerated() {
            do {
                // --- 匹配或创建分类 ---
                let typeStr = item.type.rawValue
                let cacheKey = "\(typeStr):\(item.primaryCategory):\(item.subCategory)"
                
                let category: Category
                if let cached = categoryCache[cacheKey] {
                    category = cached
                } else {
                    // 查找或创建一级分类
                    let parentKey = "\(typeStr):\(item.primaryCategory)"
                    let parentCategory: Category
                    if let cachedParent = parentCategoryCache[parentKey] {
                        parentCategory = cachedParent
                    } else {
                        // 新建一级分类
                        parentCategory = Category.create(
                            in: context,
                            name: item.primaryCategory,
                            icon: "cat_other_exp",
                            color: "#64748B",
                            type: typeStr,
                            isDefault: false,
                            sortOrder: Int16(parentCategoryCache.count),
                            parentId: nil
                        )
                        parentCategoryCache[parentKey] = parentCategory
                        newCategoriesCount += 1
                    }
                    
                    let childCategory = Category.create(
                        in: context,
                        name: item.subCategory,
                        icon: "cat_other_exp",
                        color: parentCategory.color,
                        type: typeStr,
                        isDefault: false,
                        sortOrder: 0,
                        parentId: parentCategory.id
                    )
                    categoryCache[cacheKey] = childCategory
                    newCategoriesCount += 1
                    category = childCategory
                }
                
                // --- 匹配或创建账户 ---
                let accountName = item.accountName.isEmpty ? "现金" : item.accountName
                let account: Account
                if let cached = accountCache[accountName] {
                    account = cached
                } else {
                    // 新建账户，根据名称推测类型，设置对应图标和颜色
                    let accType = guessAccountType(name: accountName)
                    let newAccount = Account.create(
                        in: context,
                        name: accountName,
                        type: accType.rawValue,
                        isDefault: false,
                        icon: accType.icon,
                        color: accType.defaultColor,
                        sortOrder: Int16(accountCache.count)
                    )
                    accountCache[accountName] = newAccount
                    newAccountsCount += 1
                    account = newAccount
                }
                
                // --- 创建交易记录 ---
                let transaction = Transaction(context: context)
                transaction.id = UUID()
                transaction.amount = NSDecimalNumber(decimal: item.amount)
                transaction.type = item.type.rawValue
                transaction.category = category
                transaction.account = account
                transaction.date = item.date
                transaction.note = item.note
                transaction.tags = Self.mergeAutoMatchedImportTags(existing: item.tags, note: item.note)
                transaction.importBalance = item.importBalance.map { NSDecimalNumber(decimal: $0) }
                transaction.createdAt = Date()
                transaction.updatedAt = Date()

                successCount += 1
                
                // 分批保存
                if (index + 1) % batchSize == 0 {
                    try context.save()
                    context.refreshAllObjects()
                    // 重新加载缓存（refreshAllObjects 会清除引用）
                    reloadCaches(
                        categoryCache: &categoryCache,
                        parentCategoryCache: &parentCategoryCache,
                        accountCache: &accountCache
                    )
                }
                
            } catch {
                failedItems.append((index: index + 2, error: error.localizedDescription))
            }
            
            onProgress(index + 1, items.count)
        }
        
        // 保存剩余数据
        do {
            try context.save()
        } catch {
            financeImportLogger.error("批量导入最终保存失败: \(error.localizedDescription)")
            saveSucceeded = false
        }

        return BatchImportResult(
            successCount: successCount,
            failedItems: failedItems,
            newCategoriesCount: newCategoriesCount,
            newAccountsCount: newAccountsCount,
            saveSucceeded: saveSucceeded
        )
    }

    /**
     批量导入交易记录（使用预匹配结果）

     与 batchImportTransactions 的区别：
     - 使用预先匹配好的分类结果，不再重复匹配
     - 对于无匹配的分类，智能选择图标和颜色

     - Parameters:
       - items: 待导入的交易条目
       - matchResults: 预匹配结果（与 items 顺序一致）
       - onProgress: 进度回调 (当前条数, 总条数)
     - Returns: 批量导入结果
    */
    func batchImportTransactionsWithMatchResults(
        _ items: [ImportTransactionItem],
        matchResults: [CategoryMatchResult],
        onProgress: @escaping (Int, Int) -> Void
    ) async -> BatchImportResult {
        var successCount = 0
        var failedItems: [(index: Int, error: String)] = []
        var newCategoriesCount = 0
        var newAccountsCount = 0
        var saveSucceeded = true

        // 缓存已有的分类（key = "type:parentName:childName"）
        var categoryCache: [String: Category] = [:]
        // 缓存一级分类（key = "type:name"）
        var parentCategoryCache: [String: Category] = [:]
        // 缓存已有的账户（key = name）
        var accountCache: [String: Account] = [:]

        // 预加载所有分类（排除回收站中的分类）
        let streamCategoryRequest = Category.fetchRequest()
        streamCategoryRequest.predicate = NSPredicate(format: "deletedAt == nil")
        if let allCategories = try? context.fetch(streamCategoryRequest) {
            for cat in FinanceCategoryIntegrity.selectableCategories(in: allCategories) {
                if cat.isTopLevel {
                    parentCategoryCache["\(cat.type):\(cat.name)"] = cat
                } else if let pid = cat.parentId {
                    if let parent = allCategories.first(where: { $0.id == pid && $0.parentId == nil && $0.deletedAt == nil && $0.type == cat.type }) {
                        categoryCache["\(cat.type):\(parent.name):\(cat.name)"] = cat
                    }
                }
            }
        }

        // 预加载所有账户（排除回收站中的账户）
        let streamAccountRequest = Account.fetchRequest()
        streamAccountRequest.predicate = NSPredicate(format: "deletedAt == nil")
        if let allAccounts = try? context.fetch(streamAccountRequest) {
            for acc in allAccounts {
                accountCache[acc.name] = acc
            }
        }

        let batchSize = 100

        for (index, item) in items.enumerated() {
            do {
                let typeStr = item.type.rawValue

                // --- 使用匹配结果获取分类 ---
                let matchResult = matchResults[safe: index]
                let category: Category

                if let matched = matchResult?.matchedCategory, matched.isSubCategory {
                    // 使用匹配到的分类
                    category = matched
                } else {
                    // 无匹配，需要创建新分类
                    let cacheKey = "\(typeStr):\(item.primaryCategory):\(item.subCategory)"

                    if let cached = categoryCache[cacheKey] {
                        category = cached
                    } else {
                        // 查找或创建一级分类
                        let parentKey = "\(typeStr):\(item.primaryCategory)"
                        let parentCategory: Category
                        if let cachedParent = parentCategoryCache[parentKey] {
                            parentCategory = cachedParent
                        } else {
                            // 导入文件中的科目即用户真实科目，新分类统一使用待编辑默认图标
                            parentCategory = Category.create(
                                in: context,
                                name: item.primaryCategory,
                                icon: "cat_other_exp",
                                color: "#64748B",
                                type: typeStr,
                                isDefault: false,
                                sortOrder: Int16(parentCategoryCache.count),
                                parentId: nil
                            )
                            parentCategoryCache[parentKey] = parentCategory
                            newCategoriesCount += 1
                        }

                        let childCategory = Category.create(
                            in: context,
                            name: item.subCategory,
                            icon: "cat_other_exp",
                            color: parentCategory.color,
                            type: typeStr,
                            isDefault: false,
                            sortOrder: 0,
                            parentId: parentCategory.id
                        )
                        categoryCache[cacheKey] = childCategory
                        newCategoriesCount += 1
                        category = childCategory
                    }
                }

                // --- 匹配或创建账户 ---
                let accountName = item.accountName.isEmpty ? "现金" : item.accountName
                let account: Account
                if let cached = accountCache[accountName] {
                    account = cached
                } else {
                    let accType = guessAccountType(name: accountName)
                    let newAccount = Account.create(
                        in: context,
                        name: accountName,
                        type: accType.rawValue,
                        isDefault: false,
                        icon: accType.icon,
                        color: accType.defaultColor
                    )
                    accountCache[accountName] = newAccount
                    newAccountsCount += 1
                    account = newAccount
                }

                // --- 创建交易记录 ---
                let transaction = Transaction(context: context)
                transaction.id = UUID()
                transaction.amount = NSDecimalNumber(decimal: item.amount)
                transaction.type = item.type.rawValue
                transaction.category = category
                transaction.account = account
                transaction.date = item.date
                transaction.note = item.note
                transaction.tags = Self.mergeAutoMatchedImportTags(existing: item.tags, note: item.note)
                transaction.importBalance = item.importBalance.map { NSDecimalNumber(decimal: $0) }
                transaction.createdAt = Date()
                transaction.updatedAt = Date()

                successCount += 1

                // 分批保存
                if (index + 1) % batchSize == 0 {
                    try context.save()
                    context.refreshAllObjects()
                    reloadCaches(
                        categoryCache: &categoryCache,
                        parentCategoryCache: &parentCategoryCache,
                        accountCache: &accountCache
                    )
                }

            } catch {
                failedItems.append((index: index + 2, error: error.localizedDescription))
            }

            onProgress(index + 1, items.count)
        }

        // 保存剩余数据
        do {
            try context.save()
        } catch {
            financeImportLogger.error("批量导入最终保存失败: \(error.localizedDescription)")
            saveSucceeded = false
        }

        return BatchImportResult(
            successCount: successCount,
            failedItems: failedItems,
            newCategoriesCount: newCategoriesCount,
            newAccountsCount: newAccountsCount,
            saveSucceeded: saveSucceeded
        )
    }

    // MARK: - 流式导入（阶段二，支持几万条）

    /**
     流式导入 CSV：再次流式遍历文件，边解析边写库

     与 batchImportTransactionsWithMatchResults 的区别：
     - 用独立后台 context，不占用主线程 viewContext，不卡 UI
     - 用 StreamingCSVReader 流式读文件，不全量进内存
     - 分批 save（500 条/批），不 refreshAllObjects（那是 viewContext 用的）
     - 导入时写入 importBatchId / importFingerprint / importOriginalUpdatedAt
     - 去重：批次内指纹集合 + 按 batch 查库，O(1) 而非逐条查
     - 进度回调节流（每 50 条或 200ms 更新一次）

     内存峰值 = 一个批次（500 条）的大小，与文件总条数无关。

     - Parameters:
       - url: CSV 文件 URL
       - fieldMapping: 字段映射（来自扫描阶段，可能被用户编辑过）
       - duplicatePolicy: 重复处理策略（默认跳过重复）
       - onProgress: 进度回调 (当前条数, 总条数)，已节流
     - Returns: 批量导入结果（含 batchId 供撤回用）
     */
    func streamImportTransactions(
        url: URL,
        fieldMapping: FieldMapping,
        detectedTemplate: ImportTemplate,
        headers: [String],
        expectedTotalRows: Int,
        duplicatePolicy: ImportDuplicatePolicy,
        billInfo: BillScanInfo? = nil,
        categoryOverrides: [String: (primary: String, sub: String)] = [:],
        accountOverrides: [String: String] = [:],
        defaultAccountName: String? = nil,
        skipRowIndices: Set<Int> = [],
        installmentAssignments: [Int: InstallmentImportRecognizer.Assignment] = [:],
        receiptImagesDirectory: URL? = nil,
        onProgress: @escaping (Int, Int) -> Void
    ) async -> BatchImportResult {
        let batchId = UUID()
        let batchSize = 500
        // 账单来源落库标记（银行带银行名，如 "bank:招商银行"）
        let importSourceToken: String? = billInfo.map { info in
            info.source == .bank && info.bankName != nil ? "bank:\(info.bankName!)" : info.source.importSourceToken
        }

        // 在后台 context 执行所有 Core Data 操作
        let bgContext = CoreDataStack.shared.newBackgroundContext()

        let (outcome, receiptPairs) = await bgContext.perform { () -> (BatchImportResult, [(UUID, [String])]) in

            var successCount = 0
            var failedItems: [(index: Int, error: String)] = []
            var newCategoriesCount = 0
            var newAccountsCount = 0
            var skippedDuplicateCount = 0
            var saveSucceeded = true

            // 分类缓存（key = "type:parentName:childName"）
            var categoryCache: [String: Category] = [:]
            var parentCategoryCache: [String: Category] = [:]
            var accountCache: [String: Account] = [:]

            // 预加载已有分类和账户
            self.preloadCaches(
                in: bgContext,
                categoryCache: &categoryCache,
                parentCategoryCache: &parentCategoryCache,
                accountCache: &accountCache
            )

            // 去重：本批次内已写入的指纹集合（防止 CSV 内部重复行）
            var batchFingerprints = Set<String>()
            // 去重：本批次内已写入的账单交易单号（微信/支付宝同源防重）
            var batchSourceRefs = Set<String>()
            // 本批次累计计数，用于判断是否该 save
            var batchCount = 0
            // 总行数（用于进度），先扫描一次拿总数
            // 注：这里不再预先数行数（会多一次遍历），改用扫描摘要传入的 totalRows
            // 但为保证进度准确，用一个估算或扫描时记录。这里用事后修正。

            // 进度节流状态
            var lastProgressTime = Date()
            // 直接用扫描阶段传入的总行数，避免导入时再多遍历一次文件
            let totalRows = expectedTotalRows

            var dataRowIndex = 0  // 数据行索引（0-based，不含表头）
            var processedCount = 0

            // 退款关联（2026-12-02）：支付宝退款是独立行，先留底，导入末尾与同批原消费按「对方+商品」配对
            struct ImportedExpenseRef { let id: UUID; let amount: Decimal; let date: Date; var refunded: Decimal }
            var alipayOriginals: [String: [ImportedExpenseRef]] = [:]
            var alipayRefundRows: [BillRefundCandidate] = []
            var refundLinkedCount = 0
            // HOLO 自家导出的退款行：原消费可能排在本行之后，先留底，读完整个文件再回填关联
            var pendingIdentityRefunds: [(item: ImportTransactionItem, row: Int)] = []
            // 本批次已写入的交易 id（身份路径的批内幂等；save 后库里有，随 reset 清空）
            var batchTransactionIds = Set<UUID>()
            // 「包含小票图片」的 HOLO 导出包：刚写入的交易 id → 它的小票文件名，账目全部落库后再分块挂图
            var receiptPairs: [(UUID, [String])] = []

            /// 导入指纹：去重检查与落库两处必须同源——分期行带期次后缀，少了一处同一文件重导就永远对不上
            func fingerprint(_ item: ImportTransactionItem, at row: Int) -> String {
                DataImportService.makeFingerprint(
                    date: item.date, amount: item.amount, type: item.type,
                    primaryCategory: item.primaryCategory, subCategory: item.subCategory, accountName: item.accountName,
                    installment: installmentAssignments[row].map { (index: $0.index, total: $0.total) }
                )
            }

            /// 匹配/创建分类（精确复用缓存，否则新建）
            func resolveCategory(_ item: ImportTransactionItem) -> Category {
                let typeStr = item.type.rawValue
                let cacheKey = "\(typeStr):\(item.primaryCategory):\(item.subCategory)"
                if let cached = categoryCache[cacheKey] { return cached }
                let parentKey = "\(typeStr):\(item.primaryCategory)"
                let parentCategory: Category
                if let cachedParent = parentCategoryCache[parentKey] {
                    parentCategory = cachedParent
                } else {
                    let created = Category.create(
                        in: bgContext, name: item.primaryCategory, icon: "cat_other_exp", color: "#64748B",
                        type: typeStr, isDefault: false, sortOrder: Int16(parentCategoryCache.count), parentId: nil
                    )
                    created.importBatchId = batchId
                    parentCategoryCache[parentKey] = created
                    newCategoriesCount += 1
                    parentCategory = created
                }
                let child = Category.create(
                    in: bgContext, name: item.subCategory, icon: "cat_other_exp", color: parentCategory.color,
                    type: typeStr, isDefault: false, sortOrder: 0, parentId: parentCategory.id
                )
                child.importBatchId = batchId
                categoryCache[cacheKey] = child
                newCategoriesCount += 1
                return child
            }

            /// 匹配/创建账户
            func resolveAccount(_ rawName: String) -> Account {
                let accountName = rawName.isEmpty ? "现金" : rawName
                if let cached = accountCache[accountName] { return cached }
                let accType = self.guessAccountType(name: accountName)
                let created = Account.create(
                    in: bgContext, name: accountName, type: accType.rawValue, isDefault: false,
                    icon: accType.icon, color: accType.defaultColor
                )
                created.importBatchId = batchId
                accountCache[accountName] = created
                newAccountsCount += 1
                return created
            }

            /// HOLO 自家导出的转账行（一笔转账 = 一行）：还原转出腿、转入腿与手续费归属，三腿同一转账组
            func writeIdentityTransfer(_ item: ImportTransactionItem, outId: UUID, toName: String, row: Int) {
                let from = resolveAccount(item.accountName)
                let to = resolveAccount(toName)
                guard from.id != to.id else {
                    failedItems.append((index: row + 1, error: TransferError.sameAccount.localizedDescription))
                    return
                }
                do {
                    let fee = item.transferFee ?? 0
                    let legs = try FinanceRepository.makeTransferTransactions(
                        in: bgContext, from: from, to: to, amount: item.amount, fee: fee,
                        date: item.date, note: item.note, outId: outId,
                        feeCategory: fee > 0 ? try FinanceRepository.transferFeeCategory(in: bgContext, batchId: batchId) : nil
                    )
                    // 三条腿都要归属本批次：撤回导入时才会一起撤掉（与指纹路径建的普通行同口径）。
                    // 「导入时快照」必须取腿自己的 updatedAt：另取一个 Date() 会差几微秒，撤回时就被当成「用户编辑过」
                    for leg in [legs.out, legs.in] + [legs.fee].compactMap({ $0 }) {
                        leg.importBatchId = batchId
                        leg.importOriginalUpdatedAt = leg.updatedAt
                        leg.importSource = importSourceToken
                    }
                    successCount += 1
                    batchCount += 1
                    batchTransactionIds.insert(outId)
                    if !item.receiptFileNames.isEmpty {
                        receiptPairs.append((outId, item.receiptFileNames))
                    }
                } catch {
                    failedItems.append((index: row + 1, error: error.localizedDescription))
                }
            }

            /// HOLO 自家导出的行（带「交易ID」）：id 即身份——已存在就跳过，不再按指纹猜。
            /// 这样同一文件重导永不翻倍，同日同额的两笔真消费也不会被吃掉。
            /// 身份判据不受「全部导入」策略影响：同一个 id 就是同一笔账，不存在「用户确认不是重复」。
            func writeIdentityRow(_ item: ImportTransactionItem, row: Int) {
                guard let id = item.transactionId else { return }
                if item.refundOfTransactionId != nil {
                    pendingIdentityRefunds.append((item, row))
                    return
                }
                if batchTransactionIds.contains(id) || FinanceRepository.transactionExists(id: id, in: bgContext) {
                    skippedDuplicateCount += 1
                    return
                }
                if let toName = item.transferToAccountName {
                    writeIdentityTransfer(item, outId: id, toName: toName, row: row)
                    return
                }
                let category = resolveCategory(item)
                let account = resolveAccount(item.accountName)
                let transaction = Transaction(context: bgContext)
                let now = Date()
                transaction.id = id
                transaction.amount = NSDecimalNumber(decimal: item.amount)
                transaction.type = item.type.rawValue
                transaction.category = category
                transaction.account = account
                transaction.date = item.date
                transaction.note = item.note
                transaction.remark = item.remark
                transaction.tags = Self.mergeAutoMatchedImportTags(existing: item.tags, note: item.note)
                transaction.createdAt = now
                transaction.updatedAt = now
                transaction.importBatchId = batchId
                transaction.importFingerprint = fingerprint(item, at: row)
                // 分期组沿用原组 id（同一笔分期拆成多月文件导回仍是同一组）
                if let source = item.installmentGroupId {
                    transaction.installmentGroupId = source
                    transaction.installmentIndex = Int16(installmentAssignments[row]?.index ?? 0)
                    transaction.installmentTotal = Int16(installmentAssignments[row]?.total ?? 0)
                } else if let installment = installmentAssignments[row] {
                    transaction.installmentGroupId = installment.groupId
                    transaction.installmentIndex = Int16(installment.index)
                    transaction.installmentTotal = Int16(installment.total)
                }
                transaction.importOriginalUpdatedAt = now
                transaction.importSource = importSourceToken
                transaction.importSourceRef = item.sourceRef
                transaction.importBalance = item.importBalance.map { NSDecimalNumber(decimal: $0) }
                if !item.receiptFileNames.isEmpty {
                    receiptPairs.append((id, item.receiptFileNames))
                }
                successCount += 1
                batchCount += 1
                batchTransactionIds.insert(id)
            }

            /// 分批保存（一批写满后落盘并重置上下文）
            func saveBatchIfFull() {
                guard batchCount >= batchSize else { return }
                do {
                    try bgContext.save()
                    bgContext.reset()
                    batchFingerprints.removeAll()
                    batchSourceRefs.removeAll()
                    batchTransactionIds.removeAll()
                    batchCount = 0
                    // reset 后缓存失效，重新加载（只加载已有数据，不含本批新建的）
                    // 重建缓存：保留本批次新建的分类/账户（已 reset，需重新 fetch）
                    self.preloadCaches(
                        in: bgContext,
                        categoryCache: &categoryCache,
                        parentCategoryCache: &parentCategoryCache,
                        accountCache: &accountCache
                    )
                } catch {
                    financeImportLogger.error("流式导入分批保存失败: \(error.localizedDescription)")
                    failedItems.append((index: dataRowIndex + 1, error: "保存失败：\(error.localizedDescription)"))
                    saveSucceeded = false
                    bgContext.rollback()
                }
            }

            /// 进度节流：前 20 条每条都反馈（让用户立即看到在动），之后每 50 条或 200ms 更新一次
            /// 前几条因 Core Data 首次初始化较慢，若不及时反馈用户会误判为卡死
            func reportProgress() {
                let progressNow = Date()
                if processedCount <= 20 || processedCount % 50 == 0 || progressNow.timeIntervalSince(lastProgressTime) > 0.2 {
                    lastProgressTime = progressNow
                    let current = processedCount
                    let total = totalRows
                    DispatchQueue.main.async {
                        onProgress(current, total)
                    }
                }
            }

            // 解析并写入单条记录的闭包
            func processAndWrite(row: [String]) {
                dataRowIndex += 1
                processedCount += 1

                // 列数对齐
                var aligned = row
                while aligned.count < headers.count { aligned.append("") }
                if aligned.count > headers.count { aligned = Array(aligned.prefix(headers.count)) }

                // 解析这一行（账单覆盖需要改写科目/账户，用 var）
                var item: ImportTransactionItem
                do {
                    item = try DataImportService.shared.parseRowForStream(
                        aligned,
                        mapping: fieldMapping,
                        template: detectedTemplate,
                        billSource: billInfo?.source
                    )
                } catch {
                    failedItems.append((index: dataRowIndex + 1, error: error.localizedDescription))
                    return
                }

                // HOLO 自家导出（带交易ID）：身份路径，不走指纹
                if item.transactionId != nil {
                    writeIdentityRow(item, row: dataRowIndex)
                    saveBatchIfFull()
                    reportProgress()
                    return
                }

                // 同源防重（第一层，账单专属）：微信/支付宝交易单号全局唯一，
                // 同一份账单重复导入时单号全量命中，比指纹更稳（不受用户改分类影响）
                if case .skipDuplicates = duplicatePolicy, let ref = item.sourceRef, !ref.isEmpty {
                    if batchSourceRefs.contains(ref) {
                        skippedDuplicateCount += 1
                        return
                    }
                    let refRequest = Transaction.fetchRequest()
                    refRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "importSourceRef == %@", ref),
                        NSPredicate(format: "deletedAt == nil")
                    ])
                    refRequest.fetchLimit = 1
                    if (try? bgContext.count(for: refRequest)) ?? 0 > 0 {
                        skippedDuplicateCount += 1
                        return
                    }
                    batchSourceRefs.insert(ref)
                }

                // 账单专属覆盖：AI 科目匹配 / 账户映射（按对方名与支付方式查找，查不到走原值）。
                // 在指纹计算前覆盖——指纹必须基于最终落库值，同文件重导才能命中。
                // 科目覆盖只作用于支出行：AI 匹配用的是支出目录，收入行（转账/红包收入）保持默认分类
                if billInfo != nil {
                    let nameIndex = fieldMapping.counterpartyIndex ?? fieldMapping.merchantIndex
                    let lookupName = nameIndex
                        .flatMap { row[safe: $0]?.trimmingCharacters(in: .whitespaces) }
                        .flatMap { $0.isEmpty ? nil : $0 }
                    if item.type == .expense, let name = lookupName, let override = categoryOverrides[name] {
                        item.primaryCategory = override.primary
                        item.subCategory = override.sub
                    }
                    if let name = lookupName, let account = accountOverrides[name] {
                        item.accountName = account
                    } else if let channelIdx = fieldMapping.accountIndex,
                              let channel = row[safe: channelIdx]?.trimmingCharacters(in: .whitespaces),
                              !channel.isEmpty,
                              let account = accountOverrides[channel] {
                        item.accountName = account
                    } else if let defaultAccount = defaultAccountName {
                        item.accountName = defaultAccount
                    }
                }

                // 去重检测（默认跳过重复；外部账单 / 不带交易ID 的 HOLO 文件走这条路径）
                // 两层检测：
                // 1. 本批次内已写入的指纹（防止 CSV 内部重复行）——内存 O(1)
                // 2. 库里历史交易是否有同指纹（防止同一文件重复导入）——查 importFingerprint 索引
                // 指纹与下面落库写的是同一个值（含分期期次后缀），两处必须同源
                let rowFingerprint = fingerprint(item, at: dataRowIndex)
                if case .skipDuplicates = duplicatePolicy {
                    if batchFingerprints.contains(rowFingerprint) {
                        skippedDuplicateCount += 1
                        return
                    }
                    // 查库里是否已有同指纹交易（importFingerprint 已建索引，查询很快）
                    let dupRequest = Transaction.fetchRequest()
                    dupRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "importFingerprint == %@", rowFingerprint),
                        NSPredicate(format: "deletedAt == nil")
                    ])
                    dupRequest.fetchLimit = 1
                    let exists = (try? bgContext.count(for: dupRequest)) ?? 0
                    if exists > 0 {
                        skippedDuplicateCount += 1
                        return
                    }
                    batchFingerprints.insert(rowFingerprint)
                }

                let category = resolveCategory(item)
                let account = resolveAccount(item.accountName)

                // 创建交易记录
                let transaction = Transaction(context: bgContext)
                let now = Date()
                transaction.id = UUID()
                transaction.amount = NSDecimalNumber(decimal: item.amount)
                transaction.type = item.type.rawValue
                transaction.category = category
                transaction.account = account
                transaction.date = item.date
                transaction.note = item.note
                transaction.remark = item.remark
                transaction.tags = Self.mergeAutoMatchedImportTags(existing: item.tags, note: item.note)
                transaction.createdAt = now
                transaction.updatedAt = now
                // 导入追踪字段
                transaction.importBatchId = batchId
                // 分期归组：命中行打上组标识；指纹带期次后缀（同文件多期同金额不互撞）
                // dataRowIndex 与扫描侧 rowIndex 同口径（过滤后 1-based，进入本函数即自增）
                let installment = installmentAssignments[dataRowIndex]
                transaction.importFingerprint = rowFingerprint
                if let installment {
                    transaction.installmentGroupId = installment.groupId
                    transaction.installmentIndex = Int16(installment.index)
                    transaction.installmentTotal = Int16(installment.total)
                }
                transaction.importOriginalUpdatedAt = now
                // 账单来源与原始单号（同源防重 + 追溯 + 对账）
                transaction.importSource = importSourceToken
                transaction.importSourceRef = item.sourceRef
                // 账单原始余额列（导入后余额核对与连续性校验用）
                transaction.importBalance = item.importBalance.map { NSDecimalNumber(decimal: $0) }

                // 微信部分退款：账单状态已写明退了多少，直接补一笔关联退款（折回原消费日期）
                if let refunded = item.refundedAmount, item.type == .expense, installment == nil {
                    Self.makeImportedRefund(original: transaction, amount: refunded, date: item.date, batchId: batchId, in: bgContext)
                    refundLinkedCount += 1
                }
                // 支付宝：登记原消费，供末尾与独立退款行配对
                if billInfo?.source == .alipay, item.type == .expense, installment == nil {
                    let counterparty = fieldMapping.counterpartyIndex.flatMap { row[safe: $0] } ?? ""
                    let product = fieldMapping.merchantIndex.flatMap { row[safe: $0] } ?? ""
                    let key = BillRefundParser.pairingKey(counterparty: counterparty, product: product)
                    alipayOriginals[key, default: []].append(
                        ImportedExpenseRef(id: transaction.id, amount: item.amount, date: item.date, refunded: 0)
                    )
                }

                successCount += 1
                batchCount += 1

                // 分批保存
                saveBatchIfFull()

                // 进度节流：前 20 条每条都反馈（让用户立即看到在动），之后每 50 条或 200ms 更新一次
                // 前几条因 Core Data 首次初始化较慢，若不及时反馈用户会误判为卡死
                reportProgress()
            }

            // 流式读取文件并逐行处理
            // 行过滤逻辑必须与扫描阶段完全一致（跳过封面说明行 + 账单状态过滤 + 空行），
            // 否则预览条数与导入条数会对不上
            do {
                var absoluteLine = -1
                var filteredLineIndex = 0  // 过滤后数据行号（1-based，与扫描口径一致）
                try StreamingCSVReader.enumerateLines(in: url) { line in
                    absoluteLine += 1
                    if absoluteLine <= (billInfo?.headerLineIndex ?? 0) {
                        // 跳过封面说明行与表头行（扫描阶段已处理）
                        return
                    }
                    let fields = DataImportService.shared.parseCSVLineForStream(line)
                    if fields.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { return }
                    var aligned = fields
                    while aligned.count < headers.count { aligned.append("") }
                    if aligned.count > headers.count { aligned = Array(aligned.prefix(headers.count)) }
                    if billInfo != nil, let reason = BillTemplateDetector.skipReason(forRow: aligned, mapping: fieldMapping) {
                        // 支付宝「退款成功」行：行数口径不变（照旧跳过），但留底待配对原消费
                        if billInfo?.source == .alipay, reason.contains("退款成功") {
                            let date = (try? DataImportService.shared.parseRowForStream(
                                aligned, mapping: fieldMapping, template: detectedTemplate, billSource: billInfo?.source
                            ))?.date
                            if let candidate = BillRefundParser.candidate(row: aligned, mapping: fieldMapping, date: date) {
                                alipayRefundRows.append(candidate)
                            }
                        }
                        return
                    }
                    filteredLineIndex += 1
                    // 软检测判定为疑似重复的行：默认跳过（用户可在预览改判后重算）
                    if skipRowIndices.contains(filteredLineIndex) {
                        skippedDuplicateCount += 1
                        return
                    }
                    processAndWrite(row: aligned)
                }
            } catch {
                financeImportLogger.error("流式读取文件失败: \(error.localizedDescription)")
                failedItems.append((index: 0, error: "文件读取失败：\(error.localizedDescription)"))
            }

            // 最终保存剩余数据
            do {
                try bgContext.save()
            } catch {
                financeImportLogger.error("流式导入最终保存失败: \(error.localizedDescription)")
                saveSucceeded = false
            }

            // 支付宝退款行配对：原消费已落库，按 id 取回后补关联退款；配不上的如实计数
            var refundUnmatchedCount = 0
            if saveSucceeded, !alipayRefundRows.isEmpty {
                for refund in alipayRefundRows {
                    let key = BillRefundParser.pairingKey(counterparty: refund.counterparty, product: refund.product)
                    let candidates = (alipayOriginals[key] ?? []).enumerated().filter { _, original in
                        original.amount - original.refunded >= refund.amount
                            && (refund.date.map { original.date <= $0 } ?? true)
                    }
                    guard let pick = candidates.max(by: { $0.element.date < $1.element.date }) else {
                        refundUnmatchedCount += 1
                        continue
                    }
                    let request = Transaction.fetchRequest()
                    request.predicate = NSPredicate(format: "id == %@", pick.element.id as CVarArg)
                    request.fetchLimit = 1
                    guard let original = (try? bgContext.fetch(request))?.first else {
                        refundUnmatchedCount += 1
                        continue
                    }
                    Self.makeImportedRefund(
                        original: original, amount: refund.amount,
                        date: refund.date ?? original.date, batchId: batchId, in: bgContext
                    )
                    alipayOriginals[key]?[pick.offset].refunded += refund.amount
                    refundLinkedCount += 1
                }
                do { try bgContext.save() } catch {
                    financeImportLogger.error("退款关联保存失败: \(error.localizedDescription)")
                    saveSucceeded = false
                }
            }

            // HOLO 自家导出的退款行：原消费此刻已在库里（本文件刚建的，或之前导入过的），按原交易 id 回填关联。
            // 配不上的（比如只导出了某个日期区间、原消费不在文件里）按支付宝同口径跳过并如实计数，绝不退化成收入。
            if saveSucceeded, !pendingIdentityRefunds.isEmpty {
                for pending in pendingIdentityRefunds {
                    let item = pending.item
                    guard let refundId = item.transactionId, let originalId = item.refundOfTransactionId else { continue }
                    if FinanceRepository.transactionExists(id: refundId, in: bgContext) {
                        skippedDuplicateCount += 1
                        continue
                    }
                    guard let original = FinanceRepository.liveTransaction(id: originalId, in: bgContext),
                          // 与 addRefundTransaction 同样的护栏：只有普通支出能被退（分期、转账腿不行）
                          original.transactionType == .expense, original.installmentGroupId == nil, !original.isTransfer else {
                        refundUnmatchedCount += 1
                        continue
                    }
                    let refunded = FinanceRepository.refundedTotal(of: original, in: bgContext)
                    guard item.amount <= original.amountAsDecimal - refunded else {
                        failedItems.append((index: pending.row + 1, error: FinanceError.refundExceedsOriginal.localizedDescription))
                        continue
                    }
                    let refund = Transaction(context: bgContext)
                    let now = Date()
                    refund.id = refundId
                    refund.amount = NSDecimalNumber(decimal: item.amount)
                    refund.type = TransactionType.income.rawValue
                    // 退款恒按支出侧冲减原消费的分类（与 addRefundTransaction 同形）；到账账户取退款行自己的
                    refund.category = original.category
                    refund.account = resolveAccount(item.accountName)
                    refund.date = item.date
                    refund.note = item.note
                    refund.remark = item.remark
                    refund.tags = Self.mergeAutoMatchedImportTags(existing: item.tags, note: item.note)
                    refund.refundOfTransactionId = original.id
                    refund.financeProjectId = original.financeProjectId
                    refund.createdAt = now
                    refund.updatedAt = now
                    refund.importBatchId = batchId
                    refund.importOriginalUpdatedAt = now
                    refund.importFingerprint = fingerprint(item, at: pending.row)
                    if !item.receiptFileNames.isEmpty {
                        receiptPairs.append((refundId, item.receiptFileNames))
                    }
                    successCount += 1
                    refundLinkedCount += 1
                }
                do { try bgContext.save() } catch {
                    financeImportLogger.error("退款关联保存失败: \(error.localizedDescription)")
                    saveSucceeded = false
                }
            }

            // 最终进度更新
            DispatchQueue.main.async {
                onProgress(processedCount, totalRows)
            }

            var result = BatchImportResult(
                successCount: successCount,
                failedItems: failedItems,
                newCategoriesCount: newCategoriesCount,
                newAccountsCount: newAccountsCount,
                skippedDuplicateCount: skippedDuplicateCount,
                batchId: batchId,
                saveSucceeded: saveSucceeded
            )
            result.refundLinkedCount = refundLinkedCount
            result.refundUnmatchedCount = refundUnmatchedCount
            return (result, receiptPairs)
        }

        var result = outcome
        if let receiptImagesDirectory, !receiptPairs.isEmpty {
            result.receiptsRestoredCount = await FinanceRepository.restoreReceipts(
                receiptPairs.map { (transactionID: $0.0, fileNames: $0.1) },
                from: receiptImagesDirectory,
                in: bgContext
            )
        }
        return result
    }

    /// 账单导入补一笔关联退款（与 addRefundTransaction 同形：income、沿用原分类/账户、refundOfTransactionId 指回原交易）。
    /// 带 importBatchId 且 importOriginalUpdatedAt == updatedAt，整批撤回时一起清掉。
    nonisolated private static func makeImportedRefund(
        original: Transaction, amount: Decimal, date: Date, batchId: UUID, in context: NSManagedObjectContext
    ) {
        let now = Date()
        let refund = Transaction(context: context)
        refund.id = UUID()
        refund.amount = NSDecimalNumber(decimal: amount)
        refund.type = TransactionType.income.rawValue
        refund.category = original.category
        refund.account = original.account
        refund.date = date
        refund.note = original.note
        refund.remark = "账单导入：退款"
        refund.refundOfTransactionId = original.id
        refund.financeProjectId = original.financeProjectId
        refund.createdAt = now
        refund.updatedAt = now
        refund.importBatchId = batchId
        refund.importOriginalUpdatedAt = now
    }

    /// 库里是否已有这个 id 的有效交易——身份路径的幂等判据。
    /// 与指纹路径同口径：已删除（含撤回导入软删的）不算存在，用户删掉的账重导时应重新入账、撤回后也应能重导
    nonisolated static func transactionExists(id: UUID, in context: NSManagedObjectContext) -> Bool {
        liveTransaction(id: id, in: context) != nil
    }

    /// 按 id 取一笔仍有效的交易（已删除的、不存在的都返回 nil）
    nonisolated static func liveTransaction(id: UUID, in context: NSManagedObjectContext) -> Transaction? {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "id == %@", id as CVarArg),
            Transaction.notDeletedPredicate
        ])
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    /// 某笔原消费目前已被退了多少（只算仍有效的退款笔）
    nonisolated static func refundedTotal(of original: Transaction, in context: NSManagedObjectContext) -> Decimal {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "refundOfTransactionId == %@", original.id as CVarArg),
            Transaction.notDeletedPredicate
        ])
        return ((try? context.fetch(request)) ?? []).reduce(Decimal(0)) { $0 + $1.amountAsDecimal }
    }

    // MARK: - 撤回导入

    /**
     撤回一次导入批次

     流程：
     1. 查该批次所有交易
     2. 若任一交易被编辑过（updatedAt != importOriginalUpdatedAt）→ 阻止整批撤回
     3. 删除未编辑交易
     4. 删除该批次自动创建（importBatchId == batchId）且无其他交易引用的分类/账户
     5. save + 发 .financeDataDidChange 通知

     - Parameter batchId: 要撤回的批次 ID
     - Returns: 撤回结果（删除的各类对象数量）
     - Throws: UndoBatchError（批次不存在 / 存在已编辑交易）
     */
    func undoImportBatch(batchId: UUID) async throws -> UndoResult {
        let bgContext = CoreDataStack.shared.newBackgroundContext()

        return try await bgContext.perform {

            // 1. 查该批次全部交易（含用户已单独删过的）。
            //    一行都没有且没有任何自动建的分类/账户 = 批次不存在；
            //    行全被删过但自动建的分类账户还在 = 仍要走下去清理（2026-12-27 夜测：此前直接报「找不到批次」把它们永久留下）
            let txRequest = Transaction.fetchRequest()
            txRequest.predicate = NSPredicate(format: "importBatchId == %@", batchId as CVarArg)
            let allBatchTransactions = (try? bgContext.fetch(txRequest)) ?? []
            var hasBatchTrace = false
            for entityName in ["Category", "Account"] {
                let traceRequest = NSFetchRequest<NSManagedObject>(entityName: entityName)
                traceRequest.predicate = NSPredicate(format: "importBatchId == %@", batchId as CVarArg)
                traceRequest.fetchLimit = 1
                if ((try? bgContext.count(for: traceRequest)) ?? 0) > 0 { hasBatchTrace = true }
            }
            guard !allBatchTransactions.isEmpty || hasBatchTrace else {
                throw UndoBatchError.batchNotFound
            }
            let batchTransactions = allBatchTransactions.filter { $0.deletedAt == nil }

            // 2. 冲突检查：有交易在导入后被编辑过。
            //    「被导入后用户手工记了退款」的原消费同样算冲突——撤回会把原消费删掉，留下一笔没有主的负支出
            //    永远多冲一笔（2026-12-27 夜测 2e）。按既有口径拦住整批撤回、让用户先手工处理退款，
            //    不替用户悄悄删掉他亲手记的账（本撤回是不可恢复档的软删）。
            let batchIds = batchTransactions.map(\.id)
            var conflictedObjectIDs = Set<NSManagedObjectID>()
            for tx in batchTransactions {
                guard let original = tx.importOriginalUpdatedAt, tx.updatedAt != original else { continue }
                conflictedObjectIDs.insert(tx.objectID)
            }
            if !batchIds.isEmpty {
                let refundRequest = Transaction.fetchRequest()
                refundRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "refundOfTransactionId IN %@", batchIds),
                    NSPredicate(format: "importBatchId != %@ OR importBatchId == nil", batchId as CVarArg),
                    Transaction.notDeletedPredicate
                ])
                let refundedOriginalIds = Set(((try? bgContext.fetch(refundRequest)) ?? []).compactMap(\.refundOfTransactionId))
                for tx in batchTransactions where refundedOriginalIds.contains(tx.id) {
                    conflictedObjectIDs.insert(tx.objectID)
                }
            }
            if !conflictedObjectIDs.isEmpty {
                throw UndoBatchError.editedTransactionsExist(count: conflictedObjectIDs.count)
            }

            // 3. 撤回 = 单条软删（不可恢复、30 天物理清理）：
            //    撤回时账本行可能还在屏上，物理销毁会触发死对象闪退；
            //    软删后 BillDuplicateDetector 只对有效行判重，同文件可重新导入
            let undoAt = Date()
            for tx in batchTransactions {
                tx.markDeleted(batchId: nil, at: undoAt)
            }
            let deletedTransactions = batchTransactions.count

            try bgContext.save()

            // 4. 删除该批次自动创建且无引用的分类。
            //    引用 = 仍有效的直挂交易 + 仍有效的子分类（子分类留着，父分类就不能删——
            //    此前只数直挂交易，用户往导入建的子分类下手工加一笔，父分类就被删成孤儿子分类；2026-12-27 夜测 2g）
            var deletedCategories = 0
            let catRequest = Category.fetchRequest()
            catRequest.predicate = NSPredicate(format: "importBatchId == %@", batchId as CVarArg)
            let batchCategories = (try? bgContext.fetch(catRequest)) ?? []

            func hasLiveTransactions(_ cat: Category) -> Bool {
                (cat.transactions ?? []).contains { $0.deletedAt == nil }
            }
            // 先记下分组再删：保存后被删对象会失效，不能再回头读它
            let topLevelCategories = batchCategories.filter(\.isTopLevel)
            let subCategories = batchCategories.filter { !$0.isTopLevel }
            // 先处理二级：没有有效直挂交易就删
            for cat in subCategories where !hasLiveTransactions(cat) {
                bgContext.delete(cat)
                deletedCategories += 1
            }
            try bgContext.save()
            // 再处理一级：直挂交易为 0 且已无有效子分类才删
            for cat in topLevelCategories {
                let childRequest = NSFetchRequest<Category>(entityName: "Category")
                childRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "parentId == %@", cat.id as CVarArg),
                    NSPredicate(format: "deletedAt == nil")
                ])
                childRequest.fetchLimit = 1
                let hasLiveChildren = ((try? bgContext.count(for: childRequest)) ?? 0) > 0
                if !hasLiveChildren && !hasLiveTransactions(cat) {
                    bgContext.delete(cat)
                    deletedCategories += 1
                }
            }

            // 5. 删除该批次自动创建且无引用的账户（同口径只数有效交易）
            var deletedAccounts = 0
            let accRequest = Account.fetchRequest()
            accRequest.predicate = NSPredicate(format: "importBatchId == %@", batchId as CVarArg)
            let batchAccounts = (try? bgContext.fetch(accRequest)) ?? []
            for acc in batchAccounts {
                let liveRefCount = (acc.transactions ?? [])
                    .filter { $0.deletedAt == nil }.count
                if liveRefCount == 0 {
                    bgContext.delete(acc)
                    deletedAccounts += 1
                }
            }

            // 6. 保存分类/账户删除
            try bgContext.save()

            // 7. 移除批次记录
            ImportBatchRecordService.remove(id: batchId)

            // 8. 发通知刷新 UI（主线程）
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
            }

            financeImportLogger.info("撤回导入批次 \(batchId)：删除 \(deletedTransactions) 笔交易、\(deletedCategories) 个分类、\(deletedAccounts) 个账户")

            return UndoResult(
                deletedTransactions: deletedTransactions,
                deletedCategories: deletedCategories,
                deletedAccounts: deletedAccounts
            )
        }
    }

    /// 预加载分类和账户缓存（用于流式导入）
    nonisolated private func preloadCaches(
        in context: NSManagedObjectContext,
        categoryCache: inout [String: Category],
        parentCategoryCache: inout [String: Category],
        accountCache: inout [String: Account]
    ) {
        // 直接构造 NSFetchRequest，绕开被推断为 main-actor 的 fetchRequest() 类方法（本函数跑在后台 context 队列）
        let categoryRequest = NSFetchRequest<Category>(entityName: "Category")
        if let allCategories = try? context.fetch(categoryRequest) {
            for cat in FinanceCategoryIntegrity.selectableCategories(in: allCategories) {
                if cat.isTopLevel {
                    parentCategoryCache["\(cat.type):\(cat.name)"] = cat
                } else if let pid = cat.parentId {
                    if let parent = allCategories.first(where: { $0.id == pid && $0.parentId == nil && $0.deletedAt == nil && $0.type == cat.type }) {
                        categoryCache["\(cat.type):\(parent.name):\(cat.name)"] = cat
                    }
                }
            }
        }
        let accountRequest = NSFetchRequest<Account>(entityName: "Account")
        if let allAccounts = try? context.fetch(accountRequest) {
            for acc in allAccounts {
                accountCache[acc.name] = acc
            }
        }
    }

    /// 根据分类名称智能推测图标和颜色
    func guessCategoryIconAndColor(name: String, type: TransactionType) -> (icon: String, color: String) {
        let n = name.lowercased()

        // 支出分类颜色映射
        let expenseMapping: [(keywords: [String], icon: String, color: String)] = [
            (["餐", "饭", "食", "吃", "饮", "咖啡", "外卖", "早餐", "午餐", "晚餐"], "fork.knife", "#13A4EC"),
            (["交通", "打车", "地铁", "公交", "出租", "滴滴", "单车", "加油", "停车"], "car.fill", "#10B981"),
            (["购物", "买", "服饰", "数码", "日用", "美妆", "家具"], "bag.fill", "#F97316"),
            (["娱乐", "电影", "游戏", "音乐", "ktv", "旅游"], "music.note.list", "#EC4899"),
            (["居住", "房租", "水费", "电费", "燃气", "物业", "网费"], "house.fill", "#6366F1"),
            (["医疗", "药", "看病", "体检", "健康"], "stethoscope", "#F43F5E"),
            (["学习", "课程", "教材", "考试", "培训", "教育"], "book.closed.fill", "#06B6D4"),
            (["社交", "宠物", "理发", "洗衣", "维修", "保险"], "cat_other_exp", "#64748B"),
        ]

        // 收入分类颜色映射
        let incomeMapping: [(keywords: [String], icon: String, color: String)] = [
            (["投资", "利息", "股票", "理财", "基金"], "chart.line.uptrend.xyaxis", "#3B82F6"),
            (["工资", "奖金", "薪资", "兼职", "薪水"], "banknote.fill", "#22C55E"),
            (["红包", "礼金", "人情", "中奖"], "yensign.circle.fill", "#EF4444"),
            (["退款", "退货", "转入", "还款"], "arrow.counterclockwise.circle.fill", "#A855F7"),
        ]

        let mapping = type == .expense ? expenseMapping : incomeMapping

        for (keywords, icon, color) in mapping {
            for keyword in keywords {
                if n.contains(keyword) {
                    return (icon, color)
                }
            }
        }

        // 默认值
        return (type == .expense ? "cat_other_exp" : "income_other", "#64748B")
    }

    // MARK: - 导入辅助方法
    
    /// 根据账户名称推测账户类型
    nonisolated func guessAccountType(name: String) -> AccountType {
        let n = name.lowercased()
        if n.contains("微信") || n.contains("支付宝") || n.contains("wechat") || n.contains("alipay") {
            return .digital
        }
        // 信用卡优先判断（在银行/储蓄之前），避免"XX银行信用卡"被归到 card
        if n.contains("信用卡") || n.contains("credit") {
            return .creditCard
        }
        if n.contains("银行") || n.contains("储蓄") || n.contains("card") || n.contains("bank") {
            return .card
        }
        if n.contains("现金") || n.contains("钱包") || n.contains("cash") {
            return .cash
        }
        return .other
    }
    
    /// 重新加载分类和账户缓存（refreshAllObjects 后需要）
    func reloadCaches(
        categoryCache: inout [String: Category],
        parentCategoryCache: inout [String: Category],
        accountCache: inout [String: Account]
    ) {
        categoryCache.removeAll()
        parentCategoryCache.removeAll()
        accountCache.removeAll()
        
        let reloadCategoryRequest = Category.fetchRequest()
        reloadCategoryRequest.predicate = NSPredicate(format: "deletedAt == nil")
        if let allCategories = try? context.fetch(reloadCategoryRequest) {
            for cat in FinanceCategoryIntegrity.selectableCategories(in: allCategories) {
                if cat.isTopLevel {
                    parentCategoryCache["\(cat.type):\(cat.name)"] = cat
                } else if let pid = cat.parentId {
                    if let parent = allCategories.first(where: { $0.id == pid && $0.parentId == nil && $0.deletedAt == nil && $0.type == cat.type }) {
                        categoryCache["\(cat.type):\(parent.name):\(cat.name)"] = cat
                    }
                }
            }
        }
        let reloadAccountRequest = Account.fetchRequest()
        reloadAccountRequest.predicate = NSPredicate(format: "deletedAt == nil")
        if let allAccounts = try? context.fetch(reloadAccountRequest) {
            for acc in allAccounts {
                accountCache[acc.name] = acc
            }
        }
    }

    /// 账单导入时自动匹配已有标签（含别名），与账单原有标签合并去重
    private nonisolated static func mergeAutoMatchedImportTags(existing: [String]?, note: String?) -> [String]? {
        let snapshot = FinanceTagRepository.loadCachedCatalogSnapshot()
        let autoMatched = FinanceTagMatcher.matchExistingTags(in: [note], catalog: snapshot).map(\.name)
        var merged = existing ?? []
        for name in autoMatched where !merged.contains(name) {
            merged.append(name)
        }
        return merged.isEmpty ? nil : merged
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
