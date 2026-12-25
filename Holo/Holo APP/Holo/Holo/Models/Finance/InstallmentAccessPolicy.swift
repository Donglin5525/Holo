//
//  InstallmentAccessPolicy.swift
//  Holo
//
//  分期准入策略（2026-12-16 拍板：分期从 Plus 专属改为免费有限开放）。
//  Plus 不受限；免费版两条限制——账本里现存的分期最多 3 个（按分期组去重，软删的不算），
//  且一次只能有一个「未结束」的分期（组内还有期次的交易日期晚于现在）。
//  Plus 过期后已超额的免费用户：现有分期保留、可编辑，只是不能再建新的。
//
//  只约束「创建新分期组」（新建分期 / 把普通交易转成分期）；编辑已有分期
//  （改期数、金额、删除、取消分期）任何用户随时可做，不经过这里。
//
//  纯函数、不碰托管对象：入口先把库里的分期折叠成值快照再判定，UI 与测试只消费值
//  （弹层不长时间持有可失效的托管对象）。
//

import CoreData
import Foundation

// MARK: - 值快照

/// 一个分期组的值快照（只含未软删的交易）
nonisolated struct InstallmentGroupSnapshot: Equatable, Sendable {
    let groupId: UUID
    /// 组内各期共用的备注（没填为 nil）
    let note: String?
    /// 每期金额（含手续费）
    let perPeriodAmount: Decimal
    /// 组内各期的交易日期
    let dueDates: [Date]

    /// 最后一期的交易日期（空快照为 nil）
    var lastDueDate: Date? { dueDates.max() }

    /// 还没到期的期数
    func remainingPeriods(asOf now: Date) -> Int {
        dueDates.filter { $0 > now }.count
    }
}

/// 占位中的分期：「一次一个」说明文案的素材
nonisolated struct InstallmentOccupancy: Equatable, Sendable {
    let groupId: UUID
    let note: String?
    let perPeriodAmount: Decimal
    let remainingPeriods: Int
    let lastDueDate: Date
}

// MARK: - 判定结果

nonisolated enum InstallmentAccessDecision: Equatable, Sendable {
    /// 可以创建；usedCount = 账本里现存的分期组数
    case allowed(usedCount: Int)
    /// 免费版一次只能进行一个分期，occupying 是正在占位的那个
    case blockedByActiveInstallment(occupying: InstallmentOccupancy)
    /// 免费版的分期名额已用满；usedCount = 账本里现存的分期组数
    case blockedByQuota(usedCount: Int)
}

// MARK: - 策略规则

nonisolated enum InstallmentAccessPolicy {

    /// 免费版账本里最多能有几个分期
    static let freeTierGroupLimit = 3

    /// 能否创建新分期组（纯函数，单测入口）。
    /// - Parameters:
    ///   - groups: 账本里现存的分期组快照（只含未软删的交易）
    ///   - now: 判定时刻，「未结束」= 组内还有期次的交易日期晚于它
    /// 判定顺序：先名额（现存已满 → 付费墙，等下去也没有用），后「一次一个」
    /// （名额未满且另有未结束的分期 → 说明卡，到期后确实能建下一个）。
    static func evaluate(
        isPlusActive: Bool,
        groups: [InstallmentGroupSnapshot],
        now: Date = Date()
    ) -> InstallmentAccessDecision {
        if isPlusActive { return .allowed(usedCount: groups.count) }

        if groups.count >= freeTierGroupLimit {
            return .blockedByQuota(usedCount: groups.count)
        }

        for group in groups {
            guard let lastDueDate = group.lastDueDate, lastDueDate > now else { continue }
            return .blockedByActiveInstallment(
                occupying: InstallmentOccupancy(
                    groupId: group.groupId,
                    note: group.note,
                    perPeriodAmount: group.perPeriodAmount,
                    remainingPeriods: group.remainingPeriods(asOf: now),
                    lastDueDate: lastDueDate
                )
            )
        }

        return .allowed(usedCount: groups.count)
    }
}

// MARK: - 库快照

extension InstallmentAccessPolicy {

    /// 账本里现存的分期组快照：只取未软删的交易，按分期组折叠。
    /// iCloud 同 id 副本行按一笔计（否则剩余期数会翻倍）。
    @MainActor
    static func currentGroups(
        in context: NSManagedObjectContext = CoreDataStack.shared.viewContext
    ) -> [InstallmentGroupSnapshot] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "installmentGroupId != nil"),
            Transaction.notDeletedPredicate
        ])
        let rows = (try? context.fetch(request)) ?? []

        var rowsByGroup: [UUID: [Transaction]] = [:]
        var seenTransactionIDs = Set<UUID>()
        for row in rows {
            guard let groupId = row.installmentGroupId,
                  seenTransactionIDs.insert(row.id).inserted else { continue }
            rowsByGroup[groupId, default: []].append(row)
        }

        // members 由 append 构成，必然非空
        return rowsByGroup.map { groupId, members in
            let ordered = members.sorted { $0.date < $1.date }
            return InstallmentGroupSnapshot(
                groupId: groupId,
                note: ordered[0].note,
                perPeriodAmount: ordered[0].amountAsDecimal,
                dueDates: ordered.map(\.date)
            )
        }
    }
}
