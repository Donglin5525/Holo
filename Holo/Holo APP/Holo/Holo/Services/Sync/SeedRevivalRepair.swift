//
//  SeedRevivalRepair.swift
//  Holo
//
//  修复「卸载重装/新设备首启后误种的默认账户、欢迎笔记、默认分类复活或重复」。
//
//  原理：种子逻辑只凭「本地为空」判断新用户，而重装后 iCloud 恢复的数据要到
//  启动后数分钟才落地，期间老用户被误判为新用户、默认数据被重铺一遍。其中
//  「用户删过的默认项」云端没有对应行，去重合并挤不掉它，于是复活。
//
//  判定铁证：
//  1. 账户/想法：云端回流行的 createdAt 早于本次种子时刻；
//  2. 分类：种下时记录永久 objectID URI 到本机 UserDefaults（freshCategoryURIs）；
//     当老用户铁证成立且云端已回流非 fresh 的预设/系统分类时，本地抢跑种下的
//     fresh 分类安全让位：有云端对应活分类则改挂零星引用后删除，云端已软删或
//     彻底删除且本地零引用则直接删除（守住「用户删过的预设不得复活」红线）。
//     真新用户手动新建自定义分类（isDefault == false）绝不触发老用户铁证。
//

import CoreData
import Foundation
import OSLog

nonisolated enum SeedRevivalRepair {

    private static let seedTimestampKey = "holo.seed.revival.timestamp.v1"
    private static let freshCategoryURIsKey = "holo.seed.revival.freshCategoryURIs.v1"
    /// 未编辑判定容差：种子行创建时 createdAt 与 updatedAt 几乎同刻
    private static let freshEditTolerance: TimeInterval = 60

    private static let logger = Logger(subsystem: "com.holo.app", category: "SeedRevivalRepair")

    /// 种子函数真正创建了默认数据时记录时刻；多次种子取最早，
    /// 保证所有种子行的 createdAt 都不早于该时刻（铁证判定不误伤）
    static func recordSeedMoment(defaults: UserDefaults = .standard) {
        let now = Date()
        if let existing = defaults.object(forKey: seedTimestampKey) as? Date, existing < now {
            return
        }
        defaults.set(now, forKey: seedTimestampKey)
    }

    /// 分类种子 save 成功后调用，登记本次安装新种分类的永久 objectID URI。
    static func recordFreshSeededCategories(
        _ objectIDs: [NSManagedObjectID],
        defaults: UserDefaults = .standard
    ) {
        let uris = objectIDs
            .filter { !$0.isTemporaryID }
            .map { $0.uriRepresentation().absoluteString }
        guard !uris.isEmpty else { return }
        var existing = Set(defaults.stringArray(forKey: freshCategoryURIsKey) ?? [])
        existing.formUnion(uris)
        defaults.set(Array(existing), forKey: freshCategoryURIsKey)
    }

    /// 测试清理用
    static func clearRecordedState(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: seedTimestampKey)
        defaults.removeObject(forKey: freshCategoryURIsKey)
    }

    /// 云同步远端变更防抖后调用；幂等，无铁证时零写入
    static func repairIfNeeded(
        context: NSManagedObjectContext,
        defaults: UserDefaults = .standard
    ) {
        guard let seedMoment = defaults.object(forKey: seedTimestampKey) as? Date else {
            return
        }

        let accountRequest = Account.fetchRequest()
        accountRequest.predicate = NSPredicate(format: "deletedAt == nil")
        let accounts = (try? context.fetch(accountRequest)) ?? []

        // 铁证 1：存在创建时间早于本次种子时刻的账户行 = iCloud 已把卸载前的数据带回来
        let hasPreexistingAccount = accounts.contains { $0.createdAt < seedMoment }

        // 铁证 2：欢迎笔记铁证独立判定（Thought 有 createdAt）
        let thoughtRequest = Thought.fetchRequest()
        thoughtRequest.predicate = NSPredicate(format: "createdAt < %@", seedMoment as NSDate)
        thoughtRequest.fetchLimit = 1
        let hasPreexistingThought = ((try? context.count(for: thoughtRequest)) ?? 0) > 0

        let freshCategoryURIs = Set(defaults.stringArray(forKey: freshCategoryURIsKey) ?? [])

        var changed = false

        // ━━━━━━━━━━ 1. 误种默认账户清理 ━━━━━━━━━━
        if hasPreexistingAccount {
            let budgets = (try? context.fetch(Budget.fetchRequest())) ?? []
            let projects = (try? context.fetch(NSFetchRequest<SpendingProject>(entityName: "SpendingProject"))) ?? []
            let budgetAccountRefs = Set(budgets.map(\.accountId))
            let projectAccountRefs = Set(projects.compactMap(\.accountId))

            let keepNames = Set(Account.defaultAccounts.map(\.name))
            for account in accounts {
                let isFreshSeed = account.createdAt >= seedMoment
                    && account.updatedAt.timeIntervalSince(account.createdAt) <= freshEditTolerance
                guard isFreshSeed,
                      keepNames.contains(account.name),
                      !account.isDefault,
                      (account.transactions ?? []).isEmpty,
                      !budgetAccountRefs.contains(account.id),
                      !projectAccountRefs.contains(account.id)
                else { continue }
                logger.info("清除误种账户：\(account.name, privacy: .public)")
                context.delete(account)
                changed = true
            }
        }

        // ━━━━━━━━━━ 2. 误种默认分类精准让位 ━━━━━━━━━━
        if !freshCategoryURIs.isEmpty {
            let categoryChanged = repairFreshSeededCategories(
                freshURIs: freshCategoryURIs,
                hasOtherPreexistingProof: hasPreexistingAccount || hasPreexistingThought,
                context: context,
                defaults: defaults
            )
            if categoryChanged { changed = true }
        }

        // ━━━━━━━━━━ 3. 误种欢迎笔记清理 ━━━━━━━━━━
        if hasPreexistingThought {
            let noteRequest = Thought.fetchRequest()
            noteRequest.predicate = NSPredicate(
                format: "id == %@",
                WelcomeNoteSeed.noteId as CVarArg
            )
            for thought in (try? context.fetch(noteRequest)) ?? [] {
                let isFreshSeed = thought.createdAt >= seedMoment
                    && thought.updatedAt.timeIntervalSince(thought.createdAt) <= freshEditTolerance
                guard isFreshSeed else { continue }
                logger.info("清除误种欢迎笔记")
                context.delete(thought)
                changed = true
            }
        }

        if changed {
            try? context.save()
        }
    }

    // MARK: - 分类让位清理实现

    private static func repairFreshSeededCategories(
        freshURIs: Set<String>,
        hasOtherPreexistingProof: Bool,
        context: NSManagedObjectContext,
        defaults: UserDefaults
    ) -> Bool {
        guard NSEntityDescription.entity(forEntityName: "Category", in: context) != nil else {
            return false
        }
        let request = NSFetchRequest<Category>(entityName: "Category")
        request.returnsObjectsAsFaults = false
        guard let allCategories = try? context.fetch(request), !allCategories.isEmpty else {
            return false
        }

        var freshCategories: [Category] = []
        var preexistingCategories: [Category] = []
        for cat in allCategories {
            let uri = cat.objectID.uriRepresentation().absoluteString
            if freshURIs.contains(uri) {
                freshCategories.append(cat)
            } else {
                preexistingCategories.append(cat)
            }
        }

        guard !freshCategories.isEmpty else {
            defaults.removeObject(forKey: freshCategoryURIsKey)
            return false
        }

        // 铁证 3：云端已回流至少一条「非本次安装种下的预设/系统分类」（含软删）。
        // 真新用户手动新建的自定义分类 isDefault==false && isSystem==false，绝不命中此条件。
        let hasPreexistingDefaultCategory = preexistingCategories.contains { $0.isDefault || $0.isSystem }
        guard hasPreexistingDefaultCategory else {
            // 即使账户/想法先回来了，只要云端分类还没落地，绝不提前清理本地分类，避免出现空分类表。
            _ = hasOtherPreexistingProof
            return false
        }

        guard let references = try? CategoryDuplicateRepair.ReferenceIndex.load(in: context) else {
            return false
        }

        // 建立云端老分类查找表（按 UUID 和按语义键）
        var preexistingByID: [UUID: [Category]] = [:]
        var preexistingPrimaryByKey: [String: Category] = [:]
        var preexistingPrimaryByID: [UUID: Category] = [:]
        for cat in preexistingCategories {
            preexistingByID[cat.id, default: []].append(cat)
            if cat.parentId == nil {
                if preexistingPrimaryByID[cat.id] == nil || cat.deletedAt == nil {
                    preexistingPrimaryByID[cat.id] = cat
                }
                if cat.deletedAt == nil, let pKey = CategoryDuplicateRepair.primarySemanticKey(for: cat) {
                    let compound = "\(cat.type)|\(pKey)"
                    if preexistingPrimaryByKey[compound] == nil {
                        preexistingPrimaryByKey[compound] = cat
                    }
                }
            }
        }

        var preexistingSubByKey: [String: Category] = [:]
        for cat in preexistingCategories where cat.parentId != nil && cat.deletedAt == nil {
            let parent = cat.parentId.flatMap { preexistingPrimaryByID[$0] }
            if let sKey = CategoryDuplicateRepair.subSemanticKey(for: cat, parent: parent) {
                let compound = "\(cat.type)|\(sKey)"
                if preexistingSubByKey[compound] == nil {
                    preexistingSubByKey[compound] = cat
                }
            }
        }

        // 本地 fresh 父级表（用于解析 fresh 二级分类的父级语义键）
        var freshPrimaryByID: [UUID: Category] = [:]
        for cat in freshCategories where cat.parentId == nil {
            freshPrimaryByID[cat.id] = cat
        }

        var removedURIs = Set<String>()
        var changed = false

        // 先处理一级，再处理二级（确保若某 fresh 一级被改挂，其下属二级也能找到对应关系）
        let orderedFresh = freshCategories.sorted { lhs, rhs in
            (lhs.parentId == nil) && (rhs.parentId != nil)
        }

        for fresh in orderedFresh {
            let freshURI = fresh.objectID.uriRepresentation().absoluteString

            // 寻找云端对应的老分类：优先同 UUID（含软删，防固定 UUID 复活），其次同预设语义键（活行）
            let sameIDMatches = preexistingByID[fresh.id] ?? []
            let matchedPreexisting: Category?
            if let liveSameID = sameIDMatches.first(where: { $0.deletedAt == nil }) {
                matchedPreexisting = liveSameID
            } else if let deletedSameID = sameIDMatches.first {
                matchedPreexisting = deletedSameID
            } else if fresh.parentId == nil {
                matchedPreexisting = CategoryDuplicateRepair.primarySemanticKey(for: fresh)
                    .flatMap { preexistingPrimaryByKey["\(fresh.type)|\($0)"] }
            } else {
                let freshParent = fresh.parentId.flatMap { freshPrimaryByID[$0] ?? preexistingPrimaryByID[$0] }
                matchedPreexisting = CategoryDuplicateRepair.subSemanticKey(for: fresh, parent: freshParent)
                    .flatMap { preexistingSubByKey["\(fresh.type)|\($0)"] }
            }

            if let target = matchedPreexisting {
                if target.deletedAt == nil {
                    // 云端老分类活着：检查预算真冲突，无冲突则改挂并让位删除
                    if references.hasConflictingActiveBudget(from: fresh.id, to: target.id) {
                        continue
                    }
                    if fresh.parentId == nil {
                        for child in allCategories where child.parentId == fresh.id && !removedURIs.contains(child.objectID.uriRepresentation().absoluteString) {
                            child.parentId = target.id
                        }
                    }
                    _ = references.reassignAllReferences(from: fresh, to: target, in: context)
                    context.delete(fresh)
                    removedURIs.insert(freshURI)
                    changed = true
                } else {
                    // 云端老分类已被用户删进回收站：本地误种行若无引用则直接清理，绝不复活
                    let hasNonFreshChild = fresh.parentId == nil && preexistingCategories.contains { $0.parentId == fresh.id }
                    guard !hasNonFreshChild && !references.hasAnyReference(category: fresh) else { continue }
                    context.delete(fresh)
                    removedURIs.insert(freshURI)
                    changed = true
                }
            } else {
                // 云端老分类中没有对应项（说明老用户以前删掉了该预设）：零引用直接清理，绝不复活
                let hasNonFreshChild = fresh.parentId == nil && preexistingCategories.contains { $0.parentId == fresh.id }
                guard !hasNonFreshChild && !references.hasAnyReference(category: fresh) else { continue }
                context.delete(fresh)
                removedURIs.insert(freshURI)
                changed = true
            }
        }

        if !removedURIs.isEmpty {
            logger.info("清除重装/跨设备误种分类：\(removedURIs.count, privacy: .public) 条")
            let remaining = freshURIs.subtracting(removedURIs)
            if remaining.isEmpty {
                defaults.removeObject(forKey: freshCategoryURIsKey)
            } else {
                defaults.set(Array(remaining), forKey: freshCategoryURIsKey)
            }
        }

        return changed
    }
}
