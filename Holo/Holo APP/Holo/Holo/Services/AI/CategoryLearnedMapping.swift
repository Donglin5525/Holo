//
//  CategoryLearnedMapping.swift
//  Holo
//
//  用户分类学习机制
//  记录用户确认的分类映射，下次自动匹配
//  支持精确匹配 + LLM 归纳模式匹配
//
//  存储架构（2026-08 起）：
//  - 精确映射 / 归纳规则 → CloudKit 同步实体（卸载重装随 iCloud 恢复），见 CategoryLearningStore
//  - 归纳样本 / 交易候选暂存 → 本地 UserDefaults（滚动原材料/暂态，不同步）
//

import Foundation
import CoreData
import os.log
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 用户分类学习服务
/// 当用户将「待分类」交易改为具体分类时，自动记录映射关系
/// 支持两级匹配：精确匹配 → 归纳模式匹配
enum CategoryLearnedMapping {

    private static let logger = Logger(subsystem: "com.holo.app", category: "CategoryLearnedMapping")

    /// 存储键：type|primary|candidate  →  目标: primaryCategory|subCategory
    /// （历史 UserDefaults key，现仅用于存量迁移读取）
    private static let storageKey = "categoryLearnedMappings"
    /// 旧格式 key 迁移标记
    private static let migrationVersionKey = "categoryLearnedMappingSchemaVersion"

    // MARK: - Display Model

    /// 单条学习映射的展示模型
    struct LearnedMappingEntry: Identifiable {
        /// 原始 UserDefaults key（用于删除定位）
        let id: String
        /// 交易类型
        let type: TransactionType
        /// 原始一级分类（可能为空字符串）
        let primaryCategory: String
        /// 用户原始分类表达
        let candidate: String
        /// 映射目标一级分类
        let targetPrimary: String
        /// 映射目标二级分类
        let targetSub: String
    }

    // MARK: - Public API

    /// 记录一条学习映射
    /// - Parameters:
    ///   - candidate: 用户原始分类表达（如"家政"）
    ///   - type: 交易类型
    ///   - primaryCategory: 原始一级分类（防止同名二级分类跨一级分类串线）
    ///   - targetPrimary: 用户确认的一级分类
    ///   - targetSub: 用户确认的二级分类
    static func record(
        candidate: String,
        type: TransactionType,
        primaryCategory: String = "",
        targetPrimary: String,
        targetSub: String
    ) {
        guard HoloAIModuleSettings.isFinanceAIEnabled else { return }
        let key = makeKey(candidate: candidate, type: type, primaryCategory: primaryCategory)
        let value = "\(targetPrimary)|\(targetSub)"

        CategoryLearningStore.shared.upsertMappings([key: value])

        logger.info("学习映射：\(key) → \(value)")
    }

    /// 手动记账同一名称归入同一分类达到此次数后自动沉淀进记忆
    static let manualRepeatThreshold = 2

    /// 过于宽泛的品类/商户词，禁止作为自动包含（like）兜底，避免误伤同类其他商户
    private static let genericLikeStopwords: Set<String> = [
        "超市", "商店", "便利店", "小卖部", "商城", "购物", "日用", "日用品",
        "餐厅", "饭店", "食堂", "外卖", "快餐", "餐饮", "美食", "小吃",
        "水果", "买菜", "生鲜", "快递", "充值", "缴费", "转账", "红包",
        "打车", "出行", "交通", "停车", "加油", "话费", "电费", "水费",
        "医院", "药店", "理发", "电影", "酒店", "机票", "火车票"
    ]

    /// 自动归纳规则的最低历史纯度阈值（包含该词的历史交易中，归入目标二级分类的占比至少 85%）
    static let autoInductionMinimumPurity: Double = 0.85

    /// 纯函数：校验一条自动归纳规则在历史账本样本中是否具备足够纯度，
    /// 用真实历史数据自动筛掉跨分类多义词（不再依赖人工穷举词表打补丁）。
    static func hasSufficientLedgerPurity(
        pattern: String,
        matchType: MatchType,
        targetSubCategory: String,
        historicalSamples: [(note: String, subCategory: String)]
    ) -> Bool {
        let normalizedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedTarget = targetSubCategory.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedPattern.isEmpty, !normalizedTarget.isEmpty else { return false }
        guard !genericLikeStopwords.contains(normalizedPattern) else { return false }

        let tempRule = InductionRule(
            pattern: normalizedPattern,
            matchType: matchType,
            targetPrimary: "",
            targetSub: normalizedTarget,
            transactionType: TransactionType.expense.rawValue,
            sampleCount: 1,
            createdAt: Date()
        )
        let matchedSamples = historicalSamples.filter { sample in
            let note = sample.note.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !note.isEmpty else { return false }
            return matchPattern(candidate: note, rule: tempRule)
        }
        // 样本不足 2 笔时不做反向拦截（交由匹配分层保护：自动归纳永远排在 AI 明确科目之后）
        guard matchedSamples.count >= 2 else { return true }
        let targetHits = matchedSamples.filter {
            $0.subCategory.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedTarget
        }.count
        let purity = Double(targetHits) / Double(matchedSamples.count)
        return purity >= autoInductionMinimumPurity
    }

    /// 分类学习命中的可信度分级
    enum MatchStrength: Equatable, Sendable {
        /// 用户精确映射（完全等于）
        case exactMapping
        /// 用户在设置中手动创建的包含/前缀/后缀规则
        case manualRule
        /// 具体商户名安全包含兜底（≥3字非泛词，且覆盖输入主体或前缀命中）
        case safeContainsMerchant
        /// AI 自动归纳的模糊包含规则（永远弱于 AI 明确上下文语义判断，仅作兜底）
        case autoInductionRule
    }

    /// 分类学习详细命中结果（携带真正命中的词/规则，供匹配分层与思考胶囊精准溯源）
    struct LookupMatch: Equatable, Sendable {
        let primary: String
        let sub: String
        let strength: MatchStrength
        let matchedPattern: String
        let matchType: MatchType?

        var isHighConfidence: Bool {
            switch strength {
            case .exactMapping, .manualRule, .safeContainsMerchant:
                return true
            case .autoInductionRule:
                return false
            }
        }
    }

    /// 判断一段手动输入的交易名称是否适合作为自动学习锚点
    static func isEligibleManualAnchor(
        _ rawText: String,
        categoryName: String,
        subName: String
    ) -> Bool {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        // 纯数字或金额字符串不学
        let digitsOnly = trimmed.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) || $0 == "." }
        guard !digitsOnly else { return false }
        let lowered = trimmed.lowercased()
        guard lowered != categoryName.lowercased(),
              lowered != subName.lowercased() else { return false }
        return true
    }

    /// 查找学习映射（兼容旧调用方，返回所有层级命中的目标分类）
    /// 三级匹配：精确匹配 → 包含/前缀/后缀规则（最长优先） → 具体商户名安全包含兜底（≥3字非泛词）
    static func lookup(
        candidate: String,
        type: TransactionType,
        primaryCategory: String = ""
    ) -> (primary: String, sub: String)? {
        guard let hit = lookupDetailed(
            candidate: candidate,
            type: type,
            primaryCategory: primaryCategory,
            allowAutoInduction: true
        ) else {
            return nil
        }
        return (hit.primary, hit.sub)
    }

    /// 分级查找学习映射：
    /// - `allowAutoInduction == false`：只命中高确定性来源（精确映射 / 用户手动规则 / ≥3字非泛词具体商户包含），
    ///   用于在 AI 明确给出语义分类前优先尊重用户的确定性习惯；
    /// - `allowAutoInduction == true`：额外允许 AI 自动归纳的模糊包含规则（自动拦截高歧义泛词），
    ///   用于兜底匹配。
    static func lookupDetailed(
        candidate: String,
        type: TransactionType,
        primaryCategory: String = "",
        allowAutoInduction: Bool = true
    ) -> LookupMatch? {
        guard HoloAIModuleSettings.isFinanceAIEnabled else { return nil }
        let normalized = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }

        // 第一级：精确匹配（最高确定性）
        if let exact = exactLookup(candidate: normalized, type: type, primaryCategory: primaryCategory) {
            return LookupMatch(
                primary: exact.primary,
                sub: exact.sub,
                strength: .exactMapping,
                matchedPattern: normalized,
                matchType: nil
            )
        }

        let sortedRules = CategoryLearningStore.shared.cachedRules()
            .filter { $0.transactionType == type.rawValue }
            .sorted { lhs, rhs in
                if lhs.pattern.count != rhs.pattern.count {
                    return lhs.pattern.count > rhs.pattern.count
                }
                if lhs.isManual != rhs.isManual {
                    return lhs.isManual
                }
                return lhs.createdAt > rhs.createdAt
            }

        // 第二级 A：用户手动创建的模式规则（高确定性）
        for rule in sortedRules where rule.isManual {
            if matchPattern(candidate: normalized, rule: rule) {
                return LookupMatch(
                    primary: rule.targetPrimary,
                    sub: rule.targetSub,
                    strength: .manualRule,
                    matchedPattern: rule.pattern,
                    matchType: rule.matchType
                )
            }
        }

        // 第三级：精确映射的具体商户安全包含兜底（≥3字非泛词，如「兴悦超市」匹配「兴悦超市(高新店)」）
        if let containsHit = safeContainsFallback(normalizedCandidate: normalized, type: type) {
            return LookupMatch(
                primary: containsHit.primary,
                sub: containsHit.sub,
                strength: .safeContainsMerchant,
                matchedPattern: containsHit.matchedCandidate,
                matchType: .contains
            )
        }

        // 第二级 B：AI 自动归纳的模糊模式规则（仅在 allowAutoInduction 开启时作为兜底生效）
        if allowAutoInduction {
            for rule in sortedRules where !rule.isManual {
                guard !genericLikeStopwords.contains(rule.pattern) else { continue }
                if matchPattern(candidate: normalized, rule: rule) {
                    return LookupMatch(
                        primary: rule.targetPrimary,
                        sub: rule.targetSub,
                        strength: .autoInductionRule,
                        matchedPattern: rule.pattern,
                        matchType: rule.matchType
                    )
                }
            }
        }

        return nil
    }

    /// 安全包含兜底：仅对长度 ≥ 3 且不在泛词表中的具体商户/名称做「输入包含已学词」匹配，
    /// 同时要求满足通用结构约束（前缀命中如「兴悦超市(高新店)」，或命中词覆盖输入长度至少 50%），
    /// 防止自然语言长句中的局部短词被静态商户映射误劫持。
    private static func safeContainsFallback(
        normalizedCandidate: String,
        type: TransactionType
    ) -> (primary: String, sub: String, matchedCandidate: String)? {
        let all = loadAll()
        var bestMatch: (length: Int, primary: String, sub: String, matchedCandidate: String)?

        for (key, value) in all {
            let keyParts = key.components(separatedBy: "|")
            guard keyParts.count == 3, keyParts[0] == type.rawValue else { continue }
            let mappedCandidate = keyParts[2]
            guard mappedCandidate.count >= 3,
                  !genericLikeStopwords.contains(mappedCandidate),
                  normalizedCandidate.contains(mappedCandidate) else { continue }

            let isPrefixOrDominant = normalizedCandidate.hasPrefix(mappedCandidate)
                || (mappedCandidate.count * 2 >= normalizedCandidate.count)
            guard isPrefixOrDominant else { continue }

            let valueParts = value.components(separatedBy: "|")
            guard valueParts.count == 2,
                  !valueParts[0].isEmpty, !valueParts[1].isEmpty else { continue }

            if bestMatch == nil || mappedCandidate.count > bestMatch!.length {
                bestMatch = (mappedCandidate.count, valueParts[0], valueParts[1], mappedCandidate)
            }
        }

        return bestMatch.map { ($0.primary, $0.sub, $0.matchedCandidate) }
    }

    /// 精确匹配（原 lookup 逻辑）
    private static func exactLookup(
        candidate: String,
        type: TransactionType,
        primaryCategory: String = ""
    ) -> (primary: String, sub: String)? {
        let key = makeKey(candidate: candidate, type: type, primaryCategory: primaryCategory)
        guard let value = loadAll()[key],
              let pipeIndex = value.firstIndex(of: "|") else {
            return nil
        }

        let primary = String(value[..<pipeIndex])
        let sub = String(value[value.index(after: pipeIndex)...])

        guard !primary.isEmpty, !sub.isEmpty else { return nil }
        return (primary, sub)
    }

    /// 删除一条学习映射
    static func remove(candidate: String, type: TransactionType, primaryCategory: String = "") {
        let key = makeKey(candidate: candidate, type: type, primaryCategory: primaryCategory)
        CategoryLearningStore.shared.removeMapping(key: key)
    }

    /// 清除所有学习映射
    static func removeAll() {
        CategoryLearningStore.shared.removeAllMappings()
        logger.info("已清除所有学习映射")
    }

    /// 获取所有学习映射（解析后的展示数据）
    static func listAll() -> [LearnedMappingEntry] {
        let raw = loadAll()
        return raw.compactMap { (key, value) -> LearnedMappingEntry? in
            let keyParts = key.components(separatedBy: "|")
            guard keyParts.count == 3,
                  let type = TransactionType(rawValue: keyParts[0]) else {
                return nil
            }

            let valueParts = value.components(separatedBy: "|")
            guard valueParts.count == 2,
                  !valueParts[0].isEmpty, !valueParts[1].isEmpty else {
                return nil
            }

            return LearnedMappingEntry(
                id: key,
                type: type,
                primaryCategory: keyParts[1],
                candidate: keyParts[2],
                targetPrimary: valueParts[0],
                targetSub: valueParts[1]
            )
        }
        .sorted { lhs, rhs in
            if lhs.type != rhs.type {
                return lhs.type == .expense
            }
            return lhs.candidate < rhs.candidate
        }
    }

    /// 按原始 key 删除一条学习映射
    static func removeByKey(_ key: String) {
        CategoryLearningStore.shared.removeMapping(key: key)
        logger.info("删除学习映射：\(key)")
    }

    // MARK: - 交易候选暂存

    /// 暂存交易创建时的原始分类候选
    /// 用于用户后续编辑「待分类」交易时触发学习
    private static let transactionCandidateKey = "transactionCategoryCandidates"

    static func recordTransactionCandidate(transactionId: UUID, candidate: String, type: TransactionType) {
        var mappings = loadTransactionCandidates()
        mappings[transactionId.uuidString] = "\(type.rawValue)|\(candidate)"
        saveTransactionCandidates(mappings)
        logger.info("暂存交易候选：\(transactionId.uuidString.prefix(8))... → \(candidate)")
    }

    static func lookupTransactionCandidate(transactionId: UUID) -> (candidate: String, type: TransactionType)? {
        guard let value = loadTransactionCandidates()[transactionId.uuidString],
              let pipeIndex = value.firstIndex(of: "|") else {
            return nil
        }
        let typeRaw = String(value[..<pipeIndex])
        let candidate = String(value[value.index(after: pipeIndex)...])
        guard let type = TransactionType(rawValue: typeRaw), !candidate.isEmpty else { return nil }
        return (candidate, type)
    }

    static func removeTransactionCandidate(transactionId: UUID) {
        var mappings = loadTransactionCandidates()
        mappings.removeValue(forKey: transactionId.uuidString)
        saveTransactionCandidates(mappings)
    }

    // MARK: - 旧格式迁移

    /// 迁移旧格式 key（type|candidate）→ 新格式（type|primary|candidate）
    /// 旧 key 无法可靠补全 primaryCategory 维度，直接删除。
    /// 仅操作 UserDefaults 历史数据，需在 CategoryLearningStore 的云迁移之前执行。
    static func migrateOldFormatKeys() {
        let currentVersion = 2
        let savedVersion = UserDefaults.standard.integer(forKey: migrationVersionKey)
        guard savedVersion < currentVersion else { return }

        var mappings = loadLegacyFromDefaults()
        let oldKeys = mappings.keys.filter { key in
            // 旧格式: "type|candidate"（只有 1 个 |）
            // 新格式: "type|primary|candidate"（有 2 个 |）
            key.components(separatedBy: "|").count == 2
        }

        guard !oldKeys.isEmpty else {
            UserDefaults.standard.set(currentVersion, forKey: migrationVersionKey)
            return
        }

        for key in oldKeys {
            mappings.removeValue(forKey: key)
        }
        saveLegacyToDefaults(mappings)

        UserDefaults.standard.set(currentVersion, forKey: migrationVersionKey)
        logger.info("迁移旧格式学习映射：删除 \(oldKeys.count) 条旧 key")
    }

    // MARK: - Private

    private static func makeKey(candidate: String, type: TransactionType, primaryCategory: String) -> String {
        let normalized = candidate.trimmingCharacters(in: .whitespaces).lowercased()
        let primary = primaryCategory.trimmingCharacters(in: .whitespaces).lowercased()
        return "\(type.rawValue)|\(primary)|\(normalized)"
    }

    private static func loadAll() -> [String: String] {
        CategoryLearningStore.shared.cachedMappings()
    }

    private static func loadLegacyFromDefaults() -> [String: String] {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private static func saveLegacyToDefaults(_ mappings: [String: String]) {
        guard let data = try? JSONEncoder().encode(mappings) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    private static func loadTransactionCandidates() -> [String: String] {
        guard let data = UserDefaults.standard.data(forKey: transactionCandidateKey) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private static func saveTransactionCandidates(_ mappings: [String: String]) {
        guard let data = try? JSONEncoder().encode(mappings) else { return }
        UserDefaults.standard.set(data, forKey: transactionCandidateKey)
    }

    // MARK: - 归纳学习

    /// 归纳学习触发阈值：累积多少个不同样本才触发 LLM 归纳
    private static let inductionThreshold = 3

    /// 归纳样本存储 key
    private static let inductionSamplesKey = "categoryInductionSamples"
    /// 归纳规则存储 key
    private static let inductionRulesKey = "categoryInductionRules"

    // MARK: 归纳数据模型

    /// 归纳样本
    struct InductionSample: Codable, Equatable {
        let candidate: String
        let targetPrimary: String
        let targetSub: String
        let transactionType: String
        let timestamp: Date
    }

    /// 归纳规则（LLM 归纳或用户手动创建的模式匹配规则）
    struct InductionRule: Codable, Equatable, Identifiable {
        let pattern: String           // 匹配模式（小写），如 "兴悦超市"
        let matchType: MatchType      // 匹配方式（包含 / 开头 / 结尾）
        let targetPrimary: String     // 目标一级分类
        let targetSub: String         // 目标二级分类
        let transactionType: String   // 交易类型
        let sampleCount: Int          // 0 = 用户手动创建；>=3 = AI 自动归纳
        let createdAt: Date

        var id: String {
            "\(transactionType)|\(matchType.rawValue)|\(pattern)"
        }

        var isManual: Bool { sampleCount == 0 }

        var transactionTypeEnum: TransactionType? {
            TransactionType(rawValue: transactionType)
        }
    }

    /// 模式匹配方式
    enum MatchType: String, Codable, CaseIterable {
        case contains     // 包含关键词
        case startsWith   // 以关键词开头
        case endsWith     // 以关键词结尾

        var displayName: String {
            switch self {
            case .contains: return "包含"
            case .startsWith: return "开头"
            case .endsWith: return "结尾"
            }
        }
    }

    // MARK: 样本记录

    /// 记录一条归纳样本
    static func recordInductionSample(
        candidate: String,
        targetPrimary: String,
        targetSub: String,
        transactionType: TransactionType
    ) {
        let sample = InductionSample(
            candidate: candidate.trimmingCharacters(in: .whitespaces).lowercased(),
            targetPrimary: targetPrimary,
            targetSub: targetSub,
            transactionType: transactionType.rawValue,
            timestamp: Date()
        )

        var samples = loadInductionSamples()

        // 去重：同一 candidate 不重复记录
        if samples.contains(sample) { return }

        samples.append(sample)
        // 限制样本总量，保留最近 200 条
        if samples.count > 200 {
            samples = Array(samples.suffix(200))
        }
        saveInductionSamples(samples)

        logger.info("归纳样本记录：\"\(candidate)\" → \(targetPrimary)/\(targetSub)")
    }

    // MARK: 归纳触发

    /// 归纳调度器：决定这次要不要发、什么时候发（2026-12-22 P2-08）。全局唯一，
    /// 同一分类的在途请求在这里合并，失败退避与前后台判断也在这里。
    private static let inductionScheduler = CategoryInductionScheduler(dependencies: .init(
        isApplicationActive: { Self.isApplicationActive() },
        isTargetValid: { target in Self.isInductionTargetValid(target) },
        perform: { samples, target in
            try await performInduction(samples: samples, target: target)
        }
    ))

    /// 归纳触发与执行情况的计数（不含任何分类名或样本）；诊断时读
    static func inductionStatistics() -> CategoryInductionScheduler.Statistics {
        inductionScheduler.statistics
    }

    private static func isApplicationActive() -> Bool {
        #if canImport(UIKit)
        return UIApplication.shared.applicationState == .active
        #elseif canImport(AppKit)
        return NSApp?.isActive == true
        #else
        return true
        #endif
    }

    /// 目标分类此刻仍然存在、名字没变：一级分类同名同类型；二级分类同名且仍挂在该一级分类下
    private static func isInductionTargetValid(_ target: CategoryInductionScheduler.Target) -> Bool {
        let categories = FinanceRepository.shared.getAllCategoriesSync()
        let sameType = categories.filter { $0.type == target.transactionType.rawValue }
        let primary = sameType.first { $0.name == target.targetPrimary }
        if target.targetSub == target.targetPrimary { return primary != nil }
        guard let primary else { return false }
        return sameType.contains { $0.name == target.targetSub && $0.parentId == primary.id }
    }

    /// 检查并触发归纳
    /// 当某个 (targetSub, transactionType) 组合的样本数 ≥ 阈值时交给调度器决定是否发出
    /// 返回 true 表示这次触发安排了归纳（立刻发出）
    @discardableResult
    static func tryTriggerInduction(
        targetPrimary: String,
        targetSub: String,
        transactionType: TransactionType
    ) -> Bool {
        // 跳过时间敏感分类的归纳——餐段应由时间动态推断，不应归纳为固定规则
        guard !CategoryCandidateResolver.timeSensitivePrimaries.contains(targetPrimary) else {
            logger.info("跳过时间敏感分类归纳：\(targetPrimary)")
            return false
        }

        let samples = loadInductionSamples()
        let matchingSamples = samples.filter {
            $0.targetPrimary == targetPrimary &&
            $0.targetSub == targetSub &&
            $0.transactionType == transactionType.rawValue
        }

        guard matchingSamples.count >= inductionThreshold else { return false }

        // 检查是否已有该目标的规则，避免重复归纳
        let existingRules = CategoryLearningStore.shared.cachedRules()
        let hasRule = existingRules.contains { rule in
            rule.targetPrimary == targetPrimary &&
            rule.targetSub == targetSub &&
            rule.transactionType == transactionType.rawValue
        }
        if hasRule { return false }

        logger.info("触发归纳：\(matchingSamples.count) 个样本 → \(targetPrimary)/\(targetSub)")
        let target = CategoryInductionScheduler.Target(
            targetPrimary: targetPrimary, targetSub: targetSub, transactionType: transactionType)
        return inductionScheduler.trigger(target, samples: matchingSamples.map {
            .init(candidate: $0.candidate, targetSub: $0.targetSub)
        })
    }

    /// 执行 LLM 归纳：组 prompt、调模型、解析；只有目标分类仍然有效时才保存规则
    private static func performInduction(
        samples: [CategoryInductionScheduler.InductionSampleRef],
        target: CategoryInductionScheduler.Target
    ) async throws -> CategoryInductionScheduler.Outcome {
        let prompt = buildInductionPrompt(
            samples: samples,
            targetPrimary: target.targetPrimary,
            targetSub: target.targetSub
        )

        let provider = HoloBackendAIProvider(baseURL: HoloBackendEnvironment.baseURL)
        let messages = [ChatMessageDTO(role: "user", content: prompt)]
        let response = try await provider.chat(
            messages: messages,
            purpose: .categoryPatternInduction
        )

        return parseAndSaveInductionRule(
            response: response,
            target: target,
            sampleCount: samples.count
        )
    }

    /// 构建归纳 Prompt
    private static func buildInductionPrompt(
        samples: [CategoryInductionScheduler.InductionSampleRef],
        targetPrimary: String,
        targetSub: String
    ) -> String {
        let sampleList = samples.enumerated().map { index, sample in
            "\(index + 1). \"\(sample.candidate)\" → \"\(sample.targetSub)\""
        }.joined(separator: "\n")

        return """
        目标分类：\(targetPrimary) · \(targetSub)

        用户分类修正样本：
        \(sampleList)

        请分析这些样本的共性规律，输出匹配模式。
        """
    }

    /// 解析 LLM 响应并保存归纳规则。置信度不足、无法解析、或分类已被改名 / 删除时都不保存规则
    private static func parseAndSaveInductionRule(
        response: String,
        target: CategoryInductionScheduler.Target,
        sampleCount: Int
    ) -> CategoryInductionScheduler.Outcome {
        // 从响应中提取 JSON（找第一个 { 到最后一个 } 之间的内容）
        guard let firstBrace = response.firstIndex(of: "{"),
              let lastBrace = response.lastIndex(of: "}") else {
            logger.warning("归纳响应中未找到 JSON")
            return .noRule
        }
        let jsonStr = String(response[firstBrace...lastBrace])

        struct InductionResult: Codable {
            let pattern: String
            let matchType: String
            let confidence: Double
        }

        guard let jsonData = jsonStr.data(using: .utf8),
              let result = try? JSONDecoder().decode(InductionResult.self, from: jsonData),
              result.confidence >= 0.7,
              !result.pattern.trimmingCharacters(in: .whitespaces).isEmpty else {
            logger.warning("归纳结果解析失败或置信度不足")
            return .noRule
        }

        let normalizedPattern = result.pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matchType = MatchType(rawValue: result.matchType) ?? .contains

        // 通用数据驱动纯度校验：用近 180 天真实账本历史验证该词是否跨多个分类出现，
        // 纯度不足（< 85%）自动拒绝保存，避免任何跨场景多义词污染规则库。
        let recentLedgerSamples = loadRecentLedgerSamplesForPurityCheck(type: target.transactionType)
        guard hasSufficientLedgerPurity(
            pattern: normalizedPattern,
            matchType: matchType,
            targetSubCategory: target.targetSub,
            historicalSamples: recentLedgerSamples
        ) else {
            logger.info("归纳模式历史纯度不足或命中泛词保护，跳过保存：\(normalizedPattern)")
            return .noRule
        }

        // 规则算出来了，但等结果期间分类被改名或删除：不把规则存到已不存在的分类上
        guard isInductionTargetValid(target) else {
            logger.info("归纳完成但目标分类已变更，规则不保存")
            return .noRule
        }

        let rule = InductionRule(
            pattern: normalizedPattern,
            matchType: matchType,
            targetPrimary: target.targetPrimary,
            targetSub: target.targetSub,
            transactionType: target.transactionType.rawValue,
            sampleCount: sampleCount,
            createdAt: Date()
        )

        CategoryLearningStore.shared.upsertRule(rule)

        logger.info("归纳规则已保存：\(rule.matchType.rawValue)，置信度 \(result.confidence)，基于 \(sampleCount) 个样本")
        return .ruleSaved
    }

    // MARK: 模式匹配

    /// 检查候选词是否匹配某条归纳规则
    private static func matchPattern(candidate: String, rule: InductionRule) -> Bool {
        let pattern = rule.pattern.lowercased()
        guard !pattern.isEmpty else { return false }

        return rule.matchType == .contains
            ? candidate.contains(pattern)
            : (rule.matchType == .startsWith ? candidate.hasPrefix(pattern) : candidate.hasSuffix(pattern))
    }

    /// 同步拉取近 180 天同类型有效交易的（备注, 二级分类名），供自动归纳纯度检验使用
    private static func loadRecentLedgerSamplesForPurityCheck(
        type: TransactionType
    ) -> [(note: String, subCategory: String)] {
        let context = CoreDataStack.shared.newBackgroundContext()
        var samples: [(note: String, subCategory: String)] = []
        context.performAndWait {
            let since = Calendar.current.date(byAdding: .day, value: -180, to: Date()) ?? Date()
            let request = Transaction.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "type == %@", type.rawValue),
                NSPredicate(format: "deletedAt == nil"),
                NSPredicate(format: "date >= %@", since as NSDate),
                NSPredicate(format: "note != nil AND note != ''")
            ])
            request.fetchLimit = 500
            if let rows = try? context.fetch(request) {
                samples = rows.compactMap { tx in
                    guard let note = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !note.isEmpty,
                          let catName = tx.category?.name.trimmingCharacters(in: .whitespacesAndNewlines),
                          !catName.isEmpty else {
                        return nil
                    }
                    return (note: note, subCategory: catName)
                }
            }
        }
        return samples
    }

    // MARK: 归纳规则管理

    /// 添加或更新一条用户手动模式规则（包含 / 开头 / 结尾）
    static func addPatternRule(
        pattern: String,
        matchType: MatchType,
        type: TransactionType,
        targetPrimary: String,
        targetSub: String
    ) {
        let normalized = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty, !targetPrimary.isEmpty, !targetSub.isEmpty else { return }
        let rule = InductionRule(
            pattern: normalized,
            matchType: matchType,
            targetPrimary: targetPrimary,
            targetSub: targetSub,
            transactionType: type.rawValue,
            sampleCount: 0,
            createdAt: Date()
        )
        CategoryLearningStore.shared.upsertRule(rule)
        logger.info("手动模式规则：\(matchType.rawValue) \"\(normalized)\" → \(targetPrimary)/\(targetSub)")
    }

    /// 删除指定模式规则
    static func removePatternRule(_ rule: InductionRule) {
        CategoryLearningStore.shared.removeRule(matching: rule)
        logger.info("删除模式规则：\(rule.matchType.rawValue) \"\(rule.pattern)\"")
    }

    /// 所有记忆规则总数（精确映射 + 包含/前后缀规则）
    static func totalRuleCount() -> Int {
        listAll().count + listInductionRules().count
    }

    /// 检查手动记账习惯：同一名称重复归入同一分类 ≥ 2 次时自动沉淀进分类记忆
    static func recordManualHabitIfQualified(
        note: String,
        type: TransactionType,
        targetPrimary: String,
        targetSub: String
    ) {
        guard HoloAIModuleSettings.isFinanceAIEnabled else { return }
        CategoryLearningStore.shared.recordManualHabitIfQualified(
            note: note,
            type: type,
            targetPrimary: targetPrimary,
            targetSub: targetSub
        )
    }

    /// 获取所有归纳规则
    static func listInductionRules() -> [InductionRule] {
        CategoryLearningStore.shared.cachedRules().sorted { $0.createdAt > $1.createdAt }
    }

    /// 删除一条归纳规则（按规则内容定位；同步场景下索引会漂移，不再按索引删）
    static func removeInductionRule(at index: Int) {
        let rules = listInductionRules()
        guard index >= 0, index < rules.count else { return }
        CategoryLearningStore.shared.removeRule(matching: rules[index])
        logger.info("删除归纳规则：索引 \(index)")
    }

    /// 清除所有归纳规则
    static func removeAllInductionRules() {
        // 在途与推迟的归纳一并取消：用户清空规则后，迟到的结果不得再把规则写回来
        inductionScheduler.cancel()
        CategoryLearningStore.shared.removeAllRules()
        logger.info("已清除所有归纳规则")
    }

    // MARK: 归纳样本管理

    /// 获取所有归纳样本
    static func listInductionSamples() -> [InductionSample] {
        loadInductionSamples().sorted { $0.timestamp > $1.timestamp }
    }

    /// 清除所有归纳样本
    static func removeAllInductionSamples() {
        inductionScheduler.cancel()
        UserDefaults.standard.removeObject(forKey: inductionSamplesKey)
        logger.info("已清除所有归纳样本")
    }

    // MARK: 归纳持久化

    private static func loadInductionSamples() -> [InductionSample] {
        guard let data = UserDefaults.standard.data(forKey: inductionSamplesKey) else { return [] }
        return (try? JSONDecoder().decode([InductionSample].self, from: data)) ?? []
    }

    private static func saveInductionSamples(_ samples: [InductionSample]) {
        guard let data = try? JSONEncoder().encode(samples) else { return }
        UserDefaults.standard.set(data, forKey: inductionSamplesKey)
    }

    // MARK: - 从交易历史重建

    /// 扫描 AI 创建的交易，以「AI 原始候选 → 用户最终分类」重建学习映射。
    /// 恢复通道：isAICreated/aiCandidate 随交易走 iCloud，卸载重装后仍在。
    /// - Returns: 本次重建实际写入的映射条数
    @discardableResult
    static func rebuildFromTransactions() async -> Int {
        await CategoryLearningStore.shared.rebuildFromTransactions()
    }
}
