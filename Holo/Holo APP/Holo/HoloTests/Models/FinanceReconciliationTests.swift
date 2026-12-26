//
//  FinanceReconciliationTests.swift
//  HoloTests
//
//  余额对账（批次1 数据层）单测：
//  - 调整流水双重身份：参与余额、退出收支统计、明细保留
//  - 对账锚点：写入 / 自洽检测四态 / 调整流水不污染锚点回溯
//  - updateAccount initialBalance 双层 Optional 语义
//  - 存量迁移（旧「余额调整」分类交易补标记）幂等
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class FinanceReconciliationTests: XCTestCase {

    /// 进程唯一测试容器（CoreDataTestSupport R4-1 政策，2026-09-16 迁入）：
    /// 此前本类自建容器 load sharedModel——同模型反复 load 跨阈值会触发后续
    /// 测试类的实体映射歧义（fetch 失败被 try? 吞成 nil 的假失败）。
    private var context: NSManagedObjectContext!
    private var repo: FinanceRepository!
    private var account: Account!
    private var ordinaryCategory: Holo.Category!

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Category", "Account"])

        repo = FinanceRepository(context: context)
        account = try repo.addAccount(name: "测试储蓄卡", type: .bank, initialBalance: 100)

        // 手动种对账分类依赖的父分类（「其他收入」/「其他」）。
        // 不跑 repo.setup()：它会触发 CoreDataStack.shared 在同进程注册第二份实体模型，污染后续测试类。
        _ = Holo.Category.create(
            in: context, name: "其他收入", icon: "circle", color: "#8E8E93",
            type: TransactionType.income.rawValue
        )
        _ = Holo.Category.create(
            in: context, name: "其他", icon: "circle", color: "#8E8E93",
            type: TransactionType.expense.rawValue
        )

        // 普通交易分类必须是二级（validateTransactionCategory 的规则）
        let parentCategory = Holo.Category.create(
            in: context,
            name: "餐饮",
            icon: "fork.knife",
            color: "#FF9500",
            type: TransactionType.expense.rawValue
        )
        ordinaryCategory = Holo.Category.create(
            in: context,
            name: "午餐",
            icon: "fork.knife",
            color: "#FF9500",
            type: TransactionType.expense.rawValue,
            parentId: parentCategory.id
        )
        try? context.save()
    }

    override func tearDown() async throws {
        // 恢复迁移 flag 为「已执行」，避免本测试的 flag 操作影响其他用例的 setup()
        UserDefaults.standard.set(true, forKey: "hasMigratedReconciliationAdjustments_v1")
        context = nil
        repo = nil
    }

    // MARK: - Helpers

    private var todayRange: (start: Date, end: Date) {
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? Date()
        return (start, end)
    }

    @discardableResult
    private func addOrdinaryExpense(_ amount: Decimal, date: Date = Date()) async throws -> Transaction {
        try await repo.addTransaction(
            amount: amount,
            type: .expense,
            category: ordinaryCategory,
            account: account,
            date: date,
            note: "午餐"
        )
    }

    // MARK: - 调整流水：参与余额、退出统计、明细保留

    func test_adjustBalance_marksTransaction_and_participatesInBalance() throws {
        // 期初 100，对账到 80 → 应生成一笔 20 的 expense 调整流水，且余额确实变 80
        let tx = try repo.adjustBalance(account: account, newBalance: 80, note: nil)
        XCTAssertTrue(tx.isReconciliationAdjustment)
        XCTAssertEqual(tx.transactionType, .expense)
        XCTAssertEqual(repo.getAccountBalance(account), 80)
    }

    func test_statisticsExcludeAdjustment_whileDetailAndBalanceKeepIt() async throws {
        // 一笔普通支出 30 + 对账补差支出 20（期初 100 → 80）
        try await addOrdinaryExpense(30)
        try repo.adjustBalance(account: account, newBalance: 80, note: nil)

        let range = todayRange
        let statistics = try await repo.getStatisticsTransactions(from: range.start, to: range.end)
        let detail = try await repo.getTransactions(from: range.start, to: range.end)

        // 统计口径只有普通支出；明细两笔都在；余额两口都算
        XCTAssertEqual(statistics.count, 1)
        XCTAssertFalse(statistics[0].isReconciliationAdjustment)
        XCTAssertEqual(detail.count, 2)
        XCTAssertEqual(repo.getAccountBalance(account), 80)
    }

    func test_categoryAggregation_excludesAdjustment() async throws {
        try await addOrdinaryExpense(30)
        try repo.adjustBalance(account: account, newBalance: 80, note: nil)

        let range = todayRange
        let aggregations = try await repo.getCategoryAggregations(
            from: range.start, to: range.end, type: .expense
        )

        // 「余额调整」不进分类聚合，午餐 30 是唯一一笔
        XCTAssertEqual(aggregations.count, 1)
        XCTAssertEqual(aggregations[0].category.name, "午餐")
        XCTAssertEqual(aggregations[0].amount, 30)
    }

    // MARK: - 对账锚点四态

    func test_reconciliationStatus_neverReconciled() {
        if case .neverReconciled = repo.getReconciliationStatus(account) {} else {
            XCTFail("新账户应为 neverReconciled")
        }
    }

    func test_reconciliationStatus_reconciled_afterMarking() throws {
        try repo.adjustBalance(account: account, newBalance: 80, note: nil)
        repo.markReconciled(account, balance: repo.getAccountBalance(account))

        guard case let .reconciled(date, balance) = repo.getReconciliationStatus(account) else {
            XCTFail("对账后应为 reconciled")
            return
        }
        XCTAssertEqual(balance, 80)
        XCTAssertNotNil(date)
    }

    func test_reconciliationStatus_withActivity_afterNewTransactions() async throws {
        try repo.adjustBalance(account: account, newBalance: 80, note: nil)
        repo.markReconciled(account, balance: 80)

        // 锚点后的新账 → reconciledWithActivity，且调整流水本身不把状态打回 broken
        try await addOrdinaryExpense(25)

        guard case let .reconciledWithActivity(_, _, newCount) = repo.getReconciliationStatus(account) else {
            XCTFail("锚点后有新账应为 reconciledWithActivity")
            return
        }
        XCTAssertEqual(newCount, 1)
        XCTAssertEqual(repo.getAccountBalance(account), 55)
    }

    func test_reconciliationStatus_broken_whenEditingTransactionBeforeAnchor() async throws {
        try await addOrdinaryExpense(30)
        // 支出 30 后余额 70；对账到 65（生成 5 元调整流水），锚点记 65
        try repo.adjustBalance(account: account, newBalance: 65, note: nil)
        repo.markReconciled(account, balance: 65)

        // 改锚点前的账 → 理论锚点余额变化 → broken
        let range = todayRange
        let all = try await repo.getTransactions(from: range.start, to: range.end)
        guard let ordinary = all.first(where: { !$0.isReconciliationAdjustment }) else {
            XCTFail("找不到锚点前的普通交易")
            return
        }
        ordinary.amount = NSDecimalNumber(decimal: 10)
        try context.save()

        if case .broken = repo.getReconciliationStatus(account) {} else {
            XCTFail("修改锚点前的账应使基准失效")
        }
    }

    func test_reconciliationStatus_broken_whenSoftDeletingBeforeAnchor() async throws {
        try await addOrdinaryExpense(30)
        // 支出 30 后余额 70；对账到 65（生成 5 元调整流水），锚点记 65
        try repo.adjustBalance(account: account, newBalance: 65, note: nil)
        repo.markReconciled(account, balance: 65)

        let range = todayRange
        let all = try await repo.getTransactions(from: range.start, to: range.end)
        guard let ordinary = all.first(where: { !$0.isReconciliationAdjustment }) else {
            XCTFail("找不到锚点前的普通交易")
            return
        }
        ordinary.deletedAt = Date()
        try context.save()

        if case .broken = repo.getReconciliationStatus(account) {} else {
            XCTFail("软删锚点前的账应使基准失效")
        }
        // 余额口径随之排除软删交易：期初 100 − 调整 5 = 95
        XCTAssertEqual(repo.getAccountBalance(account), 95)
    }

    /// 调整流水 date 恒为「现在」且先于锚点写入：回溯锚点前净额时天然被包含，不破坏自洽。
    func test_anchor_selfConsistentAcrossOwnAdjustmentTransaction() throws {
        try repo.adjustBalance(account: account, newBalance: 80, note: nil)
        repo.markReconciled(account, balance: 80)
        if case .reconciled = repo.getReconciliationStatus(account) {} else {
            XCTFail("对账流水自身不得使锚点失效")
        }
    }

    // MARK: - updateAccount initialBalance

    func test_updateAccount_initialBalance_semantics() throws {
        // 不传 → 不改
        try repo.updateAccount(account, name: "改名")
        XCTAssertEqual(account.initialBalance.decimalValue, 100)

        // 传 .some(.some(250)) → 改为 250，余额随之跳变
        try context.save()
        try repo.updateAccount(account, initialBalance: .some(.some(250)))
        XCTAssertEqual(account.initialBalance.decimalValue, 250)
        XCTAssertEqual(repo.getAccountBalance(account), 250)

        // 改期初应使既有锚点失效（自洽检测会发现）
        repo.markReconciled(account, balance: 250)
        try repo.updateAccount(account, initialBalance: .some(.some(300)))
        if case .broken = repo.getReconciliationStatus(account) {} else {
            XCTFail("改期初应使既有锚点失效")
        }
    }

    // MARK: - 存量迁移

    /// 对账功能上线前的旧「调整余额」交易（挂系统分类「余额调整」、无标记）应被一次性补上标记；
    /// flag 置位后迁移不再运行（幂等）。
    func test_migration_marksLegacyAdjustmentTransactions() throws {
        // 造旧数据：父分类「其他」+ 系统子分类「余额调整」+ 一笔挂它的无标记交易
        let parent = Holo.Category.create(
            in: context, name: "其他", icon: "circle", color: "#8E8E93",
            type: TransactionType.expense.rawValue
        )
        let adjustCategory = Holo.Category.create(
            in: context, name: "余额调整", icon: "arrow.triangle.2.circlepath", color: "#94A3B8",
            type: TransactionType.expense.rawValue, isDefault: true, sortOrder: 999,
            parentId: parent.id, isSystem: true
        )
        let legacy = Transaction(context: context)
        legacy.id = UUID()
        legacy.amount = NSDecimalNumber(decimal: 20)
        legacy.type = TransactionType.expense.rawValue
        legacy.category = adjustCategory
        legacy.account = account
        legacy.date = Date(timeIntervalSinceNow: -3600)
        legacy.note = "[余额调整]"
        legacy.createdAt = Date()
        legacy.updatedAt = Date()
        try context.save()
        XCTAssertFalse(legacy.isReconciliationAdjustment)

        // 重置迁移 flag → 直调迁移（不跑 setup()，避免实体模型污染）
        UserDefaults.standard.set(false, forKey: "hasMigratedReconciliationAdjustments_v1")
        repo.migrateLegacyReconciliationAdjustments()
        try context.save()
        XCTAssertTrue(legacy.isReconciliationAdjustment, "旧调整流水应被补上标记")

        // flag 已置位：之后新造的无标记旧式交易不再被迁移（幂等由 flag 保证）
        let latecomer = Transaction(context: context)
        latecomer.id = UUID()
        latecomer.amount = NSDecimalNumber(decimal: 5)
        latecomer.type = TransactionType.expense.rawValue
        latecomer.category = adjustCategory
        latecomer.account = account
        latecomer.date = Date(timeIntervalSinceNow: -1800)
        latecomer.note = "[余额调整]"
        latecomer.createdAt = Date()
        latecomer.updatedAt = Date()
        try context.save()

        repo.migrateLegacyReconciliationAdjustments()
        XCTAssertFalse(latecomer.isReconciliationAdjustment, "flag 置位后迁移不得重复运行")
    }

    // MARK: - 导入余额列（批次3）

    /// 银行流水余额列：千分位正数解析、负余额解析、无余额列为 nil
    func test_importBalanceColumnParsing() throws {
        let service = DataImportService.shared
        // 列布局：0 日期 / 1 类型 / 2 金额 / 3 余额
        let mapping = FieldMapping(
            dateIndex: 0, timeIndex: nil, typeIndex: 1, amountIndex: 2,
            primaryCategoryIndex: nil, subCategoryIndex: nil, accountIndex: nil,
            noteIndex: nil, descriptionIndex: nil, merchantIndex: nil, tagsIndex: nil,
            balanceIndex: 3
        )

        let positive = try service.parseRowForStream(
            ["2026-08-01", "支出", "36.50", "1,234.56"],
            mapping: mapping, template: .generic
        )
        XCTAssertEqual(positive.importBalance, Decimal(string: "1234.56"))

        let negative = try service.parseRowForStream(
            ["2026-08-02", "支出", "89.00", "-56.78"],
            mapping: mapping, template: .generic
        )
        XCTAssertEqual(negative.importBalance, Decimal(string: "-56.78"))

        // 不映射余额列 → nil（微信/支付宝账单无余额列的常态）
        let noBalanceMapping = FieldMapping(
            dateIndex: 0, timeIndex: nil, typeIndex: 1, amountIndex: 2,
            primaryCategoryIndex: nil, subCategoryIndex: nil, accountIndex: nil,
            noteIndex: nil, descriptionIndex: nil, merchantIndex: nil, tagsIndex: nil
        )
        let none = try service.parseRowForStream(
            ["2026-08-03", "支出", "12.00", "999.00"],
            mapping: noBalanceMapping, template: .generic
        )
        XCTAssertNil(none.importBalance)
    }

    // MARK: - 导入金额精度（2026-12-22 全局审计 H-018）

    /// probes/probe5：导入金额从字符串精确构造，不带 Decimal(Double) 的二进制长尾
    /// （19.99 曾被存成 19.98999999999999488：全额退款被拒、与手动记录的重复检测失效）
    func test_importAmount_parsedExactlyWithoutBinaryTail() throws {
        let service = DataImportService.shared
        // 列布局：0 日期 / 1 类型 / 2 金额
        let mapping = FieldMapping(
            dateIndex: 0, timeIndex: nil, typeIndex: 1, amountIndex: 2,
            primaryCategoryIndex: nil, subCategoryIndex: nil, accountIndex: nil,
            noteIndex: nil, descriptionIndex: nil, merchantIndex: nil, tagsIndex: nil
        )

        for (text, expected) in [("19.99", "19.99"), ("1234.56", "1234.56"), ("¥1,234.56", "1234.56"), ("36.90", "36.9"), ("0.10", "0.1")] {
            let item = try service.parseRowForStream(["2026-08-01", "支出", text], mapping: mapping, template: .generic)
            XCTAssertEqual(item.amount, Decimal(string: expected), "「\(text)」应精确解析为 \(expected)，实际 \(item.amount)")
            XCTAssertEqual(item.type, .expense)
        }
        // 括号负数仍识别为支出，金额取绝对值
        let bracketed = try service.parseRowForStream(["2026-08-01", "", "(19.99)"], mapping: mapping, template: .generic)
        XCTAssertEqual(bracketed.amount, Decimal(string: "19.99"))
        XCTAssertEqual(bracketed.type, .expense)

        // 残缺金额串照旧拒绝，而不是被静默截成 12.3
        XCTAssertThrowsError(try service.parseRowForStream(["2026-08-01", "支出", "12.3.4"], mapping: mapping, template: .generic))
        XCTAssertThrowsError(try service.parseRowForStream(["2026-08-01", "支出", "nan"], mapping: mapping, template: .generic))
    }

    /// 导入的 19.99 可以按手动输入的 19.99 全额退款（此前原额带着长尾偏小，只能退到 19.98）
    func test_importedAmount_supportsFullRefund() async throws {
        let service = DataImportService.shared
        let mapping = FieldMapping(
            dateIndex: 0, timeIndex: nil, typeIndex: 1, amountIndex: 2,
            primaryCategoryIndex: nil, subCategoryIndex: nil, accountIndex: nil,
            noteIndex: nil, descriptionIndex: nil, merchantIndex: nil, tagsIndex: nil
        )
        let item = try service.parseRowForStream(["2026-08-01", "支出", "19.99"], mapping: mapping, template: .generic)
        let imported = try await repo.addTransaction(
            amount: item.amount, type: .expense, category: ordinaryCategory, account: account, note: "导入的消费"
        )

        _ = try await repo.addRefundTransaction(original: imported, amount: Decimal(string: "19.99")!)

        let refunded = try await repo.totalRefunded(for: imported)
        XCTAssertEqual(refunded, Decimal(string: "19.99"))
    }
}

// MARK: - 退款关联套件（P0 手动链路 + 统计冲减口径 + AI 候选匹配）

extension FinanceReconciliationTests {

    @discardableResult
    private func addRefundableExpense(
        _ amount: Decimal,
        date: Date = Date(),
        note: String? = "买衣服"
    ) async throws -> Transaction {
        try await repo.addTransaction(
            amount: amount,
            type: .expense,
            category: ordinaryCategory,
            account: account,
            date: date,
            note: note
        )
    }

    /// 全额退款：统计冲减到零、不进收入、余额不变式、分类沿用原交易
    func test_refund_fullAmount_netsStatisticsOutAndKeepsBalance() async throws {
        let original = try await addRefundableExpense(500)
        let refund = try await repo.addRefundTransaction(original: original, amount: 500)

        XCTAssertTrue(refund.isRefund)
        XCTAssertEqual(refund.transactionType, .income, "物理类型 income：余额层加回")
        XCTAssertEqual(refund.statisticsType, .expense, "统计口径：按支出侧冲减")
        XCTAssertEqual(refund.statisticsAmount, -500)
        XCTAssertEqual(refund.refundOfTransactionId, original.id)
        XCTAssertEqual(refund.category?.id, original.category?.id, "分类沿用原交易，冲减归属正确")

        let summaries = try await repo.getDailySummaries(for: Date())
        let today = summaries[Calendar.current.startOfDay(for: Date())]
        XCTAssertEqual(today?.totalExpense, 0, "当日支出净额归零")
        XCTAssertEqual(today?.totalIncome, 0, "退款不进收入统计")

        let range = todayRange
        let aggregations = try await repo.getCategoryAggregations(from: range.start, to: range.end, type: .expense)
        XCTAssertEqual(aggregations.first?.amount, 0, "分类聚合按净额")

        XCTAssertEqual(repo.getAccountBalance(account), 100, "余额不变式：期初100 -500 +500")
    }

    /// 多次部分退款 + 累计超额拦截
    func test_refund_partialMultiple_cumulativeOverflowRejected() async throws {
        let original = try await addRefundableExpense(500)
        try await repo.addRefundTransaction(original: original, amount: 300)

        do {
            _ = try await repo.addRefundTransaction(original: original, amount: 250)
            XCTFail("累计超额（300+250>500）应被拦截")
        } catch let error as FinanceError {
            guard case .refundExceedsOriginal = error else {
                return XCTFail("应抛 refundExceedsOriginal，实际 \(error)")
            }
        }

        let refunds = try await repo.getRefunds(for: original)
        XCTAssertEqual(refunds.count, 1, "超额那笔未落库")
        let total = try await repo.totalRefunded(for: original)
        XCTAssertEqual(total, 300)
    }

    /// 编辑退款笔改大金额：排除自身后累计校验，守住不超原额
    func test_refundEdit_amountBeyondRemaining_rejected() async throws {
        let original = try await addRefundableExpense(500)
        let refundA = try await repo.addRefundTransaction(original: original, amount: 300)
        _ = try await repo.addRefundTransaction(original: original, amount: 150) // 累计 450 ≤ 500

        // 把 A 改成 400：另一笔 150 + 400 = 550 > 500，应拦截（校验须排除 A 自身的旧值）
        var updates = TransactionUpdates()
        updates.amount = 400
        do {
            try await repo.updateTransaction(refundA, updates: updates)
            XCTFail("编辑后累计超额（150+400>500）应被拦截")
        } catch let error as FinanceError {
            guard case .refundExceedsOriginal = error else {
                return XCTFail("应抛 refundExceedsOriginal，实际 \(error)")
            }
        }
        XCTAssertEqual(refundA.amountAsDecimal, 300, "原值未被改写")

        // 合法区间放行：A 改成 180（150+180=330 ≤ 500）
        updates.amount = 180
        try await repo.updateTransaction(refundA, updates: updates)
        XCTAssertEqual(refundA.amountAsDecimal, 180)
    }

    /// 非支出原交易 / 分期原交易：拒绝发起退款
    func test_refund_rejectsIncomeAndInstallmentOriginals() async throws {
        // 收入侧二级分类
        let incomeParent = Holo.Category.create(
            in: context, name: "其他收入", icon: "circle", color: "#8E8E93",
            type: TransactionType.income.rawValue
        )
        let incomeCategory = Holo.Category.create(
            in: context, name: "退款", icon: "arrow.uturn.backward", color: "#34C759",
            type: TransactionType.income.rawValue, parentId: incomeParent.id
        )
        let income = try await repo.addTransaction(
            amount: 100, type: .income, category: incomeCategory, account: account
        )
        do {
            _ = try await repo.addRefundTransaction(original: income, amount: 100)
            XCTFail("收入交易不可发起退款")
        } catch let error as FinanceError {
            guard case .invalidData = error else {
                return XCTFail("应抛 invalidData，实际 \(error)")
            }
        }

        // 分期交易不可发起退款
        let installmentGroup = try await repo.addInstallmentTransactions(
            totalAmount: 600, feePerPeriod: 0, periods: 3,
            type: .expense, category: ordinaryCategory, account: account,
            startDate: Date(), note: "手机"
        )
        do {
            _ = try await repo.addRefundTransaction(original: installmentGroup[0], amount: 200)
            XCTFail("分期交易一期不可发起退款")
        } catch let error as FinanceError {
            guard case .invalidData = error else {
                return XCTFail("应抛 invalidData，实际 \(error)")
            }
        }
    }

    /// 跨月退款：冲退款到账当月，原交易当月保持原样（拍板口径）
    func test_refund_crossMonth_reducesRefundMonthOnly() async throws {
        let cal = Calendar.current
        // 40 天前必跨月（> 一个月最大 31 天）
        let originalDate = cal.date(byAdding: .day, value: -40, to: Date())!
        let original = try await addRefundableExpense(500, date: originalDate)
        try await repo.addRefundTransaction(original: original, amount: 500)

        // 退款当月（本月）：支出净额为 -500（本月只有退款笔）
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: Date()))!
        let monthEnd = cal.date(byAdding: .month, value: 1, to: monthStart)!
        let monthTxns = try await repo.getStatisticsTransactions(from: monthStart, to: monthEnd)
        let monthExpense = monthTxns
            .filter { $0.statisticsType == .expense }
            .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
        XCTAssertEqual(monthExpense, -500, "本月支出被退款冲成负值")

        // 原交易当月：保持 500 不漂移
        let origMonthStart = cal.date(from: cal.dateComponents([.year, .month], from: originalDate))!
        let origMonthEnd = cal.date(byAdding: .month, value: 1, to: origMonthStart)!
        let origTxns = try await repo.getStatisticsTransactions(from: origMonthStart, to: origMonthEnd)
        let origExpense = origTxns
            .filter { $0.statisticsType == .expense }
            .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
        XCTAssertEqual(origExpense, 500, "原交易当月报表不动")
    }

    /// H-009：删除有退款的原消费，退款同批次软删进回收站（不再是留在账上、对不上任何消费的负冲减）
    func test_deleteOriginal_softDeletesLinkedRefundsInSameBatch() async throws {
        let original = try await addRefundableExpense(500)
        let refundA = try await repo.addRefundTransaction(original: original, amount: 200)
        let refundB = try await repo.addRefundTransaction(original: original, amount: 100)
        try await repo.deleteTransaction(original)

        for refund in [refundA, refundB] {
            XCTAssertNotNil(refund.deletedAt, "退款随原消费一起进回收站")
            XCTAssertEqual(refund.deletedBatchId, original.deletedBatchId, "同一批次：回收站里整批一起恢复")
            XCTAssertNotNil(refund.managedObjectContext, "行还在库里，没有被物理删除")
        }
        XCTAssertNotNil(original.deletedBatchId)
        // 回收站 / 恢复引擎按批次号取对象：这一批是原消费 + 2 笔退款
        let batchID = try XCTUnwrap(original.deletedBatchId)
        XCTAssertEqual(try RecycleBinService.fetchBatchObjects(entityName: "Transaction", batchId: batchID, in: context).count, 3)

        // 类目支出不再被孤儿退款多减一笔
        let range = todayRange
        let aggregations = try await repo.getCategoryAggregations(from: range.start, to: range.end, type: .expense)
        XCTAssertEqual(aggregations.first?.amount ?? 0, 0, "原消费与退款都不在账上，分类聚合不应出现 -300 的负冲减")
        let linkedRefundsAfterDelete = try await repo.getRefunds(for: original)
        XCTAssertTrue(linkedRefundsAfterDelete.isEmpty)

        // 删掉退款笔本身仍只解除关联，不碰原消费（既有行为）
        for object in try RecycleBinService.fetchBatchObjects(entityName: "Transaction", batchId: batchID, in: context) {
            (object as? Transaction)?.clearDeletedMark()
        }
        try context.save()
        try await repo.deleteTransaction(refundA)
        XCTAssertNil(original.deletedAt)
        let refundedAfterOneRefundDeleted = try await repo.totalRefunded(for: original)
        XCTAssertEqual(refundedAfterOneRefundDeleted, 100)
    }

    /// H-009 配套：删除确认文案在原消费名下有退款时写明笔数，没有退款时沿用原文案
    func test_transactionDeletionConfirmMessage_countsLinkedRefunds() async throws {
        let plain = try await addRefundableExpense(80)
        XCTAssertEqual(repo.transactionDeletionConfirmMessage(for: plain), String(localized: "删除后会移入回收站，30 天内可恢复。"))

        let original = try await addRefundableExpense(500)
        _ = try await repo.addRefundTransaction(original: original, amount: 200)
        _ = try await repo.addRefundTransaction(original: original, amount: 100)
        let message = repo.transactionDeletionConfirmMessage(for: original)
        XCTAssertTrue(message.hasSuffix("将同时移除 2 笔关联退款。"), "实际文案：\(message)")

        // 退款笔自己被删：它名下没有别的退款，沿用原文案
        let refund = try await repo.getRefunds(for: original).first!
        XCTAssertEqual(repo.transactionDeletionConfirmMessage(for: refund), String(localized: "删除后会移入回收站，30 天内可恢复。"))
    }

    /// H-095：有退款的原消费不能改收支类型（退款恒按支出侧冲减，原消费改成收入后就成了对不上任何消费的负冲减）
    func test_originalEdit_typeChangeWithRefunds_rejected() async throws {
        let original = try await addRefundableExpense(500)
        _ = try await repo.addRefundTransaction(original: original, amount: 200)

        var updates = TransactionUpdates()
        updates.amount = 450
        updates.type = .income
        do {
            try await repo.updateTransaction(original, updates: updates)
            XCTFail("有退款的原消费改成收入应被拦截")
        } catch let error as FinanceError {
            guard case .typeChangeWithRefunds(let count) = error else {
                return XCTFail("应抛 typeChangeWithRefunds，实际 \(error)")
            }
            XCTAssertEqual(count, 1)
        }
        XCTAssertEqual(original.transactionType, .expense, "类型未被改写")
        XCTAssertEqual(original.amountAsDecimal, 500, "同一次提交里的金额修改也不能落下半截")

        // 类型没变（支出改支出）不算改类型，照常保存
        updates.type = .expense
        try await repo.updateTransaction(original, updates: updates)
        XCTAssertEqual(original.amountAsDecimal, 450)

        // 没有退款的普通交易可以自由改类型
        let plain = try await addRefundableExpense(80)
        try await repo.updateTransaction(plain, updates: TransactionUpdates(type: .income))
        XCTAssertEqual(plain.transactionType, .income)
    }

    /// 原交易改金额护栏：不得低于名下退款累计（否则「已退 > 原额」脏账）
    func test_originalEdit_amountBelowRefunded_rejected() async throws {
        let original = try await addRefundableExpense(500)
        try await repo.addRefundTransaction(original: original, amount: 300)

        var updates = TransactionUpdates()
        updates.amount = 250
        do {
            try await repo.updateTransaction(original, updates: updates)
            XCTFail("已退 300，原额改 250 应被拦截")
        } catch let error as FinanceError {
            guard case .originalBelowRefunded = error else {
                return XCTFail("应抛 originalBelowRefunded，实际 \(error)")
            }
        }
        XCTAssertEqual(original.amountAsDecimal, 500, "原值未被改写")

        // 等于已退累计放行（刚好退满）
        updates.amount = 300
        try await repo.updateTransaction(original, updates: updates)
        XCTAssertEqual(original.amountAsDecimal, 300)

        // 无退款笔的普通交易改金额不受护栏影响
        let plain = try await addRefundableExpense(100)
        updates.amount = 1
        try await repo.updateTransaction(plain, updates: updates)
        XCTAssertEqual(plain.amountAsDecimal, 1)
    }

    /// 原交易改分类联动退款笔：冲减归属必须跟着新分类走，否则冲错分类
    func test_originalEdit_categoryChange_syncsRefunds() async throws {
        let original = try await addRefundableExpense(500)
        let refundA = try await repo.addRefundTransaction(original: original, amount: 300)
        _ = try await repo.addRefundTransaction(original: original, amount: 200)

        // 另一个支出二级分类
        let otherParent = Holo.Category.create(
            in: context, name: "购物", icon: "bag", color: "#FF2D55",
            type: TransactionType.expense.rawValue
        )
        let otherCategory = Holo.Category.create(
            in: context, name: "服饰", icon: "bag", color: "#FF2D55",
            type: TransactionType.expense.rawValue, parentId: otherParent.id
        )
        try? context.save()

        var updates = TransactionUpdates()
        updates.category = otherCategory
        try await repo.updateTransaction(original, updates: updates)

        let refunds = try await repo.getRefunds(for: original)
        XCTAssertEqual(refunds.count, 2)
        for refund in refunds {
            XCTAssertEqual(refund.category?.id, otherCategory.id, "退款笔分类随原交易同步")
        }
        XCTAssertEqual(refundA.category?.id, otherCategory.id)

        // 冲减归属落新分类：原交易本体(+500)与退款冲减(-500)都在服饰，净额归零；
        // 若退款笔未联动，它仍挂旧分类，旧分类会出现 -500 的负冲减
        let range = todayRange
        let aggregations = try await repo.getCategoryAggregations(from: range.start, to: range.end, type: .expense)
        let shopping = aggregations.first { $0.category.id == otherCategory.id }
        XCTAssertEqual(shopping?.amount, 0, "原交易与退款冲减同归新分类，净额为零")
        let oldCategoryEntry = aggregations.first { $0.category.id == ordinaryCategory.id }
        XCTAssertEqual(oldCategoryEntry?.amount ?? 0, 0, "旧分类不再有任何冲减残留")
    }

    /// 退款笔备注：新建带备注 + 编辑改备注 / 清空（空串=清空约定）
    func test_refundRemark_persistedThroughCreateAndEdit() async throws {
        let original = try await addRefundableExpense(500)
        let refund = try await repo.addRefundTransaction(
            original: original, amount: 100, remark: "退运费"
        )
        XCTAssertEqual(refund.remark, "退运费")

        var updates = TransactionUpdates()
        updates.remark = "部分退款"
        try await repo.updateTransaction(refund, updates: updates)
        XCTAssertEqual(refund.remark, "部分退款")

        updates.remark = ""
        try await repo.updateTransaction(refund, updates: updates)
        XCTAssertNil(refund.remark, "空串=清空备注")
    }

    /// 预算已花的冲减口径与统计层同源（refundOf 谓词 + statisticsAmount），
    /// BudgetRepository 为不可注入的单例（全局库），此处无法隔离验证——
    /// 预算回补正确性由模拟器走查「统计页 vs 预算页数字一致」人工核对。

    /// AI 候选匹配：金额精确 + 关键词命中优先；金额不足的支出不可能入选
    func test_findRefundCandidates_prefersExactAmountAndKeyword() async throws {
        let clothes = try await addRefundableExpense(500, note: "买衣服")
        _ = try await addRefundableExpense(500, date: Date().addingTimeInterval(-86400), note: "买裤子")
        _ = try await addRefundableExpense(120, note: "买菜")

        let candidates = try await repo.findRefundCandidates(amount: 500, keyword: "衣服")
        XCTAssertEqual(candidates.first?.id, clothes.id, "关键词命中的同额支出排第一")
        XCTAssertFalse(candidates.contains { $0.note == "买菜" }, "原额不足退款额的支出不可能被退")
        XCTAssertFalse(candidates.contains { $0.isRefund }, "退款笔自身不可再被退")
    }

    /// 删除退款笔 = 解除关联：原交易统计口径还原
    func test_refundDelete_restoresOriginalStatistics() async throws {
        let original = try await addRefundableExpense(500)
        let refund = try await repo.addRefundTransaction(original: original, amount: 300)
        try await repo.deleteTransaction(refund)

        let refunds = try await repo.getRefunds(for: original)
        XCTAssertTrue(refunds.isEmpty, "删除即解除关联")
        let range = todayRange
        let aggregations = try await repo.getCategoryAggregations(from: range.start, to: range.end, type: .expense)
        XCTAssertEqual(aggregations.first?.amount, 500, "冲减随删除还原")
    }
}

// MARK: - 退款语义识别（手动「记一笔」引导与 AI 聊天同源共用，11-10 退款引导批）

final class RefundSemanticsTests: XCTestCase {

    func test_matches_词表命中且营销词不触发() {
        for word in RefundSemantics.keywords {
            XCTAssertTrue(RefundSemantics.matches("收到\(word)了"), word)
        }
        // 与 AI 侧同一红线：不含「返还」——运营商充值返还等营销语义不触发
        XCTAssertFalse(RefundSemantics.matches("话费返还20元"))
        XCTAssertFalse(RefundSemantics.matches(""))
    }

    func test_strippingKeywords_剔除触发词留下可搜索文本() {
        XCTAssertEqual(RefundSemantics.strippingKeywords(from: "优衣库退货"), "优衣库")
        XCTAssertEqual(RefundSemantics.strippingKeywords(from: "优衣库退货了"), "优衣库")
        XCTAssertEqual(RefundSemantics.strippingKeywords(from: "退货了"), "")
        XCTAssertEqual(RefundSemantics.strippingKeywords(from: "优衣库退了款"), "优衣库")
        XCTAssertEqual(RefundSemantics.strippingKeywords(from: "瑞幸退款26.5"), "瑞幸26.5")
        // 「退了」不在词表（AI 侧口径不变），剔除后残留「退」字：仅作候选加分项，不承诺精确匹配
        XCTAssertEqual(RefundSemantics.strippingKeywords(from: "优衣库退了"), "优衣库退")
    }
}

// MARK: - 账户间转账单测（含手续费、统计隔离、编辑与级联软删）

@MainActor
final class FinanceTransferTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: FinanceRepository!
    private var wechat: Account!
    private var bankCard: Account!
    private var creditCard: Account!

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Category", "Account"])

        repo = FinanceRepository(context: context)
        wechat = try repo.addAccount(name: "微信零钱", type: .digital, initialBalance: 3000)
        bankCard = try repo.addAccount(name: "招行储蓄卡", type: .bank, initialBalance: 10000)
        creditCard = try repo.addAccount(name: "招行信用卡", type: .creditCard, initialBalance: -4600)

        _ = Holo.Category.create(
            in: context, name: "其他", icon: "circle", color: "#8E8E93",
            type: TransactionType.expense.rawValue
        )
        try? context.save()
    }

    func test_transferWithoutFee_updatesBalancesWithoutPollutingMonthlyStats() throws {
        let now = Date(timeIntervalSinceNow: -60)
        let record = try repo.createTransfer(
            from: bankCard,
            to: creditCard,
            amount: 4600,
            fee: 0,
            date: now,
            note: "还招行信用卡"
        )

        XCTAssertEqual(repo.getAccountBalance(bankCard), 5400, "转出卡余额应精确减少 4600")
        XCTAssertEqual(repo.getAccountBalance(creditCard), 0, "信用卡待还应清零")
        XCTAssertNil(record.feeTransaction)
        XCTAssertTrue(record.outTransaction.isTransferOut)
        XCTAssertTrue(record.inTransaction.isTransferIn)

        // 月度收支统计应为 0（转账本体绝不污染收支）
        let bankMonthly = repo.getAccountMonthlySummary(accountId: bankCard.id, month: now)
        let ccMonthly = repo.getAccountMonthlySummary(accountId: creditCard.id, month: now)
        XCTAssertEqual(bankMonthly.expense, 0)
        XCTAssertEqual(bankMonthly.income, 0)
        XCTAssertEqual(ccMonthly.expense, 0)
        XCTAssertEqual(ccMonthly.income, 0)
    }

    func test_transferWithFee_recordsOnlyFeeAsExpense() throws {
        let now = Date(timeIntervalSinceNow: -60)
        let record = try repo.createTransfer(
            from: wechat,
            to: bankCard,
            amount: 1000,
            fee: 1,
            date: now,
            note: "微信零钱提现"
        )

        // 转出卡扣除 本金 + 手续费 = 1001；转入卡增加 本金 = 1000
        XCTAssertEqual(repo.getAccountBalance(wechat), 1999)
        XCTAssertEqual(repo.getAccountBalance(bankCard), 11000)
        XCTAssertEqual(record.fee, 1)
        XCTAssertEqual(record.feeTransaction?.transferFeeOfGroupId, record.groupId)

        // 仅手续费 1 元计入月度支出
        let wechatMonthly = repo.getAccountMonthlySummary(accountId: wechat.id, month: now)
        XCTAssertEqual(wechatMonthly.expense, 1)
        XCTAssertEqual(wechatMonthly.income, 0)
    }

    func test_updateAndDeleteTransfer_cascadesCleanly() async throws {
        let now = Date(timeIntervalSinceNow: -60)
        let created = try repo.createTransfer(
            from: wechat,
            to: bankCard,
            amount: 500,
            fee: 0.5,
            date: now,
            note: "初次提现"
        )

        // 编辑：改为 1000 元、移除手续费
        let updated = try repo.updateTransfer(
            groupId: created.groupId,
            from: wechat,
            to: bankCard,
            amount: 1000,
            fee: 0,
            date: now,
            note: "更新后"
        )
        XCTAssertNil(updated.feeTransaction)
        XCTAssertEqual(repo.getAccountBalance(wechat), 2000)
        XCTAssertEqual(repo.getAccountBalance(bankCard), 11000)
        XCTAssertEqual(repo.getAccountMonthlySummary(accountId: wechat.id, month: now).expense, 0)

        // 编辑：重新加上 2 元手续费，再通过 deleteTransaction(单腿) 验证级联删除
        let withFeeAgain = try repo.updateTransfer(
            groupId: created.groupId,
            from: wechat,
            to: bankCard,
            amount: 1000,
            fee: 2,
            date: now,
            note: "加手续费"
        )
        XCTAssertEqual(repo.getAccountBalance(wechat), 1998)

        try await repo.deleteTransaction(withFeeAgain.outTransaction)

        // 双方余额与月度支出应完全恢复原状
        XCTAssertNil(repo.fetchTransferRecord(groupId: created.groupId))
        XCTAssertEqual(repo.getAccountBalance(wechat), 3000)
        XCTAssertEqual(repo.getAccountBalance(bankCard), 10000)
        XCTAssertEqual(repo.getAccountMonthlySummary(accountId: wechat.id, month: now).expense, 0)
    }

    /// H-029：编辑转账把手续费清零，手续费带批次进回收站，不再被物理删除
    func test_updateTransfer_removingFee_softDeletesFeeIntoRecycleBin() throws {
        let now = Date(timeIntervalSinceNow: -60)
        let created = try repo.createTransfer(from: wechat, to: bankCard, amount: 500, fee: 0.5, date: now, note: "提现")
        let fee = try XCTUnwrap(created.feeTransaction)

        let updated = try repo.updateTransfer(groupId: created.groupId, from: wechat, to: bankCard, amount: 500, fee: 0, date: now, note: "提现")

        XCTAssertNil(updated.feeTransaction)
        XCTAssertNotNil(fee.deletedAt)
        XCTAssertNotNil(fee.deletedBatchId, "进回收站要带批次号")
        XCTAssertNotNil(fee.managedObjectContext, "行还在库里，没有被物理删除")
        XCTAssertEqual(repo.getAccountBalance(wechat), 2500, "3000 − 500，手续费退回账上")
        XCTAssertEqual(repo.getAccountMonthlySummary(accountId: wechat.id, month: now).expense, 0)

        // 再加手续费是新建一笔，被移除的那笔原样留在回收站；整笔转账删除时只删在账的行
        let withFeeAgain = try repo.updateTransfer(groupId: created.groupId, from: wechat, to: bankCard, amount: 500, fee: 2, date: now, note: "提现")
        let newFee = try XCTUnwrap(withFeeAgain.feeTransaction)
        XCTAssertNotEqual(newFee.id, fee.id)
        XCTAssertEqual(fee.amountAsDecimal, 0.5, "回收站里的旧手续费原样保留")

        try repo.deleteTransfer(groupId: created.groupId)
        XCTAssertEqual(newFee.deletedBatchId, withFeeAgain.outTransaction.deletedBatchId, "在账的三行同一个批次")
    }

    func test_transferSameAccount_throws() {
        XCTAssertThrowsError(
            try repo.createTransfer(from: wechat, to: wechat, amount: 100)
        )
    }
}

// MARK: - 账户重名校验（2026-12-22 全局审计 H-008）

@MainActor
final class AccountNameValidationTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: FinanceRepository!

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Account"])
        repo = FinanceRepository(context: context)
    }

    func test_addAccount_rejectsDuplicateNameWithinSameType() throws {
        _ = try repo.addAccount(name: "现金", type: .cash, initialBalance: 0)

        XCTAssertThrowsError(try repo.addAccount(name: "现金", type: .cash)) { error in
            guard let accountError = error as? AccountError, case .duplicateName = accountError else { return XCTFail("应抛 duplicateName，实际 \(error)") }
        }
        XCTAssertThrowsError(try repo.addAccount(name: " 现金 ", type: .cash), "首尾空白不算另一个名字")

        // 同名不同类型：允许（「现金」储蓄卡与「现金」现金账户互不冲突）
        _ = try repo.addAccount(name: "现金", type: .bank)
        XCTAssertEqual(try context.count(for: Account.fetchRequest()), 2)
    }

    func test_addAccount_allowsNameOfArchivedAccount() throws {
        let archived = try repo.addAccount(name: "旅行基金", type: .bank)
        try repo.archiveAccount(archived)

        _ = try repo.addAccount(name: "旅行基金", type: .bank)

        XCTAssertEqual(try context.count(for: Account.fetchRequest()), 2, "归档的同名账户不占名字")
    }

    func test_updateAccount_renameToInUseNameRejected() throws {
        let cash = try repo.addAccount(name: "现金", type: .cash)
        _ = try repo.addAccount(name: "零钱", type: .cash)

        XCTAssertThrowsError(try repo.updateAccount(cash, name: "零钱")) { error in
            guard let accountError = error as? AccountError, case .duplicateName = accountError else { return XCTFail("应抛 duplicateName，实际 \(error)") }
        }
        XCTAssertEqual(cash.name, "现金", "被拒后名字不变")

        // 原名保存（只多了首尾空白）：放行
        try repo.updateAccount(cash, name: " 现金 ")

        // 改成已归档账户的名字：放行
        let archived = try repo.addAccount(name: "旅行基金", type: .cash)
        try repo.archiveAccount(archived)
        try repo.updateAccount(cash, name: "旅行基金")
        XCTAssertEqual(cash.name, "旅行基金")
    }
}

// MARK: - 同名账户合并（2026-12-22 全局审计 H-008：此前不分种子行与用户自建行，同名同类型一律合并）

@MainActor
final class AccountDuplicateRepairTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repo: FinanceRepository!
    private var parentCategory: Holo.Category!
    private var subCategory: Holo.Category!

    override func setUp() async throws {
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Account", "Budget", "SpendingProject", "Category"])
        repo = FinanceRepository(context: context)
        parentCategory = Holo.Category.create(
            in: context, name: "餐饮", icon: "fork.knife", color: "#FF9500", type: TransactionType.expense.rawValue
        )
        subCategory = Holo.Category.create(
            in: context, name: "午餐", icon: "fork.knife", color: "#FF9500",
            type: TransactionType.expense.rawValue, parentId: parentCategory.id
        )
        try? context.save()
    }

    /// 与 seedDefaultAccounts 落库时一模一样的默认「现金」
    private var cashSeed: (name: String, type: AccountType, icon: String, color: String) {
        let template = Account.localizedDefaultAccounts[0]
        return (template.term.value(for: .simplifiedChinese), template.type, template.icon, template.color)
    }

    /// 用户在添加账户页建的账户：图标恒为空串
    private func userAccount(_ name: String, createdDaysAgo days: Int) -> Account {
        let account = Account.create(in: context, name: name, type: AccountType.cash.rawValue)
        account.createdAt = Date().addingTimeInterval(-Double(days) * 86_400)
        return account
    }

    /// 与 seedDefaultAccounts 落库时一模一样的种子行
    private func seedRow(createdDaysAgo days: Int) -> Account {
        let seed = cashSeed
        let account = Account.create(
            in: context, name: seed.name, type: seed.type.rawValue, icon: seed.icon, color: seed.color, sortOrder: 0
        )
        account.createdAt = Date().addingTimeInterval(-Double(days) * 86_400)
        return account
    }

    /// 按 id 查这一行是否还在库里。被物理删除并保存过的对象不能再读它的属性（读出来是空值，
    /// 非空类型会触发运行时陷阱），所以要断言「删没删掉」必须在删除前把 id 取好。
    private func accountExists(_ id: UUID) -> Bool {
        let request = Account.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        return ((try? context.count(for: request)) ?? 0) > 0
    }

    func test_repair_keepsTwoUserCreatedAccountsWithTheSameName() throws {
        let older = userAccount(cashSeed.name, createdDaysAgo: 30)
        let newer = userAccount(cashSeed.name, createdDaysAgo: 1)
        try context.save()

        Account.repairDuplicateAccounts(in: context)

        XCTAssertTrue(accountExists(older.id), "用户自建的同名账户：早的保留")
        XCTAssertTrue(accountExists(newer.id), "用户自建的同名账户：晚建的也保留，不得被悄悄合并")
    }

    func test_repair_keepsArchivedSeedAndLaterUserAccountWithTheSameName() throws {
        // 「把旧的『现金』归档，再建一个新的『现金』」：谁都不动
        let archived = seedRow(createdDaysAgo: 30)
        archived.isArchived = true
        let newer = userAccount(cashSeed.name, createdDaysAgo: 1)
        try context.save()

        Account.repairDuplicateAccounts(in: context)

        XCTAssertTrue(accountExists(archived.id), "归档的账户仍在")
        XCTAssertTrue(accountExists(newer.id), "新建的同名账户不得被悄悄合并掉")
    }

    func test_repair_keepsSeedAndLaterUserAccountWithTheSameName() throws {
        // 最早的默认「现金」在前、用户后建的同名账户在后：保留行不动，用户自建行也不动
        let seed = seedRow(createdDaysAgo: 30)
        let newer = userAccount(cashSeed.name, createdDaysAgo: 1)
        try context.save()

        Account.repairDuplicateAccounts(in: context)

        XCTAssertTrue(accountExists(seed.id))
        XCTAssertTrue(accountExists(newer.id))
    }

    func test_repair_keepsSeedAccountTheUserAdopted() throws {
        let older = userAccount(cashSeed.name, createdDaysAgo: 30)
        let adopted = seedRow(createdDaysAgo: 1)
        adopted.initialBalance = NSDecimalNumber(value: 500)
        let annotated = seedRow(createdDaysAgo: 2)
        annotated.notes = " 给孩子的压岁钱"
        try context.save()

        Account.repairDuplicateAccounts(in: context)

        XCTAssertTrue(accountExists(older.id))
        XCTAssertTrue(accountExists(adopted.id), "用户在种子账户上设过期初余额：这是他自己的账户，不合并")
        XCTAssertTrue(accountExists(annotated.id), "改过备注的种子行同理")
    }

    func test_repair_mergesLaterUntouchedSeedRowIntoEarliestAccount() async throws {
        let older = userAccount(cashSeed.name, createdDaysAgo: 30)
        let freshSeed = seedRow(createdDaysAgo: 1)
        let freshSeedID = freshSeed.id
        let posted = try await repo.addTransaction(
            amount: 50, type: .expense, category: subCategory, account: freshSeed,
            date: Date(timeIntervalSinceNow: -3_600)
        )
        let budget = Budget.create(
            in: context, accountId: freshSeed.id, amount: NSDecimalNumber(value: 1_000), period: .month, startDate: Date()
        )
        try context.save()

        Account.repairDuplicateAccounts(in: context)
        // 被物理删除的行若在 async 测试函数末尾释放，会踩中模拟器测试宿主的系统层重复释放（见 CoreDataTestSupport.retain）
        CoreDataTestSupport.retain(freshSeed)

        XCTAssertFalse(accountExists(freshSeedID), "重装 / 新设备首启多种出来的原封种子行：并给原来的账户")
        XCTAssertEqual(posted.account?.id, older.id, "记在它名下的账跟着改挂")
        XCTAssertEqual(budget.accountId, older.id, "预算的账户引用跟着改挂")
    }

    func test_repair_mergesTwoUntouchedSeedRows_keepingTheEarliest() throws {
        let first = seedRow(createdDaysAgo: 30)
        let second = seedRow(createdDaysAgo: 1)
        let secondID = second.id
        try context.save()

        Account.repairDuplicateAccounts(in: context)
        CoreDataTestSupport.retain(second)   // 理由同上：物理删除的行不在测试函数末尾释放

        XCTAssertTrue(accountExists(first.id), "两台设备各种了一份默认账户：保留最早的那一行")
        XCTAssertFalse(accountExists(secondID))
    }
}
