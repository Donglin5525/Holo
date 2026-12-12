//
//  HoloGoalWidget.swift
//  HoloWidgets
//
//  目标进度 · 纸本高审美版（L 尺寸尊重长按指定目标、无套卡细线分层、空态兜底）
//

import AppIntents
import SwiftUI
import WidgetKit

struct HoloGoalWidget: Widget {
    let kind = HoloWidgetKind.goal.rawValue

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: HoloGoalConfigIntent.self,
            provider: HoloGoalProvider()
        ) { entry in
            HoloGoalWidgetView(entry: entry)
        }
        .configurationDisplayName("目标进度")
        .description("最重要的那个目标，或一次总览全部推进中的目标。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct HoloGoalDisplayValue {
    let primaryGoal: HoloWidgetGoalItem?
    let orderedGoals: [HoloWidgetGoalItem]
    let pinnedGoalID: UUID?

    static func from(_ snapshot: HoloWidgetGoalSnapshot, selectedGoalID: String?) -> HoloGoalDisplayValue {
        var all = snapshot.allGoals
        let primary: HoloWidgetGoalItem?
        var pinnedID: UUID? = nil

        if let selectedGoalID,
           let idx = all.firstIndex(where: { $0.goalId.uuidString == selectedGoalID }) {
            let chosen = all.remove(at: idx)
            all.insert(chosen, at: 0)
            primary = chosen
            pinnedID = chosen.goalId
        } else {
            primary = snapshot.goal ?? all.first
        }
        return HoloGoalDisplayValue(primaryGoal: primary, orderedGoals: all, pinnedGoalID: pinnedID)
    }
}

private struct HoloGoalProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloGoalDisplayValue> {
        HoloWidgetEntry(date: Date(), value: .from(.sample(), selectedGoalID: nil), entitlement: .plusPreview())
    }

    func snapshot(for configuration: HoloGoalConfigIntent, in context: Context) async -> HoloWidgetEntry<HoloGoalDisplayValue> {
        HoloWidgetEntry(
            date: Date(),
            value: .from(.sample(), selectedGoalID: configuration.selectedGoal?.id),
            entitlement: widgetEntitlement(for: context)
        )
    }

    func timeline(for configuration: HoloGoalConfigIntent, in context: Context) async -> Timeline<HoloWidgetEntry<HoloGoalDisplayValue>> {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        let snapshot = entitlement.isPlusActive ? (store.readGoal() ?? .empty(date: now)) : .empty(date: now)
        let entry = HoloWidgetEntry(
            date: now,
            value: HoloGoalDisplayValue.from(snapshot, selectedGoalID: configuration.selectedGoal?.id),
            entitlement: entitlement
        )
        return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 60)))
    }
}

private struct HoloGoalWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloGoalDisplayValue>

    var body: some View {
        Group {
            if entry.entitlement.isPlusActive {
                if family == .systemLarge, !entry.value.orderedGoals.isEmpty {
                    goalLarge(entry.value.orderedGoals)
                } else if let goal = entry.value.primaryGoal {
                    Link(destination: goal.detailDeepLink) {
                        if family == .systemMedium {
                            goalMedium(goal)
                        } else {
                            goalSmall(goal)
                        }
                    }
                } else {
                    Link(destination: URL(string: "holo://home")!) { emptyState }
                }
            } else {
                HoloLockedWidgetView()
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    // MARK: Small

    private func goalSmall(_ goal: HoloWidgetGoalItem) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            Text(goal.title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.bottom, 10)

            if let progress = goal.progress {
                ZStack {
                    gauge(goal, side: 68, lineWidth: 6.5)
                    Text(goal.percentText ?? "\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 16, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(primaryTint)
                        .minimumScaleFactor(0.7)
                }
                .frame(width: 68, height: 60, alignment: .top)

                if let currentTarget = currentTargetText(goal) {
                    Text(currentTarget)
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.top, 2)
                }
            } else {
                Text("行动中")
                    .font(HoloWidgetTypography.serif(16, weight: .bold))
                    .foregroundStyle(primaryTint)
                if let kindText = goal.kindText {
                    Text(kindText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.top, 6)
                }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(14)
    }

    // MARK: Medium

    private func goalMedium(_ goal: HoloWidgetGoalItem) -> some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                gauge(goal, side: 96, lineWidth: 7.5)
                    .frame(width: 104, height: 82)
                if let progress = goal.progress {
                    Text(goal.percentText ?? "\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 18, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(primaryTint)
                } else {
                    Text("行动中")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(primaryTint)
                }
            }
            .frame(width: 104)

            HoloWidgetHairline(colorScheme: colorScheme, vertical: true)

            VStack(alignment: .leading, spacing: 0) {
                Text(goal.title)
                    .font(HoloWidgetTypography.serif(15, weight: .bold))
                    .foregroundStyle(textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                if goal.progress != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        if let current = goal.currentText {
                            kvRow(String(localized: "现有"), current, tint: textPrimary)
                        }
                        if let target = goal.targetText {
                            kvRow(String(localized: "目标"), target, tint: textPrimary)
                        }
                        if let remaining = goal.remainingText {
                            kvRow(String(localized: "还差"), remaining, tint: primaryTint)
                        }
                    }
                    .padding(.top, 8)
                } else if let kindText = goal.kindText {
                    Text(kindText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(textSecondary)
                        .padding(.top, 8)
                }

                Spacer(minLength: 0)

                if let forecast = goal.forecastText {
                    Text(forecast)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(successTint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .frame(maxHeight: .infinity, alignment: .leading)
        }
        .padding(16)
    }

    // MARK: Large（尊重长按指定目标，无套卡细线分隔）

    private func goalLarge(_ goals: [HoloWidgetGoalItem]) -> some View {
        let displayGoals = Array(goals.prefix(4))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(localized: "进行中的目标"))
                    .font(HoloWidgetTypography.serif(16, weight: .bold))
                    .foregroundStyle(textPrimary)
                Spacer()
                Text(String(localized: "\(goals.count) 个目标"))
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }
            .padding(.bottom, 10)

            HoloWidgetHairline(colorScheme: colorScheme)

            VStack(spacing: 0) {
                ForEach(Array(displayGoals.enumerated()), id: \.element.goalId) { idx, goal in
                    let isPinned = entry.value.pinnedGoalID == goal.goalId
                    Link(destination: goal.detailDeepLink) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                if isPinned {
                                    Circle()
                                        .fill(primaryTint)
                                        .frame(width: 6, height: 6)
                                }
                                Text(goal.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(goal.percentText ?? String(localized: "行动中"))
                                    .font(.system(size: 13, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(idx == 0 ? primaryTint : textPrimary)
                            }

                            if let progress = goal.progress {
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(trackTint)
                                        Capsule()
                                            .fill(idx == 0 ? primaryTint : textSecondary)
                                            .frame(width: geo.size.width * min(1, max(0.03, progress)))
                                    }
                                }
                                .frame(height: 4.5)
                            }

                            if let currentTarget = currentTargetText(goal) {
                                HStack {
                                    Text(currentTarget)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(textSecondary)
                                    Spacer()
                                    if let remaining = goal.remainingText {
                                        Text(String(localized: "还差 \(remaining)"))
                                            .font(.system(size: 10.5, weight: .medium))
                                            .monospacedDigit()
                                            .foregroundStyle(textTertiary)
                                    }
                                }
                            } else if let kindText = goal.kindText {
                                Text(kindText)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if idx < displayGoals.count - 1 {
                        HoloWidgetHairline(colorScheme: colorScheme)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(16)
    }

    // MARK: 零件

    private func gauge(_ goal: HoloWidgetGoalItem, side: CGFloat, lineWidth: CGFloat) -> some View {
        HoloWidgetSpeedometerGauge(
            progress: goal.progress ?? 0.04,
            lineWidth: lineWidth,
            trackColor: trackTint,
            progressColor: primaryTint
        )
        .frame(width: side, height: side)
    }

    private func currentTargetText(_ goal: HoloWidgetGoalItem) -> String? {
        guard let current = goal.currentText, let target = goal.targetText else { return nil }
        return "\(current) / \(target)"
    }

    private func kvRow(_ title: String, _ value: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(textSecondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(value)
                .font(.system(size: 12.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("目标进度")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(textSecondary)
            Spacer(minLength: 0)
            Text("还没有进行中的目标")
                .font(HoloWidgetTypography.serif(family == .systemSmall ? 14 : 16, weight: .bold))
                .foregroundStyle(textPrimary)
            if family != .systemSmall {
                Text("在 Holo 写下一个想抵达的方向")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
            Text("去设定 →")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(primaryTint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(family == .systemSmall ? 14 : 16)
    }

    private var primaryTint: Color { HoloWidgetBrand.primary(for: colorScheme) }
    private var successTint: Color { HoloWidgetBrand.success(for: colorScheme) }
    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
    private var trackTint: Color { HoloWidgetBrand.progressTrack(for: colorScheme) }
}
