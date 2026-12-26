//
//  CategoryLearningStore.swift
//  Holo
//
//  分类学习存储层：内存缓存 + CloudKit 同步实体
//  对外保持 CategoryLearnedMapping 同步 API 不变；
//  写路径「先更新缓存、再异步落库」，读路径永远走缓存（启动时全量 hydrate 一次）。
//  云端变更（重装恢复/多设备）落地后自动回流缓存。
//

import Foundation
import CoreData
import os.log

/// 分类学习存储仓库
/// 线程安全：NSLock 保护内存缓存；CoreData 读写走独占 background context。
nonisolated final class CategoryLearningStore: @unchecked Sendable {

    static let shared = CategoryLearningStore()

    private let logger = Logger(subsystem: "com.holo.app", category: "CategoryLearningStore")

    private let lock = NSLock()
    /// 精确映射缓存：与历史 UserDefaults 结构一致（key: type|primary|candidate → value: primary|sub）
    nonisolated(unsafe) private var mappingsCache: [String: String] = [:]
    /// 归纳规则缓存
    nonisolated(unsafe) private var rulesCache: [CategoryLearnedMapping.InductionRule] = []

    private let context: NSManagedObjectContext

    private var remoteChangeObserver: NSObjectProtocol?
    /// UserDefaults → 同步实体的迁移标记（迁移成功后落 UserDefaults，防止重复搬运）
    private static let legacyMigrationDoneKey = "categoryLearningCloudMigrationDone"

    private init() {
        let ctx = CoreDataStack.shared.persistentContainer.newBackgroundContext()
        ctx.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        context = ctx
    }

    // MARK: - 启动装配

    /// 启动装配：hydrate 缓存 + 存量 UserDefaults 迁移 + 云端变更监听（均幂等，可重复调用）
    func bootstrap() async {
        await CoreDataStack.shared.waitUntilReady()
        hydrateFromStore()
        migrateLegacyUserDefaults()
        observeRemoteChanges()
    }

    /// 持久库尚未挂载（如冷启动极早期、恢复模式或测试进程尚未加载真库）时跳过后台落库，
    /// 避免向空 coordinator 调用 save() 抛出未捕获 ObjC NSInternalInconsistencyException 闪退。
    private var hasPersistentStores: Bool {
        !(context.persistentStoreCoordinator?.persistentStores.isEmpty ?? true)
    }

    /// 全量拉取同步实体覆盖缓存。
    /// 写路径总是「先落库再 hydrate 覆盖」或「先改缓存再落库」，fetch 结果即最新真相，直接覆盖安全。
    private func hydrateFromStore() {
        context.perform { [weak self] in
            guard let self, self.hasPersistentStores else { return }
            let mappingRows = (try? self.context.fetch(CategoryMappingRecordEntity.fetchRequest())) ?? []
            let ruleRows = (try? self.context.fetch(CategoryInductionRuleEntity.fetchRequest())) ?? []

            var mappings: [String: String] = [:]
            mappings.reserveCapacity(mappingRows.count)
            for row in mappingRows where !row.mappingKey.isEmpty {
                mappings[row.mappingKey] = "\(row.targetPrimary)|\(row.targetSub)"
            }
            let rules = ruleRows.compactMap { CategoryLearningStore.rule(from: $0) }

            self.lock.lock()
            self.mappingsCache = mappings
            self.rulesCache = rules
            self.lock.unlock()
        }
    }

    /// 监听持久层远端变更（iCloud 恢复/多设备同步落地），防抖后回流缓存
    private func observeRemoteChanges() {
        guard remoteChangeObserver == nil else { return }
        remoteChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange,
            object: CoreDataStack.shared.persistentContainer.persistentStoreCoordinator,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.rehydrateDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.hydrateFromStore()
            }
            self.rehydrateDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
        }
    }

    nonisolated(unsafe) private var rehydrateDebounce: DispatchWorkItem?

    // MARK: - 缓存读取

    func cachedMappings() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return mappingsCache
    }

    func cachedRules() -> [CategoryLearnedMapping.InductionRule] {
        lock.lock()
        defer { lock.unlock() }
        return rulesCache
    }

    // MARK: - 精确映射写入

    /// upsert 一批精确映射（key/value 为历史 UserDefaults 原始格式）
    func upsertMappings(_ entries: [String: String]) {
        guard !entries.isEmpty else { return }

        lock.lock()
        for (key, value) in entries {
            mappingsCache[key] = value
        }
        lock.unlock()

        let keys = Array(entries.keys)
        context.perform { [weak self] in
            guard let self, self.hasPersistentStores else { return }
            let request = CategoryMappingRecordEntity.fetchRequest()
            request.predicate = NSPredicate(format: "mappingKey IN %@", keys)
            let existing = (try? self.context.fetch(request)) ?? []
            // CloudKit 同步实体无唯一约束，双设备可产生同 mappingKey 多行；只保留最早一行，防重复键崩溃
            var existingByKey: [String: CategoryMappingRecordEntity] = [:]
            for row in existing {
                if let current = existingByKey[row.mappingKey] {
                    if row.updatedAt < current.updatedAt { existingByKey[row.mappingKey] = row }
                } else {
                    existingByKey[row.mappingKey] = row
                }
            }

            let now = Date()
            var changed = false
            for (key, value) in entries {
                // 解析字段仅用于展示；原始 key/value 保持历史格式
                let keyParts = key.components(separatedBy: "|")
                let valueParts = value.components(separatedBy: "|")
                guard keyParts.count == 3, valueParts.count == 2 else { continue }

                if let row = existingByKey[key] {
                    guard row.targetPrimary != valueParts[0] || row.targetSub != valueParts[1] else { continue }
                    row.targetPrimary = valueParts[0]
                    row.targetSub = valueParts[1]
                    row.updatedAt = now
                } else {
                    let row = CategoryMappingRecordEntity(context: self.context)
                    row.mappingKey = key
                    row.transactionType = keyParts[0]
                    row.primaryCategory = keyParts[1]
                    row.candidate = keyParts[2]
                    row.targetPrimary = valueParts[0]
                    row.targetSub = valueParts[1]
                    row.updatedAt = now
                }
                changed = true
            }
            if changed {
                try? self.context.save()
            }
        }
    }

    func removeMapping(key: String) {
        lock.lock()
        mappingsCache.removeValue(forKey: key)
        lock.unlock()

        context.perform { [weak self] in
            guard let self, self.hasPersistentStores else { return }
            let request = CategoryMappingRecordEntity.fetchRequest()
            request.predicate = NSPredicate(format: "mappingKey == %@", key)
            for row in (try? self.context.fetch(request)) ?? [] {
                self.context.delete(row)
            }
            if self.context.hasChanges {
                try? self.context.save()
            }
        }
    }

    func removeAllMappings() {
        lock.lock()
        mappingsCache.removeAll()
        lock.unlock()

        context.perform { [weak self] in
            guard let self, self.hasPersistentStores else { return }
            for row in (try? self.context.fetch(CategoryMappingRecordEntity.fetchRequest())) ?? [] {
                self.context.delete(row)
            }
            if self.context.hasChanges {
                try? self.context.save()
            }
        }
    }

    // MARK: - 归纳规则写入

    func upsertRule(_ rule: CategoryLearnedMapping.InductionRule) {
        let ruleKey = Self.ruleKey(for: rule)

        lock.lock()
        // 同一 pattern + matchType + transactionType 只保留最新目标分类，避免冲突规则并存
        rulesCache.removeAll {
            $0.pattern == rule.pattern &&
            $0.matchType == rule.matchType &&
            $0.transactionType == rule.transactionType
        }
        rulesCache.append(rule)
        lock.unlock()

        context.perform { [weak self] in
            guard let self, self.hasPersistentStores else { return }
            let request = CategoryInductionRuleEntity.fetchRequest()
            request.predicate = NSPredicate(
                format: "pattern == %@ AND matchType == %@ AND transactionType == %@",
                rule.pattern, rule.matchType.rawValue, rule.transactionType
            )
            let existingRows = (try? self.context.fetch(request)) ?? []
            let kept = existingRows.first
            if existingRows.count > 1 {
                for extra in existingRows.dropFirst() {
                    self.context.delete(extra)
                }
            }

            let row = kept ?? CategoryInductionRuleEntity(context: self.context)
            row.ruleKey = ruleKey
            if kept == nil {
                row.createdAt = rule.createdAt
            }
            row.pattern = rule.pattern
            row.matchType = rule.matchType.rawValue
            row.transactionType = rule.transactionType
            row.targetPrimary = rule.targetPrimary
            row.targetSub = rule.targetSub
            row.sampleCount = Int64(rule.sampleCount)
            row.updatedAt = Date()
            try? self.context.save()
        }
    }

    func removeAllRules() {
        lock.lock()
        rulesCache.removeAll()
        lock.unlock()

        context.perform { [weak self] in
            guard let self, self.hasPersistentStores else { return }
            for row in (try? self.context.fetch(CategoryInductionRuleEntity.fetchRequest())) ?? [] {
                self.context.delete(row)
            }
            if self.context.hasChanges {
                try? self.context.save()
            }
        }
    }

    /// 删除一条归纳规则（按规则内容定位，替代历史按索引删除——同步场景索引会漂移）
    func removeRule(matching rule: CategoryLearnedMapping.InductionRule) {
        let ruleKey = Self.ruleKey(for: rule)

        lock.lock()
        rulesCache.removeAll { Self.ruleKey(for: $0) == ruleKey }
        lock.unlock()

        context.perform { [weak self] in
            guard let self, self.hasPersistentStores else { return }
            let request = CategoryInductionRuleEntity.fetchRequest()
            request.predicate = NSPredicate(format: "ruleKey == %@", ruleKey)
            for row in (try? self.context.fetch(request)) ?? [] {
                self.context.delete(row)
            }
            if self.context.hasChanges {
                try? self.context.save()
            }
        }
    }

    // MARK: - 存量迁移（UserDefaults → 同步实体）

    /// 把 UserDefaults 里的历史学习数据搬进同步实体，搬运成功后删除旧 key。
    /// upsert 幂等，迁移标记防重复搬运。
    private func migrateLegacyUserDefaults() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.legacyMigrationDoneKey) else { return }

        var entries: [String: String] = [:]
        if let data = defaults.data(forKey: "categoryLearnedMappings"),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            entries.merge(decoded) { _, new in new }
        }

        var rules: [CategoryLearnedMapping.InductionRule] = []
        if let data = defaults.data(forKey: "categoryInductionRules"),
           let decoded = try? JSONDecoder().decode([CategoryLearnedMapping.InductionRule].self, from: data) {
            rules = decoded
        }

        guard !entries.isEmpty || !rules.isEmpty else {
            defaults.set(true, forKey: Self.legacyMigrationDoneKey)
            return
        }

        context.perform { [weak self] in
            guard let self, self.hasPersistentStores else { return }

            // 映射：查已有行，仅补缺（云端可能已恢复出部分数据）
            let keys = Array(entries.keys)
            let mappingRequest = CategoryMappingRecordEntity.fetchRequest()
            mappingRequest.predicate = NSPredicate(format: "mappingKey IN %@", keys)
            let existingMappings = (try? self.context.fetch(mappingRequest)) ?? []
            let existingKeys = Set(existingMappings.map(\.mappingKey))

            let now = Date()
            var inserted = 0
            for (key, value) in entries where !existingKeys.contains(key) {
                let keyParts = key.components(separatedBy: "|")
                let valueParts = value.components(separatedBy: "|")
                guard keyParts.count == 3, valueParts.count == 2 else { continue }

                let row = CategoryMappingRecordEntity(context: self.context)
                row.mappingKey = key
                row.transactionType = keyParts[0]
                row.primaryCategory = keyParts[1]
                row.candidate = keyParts[2]
                row.targetPrimary = valueParts[0]
                row.targetSub = valueParts[1]
                row.updatedAt = now
                inserted += 1
            }

            // 规则：按 ruleKey 去重补缺
            let ruleRequest = CategoryInductionRuleEntity.fetchRequest()
            let existingRuleKeys = Set(((try? self.context.fetch(ruleRequest)) ?? []).map(\.ruleKey))
            var insertedRules = 0
            for rule in rules {
                let ruleKey = Self.ruleKey(for: rule)
                guard !existingRuleKeys.contains(ruleKey) else { continue }

                let row = CategoryInductionRuleEntity(context: self.context)
                row.ruleKey = ruleKey
                row.pattern = rule.pattern
                row.matchType = rule.matchType.rawValue
                row.transactionType = rule.transactionType
                row.targetPrimary = rule.targetPrimary
                row.targetSub = rule.targetSub
                row.sampleCount = Int64(rule.sampleCount)
                row.createdAt = rule.createdAt
                row.updatedAt = now
                insertedRules += 1
            }

            do {
                try self.context.save()

                self.lock.lock()
                for (key, value) in entries {
                    self.mappingsCache[key] = value
                }
                let knownRuleKeys = Set(self.rulesCache.map { Self.ruleKey(for: $0) })
                self.rulesCache.append(contentsOf: rules.filter { !knownRuleKeys.contains(Self.ruleKey(for: $0)) })
                self.lock.unlock()

                // 搬运成功：清理 UserDefaults 旧数据（归纳样本/交易候选暂存保留本地）
                let defaults = UserDefaults.standard
                defaults.removeObject(forKey: "categoryLearnedMappings")
                defaults.removeObject(forKey: "categoryInductionRules")
                defaults.set(true, forKey: Self.legacyMigrationDoneKey)
                self.logger.info("学习映射迁移完成：\(inserted) 条映射 + \(insertedRules) 条规则入同步表")
            } catch {
                self.logger.error("学习映射迁移失败，保留 UserDefaults 待重试：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 从交易历史重建（恢复工具）

    /// 扫描历史交易重建学习映射：
    /// 1. AI 创建的交易（优先取交易名称 note，其次取 aiCandidate）→ 用户最终分类；
    /// 2. 手动交易中同一名称连续/重复归入同一分类 ≥ 2 次的稳定商户习惯。
    /// - Returns: 本次重建实际写入的映射条数（排除缓存中已有的）
    @discardableResult
    func rebuildFromTransactions() async -> Int {
        await CoreDataStack.shared.waitUntilReady()

        let existing = cachedMappings()

        let entries: [String: String] = await withCheckedContinuation { continuation in
            context.perform { [weak self] in
                guard let self, self.hasPersistentStores else {
                    continuation.resume(returning: [:])
                    return
                }

                let request = Transaction.fetchRequest()
                request.predicate = NSPredicate(format: "deletedAt == nil")
                request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
                let transactions = (try? self.context.fetch(request)) ?? []

                var entries: [String: String] = [:]
                // 手动交易按 (type|normalizedNote) 统计目标分类出现频次
                var manualCounts: [String: [String: Int]] = [:]

                for tx in transactions {
                    guard let category = tx.category,
                          ![FinancePendingCategory.currentName, FinancePendingCategory.legacyName].contains(category.name),
                          let names = self.resolveCategoryNames(in: self.context, category: category)
                    else { continue }

                    let subName = names.sub ?? names.primary
                    let value = "\(names.primary)|\(subName)"
                    let trimmedNote = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let trimmedCandidate = tx.aiCandidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    if tx.isAICreated {
                        // 优先用具体交易名称/商户名，其次回退 AI 原始候选词
                        let anchor = !trimmedNote.isEmpty ? trimmedNote : trimmedCandidate
                        let normalized = anchor.lowercased()
                        guard !normalized.isEmpty,
                              normalized != category.name.lowercased(),
                              normalized != subName.lowercased()
                        else { continue }

                        let key = "\(tx.transactionType.rawValue)||\(normalized)"
                        entries[key] = value
                    } else if CategoryLearnedMapping.isEligibleManualAnchor(
                        trimmedNote,
                        categoryName: category.name,
                        subName: subName
                    ) {
                        let key = "\(tx.transactionType.rawValue)||\(trimmedNote.lowercased())"
                        manualCounts[key, default: [:]][value, default: 0] += 1
                    }
                }

                // 手动交易中同一名称归入同一分类 ≥ 2 次且占主导的习惯，一并沉淀
                for (key, targetCounts) in manualCounts where entries[key] == nil {
                    guard let best = targetCounts.max(by: { $0.value < $1.value }),
                          best.value >= CategoryLearnedMapping.manualRepeatThreshold else { continue }
                    let total = targetCounts.values.reduce(0, +)
                    if best.value * 2 >= total {
                        entries[key] = best.key
                    }
                }

                continuation.resume(returning: entries)
            }
        }

        let fresh = entries.filter { existing[$0.key] == nil }
        if !fresh.isEmpty {
            upsertMappings(fresh)
        }
        return fresh.count
    }

    /// 检查某手动交易的名称在历史中是否已稳定归入同一分类（≥ 2 次），满足则自动沉淀学习映射
    func recordManualHabitIfQualified(
        note: String,
        type: TransactionType,
        targetPrimary: String,
        targetSub: String
    ) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CategoryLearnedMapping.isEligibleManualAnchor(
            trimmed,
            categoryName: targetPrimary,
            subName: targetSub
        ) else { return }

        let targetValue = "\(targetPrimary)|\(targetSub)"
        let normalized = trimmed.lowercased()
        let key = "\(type.rawValue)||\(normalized)"

        // 已精确映射到同一目标，直接跳过
        if cachedMappings()[key] == targetValue { return }

        context.perform { [weak self] in
            guard let self, self.hasPersistentStores else { return }
            let request = Transaction.fetchRequest()
            request.predicate = NSPredicate(
                format: "deletedAt == nil AND type == %@ AND note != nil",
                type.rawValue
            )
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            let rows = (try? self.context.fetch(request)) ?? []

            var sameNoteCount = 0
            var sameTargetCount = 0
            for row in rows {
                let rowNote = row.note?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                guard rowNote == normalized else { continue }
                guard let category = row.category,
                      ![FinancePendingCategory.currentName, FinancePendingCategory.legacyName].contains(category.name),
                      let names = self.resolveCategoryNames(in: self.context, category: category)
                else { continue }

                sameNoteCount += 1
                let rowSub = names.sub ?? names.primary
                if names.primary == targetPrimary && rowSub == targetSub {
                    sameTargetCount += 1
                }
                if sameNoteCount >= 5 { break }
            }

            // 最近同名称记录中，目标分类出现 ≥ 2 次且占半数以上 → 自动沉淀为分类记忆
            if sameTargetCount >= CategoryLearnedMapping.manualRepeatThreshold,
               sameTargetCount * 2 >= sameNoteCount {
                self.upsertMappings([key: targetValue])
                self.logger.info("手动习惯自动学习：\(trimmed) → \(targetPrimary)/\(targetSub)（命中 \(sameTargetCount)/\(sameNoteCount) 次）")
            }
        }
    }

    /// 在指定上下文内解析分类层级名（一级返回 primary；二级查父级补 primary）
    private func resolveCategoryNames(
        in context: NSManagedObjectContext,
        category: Category
    ) -> (primary: String, sub: String?)? {
        guard let parent = category.parentId else {
            return (category.name, nil)
        }
        let request = Category.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", parent as CVarArg)
        let parentName = (try? context.fetch(request))?.first?.name ?? ""
        guard !parentName.isEmpty else { return nil }
        return (parentName, category.name)
    }

    // MARK: - 转换

    private static func ruleKey(for rule: CategoryLearnedMapping.InductionRule) -> String {
        [
            rule.pattern,
            rule.matchType.rawValue,
            rule.transactionType,
            rule.targetPrimary,
            rule.targetSub
        ].joined(separator: "\u{1F}")
    }

    private static func rule(from row: CategoryInductionRuleEntity) -> CategoryLearnedMapping.InductionRule? {
        guard let matchType = CategoryLearnedMapping.MatchType(rawValue: row.matchType),
              let type = TransactionType(rawValue: row.transactionType) else { return nil }
        return CategoryLearnedMapping.InductionRule(
            pattern: row.pattern,
            matchType: matchType,
            targetPrimary: row.targetPrimary,
            targetSub: row.targetSub,
            transactionType: type.rawValue,
            sampleCount: Int(row.sampleCount),
            createdAt: row.createdAt
        )
    }
}
