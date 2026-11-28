//
//  TaskTimeWindow.swift
//  Holo
//
//  从原话识别模糊时段（枚举本体在 Models/TodoTask+CoreDataClass.swift）。
//  方案：docs/todo/plans/2026-11-27-任务日程冲突提示.md §2.2
//

import Foundation

nonisolated extension TaskTimeWindow {

    // MARK: - 从原话识别

    private static let keywords: [(TaskTimeWindow, [String])] = [
        (.morning, ["上午", "早上", "今早", "明早"]),
        (.noon, ["中午"]),
        (.afternoon, ["下午"]),
        (.evening, ["傍晚", "晚上", "今晚", "明晚", "夜里"])
    ]

    private static let chineseClockRegex = try? NSRegularExpression(pattern: "[一二两三四五六七八九十]{1,3}\\s*点")

    /// 原话只有时段词、没有具体钟点时返回对应时段；出现多个不同时段（一句话多件事）返回 .unspecified
    static func detect(in text: String) -> TaskTimeWindow {
        guard !hasClock(text) else { return .unspecified }
        let matched = keywords
            .filter { _, words in words.contains { text.contains($0) } }
            .map(\.0)
        return matched.count == 1 ? matched[0] : .unspecified
    }

    private static func hasClock(_ text: String) -> Bool {
        if NLDateParser.hasExplicitClock(text) { return true }
        let range = NSRange(text.startIndex..., in: text)
        return chineseClockRegex?.firstMatch(in: text, range: range) != nil
    }
}
