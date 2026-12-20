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
    var onPreviousDay: (() -> Void)? = nil
    var onNextDay: (() -> Void)? = nil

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
            HStack(spacing: 8) {
                if let onPreviousDay {
                    Button(action: onPreviousDay) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .holoHover()
                    #if os(macOS)
                    .help(String(localized: "前一天 (⌘[)"))
                    .keyboardShortcut("[", modifiers: .command)
                    #else
                    .help(String(localized: "前一天"))
                    #endif
                    .accessibilityLabel(String(localized: "前一天"))
                }

                Text(verbatim: Self.dayFormatter.string(from: date))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)

                if let onNextDay {
                    Button(action: onNextDay) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .holoHover()
                    #if os(macOS)
                    .help(String(localized: "后一天 (⌘])"))
                    .keyboardShortcut("]", modifiers: .command)
                    #else
                    .help(String(localized: "后一天"))
                    #endif
                    .accessibilityLabel(String(localized: "后一天"))
                }

                Spacer(minLength: 0)

                if dayExpense > 0 {
                    totalLabel("−\(money(dayExpense))", color: .holoToolTextSecondary)
                } else if dayExpense < 0 {
                    totalLabel(String(localized: "退 \(money(-dayExpense))"), color: .holoSuccess)
                }
                if dayIncome > 0 {
                    totalLabel("+\(money(dayIncome))", color: .holoSuccess)
                }
            }
            .frame(minHeight: 22)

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
