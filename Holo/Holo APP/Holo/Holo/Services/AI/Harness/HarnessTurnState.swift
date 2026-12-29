//
//  HarnessTurnState.swift
//  Holo
//
//  HoloAI Harness 2.0（P1）通用多轮任务状态机 + 写入幂等守门（iOS / macOS 共享，纯函数）。
//  核心职责：
//  1. 跨领域持久化查询条件（非数字！），支持短追问条件继承、显式切换覆盖（如换账户/换时间）、
//     以及跨领域话题切换时的自动清除，防止条件串味；
//  2. 为所有写操作提供确定性幂等键（turnId + toolName + normalizedArgs），防止网络中断重试重复落库。
//

import Foundation

/// 持久化到 ChatMessage.extractedDataJSON 的通用多轮查询状态（零 CoreData Schema 改动）
nonisolated struct HarnessTurnState: Codable, Equatable, Sendable {
    var activeDomain: String
    var timeScope: String?
    var account: String?
    var category: String?
    var keyword: String?
    var excludeKeyword: String?
    var comparisonSubjects: [String]
    var lastDataRevision: UInt64

    static let extractedDataKey = "harnessTurnState"

    func toJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from raw: String?) -> HarnessTurnState? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HarnessTurnState.self, from: data)
    }

    /// 供非财务多轮追问继承查询条件（绝不含任何数字）
    var memoLines: [String] {
        var parts: [String] = ["domain=\(activeDomain)"]
        if let timeScope, !timeScope.isEmpty { parts.append("time_scope=\(timeScope)") }
        if let account, !account.isEmpty { parts.append("account=\(account)") }
        if let category, !category.isEmpty { parts.append("category=\(category)") }
        if let keyword, !keyword.isEmpty { parts.append("keyword=\(keyword)") }
        if let excludeKeyword, !excludeKeyword.isEmpty { parts.append("exclude_keyword=\(excludeKeyword)") }
        return parts
    }

    init(
        activeDomain: String,
        timeScope: String? = nil,
        account: String? = nil,
        category: String? = nil,
        keyword: String? = nil,
        excludeKeyword: String? = nil,
        comparisonSubjects: [String] = [],
        lastDataRevision: UInt64 = 0
    ) {
        self.activeDomain = activeDomain
        self.timeScope = timeScope
        self.account = account
        self.category = category
        self.keyword = keyword
        self.excludeKeyword = excludeKeyword
        self.comparisonSubjects = comparisonSubjects
        self.lastDataRevision = lastDataRevision
    }

    /// 根据本轮新输入与显式提取的条件，计算下一轮干净的查询状态：
    /// - 切换领域：清空旧领域的账户/分类/关键词/对比对象，防跨领域串味；
    /// - 同领域显式切换账户（如「从现金花了多少」）：保留时间，清除旧关键词与旧分类，避免拿「宠物」去筛现金账户；
    /// - 同领域显式换时间（如「上个月呢」）：继承原对象/账户/分类，更新 timeScope；
    /// - 同领域加排除词（如「去掉房租」）：叠加 excludeKeyword。
    static func transition(
        from previous: HarnessTurnState?,
        detectedDomain: String?,
        explicitTimeScope: String? = nil,
        explicitAccount: String? = nil,
        explicitCategory: String? = nil,
        explicitKeyword: String? = nil,
        explicitExclude: String? = nil,
        explicitComparisonSubjects: [String]? = nil,
        currentRevision: UInt64 = 0
    ) -> HarnessTurnState {
        let targetDomain = detectedDomain ?? previous?.activeDomain ?? "all"

        // 1. 跨领域切换：清除上一领域的业务筛选，只继承显式指定的新条件（时间若未显式指定也清空，避免拿财务「上月」去查今日待办）
        if let prev = previous, prev.activeDomain != targetDomain {
            return HarnessTurnState(
                activeDomain: targetDomain,
                timeScope: explicitTimeScope,
                account: explicitAccount,
                category: explicitCategory,
                keyword: explicitKeyword,
                excludeKeyword: explicitExclude,
                comparisonSubjects: explicitComparisonSubjects ?? [],
                lastDataRevision: currentRevision
            )
        }

        // 2. 同领域：从上轮继承，但若显式切换了账户/分类/关键词，则清除互斥旧维度
        var next = previous ?? HarnessTurnState(activeDomain: targetDomain)
        next.activeDomain = targetDomain
        next.lastDataRevision = currentRevision

        if let ts = explicitTimeScope, !ts.isEmpty {
            next.timeScope = ts
        }

        if let acc = explicitAccount, !acc.isEmpty {
            next.account = acc
            // 显式切到新账户且未同时点名旧分类/关键词 → 清除旧对象筛选，防「从现金」沿用「宠物」
            if explicitCategory == nil { next.category = nil }
            if explicitKeyword == nil { next.keyword = nil }
            if explicitComparisonSubjects == nil { next.comparisonSubjects = [] }
        }

        if let cat = explicitCategory, !cat.isEmpty {
            next.category = cat
            if explicitKeyword == nil { next.keyword = nil }
        }

        if let kw = explicitKeyword, !kw.isEmpty {
            next.keyword = kw
        }

        if let ex = explicitExclude, !ex.isEmpty {
            if let existing = next.excludeKeyword, !existing.isEmpty, !existing.contains(ex) {
                next.excludeKeyword = "\(existing),\(ex)"
            } else {
                next.excludeKeyword = ex
            }
        }

        if let subjects = explicitComparisonSubjects, !subjects.isEmpty {
            next.comparisonSubjects = subjects
        }

        return next
    }
}

/// 写入操作确定性幂等守门：同一轮对话中相同写工具与参数组合只允许成功落库一次，防弱网重试重复写入。
nonisolated final class HarnessWriteIdempotencyGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var completedKeys: [String: String] = [:]

    /// 生成确定性幂等键（对 JSON 键排序归一化，确保字段顺序不同但语义相同的调用产出同一键）
    static func makeKey(turnId: String, toolName: String, argumentsJSON: String) -> String {
        let normalizedArgs: String
        if let data = argumentsJSON.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data),
           let canonical = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
           let str = String(data: canonical, encoding: .utf8) {
            normalizedArgs = str
        } else {
            normalizedArgs = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "\(turnId)|\(toolName)|\(normalizedArgs)"
    }

    /// 检查该写操作是否已在当前轮完成；若已完成返回已有回执摘要
    func existingReceipt(for key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return completedKeys[key]
    }

    /// 标记写操作已完成落库并记录回执摘要
    func markCompleted(key: String, receiptSummary: String) {
        lock.lock(); defer { lock.unlock() }
        completedKeys[key] = receiptSummary
    }
}
