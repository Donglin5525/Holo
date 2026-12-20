//
//  Transaction.swift
//  Holo
//
//  交易记录实体类
//

import Foundation
import CoreData

/// 交易记录实体
@objc(Transaction)
public class Transaction: NSManagedObject {
    
    // MARK: - Properties
    
    @NSManaged public var id: UUID
    /// 金额（使用 NSDecimalNumber 以兼容 Core Data 的 decimal 属性）
    @NSManaged public var amount: NSDecimalNumber
    @NSManaged public var type: String
    @NSManaged public var date: Date
    @NSManaged public var note: String?
    @NSManaged public var remark: String?
    @NSManaged public var tags: [String]?
    @NSManaged public var createdAt: Date
    @NSManaged public var updatedAt: Date
    @NSManaged public var category: Category?
    @NSManaged public var account: Account?
    /// 票根（照片附件）一对多，cascade；UI 上限 3 张，模型不封死
    @NSManaged public var attachments: NSSet?

    // 分期记账字段
    @NSManaged public var installmentGroupId: UUID?
    @NSManaged public var installmentIndex: Int16
    @NSManaged public var installmentTotal: Int16

    /// 退款关联：退款笔指向被退的原支出交易。nil=普通交易。
    /// 弱引用（裸 UUID，同 financeProjectId 模式）：原交易被删时悬空，退款笔照常冲减自身分类支出。
    @NSManaged public var refundOfTransactionId: UUID?

    // AI 来源标记
    @NSManaged public var isAICreated: Bool
    @NSManaged public var aiCandidate: String?
    /// AI 确认流程的来源消息 ID：确认中途被杀后启动对账用（实体已建但消息仍停在 confirming）
    @NSManaged public var aiSourceMessageId: String?
    /// AI 确认流程的来源 execution item ID（与 aiSourceMessageId 配对定位）
    @NSManaged public var aiSourceItemId: String?

    /// 由长期成本项目自动生成时，记录来源项目 ID
    @NSManaged public var spendingProjectId: UUID?
    /// 只有已实际发生的周期流水标为 confirmed；一次性购买不生成流水。
    @NSManaged public var projectPostingState: String?

    /// 财务项目挂靠（聚合视角，如东京旅行）：用户手工归组的轻量引用，
    /// 与 spendingProjectId 语义无关；nil=未挂靠。
    @NSManaged public var financeProjectId: UUID?

    // 导入追踪：标记由哪次导入产生，用于按批次撤回
    @NSManaged public var importBatchId: UUID?
    /// 导入去重指纹（日期+金额+类型+分类+账户），用于检测重复导入
    @NSManaged public var importFingerprint: String?
    /// 导入时的 updatedAt 快照，撤回时判断用户是否编辑过
    @NSManaged public var importOriginalUpdatedAt: Date?
    /// 账单导入来源（wechat / alipay / bank:银行名 / csv），供列表筛选与对账
    @NSManaged public var importSource: String?
    /// 账单原始交易单号（微信/支付宝全局唯一），同源防重与追溯
    @NSManaged public var importSourceRef: String?
    /// 对账调整标记：余额对账补差生成的流水。参与余额计算，不计入收支统计。
    @NSManaged public var isReconciliationAdjustment: Bool
    /// 账单原始余额列（银行流水「交易后余额」），供导入后余额核对与连续性校验
    @NSManaged public var importBalance: NSDecimalNumber?
    /// 账户间转账分组 ID：转出腿（expense）与转入腿（income）共享同一 UUID。nil = 非转账。
    @NSManaged public var transferGroupId: UUID?
    /// 转账手续费归属组 ID：指向所属转账的 transferGroupId。nil = 非转账手续费。
    @NSManaged public var transferFeeOfGroupId: UUID?

    // MARK: - Computed Properties

    /// 每笔账最多贴几张票根（产品拍板 3 张；模型一对多不封死，仅 UI 与仓库层护栏）
    static let maxReceiptCount = 3

    /// 按 sortOrder 排序的票根列表（旧→新）
    public var receiptAttachments: [TransactionAttachment] {
        let set = attachments as? Set<TransactionAttachment> ?? []
        return set.sorted { $0.sortOrder < $1.sortOrder }
    }

    /// 是否为分期交易
    var isInstallment: Bool { installmentGroupId != nil }

    /// 是否为退款笔（关联原支出的冲减流水）
    var isRefund: Bool { refundOfTransactionId != nil }

    /// 是否为账户间转账本体（转出腿或转入腿；参与余额计算，不计入收支统计）
    var isTransfer: Bool { transferGroupId != nil }

    /// 是否为转账转出腿（账本列表合并展示时以此腿代表整笔转账）
    var isTransferOut: Bool { isTransfer && transactionType == .expense }

    /// 是否为转账转入腿
    var isTransferIn: Bool { isTransfer && transactionType == .income }

    /// 是否为转账关联手续费支出
    var isTransferFee: Bool { transferFeeOfGroupId != nil }

    /// 统计口径类型（收支统计/分类聚合/预算）：退款笔按支出侧参与（冲减原分类），不算收入。
    /// 余额计算不用这个——退款笔物理上是 income，余额层照常加回。
    var statisticsType: TransactionType {
        isRefund ? .expense : transactionType
    }

    /// 统计口径金额：退款笔取负值，在支出侧聚合时自然冲减。
    var statisticsAmount: Decimal {
        isRefund ? -amountAsDecimal : amountAsDecimal
    }

    /// 分期显示文字，如 "3/12期"；跨年分期会带上年份，如 "2027·11/12期"
    var installmentLabel: String? {
        guard isInstallment else { return nil }
        let calendar = Calendar.current
        let transactionYear = calendar.component(.year, from: date)
        let currentYear = calendar.component(.year, from: Date())
        let base = "\(installmentIndex)/\(installmentTotal)期"
        // 今年的期数保持简洁；明年及以后标注年份，避免长期分期看不出归属
        if transactionYear > currentYear {
            return "\(transactionYear)·\(base)"
        } else {
            return base
        }
    }
    
    /// 交易类型枚举
    var transactionType: TransactionType {
        TransactionType(rawValue: type) ?? .expense
    }
    
    /// 格式化金额（带符号）
    public var formattedAmountWithSign: String {
        let formatter = NumberFormatter.currency
        switch transactionType {
        case .income:
            return "+\(formatter.string(from: amount) ?? "")"
        case .expense:
            return "-\(formatter.string(from: amount) ?? "")"
        }
    }
    
    /// 格式化金额（不带符号）
    public var formattedAmount: String {
        NumberFormatter.currency.string(from: amount) ?? ""
    }
    
    /// 金额的 Decimal 形式（便于计算）
    public var amountAsDecimal: Decimal {
        amount as Decimal
    }
    
    // MARK: - Methods
    
    /// 删除交易
    public func delete() {
        managedObjectContext?.delete(self)
    }
}

// MARK: - Identifiable
/// 用于 SwiftUI sheet(item:) 等
extension Transaction: Identifiable {}

/// 退款语义识别：AI 聊天与手动「记一笔」引导共用一套关键词，防两处漂移
enum RefundSemantics {
    /// 不含「返还」（运营商充值返还等营销语义会误触发）
    static let keywords = ["退款", "退货", "退费", "退了款", "退回"]

    /// 文本是否带退款语义
    static func matches(_ text: String) -> Bool {
        !text.isEmpty && keywords.contains { text.localizedCaseInsensitiveContains($0) }
    }

    /// 剔除退款词后的剩余文本（「优衣库退货」→「优衣库」），作原支出候选的匹配关键词
    static func strippingKeywords(from text: String) -> String {
        keywords.reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "了的")))
    }
}

/// 深度分析的退款净额口径（2026-12-02）：支出 1000、退款 300 → 实际支出 700。
/// 退款折回原支出那一天（不随到账月漂移），退款笔本身不再单独出现；
/// 全额退掉的支出不算一次消费行为。统计页/预算仍按「退款到账当月冲减」的 statisticsAmount 口径，互不影响。
nonisolated enum RefundNetting {
    /// 实际支出 = 原额 − 累计已退（下限 0）
    static func net(gross: Decimal, refunded: Decimal) -> Decimal {
        max(gross - refunded, 0)
    }

    /// 是否仍算一笔消费（全额退掉的不算）
    static func isStillConsumption(gross: Decimal, refunded: Decimal) -> Bool {
        refunded < gross
    }

    /// 「支出 1000 元，退款 300 元，实际支出 700 元」；没有退款时只返回「支出 1000 元」
    static func narration(gross: Decimal, refunded: Decimal) -> String {
        guard refunded > 0 else { return "支出 \(plain(gross)) 元" }
        return "支出 \(plain(gross)) 元，退款 \(plain(refunded)) 元，实际支出 \(plain(net(gross: gross, refunded: refunded))) 元"
    }

    /// 整数不带小数，其余两位小数
    static func plain(_ value: Decimal) -> String {
        let number = NSDecimalNumber(decimal: value)
        let rounded = number.rounding(accordingToBehavior: nil)
        if rounded == number { return String(format: "%.0f", number.doubleValue) }
        return String(format: "%.2f", number.doubleValue)
    }
}

extension Transaction {
    /// 该笔支出的实际金额（扣除累计已退），refunded 来自 FinanceRepository.refundedTotalsByOriginal()
    func netExpenseAmount(refunded: Decimal) -> Decimal {
        RefundNetting.net(gross: amountAsDecimal, refunded: refunded)
    }

    /// 判断交易是否命中某分类的统计/明细归属（排除对账调整；退款笔按 statisticsType = .expense 归入原消费分类）
    func matchesStatisticsCategory(_ target: Category) -> Bool {
        guard !isReconciliationAdjustment else { return false }
        guard statisticsType == target.transactionType else { return false }
        guard let txCategory = category else { return false }
        if target.isTopLevel {
            return txCategory.id == target.id || txCategory.parentId == target.id
        }
        return txCategory.id == target.id
    }
}

extension Sequence where Element == Transaction {
    /// 统计口径收支汇总（排除对账调整；退款笔以负支出冲减支出侧，不计入收入）
    func statisticsTotals() -> (expense: Decimal, income: Decimal) {
        var expense: Decimal = 0
        var income: Decimal = 0
        for tx in self where !tx.isReconciliationAdjustment {
            if tx.statisticsType == .expense {
                expense += tx.statisticsAmount
            } else {
                income += tx.statisticsAmount
            }
        }
        return (expense, income)
    }

    /// 单一分类下（同属支出类或收入类）的统计口径净总额（排除对账调整；退款笔负冲）
    func categoryStatisticsTotal() -> Decimal {
        reduce(Decimal(0)) { sum, tx in
            guard !tx.isReconciliationAdjustment else { return sum }
            return sum + tx.statisticsAmount
        }
    }
}
