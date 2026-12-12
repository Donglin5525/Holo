//
//  ReceiptReviewCompactRow.swift
//  Holo
//
//  复核确认页 · 多笔紧凑摘要行（2026-11-12 两行制，原型画板②）：
//  账单式两行——L1 名称（行标题）+ 金额右对齐成列，L2 方向胶囊 + 「科目 · 账户」小灰字。
//  点行展开细改（手风琴，一次一笔），点勾选圆剔除这笔（独立 a11y 元素，不与行展开合并）。
//  2026-11-14 合并态（mergeMode）：清单收成单行勾选池——只留勾选圈+名称+金额，
//  L2 副注与行尾箭头收起、点行不展开（细改集中到下方「这一笔」卡）。
//

import SwiftUI

struct ReceiptReviewCompactRow: View {
    @Binding var state: ReceiptReviewItemEditState
    var accounts: [Account]
    var projects: [FinanceProject]
    var expenseCategories: [HoloFinanceCategory]
    var incomeCategories: [HoloFinanceCategory]
    var isExpanded: Bool
    /// 合并态：单行勾选池（无副注/无箭头/点行不展开）
    var mergeMode: Bool
    var onToggleIncluded: () -> Void
    var onToggleExpanded: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            // 勾选圆视觉 24×24、保留 44×44 热区，左移 10pt 使视觉左边缘与上方卡头「N 笔待确认」齐平
            checkCircle
                .padding(.leading, -10)
            Button(action: onToggleExpanded) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        // L1：名称（弹性宽，空时回退占位防行头空白）… 金额（固定宽右对齐，多笔自然成列）
                        HStack(alignment: .firstTextBaseline) {
                            Text(displayTitle)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(hasTitle ? Color.holoToolText : Color.holoTextPlaceholder)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            Text(verbatim: (state.typeIsIncome ? "+¥" : "¥") + state.amountText)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(state.typeIsIncome ? Color.holoSuccess : Color.holoToolText)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize()
                                .layoutPriority(1)
                        }
                        // L2：方向胶囊 + 「科目 · 账户」副注（合并态收起：细改由「这一笔」卡承载）
                        if !mergeMode {
                            HStack(spacing: 6) {
                                directionPill
                                subNote
                            }
                        }
                    }
                    if !mergeMode {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .opacity(state.included ? 1 : 0.45)
    }

    private var hasTitle: Bool {
        !state.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayTitle: String {
        let trimmed = state.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let category = ReceiptReviewItemEditorBlock.categoryTitle(
            for: state, expense: expenseCategories, income: incomeCategories
        )
        return category.isEmpty ? String(localized: "未命名") : category
    }

    // MARK: 勾选圆（视觉 24×24、命中区 44×44，独立 Button）

    private var checkCircle: some View {
        Button(action: onToggleIncluded) {
            ZStack {
                Circle()
                    .fill(state.included ? Color.holoToolText : Color.clear)
                if !state.included {
                    Circle()
                        .strokeBorder(Color.holoToolTextSecondary.opacity(0.5), lineWidth: 1)
                } else {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.holoToolBackground)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 24, height: 24)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("记这笔"))
    }

    // MARK: 方向胶囊（口径同 ReceiptReviewTransferLine：收入绿/支出橙）

    private var directionPill: some View {
        ReceiptReviewDirectionTag(text: directionText, isIncome: state.typeIsIncome)
    }

    private var directionText: String {
        if let kind = state.item.transferKind {
            if state.typeIsIncome { return String(localized: "收到") }
            return kind == HoloVisionTransferInfo.redPacketKind
                ? String(localized: "发出")
                : String(localized: "转出")
        }
        return state.typeIsIncome ? String(localized: "收") : String(localized: "支")
    }

    // MARK: L2 副注「科目 · 账户」（警示有则挂前，尾部截断；两行制后与名称无挤压竞争）

    private var subNote: some View {
        HStack(spacing: 4) {
            if hasWarning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolAction)
            }
            Text(summaryText)
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var hasWarning: Bool {
        state.item.reviewNotes?.isEmpty == false
    }

    private var summaryText: String {
        let category = ReceiptReviewItemEditorBlock.categoryTitle(
            for: state, expense: expenseCategories, income: incomeCategories
        )
        let account = ReceiptReviewItemEditorBlock.accountTitle(for: state, accounts: accounts)
        return "\(category) · \(account)"
    }
}
