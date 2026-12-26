//
//  LedgerMigrationNightTests.swift
//  HoloTests
//
//  账本搬家夜测（2026-12-27，任务书 docs/finance/plans/2026-12-27-账本搬家夜测Prompt.md）
//
//  通道：hosted XCTest，在**专属无账号模拟器**（Holo-LedgerNight-1227）的测试宿主 App 库上
//  直调真实链路——FinanceRepository.shared 建账 / DataExportService.shared 导出 /
//  ImportPreviewViewModel（真实预览计算）/ FinanceRepository.shared.streamImportTransactions（真实落库）/
//  undoImportBatch / 真实聚合函数。模拟器上 CoreDataStack 不启用 CloudKit（CloudKitRuntimeAvailability
//  在模拟器恒 false），写入只落该模拟器 App Group 沙盒，与真机日用库、CloudKit、线上后端零接触。
//
//  这是测量工具不是回归断言：所有结果写成 JSON 证据落到 App Documents/LedgerNight/，
//  由仓库外的对账脚本汇总成 01-逐笔对账.csv / 02-场景结果.csv。
//  环境不对（不是专属模拟器，会危及真实数据）时整条跳过；样本本身没建成才断言失败。
//

import XCTest
import CoreData
import UIKit
import Darwin
@testable import Holo

/// 测试进程里 `Category` 与依赖模块的同名类型冲突，统一指 Core Data 实体（同 DataExportReceiptsTests 写法）
private typealias Category = Holo.Category

// MARK: - 证据落盘

private nonisolated enum Evidence {
    static let dir: URL = {
        let docs = (try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false))
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("LedgerNight", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func log(_ text: String) {
        print("[LEDGER] \(text)")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(text)\n"
        let url = dir.appendingPathComponent("run.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8)!)
            try? handle.close()
        } else {
            try? line.data(using: .utf8)!.write(to: url)
        }
    }

    static func json(_ name: String, _ obj: Any) {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            log("⚠️ 证据序列化失败：\(name)")
            return
        }
        try? data.write(to: dir.appendingPathComponent(name))
    }

    static func copy(_ source: URL, as name: String) {
        let dest = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: source, to: dest) } catch { log("⚠️ 复制失败 \(name)：\(error)") }
    }

    @discardableResult
    static func text(_ name: String, _ content: String) -> URL {
        let url = dir.appendingPathComponent(name)
        try? content.data(using: .utf8)!.write(to: url)
        return url
    }
}

private nonisolated func dec(_ d: Decimal) -> String { NSDecimalNumber(decimal: d).stringValue }
private nonisolated func dec(_ d: NSDecimalNumber) -> String { d.stringValue }
private nonisolated func fileSize(_ url: URL) -> Int {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
}

private nonisolated func memoryFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}

private nonisolated struct LCG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

private final class LedgerResultBox {
    var result: BatchImportResult?
}

private nonisolated func txKey(_ r: [String: Any]) -> String {
    "\(r["date"]!)|\(r["rawType"]!)|\(r["amount"]!)|\(r["primary"]!)/\(r["sub"]!)|\(r["account"]!)|\(r["note"]!)"
}

// MARK: - 测试类

@MainActor
final class LedgerMigrationNightTests: XCTestCase {

    private static let expectedUDID = "6ACB6149-B291-45FA-8AB8-EE9E7E4E96E9"
    private static let expectedName = "Holo-LedgerNight-1227"

    private var repo: FinanceRepository { FinanceRepository.shared }
    private var ctx: NSManagedObjectContext { CoreDataStack.shared.viewContext }

    private static let iso = ISO8601DateFormatter()
    private static let shanghai: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }()

    override func setUp() async throws {
        // 环境护栏：只在专属模拟器上运行——防止误在真机/别的会话的模拟器上清库。
        // 不在专属模拟器上就整条跳过（不是失败）：这套是测量工具，不能让别人的全量测试变红。
        #if !targetEnvironment(simulator)
        throw XCTSkip("账本搬家夜测只允许在专属模拟器运行")
        #else
        let udid = ProcessInfo.processInfo.environment["SIMULATOR_UDID"] ?? ""
        let name = UIDevice.current.name
        let ok = udid == Self.expectedUDID || name == Self.expectedName
        guard ok else { throw XCTSkip("不是专属模拟器（udid=\(udid) name=\(name)），跳过以免清掉真实数据") }
        await CoreDataStack.shared.waitUntilReady()
        XCTAssertTrue(CoreDataStack.shared.isReady, "持久库未就绪")
        #endif
    }

    private var stage: String { ProcessInfo.processInfo.environment["LEDGER_STAGE"] ?? "" }

    // MARK: - 基础：日期 / 清库 / 计数 / 快照

    private func date(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 12, _ mm: Int = 0, _ ss: Int = 0) -> Date {
        Self.shanghai.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: ss))!
    }

    private func dayString(_ d: Date) -> String {
        let c = Self.shanghai.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    /// 清成「全新安装」态：删光财务实体 → 补种默认分类与账户 → 清批次记录
    private func wipeToFreshInstall() async throws {
        await CoreDataStack.shared.waitUntilReady()   // store 是异步加载的，不等会在「无 store」上 save 直接崩
        XCTAssertTrue(CoreDataStack.shared.isReady, "持久库未就绪")
        let modelNames = Set(CoreDataStack.shared.persistentContainer.managedObjectModel.entities.compactMap(\.name))
        for name in ["Transaction", "TransactionAttachment", "TransactionLineItem", "TransactionReceiptMeta",
                     "Category", "Account", "Budget", "FinanceProject"] where modelNames.contains(name) {
            let req = NSFetchRequest<NSManagedObject>(entityName: name)
            for obj in try ctx.fetch(req) { ctx.delete(obj) }
        }
        try ctx.save()
        repo.seedDefaultData()
        ImportBatchRecordService.removeAll()
    }

    nonisolated private static func count(_ entity: String, in c: NSManagedObjectContext, filterDeleted: Bool) -> Int {
        let req = NSFetchRequest<NSManagedObject>(entityName: entity)
        if filterDeleted { req.predicate = NSPredicate(format: "deletedAt == nil") }
        return (try? c.count(for: req)) ?? -1
    }

    private func liveCount(_ entity: String, filterDeleted: Bool = true) -> Int {
        Self.count(entity, in: ctx, filterDeleted: filterDeleted)
    }

    /// 一级/二级分类名（走产品自己的解析器；无分类的交易给空串）
    private func categoryNames(of tx: Transaction) -> (primary: String, sub: String?) {
        guard let c = tx.category else { return ("", nil) }
        return repo.resolveCategoryNames(from: c)
    }

    /// 全量快照：交易逐笔 + 账户 + 分类 + 逐月统计（真实聚合函数）+ 账户余额（真实函数）
    private func snapshot(label: String, includeRows: Bool = true) async -> [String: Any] {
        let req = Transaction.fetchRequest()
        req.predicate = NSPredicate(format: "deletedAt == nil")
        req.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true), NSSortDescriptor(key: "createdAt", ascending: true)]
        req.relationshipKeyPathsForPrefetching = ["category", "account"]
        let txs = (try? ctx.fetch(req)) ?? []

        var txRows: [[String: Any]] = []
        if includeRows {
            for tx in txs {
                let names = categoryNames(of: tx)
                var row: [String: Any] = [
                    "date": dayString(tx.date),
                    "rawType": tx.transactionType.rawValue,
                    "statType": tx.statisticsType.rawValue,
                    "amount": dec(tx.amount),
                    "statAmount": dec(tx.statisticsAmount),
                    "primary": names.primary,
                    "sub": names.sub ?? "",
                    "categoryIsTopLevel": tx.category?.isTopLevel ?? true,
                    "account": tx.account?.name ?? "",
                    "note": tx.note ?? "",
                    "remark": tx.remark ?? "",
                    "tags": tx.tags ?? [],
                    "isRefund": tx.isRefund,
                    "refundOf": tx.refundOfTransactionId?.uuidString ?? "",
                    "isTransfer": tx.isTransfer,
                    "transferGroupId": tx.transferGroupId?.uuidString ?? "",
                    "isTransferFee": tx.isTransferFee,
                    "isReconAdj": tx.isReconciliationAdjustment,
                    "installment": tx.installmentGroupId != nil ? "\(tx.installmentIndex)/\(tx.installmentTotal)" : "",
                    "installmentGroupId": tx.installmentGroupId?.uuidString ?? "",
                    "financeProjectId": tx.financeProjectId?.uuidString ?? "",
                    "importBatchId": tx.importBatchId?.uuidString ?? "",
                    "importFingerprint": tx.importFingerprint ?? "",
                    "importSource": tx.importSource ?? "",
                    "receiptCount": tx.receiptAttachments.count,
                    "createdAt": Self.iso.string(from: tx.createdAt),
                    "updatedAt": Self.iso.string(from: tx.updatedAt),
                    "id": tx.id.uuidString,
                ]
                if let cat = tx.category {
                    row["categoryIcon"] = cat.icon
                    row["categoryColor"] = cat.color
                }
                txRows.append(row)
            }
        }

        let accounts = ((try? ctx.fetch(Account.fetchRequest())) ?? []).sorted { $0.sortOrder < $1.sortOrder }
        let accountRows: [[String: Any]] = accounts.map { acc in
            [
                "name": acc.name, "type": acc.type, "icon": acc.customIcon, "color": acc.color,
                "initialBalance": dec(acc.initialBalance), "isArchived": acc.isArchived,
                "isDefault": acc.isDefault, "notes": acc.notes ?? "", "sortOrder": Int(acc.sortOrder),
                "balance": dec(repo.getAccountBalance(acc)), "importBatchId": acc.importBatchId?.uuidString ?? "",
                "deleted": acc.deletedAt != nil, "txCount": acc.transactions?.count ?? 0,
            ]
        }

        let categories = ((try? ctx.fetch(Category.fetchRequest())) ?? []).sorted { ($0.type, $0.name) < ($1.type, $1.name) }
        let categoryRows: [[String: Any]] = categories.map { cat in
            var parent = ""
            if let pid = cat.parentId {
                parent = categories.first { $0.id == pid }?.name ?? "(父级缺失)"
            }
            return [
                "name": cat.name, "type": cat.type, "parent": parent, "icon": cat.icon, "color": cat.color,
                "isDefault": cat.isDefault, "isSystem": cat.isSystem ?? false, "sortOrder": Int(cat.sortOrder),
                "importBatchId": cat.importBatchId?.uuidString ?? "", "deleted": cat.deletedAt != nil,
            ]
        }

        var monthStats: [[String: Any]] = []
        if let first = txs.first, let last = txs.last {
            var cursor = Self.shanghai.date(from: Self.shanghai.dateComponents([.year, .month], from: first.date))!
            let endMonth = Self.shanghai.date(from: Self.shanghai.dateComponents([.year, .month], from: last.date))!
            while cursor <= endMonth {
                if let monthTx = try? await repo.getStatisticsTransactions(for: cursor) {
                    let totals = monthTx.statisticsTotals()
                    var byTop: [String: String] = [:]
                    for tx in monthTx where tx.statisticsType == .expense {
                        let n = categoryNames(of: tx).primary
                        byTop[n, default: "0"] = dec(Decimal(string: byTop[n, default: "0"])! + tx.statisticsAmount)
                    }
                    monthStats.append([
                        "month": String(dayString(cursor).prefix(7)),
                        "count": monthTx.count,
                        "expense": dec(totals.expense),
                        "income": dec(totals.income),
                        "expenseByTopCategory": byTop,
                    ])
                }
                cursor = Self.shanghai.date(byAdding: .month, value: 1, to: cursor)!
            }
        }

        let result: [String: Any] = [
            "label": label,
            "capturedAt": Self.iso.string(from: Date()),
            "txCount": txs.count,
            "transactions": txRows,
            "accounts": accountRows,
            "categories": categoryRows,
            "monthStats": monthStats,
            "undoableBatchRecords": ImportBatchRecordService.recentWithin24h().count,
        ]
        Evidence.json("\(label).json", result)
        return result
    }

    /// 「重开」代理：用一条全新的后台 context 直接读盘（导入用的 context 已 save/reset 丢弃）
    private func reopenedCounts() -> [String: Int] {
        let bg = CoreDataStack.shared.newBackgroundContext()
        var out: [String: Int] = [:]
        bg.performAndWait {
            for name in ["Transaction", "Category", "Account"] { out[name] = Self.count(name, in: bg, filterDeleted: true) }
        }
        return out
    }

    // MARK: - 账本 A

    private struct LedgerA {
        var ids: [String: String] = [:]          // 标签 → 交易 id
        var accounts: [String: Account] = [:]
        var categories: [String: Category] = [:]
        var seededFound: [String] = []
        var seededMissing: [String] = []
    }

    private func category(named name: String, type: TransactionType, parent: Category? = nil,
                          icon: String = "cat_other_exp", color: String = "#64748B") -> Category? {
        let req = Category.fetchRequest()
        if let parent {
            req.predicate = NSPredicate(format: "name == %@ AND type == %@ AND parentId == %@ AND deletedAt == nil", name, type.rawValue, parent.id as CVarArg)
        } else {
            req.predicate = NSPredicate(format: "name == %@ AND type == %@ AND parentId == nil AND deletedAt == nil", name, type.rawValue)
        }
        req.fetchLimit = 1
        if let hit = try? ctx.fetch(req).first { return hit }
        return Category.create(in: ctx, name: name, icon: icon, color: color, type: type.rawValue, parentId: parent?.id)
    }

    /// 可手算的家庭账本：1000 消费 + 两次部分退款(100/200) + 一次带手续费转账 + 三笔同日同额公交
    /// + 跨月收入 + 分期 + 顶级分类直挂 + 自定义分类 + 项目 + 小票
    private func buildLedgerA() async throws -> LedgerA {
        var a = LedgerA()
        try await wipeToFreshInstall()

        let zh = try repo.addAccount(name: "招行储蓄卡", type: .card, icon: "account_card", color: "#EF4444", initialBalance: 10_000, notes: "工资卡")
        let wx = try repo.addAccount(name: "微信零钱", type: .digital, icon: "account_wechat", color: "#22C55E", initialBalance: 500)
        let cashReq = Account.fetchRequest()
        cashReq.predicate = NSPredicate(format: "name == %@ AND deletedAt == nil", "现金")
        let cash = try XCTUnwrap(try ctx.fetch(cashReq).first, "全新安装应自带「现金」账户")
        a.accounts = ["招行储蓄卡": zh, "微信零钱": wx, "现金": cash]

        func seed(_ name: String, _ type: TransactionType, _ parent: Category? = nil) -> Category {
            let before = (try? ctx.count(for: Category.fetchRequest())) ?? 0
            let c = category(named: name, type: type, parent: parent)!
            let after = (try? ctx.count(for: Category.fetchRequest())) ?? 0
            if after > before { a.seededMissing.append(name) } else { a.seededFound.append((parent?.name ?? "") + "/" + name) }
            return c
        }
        let food = seed("餐饮", .expense)
        _ = seed("午餐", .expense, food)
        let transport = seed("交通", .expense)
        let bus = seed("公交", .expense, transport)
        let shopping = seed("购物", .expense)
        let digital = seed("数码", .expense, shopping)
        let living = seed("居住", .expense)
        let rent = seed("房租", .expense, living)
        let salaryTop = seed("工资收入", .income)
        let salary = seed("工资", .income, salaryTop)
        let pet = Category.create(in: ctx, name: "宠物", icon: "pawprint.fill", color: "#F59E0B", type: "expense")
        let catFood = Category.create(in: ctx, name: "猫粮", icon: "pawprint.fill", color: "#F59E0B", type: "expense", parentId: pet.id)
        let petVaccine = Category.create(in: ctx, name: "疫苗", icon: "pawprint.fill", color: "#F59E0B", type: "expense", parentId: pet.id)
        a.categories = ["交通>公交": bus, "购物>数码": digital, "居住>房租": rent, "工资收入>工资": salary,
                        "宠物>猫粮": catFood, "宠物>疫苗": petVaccine]
        try ctx.save()

        let project = try FinanceProjectRepository.shared.create(name: "东京旅行", icon: "airplane", color: "#3B82F6")
        a.ids["project:东京旅行"] = project.id.uuidString

        func add(_ label: String, _ amount: Decimal, _ type: TransactionType, _ cat: String, _ acc: String,
                 _ d: Date, note: String? = nil, tags: [String]? = nil, project: FinanceProject? = nil) async throws {
            let tx = try await repo.addTransaction(amount: amount, type: type, category: a.categories[cat]!,
                                                   account: a.accounts[acc]!, date: d, note: note, tags: tags, financeProject: project)
            a.ids[label] = tx.id.uuidString
        }

        let inst = try await repo.addInstallmentTransactions(totalAmount: 1000, feePerPeriod: 0, periods: 3, type: .expense,
                                                             category: digital, account: zh, startDate: date(2026, 10, 1, 10, 0), note: "分期买平板")
        for (i, tx) in inst.enumerated() { a.ids["I\(i + 1)"] = tx.id.uuidString }

        try await add("T1", 1000, .expense, "购物>数码", "招行储蓄卡", date(2026, 11, 3, 12, 30), note: "京东买耳机", tags: ["数码"])
        let t1 = try XCTUnwrap(repo.findTransaction(by: UUID(uuidString: a.ids["T1"]!)!))
        let t2 = try await repo.addRefundTransaction(original: t1, amount: 100, date: date(2026, 11, 10, 9, 0), remark: "第一次退")
        a.ids["T2"] = t2.id.uuidString
        let t3 = try await repo.addRefundTransaction(original: t1, amount: 200, date: date(2026, 12, 5, 9, 0), remark: "第二次退")
        a.ids["T3"] = t3.id.uuidString
        try await add("T4", 30, .expense, "交通>公交", "微信零钱", date(2026, 11, 8, 8, 0), note: "地铁通勤")
        try await add("T5", 30, .expense, "交通>公交", "微信零钱", date(2026, 11, 8, 18, 0), note: "地铁通勤")
        try await add("T6", 30, .expense, "交通>公交", "微信零钱", date(2026, 11, 8, 18, 0), note: "地铁通勤")
        try await add("T7", 3000, .expense, "居住>房租", "招行储蓄卡", date(2026, 11, 20, 9, 0), note: "11月房租", tags: ["固定支出"])
        try await add("T8", 15_000, .income, "工资收入>工资", "招行储蓄卡", date(2026, 12, 1, 10, 0), note: "12月工资")
        try await add("T9", Decimal(string: "88.88")!, .expense, "宠物>猫粮", "现金", date(2026, 11, 25, 15, 0), note: "猫粮 5kg", project: project)
        try await add("T10", Decimal(string: "66.60")!, .expense, "宠物>疫苗", "现金", date(2026, 11, 26, 16, 0), note: "宠物疫苗")

        let transfer = try repo.createTransfer(from: zh, to: wx, amount: 2000, fee: 2, date: date(2026, 11, 15, 20, 0), note: "还妈妈钱")
        a.ids["X1-out"] = transfer.outTransaction.id.uuidString
        a.ids["X1-in"] = transfer.inTransaction.id.uuidString
        a.ids["X1-fee"] = transfer.feeTransaction?.id.uuidString ?? ""

        _ = try await repo.attachReceipt(to: t1, imageData: Self.makeJPEG(), source: .camera)
        return a
    }

    private static func makeJPEG(hue: CGFloat = 0.08) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30))
        let image = renderer.image { ctx in
            UIColor(hue: hue, saturation: 0.8, brightness: 0.95, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        return image.jpegData(compressionQuality: 0.8)!
    }

    // MARK: - 用户链路：真实 ViewModel 扫描 + 确认导入

    private struct UserFlow {
        var preview: [String: Any]
        var result: BatchImportResult
    }

    /// 与用户点「导入数据 → 选文件 → 看预览 → 点导入」相同的 ViewModel 路径（不经 SwiftUI 渲染）
    private func runUserFlow(fileURL: URL) async throws -> UserFlow {
        let box = LedgerResultBox()
        let vm = ImportPreviewViewModel(fileURL: fileURL, onComplete: { box.result = $0 }, dismiss: {})
        vm.performScan()
        for _ in 0..<600 where vm.scanSummary == nil || vm.isParsing { try await Task.sleep(nanoseconds: 50_000_000) }
        try await Task.sleep(nanoseconds: 600_000_000)   // 等分类匹配计划落地
        let summary = try XCTUnwrap(vm.scanSummary, "扫描未完成：\(fileURL.lastPathComponent)")
        let plan = vm.categoryImportPlan
        let preview: [String: Any] = [
            "file": fileURL.lastPathComponent,
            "detectedTemplate": summary.detectedTemplate.rawValue,
            "totalRows": summary.totalRows,
            "parseableCount": summary.parseableCount,
            "failedCount": summary.failedCount,
            "buttonText": vm.importButtonText,
            "effectiveImportCount": vm.effectiveImportCount,
            "canImport": vm.canImport,
            "blockingWarnings": vm.blockingWarnings.map { "\($0.rowIndex) \($0.field) \($0.message)" },
            "topFailures": summary.topFailures.map { "\($0.index) \($0.error)" },
            "planCreatePrimary": plan.primaryCategoriesToCreate.map(\.primaryName),
            "planCreateSub": plan.subCategoriesToCreate.map { "\($0.primaryName)/\($0.subName ?? "")" },
            "matchStats": ["exact": vm.matchStats.exact, "unmatched": vm.matchStats.unmatched],
            "sampleHeaders": summary.headers,
            "installmentGroups": summary.installmentInfo?.groups.count ?? 0,
        ]
        vm.performImport()
        for _ in 0..<7_200 where box.result == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        let result = try XCTUnwrap(box.result, "导入未完成")
        return UserFlow(preview: preview, result: result)
    }

    /// 直接调真实落库函数（绕过 VM，用于对比策略 / 中断注入）
    private func directImport(fileURL: URL, policy: ImportDuplicatePolicy,
                              onProgress: @escaping (Int, Int) -> Void = { _, _ in }) async throws -> BatchImportResult {
        let summary = try DataImportService.shared.scanCSV(url: fileURL)
        return await repo.streamImportTransactions(
            url: fileURL,
            fieldMapping: summary.fieldMapping,
            detectedTemplate: summary.detectedTemplate,
            headers: summary.headers,
            expectedTotalRows: summary.totalRows,
            duplicatePolicy: policy,
            billInfo: summary.billInfo,
            installmentAssignments: summary.installmentInfo?.assignments ?? [:],
            onProgress: onProgress
        )
    }

    private func resultDict(_ r: BatchImportResult) -> [String: Any] {
        [
            "successCount": r.successCount,
            "skippedDuplicateCount": r.skippedDuplicateCount,
            "failedCount": r.failedItems.count,
            "failedItems": r.failedItems.map { "\($0.index) \($0.error)" },
            "newCategoriesCount": r.newCategoriesCount,
            "newAccountsCount": r.newAccountsCount,
            "saveSucceeded": r.saveSucceeded,
            "batchId": r.batchId?.uuidString ?? "",
            "refundLinkedCount": r.refundLinkedCount,
            "refundUnmatchedCount": r.refundUnmatchedCount,
            "isAllSuccess": r.isAllSuccess,
        ]
    }

    // MARK: - 场景 0：完整闭环

    func test_00_ClosedLoop() async throws {
        let env: [String: Any] = [
            "simulatorUDID": ProcessInfo.processInfo.environment["SIMULATOR_UDID"] ?? "",
            "deviceName": UIDevice.current.name,
            "model": UIDevice.current.model,
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "tz": TimeZone.current.identifier,
            "storeURL": CoreDataStack.shared.persistentContainer.persistentStoreDescriptions.first?.url?.path ?? "",
            "cloudKitAvailable": CloudKitRuntimeAvailability.isAvailable,
            "version": "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "")(\(Bundle.main.infoDictionary?["CFBundleVersion"] ?? ""))",
        ]
        Evidence.json("env.json", env)
        Evidence.log("env \(env)")

        // 1) 源库 A
        let a = try await buildLedgerA()
        Evidence.json("A_ids.json", ["ids": a.ids, "seededFound": a.seededFound, "seededMissing": a.seededMissing])
        let A = await snapshot(label: "A_source")
        Evidence.log("A 源库：\(A["txCount"]!) 笔")

        // 2) 产品导出原文件（不手工修）
        let csvURL = try await DataExportService.shared.generateExportFile(format: .csv, dateRange: nil)
        Evidence.copy(csvURL, as: "A_export.csv")
        let jsonURL = try await DataExportService.shared.generateExportFile(format: .json, dateRange: nil)
        Evidence.copy(jsonURL, as: "A_export.json")
        let zipURL = try await DataExportService.shared.generateExportFile(format: .csv, dateRange: nil, includeReceipts: true)
        Evidence.copy(zipURL, as: "A_export_receipts.zip")
        let csvText = try String(contentsOf: csvURL, encoding: .utf8)
        Evidence.log("A 导出 CSV 行数（含表头）：\(csvText.split(separator: "\n").count)；含小票产物类型 \(zipURL.pathExtension)")

        // 3) 空库 B（全新安装态）
        try await wipeToFreshInstall()
        let B0 = await snapshot(label: "B0_fresh")
        Evidence.log("B0 空库：交易 \(B0["txCount"]!) 笔")

        // 4) 用户链路：预览 → 确认导入
        let flow = try await runUserFlow(fileURL: csvURL)
        Evidence.json("B_import_preview.json", flow.preview)
        Evidence.json("B_import_result.json", resultDict(flow.result))
        Evidence.log("B 预览：\(flow.preview)")
        Evidence.log("B 导入结果：\(resultDict(flow.result))")

        // 5) 重开（新 context 读盘）+ 快照
        let reopened = reopenedCounts()
        let B = await snapshot(label: "B_after_import")
        Evidence.json("B_reopened_counts.json", reopened)
        Evidence.log("B 重开计数：\(reopened)；快照交易 \(B["txCount"]!) 笔")

        // 6) 逐笔对账
        let recon = Self.reconcile(aRows: A["transactions"] as! [[String: Any]],
                                   bRows: B["transactions"] as! [[String: Any]], ids: a.ids)
        Evidence.json("recon_closed_loop.json", recon)
        Evidence.log("闭环对账：\(recon["summary"]!)")
    }

    /// 按业务字段 + 出现次数逐笔匹配（允许 ID 重建；匹配不唯一标歧义）
    private static func reconcile(aRows: [[String: Any]], bRows: [[String: Any]], ids: [String: String]) -> [String: Any] {
        var usedB = Set<Int>()
        var rows: [[String: Any]] = []
        for row in aRows {
            let candidates = bRows.indices.filter { i in !usedB.contains(i) && txKey(bRows[i]) == txKey(row) }
            var status = "missing"
            var matched: Int?
            if candidates.count == 1 { status = "exact"; matched = candidates[0] }
            else if candidates.count > 1 { status = "ambiguous(\(candidates.count))"; matched = candidates[0] }
            if let m = matched { usedB.insert(m) }
            let label = ids.first { $0.value == (row["id"] as! String) }?.key ?? ""
            let b = matched.map { bRows[$0] }
            rows.append([
                "label": label, "date": row["date"]!, "rawType": row["rawType"]!, "amount": row["amount"]!,
                "statType": row["statType"]!, "statAmount": row["statAmount"]!,
                "category": "\(row["primary"]!)/\(row["sub"]!)", "account": row["account"]!, "note": row["note"]!,
                "tags": row["tags"]!, "isRefund": row["isRefund"]!, "isTransfer": row["isTransfer"]!,
                "isTransferFee": row["isTransferFee"]!, "installment": row["installment"]!,
                "financeProjectId": row["financeProjectId"]!, "receiptCount": row["receiptCount"]!,
                "matchStatus": status,
                "bStatType": b?["statType"] as? String ?? "", "bStatAmount": b?["statAmount"] as? String ?? "",
                "bIsRefund": b?["isRefund"] as? Bool ?? false, "bNote": b?["note"] as? String ?? "",
                "bIsTransfer": b?["isTransfer"] as? Bool ?? false,
                "bIsTransferFee": b?["isTransferFee"] as? Bool ?? false,
                "bIsReconAdj": b?["isReconAdj"] as? Bool ?? false,
                "bTransferGroupId": b?["transferGroupId"] as? String ?? "",
                "bTags": b?["tags"] as? [String] ?? [], "bReceiptCount": b?["receiptCount"] as? Int ?? 0,
                "bCategory": b.map { "\($0["primary"]!)/\($0["sub"]!)" } ?? "",
                "bCategoryIsTopLevel": b?["categoryIsTopLevel"] as? Bool ?? true,
                "bFinanceProjectId": b?["financeProjectId"] as? String ?? "",
                "bInstallmentGroupId": b?["installmentGroupId"] as? String ?? "",
                "bImportFingerprint": b?["importFingerprint"] as? String ?? "",
            ])
        }
        let extra = bRows.indices.filter { !usedB.contains($0) }.map { bRows[$0] }
        let missing = rows.filter { ($0["matchStatus"] as! String) == "missing" }.map { $0["label"] as! String }
        let exact = rows.filter { ($0["matchStatus"] as! String) == "exact" }.count
        let ambiguous = rows.filter { ($0["matchStatus"] as! String).hasPrefix("ambiguous") }.count
        let summary = "A \(aRows.count) 笔 → B \(bRows.count) 笔；精确 \(exact) 歧义 \(ambiguous) 缺失 \(missing.count) \(missing)；B 多出 \(extra.count)"
        return ["aCount": aRows.count, "bCount": bRows.count, "rows": rows, "extraInB": extra, "summary": summary]
    }

    /// 两份快照之间「多出来的行」（按业务键计次，允许合法重复；用于看重复导入到底多了哪几笔）
    private static func rowsAdded(before: [String: Any], after: [String: Any]) -> [String] {
        var pool: [String: Int] = [:]
        for r in before["transactions"] as! [[String: Any]] { pool[txKey(r), default: 0] += 1 }
        var added: [String] = []
        for r in after["transactions"] as! [[String: Any]] {
            let k = txKey(r)
            if let n = pool[k], n > 0 { pool[k] = n - 1 } else { added.append("\(k)|inst=\(r["installment"]!)|fp=\(r["importFingerprint"]!)") }
        }
        return added
    }

    // MARK: - 场景 1：重复与重叠

    func test_01_Duplicates() async throws {
        var S: [String: Any] = [:]
        // 样本：建账本 A → 导出全量 + 近三个月（与全量部分日期重合）
        _ = try await buildLedgerA()
        let full = try await DataExportService.shared.generateExportFile(format: .csv, dateRange: nil)
        Evidence.copy(full, as: "A_export.csv")
        let sample = Evidence.dir.appendingPathComponent("A_export.csv")
        let threeMonths = try await DataExportService.shared.generateExportFile(format: .csv, dateRange: ExportDateRange.lastThreeMonths.dateRange)
        Evidence.copy(threeMonths, as: "A_export_3m.csv")
        let sample3m = Evidence.dir.appendingPathComponent("A_export_3m.csv")
        S["sample_full_rows"] = (try String(contentsOf: sample, encoding: .utf8)).split(separator: "\n").count - 1
        S["sample_3m_rows"] = (try String(contentsOf: sample3m, encoding: .utf8)).split(separator: "\n").count - 1

        // 1a 首次导入（默认策略）
        try await wipeToFreshInstall()
        var flow = try await runUserFlow(fileURL: sample)
        S["1a_first_import"] = resultDict(flow.result)
        S["1a_preview_button"] = flow.preview["buttonText"] ?? ""
        S["1a_live_tx"] = liveCount("Transaction")

        // 1b 同一文件再导两次
        let afterFirst = await snapshot(label: "S1_after_first")
        for i in 2...3 {
            flow = try await runUserFlow(fileURL: sample)
            S["1b_reimport_\(i)"] = resultDict(flow.result)
            S["1b_preview_button_\(i)"] = flow.preview["buttonText"] ?? ""
        }
        S["1b_live_tx"] = liveCount("Transaction")
        S["1b_undoable_records"] = ImportBatchRecordService.recentWithin24h().count
        let afterReimport = await snapshot(label: "S1_after_reimport")
        S["1b_rows_added_by_reimport"] = Self.rowsAdded(before: afterFirst, after: afterReimport)

        // 1c 改名重导
        let renamed = Evidence.dir.appendingPathComponent("A_export_renamed.csv")
        try? FileManager.default.removeItem(at: renamed)
        try FileManager.default.copyItem(at: sample, to: renamed)
        flow = try await runUserFlow(fileURL: renamed)
        S["1c_renamed_reimport"] = resultDict(flow.result)
        S["1c_live_tx"] = liveCount("Transaction")

        // 1d 换序重导（数据行倒序，表头不动）
        let raw = try String(contentsOf: sample, encoding: .utf8)
        let lines = raw.replacingOccurrences(of: "\u{FEFF}", with: "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let reversedText = "\u{FEFF}" + ([lines[0]] + Array(lines.dropFirst().filter { !$0.isEmpty }.reversed())).joined(separator: "\n") + "\n"
        let reversedURL = Evidence.text("A_export_reversed.csv", reversedText)
        flow = try await runUserFlow(fileURL: reversedURL)
        S["1d_reordered_reimport"] = resultDict(flow.result)
        S["1d_live_tx"] = liveCount("Transaction")

        // 1e 仅日期区间部分重合：先导 3 个月文件，再导全量
        try await wipeToFreshInstall()
        flow = try await runUserFlow(fileURL: sample3m)
        S["1e_3m_first"] = resultDict(flow.result)
        S["1e_3m_first_live"] = liveCount("Transaction")
        flow = try await runUserFlow(fileURL: sample)
        S["1e_full_after_3m"] = resultDict(flow.result)
        S["1e_full_after_3m_live"] = liveCount("Transaction")

        // 1e' 反向：先全量，再 3 个月
        try await wipeToFreshInstall()
        flow = try await runUserFlow(fileURL: sample)
        S["1e_full_first"] = resultDict(flow.result)
        flow = try await runUserFlow(fileURL: sample3m)
        S["1e_3m_after_full"] = resultDict(flow.result)
        S["1e_3m_after_full_live"] = liveCount("Transaction")

        // 1f 目标库已有手记（用户先手记了一笔与文件完全相同的消费，再导入）
        try await wipeToFreshInstall()
        let zh = try repo.addAccount(name: "招行储蓄卡", type: .card, initialBalance: 0)
        let shopping = category(named: "购物", type: .expense)!
        let digital = category(named: "数码", type: .expense, parent: shopping)!
        let manual = try await repo.addTransaction(amount: 1000, type: .expense, category: digital, account: zh,
                                                   date: date(2026, 11, 3, 12, 30), note: "京东买耳机")
        XCTAssertEqual(liveCount("Transaction"), 1)
        flow = try await runUserFlow(fileURL: sample)
        S["1f_existing_manual_then_import"] = resultDict(flow.result)
        S["1f_preview_mentions_duplicate"] = (flow.preview["blockingWarnings"] as? [String] ?? []).contains { $0.contains("重复") }
        let dups = try ctx.fetch(Transaction.fetchRequest()).filter { $0.deletedAt == nil && $0.note == "京东买耳机" && $0.amount == NSDecimalNumber(value: 1000) }
        S["1f_same_rows_live"] = dups.count
        S["1f_manual_tx_fingerprint"] = manual.importFingerprint ?? "(nil)"
        S["1f_imported_tx_fingerprint"] = dups.first { $0.id != manual.id }?.importFingerprint ?? "(none)"

        // 1g 两笔真实相同消费：默认策略 vs 全部导入（UI 无开关，全部导入只能直调服务）
        let twoSame = "日期,时间,类型,金额,一级分类,二级分类,账户,备注,标签,分期\n" +
            "2026/11/08,08:00,支出,30.00,交通,公交,微信零钱,地铁通勤,,\n" +
            "2026/11/08,18:00,支出,30.00,交通,公交,微信零钱,地铁通勤,,\n" +
            "2026/11/09,08:00,支出,30.00,交通,公交,微信零钱,地铁通勤,,\n" +
            "2026/11/10,12:00,支出,35.50,餐饮,午餐,现金,午饭,,\n"
        let twoSameURL = Evidence.text("two_identical.csv", twoSame)
        try await wipeToFreshInstall()
        flow = try await runUserFlow(fileURL: twoSameURL)
        S["1g_default_policy"] = resultDict(flow.result)
        S["1g_default_preview_button"] = flow.preview["buttonText"] ?? ""
        S["1g_default_live"] = liveCount("Transaction")
        try await wipeToFreshInstall()
        let all = try await directImport(fileURL: twoSameURL, policy: .importAll)
        S["1g_importAll_policy_direct"] = resultDict(all)
        S["1g_importAll_live"] = liveCount("Transaction")

        Evidence.json("S1_duplicates.json", S)
        Evidence.log("场景1 完成 \(S.keys.sorted())")
    }

    // MARK: - 场景 2：中断与反悔（不含进程强杀，强杀见 test_05/06）

    func test_02_InterruptAndUndo() async throws {
        var S: [String: Any] = [:]
        _ = try await buildLedgerA()
        let sample = try await DataExportService.shared.generateExportFile(format: .csv, dateRange: nil)
        Evidence.copy(sample, as: "A_export.csv")
        let file = Evidence.dir.appendingPathComponent("A_export.csv")

        // 2a 预览取消：扫完不点导入
        try await wipeToFreshInstall()
        let before = liveCount("Transaction")
        let vm = ImportPreviewViewModel(fileURL: file, onComplete: { _ in }, dismiss: {})
        vm.performScan()
        for _ in 0..<600 where vm.scanSummary == nil || vm.isParsing { try await Task.sleep(nanoseconds: 50_000_000) }
        S["2a_preview_cancel_tx_before"] = before
        S["2a_preview_cancel_tx_after"] = liveCount("Transaction")
        S["2a_preview_button"] = vm.importButtonText
        S["2a_preview_cancel_records"] = ImportBatchRecordService.recentWithin24h().count

        // 2b 导入完成但用户没看结果页（直接退出）：批次记录写了，但 App 没有任何入口读它
        let flow = try await runUserFlow(fileURL: file)
        S["2b_completed_result"] = resultDict(flow.result)
        S["2b_records_written"] = ImportBatchRecordService.recentWithin24h().count
        S["2b_undo_entry_readers_in_app"] = 0   // 代码事实：recentWithin24h/hasUndoableBatch 全 App 零调用
        let retry = try await runUserFlow(fileURL: file)
        S["2b_retry_same_file"] = resultDict(retry.result)
        S["2b_live_tx"] = liveCount("Transaction")

        // 2c 撤回后重导。重试那一批若一行都没新增（修复后同文件重导全部跳过），撤它应当报「找不到批次」；
        //    真正要撤的是首次导入那一批
        if retry.result.successCount == 0 {
            do {
                _ = try await repo.undoImportBatch(batchId: retry.result.batchId!)
                S["2c_undo_empty_retry_batch"] = "succeeded(不应成功)"
            } catch let e as UndoBatchError {
                S["2c_undo_empty_retry_batch"] = "\(e)"
            }
        }
        let undo = try await repo.undoImportBatch(batchId: flow.result.batchId!)
        S["2c_undo"] = ["transactions": undo.deletedTransactions, "categories": undo.deletedCategories, "accounts": undo.deletedAccounts]
        S["2c_after_undo_live"] = liveCount("Transaction")
        S["2c_after_undo_categories"] = liveCount("Category")
        S["2c_after_undo_accounts"] = liveCount("Account")
        let reimport = try await runUserFlow(fileURL: file)
        S["2c_reimport_after_undo"] = resultDict(reimport.result)
        S["2c_live_after_reimport"] = liveCount("Transaction")

        // 2d 用户事后编辑一条 → 撤回应被拦（单独一次导入，编辑的行必须属于该批次）
        try await wipeToFreshInstall()
        let dFlow = try await runUserFlow(fileURL: file)
        let dBatch = dFlow.result.batchId!
        let dEdited = try XCTUnwrap(try ctx.fetch(Transaction.fetchRequest()).first { $0.deletedAt == nil && $0.importBatchId == dBatch })
        _ = try await repo.updateTransaction(dEdited, updates: TransactionUpdates(note: "用户改过备注"))
        do {
            _ = try await repo.undoImportBatch(batchId: dBatch)
            S["2d_undo_after_edit"] = "succeeded(不应成功)"
        } catch let e as UndoBatchError {
            S["2d_undo_after_edit"] = "\(e)"
        } catch {
            S["2d_undo_after_edit"] = "other error \(error)"
        }
        S["2d_live_tx_after_blocked_undo"] = liveCount("Transaction")

        // 2e 撤回后手工退款成孤儿：单独一次导入 → 给导入的 T1 记一笔手工退款 → 撤回
        try await wipeToFreshInstall()
        let eFlow = try await runUserFlow(fileURL: file)
        let eBatch = eFlow.result.batchId!
        let importedT1 = try XCTUnwrap(try ctx.fetch(Transaction.fetchRequest()).first {
            $0.deletedAt == nil && $0.importBatchId == eBatch && $0.amount == NSDecimalNumber(value: 1000)
            && $0.transactionType == .expense && $0.installmentGroupId == nil
        })
        let manualRefund = try await repo.addRefundTransaction(original: importedT1, amount: 50, date: date(2026, 12, 20, 9, 0), remark: "手工退")
        S["2e_refund_batch"] = manualRefund.importBatchId?.uuidString ?? "(nil，不在导入批次内)"
        do {
            let r = try await repo.undoImportBatch(batchId: eBatch)
            S["2e_undo_with_manual_refund"] = "succeeded deleted=\(r.deletedTransactions)"
        } catch {
            S["2e_undo_with_manual_refund"] = "blocked: \(error)"
        }
        let refundReq = Transaction.fetchRequest()
        refundReq.predicate = NSPredicate(format: "refundOfTransactionId == %@ AND deletedAt == nil", manualRefund.refundOfTransactionId! as CVarArg)
        S["2e_manual_refund_still_live"] = !(try ctx.fetch(refundReq)).isEmpty
        let origReq = Transaction.fetchRequest()
        origReq.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", importedT1.id as CVarArg)
        S["2e_original_still_live"] = !(try ctx.fetch(origReq)).isEmpty
        let decSnap = await snapshot(label: "S2_after_undo_with_refund")
        S["2e_december_stats_after_undo"] = (decSnap["monthStats"] as! [[String: Any]]).last ?? [:]
        S["2e_december_rows"] = (decSnap["transactions"] as! [[String: Any]]).filter { ($0["date"] as! String).hasPrefix("2026-12") }.map { "\($0["date"]!)|\($0["rawType"]!)|\($0["statAmount"]!)|refund=\($0["isRefund"]!)|\($0["note"]!)" }

        // 2f 全删过的批次撤不了
        try await wipeToFreshInstall()
        let f2 = try await runUserFlow(fileURL: file)
        let allImported = try ctx.fetch(Transaction.fetchRequest()).filter { $0.importBatchId == f2.result.batchId }
        S["2f_batch_rows"] = allImported.count
        for tx in allImported { try await repo.deleteTransaction(tx) }
        S["2f_live_after_manual_deletes"] = liveCount("Transaction")
        do {
            _ = try await repo.undoImportBatch(batchId: f2.result.batchId!)
            S["2f_undo_all_deleted"] = "succeeded"
        } catch let e as UndoBatchError {
            S["2f_undo_all_deleted"] = "\(e)"
        } catch {
            S["2f_undo_all_deleted"] = "other: \(error)"
        }
        S["2f_records_remaining"] = ImportBatchRecordService.recentWithin24h().count
        S["2f_categories_after"] = liveCount("Category")
        S["2f_accounts_after"] = liveCount("Account")

        // 2g 导入后用户往「导入新建的分类」下手工加了一笔 → 撤回
        try await wipeToFreshInstall()
        let baseCats = liveCount("Category")
        let baseAccounts = liveCount("Account")
        let f3 = try await runUserFlow(fileURL: file)
        let catFood = try XCTUnwrap(try ctx.fetch(Category.fetchRequest()).first { $0.name == "猫粮" && $0.deletedAt == nil })
        let accCash = try XCTUnwrap(try ctx.fetch(Account.fetchRequest()).first { $0.name == "现金" && $0.deletedAt == nil })
        let manualOnImportedCat = try await repo.addTransaction(amount: 12, type: .expense, category: catFood, account: accCash,
                                                                date: date(2026, 12, 26, 10, 0), note: "撤回前手工加的")
        S["2g_base_categories"] = baseCats
        S["2g_base_accounts"] = baseAccounts
        do {
            let r = try await repo.undoImportBatch(batchId: f3.result.batchId!)
            S["2g_undo_with_manual_tx_in_imported_category"] = "succeeded deleted=\(r.deletedTransactions) cats=\(r.deletedCategories) accs=\(r.deletedAccounts)"
        } catch {
            S["2g_undo_with_manual_tx_in_imported_category"] = "blocked: \(error)"
        }
        let alive = (try? ctx.existingObject(with: manualOnImportedCat.objectID)) as? Transaction
        let itsCategory = alive?.category
        S["2g_manual_tx_still_live"] = alive?.deletedAt == nil
        S["2g_manual_tx_category"] = itsCategory.map { "\($0.name) deleted=\($0.deletedAt != nil) parent=\($0.parentId?.uuidString ?? "nil")" } ?? "(nil)"
        if let pid = itsCategory?.parentId {
            let preq = Category.fetchRequest()
            preq.predicate = NSPredicate(format: "id == %@", pid as CVarArg)
            S["2g_manual_tx_parent_category_missing"] = (try? ctx.fetch(preq))?.isEmpty ?? true
        }
        let gSnap = await snapshot(label: "S2_undo_with_manual_tx")
        S["2g_live_tx_after"] = gSnap["txCount"] ?? -1
        S["2g_categories_after"] = liveCount("Category")
        S["2g_accounts_after"] = liveCount("Account")

        Evidence.json("S2_interrupt_undo.json", S)
        Evidence.log("场景2 完成 \(S.keys.sorted())")
    }

    // MARK: - 场景 3：难处理的内容

    func test_03_EdgeContent() async throws {
        var S: [String: Any] = [:]

        // 3a 原样导出：建一个「难内容」账本 → 导出 → 导回 → 逐笔对账
        try await wipeToFreshInstall()
        let zh = try repo.addAccount(name: "招行储蓄卡", type: .card, initialBalance: 0)
        let wx = try repo.addAccount(name: "微信零钱", type: .digital, initialBalance: 0)
        // 分类重名：支出「红包」与收入「红包」同名不同类型；「午餐」分别挂在餐饮与出行下
        // 产品规则：记账必须选二级分类（subCategoryRequired），所以全部挂二级
        let redExp = Category.create(in: ctx, name: "红包", icon: "gift", color: "#111111", type: "expense")
        let redExpSub = Category.create(in: ctx, name: "送礼", icon: "gift", color: "#111111", type: "expense", parentId: redExp.id)
        let redInc = Category.create(in: ctx, name: "红包", icon: "gift", color: "#222222", type: "income")
        let redIncSub = Category.create(in: ctx, name: "收礼", icon: "gift", color: "#222222", type: "income", parentId: redInc.id)
        let food = category(named: "餐饮", type: .expense)!
        let lunchFood = category(named: "午餐", type: .expense, parent: food)!
        let trip = Category.create(in: ctx, name: "出行", icon: "car", color: "#333333", type: "expense")
        let lunchTrip = Category.create(in: ctx, name: "午餐", icon: "car", color: "#333333", type: "expense", parentId: trip.id)
        let feeTop = Category.create(in: ctx, name: "手续费类", icon: "percent", color: "#444444", type: "expense")
        let feeCat = Category.create(in: ctx, name: "杂费", icon: "percent", color: "#444444", type: "expense", parentId: feeTop.id)
        try ctx.save()
        var ids: [String: String] = [:]
        func add(_ label: String, _ amount: Decimal, _ type: TransactionType, _ cat: Category, _ acc: Account, _ d: Date,
                 note: String? = nil, tags: [String]? = nil) async throws {
            let tx = try await repo.addTransaction(amount: amount, type: type, category: cat, account: acc, date: d, note: note, tags: tags)
            ids[label] = tx.id.uuidString
        }
        try await add("E1_同名分类_支出红包", 200, .expense, redExpSub, wx, date(2026, 1, 5, 10, 0), note: "给侄女红包")
        try await add("E2_同名分类_收入红包", 88, .income, redIncSub, wx, date(2026, 1, 5, 10, 30), note: "收到红包")
        try await add("E3_餐饮午餐_分位金额", Decimal(string: "19.99")!, .expense, lunchFood, wx, date(2026, 1, 6, 12, 0), note: "午饭 19.99")
        try await add("E4_出行午餐_千分位小数", Decimal(string: "1234.56")!, .expense, lunchTrip, zh, date(2026, 1, 7, 12, 0), note: "高铁午餐")
        try await add("E5_跨年午夜前", Decimal(string: "0.01")!, .expense, feeCat, zh, date(2025, 12, 31, 23, 59, 59), note: "跨年前一秒")
        try await add("E6_跨年午夜后", Decimal(string: "0.02")!, .expense, feeCat, zh, date(2026, 1, 1, 0, 0, 0), note: "跨年后零秒")
        try await add("E7_闰日", Decimal(string: "29.29")!, .expense, feeCat, zh, date(2024, 2, 29, 8, 0), note: "闰日")
        try await add("E8_中文emoji", Decimal(string: "66.60")!, .expense, feeCat, zh, date(2026, 2, 1, 8, 0), note: "🐱猫粮·狗粮🐶 café ☕ naïve")
        try await add("E9_引号", Decimal(string: "1.11")!, .expense, feeCat, zh, date(2026, 2, 2, 8, 0), note: "他说\"好\"，她说\"\"不行\"\"")
        try await add("E10_英文逗号", Decimal(string: "2.22")!, .expense, feeCat, zh, date(2026, 2, 3, 8, 0), note: "a,b,c")
        try await add("E11_备注内换行", Decimal(string: "3.33")!, .expense, feeCat, zh, date(2026, 2, 4, 8, 0), note: "第一行\n第二行")
        try await add("E12_空备注", Decimal(string: "4.44")!, .expense, feeCat, zh, date(2026, 2, 5, 8, 0))
        try await add("E13_标签含逗号和中文", Decimal(string: "5.55")!, .expense, feeCat, zh, date(2026, 2, 6, 8, 0), note: "带标签", tags: ["工作,午餐", "周末", "🐱"])
        try await add("E14_前后空格", Decimal(string: "6.66")!, .expense, feeCat, zh, date(2026, 2, 7, 8, 0), note: "  两边有空格  ")
        try await add("E15_制表符", Decimal(string: "7.77")!, .expense, feeCat, zh, date(2026, 2, 8, 8, 0), note: "a\tb")
        try await add("E16_分号", Decimal(string: "8.88")!, .expense, feeCat, zh, date(2026, 2, 9, 8, 0), note: "x;y;z")
        let inst = try await repo.addInstallmentTransactions(totalAmount: Decimal(string: "1000.01")!, feePerPeriod: Decimal(string: "0.50")!, periods: 3, type: .expense,
                                                             category: feeCat, account: zh, startDate: date(2026, 3, 1, 9, 0), note: "分期含手续费")
        for (i, t) in inst.enumerated() { ids["E17_分期\(i + 1)"] = t.id.uuidString }
        let tr = try repo.createTransfer(from: zh, to: wx, amount: Decimal(string: "999.99")!, fee: Decimal(string: "0.01")!, date: date(2026, 3, 2, 9, 0), note: "转账含分")
        ids["E18_转账出"] = tr.outTransaction.id.uuidString
        ids["E19_转入"] = tr.inTransaction.id.uuidString
        ids["E20_转账手续费"] = tr.feeTransaction?.id.uuidString ?? ""
        let big = try await repo.addTransaction(amount: 500, type: .expense, category: feeCat, account: wx, date: date(2026, 3, 3, 9, 0), note: "多图小票")
        ids["E21_多图小票"] = big.id.uuidString
        _ = try await repo.attachReceipt(to: big, imageData: Self.makeJPEG(hue: 0.3), source: .camera)
        _ = try await repo.attachReceipt(to: big, imageData: Self.makeJPEG(hue: 0.6), source: .photoLibrary)
        let big2 = try await repo.addTransaction(amount: 500, type: .expense, category: feeCat, account: wx, date: date(2026, 3, 3, 9, 1), note: "多图小票")
        ids["E22_多图小票同分钟"] = big2.id.uuidString
        _ = try await repo.attachReceipt(to: big2, imageData: Self.makeJPEG(hue: 0.9), source: .camera)
        let r1 = try await repo.addRefundTransaction(original: big, amount: Decimal(string: "0.01")!, date: date(2026, 3, 10, 9, 0))
        ids["E23_分位退款"] = r1.id.uuidString

        let A = await snapshot(label: "E_source")
        Evidence.json("E_ids.json", ids)
        let csvURL = try await DataExportService.shared.generateExportFile(format: .csv, dateRange: nil)
        Evidence.copy(csvURL, as: "E_export.csv")
        let zipURL = try await DataExportService.shared.generateExportFile(format: .csv, dateRange: nil, includeReceipts: true)
        Evidence.copy(zipURL, as: "E_export_receipts.zip")

        try await wipeToFreshInstall()
        let flow = try await runUserFlow(fileURL: csvURL)
        Evidence.json("E_import_preview.json", flow.preview)
        Evidence.json("E_import_result.json", resultDict(flow.result))
        let B = await snapshot(label: "E_after_import")
        let bRows = B["transactions"] as! [[String: Any]]
        let recon = Self.reconcile(aRows: A["transactions"] as! [[String: Any]], bRows: bRows, ids: ids)
        Evidence.json("recon_edge.json", recon)
        S["3a_summary"] = recon["summary"]!
        S["3a_result"] = resultDict(flow.result)
        S["3a_preview_plan_create_sub"] = flow.preview["planCreateSub"] ?? ""
        S["3a_note_fidelity"] = bRows.filter { ["1.11", "3.33", "6.66", "7.77", "5.55"].contains($0["amount"] as! String) }
            .map { "\($0["amount"]!)→「\($0["note"]!)」 tags=\($0["tags"]!)" }
        S["3a_categories_created_by_import"] = (B["categories"] as! [[String: Any]]).filter { ($0["importBatchId"] as! String) != "" }.map { "\($0["type"]!)/\($0["parent"]!)/\($0["name"]!) icon=\($0["icon"]!) color=\($0["color"]!)" }
        S["3a_accounts_created_by_import"] = (B["accounts"] as! [[String: Any]]).filter { ($0["importBatchId"] as! String) != "" }.map { "\($0["name"]!) type=\($0["type"]!) icon=\($0["icon"]!) color=\($0["color"]!) initial=\($0["initialBalance"]!)" }
        S["3a_month_stats_after"] = B["monthStats"] ?? []
        S["3a_receipt_rows_after"] = bRows.filter { $0["note"] as! String == "多图小票" }.map { "receipts=\($0["receiptCount"]!)" }

        // 3a' 含小票 ZIP 导回：小票能不能回来
        try await wipeToFreshInstall()
        let extracted = try BillArchiveExtractor.extract(archiveURL: zipURL)
        S["3a_zip_extracted_file"] = extracted.lastPathComponent
        let zflow = try await runUserFlow(fileURL: extracted)
        S["3a_zip_import_result"] = resultDict(zflow.result)
        S["3a_zip_receipts_restored"] = liveCount("TransactionAttachment", filterDeleted: false)

        // 3b 人为改坏的 HOLO 格式样本（CRLF；混合坏行）→ 每笔拒绝原因与行号
        var bad = "日期,时间,类型,金额,一级分类,二级分类,账户,备注,标签,分期\r\n"
        // 金额各不相同（指纹不含时间/备注，金额相同会被去重吞掉，看不到每行的真实表现）
        let badLines: [(String, String)] = [
            ("2026/03/14,12:30,支出,35.50,餐饮,午餐,微信,正常行,,", "正常行"),
            ("2026/03/14,12:30,支出,abc,餐饮,午餐,微信,金额非数字,,", "金额非数字"),
            ("2026/03/14,12:30,支出,0,餐饮,午餐,微信,金额为零,,", "金额为零"),
            ("2026/03/14,12:30,支出,-50,餐饮,午餐,微信,负数金额,,", "负数金额"),
            ("2026/03/14,12:30,支出,,餐饮,午餐,微信,金额为空,,", "金额为空"),
            (",12:30,支出,10.01,餐饮,午餐,微信,日期为空,,", "日期为空"),
            ("2026/13/45,12:30,支出,10.02,餐饮,午餐,微信,日期非法,,", "日期非法"),
            ("2026/02/30,12:30,支出,10.03,餐饮,午餐,微信,2月30日,,", "2月30日"),
            ("2026/03/14,25:61,支出,10.04,餐饮,午餐,微信,时间非法,,", "时间非法"),
            ("2026/03/14,12:30,,10.05,餐饮,午餐,微信,类型为空,,", "类型为空"),
            ("2026/03/14,12:30,消费,10.06,餐饮,午餐,微信,类型词未收录正数,,", "类型词未收录正数"),
            ("2026/03/14,12:30,消费,-10.07,餐饮,午餐,微信,类型词未收录负数,,", "类型词未收录负数"),
            ("2026/03/14,12:30,支出,10.08,,,微信,分类为空,,", "分类为空"),
            ("2026/03/14,12:30,支出,10.09,餐饮,,微信,二级为空,,", "二级为空"),
            ("2026/03/14,12:30,支出,10.10,餐饮,午餐,,账户为空,,", "账户为空"),
            ("2026/03/14,12:30,支出,\"¥1,234.56\",餐饮,午餐,微信,千分位货币符(带引号),,", "千分位货币符带引号"),
            ("2026/03/14,12:30,支出,¥1,234.56,餐饮,午餐,微信,千分位货币符(无引号),,", "千分位货币符无引号"),
            ("2026/03/14,12:30,支出,\"(128.50)\",餐饮,午餐,微信,会计负数括号,,", "会计负数括号"),
            ("2026/03/14,12:30,支出,35,50,餐饮,午餐,微信,欧式小数逗号会多一列,,", "欧式小数逗号多一列"),
            ("2026年3月14日,12:30,支出,10.11,餐饮,午餐,微信,中文日期,,", "中文日期"),
            ("20260314,12:30,支出,10.12,餐饮,午餐,微信,紧凑日期,,", "紧凑日期"),
            ("03/04/2026,12:30,支出,10.13,餐饮,午餐,微信,月日年歧义,,", "月日年歧义"),
            ("2026/03/14,12:30,支出,10.14,餐饮,午餐,微信,\"备注带\"\"引号\"\"\",,", "备注带引号"),
            ("2026/03/14,12:30,支出,10.15,餐饮,午餐,微信,\"备注带,逗号\",,", "备注带逗号"),
            ("2026/03/14,12:30,支出,10.16,餐饮,午餐,微信,\"备注带\n换行\",,", "备注带换行"),
            ("2026/03/14,12:30,支出,10.17,餐饮,午餐,微信,标签含分号, a;b ,", "标签含分号"),
            ("2026/03/14,12:30,支出,10.18,餐饮,午餐,微信,分期写法, ,3/12", "分期写法"),
            ("extra", "孤立单词行"),
            ("2026/03/14,12:30,支出,10.19,餐饮,午餐,微信,坏行后正常行,,", "坏行后正常行"),
        ]
        for (line, _) in badLines { bad += line + "\r\n" }
        S["3b_row_index"] = Dictionary(uniqueKeysWithValues: badLines.enumerated().map { (String($0.offset + 2), $0.element.1) })
        let badURL = Evidence.dir.appendingPathComponent("bad_mixed_crlf.csv")
        try bad.data(using: .utf8)!.write(to: badURL)
        try await wipeToFreshInstall()
        let bSummary = try DataImportService.shared.scanCSV(url: badURL)
        S["3b_scan"] = ["totalRows": bSummary.totalRows, "parseable": bSummary.parseableCount, "failed": bSummary.failedCount,
                        "topFailures": bSummary.topFailures.map { "\($0.index):\($0.error)" },
                        "warnings": bSummary.warnings.map { "\($0.rowIndex) [\($0.severity == .blocking ? "阻断" : "提示")] \($0.message)" }]
        let bvm = ImportPreviewViewModel(fileURL: badURL, onComplete: { _ in }, dismiss: {})
        bvm.performScan()
        for _ in 0..<600 where bvm.scanSummary == nil || bvm.isParsing { try await Task.sleep(nanoseconds: 50_000_000) }
        S["3b_preview_button"] = bvm.importButtonText
        S["3b_canImport_without_confirm"] = bvm.canImport
        S["3b_blocking_count"] = bvm.blockingWarnings.count
        bvm.confirmAllDateFallbacks()
        S["3b_canImport_after_confirm"] = bvm.canImport
        let bImport = try await directImport(fileURL: badURL, policy: .skipDuplicates)
        S["3b_import_result"] = resultDict(bImport)
        let bSnap = await snapshot(label: "E_bad_mixed_after")
        S["3b_imported_rows"] = (bSnap["transactions"] as! [[String: Any]]).map {
            "\($0["date"]!)|\($0["rawType"]!)|\($0["amount"]!)|\($0["primary"]!)/\($0["sub"]!)|\($0["account"]!)|「\($0["note"]!)」|tags=\($0["tags"]!)|inst=\($0["installment"]!)"
        }

        // 3c 外部通用格式：日月颠倒 / 类型词未收录默认收入 / 两笔相同被吃
        let generic = "日期,类型,金额,分类,账户,备注\n" +
            "03/04/2026,消费,100,餐饮,现金,欧洲格式应为4月3日\n" +
            "25/12/2026,消费,100,餐饮,现金,日大于12可正确解析\n" +
            "2026-05-06,消费,200,购物,现金,类型词未收录的正数金额\n" +
            "2026-05-07,转账,300,转账,现金,类型词含转不含收付\n" +
            "2026-05-08,入账,400,工资,现金,类型词含入\n" +
            "2026-05-08,支出,30,交通,现金,两笔相同之一\n" +
            "2026-05-08,支出,30,交通,现金,两笔相同之二\n" +
            "2026-05-09,支出,12.34,交通,现金,尾数分\n"
        let genericURL = Evidence.text("generic_external.csv", generic)
        try await wipeToFreshInstall()
        let gflow = try await runUserFlow(fileURL: genericURL)
        S["3c_generic_result"] = resultDict(gflow.result)
        S["3c_generic_template"] = gflow.preview["detectedTemplate"] ?? ""
        let gSnap = await snapshot(label: "E_generic_after")
        S["3c_generic_rows"] = (gSnap["transactions"] as! [[String: Any]]).map { "\($0["date"]!)|\($0["rawType"]!)|\($0["amount"]!)|\($0["primary"]!)/\($0["sub"]!)|「\($0["note"]!)」" }

        // 3d 账户同名：产品是否允许建两个同名账户
        do {
            _ = try repo.addAccount(name: "现金", type: .cash, initialBalance: 0)
            S["3d_same_name_account"] = "allowed"
        } catch {
            S["3d_same_name_account"] = "rejected: \(error.localizedDescription)"
        }

        // 3e 同名不同类型的两个账户（3d 显示产品允许）：导回后是否被合并
        try await wipeToFreshInstall()
        do {
            let cashA = try repo.addAccount(name: "备用金", type: .cash, initialBalance: 100)
            let digiA = try repo.addAccount(name: "备用金", type: .digital, initialBalance: 200)
            S["3e_same_name_diff_type_allowed"] = true
            let sub = category(named: "午餐", type: .expense, parent: category(named: "餐饮", type: .expense))!
            _ = try await repo.addTransaction(amount: 11, type: .expense, category: sub, account: cashA, date: date(2026, 6, 1, 10, 0), note: "现金备用金买的")
            _ = try await repo.addTransaction(amount: 22, type: .expense, category: sub, account: digiA, date: date(2026, 6, 2, 10, 0), note: "数字备用金买的")
            let eURL = try await DataExportService.shared.generateExportFile(format: .csv, dateRange: nil)
            Evidence.copy(eURL, as: "E_same_name_accounts_export.csv")
            try await wipeToFreshInstall()
            _ = try await runUserFlow(fileURL: eURL)
            let eSnap = await snapshot(label: "E_same_name_accounts_after")
            let same = (eSnap["accounts"] as! [[String: Any]]).filter { $0["name"] as! String == "备用金" }
            S["3e_accounts_named_备用金_in_B"] = same.map { "type=\($0["type"]!) initial=\($0["initialBalance"]!) balance=\($0["balance"]!)" }
            S["3e_rows_in_B"] = (eSnap["transactions"] as! [[String: Any]]).map { "\($0["account"]!)|\($0["amount"]!)|\($0["note"]!)" }
        } catch {
            S["3e_same_name_diff_type_allowed"] = "rejected: \(error.localizedDescription)"
        }

        Evidence.json("S3_edge.json", S)
        Evidence.log("场景3 完成 \(S.keys.sorted())")
    }

    // MARK: - 场景 4：规模

    /// 固定种子合成账本 CSV：多个账户、36 个月、金额全局唯一（排除指纹碰撞的干扰）
    private func makeScaleCSV(rows: Int, seed: UInt64, months: Int = 36) -> URL {
        var rng = LCG(seed: seed)
        let accounts = ["招行储蓄卡", "微信零钱", "支付宝", "现金", "招行信用卡"]
        let expenseCats: [(String, String)] = [("餐饮", "早餐"), ("餐饮", "午餐"), ("餐饮", "晚餐"), ("交通", "公交"), ("交通", "打车"),
                                               ("购物", "数码"), ("购物", "日用"), ("居住", "房租"), ("娱乐", "电影"), ("医疗", "药品")]
        let incomeCats: [(String, String)] = [("工资收入", "工资"), ("其他收入", "红包"), ("其他收入", "理财")]
        var lines: [String] = ["日期,时间,类型,金额,一级分类,二级分类,账户,备注,标签,分期"]
        lines.reserveCapacity(rows + 1)
        let start = date(2024, 1, 1, 0, 0)
        for i in 0..<rows {
            let dayOffset = (i * (months * 30)) / max(rows, 1)
            let d = Self.shanghai.date(byAdding: .day, value: dayOffset, to: start)!
            let c = Self.shanghai.dateComponents([.year, .month, .day], from: d)
            let minuteOfDay = (i / max(rows / 1440, 1)) % 1440
            let hh = minuteOfDay / 60, mm = minuteOfDay % 60
            let isIncome = rng.below(7) == 0
            let cat = isIncome ? incomeCats[rng.below(incomeCats.count)] : expenseCats[rng.below(expenseCats.count)]
            let amountCents = i + 1
            let account = accounts[rng.below(accounts.count)]
            let note = isIncome ? "工资入账" : ["外卖", "地铁", "超市", "咖啡", "网购"][rng.below(5)]
            lines.append(String(format: "%04d/%02d/%02d,%02d:%02d,%@,%d.%02d,%@,%@,%@,%@,,",
                                c.year!, c.month!, c.day!, hh, mm, isIncome ? "收入" : "支出", amountCents / 100, amountCents % 100,
                                cat.0, cat.1, account, note))
        }
        return Evidence.text("scale_\(rows)_\(seed).csv", lines.joined(separator: "\n") + "\n")
    }

    private func runScale(rows: Int, seed: UInt64) async throws -> [String: Any] {
        var S: [String: Any] = ["rows": rows, "seed": seed]
        let csv = makeScaleCSV(rows: rows, seed: seed)
        S["fileBytes"] = fileSize(csv)
        S["fileRows"] = (try String(contentsOf: csv, encoding: .utf8)).split(separator: "\n").count - 1

        // 阶段 1：空库导入合成文件（这就是「源库」）
        try await wipeToFreshInstall()
        var t = Date()
        let imp1 = try await directImport(fileURL: csv, policy: .skipDuplicates)
        S["1_import_source_seconds"] = Date().timeIntervalSince(t)
        S["1_import_source_result"] = resultDict(imp1)
        S["1_footprint_mb_after"] = memoryFootprintMB()
        S["1_live_tx"] = liveCount("Transaction")
        let srcSnap = await snapshot(label: "SCALE_\(rows)_source", includeRows: false)
        S["1_source_month_stats"] = srcSnap["monthStats"] ?? []
        S["1_source_accounts"] = (srcSnap["accounts"] as! [[String: Any]]).map { "\($0["name"]!)=\($0["balance"]!)" }

        // 阶段 2：导出
        t = Date()
        let exportURL = try await DataExportService.shared.generateExportFile(format: .csv, dateRange: nil)
        S["2_export_seconds"] = Date().timeIntervalSince(t)
        S["2_footprint_mb_after"] = memoryFootprintMB()
        S["2_export_file"] = exportURL.lastPathComponent
        S["2_export_bytes"] = fileSize(exportURL)
        S["2_export_rows"] = (try String(contentsOf: exportURL, encoding: .utf8)).split(separator: "\n").count - 1
        if rows <= 10_000 { Evidence.copy(exportURL, as: "scale_\(rows)_export.csv") }

        // 阶段 3：空库 → 扫描（预览）→ 导入导出文件
        try await wipeToFreshInstall()
        t = Date()
        let summary = try DataImportService.shared.scanCSV(url: exportURL)
        S["3_scan_seconds"] = Date().timeIntervalSince(t)
        S["3_scan_summary"] = ["totalRows": summary.totalRows, "parseable": summary.parseableCount, "failed": summary.failedCount,
                               "headers": summary.headers, "installmentGroups": summary.installmentInfo?.groups.count ?? 0]
        S["3_footprint_mb_after_scan"] = memoryFootprintMB()
        t = Date()
        let imp2 = try await repo.streamImportTransactions(
            url: exportURL, fieldMapping: summary.fieldMapping, detectedTemplate: summary.detectedTemplate,
            headers: summary.headers, expectedTotalRows: summary.totalRows, duplicatePolicy: .skipDuplicates,
            billInfo: summary.billInfo, installmentAssignments: summary.installmentInfo?.assignments ?? [:]
        ) { _, _ in }
        S["3_import_seconds"] = Date().timeIntervalSince(t)
        S["3_import_result"] = resultDict(imp2)
        S["3_footprint_mb_after_import"] = memoryFootprintMB()
        let tgtSnap = await snapshot(label: "SCALE_\(rows)_target", includeRows: false)
        S["3_target_month_stats"] = tgtSnap["monthStats"] ?? []
        S["3_target_accounts"] = (tgtSnap["accounts"] as! [[String: Any]]).map { "\($0["name"]!)=\($0["balance"]!)" }
        S["3_reopened"] = reopenedCounts()
        S["3_live_tx"] = liveCount("Transaction")

        // 阶段 4：重复导入
        t = Date()
        let imp3 = try await repo.streamImportTransactions(
            url: exportURL, fieldMapping: summary.fieldMapping, detectedTemplate: summary.detectedTemplate,
            headers: summary.headers, expectedTotalRows: summary.totalRows, duplicatePolicy: .skipDuplicates,
            billInfo: summary.billInfo, installmentAssignments: summary.installmentInfo?.assignments ?? [:]
        ) { _, _ in }
        S["4_reimport_seconds"] = Date().timeIntervalSince(t)
        S["4_reimport_result"] = resultDict(imp3)
        S["4_live_tx"] = liveCount("Transaction")
        S["4_footprint_mb_end"] = memoryFootprintMB()

        // 逐月差额（源库 vs 目标库）
        let srcMonths = (srcSnap["monthStats"] as! [[String: Any]]).reduce(into: [String: [String: Any]]()) { $0[$1["month"] as! String] = $1 }
        let tgtMonths = (tgtSnap["monthStats"] as! [[String: Any]]).reduce(into: [String: [String: Any]]()) { $0[$1["month"] as! String] = $1 }
        var diffs: [[String: Any]] = []
        var totalSrcExpense = Decimal(0), totalTgtExpense = Decimal(0), totalSrcIncome = Decimal(0), totalTgtIncome = Decimal(0)
        for (m, s) in srcMonths.sorted(by: { $0.key < $1.key }) {
            let tg = tgtMonths[m] ?? [:]
            let se = Decimal(string: s["expense"] as! String)!, te = Decimal(string: tg["expense"] as? String ?? "0")!
            let si = Decimal(string: s["income"] as! String)!, ti = Decimal(string: tg["income"] as? String ?? "0")!
            totalSrcExpense += se; totalTgtExpense += te; totalSrcIncome += si; totalTgtIncome += ti
            if se != te || si != ti || (s["count"] as! Int) != (tg["count"] as? Int ?? -1) {
                diffs.append(["month": m, "srcExpense": dec(se), "tgtExpense": dec(te), "srcIncome": dec(si), "tgtIncome": dec(ti),
                              "srcCount": s["count"]!, "tgtCount": tg["count"] ?? -1])
            }
        }
        S["monthly_diffs"] = diffs
        S["totals"] = ["srcExpense": dec(totalSrcExpense), "tgtExpense": dec(totalTgtExpense),
                       "srcIncome": dec(totalSrcIncome), "tgtIncome": dec(totalTgtIncome)]
        Evidence.json("S4_scale_\(rows).json", S)
        Evidence.log("场景4 rows=\(rows) 完成")
        return S
    }

    func test_04_ScaleSmallAndBoundaries() async throws {
        var S: [String: Any] = [:]
        S["small_1000"] = try await runScale(rows: 1_000, seed: 20261227)
        // 批量边界：流式导入 500 条/存 → 499 / 500 / 501 / 1000 / 1001
        for n in [499, 500, 501, 1000, 1001] {
            try await wipeToFreshInstall()
            let csv = makeScaleCSV(rows: n, seed: 99)
            let r = try await directImport(fileURL: csv, policy: .skipDuplicates)
            S["boundary_\(n)"] = ["success": r.successCount, "skipped": r.skippedDuplicateCount, "failed": r.failedItems.count,
                                  "live": liveCount("Transaction"), "reopened": reopenedCounts()["Transaction"] ?? -1]
        }
        Evidence.json("S4_scale_small.json", S)
        Evidence.log("场景4 小样本+边界 完成")
    }

    func test_04_Scale10k() async throws { _ = try await runScale(rows: 10_000, seed: 20261227) }
    func test_04_Scale100k() async throws { _ = try await runScale(rows: 100_000, seed: 20261227) }

    // MARK: - 场景 2（续）：真实进程强杀

    /// 第一阶段：导入 1200 行文件，进度到 550（首批 500 已存盘）时对自身 SIGKILL
    func test_05_KillMidImport() async throws {
        guard stage == "kill" else { throw XCTSkip("仅在 LEDGER_STAGE=kill 时运行") }
        try await wipeToFreshInstall()
        let csv = makeScaleCSV(rows: 1_200, seed: 777)
        Evidence.copy(csv, as: "kill_1200.csv")
        let file = Evidence.dir.appendingPathComponent("kill_1200.csv")
        let summary = try DataImportService.shared.scanCSV(url: file)
        Evidence.log("kill 阶段 1 开始：1200 行，进度到 550 时自杀")
        _ = try await repo.streamImportTransactions(
            url: file, fieldMapping: summary.fieldMapping, detectedTemplate: summary.detectedTemplate,
            headers: summary.headers, expectedTotalRows: summary.totalRows, duplicatePolicy: .skipDuplicates,
            billInfo: summary.billInfo, installmentAssignments: [:]
        ) { current, _ in
            if current >= 550 {
                Evidence.log("进度 \(current) → SIGKILL 自身（首批 500 已 save，501-\(current) 未保存）")
                _ = kill(getpid(), SIGKILL)
            }
        }
        XCTFail("应当已被 SIGKILL，走到这里说明强杀未发生")
    }

    /// 第二阶段：重开后核对已持久化条数、批次记录、重试是否补齐
    func test_06_AfterKill() async throws {
        guard stage == "kill" else { throw XCTSkip("仅在 LEDGER_STAGE=kill 时运行") }
        var S: [String: Any] = [:]
        S["live_tx_after_kill"] = liveCount("Transaction")
        S["reopened_after_kill"] = reopenedCounts()
        S["batch_records_after_kill"] = ImportBatchRecordService.recentWithin24h().count
        S["categories_after_kill"] = liveCount("Category")
        S["accounts_after_kill"] = liveCount("Account")
        let file = Evidence.dir.appendingPathComponent("kill_1200.csv")
        let retry = try await runUserFlow(fileURL: file)
        S["retry_preview_button"] = retry.preview["buttonText"] ?? ""
        S["retry_result"] = resultDict(retry.result)
        S["live_tx_after_retry"] = liveCount("Transaction")
        S["batch_records_after_retry"] = ImportBatchRecordService.recentWithin24h().count
        Evidence.json("S2_kill.json", S)
        Evidence.log("kill 阶段 2 完成 \(S.keys.sorted())")
    }
}
