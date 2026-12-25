//
//  FinanceLedgerSupportViews.swift
//  Holo
//
//  账本首页的小部件（自 FinanceLedgerView.swift 拆出，2026-11-30）：
//  行长按菜单、复制到日期弹层、操作结果提示。行为与原实现一致。
//

import SwiftUI

// MARK: - 行长按菜单

/// 退款笔长按菜单顶部的「关联原消费」摘要（2026-12-02 用户反馈：从退款反查原消费）。
/// 纯值快照：原消费对象不进菜单闭包，菜单弹出时原记录可能已被其他设备删除。
struct FinanceRefundOriginSummary: Equatable {
    let transactionID: UUID
    let date: Date
    /// 名称（备注 > 分类名），空则显示「未命名」
    let name: String
    let amount: Decimal
}

/// 退款笔关联原消费的解析态：区分「原消费存活（可跳）」与「原消费已删除（置灰明示）」
enum FinanceRefundOriginState: Equatable {
    case linked(FinanceRefundOriginSummary)
    case deleted

    @MainActor
    static func resolve(for refund: Transaction, repository: FinanceRepository? = nil) -> FinanceRefundOriginState? {
        let repository = repository ?? .shared
        guard refund.isRefund, let originalID = refund.refundOfTransactionId else { return nil }
        guard let original = repository.findTransaction(by: originalID) else { return .deleted }
        let rawName = original.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (rawName?.isEmpty == false ? rawName : nil)
            ?? original.category?.name
            ?? String(localized: "原消费")
        return .linked(FinanceRefundOriginSummary(
            transactionID: original.id,
            date: original.date,
            name: name,
            amount: original.amountAsDecimal
        ))
    }
}

private struct FinanceLedgerRowMenu: ViewModifier {
    let canRecordRefund: Bool
    let refundOrigin: FinanceRefundOriginState?
    let onEdit: () -> Void
    let onCopy: () -> Void
    let onRecordRefund: () -> Void
    let onShowRefundOrigin: (FinanceRefundOriginSummary) -> Void
    let onDelete: () -> Void
    var onVoiceAction: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content.contextMenu {
            if let onVoiceAction {
                Button(action: onVoiceAction) {
                    Label(String(localized: "对 Holo 说"), systemImage: "mic")
                }
                Divider()
            }
            if let refundOrigin {
                // 关联原消费置顶：不点任何按钮就能先看清「这笔退款退的是哪笔」
                switch refundOrigin {
                case .linked(let summary):
                    Section(header: Text("关联原消费 · \(FinanceRefundOriginSummary.dateText(summary.date))")) {
                        Button {
                            onShowRefundOrigin(summary)
                        } label: {
                            Label("查看原消费（\(summary.name) · ¥\(summary.amount.formattedAsCurrency())）", systemImage: "arrow.right.circle")
                        }
                    }
                case .deleted:
                    Section {
                        Button {} label: {
                            Label("原消费已删除", systemImage: "exclamationmark.circle")
                        }
                        .disabled(true)
                    }
                }
            }
            Button(action: onEdit) {
                Label("编辑", systemImage: "pencil")
            }

            Button(action: onCopy) {
                Label("复制", systemImage: "doc.on.doc")
            }

            if canRecordRefund {
                Button(action: onRecordRefund) {
                    Label("记退款", systemImage: "arrow.uturn.backward")
                }
            }

            Button(role: .destructive, action: onDelete) {
                Label("删除", systemImage: "trash")
            }
        }
    }
}

extension View {
    /// 账本交易行的长按菜单：关联原消费（退款笔）/ 编辑 / 复制 / 记退款（可选）/ 删除
    func financeLedgerRowMenu(
        canRecordRefund: Bool,
        refundOrigin: FinanceRefundOriginState? = nil,
        onEdit: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onRecordRefund: @escaping () -> Void,
        onShowRefundOrigin: @escaping (FinanceRefundOriginSummary) -> Void = { _ in },
        onDelete: @escaping () -> Void,
        onVoiceAction: (() -> Void)? = nil
    ) -> some View {
        modifier(FinanceLedgerRowMenu(
            canRecordRefund: canRecordRefund,
            refundOrigin: refundOrigin,
            onEdit: onEdit,
            onCopy: onCopy,
            onRecordRefund: onRecordRefund,
            onShowRefundOrigin: onShowRefundOrigin,
            onDelete: onDelete,
            onVoiceAction: onVoiceAction
        ))
    }
}

extension FinanceRefundOriginSummary {
    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("MMMdEEE")
        return formatter
    }()

    /// 菜单里的日期短格式（「8月3日 周一」）
    static func dateText(_ date: Date) -> String {
        shortDateFormatter.string(from: date)
    }
}

// MARK: - 复制到日期

struct FinanceCopyDateSheet: View {
    @Binding var targetDate: Date
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        NavigationStack {
            DatePicker(
                "",
                selection: $targetDate,
                displayedComponents: [.date]
            )
            .datePickerStyle(.graphical)
            .environment(\.locale, SeedLanguage.current.displayLocale)
            .padding(.horizontal, HoloSpacing.lg)
            .navigationTitle("复制到")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（✕ = 原「取消」，右侧「确认」）
            .holoMacSheetHeader(String(localized: "复制到"), onClose: onCancel) {
                HoloMacSheetPrimaryButton(title: String(localized: "确认"), action: onConfirm)
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认", action: onConfirm)
                }
            }
            #endif
            .background(Color.holoToolBackground.ignoresSafeArea())
        }
        .holoSheetShell()
        // 内容会超出现在的高度：补全屏档，底部不再被切掉
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 操作结果提示

struct FinanceOperationToast: View {
    let text: String
    let isError: Bool

    var body: some View {
        Label(text, systemImage: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(isError ? .holoToolError : .holoToolSuccess)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    // 深色下固定浅红/浅绿底糊成脏色：改自染低透明底（两模式自然）；
                    // 2026-11-30 风格统一去阴影，改 0.5pt 同色细描边托住边缘
                    .fill(isError ? Color.holoError.opacity(0.12) : Color.holoSuccess.opacity(0.12))
                    .overlay(
                        Capsule().strokeBorder(
                            (isError ? Color.holoError : Color.holoSuccess).opacity(0.25),
                            lineWidth: 0.5
                        )
                    )
            )
    }
}
