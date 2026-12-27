//
//  FinanceLedgerBackupRoundTripTests.swift
//  HoloTests
//
//  JSON 往返回归（2026-12-27 账本搬家第二批：让导出的 JSON 真正能导回）
//
//  覆盖第一批 CSV 修复后「仍带不走」的东西在 JSON 备份里都能原样回来：
//  - 账户期初余额 / 类型 / 图标颜色 / 备注 / 信用卡参数（CSV 不带期初，换机后余额对不上）
//  - 自建分类的图标颜色（CSV 导回只给默认样式）
//  - 小票图片（随「包含小票图片」压缩包回来并挂回原账）
//  - 退款 / 转账三条腿 / 分期 / 预算项目挂靠 / 标签 / 账单来源标记；金额不丢「分」
//  - 同一份备份重导幂等；预览页数字 = 实际导入；整批可撤回
//  - 空白设备规则：同名空账户按备份更新、已有账目的同名账户保持本机设置、预置分类样式按备份换
//  - 旧版（1.1）备份：如实提示缺关系，金额仍精确
//  - CSV + 小票压缩包导入同样恢复小票
//
//  通道：hosted XCTest 直调真实链路（模拟器本地库，无 iCloud 账号，不触 CloudKit）。
//  隔离：只用 2019 年的日期窗口 + 「备份」前缀，测试前后删掉自己建的对象，不碰别人的数据。
//

import XCTest
import CoreData
import UIKit
@testable import Holo

private typealias Category = Holo.Category

private final class LedgerResultBoxForBackup {
    var result: BatchImportResult?
}

@MainActor
final class FinanceLedgerBackupRoundTripTests: XCTestCase {

    private var repo: FinanceRepository { FinanceRepository.shared }
    private var ctx: NSManagedObjectContext { CoreDataStack.shared.viewContext }

    private let accountAName = "备份·甲"
    private let accountBName = "备份·乙"
    private let accountCName = "备份·丙"
    private let parentName = "备份分类"
    private let childName = "备份子类"
    private let incomeParentName = "备份收入"
    private let incomeChildName = "备份工资"
    private let projectName = "备份·项目"

    override func setUp() async throws {
        await CoreDataStack.shared.waitUntilReady()
        XCTAssertTrue(CoreDataStack.shared.isReady, "持久库未就绪")
        try purgeOwnData()
    }

    override func tearDown() async throws {
        try purgeOwnData()
    }

    // MARK: - 样本与工具

    /// 精确到分的金额字面量（不经二进制浮点）
    private func dec(_ text: String) -> Decimal { Decimal(string: text)! }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 12, _ mm: Int = 0, _ ss: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: ss))!
    }

    private func makeImageData() throws -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30))
        let image = renderer.image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        return try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
    }

    /// 源账本（只存值不存托管对象：源账随后会被物理删掉）
    private struct Source {
        var accountAId: UUID
        var accountBId: UUID
        var accountCId: UUID
        var parentCategoryId: UUID
        var childCategoryId: UUID
        var incomeParentId: UUID
        var incomeChildId: UUID
        var projectId: UUID
        var bigId: UUID
        var incomeId: UUID
        var refundIds: [UUID]
        var transferGroupId: UUID
        var installmentGroupId: UUID
    }

    /// 甲（借记卡，有账目）· 乙（数字钱包）· 丙（信用卡，期初 777、带账单日 / 还款日 / 额度，没有任何账目）；
    /// 自建支出 / 收入分类各一组；一笔挂预算项目；账目 = 1000 消费（带标签 + 小票）+ 100/200 两次退款 + 1234.56 精度样本
    /// + 两次 30 + 转账 2000（手续费 2）+ 1000 元 3 期分期 + 500 收入
    private func makeSourceLedger() async throws -> Source {
        let a = try repo.addAccount(name: accountAName, type: .card, icon: "creditcard.fill", color: "#111111",
                                    initialBalance: 0, notes: "备份·甲备注")
        let b = try repo.addAccount(name: accountBName, type: .digital, initialBalance: 0)
        let c = try repo.addAccount(name: accountCName, type: .creditCard, icon: "creditcard", color: "#ABCDEF",
                                    initialBalance: 777, notes: "备份·丙备注",
                                    billingDay: 5, dueDay: 25, creditLimit: 20000)
        let parent = Category.create(in: ctx, name: parentName, icon: "fork.knife", color: "#123456", type: "expense")
        let child = Category.create(in: ctx, name: childName, icon: "cup.and.saucer.fill", color: "#654321", type: "expense", parentId: parent.id)
        let incomeParent = Category.create(in: ctx, name: incomeParentName, icon: "banknote", color: "#0F0F0F", type: "income")
        let incomeChild = Category.create(in: ctx, name: incomeChildName, icon: "banknote.fill", color: "#0A0A0A", type: "income", parentId: incomeParent.id)
        let project = try FinanceProjectRepository.shared.create(
            name: projectName, icon: "flag.fill", color: "#222222", note: "备份·项目备注",
            startDate: date(2019, 1, 1), endDate: date(2019, 12, 31), budgetAmount: 3000
        )
        try ctx.save()

        let big = try await repo.addTransaction(
            amount: 1000, type: .expense, category: child, account: a,
            date: date(2019, 3, 5, 12, 30, 45), note: "备份·买耳机",
            remark: "备份·补充备注，含逗号与\"引号\"", tags: ["备份标签"], financeProject: project
        )
        _ = try await repo.attachReceipt(to: big, imageData: try makeImageData(), source: .camera)
        let r1 = try await repo.addRefundTransaction(original: big, amount: 100, date: date(2019, 3, 6, 9, 0), remark: "退①")
        let r2 = try await repo.addRefundTransaction(original: big, amount: 200, date: date(2019, 3, 7, 9, 0), remark: "退②")
        _ = try await repo.addTransaction(amount: dec("1234.56"), type: .expense, category: child, account: a,
                                          date: date(2019, 3, 8, 7, 0), note: "备份·精度")
        _ = try await repo.addTransaction(amount: 30, type: .expense, category: child, account: b, date: date(2019, 3, 8, 8, 0), note: "备份·地铁")
        _ = try await repo.addTransaction(amount: 30, type: .expense, category: child, account: b, date: date(2019, 3, 8, 8, 0), note: "备份·地铁")
        let transfer = try repo.createTransfer(from: a, to: b, amount: 2000, fee: 2, date: date(2019, 3, 9, 20, 0), note: "备份·转账")
        let inst = try await repo.addInstallmentTransactions(
            totalAmount: 1000, feePerPeriod: 0, periods: 3, type: .expense, category: child, account: a,
            startDate: date(2019, 3, 10, 10, 0), note: "备份·分期"
        )
        let income = try await repo.addTransaction(
            amount: 500, type: .income, category: incomeChild, account: a, date: date(2019, 3, 11, 9, 0), note: "备份·工资"
        )
        return Source(
            accountAId: a.id, accountBId: b.id, accountCId: c.id,
            parentCategoryId: parent.id, childCategoryId: child.id,
            incomeParentId: incomeParent.id, incomeChildId: incomeChild.id,
            projectId: project.id, bigId: big.id, incomeId: income.id,
            refundIds: [r1.id, r2.id], transferGroupId: transfer.groupId,
            installmentGroupId: inst[0].installmentGroupId!
        )
    }

    /// 导入在后台上下文里写，测试宿主的 viewContext 不会自动合并：读之前强制刷新，否则拿到的是导入前的旧值
    private func ownAccountObjects() throws -> [Account] {
        let request = Account.fetchRequest()
        request.shouldRefreshRefetchedObjects = true
        return try ctx.fetch(request).filter { $0.name.hasPrefix("备份·") }
    }

    /// 删掉本测试自己建的对象（「备份」前缀），不碰别人的数据
    private func purgeOwnData() throws {
        for tx in try ctx.fetch(Transaction.fetchRequest()) {
            if tx.note?.hasPrefix("备份") == true || tx.account?.name.hasPrefix("备份·") == true
                || tx.remark == "退①" || tx.remark == "退②" {
                ctx.delete(tx)
            }
        }
        for cat in try ctx.fetch(Category.fetchRequest())
        where [parentName, childName, incomeParentName, incomeChildName].contains(cat.name) {
            ctx.delete(cat)
        }
        for acc in try ownAccountObjects() { ctx.delete(acc) }
        for project in try ctx.fetch(FinanceProject.fetchRequest()) where project.name == projectName {
            ctx.delete(project)
        }
        try ctx.save()
        ImportBatchRecordService.removeAll()
    }

    /// 「新设备」状态：账目全部物理删掉；乙、自建分类、项目整份删掉（新设备上没有）；
    /// 甲 = 本机已经在用的同名账户（留一笔本机手记、期初改成 55、图标改过）→ 应复用、保持本机设置；
    /// 丙 = 同名但**另一个 id**、没有任何账目、期初 0、默认图标（新设备预置账户的样子——预置账户每台设备 id 不同，
    ///      所以要先删掉再重建一个同名的）→ 应按备份更新
    private func makeTargetState() async throws {
        for tx in try ctx.fetch(Transaction.fetchRequest()) {
            if tx.note?.hasPrefix("备份") == true || tx.account?.name.hasPrefix("备份·") == true
                || tx.remark == "退①" || tx.remark == "退②" {
                ctx.delete(tx)
            }
        }
        for acc in try ownAccountObjects() where acc.name == accountBName || acc.name == accountCName { ctx.delete(acc) }
        for cat in try ctx.fetch(Category.fetchRequest())
        where [parentName, childName, incomeParentName, incomeChildName].contains(cat.name) {
            ctx.delete(cat)
        }
        for project in try ctx.fetch(FinanceProject.fetchRequest()) where project.name == projectName {
            ctx.delete(project)
        }
        try ctx.save()

        let a = try XCTUnwrap(ownAccountObjects().first { $0.name == accountAName })
        a.initialBalance = 55
        a.customIcon = "hare.fill"
        _ = try repo.addAccount(name: accountCName, type: .cash, initialBalance: 0)
        try ctx.save()

        let defaultExpense = try XCTUnwrap(
            try ctx.fetch(Category.fetchRequest())
                .first { $0.type == "expense" && $0.parentId != nil && $0.deletedAt == nil }
        )
        _ = try await repo.addTransaction(amount: 7, type: .expense, category: defaultExpense, account: a,
                                          date: date(2019, 2, 1, 8, 0), note: "备份·本机已有")
    }

    private func ownTransactions() -> [Transaction] {
        ((try? ctx.fetch(Transaction.fetchRequest())) ?? []).filter {
            $0.deletedAt == nil && ($0.note?.hasPrefix("备份") == true || $0.account?.name.hasPrefix("备份·") == true
                                    || $0.remark == "退①" || $0.remark == "退②")
        }
    }

    private func account(_ name: String) -> Account? {
        try? ownAccountObjects().first { $0.name == name && $0.deletedAt == nil }
    }

    private func statsExpenseIncome() async throws -> (expense: Decimal, income: Decimal) {
        let txs = try await repo.getStatisticsTransactions(from: date(2019, 1, 1), to: date(2020, 1, 1))
        return txs.filter {
            $0.note?.hasPrefix("备份") == true || $0.account?.name.hasPrefix("备份·") == true
                || $0.remark == "退①" || $0.remark == "退②"
        }.statisticsTotals()
    }

    /// 导出「包含小票图片」的 JSON 备份（真实产物：ZIP = HOLO_日期.json + receipts/），再按用户路径解包
    private func exportBackupArchive() async throws -> (archive: URL, dataFile: URL, receiptsDirectory: URL?) {
        let archive = try await DataExportService.shared.generateExportFile(
            format: .json, dateRange: date(2019, 1, 1) ... date(2020, 1, 1), includeReceipts: true
        )
        XCTAssertEqual(archive.pathExtension, "zip", "含小票的导出产物应是压缩包")
        let dataFile = try BillArchiveExtractor.extract(archiveURL: archive)
        XCTAssertEqual(dataFile.pathExtension, "json")
        XCTAssertTrue(dataFile.lastPathComponent.hasPrefix("HOLO_"), "解包后沿用原文件名：\(dataFile.lastPathComponent)")
        return (archive, dataFile, BillArchiveExtractor.receiptImagesDirectory(for: dataFile))
    }

    /// 用户真实路径：预览（算「新建 / 更新 / 复用」与按钮上的「导入 N 条」）→ 确认导入
    private func runUserFlow(_ dataFile: URL) async throws -> (ImportPreviewViewModel, BatchImportResult) {
        let box = LedgerResultBoxForBackup()
        let vm = ImportPreviewViewModel(fileURL: dataFile, onComplete: { box.result = $0 }, dismiss: {})
        vm.performScan()
        for _ in 0..<600 where vm.scanSummary == nil || vm.isParsing { try await Task.sleep(nanoseconds: 50_000_000) }
        for _ in 0..<600 where vm.scanSummary?.backup != nil && vm.backupStructure == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        vm.performImport()
        for _ in 0..<7_200 where box.result == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        return (vm, try XCTUnwrap(box.result))
    }

    // MARK: - 往返

    func testBackupRoundTripRestoresBalancesStylesRelationsAndReceipts() async throws {
        let source = try await makeSourceLedger()
        let (_, dataFile, receiptsDirectory) = try await exportBackupArchive()
        let files = try FileManager.default.contentsOfDirectory(atPath: receiptsDirectory?.path ?? "/")
        XCTAssertEqual(files.count, 1, "压缩包里的小票应落到数据文件旁的 receipts/ 目录：\(files)")

        try await makeTargetState()
        XCTAssertEqual(ownTransactions().count, 1, "新设备上只剩本机手记的那一笔")

        let (vm, result) = try await runUserFlow(dataFile)

        // ---- 预览页数字 = 实际导入
        XCTAssertTrue(vm.isBackupImport)
        XCTAssertEqual(vm.scanSummary?.detectedTemplate, .holoBackup)
        XCTAssertEqual(vm.effectiveImportCount, 13, "13 笔：消费 + 2 退款 + 精度 + 2 同额 + 转账 3 腿 + 3 分期 + 收入")
        XCTAssertEqual(vm.importButtonText, "导入 13 条")
        let info = try XCTUnwrap(vm.scanSummary?.backup)
        XCTAssertFalse(info.isLegacy)
        XCTAssertEqual(info.receiptCount, 1)
        XCTAssertEqual(info.receiptImagesAvailable, 1)
        // 账户：乙新建；丙同名空账户按备份更新；甲已有账目 → 复用。本机其他账户都是「同 id 复用」
        XCTAssertEqual(info.accountsToCreate, 1)
        XCTAssertEqual(info.accountsToAdopt, 1)
        XCTAssertGreaterThanOrEqual(info.accountsToReuse, 1)
        // 分类：自建的 4 个新建（两个一级 + 两个二级），预置分类同名复用
        XCTAssertEqual(info.categoriesToCreate, 4)
        XCTAssertEqual(info.projectsToCreate, 1)

        // ---- 结果页
        XCTAssertEqual(result.successCount, 13, "\(result.failedItems)")
        XCTAssertEqual(result.failedItems.count, 0)
        XCTAssertEqual(result.refundLinkedCount, 2)
        XCTAssertEqual(result.refundUnmatchedCount, 0)
        XCTAssertEqual(result.skippedDuplicateCount, 0)
        XCTAssertEqual(result.newAccountsCount, 1, "只新建乙；丙是更新既有账户、甲是复用")
        XCTAssertEqual(result.receiptsRestoredCount, 1, "小票应随压缩包恢复")
        let resolution = try XCTUnwrap(vm.backupStructure)
        XCTAssertEqual(resolution.accountsToCreate, info.accountsToCreate)
        XCTAssertEqual(resolution.accountsToAdopt, info.accountsToAdopt)
        XCTAssertEqual(resolution.accountsToReuse, info.accountsToReuse)

        // ---- 账户
        let b = try XCTUnwrap(account(accountBName))
        XCTAssertEqual(b.id, source.accountBId, "新建账户沿用备份里的 id")
        XCTAssertEqual(b.type, "digital")
        let c = try XCTUnwrap(account(accountCName))
        XCTAssertEqual(c.initialBalance.decimalValue, 777, "同名空账户的期初余额应按备份更新（CSV 往返正是丢了它）")
        XCTAssertEqual(c.customIcon, "creditcard")
        XCTAssertEqual(c.color, "#ABCDEF")
        XCTAssertEqual(c.notes, "备份·丙备注")
        XCTAssertEqual(c.billingDay?.intValue, 5)
        XCTAssertEqual(c.dueDay?.intValue, 25)
        XCTAssertEqual(c.creditLimit?.decimalValue, 20000)
        let a = try XCTUnwrap(account(accountAName))
        XCTAssertEqual(a.id, source.accountAId)
        XCTAssertEqual(a.initialBalance.decimalValue, 55, "已有账目的同名账户保持本机期初余额")
        XCTAssertEqual(a.customIcon, "hare.fill", "已有账目的同名账户保持本机图标")

        // ---- 分类样式
        let child = try XCTUnwrap(try ctx.fetch(Category.fetchRequest()).first { $0.id == source.childCategoryId })
        XCTAssertEqual(child.icon, "cup.and.saucer.fill")
        XCTAssertEqual(child.color, "#654321")
        XCTAssertEqual(child.parentId, source.parentCategoryId, "二级仍挂在原来的上级下")
        let incomeChild = try XCTUnwrap(try ctx.fetch(Category.fetchRequest()).first { $0.id == source.incomeChildId })
        XCTAssertEqual(incomeChild.type, "income")
        XCTAssertEqual(incomeChild.icon, "banknote.fill")

        // ---- 交易与关系
        let rows = ownTransactions()
        XCTAssertEqual(rows.count, 14, "13 笔导入 + 1 笔本机手记")
        XCTAssertTrue(rows.filter { $0.note != "备份·本机已有" }.allSatisfy { $0.importBatchId == result.batchId },
                      "导入建的每一笔都要归属本批次（撤回用）")
        let big = try XCTUnwrap(rows.first { $0.id == source.bigId })
        XCTAssertEqual(big.id, source.bigId)
        XCTAssertEqual(big.remark, "备份·补充备注，含逗号与\"引号\"")
        XCTAssertEqual(big.tags, ["备份标签"])
        XCTAssertEqual(big.financeProjectId, source.projectId, "预算项目挂靠跟着回来")
        let project = try XCTUnwrap(try ctx.fetch(FinanceProject.fetchRequest()).first { $0.id == source.projectId })
        XCTAssertEqual(project.name, projectName)
        XCTAssertEqual(project.budgetAmount?.decimalValue, 3000)
        XCTAssertEqual(big.receiptAttachments.count, 1, "小票应挂回原账")
        XCTAssertFalse(big.receiptAttachments.compactMap(\.imageData).isEmpty)
        XCTAssertEqual(big.updatedAt, big.importOriginalUpdatedAt, "挂小票不能动交易的 updatedAt，否则撤回导入会被拦")

        let refunds = rows.filter { $0.isRefund }
        XCTAssertEqual(refunds.count, 2)
        XCTAssertEqual(Set(refunds.map(\.id)), Set(source.refundIds))
        XCTAssertTrue(refunds.allSatisfy { $0.refundOfTransactionId == big.id })
        let outLeg = try XCTUnwrap(rows.first { $0.isTransferOut })
        let inLeg = try XCTUnwrap(rows.first { $0.isTransferIn })
        XCTAssertEqual(outLeg.transferGroupId, source.transferGroupId)
        XCTAssertEqual(inLeg.transferGroupId, source.transferGroupId)
        XCTAssertTrue(outLeg.isReconciliationAdjustment && inLeg.isReconciliationAdjustment)
        XCTAssertEqual(outLeg.account?.name, accountAName)
        XCTAssertEqual(inLeg.account?.name, accountBName)
        let fee = try XCTUnwrap(rows.first { $0.isTransferFee })
        XCTAssertEqual(fee.transferFeeOfGroupId, source.transferGroupId)
        XCTAssertEqual(fee.amountAsDecimal, 2)
        XCTAssertEqual(rows.filter { $0.installmentGroupId == source.installmentGroupId }.count, 3, "分期三期同组")
        XCTAssertEqual(rows.first { $0.note == "备份·精度" }?.amountAsDecimal, dec("1234.56"), "金额不能丢「分」")
        XCTAssertEqual(rows.filter { $0.note == "备份·地铁" && !$0.isRefund }.count, 2)
        let income = try XCTUnwrap(rows.first { $0.id == source.incomeId })
        XCTAssertEqual(income.transactionType, .income)
        XCTAssertEqual(income.category?.id, source.incomeChildId)

        // ---- 统计口径：支出 1000 − 300 + 1234.56 + 60 + 2 + 1000 + 7（本机手记）= 3003.56；收入 500（转账不进统计）
        let stats = try await statsExpenseIncome()
        XCTAssertEqual(stats.expense, dec("3003.56"))
        XCTAssertEqual(stats.income, 500)
        // ---- 余额：甲 = 55 − 1000 + 300 + 500 − 1234.56 − 2000 − 2 − 1000 − 7；乙 = −60 + 2000；丙 = 777（期初随备份回来了）
        XCTAssertEqual(repo.getAccountBalance(a), dec("-4388.56"))
        XCTAssertEqual(repo.getAccountBalance(b), 1940)
        XCTAssertEqual(repo.getAccountBalance(c), 777)

        // ---- 同一份备份重导：幂等
        let again = try await repo.importBackup(try BackupImportService.load(from: dataFile), receiptImagesDirectory: receiptsDirectory) { _, _ in }
        XCTAssertEqual(again.successCount, 0)
        XCTAssertEqual(again.skippedDuplicateCount, 13, "\(again.failedItems)")
        XCTAssertEqual(again.receiptsRestoredCount, 0, "已存在的交易不再重复挂小票")
        XCTAssertEqual(ownTransactions().count, 14)
        XCTAssertEqual(big.receiptAttachments.count, 1)

        // ---- 撤回：导入的账全清、自动建的乙与自建分类清掉；本机的甲（含手记）与丙留着
        let undo = try await repo.undoImportBatch(batchId: try XCTUnwrap(result.batchId))
        XCTAssertEqual(undo.deletedTransactions, 13)
        XCTAssertEqual(undo.deletedAccounts, 1)
        XCTAssertEqual(undo.deletedCategories, 4)
        let remaining = ownTransactions()
        XCTAssertEqual(remaining.map(\.note), ["备份·本机已有"])
        XCTAssertNil(account(accountBName))
        XCTAssertFalse(try ctx.fetch(Category.fetchRequest()).contains { $0.id == source.childCategoryId })
        XCTAssertEqual(account(accountAName)?.initialBalance.decimalValue, 55)
        XCTAssertEqual(account(accountCName)?.initialBalance.decimalValue, 777, "按备份更新过的既有账户不会被撤回删掉")
    }

    // MARK: - 旧版备份

    func testLegacyBackupIsFlaggedAndStillImportsWithExactAmounts() async throws {
        let id = UUID()
        let legacyJSON = """
        {"version":"1.1","exportDate":"2026-01-01T00:00:00Z",
         "transactions":[{"id":"\(id.uuidString)","amount":19.99,"type":"expense","categoryName":"\(childName)",
           "accountName":"备份·旧版账户","date":"2019-05-01T08:00:00Z",
           "createdAt":"2019-05-01T08:00:00Z","updatedAt":"2019-05-01T08:00:00Z"}],
         "categories":[],"accounts":[]}
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("legacy_\(UUID().uuidString).json")
        try legacyJSON.data(using: .utf8)!.write(to: url)

        let backup = try BackupImportService.load(from: url)
        XCTAssertEqual(backup.transactions.count, 1, "旧版的数字金额也要能读")
        let summary = BackupImportService.makeSummary(for: backup, fileName: url.lastPathComponent, receiptImagesDirectory: nil)
        XCTAssertEqual(try XCTUnwrap(summary.backup).isLegacy, true, "旧版备份要如实标出来")
        XCTAssertEqual(summary.warnings.count, 1, "预览页要有一条说明：退款会按收入、转账不恢复")
        XCTAssertEqual(summary.warnings.first?.severity, .advisory, "提示但不拦——旧设备没了的人，这份 JSON 是他唯一的账")

        let result = try await repo.importBackup(backup) { _, _ in }
        XCTAssertEqual(result.successCount, 1, "\(result.failedItems)")
        let tx = try XCTUnwrap(ownTransactions().first { $0.id == id })
        XCTAssertEqual(tx.amountAsDecimal, dec("19.99"), "19.99 不能变成 19.989999…")
        XCTAssertEqual(tx.account?.name, "备份·旧版账户", "备份账户清单缺失时按名称建，不丢账")
        XCTAssertEqual(tx.category?.name, childName)
    }

    func testUnreadableJSONIsRejectedWithAMessage() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("garbage_\(UUID().uuidString).json")
        try "{\"hello\": [1, 2".data(using: .utf8)!.write(to: url)
        XCTAssertThrowsError(try BackupImportService.load(from: url)) { error in
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    // MARK: - CSV + 小票

    func testCSVArchiveWithReceiptsRestoresReceipts() async throws {
        let source = try await makeSourceLedger()
        let archive = try await DataExportService.shared.generateExportFile(
            format: .csv, dateRange: date(2019, 1, 1) ... date(2020, 1, 1), includeReceipts: true
        )
        XCTAssertEqual(archive.pathExtension, "zip")
        let dataFile = try BillArchiveExtractor.extract(archiveURL: archive)
        XCTAssertEqual(dataFile.pathExtension, "csv")
        let receiptsDirectory = try XCTUnwrap(BillArchiveExtractor.receiptImagesDirectory(for: dataFile))

        try await makeTargetState()
        let summary = try DataImportService.shared.scanCSV(url: dataFile)
        XCTAssertEqual(summary.detectedTemplate, .holo)
        let result = await repo.streamImportTransactions(
            url: dataFile,
            fieldMapping: summary.fieldMapping,
            detectedTemplate: summary.detectedTemplate,
            headers: summary.headers,
            expectedTotalRows: summary.totalRows,
            duplicatePolicy: .skipDuplicates,
            billInfo: summary.billInfo,
            installmentAssignments: summary.installmentInfo?.assignments ?? [:],
            receiptImagesDirectory: receiptsDirectory
        ) { _, _ in }
        XCTAssertEqual(result.receiptsRestoredCount, 1, "「包含小票图片」的 CSV 压缩包导入也要把小票挂回去")
        let big = try XCTUnwrap(ownTransactions().first { $0.id == source.bigId })
        XCTAssertEqual(big.receiptAttachments.count, 1)
        XCTAssertFalse(big.receiptAttachments.compactMap(\.imageData).isEmpty)
    }
}
