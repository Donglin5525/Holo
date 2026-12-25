//
//  ReceiptLineItemCategoryMatcher.swift
//  Holo
//
//  购物小账三级分类回落匹配器（一期 M2，2026-12-20）
//  铁律：绝不新建任何分类！只匹配用户账本中真实存在的活支出分类：
//    1. 精确/同义词匹配账本里已有的二级分类（含自定义分类）；
//    2. 找不到二级时回落到账本里已存在的一级大类；
//    3. 都找不到（极简自定义分类用户）直接继承主账单分类 parentCategoryID。
//

import Foundation

nonisolated enum ReceiptLineItemCategoryMatcher {

    struct CategoryEntry: Sendable, Equatable {
        let id: UUID
        let name: String
        let parentId: UUID?
        var isTopLevel: Bool { parentId == nil }
    }

    struct Query: Sendable {
        let rawName: String
        let normalizedName: String
        let categoryCandidate: String?
        let normalizedCategoryCandidate: String?
        let semanticCategoryHint: String?
        let attributeTags: [String]
    }

    /// 常见超市商品到默认分类词的轻量同义词表（仅在目标分类确实存在于用户账本时才会命中）
    private static let attributeTagSynonyms: [String: (subs: [String], primaries: [String])] = [
        "fresh_dairy": (["乳品", "牛奶", "奶", "生鲜", "饮品", "买菜"], ["餐饮", "购物"]),
        "fresh_produce": (["生鲜", "水果", "蔬菜", "买菜"], ["餐饮", "购物"]),
        "fresh_meat_seafood": (["生鲜", "肉", "海鲜", "买菜"], ["购物", "餐饮"]),
        "egg_tofu": (["生鲜", "买菜", "蛋"], ["购物", "餐饮"]),
        "staple_grain": (["粮油", "买菜", "主食"], ["购物", "餐饮"]),
        "snack_sweet": (["零食", "甜品", "烘焙"], ["餐饮"]),
        "snack_savory": (["零食", "坚果"], ["餐饮"]),
        "sugary_drink": (["饮品", "饮料", "茶饮"], ["餐饮"]),
        "unsweetened_drink": (["饮品", "饮料", "水"], ["餐饮"]),
        "coffee_tea": (["咖啡", "茶饮", "饮品"], ["餐饮"]),
        "alcohol": (["酒水", "啤酒", "饮品"], ["餐饮"]),
        "high_sodium_processed": (["零食", "买菜"], ["餐饮", "购物"]),
        "high_saturated_fat": (["零食", "甜品"], ["餐饮"]),
        "daily_household": (["日用", "百货", "家居", "居家"], ["购物", "居住"]),
        "personal_care": (["个护", "美妆", "日用"], ["购物"]),
        "pet_supply": (["宠物", "宠物用品"], ["购物"])
    ]

    private static let keywordSynonyms: [(keywords: [String], targets: [String], primaryFallback: [String])] = [
        (["牛奶", "酸奶", "鲜奶", "气泡水", "苏打水", "矿泉水", "可乐", "果汁", "咖啡液", "饮料", "茶"], ["饮品", "咖啡", "茶饮", "生鲜"], ["餐饮"]),
        (["牛排", "牛肉", "猪肉", "鸡肉", "鸡胸", "三文鱼", "虾", "鱼", "鸡蛋", "豆腐", "生菜", "菠菜", "番茄", "土豆", "葱", "菜", "大米", "面粉"], ["买菜", "生鲜"], ["购物", "餐饮"]),
        (["车厘子", "苹果", "香蕉", "草莓", "蓝莓", "橙子", "西瓜", "葡萄", "榴莲", "水果"], ["水果", "生鲜"], ["餐饮"]),
        (["瑞士卷", "饼干", "薯片", "坚果", "巧克力", "黑巧", "糖", "蛋糕", "面包", "曲奇", "辣条", "卤味"], ["零食", "甜品"], ["餐饮"]),
        (["抽纸", "纸巾", "卷纸", "湿巾", "洗衣", "凝珠", "洗洁精", "垃圾袋", "牙线", "牙膏", "洗发", "沐浴", "香皂", "清洁"], ["日用", "日用品", "家居"], ["购物"]),
        (["猫粮", "猫砂", "狗粮", "宠物"], ["宠物用品", "宠物"], ["购物"])
    ]

    static func matchCategoryID(
        for query: Query,
        in categories: [CategoryEntry],
        parentCategoryID: UUID?
    ) -> UUID? {
        guard !categories.isEmpty else { return parentCategoryID }

        let subCategories = categories.filter { !$0.isTopLevel }
        let topCategories = categories.filter { $0.isTopLevel }

        let explicitCandidates = [
            query.normalizedCategoryCandidate,
            query.categoryCandidate,
            query.normalizedName
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }

        // 第 1 级 A：显式候选词精确或包含匹配用户现有二级分类（优先尊重用户自定义分类）
        for term in explicitCandidates {
            if let hit = matchExact(term, in: subCategories) { return hit.id }
        }
        for term in explicitCandidates {
            if let hit = matchContained(term, in: subCategories) { return hit.id }
        }

        // 第 1 级 B：标签与商品关键词同义词匹配账本里真实存在的二级分类
        let combinedText = ([query.rawName, query.normalizedName] + explicitCandidates).joined(separator: " ")
        for rule in keywordSynonyms where rule.keywords.contains(where: { combinedText.localizedCaseInsensitiveContains($0) }) {
            for target in rule.targets {
                if let hit = matchExact(target, in: subCategories) { return hit.id }
            }
        }
        for tag in query.attributeTags {
            guard let syn = attributeTagSynonyms[tag] else { continue }
            for target in syn.subs {
                if let hit = matchExact(target, in: subCategories) { return hit.id }
            }
        }

        // 第 2 级：无二级匹配时，回落到账本里现存的一级分类
        let primaryHints = [
            query.semanticCategoryHint,
            query.normalizedCategoryCandidate
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }

        for hint in primaryHints {
            if let hit = matchExact(hint, in: topCategories) { return hit.id }
        }
        for rule in keywordSynonyms where rule.keywords.contains(where: { combinedText.localizedCaseInsensitiveContains($0) }) {
            for primary in rule.primaryFallback {
                if let hit = matchExact(primary, in: topCategories) { return hit.id }
            }
        }
        for tag in query.attributeTags {
            guard let syn = attributeTagSynonyms[tag] else { continue }
            for primary in syn.primaries {
                if let hit = matchExact(primary, in: topCategories) { return hit.id }
            }
        }

        // 第 3 级：极简自定义分类用户全部对不上时，继承主账单分类
        return parentCategoryID
    }

    private static func matchExact(_ term: String, in pool: [CategoryEntry]) -> CategoryEntry? {
        let lower = term.lowercased()
        return pool.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower }
    }

    private static func matchContained(_ term: String, in pool: [CategoryEntry]) -> CategoryEntry? {
        let lower = term.lowercased()
        return pool.first { entry in
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard name.count >= 2 else { return false }
            return lower.contains(name) || name.contains(lower)
        }
    }
}
