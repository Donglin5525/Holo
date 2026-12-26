//
//  FinanceLedgerRoundTripRegressionTests.swift
//  HoloTests
//
//  账本搬家往返回归（2026-12-27 夜测修复配套；任务书 docs/finance/plans/2026-12-27-账本搬家夜测Prompt.md）
//
//  覆盖夜测里实证的「钱会算错 / 丢」问题在修复后不再复发：
//  - 退款行导回仍是退款（指回原消费、保留原 id），不再退化成收入
//  - 转账两腿 + 手续费归属导回仍在（不进统计、进余额），不再整笔消失
//  - 同分钟两笔同额真消费都能导回，不再被去重吃掉
//  - 同一文件重导幂等（含分期），不再翻倍；预览「导入 N 条」= 实际新增
//  - 不带身份列的旧 10 列文件：分期重导也不再翻倍（指纹同源）
//  - 分期每期按分取整、末期吸收尾差，整组总额不再差 1 分
//  另含撤回三处收尾：手工退款拦撤回 / 全删批次仍能清理 / 父分类有存活子分类时不删。
//
//  通道：hosted XCTest 直调真实链路（写测试宿主 App 库——模拟器本地，无 iCloud 账号，不触 CloudKit）。
//  隔离：只用 2019 年的日期窗口 + 「往返」前缀的账户/分类/备注，测试前后删掉自己建的对象，不碰别人的数据。
//

import XCTest
import CoreData
@testable import Holo

private typealias Category = Holo.Category

@MainActor
final class FinanceLedgerRoundTripRegressionTests: XCTestCase {

    private var repo: FinanceRepository { FinanceRepository.shared }
    private var ctx: NSManagedObjectContext { CoreDataStack.shared.viewContext }

    private let accountAName = "往返·甲"
    private let accountBName = "往返·乙"
    private let parentName = "往返分类"
    private let childName = "往返子类"

    override func setUp() async throws {
        await CoreDataStack.shared.waitUntilReady()
        XCTAssertTrue(CoreDataStack.shared.isReady, "持久库未就绪")
        try purgeOwnData()
    }

    override func tearDown() async throws {
        try purgeOwnData()
    }

    // MARK: - 样本与工具

    private func date(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 12, _ mm: Int = 0, _ ss: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: ss))!
    }

    /// 源账本：1000 消费 + 100/200 两次退款 + 同分钟两笔 30 + 转账 2000（手续费 2）+ 1000 元 3 期分期
    /// 只存值不存托管对象：源账随后会被物理删掉，握着死对象再读 `.id` 会闪退（红线陷阱 3）
    private struct Source {
        var bigId: UUID
        var refundIds: [UUID]
        var transferGroupId: UUID
        var installmentGroupId: UUID
    }

    private func makeSourceLedger() async throws -> Source {
        let a = try repo.addAccount(name: accountAName, type: .card, initialBalance: 0)
        let b = try repo.addAccount(name: accountBName, type: .digital, initialBalance: 0)
        let parent = Category.create(in: ctx, name: parentName, icon: "cat_other_exp", color: "#64748B", type: "expense")
        let child = Category.create(in: ctx, name: childName, icon: "cat_other_exp", color: "#64748B", type: "expense", parentId: parent.id)
        try ctx.save()

        // remark = 记一笔里的「备注」栏（与「名称」note 是两个字段）——2026-12-27 无头界面走查实抓：此前导出只带名称不带备注
        let big = try await repo.addTransaction(amount: 1000, type: .expense, category: child, account: a,
                                                 date: date(2019, 3, 5, 12, 30, 45), note: "往返·买耳机",
                                                 remark: "往返·补充备注，含逗号与\"引号\"")
        let r1 = try await repo.addRefundTransaction(original: big, amount: 100, date: date(2019, 3, 6, 9, 0), remark: "退①")
        let r2 = try await repo.addRefundTransaction(original: big, amount: 200, date: date(2019, 3, 7, 9, 0), remark: "退②")
        _ = try await repo.addTransaction(amount: 30, type: .expense, category: child, account: b, date: date(2019, 3, 8, 8, 0), note: "往返·地铁")
        _ = try await repo.addTransaction(amount: 30, type: .expense, category: child, account: b, date: date(2019, 3, 8, 8, 0), note: "往返·地铁")
        let transfer = try repo.createTransfer(from: a, to: b, amount: 2000, fee: 2, date: date(2019, 3, 9, 20, 0), note: "往返·转账")
        let inst = try await repo.addInstallmentTransactions(totalAmount: 1000, feePerPeriod: 0, periods: 3, type: .expense, category: child, account: a,
                                                             startDate: date(2019, 3, 10, 10, 0), note: "往返·分期")
        return Source(bigId: big.id, refundIds: [r1.id, r2.id], transferGroupId: transfer.groupId, installmentGroupId: inst[0].installmentGroupId!)
    }

    /// 删掉本测试自己建的对象（只动「往返」前缀与 2019 年窗口里的），不碰别人的数据
    private func purgeOwnData() throws {
        let all = try ctx.fetch(Transaction.fetchRequest())
        for tx in all where tx.note?.hasPrefix("往返") == true || tx.account?.name.hasPrefix("往返·") == true {
            ctx.delete(tx)
        }
        for cat in try ctx.fetch(Category.fetchRequest()) where cat.name == parentName || cat.name == childName {
            ctx.delete(cat)
        }
        for acc in try ctx.fetch(Account.fetchRequest()) where acc.name == accountAName || acc.name == accountBName {
            ctx.delete(acc)
        }
        try ctx.save()
        ImportBatchRecordService.removeAll()
    }

    /// 把源账本的交易物理删掉（账户/分类留着，模拟「空白设备」上还没有这些账）
    private func removeSourceTransactions() throws {
        for tx in try ctx.fetch(Transaction.fetchRequest()) where tx.note?.hasPrefix("往返") == true || tx.account?.name.hasPrefix("往返·") == true {
            ctx.delete(tx)
        }
        try ctx.save()
    }

    private func ownTransactions() -> [Transaction] {
        ((try? ctx.fetch(Transaction.fetchRequest())) ?? []).filter {
            $0.deletedAt == nil && ($0.note?.hasPrefix("往返") == true || $0.account?.name.hasPrefix("往返·") == true)
        }
    }

    @discardableResult
    private func exportToFile() async throws -> URL {
        let text = try await DataExportService.shared.exportToCSV(dateRange: date(2019, 3, 1) ... date(2019, 6, 1))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("roundtrip_\(UUID().uuidString).csv")
        try ("\u{FEFF}" + text).data(using: .utf8)!.write(to: url)
        return url
    }

    private func importFile(_ url: URL, policy: ImportDuplicatePolicy = .skipDuplicates) async throws -> BatchImportResult {
        let summary = try DataImportService.shared.scanCSV(url: url)
        return await repo.streamImportTransactions(
            url: url,
            fieldMapping: summary.fieldMapping,
            detectedTemplate: summary.detectedTemplate,
            headers: summary.headers,
            expectedTotalRows: summary.totalRows,
            duplicatePolicy: policy,
            billInfo: summary.billInfo,
            installmentAssignments: summary.installmentInfo?.assignments ?? [:]
        ) { _, _ in }
    }

    /// 用户真实路径：预览（算按钮上的「导入 N 条」）→ 确认导入
    private func runUserFlow(_ url: URL) async throws -> (previewCount: Int, buttonText: String, result: BatchImportResult) {
        let box = LedgerResultBoxForRoundTrip()
        let vm = ImportPreviewViewModel(fileURL: url, onComplete: { box.result = $0 }, dismiss: {})
        vm.performScan()
        for _ in 0..<600 where vm.scanSummary == nil || vm.isParsing { try await Task.sleep(nanoseconds: 50_000_000) }
        try await Task.sleep(nanoseconds: 600_000_000)
        let previewCount = vm.effectiveImportCount
        let buttonText = vm.importButtonText
        vm.performImport()
        for _ in 0..<7_200 where box.result == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        return (previewCount, buttonText, try XCTUnwrap(box.result))
    }

    private func account(_ name: String) -> Account? {
        try? ctx.fetch(Account.fetchRequest()).first { $0.name == name && $0.deletedAt == nil }
    }

    private func statsExpenseIncome() async throws -> (expense: Decimal, income: Decimal) {
        let txs = try await repo.getStatisticsTransactions(from: date(2019, 1, 1), to: date(2020, 1, 1))
        let totals = txs.filter { $0.note?.hasPrefix("往返") == true || $0.account?.name.hasPrefix("往返·") == true }.statisticsTotals()
        return (expense: totals.0, income: totals.1)
    }

    // MARK: - 往返

    func testRefundTransferAndIdenticalRowsSurviveRoundTrip() async throws {
        let source = try await makeSourceLedger()
        let url = try await exportToFile()
        try removeSourceTransactions()
        XCTAssertEqual(ownTransactions().count, 0, "源账应已清空")

        let result = try await importFile(url)
        XCTAssertEqual(result.successCount, 9, "9 行：1 消费 + 2 退款 + 2 同额 + 1 转账 + 3 分期")
        XCTAssertEqual(result.failedItems.count, 0, "\(result.failedItems)")
        XCTAssertEqual(result.refundLinkedCount, 2, "两笔退款应关联到原消费")
        XCTAssertEqual(result.refundUnmatchedCount, 0)
        XCTAssertEqual(result.skippedDuplicateCount, 0)

        let rows = ownTransactions()
        XCTAssertEqual(rows.count, 11, "9 行落库为 11 笔（转账一行 = 转出 + 转入两条腿，手续费另算一笔）")
        // 每一笔都要归属本批次——转账三条腿是后台建的，漏打标记撤回时就撤不掉（2026-12-27 夜测重跑实抓）
        XCTAssertTrue(rows.allSatisfy { $0.importBatchId == result.batchId },
                      "导入建的每一笔（含转账三条腿）都要归属本批次：\(rows.filter { $0.importBatchId != result.batchId }.map(\.note))")

        // 退款：仍是退款，指回原消费，id 保留
        let big = try XCTUnwrap(rows.first { $0.note == "往返·买耳机" && $0.transactionType == .expense && !$0.isRefund && !$0.isTransfer })
        XCTAssertEqual(big.id, source.bigId, "交易 id 原样保留")
        XCTAssertEqual(big.remark, "往返·补充备注，含逗号与\"引号\"", "记一笔「备注」栏原文要跟着回来")
        let refunds = rows.filter { $0.isRefund }
        XCTAssertEqual(refunds.count, 2, "退款不能变成收入")
        XCTAssertEqual(Set(refunds.map(\.id)), Set(source.refundIds))
        XCTAssertTrue(refunds.allSatisfy { $0.refundOfTransactionId == big.id })
        XCTAssertEqual(refunds.reduce(Decimal(0)) { $0 + $1.amountAsDecimal }, 300)
        XCTAssertEqual(Set(refunds.compactMap(\.remark)), ["退①", "退②"], "退款笔的备注也要跟着回来")

        // 同分钟两笔 30 都在
        XCTAssertEqual(rows.filter { $0.note == "往返·地铁" && !$0.isRefund && !$0.isTransfer }.count, 2, "两笔同额真消费不能被吃掉")

        // 转账：两腿同组、对账标记、手续费归属
        let outLeg = try XCTUnwrap(rows.first { $0.isTransferOut })
        let inLeg = try XCTUnwrap(rows.first { $0.isTransferIn })
        XCTAssertEqual(outLeg.transferGroupId, inLeg.transferGroupId)
        XCTAssertTrue(outLeg.isReconciliationAdjustment && inLeg.isReconciliationAdjustment)
        XCTAssertEqual(outLeg.account?.name, accountAName)
        XCTAssertEqual(inLeg.account?.name, accountBName)
        let fee = try XCTUnwrap(rows.first { $0.isTransferFee })
        XCTAssertEqual(fee.transferFeeOfGroupId, outLeg.transferGroupId)
        XCTAssertEqual(fee.amountAsDecimal, 2)

        // 统计口径：支出 1000 − 300 + 60 + 2 + 1000 = 1762，收入 0（退款不是收入、转账不进统计）
        let stats = try await statsExpenseIncome()
        XCTAssertEqual(stats.expense, 1762, "退款应冲减支出，转账不进统计")
        XCTAssertEqual(stats.income, 0, "退款不能算成收入")

        // 余额：甲 = −1000 + 300 − 2000 − 2 − 1000；乙 = −60 + 2000
        XCTAssertEqual(repo.getAccountBalance(try XCTUnwrap(account(accountAName))), -3702)
        XCTAssertEqual(repo.getAccountBalance(try XCTUnwrap(account(accountBName))), 1940)

        // 分期：三期同组且沿用原组 id，金额 333.33 / 333.33 / 333.34
        let installments = rows.filter { $0.installmentGroupId != nil }.sorted { $0.installmentIndex < $1.installmentIndex }
        XCTAssertEqual(installments.map(\.installmentIndex), [1, 2, 3])
        XCTAssertEqual(Set(installments.map(\.installmentGroupId!)), [source.installmentGroupId], "分期组 id 沿用原组")
        XCTAssertEqual(installments.map { $0.amountAsDecimal }, [Decimal(string: "333.33")!, Decimal(string: "333.33")!, Decimal(string: "333.34")!])
        XCTAssertEqual(installments.reduce(Decimal(0)) { $0 + $1.amountAsDecimal }, 1000, "分期总额不能再差 1 分")

        // 时间精确到秒
        let timeString = DateFormatter.localizedString(from: big.date, dateStyle: .none, timeStyle: .medium)
        XCTAssertTrue(timeString.contains(":30:45") || timeString.contains("30:45"), "秒应保留：\(timeString)")
    }

    /// 撤回往返导入：连转账三条腿一起清掉，账户余额归零，撤回后还能重导
    func testUndoRemovesEveryImportedRowIncludingTransferLegs() async throws {
        _ = try await makeSourceLedger()
        let url = try await exportToFile()
        try removeSourceTransactions()
        let result = try await importFile(url)
        XCTAssertEqual(ownTransactions().count, 11)

        let undo = try await repo.undoImportBatch(batchId: result.batchId!)
        XCTAssertEqual(undo.deletedTransactions, 11, "撤回必须带走全部 11 笔（转账三条腿也在内）")
        XCTAssertEqual(ownTransactions().count, 0)
        XCTAssertEqual(repo.getAccountBalance(try XCTUnwrap(account(accountAName))), 0)
        XCTAssertEqual(repo.getAccountBalance(try XCTUnwrap(account(accountBName))), 0)

        let again = try await importFile(url)
        XCTAssertEqual(again.successCount, 9, "撤回后重导应能原样导回")
        XCTAssertEqual(ownTransactions().count, 11)
    }

    func testReimportIsIdempotentAndPreviewMatchesActual() async throws {
        _ = try await makeSourceLedger()
        let url = try await exportToFile()
        try removeSourceTransactions()

        let first = try await runUserFlow(url)
        XCTAssertEqual(first.previewCount, 9, "首次导入预览应显示 9 条")
        XCTAssertEqual(first.result.successCount, 9, "预览数字 = 实际新增")

        let second = try await runUserFlow(url)
        XCTAssertEqual(second.previewCount, 0, "重导时预览应显示 0 条（库里已全部存在）")
        XCTAssertEqual(second.buttonText, "导入 0 条")
        XCTAssertEqual(second.result.successCount, 0, "同一文件重导不得再记一笔（分期也不行）")
        XCTAssertEqual(second.result.skippedDuplicateCount, 9)
        XCTAssertEqual(ownTransactions().count, 11, "库内笔数不变")
    }

    func testLegacyTenColumnFileStillImportsAndInstallmentReimportDoesNotDouble() async throws {
        _ = try await makeSourceLedger()
        try removeSourceTransactions()
        let legacy = """
        日期,时间,类型,金额,一级分类,二级分类,账户,备注,标签,分期
        2019/07/01,10:00:00,支出,333.33,往返分类,往返子类,往返·甲,往返·旧格式分期,,1/3
        2019/08/01,10:00:00,支出,333.33,往返分类,往返子类,往返·甲,往返·旧格式分期,,2/3
        2019/09/01,10:00:00,支出,333.34,往返分类,往返子类,往返·甲,往返·旧格式分期,,3/3
        2019/07/02,10:00:00,支出,10.00,往返分类,往返子类,往返·甲,往返·旧格式普通,,,
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("legacy_\(UUID().uuidString).csv")
        try ("\u{FEFF}" + legacy).data(using: .utf8)!.write(to: url)

        let summary = try DataImportService.shared.scanCSV(url: url)
        XCTAssertEqual(summary.detectedTemplate, .holo, "10 列文件仍识别为 HOLO 格式")
        XCTAssertNil(summary.transactionIds, "无身份列 = 旧格式，走指纹路径")

        let first = try await importFile(url)
        XCTAssertEqual(first.successCount, 4, "旧格式首次导入照常")
        XCTAssertEqual(first.failedItems.count, 0)
        let second = try await importFile(url)
        XCTAssertEqual(second.successCount, 0, "旧格式重导：分期三期不得再记一遍（指纹同源）")
        XCTAssertEqual(second.skippedDuplicateCount, 4)
        XCTAssertEqual(ownTransactions().filter { $0.note == "往返·旧格式分期" }.count, 3)
    }

    func testInstallmentAmountsAreCentExact() async throws {
        _ = try await makeSourceLedger()
        let inst = ownTransactions().filter { $0.note == "往返·分期" }.sorted { $0.installmentIndex < $1.installmentIndex }
        XCTAssertEqual(inst.map { $0.amountAsDecimal }, [Decimal(string: "333.33")!, Decimal(string: "333.33")!, Decimal(string: "333.34")!])
        XCTAssertEqual(inst.reduce(Decimal(0)) { $0 + $1.amountAsDecimal }, 1000)
        XCTAssertEqual(InstallmentAmounts.perPeriodBase(totalAmount: 100, periods: 3), Decimal(string: "33.33")!)
        XCTAssertEqual(InstallmentAmounts.perPeriodBase(totalAmount: 1000, periods: 4), 250)
    }

    /// 带「小票」列导出时（ZIP 内的数据文件）每行多一列，转账行必须跟着让位——
    /// 2026-12-27 修复首版在这里少了一个空位，整行错位，转账被导成了一笔普通支出
    func testTransferRowStaysAlignedWhenReceiptColumnPresent() async throws {
        _ = try await makeSourceLedger()
        let range = date(2019, 3, 1) ... date(2019, 6, 1)
        let plan = try await DataExportService.shared.makeReceiptPlan(dateRange: range)
        let text = try await DataExportService.shared.exportToCSV(dateRange: range, receiptPlan: plan)
        let lines = text.split(separator: "\n").map(String.init)
        let header = lines[0].split(separator: ",").map(String.init)
        XCTAssertEqual(header.count, 17, "带小票列 17 列：\(header)")
        XCTAssertEqual(header[10], "小票")
        XCTAssertEqual(header[13], "转入账户")
        let transferRow = try XCTUnwrap(lines.map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }.first { $0.count > 2 && $0[2] == "转账支出" })
        XCTAssertEqual(transferRow.count, 17, "转账行列数必须与表头一致：\(transferRow)")
        XCTAssertEqual(transferRow[6], accountAName, "账户列 = 转出账户")
        XCTAssertEqual(transferRow[10], "", "小票列让位")
        XCTAssertNotNil(UUID(uuidString: transferRow[11]), "交易ID 列：\(transferRow[11])")
        XCTAssertEqual(transferRow[13], accountBName, "转入账户列：\(transferRow[13])")
        XCTAssertEqual(transferRow[14], "2.00", "手续费列：\(transferRow[14])")

        // 整份带小票列的文件导回：转账仍是转账，不会多出一笔 2000 的普通支出
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("roundtrip_receipt_\(UUID().uuidString).csv")
        try ("\u{FEFF}" + text).data(using: .utf8)!.write(to: url)
        try removeSourceTransactions()
        let result = try await importFile(url)
        XCTAssertEqual(result.failedItems.count, 0, "\(result.failedItems)")
        let rows = ownTransactions()
        XCTAssertEqual(rows.filter { $0.isTransferOut }.count, 1)
        XCTAssertEqual(rows.filter { $0.isTransferIn }.count, 1)
        XCTAssertEqual(rows.filter { $0.isTransferFee }.count, 1)
        XCTAssertEqual(rows.filter { $0.amountAsDecimal == 2000 && !$0.isTransfer }.count, 0, "不能把转账当成普通支出记一笔")
        XCTAssertEqual(rows.count, 11)
    }

    // MARK: - 撤回收尾

    func testUndoIsBlockedWhenUserAddedManualRefundAfterImport() async throws {
        _ = try await makeSourceLedger()
        let url = try await exportToFile()
        try removeSourceTransactions()
        let result = try await importFile(url)
        let big = try XCTUnwrap(ownTransactions().first { $0.note == "往返·买耳机" && !$0.isRefund })
        _ = try await repo.addRefundTransaction(original: big, amount: 50, date: date(2019, 3, 20, 9, 0), remark: "退·手工")

        do {
            _ = try await repo.undoImportBatch(batchId: result.batchId!)
            XCTFail("导入后手工记了退款，撤回应被拦住")
        } catch let error as UndoBatchError {
            XCTAssertTrue("\(error)".contains("1"), "应提示 1 条需先手工处理：\(error)")
        }
        XCTAssertEqual(ownTransactions().filter { $0.deletedAt == nil }.count, 12, "被拦住时一行都不能少（11 + 手工退款）")
    }

    func testUndoCleansUpAfterUserDeletedEveryImportedRow() async throws {
        _ = try await makeSourceLedger()
        let url = try await exportToFile()
        // 把源分类删掉，让导入自己建分类——这样「全删过的批次」才有东西要清理
        for cat in try ctx.fetch(Category.fetchRequest()) where cat.name == parentName || cat.name == childName { ctx.delete(cat) }
        try ctx.save()
        try removeSourceTransactions()
        let result = try await importFile(url)
        let imported = try ctx.fetch(Transaction.fetchRequest()).filter { $0.importBatchId == result.batchId && $0.deletedAt == nil }
        XCTAssertFalse(imported.isEmpty)
        for tx in imported { try await repo.deleteTransaction(tx) }

        do {
            let undo = try await repo.undoImportBatch(batchId: result.batchId!)
            XCTAssertEqual(undo.deletedTransactions, 0)
        } catch {
            XCTFail("整批账单全删过后再撤回不应报「找不到批次」：\(error)")
        }
        XCTAssertEqual(try ctx.fetch(Category.fetchRequest()).filter { $0.name == parentName || $0.name == childName }.count, 0,
                       "自动建的分类应随撤回清掉")
        XCTAssertEqual(ImportBatchRecordService.recentWithin24h().count, 0)
    }

    func testUndoKeepsParentCategoryWhenChildStillHasUserTransactions() async throws {
        _ = try await makeSourceLedger()
        let url = try await exportToFile()
        for cat in try ctx.fetch(Category.fetchRequest()) where cat.name == parentName || cat.name == childName { ctx.delete(cat) }
        try ctx.save()
        try removeSourceTransactions()
        let result = try await importFile(url)
        let child = try XCTUnwrap(try ctx.fetch(Category.fetchRequest()).first { $0.name == childName && $0.deletedAt == nil })
        XCTAssertEqual(child.importBatchId, result.batchId, "子分类应是本次导入建的")
        _ = try await repo.addTransaction(amount: 12, type: .expense, category: child, account: try XCTUnwrap(account(accountAName)),
                                          date: date(2019, 10, 1, 10, 0), note: "往返·撤回前手工加的")

        _ = try await repo.undoImportBatch(batchId: result.batchId!)

        let manual = try XCTUnwrap(ownTransactions().first { $0.note == "往返·撤回前手工加的" })
        XCTAssertNil(manual.deletedAt, "手工账不能被撤回误伤")
        XCTAssertNotNil(manual.category, "手工账的分类不能被删空")
        let parent = try XCTUnwrap(try ctx.fetch(Category.fetchRequest()).first { $0.name == parentName && $0.deletedAt == nil })
        XCTAssertEqual(manual.category?.parentId, parent.id, "父分类必须随存活的子分类一起留下")
    }
}

private final class LedgerResultBoxForRoundTrip {
    var result: BatchImportResult?
}
