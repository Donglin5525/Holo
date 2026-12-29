//
//  FinanceFactMoney.swift
//  Holo
//
//  财务事实金额的精确货币运算底座（2026-12-27 财务可信度专项）。
//  原则：金额全程 Decimal；只在「落最小货币单位」这一处统一舍入（ bankers 舍入到分），
//  汇总前不再逐层舍入，避免累计误差；不同币种不得相加。
//

import Foundation

nonisolated enum FinanceFactMoney {
    /// 账本默认币种（Transaction 实体没有币种字段，全部流水同一币种）
    static let defaultCurrency = "CNY"

    /// 统一舍入：两位小数、银行家舍入（与分期尾差分配同口径，不系统性偏高）
    static let roundingHandler = NSDecimalNumberHandler(
        roundingMode: .bankers,
        scale: 2,
        raiseOnExactness: false,
        raiseOnOverflow: false,
        raiseOnUnderflow: false,
        raiseOnDivideByZero: false
    )

    /// 落到分；NaN / 无穷（数据损坏）按 0 处理并视为异常金额，由对账不变量暴露
    static func rounded(_ value: Decimal) -> Decimal {
        guard isWellFormed(value) else { return 0 }
        return NSDecimalNumber(decimal: value).rounding(accordingToBehavior: roundingHandler).decimalValue
    }

    /// 按指定小数位做银行家舍入（出口核验用来判断「37.7 是不是 37.68 取一位小数」）
    static func rounded(_ value: Decimal, scale: Int) -> Decimal {
        guard isWellFormed(value) else { return 0 }
        let handler = NSDecimalNumberHandler(
            roundingMode: .bankers,
            scale: Int16(max(0, min(8, scale))),
            raiseOnExactness: false,
            raiseOnOverflow: false,
            raiseOnUnderflow: false,
            raiseOnDivideByZero: false
        )
        return NSDecimalNumber(decimal: value).rounding(accordingToBehavior: handler).decimalValue
    }

    static func isWellFormed(_ value: Decimal) -> Bool {
        let number = NSDecimalNumber(decimal: value).doubleValue
        return !number.isNaN && number.isFinite
    }

    /// 整数不带小数位，其余保留实际小数位：979.57 → "979.57"，1000 → "1000"，316.5 → "316.5"
    static func plain(_ value: Decimal) -> String {
        let rounded = rounded(value)
        let integer = NSDecimalNumber(decimal: rounded).rounding(accordingToBehavior: integerHandler)
        if integer == NSDecimalNumber(decimal: rounded) {
            return integer.stringValue
        }
        return NSDecimalNumber(decimal: rounded).stringValue
    }

    /// 既有行金额样式：始终两位小数、不分组（282.6 → "282.60"，316 → "316.00"）
    static func fixed2(_ value: Decimal) -> String {
        let text = NSDecimalNumber(decimal: rounded(value)).stringValue
        guard let dot = text.firstIndex(of: ".") else { return text + ".00" }
        let fraction = text[text.index(after: dot)...]
        if fraction.count == 1 { return text + "0" }
        return text
    }

    /// 主角数字既有样式：保留到分，整数保持干净（282.6 → "282.60"，283 → "283"）
    static func compact2(_ value: Decimal) -> String {
        let text = fixed2(value)
        return text.hasSuffix(".00") ? String(text.dropLast(3)) : text
    }

    /// 千分位展示：2322.57 → "2,322.57"
    static func grouped(_ value: Decimal) -> String {
        let text = plain(value)
        guard let dot = text.firstIndex(of: ".") else { return groupDigits(text) }
        return groupDigits(String(text[..<dot])) + text[dot...]
    }

    private static let integerHandler = NSDecimalNumberHandler(
        roundingMode: .bankers,
        scale: 0,
        raiseOnExactness: false,
        raiseOnOverflow: false,
        raiseOnUnderflow: false,
        raiseOnDivideByZero: false
    )

    private static func groupDigits(_ digits: String) -> String {
        var negative = false
        var body = Substring(digits)
        if body.hasPrefix("-") {
            negative = true
            body = body.dropFirst()
        }
        var out = ""
        var count = 0
        for ch in body.reversed() {
            out.insert(ch, at: out.startIndex)
            count += 1
            if count % 3 == 0, count < body.count {
                out.insert(",", at: out.startIndex)
            }
        }
        return (negative ? "-" : "") + out
    }
}
