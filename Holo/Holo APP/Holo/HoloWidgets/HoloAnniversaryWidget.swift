//
//  HoloAnniversaryWidget.swift
//  HoloWidgets
//
//  纪念日倒数 · 纸本高审美版（去圆体/去庆祝 emoji、M 单条稀疏态居中修复、锁屏补全跳转链接）
//

import AppIntents
import SwiftUI
import WidgetKit

struct HoloAnniversaryWidget: Widget {
    let kind = HoloWidgetKind.anniversary.rawValue

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: HoloAnniversaryConfigIntent.self,
            provider: HoloAnniversaryProvider()
        ) { entry in
            HoloAnniversaryWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "纪念日倒数"))
        .description(String(localized: "重要的日子，提前看见它走来；长按编辑可固定显示某一个纪念日。"))
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
        .contentMarginsDisabled()
    }
}

private struct HoloAnniversaryProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloWidgetAnniversarySnapshot> {
        HoloWidgetEntry(date: Date(), value: .sample(), entitlement: .plusPreview())
    }

    func snapshot(for configuration: HoloAnniversaryConfigIntent, in context: Context) async -> HoloWidgetEntry<HoloWidgetAnniversarySnapshot> {
        HoloWidgetEntry(
            date: Date(),
            value: prioritized(.sample(), selectedID: configuration.selectedAnniversary?.id),
            entitlement: widgetEntitlement(for: context)
        )
    }

    func timeline(for configuration: HoloAnniversaryConfigIntent, in context: Context) async -> Timeline<HoloWidgetEntry<HoloWidgetAnniversarySnapshot>> {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        let raw = entitlement.isPlusActive ? (store.readAnniversary() ?? .empty(date: now)) : .empty(date: now)
        let snapshot = prioritized(raw, selectedID: configuration.selectedAnniversary?.id)
        let entry = HoloWidgetEntry(date: now, value: snapshot, entitlement: entitlement)
        return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 60 * 6)))
    }

    private func prioritized(_ snapshot: HoloWidgetAnniversarySnapshot, selectedID: String?) -> HoloWidgetAnniversarySnapshot {
        guard let selectedID,
              let idx = snapshot.items.firstIndex(where: { $0.id.uuidString == selectedID }),
              idx > 0 else {
            return snapshot
        }
        var reordered = snapshot.items
        let chosen = reordered.remove(at: idx)
        reordered.insert(chosen, at: 0)
        return HoloWidgetAnniversarySnapshot(items: reordered, updatedAt: snapshot.updatedAt)
    }
}

private struct HoloAnniversaryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloWidgetAnniversarySnapshot>

    private var items: [HoloWidgetAnniversaryItem] { entry.value.items }
    private let anniversariesURL = URL(string: "holo://anniversaries")!

    var body: some View {
        Group {
            if entry.entitlement.isPlusActive {
                switch family {
                #if os(iOS)
                case .accessoryCircular:
                    accessoryCircular
                        .containerBackground(for: .widget) { Color.clear }
                case .accessoryRectangular:
                    accessoryRectangular
                        .containerBackground(for: .widget) { Color.clear }
                #endif
                default:
                    Link(destination: anniversariesURL) {
                        if items.isEmpty {
                            emptyState
                        } else if family == .systemSmall {
                            smallCard
                        } else if family == .systemLarge {
                            largeCard
                        } else {
                            mediumCard
                        }
                    }
                    .holoWidgetBackground(colorScheme: colorScheme)
                }
            } else {
                HoloLockedWidgetView()
                    .holoLockedWidgetBackground(family: family, colorScheme: colorScheme)
            }
        }
    }

    // MARK: - Small

    private var smallCard: some View {
        let main = items[0]
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                HoloWidgetSignalDot(color: primaryTint)
                Text(main.subtitleText ?? String(localized: "重要日子"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
                    .lineLimit(1)
                Spacer()
                Text(main.shortDateText ?? "")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }

            Spacer(minLength: 0)

            if main.isToday {
                Text(String(localized: "就是今天"))
                    .font(HoloWidgetTypography.serif(22, weight: .bold))
                    .foregroundStyle(primaryTint)
                    .minimumScaleFactor(0.7)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(main.displayDays)")
                        .font(HoloWidgetTypography.serif(44, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(primaryTint)
                        .minimumScaleFactor(0.55)
                    Text(main.days > 0 ? String(localized: "天后") : String(localized: "天"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(textSecondary)
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 2) {
                Text(main.title)
                    .font(HoloWidgetTypography.serif(13, weight: .bold))
                    .foregroundStyle(textPrimary)
                    .lineLimit(1)
                Text(lunarDateLine(main) ?? main.dateText)
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(14)
    }

    // MARK: - Medium（单条稀疏态全宽展示，多条态左右分栏）

    @ViewBuilder
    private var mediumCard: some View {
        let main = items[0]
        let upcoming = Array(items.dropFirst().prefix(2))

        if upcoming.isEmpty {
            // 稀疏单条态：铺满整卡，绝不出现右半边空白与孤立竖线
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "重要日子倒数"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                    Text(main.title)
                        .font(HoloWidgetTypography.serif(19, weight: .bold))
                        .foregroundStyle(textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text((lunarDateLine(main) ?? main.dateText) + (main.subtitleText.map { " · \($0)" } ?? ""))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    if main.isToday {
                        Text(String(localized: "就是今天"))
                            .font(HoloWidgetTypography.serif(22, weight: .bold))
                            .foregroundStyle(primaryTint)
                    } else {
                        Text("\(main.displayDays)")
                            .font(.system(size: 44, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(primaryTint)
                            .minimumScaleFactor(0.6)
                        Text(main.days > 0 ? String(localized: "天后到来") : String(localized: "天已过"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(textSecondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        } else {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(String(localized: "下一个重要日子"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(textSecondary)

                    Spacer(minLength: 0)

                    Text(main.title)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    if main.isToday {
                        Text(String(localized: "就是今天"))
                            .font(HoloWidgetTypography.serif(22, weight: .bold))
                            .foregroundStyle(primaryTint)
                            .padding(.top, 2)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(main.displayDays)")
                                .font(.system(size: 36, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(primaryTint)
                                .minimumScaleFactor(0.6)
                            Text(main.days > 0 ? String(localized: "天后") : String(localized: "天"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(textSecondary)
                        }
                    }

                    Spacer(minLength: 0)

                    // 多条态左列是窄位：农历条目让掉周年数，只留「农历八月初五 · 9.15」
                    Text(lunarDateLine(main) ?? (main.dateText + (main.subtitleText.map { " · \($0)" } ?? "")))
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(textTertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HoloWidgetHairline(colorScheme: colorScheme, vertical: true)

                VStack(spacing: 0) {
                    ForEach(Array(upcoming.enumerated()), id: \.element.id) { idx, next in
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(next.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(textPrimary)
                                    .lineLimit(1)
                                Text(next.isToday ? String(localized: "就是今天") : (next.lunarDateText ?? next.dateText))
                                    .font(.system(size: 10, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(textTertiary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text(next.isToday ? String(localized: "今") : "\(next.displayDays)")
                                    .font(.system(size: 16, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(textPrimary)
                                if !next.isToday {
                                    Text(String(localized: "天"))
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(textSecondary)
                                }
                            }
                        }
                        .frame(maxHeight: .infinity)
                        if idx < upcoming.count - 1 {
                            HoloWidgetHairline(colorScheme: colorScheme)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(16)
        }
    }

    // MARK: - Large

    private var largeCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(localized: "纪念日"))
                    .font(HoloWidgetTypography.serif(16, weight: .bold))
                    .foregroundStyle(textPrimary)
                Spacer()
                Text(String(localized: "\(items.count) 个近期日子"))
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }
            .padding(.bottom, 10)

            HoloWidgetHairline(colorScheme: colorScheme)

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    timelineRow(item, highlighted: index == 0)
                        .padding(.vertical, 12)
                    if index < items.count - 1 {
                        HoloWidgetHairline(colorScheme: colorScheme)
                    }
                }
            }

            Spacer(minLength: 0)

            HoloWidgetHairline(colorScheme: colorScheme)
            Text(String(localized: "记下值得等待的日期，让时间更有刻度。"))
                .font(HoloWidgetTypography.serif(11, weight: .medium))
                .foregroundStyle(textTertiary)
                .padding(.top, 9)
        }
        .padding(16)
    }

    private func timelineRow(_ item: HoloWidgetAnniversaryItem, highlighted: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(spacing: 1) {
                Text(item.monthText)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(highlighted ? Color.white.opacity(0.9) : textSecondary)
                Text(item.dayText)
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(highlighted ? Color.white : textPrimary)
            }
            .frame(width: 42, height: 42)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(highlighted ? primaryTint : HoloWidgetBrand.inset(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(highlighted ? Color.clear : HoloWidgetBrand.hairline(for: colorScheme), lineWidth: 0.5)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(textPrimary)
                    .lineLimit(1)
                Text(largeDetailLine(item))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                if item.isToday {
                    Text(String(localized: "就是今天"))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(primaryTint)
                } else {
                    Text("\(item.displayDays)")
                        .font(.system(size: 17, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(highlighted ? primaryTint : textPrimary)
                    Text(item.days > 0 ? String(localized: "天") : String(localized: "天·累计"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(textSecondary)
                }
            }
        }
    }

    // MARK: - 锁屏配件（补全 widgetURL 直达纪念日页）

    private var accessoryCircular: some View {
        let main = items.first
        return ZStack {
            if let main, let progress = main.cycleProgress, !main.isToday {
                Circle()
                    .trim(from: 0, to: max(progress, 0.03))
                    .stroke(Color.white.opacity(0.95), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(3)
            }
            if let main {
                VStack(spacing: 0) {
                    if main.isToday {
                        Text(String(localized: "今天"))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                    } else {
                        Text("\(main.displayDays)")
                            .font(.system(size: 17, weight: .bold))
                            .monospacedDigit()
                            .foregroundColor(.white)
                            .minimumScaleFactor(0.5)
                        Text(main.days > 0 ? String(localized: "天后") : String(localized: "天"))
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundColor(.white.opacity(0.75))
                    }
                }
            } else {
                Image(systemName: "calendar")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(anniversariesURL)
        .widgetAccentable()
    }

    private var accessoryRectangular: some View {
        Group {
            if let main = items.first {
                VStack(alignment: .leading, spacing: 2) {
                    Text(main.title)
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                    Text(main.isToday
                         ? String(localized: "就是今天 · \(main.lunarDateText ?? main.dateText)")
                         : String(localized: "还有 \(main.displayDays) 天 · \(main.lunarDateText ?? main.dateText)"))
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.82))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(String(localized: "还没有纪念日"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.8))
            }
        }
        .widgetURL(anniversariesURL)
        .widgetAccentable()
    }

    // MARK: 日期行（农历条目主显农历；窄位按「去星期 → 去周年数」的顺序让位，非农历原样）

    /// 宽位：「农历八月初五 · 9.15」（先去掉星期）；非农历为 nil，调用处回落 dateText
    private func lunarDateLine(_ item: HoloWidgetAnniversaryItem) -> String? {
        guard let lunar = item.lunarDateText else { return nil }
        return [lunar, item.shortDateText].compactMap { $0 }.joined(separator: " · ")
    }

    /// 大尺寸行第二行：「农历八月初五 · 第 3 个周年」；没有周年数时接公历短日期
    private func largeDetailLine(_ item: HoloWidgetAnniversaryItem) -> String {
        guard let lunar = item.lunarDateText else { return item.subtitleText ?? item.dateText }
        return [lunar, item.subtitleText ?? item.shortDateText].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: 空态

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("纪念日")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(textSecondary)
            Spacer(minLength: 0)
            Text(String(localized: "还没有纪念日"))
                .font(HoloWidgetTypography.serif(family == .systemSmall ? 14 : 16, weight: .bold))
                .foregroundStyle(textPrimary)
            if family != .systemSmall {
                Text(String(localized: "在 Holo 记下一个值得倒数的日子"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
            Text("去添加 →")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(primaryTint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(family == .systemSmall ? 14 : 16)
    }

    private var primaryTint: Color { HoloWidgetBrand.primary(for: colorScheme) }
    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
}
