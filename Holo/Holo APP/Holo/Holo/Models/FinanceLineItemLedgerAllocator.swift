//
//  FinanceLineItemLedgerAllocator.swift
//  Holo
//
//  购物小账分类统计与预算分配纯函数内核（一期 M2，2026-12-20）
//  核心不变量（严格守恒）：
//    1. 无小账明细 → 原样归入 (tx.categoryId, netAmount)；
//    2. 有小账明细且明细总和 ≠ tx.grossAmount（手动改主账单总额或小票漏拍 residualAmount）→
//       差额归入主账单 tx.categoryId，保证总额严格等于主账单净支出；
//    3. 商品记录的 categoryId 已不存在或已软删 → 自动回落主账单 tx.categoryId（杜绝孤儿分类）；
//    4. 部分退款（0 < refunded < gross）→ 按整数「分」最大余数法等比例扣减净额；全额退款直接跳过；
//    5. 回收站软删的主账单不进入输入列表，天然 100% 隐身；恢复后自动回归。
//

import Foundation

nonisolated enum FinanceLineItemLedgerAllocator {

    struct TransactionSlice: Sendable, Equatable {
        let transactionId: UUID
        let grossAmount: Decimal
        let refundedAmount: Decimal
        let primaryOrSubCategoryId: UUID?
    }

    struct ItemSlice: Sendable, Equatable {
        let categoryId: UUID?
        let paidAmount: Decimal
    }

    struct AllocationBucket: Sendable, Equatable {
        let transactionId: UUID
        let categoryId: UUID?
        let amount: Decimal
        let isFromLineItem: Bool
        let itemCount: Int
    }

    static func allocate(
        transactions: [TransactionSlice],
        lineItemsByTransaction: [UUID: [ItemSlice]],
        validCategoryIDs: Set<UUID>
    ) -> [AllocationBucket] {
        var result: [AllocationBucket] = []

        for tx in transactions {
            let netAmount = RefundNetting.net(gross: tx.grossAmount, refunded: tx.refundedAmount)
            guard netAmount > 0 else { continue }

            guard let items = lineItemsByTransaction[tx.transactionId], !items.isEmpty else {
                result.append(AllocationBucket(
                    transactionId: tx.transactionId,
                    categoryId: tx.primaryOrSubCategoryId,
                    amount: netAmount,
                    isFromLineItem: false,
                    itemCount: 0
                ))
                continue
            }

            let grossCents = toCents(tx.grossAmount)
            let netCents = toCents(netAmount)
            guard grossCents > 0, netCents > 0 else { continue }

            // 先按目标分类汇总原始明细金额（已删/悬空分类回落到主账单分类）
            var groupedCents: [UUID?: Int] = [:]
            var groupedCounts: [UUID?: Int] = [:]
            var sumItemCents = 0

            for item in items {
                let itemCents = max(0, toCents(item.paidAmount))
                guard itemCents > 0 else { continue }
                let resolvedCatID: UUID?
                if let cid = item.categoryId, validCategoryIDs.contains(cid) {
                    resolvedCatID = cid
                } else {
                    resolvedCatID = tx.primaryOrSubCategoryId
                }
                groupedCents[resolvedCatID, default: 0] += itemCents
                groupedCounts[resolvedCatID, default: 0] += 1
                sumItemCents += itemCents
            }

            if sumItemCents == 0 {
                result.append(AllocationBucket(
                    transactionId: tx.transactionId,
                    categoryId: tx.primaryOrSubCategoryId,
                    amount: netAmount,
                    isFromLineItem: false,
                    itemCount: 0
                ))
                continue
            }

            // 若明细合计与主账单原额有差额（手动改总额 / 缺项熔断），差额归入主账单分类
            if sumItemCents < grossCents {
                let diff = grossCents - sumItemCents
                groupedCents[tx.primaryOrSubCategoryId, default: 0] += diff
            }

            // 按最终净额（扣退款后）与各组权重做整数「分」最大余数法守恒分配
            let entries = groupedCents
                .filter { $0.value > 0 }
                .sorted { $0.value > $1.value }
            let weights = entries.map(\.value)
            let allocatedCents = allocateCents(weights: weights, targetCents: netCents)

            for (idx, entry) in entries.enumerated() {
                let cents = allocatedCents[idx]
                guard cents > 0 else { continue }
                result.append(AllocationBucket(
                    transactionId: tx.transactionId,
                    categoryId: entry.key,
                    amount: Decimal(cents) / 100,
                    isFromLineItem: true,
                    itemCount: groupedCounts[entry.key] ?? 0
                ))
            }
        }

        return result
    }

    private static func toCents(_ value: Decimal) -> Int {
        let number = NSDecimalNumber(decimal: value * 100)
        return number.rounding(accordingToBehavior: nil).intValue
    }

    private static func allocateCents(weights: [Int], targetCents: Int) -> [Int] {
        guard !weights.isEmpty, targetCents > 0 else { return weights.map { _ in 0 } }
        let sumW = Double(weights.reduce(0, +))
        guard sumW > 0 else { return weights.map { _ in 0 } }

        let exact = weights.map { (Double($0) / sumW) * Double(targetCents) }
        var floors = exact.map { Int(floor($0)) }
        var diff = targetCents - floors.reduce(0, +)

        if diff > 0 {
            var order: [(idx: Int, rem: Double)] = []
            order.reserveCapacity(exact.count)
            for (idx, value) in exact.enumerated() {
                order.append((idx: idx, rem: value - floor(value)))
            }
            order.sort { lhs, rhs in
                if lhs.rem != rhs.rem { return lhs.rem > rhs.rem }
                return lhs.idx < rhs.idx
            }
            var cursor = 0
            while diff > 0 {
                floors[order[cursor % order.count].idx] += 1
                cursor += 1
                diff -= 1
            }
        }
        return floors
    }
}
