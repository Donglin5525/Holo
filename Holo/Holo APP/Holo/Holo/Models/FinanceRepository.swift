//
//  FinanceRepository.swift
//  Holo
//
//  记账功能数据仓库
//  所有 Core Data 操作均在主线程 viewContext 执行，避免跨线程访问导致 EXC_BAD_ACCESS
//

import Foundation
import CoreData
import CloudKit
#if canImport(UIKit)
import BackgroundTasks
#endif
import os.log

/// 记账功能数据仓库
/// 使用 @MainActor 保证所有操作在主线程执行，返回的对象可在 UI 中安全使用
@MainActor
class FinanceRepository {
    
    // MARK: - Singleton
    
    static let shared = FinanceRepository()
    
    // MARK: - Properties

    /// 主上下文（主线程），UI 相关读写均使用此上下文
    /// 延迟初始化，避免 init 时触发 Core Data
    lazy var context: NSManagedObjectContext = CoreDataStack.shared.viewContext

    // MARK: - Initialization

    /// init 不做任何 I/O 操作，避免阻塞主线程
    /// 所有数据操作延迟到 setup() 中执行
    private init() {}

    /// 模块内测试入口，避免日历等集成测试读写真实数据库。
    init(context: NSManagedObjectContext) {
        self.context = context
    }

    /// setup 幂等标记（2026-10-09 C2）：setup 有多个生产调用点（App 启动/账本页/
    /// AI 路由/组件快照/截图种子），旧实现每次调用都 force 首扫，多入口叠加会把
    /// 全实体扫描越开越多。现在只有进程内首次调用做种子/迁移/首扫。
    /// 实例级（测试用 init(context:) 注入的独立实例互不影响）。
    private var isSetupComplete = false

    /// 分类层级名称缓存（objectID → 一级/二级名称）。
    /// 同一个分类会被成千上万笔流水反复解析（记忆信号、理解数据源、财务规律挖掘都按流水逐笔调用）；
    /// 原先每次都按 parentId 查一次库——上万笔就是上万次主线程查询（2026-11-24 性能剖析实锤：
    /// 启动后约 1.8 秒处接近 0.9 秒的主线程卡顿，主因在这里）。分类极少变动：
    /// 上下文里任何分类的新增/修改/刷新/删除通知到来时清空，下次调用重建。
    private var categoryNameCache: [NSManagedObjectID: (primary: String, sub: String?)] = [:]
    private var categoryChangeObserver: NSObjectProtocol?

    deinit {
        if let categoryChangeObserver {
            NotificationCenter.default.removeObserver(categoryChangeObserver)
        }
    }

    /// 延迟初始化：触发 Core Data → seed
    /// 在首次使用 FinanceRepository 时调用；重复调用无副作用
    func setup() {
        guard !isSetupComplete else { return }
        isSetupComplete = true
        _ = context          // 触发 lazy var → CoreDataStack.shared.viewContext
        seedDefaultData()
        softDeleteOrphanPendingCategories()
        migrateLegacyInstallmentNotes()
        migrateFixedExpenseSemantics()
        migrateCardToCreditCard()
        migrateLegacyReconciliationAdjustments()
        scheduleDuplicateScan(force: true)
        registerCloudRestoreRepairIfNeeded()
    }

    /// 卸载重装后 iCloud 数据晚于种子落地：远端变更防抖后清理「误种复活的默认行」
    private static var cloudRepairObserver: NSObjectProtocol?
    private static var cloudRepairDebounce: Task<Void, Never>?

    private func registerCloudRestoreRepairIfNeeded() {
        guard Self.cloudRepairObserver == nil else { return }
        Self.cloudRepairObserver = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange,
            object: CoreDataStack.shared.persistentContainer.persistentStoreCoordinator,
            queue: nil
        ) { _ in
            Task { @MainActor in
                Self.scheduleCloudRestoreRepair()
            }
        }
    }

    @MainActor
    private static func scheduleCloudRestoreRepair() {
        cloudRepairDebounce?.cancel()
        cloudRepairDebounce = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            FinanceRepository.shared.scheduleDuplicateScanOnMain(force: false)
        }
    }

    // MARK: - 同步副本修复（后台执行）

    /// 副本合并的全量扫描较重（六实体全表 + 重复组逐行查同步身份），
    /// 重装后 iCloud 回导期间 remote change 通知可能每几秒一批，
    /// 在 viewContext（主线程）同步跑会把 UI 反复锤死。主线程绝不同步执行扫描：
    /// 这里只做调度，实际扫描（含误种清理）全部在后台 context 跑完，
    /// 删除落库后由 automaticallyMergesChangesFromParent 自动合并回主上下文。
    private static let scanLogger = Logger(subsystem: "com.holo.app", category: "FinanceDuplicateScan")
    /// 调度状态机（纯值，单测覆盖）。旧实现（2026-10-09 C2 之前）：force 可绕过
    /// 「正在扫」、300s 宽限到期还放行新扫——多入口 setup 叠加时全实体扫描并发
    /// 争抢数据库与 CPU。现语义：in-flight 硬门禁（force 也只跳过冷却）；
    /// 扫描中的新变化记 pending 结束后补一轮；完成回调按 runID 对身份。
    private static var scanGate = DuplicateScanGate(minScanInterval: 60)
    /// 僵死只记异常日志不重开（单工作者不可破）；超时值沿用旧宽限
    private static let scanStuckLogThreshold: TimeInterval = 300

    /// 调度一轮副本修复（任意线程可调）。force 只跳过冷却，不绕过单工作者门禁。
    private func scheduleDuplicateScan(force: Bool = false) {
        Task { @MainActor in
            FinanceRepository.shared.scheduleDuplicateScanOnMain(force: force)
        }
    }

    /// 节流 + 单工作者 + 起后台任务；状态只在主线程读写，无需加锁。
    @MainActor
    private func scheduleDuplicateScanOnMain(force: Bool) {
        switch Self.scanGate.request(force: force, now: Date()) {
        case .start(let runID):
            self.beginScanRun(runID: runID)
        case .markPending:
            Self.scanLogger.notice("副本扫描进行中：新请求记 pending（force=\(force, privacy: .public)）")
        case .dropped:
            break
        }
    }

    @MainActor
    private func beginScanRun(runID: UUID) {
        Self.scanLogger.notice("副本扫描开始 run=\(runID)")
        // 僵死观察：超时只记异常日志，保持单工作者不重开（防叠跑优先于自愈）
        let threshold = Self.scanStuckLogThreshold
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(threshold))
            if Self.scanGate.isRunning(runID: runID) {
                Self.scanLogger.error("副本扫描超 \(Int(threshold))s 未结束，保持单工作者不重开 run=\(runID)")
            }
        }
        let container = CoreDataStack.shared.persistentContainer
        let repairHierarchies = FinanceCategoryRepairCatalog.standardHierarchies()
        container.performBackgroundTask { bgContext in
            self.runRepairPass(on: bgContext, repairHierarchies: repairHierarchies)
            Task { @MainActor in
                self.completeScanRun(runID: runID)
            }
        }
    }

    @MainActor
    private func completeScanRun(runID: UUID) {
        switch Self.scanGate.finish(runID: runID, now: Date()) {
        case .start(let nextID):
            Self.scanLogger.notice("副本扫描结束，补做 pending 一轮 run=\(nextID)")
            self.beginScanRun(runID: nextID)
        case .dropped:
            Self.scanLogger.notice("副本扫描结束 run=\(runID)")
        case .markPending:
            break   // finish 不返回此值，穷尽分支
        }
    }

    /// 后台 context 队列内执行：先清误种默认行，再合并同步副本（财务+习惯两域）。
    /// 全程不触碰 viewContext；有删除时回主线程广播刷新。
    /// 每轮结果无条件进日志（节流下每分钟最多一行）：真机上「清不动」时
    /// 靠它区分「没在跑 / 全组等同步身份 / 全组内容冲突」三种卡点。
    nonisolated private func runRepairPass(on bgContext: NSManagedObjectContext,
                                         repairHierarchies: [FinanceCategoryRepairHierarchy]) {
        SeedRevivalRepair.repairIfNeeded(context: bgContext)
        do {
            let orphanResult = try CategoryOrphanRepair.repair(in: bgContext)
            if orphanResult.restoredParents > 0 || orphanResult.danglingChildren > 0 {
                NSLog("孤儿分类修复：联动恢复父一级 %d，悬空子分类 %d（悬空项需人工排查同步链）",
                      orphanResult.restoredParents, orphanResult.danglingChildren)
                if orphanResult.restoredParents > 0 {
                    Task { @MainActor in
                        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                    }
                }
            }
        } catch {
            NSLog("孤儿分类修复未保存：%@", error.localizedDescription)
        }
        do {
            let directory = URL.applicationSupportDirectory.appendingPathComponent("FinanceCategoryRepairReceipts", isDirectory: true)
            let result = try CategoryParentRepairService.repairAutomatically(in: bgContext,
                hierarchies: repairHierarchies, receiptDirectory: directory)
            if result.repairedGroups > 0 {
                NSLog("分类父级自动恢复：%d 组，%d 个分类", result.repairedGroups, result.repairedCategories)
                Task { @MainActor in
                    NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                }
            }
            if result.deferredGroups > 0 {
                NSLog("分类父级诊断：%d 组缺少可靠归属证据，保留原数据供开发排查", result.deferredGroups)
            }
        } catch {
            NSLog("分类父级自动恢复未保存：%@", error.localizedDescription)
        }
        guard let cloudContainer = CoreDataStack.shared.persistentContainer as? NSPersistentCloudKitContainer else { return }
        do {
            let catDupResult = try CategoryDuplicateRepair.repair(in: bgContext) { objectID in
                cloudContainer.recordID(for: objectID)?.recordName
            }
            if catDupResult.totalRemoved > 0 || catDupResult.conflictingGroups > 0 || catDupResult.deferredGroups > 0 {
                NSLog("分类语义重复合并：合并 %d 组，移除一级 %d 二级 %d，改挂交易 %d 子分类 %d 预算 %d 固定支出 %d 小账明细 %d，冲突保留 %d，等同步身份 %d",
                      catDupResult.mergedGroups, catDupResult.removedPrimary, catDupResult.removedSecondary,
                      catDupResult.remappedTransactions, catDupResult.remappedChildren,
                      catDupResult.remappedBudgets, catDupResult.remappedProjects, catDupResult.remappedLineItems,
                      catDupResult.conflictingGroups, catDupResult.deferredGroups)
            }
            if catDupResult.totalRemoved > 0 {
                CategoryDuplicateRepair.recordPendingMergeNotice(mergedGroups: catDupResult.mergedGroups)
                Task { @MainActor in
                    NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                }
            }
        } catch {
            NSLog("分类语义重复合并未保存：%@", error.localizedDescription)
        }
        do {
            let result = try FinanceDuplicateRepair.repair(in: bgContext) { objectID in
                cloudContainer.recordID(for: objectID)?.recordName
            }
            NSLog("财务同步副本修复：移除 %d，改挂 %d，冲突保留 %d，等同步身份 %d",
                  result.removed, result.remapped, result.conflictingGroups, result.deferredGroups)
            if result.removed > 0 {
                // 云端导入可能带来新账单/账户（新设备首启导入晚于首载）：广播刷新让
                // 账本/分析页重查，否则财务列表会停在空态。仓库无内存缓存，视图本就
                // 靠该通知重查，广播是唯一需要的动作。
                Task { @MainActor in
                    NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                }
            }
        } catch {
            NSLog("财务同步副本修复未保存：%@", error.localizedDescription)
        }
        do {
            let habitResult = try HabitDuplicateRepair.repair(in: bgContext) { objectID in
                cloudContainer.recordID(for: objectID)?.recordName
            }
            NSLog("习惯同步副本修复：移除 %d，记录改挂 %d，记录副本删 %d，冲突保留 %d，等同步身份 %d",
                  habitResult.removed, habitResult.remapped, habitResult.removedRecords,
                  habitResult.conflictingGroups, habitResult.deferredGroups)
            if habitResult.removed > 0 {
                Task { @MainActor in
                    NotificationCenter.default.post(name: .habitDataDidChange, object: nil)
                }
            }
        } catch {
            NSLog("习惯同步副本修复未保存：%@", error.localizedDescription)
        }
        do {
            let thoughtResult = try ThoughtDuplicateRepair.repair(in: bgContext) { objectID in
                cloudContainer.recordID(for: objectID)?.recordName
            }
            NSLog("想法同步副本修复：移除 %d，标签主题并回 %d，挂子行改挂 %d，冲突保留 %d，等同步身份 %d",
                  thoughtResult.removed, thoughtResult.reattachedTags, thoughtResult.reattachedChildren,
                  thoughtResult.conflictingGroups, thoughtResult.deferredGroups)
            if thoughtResult.removed > 0 {
                Task { @MainActor in
                    NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                }
            }
        } catch {
            NSLog("想法同步副本修复未保存：%@", error.localizedDescription)
        }
        do {
            // 全实体通用引擎：任务/洞察/纪念日/目标/聊天等其余全部 UUID 主键域的存量副本
            // 都在这里清（2026-09-10 任务筛选菜单重复项实锤后收口）。财务/习惯/想法三域
            // 由上面的手写修复器先行处理，引擎对它们只兜底空转。
            let globalResult = try GlobalDuplicateRepair.repair(in: bgContext) { objectID in
                cloudContainer.recordID(for: objectID)?.recordName
            }
            if !globalResult.removedByEntity.isEmpty {
                NSLog("全局同步副本修复：移除 %@，挂子行改挂 %d，共享目标并回 %d，冲突保留 %d，等同步身份 %d",
                      globalResult.removedByEntity.map { "\($0.key) \($0.value)" }.joined(separator: "、"),
                      globalResult.reattachedChildren, globalResult.reattachedShared,
                      globalResult.conflictingGroups, globalResult.deferredGroups)
            } else {
                NSLog("全局同步副本修复：移除 0，冲突保留 %d，等同步身份 %d",
                      globalResult.conflictingGroups, globalResult.deferredGroups)
            }
            if globalResult.removed > 0 {
                // C3a（2026-10-09）：按实际删除的实体精准失效所在域，不再六连发。
                // 域外实体由 domainNotifications 兜底退回全六域，不丢刷新。
                let domainNames = GlobalDuplicateRepair.domainNotifications(for: globalResult.removedByEntity)
                Task { @MainActor in
                    for name in domainNames {
                        NotificationCenter.default.post(name: name, object: nil)
                    }
                }
            }
        } catch {
            NSLog("全局同步副本修复未保存：%@", error.localizedDescription)
        }
    }

    // MARK: - 信用卡类型迁移

    /// 把旧库里 type=="card" 且名字是"信用卡"的种子账户迁移为 creditCard 类型。
    /// 用户自建的 card 账户不动（建的时候大概率当储蓄卡用）。
    private static let creditCardMigrationFlag = "hasMigratedCardToCreditCard_v1"

    private func migrateCardToCreditCard() {
        guard !UserDefaults.standard.bool(forKey: FinanceRepository.creditCardMigrationFlag) else { return }

        let request = Account.fetchRequest()
        request.predicate = NSPredicate(
            format: "type == %@ AND name == %@",
            AccountType.card.rawValue, "信用卡"
        )

        guard let accounts = try? context.fetch(request), !accounts.isEmpty else {
            UserDefaults.standard.set(true, forKey: FinanceRepository.creditCardMigrationFlag)
            return
        }

        for account in accounts {
            account.type = AccountType.creditCard.rawValue
            account.updatedAt = Date()
        }
        try? context.save()
        UserDefaults.standard.set(true, forKey: FinanceRepository.creditCardMigrationFlag)
    }

    // MARK: - 对账调整存量迁移

    /// 对账功能上线前，「调整余额」生成的交易没有 isReconciliationAdjustment 标记，
    /// 会继续污染收支统计。把挂着系统分类「余额调整」的存量交易一次性补上标记。
    /// 按分类识别仅用于这一次迁移（库中可能同时存在种子一级/功能二级两份同名分类，谓词都能命中）；
    /// 此后的对账调整在 adjustBalance 创建时直接写标记，不再依赖分类。
    /// internal 供单测直调（测试 context 不得跑 setup()——那会触发 CoreDataStack.shared
    /// 在同进程注册第二份实体模型，污染后续测试类）。
    private static let reconciliationAdjustmentMigrationFlag = "hasMigratedReconciliationAdjustments_v1"

    func migrateLegacyReconciliationAdjustments() {
        guard !UserDefaults.standard.bool(forKey: FinanceRepository.reconciliationAdjustmentMigrationFlag) else { return }

        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(
            format: "isReconciliationAdjustment == NO AND category.isSystem == YES AND category.name == %@",
            "余额调整"
        )

        if let transactions = try? context.fetch(request), !transactions.isEmpty {
            for transaction in transactions {
                transaction.isReconciliationAdjustment = true
                transaction.updatedAt = Date()
            }
            try? context.save()
        }
        UserDefaults.standard.set(true, forKey: FinanceRepository.reconciliationAdjustmentMigrationFlag)
    }
    
    // MARK: - Seed Data
    
    func seedDefaultData() {
        // 不按名称删除不同 UUID 的分类，迟到的同步记录仍可能引用这些身份。
        // 相同 UUID 的真实同步副本由后台 FinanceDuplicateRepair 合并。
        Account.repairDuplicateAccounts(in: context)
        Category.seedDefaultCategories(in: context)
        Account.seedDefaultAccounts(in: context)
        try? context.save()

        // 存量数据迁移：补齐账户 sortOrder、修复默认账户唯一性
        Account.backfillAccounts(in: context)
    }
    
    // MARK: - Transaction Operations

    /// 交易写操作落库后的统一广播（单一水龙头）：预算/账本/看板/统计/今天页等
    /// 视图均监听 `.financeDataDidChange` 重算；入口层不得各自补发——
    /// 任何新入口漏发该通知，用户看到的预算与汇总就停在旧数。
    /// internal：账户/分类等扩展文件（+Accounts / +Categories）保存后也要广播同一水龙头。
    func broadcastFinanceDataDidChange() {
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
    }

    @discardableResult
    func addTransaction(
        amount: Decimal,
        type: TransactionType,
        category: Category,
        account: Account,
        date: Date = Date(),
        note: String? = nil,
        remark: String? = nil,
        tags: [String]? = nil,
        financeProject: FinanceProject? = nil,
        // AI 来源字段（2026-09-14 完整方案 §24.4）：传了就与交易同一次 save 落库，
        // 不再「创建后再 markTransactionAsAICreated」两次保存；不传（旧调用方）行为不变
        aiSourceMessageId: String? = nil,
        aiSourceItemId: String? = nil,
        aiCandidate: String? = nil
    ) async throws -> Transaction {
        try validateTransactionCategory(category)

        let transaction = Transaction(context: context)
        transaction.id = UUID()
        transaction.amount = NSDecimalNumber(decimal: amount)
        transaction.type = type.rawValue
        transaction.category = category
        transaction.account = account
        transaction.date = date
        transaction.note = note
        transaction.remark = remark
        if let tags, !tags.isEmpty {
            transaction.tags = tags
        }
        transaction.tags = tags
        transaction.financeProjectId = financeProject?.id
        if let aiSourceMessageId {
            transaction.isAICreated = true
            transaction.aiCandidate = aiCandidate
            transaction.aiSourceMessageId = aiSourceMessageId
            transaction.aiSourceItemId = aiSourceItemId
        }
        transaction.createdAt = Date()
        transaction.updatedAt = Date()
        try context.save()
        broadcastFinanceDataDidChange()
        // 产品埋点：手动/聊天记账成功汇聚点（识图复核确认与自动写在各自成功点单独上报；不收金额内容）
        HoloProductAnalytics.shared.track(.billCreated, ["source": aiSourceMessageId != nil ? "ai" : "manual"])
        return transaction
    }

    func updateTransaction(_ transaction: Transaction, updates: TransactionUpdates) async throws {
        // 校验一律前置：任何一条不过，都不在上下文里留下半截修改等着被别处 save 带出去
        // 原消费 ↔ 退款是一个整体：退款恒按支出侧冲减，原消费一旦改成收入，名下退款就成了
        // 对不上任何消费的负冲减。有关联退款时拒绝改类型。
        if let type = updates.type, type != transaction.transactionType, !transaction.isRefund {
            let refunds = try await getRefunds(for: transaction)
            if !refunds.isEmpty {
                throw FinanceError.typeChangeWithRefunds(count: refunds.count)
            }
        }
        if let amount = updates.amount {
            // 退款笔改金额时守住业务不变式：累计退款（含本次新值）不超过原交易金额
            if transaction.isRefund, let originalId = transaction.refundOfTransactionId,
               let original = findTransaction(by: originalId) {
                let refundedToOthers = try await totalRefunded(for: original) - transaction.amountAsDecimal
                if refundedToOthers + amount > original.amountAsDecimal {
                    throw FinanceError.refundExceedsOriginal
                }
            } else if !transaction.isRefund {
                // 原交易改金额护栏：不得低于名下退款累计，否则出现「已退 > 原额」脏账
                let refunds = try await getRefunds(for: transaction)
                if !refunds.isEmpty {
                    let refunded = refunds.reduce(Decimal(0)) { $0 + $1.amountAsDecimal }
                    if amount < refunded {
                        throw FinanceError.originalBelowRefunded(refunded: refunded)
                    }
                }
            }
            transaction.amount = NSDecimalNumber(decimal: amount)
        }
        if let type = updates.type {
            transaction.type = type.rawValue
        }
        if let cat = updates.category {
            try validateTransactionCategory(cat)
            transaction.category = cat
            // 原交易改分类时联动名下退款笔：退款冲减的是原分类，分类快照必须同步，
            // 否则统计把退款算进旧分类收入、冲减错分类
            if !transaction.isRefund {
                for refund in try await getRefunds(for: transaction) {
                    refund.category = cat
                }
            }
        }
        if let acc = updates.account { transaction.account = acc }
        if let date = updates.date { transaction.date = date }
        // note/remark 传空串 = 清空（与纪念日同款约定）；nil 才是「不修改」
        if let note = updates.note {
            let newNote = note.isEmpty ? nil : note
            // 备注被改写后，记账时的 AI 候选词已不代表这笔是什么：一并清掉，
            // 否则搜索旧词仍会命中、分类纠正也会被学到旧候选词上。
            if newNote?.trimmingCharacters(in: .whitespacesAndNewlines) != transaction.note?.trimmingCharacters(in: .whitespacesAndNewlines) {
                transaction.aiCandidate = nil
            }
            transaction.note = newNote
        }
        if let remark = updates.remark { transaction.remark = remark.isEmpty ? nil : remark }
        if let tags = updates.tags {
            let normalizedTags = tags.isEmpty ? nil : tags
            transaction.tags = normalizedTags
            if !transaction.isRefund {
                for refund in try await getRefunds(for: transaction) {
                    refund.tags = normalizedTags
                    refund.updatedAt = Date()
                }
            }
        }
        // 项目挂靠三态：外层 nil=不修改；内层 nil=解除挂靠；非 nil=改挂该项目。
        // 原交易改挂/解除时联动名下退款笔（挂靠恒等于原交易，项目负冲才不脱钩）
        if let financeProjectId = updates.financeProjectId {
            transaction.financeProjectId = financeProjectId
            if !transaction.isRefund {
                for refund in try await getRefunds(for: transaction) {
                    refund.financeProjectId = financeProjectId
                    refund.updatedAt = Date()
                }
            }
        }
        transaction.updatedAt = Date()
        try context.save()
        broadcastFinanceDataDidChange()
        NotificationCenter.default.post(
            name: Notification.Name("HoloAILifeDataSourceInvalidated"),
            object: nil,
            userInfo: ["sourceID": transaction.id.uuidString, "domain": "finance"]
        )
    }

    /// 删除交易：软删除进回收站批次（30 天可恢复、到期物理清理），与分类删除同链路。
    /// 物理销毁会让持有该对象的在途视图（行退场动画/他屏渲染）读已死对象而闪退，
    /// 此坑已四次复发（最近 2026-11-01 真机 .ips 实锤 TransactionRowView.body），
    /// 结构性结论：交易删除一律软删，全库不再有用户路径的物理删除。
    func makeFinanceRecycleBatch(summary: String, now: Date) -> RecycleBinBatch {
        RecycleBinService.makeSingleItemBatch(
            module: .finance,
            summary: summary,
            context: context,
            now: now
        )
    }

    func deleteTransaction(_ transaction: Transaction) async throws {
        // 转账任意一条腿被删时，级联删除整组（转出腿 + 转入腿 + 关联手续费），防止只删一半导致余额失衡
        if let transferGroupId = transaction.transferGroupId {
            try deleteTransfer(groupId: transferGroupId)
            return
        }
        let now = Date()
        // 原消费进回收站时，名下退款同批次软删：退款是相对原消费的冲减，原消费不在账上了，
        // 它只会把分类支出多减一笔，而且再也对不上任何消费。同一批次 = 回收站里整批一起恢复。
        let linkedRefunds = transaction.isRefund ? [] : try await getRefunds(for: transaction)
        let batch = makeFinanceRecycleBatch(
            summary: FinanceRepository.transactionRecycleSummary(transaction),
            now: now
        )
        transaction.markDeleted(batchId: batch.id, at: now)
        for refund in linkedRefunds {
            refund.markDeleted(batchId: batch.id, at: now)
        }
        try context.save()
        broadcastFinanceDataDidChange()
        NotificationCenter.default.post(
            name: Notification.Name("HoloAILifeDataSourceInvalidated"),
            object: nil,
            userInfo: ["sourceID": transaction.id.uuidString, "domain": "finance"]
        )
    }

    /// 删除确认文案（账本滑动删除 / 编辑页删除共用）：原消费名下还有退款时写明退款会一起进回收站，
    /// 与 deleteTransaction 的同批次软删保持同一口径。
    func transactionDeletionConfirmMessage(for transaction: Transaction) -> String {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "refundOfTransactionId == %@", transaction.id as CVarArg),
            Transaction.notDeletedPredicate
        ])
        let refundCount = (try? context.count(for: request)) ?? 0
        guard refundCount > 0 else {
            return String(localized: "删除后会移入回收站，30 天内可恢复。")
        }
        return String(localized: "删除后会移入回收站，30 天内可恢复。将同时移除 \(refundCount) 笔关联退款。")
    }

    /// 回收站批次摘要（与 RecycleBinRestoreEngine.transactionSummary 同口径）
    static func transactionRecycleSummary(_ transaction: Transaction) -> String {
        let amount = transaction.amount as Decimal
        let day = transaction.date.formatted(.dateTime.month().day())
        let categoryName = transaction.category?.name ?? String(localized: "未分类")
        let typeText = transaction.type == "income" ? String(localized: "收入") : String(localized: "支出")
        return String(localized: "\(typeText) ¥\(String(describing: amount)) · \(day) · \(categoryName)")
    }

    /// 根据 ID 查找交易记录
    func findTransaction(by id: UUID) -> Transaction? {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "id == %@", id as CVarArg),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    /// 按查询结果快照取回精确交易集合，并保持快照中的稳定顺序。
    func findTransactions(by ids: [UUID]) -> [Transaction] {
        guard !ids.isEmpty else { return [] }

        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "id IN %@", ids),
            NSPredicate(format: "deletedAt == nil")
        ])
        guard let transactions = try? context.fetch(request) else { return [] }

        var byID: [UUID: Transaction] = [:]
        for transaction in transactions {
            byID[transaction.id] = transaction
        }
        return ids.compactMap { byID[$0] }
    }

    /// 根据 ID 查找分类
    func findCategory(by id: UUID) -> Category? {
        let request = Category.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "id == %@", id as CVarArg),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    /// 解析分类层级名称（一级/二级）。结果按分类缓存，分类有任何变更即失效（见 categoryNameCache）。
    func resolveCategoryNames(from category: Category) -> (primary: String, sub: String?) {
        if categoryChangeObserver == nil {
            observeCategoryChanges()
        }
        if let cached = categoryNameCache[category.objectID] {
            return cached
        }
        let names: (primary: String, sub: String?)
        if let parentId = category.parentId, let parent = findCategory(by: parentId) {
            names = (parent.name, category.name)
        } else {
            names = (category.name, nil)
        }
        categoryNameCache[category.objectID] = names
        return names
    }

    private func observeCategoryChanges() {
        categoryChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextObjectsDidChange,
            object: context,
            queue: .main
        ) { [weak self] note in
            let keys = [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSRefreshedObjectsKey,
                        NSDeletedObjectsKey, NSInvalidatedObjectsKey]
            let touched = keys.flatMap { note.userInfo?[$0] as? Set<NSManagedObject> ?? [] }
            guard touched.contains(where: { $0 is Category }) else { return }
            MainActor.assumeIsolated { self?.categoryNameCache.removeAll() }
        }
    }

    /// - Parameter startDate: 只取该时刻（含）之后发生的流水；不传 = 全部已发生流水
    func getAllTransactions(asOf snapshotDate: Date = Date(), from startDate: Date? = nil) async throws -> [Transaction] {
        let request = Transaction.fetchRequest()
        var predicates = [
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: snapshotDate),
            NSPredicate(format: "deletedAt == nil")
        ]
        if let startDate {
            predicates.append(NSPredicate(format: "date >= %@", startDate as NSDate))
        }
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
    }
    
    /// 是否存在任何已发生的交易（fetchLimit=1 存在性查询，口径与 getAllTransactions 一致）
    func hasAnyTransaction() async throws -> Bool {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            FinanceTransactionOccurrencePolicy.occurredPredicate(asOf: Date()),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.fetchLimit = 1
        return try context.count(for: request) > 0
    }

    func getTransactions(for month: Date) async throws -> [Transaction] {
        let calendar = Calendar.current
        guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: month)),
              let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
            return []
        }
        return try await getTransactions(from: monthStart, to: monthEnd)
    }
    
    // MARK: - 分期交易操作

    /// 一次性创建分期交易（N 笔）
    @discardableResult
    func addInstallmentTransactions(
        totalAmount: Decimal,
        feePerPeriod: Decimal,
        periods: Int,
        type: TransactionType,
        category: Category,
        account: Account,
        startDate: Date,
        note: String?,
        remark: String? = nil,
        tags: [String]? = nil,
        financeProject: FinanceProject? = nil
    ) async throws -> [Transaction] {
        try validateTransactionCategory(category)
        guard periods >= 2 else { throw FinanceError.invalidData }

        let groupId = UUID()
        let perPeriodBase = InstallmentAmounts.perPeriodBase(totalAmount: totalAmount, periods: periods)
        let cleanedNote = InstallmentNoteSanitizer.clean(note)
        var transactions: [Transaction] = []

        for i in 0..<periods {
            // 末期吸收尾差
            let isLast = (i == periods - 1)
            let previousSum = perPeriodBase * Decimal(periods - 1)
            let baseAmount = isLast ? (totalAmount - previousSum) : perPeriodBase
            let periodAmount = baseAmount + feePerPeriod

            guard let periodDate = Calendar.current.date(byAdding: .month, value: i, to: startDate) else {
                continue
            }

            let tx = Transaction(context: context)
            tx.id = UUID()
            tx.amount = NSDecimalNumber(decimal: periodAmount)
            tx.type = type.rawValue
            tx.category = category
            tx.account = account
            tx.date = periodDate
            tx.note = cleanedNote
            tx.remark = remark
            tx.tags = (tags?.isEmpty ?? true) ? nil : tags
            tx.createdAt = Date()
            tx.updatedAt = Date()
            tx.installmentGroupId = groupId
            tx.installmentIndex = Int16(i + 1)
            tx.installmentTotal = Int16(periods)
            tx.financeProjectId = financeProject?.id

            transactions.append(tx)
        }

        try context.save()
        broadcastFinanceDataDidChange()
        return transactions
    }

    /// 原组就地更新，保留交易 ID，避免聊天卡片失联和编辑页持有已删除对象。
    @discardableResult
    func updateInstallmentTransactions(
        groupId: UUID,
        totalAmount: Decimal,
        feePerPeriod: Decimal,
        periods: Int,
        type: TransactionType,
        category: Category,
        account: Account,
        startDate: Date,
        note: String?,
        remark: String? = nil,
        tags: [String]? = nil
    ) async throws -> [Transaction] {
        try validateTransactionCategory(category)
        guard periods >= 2 else { throw FinanceError.invalidData }

        let existing = try await getInstallmentGroup(groupId: groupId)
        guard !existing.isEmpty else { throw FinanceError.notFound }

        let perPeriodBase = InstallmentAmounts.perPeriodBase(totalAmount: totalAmount, periods: periods)
        let cleanedNote = InstallmentNoteSanitizer.clean(note)
        var updated: [Transaction] = []

        for i in 0..<periods {
            guard let periodDate = Calendar.current.date(byAdding: .month, value: i, to: startDate) else {
                continue
            }

            let isLast = i == periods - 1
            let previousSum = perPeriodBase * Decimal(periods - 1)
            let baseAmount = isLast ? (totalAmount - previousSum) : perPeriodBase
            let transaction: Transaction
            if i < existing.count {
                transaction = existing[i]
            } else {
                transaction = Transaction(context: context)
                transaction.id = UUID()
                transaction.createdAt = Date()
            }

            transaction.amount = NSDecimalNumber(decimal: baseAmount + feePerPeriod)
            transaction.type = type.rawValue
            transaction.category = category
            transaction.account = account
            transaction.date = periodDate
            transaction.note = cleanedNote
            transaction.remark = remark
            if let tags {
                transaction.tags = tags.isEmpty ? nil : tags
            }
            transaction.updatedAt = Date()
            transaction.installmentGroupId = groupId
            transaction.installmentIndex = Int16(i + 1)
            transaction.installmentTotal = Int16(periods)
            updated.append(transaction)
        }

        if existing.count > periods {
            // 超出期数的行降级为单条软删（无批次不可恢复、30 天物理清理）：
            // 缩期时这些行可能还在屏上（退场动画），物理销毁会触发死对象闪退
            let removedAt = Date()
            for transaction in existing.dropFirst(periods) {
                transaction.markDeleted(batchId: nil, at: removedAt)
            }
        }

        try context.save()
        broadcastFinanceDataDidChange()
        return updated
    }

    /// 清理旧版本已写入商品名称的分期前缀；幂等执行，不改动正常名称。
    private func migrateLegacyInstallmentNotes() {
        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(format: "installmentGroupId != nil AND note != nil")
        guard let transactions = try? context.fetch(request) else { return }

        var changed = false
        for transaction in transactions {
            let cleaned = InstallmentNoteSanitizer.clean(transaction.note)
            if cleaned != transaction.note {
                transaction.note = cleaned
                transaction.updatedAt = Date()
                changed = true
            }
        }
        if changed {
            try? context.save()
        }
    }

    /// 统一旧数据到当前产品口径：周期项目按每期金额入账；一次性购买只保留持有成本卡。
    /// 只删除带 spendingProjectId 的系统关联流水，用户手工记账不会受影响。
    @discardableResult
    func migrateFixedExpenseSemantics() -> Int {
        let projectRequest = NSFetchRequest<SpendingProject>(entityName: "SpendingProject")
        guard let projects = try? context.fetch(projectRequest), !projects.isEmpty else { return 0 }

        let recurringProjects = projects.filter(\.isRecurring)
        let oneOffProjects = projects.filter { !$0.isRecurring }
        let now = Date()
        var changedCount = 0

        for project in recurringProjects {
            let storedMode = SpendingProjectAmountMode(rawValue: project.amountMode ?? "")
            if storedMode == .projectTotal,
               let perOccurrence = SpendingProjectAmountPolicy.occurrenceAmount(
                   enteredAmount: project.amountDecimal,
                   mode: .projectTotal,
                   totalOccurrences: Int(project.maxOccurrences),
                   occurrenceIndex: 0
               ) {
                project.amount = NSDecimalNumber(decimal: perOccurrence)
                changedCount += 1
            }
            if storedMode != .perOccurrence {
                project.amountMode = SpendingProjectAmountMode.perOccurrence.rawValue
                changedCount += 1
            }
        }

        let recurringIDs = recurringProjects.map(\.id)
        if !recurringIDs.isEmpty {
            let request = Transaction.fetchRequest()
            request.predicate = NSPredicate(format: "spendingProjectId IN %@", recurringIDs)
            for transaction in (try? context.fetch(request)) ?? [] {
                var changed = false
                if transaction.projectPostingState != FinanceTransactionProjectPostingState.confirmed.rawValue {
                    transaction.projectPostingState = FinanceTransactionProjectPostingState.confirmed.rawValue
                    changed = true
                }
                if transaction.remark != FinanceTransactionOccurrencePolicy.recurringRemark {
                    transaction.remark = FinanceTransactionOccurrencePolicy.recurringRemark
                    changed = true
                }
                if changed {
                    transaction.updatedAt = now
                    changedCount += 1
                }
            }
        }

        for project in oneOffProjects {
            if project.autoGenerateTransaction || project.occurrencesGenerated != 0 ||
                project.nextOccurrenceDate != nil || project.accountId != nil ||
                project.amountMode != nil || project.paymentMode != nil {
                project.autoGenerateTransaction = false
                project.occurrencesGenerated = 0
                project.nextOccurrenceDate = nil
                project.accountId = nil
                project.amountMode = nil
                project.paymentMode = nil
                project.updatedAt = now
                changedCount += 1
            }
        }

        let oneOffIDs = oneOffProjects.map(\.id)
        if !oneOffIDs.isEmpty {
            let request = Transaction.fetchRequest()
            request.predicate = NSPredicate(format: "spendingProjectId IN %@", oneOffIDs)
            for transaction in (try? context.fetch(request)) ?? [] {
                // 单条软删（同缩期口径）：这些行可能在屏上被持有
                transaction.markDeleted(batchId: nil, at: now)
                changedCount += 1
            }
        }

        guard changedCount > 0 else { return 0 }
        do {
            try context.save()
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
            return changedCount
        } catch {
            context.rollback()
            return 0
        }
    }

    private func validateTransactionCategory(_ category: Category) throws {
        guard category.isSubCategory else {
            throw FinanceError.subCategoryRequired
        }
        try FinanceCategoryIntegrity.validateForBooking(category, in: context)
    }

    /// 查询子分类所属的一级分类名称
    func parentCategoryName(for category: Category) -> String? {
        guard let parentId = category.parentId else { return nil }
        let request = Category.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "id == %@", parentId as CVarArg),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first?.name
    }

    /// 标记交易为 AI 创建，并记录原始分类候选词与确认流程来源（对账用）
    func markTransactionAsAICreated(
        _ transactionId: UUID,
        candidate: String?,
        sourceMessageId: String? = nil,
        sourceItemId: String? = nil
    ) {
        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", transactionId as CVarArg)
        request.fetchLimit = 1
        guard let transaction = try? context.fetch(request).first else { return }
        transaction.isAICreated = true
        transaction.aiCandidate = candidate
        transaction.aiSourceMessageId = sourceMessageId
        transaction.aiSourceItemId = sourceItemId
        try? context.save()
    }

    /// 按 AI 确认流程来源查找交易（对账：确认中途被杀时实体已建但消息仍停在 confirming）
    func findTransactionByAISource(messageId: String, itemId: String) -> Transaction? {
        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(
            format: "aiSourceMessageId == %@ AND aiSourceItemId == %@",
            messageId, itemId
        )
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    // MARK: - 图片自动记账 · 原子入账（2026-09-14 完整方案 §24.4/§24.5）

    /// 原子 AI 入账：幂等查重 → 创建（金额/方向/日期/分类/账户/项目/AI 来源字段一次赋全）→ 单次 save。
    /// 方法体内部零 await，整个函数在主线程同一临界区内完成：
    /// 同图连按、系统重试、回执丢失后重跑都命中来源键返回既有交易，绝不二次入账。
    /// 不走「先创建再 markTransactionAsAICreated」的两次保存路径。
    /// 幂等查询排除软删交易（撤销后同图重跑允许重新入账）。
    func bookTransactionAtomically(
        amount: Decimal,
        type: TransactionType,
        category: Category,
        account: Account,
        date: Date,
        note: String?,
        remark: String?,
        tags: [String]? = nil,
        financeProjectId: UUID?,
        aiCandidate: String?,
        aiSourceMessageId: String,
        aiSourceItemId: String
    ) throws -> (transaction: Transaction, created: Bool) {
        try validateTransactionCategory(category)

        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "aiSourceMessageId == %@ AND aiSourceItemId == %@",
                aiSourceMessageId, aiSourceItemId
            ),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.fetchLimit = 1
        if let existing = try context.fetch(request).first {
            return (existing, false)
        }

        let transaction = Transaction(context: context)
        transaction.id = UUID()
        transaction.amount = NSDecimalNumber(decimal: amount)
        transaction.type = type.rawValue
        transaction.category = category
        transaction.account = account
        transaction.date = date
        transaction.note = note
        transaction.remark = remark
        if let tags, !tags.isEmpty {
            transaction.tags = tags
        }
        transaction.financeProjectId = financeProjectId
        transaction.isAICreated = true
        transaction.aiCandidate = aiCandidate
        transaction.aiSourceMessageId = aiSourceMessageId
        transaction.aiSourceItemId = aiSourceItemId
        transaction.createdAt = Date()
        transaction.updatedAt = Date()
        try context.save()
        // 幂等命中（已存在）在上面提前返回，走到 save 必为新落库
        broadcastFinanceDataDidChange()
        return (transaction, true)
    }

    /// 查询同一分期组的所有交易（只取有效行）
    func getInstallmentGroup(groupId: UUID) async throws -> [Transaction] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "installmentGroupId == %@", groupId as CVarArg),
            Transaction.notDeletedPredicate
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "installmentIndex", ascending: true)]
        return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
    }

    /// 删除整个分期组：整组软删进同一回收站批次（同 deleteTransaction 口径）
    func deleteInstallmentGroup(groupId: UUID) async throws {
        let transactions = try await getInstallmentGroup(groupId: groupId)
        guard !transactions.isEmpty else { return }
        let now = Date()
        let batch = RecycleBinService.makeSingleItemBatch(
            module: .finance,
            summary: String(localized: "分期组（\(transactions.count) 笔）"),
            context: context,
            now: now
        )
        for tx in transactions {
            tx.markDeleted(batchId: batch.id, at: now)
        }
        try context.save()
        broadcastFinanceDataDidChange()
    }

    // MARK: - 退款交易操作

    /// 给一笔已有支出记退款：单独成笔（type=income、分类沿用原交易、refundOfTransactionId 指回原交易），
    /// 统计层按退款笔分类冲减支出（冲退款到账当月）。支持多次部分退款，累计不超原额。
    /// 到账账户默认原交易账户，可退到别的账户；删除退款笔即解除关联，无需额外清理。
    @discardableResult
    func addRefundTransaction(
        original: Transaction,
        amount: Decimal,
        date: Date = Date(),
        account: Account? = nil,
        remark: String? = nil,
        aiSourceMessageId: String? = nil,
        aiSourceItemId: String? = nil,
        aiCandidate: String? = nil
    ) async throws -> Transaction {
        guard amount > 0 else { throw FinanceError.invalidData }
        guard original.transactionType == .expense, original.installmentGroupId == nil else {
            throw FinanceError.invalidData
        }
        guard let category = original.category,
              let targetAccount = account ?? original.account else {
            throw FinanceError.invalidData
        }
        let refunded = try await totalRefunded(for: original)
        if refunded + amount > original.amountAsDecimal {
            throw FinanceError.refundExceedsOriginal
        }

        let transaction = Transaction(context: context)
        transaction.id = UUID()
        transaction.amount = NSDecimalNumber(decimal: amount)
        transaction.type = TransactionType.income.rawValue
        transaction.category = category
        transaction.account = targetAccount
        transaction.date = date
        transaction.note = original.note
        if let remark { transaction.remark = remark }
        transaction.refundOfTransactionId = original.id
        // 退款挂靠与标签均继承原交易：项目与标签的支出侧负冲与全局对账一致
        transaction.financeProjectId = original.financeProjectId
        transaction.tags = original.tags
        if let aiSourceMessageId {
            transaction.isAICreated = true
            transaction.aiCandidate = aiCandidate
            transaction.aiSourceMessageId = aiSourceMessageId
            transaction.aiSourceItemId = aiSourceItemId
        }
        transaction.createdAt = Date()
        transaction.updatedAt = Date()
        try context.save()
        broadcastFinanceDataDidChange()
        NotificationCenter.default.post(
            name: Notification.Name("HoloAILifeDataSourceInvalidated"),
            object: nil,
            userInfo: ["sourceID": original.id.uuidString, "domain": "finance"]
        )
        return transaction
    }

    /// 查询挂在某笔原交易下的全部退款笔（未删，按时间正序）
    func getRefunds(for original: Transaction) async throws -> [Transaction] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "refundOfTransactionId == %@", original.id as CVarArg),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
    }

    /// 某笔原交易的累计退款金额
    func totalRefunded(for original: Transaction) async throws -> Decimal {
        let refunds = try await getRefunds(for: original)
        return refunds.reduce(Decimal(0)) { $0 + $1.amountAsDecimal }
    }

    /// 全部原交易的累计已退金额（一次查询聚合）：候选列表批量算可退余额用，避免逐笔查库。
    /// 退款与原单一样遵守 asOf 历史事实边界：截至查询时刻尚未发生的退款不提前扣
    /// （2026-12-27 财务可信度专项：此前无截断，未来日期的退款也会被扣）。
    func refundedTotalsByOriginal(asOf snapshotDate: Date = Date()) async throws -> [UUID: Decimal] {
        try refundsByOriginal(asOf: snapshotDate).mapValues { refunds in
            refunds.reduce(Decimal(0)) { $0 + $1.amountAsDecimal }
        }
    }

    /// AI 退款识别的候选原交易匹配：近 90 天支出（非分期、有余量）按
    /// 金额吻合 > 名称/分类含关键词 > 时间近 排序，取前几条供确认卡选择。
    func findRefundCandidates(
        amount: Decimal,
        keyword: String?,
        account: Account? = nil,
        within days: Int = 90,
        limit: Int = 5
    ) async throws -> [Transaction] {
        let calendar = Calendar.current
        let since = calendar.date(byAdding: .day, value: -days, to: Date()) ?? Date.distantPast
        let request = Transaction.fetchRequest()
        var predicates: [NSPredicate] = [
            NSPredicate(format: "type == %@", TransactionType.expense.rawValue),
            NSPredicate(format: "refundOfTransactionId == nil"),  // 退款笔不能再被退
            NSPredicate(format: "installmentGroupId == nil"),
            NSPredicate(format: "deletedAt == nil"),
            NSPredicate(format: "date >= %@", since as NSDate)
        ]
        if let account {
            predicates.append(NSPredicate(format: "account == %@", account))
        }
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        guard let expenses = try? context.fetch(request) else { return [] }

        let unique = DuplicateRowFilter.deduplicatingCopies(expenses)
        var scored: [(tx: Transaction, score: Int)] = []
        for tx in unique {
            // 余额校验在选定时由 addRefundTransaction 兜底，这里先按原额粗筛
            var score = 0
            if tx.amountAsDecimal == amount { score += 100 }           // 金额完全一致
            else if tx.amountAsDecimal > amount { score += 40 }        // 可部分退
            else { continue }                                          // 原额都不够退，不可能
            if let keyword, !keyword.isEmpty {
                let note = tx.note ?? ""
                let categoryName = tx.category?.name ?? ""
                if note.localizedCaseInsensitiveContains(keyword) { score += 60 }
                if categoryName.localizedCaseInsensitiveContains(keyword) { score += 40 }
            }
            // 时间越近越可能
            if let days = calendar.dateComponents([.day], from: tx.date, to: Date()).day {
                score += max(0, 30 - min(days, 30))
            }
            scored.append((tx, score))
        }
        return scored.sorted { $0.score > $1.score }.prefix(limit).map(\.tx)
    }

    /// 手动记退款的全量搜索：不限时间窗，支出（非分期、非退款笔、未删）按
    /// 名称/分类名模糊匹配，时间近优先。推荐候选找不到时的兜底通道。
    func searchRefundableExpenses(keyword: String, limit: Int = 20) async throws -> [Transaction] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "note CONTAINS[cd] %@ OR remark CONTAINS[cd] %@ OR category.name CONTAINS[cd] %@",
                keyword, keyword, keyword
            ),
            NSPredicate(format: "type == %@", TransactionType.expense.rawValue),
            NSPredicate(format: "refundOfTransactionId == nil"),
            NSPredicate(format: "installmentGroupId == nil"),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = limit
        request.relationshipKeyPathsForPrefetching = ["category", "account"]
        return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
    }

    // MARK: - 搜索

    /// 搜索关键词解析：纯数字（可带 ¥/￥/+/-/逗号/小数）按金额搜，否则仅按名称/分类搜。
    /// 纯函数，供搜索页提示文案与单测共用。
    static func parseAmountKeyword(_ keyword: String) -> Decimal? {
        let cleaned = keyword
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
        guard !cleaned.isEmpty,
              cleaned.contains(where: { $0.isNumber && $0.isASCII }),
              cleaned.filter({ $0 == "." }).count <= 1,
              cleaned.allSatisfy({ ($0.isNumber && $0.isASCII) || $0 == "." }) else { return nil }
        return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// 金额关键词 → 查询区间 [lower, upper)。
    /// 搜 5000 要命中 5000.00（少输尾零）→ 按分精确到 [5000.00, 5000.01)；
    /// 搜 13.7 要命中 13.75（只记得开头）→ 放宽到下一级小数单位 [13.70, 13.80)。
    /// 不带小数点不做前缀放宽，避免搜「1」把所有 1.xx 全捞出来。
    static func amountSearchRange(for amount: Decimal, keyword: String) -> (lower: Decimal, upper: Decimal) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDecimalPrefix = trimmed.contains(".") && !trimmed.hasSuffix("0") && !trimmed.hasSuffix(".")
        let places = isDecimalPrefix ? max(1, -amount.exponent) : 2
        let step = Decimal(sign: .plus, exponent: -places, significand: 1)
        return (amount, amount + step)
    }

    /// 搜索交易记录（按名称/分类模糊匹配；关键词是数字时同时匹配金额与名称/分类，兼容备注里带数字）
    func searchTransactions(keyword: String, limit: Int = 50) async throws -> [Transaction] {
        let request = Transaction.fetchRequest()
        var orPredicates: [NSPredicate] = [
            NSPredicate(
                format: "note CONTAINS[cd] %@ OR remark CONTAINS[cd] %@ OR category.name CONTAINS[cd] %@",
                keyword, keyword, keyword
            )
        ]
        // 同步检索已沉淀的标准物品词与购物明细（支持按「棉签」「猫砂」直接命中单品归类或多件小票）
        let lineItemReq = TransactionLineItem.fetchRequest()
        lineItemReq.predicate = NSPredicate(
            format: "normalizedName CONTAINS[cd] %@ OR rawName CONTAINS[cd] %@ OR brand CONTAINS[cd] %@",
            keyword, keyword, keyword
        )
        lineItemReq.fetchLimit = max(limit * 4, 200)
        if let matchedLineItems = try? context.fetch(lineItemReq), !matchedLineItems.isEmpty {
            let txIDs = Array(Set(matchedLineItems.map(\.transactionId)))
            orPredicates.append(NSPredicate(format: "id IN %@", txIDs))
        }
        if let amount = Self.parseAmountKeyword(keyword) {
            let range = Self.amountSearchRange(for: amount, keyword: keyword)
            orPredicates.append(
                NSPredicate(
                    format: "amount >= %@ AND amount < %@",
                    range.lower as NSDecimalNumber, range.upper as NSDecimalNumber
                )
            )
        }
        let matchPredicate = orPredicates.count == 1
            ? orPredicates[0]
            : NSCompoundPredicate(orPredicateWithSubpredicates: orPredicates)
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            matchPredicate,
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = limit
        // 总账本口径：一笔转账只展示转出腿，避免搜索结果里同一笔转账重复出现两行
        return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
            .filter { !$0.isTransferIn }
    }

    // MARK: - 票根（交易照片附件）

    /// 给交易贴一张票根：压缩管线产出 2048px 原图 + 300px 缩略图，纯二进制双存，
    /// 随 CoreData/CloudKit 同步（对齐 ThoughtAttachment 已验证模式，不落沙盒文件）
    /// 挂票根。图片压缩与 BLOB 落库全在后台：全尺寸图+缩略图几 MB 写进 viewContext
    /// （主线程）会在确认/保存动画窗口里写 SQLite 造成掉帧。后台上下文挂同一
    /// coordinator（测试注入的内存栈同样工作），保存后经 viewContext 的
    /// automaticallyMergesChangesFromParent 自动并回 UI 侧。
    /// - Parameter postNotification: 手动挂图保持广播；识图复核页逐笔批量归档传
    ///   false——确认页整批完成后已有统一收尾广播，逐笔广播会让全部财务观察者
    ///   在收起动画窗口里多跑 N 轮全量刷新。
    func attachReceipt(
        to transaction: Transaction,
        imageData rawData: Data,
        source: TransactionAttachment.AttachmentSource,
        postNotification: Bool = true
    ) async throws -> TransactionAttachment {
        let attachmentId = UUID()
        guard let processed = await AttachmentFileManager.processRawImageData(rawData, attachmentId: attachmentId) else {
            throw FinanceError.receiptImageProcessingFailed
        }
        // 跨上下文只传 objectID，NSManagedObject 不出本上下文（跨线程访问崩）
        let txID = transaction.objectID
        let bgContext = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        bgContext.persistentStoreCoordinator = context.persistentStoreCoordinator
        try await bgContext.perform {
            guard let tx = try bgContext.existingObject(with: txID) as? Transaction else {
                throw FinanceError.notFound
            }
            guard tx.receiptAttachments.count < Transaction.maxReceiptCount else {
                throw FinanceError.receiptLimitReached(maxCount: Transaction.maxReceiptCount)
            }
            let attachment = TransactionAttachment(context: bgContext)
            attachment.id = attachmentId
            attachment.fileName = processed.fileName
            attachment.thumbnailFileName = processed.thumbnailFileName
            attachment.sortOrder = (tx.receiptAttachments.map(\.sortOrder).max() ?? -1) + 1
            attachment.sourceType = source.rawValue
            attachment.createdAt = Date()
            attachment.imageData = processed.imageData
            attachment.thumbnailData = processed.thumbnailData
            attachment.transaction = tx
            tx.updatedAt = Date()
            try bgContext.save()
        }
        // 后台保存把交易的 updatedAt 挪了版本；显式 refresh 让 viewContext 的快照
        // 对齐 store，后续主线程写操作（删除/再保存）不再撞乐观锁（133020）。
        // 生产有 automaticallyMergesChangesFromParent 兜底，测试容器没开该开关，
        // 必须显式做——两侧行为就此一致。
        context.refresh(transaction, mergeChanges: true)
        // 后台对象不能送回主线程：在 viewContext 按 id 重新物化返回
        let fetch = TransactionAttachment.fetchRequest()
        fetch.predicate = NSPredicate(format: "id == %@", attachmentId as CVarArg)
        fetch.fetchLimit = 1
        guard let saved = try context.fetch(fetch).first else {
            throw FinanceError.notFound
        }
        if postNotification {
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        }
        return saved
    }

    /// 撕掉一张票根（附件删除即净，宿主交易保留）
    func detachReceipt(_ attachment: TransactionAttachment) throws {
        let transaction = attachment.transaction
        context.delete(attachment)
        transaction?.updatedAt = Date()
        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
    }

    /// 票根存储占用汇总。在一次性后台上下文上逐行读 BLOB 长度，
    /// 避免把全部图片数据拉进常驻 viewContext（识图确认页 Jetsam 同源风险）
    struct ReceiptStorageSummary: Sendable {
        let count: Int
        let bytes: Int64
    }

    func receiptStorageSummary() async -> ReceiptStorageSummary {
        let bgContext = CoreDataStack.shared.newBackgroundContext()
        return await bgContext.perform {
            let request = TransactionAttachment.fetchRequest()
            guard let attachments = try? bgContext.fetch(request) else {
                return ReceiptStorageSummary(count: 0, bytes: 0)
            }
            var bytes: Int64 = 0
            for attachment in attachments {
                bytes += Int64(attachment.imageData?.count ?? 0)
                bytes += Int64(attachment.thumbnailData?.count ?? 0)
            }
            return ReceiptStorageSummary(count: attachments.count, bytes: bytes)
        }
    }

    /// 一键清理全部识图来源票根（交易本身不动），返回清理张数。
    /// 设置页「清理识图票根」出口：默认开启自动归档的存储顾虑必须有释放通道
    @discardableResult
    func purgeReceiptBookingReceipts() throws -> Int {
        let request = TransactionAttachment.fetchRequest()
        request.predicate = NSPredicate(
            format: "sourceType == %@",
            TransactionAttachment.AttachmentSource.receiptBooking.rawValue
        )
        let targets = try context.fetch(request)
        for attachment in targets {
            context.delete(attachment)
        }
        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        return targets.count
    }

    /// 识图来源票根张数（设置页清理入口展示用；count 查询不加载图片数据）
    func receiptBookingReceiptCount() -> Int {
        let request = TransactionAttachment.fetchRequest()
        request.predicate = NSPredicate(
            format: "sourceType == %@",
            TransactionAttachment.AttachmentSource.receiptBooking.rawValue
        )
        return (try? context.count(for: request)) ?? 0
    }
}

// MARK: - Update Models

/// 分期每期本金：按分向下取整，末期吸收尾差（1000 元 3 期 = 333.33 / 333.33 / 333.34）。
/// 新建与编辑两条路径共用。此前直接 total / periods 得到 333.333… 的 38 位长尾：
/// 显示层四舍五入看不出来，但导出 CSV 按两位小数截断后三期合计只剩 999.99（2026-12-27 账本搬家夜测实锤）。
nonisolated enum InstallmentAmounts {
    static func perPeriodBase(totalAmount: Decimal, periods: Int) -> Decimal {
        (totalAmount / Decimal(max(periods, 1)) as NSDecimalNumber).rounding(accordingToBehavior: NSDecimalNumberHandler(
            roundingMode: .down, scale: 2,
            raiseOnExactness: false, raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false
        )).decimalValue
    }
}

struct TransactionUpdates {
    var amount: Decimal?
    var type: TransactionType?
    var category: Category?
    var account: Account?
    var date: Date?
    var note: String?
    var remark: String?
    var tags: [String]?
    /// 项目挂靠三态：外层 nil=不修改；内层 nil=解除挂靠；非 nil=改挂该项目
    var financeProjectId: UUID??
}

struct CategoryUpdates {
    var name: String?
    var icon: String?
    var color: String?
    var sortOrder: Int16?
}

// MARK: - Finance Errors

enum FinanceError: LocalizedError {
    case invalidData
    case notFound
    case categoryInUse
    case saveFailed
    case subCategoryRequired
    /// 分类删除提交时版本指纹不一致：处理页打开期间数据已被更改
    case staleCategoryDeletion
    /// 分类删除提交时存在未决策的冲突（预算冲突/同名子分类冲突/去向缺失）
    case categoryDeletionBlocked
    /// 退款累计金额超过原交易金额（含分期等一期不支持发起退款的情形）
    case refundExceedsOriginal
    /// 原交易金额改到低于其名下退款累计（会产生「已退 > 原额」脏账）
    case originalBelowRefunded(refunded: Decimal)
    /// 有退款的原交易被改收支类型（退款恒按支出侧冲减，原交易改成收入后就成了对不上任何消费的负冲减）
    case typeChangeWithRefunds(count: Int)
    /// 票根数量达到上限（每笔最多 3 张）
    case receiptLimitReached(maxCount: Int)
    /// 票根图片处理失败（数据无法解码或压缩失败）
    case receiptImageProcessingFailed

    var errorDescription: String? {
        switch self {
        case .invalidData: return "数据无效"
        case .notFound: return "记录不存在"
        case .categoryInUse: return "该分类正在使用中，无法删除"
        case .saveFailed: return "保存失败"
        case .subCategoryRequired: return "记账必须选择二级分类"
        case .staleCategoryDeletion: return "分类数据已发生变化，请返回后重新删除"
        case .categoryDeletionBlocked: return "存在未处理的冲突，请先完成全部选择"
        case .refundExceedsOriginal: return "退款累计金额不能超过原交易金额"
        case .originalBelowRefunded(let refunded):
            return "已退 \(refunded.formattedAsCurrency()) 元，金额不能低于已退金额"
        case .typeChangeWithRefunds(let count):
            return "这笔账有 \(count) 笔关联退款，不能修改收支类型"
        case .receiptLimitReached(let maxCount):
            return "每笔账最多贴 \(maxCount) 张票根"
        case .receiptImageProcessingFailed:
            return "图片处理失败，请换一张试试"
        }
    }
}

// MARK: - Account Errors

enum AccountError: LocalizedError {
    case hasTransactions(count: Int)
    case cannotDeleteDefault
    case cannotArchiveDefault
    case noBalanceChange
    case systemCategoryNotFound
    /// 新建 / 改名时撞上同类型、同名的在用账户
    case duplicateName

    var errorDescription: String? {
        switch self {
        case .hasTransactions(let count):
            return "该账户有 \(count) 笔交易，无法删除"
        case .cannotDeleteDefault:
            return "请先将其他账户设为默认"
        case .cannotArchiveDefault:
            return "请先将其他账户设为默认"
        case .noBalanceChange:
            return "余额未发生变化"
        case .systemCategoryNotFound:
            return "系统分类「余额调整」未找到"
        case .duplicateName:
            return "已有同类型的同名账户，请换一个名称"
        }
    }
}

// MARK: - 长期成本项目

extension SpendingProject: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

@objc(SpendingProject)
public class SpendingProject: NSManagedObject {
    @NSManaged public var id: UUID
    @NSManaged public var name: String
    @NSManaged public var kind: String
    @NSManaged public var amount: NSDecimalNumber
    @NSManaged public var amountMode: String?
    @NSManaged public var paymentMode: String?
    @NSManaged public var frequency: String?
    @NSManaged public var startDate: Date
    @NSManaged public var endDate: Date?
    @NSManaged public var maxOccurrences: Int32
    @NSManaged public var occurrencesGenerated: Int32
    @NSManaged public var plannedLifespanDays: Int32
    @NSManaged public var nextOccurrenceDate: Date?
    @NSManaged public var isPaused: Bool
    @NSManaged public var autoGenerateTransaction: Bool
    @NSManaged public var usageCount: Int32
    @NSManaged public var usageDayCount: Int32
    @NSManaged public var lastUsedDate: Date?
    @NSManaged public var categoryId: UUID?
    @NSManaged public var accountId: UUID?
    @NSManaged public var reminderEnabled: Bool
    @NSManaged public var reminderLeadDays: Int32
    @NSManaged public var icon: String?
    @NSManaged public var createdAt: Date
    @NSManaged public var updatedAt: Date

    var isRecurring: Bool { kind == SpendingProjectKind.recurring.rawValue }
    /// 有明确总期数的周期项目视为「分期」，无限期或仅按结束日期视为「订阅」
    var isInstallment: Bool { isRecurring && maxOccurrences > 0 }
    var resolvedFrequency: SpendingProjectFrequency {
        SpendingProjectFrequency(rawValue: frequency ?? "") ?? .monthly
    }
    var hasRemainingOccurrences: Bool {
        // 有总期数的项目：下一期的期序还没到总期数，才算还有剩余。按期序判而不是按已入账行数判——
        // 用户删掉一期不该让计划显得「没结束」，否则会多排一条永远不会入账的到期提醒。
        if maxOccurrences > 0 {
            guard let nextOccurrenceDate else { return occurrencesGenerated < maxOccurrences }
            return resolvedFrequency.firstIndex(onOrAfter: nextOccurrenceDate, anchor: startDate.startOfDay) < Int(maxOccurrences)
        }
        if let endDate, let nextOccurrenceDate { return nextOccurrenceDate <= endDate }
        return true
    }
    var amountDecimal: Decimal { amount as Decimal }
    var perOccurrenceAmount: Decimal? { isRecurring ? amountDecimal : nil }

    /// 距离下次扣款/续费日的自然天数（今天 = 0，明天 = 1，已过期 < 0）
    func daysUntilNextOccurrence(reference: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard isRecurring, !isPaused, hasRemainingOccurrences, let next = nextOccurrenceDate else { return nil }
        let start = calendar.startOfDay(for: reference)
        let target = calendar.startOfDay(for: next)
        return calendar.dateComponents([.day], from: start, to: target).day
    }

    /// 一次性购买从购买日到今天经过的完整自然日数。
    var ownershipElapsedDays: Int {
        let calendar = Calendar.current
        let purchaseDay = calendar.startOfDay(for: startDate)
        let today = calendar.startOfDay(for: Date())
        return max(0, calendar.dateComponents([.day], from: purchaseDay, to: today).day ?? 0)
    }

    var monthlyCommitment: Decimal? {
        guard isRecurring, !isPaused, hasRemainingOccurrences else { return nil }
        return resolvedFrequency.monthlyAmount(from: amountDecimal)
    }

    var dailyCost: Decimal? {
        guard !isRecurring else { return nil }
        return amountDecimal / Decimal(max(ownershipElapsedDays, 1))
    }

    var perUseCost: Decimal? {
        guard !isRecurring, usageCount > 0 else { return nil }
        return amountDecimal / Decimal(usageCount)
    }
}

enum SpendingProjectKind: String, CaseIterable {
    case recurring
    case oneOff
}

/// 融合外观选择（新建/编辑表单与仓库共用，贴纸与自定义图标二选一互斥）
enum SpendingProjectAppearanceSelection: Equatable {
    case unchanged
    case sticker(assetID: UUID, presentation: VisualPlacementPayload.Presentation?)
    case icon(String)
    case clearToDefault
}

enum SpendingProjectEndMode: String, CaseIterable {
    case forever
    case endDate
    case occurrenceCount

    var title: String {
        switch self {
        case .forever: return "无限期"
        case .endDate: return "指定结束日期"
        case .occurrenceCount: return "总周期数"
        }
    }
}

@MainActor
final class SpendingProjectRepository {
    static let shared = SpendingProjectRepository()

    private let finance: FinanceRepository
    private var context: NSManagedObjectContext { finance.context }

    private init() {
        finance = .shared
    }

    /// 模块内测试入口：注入内存 context 的 FinanceRepository，避免读写真实库
    init(finance: FinanceRepository) {
        self.finance = finance
    }

    func allProjects() -> [SpendingProject] {
        let request = NSFetchRequest<SpendingProject>(entityName: "SpendingProject")
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    @discardableResult
    func create(
        name: String,
        kind: SpendingProjectKind,
        amount: Decimal,
        frequency: SpendingProjectFrequency? = nil,
        startDate: Date,
        endDate: Date? = nil,
        maxOccurrences: Int32 = 0,
        plannedLifespanDays: Int32 = 0,
        category: Category? = nil,
        account: Account? = nil,
        autoGenerateTransaction: Bool = true,
        reminderEnabled: Bool = false,
        reminderLeadDays: Int32 = 3,
        icon: String? = nil
    ) throws -> SpendingProject {
        let project = SpendingProject(context: context)
        project.id = UUID()
        project.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        project.kind = kind.rawValue
        project.amount = NSDecimalNumber(decimal: amount)
        project.amountMode = kind == .recurring ? SpendingProjectAmountMode.perOccurrence.rawValue : nil
        project.paymentMode = nil
        project.frequency = frequency?.rawValue
        // 开始日期归一到当天零点：DatePicker 只选日期不带时间，落账的"当天"语义不应依赖保存时刻的时分秒
        project.startDate = startDate.startOfDay
        project.endDate = endDate
        project.maxOccurrences = maxOccurrences
        project.occurrencesGenerated = 0
        project.plannedLifespanDays = plannedLifespanDays
        project.nextOccurrenceDate = kind == .recurring ? project.startDate : nil
        project.isPaused = false
        project.autoGenerateTransaction = kind == .recurring && autoGenerateTransaction
        project.reminderEnabled = kind == .recurring && reminderEnabled
        project.reminderLeadDays = reminderLeadDays
        if let trimmedIcon = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedIcon.isEmpty {
            project.icon = trimmedIcon
        } else {
            project.icon = nil
        }
        project.usageCount = 0
        project.usageDayCount = 0
        project.categoryId = category?.id
        project.accountId = kind == .recurring ? account?.id : nil
        project.createdAt = Date()
        project.updatedAt = Date()
        try context.save()
        // 保存规则后立即补账/推进下期日期：开始日期当天的首笔当场生成进账本，
        // 仅提醒模式同步推进下次续费日（补账幂等，未来期次不会提前入账）
        try syncRecurringProjects()
        return project
    }

    /// 周期项目补账。自动记账的项目只处理「上次补账点 → 现在」之间的期次。
    ///
    /// 补账点 = `nextOccurrenceDate`（上一次补账结束时算出的第一个未到期日），它之前的每一期都已经处理过
    /// ——要么已入账，要么是用户手动删掉的——不再重放。此前每次都从开始日全量重放，带出三个已复现的问题
    /// （2026-12-22 全局审计）：改频率会按新频率补出整段历史（H-015）；手动改过日期的流水在原位置再长一笔
    /// （H-016）；用户删掉的期次在回收站 30 天清理后复活（H-017）。
    ///
    /// - Parameters:
    ///   - fullReplayProjectIDs: 忽略补账点、从开始日起全量重放的项目。两种情形：
    ///     「仅提醒」切到「自动记账」——此前从未记过账，历史各期要一次补齐；
    ///     编辑把开始日往后调——新开始日往往不在原来的扣款日上，旧补账点会把新节奏上已经到期的期次
    ///     挡在前面，所以改从新开始日起看（同一期已有流水的，仍由 hasOccurrence 挡住，不会重复）。
    ///   - reopenedStartDates: 本次编辑把开始日提前的项目（值 = 旧开始日）。[新开始日, 旧开始日) 是
    ///     从没处理过的新区间，要补；[旧开始日, 补账点) 之前已处理过，不重放。
    func syncRecurringProjects(
        now: Date = Date(),
        fullReplayProjectIDs: Set<UUID> = [],
        reopenedStartDates: [UUID: Date] = [:]
    ) throws {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)
        var didMutate = false

        for project in allProjects() {
            guard project.isRecurring,
                  !project.isPaused,
                  let frequency = SpendingProjectFrequency(rawValue: project.frequency ?? "monthly") else { continue }

            let anchor = project.startDate.startOfDay

            // 仅提醒不自动记账的订阅：不生成流水，但把 nextOccurrenceDate 推进到 >= 今天零点的最近一期
            if !project.autoGenerateTransaction {
                var elapsedPeriods: Int32 = 0
                while let occurrenceDate = frequency.occurrenceDate(anchor: anchor, index: Int(elapsedPeriods), calendar: calendar),
                      occurrenceDate < todayStart {
                    if let endDate = project.endDate, occurrenceDate > endDate { break }
                    if project.maxOccurrences > 0, elapsedPeriods >= project.maxOccurrences { break }
                    elapsedPeriods += 1
                }
                let occurrenceDate = frequency.occurrenceDate(anchor: anchor, index: Int(elapsedPeriods), calendar: calendar)
                if project.occurrencesGenerated != elapsedPeriods || project.nextOccurrenceDate != occurrenceDate {
                    project.occurrencesGenerated = elapsedPeriods
                    project.nextOccurrenceDate = occurrenceDate
                    project.updatedAt = Date()
                    didMutate = true
                }
                continue
            }

            // —— 1. 开始日之前的项目流水进回收站 ——
            // 开始日后调（或用户把某笔自动流水手动改到了开始日之前）时，这些期次不再属于本项目。
            // 它们是真实付过钱的账：带批次软删，回收站里整批可恢复；已在回收站的行不重复处理。
            let preStartRequest = Transaction.fetchRequest()
            preStartRequest.predicate = NSPredicate(
                format: "spendingProjectId == %@ AND date < %@ AND deletedAt == nil",
                project.id as CVarArg, project.startDate as NSDate
            )
            let preStartTransactions = (try? context.fetch(preStartRequest)) ?? []
            if !preStartTransactions.isEmpty {
                let removedAt = Date()
                let batch = finance.makeFinanceRecycleBatch(
                    summary: String(localized: "「\(project.name)」开始日之前的 \(preStartTransactions.count) 笔账单"),
                    now: removedAt
                )
                for tx in preStartTransactions {
                    tx.markDeleted(batchId: batch.id, at: removedAt)
                }
                didMutate = true
            }

            // —— 2. 从补账点到今天，按周期从早到晚补账（每期日期都从开始日一次算出，不逐期累加）——
            let watermark = fullReplayProjectIDs.contains(project.id)
                ? anchor
                : (project.nextOccurrenceDate.map { max($0, anchor) } ?? anchor)
            let reopenedUntil = reopenedStartDates[project.id]
            func needsBackfill(_ occurrenceDate: Date) -> Bool {
                occurrenceDate >= watermark || reopenedUntil.map { occurrenceDate < $0 } == true
            }

            // 从补账点起看；开始日提前时要从新开始日起看，才能覆盖到新开辟出来的那一段
            let scansFrom = reopenedUntil == nil ? watermark : anchor
            var index = frequency.firstIndex(onOrAfter: scansFrom, anchor: anchor, calendar: calendar)
            while let occurrenceDate = frequency.occurrenceDate(anchor: anchor, index: index, calendar: calendar),
                  occurrenceDate <= now {
                if let endDate = project.endDate, occurrenceDate > endDate { break }
                if project.maxOccurrences > 0, index >= Int(project.maxOccurrences) { break }

                if needsBackfill(occurrenceDate),
                   !hasOccurrence(projectId: project.id, on: occurrenceDate, since: anchor, frequency: frequency, calendar: calendar) {
                    let transaction = Transaction(context: context)
                    transaction.id = UUID()
                    transaction.amount = project.amount
                    transaction.type = TransactionType.expense.rawValue
                    transaction.date = occurrenceDate
                    transaction.note = project.name
                    transaction.remark = FinanceTransactionOccurrencePolicy.recurringRemark
                    transaction.createdAt = Date()
                    transaction.updatedAt = Date()
                    transaction.spendingProjectId = project.id
                    transaction.projectPostingState = FinanceTransactionProjectPostingState.confirmed.rawValue
                    if let categoryId = project.categoryId { transaction.category = finance.findCategory(by: categoryId) }
                    if let accountId = project.accountId { transaction.account = finance.findAccount(by: accountId) }
                    didMutate = true
                }
                index += 1
            }
            let nextOccurrence = frequency.occurrenceDate(anchor: anchor, index: index, calendar: calendar)

            // —— 4. 进度只数"已发生"且仍在账上的流水（date <= now、不在回收站），与余额/统计口径一致 ——
            // 开始日后调被移进回收站的账单、用户手动删掉的期次，都不再算作「已发生几期」
            let occurredCountRequest = Transaction.fetchRequest()
            occurredCountRequest.predicate = NSPredicate(
                format: "spendingProjectId == %@ AND date <= %@ AND deletedAt == nil",
                project.id as CVarArg, now as NSDate
            )
            let occurredCount = Int32((try? context.count(for:occurredCountRequest)) ?? 0)
            if let nextOccurrence,
               project.occurrencesGenerated != occurredCount || project.nextOccurrenceDate != nextOccurrence {
                project.occurrencesGenerated = occurredCount
                project.nextOccurrenceDate = nextOccurrence
                project.updatedAt = Date()
                didMutate = true
            }
        }

        guard didMutate else { return }
        try context.save()
        SpendingProjectBackgroundService.shared.scheduleNextTask()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
    }

    /// 新开始日之前已入账、保存后会被移进回收站的期次数（编辑页提交前给用户确认用）
    func postedOccurrenceCount(of project: SpendingProject, before date: Date) -> Int {
        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(
            format: "spendingProjectId == %@ AND date < %@ AND deletedAt == nil",
            project.id as CVarArg, date as NSDate
        )
        return (try? context.count(for: request)) ?? 0
    }

    /// 判断某项目在指定日期所属周期窗口内是否已存在流水（周按当天、月/季/年按所属自然月去重）。
    /// 只认不早于项目开始日的流水：开始日后调时，新开始日之前的旧账会进回收站，它们已经不属于现在的节奏，
    /// 不能再替新节奏「占位」——否则 1 号的旧账会把同月 15 号这一期挡掉。
    private func hasOccurrence(
        projectId: UUID,
        on date: Date,
        since startDate: Date,
        frequency: SpendingProjectFrequency,
        calendar: Calendar
    ) -> Bool {
        let rangeStart: Date
        let rangeEnd: Date
        if frequency == .weekly {
            rangeStart = calendar.startOfDay(for: date)
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: rangeStart) else { return false }
            rangeEnd = nextDay
        } else {
            let comps = calendar.dateComponents([.year, .month], from: date)
            guard let monthStart = calendar.date(from: comps),
                  let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else { return false }
            rangeStart = monthStart
            rangeEnd = monthEnd
        }
        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(
            format: "spendingProjectId == %@ AND date >= %@ AND date < %@",
            projectId as CVarArg, max(rangeStart, startDate) as NSDate, rangeEnd as NSDate
        )
        request.fetchLimit = 1
        return ((try? context.count(for: request)) ?? 0) > 0
    }

    /// 兼容旧调用：一次性购买不补账，只清理旧版本遗留的关联流水。
    func syncOneOffProjects() throws {
        finance.migrateFixedExpenseSemantics()
    }

    func recordUsage(for project: SpendingProject, date: Date = Date()) throws {
        project.usageCount += 1
        if project.lastUsedDate == nil || !Calendar.current.isDate(project.lastUsedDate!, inSameDayAs: date) {
            project.usageDayCount += 1
        }
        project.lastUsedDate = date
        project.updatedAt = Date()
        try context.save()
        SpendingProjectBackgroundService.shared.scheduleNextTask()
    }

    func updatePause(for project: SpendingProject, isPaused: Bool) throws {
        project.isPaused = isPaused
        project.updatedAt = Date()
        try context.save()
        SpendingProjectBackgroundService.shared.scheduleNextTask()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
    }

    func updateReminder(for project: SpendingProject, enabled: Bool, leadDays: Int32) throws {
        guard project.isRecurring else { return }
        project.reminderEnabled = enabled
        project.reminderLeadDays = leadDays
        project.updatedAt = Date()
        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
    }

    func updateAutoGenerate(for project: SpendingProject, enabled: Bool) throws {
        guard project.isRecurring else { return }
        project.autoGenerateTransaction = enabled
        project.updatedAt = Date()
        try context.save()
        // 打开自动记账：此前仅提醒、从没记过账，从开始日起把历史各期一次补齐；关闭时只需重算下次到期日
        try syncRecurringProjects(fullReplayProjectIDs: enabled ? [project.id] : [])
    }

    func updateCustomIcon(for project: SpendingProject, icon: String?) throws {
        if let trimmed = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            project.icon = trimmed
        } else {
            project.icon = nil
        }
        project.updatedAt = Date()
        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
    }

    func updateEndCondition(for project: SpendingProject, endDate: Date?, maxOccurrences: Int32) throws {
        project.endDate = endDate
        project.maxOccurrences = maxOccurrences
        project.updatedAt = Date()
        try context.save()
        SpendingProjectBackgroundService.shared.scheduleNextTask()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
    }

    /// 周期项目编辑：已发生流水保持为历史事实，新规则（如改频率）从补账点也就是下次到期起生效，不回头改写历史。
    /// 开始日变了则从新开始日起看：
    /// - 往前提：[新开始日, 旧开始日) 这一段从没处理过，会补上；
    /// - 往后调：新开始日之前的旧账进回收站，新节奏上已经到期的期次当场补上（新开始日往往不在原来的扣款日上，
    ///   旧补账点会把它们挡在前面）。
    /// - Parameter now: 补账的「现在」时刻（测试注入固定时钟）
    func updateRecurringProject(
        _ project: SpendingProject,
        name: String? = nil,
        amount: Decimal,
        frequency: SpendingProjectFrequency? = nil,
        startDate: Date? = nil,
        endDate: Date?,
        maxOccurrences: Int32,
        category: Category? = nil,
        account: Account? = nil,
        autoGenerateTransaction: Bool? = nil,
        reminderEnabled: Bool? = nil,
        reminderLeadDays: Int32? = nil,
        now: Date = Date()
    ) throws {
        guard project.isRecurring, amount > 0 else { throw FinanceError.invalidData }
        let previousStartDate = project.startDate.startOfDay
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { project.name = trimmed }
        }
        project.amount = NSDecimalNumber(decimal: amount)
        project.amountMode = SpendingProjectAmountMode.perOccurrence.rawValue
        if let frequency { project.frequency = frequency.rawValue }
        if let startDate { project.startDate = startDate.startOfDay }
        project.endDate = endDate
        project.maxOccurrences = maxOccurrences
        if let category { project.categoryId = category.id }
        if let account { project.accountId = account.id }
        if let autoGenerateTransaction { project.autoGenerateTransaction = autoGenerateTransaction }
        if let reminderEnabled { project.reminderEnabled = reminderEnabled }
        if let reminderLeadDays { project.reminderLeadDays = reminderLeadDays }
        project.updatedAt = Date()
        try context.save()

        var fullReplayProjectIDs: Set<UUID> = []
        var reopenedStartDates: [UUID: Date] = [:]
        if project.startDate.startOfDay < previousStartDate {
            reopenedStartDates[project.id] = previousStartDate
        } else if project.startDate.startOfDay > previousStartDate {
            fullReplayProjectIDs = [project.id]
        }
        try syncRecurringProjects(
            now: now,
            fullReplayProjectIDs: fullReplayProjectIDs,
            reopenedStartDates: reopenedStartDates
        )
    }

    /// 读取项目当前贴纸位置（视图层统一走仓库入口，不直连 CoreDataStack）
    func resolvePrimaryVisual(for project: SpendingProject) -> ResolvedPlacement {
        guard let ownerKey = project.visualOwnerKey else { return .none }
        return VisualAssetRepository.shared.resolvePlacement(
            ownerKind: SpendingProject.visualOwnerKind,
            ownerKey: ownerKey,
            slot: SpendingProject.visualSlot,
            in: context
        )
    }

    /// 统一提交融合外观选择（贴纸 / 自定义图标 / 恢复默认），保证贴纸与图标互斥
    func applyAppearance(_ selection: SpendingProjectAppearanceSelection, for project: SpendingProject) async throws {
        let container = CoreDataStack.shared.persistentContainer
        let expected = resolvePrimaryVisual(for: project).winnerRevisionIDIfAny

        switch selection {
        case .unchanged:
            break
        case .sticker(let assetID, let presentation):
            if let ownerKey = project.visualOwnerKey {
                _ = try await VisualCommitCoordinator.shared.commit(
                    .applyPlacement(
                        operationID: UUID(),
                        ownerKind: SpendingProject.visualOwnerKind,
                        ownerKey: ownerKey,
                        slot: SpendingProject.visualSlot,
                        expectedSlotWinnerRevisionID: expected,
                        payload: .setAsset(.asset(assetID), presentation: presentation)
                    ),
                    in: container
                )
            }
            try updateCustomIcon(for: project, icon: nil)
        case .icon(let iconKey):
            if expected != nil, let ownerKey = project.visualOwnerKey {
                _ = try await VisualCommitCoordinator.shared.commit(
                    .applyPlacement(
                        operationID: UUID(),
                        ownerKind: SpendingProject.visualOwnerKind,
                        ownerKey: ownerKey,
                        slot: SpendingProject.visualSlot,
                        expectedSlotWinnerRevisionID: expected,
                        payload: .clear
                    ),
                    in: container
                )
            }
            try updateCustomIcon(for: project, icon: iconKey)
        case .clearToDefault:
            if expected != nil, let ownerKey = project.visualOwnerKey {
                _ = try await VisualCommitCoordinator.shared.commit(
                    .applyPlacement(
                        operationID: UUID(),
                        ownerKind: SpendingProject.visualOwnerKind,
                        ownerKey: ownerKey,
                        slot: SpendingProject.visualSlot,
                        expectedSlotWinnerRevisionID: expected,
                        payload: .clear
                    ),
                    in: container
                )
            }
            try updateCustomIcon(for: project, icon: nil)
        }
    }

    func updateOneOffProject(_ project: SpendingProject, name: String, amount: Decimal, purchaseDate: Date, category: Category) throws {
        project.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        project.amount = NSDecimalNumber(decimal: amount)
        project.startDate = purchaseDate
        project.categoryId = category.id
        project.accountId = nil
        project.autoGenerateTransaction = false
        project.occurrencesGenerated = 0
        project.nextOccurrenceDate = nil
        project.amountMode = nil
        project.paymentMode = nil
        project.updatedAt = Date()

        // 兼容历史版本：编辑时顺手清理曾经自动生成的关联流水（单条软删）。
        let request = NSFetchRequest<Transaction>(entityName: "Transaction")
        request.predicate = NSPredicate(format: "spendingProjectId == %@", project.id as CVarArg)
        for transaction in try context.fetch(request) {
            transaction.markDeleted(batchId: nil, at: Date())
        }

        try context.save()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
    }

    func deleteProject(id: NSManagedObjectID) throws {
        guard let project = try? context.existingObject(with: id) as? SpendingProject else { return }
        let now = Date()
        // 历史版本可能残留一次性购买关联流水；删除项目时一并兜底清理（单条软删）。
        if !project.isRecurring {
            let request = NSFetchRequest<Transaction>(entityName: "Transaction")
            request.predicate = NSPredicate(format: "spendingProjectId == %@", project.id as CVarArg)
            for transaction in (try? context.fetch(request)) ?? [] {
                transaction.markDeleted(batchId: nil, at: now)
            }
        }
        // 项目本体同样软删（回收站实体清单已含 SpendingProject；
        // 物理销毁同样会让持有项目的视图读死对象）
        project.markDeleted(batchId: nil, at: now)
        try context.save()
        SpendingProjectBackgroundService.shared.scheduleNextTask()
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
    }
}

// MARK: - 周期性支出后台补账

/// 用 BGAppRefreshTask 在系统允许的后台时机补齐周期流水。
/// iOS 不承诺精确到分钟，因此前台启动和打开长期成本页仍会执行同一套幂等补账。
@MainActor
final class SpendingProjectBackgroundService {
    static let shared = SpendingProjectBackgroundService()

    private let taskIdentifier = "com.holo.app.spendingProjectRefresh"

    private init() {}

    func registerBackgroundTask() {
        // BGTaskScheduler 的注册/提交接口仅限主 App 进程调用（小组件扩展 target 下编译不可用）
        // macOS 无 BGTaskScheduler：前台启动的幂等补账已覆盖同一路径
        #if !HOLO_APP_EXTENSION && canImport(UIKit)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            Task { @MainActor in
                guard let refreshTask = task as? BGAppRefreshTask else { return }
                do {
                    try SpendingProjectRepository.shared.syncRecurringProjects()
                    refreshTask.setTaskCompleted(success: true)
                } catch {
                    refreshTask.setTaskCompleted(success: false)
                }
                self.scheduleNextTask()
            }
        }
        #endif
    }

    func scheduleNextTask() {
        #if !HOLO_APP_EXTENSION && canImport(UIKit)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)

        let nextDate = SpendingProjectRepository.shared.allProjects()
            .filter { $0.isRecurring && !$0.isPaused && $0.autoGenerateTransaction && $0.hasRemainingOccurrences }
            .compactMap(\.nextOccurrenceDate)
            .min()

        guard let nextDate else { return }

        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = max(Date().addingTimeInterval(60), nextDate)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }
}

// MARK: - Notification Name

nonisolated extension Notification.Name {
    /// 财务数据发生变化时发送此通知，账本列表监听后刷新
    static let financeDataDidChange = Notification.Name("financeDataDidChange")
}

// MARK: - 副本扫描调度状态机（2026-10-09 C2，纯值可单测）

/// 副本扫描的调度决策核心：单工作者硬门禁（force 只跳过冷却，不绕过「正在扫」）、
/// in-flight 期间新变化挂 pending 结束后补一轮、完成回调按 runID 对身份。
/// 语义细节由 HoloSyncSchedulingTests 钉死；FinanceRepository 只做薄壳接线。
struct DuplicateScanGate {
    enum Decision: Equatable {
        /// 放行开跑（附本轮 runID）
        case start(UUID)
        /// in-flight：挂 pending，本轮结束后补做
        case markPending
        /// 冷却期内丢弃 / 过期回调无动作
        case dropped
    }

    private(set) var currentRunID: UUID?
    private(set) var pendingRescan = false
    private(set) var lastScanAt: Date?
    let minScanInterval: TimeInterval

    init(minScanInterval: TimeInterval) {
        self.minScanInterval = minScanInterval
    }

    var isScanning: Bool { currentRunID != nil }

    func isRunning(runID: UUID) -> Bool { currentRunID == runID }

    mutating func request(force: Bool, now: Date) -> Decision {
        if currentRunID != nil {
            pendingRescan = true
            return .markPending
        }
        if !force, let last = lastScanAt, now.timeIntervalSince(last) < minScanInterval {
            return .dropped
        }
        let id = UUID()
        currentRunID = id
        lastScanAt = now
        return .start(id)
    }

    mutating func finish(runID: UUID, now: Date) -> Decision {
        guard currentRunID == runID else { return .dropped }
        currentRunID = nil
        guard pendingRescan else { return .dropped }
        pendingRescan = false
        let id = UUID()
        currentRunID = id
        lastScanAt = now
        return .start(id)
    }
}
