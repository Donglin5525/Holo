//
//  TransactionLineItemsEntrySection.swift
//  Holo
//
//  编辑账单页 / 宽屏详情栏共用的「购物明细」无侵入附加挂点（一期 M3，2026-12-20）
//  - 有明细：展示「购物明细 · N 件（拆为 K 类） ›」，点击拉起明细页；
//  - 无明细：展示克制入口「从订单/小票截图补充购物明细」（支持 1~4 张多图合单 / 长图切片）；
//  - 非普通支出（转账/退款/收入/对账调整）零渲染。
//

import SwiftUI
import PhotosUI

struct TransactionLineItemsEntrySection: View {
    let transactionID: UUID
    let isEligibleExpense: Bool

    @State private var summary: TransactionLineItemSummary? = nil
    @State private var singleItemName: String? = nil
    @State private var showDetailSheet: Bool = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var isAttaching: Bool = false
    @State private var attachError: String? = nil

    var body: some View {
        if isEligibleExpense {
            VStack(alignment: .leading, spacing: 6) {
                if let summary, summary.itemCount > 0 {
                    Button {
                        showDetailSheet = true
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                if summary.itemCount == 1, let itemName = singleItemName, !itemName.isEmpty {
                                    Text(String(localized: "物品归类 · \(itemName)"))
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Color.holoToolText)
                                } else {
                                    Text(String(localized: "购物明细 · \(summary.itemCount) 件（拆为 \(summary.categoryCount) 类）"))
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Color.holoToolText)
                                }
                                if summary.needsReviewCount > 0 {
                                    Text(String(localized: "有 \(summary.needsReviewCount) 件规格待核对"))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.holoToolWarning)
                                } else if !summary.topCategoryNames.isEmpty {
                                    Text(summary.topCategoryNames.joined(separator: " / "))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.holoToolTextSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(String(localized: "查看 ›"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color.holoToolAction)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.holoToolInset)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    PhotosPicker(
                        selection: $selectedPhotoItems,
                        maxSelectionCount: 4,
                        matching: .images
                    ) {
                        HStack(spacing: 8) {
                            if isAttaching {
                                ProgressView()
                                    .controlSize(.small)
                                Text(String(localized: "正在识别商品明细…"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color.holoToolTextSecondary)
                            } else {
                                Text(String(localized: "补充购物明细"))
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(Color.holoToolText)
                                Text(String(localized: "上传小票或订单截图"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.holoToolTextSecondary)
                            }
                            Spacer()
                            if !isAttaching {
                                Text(String(localized: "选图 ›"))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Color.holoToolInfo)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.holoToolInset.opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                        )
                    }
                    .disabled(isAttaching)
                }

                if let attachError {
                    Text(attachError)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolWarning)
                        .padding(.horizontal, 4)
                }
            }
            .task(id: transactionID) {
                refreshSummary()
            }
            .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
                refreshSummary()
            }
            .onChange(of: selectedPhotoItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                let captured = newItems
                selectedPhotoItems = []
                Task { await handlePickedPhotos(captured) }
            }
            .sheet(isPresented: $showDetailSheet, onDismiss: refreshSummary) {
                TransactionLineItemsDetailSheet(transactionID: transactionID, onChanged: refreshSummary)
            }
        }
    }

    private func refreshSummary() {
        let fetched = TransactionLineItemRepository.shared.fetchSummaries(for: [transactionID])[transactionID]
        summary = fetched
        if fetched?.itemCount == 1 {
            singleItemName = TransactionLineItemRepository.shared.fetchItems(for: transactionID).first?.normalizedName
        } else {
            singleItemName = nil
        }
    }

    private func handlePickedPhotos(_ pickerItems: [PhotosPickerItem]) async {
        isAttaching = true
        attachError = nil
        defer { isAttaching = false }

        var rawDatas: [Data] = []
        for item in pickerItems {
            if let data = try? await item.loadTransferable(type: Data.self) {
                rawDatas.append(data)
            }
        }
        guard !rawDatas.isEmpty else {
            attachError = String(localized: "没能读取所选图片，请重试。")
            return
        }
        do {
            let newSummary = try await ReceiptLineItemAttachmentService.attachDetailFromImages(
                rawDatas,
                toTransactionID: transactionID
            )
            summary = newSummary
            showDetailSheet = true
        } catch {
            attachError = error.localizedDescription
        }
    }
}
