//
//  BackupImportService.swift
//  Holo
//
//  Holo 备份（JSON）的读取与预览摘要：把 HoloBackup 翻译成导入预览页用的 ImportScanSummary。
//  预览只拿统计与样本（与 CSV 扫描同口径）；导入时由 FinanceRepository.importBackup 重新读文件落库。
//

import Foundation
import os

private let backupImportReadLogger = Logger(subsystem: "com.holo.app", category: "BackupImportService")

enum BackupImportService {

    enum BackupError: LocalizedError {
        /// 不是 Holo 导出的 JSON，或文件损坏
        case unreadable

        var errorDescription: String? {
            String(localized: "无法识别这个备份文件：不是 Holo 导出的 JSON，或文件已损坏。")
        }
    }

    /// 预览表的列（备份不是表格，按 CSV 预览的样式挑关键列展示）
    private static let previewHeaders = ["日期", "类型", "金额", "一级分类", "二级分类", "账户", "备注", "补充备注"]

    /// 读取备份文件。日期按 ISO8601（与导出侧 DataExportService 同口径）
    static func load(from url: URL) throws -> HoloBackup {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(HoloBackup.self, from: data)
        } catch {
            backupImportReadLogger.error("读取备份失败 \(url.lastPathComponent): \(error.localizedDescription)")
            throw BackupError.unreadable
        }
    }

    /// 备份 → 预览摘要。账户 / 分类在本机「新建 or 复用」的数量要查库，由 ViewModel 随后填进 summary.backup
    static func makeSummary(
        for backup: HoloBackup, fileName: String, receiptImagesDirectory: URL?
    ) -> ImportScanSummary {
        let isLegacy = backup.isLegacy
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")

        // 二级分类在备份里只记自己的名字，上级名从分类清单回查
        var parentNames: [String: String] = [:]
        for category in backup.categories {
            if let parentId = category.parentId { parentNames[category.id] = parentId }
        }
        var categoryNames: [String: String] = [:]
        for category in backup.categories { categoryNames[category.id] = category.name }

        let sampleRows = backup.transactions.prefix(5).map { dto -> [String] in
            let isRefund = dto.refundOfTransactionId != nil
            let isTransfer = dto.transferGroupId != nil || dto.transferFeeOfGroupId != nil
            let typeLabel: String
            if isRefund {
                typeLabel = String(localized: "退款")
            } else if isTransfer {
                typeLabel = String(localized: "转账")
            } else if dto.type == TransactionType.income.rawValue {
                typeLabel = String(localized: "收入")
            } else {
                typeLabel = String(localized: "支出")
            }
            let parentName = dto.categoryId.flatMap { parentNames[$0] }.flatMap { categoryNames[$0] }
            let ownName = dto.categoryId.flatMap { categoryNames[$0] } ?? dto.categoryName
            let primary = parentName ?? ownName
            let sub = parentName == nil ? "" : ownName
            return [
                formatter.string(from: dto.date),
                typeLabel,
                DataExportService.amountString(dto.amount),
                primary,
                sub,
                dto.accountName,
                dto.note ?? "",
                dto.remark ?? ""
            ]
        }

        let receiptCount = backup.transactions.reduce(0) { $0 + ($1.receipts?.count ?? 0) }
        let available = receiptImagesDirectory
            .flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }?
            .count ?? 0

        return ImportScanSummary(
            fileName: fileName,
            headers: previewHeaders,
            detectedTemplate: .holoBackup,
            fieldMapping: FieldMapping(),
            totalRows: backup.transactions.count,
            parseableCount: backup.transactions.count,
            failedCount: 0,
            warnings: isLegacy ? [ParseWarning(
                rowIndex: 0,
                field: "",
                message: String(localized: "这是旧版本导出的备份：退款会按普通收入导入、转账不会恢复。建议在原设备升级 Holo 后重新导出。"),
                severity: .advisory
            )] : [],
            sampleRows: Array(sampleRows),
            incomingDescriptors: [],
            categoryPlan: .empty,
            topFailures: [],
            transactionIds: backup.transactions.compactMap { UUID(uuidString: $0.id) },
            backup: BackupScanInfo(
                isLegacy: isLegacy,
                receiptCount: receiptCount,
                receiptImagesAvailable: min(available, receiptCount)
            )
        )
    }
}
