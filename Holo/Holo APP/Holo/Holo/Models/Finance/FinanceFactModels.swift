//
//  FinanceFactModels.swift
//  Holo
//
//  财务事实层的数据形状（2026-12-27 财务可信度专项）。
//  这是 HoloAI 向用户陈述「花了多少钱 / 买了什么 / 和上期比如何」时的唯一事实来源：
//  - 每一笔可展示的交易都由程序持有真实身份、日期、原价、累计退款与实付；
//  - 退款按「原单」归集（消费归属期 = 原单发生期），全额退款的原单不再算一笔消费；
//  - 退款笔本身永远不是收入；转账两条腿、对账调整、软删除、未来流水不进入快照。
//  金额全程 Decimal，禁止在这里转 Double。
//

import Foundation

// MARK: - 退款

/// 一笔有效退款（物理上是 income 型流水，语义上冲减原支出）
nonisolated struct FinanceFactRefund: Equatable, Sendable, Identifiable {
    let id: UUID
    let originalID: UUID
    let amount: Decimal
    let date: Date
}

// MARK: - 原支出

/// 一笔有效原支出（非退款、非转账腿、非对账调整、未软删、截至快照时刻已发生）
nonisolated struct FinanceFactExpense: Equatable, Sendable, Identifiable {
    let id: UUID
    let date: Date
    /// 原价
    let amount: Decimal
    let currency: String
    let categoryID: UUID?
    let categoryName: String
    let parentCategoryName: String?
    let note: String?
    let remark: String?
    let accountID: UUID?
    let accountName: String?
    let projectID: UUID?
    let projectName: String?
    let tags: [String]
    /// 归集到本原单的全部有效退款（按退款日升序）
    let refunds: [FinanceFactRefund]

    init(
        id: UUID,
        date: Date,
        amount: Decimal,
        currency: String = FinanceFactMoney.defaultCurrency,
        categoryID: UUID? = nil,
        categoryName: String,
        parentCategoryName: String? = nil,
        note: String? = nil,
        remark: String? = nil,
        accountID: UUID? = nil,
        accountName: String? = nil,
        projectID: UUID? = nil,
        projectName: String? = nil,
        tags: [String] = [],
        refunds: [FinanceFactRefund] = []
    ) {
        self.id = id
        self.date = date
        self.amount = FinanceFactMoney.rounded(amount)
        self.currency = currency
        self.categoryID = categoryID
        self.categoryName = categoryName
        self.parentCategoryName = parentCategoryName
        self.note = note
        self.remark = remark
        self.accountID = accountID
        self.accountName = accountName
        self.projectID = projectID
        self.projectName = projectName
        self.tags = tags
        self.refunds = refunds.sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
    }

    /// 累计有效退款
    var refundedAmount: Decimal {
        refunds.reduce(Decimal(0)) { $0 + $1.amount }
    }

    /// 实付 = 原价 − 累计退款（下限 0；超额部分单独作为异常暴露）
    var netAmount: Decimal {
        RefundNetting.net(gross: amount, refunded: refundedAmount)
    }

    var isFullyRefunded: Bool { refundedAmount > 0 && netAmount == 0 }

    /// 退款超过原价：关联异常，必须向用户提示核对，不能静默封顶
    var isOverRefunded: Bool { refundedAmount > amount }

    /// 仍算一笔消费（全额退掉的不算）
    var isConsumption: Bool { netAmount > 0 }

    var displayTitle: String {
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty { return note }
        if let remark = remark?.trimmingCharacters(in: .whitespacesAndNewlines), !remark.isEmpty { return remark }
        return categoryName
    }

    /// 分类身份：有 ID 用 ID，没有 ID（未入分类表的行）用显示名兜底。
    /// 分类切片与「同分类候选」都按它归组，绝不把不同分类的行混进一个桶。
    var categoryKey: FinanceFactCategoryKey {
        categoryID.map { .id($0) } ?? .name(displayCategory)
    }

    /// 「父分类/子分类」
    var displayCategory: String {
        if let parent = parentCategoryName, !parent.isEmpty, parent != categoryName {
            return "\(parent)/\(categoryName)"
        }
        return categoryName
    }
}

/// 分类归组键
nonisolated enum FinanceFactCategoryKey: Hashable, Sendable {
    case id(UUID)
    case name(String)

    var categoryID: UUID? {
        if case .id(let id) = self { return id }
        return nil
    }
}

// MARK: - 收入

nonisolated struct FinanceFactIncome: Equatable, Sendable, Identifiable {
    let id: UUID
    let date: Date
    let amount: Decimal
    let currency: String
    let categoryID: UUID?
    let categoryName: String
    let note: String?
    let remark: String?
    let accountID: UUID?
    let accountName: String?

    init(
        id: UUID,
        date: Date,
        amount: Decimal,
        currency: String = FinanceFactMoney.defaultCurrency,
        categoryID: UUID? = nil,
        categoryName: String,
        note: String? = nil,
        remark: String? = nil,
        accountID: UUID? = nil,
        accountName: String? = nil
    ) {
        self.id = id
        self.date = date
        self.amount = FinanceFactMoney.rounded(amount)
        self.currency = currency
        self.categoryID = categoryID
        self.categoryName = categoryName
        self.note = note
        self.remark = remark
        self.accountID = accountID
        self.accountName = accountName
    }

    var displayTitle: String {
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty { return note }
        if let remark = remark?.trimmingCharacters(in: .whitespacesAndNewlines), !remark.isEmpty { return remark }
        return categoryName
    }
}

// MARK: - 读取失败

nonisolated enum FinanceFactReadError: Error, Equatable, Sendable {
    /// 交易流水读取失败
    case transactionReadFailed
    /// 退款流水读取失败：不得默认「没有退款」，必须整体不给出合计
    case refundReadFailed
    /// 退款原单存在性核对失败
    case refundLinkageCheckFailed
}

// MARK: - 快照

/// 一次查询范围内的完整事实快照：同一稳定版本、一次读取。
/// 总额、明细、笔数、均值、排行、分类、同期比较全部从这一份快照派生。
nonisolated struct FinanceFactSnapshot: Equatable, Sendable {
    let expenses: [FinanceFactExpense]
    let incomes: [FinanceFactIncome]
    /// 原单在当前账本里已不存在的退款（原单被删 / 未同步）。
    /// 与「原单在窗口外」不同：那种退款归原消费期，不属于本窗口，也不算孤儿。
    let orphanRefunds: [FinanceFactRefund]
    /// 历史事实截至时刻（之后的流水与退款都不计入）
    let asOf: Date
    let generatedAt: Date

    init(
        expenses: [FinanceFactExpense],
        incomes: [FinanceFactIncome] = [],
        orphanRefunds: [FinanceFactRefund] = [],
        asOf: Date,
        generatedAt: Date = Date()
    ) {
        self.expenses = expenses
        self.incomes = incomes
        self.orphanRefunds = orphanRefunds
        self.asOf = asOf
        self.generatedAt = generatedAt
    }

    /// 稳定排序：发生时间倒序（最新在前），同一时刻按 ID 保证顺序确定
    func expensesNewestFirst() -> [FinanceFactExpense] {
        expenses.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    var currencyCodes: Set<String> {
        Set(expenses.map(\.currency) + incomes.map(\.currency))
    }
}
