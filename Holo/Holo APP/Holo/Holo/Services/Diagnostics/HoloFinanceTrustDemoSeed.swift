//
//  HoloFinanceTrustDemoSeed.swift
//  Holo
//
//  DEBUG + 模拟器专用合成账本（2026-12-27 财务可信度专项）：无头模拟器端到端验收 HoloAI 财务问答用。
//  启动参数 -HoloFinanceTrustDemoSeed 触发；数据全部为脱敏合成样本（结构与真实事故同构：
//  一笔大额治疗 + 大额退款、多笔小额、一笔全额退款、对象标签、餐饮房租、上月基线）。
//  幂等：已种过则跳过；带 -HoloFinanceTrustDemoSeedReset 时先删掉上次种的流水再重种。
//  真机 / 生产不可达（#if DEBUG && targetEnvironment(simulator) + 显式启动参数双门禁）。
//

#if DEBUG
import CoreData
import Foundation

@MainActor
enum HoloFinanceTrustDemoSeed {

    static let launchArgument = "-HoloFinanceTrustDemoSeed"
    static let resetArgument = "-HoloFinanceTrustDemoSeedReset"

    static func seedIfNeeded() async {
        #if targetEnvironment(simulator)
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains(launchArgument) || arguments.contains(resetArgument) else { return }
        guard !CloudKitRuntimeAvailability.isAvailable else {
            diag("skipped: CloudKit available (not an isolated simulator)")
            return
        }
        let repo = FinanceRepository.shared
        repo.setup()
        let defaults = UserDefaults.standard
        let seededBefore = defaults.string(forKey: seededIDsKey) != nil
        if seededBefore, !arguments.contains(resetArgument) {
            diag("already seeded, skip")
            return
        }
        do {
            if seededBefore {
                let stored = UserDefaults.standard.string(forKey: seededIDsKey) ?? ""
                let ids = stored.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
                for tx in repo.findTransactions(by: ids) {
                    for refund in try await repo.getRefunds(for: tx) {
                        try await repo.deleteTransaction(refund)
                    }
                    try await repo.deleteTransaction(tx)
                }
                try repo.context.save()
                diag("reset: removed \(ids.count) seeded transactions")
            }
            let ids = try await seed(repo: repo)
            defaults.set(ids.map(\.uuidString).joined(separator: ","), forKey: seededIDsKey)
            diag("seeded \(ids.count) transactions")
        } catch {
            diag("seed FAILED: \(error)")
        }
        #endif
    }

    #if targetEnvironment(simulator)
    private static let seededIDsKey = "holoFinanceTrustDemoSeed.transactionIDs"
    private static let objectName = "小石头"

    private static func diag(_ line: String) {
        let path = NSTemporaryDirectory() + "holo-finance-trust-seed.log"
        let stamped = "\(Date()) \(line)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(stamped.data(using: .utf8)!)
            try? handle.close()
        } else {
            try? stamped.data(using: .utf8)!.write(to: URL(fileURLWithPath: path))
        }
    }

    private static func monthDay(_ day: Int, monthsAgo: Int = 0, hour: Int = 12) -> Date {
        let calendar = Calendar.current
        let today = calendar.dateComponents([.year, .month, .day], from: Date())
        let targetMonth = calendar.date(byAdding: .month, value: -monthsAgo, to: calendar.date(from: today)!)
        let range = calendar.range(of: .day, in: .month, for: targetMonth!)?.count ?? 28
        let safeDay = monthsAgo == 0 ? min(day, max(today.day!, 1)) : min(day, range)
        var comps = calendar.dateComponents([.year, .month], from: targetMonth!)
        comps.day = safeDay
        comps.hour = hour
        return calendar.date(from: comps)!
    }

    private static func category(_ repo: FinanceRepository, name: String, type: TransactionType, parent: Category? = nil, icon: String) -> Category {
        if let existing = repo.getAllCategoriesSync().first(where: { $0.name == name && $0.transactionType == type && $0.parentId == parent?.id }) {
            return existing
        }
        return Category.create(in: repo.context, name: name, icon: icon, color: "#8E8E93", type: type.rawValue, parentId: parent?.id)
    }

    private static func seed(repo: FinanceRepository) async throws -> [UUID] {
        let pet = category(repo, name: "宠物", type: .expense, icon: "pawprint")
        let petMedical = category(repo, name: "宠物医疗", type: .expense, parent: pet, icon: "cross.case")
        let petSupplies = category(repo, name: "宠物用品", type: .expense, parent: pet, icon: "pawprint")
        // 记账只能挂二级科目：一级用系统已有的同名分类，没有就建；二级按需建
        let diningParent = repo.getAllCategoriesSync().first { $0.name == "餐饮" && $0.parentId == nil && $0.transactionType == .expense }
            ?? category(repo, name: "餐饮", type: .expense, icon: "fork.knife")
        let dining = category(repo, name: "聚餐", type: .expense, parent: diningParent, icon: "fork.knife")
        let housingParent = repo.getAllCategoriesSync().first { $0.name == "住房" && $0.parentId == nil && $0.transactionType == .expense }
            ?? category(repo, name: "住房", type: .expense, icon: "house")
        let housing = category(repo, name: "房租", type: .expense, parent: housingParent, icon: "house")
        let incomeParent = repo.getAllCategoriesSync().first { $0.parentId == nil && $0.transactionType == .income }
            ?? category(repo, name: "收入", type: .income, icon: "banknote")
        let salary = category(repo, name: "工资", type: .income, parent: incomeParent, icon: "banknote")
        try repo.context.save()

        let account: Account
        if let existing = repo.getAccounts(includeArchived: false).first(where: { $0.name == "储蓄卡" }) {
            account = existing
        } else {
            account = try repo.addAccount(name: "储蓄卡", type: .bank, initialBalance: 12_345.67)
        }

        FinanceTagRepository.shared.createTag(name: Self.objectName, groupId: FinanceTagGroup.objectGroupId)

        var ids: [UUID] = []
        func add(_ amount: Decimal, _ category: Category, _ day: Int, monthsAgo: Int = 0, note: String, tags: [String] = []) async throws -> Transaction {
            let tx = try await repo.addTransaction(amount: amount, type: category.transactionType, category: category, account: account,
                                                   date: Self.monthDay(day, monthsAgo: monthsAgo), note: note, tags: tags)
            ids.append(tx.id)
            return tx
        }
        func refund(_ original: Transaction, _ amount: Decimal, _ day: Int) async throws {
            let tx = try await repo.addRefundTransaction(original: original, amount: amount, date: Self.monthDay(day, hour: 15), remark: "退款")
            ids.append(tx.id)
        }

        let treatment = try await add(1659, petMedical, 12, note: "小石头治疗", tags: [Self.objectName])
        try await refund(treatment, 1343, 12)
        _ = try await add(135, petMedical, 12, note: "社区诊所复查", tags: [Self.objectName])
        _ = try await add(106.57, petSupplies, 25, note: "猫砂")
        _ = try await add(45, petSupplies, 26, note: "眼药水", tags: [Self.objectName])
        _ = try await add(212, petSupplies, 26, note: "处方粮", tags: [Self.objectName])
        _ = try await add(165, petSupplies, 26, note: "乳铁蛋白")
        _ = try await add(600, dining, 20, note: "朋友聚餐")
        _ = try await add(4000, housing, 1, note: "房租")
        let toy = try await add(88, petSupplies, 15, note: "退掉的玩具")
        try await refund(toy, 88, 16)
        _ = try await add(801.65, petSupplies, 10, monthsAgo: 1, note: "上月猫粮")
        _ = try await add(8000, salary, 3, note: "工资")
        return ids
    }
    #endif
}
#endif
