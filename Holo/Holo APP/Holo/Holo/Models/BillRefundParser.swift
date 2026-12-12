//
//  BillRefundParser.swift
//  Holo
//
//  账单导入的退款识别（2026-12-02）：
//  - 微信：原消费行状态写着「已退款(¥50.00)」→ 导入原消费，并自动补一笔关联退款（支出 100、退款 50、实际 50）
//  - 支付宝：退款是单独一行（状态「退款成功」，商品常带「退款-」前缀）→ 导入时按「交易对方+商品名」
//    配对到同一份账单里的原消费，配上就关联，配不上才跳过并提示
//  - 「已全额退款」/ 纯「退款」状态仍整行跳过（实际支出为 0）
//

import Foundation

/// 支付宝退款行（被状态规则跳过前先留底，导入末尾与原消费配对）
struct BillRefundCandidate: Equatable {
    let counterparty: String
    let product: String
    let amount: Decimal
    /// 退款行自己的时间；解析不出时为 nil（配上后沿用原消费日期）
    let date: Date?
}

enum BillRefundParser {

    /// 「已退款(¥50.00)」「部分退款（￥1,200）」→ 50 / 1200；全额退款、纯「退款」、无金额 → nil
    static func partialRefundAmount(status: String) -> Decimal? {
        let pattern = "退款\\s*[（(]\\s*[¥￥]?\\s*([0-9][0-9,]*(?:\\.[0-9]+)?)\\s*[）)]"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(status.startIndex..., in: status)
        guard let match = regex.firstMatch(in: status, range: range),
              let numberRange = Range(match.range(at: 1), in: status) else { return nil }
        let text = status[numberRange].replacingOccurrences(of: ",", with: "")
        guard let value = Decimal(string: text), value > 0 else { return nil }
        return value
    }

    /// 支付宝退款行的商品名常带「退款-」前缀，配对时剥掉
    static func strippedProduct(_ product: String) -> String {
        let trimmed = product.trimmingCharacters(in: .whitespaces)
        for prefix in ["退款-", "退款－", "退款：", "退款:", "退款 "] where trimmed.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    /// 原消费 ↔ 退款行的配对键
    static func pairingKey(counterparty: String, product: String) -> String {
        "\(counterparty.trimmingCharacters(in: .whitespaces))|\(strippedProduct(product))"
    }

    /// 金额文本（含 ¥、千分位、全角括号）→ 正数 Decimal
    static func parseAmount(_ raw: String) -> Decimal? {
        let cleaned = raw
            .replacingOccurrences(of: "¥", with: "").replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "（", with: "").replacingOccurrences(of: "）", with: "")
            .replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "-", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Decimal(string: cleaned), value > 0 else { return nil }
        return value
    }

    /// 从一行被跳过的「退款成功」行里取出配对所需信息；缺对方/金额则不收
    static func candidate(row: [String], mapping: FieldMapping, date: Date?) -> BillRefundCandidate? {
        func cell(_ index: Int?) -> String {
            guard let index, row.indices.contains(index) else { return "" }
            return row[index]
        }
        guard let amount = parseAmount(cell(mapping.amountIndex)) else { return nil }
        let counterparty = cell(mapping.counterpartyIndex)
        let product = cell(mapping.merchantIndex)
        guard !counterparty.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return BillRefundCandidate(counterparty: counterparty, product: strippedProduct(product), amount: amount, date: date)
    }
}
