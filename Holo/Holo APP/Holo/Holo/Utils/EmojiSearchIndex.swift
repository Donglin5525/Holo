//
//  EmojiSearchIndex.swift
//  Holo
//
//  emoji 搜索索引：emoji → 关键词（中文来自 CLDR zh 注释，英文名来自 Unicode 官方清单）。
//  索引正文已拆至 Resources/EmojiSearchIndex.json 懒加载，避免 1900 行巨型字面量拖慢编译。
//

import Foundation

nonisolated enum EmojiSearchIndex {

    private final class BundleToken: NSObject {}

    /// 每个 emoji 的搜索关键词（首项为官方中文名，末项为官方英文名）
    static let entries: [String: [String]] = {
        let candidates: [Bundle] = [.main, Bundle(for: BundleToken.self)]
        for bundle in candidates {
            guard let url = bundle.url(forResource: "EmojiSearchIndex", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
                continue
            }
            return decoded
        }
        return [:]
    }()
}
