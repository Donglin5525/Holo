//
//  ReceiptAIUserPreferenceStore.swift
//  Holo
//
//  购物小账 AI 同步偏好存储（iOS + Mac 共享，零 CoreData 表结构改动）
//  复用 UserPreferenceRepository（已跟随 iCloud 同步）：
//  1. 用户确认的个人商品别名映射（如「山姆鲜奶」→「mm 鲜牛奶」）；
//  2. 单张敏感小票「不参与 AI 分析」隐私排除清单（保留主账单金额不破坏财务总额，仅清空 AI 可见明细）。
//

import Foundation

nonisolated enum ReceiptItemAliasSource: String, Codable, Sendable {
    case chatAI = "chat_ai"
    case manual = "manual"
}

nonisolated struct ReceiptItemAliasMeta: Codable, Equatable, Sendable {
    var displaySource: String
    var source: ReceiptItemAliasSource
    var updatedAt: Date
}

nonisolated struct ReceiptItemAliasEntry: Identifiable, Equatable, Sendable {
    /// 归一化别名键（与 itemAliasesKey 字典键一致）
    let id: String
    /// 展示用原始写法（保留用户大小写与空格）
    let displaySource: String
    /// 归并到的标准商品名称
    let canonicalName: String
    let source: ReceiptItemAliasSource
    let updatedAt: Date
}

nonisolated struct ReceiptItemAliasGroup: Identifiable, Equatable, Sendable {
    var id: String { canonicalName }
    let canonicalName: String
    let entries: [ReceiptItemAliasEntry]
}

@MainActor
final class ReceiptAIUserPreferenceStore {

    static let shared = ReceiptAIUserPreferenceStore()

    static let itemAliasesKey = "receipt_ai_item_aliases_v1"
    static let itemAliasMetaKey = "receipt_ai_item_alias_meta_v1"
    static let excludedReceiptTxIDsKey = "receipt_ai_excluded_tx_ids_v1"

    private let getter: (String) -> String?
    private let setter: (String, String) -> Void

    /// 生产默认走 UserPreferenceRepository（自动 iCloud 同步）
    convenience init() {
        self.init(
            getter: { UserPreferenceRepository.shared.value(forKey: $0) },
            setter: { key, value in UserPreferenceRepository.shared.set(value, forKey: key) }
        )
    }

    /// 测试隔离入口：使用自定义读写闭包（纯内存，零触碰个人偏好库）
    init(
        getter: @escaping (String) -> String?,
        setter: @escaping (String, String) -> Void
    ) {
        self.getter = getter
        self.setter = setter
    }

    static func makeInMemory() -> ReceiptAIUserPreferenceStore {
        final class Box { var map: [String: String] = [:] }
        let box = Box()
        return ReceiptAIUserPreferenceStore(
            getter: { box.map[$0] },
            setter: { box.map[$0] = $1 }
        )
    }

    // MARK: - 1. 用户确认商品别名

    func allAliases() -> [String: String] {
        guard let raw = getter(Self.itemAliasesKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func allAliasMeta() -> [String: ReceiptItemAliasMeta] {
        guard let raw = getter(Self.itemAliasMetaKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: ReceiptItemAliasMeta].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func totalAliasCount() -> Int {
        allAliases().count
    }

    /// 按标准商品名称分组归集，供「AI 记账记忆 · 同款商品」词条界面展示。
    /// 存量无 meta 的旧数据自动平滑回退：displaySource 取 key，来源标为 .chatAI。
    func groupedAliases() -> [ReceiptItemAliasGroup] {
        let aliases = allAliases()
        let metaMap = allAliasMeta()
        var byCanonical: [String: [ReceiptItemAliasEntry]] = [:]

        for (key, canonical) in aliases {
            let trimmedCanonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCanonical.isEmpty else { continue }
            let meta = metaMap[key]
            let entry = ReceiptItemAliasEntry(
                id: key,
                displaySource: (meta?.displaySource.isEmpty == false) ? meta!.displaySource : key,
                canonicalName: trimmedCanonical,
                source: meta?.source ?? .chatAI,
                updatedAt: meta?.updatedAt ?? .distantPast
            )
            byCanonical[trimmedCanonical, default: []].append(entry)
        }

        return byCanonical.map { canonical, entries in
            let sortedEntries = entries.sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.displaySource.localizedCompare(rhs.displaySource) == .orderedAscending
            }
            return ReceiptItemAliasGroup(canonicalName: canonical, entries: sortedEntries)
        }
        .sorted { lhs, rhs in
            let lLatest = lhs.entries.first?.updatedAt ?? .distantPast
            let rLatest = rhs.entries.first?.updatedAt ?? .distantPast
            if lLatest != rLatest { return lLatest > rLatest }
            if lhs.entries.count != rhs.entries.count { return lhs.entries.count > rhs.entries.count }
            return lhs.canonicalName.localizedCompare(rhs.canonicalName) == .orderedAscending
        }
    }

    @discardableResult
    func saveAlias(
        from sourceName: String,
        to canonicalName: String,
        source: ReceiptItemAliasSource = .chatAI
    ) -> Bool {
        let trimmedSource = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let src = Self.normalizeAliasKey(trimmedSource)
        let target = canonicalName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty, !target.isEmpty, src != Self.normalizeAliasKey(target) else {
            return false
        }
        var current = allAliases()
        current[src] = target
        persistJSON(current, forKey: Self.itemAliasesKey)

        var meta = allAliasMeta()
        meta[src] = ReceiptItemAliasMeta(
            displaySource: trimmedSource,
            source: source,
            updatedAt: Date()
        )
        persistJSON(meta, forKey: Self.itemAliasMetaKey)
        return true
    }

    @discardableResult
    func removeAlias(for sourceName: String) -> Bool {
        let src = Self.normalizeAliasKey(sourceName)
        var current = allAliases()
        guard current.removeValue(forKey: src) != nil else { return false }
        persistJSON(current, forKey: Self.itemAliasesKey)

        var meta = allAliasMeta()
        if meta.removeValue(forKey: src) != nil {
            persistJSON(meta, forKey: Self.itemAliasMetaKey)
        }
        return true
    }

    /// 仅清空全部同款商品别名及其来源元数据，绝不影响单票隐私排除清单。
    func removeAllAliases() {
        persistJSON([String: String](), forKey: Self.itemAliasesKey)
        persistJSON([String: ReceiptItemAliasMeta](), forKey: Self.itemAliasMetaKey)
    }

    // MARK: - 2. 单张小票「不参与 AI 分析」隐私排除清单

    func excludedTransactionIDs() -> Set<UUID> {
        guard let raw = getter(Self.excludedReceiptTxIDsKey),
              let data = raw.data(using: .utf8),
              let ids = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(ids.compactMap(UUID.init(uuidString:)))
    }

    func isExcluded(_ transactionId: UUID) -> Bool {
        excludedTransactionIDs().contains(transactionId)
    }

    func setExcluded(_ excluded: Bool, for transactionId: UUID) {
        var current = excludedTransactionIDs()
        if excluded {
            current.insert(transactionId)
        } else {
            current.remove(transactionId)
        }
        let encoded = current.map(\.uuidString).sorted()
        persistJSON(encoded, forKey: Self.excludedReceiptTxIDsKey)
    }

    // MARK: - 内部辅助

    static func normalizeAliasKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
    }

    private func persistJSON<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        setter(key, json)
    }
}
