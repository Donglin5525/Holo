//
//  TaskInputReader.swift
//  Holo
//
//  新建任务「一句话」实时时间读取（纯逻辑）：
//  提取最早的「日期词 / 时段词 / 钟点」连续片段，中文数字钟点转阿拉伯数字后
//  交由 NLDateParser 解析，并产出剥离时间词后的标题。
//

import Foundation

nonisolated struct TaskInputReading: Equatable, Sendable {
    /// 命中片段的 Character 偏移（用于下划线标注）
    let span: Range<Int>?
    let date: Date?
    /// true = 定时；false = 全天
    let hasClock: Bool
    /// 剥离时间词后的标题（剥离后为空则回退原文）
    let strippedTitle: String
}

nonisolated enum TaskInputReader {

    private static let dateAtom = #"(?:大后天|后天|明天|明日|今天|今日|昨天|昨日|今晚|明晚|今早|明早|下?(?:周|星期)[一二三四五六日天]|\d{1,2}月\d{1,2}[日号])"#
    private static let periodAtom = #"(?:凌晨|早上|上午|中午|下午|傍晚|晚上|夜晚|夜里)"#
    private static let clockAtom = #"(?:\d{1,2}[:：]\d{2}|[0-9零一二两三四五六七八九十]{1,3}点(?:半|[0-9零一二两三四五六七八九十]{1,3}分?)?)"#

    /// 允许：
    /// 1) 日期词 + 可选(时段词) + 可选(钟点)
    /// 2) 可选(时段词) + 钟点
    /// 单独时段词不命中（避免「下午去开会」误伤）
    private static let combinedRegex: NSRegularExpression? = {
        let ws = "[ \u{3000}]*"
        let pattern = "(?:\(dateAtom)(?:\(ws)\(periodAtom))?(?:\(ws)\(clockAtom))?|\(periodAtom)\(ws)\(clockAtom)|\(clockAtom))"
        return try? NSRegularExpression(pattern: pattern, options: [])
    }()

    private static let chineseClockRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"([零一二两三四五六七八九十]{1,3})点(?:(半)|([零一二两三四五六七八九十]{1,3})(分)?)?"#,
            options: []
        )
    }()

    private static let trimPunctuation = CharacterSet(charactersIn: "，,、；;。.：: \t\n\r\u{3000}")

    static func read(_ text: String, now: Date, calendar: Calendar) -> TaskInputReading {
        let trimmedInput = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            return TaskInputReading(span: nil, date: nil, hasClock: false, strippedTitle: text)
        }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard let combinedRegex,
              let match = combinedRegex.firstMatch(in: text, options: [], range: fullRange),
              let swiftRange = Range(match.range, in: text) else {
            return TaskInputReading(span: nil, date: nil, hasClock: false, strippedTitle: text)
        }

        let rawFragment = String(text[swiftRange])
        let normalizedFragment = normalizeChineseClock(rawFragment)
        guard let parsedDate = NLDateParser.parse(normalizedFragment, referenceDate: now) else {
            return TaskInputReading(span: nil, date: nil, hasClock: false, strippedTitle: text)
        }

        let hasClock = NLDateParser.containsTimeComponent(normalizedFragment)
        let finalDate = hasClock ? parsedDate : calendar.startOfDay(for: parsedDate)

        let lowerOffset = text.distance(from: text.startIndex, to: swiftRange.lowerBound)
        let upperOffset = text.distance(from: text.startIndex, to: swiftRange.upperBound)

        var remaining = text
        remaining.removeSubrange(swiftRange)
        let stripped = remaining.trimmingCharacters(in: trimPunctuation)
        let finalTitle = stripped.isEmpty ? text : stripped

        return TaskInputReading(
            span: lowerOffset..<upperOffset,
            date: finalDate,
            hasClock: hasClock,
            strippedTitle: finalTitle
        )
    }

    /// 把片段中的中文数字钟点（「三点」「十二点」「九点半」「十点十五分」）转为阿拉伯数字
    static func normalizeChineseClock(_ fragment: String) -> String {
        let ns = fragment as NSString
        guard let chineseClockRegex else { return fragment }
        let matches = chineseClockRegex.matches(in: fragment, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return fragment }

        var result = fragment
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let hourRange = Range(match.range(at: 1), in: result) else { continue }
            let hourText = String(result[hourRange])
            guard let hourVal = parseChineseNumber(hourText), hourVal >= 0, hourVal <= 23 else { continue }

            var replacement = "\(hourVal)点"
            if match.range(at: 2).location != NSNotFound {
                replacement += "半"
            } else if match.range(at: 3).location != NSNotFound,
                      let minRange = Range(match.range(at: 3), in: result) {
                let minText = String(result[minRange])
                if let minVal = parseChineseNumber(minText), minVal >= 0, minVal <= 59 {
                    replacement += "\(minVal)分"
                }
            }
            result.replaceSubrange(fullRange, with: replacement)
        }
        return result
    }

    private static func parseChineseNumber(_ text: String) -> Int? {
        let digits: [Character: Int] = [
            "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        if text == "十" { return 10 }
        let chars = Array(text)
        if chars.count == 1, let v = digits[chars[0]] {
            return v
        }
        if chars.count == 2 {
            if chars[0] == "十", let ones = digits[chars[1]] {
                return 10 + ones
            }
            if let tens = digits[chars[0]], chars[1] == "十" {
                return tens * 10
            }
        }
        if chars.count == 3, chars[1] == "十",
           let tens = digits[chars[0]], let ones = digits[chars[2]] {
            return tens * 10 + ones
        }
        return nil
    }
}
