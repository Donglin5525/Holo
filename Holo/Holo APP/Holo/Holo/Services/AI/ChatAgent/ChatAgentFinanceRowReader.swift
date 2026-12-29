//
//  ChatAgentFinanceRowReader.swift
//  Holo
//
//  聊天查账的流水读取（2026-12-27 财务可信度专项）。
//  把一次查询需要的全部行（流水、退款、小票明细）读出来，转成纯值类型；
//  明细快照与金额核算用的事实快照出自同一次读取，不重复读盘。
//  只依赖传入的上下文：正式环境在账本的后台上下文上跑，不占主线程；
//  指定单笔时只读那一笔，不扫描全账本。
//

import CoreData
import Foundation

nonisolated struct ChatAgentFinanceRows: Sendable {
    let transactions: [ChatAgentTransactionSnapshot]
    let financeFacts: FinanceFactSnapshot
    let excludedReceiptCount: Int
}

nonisolated enum ChatAgentFinanceRowReader {

    /// 按窗口读取（startDate 为 nil = 全部时间，到 endDate 为止）
    static func readWindow(
        context: NSManagedObjectContext,
        startDate: Date?,
        endDate: Date,
        asOf: Date,
        excludedTransactionIDs: Set<UUID>,
        projectNameByID: [UUID: String],
        parentCategoryNames: [UUID: String]
    ) throws -> ChatAgentFinanceRows {
        let rows: [Transaction]
        do {
            rows = try FinanceFactReader.windowRows(context: context, from: startDate, to: endDate, asOf: asOf)
        } catch let error as FinanceFactReadError {
            throw error
        } catch {
            throw FinanceFactReadError.transactionReadFailed
        }
        return try assemble(
            context: context, rows: rows, startDate: startDate, endDate: endDate, asOf: asOf,
            excludedTransactionIDs: excludedTransactionIDs, projectNameByID: projectNameByID, parentCategoryNames: parentCategoryNames
        )
    }

    /// 指定单笔：只读这一笔（及其退款、小票明细），不扫描全账本
    static func readTransaction(
        context: NSManagedObjectContext,
        id: UUID,
        asOf: Date,
        excludedTransactionIDs: Set<UUID>,
        projectNameByID: [UUID: String],
        parentCategoryNames: [UUID: String]
    ) throws -> ChatAgentFinanceRows {
        let rows: [Transaction]
        do {
            rows = try FinanceFactReader.transactionRow(id: id, context: context, asOf: asOf)
        } catch let error as FinanceFactReadError {
            throw error
        } catch {
            throw FinanceFactReadError.transactionReadFailed
        }
        return try assemble(
            context: context, rows: rows, startDate: nil, endDate: asOf, asOf: asOf,
            excludedTransactionIDs: excludedTransactionIDs, projectNameByID: projectNameByID, parentCategoryNames: parentCategoryNames
        )
    }

    private static func assemble(
        context: NSManagedObjectContext,
        rows: [Transaction],
        startDate: Date?,
        endDate: Date,
        asOf: Date,
        excludedTransactionIDs: Set<UUID>,
        projectNameByID: [UUID: String],
        parentCategoryNames: [UUID: String]
    ) throws -> ChatAgentFinanceRows {
        // 财务事实快照：原单 + 退款在同一读取段内取齐（Decimal）。退款读失败整次查询失败，绝不默认零退款。
        let financeFacts: FinanceFactSnapshot
        do {
            financeFacts = try FinanceFactReader.makeSnapshot(
                context: context, windowRows: rows, from: startDate, to: endDate, asOf: asOf,
                projectNameByID: projectNameByID, parentCategoryNames: parentCategoryNames
            )
        } catch let error as FinanceFactReadError {
            throw error
        } catch {
            throw FinanceFactReadError.transactionReadFailed
        }
        let refundedTotals = Dictionary(
            financeFacts.expenses.map { ($0.id, $0.refundedAmount) },
            uniquingKeysWith: { first, _ in first }
        )
        // 小票明细与元数据：分块读取（零逐条 N+1）
        let expenseTxIDs = rows
            .filter { $0.transactionType == .expense && $0.refundOfTransactionId == nil && !excludedTransactionIDs.contains($0.id) }
            .map(\.id)
        let lineItemsByTx = try FinanceFactReader.lineItemsByTransaction(context: context, ids: expenseTxIDs)
        let receiptMetasByTx = try FinanceFactReader.receiptMetasByTransaction(context: context, ids: expenseTxIDs)

        var excludedReceiptCount = 0
        let txSnapshots: [ChatAgentTransactionSnapshot] = rows
            // 转账两条腿与对账调整不进收支（对账调整已在查询条件里排除）
            .filter { !$0.isTransfer }
            .map { tx in
                let isRefund = tx.refundOfTransactionId != nil
                let isExcludedFromAI = !isRefund && excludedTransactionIDs.contains(tx.id)
                if isExcludedFromAI { excludedReceiptCount += 1 }
                let refundedAmt = (tx.transactionType == .expense && !isRefund)
                    ? NSDecimalNumber(decimal: refundedTotals[tx.id] ?? 0).doubleValue
                    : 0
                return ChatAgentTransactionSnapshot(
                    id: tx.id,
                    date: tx.date,
                    isExpense: tx.transactionType == .expense && !isRefund,
                    isIncome: tx.transactionType == .income && !isRefund,
                    isRefund: isRefund,
                    amount: tx.amount.doubleValue,
                    categoryName: tx.category?.name ?? "其他",
                    parentCategoryName: tx.category.flatMap { parentCategoryNames[$0.id] },
                    note: tx.note,
                    remark: tx.remark,
                    accountName: tx.account?.name,
                    projectName: tx.financeProjectId.flatMap { projectNameByID[$0] },
                    tags: tx.tags ?? [],
                    refundOfTransactionId: tx.refundOfTransactionId,
                    refundedAmount: refundedAmt,
                    receiptMeta: (isRefund || isExcludedFromAI) ? nil : receiptMetasByTx[tx.id],
                    lineItems: (isRefund || isExcludedFromAI) ? [] : (lineItemsByTx[tx.id] ?? []),
                    isReceiptExcludedFromAI: isExcludedFromAI
                )
            }
        return ChatAgentFinanceRows(
            transactions: txSnapshots, financeFacts: financeFacts, excludedReceiptCount: excludedReceiptCount
        )
    }
}
