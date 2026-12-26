//
//  ReceiptLineItemAttachmentService.swift
//  Holo
//
//  购物小账挂载与事后补挂服务（一期 M2，2026-12-20）
//  设计约束：
//  - persistVisionDetail 内部吞错记日志，绝不抛出阻断主账单落账；
//  - 只匹配用户账本里真实存在的活支出分类（三级回落），绝不新建分类；
//  - attachDetailFromImages 用于事后补挂：不新建交易、不改主账单金额，只挂载/更新小账明细。
//

import Foundation
import os.log

@MainActor
enum ReceiptLineItemAttachmentService {

    private static let logger = Logger(subsystem: "com.holo.app", category: "ReceiptLineItemAttachment")

    enum AttachError: LocalizedError {
        case transactionNotFound
        case notExpenseTransaction
        case noLineItemsDetected(String?)

        var errorDescription: String? {
            switch self {
            case .transactionNotFound:
                return String(localized: "找不到对应的账单记录。")
            case .notExpenseTransaction:
                return String(localized: "只有普通支出账单支持补充购物明细。")
            case .noLineItemsDetected(let reason):
                return reason ?? String(localized: "图片里没有识别出 2 件以上的商品明细，请换一张清晰订单或小票再试。")
            }
        }
    }

    static func acceptsDetail(_ detail: HoloVisionReceiptDetail) -> Bool {
        if detail.items.count >= 2 { return true }
        guard detail.items.count == 1, let only = detail.items.first else { return false }
        return (only.standardAmount ?? 0) > 0 && only.standardUnit != nil
    }

    /// 无侵入挂载：将识图返回的购物小账明细对齐用户现有分类后落库。
    /// 失败仅记录日志，绝不影响主账单已成功的入账结果。
    @discardableResult
    static func persistVisionDetail(
        _ detail: HoloVisionReceiptDetail,
        forTransactionID transactionID: UUID,
        parentCategoryID: UUID?,
        purchasedAt: Date,
        repository: TransactionLineItemRepository? = nil,
        financeRepository: FinanceRepository? = nil,
        postNotification: Bool = true
    ) -> TransactionLineItemSummary? {
        guard acceptsDetail(detail) else { return nil }
        let repo = repository ?? .shared
        let finRepo = financeRepository ?? .shared

        let liveCategories = finRepo.getAllCategoriesSync().filter { $0.transactionType == .expense }
        let categoryEntries = liveCategories.map {
            ReceiptLineItemCategoryMatcher.CategoryEntry(id: $0.id, name: $0.name, parentId: $0.parentId)
        }
        var categoryNamesByID: [UUID: String] = [:]
        for entry in categoryEntries { categoryNamesByID[entry.id] = entry.name }

        let metaSnapshot = TransactionReceiptMetaSnapshot(
            transactionId: transactionID,
            merchant: detail.merchant,
            listTotal: Decimal(detail.listTotal),
            shippingFee: Decimal(detail.shippingFee),
            discountTotal: Decimal(detail.discountTotal),
            paidTotal: Decimal(detail.paidTotal),
            allocationModeRaw: detail.allocationMode,
            residualAmount: Decimal(detail.residualAmount),
            warningReason: detail.warningReason
        )

        let itemSnapshots: [TransactionLineItemSnapshot] = detail.items.map { item in
            let validUserCategoryID = item.userSelectedCategoryId.flatMap {
                categoryNamesByID[$0] != nil ? $0 : nil
            }
            let matchedCategoryID = validUserCategoryID ?? ReceiptLineItemCategoryMatcher.matchCategoryID(
                for: ReceiptLineItemCategoryMatcher.Query(
                    rawName: item.rawName,
                    normalizedName: item.normalizedName,
                    categoryCandidate: item.categoryCandidate,
                    normalizedCategoryCandidate: item.normalizedCategoryCandidate,
                    semanticCategoryHint: item.semanticCategoryHint,
                    attributeTags: item.attributeTags
                ),
                in: categoryEntries,
                parentCategoryID: parentCategoryID
            )
            return TransactionLineItemSnapshot(
                transactionId: transactionID,
                sortOrder: item.index,
                rawName: item.rawName,
                normalizedName: item.normalizedName,
                brand: item.brand,
                merchant: detail.merchant,
                specText: item.specText,
                standardAmount: item.standardAmount,
                standardUnit: item.standardUnit,
                quantity: item.quantity,
                listAmount: Decimal(item.listAmount),
                paidAmount: Decimal(item.paidAmount),
                unitPricePerStandard: item.unitPricePerStandard,
                unitPriceLabel: item.unitPriceLabel,
                categoryId: matchedCategoryID,
                categoryCandidate: item.normalizedCategoryCandidate ?? item.categoryCandidate,
                attributeTags: item.attributeTags,
                needsReview: item.needsReview,
                reviewHint: item.reviewHint,
                purchasedAt: purchasedAt
            )
        }

        do {
            try repo.saveReceiptDetail(
                for: transactionID,
                purchasedAt: purchasedAt,
                meta: metaSnapshot,
                items: itemSnapshots,
                postNotification: postNotification
            )
            return repo.fetchSummaries(for: [transactionID], categoryNamesByID: categoryNamesByID)[transactionID]
        } catch {
            logger.error("保存购物小账明细失败（tx \(transactionID, privacy: .public)）：\(error.localizedDescription)")
            return nil
        }
    }

    /// 单品标准物品词静默沉淀（2026-12-25）：
    /// 当主账单没有多件购物小账明细、但识图明确抽出单一标准物品词（如「棉签」「猫砂」）时，
    /// 写入一条 1 件标准明细供后续按物品查询、频率分析与历史词库对齐复用；失败吞错记日志，绝不阻断主账单。
    static func persistCanonicalItemIfNeeded(
        canonicalItem: String?,
        rawDisplayName: String?,
        merchant: String?,
        amount: Decimal,
        forTransactionID transactionID: UUID,
        parentCategoryID: UUID?,
        purchasedAt: Date,
        repository: TransactionLineItemRepository? = nil,
        postNotification: Bool = false
    ) {
        guard let rawCanonical = canonicalItem?.trimmingCharacters(in: .whitespacesAndNewlines),
              rawCanonical.count >= 2, rawCanonical.count <= 24,
              amount > 0 else {
            return
        }
        let repo = repository ?? .shared
        // 已有购物明细（如多件小票或已补挂明细）时绝不覆盖
        guard repo.fetchItems(for: transactionID).isEmpty else { return }

        let cleanedRaw = rawDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveRaw = (cleanedRaw?.isEmpty == false) ? cleanedRaw! : rawCanonical
        let cleanedMerchant = merchant?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveMerchant = (cleanedMerchant?.isEmpty == false) ? cleanedMerchant : nil

        let metaSnapshot = TransactionReceiptMetaSnapshot(
            transactionId: transactionID,
            merchant: effectiveMerchant,
            listTotal: amount,
            shippingFee: 0,
            discountTotal: 0,
            paidTotal: amount,
            allocationModeRaw: "exact",
            residualAmount: 0,
            warningReason: nil
        )
        let itemSnapshot = TransactionLineItemSnapshot(
            transactionId: transactionID,
            sortOrder: 0,
            rawName: effectiveRaw,
            normalizedName: rawCanonical,
            brand: nil,
            merchant: effectiveMerchant,
            specText: nil,
            standardAmount: nil,
            standardUnit: nil,
            quantity: 1,
            listAmount: amount,
            paidAmount: amount,
            unitPricePerStandard: nil,
            unitPriceLabel: nil,
            categoryId: parentCategoryID,
            categoryCandidate: rawCanonical,
            attributeTags: [],
            needsReview: false,
            reviewHint: nil,
            purchasedAt: purchasedAt
        )
        do {
            try repo.saveReceiptDetail(
                for: transactionID,
                purchasedAt: purchasedAt,
                meta: metaSnapshot,
                items: [itemSnapshot],
                postNotification: postNotification
            )
        } catch {
            logger.error("静默沉淀标准物品词失败（tx \(transactionID, privacy: .public)）：\(error.localizedDescription)")
        }
    }

    /// 事后补挂：对已记账的主支出单补传 1~4 张小票/订单截图，提取商品明细并挂载。
    /// 绝不新建主账单、绝不修改主账单金额。
    static func attachDetailFromImages(
        _ rawImages: [Data],
        toTransactionID transactionID: UUID
    ) async throws -> TransactionLineItemSummary {
        guard let transaction = FinanceRepository.shared.findTransaction(by: transactionID) else {
            throw AttachError.transactionNotFound
        }
        guard transaction.transactionType == .expense, !transaction.isTransfer, !transaction.isRefund else {
            throw AttachError.notExpenseTransaction
        }
        let parentCategoryID = transaction.category?.id
        let purchasedAt = transaction.date
        let merchantNote = transaction.note
        let paidTotal = NSDecimalNumber(decimal: abs(transaction.amount.decimalValue)).doubleValue

        let jpegs = await HoloVisionImagePipeline.preparedVisionJPEGPayloadsInBackground(from: rawImages)
        guard !jpegs.isEmpty else {
            throw AttachError.noLineItemsDetected(String(localized: "图片读取失败，请换一张试试。"))
        }

        let extractedDetail: HoloVisionReceiptDetail?
        do {
            extractedDetail = try await HoloVisionExtractionService.shared.extractLineItems(
                precompressedJPEGs: jpegs,
                usageActionId: UUID().uuidString,
                paidTotal: paidTotal > 0 ? paidTotal : nil,
                merchant: merchantNote,
                caption: merchantNote.map { "补充商品明细：\($0)" }
            )
        } catch APIError.httpError(404, _) {
            // 兼容尚未发版新专路的旧后端
            let outcome = try await HoloVisionExtractionService.shared.extract(
                rawImages: rawImages,
                caption: merchantNote.map { "补充商品明细：\($0)" },
                precompressedJPEGs: jpegs
            )
            if let rejection = outcome.rejectionText {
                throw AttachError.noLineItemsDetected(rejection)
            }
            extractedDetail = outcome.understanding.transactions.first(where: { $0.receiptDetail != nil })?.receiptDetail
        }

        guard let detail = extractedDetail, acceptsDetail(detail) else {
            throw AttachError.noLineItemsDetected(nil)
        }
        guard let summary = persistVisionDetail(
            detail,
            forTransactionID: transactionID,
            parentCategoryID: parentCategoryID,
            purchasedAt: purchasedAt,
            postNotification: true
        ) else {
            throw AttachError.noLineItemsDetected(String(localized: "保存购物明细时出错，请稍后重试。"))
        }
        return summary
    }

    /// 轻量摘要文案（如「买菜、饮品、零食」），供聊天回执条展示
    static func compactSummaryText(for detail: HoloVisionReceiptDetail) -> String {
        var counts: [String: Int] = [:]
        for item in detail.items {
            let key = item.normalizedCategoryCandidate ?? item.semanticCategoryHint ?? "其他"
            counts[key, default: 0] += 1
        }
        let top = counts.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        return top.joined(separator: " / ")
    }
}
