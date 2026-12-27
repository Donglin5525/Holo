//
//  BillArchiveExtractor.swift
//  Holo
//
//  账单压缩包解压（微信/支付宝邮箱导出的 zip）
//  方案：docs/plans/2026-08-17-finance-bill-import-ai-plan.md §4 步骤ⓢ / §12 二期
//
//  现实约束（2026-08-17 实测）：ZIPFoundation 0.9.20 已移除密码解压支持
//  （官方因 ZipCrypto 安全性移除，且从未支持 AES）。因此一期策略：
//  - 无加密 zip：应用内直接解压 ✅
//  - 加密 zip（微信/支付宝邮箱导出的默认形态）：检测到加密标志后走教程引导
//    （降级路径，方案 A1 预设）；拿到真实样本评估后再决定是否引入专用解密库（二期）
//

import Foundation
import os
import ZIPFoundation

enum BillArchiveExtractor {

    /// 小票图片所在目录名（与导出侧 DataExportService 的打包路径 receipts/ 对应）
    static let receiptsDirectoryName = "receipts"

    private static let receiptImageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif"]
    private static let logger = Logger(subsystem: "com.holo.app", category: "BillArchiveExtractor")

    enum ExtractError: LocalizedError {
        case notArchive
        case noBillFileInside
        case passwordProtected

        var errorDescription: String? {
            switch self {
            case .notArchive:
                return String(localized: "这不是有效的压缩包文件")
            case .noBillFileInside:
                return String(localized: "压缩包内没有找到账单文件（csv/txt/xlsx）")
            case .passwordProtected:
                return String(localized: "无法在 App 内解压该压缩包。\n微信/支付宝导出的账单是加密压缩包（解压密码在对应 App 里显示），请先在电脑上解压，再把解压出来的 CSV/XLSX 文件导入。")
            }
        }
    }

    /// 解压账单 zip，返回其中的数据文件（csv/txt/tsv/xlsx）落盘后的 URL
    static func extract(archiveURL: URL) throws -> URL {
        let archive: Archive
        do {
            archive = try Archive(url: archiveURL, accessMode: .read)
        } catch {
            throw ExtractError.notArchive
        }

        // 找到第一个数据文件（跳过 macOS 目录垃圾与隐藏文件）。json = Holo 完整备份
        let supportedExtensions: Set<String> = ["csv", "txt", "tsv", "xlsx", "json"]
        var targetEntry: Entry?
        for entry in archive {
            let path = entry.path.lowercased()
            guard !path.hasPrefix("__macosx"), !path.contains("/._") else { continue }
            let ext = (path as NSString).pathExtension
            if supportedExtensions.contains(ext) {
                targetEntry = entry
                break
            }
        }
        guard let entry = targetEntry else {
            throw ExtractError.noBillFileInside
        }

        let destinationDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bill_extract_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        // 沿用压缩包里的原文件名：预览页「文件名」一行要给用户看（HOLO_日期.json / 微信支付账单….csv）
        let destinationURL = destinationDir.appendingPathComponent((entry.path as NSString).lastPathComponent)

        do {
            _ = try archive.extract(entry, to: destinationURL)
        } catch {
            // 加密 zip（微信/支付宝邮箱导出）提取必失败：ZIPFoundation 已移除密码 API。
            // 一期按方案 A1 降级路径处理——教程引导用户先在电脑上解压。
            throw ExtractError.passwordProtected
        }
        extractReceiptImages(from: archive, to: destinationDir.appendingPathComponent(receiptsDirectoryName, isDirectory: true))
        return destinationURL
    }

    /// 数据文件旁的小票目录（解压「包含小票图片」的 Holo 导出包时一并落盘）。
    /// 微信 / 支付宝账单包、裸 CSV/JSON 没有这一层，返回 nil
    static func receiptImagesDirectory(for dataFileURL: URL) -> URL? {
        let directory = dataFileURL.deletingLastPathComponent()
            .appendingPathComponent(receiptsDirectoryName, isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path), !names.isEmpty else {
            return nil
        }
        return directory
    }

    /// Holo「包含小票图片」导出包里的 receipts/ 目录：逐张落到数据文件旁的同名目录，导入时按文件名取用。
    /// 小票是附加内容——解不出来不影响账目本身（数据文件已经拿到），记日志后继续
    private static func extractReceiptImages(from archive: Archive, to directory: URL) {
        var entries: [Entry] = []
        for entry in archive {
            let path = entry.path.lowercased()
            guard path.hasPrefix("\(receiptsDirectoryName)/"),
                  !path.contains("__macosx"), !path.contains("/._"),
                  receiptImageExtensions.contains((path as NSString).pathExtension) else { continue }
            entries.append(entry)
        }
        guard !entries.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for entry in entries {
                try archive.extract(entry, to: directory.appendingPathComponent((entry.path as NSString).lastPathComponent))
            }
        } catch {
            logger.error("解压小票图片失败（账单数据文件不受影响）: \(error.localizedDescription)")
        }
    }
}
