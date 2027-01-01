//
//  FinanceSeedIdentity.swift
//  Holo
//
//  财务预设与系统实体的确定性身份与跨语言语义索引。
//
//  设计目标：
//  1. 确定性固定 UUID：同一预设分类 / 系统分类 / 默认账户在任意设备、任意语言下
//     生成的 UUID 永久一致，从源头避免重装或多端首启时 iCloud 合并出双套数据。
//  2. 跨语言语义键：将简体 / 历史繁体 / 英文预设名映射为统一规范键，供存量重复分类
//     合并引擎跨语言识别，并严格按「收支类型 + 父级」隔离（不跨父级合并同名子分类）。
//

import CryptoKit
import Foundation

nonisolated enum FinanceSeedIdentity {

    private static let namespacePrefix = "holo.finance.seed.v1:"

    /// 基于 SHA-256 构造 RFC 4122 风格的确定性 UUID（跨设备/跨版本/跨平台恒定）。
    static func deterministicUUID(for key: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data((namespacePrefix + key).utf8)))
        var bytes: [UInt8] = Array(digest.prefix(16))
        // 设置 version = 5（name-based）与 variant = RFC 4122
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    // MARK: - 固定 UUID 计算

    static func primaryCategoryID(typeRaw: String, canonicalHansName: String) -> UUID {
        deterministicUUID(for: "category.primary.\(typeRaw).\(canonicalHansName)")
    }

    static func subCategoryID(
        typeRaw: String,
        parentHansName: String,
        childHansName: String,
        icon: String
    ) -> UUID {
        deterministicUUID(for: "category.sub.\(typeRaw).\(parentHansName).\(childHansName).\(icon)")
    }

    static func balanceAdjustmentPrimaryID(typeRaw: String = TransactionType.expense.rawValue) -> UUID {
        deterministicUUID(for: "category.system.balance_adjustment.primary.\(typeRaw)")
    }

    static func balanceAdjustmentSubID(typeRaw: String) -> UUID {
        deterministicUUID(for: "category.system.balance_adjustment.sub.\(typeRaw)")
    }

    static func pendingCategoryID(typeRaw: String) -> UUID {
        deterministicUUID(for: "category.system.pending.\(typeRaw)")
    }

    static func transferFeeCategoryID() -> UUID {
        deterministicUUID(for: "category.system.transfer_fee.expense")
    }

    static func defaultAccountID(typeRaw: String, canonicalHansName: String) -> UUID {
        deterministicUUID(for: "account.default.\(typeRaw).\(canonicalHansName)")
    }

    // MARK: - 跨语言语义键与默认外观索引

    struct DefaultAppearance: Sendable {
        let canonicalKey: String
        let defaultIcons: Set<String>
        let defaultColorHex: String
        let defaultSortOrder: Int16
    }

    private struct PrimaryLookupKey: Hashable, Sendable {
        let typeRaw: String
        let normalizedName: String
    }

    private struct SubLookupKey: Hashable, Sendable {
        let typeRaw: String
        let primaryKey: String
        let normalizedName: String
    }

    private struct CatalogIndex: Sendable {
        let primaryKeyByName: [PrimaryLookupKey: String]
        let subKeyByName: [SubLookupKey: String]
        let primaryAppearance: [String: DefaultAppearance]
        let subAppearance: [String: DefaultAppearance]
    }

    private static let index: CatalogIndex = buildIndex()

    private static func buildIndex() -> CatalogIndex {
        var primaryKeyByName: [PrimaryLookupKey: String] = [:]
        var subKeyByName: [SubLookupKey: String] = [:]
        var primaryAppearance: [String: DefaultAppearance] = [:]
        var subAppearance: [String: DefaultAppearance] = [:]

        func ingest(
            hierarchy: [Category.LocalizedCategoryGroupDef],
            typeRaw: String
        ) {
            for (groupIndex, group) in hierarchy.enumerated() {
                let pKey = "\(typeRaw).primary.\(group.term.hans)"
                for variant in group.term.allValues {
                    primaryKeyByName[PrimaryLookupKey(
                        typeRaw: typeRaw,
                        normalizedName: normalizeName(variant)
                    )] = pKey
                }
                var parentIcons: Set<String> = []
                if let mapped = Category.parentIconMapping[group.term.hans] {
                    parentIcons.insert(mapped)
                }
                if let firstChildIcon = group.children.first?.icon {
                    parentIcons.insert(firstChildIcon)
                }
                primaryAppearance[pKey] = DefaultAppearance(
                    canonicalKey: pKey,
                    defaultIcons: parentIcons,
                    defaultColorHex: group.color.uppercased(),
                    defaultSortOrder: Int16(groupIndex)
                )

                for (childIndex, child) in group.children.enumerated() {
                    let sKey = "\(typeRaw).sub.\(group.term.hans).\(child.term.hans)"
                    for variant in child.term.allValues {
                        subKeyByName[SubLookupKey(
                            typeRaw: typeRaw,
                            primaryKey: pKey,
                            normalizedName: normalizeName(variant)
                        )] = sKey
                    }
                    if var existing = subAppearance[sKey] {
                        var icons = existing.defaultIcons
                        icons.insert(child.icon)
                        existing = DefaultAppearance(
                            canonicalKey: sKey,
                            defaultIcons: icons,
                            defaultColorHex: existing.defaultColorHex,
                            defaultSortOrder: min(existing.defaultSortOrder, Int16(childIndex))
                        )
                        subAppearance[sKey] = existing
                    } else {
                        subAppearance[sKey] = DefaultAppearance(
                            canonicalKey: sKey,
                            defaultIcons: [child.icon],
                            defaultColorHex: group.color.uppercased(),
                            defaultSortOrder: Int16(childIndex)
                        )
                    }
                }
            }
        }

        ingest(hierarchy: Category.localizedExpenseHierarchy, typeRaw: TransactionType.expense.rawValue)
        ingest(hierarchy: Category.localizedIncomeHierarchy, typeRaw: TransactionType.income.rawValue)

        return CatalogIndex(
            primaryKeyByName: primaryKeyByName,
            subKeyByName: subKeyByName,
            primaryAppearance: primaryAppearance,
            subAppearance: subAppearance
        )
    }

    static func normalizeName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 预设一级分类语义键（支持简体 / 历史繁体 / 英文；非预设名返回 nil）
    static func primaryCanonicalKey(typeRaw: String, name: String) -> String? {
        index.primaryKeyByName[PrimaryLookupKey(
            typeRaw: typeRaw,
            normalizedName: normalizeName(name)
        )]
    }

    /// 预设二级分类语义键（严格限定在指定父级 primaryKey 下；非预设名返回 nil）
    static func subCanonicalKey(typeRaw: String, primaryKey: String, name: String) -> String? {
        index.subKeyByName[SubLookupKey(
            typeRaw: typeRaw,
            primaryKey: primaryKey,
            normalizedName: normalizeName(name)
        )]
    }

    /// 系统内置分类语义键（余额调整 / 待分类 / 转账手续费）
    static func systemCanonicalKey(typeRaw: String, isPrimary: Bool, name: String) -> String? {
        let normalized = normalizeName(name)
        let pendingNames = Set(
            (FinanceSeedVocabulary.pending.allValues + [FinancePendingCategory.legacyName])
                .map(normalizeName)
        )
        if !isPrimary && pendingNames.contains(normalized) {
            return "system.pending.\(typeRaw)"
        }

        let balanceNames = Set(FinanceSeedVocabulary.balanceAdjustment.allValues.map(normalizeName))
        if balanceNames.contains(normalized) {
            return isPrimary
                ? "system.balance_adjustment.primary.\(typeRaw)"
                : "system.balance_adjustment.sub.\(typeRaw)"
        }

        let feeNames: Set<String> = ["转账手续费", "轉帳手續費", "transfer fee"]
        if !isPrimary && typeRaw == TransactionType.expense.rawValue && feeNames.contains(normalized) {
            return "system.transfer_fee.expense"
        }
        return nil
    }

    static func defaultAppearance(forPrimaryKey key: String) -> DefaultAppearance? {
        index.primaryAppearance[key]
    }

    static func defaultAppearance(forSubKey key: String) -> DefaultAppearance? {
        index.subAppearance[key]
    }
}
