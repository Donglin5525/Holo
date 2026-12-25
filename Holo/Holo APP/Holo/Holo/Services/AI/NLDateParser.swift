//
//  NLDateParser.swift
//  Holo
//
//  中文自然语言日期解析器
//  将"明天下午3点"、"下周一上午10点"等表达解析为 Date
//

import Foundation

/// 中文自然语言日期解析器
nonisolated enum NLDateParser {

    // MARK: - Public API

    /// 解析日期文本为 Date
    /// - 优先尝试标准格式（yyyy-MM-dd, yyyy-MM-dd HH:mm）
    /// - 回退到中文自然语言解析
    static func parse(_ text: String, referenceDate: Date = Date()) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        if let date = parseStandardFormat(trimmed) { return date }
        return parseChineseNL(trimmed, referenceDate: referenceDate)
    }

    /// 文本是否包含具体时间（时/分）
    /// - 中文格式: "14点45分"、"下午3点半"
    /// - 标准格式: "2026-05-16 14:45"（包含 HH:mm 部分）
    static func containsTimeComponent(_ text: String) -> Bool {
        if extractHourMinute(text) != nil { return true }
        if defaultHourMinute(for: text) != nil { return true }
        // 标准格式 yyyy-MM-dd HH:mm 包含时间部分
        let pattern = #"^\d{4}-\d{2}-\d{2}\s+\d{1,2}:\d{2}$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// 文本里是否有用户报出的具体钟点（「10点」「21:30」）
    /// 区别于「今晚/晚上」等时段词的默认映射时刻——时段词未来下限的豁免判定用
    static func hasExplicitClock(_ text: String) -> Bool {
        extractHourMinute(text) != nil
    }

    // MARK: - Standard Format

    /// 标准格式解析器全部静态缓存：本解析器在卡片渲染路径被逐帧调用
    /// （TransactionChatCard.relativeDateText / AnniversaryChatCardData.displayDate），
    /// 历史上每次 parse 现建 3 个格式化器（DateFormatter 单个即毫秒级），
    /// 是消息列表首次布局与重绘的隐性主线程开销。
    /// 两个 DateFormatter 各绑定一种固定格式、初始化后不再改写 dateFormat，
    /// 无跨线程改写竞态（iOS 7+ NSDateFormatter 并发解析线程安全）。
    private static let standardDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static let standardDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private nonisolated(unsafe) static let isoFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private nonisolated(unsafe) static let isoPlainFormatter = ISO8601DateFormatter()

    private static func parseStandardFormat(_ text: String) -> Date? {
        if let date = standardDateTimeFormatter.date(from: text) { return date }
        if let date = standardDayFormatter.date(from: text) { return date }

        // ISO 8601（LLM 按提示词可能返回，如 2026-08-16T21:00:00+08:00）
        if let date = isoFractionalFormatter.date(from: text) { return date }
        return isoPlainFormatter.date(from: text)
    }

    // MARK: - Chinese Natural Language

    private static func parseChineseNL(_ text: String, referenceDate: Date) -> Date? {
        let calendar = Calendar.current

        guard let targetDay = resolveDay(text, referenceDate: referenceDate, calendar: calendar) else {
            // 无日期关键词，检查是否有纯时间表达（"下午3点" → 今天）
            guard let (hour, minute) = extractHourMinute(text) else { return nil }
            var components = calendar.dateComponents([.year, .month, .day], from: referenceDate)
            components.hour = hour
            components.minute = minute
            return calendar.date(from: components)
        }

        var components = calendar.dateComponents([.year, .month, .day], from: targetDay)

        if let (hour, minute) = extractHourMinute(text) {
            components.hour = hour
            components.minute = minute
        } else if let (hour, minute) = defaultHourMinute(for: text) {
            components.hour = hour
            components.minute = minute
        }

        return calendar.date(from: components)
    }

    // MARK: - Day Resolution

    private static func resolveDay(_ text: String, referenceDate: Date, calendar: Calendar) -> Date? {
        let startOfToday = calendar.startOfDay(for: referenceDate)

        // 相对日期（长词优先，避免"大后天"被"后天"抢先匹配）
        let relativeDays: [(keyword: String, offset: Int)] = [
            ("大后天", 3), ("后天", 2), ("明天", 1), ("明日", 1),
            ("今天", 0), ("今日", 0),
            ("昨天", -1), ("昨日", -1)
        ]
        for (keyword, offset) in relativeDays {
            if text.contains(keyword) {
                return calendar.date(byAdding: .day, value: offset, to: startOfToday)
            }
        }

        // 今晚/明晚/今早/明早 → 日期偏移 + 时间留给时间解析
        if text.contains("今晚") { return startOfToday }
        if text.contains("明晚") { return calendar.date(byAdding: .day, value: 1, to: startOfToday) }
        if text.contains("今早") { return startOfToday }
        if text.contains("明早") { return calendar.date(byAdding: .day, value: 1, to: startOfToday) }

        // 绝对日期（「9月20日」「2026年9月20日」「10月3号」）
        if let absolute = resolveAbsoluteDay(text, referenceDate: referenceDate, calendar: calendar) {
            return absolute
        }

        // 星期（长词优先）
        let weekdayMap: [(keyword: String, weekday: Int)] = [
            ("星期一", 2), ("周一", 2),
            ("星期二", 3), ("周二", 3),
            ("星期三", 4), ("周三", 4),
            ("星期四", 5), ("周四", 5),
            ("星期五", 6), ("周五", 6),
            ("星期六", 7), ("周六", 7),
            ("星期日", 1), ("周日", 1), ("星期天", 1), ("周天", 1)
        ]

        for (keyword, targetWeekday) in weekdayMap {
            if text.contains("下" + keyword) {
                return advanceToWeekday(targetWeekday, nextWeek: true, referenceDate: referenceDate, calendar: calendar)
            }
            if text.contains("这" + keyword) || text.contains(keyword) {
                return advanceToWeekday(targetWeekday, nextWeek: false, referenceDate: referenceDate, calendar: calendar)
            }
        }

        return nil
    }

    private static func advanceToWeekday(
        _ targetWeekday: Int,
        nextWeek: Bool,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date {
        let startOfToday = calendar.startOfDay(for: referenceDate)
        let currentWeekday = calendar.component(.weekday, from: referenceDate)

        var offset = (targetWeekday - currentWeekday + 7) % 7

        if nextWeek {
            // "下周X" → 至少跨一周
            if offset == 0 { offset = 7 }
        } else {
            // "周X" / "这周X" → 最近未来，但今天是同一天则保持
            // offset == 0 表示今天，保持不变
        }

        return calendar.date(byAdding: .day, value: offset, to: startOfToday)!
    }

    /// 解析「M月d日」「yyyy年M月d日」绝对日期
    /// 无年份时取未来最近的一个：本年该日期已过去则进位下一年（过期截止日期无意义）
    private static func resolveAbsoluteDay(_ text: String, referenceDate: Date, calendar: Calendar) -> Date? {
        let pattern = "(?:(\\d{2,4})\\s*年)?\\s*(\\d{1,2})\\s*月\\s*(\\d{1,2})\\s*[日号]"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }

        func captureGroup(_ index: Int) -> Int? {
            guard let range = Range(match.range(at: index), in: text) else { return nil }
            return Int(String(text[range]))
        }

        let referenceComponents = calendar.dateComponents([.year], from: referenceDate)
        let year = captureGroup(1) ?? referenceComponents.year
        guard let month = captureGroup(2), let day = captureGroup(3),
              (1...12).contains(month), (1...31).contains(day) else { return nil }

        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day

        // Calendar 对非法组合（如 2 月 30 日）会进位产出错误日期，回读校验拦截
        guard let candidate = calendar.date(from: components),
              calendar.component(.month, from: candidate) == month,
              calendar.component(.day, from: candidate) == day else {
            return nil
        }

        // 无显式年份且已是过去日期 → 滚到下一年（「1月5日」在 9 月说指来年 1 月）
        if match.range(at: 1).location == NSNotFound,
           candidate < calendar.startOfDay(for: referenceDate),
           let nextYear = calendar.date(byAdding: .year, value: 1, to: candidate) {
            return nextYear
        }
        return candidate
    }

    // MARK: - Time Extraction

    // 两位分钟允许省略「分」，但保留钟点之后的任务数量，如「8点 50个俯卧撑」。
    static let pointClockPattern = #"(?<!\d)(\d{1,2})\s*点(?:\s*(\d{1,2})\s*分(?!钟)|\s*(\d{2})(?!\d|[.．]\d|\s*(?:[个次份件张条页元块杯瓶秒%％]|公里|小时|分钟))|\s*(半))?"#
    static let colonClockPattern = #"(?<!\d)(\d{1,2})\s*[:：]\s*(\d{2})(?!\d)"#

    /// 从文本提取时分，支持「8点50」「8点50分」「8点半」与「08:50」。
    private static func extractHourMinute(_ text: String) -> (hour: Int, minute: Int)? {
        // 先试 HH:mm 数字冒号写法（LLM 常回 "明天 09:00" 这类格式）
        if let colonTime = extractColonTime(text) {
            return colonTime
        }

        guard let regex = try? NSRegularExpression(pattern: pointClockPattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }

        guard let hourRange = Range(match.range(at: 1), in: text),
              let rawHour = Int(String(text[hourRange])) else { return nil }

        let minuteRange = Range(match.range(at: 2), in: text) ?? Range(match.range(at: 3), in: text)
        let minute = minuteRange.flatMap { Int(text[$0]) } ?? (match.range(at: 4).location == NSNotFound ? 0 : 30)

        let adjustedHour = applyPeriodAdjustment(text, hour: rawHour)

        guard adjustedHour >= 0 && adjustedHour <= 23, minute >= 0, minute <= 59 else { return nil }
        return (adjustedHour, minute)
    }

    /// 提取冒号形式的时分（含下午/晚上等时段词调整）。
    private static func extractColonTime(_ text: String) -> (hour: Int, minute: Int)? {
        guard let regex = try? NSRegularExpression(pattern: colonClockPattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let hourRange = Range(match.range(at: 1), in: text),
              let minuteRange = Range(match.range(at: 2), in: text),
              let rawHour = Int(String(text[hourRange])),
              let minute = Int(String(text[minuteRange])) else {
            return nil
        }
        let adjustedHour = applyPeriodAdjustment(text, hour: rawHour)
        guard adjustedHour >= 0 && adjustedHour <= 23, minute >= 0 && minute <= 59 else { return nil }
        return (adjustedHour, minute)
    }

    /// 将口语中的「今天凌晨 12:20 / 今天凌晨 2 点」规范化为未来时刻（仅用于任务/提醒等未来意图）：
    /// - 兜底修正上游误算的「凌晨/午夜/半夜 12 点 → 00:xx」
    /// - 若落在当天 00:00–05:59 且已早于参考时刻，则顺延至次日凌晨
    /// 含过去日期词（昨天/昨日/前天/大前天）时原样返回，不影响补录/查询场景。
    static func adjustEarlyMorningFutureRollover(
        date: Date,
        originalInput: String?,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        guard let input = originalInput?.trimmingCharacters(in: .whitespacesAndNewlines),
              !input.isEmpty else {
            return date
        }
        let earlyMorningTokens = ["凌晨", "午夜", "半夜"]
        guard earlyMorningTokens.contains(where: { input.contains($0) }) else {
            return date
        }
        let pastDayTokens = ["昨天", "昨日", "前天", "大前天"]
        guard !pastDayTokens.contains(where: { input.contains($0) }) else {
            return date
        }

        var adjusted = date
        // 步骤 A：兜底修正上游把「凌晨 12:20」算成中午 12:20 的情况
        if input.range(of: #"(?:凌晨|午夜|半夜)\s*12"#, options: .regularExpression) != nil,
           calendar.component(.hour, from: adjusted) == 12 {
            var comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: adjusted)
            comps.hour = 0
            if let fixed = calendar.date(from: comps) {
                adjusted = fixed
            }
        }

        // 步骤 B：口语「今天凌晨」在傍晚/夜间说出时，若落在当天 00:00–05:59 且已过去，顺延至次日
        let hour = calendar.component(.hour, from: adjusted)
        if adjusted <= referenceDate,
           calendar.isDate(adjusted, inSameDayAs: referenceDate),
           (0...5).contains(hour),
           let nextDay = calendar.date(byAdding: .day, value: 1, to: adjusted) {
            return nextDay
        }
        return adjusted
    }

    /// 根据时段关键词调整小时数
    private static func applyPeriodAdjustment(_ text: String, hour: Int) -> Int {
        // 凌晨 / 午夜: 12 点 → 0 点；0-5 → 不调整
        if text.contains("凌晨") || text.contains("午夜") {
            if hour == 12 { return 0 }
            return hour
        }

        // 半夜 / 深夜: 12 点 → 0 点；8-11 点 → 20-23 点；其余保持
        if text.contains("半夜") || text.contains("深夜") {
            if hour == 12 { return 0 }
            if hour >= 8 && hour <= 11 { return hour + 12 }
            return hour
        }

        // 上午/早上/今早: → 不调整
        if text.contains("上午") || text.contains("早上") || text.contains("今早") { return hour }

        // 中午: → 不调整（12点就是中午）
        if text.contains("中午") { return hour }

        // 下午/傍晚/晚上/今晚/明晚 等: +12 if hour < 12
        if text.contains("下午") || text.contains("傍晚") ||
           text.contains("晚上") || text.contains("夜晚") || text.contains("夜里") ||
           text.contains("今晚") || text.contains("明晚") || text.contains("昨晚") {
            return hour < 12 ? hour + 12 : hour
        }

        // 无时段: "3点" → 默认下午（任务场景中更合理）
        if hour >= 1 && hour <= 6 { return hour + 12 }

        return hour
    }

    private static func defaultHourMinute(for text: String) -> (hour: Int, minute: Int)? {
        if text.contains("早上") || text.contains("上午") || text.contains("今早") || text.contains("明早") {
            return (9, 0)
        }
        if text.contains("中午") {
            return (12, 0)
        }
        if text.contains("下午") {
            return (15, 0)
        }
        if text.contains("傍晚") || text.contains("晚上") || text.contains("夜晚") ||
            text.contains("今晚") || text.contains("明晚") {
            return (20, 0)
        }
        if text.contains("半夜") || text.contains("深夜") {
            return (23, 0)
        }
        return nil
    }
}
