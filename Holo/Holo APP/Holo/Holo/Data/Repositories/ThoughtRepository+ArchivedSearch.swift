//
//  ThoughtRepository+ArchivedSearch.swift
//  Holo
//
//  已归档想法的关键词匹配计数（2026-12-22 功能完整性审计 THO-003）：
//  「全部想法」等浏览范围不含已归档，搜不到时由列表空态如实报出已归档里的匹配条数，
//  避免「明明记过却搜不到」被当成数据丢了。
//  匹配口径与列表关键词搜索一致：正文或任一标签名包含关键词。
//

import Foundation
import os

extension ThoughtRepository {

    private static let archivedSearchLogger = Logger(subsystem: "com.holo.app", category: "ThoughtRepositoryArchivedSearch")

    /// 已归档想法里，正文或标签名包含关键词的条数。
    /// 关键词不足两个字返回 0（与列表搜索的召回门槛一致，避免单字扫出大量噪声）。
    func archivedKeywordMatchCount(for query: String) -> Int {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard keyword.count >= 2 else { return 0 }
        do {
            return try fetchArchived().filter { thought in
                if thought.content.localizedCaseInsensitiveContains(keyword) { return true }
                let assignments = thought.tagAssignments as? Set<ThoughtTagAssignment> ?? []
                return assignments.contains { assignment in
                    assignment.rejectedAt == nil
                        && assignment.tag?.name.localizedCaseInsensitiveContains(keyword) == true
                }
            }.count
        } catch {
            Self.archivedSearchLogger.error("已归档搜索匹配计数失败：\(error)")
            return 0
        }
    }
}
