//
//  ReceiptLineItemDraftStore.swift
//  Holo
//
//  待确认购物小账明细的本地持久化草稿库（2026-12-20）
//  解决原内存字典在「确认前切后台/被系统回收」时小账明细静默丢失的高危问题，
//  同时支撑确认前预览、编辑规格/分类/金额、移除误识别商品。
//

import Foundation
import os.log

@MainActor
final class ReceiptLineItemDraftStore {

    static let shared = ReceiptLineItemDraftStore()

    private let logger = Logger(subsystem: "com.holo.app", category: "ReceiptLineItemDraftStore")
    private let fileManager = FileManager.default
    private let baseDirectory: URL
    private var cache: [UUID: HoloVisionReceiptDetail] = [:]

    /// 供正式环境使用的单例初始化；单测可注入临时目录验证落盘与冷启动读取。
    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = support
                .appendingPathComponent("Holo", isDirectory: true)
                .appendingPathComponent("ReceiptLineItemDrafts", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
    }

    func save(_ detail: HoloVisionReceiptDetail, forMessageID messageID: UUID) {
        cache[messageID] = detail
        let targetURL = fileURL(for: messageID)
        do {
            try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(detail)
            try data.write(to: targetURL, options: [.atomic])
        } catch {
            logger.error("保存小账草稿失败（msg \(messageID, privacy: .public)）：\(error.localizedDescription)")
        }
    }

    func load(forMessageID messageID: UUID) -> HoloVisionReceiptDetail? {
        if let cached = cache[messageID] {
            return cached
        }
        let targetURL = fileURL(for: messageID)
        guard fileManager.fileExists(atPath: targetURL.path),
              let data = try? Data(contentsOf: targetURL),
              let decoded = try? JSONDecoder().decode(HoloVisionReceiptDetail.self, from: data) else {
            return nil
        }
        cache[messageID] = decoded
        return decoded
    }

    func remove(forMessageID messageID: UUID) {
        cache.removeValue(forKey: messageID)
        let targetURL = fileURL(for: messageID)
        if fileManager.fileExists(atPath: targetURL.path) {
            try? fileManager.removeItem(at: targetURL)
        }
    }

    /// 仅清内存缓存（用于单测验证磁盘冷恢复）。
    func clearMemoryCache() {
        cache.removeAll()
    }

    /// 清理超过指定天数的过期草稿（默认 14 天）。
    func pruneExpired(olderThanDays days: Int = 14) {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()),
              let urls = try? fileManager.contentsOfDirectory(
                at: baseDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return
        }
        for url in urls where url.pathExtension == "json" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture
            if modified < cutoff {
                if let stem = UUID(uuidString: url.deletingPathExtension().lastPathComponent) {
                    cache.removeValue(forKey: stem)
                }
                try? fileManager.removeItem(at: url)
            }
        }
    }

    private func fileURL(for messageID: UUID) -> URL {
        baseDirectory.appendingPathComponent("\(messageID.uuidString).json")
    }
}
