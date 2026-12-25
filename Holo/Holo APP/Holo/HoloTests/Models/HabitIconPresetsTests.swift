//
//  HabitIconPresetsTests.swift
//  HoloTests
//
//  统一图标精选目录（UnifiedIconCatalog）校验。
//  文件名沿用历史（HabitIconPresets 已退役并入统一目录），避免为改名动 pbxproj。
//

import XCTest
import UIKit
@testable import Holo

final class UnifiedIconCatalogTests: XCTestCase {

    func testCatalogSizeWithinLimitAndUnique() {
        let names = UnifiedIconCatalog.allNames
        XCTAssertLessThanOrEqual(names.count, 200, "精选集上限 200，当前 \(names.count)")
        XCTAssertEqual(names.count, Set(names).count, "精选集内存在重复图标名")
    }

    func testAllCatalogItemsAreLinearAssetsAndExistInBundle() {
        let items = UnifiedIconCatalog.sections.flatMap(\.items)
        XCTAssertEqual(items.count, 184, "精选集应包含 184 个统一线性资产")
        XCTAssertTrue(items.allSatisfy(\.isAsset), "精选集全量图标应统一为线性矢量资产")

        let failures = items.compactMap { item -> String? in
            UIImage(named: item.name, in: Bundle(for: UnifiedIconCatalogTests.self), compatibleWith: nil) == nil
                && UIImage(named: item.name) == nil
                ? item.name : nil
        }
        XCTAssertTrue(failures.isEmpty, "以下资产不在 Asset Catalog：\(failures.joined(separator: ", "))")
        XCTAssertTrue(items.allSatisfy { UnifiedIconCatalog.isAssetIcon($0.name) }, "资产条目必须被前缀识别为资产")
    }

    func testSectionHeaderSymbolsAreOutlinedAndResolvable() {
        let filledHeaders = UnifiedIconCatalog.sections
            .map(\.icon)
            .filter { $0.hasSuffix(".fill") }
        XCTAssertTrue(filledHeaders.isEmpty, "分组标题小图标不允许带 .fill：\(filledHeaders.joined(separator: ", "))")

        let failures = UnifiedIconCatalog.sections
            .compactMap { UIImage(systemName: $0.icon) == nil ? $0.icon : nil }
        XCTAssertTrue(failures.isEmpty, "以下分组标题图标无法解析：\(failures.joined(separator: ", "))")
    }

    func testLegacySFSymbolBridgeTargetsAllExistInBundle() {
        XCTAssertFalse(UnifiedIconCatalog.sfSymbolToLinearAsset.isEmpty)
        var missingAssets: [String] = []
        var nonAssetTargets: [String] = []

        for (symbol, asset) in UnifiedIconCatalog.sfSymbolToLinearAsset {
            if !UnifiedIconCatalog.isAssetIcon(asset) {
                nonAssetTargets.append("\(symbol) -> \(asset)")
            }
            let exists = UIImage(named: asset, in: Bundle(for: UnifiedIconCatalogTests.self), compatibleWith: nil) != nil
                || UIImage(named: asset) != nil
            if !exists {
                missingAssets.append("\(symbol) -> \(asset)")
            }
        }

        XCTAssertTrue(nonAssetTargets.isEmpty, "映射目标必须带资产前缀：\(nonAssetTargets.joined(separator: ", "))")
        XCTAssertTrue(missingAssets.isEmpty, "以下映射目标资产不存在：\(missingAssets.joined(separator: ", "))")

        XCTAssertEqual(UnifiedIconCatalog.resolvedIconName("figure.run"), "finance_gym")
        XCTAssertEqual(UnifiedIconCatalog.resolvedIconName("checkmark.circle"), "entity_check_circle")
        XCTAssertEqual(UnifiedIconCatalog.resolvedIconName("questionmark.folder.fill"), "cat_other_exp")
        XCTAssertEqual(UnifiedIconCatalog.resolvedIconName("finance_coffee"), "finance_coffee")
    }

    func testAssetPrefixRecognitionCoversLegacyAndEntityNames() {
        XCTAssertTrue(UnifiedIconCatalog.isAssetIcon("finance_movie"))
        XCTAssertTrue(UnifiedIconCatalog.isAssetIcon("income_salary"))
        XCTAssertTrue(UnifiedIconCatalog.isAssetIcon("cat_food"))
        XCTAssertTrue(UnifiedIconCatalog.isAssetIcon("habit_nosmoking"))
        XCTAssertTrue(UnifiedIconCatalog.isAssetIcon("entity_walk"))
        XCTAssertFalse(UnifiedIconCatalog.isAssetIcon("figure.run"))
        XCTAssertFalse(UnifiedIconCatalog.isAssetIcon("🏃"))
    }

    func testKeyHabitSemanticsPreserved() {
        // 习惯侧迁移前的语义保底：感恩/减少/戒烟三个曾被专项校验的图标仍在精选集且使用线性资产
        XCTAssertEqual(UnifiedIconCatalog.iconName(for: "感恩"), "finance_donation")
        XCTAssertEqual(UnifiedIconCatalog.iconName(for: "减少"), "entity_minus_circle")
        XCTAssertEqual(UnifiedIconCatalog.iconName(for: "戒烟"), "habit_nosmoking")
    }

    // MARK: - 选择器分组（2026-12-13 重设计：一次只看一组）

    func testPickerGroupsAreClassicFirstThenEmoji() {
        let groups = UnifiedIconGroup.resolve(currentIcon: "finance_coffee", recentEmojis: [])
        XCTAssertEqual(groups.count, UnifiedIconCatalog.sections.count + EmojiCatalog.categories.count)
        XCTAssertEqual(groups.prefix(UnifiedIconCatalog.sections.count).filter(\.isEmoji).count, 0)
        XCTAssertTrue(groups.suffix(EmojiCatalog.categories.count).allSatisfy(\.isEmoji))
        XCTAssertFalse(groups.contains { $0.id == "fallback" || $0.id == "recent" })
    }

    func testPickerGroupsPutUncuratedCurrentIconOnTop() {
        // 存量 SF Symbol 经映射桥归入精选；映射桥也没有的才置顶「当前图标」组
        XCTAssertFalse(UnifiedIconGroup.resolve(currentIcon: "figure.run", recentEmojis: []).contains { $0.id == "fallback" })
        let legacy = UnifiedIconGroup.resolve(currentIcon: "some.legacy.symbol", recentEmojis: [])
        XCTAssertEqual(legacy.first?.id, "fallback")
        XCTAssertEqual(legacy.first?.icons.map(\.name), ["some.legacy.symbol"])
    }

    func testPickerGroupsPutRecentEmojiGroupBeforeClassic() {
        let groups = UnifiedIconGroup.resolve(currentIcon: "🎯", recentEmojis: ["🎯", "📚"])
        // 顺序：最近使用 → 经典 12 组 → Emoji 9 组
        XCTAssertEqual(groups.prefix(2).map(\.id), ["recent", "sport"])
        XCTAssertEqual(groups.first { $0.id == "recent" }?.icons.map(\.name), ["🎯", "📚"])
        XCTAssertTrue(groups[1...UnifiedIconCatalog.sections.count].allSatisfy { !$0.isEmoji })
        XCTAssertTrue(groups.suffix(EmojiCatalog.categories.count).allSatisfy(\.isEmoji))
    }

    func testPickerLabelResolvesThroughSymbolBridge() {
        XCTAssertEqual(UnifiedIconGroup.label(for: "finance_coffee"), "咖啡")
        XCTAssertNil(UnifiedIconGroup.label(for: "🎯"))
    }

    func testEntryRowDisplayNameDistinguishesEmojiFromUncuratedIcon() {
        // 回归：精选集之外的线性资产曾被误显示成「Emoji」（2026-12-14 编辑分类回归实锤）
        XCTAssertEqual(UnifiedIconEntryRow.displayName(for: "finance_coffee"), "咖啡")
        XCTAssertEqual(UnifiedIconEntryRow.displayName(for: "figure.run"), "跑步")
        XCTAssertEqual(UnifiedIconEntryRow.displayName(for: "🎯"), "Emoji")
        XCTAssertEqual(UnifiedIconEntryRow.displayName(for: "some.legacy.asset"), "当前图标")
    }
}

private extension UnifiedIconCatalog {
    static func iconName(for label: String) -> String? {
        sections.flatMap(\.items).first { $0.label == label }?.name
    }
}
