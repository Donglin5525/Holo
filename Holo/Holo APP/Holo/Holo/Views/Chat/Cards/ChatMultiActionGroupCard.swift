//
//  ChatMultiActionGroupCard.swift
//  Holo
//
//  同轮多动作合并容器（严格对齐 A+C 融合 V2 真机写实版原型）：
//  - 已自动完成 / 已确认 / 已取消 / 已删除的卡片直接在上方无卡落纸（不混入待确认框）
//  - 所有待确认 / 失败动作合并进同一个 ChatFocusCardShell：
//    · 顶眉条汇总「待确认 N 项」（部分失败时标红提示「M 项待处理（其余已落纸）」）
//    · 逐行点击进对应调整，右侧 × 可单独取消
//    · 底部统一「取消」与「全部确认 (N)」/「重试剩余 N 项」
//

import SwiftUI

struct ChatMultiActionGroupCard<SettledRow: View>: View {
    let cards: [ChatCardData]
    let message: ChatMessageViewData
    let onTapCard: (ChatCardData) -> Void
    let onCancelCard: (ChatCardData) -> Void
    let onConfirmAll: () -> Void
    let onCancelAll: () -> Void
    @ViewBuilder let settledRowBuilder: (ChatCardData, Bool) -> SettledRow

    private var settledCards: [ChatCardData] {
        cards.filter { !Self.isGroupedPendingOrFailed($0) }
    }

    private var pendingCards: [ChatCardData] {
        cards.filter { Self.isGroupedPendingOrFailed($0) }
    }

    private var hasFailure: Bool {
        pendingCards.contains { Self.isFailed($0) }
    }

    private var isConfirmingAny: Bool {
        pendingCards.contains { Self.isConfirming($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !settledCards.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(settledCards.enumerated()), id: \.offset) { index, card in
                        settledRowBuilder(card, index == 0)
                    }
                }
            }

            if !pendingCards.isEmpty {
                ChatFocusCardShell(
                    headerTitle: headerTitleText,
                    headerTint: hasFailure ? .holoToolError : .holoToolText,
                    borderColor: hasFailure ? .holoToolError.opacity(0.65) : .holoToolBorder,
                    headerBackground: hasFailure ? .holoErrorLight : .holoToolInset,
                    headerTrailing: {
                        if let trailing = headerSummaryText {
                            ChatFocusMetaLabel(text: trailing)
                        }
                    }
                ) {
                    VStack(spacing: 0) {
                        ForEach(Array(pendingCards.enumerated()), id: \.offset) { index, card in
                            if index > 0 {
                                HoloHairlineDivider()
                            }
                            groupedPendingRow(card)
                        }
                    }

                    ChatFocusActionBar(
                        cancelTitle: String(localized: "取消"),
                        confirmTitle: confirmAllTitle,
                        isDisabled: isConfirmingAny,
                        onCancel: onCancelAll,
                        onConfirm: onConfirmAll
                    )
                    .padding(.top, 2)
                }
            }
        }
    }

    private func groupedPendingRow(_ card: ChatCardData) -> some View {
        let info = Self.rowDescriptor(for: card)
        return HStack(spacing: 8) {
            Circle()
                .fill(info.dotColor)
                .frame(width: 5, height: 5)

            Button {
                HapticManager.selection()
                onTapCard(card)
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)

                        Text(info.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(info.isError ? Color.holoToolError : Color.holoToolTextSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(info.trailingText)
                        .font(.system(size: info.isAmount ? 13.5 : 11.5, weight: info.isAmount ? .semibold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(info.isAmount ? Color.holoToolText : Color.holoToolInfo)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                HapticManager.selection()
                onCancelCard(card)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isConfirmingAny)
            .accessibilityLabel(String(localized: "取消此项"))
        }
    }

    private var headerTitleText: String {
        if hasFailure {
            return String(localized: "\(pendingCards.count) 项待处理（其余已落纸）")
        }
        return String(localized: "待确认 \(pendingCards.count) 项")
    }

    private var headerSummaryText: String? {
        let expenseTotal = pendingCards.reduce(Decimal(0)) { partial, card in
            if case .transaction(let tx) = card, tx.isExpense, let val = Decimal(string: tx.amount) {
                return partial + val
            }
            return partial
        }
        let taskCount = pendingCards.filter {
            if case .task = $0 { return true }
            return false
        }.count
        var parts: [String] = []
        if expenseTotal > 0 {
            parts.append("支出 ¥\(NSDecimalNumber(decimal: expenseTotal).stringValue)")
        }
        if taskCount > 0 {
            parts.append("待办 \(taskCount)")
        }
        if parts.isEmpty && !settledCards.isEmpty {
            return String(localized: "已落纸 \(settledCards.count)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var confirmAllTitle: String {
        if isConfirmingAny {
            return String(localized: "正在处理…")
        }
        if hasFailure {
            return String(localized: "重试剩余 \(pendingCards.count) 项")
        }
        return String(localized: "全部确认 (\(pendingCards.count))")
    }

    // MARK: - 卡片分类与行文案辅助

    static func isGroupedPendingOrFailed(_ card: ChatCardData) -> Bool {
        switch card {
        case .transaction(let tx):
            return tx.requiresConfirmation || tx.isFailed
        case .task(let task):
            return task.requiresConfirmation || task.isFailed
        case .budget(let budget):
            return budget.requiresConfirmation || budget.isFailed
        case .anniversary(let ann):
            return ann.requiresConfirmation || ann.isFailed
        default:
            return false
        }
    }

    private static func isFailed(_ card: ChatCardData) -> Bool {
        switch card {
        case .transaction(let d): return d.isFailed
        case .task(let d): return d.isFailed
        case .budget(let d): return d.isFailed
        case .anniversary(let d): return d.isFailed
        default: return false
        }
    }

    private static func isConfirming(_ card: ChatCardData) -> Bool {
        switch card {
        case .transaction(let d): return d.isConfirming
        case .task(let d): return d.isConfirming
        case .budget(let d): return d.isConfirming
        case .anniversary(let d): return d.isConfirming
        default: return false
        }
    }

    private struct RowInfo {
        let dotColor: Color
        let title: String
        let subtitle: String
        let trailingText: String
        let isAmount: Bool
        let isError: Bool
    }

    private static func rowDescriptor(for card: ChatCardData) -> RowInfo {
        switch card {
        case .transaction(let tx):
            let subParts = [tx.categoryPath, tx.accountName].compactMap { $0 }.filter { !$0.isEmpty }
            let sub = tx.isFailed ? (tx.confirmationError ?? String(localized: "入账失败，点此调整")) : (subParts.isEmpty ? String(localized: "待确认记账") : subParts.joined(separator: " · "))
            return RowInfo(
                dotColor: tx.isFailed ? .holoToolError : .holoToolAction,
                title: tx.displayTitle,
                subtitle: sub,
                trailingText: (tx.isExpense ? "-¥" : "+¥") + tx.amount,
                isAmount: true,
                isError: tx.isFailed
            )
        case .task(let task):
            var parts: [String] = []
            if let due = task.dueDate, let display = TaskPendingDefaults.displayDueDate(due) {
                parts.append(display)
            }
            if let list = task.listName, !list.isEmpty {
                parts.append(list)
            }
            let sub = task.isFailed ? (task.confirmationError ?? String(localized: "创建失败，点此重试")) : (parts.isEmpty ? String(localized: "待确认任务") : parts.joined(separator: " · "))
            return RowInfo(
                dotColor: task.isFailed ? .holoToolError : .holoToolInfo,
                title: task.title,
                subtitle: sub,
                trailingText: String(localized: "详情 ›"),
                isAmount: false,
                isError: task.isFailed
            )
        case .budget(let budget):
            return RowInfo(
                dotColor: budget.isFailed ? .holoToolError : .holoToolAction,
                title: budget.scopeTitle,
                subtitle: budget.isFailed ? (budget.confirmationError ?? String(localized: "设置失败")) : "\(budget.periodLabel)预算上限",
                trailingText: "¥\(budget.amount)",
                isAmount: true,
                isError: budget.isFailed
            )
        case .anniversary(let ann):
            return RowInfo(
                dotColor: ann.isFailed ? .holoToolError : .holoToolInfo,
                title: ann.title,
                subtitle: ann.isFailed ? (ann.confirmationError ?? String(localized: "创建失败")) : (ann.displayDate ?? ann.typeDisplayName),
                trailingText: String(localized: "详情 ›"),
                isAmount: false,
                isError: ann.isFailed
            )
        default:
            return RowInfo(dotColor: .holoToolTextSecondary, title: "", subtitle: "", trailingText: "", isAmount: false, isError: false)
        }
    }
}
