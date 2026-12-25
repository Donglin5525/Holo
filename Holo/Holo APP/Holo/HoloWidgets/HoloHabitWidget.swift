//
//  HoloHabitWidget.swift
//  HoloWidgets
//
//  今日习惯 · 纸本高审美版（无套卡细线分层、34pt 打卡大热区、跨天自动重算）
//

import AppIntents
import SwiftUI
import WidgetKit

struct HoloHabitWidget: Widget {
    let kind = HoloWidgetKind.habit.rawValue

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: HoloHabitListConfigIntent.self,
            provider: HoloHabitProvider()
        ) { entry in
            HoloHabitWidgetView(entry: entry)
        }
        .configurationDisplayName("今日习惯")
        .description("今天的习惯完成度；长按「编辑小组件」可自选要展示的习惯。")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
        .contentMarginsDisabled()
    }
}

private struct HoloHabitDisplayValue {
    let snapshot: HoloWidgetHabitSnapshot
    let displayHabits: [HoloWidgetHabitItem]

    static func resolve(snapshot: HoloWidgetHabitSnapshot, selected: [HoloHabitEntity]?) -> HoloHabitDisplayValue {
        guard let selected, !selected.isEmpty else {
            return HoloHabitDisplayValue(snapshot: snapshot, displayHabits: snapshot.habits)
        }
        let pool = snapshot.availableHabits
        let picked = selected.compactMap { entity in
            pool.first(where: { $0.id.uuidString == entity.id })
        }
        return HoloHabitDisplayValue(
            snapshot: snapshot,
            displayHabits: picked.isEmpty ? snapshot.habits : picked
        )
    }
}

private struct HoloHabitProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloHabitDisplayValue> {
        HoloWidgetEntry(date: Date(), value: .resolve(snapshot: .sample(), selected: nil), entitlement: .plusPreview())
    }

    func snapshot(for configuration: HoloHabitListConfigIntent, in context: Context) async -> HoloWidgetEntry<HoloHabitDisplayValue> {
        let store = HoloWidgetSnapshotStore()
        let snapshot = context.isPreview ? .sample() : (store.readHabit() ?? .sample())
        return HoloWidgetEntry(
            date: Date(),
            value: .resolve(snapshot: snapshot, selected: configuration.selectedHabits),
            entitlement: widgetEntitlement(for: context)
        )
    }

    func timeline(for configuration: HoloHabitListConfigIntent, in context: Context) async -> Timeline<HoloWidgetEntry<HoloHabitDisplayValue>> {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        guard entitlement.isPlusActive else {
            let entry = HoloWidgetEntry(
                date: now,
                value: HoloHabitDisplayValue.resolve(snapshot: HoloWidgetHabitSnapshot.empty(date: now), selected: nil),
                entitlement: entitlement
            )
            return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30)))
        }
        let snapshot = await MainActor.run {
            HoloWidgetDataStore.shared.freshHabitSnapshot(now: now, store: store)
        }
        let entry = HoloWidgetEntry(
            date: now,
            value: HoloHabitDisplayValue.resolve(snapshot: snapshot, selected: configuration.selectedHabits),
            entitlement: entitlement
        )
        return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30)))
    }
}

private struct HoloHabitWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloHabitDisplayValue>

    private var value: HoloWidgetHabitSnapshot { entry.value.snapshot }
    private var displayHabitsList: [HoloWidgetHabitItem] { entry.value.displayHabits }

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
                    Group {
                        if value.totalToday == 0 {
                            Link(destination: habitsURL) { emptyState }
                        } else if family == .systemSmall {
                            Link(destination: habitsURL) { habitSmall }
                        } else if family == .systemLarge {
                            habitLarge
                        } else {
                            habitMedium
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

    private var habitsURL: URL { URL(string: "holo://habits")! }

    // MARK: Small

    private var habitSmall: some View {
        let ratio = totalToday > 0 ? Double(completedToday) / Double(totalToday) : 0
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                HoloWidgetSignalDot(color: value.remainingCount == 0 && totalToday > 0 ? successTint : primaryTint)
                Text("今日习惯")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Spacer()
                Text("\(Int((ratio * 100).rounded()))%")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }

            Spacer(minLength: 0)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(completedToday)")
                    .font(HoloWidgetTypography.serif(44, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(completedToday)))
                    .foregroundStyle(value.remainingCount == 0 && totalToday > 0 ? successTint : textPrimary)
                    .minimumScaleFactor(0.65)
                Text("/ \(totalToday) 项")
                    .font(.system(size: 12.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 5) {
                HoloWidgetPrecisionRuler(
                    progress: ratio,
                    markerFraction: nil,
                    fillColor: value.remainingCount == 0 ? successTint : primaryTint,
                    markerLabel: nil,
                    colorScheme: colorScheme,
                    trackHeight: 5.5
                )
                .frame(height: 15)

                Text(remainingText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(value.remainingCount == 0 ? successTint : primaryTint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(14)
    }

    // MARK: Medium（对齐原型 Part 2：左环 + 竖细线 + 右 3 习惯无套卡行）

    private var habitMedium: some View {
        HStack(spacing: 14) {
            Link(destination: habitsURL) {
                VStack(spacing: 8) {
                    ZStack {
                        HoloWidgetRingGauge(
                            progress: totalToday > 0 ? Double(completedToday) / Double(totalToday) : 0,
                            lineWidth: 6,
                            trackColor: trackTint,
                            progressColor: primaryTint
                        )
                        VStack(spacing: 1) {
                            Text("\(completedToday)/\(totalToday)")
                                .font(.system(size: 17, weight: .bold))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: Double(completedToday)))
                                .foregroundStyle(textPrimary)
                                .minimumScaleFactor(0.65)
                            Text("今日习惯")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(textSecondary)
                        }
                    }
                    .frame(width: 78, height: 78)

                    Text(remainingText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(value.remainingCount == 0 ? successTint : primaryTint)
                }
            }
            .frame(width: 90)

            HoloWidgetHairline(colorScheme: colorScheme, vertical: true)

            VStack(spacing: 0) {
                let displayHabits = Array(displayHabitsList.prefix(3))
                ForEach(Array(displayHabits.enumerated()), id: \.element.id) { idx, habit in
                    habitRow(habit, showStreak: false, dotCount: 5)
                    if idx < displayHabits.count - 1 {
                        Spacer(minLength: 0)
                        HoloWidgetHairline(colorScheme: colorScheme)
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(16)
    }

    // MARK: Large（5 习惯 × 7 天点阵，纸本无套卡细线分隔）

    private var habitLarge: some View {
        VStack(alignment: .leading, spacing: 0) {
            Link(destination: habitsURL) {
                HStack(alignment: .firstTextBaseline) {
                    Text("今日习惯")
                        .font(HoloWidgetTypography.serif(16, weight: .bold))
                        .foregroundStyle(textPrimary)
                    Text("\(completedToday)/\(totalToday)")
                        .font(.system(size: 14, weight: .bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(completedToday)))
                        .foregroundStyle(primaryTint)
                        .padding(.leading, 4)
                    Spacer()
                    if !value.longestStreakText.isEmpty {
                        Text("最长连续 \(value.longestStreakText)")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(textSecondary)
                    }
                }
            }
            .padding(.bottom, 10)

            HoloWidgetHairline(colorScheme: colorScheme)

            VStack(spacing: 0) {
                let displayHabits = Array(displayHabitsList.prefix(5))
                ForEach(Array(displayHabits.enumerated()), id: \.element.id) { idx, habit in
                    habitRow(habit, showStreak: true, dotCount: 7)
                        .frame(maxHeight: .infinity)
                    if idx < displayHabits.count - 1 {
                        HoloWidgetHairline(colorScheme: colorScheme)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(16)
    }

    // MARK: 行零件（按习惯类型匹配动作：打卡 / 直接 +1 / 输数量）

    private func habitRow(_ habit: HoloWidgetHabitItem, showStreak: Bool, dotCount: Int) -> some View {
        HStack(spacing: 6) {
            Link(destination: habit.detailDeepLink) {
                HStack(spacing: 8) {
                    Text(habit.name)
                        .font(.system(size: family == .systemLarge ? 13.5 : 12.5, weight: .medium))
                        .foregroundStyle(textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if !habit.weekPattern.isEmpty {
                        let tail = Array(habit.weekPattern.suffix(dotCount))
                        HStack(spacing: 4) {
                            ForEach(Array(tail.enumerated()), id: \.offset) { offset, done in
                                let isLast = offset == tail.count - 1
                                Circle()
                                    .fill(done ? primaryTint : trackTint)
                                    .frame(width: 6, height: 6)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(isLast ? primaryTint : .clear, lineWidth: 1.1)
                                            .padding(-2)
                                    )
                            }
                        }
                    }

                    if showStreak && !habit.streakText.isEmpty {
                        Text(habit.streakText)
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(textTertiary)
                            .frame(minWidth: 28, alignment: .trailing)
                    }
                }
                .contentShape(Rectangle())
            }

            habitRowAction(habit)
        }
    }

    @ViewBuilder
    private func habitRowAction(_ habit: HoloWidgetHabitItem) -> some View {
        if habit.supportsQuickIncrement {
            Button(intent: HoloHabitIncrementIntent(habitID: habit.id.uuidString)) {
                HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme, cornerRadius: 7) {
                    Text("+1")
                        .font(.system(size: 10.5, weight: .bold))
                        .monospacedDigit()
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if habit.prefersNumericSheet {
            let valueLabel: String = {
                guard let v = habit.todayValue, v > 0 else { return String(localized: "记数") }
                let formatted = v.truncatingRemainder(dividingBy: 1) == 0
                    ? String(format: "%.0f", v)
                    : String(format: "%.1f", v)
                return formatted
            }()
            Link(destination: habit.recordDeepLink) {
                HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme, cornerRadius: 7) {
                    Text(valueLabel)
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
        } else {
            // 34×34pt 隐形点击热区，视觉圆圈 20pt，防误触跳进 App
            Button(intent: HoloHabitToggleIntent(habitID: habit.id.uuidString)) {
                ZStack {
                    if habit.isCompletedToday {
                        Circle()
                            .fill(primaryTint)
                            .frame(width: 20, height: 20)
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color.white)
                    } else {
                        Circle()
                            .strokeBorder(textTertiary, lineWidth: 1.5)
                            .frame(width: 20, height: 20)
                    }
                }
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, -7)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("今日习惯")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(textSecondary)
            Spacer(minLength: 0)
            Text("还没有进行中的习惯")
                .font(HoloWidgetTypography.serif(family == .systemSmall ? 14 : 16, weight: .bold))
                .foregroundStyle(textPrimary)
            if family != .systemSmall {
                Text("在 Holo 建立你的第一个日常节律")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
            Text("去建立 →")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(primaryTint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(family == .systemSmall ? 14 : 16)
    }

    private var completedToday: Int { value.completedToday }
    private var totalToday: Int { value.totalToday }

    // MARK: - 锁屏配件

    private var accessoryCircular: some View {
        let progress = totalToday > 0 ? Double(completedToday) / Double(totalToday) : 0
        return ZStack {
            Circle()
                .stroke(Color.white.opacity(0.22), lineWidth: 3.5)
                .padding(2)
            Circle()
                .trim(from: 0, to: max(progress, 0.04))
                .stroke(Color.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(2)
            VStack(spacing: 0) {
                Text("\(completedToday)/\(totalToday)")
                    .font(.system(size: 13.5, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(completedToday)))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                Text(String(localized: "习惯"))
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .widgetURL(habitsURL)
        .widgetAccentable()
    }

    private var accessoryRectangular: some View {
        let nextHabit = displayHabitsList.first(where: { !$0.isCompletedToday })
        return VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "习惯 · \(completedToday)/\(totalToday)"))
                .font(.system(size: 11.5, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
            if let nextHabit {
                Text(String(localized: "下一项：\(nextHabit.name)"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            } else {
                Text(totalToday == 0 ? String(localized: "在 Holo 建立第一个习惯") : String(localized: "今日习惯已全部完成"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(habitsURL)
        .widgetAccentable()
    }

    private var remainingText: String {
        let remaining = value.remainingCount
        if remaining == 0 { return String(localized: "今日已完成") }
        return String(localized: "还差 \(remaining) 项")
    }

    private var primaryTint: Color { HoloWidgetBrand.primary(for: colorScheme) }
    private var successTint: Color { HoloWidgetBrand.success(for: colorScheme) }
    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
    private var trackTint: Color { HoloWidgetBrand.progressTrack(for: colorScheme) }
}
