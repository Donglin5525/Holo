//
//  FinanceTagTests.swift
//  HoloTests
//
//  财务标签与对象：商户归一、自动匹配、截图候选提取与目录分组单测
//

import XCTest
@testable import Holo

final class FinanceTagTests: XCTestCase {

    func testNormalizeMerchantNameStripsBranchAndChannelSuffixes() {
        XCTAssertEqual(FinanceTagMatcher.normalizeMerchantName("瑞幸咖啡（朝阳大悦城店）"), "瑞幸咖啡")
        XCTAssertEqual(FinanceTagMatcher.normalizeMerchantName("瑞幸咖啡小程序"), "瑞幸咖啡")
        XCTAssertEqual(FinanceTagMatcher.normalizeMerchantName("微信支付-山姆极速达"), "山姆")
        XCTAssertEqual(FinanceTagMatcher.normalizeMerchantName("蓝氏官方旗舰店"), "蓝氏")
        // 真实账单导入格式：交易对方 + 空格 + 商品/订单号
        XCTAssertEqual(FinanceTagMatcher.normalizeMerchantName("瑞幸咖啡(望京店) 生椰拿铁 订单号202612018899"), "瑞幸咖啡")
        XCTAssertEqual(FinanceTagMatcher.normalizeMerchantName("山姆会员商店 · 猫砂与冻干"), "山姆")
        XCTAssertEqual(FinanceTagMatcher.normalizeMerchantName("美团外卖 麦当劳(朝阳店) 巨无霸套餐"), "麦当劳")
    }

    func testGenericMerchantBlacklistIsFiltered() {
        XCTAssertTrue(FinanceTagMatcher.isGenericOrInvalidMerchant("财付通"))
        XCTAssertTrue(FinanceTagMatcher.isGenericOrInvalidMerchant("美团平台商户"))
        XCTAssertTrue(FinanceTagMatcher.isGenericOrInvalidMerchant("12345678"))
        XCTAssertFalse(FinanceTagMatcher.isGenericOrInvalidMerchant("山姆会员商店"))
    }

    func testMatchExistingTagsMatchesAliasAndPrioritizesObject() {
        var catalog = FinanceTagCatalog.makeDefault()
        let now = Date()
        catalog.tags = [
            FinanceTagItem(
                id: UUID(), name: "山姆", groupId: FinanceTagGroup.generalGroupId,
                aliases: ["Sam's Club"], isArchived: false, sortOrder: 0, createdAt: now, updatedAt: now
            ),
            FinanceTagItem(
                id: UUID(), name: "妈妈", groupId: FinanceTagGroup.objectGroupId,
                aliases: ["老妈"], isArchived: false, sortOrder: 0, createdAt: now, updatedAt: now
            ),
            FinanceTagItem(
                id: UUID(), name: "旧店", groupId: FinanceTagGroup.generalGroupId,
                aliases: [], isArchived: true, sortOrder: 1, createdAt: now, updatedAt: now
            )
        ]

        let hits = FinanceTagMatcher.matchExistingTags(
            in: ["Sam's Club", "给老妈买水果", "旧店"],
            catalog: catalog
        )
        XCTAssertEqual(hits.map(\.name), ["妈妈", "山姆"])
    }

    func testSuggestAdoptableCandidatePrioritizesCounterpartyAndSkipsExistingOrIgnored() {
        var catalog = FinanceTagCatalog.makeDefault()
        catalog.ignoredMerchantKeys = [FinanceTagMatcher.merchantKey("7-ELEVEN")]

        // 转账对方优先作为对象候选
        let objCandidate = FinanceTagMatcher.suggestAdoptableCandidate(
            merchant: "微信转账",
            counterparty: "林林",
            alreadyMatchedNames: [],
            catalog: catalog
        )
        XCTAssertEqual(objCandidate?.name, "林林")
        XCTAssertEqual(objCandidate?.isObject, true)

        // 清晰商户作为普通标签候选
        let merchantCandidate = FinanceTagMatcher.suggestAdoptableCandidate(
            merchant: "盒马鲜生（望京店）",
            counterparty: nil,
            alreadyMatchedNames: [],
            catalog: catalog
        )
        XCTAssertEqual(merchantCandidate?.name, "盒马鲜生")
        XCTAssertEqual(merchantCandidate?.isObject, false)

        // 已忽略商户不再推荐
        let ignored = FinanceTagMatcher.suggestAdoptableCandidate(
            merchant: "7-ELEVEN",
            counterparty: nil,
            alreadyMatchedNames: [],
            catalog: catalog
        )
        XCTAssertNil(ignored)
    }

    func testCatalogEnsuresBuiltInGroups() {
        var catalog = FinanceTagCatalog(groups: [], tags: [], ignoredMerchantKeys: [], updatedAt: Date())
        catalog.ensureBuiltInGroups()
        XCTAssertTrue(catalog.groups.contains { $0.id == FinanceTagGroup.objectGroupId && $0.isObjectGroup })
        XCTAssertTrue(catalog.groups.contains { $0.id == FinanceTagGroup.generalGroupId && !$0.isObjectGroup })
    }

    func testCommonPrefixClusteringFiltersPlacesAndLowCohesionResidentialAreas() {
        let entries: [(normalized: String, raw: String, topCategoryKey: String?)] = [
            // 真正商户：高度集中在餐饮大类 -> 聚出「麦当劳」
            ("麦当劳早餐", "麦当劳早餐", "food"),
            ("麦当劳双吉套餐", "麦当劳双吉套餐", "food"),
            ("麦当劳薯条", "麦当劳薯条", "food"),
            // 高频商超：集中在购物/日用 -> 聚出「山姆」
            ("山姆买水果", "山姆买水果", "shopping"),
            ("山姆买猫砂", "山姆买猫砂", "shopping"),
            ("山姆买牛排", "山姆买牛排", "food"),
            // 泛称品类词 -> 不聚
            ("午餐牛肉面", "午餐牛肉面", "food"),
            ("午餐盖饭", "午餐盖饭", "food"),
            ("午餐拉面", "午餐拉面", "food"),
            // 城市地名（即使跨类或同类，系统地名识别 + 科目分散双拦截）-> 不聚
            ("深圳航空机票", "深圳航空机票", "transport"),
            ("深圳北站停车", "深圳北站停车", "transport"),
            ("深圳湾万象城", "深圳湾万象城", "shopping"),
            // 任意小区名（无需硬编码词表）：跨居住/个护/医疗 3 个不相关大类 -> 自动过滤！
            ("万科云城物业", "万科云城物业", "housing"),
            ("万科云城理发", "万科云城理发", "personal"),
            ("万科云城药房", "万科云城药房", "medical")
        ]
        let clusters = FinanceTagMatcher.clusterByCommonPrefix(entries: entries, minCount: 3)
        let names = Set(clusters.map(\.displayName))
        XCTAssertTrue(names.contains("麦当劳"))
        XCTAssertTrue(names.contains("山姆"))
        XCTAssertFalse(names.contains("午餐"))
        XCTAssertFalse(names.contains("深圳"))
        XCTAssertFalse(names.contains("万科云城"))
        XCTAssertFalse(names.contains("万科"))
    }

    func testCategoryCohesionDistributionRule() {
        // 3 笔分属 3 个不同一级科目（最高占比 33% < 60%）-> 视为泛前缀
        XCTAssertFalse(FinanceTagMatcher.hasCohesiveCategoryDistribution(["housing", "personal", "medical"]))
        // 4 笔里有 3 笔在同一大类（75% >= 60%）-> 保留
        XCTAssertTrue(FinanceTagMatcher.hasCohesiveCategoryDistribution(["food", "food", "food", "shopping"]))
        // 仅跨 2 个大类（如购物 + 餐饮）-> 保留
        XCTAssertTrue(FinanceTagMatcher.hasCohesiveCategoryDistribution(["shopping", "shopping", "food"]))
    }
}
