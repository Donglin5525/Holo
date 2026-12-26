//
//  VisionChatExecutionBuilder.swift
//  Holo
//
//  截图记账聊天卡确定性构建器（2026-12-20）：
//  彻底替代旧「把识别结果拼成自然语言再喂给二段通用意图 LLM」——
//  1. 100% 根治截图记账被误判成任务/想法；
//  2. 立省 ~3.4s 二段延迟与近 6,000 tokens 成本；
//  3. 把 matchedAccountID 一并写入 renderData["visionAccountId"]，重启不丢账户。
//

import Foundation

@MainActor
enum VisionChatExecutionBuilder {

    struct Result {
        let parseBatch: AIParseBatch
        let executionBatch: AIExecutionBatch
        let finalText: String
    }

    static func build(
        understanding: HoloVisionUnderstanding,
        caption: String?,
        expectsAsyncLineItems: Bool,
        financeRepository: FinanceRepository? = nil,
        draftResolver: FinanceTransactionDraftResolver? = nil
    ) async -> Result {
        let finRepo = financeRepository ?? .shared
        let resolver = draftResolver ?? .shared
        let trimmedCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)

        let expenseCategories = (try? await finRepo.getCategories(by: .expense)) ?? []
        let incomeCategories = (try? await finRepo.getCategories(by: .income)) ?? []

        var parseItems: [AIParseItem] = []
        var executionItems: [AIExecutionItem] = []
        let isSingleTransaction = understanding.transactions.count == 1

        for tx in understanding.transactions {
            let intent: AIIntent = tx.isIncome ? .recordIncome : .recordExpense
            let txType: TransactionType = tx.isIncome ? .income : .expense
            let amountString = formatAmountString(tx.amount)

            var renderData: [String: String] = [
                "amount": amountString,
                "type": tx.isIncome ? "income" : "expense",
                "confirmationStatus": "pending",
                "pendingKind": "transaction",
            ]

            let resolvedNote = resolveNote(for: tx, understanding: understanding)
            if let resolvedNote, !resolvedNote.isEmpty {
                renderData["note"] = resolvedNote
            }

            let resolvedDate = tx.date ?? understanding.paidAt
            if let resolvedDate, !resolvedDate.isEmpty {
                renderData["date"] = resolvedDate
                renderData["transactionDate"] = resolvedDate
            }

            if let candidate = tx.categoryCandidate, !candidate.isEmpty {
                renderData["categoryCandidate"] = candidate
            }
            if let normalized = tx.normalizedCategoryCandidate, !normalized.isEmpty {
                renderData["normalizedCategoryCandidate"] = normalized
            }
            if let hint = tx.semanticCategoryHint, !hint.isEmpty {
                renderData["semanticCategoryHint"] = hint
            }
            if let transferKind = tx.transfer?.kind, !transferKind.isEmpty {
                renderData["transferKind"] = transferKind
            }
            if let originalText = tx.amountOriginalText, !originalText.isEmpty {
                renderData["amountOriginalText"] = originalText
            }
            if let trimmedCaption, !trimmedCaption.isEmpty {
                renderData["originalInput"] = trimmedCaption
            }

            // 账户逐笔解析（优先逐笔支付渠道，回落整单顶层渠道）
            let channel = tx.effectivePaymentChannel(fallback: understanding.paymentChannel)
            if let financeRepository {
                let accounts = financeRepository.getAccounts(includeArchived: false)
                if let hit = Self.matchAccount(channel: channel, in: accounts) {
                    renderData["accountName"] = hit.name
                    renderData["visionAccountId"] = hit.id.uuidString
                }
            } else if case .resolved(let accountID, let accountName, let usedDefault) = resolver.resolveAccount(
                channel: channel,
                choice: .automatic
            ), !usedDefault {
                renderData["accountName"] = accountName
                renderData["visionAccountId"] = accountID.uuidString
            }

            // 分类预览匹配（与确认落账共用同一解析器，卡片所示即所记）
            let pool = tx.isIncome ? incomeCategories : expenseCategories
            if let matchedCategory = await resolver.matchCategory(
                primaryCategory: nil,
                subCategory: nil,
                categoryCandidate: tx.categoryCandidate,
                normalizedCategoryCandidate: tx.normalizedCategoryCandidate,
                semanticCategoryHint: tx.semanticCategoryHint,
                note: resolvedNote ?? understanding.merchant ?? "",
                type: txType,
                categories: pool,
                transferKind: tx.transfer?.kind
            ) {
                let names = finRepo.resolveCategoryNames(from: matchedCategory)
                renderData["primaryCategory"] = names.primary
                if let sub = names.sub {
                    renderData["subCategory"] = sub
                }
            }

            // 独立退款到账候选（仅非转账收入且带有退款语义）
            if tx.isIncome && tx.transfer == nil && looksLikeRefund(understanding: understanding, tx: tx, caption: trimmedCaption) {
                let refundAmount = Decimal(tx.amount)
                if let candidate = try? await finRepo.findRefundCandidates(
                    amount: refundAmount,
                    keyword: tx.categoryCandidate ?? resolvedNote
                ).first {
                    renderData["refundCandidateTransactionId"] = candidate.id.uuidString
                    let candidateTitle = candidate.note?.isEmpty == false
                        ? candidate.note!
                        : (candidate.category?.name ?? "")
                    renderData["refundCandidateTitle"] = candidateTitle
                    renderData["refundCandidateAmount"] = candidate.formattedAmount
                    renderData["refundCandidateDate"] = formatShortDate(candidate.date)
                }
            }

            // 购物小账状态字段（二阶段异步加载态 / 内联就绪态）
            if !tx.isIncome && tx.transfer == nil,
               let canonical = tx.canonicalItem?.trimmingCharacters(in: .whitespacesAndNewlines),
               !canonical.isEmpty {
                renderData["canonicalItem"] = canonical
            }
            if isSingleTransaction && !tx.isIncome && tx.transfer == nil {
                if let inlineDetail = tx.receiptDetail, inlineDetail.items.count >= 2 {
                    applyReceiptDetailMetadata(inlineDetail, into: &renderData)
                } else if expectsAsyncLineItems {
                    renderData["receiptLineItemsStatus"] = "loading"
                }
            }

            let parseItemID = UUID().uuidString
            parseItems.append(
                AIParseItem(
                    id: parseItemID,
                    intent: intent,
                    confidence: tx.confidence?.amount ?? understanding.confidence,
                    extractedData: renderData,
                    responseText: nil,
                    routeSource: "vision_deterministic",
                    routeReasonCode: nil
                )
            )

            let summary: String
            if renderData["refundCandidateTransactionId"] != nil {
                summary = String(localized: "我识别到一笔退款，确认后关联原支出并自动冲减")
            } else {
                summary = tx.isIncome
                    ? String(localized: "我识别到一笔收入，请确认后记录")
                    : String(localized: "我识别到一笔支出，请确认后记录")
            }

            executionItems.append(
                AIExecutionItem(
                    id: UUID().uuidString,
                    parseItemId: parseItemID,
                    intent: intent,
                    status: .skipped,
                    summaryText: summary,
                    renderData: renderData,
                    linkedEntityType: nil,
                    linkedEntityId: nil,
                    errorText: nil
                )
            )
        }

        let finalText = summaryText(for: executionItems)
        let mode: AIInteractionMode = executionItems.count > 1 ? .multiAction : .singleAction
        return Result(
            parseBatch: AIParseBatch(mode: mode, items: parseItems, needsClarification: false, clarificationQuestion: nil),
            executionBatch: AIExecutionBatch(mode: mode, items: executionItems, finalText: finalText),
            finalText: finalText
        )
    }

    private static func matchAccount(channel: String?, in accounts: [Account]) -> Account? {
        guard let channel, !channel.isEmpty else { return nil }
        if let tailHit = FinanceTransactionDraftResolver.account(matchingCardTailIn: channel, among: accounts) {
            return tailHit
        }
        let lower = channel.lowercased()
        let keywords = [String(localized: "微信"), String(localized: "支付宝"), String(localized: "现金")]
        for keyword in keywords where channel.contains(keyword) {
            if let hit = accounts.first(where: { $0.name.contains(keyword) }) {
                return hit
            }
        }
        return accounts.first(where: {
            let name = $0.name.trimmingCharacters(in: .whitespaces).lowercased()
            return !name.isEmpty && (name.contains(lower) || lower.contains(name))
        })
    }

    /// 将小账明细摘要字段统一写入 renderData（供异步回填、内联回落、草稿编辑与确认后共用）。
    static func applyReceiptDetailMetadata(_ detail: HoloVisionReceiptDetail, into renderData: inout [String: String]) {
        renderData["receiptLineItemsStatus"] = "ready"
        renderData["receiptItemCount"] = String(detail.items.count)
        let summaryText = ReceiptLineItemAttachmentService.compactSummaryText(for: detail)
        if !summaryText.isEmpty {
            renderData["receiptCategorySummary"] = summaryText
        } else {
            renderData.removeValue(forKey: "receiptCategorySummary")
        }
        let reviewCount = detail.items.filter(\.needsReview).count
        if reviewCount > 0 {
            renderData["receiptNeedsReviewCount"] = String(reviewCount)
        } else {
            renderData.removeValue(forKey: "receiptNeedsReviewCount")
        }
        if detail.allocationMode == "partial_with_residual" {
            renderData["receiptWarningReason"] = "partial_receipt_residual"
        } else if let warning = detail.warningReason, !warning.isEmpty {
            renderData["receiptWarningReason"] = warning
        } else {
            renderData.removeValue(forKey: "receiptWarningReason")
        }
    }

    static func formatAmountString(_ amount: Double) -> String {
        let rounded = (amount * 100).rounded() / 100
        if abs(rounded - rounded.rounded()) < 0.0001 {
            return String(Int(rounded.rounded()))
        }
        return String(format: "%.2f", rounded)
    }

    private static func resolveNote(for tx: HoloVisionTransaction, understanding: HoloVisionUnderstanding) -> String? {
        if let transfer = tx.transfer {
            let counterparty = transfer.counterparty ?? understanding.merchant ?? String(localized: "对方")
            let actionPrefix: String
            switch (transfer.isRedPacket, tx.isIncome) {
            case (false, false): actionPrefix = String(localized: "转账给\(counterparty)")
            case (false, true): actionPrefix = String(localized: "收到\(counterparty)转账")
            case (true, false): actionPrefix = String(localized: "发给\(counterparty)的红包")
            case (true, true): actionPrefix = String(localized: "收到\(counterparty)红包")
            }
            if let note = tx.note, !note.isEmpty {
                return "\(actionPrefix) · \(note)"
            }
            return actionPrefix
        }
        return tx.note ?? understanding.merchant ?? understanding.summary
    }

    private static func looksLikeRefund(
        understanding: HoloVisionUnderstanding,
        tx: HoloVisionTransaction,
        caption: String?
    ) -> Bool {
        if understanding.paymentStatus == "refunded" { return true }
        let haystack = [tx.note, understanding.summary, caption].compactMap { $0 }.joined(separator: " ")
        return haystack.contains("退款") || haystack.contains("退货")
    }

    private static func formatShortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }

    private static func summaryText(for items: [AIExecutionItem]) -> String {
        if items.count == 1 {
            return items[0].summaryText
        }
        return String(localized: "识别到 \(items.count) 笔交易，请确认后记录")
    }
}
