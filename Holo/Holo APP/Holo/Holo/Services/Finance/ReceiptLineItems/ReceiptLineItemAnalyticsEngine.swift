//
//  ReceiptLineItemAnalyticsEngine.swift
//  Holo
//
//  购物小账接入 Holo AI · 纯值确定性分析内核（iOS + Mac 共享核心）
//
//  核心不变量（严禁违背）：
//  1. 主账单管总额，明细只做拆解，严禁双计；
//  2. item.paidAmount 即该行实付总价（如饭团 2 个 paidAmount=19.60），绝不再乘 quantity；
//  3. 未分配到商品的部分退款绝不强行均摊到单品 paidAmount，主账单净额对齐财务统计；
//  4. 全额退款交易与已软删交易不计入有效购买与单品分析；
//  5. 缺规格、缺数量或零基价时不给无依据单位价与涨幅；
//  6. 品牌/部位/等级等明显不同的同名商品绝不合并，低置信度标注需用户辨认；
//  7. 至少 3 个有效购买日才默认用近期购买间隔中位数估计补货窗口，不断言库存；
//  8. 所有进入对话/快照/台账的文本一律经过 ReceiptPrivacySanitizer 脱敏，
//     绝不传出小票原图、会员号、支付凭据或二维码链接。
//

import Foundation

// MARK: - 隐私脱敏防线

nonisolated enum ReceiptPrivacySanitizer {

    private static let labeledSecretPatterns: [String] = [
        #"(?:会员号|会员卡号?|VIP号?|卡号|卡尾号|交易单号|商户单号|支付单号|订单号|流水号|参考号|授权码|批次号|终端号|凭证号)\s*[:：#]?\s*[A-Za-z0-9\*_-]{4,}"#,
        #"(?:二维码|条形码|QR(?:\s*code)?)\s*[:：=]\s*\S+"#,
        #"data:image/\S+"#,
        #"https?://\S+"#,
        #"(?<!\d)\d{12,}(?!\d)"#
    ]

    /// 预编译的脱敏正则。此前每脱敏一段文本都重新编译这 5 条正则，聊天查账逐行脱敏时
    /// 成了本地处理的主要耗时（一万笔要跑好几秒）。NSRegularExpression 自身线程安全，用不可变容器承载。
    private static let secretRegexes = SecretRegexes()

    private final class SecretRegexes: @unchecked Sendable {
        let items: [NSRegularExpression] = labeledSecretPatterns.compactMap {
            try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
        }
    }

    static func sanitizeText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var text = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        for regex in secretRegexes.items {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "[已脱敏]")
        }
        text = text.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func sanitizeItemName(_ raw: String) -> String {
        sanitizeText(raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 履约杂费 / 购物袋识别器（单笔可见，默认不污染排行、频率、比价与补货）

nonisolated enum ReceiptNonProductClassifier {

    /// 显式白名单：属于真实日用消耗品，绝不能误判成结账购物袋杂费
    private static let realProductWhitelist: [String] = [
        "垃圾袋", "保鲜袋", "密封袋", "收纳袋", "真空袋", "拾便袋", "储奶袋",
        "茶包", "面膜袋", "洗衣袋", "文件袋", "压缩袋", "冰袋敷贴", "暖宝宝",
        "trash bag", "garbage bag", "ziploc", "storage bag", "freezer bag"
    ]

    private static let ancillaryKeywords: [String] = [
        "购物袋", "塑料袋", "环保袋", "手提袋", "无纺布袋", "保温袋", "冷藏袋", "冰袋",
        "包装费", "打包费", "餐盒费", "餐盒", "餐具费", "一次性餐具", "筷子费",
        "配送费", "运费", "跑腿费", "快递费", "邮费", "外送费", "基础运费", "服务费",
        "shopping bag", "plastic bag", "carry bag", "tote fee", "bag fee",
        "delivery fee", "shipping fee", "packaging fee", "service fee"
    ]

    static func isAncillaryFeeOrBag(name: String, rawName: String? = nil) -> Bool {
        let combined = "\(name) \(rawName ?? "")".lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty else { return false }
        if realProductWhitelist.contains(where: { combined.contains($0) }) {
            return false
        }
        return ancillaryKeywords.contains(where: { combined.contains($0) })
    }

    static func isAncillaryFeeOrBag(_ item: ReceiptLedgerItem) -> Bool {
        isAncillaryFeeOrBag(name: item.normalizedName, rawName: item.rawName)
    }

    static func queryExplicitlyTargetsAncillary(_ query: String?) -> Bool {
        guard let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return isAncillaryFeeOrBag(name: query)
    }
}

// MARK: - 连锁商家中英文别名归并

nonisolated enum ReceiptMerchantNormalizer {

    private static let aliasGroups: [[String]] = [
        ["山姆", "山姆会员店", "山姆会员商店", "山姆极速达", "sams club", "sam's club", "sam’s club", "samsclub", "member's mark"],
        ["盒马", "盒马鲜生", "盒马邻里", "盒马nb", "盒马x会员店", "freshippo", "hema"],
        ["开市客", "costco"],
        ["罗森", "lawson"],
        ["全家", "familymart", "family mart"],
        ["7-11", "711", "7eleven", "7-eleven", "seven eleven"],
        ["星巴克", "starbucks"],
        ["瑞幸", "瑞幸咖啡", "luckin", "luckin coffee"],
        ["沃尔玛", "walmart"],
        ["麦德龙", "metro"],
        ["京东", "jd", "jd.com", "京东超市", "京东七鲜"],
        ["淘宝", "天猫", "tmall", "taobao", "天猫超市"],
        ["叮咚", "叮咚买菜"],
        ["美团", "美团买菜", "小象超市"],
        ["永辉", "永辉超市"]
    ]

    static func merchantMatches(text: String, query: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let q = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !q.isEmpty else { return false }
        if t.contains(q) { return true }
        for group in aliasGroups {
            let queryHits = group.contains(where: { q.contains($0) || $0.contains(q) })
            if queryHits && group.contains(where: { t.contains($0) }) {
                return true
            }
        }
        return false
    }
}

// MARK: - 多币种识别与规范化

nonisolated enum ReceiptCurrencyHelper {
    static func inferCurrency(explicit: String? = nil, hints: [String?] = []) -> String {
        if let exp = explicit?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !exp.isEmpty, exp.count == 3 {
            return exp
        }
        let hay = hints.compactMap { $0 }.joined(separator: " ").uppercased()
        if hay.contains("USD") || hay.contains("US$") { return "USD" }
        if hay.contains("HKD") || hay.contains("HK$") { return "HKD" }
        if hay.contains("JPY") || hay.contains("JP¥") || hay.contains("日元") { return "JPY" }
        if hay.contains("EUR") || hay.contains("€") { return "EUR" }
        if hay.contains("GBP") || hay.contains("£") { return "GBP" }
        return "CNY"
    }
}

// MARK: - 纯值输入模型

nonisolated struct ReceiptLedgerItem: Sendable, Equatable, Identifiable {
    let id: UUID
    let transactionId: UUID
    let rawName: String
    let normalizedName: String
    let brand: String?
    let merchant: String?
    let specText: String?
    let standardAmount: Double?
    let standardUnit: String?   // "g" | "ml" | "pcs"
    let displayUnitWord: String?
    let quantity: Double
    let listAmount: Decimal
    let paidAmount: Decimal
    let categoryId: UUID?
    let categoryName: String?
    let attributeTags: [String]
    let needsReview: Bool
    let reviewHint: String?
    let purchasedAt: Date
    let currencyCode: String

    init(
        id: UUID,
        transactionId: UUID,
        rawName: String,
        normalizedName: String,
        brand: String?,
        merchant: String?,
        specText: String?,
        standardAmount: Double?,
        standardUnit: String?,
        displayUnitWord: String?,
        quantity: Double,
        listAmount: Decimal,
        paidAmount: Decimal,
        categoryId: UUID?,
        categoryName: String?,
        attributeTags: [String],
        needsReview: Bool,
        reviewHint: String?,
        purchasedAt: Date,
        currencyCode: String = "CNY"
    ) {
        self.id = id
        self.transactionId = transactionId
        self.rawName = rawName
        self.normalizedName = normalizedName
        self.brand = brand
        self.merchant = merchant
        self.specText = specText
        self.standardAmount = standardAmount
        self.standardUnit = standardUnit
        self.displayUnitWord = displayUnitWord
        self.quantity = quantity
        self.listAmount = listAmount
        self.paidAmount = paidAmount
        self.categoryId = categoryId
        self.categoryName = categoryName
        self.attributeTags = attributeTags
        self.needsReview = needsReview
        self.reviewHint = reviewHint
        self.purchasedAt = purchasedAt
        self.currencyCode = currencyCode
    }

    var isAncillaryFee: Bool {
        ReceiptNonProductClassifier.isAncillaryFeeOrBag(self)
    }

    var isFreeGift: Bool {
        paidAmount <= 0
    }

    /// 单件/每包实付价（paidAmount 已经是该行总实付，绝不再乘 quantity）
    var perPackPaidAmount: Double? {
        guard quantity > 0 else { return nil }
        let paid = NSDecimalNumber(decimal: paidAmount).doubleValue
        guard paid >= 0 else { return nil }
        return ReceiptLineItemAnalyticsEngine.round2(paid / quantity)
    }

    /// 折算标准单位价：g → ¥/kg；ml → ¥/L；pcs → ¥/件词
    var unitPricePerStandard: Double? {
        guard let standardAmount, standardAmount > 0, let standardUnit else { return nil }
        let paid = NSDecimalNumber(decimal: paidAmount).doubleValue
        guard paid > 0, quantity > 0 else { return nil }
        switch standardUnit {
        case "g":
            return ReceiptLineItemAnalyticsEngine.round2(paid / (standardAmount / 1000.0))
        case "ml":
            return ReceiptLineItemAnalyticsEngine.round2(paid / (standardAmount / 1000.0))
        case "pcs":
            return ReceiptLineItemAnalyticsEngine.round2(paid / standardAmount)
        default:
            return nil
        }
    }

    /// 重量商品的每斤价格（1 斤 = 500 g = kg 价格 / 2）
    var unitPricePerJin: Double? {
        guard standardUnit == "g", let standardAmount, standardAmount > 0 else { return nil }
        let paid = NSDecimalNumber(decimal: paidAmount).doubleValue
        guard paid > 0, quantity > 0 else { return nil }
        return ReceiptLineItemAnalyticsEngine.round2(paid / (standardAmount / 500.0))
    }

    var unitPriceLabel: String? {
        guard let perStd = unitPricePerStandard, let standardUnit else { return nil }
        switch standardUnit {
        case "g": return String(format: "¥%.2f/kg", perStd)
        case "ml": return String(format: "¥%.2f/L", perStd)
        case "pcs": return String(format: "¥%.2f/%@", perStd, displayUnitWord ?? "件")
        default: return nil
        }
    }

    var incomparableUnitReason: String? {
        guard quantity > 0 else { return "缺少有效购买数量，无法计算单位价" }
        let paid = NSDecimalNumber(decimal: paidAmount).doubleValue
        guard paid > 0 else { return "实付金额为 0 或无效，无法计算单位价与涨幅" }
        guard let standardUnit, let standardAmount, standardAmount > 0 else {
            return "缺少可换算的重量/体积/件数规格，无法计算单位价"
        }
        if standardUnit != "g" && standardUnit != "ml" && standardUnit != "pcs" {
            return "规格单位不可换算，无法计算单位价"
        }
        return nil
    }

    static func make(
        from snap: TransactionLineItemSnapshot,
        fallbackMerchant: String?,
        categoryNamesByID: [UUID: String]
    ) -> ReceiptLedgerItem {
        let resolvedSpec = snap.specText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptySpec = (resolvedSpec?.isEmpty == false) ? resolvedSpec : nil
        // 若 specText 为空且未显式持有 standardUnit，则视为无规格；若 specText 存在，优先走确定性解析确保口径统一
        let parsedSpec: ReceiptSpecUnitCalculator.ParsedSpec? = {
            guard let nonEmptySpec else { return nil }
            return ReceiptSpecUnitCalculator.parseSpec(nonEmptySpec, quantity: snap.quantity)
        }()
        let stdAmount: Double?
        let stdUnit: String?
        let displayWord: String?
        if let parsedSpec {
            stdAmount = parsedSpec.standardAmount
            stdUnit = parsedSpec.standardUnit
            displayWord = parsedSpec.displayUnitWord
        } else if nonEmptySpec == nil {
            stdAmount = nil
            stdUnit = nil
            displayWord = nil
        } else if let rawStd = snap.standardAmount, rawStd > 0,
                  let rawUnit = snap.standardUnit, ["g", "ml", "pcs"].contains(rawUnit) {
            stdAmount = rawStd
            stdUnit = rawUnit
            displayWord = rawUnit == "g" ? "kg" : (rawUnit == "ml" ? "L" : "件")
        } else {
            stdAmount = nil
            stdUnit = nil
            displayWord = nil
        }

        let resolvedCatName: String? = snap.categoryId.flatMap { categoryNamesByID[$0] }
            ?? snap.categoryCandidate
        let inferredCurrency = ReceiptCurrencyHelper.inferCurrency(
            hints: [snap.merchant, fallbackMerchant, snap.rawName, snap.unitPriceLabel]
        )
        return ReceiptLedgerItem(
            id: snap.id,
            transactionId: snap.transactionId,
            rawName: ReceiptPrivacySanitizer.sanitizeItemName(snap.rawName),
            normalizedName: ReceiptPrivacySanitizer.sanitizeItemName(snap.normalizedName),
            brand: ReceiptPrivacySanitizer.sanitizeText(snap.brand),
            merchant: ReceiptPrivacySanitizer.sanitizeText(snap.merchant ?? fallbackMerchant),
            specText: nonEmptySpec,
            standardAmount: stdAmount,
            standardUnit: stdUnit,
            displayUnitWord: displayWord,
            quantity: snap.quantity,
            listAmount: snap.listAmount,
            paidAmount: snap.paidAmount,
            categoryId: snap.categoryId,
            categoryName: ReceiptPrivacySanitizer.sanitizeText(resolvedCatName),
            attributeTags: snap.attributeTags,
            needsReview: snap.needsReview,
            reviewHint: ReceiptPrivacySanitizer.sanitizeText(snap.reviewHint),
            purchasedAt: snap.purchasedAt,
            currencyCode: inferredCurrency
        )
    }
}

nonisolated struct ReceiptLedgerTransaction: Sendable, Equatable, Identifiable {
    var id: UUID { transactionId }
    let transactionId: UUID
    let date: Date
    let merchant: String?
    let note: String?
    let remark: String?
    let categoryName: String
    let parentCategoryName: String?
    let accountName: String?
    let projectName: String?
    let tags: [String]
    let grossAmount: Decimal
    let refundedAmount: Decimal
    let allocationModeRaw: String
    let shippingFee: Decimal
    let discountTotal: Decimal
    let metaResidualAmount: Decimal
    let lineItems: [ReceiptLedgerItem]
    let currencyCode: String

    init(
        transactionId: UUID,
        date: Date,
        merchant: String?,
        note: String?,
        remark: String?,
        categoryName: String,
        parentCategoryName: String?,
        accountName: String?,
        projectName: String?,
        tags: [String],
        grossAmount: Decimal,
        refundedAmount: Decimal,
        allocationModeRaw: String,
        shippingFee: Decimal,
        discountTotal: Decimal,
        metaResidualAmount: Decimal,
        lineItems: [ReceiptLedgerItem],
        currencyCode: String? = nil
    ) {
        self.transactionId = transactionId
        self.date = date
        self.merchant = merchant
        self.note = note
        self.remark = remark
        self.categoryName = categoryName
        self.parentCategoryName = parentCategoryName
        self.accountName = accountName
        self.projectName = projectName
        self.tags = tags
        self.grossAmount = grossAmount
        self.refundedAmount = refundedAmount
        self.allocationModeRaw = allocationModeRaw
        self.shippingFee = shippingFee
        self.discountTotal = discountTotal
        self.metaResidualAmount = metaResidualAmount
        self.lineItems = lineItems
        self.currencyCode = ReceiptCurrencyHelper.inferCurrency(
            explicit: currencyCode,
            hints: [merchant, note, remark]
        )
    }

    /// 主账单净支出（对齐 FinanceRepository 净额口径）
    var netAmount: Decimal {
        let net = grossAmount - max(0, refundedAmount)
        return net > 0 ? net : 0
    }

    var isFullyRefunded: Bool {
        netAmount <= 0 && grossAmount > 0 && refundedAmount >= grossAmount
    }

    /// 存在未分配到单品的部分退款（严禁强行均摊到单品）
    var hasUnallocatedRefund: Bool {
        refundedAmount > 0 && netAmount > 0
    }

    var itemsPaidSum: Decimal {
        lineItems.reduce(Decimal(0)) { $0 + max(0, $1.paidAmount) }
    }

    /// 主账单原额与已识别明细合计的差额（漏拍、手动改总额或未识别商品）
    var residualAmount: Decimal {
        guard !lineItems.isEmpty else { return 0 }
        let diff = grossAmount - itemsPaidSum
        if abs(NSDecimalNumber(decimal: diff).doubleValue) > 0.005 {
            return max(0, diff)
        }
        return max(0, metaResidualAmount)
    }

    var hasPartialRecognition: Bool {
        guard !lineItems.isEmpty else { return false }
        return allocationModeRaw == "partial_with_residual"
            || residualAmount > (Decimal(string: "0.005") ?? 0.005)
    }

    var hasLineItems: Bool { !lineItems.isEmpty }
}

// MARK: - 筛选器

nonisolated struct ReceiptQueryFilter: Sendable, Equatable {
    var startDate: Date?
    var endDate: Date?
    var transactionId: UUID?
    var merchantKeyword: String?
    var accountOrProjectKeyword: String?
    var categoryKeyword: String?
    var itemKeyword: String?
    var generalKeyword: String?
    var excludeKeywords: [String]

    init(
        startDate: Date? = nil,
        endDate: Date? = nil,
        transactionId: UUID? = nil,
        merchantKeyword: String? = nil,
        accountOrProjectKeyword: String? = nil,
        categoryKeyword: String? = nil,
        itemKeyword: String? = nil,
        generalKeyword: String? = nil,
        excludeKeywords: [String] = []
    ) {
        self.startDate = startDate
        self.endDate = endDate
        self.transactionId = transactionId
        self.merchantKeyword = Self.clean(merchantKeyword)
        self.accountOrProjectKeyword = Self.clean(accountOrProjectKeyword)
        self.categoryKeyword = Self.clean(categoryKeyword)
        self.itemKeyword = Self.clean(itemKeyword)
        self.generalKeyword = Self.clean(generalKeyword)
        self.excludeKeywords = excludeKeywords
            .compactMap(Self.clean)
            .map { $0.lowercased() }
    }

    private static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - 商品身份归并与变体防误并

nonisolated struct ReceiptItemIdentity: Sendable, Equatable {
    /// 去掉纯包装规格词后的核心商品名（如「肥牛卷」）
    let baseName: String
    /// 明确区分商品款式的属性词（部位、等级、烘焙度、脱脂/全脂、段位、原切/调理等）
    let variantQualifiers: [String]
    /// 品牌（小写归一）
    let brandKey: String?
    /// 用于合并与比价的唯一变体键（不同品牌或不同款式词绝不合并）
    let variantKey: String
    /// 展示用款式名称
    let displayTitle: String
}

nonisolated enum ReceiptItemIdentityMatcher {

    /// 明显的款式区分词表：命中冲突时严禁合并
    private static let qualifierGroups: [[String]] = [
        // 肉类等级 / 饲养 / 部位 / 加工
        ["m9", "m7", "m6", "m5", "m4", "m3"],
        ["和牛", "安格斯", "澳洲", "进口", "国产", "国产牛"],
        ["谷饲", "草饲"],
        ["原切", "调理", "合成", "整切"],
        ["雪花", "上脑", "眼肉", "西冷", "菲力", "板腱", "牛腩", "胸腹", "肥牛", "后腿", "前腿", "梅花", "五花", "排骨"],
        // 咖啡烘焙 / 豆种 / 工艺 / 形态
        ["浅烘", "中烘", "深烘", "中浅烘", "中深烘"],
        ["意式", "美式", "拼配", "单品", "耶加雪菲", "瑰夏", "曼特宁", "巴西", "哥伦比亚", "肯尼亚", "云南"],
        ["冷萃", "挂耳", "速溶", "冻干", "胶囊", "咖啡豆", "咖啡粉"],
        ["低因", "无因", "脱因"],
        // 乳品 / 饮品属性
        ["脱脂", "低脂", "全脂"],
        ["无糖", "零糖", "0糖", "低糖", "含糖", "微糖"],
        ["有机", "a2", "高钙", "厚乳", "燕麦", "巴氏", "常温", "鲜奶", "纯牛奶"],
        // 奶粉段位 / 常见系列
        ["1段", "2段", "3段", "4段", "一段", "二段", "三段", "四段"],
        ["蓝臻", "铂臻", "星飞帆", "启赋", "爱他美"],
        // 鸡蛋 / 生鲜等级
        ["无菌", "可生食", "土鸡蛋", "草鸡蛋", "鲜鸡蛋", "omega"],
        // 口味 / 等级
        ["特级", "精品", "普通", "原味", "辣味", "香辣", "麻辣", "芝士", "海苔", "金枪鱼", "三文鱼", "牛肉", "鸡肉"]
    ]

    private static let specStripPatterns: [String] = [
        #"\d+(?:\.\d+)?\s*(?:kg|千克|公斤|斤|ml|毫升|l|升|g|克|枚|个|颗|只|包|袋|瓶|罐|盒|片|支|抽|卷|听|桶)\s*[xX×*]\s*\d+(?:\.\d+)?"#,
        #"\d+(?:\.\d+)?\s*[xX×*]\s*\d+(?:\.\d+)?\s*(?:kg|千克|公斤|斤|ml|毫升|l|升|g|克|枚|个|颗|只|包|袋|瓶|罐|盒|片|支|抽|卷|听|桶)"#,
        #"\d+(?:\.\d+)?\s*(?:kg|千克|公斤|斤|ml|毫升|l|升|g|克|枚|个|颗|只|包|袋|瓶|罐|盒|片|支|抽|卷|听|桶)"#,
        #"[xX×*]\s*\d+"#,
        #"(?:袋装|盒装|瓶装|罐装|桶装|箱装|大包装|家庭装|量贩装|分享装|升级装|装)"#,
        #"[()（）\[\]【】]"#
    ]

    /// 常见「品牌前缀」词，去掉后再做核心名对比
    private static let knownNoisePrefixes: [String] = ["member's mark", "mm", "山姆"]

    static func identity(for item: ReceiptLedgerItem, aliases: [String: String] = [:]) -> ReceiptItemIdentity {
        let rawSourceName = item.normalizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let aliasKey = rawSourceName.lowercased().replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        let sourceName: String
        if let mapped = aliases[aliasKey], !mapped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sourceName = mapped.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            sourceName = rawSourceName
        }
        var base = sourceName.lowercased()
        for pattern in specStripPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(base.startIndex..<base.endIndex, in: base)
                base = regex.stringByReplacingMatches(in: base, options: [], range: range, withTemplate: " ")
            }
        }
        base = base.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        if base.isEmpty {
            base = sourceName.lowercased()
        }

        let fullLower = "\(item.brand ?? "") \(sourceName)".lowercased()
        var qualifiers: [String] = []
        for group in qualifierGroups {
            for word in group where fullLower.contains(word) {
                if !qualifiers.contains(word) {
                    qualifiers.append(word)
                }
            }
        }
        qualifiers.sort()

        let brandKey: String? = {
            guard let rawBrand = item.brand?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !rawBrand.isEmpty else {
                return nil
            }
            if knownNoisePrefixes.contains(rawBrand) {
                return "mm"
            }
            return rawBrand
        }()

        // 若剥离后名字与原名相同但有明确品牌/限定词，variantKey 必须严格隔离不同品牌与不同款式词
        let keyParts = [
            "b:\(brandKey ?? "_")",
            "n:\(base)",
            "q:\(qualifiers.joined(separator: "|"))"
        ]
        let variantKey = keyParts.joined(separator: "::")

        var display = sourceName
        for pattern in specStripPatterns.prefix(3) {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(display.startIndex..<display.endIndex, in: display)
                display = regex.stringByReplacingMatches(in: display, options: [], range: range, withTemplate: "")
            }
        }
        display = display.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·-/()（）")))
        if display.isEmpty { display = sourceName }
        if let brand = item.brand?.trimmingCharacters(in: .whitespacesAndNewlines),
           !brand.isEmpty,
           !display.lowercased().contains(brand.lowercased()) {
            display = "\(brand) \(display)"
        }

        return ReceiptItemIdentity(
            baseName: base,
            variantQualifiers: qualifiers,
            brandKey: brandKey,
            variantKey: variantKey,
            displayTitle: display
        )
    }

    static func matchesKeyword(
        _ item: ReceiptLedgerItem,
        keyword: String,
        aliases: [String: String] = [:]
    ) -> Bool {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return true }
        let fields: [String?] = [
            item.rawName,
            item.normalizedName,
            item.brand,
            item.merchant,
            item.specText,
            item.categoryName
        ]
        if fields.compactMap({ $0?.lowercased() }).contains(where: { $0.contains(kw) }) {
            return true
        }
        let id = identity(for: item, aliases: aliases)
        if id.baseName.contains(kw) || id.displayTitle.lowercased().contains(kw) {
            return true
        }
        let kwKey = kw.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        if let mapped = aliases[kwKey]?.lowercased() {
            return id.baseName.contains(mapped) || id.displayTitle.lowercased().contains(mapped)
        }
        return false
    }

    /// 检查两组变体是否存在低置信度（如品牌一侧缺失而名称相近）
    static func hasLowConfidenceBrandGap(_ identities: [ReceiptItemIdentity]) -> Bool {
        let brandKeys = Set(identities.map(\.brandKey))
        return brandKeys.count > 1 && brandKeys.contains(nil)
    }
}

// MARK: - 输出结构

nonisolated struct ReceiptCoverageSummary: Sendable, Equatable {
    let totalExpenseTransactions: Int
    let transactionsWithLineItems: Int
    let transactionsWithoutLineItems: Int
    let fullyRefundedTransactionsExcluded: Int
    let totalExpenseAmount: Double          // 分母：主账单净支出总额（严禁双计明细）
    let itemizedPaidAmount: Double          // 已识别商品行实付合计（未分配退款前）
    let unitemizedTransactionAmount: Double // 完全没有明细的主账单净支出合计
    let partialResidualAmount: Double       // 有明细但存在缺项/改总额差额的合计
    let unallocatedRefundAmount: Double     // 部分退款中未分配到具体商品的退款额
    let needsReviewItemCount: Int
    let transactionCoveragePercent: Double
    let amountCoveragePercent: Double
    let hasPartialRecognition: Bool
    let missingDetailDisclaimer: String?
}

nonisolated struct ReceiptTraceableItem: Sendable, Equatable {
    let id: UUID
    let name: String
    let rawName: String
    let brand: String?
    let specText: String?
    let quantity: Double
    let paidAmount: Double          // 行实付总价（绝不再乘 quantity）
    let perPackPaidAmount: Double?
    let standardAmount: Double?
    let standardUnit: String?
    let unitPricePerStandard: Double?
    let unitPricePerJin: Double?
    let unitPriceLabel: String?
    let category: String?
    let needsReview: Bool
    let reviewHint: String?
    let variantKey: String
    var isAncillaryFee: Bool = false
    var isFreeGift: Bool = false
    var listAmount: Double = 0
    var currencyCode: String = "CNY"
}

nonisolated struct ReceiptTraceableRecord: Sendable, Equatable {
    let transactionId: UUID
    let date: Date
    let merchant: String?
    let account: String?
    let project: String?
    let category: String
    let grossAmount: Double
    let refundedAmount: Double
    let netAmount: Double
    let hasUnallocatedRefund: Bool
    let residualAmount: Double
    let allocationMode: String
    let hasLineItems: Bool
    let lineItems: [ReceiptTraceableItem]
}

nonisolated struct ReceiptQueryResult: Sendable, Equatable {
    let receipts: [ReceiptTraceableRecord]
    let coverage: ReceiptCoverageSummary
    let matchedItemCount: Int
}

nonisolated struct ItemFrequencyAnalysis: Sendable, Equatable {
    let keyword: String
    let windowStart: Date?
    let windowEnd: Date?
    let purchaseCount: Int          // 不同交易笔数（同笔多件算 1 次，同天不同交易分别计次）
    let purchaseDayCount: Int       // 不同自然购买日数（算间隔用）
    let totalQuantity: Double       // 累计件数
    let totalPaid: Double           // 累计行实付
    let quantityUnitHint: String?
    let firstPurchasedAt: Date?
    let lastPurchasedAt: Date?
    let intervalDays: [Int]         // 相邻不同购买日间隔天数
    let medianIntervalDays: Double?
    let averageIntervalDays: Double?
    let minIntervalDays: Int?
    let maxIntervalDays: Int?
    let needsUserDisambiguation: Bool
    let candidateVariants: [String]
    let coverage: ReceiptCoverageSummary
    let hasUnallocatedRefundOnMatches: Bool
    let intervalVsConsumptionNote: String
    let sampleRecords: [ReceiptItemOccurrence]
}

nonisolated struct ReceiptItemOccurrence: Sendable, Equatable {
    let transactionId: UUID
    let date: Date
    let merchant: String?
    let itemName: String
    let brand: String?
    let specText: String?
    let quantity: Double
    let paidAmount: Double
    let perPackPaidAmount: Double?
    let standardAmount: Double?
    let standardUnit: String?
    let unitPricePerStandard: Double?
    let unitPricePerJin: Double?
    let unitPriceLabel: String?
    let hasUnallocatedRefund: Bool
    let incomparableReason: String?
    var currencyCode: String = "CNY"
    var listAmount: Double = 0
    var discountAmount: Double = 0
    var listUnitPricePerStandard: Double? = nil
    var includesFreeGift: Bool = false
    var mergedLineCount: Int = 1
}

nonisolated struct ItemPriceComparison: Sendable, Equatable {
    let previous: ReceiptItemOccurrence
    let latest: ReceiptItemOccurrence
    let linePaidDiff: Double                // 整盒/整行实付差价
    let linePaidChangePercent: Double?      // 整盒/整行变化百分比（基价<=0时为nil）
    let perPackDiff: Double?                // 每包/每件差价
    let unitPriceComparable: Bool
    let standardUnit: String?               // "g" | "ml" | "pcs"
    let unitPriceDiffPerStandard: Double?   // g: 每kg差价; ml: 每L差价; pcs: 每件差价
    let unitPriceDiffPerJin: Double?        // g: 每斤差价
    let unitPriceChangePercent: Double?     // 折算单位价涨跌百分比（2位小数）
    let incomparableReason: String?
    var listUnitPriceDiffPerStandard: Double? = nil
    var listUnitPriceChangePercent: Double? = nil
    var priceChangeAttribution: String? = nil
}

nonisolated struct ItemPriceVariantGroup: Sendable, Equatable {
    let variantKey: String
    let displayTitle: String
    let brand: String?
    let qualifiers: [String]
    let confidence: String                  // "high" | "low"
    let purchaseCount: Int
    let latestComparison: ItemPriceComparison?
    let recentRecords: [ReceiptItemOccurrence]
    let lowestTotalRecord: ReceiptItemOccurrence?
    let lowestUnitPriceRecord: ReceiptItemOccurrence?
    let trend: String                       // "rising" | "falling" | "stable" | "volatile" | "insufficient_data"
    let priceBasisNote: String
}

nonisolated struct ItemPriceHistoryAnalysis: Sendable, Equatable {
    let keyword: String
    let needsUserDisambiguation: Bool
    let disambiguationReason: String?
    let variantGroups: [ItemPriceVariantGroup]
    let coverage: ReceiptCoverageSummary
}

nonisolated struct ItemStructureEntry: Sendable, Equatable {
    let variantKey: String
    let displayTitle: String
    let totalPaid: Double
    let purchaseCount: Int
    let purchaseDayCount: Int
    let totalQuantity: Double
    let shareOfScopedExpensePercent: Double
    let shareOfItemizedPaidPercent: Double
    let hasUnallocatedRefund: Bool
}

nonisolated struct ItemPeriodChangeEntry: Sendable, Equatable {
    let variantKey: String
    let displayTitle: String
    let currentPaid: Double
    let previousPaid: Double
    let amountDelta: Double
    let currentFrequency: Int
    let previousFrequency: Int
    let frequencyDelta: Int
    let currentQuantity: Double
    let previousQuantity: Double
    let quantityDelta: Double
    let currentAvgUnitPrice: Double?
    let previousAvgUnitPrice: Double?
    let unitPriceDelta: Double?
    let standardUnit: String?
    let driverSummary: String
}

nonisolated struct ItemStructureAnalysis: Sendable, Equatable {
    let topItems: [ItemStructureEntry]
    let allItemCount: Int
    let top3PaidTotal: Double
    let top3ShareOfScopedExpensePercent: Double
    let denominatorTotalExpense: Double
    let coverage: ReceiptCoverageSummary
    let periodComparison: [ItemPeriodChangeEntry]
    let moreFrequentItems: [ItemPeriodChangeEntry]
    var excludedAncillaryCount: Int = 0
    var excludedAncillaryPaid: Double = 0
    var hasMixedCurrencies: Bool = false
    var currencies: [String] = ["CNY"]
    var remainingLineCount: Int = 0
    var remainingQuantityTotal: Double = 0
    var remainingPaidTotal: Double = 0
}

nonisolated struct ReplenishmentSuggestion: Sendable, Equatable {
    let keyword: String
    let canSuggestDefaultDate: Bool
    let suggestedRestockDate: Date?
    let windowStartDate: Date?
    let windowEndDate: Date?
    let basisMedianIntervalDays: Double?
    let lastPurchasedAt: Date?
    let sampleDayCount: Int
    let samplePurchaseCount: Int
    let isHighVolatility: Bool
    let isPossibleStockpiling: Bool
    let uncertaintyReasons: [String]
    let cannotAssertInventory: Bool
    let requiresUserConfirmation: Bool
    let reminderCreated: Bool
    let summaryNote: String
    var isOverdueWindow: Bool = false
    var overdueDays: Int = 0
    var estimatedExpectedDate: Date? = nil
    var hasHistoricalStockpilingInterval: Bool = false
    var adjustedMedianIntervalDays: Double? = nil
}

// MARK: - 确定性分析内核

nonisolated enum ReceiptLineItemAnalyticsEngine {

    // MARK: - 统一归一化与去重

    static func normalize(
        transactions: [ReceiptLedgerTransaction],
        calendar: Calendar = .current
    ) -> (live: [ReceiptLedgerTransaction], fullyRefundedCount: Int, fullyRefundedAmount: Double) {
        var seenTx = Set<UUID>()
        var live: [ReceiptLedgerTransaction] = []
        var fullyRefundedCount = 0
        var fullyRefundedAmount = 0.0

        for tx in transactions {
            guard seenTx.insert(tx.transactionId).inserted else { continue }
            if tx.isFullyRefunded {
                fullyRefundedCount += 1
                fullyRefundedAmount += decimalToDouble(tx.grossAmount)
                continue
            }
            // 单笔内按 item.id 去重，并清洗文本字段
            var seenItems = Set<UUID>()
            let dedupItems = tx.lineItems.filter { seenItems.insert($0.id).inserted }
            let sanitized = ReceiptLedgerTransaction(
                transactionId: tx.transactionId,
                date: tx.date,
                merchant: ReceiptPrivacySanitizer.sanitizeText(tx.merchant),
                note: ReceiptPrivacySanitizer.sanitizeText(tx.note),
                remark: ReceiptPrivacySanitizer.sanitizeText(tx.remark),
                categoryName: tx.categoryName,
                parentCategoryName: tx.parentCategoryName,
                accountName: tx.accountName,
                projectName: tx.projectName,
                tags: tx.tags,
                grossAmount: tx.grossAmount,
                refundedAmount: tx.refundedAmount,
                allocationModeRaw: tx.allocationModeRaw,
                shippingFee: tx.shippingFee,
                discountTotal: tx.discountTotal,
                metaResidualAmount: tx.metaResidualAmount,
                lineItems: dedupItems,
                currencyCode: tx.currencyCode
            )
            live.append(sanitized)
        }
        return (live.sorted { $0.date > $1.date }, fullyRefundedCount, round2(fullyRefundedAmount))
    }

    // MARK: - 过滤

    static func filterTransactions(
        _ transactions: [ReceiptLedgerTransaction],
        filter: ReceiptQueryFilter,
        aliases: [String: String] = [:]
    ) -> [ReceiptLedgerTransaction] {
        transactions.filter { tx in
            if let targetTxId = filter.transactionId, tx.transactionId != targetTxId { return false }
            if let start = filter.startDate, tx.date < start { return false }
            if let end = filter.endDate, tx.date > end { return false }
            if let merchantKw = filter.merchantKeyword {
                let hay = [tx.merchant, tx.note, tx.remark].compactMap { $0 }
                if !hay.contains(where: { ReceiptMerchantNormalizer.merchantMatches(text: $0, query: merchantKw) }) {
                    return false
                }
            }
            if let accKw = filter.accountOrProjectKeyword?.lowercased() {
                let hay = [tx.accountName, tx.projectName].compactMap { $0?.lowercased() }
                if !hay.contains(where: { $0.contains(accKw) }) { return false }
            }
            if let catKw = filter.categoryKeyword?.lowercased() {
                let txCats = [tx.categoryName, tx.parentCategoryName].compactMap { $0?.lowercased() }
                let itemCats = tx.lineItems.compactMap { $0.categoryName?.lowercased() }
                if !(txCats + itemCats).contains(where: { $0.contains(catKw) }) { return false }
            }
            if let itemKw = filter.itemKeyword {
                if !tx.lineItems.contains(where: { ReceiptItemIdentityMatcher.matchesKeyword($0, keyword: itemKw, aliases: aliases) }) {
                    return false
                }
            }
            if let kw = filter.generalKeyword {
                let kwLower = kw.lowercased()
                let txMatch = [tx.merchant, tx.note, tx.remark, tx.categoryName, tx.parentCategoryName, tx.accountName, tx.projectName]
                    .compactMap { $0 }
                    .contains(where: { ReceiptMerchantNormalizer.merchantMatches(text: $0, query: kw) })
                    || tx.tags.contains(where: { $0.lowercased().contains(kwLower) })
                let itemMatch = tx.lineItems.contains(where: { ReceiptItemIdentityMatcher.matchesKeyword($0, keyword: kw, aliases: aliases) })
                if !txMatch && !itemMatch { return false }
            }
            if !filter.excludeKeywords.isEmpty {
                let txText = [tx.merchant, tx.note, tx.remark, tx.categoryName, tx.parentCategoryName, tx.accountName, tx.projectName]
                    .compactMap { $0?.lowercased() }
                    .joined(separator: " ") + " " + tx.tags.map { $0.lowercased() }.joined(separator: " ")
                if filter.excludeKeywords.contains(where: { txText.contains($0) }) { return false }
            }
            return true
        }
    }

    // MARK: - 覆盖率汇总

    static func computeCoverage(
        scopedTransactions: [ReceiptLedgerTransaction],
        fullyRefundedExcluded: Int = 0
    ) -> ReceiptCoverageSummary {
        var withItems = 0
        var withoutItems = 0
        var totalNet = Decimal(0)
        var itemizedPaid = Decimal(0)
        var unitemizedNet = Decimal(0)
        var residualSum = Decimal(0)
        var unallocatedRefund = Decimal(0)
        var needsReview = 0
        var anyPartial = false

        for tx in scopedTransactions {
            totalNet += tx.netAmount
            if tx.hasUnallocatedRefund {
                unallocatedRefund += tx.refundedAmount
            }
            if tx.hasLineItems {
                withItems += 1
                itemizedPaid += tx.itemsPaidSum
                if tx.hasPartialRecognition {
                    anyPartial = true
                    residualSum += tx.residualAmount
                }
                needsReview += tx.lineItems.filter(\.needsReview).count
            } else {
                withoutItems += 1
                unitemizedNet += tx.netAmount
            }
        }

        let txCount = scopedTransactions.count
        let totalNetD = decimalToDouble(totalNet)
        let itemizedD = decimalToDouble(itemizedPaid)
        let txCov = txCount > 0 ? round2(Double(withItems) / Double(txCount) * 100.0) : 0.0
        // 金额覆盖率以主账单净支出为分母，上限封顶 100%（当存在未分配部分退款时仍按主账单总额约束表达）
        let coveredGross = scopedTransactions.filter(\.hasLineItems).reduce(Decimal(0)) { $0 + min($1.itemsPaidSum, $1.netAmount) }
        let amountCov = totalNetD > 0 ? round2(min(100.0, decimalToDouble(coveredGross) / totalNetD * 100.0)) : 0.0

        var disclaimerParts: [String] = []
        if txCount == 0 {
            disclaimerParts.append("当前筛选范围内没有有效支出账单。")
        } else if withItems == 0 {
            disclaimerParts.append("当前范围内的 \(txCount) 笔账单均无商品明细（不会从商户名猜测具体商品）。")
        } else if withoutItems > 0 {
            disclaimerParts.append("共 \(txCount) 笔账单，其中 \(withItems) 笔有商品明细（\(withoutItems) 笔无明细，未拆解金额 ¥\(formatMoney(decimalToDouble(unitemizedNet)))），不会从商户名猜测商品。")
        }
        if anyPartial, residualSum > 0 {
            disclaimerParts.append("部分小票明细未完全识别或与主账单存在差额 ¥\(formatMoney(decimalToDouble(residualSum)))。")
        }
        if unallocatedRefund > 0 {
            disclaimerParts.append("存在未分配到具体商品的退款 ¥\(formatMoney(decimalToDouble(unallocatedRefund)))，已计入主账单净额，未强行均摊到单品。")
        }

        return ReceiptCoverageSummary(
            totalExpenseTransactions: txCount,
            transactionsWithLineItems: withItems,
            transactionsWithoutLineItems: withoutItems,
            fullyRefundedTransactionsExcluded: fullyRefundedExcluded,
            totalExpenseAmount: round2(totalNetD),
            itemizedPaidAmount: round2(itemizedD),
            unitemizedTransactionAmount: round2(decimalToDouble(unitemizedNet)),
            partialResidualAmount: round2(decimalToDouble(residualSum)),
            unallocatedRefundAmount: round2(decimalToDouble(unallocatedRefund)),
            needsReviewItemCount: needsReview,
            transactionCoveragePercent: txCov,
            amountCoveragePercent: amountCov,
            hasPartialRecognition: anyPartial,
            missingDetailDisclaimer: disclaimerParts.isEmpty ? nil : disclaimerParts.joined(separator: " ")
        )
    }

    // MARK: - 1. 单笔回查与跨票明细

    static func queryReceipts(
        transactions: [ReceiptLedgerTransaction],
        filter: ReceiptQueryFilter,
        aliases: [String: String] = [:]
    ) -> ReceiptQueryResult {
        let normalized = normalize(transactions: transactions)
        let scoped = filterTransactions(normalized.live, filter: filter, aliases: aliases)
        let coverage = computeCoverage(scopedTransactions: scoped, fullyRefundedExcluded: normalized.fullyRefundedCount)

        var matchedItemCount = 0
        let records: [ReceiptTraceableRecord] = scoped.map { tx in
            let visibleItems: [ReceiptLedgerItem]
            if let itemKw = filter.itemKeyword {
                visibleItems = tx.lineItems.filter { ReceiptItemIdentityMatcher.matchesKeyword($0, keyword: itemKw, aliases: aliases) }
            } else {
                visibleItems = tx.lineItems
            }
            matchedItemCount += visibleItems.count
            let traceableItems = visibleItems.map { item in
                let identity = ReceiptItemIdentityMatcher.identity(for: item, aliases: aliases)
                return ReceiptTraceableItem(
                    id: item.id,
                    name: item.normalizedName,
                    rawName: item.rawName,
                    brand: item.brand,
                    specText: item.specText,
                    quantity: item.quantity,
                    paidAmount: round2(decimalToDouble(item.paidAmount)),
                    perPackPaidAmount: item.perPackPaidAmount,
                    standardAmount: item.standardAmount,
                    standardUnit: item.standardUnit,
                    unitPricePerStandard: item.unitPricePerStandard,
                    unitPricePerJin: item.unitPricePerJin,
                    unitPriceLabel: item.unitPriceLabel,
                    category: item.categoryName,
                    needsReview: item.needsReview,
                    reviewHint: item.reviewHint,
                    variantKey: identity.variantKey,
                    isAncillaryFee: item.isAncillaryFee,
                    isFreeGift: item.isFreeGift,
                    listAmount: round2(decimalToDouble(item.listAmount)),
                    currencyCode: item.currencyCode
                )
            }
            return ReceiptTraceableRecord(
                transactionId: tx.transactionId,
                date: tx.date,
                merchant: tx.merchant,
                account: tx.accountName,
                project: tx.projectName,
                category: tx.parentCategoryName.map { "\($0)/\(tx.categoryName)" } ?? tx.categoryName,
                grossAmount: round2(decimalToDouble(tx.grossAmount)),
                refundedAmount: round2(decimalToDouble(tx.refundedAmount)),
                netAmount: round2(decimalToDouble(tx.netAmount)),
                hasUnallocatedRefund: tx.hasUnallocatedRefund,
                residualAmount: round2(decimalToDouble(tx.residualAmount)),
                allocationMode: tx.allocationModeRaw,
                hasLineItems: tx.hasLineItems,
                lineItems: traceableItems
            )
        }

        return ReceiptQueryResult(
            receipts: records,
            coverage: coverage,
            matchedItemCount: matchedItemCount
        )
    }

    // MARK: - 2. 购买频率

    static func analyzeFrequency(
        transactions: [ReceiptLedgerTransaction],
        filter: ReceiptQueryFilter,
        itemKeyword: String,
        aliases: [String: String] = [:],
        calendar: Calendar = .current
    ) -> ItemFrequencyAnalysis {
        let normalized = normalize(transactions: transactions, calendar: calendar)
        var baseFilter = filter
        baseFilter.itemKeyword = nil
        let scopedForCoverage = filterTransactions(normalized.live, filter: baseFilter, aliases: aliases)
        let coverage = computeCoverage(scopedTransactions: scopedForCoverage, fullyRefundedExcluded: normalized.fullyRefundedCount)
        let includeAncillary = ReceiptNonProductClassifier.queryExplicitlyTargetsAncillary(itemKeyword)

        var matchedTxIDs = Set<UUID>()
        var dayStrings = Set<String>()
        var dayDatesByKey: [String: Date] = [:]
        var totalQuantity = 0.0
        var totalPaid = Decimal(0)
        var unitHint: String?
        var occurrences: [ReceiptItemOccurrence] = []
        var variantIdentities: [ReceiptItemIdentity] = []
        var hasUnallocatedRefund = false

        let dayFmt = localDayFormatter(calendar: calendar)

        for tx in scopedForCoverage {
            let matched = tx.lineItems.filter { item in
                if !includeAncillary && item.isAncillaryFee { return false }
                return ReceiptItemIdentityMatcher.matchesKeyword(item, keyword: itemKeyword, aliases: aliases)
            }
            guard !matched.isEmpty else { continue }
            matchedTxIDs.insert(tx.transactionId)
            let dayKey = dayFmt.string(from: tx.date)
            dayStrings.insert(dayKey)
            if let existing = dayDatesByKey[dayKey] {
                if tx.date < existing { dayDatesByKey[dayKey] = tx.date }
            } else {
                dayDatesByKey[dayKey] = calendar.startOfDay(for: tx.date)
            }
            if tx.hasUnallocatedRefund { hasUnallocatedRefund = true }

            for item in matched {
                totalQuantity += item.quantity
                totalPaid += item.paidAmount
                variantIdentities.append(ReceiptItemIdentityMatcher.identity(for: item, aliases: aliases))
                if unitHint == nil, let spec = item.specText {
                    unitHint = extractPackUnitWord(from: spec)
                }
                occurrences.append(makeOccurrence(item: item, tx: tx))
            }
        }

        occurrences.sort { $0.date < $1.date }
        let sortedDays = dayStrings.sorted().compactMap { dayDatesByKey[$0] }
        var intervals: [Int] = []
        if sortedDays.count >= 2 {
            for i in 1..<sortedDays.count {
                let d = calendar.dateComponents([.day], from: sortedDays[i - 1], to: sortedDays[i]).day ?? 0
                if d >= 0 { intervals.append(d) }
            }
        }

        let medianVal = computeMedian(intervals.map(Double.init)).map(round2)
        let avgVal: Double? = intervals.isEmpty ? nil : round2(Double(intervals.reduce(0, +)) / Double(intervals.count))
        let uniqueVariants = Array(Set(variantIdentities.map(\.displayTitle))).sorted()
        let uniqueKeys = Set(variantIdentities.map(\.variantKey))
        let needsDisambig = uniqueKeys.count > 1

        return ItemFrequencyAnalysis(
            keyword: itemKeyword,
            windowStart: filter.startDate,
            windowEnd: filter.endDate,
            purchaseCount: matchedTxIDs.count,
            purchaseDayCount: sortedDays.count,
            totalQuantity: round3(totalQuantity),
            totalPaid: round2(decimalToDouble(totalPaid)),
            quantityUnitHint: unitHint,
            firstPurchasedAt: occurrences.first?.date,
            lastPurchasedAt: occurrences.last?.date,
            intervalDays: intervals,
            medianIntervalDays: medianVal,
            averageIntervalDays: avgVal,
            minIntervalDays: intervals.min(),
            maxIntervalDays: intervals.max(),
            needsUserDisambiguation: needsDisambig,
            candidateVariants: uniqueVariants,
            coverage: coverage,
            hasUnallocatedRefundOnMatches: hasUnallocatedRefund,
            intervalVsConsumptionNote: "以上为购买间隔统计（按不同购买日计算），不等同于实际消耗速度（可能存在囤货、未用完或跨商家未录入小票）。",
            sampleRecords: occurrences
        )
    }

    // MARK: - 3. 历史价格

    static func analyzePriceHistory(
        transactions: [ReceiptLedgerTransaction],
        filter: ReceiptQueryFilter,
        itemKeyword: String,
        aliases: [String: String] = [:],
        recentLimit: Int = 8
    ) -> ItemPriceHistoryAnalysis {
        let normalized = normalize(transactions: transactions)
        var baseFilter = filter
        baseFilter.itemKeyword = nil
        let scoped = filterTransactions(normalized.live, filter: baseFilter, aliases: aliases)
        let coverage = computeCoverage(scopedTransactions: scoped, fullyRefundedExcluded: normalized.fullyRefundedCount)
        let includeAncillary = ReceiptNonProductClassifier.queryExplicitlyTargetsAncillary(itemKeyword)

        var grouped: [String: (identity: ReceiptItemIdentity, rows: [ReceiptItemOccurrence])] = [:]
        for tx in scoped {
            for item in tx.lineItems {
                if !includeAncillary && item.isAncillaryFee { continue }
                guard ReceiptItemIdentityMatcher.matchesKeyword(item, keyword: itemKeyword, aliases: aliases) else { continue }
                let id = ReceiptItemIdentityMatcher.identity(for: item, aliases: aliases)
                let occ = makeOccurrence(item: item, tx: tx)
                if var entry = grouped[id.variantKey] {
                    entry.rows.append(occ)
                    grouped[id.variantKey] = entry
                } else {
                    grouped[id.variantKey] = (id, [occ])
                }
            }
        }

        let allIdentities = grouped.values.map(\.identity)
        let lowConfidenceGap = ReceiptItemIdentityMatcher.hasLowConfidenceBrandGap(allIdentities)
        let needsDisambig = grouped.count > 1 || lowConfidenceGap
        let disambigReason: String? = {
            if grouped.count > 1 && lowConfidenceGap {
                return "发现多种不同品牌/款式且部分记录缺少品牌信息，已分开统计，请先确认你要对比的是哪一款。"
            } else if grouped.count > 1 {
                return "发现 \(grouped.count) 种明显不同的品牌/部位/等级款式，已分开统计不合并，请确认要对比哪一款。"
            } else if lowConfidenceGap {
                return "部分记录缺少品牌信息，置信度较低，请先辨认是否为同款。"
            }
            return nil
        }()

        let groups: [ItemPriceVariantGroup] = grouped.values
            .sorted { lhs, rhs in
                if lhs.rows.count != rhs.rows.count { return lhs.rows.count > rhs.rows.count }
                return lhs.identity.displayTitle < rhs.identity.displayTitle
            }
            .map { entry in
                // 同单多行（如两盒称重肥牛 0.48kg + 0.52kg，或正装 + 0 元赠品）先合并成一次采购记录再比价
                let mergedRows = mergeOccurrencesByTransaction(entry.rows)
                let sortedRows = mergedRows.sorted { $0.date < $1.date }
                let comparison: ItemPriceComparison? = sortedRows.count >= 2
                    ? buildPriceComparison(previous: sortedRows[sortedRows.count - 2], latest: sortedRows[sortedRows.count - 1])
                    : nil
                let lowestTotal = sortedRows.filter { $0.paidAmount > 0 }.min { $0.paidAmount < $1.paidAmount }
                let unitRows = sortedRows.filter { $0.unitPricePerStandard != nil && $0.standardUnit != nil }
                let distinctUnits = Set(unitRows.compactMap(\.standardUnit))
                let distinctCurrencies = Set(sortedRows.map(\.currencyCode))
                let lowestUnit: ReceiptItemOccurrence? = (distinctUnits.count == 1 && distinctCurrencies.count == 1)
                    ? unitRows.min { ($0.unitPricePerStandard ?? .infinity) < ($1.unitPricePerStandard ?? .infinity) }
                    : nil
                let trend = distinctCurrencies.count == 1 ? classifyPriceTrend(rows: sortedRows) : "insufficient_data"

                return ItemPriceVariantGroup(
                    variantKey: entry.identity.variantKey,
                    displayTitle: entry.identity.displayTitle,
                    brand: entry.identity.brandKey,
                    qualifiers: entry.identity.variantQualifiers,
                    confidence: (entry.identity.brandKey == nil && lowConfidenceGap) ? "low" : "high",
                    purchaseCount: sortedRows.count,
                    latestComparison: comparison,
                    recentRecords: Array(sortedRows.suffix(max(1, recentLimit)).reversed()),
                    lowestTotalRecord: lowestTotal,
                    lowestUnitPriceRecord: lowestUnit,
                    trend: trend,
                    priceBasisNote: "以下均为你的小票个人实付价格变化（含同单多行/赠品合并与分摊后优惠/运费），不代表官方标价。"
                )
            }

        return ItemPriceHistoryAnalysis(
            keyword: itemKeyword,
            needsUserDisambiguation: needsDisambig,
            disambiguationReason: disambigReason,
            variantGroups: groups,
            coverage: coverage
        )
    }

    /// 同一变体内按 transactionId 合并多行记录：解决称重肉分两行、先后扫两次码、以及正装 + 0 元赠品行。
    private static func mergeOccurrencesByTransaction(_ rows: [ReceiptItemOccurrence]) -> [ReceiptItemOccurrence] {
        var byTx: [UUID: [ReceiptItemOccurrence]] = [:]
        for row in rows {
            byTx[row.transactionId, default: []].append(row)
        }
        return byTx.values.map { group -> ReceiptItemOccurrence in
            guard group.count > 1 else { return group[0] }
            let sorted = group.sorted { $0.paidAmount > $1.paidAmount }
            let anchor = sorted[0]
            let totalPaid = round2(group.reduce(0.0) { $0 + $1.paidAmount })
            let totalList = round2(group.reduce(0.0) { $0 + $1.listAmount })
            let totalQty = round3(group.reduce(0.0) { $0 + $1.quantity })
            let includesGift = group.contains { $0.paidAmount <= 0 || $0.includesFreeGift }
            let hasRefund = group.contains(where: \.hasUnallocatedRefund)

            let unitSet = Set(group.compactMap(\.standardUnit))
            let mergedStdUnit: String?
            let mergedStdAmount: Double?
            let mergedUnitPrice: Double?
            let mergedJinPrice: Double?
            let mergedListUnitPrice: Double?
            let mergedUnitLabel: String?
            let mergedIncomparable: String?

            if unitSet.count == 1, let u = unitSet.first,
               group.allSatisfy({ ($0.standardAmount ?? 0) > 0 }) {
                let sumStd = round3(group.compactMap(\.standardAmount).reduce(0.0, +))
                mergedStdUnit = u
                mergedStdAmount = sumStd
                if totalPaid > 0, sumStd > 0 {
                    switch u {
                    case "g":
                        mergedUnitPrice = round2(totalPaid / (sumStd / 1000.0))
                        mergedJinPrice = round2(totalPaid / (sumStd / 500.0))
                        mergedUnitLabel = String(format: "¥%.2f/kg", mergedUnitPrice!)
                        mergedListUnitPrice = totalList > 0 ? round2(totalList / (sumStd / 1000.0)) : nil
                    case "ml":
                        mergedUnitPrice = round2(totalPaid / (sumStd / 1000.0))
                        mergedJinPrice = nil
                        mergedUnitLabel = String(format: "¥%.2f/L", mergedUnitPrice!)
                        mergedListUnitPrice = totalList > 0 ? round2(totalList / (sumStd / 1000.0)) : nil
                    case "pcs":
                        mergedUnitPrice = round2(totalPaid / sumStd)
                        mergedJinPrice = nil
                        mergedUnitLabel = String(format: "¥%.2f/件", mergedUnitPrice!)
                        mergedListUnitPrice = totalList > 0 ? round2(totalList / sumStd) : nil
                    default:
                        mergedUnitPrice = nil; mergedJinPrice = nil; mergedUnitLabel = nil; mergedListUnitPrice = nil
                    }
                    mergedIncomparable = nil
                } else {
                    mergedUnitPrice = nil; mergedJinPrice = nil; mergedUnitLabel = nil; mergedListUnitPrice = nil
                    mergedIncomparable = "实付金额为 0 或无效，无法计算单位价与涨幅"
                }
            } else {
                mergedStdUnit = nil
                mergedStdAmount = nil
                mergedUnitPrice = nil
                mergedJinPrice = nil
                mergedListUnitPrice = nil
                mergedUnitLabel = nil
                mergedIncomparable = anchor.incomparableReason ?? "同单内多行规格不统一或缺失，无法合并折算单位价"
            }

            let perPack = totalQty > 0 ? round2(totalPaid / totalQty) : nil
            return ReceiptItemOccurrence(
                transactionId: anchor.transactionId,
                date: anchor.date,
                merchant: anchor.merchant,
                itemName: anchor.itemName,
                brand: anchor.brand,
                specText: anchor.specText,
                quantity: totalQty,
                paidAmount: totalPaid,
                perPackPaidAmount: perPack,
                standardAmount: mergedStdAmount,
                standardUnit: mergedStdUnit,
                unitPricePerStandard: mergedUnitPrice,
                unitPricePerJin: mergedJinPrice,
                unitPriceLabel: mergedUnitLabel,
                hasUnallocatedRefund: hasRefund,
                incomparableReason: mergedIncomparable,
                currencyCode: anchor.currencyCode,
                listAmount: totalList,
                discountAmount: round2(max(0, totalList - totalPaid)),
                listUnitPricePerStandard: mergedListUnitPrice,
                includesFreeGift: includesGift,
                mergedLineCount: group.count
            )
        }
    }

    private static func buildPriceComparison(
        previous: ReceiptItemOccurrence,
        latest: ReceiptItemOccurrence
    ) -> ItemPriceComparison {
        // 多币种严禁直接相减比价
        if previous.currencyCode != latest.currencyCode {
            return ItemPriceComparison(
                previous: previous,
                latest: latest,
                linePaidDiff: 0,
                linePaidChangePercent: nil,
                perPackDiff: nil,
                unitPriceComparable: false,
                standardUnit: nil,
                unitPriceDiffPerStandard: nil,
                unitPriceDiffPerJin: nil,
                unitPriceChangePercent: nil,
                incomparableReason: "两次购买币种不同（\(previous.currencyCode) vs \(latest.currencyCode)），不跨币种直接比价。",
                listUnitPriceDiffPerStandard: nil,
                listUnitPriceChangePercent: nil,
                priceChangeAttribution: nil
            )
        }

        let lineDiff = round2(latest.paidAmount - previous.paidAmount)
        let linePct: Double? = previous.paidAmount > 0
            ? round2((latest.paidAmount - previous.paidAmount) / previous.paidAmount * 100.0)
            : nil
        let perPackDiff: Double? = {
            guard let prevPack = previous.perPackPaidAmount, let latestPack = latest.perPackPaidAmount else { return nil }
            return round2(latestPack - prevPack)
        }()

        // 单位价比较：两端都必须有合法规格、数量>0、实付>0 且标准单位一致
        var comparable = false
        var stdUnit: String?
        var unitDiff: Double?
        var jinDiff: Double?
        var unitPct: Double?
        var listUnitDiff: Double?
        var listUnitPct: Double?
        var attribution: String?
        var reason: String?

        if let prevReason = previous.incomparableReason {
            reason = "上次记录：\(prevReason)"
        } else if let latestReason = latest.incomparableReason {
            reason = "本次记录：\(latestReason)"
        } else if previous.standardUnit != latest.standardUnit {
            reason = "两次包装换算单位不同（\(previous.standardUnit ?? "未知") vs \(latest.standardUnit ?? "未知")），无法直接比较单位价。"
        } else if let prevUnit = previous.unitPricePerStandard,
                  let latestUnit = latest.unitPricePerStandard,
                  prevUnit > 0 {
            comparable = true
            stdUnit = latest.standardUnit
            unitDiff = round2(latestUnit - prevUnit)
            unitPct = round2((latestUnit - prevUnit) / prevUnit * 100.0)
            if stdUnit == "g",
               let prevJin = previous.unitPricePerJin,
               let latestJin = latest.unitPricePerJin {
                jinDiff = round2(latestJin - prevJin)
            }
            if let prevList = previous.listUnitPricePerStandard,
               let latestList = latest.listUnitPricePerStandard,
               prevList > 0 {
                listUnitDiff = round2(latestList - prevList)
                listUnitPct = round2((latestList - prevList) / prevList * 100.0)
                if abs(listUnitDiff!) < 0.01 && abs(unitDiff!) >= 0.01 {
                    attribution = "商品原标价基本未变，个人实付变化主要来自优惠/满减/赠品差异。"
                } else if abs(listUnitDiff!) >= 0.01 {
                    attribution = listUnitDiff! > 0
                        ? "标价本身有所上调，同时请留意是否叠加了不同优惠。"
                        : "标价本身有所下调，同时请留意是否叠加了不同优惠。"
                }
            }
            if latest.includesFreeGift || previous.includesFreeGift {
                let giftNote = "本次或上次包含 0 元赠品/买一送一，已按总到手量合并折算单位价。"
                attribution = attribution.map { "\($0) \(giftNote)" } ?? giftNote
            }
        } else {
            reason = "缺少有效基价，无法计算单位价涨跌。"
        }

        return ItemPriceComparison(
            previous: previous,
            latest: latest,
            linePaidDiff: lineDiff,
            linePaidChangePercent: linePct,
            perPackDiff: perPackDiff,
            unitPriceComparable: comparable,
            standardUnit: stdUnit,
            unitPriceDiffPerStandard: unitDiff,
            unitPriceDiffPerJin: jinDiff,
            unitPriceChangePercent: unitPct,
            incomparableReason: reason,
            listUnitPriceDiffPerStandard: listUnitDiff,
            listUnitPriceChangePercent: listUnitPct,
            priceChangeAttribution: attribution
        )
    }

    private static func classifyPriceTrend(rows: [ReceiptItemOccurrence]) -> String {
        let comparable = rows.compactMap { row -> (String, Double)? in
            guard let u = row.standardUnit, let p = row.unitPricePerStandard, p > 0 else { return nil }
            return (u, p)
        }
        guard comparable.count >= 2 else { return "insufficient_data" }
        guard Set(comparable.map(\.0)).count == 1 else { return "insufficient_data" }
        let prices = comparable.map(\.1)
        let first = prices.first!
        let last = prices.last!
        guard first > 0 else { return "insufficient_data" }
        let changePct = (last - first) / first * 100.0
        if abs(changePct) < 2.0 { return "stable" }
        if prices.count >= 3 {
            let maxP = prices.max()!
            let minP = prices.min()!
            if (maxP - minP) / first >= 0.2 && abs(changePct) < 8.0 { return "volatile" }
        }
        return changePct > 0 ? "rising" : "falling"
    }

    // MARK: - 4. 消费结构与跨期对比

    static func analyzeStructure(
        currentTransactions: [ReceiptLedgerTransaction],
        previousTransactions: [ReceiptLedgerTransaction]? = nil,
        filter: ReceiptQueryFilter,
        aliases: [String: String] = [:],
        topN: Int = 10,
        calendar: Calendar = .current
    ) -> ItemStructureAnalysis {
        let normCur = normalize(transactions: currentTransactions, calendar: calendar)
        var baseFilter = filter
        baseFilter.startDate = nil
        baseFilter.endDate = nil
        let curScoped = filterTransactions(normCur.live, filter: filter, aliases: aliases)
        let coverage = computeCoverage(scopedTransactions: curScoped, fullyRefundedExcluded: normCur.fullyRefundedCount)

        let aggResult = aggregateByVariant(transactions: curScoped, aliases: aliases, calendar: calendar)
        let curBuckets = aggResult.buckets
        let currencies = Array(Set(curScoped.map(\.currencyCode))).sorted()
        let hasMixedCurrencies = currencies.count > 1
        let denomExpense = coverage.totalExpenseAmount
        let denomItemized = coverage.itemizedPaidAmount

        let allEntries: [ItemStructureEntry] = curBuckets.values
            .map { bucket in
                let paid = round2(decimalToDouble(bucket.totalPaid))
                return ItemStructureEntry(
                    variantKey: bucket.variantKey,
                    displayTitle: bucket.displayTitle,
                    totalPaid: paid,
                    purchaseCount: bucket.txIDs.count,
                    purchaseDayCount: bucket.dayKeys.count,
                    totalQuantity: round3(bucket.totalQuantity),
                    shareOfScopedExpensePercent: denomExpense > 0 ? round2(paid / denomExpense * 100.0) : 0.0,
                    shareOfItemizedPaidPercent: denomItemized > 0 ? round2(paid / denomItemized * 100.0) : 0.0,
                    hasUnallocatedRefund: bucket.hasUnallocatedRefund
                )
            }
            .sorted { lhs, rhs in
                if lhs.totalPaid != rhs.totalPaid { return lhs.totalPaid > rhs.totalPaid }
                if lhs.purchaseCount != rhs.purchaseCount { return lhs.purchaseCount > rhs.purchaseCount }
                return lhs.displayTitle < rhs.displayTitle
            }

        let topItems = Array(allEntries.prefix(max(1, topN)))
        let top3Total = round2(allEntries.prefix(3).reduce(0.0) { $0 + $1.totalPaid })
        let top3Share = denomExpense > 0 ? round2(top3Total / denomExpense * 100.0) : 0.0
        let remainingEntries = allEntries.dropFirst(3)
        let remainingLineCount = remainingEntries.count
        let remainingQuantityTotal = round3(remainingEntries.reduce(0.0) { $0 + $1.totalQuantity })
        let remainingPaidTotal = round2(remainingEntries.reduce(0.0) { $0 + $1.totalPaid })

        var comparisons: [ItemPeriodChangeEntry] = []
        if let previousTransactions {
            let normPrev = normalize(transactions: previousTransactions, calendar: calendar)
            let prevScoped = filterTransactions(normPrev.live, filter: baseFilter, aliases: aliases)
            let prevBuckets = aggregateByVariant(transactions: prevScoped, aliases: aliases, calendar: calendar).buckets
            let allKeys = Set(curBuckets.keys).union(prevBuckets.keys)

            for key in allKeys {
                let c = curBuckets[key]
                let p = prevBuckets[key]
                let cPaid = c.map { round2(decimalToDouble($0.totalPaid)) } ?? 0.0
                let pPaid = p.map { round2(decimalToDouble($0.totalPaid)) } ?? 0.0
                let cFreq = c?.txIDs.count ?? 0
                let pFreq = p?.txIDs.count ?? 0
                let cQty = c.map { round3($0.totalQuantity) } ?? 0.0
                let pQty = p.map { round3($0.totalQuantity) } ?? 0.0

                let sharedUnit: String? = {
                    guard let cu = c?.singleStandardUnit, let pu = p?.singleStandardUnit, cu == pu else { return c?.singleStandardUnit ?? p?.singleStandardUnit }
                    return cu
                }()
                let cUnitPrice = (sharedUnit != nil && c?.singleStandardUnit == sharedUnit) ? c?.avgUnitPrice : nil
                let pUnitPrice = (sharedUnit != nil && p?.singleStandardUnit == sharedUnit) ? p?.avgUnitPrice : nil
                let unitDelta: Double? = {
                    guard let cu = cUnitPrice, let pu = pUnitPrice else { return nil }
                    return round2(cu - pu)
                }()

                let freqDelta = cFreq - pFreq
                let qtyDelta = round3(cQty - pQty)
                let amtDelta = round2(cPaid - pPaid)
                let driver = buildPeriodDriverSummary(
                    freqDelta: freqDelta,
                    qtyDelta: qtyDelta,
                    unitPriceDelta: unitDelta,
                    amtDelta: amtDelta
                )
                let title = c?.displayTitle ?? p?.displayTitle ?? key
                comparisons.append(ItemPeriodChangeEntry(
                    variantKey: key,
                    displayTitle: title,
                    currentPaid: cPaid,
                    previousPaid: pPaid,
                    amountDelta: amtDelta,
                    currentFrequency: cFreq,
                    previousFrequency: pFreq,
                    frequencyDelta: freqDelta,
                    currentQuantity: cQty,
                    previousQuantity: pQty,
                    quantityDelta: qtyDelta,
                    currentAvgUnitPrice: cUnitPrice,
                    previousAvgUnitPrice: pUnitPrice,
                    unitPriceDelta: unitDelta,
                    standardUnit: sharedUnit,
                    driverSummary: driver
                ))
            }
            comparisons.sort { lhs, rhs in
                if lhs.frequencyDelta != rhs.frequencyDelta { return lhs.frequencyDelta > rhs.frequencyDelta }
                return abs(lhs.amountDelta) > abs(rhs.amountDelta)
            }
        }

        let moreFrequent = comparisons.filter { $0.frequencyDelta > 0 }
        return ItemStructureAnalysis(
            topItems: topItems,
            allItemCount: allEntries.count,
            top3PaidTotal: top3Total,
            top3ShareOfScopedExpensePercent: top3Share,
            denominatorTotalExpense: denomExpense,
            coverage: coverage,
            periodComparison: comparisons,
            moreFrequentItems: moreFrequent,
            excludedAncillaryCount: aggResult.excludedAncillaryCount,
            excludedAncillaryPaid: aggResult.excludedAncillaryPaid,
            hasMixedCurrencies: hasMixedCurrencies,
            currencies: currencies.isEmpty ? ["CNY"] : currencies,
            remainingLineCount: remainingLineCount,
            remainingQuantityTotal: remainingQuantityTotal,
            remainingPaidTotal: remainingPaidTotal
        )
    }

    // MARK: - 5. 补货建议（仅建议，绝不自动建提醒、不建议过去日期或断言库存）

    static func suggestReplenishment(
        frequency: ItemFrequencyAnalysis,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ReplenishmentSuggestion {
        var reasons: [String] = []
        let dayCount = frequency.purchaseDayCount
        let txCount = frequency.purchaseCount

        guard dayCount >= 3, let lastDate = frequency.lastPurchasedAt, !frequency.intervalDays.isEmpty else {
            return ReplenishmentSuggestion(
                keyword: frequency.keyword,
                canSuggestDefaultDate: false,
                suggestedRestockDate: nil,
                windowStartDate: nil,
                windowEndDate: nil,
                basisMedianIntervalDays: nil,
                lastPurchasedAt: frequency.lastPurchasedAt,
                sampleDayCount: dayCount,
                samplePurchaseCount: txCount,
                isHighVolatility: false,
                isPossibleStockpiling: false,
                uncertaintyReasons: ["有效购买日不足 3 天（当前 \(dayCount) 天），样本量不足以给出默认补货窗口。"],
                cannotAssertInventory: true,
                requiresUserConfirmation: true,
                reminderCreated: false,
                summaryNote: "目前只有 \(dayCount) 个购买日的记录，不足 3 天，暂不推定补货周期；也无法确认家中实际库存。"
            )
        }

        // 按自然购买日汇总每日购买量，用于检测任意历史日期（不只是最后一次）的大额囤货
        let dayFmt = localDayFormatter(calendar: calendar)
        var dailyQty: [String: Double] = [:]
        var dailyStd: [String: Double] = [:]
        var dailyStdUnit: [String: String] = [:]
        var dayDateMap: [String: Date] = [:]
        for occ in frequency.sampleRecords {
            let dk = dayFmt.string(from: occ.date)
            dailyQty[dk, default: 0] += occ.quantity
            dayDateMap[dk] = calendar.startOfDay(for: occ.date)
            if let s = occ.standardAmount, let u = occ.standardUnit {
                if dailyStdUnit[dk] == nil || dailyStdUnit[dk] == u {
                    dailyStdUnit[dk] = u
                    dailyStd[dk, default: 0] += s
                }
            }
        }
        let orderedDays = dayDateMap.keys.sorted()
        let qtySeries = orderedDays.map { dailyQty[$0] ?? 0 }
        let baselineQty = computeMedian(qtySeries) ?? 0
        var stockpilingDayIndices = Set<Int>()
        for (idx, q) in qtySeries.enumerated() where baselineQty > 0 && q >= baselineQty * 2.0 {
            stockpilingDayIndices.insert(idx)
        }
        // 标准总量兜底检测（如平时买 1×500g，某次买 1×1.5kg）
        let unitGroups = Set(dailyStdUnit.values)
        if unitGroups.count == 1 {
            let stdSeries = orderedDays.compactMap { dailyStd[$0] }
            if let baseStd = computeMedian(stdSeries), baseStd > 0 {
                for (idx, dk) in orderedDays.enumerated() {
                    if let val = dailyStd[dk], val >= baseStd * 1.8 {
                        stockpilingDayIndices.insert(idx)
                    }
                }
            }
        }

        let isStockpilingLatest = stockpilingDayIndices.contains(orderedDays.count - 1)
        let allIntervals = frequency.intervalDays
        let recentStartIdx = max(0, allIntervals.count - 6)
        let recentIntervals = Array(allIntervals.suffix(6)).map(Double.init)
        let medianInterval = round2(computeMedian(recentIntervals) ?? 0)
        // 只有当历史大额囤货日紧随其后的那段购买间隔确实明显拉长（>= 其他常规段中位数或最小间隔的 1.4 倍）时，
        // 才判定为存在「囤货长间隔」并剔除；若间隔一直平稳（如 11/21 买 2 袋、12/05 买 1 袋、12/19 买 1 袋，均为 14 天），不误报囤货。
        let minRecentInterval = recentIntervals.min() ?? 0
        var historicalStockpilingIndices = Set<Int>()
        for idx in stockpilingDayIndices where idx < orderedDays.count - 1 && idx < allIntervals.count {
            let followingGap = Double(allIntervals[idx])
            let otherGaps = allIntervals.enumerated()
                .filter { $0.offset >= recentStartIdx && $0.offset != idx }
                .map { Double($0.element) }
            let otherBaseline = computeMedian(otherGaps) ?? minRecentInterval
            if otherBaseline > 0 && followingGap >= otherBaseline * 1.4 && followingGap > minRecentInterval * 1.4 {
                historicalStockpilingIndices.insert(idx)
            }
        }
        let hasHistoricalStockpilingInterval = !historicalStockpilingIndices.isEmpty

        // 默认取近期（最多最近 6 段）间隔的中位数
        var adjustedMedian: Double? = nil
        if hasHistoricalStockpilingInterval {
            var regularIntervals: [Double] = []
            for i in recentStartIdx..<allIntervals.count {
                // i 段间隔对应「第 i 个购买日之后」的消耗期；若该购买日是历史大额囤货则剔除出常规节奏
                if !historicalStockpilingIndices.contains(i) {
                    regularIntervals.append(Double(allIntervals[i]))
                }
            }
            if !regularIntervals.isEmpty {
                adjustedMedian = round2(computeMedian(regularIntervals) ?? medianInterval)
                reasons.append("历史上存在单次大额囤货后的长间隔，已同时给出剔除囤货段后的参考间隔（\(formatClean(adjustedMedian!)) 天）。")
            } else {
                reasons.append("历史上存在单次大额囤货，常规间隔样本偏少，预测窗口存在不确定性。")
            }
        }

        let effectiveInterval = adjustedMedian ?? medianInterval
        let minInt = recentIntervals.min() ?? 0
        let maxInt = recentIntervals.max() ?? 0
        let isHighVolatility = medianInterval > 0 && ((maxInt - minInt) / max(1.0, medianInterval) >= 0.5)
        if isHighVolatility {
            reasons.append("近期购买间隔波动较大（\(Int(minInt))–\(Int(maxInt)) 天，中位数 \(formatClean(medianInterval)) 天），预测窗口存在不确定性。")
        }
        if isStockpilingLatest {
            reasons.append("最近一次购买量明显高于平时中位数，可能存在囤货，实际消耗节奏可能更慢。")
        }
        if frequency.needsUserDisambiguation {
            reasons.append("命中了多个不同款式/品牌，建议先确认你要关注哪一款再设提醒。")
        }

        let offsetDays = max(1, Int(effectiveInterval.rounded()))
        let lastDayStart = calendar.startOfDay(for: lastDate)
        let todayStart = calendar.startOfDay(for: now)
        let estimated = calendar.date(byAdding: .day, value: offsetDays, to: lastDayStart)

        // 若推算补货日已经早于今天 → 标记为过期窗口，绝不建议过去日期
        var isOverdueWindow = false
        var overdueDays = 0
        var finalSuggested: Date? = estimated
        var winStart: Date? = nil
        var winEnd: Date? = nil

        if let est = estimated {
            if est < todayStart {
                isOverdueWindow = true
                overdueDays = max(1, calendar.dateComponents([.day], from: est, to: todayStart).day ?? 1)
                finalSuggested = nil
                reasons.append("按惯常间隔推算的上次窗口（\(dayFmt.string(from: est))）已过去 \(overdueDays) 天，可能已换渠道、暂停使用或漏记小票，不能直接按过去日期创建提醒。")
            } else {
                let spread = isHighVolatility ? 3 : 2
                winStart = calendar.date(byAdding: .day, value: -spread, to: est)
                winEnd = calendar.date(byAdding: .day, value: spread, to: est)
            }
        }

        let canSuggest = !frequency.needsUserDisambiguation && !isOverdueWindow
        let noteParts: [String]
        if isOverdueWindow {
            noteParts = [
                "距上次购买已超过惯常周期约 \(overdueDays) 天，暂不直接推算未来日期。请问你现在还需要设置新的提醒日期吗？",
                "这只是购买记录推断，无法确认当前实际库存；未经你明确确认商品和时间前，不会创建任何提醒。"
            ] + reasons
        } else {
            noteParts = [
                "按近期 \(dayCount) 个购买日的间隔中位数（\(formatClean(effectiveInterval)) 天）估计，可参考下次采购日期。",
                "这只是购买记录推断，无法确认当前实际库存；未经你明确确认商品和时间前，不会创建任何提醒。"
            ] + reasons
        }

        return ReplenishmentSuggestion(
            keyword: frequency.keyword,
            canSuggestDefaultDate: canSuggest,
            suggestedRestockDate: finalSuggested,
            windowStartDate: winStart,
            windowEndDate: winEnd,
            basisMedianIntervalDays: medianInterval,
            lastPurchasedAt: lastDate,
            sampleDayCount: dayCount,
            samplePurchaseCount: txCount,
            isHighVolatility: isHighVolatility,
            isPossibleStockpiling: isStockpilingLatest,
            uncertaintyReasons: reasons,
            cannotAssertInventory: true,
            requiresUserConfirmation: true,
            reminderCreated: false,
            summaryNote: noteParts.joined(separator: " "),
            isOverdueWindow: isOverdueWindow,
            overdueDays: overdueDays,
            estimatedExpectedDate: estimated,
            hasHistoricalStockpilingInterval: hasHistoricalStockpilingInterval,
            adjustedMedianIntervalDays: adjustedMedian
        )
    }

    // MARK: - 内部辅助

    private struct VariantBucket {
        let variantKey: String
        let displayTitle: String
        var totalPaid: Decimal = 0
        var totalQuantity: Double = 0
        var txIDs = Set<UUID>()
        var dayKeys = Set<String>()
        var hasUnallocatedRefund = false
        var unitPrices: [(unit: String, price: Double)] = []

        var singleStandardUnit: String? {
            let units = Set(unitPrices.map(\.unit))
            return units.count == 1 ? units.first : nil
        }

        var avgUnitPrice: Double? {
            guard singleStandardUnit != nil, !unitPrices.isEmpty else { return nil }
            let sum = unitPrices.reduce(0.0) { $0 + $1.price }
            return ReceiptLineItemAnalyticsEngine.round2(sum / Double(unitPrices.count))
        }
    }

    private static func aggregateByVariant(
        transactions: [ReceiptLedgerTransaction],
        aliases: [String: String] = [:],
        calendar: Calendar
    ) -> (buckets: [String: VariantBucket], excludedAncillaryCount: Int, excludedAncillaryPaid: Double) {
        let dayFmt = localDayFormatter(calendar: calendar)
        var buckets: [String: VariantBucket] = [:]
        var ancillaryCount = 0
        var ancillaryPaid = Decimal(0)
        for tx in transactions {
            let dayKey = dayFmt.string(from: tx.date)
            for item in tx.lineItems {
                if item.isAncillaryFee {
                    ancillaryCount += 1
                    ancillaryPaid += max(0, item.paidAmount)
                    continue
                }
                let id = ReceiptItemIdentityMatcher.identity(for: item, aliases: aliases)
                var bucket = buckets[id.variantKey] ?? VariantBucket(variantKey: id.variantKey, displayTitle: id.displayTitle)
                bucket.totalPaid += max(0, item.paidAmount)
                bucket.totalQuantity += item.quantity
                bucket.txIDs.insert(tx.transactionId)
                bucket.dayKeys.insert(dayKey)
                if tx.hasUnallocatedRefund { bucket.hasUnallocatedRefund = true }
                if let u = item.standardUnit, let p = item.unitPricePerStandard, p > 0 {
                    bucket.unitPrices.append((u, p))
                }
                buckets[id.variantKey] = bucket
            }
        }
        return (buckets, ancillaryCount, round2(decimalToDouble(ancillaryPaid)))
    }

    private static func buildPeriodDriverSummary(
        freqDelta: Int,
        qtyDelta: Double,
        unitPriceDelta: Double?,
        amtDelta: Double
    ) -> String {
        var parts: [String] = []
        if freqDelta > 0 { parts.append("购买次数增加 \(freqDelta) 次") }
        else if freqDelta < 0 { parts.append("购买次数减少 \(-freqDelta) 次") }
        if abs(qtyDelta) > 0.001 {
            parts.append(qtyDelta > 0 ? "累计件数增加 \(formatClean(qtyDelta))" : "累计件数减少 \(formatClean(-qtyDelta))")
        }
        if let uDelta = unitPriceDelta, abs(uDelta) >= 0.01 {
            parts.append(uDelta > 0 ? "均价上涨 ¥\(formatMoney(uDelta))" : "均价下降 ¥\(formatMoney(-uDelta))")
        }
        if parts.isEmpty {
            return abs(amtDelta) < 0.01 ? "基本持平" : (amtDelta > 0 ? "金额增加 ¥\(formatMoney(amtDelta))" : "金额减少 ¥\(formatMoney(-amtDelta))")
        }
        return parts.joined(separator: "，")
    }

    private static func makeOccurrence(item: ReceiptLedgerItem, tx: ReceiptLedgerTransaction) -> ReceiptItemOccurrence {
        let paidD = round2(decimalToDouble(item.paidAmount))
        let listD = round2(decimalToDouble(item.listAmount))
        let listUnitPrice: Double? = {
            guard let std = item.standardAmount, std > 0, let u = item.standardUnit, listD > 0 else { return nil }
            switch u {
            case "g", "ml": return round2(listD / (std / 1000.0))
            case "pcs": return round2(listD / std)
            default: return nil
            }
        }()
        return ReceiptItemOccurrence(
            transactionId: tx.transactionId,
            date: tx.date,
            merchant: item.merchant ?? tx.merchant,
            itemName: item.normalizedName,
            brand: item.brand,
            specText: item.specText,
            quantity: item.quantity,
            paidAmount: paidD,
            perPackPaidAmount: item.perPackPaidAmount,
            standardAmount: item.standardAmount,
            standardUnit: item.standardUnit,
            unitPricePerStandard: item.unitPricePerStandard,
            unitPricePerJin: item.unitPricePerJin,
            unitPriceLabel: item.unitPriceLabel,
            hasUnallocatedRefund: tx.hasUnallocatedRefund,
            incomparableReason: item.incomparableUnitReason,
            currencyCode: item.currencyCode,
            listAmount: listD,
            discountAmount: round2(max(0, listD - paidD)),
            listUnitPricePerStandard: listUnitPrice,
            includesFreeGift: item.isFreeGift,
            mergedLineCount: 1
        )
    }

    private static func computeMedian(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) / 2.0
    }

    private static func extractPackUnitWord(from spec: String) -> String? {
        let units = ["袋", "包", "盒", "瓶", "罐", "桶", "听", "片", "枚", "个", "颗", "只", "支", "卷", "抽"]
        return units.first(where: { spec.contains($0) })
    }

    private static func localDayFormatter(calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    static func round2(_ value: Double) -> Double {
        (value * 100.0).rounded() / 100.0
    }

    static func round3(_ value: Double) -> Double {
        (value * 1000.0).rounded() / 1000.0
    }

    static func decimalToDouble(_ value: Decimal) -> Double {
        NSDecimalNumber(decimal: value).doubleValue
    }

    static func formatMoney(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    static func formatClean(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.2f", value)
    }
}
