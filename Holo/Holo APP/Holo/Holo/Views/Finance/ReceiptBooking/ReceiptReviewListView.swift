//
//  ReceiptReviewListView.swift
//  Holo
//
//  图片快捷指令自动记账 · 待复核列表（2026-09-14 完整方案 §25.2/§11）
//  只在存在待复核草案时有内容；详情页确认记账走公共 CommandService。
//

import SwiftUI

struct ReceiptReviewListView: View {
    /// 深链直达：呈现后自动推入指定草案详情（§25.3）
    var initialDraftID: UUID? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.holoTopSheetClose) private var closeTopSheet
    @State private var drafts: [ReceiptBookingResultStore.StoredDraft] = []
    @State private var path = NavigationPath()
    @State private var didRouteInitialDraft = false

    var body: some View {
        NavigationStack(path: $path) {
            listContent
        }
        .holoSheetShell()
        .onAppear(perform: refresh)
    }

    private var listContent: some View {
        Group {
            if drafts.isEmpty {
                ContentUnavailableView(
                    "没有待复核的账",
                    systemImage: "checkmark.circle",
                    description: Text("识别可靠的账会自动入账，有疑问的账才会出现在这里。")
                )
            } else {
                List {
                Section {
                    ForEach(drafts) { draft in
                        // 以草案本体作为导航值：推入页自带数据，不回头查 drafts——
                        // 确认/删除后 refresh() 会把该草案移出列表，若目的地仍依赖
                        // drafts 解析，值还在路径上而内容消失，iOS 26 导航栈会断言闪退
                        NavigationLink(value: draft) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    // 2026-09-19 一图多笔：行摘要展示首笔金额 + 笔数徽标
                                    Text(draft.amountText.isEmpty ? "—" : (draft.typeIsIncome ? "+¥" : "¥") + draft.amountText)
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(draft.typeIsIncome ? Color.holoSuccess : Color.holoToolText)
                                        .monospacedDigit()
                                    ReceiptReviewDirectionTag(text: draft.typeIsIncome ? "收入" : "支出", isIncome: draft.typeIsIncome)
                                    if draft.itemCount > 1 {
                                        ReceiptReviewDirectionTag(text: "\(draft.itemCount) 笔", isIncome: false)
                                    }
                                }
                                if let merchant = draft.merchant, !merchant.isEmpty {
                                    Text(merchant)
                                        .font(.system(size: 14))
                                        .foregroundStyle(Color.holoToolTextSecondary)
                                }
                                HStack {
                                    HStack(spacing: 4) {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.holoToolAction)
                                        Text(reviewReasonText(draft.reasons))
                                            .font(.system(size: 13))
                                            .foregroundStyle(Color.holoToolText)
                                    }
                                    Spacer()
                                    // 识别时间必显（2026-09-23）：历史草案一眼可辨，不冒充本次结果
                                    Text("识别于 \(ReceiptRecognizedTimeText.text(for: draft.createdAt))")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.holoToolTextSecondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Color.holoToolBorder)
                        // 左滑直接删（2026-10-02 东林拍板：免确认——草稿未入账无资金损失，7 天本就自动清理）
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                deleteDraft(draft)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                Section {
                    Text("超过 7 天未处理的复核项会自动清理，不会入账。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle(Text("待复核"))
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: HoloToolbarPlacement.topBarLeading) {
                Button {
                    // 本页由置顶弹层呈现（不是 SwiftUI 的 sheet，dismiss() 管不到），
                    // 用注入的关闭动作；预览等其它宿主退回 dismiss()
                    if let closeTopSheet {
                        closeTopSheet()
                    } else {
                        dismiss()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                }
                .accessibilityLabel(Text("关闭"))
            }
        }
        .navigationDestination(for: ReceiptBookingResultStore.StoredDraft.self) { draft in
            ReceiptReviewDetailView(draft: draft) {
                refresh()
            }
        }
        .onAppear {
            if !didRouteInitialDraft,
               let initialDraftID,
               let draft = drafts.first(where: { $0.id == initialDraftID }) {
                didRouteInitialDraft = true
                path.append(draft)
            }
        }
    }

    private func refresh() {
        drafts = ReceiptBookingResultStore.shared.loadDrafts()
    }

    /// 左滑删除：与详情页删除同一链路（清草稿文件+证据图+提醒通知，结果流留痕）
    private func deleteDraft(_ draft: ReceiptBookingResultStore.StoredDraft) {
        ReceiptBookingCoordinator.discardDraftFiles(draftID: draft.id)
        Task {
            await ReceiptBookingResultStore.shared.append(result: .init(
                id: UUID(), createdAt: Date(), kind: .rejected, reasonCode: nil,
                summaryText: String(localized: "已删除一条待复核记录"), transactionID: nil,
                additionalTransactionIDs: nil, draftID: nil, undoToken: nil,
                usedDefaultAccount: false, undoneAt: nil
            ))
        }
        refresh()
    }

    private func reviewReasonText(_ reasons: [String]) -> String {
        guard let first = reasons.first, let reason = ReceiptBookingReason(rawValue: first) else {
            return "需要确认"
        }
        switch reason {
        case .reviewMultipleTransactions: return "图里有多笔交易"
        case .reviewAmountLowConfidence, .reviewAmountConflict: return "金额不确定"
        case .reviewDirectionLowConfidence: return "收支方向不确定"
        case .reviewPaymentStatusLowConfidence: return "支付状态不确定"
        case .reviewDateMissingForHistoricalImage: return "图片里没有日期"
        case .reviewPossibleDuplicate: return "可能已经记过一笔"
        case .reviewAccountChoiceUnavailable: return "快捷指令里的账户已失效"
        case .reviewProjectChoiceUnavailable: return "快捷指令里的项目已结束"
        case .reviewProjectAmbiguous: return "匹配到多个项目"
        case .reviewDateOutsideProjectRange: return "日期不在项目周期内"
        case .reviewContractGuarded: return "识别结果有异常"
        case .reviewLegacyContract: return "识别信息不完整"
        case .reviewTransferConfirm: return "转账待核对"
        default: return "需要确认"
        }
    }
}
