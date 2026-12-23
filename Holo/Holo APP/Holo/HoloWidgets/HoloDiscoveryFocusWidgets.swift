//
//  HoloDiscoveryFocusWidgets.swift
//  HoloWidgets
//
//  P1 高价值补充组件（纸匣仪轨 · 严格跟随系统浅/深色）：
//  1. HoloDailyInsightWidget（一个发现 · M）：跨模块规律 + 换一条 + 隐私模糊 + 追问 Holo；
//  2. HoloLifeHeatmapWidget（生活热力图 · S/M）：70 日雾蓝活跃矩阵 + 连续记录天数；
//  3. HoloFocusWidget（专注一键启动 · S/M）：月相线性微图 + 今日已专注分钟 + 25m/45m/10m 物理按键。
//

import AppIntents
import SwiftUI
import WidgetKit

// MARK: - 1. 一个发现（AI 跨模块洞察）

struct HoloDailyInsightWidget: Widget {
    let kind = HoloWidgetKind.dailyInsight.rawValue

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: HoloInsightConfigIntent.self,
            provider: HoloDailyInsightProvider()
        ) { entry in
            HoloDailyInsightView(entry: entry)
        }
        .configurationDisplayName("一个发现")
        .description("每天带回一条跨模块生活规律，支持换一条与隐私脱敏。")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

private struct HoloInsightDisplayValue {
    let item: HoloWidgetInsightItem?
    let hideSensitive: Bool
}

private struct HoloDailyInsightProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloInsightDisplayValue> {
        HoloWidgetEntry(
            date: Date(),
            value: HoloInsightDisplayValue(item: HoloWidgetInsightPoolSnapshot.sample().items.first, hideSensitive: false),
            entitlement: .plusPreview()
        )
    }

    func snapshot(for configuration: HoloInsightConfigIntent, in context: Context) async -> HoloWidgetEntry<HoloInsightDisplayValue> {
        let item = HoloWidgetSnapshotStore().resolvedInsightItem() ?? HoloWidgetInsightPoolSnapshot.sample().items.first
        return HoloWidgetEntry(
            date: Date(),
            value: HoloInsightDisplayValue(item: item, hideSensitive: configuration.hideSensitiveContent),
            entitlement: widgetEntitlement(for: context)
        )
    }

    func timeline(for configuration: HoloInsightConfigIntent, in context: Context) async -> Timeline<HoloWidgetEntry<HoloInsightDisplayValue>> {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        let item = entitlement.isPlusActive ? store.resolvedInsightItem(on: now) : nil
        let entry = HoloWidgetEntry(
            date: now,
            value: HoloInsightDisplayValue(item: item, hideSensitive: configuration.hideSensitiveContent),
            entitlement: entitlement
        )
        return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 60 * 2)))
    }
}

private struct HoloDailyInsightView: View {
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloInsightDisplayValue>

    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
    private var aiTint: Color { HoloWidgetBrand.ai(for: colorScheme) }

    var body: some View {
        Group {
            if entry.entitlement.isPlusActive {
                if let item = entry.value.item {
                    insightCard(item)
                } else {
                    emptyInsight
                }
            } else {
                HoloLockedWidgetView()
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    private func insightCard(_ item: HoloWidgetInsightItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5.5) {
                HoloWidgetSignalDot(color: item.isWarning ? HoloWidgetBrand.warning(for: colorScheme) : aiTint)
                Text("一个发现 · \(item.tag)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
                    .lineLimit(1)
                Spacer()
                Button(intent: HoloInsightShuffleIntent()) {
                    Text("换一条")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(HoloWidgetBrand.inset(for: colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(HoloWidgetBrand.hairline(for: colorScheme), lineWidth: 0.6)
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 4)

            if entry.value.hideSensitive {
                Text("已开启隐私模式，点开 Holo 查看本条发现详情。")
                    .font(HoloWidgetTypography.serif(14, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .lineSpacing(3)
            } else {
                Link(destination: item.detailDeepLink) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(item.title)
                            .font(HoloWidgetTypography.serif(14.5, weight: .bold))
                            .foregroundStyle(textPrimary)
                            .lineLimit(2)

                        if let comp = item.comparison {
                            comparisonRow(
                                label: comp.primaryLabel,
                                ratio: comp.primaryRatio,
                                value: comp.primaryValueText,
                                fill: HoloWidgetBrand.success(for: colorScheme)
                            )
                            comparisonRow(
                                label: comp.secondaryLabel,
                                ratio: comp.secondaryRatio,
                                value: comp.secondaryValueText,
                                fill: HoloWidgetBrand.warning(for: colorScheme)
                            )
                        } else {
                            Text(item.body)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(textSecondary)
                                .lineLimit(2)
                                .lineSpacing(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Spacer(minLength: 4)

            HStack {
                Text(item.metaText)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(textTertiary)
                    .lineLimit(1)
                Spacer()
                Link(destination: item.askHoloDeepLink) {
                    Text("追问 Holo")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(HoloWidgetBrand.inset(for: colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(HoloWidgetBrand.keyBorder(for: colorScheme), lineWidth: 0.6)
                        )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func comparisonRow(label: String, ratio: Double, value: String, fill: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(textSecondary)
                .frame(width: 48, alignment: .leading)
                .lineLimit(1)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(HoloWidgetBrand.progressTrack(for: colorScheme))
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(fill)
                        .frame(width: max(4, geo.size.width * min(1, max(0, ratio))))
                }
            }
            .frame(height: 5.5)
            Text(value)
                .font(.system(size: 10, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(textPrimary)
                .frame(width: 42, alignment: .trailing)
                .lineLimit(1)
        }
    }

    private var emptyInsight: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5.5) {
                HoloWidgetSignalDot(color: aiTint)
                Text("一个发现")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
            Text("记录积累几天后，这里会出现只属于你的生活规律。")
                .font(HoloWidgetTypography.serif(14.5, weight: .bold))
                .foregroundStyle(textPrimary)
                .lineSpacing(3)
            Spacer(minLength: 0)
            Text("打开记忆长廊 →")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(HoloWidgetBrand.primary(for: colorScheme))
        }
        .padding(16)
        .widgetURL(URL(string: "holo://memory?focus=insights")!)
    }
}

// MARK: - 2. 生活热力图（雾蓝 70 日活跃方格阵）

struct HoloLifeHeatmapWidget: Widget {
    let kind = HoloWidgetKind.memoryGallery.rawValue

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: HoloMemoryConfigIntent.self,
            provider: HoloLifeHeatmapProvider()
        ) { entry in
            HoloLifeHeatmapView(entry: entry)
        }
        .configurationDisplayName("生活热力图")
        .description("把每天的记账、习惯与想法汇成一片雾蓝记录墙，也可切换「历史上的今天」。")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

private struct HoloMemoryDisplayValue {
    let snapshot: HoloWidgetMemorySnapshot
    let style: HoloMemoryWidgetStyle
    let hideSensitive: Bool
}

private struct HoloLifeHeatmapProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloMemoryDisplayValue> {
        HoloWidgetEntry(
            date: Date(),
            value: HoloMemoryDisplayValue(snapshot: .sample(), style: .heatmap, hideSensitive: false),
            entitlement: .plusPreview()
        )
    }

    func snapshot(for configuration: HoloMemoryConfigIntent, in context: Context) async -> HoloWidgetEntry<HoloMemoryDisplayValue> {
        let snap = context.isPreview ? .sample() : (HoloWidgetSnapshotStore().readMemory() ?? .sample())
        return HoloWidgetEntry(
            date: Date(),
            value: HoloMemoryDisplayValue(snapshot: snap, style: configuration.style, hideSensitive: configuration.hideSensitiveContent),
            entitlement: widgetEntitlement(for: context)
        )
    }

    func timeline(for configuration: HoloMemoryConfigIntent, in context: Context) async -> Timeline<HoloWidgetEntry<HoloMemoryDisplayValue>> {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        let snap = entitlement.isPlusActive ? (store.readMemory() ?? .empty(date: now)) : .empty(date: now)
        let entry = HoloWidgetEntry(
            date: now,
            value: HoloMemoryDisplayValue(snapshot: snap, style: configuration.style, hideSensitive: configuration.hideSensitiveContent),
            entitlement: entitlement
        )
        return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 60 * 2)))
    }
}

private struct HoloLifeHeatmapView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloMemoryDisplayValue>

    private var snap: HoloWidgetMemorySnapshot { entry.value.snapshot }
    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
    private var accentBlue: Color { HoloWidgetBrand.sleepBar(for: colorScheme, isToday: false) }

    var body: some View {
        Group {
            if entry.entitlement.isPlusActive {
                if family == .systemMedium && entry.value.style == .onThisDay, let otd = snap.onThisDay {
                    Link(destination: otd.deepLink) { onThisDayMedium(otd) }
                } else {
                    Link(destination: URL(string: "holo://memory")!) {
                        family == .systemSmall ? AnyView(heatmapSmall) : AnyView(heatmapMedium)
                    }
                }
            } else {
                HoloLockedWidgetView()
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    private var heatmapSmall: some View {
        let levels = Array(snap.heatmapLevels.suffix(70))
        let padded = levels.count < 70 ? Array(repeating: 0, count: 70 - levels.count) + levels : levels
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                HoloWidgetSignalDot(color: accentBlue)
                Text("生活热力")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Spacer()
                Text("70日")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }

            Spacer(minLength: 4)

            VStack(spacing: 3.5) {
                ForEach(0..<7, id: \.self) { row in
                    HStack(spacing: 3.5) {
                        ForEach(0..<10, id: \.self) { col in
                            let lv = padded[row * 10 + col]
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(HoloWidgetBrand.heatmap(level: lv, colorScheme: colorScheme))
                                .frame(maxWidth: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            HStack {
                Text("连续 \(snap.streakDays) 天")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(textPrimary)
                Spacer()
                Text("本月 \(snap.monthRecordCount)")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }
        }
        .padding(14)
    }

    private var heatmapMedium: some View {
        let levels = Array(snap.heatmapLevels.suffix(80))
        let padded = levels.count < 80 ? Array(repeating: 0, count: 80 - levels.count) + levels : levels
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    HoloWidgetSignalDot(color: accentBlue)
                    Text("生活热力")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                }
                Spacer(minLength: 0)
                Text("\(snap.streakDays)")
                    .font(HoloWidgetTypography.serif(36, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(textPrimary)
                Text("天连续记录")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(textSecondary)
                Spacer(minLength: 0)
                Text("本月共 \(snap.monthRecordCount) 条")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }
            .frame(width: 96, alignment: .leading)

            HoloWidgetHairline(colorScheme: colorScheme, vertical: true)

            VStack(spacing: 4) {
                ForEach(0..<5, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(0..<16, id: \.self) { col in
                            let lv = padded[row * 16 + col]
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(HoloWidgetBrand.heatmap(level: lv, colorScheme: colorScheme))
                                .frame(maxWidth: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func onThisDayMedium(_ otd: HoloWidgetOnThisDaySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5.5) {
                HoloWidgetSignalDot(color: HoloWidgetBrand.primary(for: colorScheme))
                Text(otd.labelText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Spacer()
                Text(otd.dateText)
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }
            Spacer(minLength: 0)
            Text(entry.value.hideSensitive ? "已隐藏回忆正文，点开 Holo 查看那一天。" : otd.excerpt)
                .font(HoloWidgetTypography.serif(14, weight: .medium))
                .foregroundStyle(textPrimary)
                .lineSpacing(3.5)
                .lineLimit(3)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if let tag = otd.milestoneText {
                    Text(tag)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(textSecondary)
                }
                Spacer()
                Text("回看那一天 →")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(HoloWidgetBrand.primary(for: colorScheme))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

// MARK: - 3. 专注一键启动（月相微图 + 预设物理按键，免费开放）

struct HoloFocusWidget: Widget {
    let kind = HoloWidgetKind.focus.rawValue

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HoloFocusProvider()) { entry in
            HoloFocusWidgetView(entry: entry)
        }
        .configurationDisplayName("专注一键启动")
        .description("从桌面一键开启 25m / 45m / 10m 专注并唤起灵动岛。")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

private struct HoloFocusProvider: TimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloWidgetFocusSnapshot> {
        HoloWidgetEntry(date: Date(), value: .sample(), entitlement: .plusPreview())
    }

    func getSnapshot(in context: Context, completion: @escaping (HoloWidgetEntry<HoloWidgetFocusSnapshot>) -> Void) {
        let value = context.isPreview ? .sample() : (HoloWidgetSnapshotStore().readFocus() ?? .sample())
        completion(HoloWidgetEntry(date: Date(), value: value, entitlement: .plusPreview()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HoloWidgetEntry<HoloWidgetFocusSnapshot>>) -> Void) {
        let now = Date()
        let value = HoloWidgetSnapshotStore().readFocus() ?? .empty(date: now)
        let entry = HoloWidgetEntry(date: now, value: value, entitlement: .plusPreview())
        completion(Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30))))
    }
}

private struct HoloFocusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloWidgetFocusSnapshot>

    private var snap: HoloWidgetFocusSnapshot { entry.value }
    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
    private var primaryTint: Color { HoloWidgetBrand.primary(for: colorScheme) }
    private var successTint: Color { HoloWidgetBrand.success(for: colorScheme) }

    var body: some View {
        Group {
            if family == .systemMedium {
                focusMedium
            } else {
                focusSmall
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    private var focusSmall: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                HoloWidgetSignalDot(color: snap.isRunning ? successTint : HoloWidgetBrand.info(for: colorScheme))
                Text("专注")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Spacer()
                Text(snap.isRunning ? "进行中" : "\(snap.todayMinutes)m")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                moonGlyph(size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(snap.activeLabel ?? "25m")
                        .font(HoloWidgetTypography.serif(22, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(snap.isRunning ? "灵动岛已开启" : "月相 · 静默计时")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(textSecondary)
                }
            }

            Spacer(minLength: 0)

            Link(destination: URL(string: snap.isRunning ? "holo://focus" : "holo://focus?minutes=25")!) {
                HoloWidgetTactileKey(style: snap.isRunning ? .success : .primary, colorScheme: colorScheme) {
                    Text(snap.isRunning ? "查看当前专注" : "开始 25m")
                        .font(.system(size: 12, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                }
            }
        }
        .padding(14)
    }

    private var focusMedium: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    HoloWidgetSignalDot(color: snap.isRunning ? successTint : HoloWidgetBrand.info(for: colorScheme))
                    Text("今日专注")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                }
                Spacer(minLength: 0)
                HStack(spacing: 9) {
                    moonGlyph(size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(snap.todayMinutes)")
                                .font(HoloWidgetTypography.serif(26, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(textPrimary)
                            Text("分")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(textTertiary)
                        }
                        Text(snap.isRunning ? (snap.activeLabel ?? "计时中") : "\(snap.completedSessionsToday) 段完成")
                            .font(.system(size: 9.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(textSecondary)
                    }
                }
                Spacer(minLength: 0)
                Text("一键唤起灵动岛")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(textTertiary)
            }
            .frame(width: 138, alignment: .leading)

            HoloWidgetHairline(colorScheme: colorScheme, vertical: true)

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("常用预设")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                    Spacer()
                    Text("静默启动")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(textTertiary)
                }
                Link(destination: URL(string: "holo://focus?minutes=45")!) {
                    HoloWidgetTactileKey(style: .primary, colorScheme: colorScheme) {
                        HStack {
                            Text("深度工作")
                            Spacer()
                            Text("45m").monospacedDigit()
                        }
                        .font(.system(size: 11.5, weight: .bold))
                        .padding(.horizontal, 12)
                        .frame(height: 31)
                    }
                }
                HStack(spacing: 6) {
                    Link(destination: URL(string: "holo://focus?minutes=25")!) {
                        HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme) {
                            Text("阅读 25m")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                        }
                    }
                    Link(destination: URL(string: "holo://focus?minutes=10")!) {
                        HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme) {
                            Text("放空 10m")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func moonGlyph(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .stroke(style: StrokeStyle(lineWidth: 1.0, dash: [2.5, 2.5]))
                .foregroundStyle(textTertiary)
                .frame(width: size, height: size)
            Circle()
                .trim(from: 0, to: 0.5)
                .fill(textPrimary)
                .rotationEffect(.degrees(-90))
                .frame(width: size * 0.84, height: size * 0.84)
            Circle()
                .fill(primaryTint)
                .frame(width: 4.5, height: 4.5)
                .offset(y: -size * 0.45)
        }
        .frame(width: size, height: size)
    }
}
