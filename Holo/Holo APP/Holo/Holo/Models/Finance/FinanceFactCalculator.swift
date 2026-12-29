//
//  FinanceFactCalculator.swift
//  Holo
//
//  财务事实的确定性派生指标（2026-12-27 财务可信度专项）。
//  所有可计算的财务数字——总额、笔数、均值、日均、分类金额与占比、排行、同期对比、
//  增长率、最大单笔、分页——只在这里从同一份快照派生；大模型不参与任何计算。
//  纯函数、零 CoreData、金额全程 Decimal。
//

import Foundation

nonisolated enum FinanceFactCalculator {

    // MARK: - 结果形状

    /// 分类切片。分类互斥：每笔原单只归一个叶子分类，同层切片之和恒等于总额。
    struct CategorySlice: Equatable, Sendable, Identifiable {
        let id: UUID?
        let name: String
        let netAmount: Decimal
        let grossAmount: Decimal
        let refundedAmount: Decimal
        let consumptionCount: Int
        /// 占本层净支出的百分比；分母为 0 时为 nil（零分母不报比例）
        let ratioPercent: Decimal?
    }

    struct Metrics: Equatable, Sendable {
        let currency: String
        let grossExpense: Decimal
        let refundedTotal: Decimal
        let netExpense: Decimal
        /// 原单条数（含全额退掉的）
        let recordCount: Int
        /// 有效消费笔数：实付 > 0 的原单
        let consumptionCount: Int
        let fullyRefundedCount: Int
        let overRefundedCount: Int
        let refundCount: Int
        let incomeTotal: Decimal
        /// 收入 − 净支出
        let netBalance: Decimal
        /// 净支出 / 有效消费笔数；0 笔时为 nil
        let averageExpense: Decimal?
        let largestExpense: FinanceFactExpense?
        let categories: [CategorySlice]
    }

    enum TrendDirection: Equatable, Sendable {
        case up
        case down
        case flat
        /// 基期为 0、本期 > 0：只能说「新增」，不能说增长率
        case newSpend

        var label: String {
            switch self {
            case .up: return "up"
            case .down: return "down"
            case .flat: return "flat"
            case .newSpend: return "new_spend"
            }
        }
    }

    struct Comparison: Equatable, Sendable {
        let currentNet: Decimal
        let baselineNet: Decimal
        /// 本期 − 基期，可为负
        let delta: Decimal
        /// 基期 > 0 时才有；基期为 0 时为 nil
        let growthPercent: Decimal?
        let direction: TrendDirection
    }

    // MARK: - 汇总

    /// 按币种分别汇总，绝不跨币种相加。
    static func metricsByCurrency(
        expenses: [FinanceFactExpense],
        incomes: [FinanceFactIncome] = []
    ) -> [String: Metrics] {
        let currencies = Set(expenses.map(\.currency) + incomes.map(\.currency))
        var result: [String: Metrics] = [:]
        for currency in currencies {
            result[currency] = metrics(
                for: currency,
                expenses: expenses.filter { $0.currency == currency },
                incomes: incomes.filter { $0.currency == currency }
            )
        }
        return result
    }

    /// 单币种汇总。传入的其他币种行会被忽略（调用方需要全币种时用 metricsByCurrency）。
    static func metrics(
        for currency: String = FinanceFactMoney.defaultCurrency,
        expenses: [FinanceFactExpense],
        incomes: [FinanceFactIncome] = []
    ) -> Metrics {
        let rows = expenses.filter { $0.currency == currency }
        var gross: Decimal = 0
        var refunded: Decimal = 0
        var net: Decimal = 0
        var consumption = 0
        var fullyRefunded = 0
        var overRefunded = 0
        var refundCount = 0
        var largest: FinanceFactExpense?
        var byCategory: [FinanceFactCategoryKey: (name: String, net: Decimal, gross: Decimal, refunded: Decimal, count: Int)] = [:]

        for row in rows {
            let rowNet = row.netAmount
            gross += row.amount
            refunded += row.refundedAmount
            net += rowNet
            refundCount += row.refunds.count
            if row.isFullyRefunded { fullyRefunded += 1 }
            if row.isOverRefunded { overRefunded += 1 }
            if row.isConsumption {
                consumption += 1
                if largest == nil || rowNet > largest!.netAmount { largest = row }
            }
            let key = row.categoryKey
            var slice = byCategory[key] ?? (row.displayCategory, 0, 0, 0, 0)
            slice.net += rowNet
            slice.gross += row.amount
            slice.refunded += row.refundedAmount
            if row.isConsumption { slice.count += 1 }
            byCategory[key] = slice
        }

        let incomeTotal = incomes.filter { $0.currency == currency }.reduce(Decimal(0)) { $0 + $1.amount }
        let categories = byCategory
            .map { key, slice in
                CategorySlice(
                    id: key.categoryID,
                    name: slice.name,
                    netAmount: slice.net,
                    grossAmount: slice.gross,
                    refundedAmount: slice.refunded,
                    consumptionCount: slice.count,
                    ratioPercent: ratioPercent(part: slice.net, whole: net)
                )
            }
            .sorted {
                if $0.netAmount != $1.netAmount { return $0.netAmount > $1.netAmount }
                return $0.name < $1.name
            }

        return Metrics(
            currency: currency,
            grossExpense: FinanceFactMoney.rounded(gross),
            refundedTotal: FinanceFactMoney.rounded(refunded),
            netExpense: FinanceFactMoney.rounded(net),
            recordCount: rows.count,
            consumptionCount: consumption,
            fullyRefundedCount: fullyRefunded,
            overRefundedCount: overRefunded,
            refundCount: refundCount,
            incomeTotal: FinanceFactMoney.rounded(incomeTotal),
            netBalance: FinanceFactMoney.rounded(incomeTotal - net),
            averageExpense: average(of: net, count: consumption),
            largestExpense: largest,
            categories: categories
        )
    }

    /// 均值只在 0 笔时缺席，不做除零
    static func average(of total: Decimal, count: Int) -> Decimal? {
        guard count > 0 else { return nil }
        guard let divisor = Decimal(string: String(count)) else { return nil }
        return FinanceFactMoney.rounded(total / divisor)
    }

    /// 占比：分母为 0 返回 nil。保留两位小数，调用方展示时再决定位数。
    static func ratioPercent(part: Decimal, whole: Decimal) -> Decimal? {
        guard whole > 0 else { return nil }
        return FinanceFactMoney.rounded(part / whole * 100)
    }

    /// 日均：按 [start, min(end, asOf)] 覆盖的日历天数（含首尾）；不足一天按一天算。
    static func dailyAverage(
        net: Decimal,
        from start: Date,
        to end: Date,
        asOf: Date,
        calendar: Calendar
    ) -> Decimal? {
        let effectiveEnd = min(end, asOf)
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: effectiveEnd)
        guard endDay >= startDay,
              let days = calendar.dateComponents([.day], from: startDay, to: endDay).day else {
            return nil
        }
        return average(of: net, count: days + 1)
    }

    /// 日历天数（供文案与测试），口径与 dailyAverage 完全一致
    static func dayCount(from start: Date, to end: Date, asOf: Date, calendar: Calendar) -> Int? {
        let effectiveEnd = min(end, asOf)
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: effectiveEnd)
        guard endDay >= startDay,
              let days = calendar.dateComponents([.day], from: startDay, to: endDay).day else {
            return nil
        }
        return days + 1
    }

    // MARK: - 同期对比

    /// 增长方向与幅度由程序判定；基期为 0 只能说「新增」。
    static func compare(current: Decimal, baseline: Decimal) -> Comparison {
        let delta = FinanceFactMoney.rounded(current - baseline)
        let direction: TrendDirection
        if baseline == 0 {
            direction = current > 0 ? .newSpend : .flat
        } else if delta > 0 {
            direction = .up
        } else if delta < 0 {
            direction = .down
        } else {
            direction = .flat
        }
        let growth = baseline > 0
            ? FinanceFactMoney.rounded(delta / baseline * 100)
            : nil
        return Comparison(
            currentNet: FinanceFactMoney.rounded(current),
            baselineNet: FinanceFactMoney.rounded(baseline),
            delta: delta,
            growthPercent: growth,
            direction: direction
        )
    }

    // MARK: - 排序与分页

    enum SortOrder: Equatable, Sendable {
        case newestFirst
        case oldestFirst
        case largestNetFirst
        case smallestNetFirst

        var label: String {
            switch self {
            case .newestFirst: return "按时间从新到旧"
            case .oldestFirst: return "按时间从旧到新"
            case .largestNetFirst: return "按实付从高到低"
            case .smallestNetFirst: return "按实付从低到高"
            }
        }
    }

    /// 稳定排序：主键相同时按发生时间倒序、再按 ID，保证任何平台任何次序结果一致。
    static func sorted(_ rows: [FinanceFactExpense], by order: SortOrder) -> [FinanceFactExpense] {
        rows.sorted { lhs, rhs in
            switch order {
            case .newestFirst:
                return tieBroken(lhs, rhs) { $0.date > $1.date }
            case .oldestFirst:
                return tieBroken(lhs, rhs) { $0.date < $1.date }
            case .largestNetFirst:
                return tieBroken(lhs, rhs) { $0.netAmount > $1.netAmount } fallback: { $0.date > $1.date }
            case .smallestNetFirst:
                return tieBroken(lhs, rhs) { $0.netAmount < $1.netAmount } fallback: { $0.date > $1.date }
            }
        }
    }

    private static func tieBroken(
        _ lhs: FinanceFactExpense,
        _ rhs: FinanceFactExpense,
        primary: (FinanceFactExpense, FinanceFactExpense) -> Bool,
        fallback: ((FinanceFactExpense, FinanceFactExpense) -> Bool)? = nil
    ) -> Bool {
        if primary(lhs, rhs) { return true }
        if primary(rhs, lhs) { return false }
        if let fallback, fallback(lhs, rhs) { return true }
        if let fallback, fallback(rhs, lhs) { return false }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /// 先聚合再分页：分页只影响「看到哪些行」，不影响任何总额。
    static func page(
        _ rows: [FinanceFactExpense],
        sort: SortOrder = .newestFirst,
        offset: Int,
        limit: Int
    ) -> (rows: [FinanceFactExpense], total: Int, hasMore: Bool) {
        let sorted = sorted(rows, by: sort)
        let safeOffset = max(0, offset)
        let safeLimit = max(0, limit)
        guard safeOffset < sorted.count, safeLimit > 0 else {
            return ([], sorted.count, false)
        }
        let end = min(safeOffset + safeLimit, sorted.count)
        return (Array(sorted[safeOffset..<end]), sorted.count, end < sorted.count)
    }

    // MARK: - 对账不变量

    /// 逐条对账。返回空数组 = 全部成立；任一条不成立，相应结论不得输出。
    static func verify(expenses: [FinanceFactExpense], metrics: Metrics) -> [String] {
        var failures: [String] = []
        let rows = expenses.filter { $0.currency == metrics.currency }
        guard rows.allSatisfy({ FinanceFactMoney.isWellFormed($0.amount) }) else {
            failures.append("存在非数值金额")
            return failures
        }

        // 1. 逐笔：原价 − 退款 = 实付（下限 0）
        for row in rows where row.netAmount != RefundNetting.net(gross: row.amount, refunded: row.refundedAmount) {
            failures.append("单笔实付不符 \(row.id)")
        }
        // 2. 全量实付之和 = 总额
        if rows.reduce(Decimal(0), { $0 + $1.netAmount }) != metrics.netExpense {
            failures.append("实付之和 ≠ 净支出总额")
        }
        // 3. 原价之和 / 退款之和
        if rows.reduce(Decimal(0), { $0 + $1.amount }) != metrics.grossExpense {
            failures.append("原价之和 ≠ 原价总额")
        }
        if rows.reduce(Decimal(0), { $0 + $1.refundedAmount }) != metrics.refundedTotal {
            failures.append("退款之和 ≠ 退款总额")
        }
        // 4. 有效笔数 = 实付 > 0 的原单数
        if rows.filter(\.isConsumption).count != metrics.consumptionCount {
            failures.append("有效笔数不符")
        }
        // 5. 同层互斥分类之和 = 总额（净额、原价、退款、笔数四个维度）
        if metrics.categories.reduce(Decimal(0), { $0 + $1.netAmount }) != metrics.netExpense {
            failures.append("分类实付之和 ≠ 总额")
        }
        if metrics.categories.reduce(Decimal(0), { $0 + $1.grossAmount }) != metrics.grossExpense {
            failures.append("分类原价之和 ≠ 原价总额")
        }
        if metrics.categories.reduce(Decimal(0), { $0 + $1.refundedAmount }) != metrics.refundedTotal {
            failures.append("分类退款之和 ≠ 退款总额")
        }
        if metrics.categories.reduce(0, { $0 + $1.consumptionCount }) != metrics.consumptionCount {
            failures.append("分类笔数之和 ≠ 有效笔数")
        }
        // 6. ID 唯一（不同 ID 同额保留，同 ID 多副本只取一条）
        if Set(rows.map(\.id)).count != rows.count {
            failures.append("存在重复交易 ID")
        }
        // 7. 最大单笔
        if let largest = metrics.largestExpense {
            if rows.map(\.netAmount).max() != largest.netAmount {
                failures.append("最大单笔不符")
            }
        }
        return failures
    }

    // MARK: - 对象归属（证据分级）

    enum ObjectEvidence: Equatable, Sendable {
        /// 明确绑定的对象标签
        case confirmedTag
        /// 该行同时标注了多个对象：计入每个对象，但标注为共同消费
        case confirmedSharedTag
        /// 真实备注明确提及对象名（与标签按原单 ID 去重，单独列出）
        case noteMentioned
        /// 仅同分类、无对象证据：候选，不进入对象小计
        case sameCategoryOnly
    }

    struct ObjectAttribution: Equatable, Sendable {
        struct Row: Equatable, Sendable, Identifiable {
            let id: UUID
            let expense: FinanceFactExpense
            let evidence: ObjectEvidence
        }
        /// 确定归属（标签绑定，含共同消费）
        let confirmed: [Row]
        /// 备注明确提及
        let noteMentioned: [Row]
        /// 仅同分类的候选
        let candidates: [Row]
        /// 确定归属的实付合计
        var confirmedNetTotal: Decimal {
            confirmed.filter { $0.evidence != .confirmedSharedTag }.reduce(Decimal(0)) { $0 + $1.expense.netAmount }
        }
    }

    /// 对象归属只认两类证据：对象标签、备注/remarks 明确出现对象名。
    /// 分类相同、名字相似、商户相同、模型记忆都不构成归属。同一原单在三档中只出现一次。
    static func attribute(
        expenses: [FinanceFactExpense],
        objectName: String,
        objectTagNames: Set<String>
    ) -> ObjectAttribution {
        let trimmedName = objectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            return ObjectAttribution(confirmed: [], noteMentioned: [], candidates: [])
        }
        var confirmed: [ObjectAttribution.Row] = []
        var mentioned: [ObjectAttribution.Row] = []
        var candidates: [ObjectAttribution.Row] = []
        var claimed = Set<UUID>()

        for row in expenses {
            let objectTags = row.tags.filter { objectTagNames.contains($0) }
            if objectTags.contains(trimmedName) {
                confirmed.append(.init(id: row.id, expense: row, evidence: objectTags.count > 1 ? .confirmedSharedTag : .confirmedTag))
                claimed.insert(row.id)
            }
        }
        for row in expenses where !claimed.contains(row.id) {
            let haystacks = [row.note, row.remark].compactMap { $0?.lowercased() }
            if haystacks.contains(where: { $0.contains(trimmedName.lowercased()) }) {
                mentioned.append(.init(id: row.id, expense: row, evidence: .noteMentioned))
                claimed.insert(row.id)
            }
        }
        // 候选只列仍有实付的消费：全额退掉的本就不算支出，没有归属问题
        let confirmedCategoryKeys = Set(confirmed.map(\.expense.categoryKey))
        for row in expenses where !claimed.contains(row.id) && row.netAmount > 0 && confirmedCategoryKeys.contains(row.categoryKey) {
            candidates.append(.init(id: row.id, expense: row, evidence: .sameCategoryOnly))
        }
        return ObjectAttribution(confirmed: confirmed, noteMentioned: mentioned, candidates: candidates)
    }
}
