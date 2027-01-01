//
//  CategoryDuplicateRepair.swift
//  Holo
//
//  存量重复预设/系统分类安全合并引擎。
//
//  适用场景：
//  - 历史版本在重装或多设备首启时以随机 UUID 种下多套预设/系统分类，
//    iCloud 同步合并后呈现为两套及以上同名分类树；
//  - 新旧版本混用时出现「旧随机 UUID + 新固定 UUID」并存。
//
//  安全红线（对抗性审查定稿）：
//  1. 严格限定范围：仅处理活着的预设/系统分类（isDefault || isSystem），
//     纯用户自建分类绝不静默合并；
//  2. 双端确定性防互删：必须组内全员建立云端 recordName 且互异，
//     只按 recordName 字典序升序选唯一保留项（严禁按本地动态账单数裁决）；
//  3. 跨语言同父级对齐：通过 FinanceSeedIdentity 双语词表还原规范语义键，
//     先合并一级并汇聚子分类，再严格在同 parentId 下合并二级（绝不跨父级）；
//  4. 属性择优继承：保留项若为默认外观/排序而淘汰项被用户修改过，自动继承；
//  5. 全量外键原子改挂：交易（含回收站软删）、子分类 parentId、分类预算、
//     固定支出（SpendingProject）、收据明细（TransactionLineItem）同事务改挂；
//     两边同账户同周期存在不同金额的活着预算时保守跳过该组，绝不丢预算。
//

import CoreData
import Foundation

nonisolated enum CategoryDuplicateRepair {

    struct Result {
        var removedPrimary = 0
        var removedSecondary = 0
        var mergedGroups = 0
        var remappedTransactions = 0
        var remappedChildren = 0
        var remappedBudgets = 0
        var remappedProjects = 0
        var remappedLineItems = 0
        var conflictingGroups = 0
        var deferredGroups = 0

        var totalRemoved: Int { removedPrimary + removedSecondary }
    }

    // MARK: - 一次性安心轻提示状态（供财务/分类管理页展示）

    private static let noticeCountKey = "holo.category.duplicate.merge.notice.count.v1"

    static func recordPendingMergeNotice(mergedGroups: Int, defaults: UserDefaults = .standard) {
        guard mergedGroups > 0 else { return }
        let current = defaults.integer(forKey: noticeCountKey)
        defaults.set(current + mergedGroups, forKey: noticeCountKey)
    }

    static func pendingMergeNoticeCount(defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: noticeCountKey)
    }

    static func consumePendingMergeNotice(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: noticeCountKey)
    }

    // MARK: - 主入口

    static func repair(
        in context: NSManagedObjectContext,
        recordName: (NSManagedObjectID) -> String?
    ) throws -> Result {
        guard !context.hasChanges else { return Result(deferredGroups: 1) }
        guard NSEntityDescription.entity(forEntityName: "Category", in: context) != nil else {
            return Result()
        }

        let categoryRequest = NSFetchRequest<Category>(entityName: "Category")
        categoryRequest.returnsObjectsAsFaults = false
        let allCategories = try context.fetch(categoryRequest)
        guard allCategories.count > 1 else { return Result() }

        let references = try ReferenceIndex.load(in: context)
        var result = Result()
        var deletedObjectIDs = Set<NSManagedObjectID>()

        // ━━━━━━━━━━ Phase 1：合并重复的预设/系统一级分类 ━━━━━━━━━━
        struct PrimaryGroupKey: Hashable {
            let typeRaw: String
            let semanticKey: String
        }

        var primaryGroups: [PrimaryGroupKey: [Category]] = [:]
        for cat in allCategories where cat.parentId == nil && cat.deletedAt == nil {
            guard cat.isDefault || cat.isSystem else { continue }
            guard let semanticKey = primarySemanticKey(for: cat) else { continue }
            primaryGroups[PrimaryGroupKey(typeRaw: cat.type, semanticKey: semanticKey), default: []].append(cat)
        }

        for (groupKey, group) in primaryGroups where group.count > 1 {
            guard let sorted = resolveDeterministicOrder(group, recordName: recordName) else {
                result.deferredGroups += 1
                continue
            }
            let survivor = sorted[0]
            let duplicates = Array(sorted.dropFirst())

            // 预算真冲突预检：同账户同周期不同金额 → 保守跳过整组
            if duplicates.contains(where: { references.hasConflictingActiveBudget(from: $0.id, to: survivor.id) }) {
                result.conflictingGroups += 1
                continue
            }

            let appearance = FinanceSeedIdentity.defaultAppearance(forPrimaryKey: groupKey.semanticKey)
            for duplicate in duplicates {
                inheritCustomizedAppearance(from: duplicate, to: survivor, defaultAppearance: appearance)
                // 把淘汰一级名下的所有二级分类（含用户自建、软删）改挂到保留一级
                for child in allCategories where child.parentId == duplicate.id && !deletedObjectIDs.contains(child.objectID) {
                    child.parentId = survivor.id
                    result.remappedChildren += 1
                }
                let counts = references.reassignAllReferences(from: duplicate, to: survivor, in: context)
                result.remappedTransactions += counts.transactions
                result.remappedBudgets += counts.budgets
                result.remappedProjects += counts.projects
                result.remappedLineItems += counts.lineItems

                context.delete(duplicate)
                deletedObjectIDs.insert(duplicate.objectID)
                result.removedPrimary += 1
            }
            result.mergedGroups += 1
        }

        // 建立最新父级映射（Phase 1 已将所有子分类 parentId 汇聚到唯一保留一级）
        var primaryByID: [UUID: Category] = [:]
        for cat in allCategories where cat.parentId == nil && !deletedObjectIDs.contains(cat.objectID) {
            if primaryByID[cat.id] == nil || cat.deletedAt == nil {
                primaryByID[cat.id] = cat
            }
        }

        // ━━━━━━━━━━ Phase 2：合并同一父级下的重复预设/系统二级分类 ━━━━━━━━━━
        struct SubGroupKey: Hashable {
            let typeRaw: String
            let parentID: UUID
            let semanticKey: String
        }

        var subGroups: [SubGroupKey: [Category]] = [:]
        for cat in allCategories where cat.parentId != nil && cat.deletedAt == nil && !deletedObjectIDs.contains(cat.objectID) {
            guard cat.isDefault || cat.isSystem else { continue }
            guard let parentID = cat.parentId else { continue }
            guard let semanticKey = subSemanticKey(for: cat, parent: primaryByID[parentID]) else { continue }
            subGroups[SubGroupKey(typeRaw: cat.type, parentID: parentID, semanticKey: semanticKey), default: []].append(cat)
        }

        for (groupKey, group) in subGroups where group.count > 1 {
            guard let sorted = resolveDeterministicOrder(group, recordName: recordName) else {
                result.deferredGroups += 1
                continue
            }
            let survivor = sorted[0]
            let duplicates = Array(sorted.dropFirst())

            if duplicates.contains(where: { references.hasConflictingActiveBudget(from: $0.id, to: survivor.id) }) {
                result.conflictingGroups += 1
                continue
            }

            let appearance = FinanceSeedIdentity.defaultAppearance(forSubKey: groupKey.semanticKey)
            for duplicate in duplicates {
                inheritCustomizedAppearance(from: duplicate, to: survivor, defaultAppearance: appearance)
                let counts = references.reassignAllReferences(from: duplicate, to: survivor, in: context)
                result.remappedTransactions += counts.transactions
                result.remappedBudgets += counts.budgets
                result.remappedProjects += counts.projects
                result.remappedLineItems += counts.lineItems

                context.delete(duplicate)
                deletedObjectIDs.insert(duplicate.objectID)
                result.removedSecondary += 1
            }
            result.mergedGroups += 1
        }

        if result.totalRemoved > 0 {
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
        }
        return result
    }

    // MARK: - 共享工具（供 SeedRevivalRepair 复用）

    /// 按云端 recordName 字典序做确定性排序；若任一行尚无同步身份或记录名重复则返回 nil 延迟处理。
    static func resolveDeterministicOrder(
        _ group: [Category],
        recordName: (NSManagedObjectID) -> String?
    ) -> [Category]? {
        let named = group.compactMap { row -> (Category, String)? in
            guard let name = recordName(row.objectID), !name.isEmpty else { return nil }
            return (row, name)
        }
        guard named.count == group.count, Set(named.map(\.1)).count == group.count else {
            return nil
        }
        return named.sorted { $0.1 < $1.1 }.map(\.0)
    }

    static func primarySemanticKey(for category: Category) -> String? {
        if category.isSystem,
           let sysKey = FinanceSeedIdentity.systemCanonicalKey(
               typeRaw: category.type, isPrimary: true, name: category.name
           ) {
            return sysKey
        }
        return FinanceSeedIdentity.primaryCanonicalKey(typeRaw: category.type, name: category.name)
    }

    static func subSemanticKey(for category: Category, parent: Category?) -> String? {
        if category.isSystem,
           let sysKey = FinanceSeedIdentity.systemCanonicalKey(
               typeRaw: category.type, isPrimary: false, name: category.name
           ) {
            return sysKey
        }
        guard let parent,
              let parentKey = FinanceSeedIdentity.primaryCanonicalKey(
                  typeRaw: parent.type, name: parent.name
              ) else {
            return nil
        }
        return FinanceSeedIdentity.subCanonicalKey(
            typeRaw: category.type,
            primaryKey: parentKey,
            name: category.name
        )
    }

    /// 属性择优继承：保留项若仍为默认外观/排序而淘汰项被用户个性化改过，则继承用户定制值。
    static func inheritCustomizedAppearance(
        from source: Category,
        to target: Category,
        defaultAppearance: FinanceSeedIdentity.DefaultAppearance?
    ) {
        guard let appearance = defaultAppearance else { return }

        let targetHasDefaultIcon = appearance.defaultIcons.contains(target.icon)
        let sourceHasCustomIcon = !source.icon.isEmpty && !appearance.defaultIcons.contains(source.icon)
        if targetHasDefaultIcon && sourceHasCustomIcon {
            target.icon = source.icon
        }

        let targetColorNorm = target.color.uppercased()
        let sourceColorNorm = source.color.uppercased()
        let targetResolvedNorm = HoloEntityPalette.resolvedCategoryHex(targetColorNorm, isDefaultOrSystem: true).uppercased()
        let sourceResolvedNorm = HoloEntityPalette.resolvedCategoryHex(sourceColorNorm, isDefaultOrSystem: true).uppercased()
        let targetHasDefaultColor = targetColorNorm == appearance.defaultColorHex || targetResolvedNorm == appearance.defaultColorHex
        let sourceHasCustomColor = sourceColorNorm != appearance.defaultColorHex && sourceResolvedNorm != appearance.defaultColorHex
        if targetHasDefaultColor && sourceHasCustomColor {
            target.color = source.color
        }

        if target.sortOrder == appearance.defaultSortOrder && source.sortOrder != appearance.defaultSortOrder {
            target.sortOrder = source.sortOrder
        }
    }

    // MARK: - 分类外键全量索引与原子改挂

    struct ReassignCounts {
        var transactions = 0
        var budgets = 0
        var projects = 0
        var lineItems = 0
    }

    final class ReferenceIndex {
        private var budgetsByCategoryID: [UUID: [Budget]] = [:]
        private var projectsByCategoryID: [UUID: [NSManagedObject]] = [:]
        private var lineItemsByCategoryID: [UUID: [NSManagedObject]] = [:]
        private var transactionsByCategoryObjectID: [NSManagedObjectID: [Transaction]] = [:]

        static func load(in context: NSManagedObjectContext) throws -> ReferenceIndex {
            let index = ReferenceIndex()

            if NSEntityDescription.entity(forEntityName: "Transaction", in: context) != nil {
                let req = NSFetchRequest<Transaction>(entityName: "Transaction")
                req.returnsObjectsAsFaults = false
                for tx in try context.fetch(req) {
                    if let cat = tx.category {
                        index.transactionsByCategoryObjectID[cat.objectID, default: []].append(tx)
                    }
                }
            }

            if NSEntityDescription.entity(forEntityName: "Budget", in: context) != nil {
                let req = NSFetchRequest<Budget>(entityName: "Budget")
                req.returnsObjectsAsFaults = false
                for budget in try context.fetch(req) {
                    if let cid = budget.categoryId {
                        index.budgetsByCategoryID[cid, default: []].append(budget)
                    }
                }
            }

            if NSEntityDescription.entity(forEntityName: "SpendingProject", in: context) != nil {
                let req = NSFetchRequest<NSManagedObject>(entityName: "SpendingProject")
                req.returnsObjectsAsFaults = false
                for project in try context.fetch(req) {
                    if let cid = project.value(forKey: "categoryId") as? UUID {
                        index.projectsByCategoryID[cid, default: []].append(project)
                    }
                }
            }

            if NSEntityDescription.entity(forEntityName: "TransactionLineItem", in: context) != nil {
                let req = NSFetchRequest<NSManagedObject>(entityName: "TransactionLineItem")
                req.returnsObjectsAsFaults = false
                for item in try context.fetch(req) {
                    if let cid = item.value(forKey: "categoryId") as? UUID {
                        index.lineItemsByCategoryID[cid, default: []].append(item)
                    }
                }
            }

            return index
        }

        func hasAnyReference(category: Category) -> Bool {
            if !(transactionsByCategoryObjectID[category.objectID]?.isEmpty ?? true) { return true }
            if !(budgetsByCategoryID[category.id]?.isEmpty ?? true) { return true }
            if !(projectsByCategoryID[category.id]?.isEmpty ?? true) { return true }
            if !(lineItemsByCategoryID[category.id]?.isEmpty ?? true) { return true }
            return false
        }

        /// 两边同账户同周期都有活着的预算且金额不同 → 真预算冲突
        func hasConflictingActiveBudget(from sourceID: UUID, to targetID: UUID) -> Bool {
            guard sourceID != targetID else { return false }
            let sourceBudgets = (budgetsByCategoryID[sourceID] ?? []).filter { $0.deletedAt == nil }
            guard !sourceBudgets.isEmpty else { return false }
            let targetBudgets = (budgetsByCategoryID[targetID] ?? []).filter { $0.deletedAt == nil }
            guard !targetBudgets.isEmpty else { return false }

            struct BudgetSlot: Hashable {
                let accountId: UUID
                let period: String
            }
            var targetBySlot: [BudgetSlot: [Budget]] = [:]
            for b in targetBudgets {
                targetBySlot[BudgetSlot(accountId: b.accountId, period: b.period), default: []].append(b)
            }
            for sb in sourceBudgets {
                let slot = BudgetSlot(accountId: sb.accountId, period: sb.period)
                if let matches = targetBySlot[slot],
                   matches.contains(where: { $0.amount != sb.amount }) {
                    return true
                }
            }
            return false
        }

        func reassignAllReferences(
            from source: Category,
            to target: Category,
            in context: NSManagedObjectContext
        ) -> ReassignCounts {
            var counts = ReassignCounts()

            // 1. 交易（含正常与回收站软删）
            if let txs = transactionsByCategoryObjectID.removeValue(forKey: source.objectID) {
                for tx in txs {
                    tx.category = target
                    counts.transactions += 1
                }
                transactionsByCategoryObjectID[target.objectID, default: []].append(contentsOf: txs)
            }

            guard source.id != target.id else { return counts }

            // 2. 预算（无冲突前置下：同槽同金额删冗余，其余改挂）
            if let sourceBudgets = budgetsByCategoryID.removeValue(forKey: source.id) {
                struct BudgetSlot: Hashable {
                    let accountId: UUID
                    let period: String
                }
                let existingTargetSlots = Set(
                    (budgetsByCategoryID[target.id] ?? [])
                        .filter { $0.deletedAt == nil }
                        .map { BudgetSlot(accountId: $0.accountId, period: $0.period) }
                )
                for budget in sourceBudgets {
                    let slot = BudgetSlot(accountId: budget.accountId, period: budget.period)
                    if budget.deletedAt == nil && existingTargetSlots.contains(slot) {
                        context.delete(budget)
                    } else {
                        budget.categoryId = target.id
                        budgetsByCategoryID[target.id, default: []].append(budget)
                        counts.budgets += 1
                    }
                }
            }

            // 3. 固定支出 / 支出项目
            if let projects = projectsByCategoryID.removeValue(forKey: source.id) {
                for project in projects {
                    project.setValue(target.id, forKey: "categoryId")
                    counts.projects += 1
                }
                projectsByCategoryID[target.id, default: []].append(contentsOf: projects)
            }

            // 4. 购物小账明细行
            if let lineItems = lineItemsByCategoryID.removeValue(forKey: source.id) {
                for item in lineItems {
                    item.setValue(target.id, forKey: "categoryId")
                    counts.lineItems += 1
                }
                lineItemsByCategoryID[target.id, default: []].append(contentsOf: lineItems)
            }

            return counts
        }
    }
}
