//
//  BudgetChatCard.swift
//  Holo
//
//  预算设置卡片视图 —— 2026-12-20 A+C 融合三态自动伸缩
//

import SwiftUI

struct BudgetChatCard: View {

    let data: BudgetChatCardData
    var showsTopDivider: Bool = true
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?
    var onReopen: (() -> Void)? = nil

    var body: some View {
        Group {
            if data.isCancelled {
                ChatFoldedStatusRow(
                    text: String(localized: "已取消 · \(data.scopeTitle) ¥\(data.amount)"),
                    onReopen: onReopen
                )
            } else if data.requiresConfirmation || data.isFailed {
                ChatFocusCardShell(
                    headerTitle: data.isFailed
                        ? String(localized: "预算设置失败")
                        : (data.isCategoryBudget ? String(localized: "分类预算待确认") : String(localized: "总预算待确认")),
                    headerTint: data.isFailed ? .holoToolError : .holoToolAction,
                    borderColor: data.isFailed ? .holoToolError.opacity(0.65) : .holoToolBorder,
                    headerBackground: data.isFailed ? .holoErrorLight : .holoToolInset,
                    headerTrailing: {
                        ChatFocusMetaLabel(text: "\(data.periodLabel)上限")
                    }
                ) {
                    HStack(alignment: .center, spacing: 10) {
                        Text(data.scopeTitle)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text("¥\(data.amount)")
                            .font(.holoHeroNumber(size: 24))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    if data.isFailed, let error = data.confirmationError, !error.isEmpty {
                        Text(error)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolError)
                    }

                    ChatFocusActionBar(
                        cancelTitle: data.isFailed ? nil : String(localized: "取消"),
                        confirmTitle: data.isConfirming ? String(localized: "正在设置…") : (data.isFailed ? String(localized: "重试") : String(localized: "确认")),
                        isDisabled: data.isConfirming,
                        onCancel: onCancel,
                        onConfirm: { onConfirm?() }
                    )
                }
            } else {
                ChatSlimReceiptRow(
                    dotColor: .holoToolAction,
                    iconName: "chart.pie",
                    iconTint: .holoToolAction,
                    title: data.scopeTitle,
                    footerLeadingText: String(localized: "\(data.periodLabel)预算"),
                    footerTrailingText: String(localized: "已生效"),
                    trailingText: "¥\(data.amount)",
                    amountDisplay: (amount: data.amount, isIncome: false),
                    showsCheckmark: false,
                    showsTopDivider: showsTopDivider,
                    showsBottomDivider: true
                )
            }
        }
        .accessibilityLabel(String(localized: "预算卡片：\(data.scopeTitle)，\(data.periodLabel)\(data.amount)元"))
    }
}
