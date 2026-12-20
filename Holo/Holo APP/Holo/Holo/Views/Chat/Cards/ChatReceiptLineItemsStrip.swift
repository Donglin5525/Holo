//
//  ChatReceiptLineItemsStrip.swift
//  Holo
//
//  聊天记账回执卡底部附加的「购物明细」轻条（2026-12-20 升级）：
//  - 异步拆解中（status == "loading"）：展示柔和加载条，不阻塞主账单确认；
//  - 确认前（transactionID == nil）同样可直接点击核对/修改明细（草稿落盘不丢）；
//  - 确认后（transactionID != nil）打开持久化明细页；
//  - 透出部分识别/待核对预警，避免用户误以为识别完全准确。
//

import SwiftUI

struct ChatReceiptLineItemsStrip: View {
    let messageID: UUID
    let transactionID: UUID?
    let status: String?
    let itemCount: Int
    let categorySummary: String?
    var needsReviewCount: Int = 0
    var warningReason: String? = nil
    var merchantTitle: String = ""
    var amountText: String = "0"
    var parentCategoryName: String? = nil
    var dateText: String? = nil

    @State private var showDetailSheet = false
    @State private var localItemCount: Int? = nil
    @State private var localNeedsReviewCount: Int? = nil
    @State private var localCategorySummary: String? = nil

    private var effectiveItemCount: Int { localItemCount ?? itemCount }
    private var effectiveNeedsReviewCount: Int { localNeedsReviewCount ?? needsReviewCount }
    private var effectiveCategorySummary: String? { localCategorySummary ?? categorySummary }

    private var isLoading: Bool {
        status == "loading" && effectiveItemCount < 2
    }

    private var isPartialWarning: Bool {
        warningReason == "partial_receipt_residual"
    }

    private var subtitleText: String? {
        if isPartialWarning {
            return String(localized: "部分商品未完整识别 · 建议核对")
        }
        if effectiveNeedsReviewCount > 0 {
            let warnPart = String(localized: "有 \(effectiveNeedsReviewCount) 件规格待核对")
            if let summary = effectiveCategorySummary, !summary.isEmpty {
                return "\(warnPart) · \(summary)"
            }
            return warnPart
        }
        if let summary = effectiveCategorySummary, !summary.isEmpty {
            return summary
        }
        return nil
    }

    private var subtitleIsWarning: Bool {
        isPartialWarning || effectiveNeedsReviewCount > 0
    }

    var body: some View {
        if isLoading {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                Text(String(localized: "正在拆解商品明细…"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.holoToolInset)
            )
        } else if effectiveItemCount >= 2 {
            Button {
                showDetailSheet = true
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "含 \(effectiveItemCount) 件商品明细"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                        if let subtitleText {
                            Text(subtitleText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(subtitleIsWarning ? Color.holoToolWarning : Color.holoToolTextSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(transactionID == nil ? String(localized: "核对明细 ›") : String(localized: "查看明细 ›"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.holoToolAction)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.holoToolInset)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showDetailSheet, onDismiss: refreshDraftSnapshot) {
                if let transactionID {
                    TransactionLineItemsDetailSheet(transactionID: transactionID)
                } else {
                    TransactionLineItemsDetailSheet(
                        draftMessageID: messageID,
                        merchantTitle: merchantTitle,
                        grossAmount: Decimal(string: amountText) ?? 0,
                        parentCategoryName: parentCategoryName,
                        dateText: dateText,
                        onChanged: refreshDraftSnapshot
                    )
                }
            }
        }
    }

    private func refreshDraftSnapshot() {
        guard transactionID == nil,
              let draft = ReceiptLineItemDraftStore.shared.load(forMessageID: messageID) else {
            return
        }
        localItemCount = draft.items.count
        localNeedsReviewCount = draft.items.filter(\.needsReview).count
        localCategorySummary = ReceiptLineItemAttachmentService.compactSummaryText(for: draft)
    }
}

/// 统一挂载商品明细弹层（收敛跨模块引用至本文件单点，避免耦合扩散）
extension View {
    func chatReceiptLineItemsSheet(
        isPresented: Binding<Bool>,
        messageID: UUID?,
        transactionID: UUID?,
        merchantTitle: String,
        amountText: String,
        parentCategoryName: String?,
        dateText: String?,
        onChanged: (() -> Void)? = nil
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onChanged) {
            if let transactionID {
                TransactionLineItemsDetailSheet(transactionID: transactionID)
            } else if let messageID {
                TransactionLineItemsDetailSheet(
                    draftMessageID: messageID,
                    merchantTitle: merchantTitle,
                    grossAmount: Decimal(string: amountText) ?? 0,
                    parentCategoryName: parentCategoryName,
                    dateText: dateText,
                    onChanged: onChanged
                )
            }
        }
    }
}
