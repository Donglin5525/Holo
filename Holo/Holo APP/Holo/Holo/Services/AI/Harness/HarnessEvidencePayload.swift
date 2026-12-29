//
//  HarnessEvidencePayload.swift
//  Holo
//
//  HoloAI Harness 2.0（P2）按需证据抽屉数据契约与确定性构造器（iOS / macOS 共享，零 Schema 改动）。
//  随 ChatMessage.extractedDataJSON 持久化，供气泡底部极轻「查看依据」入口与 V3 证据抽屉 1:1 渲染。
//

import Foundation

nonisolated struct HarnessEvidencePayload: Codable, Equatable, Sendable {
    enum StatusTone: String, Codable, Equatable, Sendable {
        case verified
        case sparse
        case blocked
    }

    struct LedgerLine: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let label: String
        let value: String
        let isRefund: Bool

        init(id: String = UUID().uuidString, label: String, value: String, isRefund: Bool = false) {
            self.id = id
            self.label = label
            self.value = value
            self.isRefund = isRefund
        }
    }

    struct EvidenceRow: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let dateSortKey: Int
        let numericValue: Double
        let formattedValue: String
        let refundNote: String?
        let hasRefund: Bool
        let transactionId: String?

        init(
            id: String = UUID().uuidString,
            title: String,
            subtitle: String,
            dateSortKey: Int,
            numericValue: Double,
            formattedValue: String,
            refundNote: String? = nil,
            hasRefund: Bool = false,
            transactionId: String? = nil
        ) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.dateSortKey = dateSortKey
            self.numericValue = numericValue
            self.formattedValue = formattedValue
            self.refundNote = refundNote
            self.hasRefund = hasRefund
            self.transactionId = transactionId
        }
    }

    static let extractedDataKey = "harnessEvidencePayload"

    let sheetTitle: String
    let pillText: String
    let scopeText: String
    let statusText: String
    let statusTone: StatusTone
    let recheckLabel: String?
    let ledgerLines: [LedgerLine]
    let totalLabel: String
    let totalSubtitle: String
    let totalValue: String
    let isTotalBlocked: Bool
    let listTitle: String?
    let listCountText: String?
    let supportsSortAndFilter: Bool
    let rows: [EvidenceRow]
    let editorialNote: String?
    let primaryButtonTitle: String
    let financeTransactionIDs: [String]
    let financeScopeText: String?
    let opensSystemSettings: Bool

    func toJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from raw: String?) -> HarnessEvidencePayload? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HarnessEvidencePayload.self, from: data)
    }

    // MARK: - 确定性构造器：财务事实包

    static func fromFinance(
        record: ChatAgentFinanceFactRecord,
        paperCard: TaskQueryCardPayload?,
        isAuditRecheck: Bool
    ) -> HarnessEvidencePayload? {
        guard record.recordCount > 0 || !record.tokens.isEmpty else { return nil }

        let primaryDecimal = record.tokens.first(where: { $0.kind == .amount && $0.subject == nil && $0.scope == .current })?.value
            ?? record.tokens.first(where: { $0.kind == .amount && $0.scope == .current })?.value
            ?? 0
        let netAmount = NSDecimalNumber(decimal: primaryDecimal).doubleValue

        // 逐行组装：从事实包的 RowBinding + 同行 amount tokens 还原净额/退款
        var builtRows: [EvidenceRow] = []
        var refundRowCount = 0
        var grossSum: Double = 0
        var refundSum: Double = 0

        for binding in record.rows where binding.scope == .current {
            let rowAmounts = record.tokens
                .filter { $0.rowID == binding.id && $0.kind == .amount && $0.scope == .current }
                .map { NSDecimalNumber(decimal: $0.value).doubleValue }
            let rowNet = rowAmounts.first ?? 0
            let rowGross = rowAmounts.count >= 2 ? rowAmounts[1] : rowNet
            let rowRefund = rowAmounts.count >= 3 ? rowAmounts[2] : max(0, rowGross - rowNet)
            let hasRefund = rowRefund > 0.005
            if hasRefund {
                refundRowCount += 1
                refundSum += rowRefund
            }
            grossSum += rowGross

            let dateText = "\(binding.month)月\(binding.day)日"
            let subParts = [dateText, binding.category].filter { !$0.isEmpty }
            let dateKey = binding.year * 10000 + binding.month * 100 + binding.day
            builtRows.append(EvidenceRow(
                id: binding.id.uuidString,
                title: binding.title.isEmpty ? binding.category : binding.title,
                subtitle: subParts.joined(separator: " · "),
                dateSortKey: dateKey,
                numericValue: rowNet,
                formattedValue: formatCurrency(rowNet),
                refundNote: hasRefund ? "已退 \(formatCurrency(rowRefund))" : nil,
                hasRefund: hasRefund,
                transactionId: binding.id.uuidString
            ))
        }

        // 限制抽屉内展示上限 50 笔，全量 500 笔由底部「查看全部」跳转账本承接
        let cappedRows = Array(builtRows.sorted { $0.dateSortKey > $1.dateSortKey }.prefix(50))

        var ledgerLines: [LedgerLine] = []
        if refundRowCount > 0 && grossSum > netAmount + 0.005 {
            ledgerLines.append(LedgerLine(
                id: "gross",
                label: "原始支出（\(record.recordCount) 笔）",
                value: formatCurrency(grossSum)
            ))
            ledgerLines.append(LedgerLine(
                id: "refund",
                label: "扣减退款（\(refundRowCount) 笔）",
                value: "− \(formatCurrency(refundSum))",
                isRefund: true
            ))
        } else {
            ledgerLines.append(LedgerLine(
                id: "count",
                label: "统计笔数",
                value: "\(record.recordCount) 笔"
            ))
        }

        let periodText = record.periods.first(where: { $0.scope == .current })?.label ?? record.scope.timeScope
        let filterLabel = [record.scope.keyword, record.scope.category, record.scope.account]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty }) ?? "全部账单"
        let scopeText = [periodText, filterLabel, isAuditRecheck ? "绕缓存重算" : nil]
            .compactMap { $0 }
            .joined(separator: " · ")

        let pillText: String
        if isAuditRecheck {
            pillText = "已独立复查 · \(record.recordCount) 笔账单"
        } else if refundRowCount > 0 {
            pillText = "核验依据 · \(record.recordCount) 笔账单（含 \(refundRowCount) 笔退款）"
        } else {
            pillText = "核验依据 · \(record.recordCount) 笔账单"
        }

        let allIDs = paperCard?.financeDetail?.transactionIDs.map(\.uuidString) ?? record.orderedTransactionIDs
        let primaryTitle = allIDs.isEmpty
            ? "完成查看"
            : "在账本中查看全部 \(record.recordCount) 笔明细"

        return HarnessEvidencePayload(
            sheetTitle: isAuditRecheck ? "独立复查依据" : "账单核验依据",
            pillText: pillText,
            scopeText: scopeText,
            statusText: isAuditRecheck ? "已复查" : "已核验",
            statusTone: .verified,
            recheckLabel: isAuditRecheck ? "再次核对" : "重新核对",
            ledgerLines: ledgerLines,
            totalLabel: isAuditRecheck ? "复查后净额" : "实际净额",
            totalSubtitle: refundRowCount > 0 ? "按原单所属周期扣减退款" : "已由本地账本引擎精确核算",
            totalValue: formatCurrency(netAmount),
            isTotalBlocked: false,
            listTitle: cappedRows.isEmpty ? nil : "原始明细",
            listCountText: cappedRows.isEmpty ? nil : "共 \(record.recordCount) 笔",
            supportsSortAndFilter: cappedRows.count > 5,
            rows: cappedRows,
            editorialNote: record.caveats.isEmpty ? nil : record.caveats.joined(separator: "；"),
            primaryButtonTitle: primaryTitle,
            financeTransactionIDs: allIDs,
            financeScopeText: scopeText,
            opensSystemSettings: false
        )
    }

    // MARK: - 确定性构造器：非财务域（健康稀疏态 / 权限受限态等）

    static func fromDomain(record: ChatAgentDomainFactRecord) -> HarnessEvidencePayload? {
        if record.availability == .unauthorized || record.availability == .waitingForUnlock || record.availability == .unavailableOnPlatform {
            let reason = record.availabilityMessage ?? "当前未开启数据读取权限，无法完成核验。"
            return HarnessEvidencePayload(
                sheetTitle: "数据权限状态",
                pillText: "无法核验 · 权限未开启",
                scopeText: "\(record.domain) · \(record.scopeLabel)",
                statusText: "未授权",
                statusTone: .blocked,
                recheckLabel: nil,
                ledgerLines: [
                    LedgerLine(id: "perm", label: "读取权限状态", value: "未开启")
                ],
                totalLabel: "核验状态",
                totalSubtitle: "已拦截一切估算，不把无权限说成 0",
                totalValue: "无法核验",
                isTotalBlocked: true,
                listTitle: nil,
                listCountText: nil,
                supportsSortAndFilter: false,
                rows: [],
                editorialNote: reason,
                primaryButtonTitle: record.availability == .unauthorized ? "前往系统设置开启" : "知道了",
                financeTransactionIDs: [],
                financeScopeText: nil,
                opensSystemSettings: record.availability == .unauthorized
            )
        }

        guard !record.dayBindings.isEmpty else { return nil }

        let rows = record.dayBindings.enumerated().map { idx, b in
            let unit: String
            switch b.kind {
            case .sleepHours: unit = "小时"
            case .weightKg: unit = "kg"
            case .steps: unit = "步"
            case .durationMinutes: unit = "分钟"
            case .habitValue, .taskCount: unit = "次"
            }
            let formatted = String(format: "%.2f %@", b.value, unit)
            return EvidenceRow(
                id: "day_\(idx)_\(b.month)_\(b.day)",
                title: "\(b.month)月\(b.day)日记录",
                subtitle: record.scopeLabel,
                dateSortKey: b.month * 100 + b.day,
                numericValue: b.value,
                formattedValue: formatted
            )
        }.sorted { $0.dateSortKey > $1.dateSortKey }

        let avg = rows.map(\.numericValue).reduce(0, +) / Double(max(1, rows.count))
        let isSparse = rows.count <= 3
        let firstKind = record.dayBindings.first?.kind
        let unitLabel = firstKind == .sleepHours ? "小时" : (firstKind == .weightKg ? "kg" : "")
        let avgText = unitLabel.isEmpty ? String(format: "%.2f", avg) : String(format: "%.2f %@", avg, unitLabel)

        return HarnessEvidencePayload(
            sheetTitle: "数据核验依据",
            pillText: isSparse ? "核验依据 · 仅覆盖 \(rows.count) 条（样本稀疏）" : "核验依据 · \(rows.count) 条原始记录",
            scopeText: "\(record.scopeLabel) · 本地原始数据",
            statusText: isSparse ? "样本稀疏" : "已核验",
            statusTone: isSparse ? .sparse : .verified,
            recheckLabel: "重新读取",
            ledgerLines: [
                LedgerLine(id: "valid", label: "有效记录条数", value: "\(rows.count) 条")
            ],
            totalLabel: "有效均值",
            totalSubtitle: isSparse ? "样本偏少，未对缺失天数补零" : "仅基于有效原始记录计算",
            totalValue: avgText,
            isTotalBlocked: false,
            listTitle: "逐日原始记录",
            listCountText: "共 \(rows.count) 条",
            supportsSortAndFilter: rows.count > 5,
            rows: rows,
            editorialNote: isSparse ? "其余未采集到数据的日期已保持留白，未按 0 补齐或插值推测。" : nil,
            primaryButtonTitle: "完成查看",
            financeTransactionIDs: [],
            financeScopeText: nil,
            opensSystemSettings: false
        )
    }

    private static func formatCurrency(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        let num = formatter.string(from: NSNumber(value: abs(value))) ?? String(format: "%.2f", abs(value))
        return value < 0 ? "-¥\(num)" : "¥\(num)"
    }
}
