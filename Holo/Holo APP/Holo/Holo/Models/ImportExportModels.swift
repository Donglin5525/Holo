//
//  ImportExportModels.swift
//  Holo
//
//  数据导入导出功能的数据结构定义
//  包含导出格式、导入预览、字段映射、导入结果等
//

import Foundation
import CoreData

// MARK: - 导出格式

/// 支持的导出文件格式
enum ExportFormat: String, CaseIterable, Identifiable {
    case csv = "CSV"
    case json = "JSON"
    
    var id: String { rawValue }
    
    /// 文件扩展名
    var fileExtension: String {
        switch self {
        case .csv: return "csv"
        case .json: return "json"
        }
    }
    
    /// 格式说明
    var description: String {
        switch self {
        case .csv: return String(localized: "通用表格格式，Excel/Numbers 可直接打开")
        // JSON 自 1.2.6 起可导入恢复（账户期初余额、分类样式、小票都跟着走），才敢叫「备份」（2026-10-04 体检 D04 的约束随之解除）
        case .json: return String(localized: "完整备份：交易、分类、账户与期初余额都带着，可在新设备导入恢复")
        }
    }
    
    /// MIME 类型
    var mimeType: String {
        switch self {
        case .csv: return "text/csv"
        case .json: return "application/json"
        }
    }
}

// MARK: - 导出日期范围

/// 导出时的日期范围选项
enum ExportDateRange: String, CaseIterable, Identifiable {
    case all = "全部"
    case thisMonth = "本月"
    case lastThreeMonths = "近三个月"
    case lastSixMonths = "近半年"
    case thisYear = "今年"
    case custom = "自定义"
    
    var id: String { rawValue }
    
    /// 计算实际日期范围（custom 返回 nil，需要外部指定）
    var dateRange: ClosedRange<Date>? {
        let cal = Calendar.current
        let now = Date()
        switch self {
        case .all:
            return Date.distantPast...now
        case .thisMonth:
            let start = cal.date(from: cal.dateComponents([.year, .month], from: now))!
            return start...now
        case .lastThreeMonths:
            let start = cal.date(byAdding: .month, value: -3, to: now)!
            return start...now
        case .lastSixMonths:
            let start = cal.date(byAdding: .month, value: -6, to: now)!
            return start...now
        case .thisYear:
            let start = cal.date(from: cal.dateComponents([.year], from: now))!
            return start...now
        case .custom:
            return nil
        }
    }
}

// MARK: - JSON 备份结构

/// JSON 完整备份的顶层结构
struct HoloBackup: Codable {
    let version: String
    let exportDate: Date
    let transactions: [TransactionDTO]
    let categories: [CategoryDTO]
    let accounts: [AccountDTO]
    /// 财务项目（预算 / 专项）；交易经 financeProjectId 挂靠。1.1 及更早的备份没有这一节
    let financeProjects: [FinanceProjectDTO]?

    /// 1.2：交易补齐退款 / 转账 / 手续费 / 分期 / 项目挂靠关系与账单来源，金额改写为十进制字符串。
    /// 更早的备份缺这些关系（转账腿在导出时被整段丢掉、退款会退化成普通收入），导入时按「旧版备份」如实提示
    static let currentVersion = "1.2"

    /// 1.2 之前的备份缺退款 / 转账 / 分期等关系字段：退款会退化成普通收入、转账腿整段缺失，不能原样恢复。
    /// 按版本号比大小（不是「不等于 1.2」），将来更高版本的备份不会被误报成旧版
    var isLegacy: Bool {
        Self.numericVersion(version) < Self.numericVersion(Self.currentVersion)
    }

    private static func numericVersion(_ text: String) -> Int {
        let parts = text.split(separator: ".").compactMap { Int($0) }
        return parts.prefix(2).reduce(0) { $0 * 100 + $1 }
    }
}

/// 备份 JSON 里的金额写法：新备份一律写成十进制字符串（"19.99"），旧备份是 JSON 数字。
/// 数字会先被解析成二进制浮点（19.99 → 19.989999…），要按最短十进制写法还原才不丢「分」
enum BackupAmount {
    static func decode<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) throws -> Decimal {
        guard let value = try decodeIfPresent(container, key) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "备份里缺少金额")
        }
        return value
    }

    static func decodeIfPresent<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) throws -> Decimal? {
        if let text = try? container.decode(String.self, forKey: key) {
            return Decimal(string: text)
        }
        if let number = try? container.decode(Double.self, forKey: key) {
            return Decimal(string: String(number)) ?? Decimal(number)
        }
        return try container.decodeIfPresent(Decimal.self, forKey: key)
    }

    static func encode<K: CodingKey>(_ value: Decimal, to container: inout KeyedEncodingContainer<K>, _ key: K) throws {
        try container.encode(NSDecimalNumber(decimal: value).stringValue, forKey: key)
    }

    /// 落库前统一舍到「分」（与记账口径一致）
    static func roundedToCents(_ value: Decimal) -> Decimal {
        NSDecimalNumber(decimal: value).rounding(accordingToBehavior: roundingBehavior).decimalValue
    }

    private static let roundingBehavior = NSDecimalNumberHandler(
        roundingMode: .plain, scale: 2,
        raiseOnExactness: false, raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false
    )
}

/// 交易记录的数据传输对象（用于 JSON 序列化）
struct TransactionDTO: Codable {
    let id: String
    let amount: Decimal
    let type: String
    let categoryName: String
    let accountName: String
    let accountId: String?
    let categoryId: String?
    let date: Date
    let note: String?
    /// 记一笔「备注」栏原文（与 note「名称」是两个字段；此前只导出 note，备注在搬家时静默丢失）
    let remark: String?
    let tags: [String]?
    let createdAt: Date
    let updatedAt: Date
    /// 小票图片文件名（仅「包含小票图片」导出时有值；对应 ZIP 包内 receipts/ 目录同名文件）
    let receipts: [String]?
    // MARK: 1.2 起的关系与来源（转账腿没有分类，categoryId / categoryName 为空）
    /// 退款行指向的原消费
    let refundOfTransactionId: String?
    /// 转账组：转出腿与转入腿同一组
    let transferGroupId: String?
    /// 手续费腿所属的转账组
    let transferFeeOfGroupId: String?
    /// 对账调整标记（转账的转出 / 转入两腿为 true：不计收支）
    let isReconciliationAdjustment: Bool?
    let installmentGroupId: String?
    let installmentIndex: Int?
    let installmentTotal: Int?
    /// 挂靠的财务项目
    let financeProjectId: String?
    // MARK: 1.2 起的账单来源（微信 / 支付宝 / 银行账单导入留下的标记）：换机后再导入同一份账单，仍能按原始单号防重
    let importSource: String?
    let importSourceRef: String?
    let importBalance: Decimal?

    init(
        id: String, amount: Decimal, type: String, categoryName: String, accountName: String,
        accountId: String? = nil, categoryId: String? = nil,
        date: Date, note: String?, tags: [String]? = nil, createdAt: Date, updatedAt: Date,
        remark: String? = nil, receipts: [String]? = nil,
        refundOfTransactionId: String? = nil, transferGroupId: String? = nil, transferFeeOfGroupId: String? = nil,
        isReconciliationAdjustment: Bool? = nil,
        installmentGroupId: String? = nil, installmentIndex: Int? = nil, installmentTotal: Int? = nil,
        financeProjectId: String? = nil,
        importSource: String? = nil, importSourceRef: String? = nil, importBalance: Decimal? = nil
    ) {
        self.id = id
        self.amount = amount
        self.type = type
        self.categoryName = categoryName
        self.accountName = accountName
        self.accountId = accountId
        self.categoryId = categoryId
        self.date = date
        self.note = note
        self.remark = remark
        self.tags = tags
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.receipts = receipts
        self.refundOfTransactionId = refundOfTransactionId
        self.transferGroupId = transferGroupId
        self.transferFeeOfGroupId = transferFeeOfGroupId
        self.isReconciliationAdjustment = isReconciliationAdjustment
        self.installmentGroupId = installmentGroupId
        self.installmentIndex = installmentIndex
        self.installmentTotal = installmentTotal
        self.financeProjectId = financeProjectId
        self.importSource = importSource
        self.importSourceRef = importSourceRef
        self.importBalance = importBalance
    }

    private enum CodingKeys: String, CodingKey {
        case id, amount, type, categoryName, accountName, accountId, categoryId, date, note, remark, tags
        case createdAt, updatedAt, receipts
        case refundOfTransactionId, transferGroupId, transferFeeOfGroupId, isReconciliationAdjustment
        case installmentGroupId, installmentIndex, installmentTotal, financeProjectId
        case importSource, importSourceRef, importBalance
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        amount = try BackupAmount.decode(container, .amount)
        type = try container.decode(String.self, forKey: .type)
        categoryName = try container.decode(String.self, forKey: .categoryName)
        accountName = try container.decode(String.self, forKey: .accountName)
        accountId = try container.decodeIfPresent(String.self, forKey: .accountId)
        categoryId = try container.decodeIfPresent(String.self, forKey: .categoryId)
        date = try container.decode(Date.self, forKey: .date)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        remark = try container.decodeIfPresent(String.self, forKey: .remark)
        tags = try container.decodeIfPresent([String].self, forKey: .tags)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        receipts = try container.decodeIfPresent([String].self, forKey: .receipts)
        refundOfTransactionId = try container.decodeIfPresent(String.self, forKey: .refundOfTransactionId)
        transferGroupId = try container.decodeIfPresent(String.self, forKey: .transferGroupId)
        transferFeeOfGroupId = try container.decodeIfPresent(String.self, forKey: .transferFeeOfGroupId)
        isReconciliationAdjustment = try container.decodeIfPresent(Bool.self, forKey: .isReconciliationAdjustment)
        installmentGroupId = try container.decodeIfPresent(String.self, forKey: .installmentGroupId)
        installmentIndex = try container.decodeIfPresent(Int.self, forKey: .installmentIndex)
        installmentTotal = try container.decodeIfPresent(Int.self, forKey: .installmentTotal)
        financeProjectId = try container.decodeIfPresent(String.self, forKey: .financeProjectId)
        importSource = try container.decodeIfPresent(String.self, forKey: .importSource)
        importSourceRef = try container.decodeIfPresent(String.self, forKey: .importSourceRef)
        importBalance = try BackupAmount.decodeIfPresent(container, .importBalance)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try BackupAmount.encode(amount, to: &container, .amount)
        try container.encode(type, forKey: .type)
        try container.encode(categoryName, forKey: .categoryName)
        try container.encode(accountName, forKey: .accountName)
        try container.encodeIfPresent(accountId, forKey: .accountId)
        try container.encodeIfPresent(categoryId, forKey: .categoryId)
        try container.encode(date, forKey: .date)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encodeIfPresent(remark, forKey: .remark)
        try container.encodeIfPresent(tags, forKey: .tags)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(receipts, forKey: .receipts)
        try container.encodeIfPresent(refundOfTransactionId, forKey: .refundOfTransactionId)
        try container.encodeIfPresent(transferGroupId, forKey: .transferGroupId)
        try container.encodeIfPresent(transferFeeOfGroupId, forKey: .transferFeeOfGroupId)
        try container.encodeIfPresent(isReconciliationAdjustment, forKey: .isReconciliationAdjustment)
        try container.encodeIfPresent(installmentGroupId, forKey: .installmentGroupId)
        try container.encodeIfPresent(installmentIndex, forKey: .installmentIndex)
        try container.encodeIfPresent(installmentTotal, forKey: .installmentTotal)
        try container.encodeIfPresent(financeProjectId, forKey: .financeProjectId)
        try container.encodeIfPresent(importSource, forKey: .importSource)
        try container.encodeIfPresent(importSourceRef, forKey: .importSourceRef)
        if let importBalance {
            try BackupAmount.encode(importBalance, to: &container, .importBalance)
        }
    }
}

/// 分类的数据传输对象
struct CategoryDTO: Codable {
    let id: String
    let name: String
    let icon: String
    let color: String
    let type: String
    let isDefault: Bool
    let isSystem: Bool?
    let sortOrder: Int
    let parentId: String?
}

/// 账户的数据传输对象
struct AccountDTO: Codable {
    let id: String
    let name: String
    let type: String
    let isDefault: Bool
    let icon: String?
    let color: String?
    /// 期初余额：账户余额 = 期初 + 交易净额，备份不带它，换机后余额就对不上
    let initialBalance: Decimal?
    let sortOrder: Int?
    let isArchived: Bool?
    let notes: String?
    let createdAt: Date?
    let updatedAt: Date?
    // MARK: 1.2 起：信用卡参数
    let billingDay: Int?
    let dueDay: Int?
    let creditLimit: Decimal?
    let dueReminderEnabled: Bool?
    let dueReminderLeadDays: Int?

    init(
        id: String, name: String, type: String, isDefault: Bool,
        icon: String? = nil, color: String? = nil, initialBalance: Decimal? = nil,
        sortOrder: Int? = nil, isArchived: Bool? = nil, notes: String? = nil,
        createdAt: Date? = nil, updatedAt: Date? = nil,
        billingDay: Int? = nil, dueDay: Int? = nil, creditLimit: Decimal? = nil,
        dueReminderEnabled: Bool? = nil, dueReminderLeadDays: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.isDefault = isDefault
        self.icon = icon
        self.color = color
        self.initialBalance = initialBalance
        self.sortOrder = sortOrder
        self.isArchived = isArchived
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.billingDay = billingDay
        self.dueDay = dueDay
        self.creditLimit = creditLimit
        self.dueReminderEnabled = dueReminderEnabled
        self.dueReminderLeadDays = dueReminderLeadDays
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, type, isDefault, icon, color, initialBalance, sortOrder, isArchived, notes, createdAt, updatedAt
        case billingDay, dueDay, creditLimit, dueReminderEnabled, dueReminderLeadDays
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        type = try container.decode(String.self, forKey: .type)
        isDefault = try container.decode(Bool.self, forKey: .isDefault)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        color = try container.decodeIfPresent(String.self, forKey: .color)
        initialBalance = try BackupAmount.decodeIfPresent(container, .initialBalance)
        sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder)
        isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        billingDay = try container.decodeIfPresent(Int.self, forKey: .billingDay)
        dueDay = try container.decodeIfPresent(Int.self, forKey: .dueDay)
        creditLimit = try BackupAmount.decodeIfPresent(container, .creditLimit)
        dueReminderEnabled = try container.decodeIfPresent(Bool.self, forKey: .dueReminderEnabled)
        dueReminderLeadDays = try container.decodeIfPresent(Int.self, forKey: .dueReminderLeadDays)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(type, forKey: .type)
        try container.encode(isDefault, forKey: .isDefault)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encodeIfPresent(color, forKey: .color)
        if let initialBalance {
            try BackupAmount.encode(initialBalance, to: &container, .initialBalance)
        }
        try container.encodeIfPresent(sortOrder, forKey: .sortOrder)
        try container.encodeIfPresent(isArchived, forKey: .isArchived)
        try container.encodeIfPresent(notes, forKey: .notes)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(billingDay, forKey: .billingDay)
        try container.encodeIfPresent(dueDay, forKey: .dueDay)
        if let creditLimit {
            try BackupAmount.encode(creditLimit, to: &container, .creditLimit)
        }
        try container.encodeIfPresent(dueReminderEnabled, forKey: .dueReminderEnabled)
        try container.encodeIfPresent(dueReminderLeadDays, forKey: .dueReminderLeadDays)
    }
}

/// 财务项目（预算 / 专项）的数据传输对象
struct FinanceProjectDTO: Codable {
    let id: String
    let name: String
    let icon: String
    let color: String
    let note: String?
    let startDate: Date?
    let endDate: Date?
    let budgetAmount: Decimal?
    let status: String?
    let createdAt: Date?
    let updatedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, color, note, startDate, endDate, budgetAmount, status, createdAt, updatedAt
    }

    init(
        id: String, name: String, icon: String, color: String, note: String? = nil,
        startDate: Date? = nil, endDate: Date? = nil, budgetAmount: Decimal? = nil,
        status: String? = nil, createdAt: Date? = nil, updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
        self.note = note
        self.startDate = startDate
        self.endDate = endDate
        self.budgetAmount = budgetAmount
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        icon = try container.decode(String.self, forKey: .icon)
        color = try container.decode(String.self, forKey: .color)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        startDate = try container.decodeIfPresent(Date.self, forKey: .startDate)
        endDate = try container.decodeIfPresent(Date.self, forKey: .endDate)
        budgetAmount = try BackupAmount.decodeIfPresent(container, .budgetAmount)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(icon, forKey: .icon)
        try container.encode(color, forKey: .color)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encodeIfPresent(startDate, forKey: .startDate)
        try container.encodeIfPresent(endDate, forKey: .endDate)
        if let budgetAmount {
            try BackupAmount.encode(budgetAmount, to: &container, .budgetAmount)
        }
        try container.encodeIfPresent(status, forKey: .status)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }
}

// MARK: - 分类智能匹配

/// 分类匹配类型
enum CategoryMatchType {
    case exact       // 精确复用（type + 一级 + 二级完全相同）
    case synonym     // 保留旧枚举值，导入流程不再自动使用
    case fuzzy       // 保留旧枚举值，导入流程不再自动使用
    case unmatched   // 无精确分类，导入时按原始科目创建
}

/// 分类匹配结果
struct CategoryMatchResult: Identifiable {
    /// 原始一级分类名（来自 CSV）
    let originalPrimary: String
    /// 原始二级分类名（来自 CSV）
    let originalSub: String
    /// 交易类型（防止收入/支出同名分类去重碰撞）
    let type: TransactionType
    /// 匹配类型
    var matchType: CategoryMatchType
    /// 匹配到的分类（可能为 nil）
    var matchedCategory: Category?
    /// 候选分类列表（用于用户手动选择）
    var candidates: [Category]
    /// 匹配置信度（0.0 ~ 1.0）
    var confidence: Double
    /// 用户是否手动修改过
    var isManuallyModified: Bool
    /// 一级分类是否匹配（用于判断是否需要降级）
    let primaryCategoryMatched: Bool
    /// 用户是否确认创建新分类（unmatched 时使用）
    var confirmedCreateNew: Bool = false
    /// 用户是否已确认此匹配结果
    var isConfirmed: Bool = false

    /// 便捷属性：是否有匹配结果
    var hasMatch: Bool { matchedCategory != nil }

    /// 生成唯一标识（含 type 防止收入/支出同名分类碰撞）
    var id: String { uniqueKey }
    var uniqueKey: String { "\(type.rawValue)|\(originalPrimary)|\(originalSub)" }

    /// 是否需要用户确认才能导入
    var needsConfirmation: Bool {
        return false
    }

    /// 是否会在导入时创建原始分类
    var willCreateOriginalCategory: Bool {
        matchedCategory == nil
    }
}

// MARK: - 导入相关

/// CSV 解析后的预览数据
struct ImportPreviewData {
    /// 原始表头
    let headers: [String]
    /// 解析出的所有行（每行为字段值数组）
    let rows: [[String]]
    /// 自动检测的字段映射
    var fieldMapping: FieldMapping
    /// 检测到的导入模板类型
    let detectedTemplate: ImportTemplate
    /// 文件名
    let fileName: String
}

/// 字段映射关系：HOLO 字段 → CSV 列索引
struct FieldMapping {
    /// 日期列索引
    var dateIndex: Int?
    /// 时间列索引（部分格式日期和时间分开）
    var timeIndex: Int?
    /// 交易类型列索引
    var typeIndex: Int?
    /// 金额列索引
    var amountIndex: Int?
    /// 一级分类列索引
    var primaryCategoryIndex: Int?
    /// 二级分类列索引
    var subCategoryIndex: Int?
    /// 账户列索引
    var accountIndex: Int?
    /// 备注/名称列索引
    var noteIndex: Int?
    /// 描述列索引（合并到 note）
    var descriptionIndex: Int?
    /// 商家列索引（合并到 note）
    var merchantIndex: Int?
    /// 标签列索引
    var tagsIndex: Int?
    /// 分期列索引（HOLO 导出「分期」列，值 "x/y"；无分期列为 nil）
    var installmentIndex: Int? = nil
    // MARK: 账单导入扩展列（微信/支付宝/银行账单；普通 CSV 为 nil）
    /// 交易对方列索引（优先于 merchantIndex 进 note）
    var counterpartyIndex: Int? = nil
    /// 交易状态列索引（微信「当前状态」/支付宝「交易状态」/银行「摘要状态」，非成功态默认跳过）
    var statusIndex: Int? = nil
    /// 交易单号列索引（微信/支付宝全局唯一单号，同源防重）
    var refIndex: Int? = nil
    /// 收入金额列索引（银行「收/支」分列格式；与 amountIndex 互斥使用）
    var incomeAmountIndex: Int? = nil
    /// 支出金额列索引（银行「收/支」分列格式；与 amountIndex 互斥使用）
    var expenseAmountIndex: Int? = nil
    /// 余额列索引（银行流水「交易后余额」；导入后用于余额核对与连续性校验，可空）
    var balanceIndex: Int? = nil
    // MARK: HOLO 自家导出的身份与关系列（2026-12-27 账本搬家修复；只有 HOLO 导出文件才有，外部账单为 nil）
    /// 「交易ID」列索引：有这一列 = HOLO 自家导出，导入按 id 幂等（同一文件重导不翻倍、同日同额真消费不被吃）
    var transactionIdIndex: Int? = nil
    /// 「原交易ID」列索引：退款行指回被退的原消费
    var originalTransactionIdIndex: Int? = nil
    /// 「转入账户」列索引：非空即转账行（一笔转账 = 一行，账户列是转出账户）
    var transferToAccountIndex: Int? = nil
    /// 「手续费」列索引：转账手续费金额
    var transferFeeIndex: Int? = nil
    /// 「分期组」列索引：分期组 id，沿用原组（同一笔分期拆成多月文件导回仍是同一组）
    var installmentGroupIndex: Int? = nil
    /// 「补充备注」列索引：记一笔里「备注」栏的原文（「备注」列对应的是「名称」栏）。只有 HOLO 导出文件才有
    var remarkIndex: Int? = nil
    /// 「小票」列索引：小票图片文件名（多个用 ; 分隔），对应「包含小票图片」ZIP 包内 receipts/ 目录下的同名文件
    var receiptIndex: Int? = nil
}

/// 账单来源类型（账单智能导入）
enum BillSourceKind: String {
    case wechat
    case alipay
    case bank
    case csv

    /// 落库到 Transaction.importSource 的标记
    var importSourceToken: String {
        switch self {
        case .wechat: return "wechat"
        case .alipay: return "alipay"
        case .bank: return "bank"
        case .csv: return "csv"
        }
    }
}

/// 导入模板类型（自动检测 CSV 来源）
enum ImportTemplate: String, CaseIterable, Identifiable {
    case holo = "HOLO"
    case holoBackup = "Holo 备份"
    case moze = "MOZE"
    case generic = "通用 CSV"
    case wechatBill = "微信账单"
    case alipayBill = "支付宝账单"

    var id: String { rawValue }

    /// 模板说明
    var description: String {
        switch self {
        case .holo: return "HOLO 导出的 CSV 文件"
        case .holoBackup: return "Holo 导出的完整备份（JSON）"
        case .moze: return "MOZE 记账 App 导出的 CSV"
        case .generic: return "其他格式，需手动确认映射"
        case .wechatBill: return "微信支付账单明细（固定格式，自动识别）"
        case .alipayBill: return "支付宝交易流水明细（固定格式，自动识别）"
        }
    }

    /// 是否为账单类模板（决定是否启用账单规则：状态过滤、不计收支过滤等）
    var isBillTemplate: Bool { self == .wechatBill || self == .alipayBill }
}

/// 待导入的单条交易数据（解析后、写入前的中间结构）
struct ImportTransactionItem {
    let date: Date
    let type: TransactionType
    let amount: Decimal
    var primaryCategory: String
    var subCategory: String
    var accountName: String
    var note: String?
    let tags: [String]?
    /// 账单原始交易单号（微信/支付宝全局唯一），同源防重与追溯；普通 CSV 为 nil
    var sourceRef: String? = nil
    /// 账单来源标记；普通 CSV 为 nil
    var source: BillSourceKind? = nil
    /// 账单原始余额列（银行流水「交易后余额」，可正可负）；无余额列的账单为 nil
    var importBalance: Decimal? = nil
    /// 账单状态里带的部分退款金额（微信「已退款(¥50.00)」）；导入时自动补一笔关联退款
    var refundedAmount: Decimal? = nil
    // MARK: HOLO 自家导出的身份与关系（只有带「交易ID」列的文件才有值；外部账单全为 nil）
    /// 原交易 id：导入按它幂等，并原样保留（换机后仍是同一笔账）
    var transactionId: UUID? = nil
    /// 退款行指向的原消费 id
    var refundOfTransactionId: UUID? = nil
    /// 转账行的转入账户名（账户列是转出账户）
    var transferToAccountName: String? = nil
    /// 转账手续费
    var transferFee: Decimal? = nil
    /// 分期组 id
    var installmentGroupId: UUID? = nil
    /// 「补充备注」列的原文（记一笔的「备注」栏）
    var remark: String? = nil
    /// 「小票」列里的图片文件名（按顺序）；只有「包含小票图片」的 HOLO 导出文件才有
    var receiptFileNames: [String] = []
}

/// 批量导入结果
struct BatchImportResult {
    /// 成功导入条数
    let successCount: Int
    /// 失败条目（行号 + 错误原因）
    let failedItems: [(index: Int, error: String)]
    /// 新建的分类数量
    let newCategoriesCount: Int
    /// 新建的账户数量
    let newAccountsCount: Int
    /// 跳过的重复条数（默认去重策略下）
    let skippedDuplicateCount: Int
    /// 本次导入的批次 ID（用于撤回），未导入成功时为 nil
    let batchId: UUID?
    /// 最终存盘是否成功（失败时部分数据可能未落库，需提示用户重试）
    let saveSucceeded: Bool
    /// 账单导入时自动关联到原消费的退款笔数
    var refundLinkedCount: Int = 0
    /// 账单里找不到原消费、已跳过的退款行数
    var refundUnmatchedCount: Int = 0
    /// 随「包含小票图片」压缩包一起恢复的小票张数
    var receiptsRestoredCount: Int = 0
    /// 是 Holo 备份（JSON）导入：结果页不显示「余额核对」——那是给带余额列的账单做的，对备份既不准确也没意义
    var isBackupImport: Bool = false

    init(
        successCount: Int,
        failedItems: [(index: Int, error: String)],
        newCategoriesCount: Int,
        newAccountsCount: Int,
        skippedDuplicateCount: Int = 0,
        batchId: UUID? = nil,
        saveSucceeded: Bool = true
    ) {
        self.successCount = successCount
        self.failedItems = failedItems
        self.newCategoriesCount = newCategoriesCount
        self.newAccountsCount = newAccountsCount
        self.skippedDuplicateCount = skippedDuplicateCount
        self.batchId = batchId
        self.saveSucceeded = saveSucceeded
    }

    /// 总条数
    var totalCount: Int { successCount + failedItems.count + skippedDuplicateCount }
    /// 是否全部成功（无失败、无跳过、存盘成功）
    var isAllSuccess: Bool { failedItems.isEmpty && skippedDuplicateCount == 0 && saveSucceeded }
}

// MARK: - 重复导入策略

/// 导入时的重复交易处理策略
enum ImportDuplicatePolicy {
    /// 默认：跳过疑似重复交易（日期+金额+类型+分类+账户 匹配）
    case skipDuplicates
    /// 用户确认后强制全部导入（不去重）
    case importAll
}

// MARK: - 导入批次记录（用于撤回）

/// 一次导入的批次记录，持久化在 UserDefaults，支持 24 小时内撤回
struct ImportBatchRecord: Codable, Identifiable {
    let id: UUID            // = Transaction.importBatchId
    let fileName: String
    let importedAt: Date
    let successCount: Int
    let failedCount: Int
    let skippedDuplicateCount: Int
    let newCategoriesCount: Int
    let newAccountsCount: Int

    /// 是否仍在 24 小时撤回窗口内
    var isWithinUndoWindow: Bool {
        importedAt.addingTimeInterval(24 * 3600) > Date()
    }
}

/// 撤回操作的结果
struct UndoResult {
    let deletedTransactions: Int
    let deletedCategories: Int
    let deletedAccounts: Int
}

/// 撤回失败原因
enum UndoBatchError: LocalizedError {
    case batchNotFound
    case editedTransactionsExist(count: Int)

    var errorDescription: String? {
        switch self {
        case .batchNotFound:
            return "找不到该导入批次"
        case .editedTransactionsExist(let count):
            return "有 \(count) 条交易在导入后被编辑过，无法整批撤回。如需撤回，请先手动处理这些交易。"
        }
    }
}

// MARK: - 导入扫描摘要（流式扫描产物）

/// 流式扫描 CSV 后的摘要——只持有统计和样本，不持有全部数据，内存恒定
struct ImportScanSummary {
    let fileName: String
    let headers: [String]
    let detectedTemplate: ImportTemplate
    var fieldMapping: FieldMapping
    /// 数据总行数（不含表头）
    let totalRows: Int
    /// 可成功解析的条数
    let parseableCount: Int
    /// 解析失败的条数
    let failedCount: Int
    /// 采样警告（前 N 条，含 blocking 与 advisory）
    let warnings: [ParseWarning]
    /// 前 5 行原始数据（供预览展示）
    let sampleRows: [[String]]
    /// 扫描期收集的所有分类描述符（去重），供 ViewModel 结合已有分类算精确复用计划
    let incomingDescriptors: [ImportCategoryDescriptor]
    /// 扫描期累加的分类计划（哪些一级/二级会被新建）
    let categoryPlan: ImportCategoryPlan
    /// 前 N 条解析失败的明细（行号 + 原因）
    let topFailures: [(index: Int, error: String)]
    /// 账单导入附加信息（微信/支付宝/银行账单时非 nil；普通 CSV 为 nil）
    var billInfo: BillScanInfo? = nil
    /// 账单数据行的轻量投影（软检测用；普通 CSV 或超出保护上限时为 nil）
    var billProjections: [BillRowProjection]? = nil
    /// 分期识别结论（强信号自动归组 + 弱信号疑似组；无分期信号的文件为 nil）
    var installmentInfo: InstallmentScanInfo? = nil
    /// HOLO 自家导出的交易 id（预览据此算「库里已存在多少」，与导入的身份幂等同口径）；非 HOLO 导出或超上限为 nil
    var transactionIds: [UUID]? = nil
    /// Holo 备份（JSON）附加信息；其他文件为 nil
    var backup: BackupScanInfo? = nil
}

/// Holo 备份的扫描附加信息：账户 / 分类 / 项目在本机是「新建」还是「复用」的结论，以及小票张数。
/// 结论由 FinanceRepository.resolveBackupStructure 一处给出——预览页显示的数字与导入落库是同一套判定
struct BackupScanInfo {
    /// 旧版备份（1.2 之前导出）：缺退款 / 转账关系，退款会按普通收入导入、转账不会恢复
    let isLegacy: Bool
    var accountsToCreate = 0
    /// 同名、且本机还没有任何账目的账户（新设备预置的那几个就是）：按备份更新期初余额、类型、样式与备注
    var accountsToAdopt = 0
    /// 本机已经在用的同名账户：保持本机设置不变
    var accountsToReuse = 0
    var categoriesToCreate = 0
    var categoriesToReuse = 0
    var projectsToCreate = 0
    /// 备份里登记的小票张数
    let receiptCount: Int
    /// 本次随压缩包带回来、能真正恢复的小票张数
    let receiptImagesAvailable: Int
}

/// 分期识别的完整结论（扫描期一次成型；预览区块展示与导入落库共用）
struct InstallmentScanInfo {
    /// 强信号自动归组：过滤后数据行号（1-based） → 期次赋值
    let assignments: [Int: InstallmentImportRecognizer.Assignment]
    /// 自动识别的分期组摘要（预览展示）
    let groups: [InstallmentImportRecognizer.GroupSummary]
    /// 弱信号疑似组（用户确认后按日期序归组，不确认不生效）
    let suspected: [InstallmentImportRecognizer.SuspectedGroup]
    /// 带分期信号但未能归组的行数（降级为普通交易，分期信息保留在备注中）
    let ungroupedSignalCount: Int
}

/// 账单扫描附加信息（账单智能导入）
struct BillScanInfo {
    /// 账单来源
    let source: BillSourceKind
    /// 来源展示名（"微信账单" / "支付宝账单" / 银行名；AI 列映射识别出银行后会更新）
    var sourceLabel: String
    /// 表头行在文件中的行号（0-based）；导入阶段据此跳过封面说明行，与扫描保持一致
    var headerLineIndex: Int = 0
    /// 银行账单：从账单头提取的银行名（如"招商银行"），微信/支付宝为 nil
    var bankName: String? = nil
    /// 表头行之前跳过的说明行（前 N 行原文，供展示与信息提取）
    var preambleLines: [String] = []
    /// 「不计收支」行跳过条数（零钱通/理财通申赎等，非真实消费）
    var skippedNoFlowCount: Int = 0
    /// 非成功状态行跳过条数（退款中/交易关闭等）
    var skippedStatusCount: Int = 0
    /// 本账单出现过的支付方式（微信/支付宝的「支付方式」列去重，供账户映射）
    var paymentChannels: [String] = []
    /// 本账单出现过的交易对方/商品名（去重，供 AI 科目匹配）
    var counterpartyNames: [String] = []
}

/// 账单数据行的轻量投影（软检测用；不持有完整条目，内存可控）
struct BillRowProjection {
    /// 过滤后的数据行号（1-based，与导入侧行计数口径一致）
    let row: Int
    let amount: Decimal
    let type: TransactionType
    let date: Date
}

/// 解析警告
struct ParseWarning: Identifiable {
    let id = UUID()
    /// 行号（1-based，含表头偏移）
    let rowIndex: Int
    /// 出问题的字段名
    let field: String
    /// 警告描述
    let message: String
    /// 严重程度
    let severity: Severity
    /// 用户是否已确认
    var isConfirmed: Bool = false

    enum Severity {
        case blocking    // 必须确认才能导入该行
        case advisory    // 信息性警告，不阻断
    }

    /// 是否仍处于阻断状态
    var isBlocking: Bool { severity == .blocking && !isConfirmed }
}

/// 导入进度状态
enum ImportProgress: Equatable {
    case idle
    case parsing
    case previewing
    case importing(current: Int, total: Int)
    case completed(BatchImportResult)
    case failed(String)
    
    static func == (lhs: ImportProgress, rhs: ImportProgress) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.parsing, .parsing), (.previewing, .previewing):
            return true
        case let (.importing(lc, lt), .importing(rc, rt)):
            return lc == rc && lt == rt
        case let (.failed(lm), .failed(rm)):
            return lm == rm
        default:
            return false
        }
    }
}
