//
//  FinanceLedgerSupportViews.swift
//  Holo
//
//  账本首页的小部件（自 FinanceLedgerView.swift 拆出，2026-11-30）：
//  行长按菜单、复制到日期弹层、操作结果提示。行为与原实现一致。
//

import SwiftUI

// MARK: - 行长按菜单

private struct FinanceLedgerRowMenu: ViewModifier {
    let canRecordRefund: Bool
    let onEdit: () -> Void
    let onCopy: () -> Void
    let onRecordRefund: () -> Void
    let onDelete: () -> Void

    func body(content: Content) -> some View {
        content.contextMenu {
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
    /// 账本交易行的长按菜单：编辑 / 复制 / 记退款（可选）/ 删除
    func financeLedgerRowMenu(
        canRecordRefund: Bool,
        onEdit: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onRecordRefund: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        modifier(FinanceLedgerRowMenu(
            canRecordRefund: canRecordRefund,
            onEdit: onEdit,
            onCopy: onCopy,
            onRecordRefund: onRecordRefund,
            onDelete: onDelete
        ))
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
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .padding(.horizontal, HoloSpacing.lg)
            .navigationTitle("复制到")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认", action: onConfirm)
                }
            }
        }
        .presentationDetents([.medium])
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
