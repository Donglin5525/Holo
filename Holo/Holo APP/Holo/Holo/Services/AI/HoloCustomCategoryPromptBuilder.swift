//
//  HoloCustomCategoryPromptBuilder.swift
//  Holo
//
//  用户自定义记账分类的 AI 提示词构建器：
//  - 仅收集当前启用中（未软删除）、非系统兜底的用户自定义分类；
//  - 200 个自定义分类以内：按「一级（二级1、二级2）」树状紧凑格式全量输出，零截断；
//  - 超过 200 个极端重度用户：全部自定义一级分类完整保留 + 本地按输入文本关键词智能召回相关二级分类，
//    再按常用/用户顺序补齐，避免硬截断漏掉冷门分类。
//

import Foundation

enum HoloCustomCategoryPromptBuilder {

    struct Item: Equatable, Sendable {
        let id: UUID
        let name: String
        let type: TransactionType
        let parentId: UUID?
        let isDefault: Bool
        let isSystem: Bool
        /// 排序权重（越小越靠前，通常对应用户的自定义顺序或高频优先）
        let sortIndex: Int
    }

    /// 99% 重度用户在此阈值内，全部自定义分类完整送出、零截断。
    static let fullInclusionThreshold = 200
    /// 超过 200 个极端重度用户时，二级分类智能召回 + 常用补齐的总上限（一级分类始终全量保留）。
    static let extremeSubCategoryBudget = 180

    /// 纯函数：从全量启用分类中提炼紧凑树状文本。
    /// - includeDefaults: false 仅提炼用户自定义分类（老轨道默认）；true 提炼全部活跃支出/收入科目（含内置与自定义，供自由对话精准匹配「烟酒」「人情」等真实科目）。
    static func buildCompactTree(from allItems: [Item], queryText: String? = nil, includeDefaults: Bool = false) -> String? {
        let activeItems = allItems.filter { !$0.isSystem && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let targetItems = includeDefaults ? activeItems : activeItems.filter { !$0.isDefault }
        guard !targetItems.isEmpty else { return nil }

        let byID = Dictionary(activeItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let targetSubItems = targetItems.filter { $0.parentId != nil }
        let allowedSubIDs: Set<UUID>?

        if targetItems.count > fullInclusionThreshold {
            allowedSubIDs = selectSubCategoryIDsForExtremeCatalog(
                customSubItems: targetSubItems,
                byID: byID,
                queryText: queryText,
                budget: extremeSubCategoryBudget
            )
        } else {
            allowedSubIDs = nil
        }

        let expenseLine = formatTypeLine(
            label: "支出",
            type: .expense,
            customItems: targetItems,
            byID: byID,
            allowedSubIDs: allowedSubIDs
        )
        let incomeLine = formatTypeLine(
            label: "收入",
            type: .income,
            customItems: targetItems,
            byID: byID,
            allowedSubIDs: allowedSubIDs
        )

        let lines = [expenseLine, incomeLine].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// 同步读取当前用户自定义分类并构建紧凑树状文本（仅主线程调用）。
    @MainActor
    static func currentHint(queryText: String? = nil) -> String? {
        buildCompactTree(from: loadActiveItemsSync(), queryText: queryText, includeDefaults: false)
    }

    /// 同步读取全部活跃记账科目（含系统默认与用户自定义的一级/二级科目），供自由对话精准匹配真实科目。
    @MainActor
    static func currentAllActiveHint(queryText: String? = nil) -> String? {
        buildCompactTree(from: loadActiveItemsSync(), queryText: queryText, includeDefaults: true)
    }

    @MainActor
    private static func loadActiveItemsSync() -> [Item] {
        let categories = FinanceRepository.shared.getAllCategoriesSync()
        return categories.enumerated().map { idx, cat in
            Item(
                id: cat.id,
                name: cat.name,
                type: cat.transactionType,
                parentId: cat.parentId,
                isDefault: cat.isDefault,
                isSystem: cat.isSystem,
                sortIndex: idx
            )
        }
    }

    // MARK: - Private Helpers

    private static func formatTypeLine(
        label: String,
        type: TransactionType,
        customItems: [Item],
        byID: [UUID: Item],
        allowedSubIDs: Set<UUID>?
    ) -> String? {
        let typedCustom = customItems.filter { $0.type == type }
        guard !typedCustom.isEmpty else { return nil }

        // 1. 收集所有需要展示的父节点（自定义一级分类 + 包含自定义二级的系统一级分类）
        var parentOrder: [UUID] = []
        var parentNames: [UUID: String] = [:]
        var subNamesByParent: [UUID: [String]] = [:]

        let customTopLevel = typedCustom
            .filter { $0.parentId == nil }
            .sorted { $0.sortIndex < $1.sortIndex }
        for top in customTopLevel {
            if parentNames[top.id] == nil {
                parentOrder.append(top.id)
                parentNames[top.id] = top.name
            }
        }

        let customSubs = typedCustom
            .filter { $0.parentId != nil }
            .sorted { $0.sortIndex < $1.sortIndex }
        for sub in customSubs {
            if let allowedSubIDs, !allowedSubIDs.contains(sub.id) { continue }
            guard let pid = sub.parentId, let parent = byID[pid] else {
                // 兜底：无父级映射时按独立项保留
                if parentNames[sub.id] == nil {
                    parentOrder.append(sub.id)
                    parentNames[sub.id] = sub.name
                }
                continue
            }
            if parentNames[pid] == nil {
                parentOrder.append(pid)
                parentNames[pid] = parent.name
            }
            subNamesByParent[pid, default: []].append(sub.name)
        }

        let segments: [String] = parentOrder.compactMap { pid in
            guard let name = parentNames[pid] else { return nil }
            let subs = subNamesByParent[pid] ?? []
            if subs.isEmpty {
                return name
            }
            return "\(name)（\(subs.joined(separator: "、"))）"
        }
        guard !segments.isEmpty else { return nil }
        return "- \(label)：\(segments.joined(separator: "、"))"
    }

    /// 极端重度用户（>200 自定义分类）：按输入文本字符/词重叠优先召回沾边的二级分类，再按排序补足预算。
    private static func selectSubCategoryIDsForExtremeCatalog(
        customSubItems: [Item],
        byID: [UUID: Item],
        queryText: String?,
        budget: Int
    ) -> Set<UUID> {
        let normalizedQuery = (queryText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        let scored: [(item: Item, score: Int)] = customSubItems.map { item in
            guard !normalizedQuery.isEmpty else { return (item, 0) }
            let name = item.name.lowercased()
            let parentName = item.parentId.flatMap { byID[$0]?.name.lowercased() } ?? ""
            var score = 0
            if normalizedQuery.contains(name) || name.contains(normalizedQuery) {
                score += 100
            }
            if !parentName.isEmpty, normalizedQuery.contains(parentName) {
                score += 40
            }
            // 中文单字 / 英文词素交集打分（捕获如“猫砂”与“猫用品”的字面沾边）
            let queryChars = Set(normalizedQuery.filter { !$0.isWhitespace && !$0.isPunctuation })
            let nameChars = Set(name.filter { !$0.isWhitespace && !$0.isPunctuation })
            let overlap = queryChars.intersection(nameChars).count
            score += overlap * 10
            return (item, score)
        }

        let sorted = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.sortIndex < rhs.item.sortIndex
        }
        return Set(sorted.prefix(budget).map(\.item.id))
    }
}
