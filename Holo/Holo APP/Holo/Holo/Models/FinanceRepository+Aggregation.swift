//
//  FinanceRepository+Aggregation.swift
//  Holo
//
//  日历与分析聚合查询
//

import Foundation
import CoreData

// MARK: - 统计维度筛选

/// 项目筛选模式（正向包含 / 反向排除）
nonisolated enum ProjectFilterMode: String, Equatable, Hashable, Sendable, CaseIterable {
    case include
    case exclude
}

/// 项目维度筛选条件（支持多选 + 包含/排除）
/// - `.include`：只包含 projectIds 内的交易（不含未挂项目的日常交易）
/// - `.exclude`：排除 projectIds 内的交易（保留未挂项目的日常交易 + 其他未被排除的项目）
/// - `projectIds` 为空时等价于不筛选
nonisolated struct ProjectScopeFilter: Equatable, Hashable, Sendable {
    var mode: ProjectFilterMode = .exclude
    var projectIds: Set<UUID> = []

    var isEmpty: Bool { projectIds.isEmpty }

    /// 内存级判断（标签统计、项目列表过滤等共用同一口径）
    func matches(projectId: UUID?) -> Bool {
        guard !projectIds.isEmpty else { return true }
        switch mode {
        case .include:
            guard let projectId else { return false }
            return projectIds.contains(projectId)
        case .exclude:
            guard let projectId else { return true }
            return !projectIds.contains(projectId)
        }
    }

    /// CoreData 谓词：排除模式下必须显式放行 `financeProjectId == nil`，
    /// 因为 SQLite 中 `NOT (col IN (...))` 对 NULL 求值为 UNKNOWN（会被误滤掉）。
    var predicate: NSPredicate? {
        guard !projectIds.isEmpty else { return nil }
        let ids = Array(projectIds)
        switch mode {
        case .include:
            return NSPredicate(format: "financeProjectId IN %@", ids)
        case .exclude:
            return NSPredicate(format: "financeProjectId == nil OR NOT (financeProjectId IN %@)", ids)
        }
    }
}

/// 标签维度筛选条件（「对象」「标签」两个条件共用；支持多选 + 包含/排除）
/// - `.include`：只保留 tags 与 names 有交集的交易
/// - `.exclude`：排除 tags 与 names 有交集的交易
/// - `names` 为空时等价于不筛选
/// Transaction.tags 是 Transformable，进不了 CoreData 谓词，只能在取数后内存过滤（见 StatisticsScope.matches）
nonisolated struct TagScopeFilter: Equatable, Hashable, Sendable {
    var mode: ProjectFilterMode = .include
    var names: Set<String> = []

    var isEmpty: Bool { names.isEmpty }

    func matches(tags: [String]) -> Bool {
        guard !names.isEmpty else { return true }
        let hit = !names.isDisjoint(with: tags)
        return mode == .include ? hit : !hit
    }
}

/// 统计页全局筛选条件容器（可扩展：后续新增账户/分类/金额区间等维度直接在此追加字段）
nonisolated struct FinanceAnalysisFilter: Equatable, Hashable, Sendable {
    var projectFilter: ProjectScopeFilter = ProjectScopeFilter(mode: .exclude, projectIds: [])
    /// 「对象」条件：筛选弹层里选中的对象组标签名
    var objectFilter: TagScopeFilter = TagScopeFilter()
    /// 「标签」条件：筛选弹层里选中的普通标签名。
    /// 两个条件各是一组标签名，彼此之间、与项目条件之间都是「且」
    var tagFilter: TagScopeFilter = TagScopeFilter()

    static let empty = FinanceAnalysisFilter()

    var isActive: Bool {
        !projectFilter.isEmpty || !objectFilter.isEmpty || !tagFilter.isEmpty
    }

    /// 当前生效的维度数量（用于右上角筛选按钮角标）
    var activeConditionCount: Int {
        var count = 0
        if !projectFilter.isEmpty { count += 1 }
        if !objectFilter.isEmpty { count += 1 }
        if !tagFilter.isEmpty { count += 1 }
        return count
    }

    /// 转为仓储层查询范围（空条件由 StatisticsScope 归一成 nil）
    var statisticsScope: StatisticsScope {
        StatisticsScope(
            accountId: nil,
            projectFilter: projectFilter,
            objectFilter: objectFilter,
            tagFilter: tagFilter
        )
    }

    mutating func reset() {
        projectFilter.projectIds = []
        objectFilter.names = []
        tagFilter.names = []
    }
}

/// 统计维度筛选：账户/项目/对象/标签切片（统计分析页全局筛选与下钻共用）。
/// nil = 该维度不筛选取全部；多维度同时设置时取交集。
/// 所有取数函数默认 .all，既有消费点（日历/看板/Widget/AI）行为不变。
nonisolated struct StatisticsScope: Equatable, Hashable, Sendable {
    var accountId: UUID?
    var projectFilter: ProjectScopeFilter?
    /// 对象 / 标签条件： CoreData 谓词表达不了，取数后在内存里过滤
    var objectFilter: TagScopeFilter?
    var tagFilter: TagScopeFilter?

    static let all = StatisticsScope()

    init(
        accountId: UUID? = nil,
        projectFilter: ProjectScopeFilter? = nil,
        objectFilter: TagScopeFilter? = nil,
        tagFilter: TagScopeFilter? = nil
    ) {
        self.accountId = accountId
        self.projectFilter = (projectFilter?.isEmpty == true) ? nil : projectFilter
        self.objectFilter = (objectFilter?.isEmpty == true) ? nil : objectFilter
        self.tagFilter = (tagFilter?.isEmpty == true) ? nil : tagFilter
    }

    /// 兼容既有单项目切片调用形态
    init(accountId: UUID?, financeProjectId: UUID?) {
        self.accountId = accountId
        if let financeProjectId {
            self.projectFilter = ProjectScopeFilter(mode: .include, projectIds: [financeProjectId])
        } else {
            self.projectFilter = nil
        }
    }

    var isUnfiltered: Bool {
        accountId == nil && (projectFilter?.isEmpty ?? true) && !hasTagFilters
    }

    /// 是否带对象 / 标签条件（带了对应用路径必须在取数后内存过滤）
    var hasTagFilters: Bool {
        !(objectFilter?.isEmpty ?? true) || !(tagFilter?.isEmpty ?? true)
    }

    /// 内存级判断（标签统计等非 CoreData 谓词路径共用同一口径）。
    /// tags 传 nil 表示该调用方不按标签过滤（只看账户 / 项目维度）。
    func matches(accountId txAccountId: UUID?, projectId txProjectId: UUID?, tags: [String]?) -> Bool {
        if let accountId, txAccountId != accountId {
            return false
        }
        if let projectFilter, !projectFilter.matches(projectId: txProjectId) {
            return false
        }
        if let tags {
            if let objectFilter, !objectFilter.matches(tags: tags) {
                return false
            }
            if let tagFilter, !tagFilter.matches(tags: tags) {
                return false
            }
        }
        return true
    }

    /// 只按账户 / 项目维度判断（不带标签维度的调用方沿用）
    func matches(accountId txAccountId: UUID?, projectId txProjectId: UUID?) -> Bool {
        matches(accountId: txAccountId, projectId: txProjectId, tags: nil)
    }

    /// 维度谓词：叠加在统一统计口径（已发生 + 排对账 + 排软删）之上
    var predicates: [NSPredicate] {
        var result: [NSPredicate] = []
        if let accountId {
            result.append(NSPredicate(format: "account.id == %@", accountId as CVarArg))
        }
        if let projectPredicate = projectFilter?.predicate {
            result.append(projectPredicate)
        }
        return result
    }
}

extension FinanceRepository {

    // MARK: - 日历相关查询
    
    /// 获取指定日期的所有交易（按时间降序）——明细语义，含对账调整流水
    func getTransactionsForDay(_ date: Date) async throws -> [Transaction] {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: date)
        guard let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) else { return [] }
        let req = Transaction.fetchRequest()
        req.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "date >= %@ AND date < %@", dayStart as NSDate, dayEnd as NSDate),
            FinanceTransactionOccurrencePolicy.occurredPredicate(),
            NSPredicate(format: "deletedAt == nil")
        ])
        req.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        // 行渲染读 category/account（TransactionRowView）：不预取则每行触发关系惰性
        // 加载（N+1），一天上百笔时首刷多打几百次小查询——同文件兄弟查询均已预取
        req.relationshipKeyPathsForPrefetching = ["category", "account"]
        return try context.fetch(req)
    }

    /// 获取整月的 DailySummary 字典（key = 日期 startOfDay）——收支统计口径，排除对账调整流水
    func getDailySummaries(for month: Date) async throws -> [Date: DailySummary] {
        let txns = try await getStatisticsTransactions(for: month)
        var map: [Date: (exp: Decimal, inc: Decimal, cnt: Int)] = [:]
        let calendar = Calendar.current
        for tx in txns {
            let key = calendar.startOfDay(for: tx.date)
            var entry = map[key] ?? (0, 0, 0)
            // 统计口径：退款笔按负支出并入当日支出（冲到账当月当日），不进收入
            if tx.statisticsType == .expense { entry.exp += tx.statisticsAmount }
            else { entry.inc += tx.statisticsAmount }
            entry.cnt += 1
            map[key] = entry
        }
        var result: [Date: DailySummary] = [:]
        for (date, entry) in map {
            result[date] = DailySummary(date: date, totalExpense: entry.exp, totalIncome: entry.inc, transactionCount: entry.cnt)
        }
        return result
    }
    
    // MARK: - 分析模块查询

    /// 获取指定时间范围内的所有交易——明细语义，含对账调整流水（日历列表、AI 明细查询用）
    func getTransactions(
        from startDate: Date,
        to endDate: Date,
        scope: StatisticsScope = .all
    ) async throws -> [Transaction] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "date >= %@ AND date < %@", startDate as NSDate, endDate as NSDate),
            FinanceTransactionOccurrencePolicy.occurredPredicate(),
            NSPredicate(format: "deletedAt == nil")
        ] + scope.predicates)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        // 调用方逐笔读分类与账户；不预取会触发每笔一次的关系惰性加载（N+1 查询），
        // 百余笔交易的区间查询会在主线程额外多出几百次小查询。
        request.relationshipKeyPathsForPrefetching = ["category", "account"]
        return Self.applyingTagFilters(DuplicateRowFilter.deduplicatingCopies(try context.fetch(request)), scope: scope)
    }

    /// 标签条件进不了 CoreData 谓词（Transaction.tags 是 Transformable）：
    /// 带标签条件的取数在 fetch 去重后统一走这一处内存过滤
    private static func applyingTagFilters(_ transactions: [Transaction], scope: StatisticsScope) -> [Transaction] {
        guard scope.hasTagFilters else { return transactions }
        return transactions.filter {
            scope.matches(accountId: $0.account?.id, projectId: $0.financeProjectId, tags: $0.tags ?? [])
        }
    }

    /// 统计口径基础谓词（半开区间 + 已发生 + 排对账调整 + 排软删）：
    /// getStatisticsTransactions 与 getStatisticsTransactionCount 共用，改口径只动这一处。
    private static func statisticsBasePredicate(from startDate: Date, to endDate: Date) -> [NSPredicate] {
        [
            NSPredicate(format: "date >= %@ AND date < %@", startDate as NSDate, endDate as NSDate),
            FinanceTransactionOccurrencePolicy.occurredPredicate(),
            FinanceTransactionOccurrencePolicy.reconciliationExclusionPredicate(),
            NSPredicate(format: "deletedAt == nil")
        ]
    }

    /// 获取指定时间范围内的统计交易——收支统计口径，排除对账调整流水
    /// （调整流水参与余额计算但不属于真实消费；所有汇总/聚合/预算/AI 统计取数必须走这个入口，
    ///  详见 docs/finance/plans/余额对账功能方案.md §2.2/§4.4）
    func getStatisticsTransactions(
        from startDate: Date,
        to endDate: Date,
        scope: StatisticsScope = .all
    ) async throws -> [Transaction] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates:
            Self.statisticsBasePredicate(from: startDate, to: endDate) + scope.predicates)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        request.relationshipKeyPathsForPrefetching = ["category", "account"]
        return Self.applyingTagFilters(DuplicateRowFilter.deduplicatingCopies(try context.fetch(request)), scope: scope)
    }

    /// 统计口径交易计数（同步轻量版，与 getStatisticsTransactions 同谓词同去重）：
    /// 周回顾足迹聚合等「只要条数不要实体」的调用方用，不预取关系、不拉对象图。
    func getStatisticsTransactionCount(from startDate: Date, to endDate: Date) -> Int {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates:
            Self.statisticsBasePredicate(from: startDate, to: endDate))
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? []).count
    }

    /// 获取某月的统计交易（getStatisticsTransactions(from:to:) 的自然月便捷版）
    func getStatisticsTransactions(for month: Date) async throws -> [Transaction] {
        let calendar = Calendar.current
        guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: month)),
              let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
            return []
        }
        return try await getStatisticsTransactions(from: monthStart, to: monthEnd)
    }

    /// 获取指定时间范围内的分类聚合数据（收支统计口径，排除对账调整流水）
    func getCategoryAggregations(
        from startDate: Date,
        to endDate: Date,
        type: TransactionType,
        scope: StatisticsScope = .all
    ) async throws -> [CategoryAggregation] {
        let transactions = try await getStatisticsTransactions(from: startDate, to: endDate, scope: scope)
        // 统计口径：退款笔（物理 type=income）按负支出进支出侧，冲减自身分类
        let filtered = transactions.filter { $0.statisticsType == type }

        guard !filtered.isEmpty else { return [] }

        // 计算总金额
        let totalAmount = filtered.reduce(Decimal(0)) { $0 + $1.statisticsAmount }

        // 按分类聚合
        var categoryMap: [UUID: (category: Category, amount: Decimal, count: Int)] = [:]
        for tx in filtered {
            guard let category = tx.category else { continue }
            let catId = category.id
            if var entry = categoryMap[catId] {
                entry.amount += tx.statisticsAmount
                entry.count += 1
                categoryMap[catId] = entry
            } else {
                categoryMap[catId] = (category: category, amount: tx.statisticsAmount, count: 1)
            }
        }

        // 转换为 CategoryAggregation 数组并按金额降序排列
        let aggregations = categoryMap.map { (_, value) -> CategoryAggregation in
            let percentage = totalAmount > 0 ? (value.amount / totalAmount) * 100 : 0
            return CategoryAggregation(
                category: value.category,
                amount: value.amount,
                percentage: Double(truncating: percentage as NSDecimalNumber),
                transactionCount: value.count
            )
        }.sorted { $0.amount > $1.amount }

        return aggregations
    }

    /// 指定时间范围内是否有挂购物小账明细的活支出交易（供统计页按需露出「按明细 / 按整单」切换）
    func hasLineItemTransactions(
        from startDate: Date,
        to endDate: Date,
        scope: StatisticsScope = .all
    ) async -> Bool {
        guard let transactions = try? await getStatisticsTransactions(from: startDate, to: endDate, scope: scope) else {
            return false
        }
        let expenseIds = transactions.filter { $0.statisticsType == .expense && !$0.isRefund }.map(\.id)
        guard !expenseIds.isEmpty else { return false }
        let grouped = TransactionLineItemRepository.shared.fetchItemsByTransaction(for: expenseIds)
        return !grouped.isEmpty
    }

    /// 分类下钻时获取来自带小账主账单的拆分贡献条目
    func fetchLineItemContributions(
        forCategoryId categoryId: UUID,
        isTopLevel: Bool,
        from startDate: Date,
        to endDate: Date,
        scope: StatisticsScope = .all
    ) async -> [LineItemCategoryContribution] {
        guard let transactions = try? await getStatisticsTransactions(from: startDate, to: endDate, scope: scope) else {
            return []
        }
        let expenseTxs = transactions.filter { $0.transactionType == .expense && !$0.isRefund }
        guard !expenseTxs.isEmpty else { return [] }
        // 退款映射读不到就不拆：按原价拆到单品会把已退的钱算进商品，宁可不给贡献条目
        guard let refundedMap = try? await refundedTotalsByOriginal() else { return [] }
        let txIds = expenseTxs.map(\.id)
        let lineItemsMap = TransactionLineItemRepository.shared.fetchItemsByTransaction(for: txIds)
        guard !lineItemsMap.isEmpty else { return [] }

        let allLiveCats = (try? await getCategories(by: .expense)) ?? []
        let validCatIDs = Set(allLiveCats.map(\.id))
        var catParentMap: [UUID: UUID?] = [:]
        for cat in allLiveCats { catParentMap[cat.id] = cat.parentId }

        let slices = expenseTxs.map { tx in
            FinanceLineItemLedgerAllocator.TransactionSlice(
                transactionId: tx.id,
                grossAmount: tx.amount.decimalValue,
                refundedAmount: refundedMap[tx.id] ?? 0,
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
        let txById = Dictionary(expenseTxs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var byTx: [UUID: (amount: Decimal, count: Int)] = [:]
        for bucket in buckets where bucket.isFromLineItem {
            guard let cid = bucket.categoryId else { continue }
            let matches: Bool
            if isTopLevel {
                let parentId = catParentMap[cid] ?? nil
                matches = (cid == categoryId) || (parentId == categoryId)
            } else {
                matches = (cid == categoryId)
            }
            guard matches else { continue }
            var entry = byTx[bucket.transactionId] ?? (0, 0)
            entry.amount += bucket.amount
            entry.count += bucket.itemCount
            byTx[bucket.transactionId] = entry
        }

        return byTx.compactMap { txId, val in
            guard let tx = txById[txId], !tx.isInvalidated else { return nil }
            let merchant = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines)
            return LineItemCategoryContribution(
                transactionId: txId,
                merchantName: (merchant?.isEmpty == false) ? merchant! : (tx.category?.name ?? "购物"),
                date: tx.date,
                itemCount: val.count,
                allocatedAmount: val.amount
            )
        }
        .sorted { $0.date > $1.date }
    }

    /// 获取指定时间范围内按一级分类聚合的数据（收支统计口径，排除对账调整流水）
    func getTopLevelCategoryAggregations(
        from startDate: Date,
        to endDate: Date,
        type: TransactionType,
        scope: StatisticsScope = .all,
        useLineItems: Bool = true
    ) async throws -> [CategoryAggregation] {
        let transactions = try await getStatisticsTransactions(from: startDate, to: endDate, scope: scope)
        // 统计口径：退款笔按负支出进支出侧，冲减所属一级分类
        let filtered = transactions.filter { $0.statisticsType == type }

        guard !filtered.isEmpty else { return [] }

        let totalAmount = filtered.reduce(Decimal(0)) { $0 + $1.statisticsAmount }

        // 预加载一级分类与全量活分类（用于小账拆类与归属防孤儿校验）
        let topLevelCategories = try await getTopLevelCategories(by: type)
        var categoryCache: [UUID: Category] = [:]
        for cat in topLevelCategories {
            categoryCache[cat.id] = cat
        }

        // 支出侧且开启明细拆类时，检查本期是否存在小账；若无小账则走零开销原路径
        let expenseTxs = (type == .expense && useLineItems) ? filtered.filter { !$0.isRefund } : []
        let lineItemsMap = expenseTxs.isEmpty
            ? [:]
            : TransactionLineItemRepository.shared.fetchItemsByTransaction(for: expenseTxs.map(\.id))

        // 退款映射读不到就不走单品拆类，落到下方整单聚合（statisticsAmount 口径本身正确），
        // 避免按原价把已退的钱摊进商品
        if type == .expense && useLineItems && !lineItemsMap.isEmpty,
           let refundedMap = try? await refundedTotalsByOriginal() {
            let allLiveCats = (try? await getCategories(by: .expense)) ?? []
            var allCatById: [UUID: Category] = [:]
            for cat in allLiveCats { allCatById[cat.id] = cat }
            let validCatIDs = Set(allCatById.keys)

            let slices = expenseTxs.map { tx in
                FinanceLineItemLedgerAllocator.TransactionSlice(
                    transactionId: tx.id,
                    grossAmount: tx.amount.decimalValue,
                    refundedAmount: refundedMap[tx.id] ?? 0,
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

            var categoryMap: [UUID: (category: Category, amount: Decimal, txIds: Set<UUID>)] = [:]
            var unresolvedCategoryIDs = Set<UUID>()
            for bucket in buckets {
                guard let cid = bucket.categoryId,
                      let cat = allCatById[cid],
                      !cat.isInvalidated else { continue }
                guard let topCategory = FinanceCategoryIntegrity.topLevelCategory(for: cat, roots: categoryCache) else {
                    unresolvedCategoryIDs.insert(cat.id)
                    continue
                }
                let topId = topCategory.id
                if var entry = categoryMap[topId] {
                    entry.amount += bucket.amount
                    entry.txIds.insert(bucket.transactionId)
                    categoryMap[topId] = entry
                } else {
                    categoryMap[topId] = (category: topCategory, amount: bucket.amount, txIds: [bucket.transactionId])
                }
            }

            let netTotal = buckets.reduce(Decimal(0)) { $0 + $1.amount }
            let denom = netTotal > 0 ? netTotal : totalAmount
            let aggregations = categoryMap.map { (_, value) -> CategoryAggregation in
                let percentage = denom > 0 ? (value.amount / denom) * 100 : 0
                return CategoryAggregation(
                    category: value.category,
                    amount: value.amount,
                    percentage: Double(truncating: percentage as NSDecimalNumber),
                    transactionCount: value.txIds.count
                )
            }.sorted { $0.amount > $1.amount }

            if !unresolvedCategoryIDs.isEmpty {
                NSLog("统计分析：%d 个分类归属待修复，已保留总收支，暂不进入一级分类明细", unresolvedCategoryIDs.count)
            }
            return aggregations
        }

        // 按一级分类聚合（如果是二级分类则归入父分类）
        var categoryMap: [UUID: (category: Category, amount: Decimal, count: Int)] = [:]
        // 归属异常的账目仍计入总收支，但不让二级分类冒充一级混入分类饼图。
        // 分类管理会显示修复入口；读路径只记录数量，不猜测或写回父级。
        var unresolvedCategoryIDs = Set<UUID>()
        for tx in filtered {
            guard let txCategory = tx.category else { continue }
            guard !txCategory.isInvalidated else { continue }
            guard let topCategory = FinanceCategoryIntegrity.topLevelCategory(for: txCategory, roots: categoryCache) else {
                unresolvedCategoryIDs.insert(txCategory.id)
                continue
            }

            let catId = topCategory.id
            if var entry = categoryMap[catId] {
                entry.amount += tx.statisticsAmount
                entry.count += 1
                categoryMap[catId] = entry
            } else {
                categoryMap[catId] = (category: topCategory, amount: tx.statisticsAmount, count: 1)
            }
        }

        let aggregations = categoryMap.map { (_, value) -> CategoryAggregation in
            let percentage = totalAmount > 0 ? (value.amount / totalAmount) * 100 : 0
            return CategoryAggregation(
                category: value.category,
                amount: value.amount,
                percentage: Double(truncating: percentage as NSDecimalNumber),
                transactionCount: value.count
            )
        }.sorted { $0.amount > $1.amount }

        if !unresolvedCategoryIDs.isEmpty {
            NSLog("统计分析：%d 个分类归属待修复，已保留总收支，暂不进入一级分类明细", unresolvedCategoryIDs.count)
        }

        return aggregations
    }

    /// 获取指定一级分类下所有二级分类的聚合数据（用于下钻；收支统计口径，排除对账调整流水）
    func getSubCategoryAggregations(
        parentId: UUID,
        from startDate: Date,
        to endDate: Date,
        scope: StatisticsScope = .all,
        useLineItems: Bool = true
    ) async throws -> [CategoryAggregation] {
        let transactions = try await getStatisticsTransactions(from: startDate, to: endDate, scope: scope)

        let expenseTxs = useLineItems ? transactions.filter { $0.transactionType == .expense && !$0.isRefund } : []
        let lineItemsMap = expenseTxs.isEmpty
            ? [:]
            : TransactionLineItemRepository.shared.fetchItemsByTransaction(for: expenseTxs.map(\.id))

        // 同上：退款映射读不到就不走单品拆类，落到整单聚合
        if useLineItems && !lineItemsMap.isEmpty,
           let refundedMap = try? await refundedTotalsByOriginal() {
            let allLiveCats = (try? await getCategories(by: .expense)) ?? []
            var allCatById: [UUID: Category] = [:]
            for cat in allLiveCats { allCatById[cat.id] = cat }
            let validCatIDs = Set(allCatById.keys)

            let slices = expenseTxs.map { tx in
                FinanceLineItemLedgerAllocator.TransactionSlice(
                    transactionId: tx.id,
                    grossAmount: tx.amount.decimalValue,
                    refundedAmount: refundedMap[tx.id] ?? 0,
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

            var categoryMap: [UUID: (category: Category, amount: Decimal, txIds: Set<UUID>)] = [:]
            var totalAmount: Decimal = 0
            for bucket in buckets {
                guard let cid = bucket.categoryId,
                      let cat = allCatById[cid],
                      !cat.isInvalidated else { continue }
                let belongs = cat.isTopLevel ? (cat.id == parentId) : (cat.parentId == parentId)
                guard belongs else { continue }
                totalAmount += bucket.amount
                if var entry = categoryMap[cid] {
                    entry.amount += bucket.amount
                    entry.txIds.insert(bucket.transactionId)
                    categoryMap[cid] = entry
                } else {
                    categoryMap[cid] = (category: cat, amount: bucket.amount, txIds: [bucket.transactionId])
                }
            }
            guard !categoryMap.isEmpty else { return [] }
            return categoryMap.map { (_, value) -> CategoryAggregation in
                let percentage = totalAmount > 0 ? (value.amount / totalAmount) * 100 : 0
                return CategoryAggregation(
                    category: value.category,
                    amount: value.amount,
                    percentage: Double(truncating: percentage as NSDecimalNumber),
                    transactionCount: value.txIds.count
                )
            }.sorted { $0.amount > $1.amount }
        }

        // 筛选属于该一级分类的交易
        let filtered = transactions.filter { tx in
            guard let category = tx.category else { return false }
            if category.isTopLevel {
                return category.id == parentId
            } else {
                return category.parentId == parentId
            }
        }

        guard !filtered.isEmpty else { return [] }

        let totalAmount = filtered.reduce(Decimal(0)) { $0 + $1.statisticsAmount }

        // 按二级分类聚合（退款笔取负值冲减；普通收入误挂支出分类时维持现状行为）
        var categoryMap: [UUID: (category: Category, amount: Decimal, count: Int)] = [:]
        for tx in filtered {
            guard let cat = tx.category else { continue }
            let catId = cat.id
            if var entry = categoryMap[catId] {
                entry.amount += tx.statisticsAmount
                entry.count += 1
                categoryMap[catId] = entry
            } else {
                categoryMap[catId] = (category: cat, amount: tx.statisticsAmount, count: 1)
            }
        }

        let aggregations = categoryMap.map { (_, value) -> CategoryAggregation in
            let percentage = totalAmount > 0 ? (value.amount / totalAmount) * 100 : 0
            return CategoryAggregation(
                category: value.category,
                amount: value.amount,
                percentage: Double(truncating: percentage as NSDecimalNumber),
                transactionCount: value.count
            )
        }.sorted { $0.amount > $1.amount }

        return aggregations
    }

    // MARK: - 账户/项目维度聚合（统计页排行卡）

    /// 时间范围内各账户的收支聚合（支出口径含退款负冲，与汇总卡一致）。
    /// 返回本期有统计交易的全部账户（含归档），按支出降序；零支出账户由 UI 层决定是否隐藏。
    func getAccountAggregations(
        from startDate: Date,
        to endDate: Date,
        scope: StatisticsScope = .all
    ) async throws -> [AccountAggregation] {
        let transactions = try await getStatisticsTransactions(from: startDate, to: endDate, scope: scope)

        var map: [UUID: (account: Account, expense: Decimal, income: Decimal, count: Int)] = [:]
        for tx in transactions {
            guard let account = tx.account else { continue }
            let key = account.id
            if var entry = map[key] {
                if tx.statisticsType == .expense {
                    entry.expense += tx.statisticsAmount
                } else {
                    entry.income += tx.statisticsAmount
                }
                entry.count += 1
                map[key] = entry
            } else {
                map[key] = (
                    account: account,
                    expense: tx.statisticsType == .expense ? tx.statisticsAmount : 0,
                    income: tx.statisticsType == .income ? tx.statisticsAmount : 0,
                    count: 1
                )
            }
        }

        let totalExpense = transactions
            .filter { $0.statisticsType == .expense }
            .reduce(Decimal(0)) { $0 + $1.statisticsAmount }

        return map.values.map { value in
            let percentage = totalExpense > 0 ? (value.expense / totalExpense) * 100 : 0
            return AccountAggregation(
                account: value.account,
                expense: value.expense,
                income: value.income,
                percentage: Double(truncating: percentage as NSDecimalNumber),
                transactionCount: value.count
            )
        }
        .sorted { $0.expense > $1.expense }
    }

    /// 时间范围内各财务项目的收支聚合（支出侧含退款负冲，statisticsType 口径）。
    /// 项目已删除（查不到对象）的挂靠交易不计入；按支出降序。
    func getFinanceProjectAggregations(
        from startDate: Date,
        to endDate: Date,
        scope: StatisticsScope = .all
    ) async throws -> [FinanceProjectAggregation] {
        let transactions = try await getStatisticsTransactions(from: startDate, to: endDate, scope: scope)
        let expenseTxns = transactions.filter { $0.statisticsType == .expense }
        let totalExpense = expenseTxns.reduce(Decimal(0)) { $0 + $1.statisticsAmount }

        var map: [UUID: (expense: Decimal, income: Decimal, count: Int)] = [:]
        for tx in transactions {
            guard let projectId = tx.financeProjectId else { continue }
            let entry = map[projectId] ?? (expense: 0, income: 0, count: 0)
            if tx.statisticsType == .expense {
                map[projectId] = (entry.expense + tx.statisticsAmount, entry.income, entry.count + 1)
            } else {
                map[projectId] = (entry.expense, entry.income + tx.statisticsAmount, entry.count + 1)
            }
        }
        guard !map.isEmpty else { return [] }

        // 挂靠 id → 项目对象（软删/硬删的项目丢弃，展示无名项目无意义）
        let projectRequest = FinanceProject.fetchRequest()
        projectRequest.predicate = NSPredicate(format: "deletedAt == nil")
        let liveProjects = (try? context.fetch(projectRequest)) ?? []
        var projectById: [UUID: FinanceProject] = [:]
        for project in DuplicateRowFilter.deduplicatingCopies(liveProjects) {
            projectById[project.id] = project
        }

        return map.compactMap { projectId, value in
            guard let project = projectById[projectId] else { return nil }
            let percentage = totalExpense > 0 ? (value.expense / totalExpense) * 100 : 0
            return FinanceProjectAggregation(
                project: project,
                expense: value.expense,
                income: value.income,
                percentage: Double(truncating: percentage as NSDecimalNumber),
                transactionCount: value.count
            )
        }
        .sorted { $0.expense > $1.expense }
    }

}
