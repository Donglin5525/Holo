//
//  ChineseLunarCalendar.swift
//  Holo
//
//  农历支持：公历 ↔ 农历换算、农历日期定位、农历重复推算（系统 chinese 日历封装）
//
//  系统日历的三条脾气（全范围对拍 1900–2150 实测，写法都是为绕开它们）：
//  1. 构造「不存在的日期」不报错，而是顺延到下一个有效日 → 构造后必须回读核对；
//  2. Calendar.range(of:in:for:) 在新月恰落零点的月份返回空区间 → 月长改用「下一个初一到本月初一」；
//  3. 上述两个月份（1900–2130 年间仅 2057 年八月、2097 年六月）的月末那天回读为「下月初零」，属系统自身矛盾，不做特殊处理。
//

import Foundation

/// 农历日期
nonisolated struct LunarDate: Equatable, Sendable {
    /// 农历年编号 = 该农历年正月初一所在的公历年（农历 2025 年 = 正月初一落在 2025 年的那个农历年）
    let year: Int
    /// 1...12，闰月与正常月同号，由 `isLeapMonth` 区分
    let month: Int
    /// 1...30
    let day: Int
    let isLeapMonth: Bool
}

/// 农历文案风格：中文用「八月初五」，其他语言用数字「8/5」
nonisolated enum LunarTextStyle {
    case chinese
    case numeric

    /// 跟随 App 界面语言
    static var current: LunarTextStyle {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? .chinese : .numeric
    }
}

/// 农历工具（线程安全，纯计算；nonisolated：界面层与非隔离的模型层都能直接调用）
nonisolated enum ChineseLunarCalendar {

    private static let lunar = Calendar(identifier: .chinese)
    /// 「天」的加减与取年一律走显式公历：Calendar.current 可能被用户设成别的历法
    private static let gregorian = Calendar(identifier: .gregorian)

    /// 可选农历年范围
    static let minLunarYear = 1900
    static var maxLunarYear: Int { gregorian.component(.year, from: Date()) + 30 }

    // MARK: - 公历 → 农历

    /// 某公历日期的农历月份数字（1-12，闰月与正常月同号）
    static func lunarMonth(of date: Date) -> Int {
        lunar.dateComponents([.month], from: date).month ?? 1
    }

    /// 某公历日期的农历日数字（1-30）
    static func lunarDay(of date: Date) -> Int {
        lunar.dateComponents([.day], from: date).day ?? 1
    }

    /// 某公历日期对应的农历日期
    static func lunarDate(of date: Date) -> LunarDate {
        let components = lunar.dateComponents([.month, .day], from: date)
        return LunarDate(
            year: lunarYear(containing: date),
            month: components.month ?? 1,
            day: components.day ?? 1,
            isLeapMonth: components.isLeapMonth ?? false)
    }

    /// 某公历日期所属的农历年编号。农历年从正月初一开始，所以公历 1 月与 2 月中旬前的日子属于上一个农历年。
    static func lunarYear(containing date: Date) -> Int {
        let year = gregorian.component(.year, from: date)
        let cycle = lunar.dateComponents([.era, .year], from: date)
        let midYearCycle = lunar.dateComponents([.era, .year], from: midYearDate(year))
        // 公历 6 月 1 日必落在该农历年内；与它同属一个甲子年即属于这一年的农历年，否则属于上一年
        return cycle.era == midYearCycle.era && cycle.year == midYearCycle.year ? year : year - 1
    }

    // MARK: - 农历 → 公历

    /// 该农历年的闰月是几月；全年无闰月返回 nil
    static func leapMonth(inLunarYear year: Int) -> Int? {
        (1...12).first { firstDay(ofLunarMonth: $0, isLeap: true, inLunarYear: year) != nil }
    }

    /// 农历某月的天数（29 或 30）；该年没有这个闰月返回 nil
    static func daysInLunarMonth(year: Int, month: Int, isLeap: Bool) -> Int? {
        guard let first = firstDay(ofLunarMonth: month, isLeap: isLeap, inLunarYear: year) else { return nil }
        return monthLength(fromFirstDay: first)
    }

    /// 农历日期对应的公历日（当天零点）。
    /// `day` 超过该月天数时取该月最后一天（三十遇小月即廿九）；该年没有这个闰月时返回 nil。
    static func date(lunarYear year: Int, month: Int, day: Int, isLeapMonth: Bool) -> Date? {
        guard let first = firstDay(ofLunarMonth: month, isLeap: isLeapMonth, inLunarYear: year),
              let length = monthLength(fromFirstDay: first),
              let date = gregorian.date(byAdding: .day, value: min(max(day, 1), length) - 1, to: first) else {
            return nil
        }
        return gregorian.startOfDay(for: date)
    }

    /// 农历月长 = 下一个农历月初一到本月初一的天数。
    /// 不用 Calendar.range(of:in:for:)：新月恰落在零点的月份（2057 年八月、2097 年六月）它返回空区间。
    private static func monthLength(fromFirstDay first: Date) -> Int? {
        guard let next = lunar.date(byAdding: .month, value: 1, to: first) else { return nil }
        return gregorian.dateComponents([.day], from: first, to: gregorian.startOfDay(for: next)).day
    }

    /// 公历某年 6 月 1 日（取该农历年的甲子位置用；合法入参不会构造失败）
    private static func midYearDate(_ year: Int) -> Date {
        gregorian.date(from: DateComponents(year: year, month: 6, day: 1)) ?? Date(timeIntervalSince1970: 0)
    }

    /// 农历某年某月初一的零点。
    /// 系统日历对「不存在的日期」不会报错，而是顺延到下一个有效日（无闰月的年份构造「闰五月」会落到六月初一），
    /// 所以构造后必须回读核对，对不上即视为该月不存在。
    private static func firstDay(ofLunarMonth month: Int, isLeap: Bool, inLunarYear year: Int) -> Date? {
        guard (1...12).contains(month) else { return nil }
        var components = lunar.dateComponents([.era, .year], from: midYearDate(year))
        components.month = month
        components.day = 1
        components.isLeapMonth = isLeap
        guard let candidate = lunar.date(from: components) else { return nil }
        let first = gregorian.startOfDay(for: candidate)
        let actual = lunar.dateComponents([.month, .day], from: first)
        guard actual.month == month, actual.day == 1, (actual.isLeapMonth ?? false) == isLeap else { return nil }
        return first
    }

    // MARK: - 农历重复推算

    /// 纪念日「过日子的两条规矩」：闰月出生按同号的正常月过；三十遇到小月（只有廿九天）按廿九过。
    /// 所以推算只认「正常月 + 月内合法的日」，永远不落进闰月。
    private static func observedDate(of origin: Date, inLunarYear year: Int) -> Date {
        let originComponents = lunar.dateComponents([.month, .day], from: origin)
        return date(
            lunarYear: year,
            month: originComponents.month ?? 1,
            day: originComponents.day ?? 1,
            isLeapMonth: false) ?? origin
    }

    /// 找到「不早于 reference」、与 origin 农历同月同日的下一个公历日（当天零点）。
    static func nextLunarOccurrence(of origin: Date, onOrAfter reference: Date) -> Date {
        let referenceDay = gregorian.startOfDay(for: reference)
        let year = lunarYear(containing: referenceDay)
        let thisYear = observedDate(of: origin, inLunarYear: year)
        return thisYear >= referenceDay ? thisYear : observedDate(of: origin, inLunarYear: year + 1)
    }

    /// 找到「早于 reference」、与 origin 农历同月同日的最近一个公历日（当天零点；年度周期进度用）。
    static func previousLunarOccurrence(of origin: Date, before reference: Date) -> Date {
        let referenceDay = gregorian.startOfDay(for: reference)
        let year = lunarYear(containing: referenceDay)
        let thisYear = observedDate(of: origin, inLunarYear: year)
        return thisYear < referenceDay ? thisYear : observedDate(of: origin, inLunarYear: year - 1)
    }

    // MARK: - 从文字里认农历日期

    /// 农历日期的文字写法：「农历八月初五」「阴历腊月廿三」「闰四月初一」「农历1990年九月廿一」「农历8月5日」。
    /// 命名捕获组依次是：历法字样、年、闰、月、日、日后缀（日/号）。
    private static let lunarTextPattern = #/(?<marker>农历|阴历)?\s*(?:(?<year>\d{4})\s*年)?\s*(?<leap>闰)?\s*(?<month>正|腊|冬|十[一二]?|[一二三四五六七八九]|1[0-2]|[1-9])\s*月\s*(?<day>初[一二三四五六七八九十]|十[一二三四五六七八九]?|二十|廿[一二三四五六七八九]?|三十|30|20|1[0-9]|[1-9])\s*(?<suffix>日|号)?/#

    /// 从一句话里认出农历日期，认不出（包括一切公历写法）返回 nil。
    /// 没写年份时取参照日所在的农历年；当年这一天已过则取下一个农历年（与公历「10月3号」的既有口径一致）。
    /// 没写年份的闰月日期取离参照日最近的有这个闰月的农历年。
    static func lunarDate(fromText text: String, reference: Date) -> LunarDate? {
        guard let match = text.firstMatch(of: lunarTextPattern) else { return nil }
        let monthText = match.output.month
        let dayText = match.output.day
        let leap = match.output.leap != nil

        // 不带历法字样也没有「闰」时：阿拉伯数字写法（「10月3号」）和带「号」的写法（「八月十五号」）都是公历
        let isMarked = match.output.marker != nil || leap
        let looksGregorian = monthText.rangeOfCharacter(from: .decimalDigits) != nil
            || dayText.rangeOfCharacter(from: .decimalDigits) != nil
            || match.output.suffix == "号"
        if !isMarked, looksGregorian { return nil }

        guard let month = lunarMonthNumber(monthText), let day = lunarDayNumber(dayText) else { return nil }

        let referenceDay = gregorian.startOfDay(for: reference)
        let referenceYear = lunarYear(containing: referenceDay)
        let year: Int
        if let explicitYear = match.output.year.flatMap({ Int($0) }) {
            year = explicitYear
        } else if leap {
            guard let nearby = nearestLunarYear(leapMonth: month, around: referenceYear) else { return nil }
            year = nearby
        } else if let thisYear = date(lunarYear: referenceYear, month: month, day: day, isLeapMonth: false),
                  thisYear < referenceDay {
            year = referenceYear + 1
        } else {
            year = referenceYear
        }

        // 这一年没有所写的闰月即认不出
        guard date(lunarYear: year, month: month, day: day, isLeapMonth: leap) != nil else { return nil }
        return LunarDate(year: year, month: month, day: day, isLeapMonth: leap)
    }

    /// 文本是否在说农历：带「农历/阴历」字样，或写了「闰X月」。
    /// 说的是农历却认不出细节时，调用方不能把它回落成公历解析。
    static func isLunarNotation(_ text: String) -> Bool {
        text.contains("农历") || text.contains("阴历")
            || text.firstRange(of: leapMonthTextPattern) != nil
    }

    private static let leapMonthTextPattern = #/闰\s*(?:正|腊|冬|[一二三四五六七八九十]+|\d{1,2})\s*月/#

    /// 离 `center` 最近、闰月是 `month` 的农历年（前后各找 100 年）；找不到返回 nil
    private static func nearestLunarYear(leapMonth month: Int, around center: Int) -> Int? {
        for offset in 0...100 {
            for year in offset == 0 ? [center] : [center - offset, center + offset] {
                if leapMonth(inLunarYear: year) == month { return year }
            }
        }
        return nil
    }

    private static func lunarMonthNumber(_ text: Substring) -> Int? {
        let names = ["正": 1, "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
                     "十": 10, "十一": 11, "十二": 12, "冬": 11, "腊": 12]
        return names[String(text)] ?? Int(text)
    }

    /// 初五 → 5、十五 → 15、二十 / 廿 → 20、廿一 → 21、三十 → 30；阿拉伯数字原样取值
    private static func lunarDayNumber(_ text: Substring) -> Int? {
        if let number = Int(text) { return (1...30).contains(number) ? number : nil }
        let digits = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10]
        let head = text.first.map(String.init) ?? ""
        let tail = text.last.map { digits[String($0)] ?? nil } ?? nil
        switch head {
        case "初":
            return tail
        case "十", "廿":
            return text.count == 1 ? 10 + (head == "廿" ? 10 : 0) : (head == "廿" ? 20 : 10) + (tail ?? 0)
        case "二":
            return text == "二十" ? 20 : nil
        case "三":
            return text == "三十" ? 30 : nil
        default:
            return nil
        }
    }

    // MARK: - 农历文案

    /// 农历月文案：中文「正月」「八月」「冬月」「腊月」「闰四月」；非中文界面为数字「8」「Leap 4」
    static func lunarMonthText(month: Int, isLeap: Bool, style: LunarTextStyle = .chinese) -> String {
        switch style {
        case .chinese:
            let names = ["正月", "二月", "三月", "四月", "五月", "六月",
                         "七月", "八月", "九月", "十月", "冬月", "腊月"]
            let base = names[(month - 1) % 12]
            return isLeap ? String(localized: "闰\(base)") : String(localized: String.LocalizationValue(base))
        case .numeric:
            return isLeap ? "Leap \(month)" : "\(month)"
        }
    }

    /// 农历日文案：中文 初一 / 初二 / … / 十五 / … / 廿一 / … / 三十；非中文界面为数字
    static func lunarDayText(day: Int, style: LunarTextStyle = .chinese) -> String {
        switch style {
        case .chinese:
            return chineseLunarDayText(day)
        case .numeric:
            return "\(day)"
        }
    }

    private static func chineseLunarDayText(_ day: Int) -> String {
        let digits = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
        switch day {
        case 1...10:
            return String(localized: "初\(digits[day - 1])")
        case 11...19:
            return String(localized: "十\(digits[day - 11])")
        case 20:
            return String(localized: "二十")
        case 21...29:
            return String(localized: "廿\(digits[day - 21])")
        case 30:
            return String(localized: "三十")
        default:
            return "\(day)"
        }
    }

    /// 某公历日期的农历日文案：「八月廿一」；非中文界面为数字「8/21」
    static func lunarDateText(of date: Date, style: LunarTextStyle = .current) -> String {
        lunarDateText(lunarDate(of: date), style: style)
    }

    /// 农历日文案：「八月初五」「闰四月初一」；非中文界面为数字「8/5」「Leap 4/1」
    static func lunarDateText(_ lunarDate: LunarDate, style: LunarTextStyle = .current) -> String {
        switch style {
        case .chinese:
            return lunarMonthText(month: lunarDate.month, isLeap: lunarDate.isLeapMonth)
                + lunarDayText(day: lunarDate.day)
        case .numeric:
            return lunarMonthText(month: lunarDate.month, isLeap: lunarDate.isLeapMonth, style: style)
                + "/" + lunarDayText(day: lunarDate.day, style: style)
        }
    }
}
