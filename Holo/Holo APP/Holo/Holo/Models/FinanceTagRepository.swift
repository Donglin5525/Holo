//
//  FinanceTagRepository.swift
//  Holo
//
//  财务标签与对象目录仓库：
//  - 交易本体标签直接复用 CoreData Transaction.tags（零 Schema 迁移风险）
//  - 分组、标签元数据、自动识别别名与忽略列表持久化于 UserPreferenceEntity（随 iCloud 同步）+ 本地 UserDefaults 缓存
//

import Foundation
import CoreData

// MARK: - 领域模型

/// 标签分组（系统默认内置「对象」与「标签」两组，用户可自由新增/改名/排序）
nonisolated struct FinanceTagGroup: Codable, Identifiable, Equatable, Hashable, Sendable {
    static let objectGroupId = "object"
    static let generalGroupId = "general"

    let id: String
    var name: String
    /// 底层语义标记：即使改名，统计页仍据此识别「花给谁（对象）」分组
    var isObjectGroup: Bool
    var sortOrder: Int

    var isBuiltIn: Bool {
        id == Self.objectGroupId || id == Self.generalGroupId
    }
}

/// 单个财务标签
nonisolated struct FinanceTagItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var groupId: String
    /// 自动识别词（别名），用于账单导入、截图记账与历史补标匹配
    var aliases: [String]
    var isArchived: Bool
    var sortOrder: Int
    var createdAt: Date
    var updatedAt: Date
}

/// 财务标签完整目录（序列化进 UserPreferenceEntity 随 CloudKit 同步）
nonisolated struct FinanceTagCatalog: Codable, Equatable, Sendable {
    var groups: [FinanceTagGroup]
    var tags: [FinanceTagItem]
    var ignoredMerchantKeys: [String]
    var updatedAt: Date

    static func makeDefault(now: Date = Date()) -> FinanceTagCatalog {
        FinanceTagCatalog(
            groups: [
                FinanceTagGroup(id: FinanceTagGroup.objectGroupId, name: "对象", isObjectGroup: true, sortOrder: 0),
                FinanceTagGroup(id: FinanceTagGroup.generalGroupId, name: "标签", isObjectGroup: false, sortOrder: 1)
            ],
            tags: [],
            ignoredMerchantKeys: [],
            updatedAt: now
        )
    }

    /// 保证内置分组始终存在且顺序稳定
    mutating func ensureBuiltInGroups() {
        if !groups.contains(where: { $0.id == FinanceTagGroup.objectGroupId }) {
            groups.insert(
                FinanceTagGroup(id: FinanceTagGroup.objectGroupId, name: "对象", isObjectGroup: true, sortOrder: 0),
                at: 0
            )
        }
        if !groups.contains(where: { $0.id == FinanceTagGroup.generalGroupId }) {
            groups.append(
                FinanceTagGroup(id: FinanceTagGroup.generalGroupId, name: "标签", isObjectGroup: false, sortOrder: 1)
            )
        }
        groups.sort { $0.sortOrder < $1.sortOrder }
    }

    func isObjectTag(_ tag: FinanceTagItem) -> Bool {
        groups.first(where: { $0.id == tag.groupId })?.isObjectGroup ?? (tag.groupId == FinanceTagGroup.objectGroupId)
    }

    func isObjectTagName(_ name: String) -> Bool {
        guard let item = tags.first(where: { $0.name == name }) else { return false }
        return isObjectTag(item)
    }
}

/// 高频商户下的一条具体原始名称明细（支持展开后逐条勾选/剔除）
struct FrequentMerchantVariant: Identifiable, Equatable, Sendable {
    var id: String { rawName }
    let rawName: String
    let count: Int
    let amount: Decimal
    let transactionIDs: [UUID]
}

/// 账单导入或历史流水扫描出的高频商户候选
struct FrequentMerchantCandidate: Identifiable, Equatable, Sendable {
    let id: String // normalized key
    let displayName: String
    let normalizedKey: String
    let variants: [FrequentMerchantVariant]
    let transactionCount: Int
    let totalAmount: Decimal
    let transactionIDs: [UUID]
}

/// 标签统计汇总项
struct FinanceTagStat: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let groupId: String
    let isObject: Bool
    let netExpense: Decimal
    let count: Int
}

/// 标签月度趋势柱点
nonisolated struct FinanceTagMonthPoint: Identifiable, Equatable, Sendable {
    var id: String { label }
    let label: String
    let amount: Decimal
    let isCurrent: Bool
}

/// 保存标签的结果（`FinanceTagRepository.updateTag`）
nonisolated enum FinanceTagSaveOutcome: Equatable, Sendable {
    /// 这次保存已了结（已写入；或标签已不在目录里，无从再写）
    case saved
    /// 新名字与另一个标签完全相同：整次没写，需要用户改名字
    case duplicateName
}

/// 统计页「标签」页签点行进入的明细：某个对象 / 标签的账，或「没有标」的那批账
nonisolated enum FinanceTagDetailTarget: Equatable, Hashable, Sendable {
    case tag(String)
    /// 没有标对象的账
    case noObject
    /// 没有带标签的账
    case noTag

    /// 明细页标题
    var title: String {
        switch self {
        case .tag(let name): return name
        case .noObject: return String(localized: "没有标对象的账")
        case .noTag: return String(localized: "没有带标签的账")
        }
    }

    /// 是否「没有标」的那批账（这种明细没有可编辑的标签，也不出净支出与月度柱图）
    var isUntagged: Bool {
        if case .tag = self { return false }
        return true
    }
}

// MARK: - 纯函数匹配与清洗引擎（线程安全，供后台截图记账与单测直接调用）

nonisolated enum FinanceTagMatcher {

    /// 平台/通道前缀词：遇到时自动跳过并取下一段真实商户名
    private static let platformWrapperPrefixes: Set<String> = [
        "微信支付", "支付宝", "美团", "美团外卖", "美团平台商户", "饿了么",
        "淘宝", "天猫", "京东", "拼多多", "抖音", "小红书", "滴滴", "高德"
    ]

    /// 无意义的收单通道/平台泛称黑名单，不推荐为标签
    private static let genericMerchantBlacklist: Set<String> = [
        "财付通", "微信支付", "微信红包", "微信转账", "支付宝", "支付宝商户",
        "美团平台商户", "美团商户", "美团支付", "抖音支付", "京东支付",
        "银联", "银联商务", "网联", "云闪付", "商户", "个人", "其他",
        "转账", "红包", "群收款", "二维码收款", "扫二维码付款", "消费",
        "收款方", "付款方", "退款", "余额宝", "零钱通"
    ]

    /// 泛称/品类词黑名单：不做公共前缀聚类（避免把「午餐牛肉面」「午餐盖饭」聚成商户「午餐」）
    private static let genericPrefixBlacklist: Set<String> = [
        "早餐", "午餐", "晚餐", "夜宵", "宵夜", "早饭", "午饭", "晚饭", "外卖",
        "咖啡", "奶茶", "水果", "买菜", "超市", "便利", "便利店", "零食", "饮料",
        "打车", "地铁", "公交", "高铁", "机票", "火车", "加油", "停车", "过路",
        "话费", "水电", "物业", "房租", "宽带", "充值", "缴费", "账单", "还款",
        "购物", "网购", "快递", "运费", "电影", "门票", "酒店", "住宿", "旅游",
        "理发", "洗车", "医疗", "看病", "买药", "体检", "宠物", "礼物", "请客",
        "公司", "办公", "报销", "家人", "妈妈", "爸爸", "朋友", "日常", "其他"
    ]

    /// 公共前缀聚类时，剥掉前缀末尾常见动作/虚词（如「山姆买」->「山姆」）
    private static let trailingActionChars: Set<Character> = [
        "买", "点", "吃", "喝", "去", "在", "的", "了", "给", "和", "与", "及", "购", "订"
    ]

    /// 紧跟在地名/位置前缀后的典型地理、市政与公共机构词（无需穷举地名本身，通过后缀语法结构识别位置前缀）
    private static let locationFollowingTokens: [String] = [
        "市", "省", "区", "县", "镇", "村", "路", "街", "道", "巷", "湾", "港",
        "站", "北站", "南站", "东站", "西站", "机场", "航空", "地铁", "公交", "高铁",
        "医院", "大学", "中学", "小学", "物业", "驿站", "广场", "大厦", "公园"
    ]

    /// 判断某个公共前缀是否表现为“地名/位置前缀”：
    /// 若命中条目中超过一半紧跟在前缀之后的是地理/市政/公共机构词（如「深圳」+ 航空/北站/湾），则判定为位置前缀
    static func looksLikeLocationPrefix(_ prefix: String, in matchedNormalized: [String]) -> Bool {
        guard !matchedNormalized.isEmpty else { return false }
        var locationHits = 0
        for full in matchedNormalized {
            guard full.hasPrefix(prefix), full.count > prefix.count else { continue }
            let remainder = String(full.dropFirst(prefix.count))
            if locationFollowingTokens.contains(where: { remainder.hasPrefix($0) }) {
                locationHits += 1
            }
        }
        return Double(locationHits) / Double(matchedNormalized.count) >= 0.5
    }

    /// 科目集中度判据：
    /// 靠前缀猜出来的候选如果分散在 >=3 个不同一级科目，且占比最高的一级科目 < 60%，
    /// 说明它大概率是城市、区县、路名、小区名等泛位置前缀，而非具体商户/单品。
    static func hasCohesiveCategoryDistribution(_ topCategoryKeys: [String?]) -> Bool {
        let valid = topCategoryKeys.compactMap { $0 }.filter { !$0.isEmpty }
        guard valid.count >= 3 else { return true }
        var freq: [String: Int] = [:]
        for key in valid {
            freq[key, default: 0] += 1
        }
        guard freq.count >= 3 else { return true }
        let maxCount = freq.values.max() ?? 0
        return Double(maxCount) / Double(valid.count) >= 0.6
    }

    /// 对未能精确聚合的连续中文名称（如「麦当劳早餐」「麦当劳双吉」「麦当劳薯条」）
    /// 做最长优先的公共前缀聚类，并用「科目集中度 + 后接地理机构结构」过滤泛位置前缀
    static func clusterByCommonPrefix(
        entries: [(normalized: String, raw: String, topCategoryKey: String?)],
        minCount: Int = 3
    ) -> [(displayName: String, indices: [Int])] {
        guard entries.count >= minCount else { return [] }

        // 统计所有长度 2...6 的候选前缀 -> 命中的条目下标集合
        var prefixToIndices: [String: [Int]] = [:]
        for (idx, entry) in entries.enumerated() {
            let chars = Array(entry.normalized)
            guard chars.count >= 3 else { continue }
            let maxLen = min(6, chars.count - 1)
            guard maxLen >= 2 else { continue }
            var emittedForEntry = Set<String>()
            for len in 2...maxLen {
                var sub = String(chars[0..<len]).trimmingCharacters(in: .whitespacesAndNewlines)
                while let last = sub.last, trailingActionChars.contains(last) {
                    sub.removeLast()
                }
                guard sub.count >= 2 else { continue }
                guard !genericMerchantBlacklist.contains(sub),
                      !genericPrefixBlacklist.contains(sub),
                      !platformWrapperPrefixes.contains(sub) else { continue }
                guard !sub.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "_" }) else { continue }
                if emittedForEntry.insert(sub).inserted {
                    prefixToIndices[sub, default: []].append(idx)
                }
            }
        }

        // 最长前缀优先、其次命中笔数多优先，避免「瑞幸咖啡」被拆成「瑞幸」
        let ranked = prefixToIndices
            .filter { $0.value.count >= minCount }
            .sorted { lhs, rhs in
                if lhs.key.count != rhs.key.count { return lhs.key.count > rhs.key.count }
                return lhs.value.count > rhs.value.count
            }

        var claimed = Set<Int>()
        var results: [(displayName: String, indices: [Int])] = []

        for (prefix, indices) in ranked {
            let remaining = indices.filter { !claimed.contains($0) }
            guard remaining.count >= minCount else { continue }
            // 1. 过滤后接地理/市政/公共机构词的位置前缀（如 深圳+航空/北站/湾）
            let matchedNorms = remaining.map { entries[$0].normalized }
            guard !looksLikeLocationPrefix(prefix, in: matchedNorms) else { continue }
            // 2. 过滤跨 >=3 个不相关一级科目的高熵位置前缀（如小区名/路名）
            let catKeys = remaining.map { entries[$0].topCategoryKey }
            guard hasCohesiveCategoryDistribution(catKeys) else { continue }

            results.append((displayName: prefix, indices: remaining))
            claimed.formUnion(remaining)
        }

        return results
    }

    /// 清洗商户名为适合展示与归并的标准名
    /// 兼容账单导入把「交易对方 + 空格 + 商品/订单号」拼进 note 的真实格式
    static func normalizeMerchantName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 1. 按常见分隔符拆段（账单导入用空格连接「交易对方 商品 描述」，截图常用 · 或 -）
        let segments = splitMerchantSegments(trimmed)
        var candidate = ""
        for seg in segments {
            let cleanedSeg = cleanSingleMerchantSegment(seg)
            guard cleanedSeg.count >= 2 else { continue }
            // 若首段是平台通道名且后面还有更具体的商户段，跳过平台名取真实商户
            if platformWrapperPrefixes.contains(cleanedSeg), segments.count > 1 {
                continue
            }
            // 跳过纯单号/纯数字段
            if cleanedSeg.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "_" }) {
                continue
            }
            candidate = cleanedSeg
            break
        }

        if candidate.isEmpty {
            candidate = cleanSingleMerchantSegment(trimmed)
        }
        return candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitMerchantSegments(_ text: String) -> [String] {
        // 先处理常见中英文分隔符：空白、·、—、|、/、：、:、以及两侧带空格的短横线
        var unified = text
            .replacingOccurrences(of: " - ", with: "\n")
            .replacingOccurrences(of: "·", with: "\n")
            .replacingOccurrences(of: "｜", with: "\n")
            .replacingOccurrences(of: "|", with: "\n")
            .replacingOccurrences(of: "/", with: "\n")
            .replacingOccurrences(of: "：", with: "\n")
            .replacingOccurrences(of: ":", with: "\n")
        // 处理带前缀短横线（如 微信支付-山姆极速达）
        for prefix in ["微信支付-", "支付宝-", "美团-", "饿了么-", "淘宝-", "京东-"] {
            if unified.hasPrefix(prefix) {
                unified = String(unified.dropFirst(prefix.count))
            }
        }
        return unified
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func cleanSingleMerchantSegment(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // 去掉括号内的分店/门店信息：瑞幸咖啡（朝阳大悦城店） -> 瑞幸咖啡
        text = text.replacingOccurrences(
            of: #"[（(][^）)]{1,28}[）)]"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        // 去掉常见公司/门店/渠道后缀
        let suffixes = [
            "信息科技有限公司", "网络科技有限公司", "电子商务有限公司", "餐饮管理有限公司",
            "商业有限公司", "贸易有限公司", "科技有限公司", "有限责任公司", "有限公司",
            "官方旗舰店", "品牌旗舰店", "旗舰店", "专营店", "专卖店", "自营店", "自营",
            "小程序", "极速达", "外卖", "线上店", "会员商店", "会员店", "超市店", "餐饮店"
        ]
        for suffix in suffixes where text.count > suffix.count + 1 && text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 去掉末尾 "XX店"（保留像 "便利店"、"药店"、"书店" 这类短词）
        if text.count >= 5, text.hasSuffix("店") {
            let trimmed = text.replacingOccurrences(
                of: #"[\p{Han}A-Za-z0-9]{1,5}分?店$"#,
                with: "",
                options: .regularExpression
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 {
                text = trimmed
            }
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func merchantKey(_ normalized: String) -> String {
        normalized.lowercased().replacingOccurrences(of: " ", with: "")
    }

    static func isGenericOrInvalidMerchant(_ raw: String) -> Bool {
        let cleaned = normalizeMerchantName(raw)
        if cleaned.count < 2 || cleaned.count > 24 { return true }
        if genericMerchantBlacklist.contains(cleaned) { return true }
        // 纯数字或单号不作为商户标签
        if cleaned.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "_" }) { return true }
        return false
    }

    /// 用已有未归档标签（名称 + 别名）匹配给定文本集合
    /// 对象优先，再按组内排序
    static func matchExistingTags(
        in texts: [String?],
        catalog: FinanceTagCatalog
    ) -> [FinanceTagItem] {
        let combined = texts
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
        guard !combined.isEmpty else { return [] }

        let activeTags = catalog.tags.filter { !$0.isArchived }
        var matched: [FinanceTagItem] = []

        for tag in activeTags {
            let keywords = [tag.name] + tag.aliases
            let hit = keywords.contains { rawKw in
                let kw = rawKw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard kw.count >= 2 || (kw.count == 1 && catalog.isObjectTag(tag)) else { return false }
                return combined.contains(kw)
            }
            if hit {
                matched.append(tag)
            }
        }

        return matched.sorted { lhs, rhs in
            let lObj = catalog.isObjectTag(lhs)
            let rObj = catalog.isObjectTag(rhs)
            if lObj != rObj { return lObj }
            return lhs.sortOrder < rhs.sortOrder
        }
    }

    /// 给截图记账复核卡片提取一个“未入库但清晰可一键采纳”的候选新标签
    static func suggestAdoptableCandidate(
        merchant: String?,
        counterparty: String?,
        alreadyMatchedNames: Set<String>,
        catalog: FinanceTagCatalog
    ) -> (name: String, isObject: Bool)? {
        let existingLower = Set(
            catalog.tags.flatMap { [$0.name.lowercased()] + $0.aliases.map { $0.lowercased() } }
        )
        let ignoredSet = Set(catalog.ignoredMerchantKeys)

        // 转账/红包对方优先作为对象候选
        if let counterparty {
            let clean = counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count >= 1, clean.count <= 12,
               !genericMerchantBlacklist.contains(clean),
               !alreadyMatchedNames.contains(clean),
               !existingLower.contains(clean.lowercased()) {
                return (clean, true)
            }
        }

        // 清晰商户作为普通标签候选
        if let merchant, !isGenericOrInvalidMerchant(merchant) {
            let clean = normalizeMerchantName(merchant)
            let key = merchantKey(clean)
            if !alreadyMatchedNames.contains(clean),
               !existingLower.contains(clean.lowercased()),
               !ignoredSet.contains(key) {
                return (clean, false)
            }
        }

        return nil
    }
}

// MARK: - 仓储实现

extension Notification.Name {
    static let financeTagsDidChange = Notification.Name("HoloFinanceTagsDidChange")
}

@MainActor
final class FinanceTagRepository {

    static let shared = FinanceTagRepository()

    static let cloudPreferenceKey = "financeTagCatalogV1"
    private nonisolated static let localDefaultsKey = "holo_finance_tag_catalog_v1"

    private let context: NSManagedObjectContext

    private(set) var catalog: FinanceTagCatalog

    /// 默认走全局库与已持久化的目录；单测可注入独立上下文与内存目录
    ///（注入后不读也不写 UserDefaults 与云端偏好，除非调用增删改方法）
    init(
        context: NSManagedObjectContext = CoreDataStack.shared.viewContext,
        catalog: FinanceTagCatalog? = nil
    ) {
        self.context = context
        self.catalog = catalog ?? Self.loadInitialCatalog()
        self.catalog.ensureBuiltInGroups()
    }

    /// 供后台线程读取当前目录快照（如截图记账后台自动入账）
    nonisolated static func loadCachedCatalogSnapshot() -> FinanceTagCatalog {
        if let data = UserDefaults.standard.data(forKey: localDefaultsKey),
           var decoded = try? JSONDecoder().decode(FinanceTagCatalog.self, from: data) {
            decoded.ensureBuiltInGroups()
            return decoded
        }
        return FinanceTagCatalog.makeDefault()
    }

    private static func loadInitialCatalog() -> FinanceTagCatalog {
        if let raw = UserPreferenceRepository.shared.value(forKey: cloudPreferenceKey),
           let data = raw.data(using: .utf8),
           var decoded = try? JSONDecoder().decode(FinanceTagCatalog.self, from: data) {
            decoded.ensureBuiltInGroups()
            UserDefaults.standard.set(data, forKey: localDefaultsKey)
            return decoded
        }
        return loadCachedCatalogSnapshot()
    }

    /// 云端同步回流后刷新目录
    func reloadFromCloudIfNewer() {
        guard let raw = UserPreferenceRepository.shared.value(forKey: Self.cloudPreferenceKey),
              let data = raw.data(using: .utf8),
              var remote = try? JSONDecoder().decode(FinanceTagCatalog.self, from: data) else {
            return
        }
        remote.ensureBuiltInGroups()
        if remote.updatedAt > catalog.updatedAt || (catalog.tags.isEmpty && !remote.tags.isEmpty) {
            catalog = remote
            UserDefaults.standard.set(data, forKey: Self.localDefaultsKey)
            NotificationCenter.default.post(name: .financeTagsDidChange, object: nil)
        }
    }

    private func persistCatalog() {
        catalog.updatedAt = Date()
        catalog.ensureBuiltInGroups()
        guard let data = try? JSONEncoder().encode(catalog) else { return }
        UserDefaults.standard.set(data, forKey: Self.localDefaultsKey)
        if let json = String(data: data, encoding: .utf8) {
            UserPreferenceRepository.shared.set(json, forKey: Self.cloudPreferenceKey)
        }
        NotificationCenter.default.post(name: .financeTagsDidChange, object: nil)
    }

    // MARK: - 分组查询与管理

    var groups: [FinanceTagGroup] {
        catalog.groups.sorted { $0.sortOrder < $1.sortOrder }
    }

    func activeTags(in groupId: String) -> [FinanceTagItem] {
        catalog.tags
            .filter { $0.groupId == groupId && !$0.isArchived }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    var allActiveTags: [FinanceTagItem] {
        catalog.tags.filter { !$0.isArchived }.sorted { lhs, rhs in
            let lObj = catalog.isObjectTag(lhs)
            let rObj = catalog.isObjectTag(rhs)
            if lObj != rObj { return lObj }
            return lhs.sortOrder < rhs.sortOrder
        }
    }

    var archivedTags: [FinanceTagItem] {
        catalog.tags.filter { $0.isArchived }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func tag(named name: String) -> FinanceTagItem? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return catalog.tags.first { $0.name == trimmed }
    }

    func isObjectTagName(_ name: String) -> Bool {
        catalog.isObjectTagName(name)
    }

    /// 对象组内的全部标签名（含已归档；口径与 tagStats 的 isObject 一致）。
    /// 「标了对象」= tags 与它有交集，「带了标签」= tags 里有它以外的名字
    var objectTagNames: Set<String> {
        Set(catalog.tags.filter { catalog.isObjectTag($0) }.map(\.name))
    }

    @discardableResult
    func createGroup(name: String) -> FinanceTagGroup? {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let nextOrder = (catalog.groups.map(\.sortOrder).max() ?? 1) + 1
        let group = FinanceTagGroup(
            id: UUID().uuidString,
            name: cleaned,
            isObjectGroup: false,
            sortOrder: nextOrder
        )
        catalog.groups.append(group)
        persistCatalog()
        return group
    }

    func renameGroup(id: String, newName: String) {
        let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              let idx = catalog.groups.firstIndex(where: { $0.id == id }) else { return }
        catalog.groups[idx].name = cleaned
        persistCatalog()
    }

    func deleteGroup(id: String) {
        guard let idx = catalog.groups.firstIndex(where: { $0.id == id }),
              !catalog.groups[idx].isBuiltIn else { return }
        // 组内标签迁回默认普通标签组
        for i in catalog.tags.indices where catalog.tags[i].groupId == id {
            catalog.tags[i].groupId = FinanceTagGroup.generalGroupId
            catalog.tags[i].updatedAt = Date()
        }
        catalog.groups.remove(at: idx)
        persistCatalog()
    }

    // MARK: - 标签增删改、归档与合并

    @discardableResult
    func createTag(
        name: String,
        groupId: String = FinanceTagGroup.generalGroupId,
        aliases: [String] = []
    ) -> FinanceTagItem? {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if let existingIdx = catalog.tags.firstIndex(where: { $0.name.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            // 若已存在且被归档，恢复启用并合并别名
            catalog.tags[existingIdx].isArchived = false
            let mergedAliases = deduplicateStrings(catalog.tags[existingIdx].aliases + aliases, excluding: catalog.tags[existingIdx].name)
            catalog.tags[existingIdx].aliases = mergedAliases
            catalog.tags[existingIdx].updatedAt = Date()
            persistCatalog()
            return catalog.tags[existingIdx]
        }

        let validGroupId = catalog.groups.contains(where: { $0.id == groupId })
            ? groupId
            : FinanceTagGroup.generalGroupId
        let nextOrder = (catalog.tags.filter { $0.groupId == validGroupId }.map(\.sortOrder).max() ?? -1) + 1
        let now = Date()
        let item = FinanceTagItem(
            id: UUID(),
            name: cleaned,
            groupId: validGroupId,
            aliases: deduplicateStrings(aliases, excluding: cleaned),
            isArchived: false,
            sortOrder: nextOrder,
            createdAt: now,
            updatedAt: now
        )
        catalog.tags.append(item)
        persistCatalog()
        return item
    }

    /// 改标签。
    /// 返回 `.duplicateName` 表示这次保存整次被拒、什么都没写：新名字与另一个标签完全相同
    ///（重名请走 mergeTags 合并）。只改了类型 / 识别词、名字没动的不算重名。
    @discardableResult
    func updateTag(
        id: UUID,
        name: String? = nil,
        groupId: String? = nil,
        aliases: [String]? = nil,
        isArchived: Bool? = nil
    ) -> FinanceTagSaveOutcome {
        guard let idx = catalog.tags.firstIndex(where: { $0.id == id }) else { return .saved }
        let oldName = catalog.tags[idx].name

        if let rawName = name {
            let cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty, cleaned != oldName {
                // 不允许重名为其他已有标签（合并请走 mergeTags）。重名时整次保存都不写：
                // 只落下类型 / 识别词的话，用户看到报错后选「放弃」，其实已经改了一半
                guard !catalog.tags.contains(where: { $0.id != id && $0.name == cleaned }) else {
                    return .duplicateName
                }
                catalog.tags[idx].name = cleaned
                replaceTagNameInTransactions(from: oldName, to: cleaned)
            }
        }
        if let groupId, catalog.groups.contains(where: { $0.id == groupId }) {
            catalog.tags[idx].groupId = groupId
        }
        if let aliases {
            catalog.tags[idx].aliases = deduplicateStrings(aliases, excluding: catalog.tags[idx].name)
        }
        if let isArchived {
            catalog.tags[idx].isArchived = isArchived
        }
        catalog.tags[idx].updatedAt = Date()
        persistCatalog()
        return .saved
    }

    func deleteTag(id: UUID, removeFromTransactions: Bool = true) {
        guard let idx = catalog.tags.firstIndex(where: { $0.id == id }) else { return }
        let removedName = catalog.tags[idx].name
        catalog.tags.remove(at: idx)
        if removeFromTransactions {
            removeTagNameFromTransactions(removedName)
        }
        persistCatalog()
    }

    /// 合并重复标签：把 sourceIds 全部合并进 targetId（保留目标名，合并别名，批量替换流水）
    func mergeTags(sourceIds: [UUID], into targetId: UUID) {
        guard let targetIdx = catalog.tags.firstIndex(where: { $0.id == targetId }) else { return }
        let targetName = catalog.tags[targetIdx].name
        var extraAliases = catalog.tags[targetIdx].aliases
        var sourceNames: [String] = []

        for sourceId in sourceIds where sourceId != targetId {
            if let s = catalog.tags.first(where: { $0.id == sourceId }) {
                sourceNames.append(s.name)
                extraAliases.append(s.name)
                extraAliases.append(contentsOf: s.aliases)
            }
        }
        guard !sourceNames.isEmpty else { return }

        for name in sourceNames {
            replaceTagNameInTransactions(from: name, to: targetName)
        }

        catalog.tags[targetIdx].aliases = deduplicateStrings(extraAliases, excluding: targetName)
        catalog.tags[targetIdx].updatedAt = Date()
        catalog.tags.removeAll { sourceIds.contains($0.id) && $0.id != targetId }
        persistCatalog()
    }

    /// 同步历史流水里已经存在、但尚未入目录的标签（如早期导入或 AI 写入的标签）
    func syncOrphanTagsFromTransactions() {
        let allTx = fetchActiveTransactions()
        var existingNames = Set(catalog.tags.map(\.name))
        var changed = false
        for tx in allTx {
            for raw in tx.tags ?? [] {
                let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty, !existingNames.contains(cleaned) else { continue }
                let now = Date()
                let nextOrder = (catalog.tags.filter { $0.groupId == FinanceTagGroup.generalGroupId }.map(\.sortOrder).max() ?? -1) + 1
                catalog.tags.append(
                    FinanceTagItem(
                        id: UUID(),
                        name: cleaned,
                        groupId: FinanceTagGroup.generalGroupId,
                        aliases: [],
                        isArchived: false,
                        sortOrder: nextOrder,
                        createdAt: now,
                        updatedAt: now
                    )
                )
                existingNames.insert(cleaned)
                changed = true
            }
        }
        if changed {
            persistCatalog()
        }
    }

    // MARK: - 记一笔智能联想推荐

    func recommendedTags(for category: Category?, note: String?, limit: Int = 5) -> [FinanceTagItem] {
        var scores: [String: Int] = [:]

        // 1. 名称直接命中加高权重
        if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let directHits = FinanceTagMatcher.matchExistingTags(in: [note], catalog: catalog)
            for tag in directHits {
                scores[tag.name, default: 0] += 100
            }
        }

        // 2. 同科目历史高频搭配
        let activeNameSet = Set(allActiveTags.map(\.name))
        let request = Transaction.fetchRequest()
        if let category {
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "category == %@", category),
                Transaction.notDeletedPredicate
            ])
        } else {
            request.predicate = Transaction.notDeletedPredicate
        }
        if let txs = try? context.fetch(request) {
            for tx in txs {
                for tagName in tx.tags ?? [] where activeNameSet.contains(tagName) {
                    scores[tagName, default: 0] += 1
                }
            }
        }

        return scores
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .compactMap { name, _ in allActiveTags.first(where: { $0.name == name }) }
    }

    // MARK: - 高频商户发现与采纳

    /// 从指定交易集合（或全部未删流水）扫描出现 >= minCount 次的高频商户候选
    func discoverFrequentMerchants(
        from transactions: [Transaction]? = nil,
        minCount: Int = 3,
        limit: Int = 12
    ) -> [FrequentMerchantCandidate] {
        let source = transactions ?? fetchActiveTransactions()
        let existingLower = Set(
            catalog.tags.flatMap { [$0.name.lowercased()] + $0.aliases.map { $0.lowercased() } }
        )
        let ignoredSet = Set(catalog.ignoredMerchantKeys)

        struct VariantBucket {
            var count: Int = 0
            var amount: Decimal = 0
            var txIDs: [UUID] = []
        }

        struct MerchantBucket {
            var displayName: String
            var variants: [String: VariantBucket] = [:]
            var count: Int = 0
            var totalAmount: Decimal = 0
            var txIDs: [UUID] = []
        }

        var buckets: [String: MerchantBucket] = [:]
        var eligibleEntries: [(tx: Transaction, normalized: String, raw: String, key: String)] = []

        for tx in source {
            guard !tx.isTransfer, !tx.isReconciliationAdjustment, !tx.isRefund else { continue }
            guard let rawNote = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines), !rawNote.isEmpty else { continue }
            guard !FinanceTagMatcher.isGenericOrInvalidMerchant(rawNote) else { continue }

            let normalized = FinanceTagMatcher.normalizeMerchantName(rawNote)
            let key = FinanceTagMatcher.merchantKey(normalized)
            guard !key.isEmpty,
                  !existingLower.contains(normalized.lowercased()),
                  !ignoredSet.contains(key) else { continue }

            eligibleEntries.append((tx, normalized, rawNote, key))
            var bucket = buckets[key] ?? MerchantBucket(displayName: normalized)
            var vb = bucket.variants[rawNote] ?? VariantBucket()
            vb.count += 1
            vb.amount += tx.amountAsDecimal
            vb.txIDs.append(tx.id)
            bucket.variants[rawNote] = vb
            bucket.count += 1
            bucket.totalAmount += tx.amountAsDecimal
            bucket.txIDs.append(tx.id)
            buckets[key] = bucket
        }

        // 第一阶段：精确归一后已达标的商户
        var results: [FrequentMerchantCandidate] = buckets
            .filter { $0.value.count >= minCount }
            .map { key, b in
                let variantList = b.variants
                    .map { rawName, vb in
                        FrequentMerchantVariant(
                            rawName: rawName,
                            count: vb.count,
                            amount: vb.amount,
                            transactionIDs: vb.txIDs
                        )
                    }
                    .sorted { lhs, rhs in
                        if lhs.count != rhs.count { return lhs.count > rhs.count }
                        return lhs.amount > rhs.amount
                    }
                return FrequentMerchantCandidate(
                    id: key,
                    displayName: b.displayName,
                    normalizedKey: key,
                    variants: variantList,
                    transactionCount: b.count,
                    totalAmount: b.totalAmount,
                    transactionIDs: b.txIDs
                )
            }
        var emittedKeys = Set(results.map(\.normalizedKey))

        // 第二阶段：对未达标的剩余连续名称（如截图记账「麦当劳早餐」「麦当劳双吉」「山姆买猫砂」）做公共前缀聚类
        let unclaimed = eligibleEntries.filter { (buckets[$0.key]?.count ?? 0) < minCount }
        let prefixClusters = FinanceTagMatcher.clusterByCommonPrefix(
            entries: unclaimed.map { item in
                let topCatKey = item.tx.category?.parentId?.uuidString ?? item.tx.category?.id.uuidString
                return (item.normalized, item.raw, topCatKey)
            },
            minCount: minCount
        )
        for cluster in prefixClusters {
            let key = FinanceTagMatcher.merchantKey(cluster.displayName)
            guard !key.isEmpty,
                  !emittedKeys.contains(key),
                  !existingLower.contains(cluster.displayName.lowercased()),
                  !ignoredSet.contains(key) else { continue }
            let matchedItems = cluster.indices.map { unclaimed[$0] }
            var vbMap: [String: VariantBucket] = [:]
            for item in matchedItems {
                var vb = vbMap[item.raw] ?? VariantBucket()
                vb.count += 1
                vb.amount += item.tx.amountAsDecimal
                vb.txIDs.append(item.tx.id)
                vbMap[item.raw] = vb
            }
            let variantList = vbMap
                .map { rawName, vb in
                    FrequentMerchantVariant(
                        rawName: rawName,
                        count: vb.count,
                        amount: vb.amount,
                        transactionIDs: vb.txIDs
                    )
                }
                .sorted { lhs, rhs in
                    if lhs.count != rhs.count { return lhs.count > rhs.count }
                    return lhs.amount > rhs.amount
                }
            let total = matchedItems.reduce(Decimal(0)) { $0 + $1.tx.amountAsDecimal }
            results.append(
                FrequentMerchantCandidate(
                    id: key,
                    displayName: cluster.displayName,
                    normalizedKey: key,
                    variants: variantList,
                    transactionCount: matchedItems.count,
                    totalAmount: total,
                    transactionIDs: matchedItems.map(\.tx.id)
                )
            )
            emittedKeys.insert(key)
        }

        return results
            .sorted { lhs, rhs in
                if lhs.transactionCount != rhs.transactionCount {
                    return lhs.transactionCount > rhs.transactionCount
                }
                return lhs.totalAmount > rhs.totalAmount
            }
            .prefix(limit)
            .map { $0 }
    }

    /// 采纳一个高频商户为标签：新建标签 + 沉淀保留变体为自动识别词 + 批量回填保留的历史流水
    @discardableResult
    func adoptMerchantCandidate(
        _ candidate: FrequentMerchantCandidate,
        selectedVariantNames: Set<String>? = nil,
        groupId: String = FinanceTagGroup.generalGroupId
    ) -> Int {
        let chosenVariants: [FrequentMerchantVariant]
        if let selectedVariantNames {
            chosenVariants = candidate.variants.filter { selectedVariantNames.contains($0.rawName) }
        } else {
            chosenVariants = candidate.variants
        }
        guard !chosenVariants.isEmpty else { return 0 }

        let aliases = chosenVariants
            .map { FinanceTagMatcher.normalizeMerchantName($0.rawName) }
            .filter { !$0.isEmpty && $0 != candidate.displayName }
        guard let tag = createTag(name: candidate.displayName, groupId: groupId, aliases: aliases) else {
            return 0
        }
        let targetIDs = chosenVariants.flatMap(\.transactionIDs)
        let txs = fetchTransactions(byIDs: targetIDs)
        return batchApplyTag(tag.name, to: txs)
    }

    func ignoreMerchantCandidate(_ normalizedKey: String) {
        if !catalog.ignoredMerchantKeys.contains(normalizedKey) {
            catalog.ignoredMerchantKeys.append(normalizedKey)
            persistCatalog()
        }
    }

    // MARK: - 历史批量补标

    /// 按关键词搜索尚未打上指定标签的历史流水
    func findHistoricalTransactions(
        matching keyword: String,
        excludingTag tagName: String? = nil,
        limit: Int = 200
    ) -> [Transaction] {
        let cleaned = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return [] }

        let all = fetchActiveTransactions()
        return all.filter { tx in
            guard !tx.isTransfer, !tx.isReconciliationAdjustment, !tx.isRefund else { return false }
            if let tagName, (tx.tags ?? []).contains(tagName) { return false }
            let haystack = [tx.note, tx.remark].compactMap { $0?.lowercased() }.joined(separator: " ")
            return haystack.contains(cleaned)
        }
        .prefix(limit)
        .map { $0 }
    }

    /// 按标签名及全部别名搜索未打标的历史流水
    func findHistoricalTransactions(for tag: FinanceTagItem, limit: Int = 200) -> [Transaction] {
        let keywords = ([tag.name] + tag.aliases)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !keywords.isEmpty else { return [] }

        let all = fetchActiveTransactions()
        return all.filter { tx in
            guard !tx.isTransfer, !tx.isReconciliationAdjustment, !tx.isRefund else { return false }
            if (tx.tags ?? []).contains(tag.name) { return false }
            let haystack = [tx.note, tx.remark].compactMap { $0?.lowercased() }.joined(separator: " ")
            return keywords.contains { haystack.contains($0) }
        }
        .prefix(limit)
        .map { $0 }
    }

    @discardableResult
    func batchApplyTag(_ tagName: String, to transactions: [Transaction]) -> Int {
        guard !transactions.isEmpty else { return 0 }
        let targetIDs = Set(transactions.map(\.id))
        var appliedCount = 0

        for tx in transactions {
            var current = tx.tags ?? []
            if !current.contains(tagName) {
                current.append(tagName)
                tx.tags = current
                tx.updatedAt = Date()
                appliedCount += 1
            }
        }

        // 同步联动名下退款笔，保持退款继承原交易标签的不变式
        let refunds = fetchActiveTransactions().filter {
            guard let origId = $0.refundOfTransactionId else { return false }
            return targetIDs.contains(origId)
        }
        for refund in refunds {
            var current = refund.tags ?? []
            if !current.contains(tagName) {
                current.append(tagName)
                refund.tags = current
                refund.updatedAt = Date()
            }
        }

        if appliedCount > 0 {
            try? context.save()
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        }
        return appliedCount
    }

    // MARK: - 统计与详情查询

    func transactionCount(forTag tagName: String) -> Int {
        fetchActiveTransactions().filter {
            !$0.isTransfer && !$0.isReconciliationAdjustment && !$0.isRefund && ($0.tags ?? []).contains(tagName)
        }.count
    }

    /// 计算时间范围内所有有流水的标签统计（严格按净支出：退款自动负冲，支持统计页全局筛选 scope）
    /// range 上界按统计页口径为排他上界（与 getStatisticsTransactions 的半开区间一致）
    func tagStats(in range: ClosedRange<Date>? = nil, scope: StatisticsScope = .all) -> [FinanceTagStat] {
        syncOrphanTagsFromTransactions()
        let txs = fetchActiveTransactions().filter { tx in
            guard !tx.isTransfer, !tx.isReconciliationAdjustment else { return false }
            guard tx.statisticsType == .expense else { return false }
            guard scope.matches(accountId: tx.account?.id, projectId: tx.financeProjectId, tags: tx.tags ?? []) else { return false }
            if let range {
                return tx.date >= range.lowerBound && tx.date < range.upperBound
            }
            return true
        }

        var amountMap: [String: Decimal] = [:]
        var countMap: [String: Int] = [:]

        for tx in txs {
            guard let tags = tx.tags, !tags.isEmpty else { continue }
            for name in Set(tags) {
                amountMap[name, default: 0] += tx.statisticsAmount
                if !tx.isRefund {
                    countMap[name, default: 0] += 1
                }
            }
        }

        var catalogMap: [String: FinanceTagItem] = [:]
        for item in catalog.tags {
            catalogMap[item.name] = item
        }

        return amountMap.compactMap { name, netAmount in
            let count = countMap[name] ?? 0
            guard count > 0 || netAmount != 0 else { return nil }
            let item = catalogMap[name]
            let groupId = item?.groupId ?? FinanceTagGroup.generalGroupId
            let isObj = item.map { catalog.isObjectTag($0) } ?? false
            return FinanceTagStat(
                name: name,
                groupId: groupId,
                isObject: isObj,
                netExpense: max(0, netAmount),
                count: count
            )
        }
        .sorted { lhs, rhs in
            if lhs.netExpense != rhs.netExpense { return lhs.netExpense > rhs.netExpense }
            return lhs.count > rhs.count
        }
    }

    /// 统计页标签明细的月度柱图：同一标签截至 anchor 所在月的近 N 个月净支出，
    /// 取数跟随统计口径与全局筛选范围（与明细列表同一批账）
    func statisticsMonthlySeries(
        forTag tagName: String,
        months: Int = 6,
        anchor: Date,
        scope: StatisticsScope
    ) async -> [FinanceTagMonthPoint] {
        let calendar = Calendar.current
        guard let anchorMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: anchor)),
              let windowStart = calendar.date(byAdding: .month, value: -(months - 1), to: anchorMonth),
              let windowEnd = calendar.date(byAdding: .month, value: 1, to: anchorMonth) else {
            return []
        }
        let txs = await statisticsDetailTransactions(for: .tag(tagName), from: windowStart, to: windowEnd, scope: scope)
        return Self.monthPoints(of: txs, months: months, anchor: anchor)
    }

    /// 统计页标签明细：本期命中该目标的支出侧交易（统计口径，退款笔按负支出留在列表里）。
    /// from/to 为半开区间；对象 / 标签条件由 getStatisticsTransactions 取数后统一过滤
    func statisticsDetailTransactions(
        for target: FinanceTagDetailTarget,
        from start: Date,
        to end: Date,
        scope: StatisticsScope
    ) async -> [Transaction] {
        let transactions = (try? await FinanceRepository.shared.getStatisticsTransactions(
            from: start, to: end, scope: scope
        )) ?? []
        let objectNames = objectTagNames
        return transactions.filter { tx in
            guard tx.statisticsType == .expense else { return false }
            let tags = tx.tags ?? []
            switch target {
            case .tag(let name):
                return tags.contains(name)
            case .noObject:
                return objectNames.isDisjoint(with: tags)
            case .noTag:
                return tags.allSatisfy { objectNames.contains($0) }
            }
        }
    }

    /// 把一批支出侧交易按自然月聚成月度净支出柱点（截至 anchor 所在月的近 months 个月）
    private static func monthPoints(of txs: [Transaction], months: Int, anchor: Date) -> [FinanceTagMonthPoint] {
        let cal = Calendar.current
        var points: [FinanceTagMonthPoint] = []

        for offset in stride(from: -(months - 1), through: 0, by: 1) {
            guard let monthDate = cal.date(byAdding: .month, value: offset, to: anchor),
                  let interval = cal.dateInterval(of: .month, for: monthDate) else { continue }
            let monthSum = txs
                .filter { $0.date >= interval.start && $0.date < interval.end }
                .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
            let monthNum = cal.component(.month, from: monthDate)
            points.append(
                FinanceTagMonthPoint(
                    label: "\(monthNum)月",
                    amount: max(0, monthSum),
                    isCurrent: offset == 0
                )
            )
        }
        return points
    }

    // MARK: - 内部 CoreData 辅助

    private func fetchActiveTransactions() -> [Transaction] {
        let request = Transaction.fetchRequest()
        request.predicate = Transaction.notDeletedPredicate
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        let raw = (try? context.fetch(request)) ?? []
        return DuplicateRowFilter.deduplicatingCopies(raw)
    }

    private func fetchTransactions(byIDs ids: [UUID]) -> [Transaction] {
        guard !ids.isEmpty else { return [] }
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "id IN %@", ids),
            Transaction.notDeletedPredicate
        ])
        let raw = (try? context.fetch(request)) ?? []
        return DuplicateRowFilter.deduplicatingCopies(raw)
    }

    private func replaceTagNameInTransactions(from oldName: String, to newName: String) {
        let all = fetchActiveTransactions()
        var touched = false
        for tx in all {
            guard var tags = tx.tags, tags.contains(oldName) else { continue }
            tags = tags.map { $0 == oldName ? newName : $0 }
            // 去重保序
            var seen = Set<String>()
            tags = tags.filter { seen.insert($0).inserted }
            tx.tags = tags.isEmpty ? nil : tags
            tx.updatedAt = Date()
            touched = true
        }
        if touched {
            try? context.save()
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        }
    }

    private func removeTagNameFromTransactions(_ targetName: String) {
        let all = fetchActiveTransactions()
        var touched = false
        for tx in all {
            guard var tags = tx.tags, tags.contains(targetName) else { continue }
            tags.removeAll { $0 == targetName }
            tx.tags = tags.isEmpty ? nil : tags
            tx.updatedAt = Date()
            touched = true
        }
        if touched {
            try? context.save()
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        }
    }

    private func deduplicateStrings(_ list: [String], excluding excluded: String) -> [String] {
        var seen = Set<String>([excluded.lowercased()])
        var result: [String] = []
        for raw in list {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
}
