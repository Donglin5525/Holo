//
//  HarnessEvidenceDrawerSheet.swift
//  Holo
//
//  HoloAI Harness 2.0（P2）按需证据抽屉与极轻入口（1:1 落实 V3 原型契约）。
//  遵循《设计规范》：暖纸底、0.5pt 细线分层、默认无卡、一页一橙、固定字号、无阴影/无装饰图标。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 气泡底部极轻核验入口

struct HarnessEvidenceTriggerRow: View {
    let payload: HarnessEvidencePayload
    var onViewAllFinance: (([String], String) -> Void)?
    var onOpenTransaction: ((UUID) -> Void)?
    var onRecheck: (() -> Void)?

    @State private var showSheet = false

    private var statusColor: Color {
        switch payload.statusTone {
        case .verified: return Color.holoToolSuccess
        case .sparse: return Color.holoToolWarning
        case .blocked: return Color.holoToolError
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)
                .padding(.bottom, 8)

            HStack(spacing: 8) {
                Button {
                    showSheet = true
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                        Text(payload.pillText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                Button {
                    showSheet = true
                } label: {
                    Text(String(localized: "查看依据 ›"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.holoToolAction)
                        .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
        .sheet(isPresented: $showSheet) {
            HarnessEvidenceDrawerSheet(
                payload: payload,
                onViewAllFinance: { ids, scope in
                    showSheet = false
                    onViewAllFinance?(ids, scope)
                },
                onOpenTransaction: { txId in
                    showSheet = false
                    onOpenTransaction?(txId)
                },
                onRecheck: {
                    showSheet = false
                    onRecheck?()
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}

// MARK: - V3 按需证据抽屉主体

struct HarnessEvidenceDrawerSheet: View {
    enum FilterMode {
        case all
        case refundOnly
    }

    enum SortMode {
        case dateDesc
        case amountDesc
        case amountAsc

        var label: String {
            switch self {
            case .dateDesc: return String(localized: "日期 ↓")
            case .amountDesc: return String(localized: "金额 ↓")
            case .amountAsc: return String(localized: "金额 ↑")
            }
        }

        mutating func cycle() {
            switch self {
            case .dateDesc: self = .amountDesc
            case .amountDesc: self = .amountAsc
            case .amountAsc: self = .dateDesc
            }
        }
    }

    let payload: HarnessEvidencePayload
    var onViewAllFinance: (([String], String) -> Void)?
    var onOpenTransaction: ((UUID) -> Void)?
    var onRecheck: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var filterMode: FilterMode = .all
    @State private var sortMode: SortMode = .dateDesc

    private var statusColor: Color {
        switch payload.statusTone {
        case .verified: return Color.holoToolSuccess
        case .sparse: return Color.holoToolWarning
        case .blocked: return Color.holoToolError
        }
    }

    private var refundCount: Int {
        payload.rows.filter(\.hasRefund).count
    }

    private var showInteractiveControls: Bool {
        payload.supportsSortAndFilter && payload.rows.count > 5
    }

    private var displayedRows: [HarnessEvidencePayload.EvidenceRow] {
        var list = payload.rows
        if showInteractiveControls && filterMode == .refundOnly {
            list = list.filter(\.hasRefund)
        }
        if showInteractiveControls {
            switch sortMode {
            case .dateDesc:
                list.sort { $0.dateSortKey > $1.dateSortKey }
            case .amountDesc:
                list.sort { $0.numericValue > $1.numericValue }
            case .amountAsc:
                list.sort { $0.numericValue < $1.numericValue }
            }
        }
        return list
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(Color.holoToolBorder).frame(height: 0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    scopeKicker
                        .padding(.bottom, 16)

                    ledgerSummaryBlock
                        .padding(.bottom, 20)

                    if payload.listTitle != nil {
                        listHeaderBar
                    }

                    if !displayedRows.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(displayedRows.enumerated()), id: \.element.id) { index, row in
                                evidenceRowView(row)
                                if index < displayedRows.count - 1 {
                                    Rectangle()
                                        .fill(Color.holoToolBorder)
                                        .frame(height: 0.5)
                                }
                            }
                        }
                    }

                    if let note = payload.editorialNote, !note.isEmpty {
                        Rectangle()
                            .fill(Color.holoToolBorder)
                            .frame(height: 0.5)
                            .padding(.top, 16)
                        Text(note)
                            .font(.custom("HoloNoteSerif-Regular", size: 13.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineSpacing(5)
                            .padding(.top, 14)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 24)
            }

            Rectangle().fill(Color.holoToolBorder).frame(height: 0.5)
            footerBar
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
    }

    private var headerBar: some View {
        HStack {
            Text(payload.sheetTitle)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
            Spacer()
            HStack(spacing: 16) {
                if let recheckLabel = payload.recheckLabel, !recheckLabel.isEmpty, onRecheck != nil {
                    Button {
                        onRecheck?()
                    } label: {
                        Text(recheckLabel)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    dismiss()
                } label: {
                    Text(String(localized: "关闭"))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 14)
    }

    private var scopeKicker: some View {
        HStack(spacing: 8) {
            Text(payload.scopeText)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text(payload.statusText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(statusColor)
            }
        }
    }

    private var ledgerSummaryBlock: some View {
        VStack(spacing: 0) {
            ForEach(payload.ledgerLines) { line in
                HStack(alignment: .firstTextBaseline) {
                    Text(line.label)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    Text(line.value)
                        .font(.system(size: 13.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(line.isRefund ? Color.holoToolSuccess : Color.holoToolText)
                }
                .padding(.vertical, 4.5)
            }

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)
                .padding(.top, 9)
                .padding(.bottom, 11)

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(payload.totalLabel)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                    Text(payload.totalSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                Spacer(minLength: 12)
                Text(payload.totalValue)
                    .font(.system(size: payload.isTotalBlocked ? 20 : 26, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(payload.isTotalBlocked ? Color.holoToolError : Color.holoToolText)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .background(Color.holoToolInset)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var listHeaderBar: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                if showInteractiveControls {
                    HStack(spacing: 16) {
                        filterTabButton(title: "全部 \(payload.rows.count)", mode: .all)
                        if refundCount > 0 {
                            filterTabButton(title: "含退款 \(refundCount)", mode: .refundOnly)
                        }
                    }
                    Spacer()
                    Button {
                        sortMode.cycle()
                    } label: {
                        Text(sortMode.label)
                            .font(.system(size: 12.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(sortMode == .dateDesc ? Color.holoToolTextSecondary : Color.holoToolAction)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(payload.listTitle ?? "")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    if let countText = payload.listCountText {
                        Text(countText)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }
            }
            .padding(.bottom, 10)

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)
        }
    }

    private func filterTabButton(title: String, mode: FilterMode) -> some View {
        let isActive = filterMode == mode
        return Button {
            filterMode = mode
        } label: {
            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isActive ? Color.holoToolText : Color.holoToolTextSecondary)
                Rectangle()
                    .fill(isActive ? Color.holoToolText : Color.clear)
                    .frame(height: 1.5)
            }
        }
        .buttonStyle(.plain)
    }

    private func evidenceRowView(_ row: HarnessEvidencePayload.EvidenceRow) -> some View {
        let content = HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                Text(row.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(row.formattedValue)
                    .font(.system(size: 14.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
                if let refund = row.refundNote, !refund.isEmpty {
                    Text(refund)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolSuccess)
                }
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())

        if let txIdStr = row.transactionId, let txUUID = UUID(uuidString: txIdStr), onOpenTransaction != nil {
            return AnyView(
                Button {
                    onOpenTransaction?(txUUID)
                } label: {
                    content
                }
                .buttonStyle(.plain)
            )
        }
        return AnyView(content)
    }

    private var footerBar: some View {
        Button {
            handlePrimaryAction()
        } label: {
            Text(payload.primaryButtonTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.holoToolOnAction)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Color.holoToolAction)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    private func handlePrimaryAction() {
        if payload.opensSystemSettings {
            #if canImport(UIKit)
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            #endif
            dismiss()
            return
        }
        if !payload.financeTransactionIDs.isEmpty, let onViewAllFinance {
            onViewAllFinance(payload.financeTransactionIDs, payload.financeScopeText ?? payload.scopeText)
            return
        }
        dismiss()
    }
}
