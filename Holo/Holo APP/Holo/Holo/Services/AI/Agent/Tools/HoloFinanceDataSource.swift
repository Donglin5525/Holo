//
//  HoloFinanceDataSource.swift
//  Holo
//
//  HoloAI Agent V3.1 — Task #34 生产财务数据源
//  包裹真实 FinanceRepository，聚合本期/基线消费（晚间餐饮频次 / 分类次数 / 金额），
//  转为 FinanceTool 中性结构。依赖 Core Data，仅随 app 编译，不进入 standalone 测试。
//

import Foundation

struct HoloDefaultFinanceDataSource: HoloFinanceDataSource {

    func balanceDiagnosis() async -> HoloFinanceBalanceDiagnosis? {
        let repository = FinanceRepository.shared
        guard let transactions = try? await repository.getAllTransactions() else { return nil }
        let projected = await MainActor.run { () -> (count: Int, openingBalance: Double, entries: [HoloFinanceBalanceEntry]) in
            let accounts = repository.getAccounts(includeArchived: false)
            let entries = transactions.map { transaction in
                HoloFinanceBalanceEntry(
                    amount: transaction.amount.doubleValue,
                    isIncome: transaction.transactionType == .income,
                    expenseSource: transaction.spendingProjectId == nil ? .manual : .recurring,
                    categoryName: transaction.category?.name ?? "未分类",
                    excerpt: Self.sampleExcerpt(for: transaction)
                )
            }
            return (
                accounts.count,
                accounts.reduce(0) { $0 + $1.initialBalance.doubleValue },
                entries
            )
        }
        return HoloFinanceBalanceCalculator.calculate(
            activeAccountCount: projected.count,
            openingBalance: projected.openingBalance,
            entries: projected.entries
        )
    }

    func queryRows(timeRange: HoloAgentTimeRange?, parameters: [String: String]) async -> [HoloQueryRow] {
        let calendar = Calendar.current
        let resolved = HoloAgentHistoricalTimePolicy.resolve(timeRange, calendar: calendar)
        guard !resolved.isEntirelyFuture else { return [] }
        let effectiveRange = resolved.effectiveRange
        let end = effectiveRange?.end ?? (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date())
        let start = effectiveRange?.start ?? (calendar.date(byAdding: .day, value: -30, to: end) ?? end)
        // 统计口径读源：排除对账调整流水（T01 财务语义统一，2026-10-17）。
        // 该行源同时供云端快照 finance.transactions、本地财务工具与发现工具做
        // 消费统计对比——调整不是行为变化，混入会把修正余额当消费突变。
        // 对账调整的合法去处是余额视图（balanceDiagnosis 走 getAllTransactions）与明细列表。
        // 退款净额口径：退款折回原支出（amount=实际支出），退款笔不单独上云，全额退掉的支出不上云。
        // 这样老版本后端直接求和也不会把「花 1000 退 300」算成支出 1000 + 收入 300。
        // 退款读不到就不上云任何财务行：按原价上云会把已退的钱算成支出。
        guard let transactions = try? await FinanceRepository.shared.getStatisticsTransactions(from: start, to: end),
              let refundedTotals = try? await FinanceRepository.shared.refundedTotalsByOriginal() else { return [] }
        // viewContext 托管对象属性统一在 MainActor 内投影成 Sendable 值类型，避免跨线程读 NSManagedObject
        return await MainActor.run {
            let projectNames = FinanceProjectRepository.shared.allProjects().reduce(into: [UUID: String]()) { map, project in
                map[project.id] = project.name
            }
            let excludedTxIDs = ReceiptAIUserPreferenceStore.shared.excludedTransactionIDs()
            let expenseIds = transactions
                .filter { !$0.isRefund && $0.transactionType == .expense && !excludedTxIDs.contains($0.id) }
                .map(\.id)
            let itemsByTx = TransactionLineItemRepository.fetchItemsByTransaction(for: expenseIds, in: FinanceRepository.shared.context)
            return transactions.compactMap { tx in
                if tx.isRefund { return nil }
                let refunded = tx.transactionType == .expense ? (refundedTotals[tx.id] ?? 0) : 0
                if tx.transactionType == .expense,
                   !RefundNetting.isStillConsumption(gross: tx.amountAsDecimal, refunded: refunded) { return nil }
                let rawText = [tx.note, tx.remark, tx.tags?.joined(separator: " ")].compactMap { $0 }.joined(separator: " ")
                let text = ReceiptPrivacySanitizer.sanitizeText(rawText) ?? ""
                var fields: [String: HoloQueryValue] = [
                    "date": .date(tx.date),
                    "amount": .number(NSDecimalNumber(decimal: tx.netExpenseAmount(refunded: refunded)).doubleValue),
                    "type": .text(tx.transactionType == .expense ? "expense" : "income"),
                    "category": .text(tx.category?.name ?? "未分类"),
                    "account": .text(tx.account?.name ?? "未指定账户"),
                    "text": .text(text)
                ]
                if let projectId = tx.financeProjectId, let projectName = projectNames[projectId] {
                    fields["project"] = .text(projectName)
                }
                if refunded > 0 {
                    fields["grossAmount"] = .number(tx.amount.doubleValue)
                    fields["refunded"] = .number(NSDecimalNumber(decimal: refunded).doubleValue)
                    fields["refundNote"] = .text(RefundNetting.narration(gross: tx.amountAsDecimal, refunded: refunded))
                }
                if !excludedTxIDs.contains(tx.id), let lineItems = itemsByTx[tx.id], !lineItems.isEmpty {
                    fields["hasLineItems"] = .boolean(true)
                    fields["lineItemCount"] = .number(Double(lineItems.count))
                }
                // 周期固定支出的自动落账（2026-11-21）：带 true 标记上传，云端据此把
                // 「00:00 补记」与「固定支出自动记账」分开说明，不混为一谈
                if tx.spendingProjectId != nil, tx.remark == FinanceTransactionOccurrencePolicy.recurringRemark {
                    fields["fixed"] = .boolean(true)
                }
                return HoloQueryRow(
                    id: tx.id.uuidString,
                    occurredAt: tx.date,
                    fields: fields,
                    excerpt: Self.sampleExcerpt(for: tx, refunded: refunded)
                )
            }
        }
    }

    /// 购物小账脱敏明细行源（与对话工具共用 ReceiptLineItemAnalyticsEngine / ReceiptPrivacySanitizer 同口径）：
    /// - 排除软删、对账调整、未来行与全额退款交易；
    /// - 部分退款未分配到单品时不强行均摊 paidAmount，仅标记 hasUnallocatedRefund；
    /// - paidAmount 为行实付总价（严禁再乘 quantity）；不上传小票图片/会员号/支付凭据/二维码。
    func queryLineItemRows(timeRange: HoloAgentTimeRange?, parameters: [String: String]) async -> [HoloQueryRow] {
        let calendar = Calendar.current
        let resolved = HoloAgentHistoricalTimePolicy.resolve(timeRange, calendar: calendar)
        guard !resolved.isEntirelyFuture else { return [] }
        let effectiveRange = resolved.effectiveRange
        let end = effectiveRange?.end ?? (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date())
        let start = effectiveRange?.start ?? (calendar.date(byAdding: .day, value: -30, to: end) ?? end)
        guard let transactions = try? await FinanceRepository.shared.getStatisticsTransactions(from: start, to: end),
              let refundedTotals = try? await FinanceRepository.shared.refundedTotalsByOriginal() else { return [] }

        return await MainActor.run {
            let repo = FinanceRepository.shared
            let projectNames = FinanceProjectRepository.shared.allProjects().reduce(into: [UUID: String]()) { map, project in
                map[project.id] = project.name
            }
            var categoryNamesByID: [UUID: String] = [:]
            for cat in repo.getAllCategoriesSync() where cat.deletedAt == nil {
                categoryNamesByID[cat.id] = cat.name
            }
            let excludedTxIDs = ReceiptAIUserPreferenceStore.shared.excludedTransactionIDs()
            let aliases = ReceiptAIUserPreferenceStore.shared.allAliases()
            let eligible = transactions.filter { tx in
                guard !tx.isRefund, !tx.isTransfer, tx.transactionType == .expense else { return false }
                guard !excludedTxIDs.contains(tx.id) else { return false }
                let refunded = refundedTotals[tx.id] ?? 0
                return RefundNetting.isStillConsumption(gross: tx.amountAsDecimal, refunded: refunded)
            }
            let ids = eligible.map(\.id)
            let itemsByTx = TransactionLineItemRepository.fetchItemsByTransaction(for: ids, in: repo.context)
            let metasByTx = TransactionLineItemRepository.fetchMetasByTransaction(for: ids, in: repo.context)

            var rows: [HoloQueryRow] = []
            for tx in eligible {
                guard let snaps = itemsByTx[tx.id], !snaps.isEmpty else { continue }
                let refunded = refundedTotals[tx.id] ?? 0
                let hasUnallocatedRefund = refunded > 0
                let merchant = ReceiptPrivacySanitizer.sanitizeText(metasByTx[tx.id]?.merchant ?? tx.note)
                let accountName = tx.account?.name ?? "未指定账户"
                let projectName = tx.financeProjectId.flatMap { projectNames[$0] }

                for snap in snaps {
                    let item = ReceiptLedgerItem.make(
                        from: snap,
                        fallbackMerchant: merchant,
                        categoryNamesByID: categoryNamesByID
                    )
                    let identity = ReceiptItemIdentityMatcher.identity(for: item, aliases: aliases)
                    let paidDouble = ReceiptLineItemAnalyticsEngine.decimalToDouble(item.paidAmount)
                    let listDouble = ReceiptLineItemAnalyticsEngine.decimalToDouble(item.listAmount)
                    let searchParts = [item.normalizedName, identity.displayTitle, item.brand, merchant, item.specText, item.categoryName]
                        .compactMap { $0 }
                        .joined(separator: " ")
                    var fields: [String: HoloQueryValue] = [
                        "date": .date(tx.date),
                        "transactionId": .text(tx.id.uuidString),
                        "account": .text(accountName),
                        "category": .text(item.categoryName ?? tx.category?.name ?? "未分类"),
                        "itemName": .text(item.normalizedName),
                        "variantKey": .text(identity.variantKey),
                        "displayTitle": .text(identity.displayTitle),
                        "quantity": .number(item.quantity),
                        "paidAmount": .number(ReceiptLineItemAnalyticsEngine.round2(paidDouble)),
                        "listAmount": .number(ReceiptLineItemAnalyticsEngine.round2(listDouble)),
                        "currency": .text(item.currencyCode),
                        "isAncillaryFee": .boolean(item.isAncillaryFee),
                        "isFreeGift": .boolean(item.isFreeGift),
                        "hasUnallocatedRefund": .boolean(hasUnallocatedRefund),
                        "needsReview": .boolean(item.needsReview),
                        "text": .text(ReceiptPrivacySanitizer.sanitizeText(searchParts) ?? item.normalizedName)
                    ]
                    if let merchant { fields["merchant"] = .text(merchant) }
                    if let projectName { fields["project"] = .text(projectName) }
                    if let brand = item.brand { fields["brand"] = .text(brand) }
                    if let brandKey = identity.brandKey, !brandKey.isEmpty { fields["brandKey"] = .text(brandKey) }
                    if !identity.variantQualifiers.isEmpty {
                        fields["variantQualifiers"] = .text(identity.variantQualifiers.joined(separator: "|"))
                    }
                    if let spec = item.specText { fields["specText"] = .text(spec) }
                    if let perPack = item.perPackPaidAmount { fields["perPackPrice"] = .number(perPack) }
                    if let stdAmt = item.standardAmount, let stdUnit = item.standardUnit {
                        fields["standardAmount"] = .number(stdAmt)
                        fields["standardUnit"] = .text(stdUnit)
                    }
                    if let perStd = item.unitPricePerStandard { fields["unitPricePerStandard"] = .number(perStd) }
                    if let jin = item.unitPricePerJin { fields["unitPricePerJin"] = .number(jin) }
                    if let label = item.unitPriceLabel { fields["unitPriceLabel"] = .text(label) }

                    let specSnippet = item.specText.map { " \($0)" } ?? ""
                    let unitSnippet = item.unitPriceLabel.map { "（\($0)）" } ?? ""
                    let excerpt = "\(merchant ?? "购物") \(item.normalizedName)\(specSnippet) ×\(ReceiptLineItemAnalyticsEngine.formatClean(item.quantity)) 实付¥\(String(format: "%.2f", paidDouble))\(unitSnippet)"
                    rows.append(HoloQueryRow(
                        id: item.id.uuidString,
                        occurredAt: tx.date,
                        fields: fields,
                        excerpt: excerpt
                    ))
                }
            }
            return rows
        }
    }

    func snapshot(
        timeRange: HoloAgentTimeRange?,
        baseline: HoloAgentTimeRange?,
        parameters: [String: String]
    ) async -> HoloFinanceToolRecord? {
        let repo = FinanceRepository.shared
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let defaultCurrentEnd = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? Date()
        let resolvedCurrent = HoloAgentHistoricalTimePolicy.resolve(timeRange, calendar: calendar)
        guard !resolvedCurrent.isEntirelyFuture else { return nil }
        let effectiveCurrent = Self.financeCycleAligned(resolvedCurrent.effectiveRange, calendar: calendar)
        let currentEnd = effectiveCurrent?.end ?? defaultCurrentEnd
        let currentStart = effectiveCurrent?.start
            ?? (calendar.date(byAdding: .day, value: -13, to: todayStart) ?? todayStart)
        let resolvedBaseline = HoloAgentHistoricalTimePolicy.resolve(baseline, calendar: calendar)
        guard !resolvedBaseline.isEntirelyFuture else { return nil }
        let effectiveBaseline = Self.financeCycleAligned(resolvedBaseline.effectiveRange, calendar: calendar)
        let baselineEnd = effectiveBaseline?.end ?? currentStart
        let baselineStart = effectiveBaseline?.start
            ?? (calendar.date(byAdding: .day, value: -14, to: baselineEnd) ?? baselineEnd)
        let currentTransactions: [Transaction]
        let baselineTransactions: [Transaction]
        let refundedTotals: [UUID: Decimal]
        do {
            // 统计口径：排除对账调整流水，避免虚增收支/分类占比（余额与净资产走 getTotalNetWorth 不受影响）
            currentTransactions = try await repo.getStatisticsTransactions(from: currentStart, to: currentEnd)
            baselineTransactions = try await repo.getStatisticsTransactions(from: baselineStart, to: baselineEnd)
            // 退款与流水同段读取：读不到退款就不出这份记录，不按原价算实际支出
            refundedTotals = try await repo.refundedTotalsByOriginal()
        } catch {
            return nil
        }
        let currentRange = HoloAgentTimeRange(label: effectiveCurrent?.label ?? "本期", start: currentStart, end: currentEnd)
        let baselineRange = HoloAgentTimeRange(label: effectiveBaseline?.label ?? "对比期", start: baselineStart, end: baselineEnd)
        let financeMetadata = await MainActor.run { () -> (HoloFinanceBudgetSnapshot?, HoloFinanceAccountSnapshot) in
            let budgetRepository = BudgetRepository.shared
            let financeRepository = FinanceRepository.shared
            let globalBudget = budgetRepository.computeGlobalTotalBudgetStatus(period: .month)
            let warningCategories = budgetRepository
                .getWarningCategoryBudgets(period: .month)
                .map(\.categoryName)
            // 全量分类预算明细：不限定 progress >= 0.8，收集每类"预算 vs 实际"对比，
            // 为"哪类超预算 / 为什么超支"归因提供预算口径原料。
            // 已花金额取预算周期口径（computeBudgetStatus 内按预算当前周期统计），与预算对齐。
            let accounts = financeRepository.getAccounts(includeArchived: false)
            var categoryBudgets: [HoloFinanceCategoryBudget] = []
            for account in accounts {
                let categoryBudgetList = budgetRepository.getCategoryBudgets(forAccount: account.id)
                for budget in categoryBudgetList {
                    guard let status = budgetRepository.computeBudgetStatus(budget: budget) else { continue }
                    let category = budgetRepository.findCategory(by: budget.categoryId)
                    categoryBudgets.append(HoloFinanceCategoryBudget(
                        categoryName: category?.name ?? "未知分类",
                        budgetAmount: Self.double(status.budgetAmount),
                        spentAmount: Self.double(status.spentAmount),
                        remainingAmount: Self.double(status.remainingAmount),
                        progress: status.progress,
                        isOverBudget: status.isOverBudget
                    ))
                }
            }
            let netWorth = financeRepository.getTotalNetWorth()
            let defaultAccount = financeRepository.getDefaultAccountSync()
            let budgetSnapshot = globalBudget.map {
                HoloFinanceBudgetSnapshot(
                    totalAmount: Self.double($0.totalBudgetAmount),
                    spentAmount: Self.double($0.totalSpentAmount),
                    remainingAmount: Self.double($0.totalRemainingAmount),
                    progress: $0.progress,
                    remainingDays: $0.remainingDays,
                    originalAmount: Self.double($0.totalOriginalAmount),
                    carryoverDeduction: Self.double($0.totalCarryoverDeduction),
                    warningCategoryNames: warningCategories,
                    categoryBudgets: categoryBudgets
                )
            }
            return (
                budgetSnapshot,
                HoloFinanceAccountSnapshot(
                    activeAccountCount: accounts.count,
                    assets: Self.double(netWorth.assets),
                    liabilities: Self.double(netWorth.liabilities),
                    netWorth: Self.double(netWorth.netWorth),
                    defaultAccountName: defaultAccount?.name,
                    creditCards: accounts.compactMap { account in
                        guard account.hasBillingCycle, let billingDay = account.billingDayInt else { return nil }
                        return HoloFinanceCreditCard(
                            name: account.name,
                            billingDay: billingDay,
                            dueDay: account.dueDayInt,
                            creditLimit: account.creditLimitDecimal.map { Self.double($0) }
                        )
                    }
                )
            )
        }
        let keyword = Self.keyword(from: parameters)
        return await MainActor.run {
            let currentKeyword = Self.keywordSummary(currentTransactions, keyword: keyword, refundedTotals: refundedTotals)
            let baselineKeyword = Self.keywordSummary(baselineTransactions, keyword: keyword, refundedTotals: refundedTotals)
            return HoloFinanceToolRecord(
                nighttimeMealCurrent: Self.nighttimeMealCount(currentTransactions),
                nighttimeMealBaseline: Self.nighttimeMealCount(baselineTransactions),
                categoryCounts: Self.categoryCounts(currentTransactions),
                categoryAmounts: Self.categoryAmounts(currentTransactions),
                totalCurrentAmount: Self.totalExpense(currentTransactions),
                totalBaselineAmount: Self.totalExpense(baselineTransactions),
                transactionCount: Self.expenseCount(currentTransactions),
                currentRange: currentRange,
                baselineRange: baselineRange,
                keyword: keyword.isEmpty ? nil : keyword,
                keywordCurrentCount: currentKeyword.count,
                keywordBaselineCount: baselineKeyword.count,
                keywordCurrentAmount: currentKeyword.amount,
                keywordBaselineAmount: baselineKeyword.amount,
                keywordSampleExcerpts: currentKeyword.samples,
                topExpenseExcerpts: Self.topExpenseSamples(currentTransactions, refundedTotals: refundedTotals),
                budget: financeMetadata.0,
                account: financeMetadata.1
            )
        }
    }

    /// 晚间（22:00–06:00）餐饮类支出笔数（退款笔不算消费行为）。
    private static func nighttimeMealCount(_ txs: [Transaction]) -> Int {
        let mealKeywords = ["餐", "食", "吃", "外卖", "宵夜", "饭", "饮"]
        let calendar = Calendar.current
        return txs.filter { tx in
            guard !tx.isRefund, tx.statisticsType == .expense else { return false }
            let hour = calendar.component(.hour, from: tx.date)
            let isNighttime = hour >= 22 || hour < 6
            let name = tx.category?.name ?? ""
            return isNighttime && mealKeywords.contains { name.contains($0) }
        }.count
    }

    /// 本期各分类支出笔数（退款笔不算消费行为）。
    private static func categoryCounts(_ txs: [Transaction]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for tx in txs where !tx.isRefund && tx.statisticsType == .expense {
            let name = tx.category?.name ?? "未分类"
            counts[name, default: 0] += 1
        }
        return counts
    }

    /// 本期各分类支出金额（统计口径：退款笔按负值冲减）。
    private static func categoryAmounts(_ txs: [Transaction]) -> [String: Double] {
        var amounts: [String: Double] = [:]
        for tx in txs where tx.statisticsType == .expense {
            let name = tx.category?.name ?? "未分类"
            amounts[name, default: 0] += Double(truncating: tx.statisticsAmount as NSDecimalNumber)
        }
        return amounts
    }

    private static func expenseCount(_ txs: [Transaction]) -> Int {
        txs.filter { !$0.isRefund && $0.statisticsType == .expense }.count
    }

    private static func totalExpense(_ txs: [Transaction]) -> Double {
        txs.filter { $0.statisticsType == .expense }
            .reduce(0.0) { $0 + Double(truncating: $1.statisticsAmount as NSDecimalNumber) }
    }

    private static func keyword(from parameters: [String: String]) -> String {
        (parameters["keyword"] ?? parameters["term"] ?? parameters["query"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func keywordSummary(_ txs: [Transaction], keyword: String, refundedTotals: [UUID: Decimal] = [:]) -> (count: Int, amount: Double, samples: [String]) {
        guard !keyword.isEmpty else { return (0, 0, []) }
        let matches = txs.filter { tx in
            guard tx.statisticsType == .expense else { return false }
            return searchableText(for: tx).localizedCaseInsensitiveContains(keyword)
        }
        // 统计口径：退款笔按负支出冲减（statisticsAmount 取负），命中同一关键词时自然抵扣
        let amount = matches.reduce(0.0) { $0 + NSDecimalNumber(decimal: $1.statisticsAmount).doubleValue }
        let samples = matches.filter { !$0.isRefund }.prefix(5).map { sampleExcerpt(for: $0, refunded: refundedTotals[$0.id] ?? 0) }
        // 笔数只数真实消费行：退款负冲行不是一笔新消费
        return (matches.filter { !$0.isRefund }.count, amount, samples)
    }

    /// 单笔最大支出样本：按实际支出（扣退款）排序，全额退掉的不入榜，文案带「支出/退款/实际」
    private static func topExpenseSamples(_ txs: [Transaction], refundedTotals: [UUID: Decimal]) -> [String] {
        txs
            .filter { $0.transactionType == .expense && !$0.isRefund }
            .compactMap { tx -> (Transaction, Decimal, Decimal)? in
                let refunded = refundedTotals[tx.id] ?? 0
                guard RefundNetting.isStillConsumption(gross: tx.amountAsDecimal, refunded: refunded) else { return nil }
                return (tx, refunded, tx.netExpenseAmount(refunded: refunded))
            }
            .sorted { $0.2 > $1.2 }
            .prefix(5)
            .map { sampleExcerpt(for: $0.0, refunded: $0.1) }
    }

    private static func searchableText(for tx: Transaction) -> String {
        [
            tx.note,
            tx.remark,
            tx.category?.name,
            tx.tags?.joined(separator: " ")
        ]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    nonisolated static func sampleExcerpt(for tx: Transaction, refunded: Decimal = 0) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        let date = formatter.string(from: tx.date)
        let category = tx.category?.name ?? "未分类"
        let rawNote = [tx.note, tx.remark]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "无备注"
        let note = ReceiptPrivacySanitizer.sanitizeText(rawNote) ?? "无备注"
        if refunded > 0 {
            return "\(date) \(category) \(note) \(RefundNetting.narration(gross: tx.amountAsDecimal, refunded: refunded))"
        }
        let amount = tx.amount.doubleValue
        let amountText = amount.rounded() == amount ? String(format: "%.0f", amount) : String(format: "%.2f", amount)
        return "\(date) \(category) \(note) -¥\(amountText)"
    }

    private static func double(_ value: Decimal) -> Double {
        NSDecimalNumber(decimal: value).doubleValue
    }

    /// 财务域「月」语义对齐记账周期（与统计页同一口径）。
    /// 仅白名单命中「本月/这个月/月至今/上月/上个月」时换算（「近一个月」等滚动窗口语义不动），
    /// 其他域的时间语义不受影响（此函数只在财务数据源内调用）。
    private static func financeCycleAligned(_ range: HoloAgentTimeRange?, calendar: Calendar) -> HoloAgentTimeRange? {
        guard let range else { return nil }
        let label = range.label
        let isPrevious = label.contains("上个月") || label.contains("上月")
        let isCurrentMonth = label.contains("本月") || label.contains("这个月") || label.contains("月至今")
        guard isPrevious || isCurrentMonth else { return range }

        let startDay = FinancePeriodSettings.storedBillingCycleStartDay
        let today = calendar.startOfDay(for: Date())
        if isPrevious {
            let prev = BillingCycleCalculator.previousCycleRange(startDay: startDay, reference: today, calendar: calendar)
            let prevEnd = calendar.date(byAdding: .day, value: -1, to: prev.end) ?? today
            return HoloAgentTimeRange(label: "\(label)·记账周期", start: prev.start, end: prevEnd)
        }
        let current = BillingCycleCalculator.currentCycleRange(startDay: startDay, reference: today, calendar: calendar)
        return HoloAgentTimeRange(label: "\(label)·记账周期", start: current.start, end: today)
    }
}
