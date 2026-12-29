//
//  HoloSleepWidget.swift
//  HoloWidgets
//
//  昨晚睡眠与 24 小时身体负荷（纸匣仪轨 · P0）：
//  - 严格跟随系统浅/深模式：浅色暖纸匣底配高对比深靛/雾蓝/天青/珊瑚分期色带；深色暖暗曜表盘；
//  - S 2×2：时长衬线大字 + 分期微色带 + 一句人话恢复结论；
//  - M 4×2：左摘要 + 右 7 夜入睡-醒来浮动条（右侧 32pt 专属刻度槽放 23:30 虚线，零遮挡）；
//  - L 4×4：睡眠时间轴 + 夜间三体征 + 24 小时身体负荷刻度尺（醒后采样针严格排除睡眠窗）；
//  - 完整覆盖戴表饱满 / 仅手机简略 / 未同步空态 + 锁屏圆环与矩形。
//

import SwiftUI
import WidgetKit

struct HoloSleepWidget: Widget {
    let kind = HoloWidgetKind.sleep.rawValue

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HoloSleepProvider()) { entry in
            HoloSleepWidgetView(entry: entry)
        }
        .configurationDisplayName("睡眠与身体负荷")
        .description("昨晚睡得怎么样、近 7 夜入睡节律与今日 24 小时身体负荷刻度尺。")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
        .contentMarginsDisabled()
    }
}

private struct HoloSleepProvider: TimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloWidgetSleepSnapshot> {
        HoloWidgetEntry(date: Date(), value: .sample(), entitlement: .plusPreview())
    }

    func getSnapshot(in context: Context, completion: @escaping (HoloWidgetEntry<HoloWidgetSleepSnapshot>) -> Void) {
        let store = HoloWidgetSnapshotStore()
        let value = context.isPreview ? .sample() : (store.readSleep() ?? .sample())
        completion(HoloWidgetEntry(date: Date(), value: value, entitlement: widgetEntitlement(for: context)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HoloWidgetEntry<HoloWidgetSleepSnapshot>>) -> Void) {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        let snapshot = entitlement.isPlusActive ? (store.readSleep() ?? .empty(date: now)) : .empty(date: now)
        let entry = HoloWidgetEntry(date: now, value: snapshot, entitlement: entitlement)
        completion(Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30))))
    }
}

private struct HoloSleepWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloWidgetSleepSnapshot>

    private var snap: HoloWidgetSleepSnapshot { entry.value }
    private let healthURL = URL(string: "holo://health")!

    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
    private var successTint: Color { HoloWidgetBrand.success(for: colorScheme) }
    private var sleepAccent: Color { HoloWidgetBrand.sleepBar(for: colorScheme, isToday: false) }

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
                case .systemMedium:
                    Link(destination: healthURL) { mediumView }
                        .holoWidgetBackground(colorScheme: colorScheme)
                case .systemLarge:
                    Link(destination: healthURL) { largeView }
                        .holoWidgetBackground(colorScheme: colorScheme)
                default:
                    Link(destination: healthURL) { smallView }
                        .holoWidgetBackground(colorScheme: colorScheme)
                }
            } else {
                HoloLockedWidgetView()
                    .holoLockedWidgetBackground(family: family, colorScheme: colorScheme)
            }
        }
    }

    // MARK: - Small (2×2)

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                HoloWidgetSignalDot(color: sleepAccent)
                Text("昨晚睡眠")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Spacer()
                if snap.hasLastNight, !snap.bedtimeText.isEmpty {
                    Text(snap.bedtimeText)
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(textTertiary)
                }
            }

            Spacer(minLength: 0)

            if !snap.hasLastNight {
                Text(snap.isAuthorized ? "待同步" : "未授权")
                    .font(HoloWidgetTypography.serif(27, weight: .bold))
                    .foregroundStyle(textTertiary)
                Text(snap.avgHours7Days > 0 ? "近 7 日均值 \(snap.avgDurationText)" : "佩戴手表后自动更新")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .padding(.top, 5)
            } else {
                Text(snap.durationText)
                    .font(HoloWidgetTypography.serif(32, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(textPrimary)
                    .minimumScaleFactor(0.75)
                if snap.hasStageData && !snap.segments.isEmpty {
                    HoloWidgetSleepHypnogramView(segments: snap.segments, colorScheme: colorScheme, height: 28)
                        .padding(.top, 8)
                } else {
                    Text("\(snap.bedtimeText) – \(snap.wakeTimeText)")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(textSecondary)
                        .padding(.top, 5)
                }
            }

            Spacer(minLength: 0)

            if snap.hasLastNight && snap.hasStageData {
                Text("\(snap.recoveryTitle) · 深睡 \(snap.deepPercent)%")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(snap.isRecoveryPositive ? successTint : textSecondary)
                    .lineLimit(1)
            } else if snap.hasLastNight {
                VStack(alignment: .leading, spacing: 4) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(HoloWidgetBrand.progressTrack(for: colorScheme))
                            Capsule().fill(sleepAccent).frame(width: geo.size.width * snap.goalProgress)
                        }
                    }
                    .frame(height: 5)
                    Text("达 8h 目标 \(Int((snap.goalProgress * 100).rounded()))%")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(textSecondary)
                }
            } else {
                Text("点击打开健康")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(textTertiary)
            }
        }
        .padding(14)
    }

    // MARK: - Medium (4×2 · 左摘要 + 右 7 夜浮动条)

    private var mediumView: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    HoloWidgetSignalDot(color: sleepAccent)
                    Text("昨晚睡眠")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                    Spacer()
                    if snap.hasLastNight, !snap.bedtimeText.isEmpty {
                        Text(snap.bedtimeText)
                            .font(.system(size: 9.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(textTertiary)
                    }
                }

                Spacer(minLength: 0)

                if !snap.hasLastNight {
                    Text("静候数据")
                        .font(HoloWidgetTypography.serif(26, weight: .bold))
                        .foregroundStyle(textTertiary)
                    Text(snap.avgHours7Days > 0 ? "参考均值 \(snap.avgDurationText)" : "授权健康权限后更新")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(textSecondary)
                        .padding(.top, 5)
                } else {
                    Text(snap.durationText)
                        .font(HoloWidgetTypography.serif(30, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(textPrimary)
                        .minimumScaleFactor(0.75)

                    if snap.hasStageData && (snap.deepPercent + snap.corePercent + snap.remPercent) > 0 {
                        HoloWidgetSleepStageSummaryBar(
                            deepPercent: snap.deepPercent,
                            corePercent: snap.corePercent,
                            remPercent: snap.remPercent,
                            colorScheme: colorScheme,
                            height: 8
                        )
                        .padding(.top, 9)
                        HStack(spacing: 7) {
                            stageDotLabel(HoloWidgetBrand.sleepDeep(for: colorScheme), "深\(snap.deepPercent)%")
                            stageDotLabel(HoloWidgetBrand.sleepCore(for: colorScheme), "核\(snap.corePercent)%")
                            stageDotLabel(HoloWidgetBrand.sleepREM(for: colorScheme), "REM\(snap.remPercent)%")
                        }
                        .padding(.top, 6)
                    } else {
                        Text("\(snap.bedtimeText) – \(snap.wakeTimeText)")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(textSecondary)
                            .padding(.top, 4)
                    }
                }

                Spacer(minLength: 0)

                if snap.hasLastNight {
                    Text(snap.hasStageData ? "\(snap.recoveryTitle)\(snap.nightHRVText.map { " · HRV \($0)" } ?? "")" : "未戴表 · 仅统计时长")
                        .font(.system(size: 9.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(snap.hasStageData && snap.isRecoveryPositive ? successTint : textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 150)

            HoloWidgetHairline(colorScheme: colorScheme, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(snap.hasLastNight && !snap.hasStageData ? "近 7 夜时长" : "近 7 夜节律")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                    Spacer()
                    Text(snap.avgHours7Days > 0 ? "均 \(snap.avgDurationText)" : "无记录")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(textTertiary)
                }

                if snap.hasLastNight && !snap.hasStageData {
                    phoneOnlyBars
                } else {
                    sevenNightFloatChart
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    /// 7 夜入睡-醒来浮动条（右侧 32pt 专属刻度槽放 23:30 目标入睡线，绝不压柱）
    private var sevenNightFloatChart: some View {
        GeometryReader { geo in
            let gutterWidth: CGFloat = 32
            let chartWidth = max(1, geo.size.width - gutterWidth)
            let barHeight = max(24, geo.size.height - 16)
            // 23:30 落在 21:00–11:00（14h）窗的 2.5 / 14 ≈ 0.178 位置
            let targetY = barHeight * CGFloat(2.5 / 14.0)

            ZStack(alignment: .topLeading) {
                // 虚线止于刻度槽左侧
                Path { path in
                    path.move(to: CGPoint(x: 0, y: targetY))
                    path.addLine(to: CGPoint(x: chartWidth - 2, y: targetY))
                }
                .stroke(style: StrokeStyle(lineWidth: 0.9, dash: [3, 3]))
                .foregroundStyle(HoloWidgetBrand.sleepCore(for: colorScheme).opacity(0.75))

                Text("23:30")
                    .font(.system(size: 8, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(sleepAccent)
                    .position(x: chartWidth + gutterWidth / 2, y: targetY)

                HStack(spacing: 4) {
                    ForEach(Array(snap.weekBars.prefix(7).enumerated()), id: \.offset) { _, bar in
                        VStack(spacing: 3) {
                            GeometryReader { colGeo in
                                let trackH = colGeo.size.height
                                ZStack(alignment: .top) {
                                    Capsule()
                                        .fill(HoloWidgetBrand.progressTrack(for: colorScheme))
                                        .frame(width: 9)
                                    if bar.hasData {
                                        let topY = trackH * CGFloat(bar.startFraction)
                                        let segH = max(8, trackH * CGFloat(max(0.08, bar.endFraction - bar.startFraction)))
                                        Capsule()
                                            .fill(HoloWidgetBrand.sleepBar(for: colorScheme, isToday: bar.isToday))
                                            .frame(width: 9, height: min(trackH - topY, segH))
                                            .offset(y: topY)
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                            Text(bar.weekdayText)
                                .font(.system(size: 9, weight: bar.isToday ? .bold : .medium))
                                .foregroundStyle(bar.isToday ? textPrimary : textTertiary)
                                .frame(height: 11)
                        }
                    }
                }
                .frame(width: chartWidth, height: geo.size.height)
            }
        }
    }

    private var phoneOnlyBars: some View {
        let maxH = max(8.5, snap.weekBars.map(\.hours).max() ?? 8.5)
        return GeometryReader { geo in
            let areaH = max(20, geo.size.height - 26)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Array(snap.weekBars.prefix(7).enumerated()), id: \.offset) { _, bar in
                    VStack(spacing: 2.5) {
                        Text(bar.hasData ? String(format: "%.1f", bar.hours) : "")
                            .font(.system(size: 8, weight: bar.isToday ? .bold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(bar.isToday ? sleepAccent : textTertiary)
                            .frame(height: 10)
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(bar.isToday ? sleepAccent : HoloWidgetBrand.progressTrack(for: colorScheme))
                            .frame(width: 11, height: bar.hasData ? max(4, areaH * CGFloat(bar.hours / maxH)) : 3)
                        Text(bar.weekdayText)
                            .font(.system(size: 9, weight: bar.isToday ? .bold : .medium))
                            .foregroundStyle(bar.isToday ? textPrimary : textTertiary)
                            .frame(height: 11)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    // MARK: - Large (4×4 · 昨晚睡眠 × 24h 身体负荷刻度尺)

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5.5) {
                HoloWidgetSignalDot(color: sleepAccent)
                Text("昨晚睡眠 × 今日身体负荷")
                    .font(HoloWidgetTypography.serif(15.5, weight: .bold))
                    .foregroundStyle(textPrimary)
                    .lineLimit(1)
                Spacer()
                Text(snap.hasLastNight ? "\(snap.bedtimeText)–\(snap.wakeTimeText)" : "待同步")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }
            .padding(.bottom, 9)

            HoloWidgetHairline(colorScheme: colorScheme)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snap.hasLastNight ? (snap.hasStageData ? "主睡眠时长" : "手机估算时长") : "尚未收到昨晚记录")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(textSecondary)
                    Text(snap.durationText)
                        .font(HoloWidgetTypography.serif(36, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(snap.hasLastNight ? textPrimary : textTertiary)
                }
                Spacer()
                Text(snap.hasLastNight ? snap.recoveryTitle : "参考均值 \(snap.avgDurationText)")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(snap.hasLastNight && snap.isRecoveryPositive ? successTint : textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(snap.hasLastNight && snap.isRecoveryPositive ? HoloWidgetBrand.successSubtle(for: colorScheme) : HoloWidgetBrand.inset(for: colorScheme))
                    )
            }
            .padding(.vertical, 10)

            if snap.hasStageData && (snap.deepPercent + snap.corePercent + snap.remPercent) > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    HoloWidgetSleepStageSummaryBar(
                        deepPercent: snap.deepPercent,
                        corePercent: snap.corePercent,
                        remPercent: snap.remPercent,
                        colorScheme: colorScheme,
                        height: 10
                    )
                    HStack(spacing: 10) {
                        stageDotLabel(
                            HoloWidgetBrand.sleepDeep(for: colorScheme),
                            "深睡 \(stageDurationText(percent: snap.deepPercent)) (\(snap.deepPercent)%)"
                        )
                        stageDotLabel(
                            HoloWidgetBrand.sleepCore(for: colorScheme),
                            "核心 \(stageDurationText(percent: snap.corePercent))"
                        )
                        stageDotLabel(
                            HoloWidgetBrand.sleepREM(for: colorScheme),
                            "REM \(stageDurationText(percent: snap.remPercent))"
                        )
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }
            } else {
                HoloWidgetPrecisionRuler(
                    progress: snap.goalProgress,
                    markerFraction: nil,
                    fillColor: sleepAccent,
                    markerLabel: nil,
                    colorScheme: colorScheme,
                    trackHeight: 6
                )
                .frame(height: 16)
            }

            HStack(spacing: 8) {
                vitalColumn("夜间心率", snap.nightHeartRateText ?? "--", snap.nightHeartRateNote ?? "需手表", isPositive: false)
                HoloWidgetHairline(colorScheme: colorScheme, vertical: true).frame(height: 36)
                vitalColumn("呼吸频率", snap.nightRespiratoryText ?? "--", snap.nightRespiratoryNote ?? "需手表", isPositive: false)
                HoloWidgetHairline(colorScheme: colorScheme, vertical: true).frame(height: 36)
                vitalColumn("睡眠 HRV", snap.nightHRVText ?? "--", snap.nightHRVNote ?? "需手表", isPositive: snap.nightHRVText != nil)
            }
            .padding(.vertical, 11)

            HoloWidgetHairline(colorScheme: colorScheme)

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("24 小时身体负荷刻度尺")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textSecondary)
                    Spacer()
                    Text(snap.bodyLoadStatus.map { "当前 · \($0)" } ?? "静候手表采样")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(snap.bodyLoadStatus != nil ? successTint : textTertiary)
                }
                bodyLoadScaleView
                Text(snap.bodyLoadNote ?? "蓝带为昨晚恢复窗；醒后安静采样将自动绘制在右侧。")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .lineLimit(1)
            }
            .padding(.top, 11)
        }
        .padding(16)
    }

    private var bodyLoadScaleView: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let bandW = max(12, w * CGFloat(snap.sleepBandEndFraction))
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HoloWidgetBrand.inset(for: colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(HoloWidgetBrand.hairline(for: colorScheme), lineWidth: 0.5)
                    )

                // 昨晚睡眠恢复底带（排除日间采样）
                Rectangle()
                    .fill(HoloWidgetBrand.sleepCore(for: colorScheme).opacity(0.16))
                    .frame(width: bandW, height: h - 18)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Rectangle()
                    .stroke(style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                    .foregroundStyle(HoloWidgetBrand.sleepCore(for: colorScheme).opacity(0.7))
                    .frame(width: 1, height: h - 18)
                    .offset(x: bandW)

                // 醒后日间采样针（绝不落入睡眠恢复窗）
                ForEach(Array(snap.bodyLoadNeedles.enumerated()), id: \.offset) { _, needle in
                    let x = max(bandW + 6, min(w - 8, w * CGFloat(needle.hourFraction / 24.0)))
                    let needleH = max(8, (h - 28) * CGFloat(needle.heightFraction))
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(HoloWidgetBrand.bodyLoadColor(tierRaw: needle.tierRaw, colorScheme: colorScheme))
                        .frame(width: 2.5, height: needleH)
                        .offset(x: x - 1.25, y: h - 19 - needleH)
                }

                HStack {
                    Text("00:00")
                    Spacer()
                    Text("06:00")
                    Spacer()
                    Text("12:00")
                    Spacer()
                    Text("18:00")
                    Spacer()
                    Text("24:00")
                }
                .font(.system(size: 8, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(textTertiary)
                .padding(.horizontal, 8)
                .offset(y: h - 13)
            }
        }
        .frame(height: 76)
    }

    private func vitalColumn(_ title: String, _ value: String, _ note: String, isPositive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(textSecondary)
            Text(value)
                .font(.system(size: 14, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(isPositive ? successTint : textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(note)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stageDurationText(percent: Int) -> String {
        let minutes = max(0, Int((snap.sleepHours * Double(percent) / 100.0 * 60.0).rounded()))
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h\(String(format: "%02d", m))m"
    }

    private func stageDotLabel(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(textSecondary)
        }
    }

    // MARK: - 锁屏配件

    private var accessoryCircular: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.22), lineWidth: 3.5).padding(2)
            Circle()
                .trim(from: 0, to: max(0.04, snap.goalProgress))
                .stroke(Color.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(2)
            VStack(spacing: 0) {
                Text(snap.shortDurationText)
                    .font(.system(size: 13, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                Text("睡眠")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .widgetURL(healthURL)
        .widgetAccentable()
    }

    private var accessoryRectangular: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(snap.hasLastNight ? "昨晚 \(snap.durationText)" : "睡眠待同步")
                    .font(.system(size: 11.5, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer()
                Text(snap.hasLastNight ? snap.recoveryTitle : "--")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
            }
            if snap.hasStageData && (snap.deepPercent + snap.corePercent + snap.remPercent) > 0 {
                HoloWidgetSleepStageSummaryBar(
                    deepPercent: snap.deepPercent,
                    corePercent: snap.corePercent,
                    remPercent: snap.remPercent,
                    colorScheme: .dark,
                    height: 5,
                    lockScreenStyle: true
                )
            } else {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule().fill(Color.white).frame(width: geo.size.width * snap.goalProgress)
                    }
                }
                .frame(height: 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(healthURL)
        .widgetAccentable()
    }
}
