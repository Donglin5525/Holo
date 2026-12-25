//
//  AnniversaryCardView.swift
//  Holo
//
//  纪念日列表：纸本语言（与详情页同源）。
//  Hero = 一条墨线 + 衬线大数字；列表行 = 无卡片、发丝线分隔；整页唯一橙色在最近一条的周期进度点与年轮圈。
//  图标 / 主题色字段仍保留（编辑页、分享海报使用），列表不再展示。
//

import SwiftUI

// MARK: - 共用格式

private enum AnniversaryListFormat {
    static let monthDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    static let fullDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.setLocalizedDateFormatFromTemplate("yMMMd")
        return f
    }()

    static let monthDayWeekday: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        return f
    }()

    /// 「59 岁」/「已 3 周年」/「第 4 个周年」；非每年重复返回 nil
    static func ageText(_ a: Anniversary, upcoming: Bool) -> String? {
        guard a.repeatYearly else { return nil }
        let n = upcoming ? a.anniversaryNumber + 1 : a.anniversaryNumber
        guard n > 0 else { return nil }
        if a.anniversaryType == .birthday { return String(localized: "\(n) 岁") }
        return upcoming ? String(localized: "第 \(n) 个周年") : String(localized: "已 \(n) 周年")
    }
}

// MARK: - 列表行

struct AnniversaryCardView: View {

    let anniversary: Anniversary
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(anniversary.title)
                            .font(.holoEditorialSerif(size: 17))
                            .foregroundColor(.holoToolText)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if anniversary.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(.holoToolTextSecondary)
                        }
                        ringDots
                    }
                    Text(infoLine)
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                VStack(alignment: .trailing, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(String(anniversary.displayDays))   // 先转字符串：避免千分位
                            .font(.holoHeroNumber(size: 28))
                            .monospacedDigit()
                            .foregroundColor(.holoToolText)
                        Text("天")
                            .font(.system(size: 11))
                            .foregroundColor(.holoToolTextSecondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Text(directionLabel)
                        .font(.system(size: 10.5))
                        .tracking(1)
                        .foregroundColor(.holoToolTextSecondary)
                }
            }
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.holoToolBorder).frame(height: 0.5)
            }
        }
        .buttonStyle(PlainButtonStyle())
    }

    // MARK: 年轮小点（最近至多 5 圈：实心=已写，空心=未写）

    @ViewBuilder
    private var ringDots: some View {
        let total = min(anniversary.repeatYearly ? anniversary.anniversaryNumber : 0, 5)
        let written = Set(AnniversaryRingStore.shared.rings(for: anniversary.id).map { Int($0.cycleIndex) })
        if total > 0, !written.isEmpty {   // 一圈都没写过就不画，避免满排空心点
            let last = anniversary.anniversaryNumber
            HStack(spacing: 3) {
                ForEach(0..<total, id: \.self) { offset in
                    let cycle = last - total + 1 + offset
                    Circle()
                        .strokeBorder(written.contains(cycle) ? Color.holoPrimary : Color.holoToolBorder, lineWidth: 1)
                        .background(Circle().fill(written.contains(cycle) ? Color.holoPrimary : Color.clear))
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.leading, 2)
        }
    }

    private var directionLabel: String {
        switch anniversary.displayMode {
        case .countdown(let days): return days == 0 ? String(localized: "就是今天") : String(localized: "还有")
        case .elapsed: return String(localized: "已过")
        }
    }

    /// 非农历为空串，拼出来的文字与改动前逐字一致
    private var lunarPrefix: String {
        anniversary.lunarPrimaryText.map { "\($0) · " } ?? ""
    }

    private var infoLine: String {
        if anniversary.repeatYearly {
            let upcoming = anniversary.displayMode.isCountdown
            let date = AnniversaryListFormat.monthDay.string(from: anniversary.nextOccurrenceDate())
            if let age = AnniversaryListFormat.ageText(anniversary, upcoming: upcoming) {
                return lunarPrefix + "\(date) · \(age)"
            }
            return lunarPrefix + date
        }
        return lunarPrefix + AnniversaryListFormat.fullDate.string(from: anniversary.date)
    }
}

// MARK: - Hero（列表首屏）

/// 一条墨线 + 衬线大数字。最近的未来日；当天变为「就是今天 + 周年数」。
struct AnniversaryHeroCard: View {

    let anniversary: Anniversary
    let onTap: () -> Void

    private var isToday: Bool { anniversary.isToday }
    private var cycle: Int? { anniversary.currentCycleIndex() }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 0) {
                Text(isToday ? String(localized: "就是今天") : String(localized: "下一个"))
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(2.2)
                    .foregroundColor(.holoToolTextSecondary)

                Text(anniversary.title)
                    .font(.holoEditorialSerif(size: 20))
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)
                    .padding(.top, 6)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(bigNumber)
                        .font(.holoHeroNumber(size: 76))
                        .monospacedDigit()
                        .foregroundColor(.holoToolText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    if !unit.isEmpty {
                        Text(unit)
                            .font(.system(size: 16, weight: .medium))
                            .tracking(2)
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }
                .padding(.top, 6)

                Text(metaLine)
                    .font(.system(size: 12.5))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.top, 4)

                if !isToday, let progress = anniversary.yearlyCycleProgress {
                    cycleLine(progress)
                        .padding(.top, 16)
                }

                if let quote = latestQuote {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(quote.label)
                            .font(.system(size: 11))
                            .tracking(1.5)
                            .foregroundColor(.holoToolTextSecondary)
                        Text(quote.text)
                            .font(.holoEditorialSerif(size: 14))
                            .lineSpacing(5)
                            .foregroundColor(.holoToolText)
                            .lineLimit(2)
                    }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color.holoToolBorder).frame(width: 2)
                    }
                    .padding(.top, 14)
                }

                if isToday, cycle != nil {
                    Text("写下今年这一圈 ›")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.holoToolText)
                        .padding(.bottom, 2)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(Color.holoToolText).frame(height: 1)
                        }
                        .padding(.top, 14)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 18)
            .padding(.bottom, 20)
            .overlay(alignment: .top) {
                Rectangle().fill(Color.holoToolText).frame(height: 1)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.holoToolBorder).frame(height: 0.5)
            }
            .overlay(alignment: .topTrailing) {
                if isToday, cycle != nil {
                    AnniversaryRingMark(progress: 1, lineWidth: 3)
                        .frame(width: 54, height: 54)
                        .padding(.top, 18)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    // MARK: 周期进度线（全页唯一橙色）

    private func cycleLine(_ progress: Double) -> some View {
        GeometryReader { geo in
            let x = geo.size.width * progress
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.holoToolBorder).frame(height: 1)
                Rectangle().fill(Color.holoPrimary).frame(width: x, height: 3)
                Circle().fill(Color.holoPrimary).frame(width: 7, height: 7).offset(x: x - 3.5)
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 7)
    }

    // MARK: 文案

    private var bigNumber: String {
        if isToday {
            if anniversary.repeatYearly, let cycle { return String(cycle) }
            return String(localized: "今天")
        }
        return String(anniversary.displayDays)
    }

    private var unit: String {
        if isToday {
            guard anniversary.repeatYearly, cycle != nil else { return "" }
            return anniversary.anniversaryType == .birthday ? String(localized: "岁") : String(localized: "周年")
        }
        return String(localized: "天后")
    }

    /// 首屏卡农历前缀：与列表行同页同写法（「农历八月初五 · 9月15日 周二 · 第 36 个周年」）；非农历为空串
    private var lunarPrefix: String {
        anniversary.lunarPrimaryText.map { "\($0) · " } ?? ""
    }

    private var metaLine: String {
        let base = anniversary.repeatYearly ? anniversary.nextOccurrenceDate() : anniversary.date
        let date = AnniversaryListFormat.monthDayWeekday.string(from: base)
        if isToday {
            let total = String(anniversary.totalDaysSinceStart)
            return lunarPrefix + (anniversary.totalDaysSinceStart > 0 ? "\(date) · " + String(localized: "第 \(total) 天") : date)
        }
        if let age = AnniversaryListFormat.ageText(anniversary, upcoming: true) {
            return lunarPrefix + "\(date) · \(age)"
        }
        return lunarPrefix + date
    }

    // MARK: 摘一句写过的话（当天取去年的，平时取最近一圈）

    private struct Quote { let label: String; let text: String }

    private var latestQuote: Quote? {
        guard anniversary.repeatYearly else { return nil }
        let rings = AnniversaryRingStore.shared.rings(for: anniversary.id)
            .filter { $0.cycleIndex >= 1 && !$0.text.isEmpty }
        let limit = isToday ? (cycle ?? Int.max) : Int.max
        guard let ring = rings.last(where: { Int($0.cycleIndex) < limit }) else { return nil }
        let year = String(Calendar.current.component(.year, from: anniversary.date) + Int(ring.cycleIndex))
        let label: String
        if isToday, let cycle, Int(ring.cycleIndex) == cycle - 1 {
            label = String(localized: "去年今天你写的话 · \(year)")
        } else {
            label = String(localized: "上次你写的话 · \(year)")
        }
        return Quote(label: label, text: ring.text)
    }
}
