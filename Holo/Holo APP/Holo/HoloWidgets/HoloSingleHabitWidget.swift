//
//  HoloSingleHabitWidget.swift
//  HoloWidgets
//
//  单习惯快捷卡（纸匣仪轨 · P0）：
//  - 支持长按选择任意单个习惯，开放 1 个免费名额，第 2 个实例起引导升级 Holo Plus；
//  - 控量/正向计数保留「−1 撤回 + +1 计数」双物理按键、6pt 状态信号点与 7 日对比柱图（含上限虚线）；
//  - 打卡型支持一键打卡/撤销与 28 天节律点阵；测量型支持直达数值键盘与 7 次折线趋势；
//  - 稀疏第 1 天优雅留白，不画空柱。
//

import AppIntents
import SwiftUI
import WidgetKit

struct HoloSingleHabitWidget: Widget {
    let kind = HoloWidgetKind.singleHabit.rawValue

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: HoloSingleHabitConfigIntent.self,
            provider: HoloSingleHabitProvider()
        ) { entry in
            HoloSingleHabitWidgetView(entry: entry)
        }
        .configurationDisplayName("单习惯快捷卡")
        .description("长按编辑可任选一个习惯放上桌面，一步 +1、打卡或直达输数量（免费开放 1 个名额）。")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium])
        #endif
        .contentMarginsDisabled()
    }
}

private struct HoloSingleHabitValue {
    let habit: HoloWidgetHabitItem?
    let isUnlocked: Bool
    let isPreview: Bool
}

private struct HoloSingleHabitProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloSingleHabitValue> {
        HoloWidgetEntry(
            date: Date(),
            value: HoloSingleHabitValue(habit: .sampleSmoking(), isUnlocked: true, isPreview: true),
            entitlement: .plusPreview()
        )
    }

    func snapshot(for configuration: HoloSingleHabitConfigIntent, in context: Context) async -> HoloWidgetEntry<HoloSingleHabitValue> {
        let store = HoloWidgetSnapshotStore()
        let selected = resolveHabit(from: store.readHabit(), selectedID: configuration.selectedHabit?.id) ?? .sampleSmoking()
        return HoloWidgetEntry(
            date: Date(),
            value: HoloSingleHabitValue(habit: selected, isUnlocked: true, isPreview: context.isPreview),
            entitlement: widgetEntitlement(for: context)
        )
    }

    func timeline(for configuration: HoloSingleHabitConfigIntent, in context: Context) async -> Timeline<HoloWidgetEntry<HoloSingleHabitValue>> {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()

        let snapshot = await MainActor.run {
            HoloWidgetDataStore.shared.freshHabitSnapshot(now: now, store: store)
        }
        let habit = resolveHabit(from: snapshot, selectedID: configuration.selectedHabit?.id)

        // 统计当前桌面实际放置的单习惯卡数量，判定免费 1 个名额
        let activeCount: Int = await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                switch result {
                case .success(let infos):
                    let count = infos.filter { $0.kind == HoloWidgetKind.singleHabit.rawValue }.count
                    continuation.resume(returning: max(1, count))
                case .failure:
                    continuation.resume(returning: 1)
                }
            }
        }

        var claimedID = store.readFreeHabitSlot()?.claimedHabitID
        if !entitlement.isPlusActive, activeCount <= 1, let habitID = habit?.id.uuidString, claimedID != habitID {
            try? store.writeFreeHabitSlot(HoloWidgetFreeHabitSlotState(claimedHabitID: habitID, updatedAt: now))
            claimedID = habitID
        }

        let unlocked = HoloSingleHabitEntitlementResolver.isUnlocked(
            isPlusActive: entitlement.isPlusActive,
            configuredHabitID: habit?.id.uuidString,
            activeWidgetCount: activeCount,
            claimedHabitID: claimedID
        )

        let entry = HoloWidgetEntry(
            date: now,
            value: HoloSingleHabitValue(habit: habit, isUnlocked: unlocked, isPreview: false),
            entitlement: entitlement
        )
        return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30)))
    }

    private func resolveHabit(from snapshot: HoloWidgetHabitSnapshot?, selectedID: String?) -> HoloWidgetHabitItem? {
        guard let snapshot else { return nil }
        let pool = snapshot.availableHabits
        guard !pool.isEmpty else { return nil }
        if let selectedID, let hit = pool.first(where: { $0.id.uuidString == selectedID }) {
            return hit
        }
        // 默认优先挑选支持直接 +1 的控量计数型（如戒烟），否则任意可 +1 计数型，再退回首个活跃习惯
        return pool.first(where: { $0.supportsQuickIncrement && $0.isBadHabit == true })
            ?? pool.first(where: { $0.supportsQuickIncrement })
            ?? pool.first
    }
}

private struct HoloSingleHabitWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloSingleHabitValue>

    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
    private var primaryTint: Color { HoloWidgetBrand.primary(for: colorScheme) }
    private var successTint: Color { HoloWidgetBrand.success(for: colorScheme) }
    private var warningTint: Color { HoloWidgetBrand.warning(for: colorScheme) }
    private var dangerTint: Color { HoloWidgetBrand.error(for: colorScheme) }
    private var infoTint: Color { HoloWidgetBrand.info(for: colorScheme) }

    var body: some View {
        Group {
            if !entry.value.isUnlocked {
                quotaLockedView
                    .holoLockedWidgetBackground(family: family, colorScheme: colorScheme)
            } else if let habit = entry.value.habit {
                switch family {
                #if os(iOS)
                case .accessoryCircular:
                    accessoryCircular(habit)
                        .containerBackground(for: .widget) { Color.clear }
                #endif
                case .systemMedium:
                    mediumView(habit)
                        .holoWidgetBackground(colorScheme: colorScheme)
                default:
                    smallView(habit)
                        .holoWidgetBackground(colorScheme: colorScheme)
                }
            } else {
                emptyView
                    .holoLockedWidgetBackground(family: family, colorScheme: colorScheme)
            }
        }
    }

    // MARK: - 免费第 2 位体面锁定态

    private var quotaLockedView: some View {
        #if os(iOS)
        if family == .accessoryCircular {
            return AnyView(
                ZStack {
                    Circle().stroke(Color.white.opacity(0.28), lineWidth: 2).padding(2)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .widgetURL(URL(string: "holo://plus")!)
                .widgetAccentable()
            )
        }
        #endif
        return AnyView(
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5.5) {
                    HoloWidgetSignalDot(color: primaryTint)
                    Text("第 2 个快捷位")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "lock")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(textTertiary)
                }

                Spacer(minLength: 0)

                Text("免费名额已用满")
                    .font(HoloWidgetTypography.serif(family == .systemSmall ? 15.5 : 17, weight: .bold))
                    .foregroundStyle(textPrimary)
                Text("已放 1/1 个单习惯卡。升级 Plus 可多开。")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .lineSpacing(2)
                    .padding(.top, 4)

                Spacer(minLength: 0)

                Link(destination: URL(string: "holo://plus")!) {
                    HoloWidgetTactileKey(style: .primary, colorScheme: colorScheme) {
                        Text("解锁多开")
                            .font(.system(size: 12, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 31)
                    }
                }
            }
            .padding(family == .systemSmall ? 14 : 16)
            .widgetURL(URL(string: "holo://plus")!)
        )
    }

    // MARK: - Small (2×2)

    private func smallView(_ habit: HoloWidgetHabitItem) -> some View {
        let tone = resolveTone(habit)
        return VStack(alignment: .leading, spacing: 0) {
            Link(destination: habit.detailDeepLink) {
                HStack(spacing: 5) {
                    HoloWidgetSignalDot(color: tone.dot)
                    Text(habit.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(tone.shortLabel)
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(tone.labelColor)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            Link(destination: habit.detailDeepLink) {
                VStack(alignment: .leading, spacing: 4) {
                    heroNumberRow(habit, tone: tone, size: habit.habitKind == .measure ? 34 : 40)
                    subtitleRow(habit)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 0)

            actionControls(habit, tone: tone)
        }
        .padding(14)
    }

    // MARK: - Medium (4×2 · 左操作 + 右趋势)

    private func mediumView(_ habit: HoloWidgetHabitItem) -> some View {
        let tone = resolveTone(habit)
        return HStack(spacing: 14) {
            // 左列：主角数值 + 物理按键
            VStack(alignment: .leading, spacing: 0) {
                Link(destination: habit.detailDeepLink) {
                    HStack(spacing: 5) {
                        HoloWidgetSignalDot(color: tone.dot)
                        Text(habit.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                Link(destination: habit.detailDeepLink) {
                    VStack(alignment: .leading, spacing: 4) {
                        heroNumberRow(habit, tone: tone, size: habit.habitKind == .measure ? 32 : 36)
                        subtitleRow(habit)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 0)

                actionControls(habit, tone: tone)
            }
            .frame(width: 146)

            HoloWidgetHairline(colorScheme: colorScheme, vertical: true)

            // 右列：随习惯类型切换趋势表达
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(rightTitle(habit))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                    Spacer()
                    Text(rightMeta(habit, tone: tone))
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(tone.labelColor)
                        .lineLimit(1)
                }

                rightTrendBody(habit, tone: tone)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    // MARK: - 部件：主角数字 / 副信息 / 物理按键

    private func heroNumberRow(_ habit: HoloWidgetHabitItem, tone: HabitTone, size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            switch habit.habitKind {
            case .checkIn:
                let streakValue = Int(habit.streakText.filter(\.isNumber)) ?? (habit.isCompletedToday ? 1 : 0)
                Text("\(streakValue)")
                    .font(HoloWidgetTypography.serif(size, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(streakValue)))
                    .foregroundStyle(tone.numColor)
                    .minimumScaleFactor(0.65)
                Text("天")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(textTertiary)
            case .count:
                let current = habit.todayValue ?? 0
                let target = habit.targetValue ?? 0
                Text(formatNumber(current))
                    .font(HoloWidgetTypography.serif(size, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: current))
                    .foregroundStyle(tone.numColor)
                    .minimumScaleFactor(0.65)
                if target > 0 {
                    Text("/ \(formatNumber(target))\(habit.displayUnit)")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(textTertiary)
                        .lineLimit(1)
                } else {
                    Text(habit.displayUnit)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(textTertiary)
                }
            case .measure:
                let valText = habit.todayValue.map { String(format: "%.1f", $0) } ?? "--"
                Text(valText)
                    .font(HoloWidgetTypography.serif(size, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(textPrimary)
                    .minimumScaleFactor(0.6)
                Text(habit.displayUnit)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(textTertiary)
            }
        }
    }

    @ViewBuilder
    private func subtitleRow(_ habit: HoloWidgetHabitItem) -> some View {
        switch habit.habitKind {
        case .count:
            if habit.isFirstDay == true, (habit.todayValue ?? 0) == 0 {
                Text("今日尚无记录")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .lineLimit(1)
            } else if let lastAt = habit.lastRecordAt {
                HStack(spacing: 3) {
                    Text("距上次")
                    if abs(Date().timeIntervalSince(lastAt)) < 60 {
                        Text("刚刚")
                    } else {
                        Text(lastAt, style: .relative)
                    }
                }
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            } else {
                Text(habit.prefersQuantityInput == true ? "点击下方输入具体数值" : "点击 +1 记下今天")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .lineLimit(1)
            }
        case .checkIn:
            Text(habit.isCompletedToday ? "今日已落戳" : "待今日打卡")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(textSecondary)
                .lineLimit(1)
        case .measure:
            Text(habit.deltaText ?? "测量型 · 点击录入")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(textSecondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func actionControls(_ habit: HoloWidgetHabitItem, tone: HabitTone) -> some View {
        switch habit.habitKind {
        case .count:
            let canDec = (habit.todayValue ?? 0) > 0
            if habit.prefersQuantityInput == true {
                if canDec {
                    HStack(spacing: 6) {
                        Button(intent: HoloHabitDecrementIntent(habitID: habit.id.uuidString)) {
                            HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme) {
                                Text("撤销")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .frame(width: 44, height: 32)
                            }
                        }
                        .buttonStyle(.plain)

                        Link(destination: habit.recordDeepLink) {
                            HoloWidgetTactileKey(style: tone.keyStyle, colorScheme: colorScheme) {
                                Text("输数量")
                                    .font(.system(size: 12, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 32)
                            }
                        }
                    }
                } else {
                    Link(destination: habit.recordDeepLink) {
                        HoloWidgetTactileKey(style: tone.keyStyle, colorScheme: colorScheme) {
                            Text("输数量")
                                .font(.system(size: 12, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 32)
                        }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Button(intent: HoloHabitDecrementIntent(habitID: habit.id.uuidString)) {
                        HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme, isDisabled: !canDec) {
                            Text("−1")
                                .font(.system(size: 12.5, weight: .bold))
                                .frame(width: 36, height: 32)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!canDec)

                    Button(intent: HoloHabitIncrementIntent(habitID: habit.id.uuidString)) {
                        HoloWidgetTactileKey(style: tone.keyStyle, colorScheme: colorScheme) {
                            Text("+1 \(habit.displayUnit)")
                                .font(.system(size: 12, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                                .frame(height: 32)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        case .checkIn:
            Button(intent: HoloHabitToggleIntent(habitID: habit.id.uuidString)) {
                HoloWidgetTactileKey(style: habit.isCompletedToday ? .success : .primary, colorScheme: colorScheme) {
                    Text(habit.isCompletedToday ? "已完成 · 撤销" : "立即打卡")
                        .font(.system(size: 12, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                }
            }
            .buttonStyle(.plain)
        case .measure:
            Link(destination: habit.recordDeepLink) {
                HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme) {
                    Text("记一次数值")
                        .font(.system(size: 12, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                }
            }
        }
    }

    // MARK: - 右列趋势（稀疏留白 / 7 日柱图 / 28 天点阵 / 测量折线）

    @ViewBuilder
    private func rightTrendBody(_ habit: HoloWidgetHabitItem, tone: HabitTone) -> some View {
        if habit.isFirstDay == true {
            VStack(alignment: .leading, spacing: 5) {
                Spacer(minLength: 0)
                Text("新建第 1 天。")
                    .font(HoloWidgetTypography.serif(14, weight: .bold))
                    .foregroundStyle(textPrimary)
                Text("记下今天的第一笔，明天起这里会长出近 7 日对比。")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .lineSpacing(2)
                Spacer(minLength: 0)
            }
        } else {
            switch habit.habitKind {
            case .checkIn:
                let dots = habit.recent28DaysDone ?? Array(repeating: false, count: 28)
                VStack(spacing: 5) {
                    Spacer(minLength: 0)
                    ForEach(0..<4, id: \.self) { row in
                        HStack(spacing: 5.5) {
                            ForEach(0..<7, id: \.self) { col in
                                let idx = row * 7 + col
                                let on = idx < dots.count ? dots[idx] : false
                                let isToday = idx == 27
                                Circle()
                                    .fill(on ? successTint : HoloWidgetBrand.progressTrack(for: colorScheme))
                                    .frame(width: 11, height: 11)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(isToday ? primaryTint : .clear, lineWidth: 1.4)
                                            .padding(-1.5)
                                    )
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Text("空白的日子同样被如实记录")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .measure:
                let vals = habit.recent7DaysValues ?? []
                measureSparkline(vals)
            case .count:
                let vals = (habit.recent7DaysValues?.count == 7) ? (habit.recent7DaysValues ?? []) : Array(repeating: 0, count: 7)
                let limit = habit.targetValue ?? 0
                let maxVal = max(1, limit, vals.max() ?? 1) * 1.12
                let dayLabels = ["一", "二", "三", "四", "五", "六", "今"]
                GeometryReader { geo in
                    let barAreaHeight = max(20, geo.size.height - 26)
                    ZStack(alignment: .bottom) {
                        if limit > 0 {
                            let lineY = barAreaHeight * CGFloat(limit / maxVal)
                            Rectangle()
                                .stroke(style: StrokeStyle(lineWidth: 0.9, dash: [3, 3]))
                                .foregroundStyle(textTertiary.opacity(0.55))
                                .frame(height: 1)
                                .padding(.bottom, 14 + lineY)
                        }
                        HStack(alignment: .bottom, spacing: 6) {
                            ForEach(0..<7, id: \.self) { idx in
                                let v = vals[idx]
                                let isToday = idx == 6
                                let h = max(3, barAreaHeight * CGFloat(v / maxVal))
                                VStack(spacing: 2.5) {
                                    Text(v > 0 ? formatNumber(v) : "")
                                        .font(.system(size: 8.5, weight: isToday ? .bold : .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(isToday ? tone.barColor : textTertiary)
                                        .frame(height: 10)
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                        .fill(isToday ? tone.barColor : HoloWidgetBrand.progressTrack(for: colorScheme))
                                        .frame(width: 11, height: h)
                                    Text(dayLabels[idx])
                                        .font(.system(size: 9, weight: isToday ? .bold : .medium))
                                        .foregroundStyle(isToday ? textPrimary : textTertiary)
                                        .frame(height: 11)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
    }

    private func measureSparkline(_ rawValues: [Double]) -> some View {
        let points = rawValues.filter { $0 > 0 }
        return VStack(alignment: .leading, spacing: 4) {
            if points.count >= 2 {
                GeometryReader { geo in
                    let minV = (points.min() ?? 0) - 0.3
                    let maxV = max(minV + 0.6, (points.max() ?? 1) + 0.3)
                    let w = geo.size.width - 12
                    let h = geo.size.height - 18
                    ZStack {
                        Path { path in
                            for (idx, val) in points.enumerated() {
                                let x = 6 + (CGFloat(idx) / CGFloat(max(1, points.count - 1))) * w
                                let y = 6 + (1 - CGFloat((val - minV) / (maxV - minV))) * h
                                if idx == 0 { path.move(to: CGPoint(x: x, y: y)) }
                                else { path.addLine(to: CGPoint(x: x, y: y)) }
                            }
                        }
                        .stroke(primaryTint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))

                        ForEach(Array(points.enumerated()), id: \.offset) { idx, val in
                            let x = 6 + (CGFloat(idx) / CGFloat(max(1, points.count - 1))) * w
                            let y = 6 + (1 - CGFloat((val - minV) / (maxV - minV))) * h
                            Circle()
                                .fill(idx == points.count - 1 ? primaryTint : HoloWidgetBrand.background(for: colorScheme))
                                .overlay(Circle().strokeBorder(primaryTint, lineWidth: 1.4))
                                .frame(width: idx == points.count - 1 ? 7 : 4.5, height: idx == points.count - 1 ? 7 : 4.5)
                                .position(x: x, y: y)
                        }
                    }
                }
            } else {
                Spacer(minLength: 0)
                Text("继续记录后生成趋势折线")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(textSecondary)
                Spacer(minLength: 0)
            }
            Text("测量型不设盲按 +1，防误录")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(textTertiary)
        }
    }

    // MARK: - 锁屏圆环

    private func accessoryCircular(_ habit: HoloWidgetHabitItem) -> some View {
        let ratio: Double = {
            switch habit.habitKind {
            case .checkIn: return habit.isCompletedToday ? 1 : 0.04
            case .count:
                let target = habit.effectiveTarget
                return min(1, max(0.04, (habit.todayValue ?? 0) / target))
            case .measure: return 0.5
            }
        }()
        let centerText: String = {
            switch habit.habitKind {
            case .checkIn: return habit.isCompletedToday ? "✓" : "0/1"
            case .count: return "\(formatNumber(habit.todayValue ?? 0))/\(formatNumber(habit.effectiveTarget))"
            case .measure: return habit.todayValue.map { String(format: "%.1f", $0) } ?? "--"
            }
        }()
        return ZStack {
            Circle().stroke(Color.white.opacity(0.22), lineWidth: 3.5).padding(2)
            Circle()
                .trim(from: 0, to: ratio)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(2)
            VStack(spacing: 0) {
                Text(centerText)
                    .font(.system(size: 12.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                Text(habit.name)
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
        }
        .widgetURL(habit.detailDeepLink)
        .widgetAccentable()
    }

    private var emptyView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                HoloWidgetSignalDot(color: primaryTint)
                Text("单习惯快捷卡")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
            Text("还没有进行中的习惯")
                .font(HoloWidgetTypography.serif(15, weight: .bold))
                .foregroundStyle(textPrimary)
            Spacer(minLength: 0)
            Text("去建立 →")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(primaryTint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(14)
        .widgetURL(URL(string: "holo://habits")!)
    }

    // MARK: - 语义色调计算

    private struct HabitTone {
        let dot: Color
        let numColor: Color
        let barColor: Color
        let labelColor: Color
        let keyStyle: HoloWidgetKeyStyle
        let shortLabel: String
    }

    private func resolveTone(_ habit: HoloWidgetHabitItem) -> HabitTone {
        switch habit.habitKind {
        case .count:
            let current = habit.todayValue ?? 0
            let limit = habit.targetValue ?? 0
            if habit.isBadHabit == true {
                if limit > 0 && current > limit {
                    return HabitTone(dot: dangerTint, numColor: dangerTint, barColor: dangerTint, labelColor: dangerTint, keyStyle: .danger, shortLabel: habit.deltaText ?? "超限")
                }
                if limit > 0 && current == limit {
                    return HabitTone(dot: warningTint, numColor: warningTint, barColor: warningTint, labelColor: warningTint, keyStyle: .primary, shortLabel: habit.deltaText ?? "触顶")
                }
                return HabitTone(dot: successTint, numColor: textPrimary, barColor: primaryTint, labelColor: textTertiary, keyStyle: .primary, shortLabel: habit.deltaText ?? "可控")
            } else {
                if limit > 0 && current >= limit {
                    return HabitTone(dot: successTint, numColor: successTint, barColor: successTint, labelColor: successTint, keyStyle: .success, shortLabel: habit.deltaText ?? "已达标")
                }
                return HabitTone(dot: infoTint, numColor: textPrimary, barColor: HoloWidgetBrand.sleepBar(for: colorScheme, isToday: true), labelColor: textTertiary, keyStyle: .primary, shortLabel: habit.deltaText ?? "")
            }
        case .checkIn:
            return habit.isCompletedToday
                ? HabitTone(dot: successTint, numColor: successTint, barColor: successTint, labelColor: successTint, keyStyle: .success, shortLabel: "已打卡")
                : HabitTone(dot: primaryTint, numColor: textPrimary, barColor: primaryTint, labelColor: textTertiary, keyStyle: .primary, shortLabel: "待打卡")
        case .measure:
            return HabitTone(dot: infoTint, numColor: textPrimary, barColor: infoTint, labelColor: textSecondary, keyStyle: .secondary, shortLabel: habit.deltaText ?? "测量")
        }
    }

    private func rightTitle(_ habit: HoloWidgetHabitItem) -> String {
        if habit.isFirstDay == true { return "趋势蓄力" }
        switch habit.habitKind {
        case .checkIn: return "近 4 周节律"
        case .measure: return "近 7 次趋势"
        case .count: return "近 7 日"
        }
    }

    private func rightMeta(_ habit: HoloWidgetHabitItem, tone: HabitTone) -> String {
        if habit.isFirstDay == true {
            return habit.targetValue.map { "上限 \(formatNumber($0))\(habit.displayUnit)" } ?? "第1天"
        }
        if habit.habitKind == .checkIn {
            let count = (habit.recent28DaysDone ?? []).filter { $0 }.count
            return "\(count)/28"
        }
        return tone.shortLabel
    }

    private func formatNumber(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }
}
