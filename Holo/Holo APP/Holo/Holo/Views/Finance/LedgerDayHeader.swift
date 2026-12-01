//
//  LedgerDayHeader.swift
//  Holo
//
//  账本流水日期头（2026-11-30 财务首页 v2）：
//  左「28 日 · 周六」13pt semibold · 右「−¥531.00」（支出，次要墨）与「+¥X」（收入，绿）并列；底部强发丝线。（比例细线已去掉：与周条小柱重复，显得杂）
//

import SwiftUI

struct LedgerDayHeader: View {
    let date: Date
    let dayExpense: Decimal
    let dayIncome: Decimal

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "d 日 · EEE"
        return f
    }()

    private func money(_ value: Decimal) -> String {
        NumberFormatter.currency.string(from: value as NSDecimalNumber) ?? "¥0.00"
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Text(verbatim: Self.dayFormatter.string(from: date))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 0)

                if dayExpense > 0 {
                    totalLabel("−\(money(dayExpense))", color: .holoToolTextSecondary)
                }
                if dayIncome > 0 {
                    totalLabel("+\(money(dayIncome))", color: .holoSuccess)
                }
            }
            .frame(minHeight: 20)

            // 强发丝线（比行间发丝线重一档）
            Rectangle()
                .fill(Color.holoToolTextSecondary.opacity(0.35))
                .frame(height: 0.5)
                .accessibilityHidden(true)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .combine)
    }

    private func totalLabel(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
    }
}
