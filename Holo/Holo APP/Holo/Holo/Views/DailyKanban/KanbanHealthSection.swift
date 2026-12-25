//
//  KanbanHealthSection.swift
//  Holo
//
//  今日看板 — 健康数据卡片（睡眠/步数/站立）
//

import SwiftUI

struct KanbanHealthSection: View {

    @ObservedObject var healthRepo: HealthRepository
    /// 睡眠行入口：进入该结束日的睡眠详情（HomeView 提供；未提供时该行只展示不可点）
    var onOpenSleepNight: ((Date) -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            sectionHeader

            VStack(spacing: 12) {
                if healthRepo.dataSourceState == .notRequested {
                    connectHealthCard
                }
                healthRings
                sleepDetail
            }
            .padding(16)
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            .overlay(RoundedRectangle(cornerRadius: HoloRadius.lg).stroke(Color.holoBorder, lineWidth: 1))
            .shadow(color: HoloShadow.card, radius: 4, y: 1)
        }
    }

    private var sectionHeader: some View {
        HStack {
            Label("健康数据", systemImage: "heart.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.holoTextPrimary)
            Spacer()
        }
        .padding(.horizontal, 4)
    }

    private var healthRings: some View {
        let snapshot = healthRepo.dashboardSnapshot
        return HStack(spacing: 8) {
            healthRingItem(
                icon: "🛏️",
                snapshot: snapshot.sleep,
                color: .holoPurple
            )
            healthRingItem(
                icon: "🚶",
                snapshot: snapshot.steps,
                color: .holoSuccess
            )
            healthRingItem(
                icon: snapshot.standOrActivity.type == .activeMinutes ? "🏃" : "🧍",
                snapshot: snapshot.standOrActivity,
                color: .holoInfo
            )
        }
    }

    private func healthRingItem(
        icon: String,
        snapshot: HealthMetricSnapshot,
        color: Color
    ) -> some View {
        let availability = effectiveAvailability(for: snapshot)
        return VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(Color.holoDivider, lineWidth: 5)
                    .frame(width: 48, height: 48)

                Circle()
                    .trim(from: 0, to: availability == .available ? snapshot.progress : 0)
                    .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .frame(width: 48, height: 48)
                    .rotationEffect(.degrees(-90))

                Text(icon)
                    .font(.system(size: 16))
            }

            (Text(availability == .available ? snapshot.type.formatValue(snapshot.value) : "--")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                + Text(" \(snapshot.type.unit)").font(.system(size: 10)).foregroundColor(.holoTextSecondary))
                .foregroundColor(.holoTextPrimary)

            Text(availabilityText(availability, fallback: snapshot.targetText))
                .font(.holoTinyLabel)
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.holoBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    private var connectHealthCard: some View {
        HStack(spacing: HoloSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("连接 Apple Health")
                    .font(.holoCaption)
                    .fontWeight(.semibold)
                    .foregroundColor(.holoTextPrimary)
                Text("授权后只读同步步数、睡眠和活动数据")
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextSecondary)
            }

            Spacer()

            Button("去授权") {
                healthRepo.requestAuthorization()
            }
            .font(.holoLabel)
            .fontWeight(.semibold)
            .foregroundColor(.holoPrimary)
        }
        .padding(HoloSpacing.sm)
        .background(Color.holoPrimary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    private var sleepDetail: some View {
        let availability = effectiveAvailability(for: healthRepo.dashboardSnapshot.sleep)
        return Button {
            // 进入同一结束日的睡眠详情（与这里展示的是同一条按晚记录）
            if availability == .available, let record = healthRepo.lastNightSleep {
                onOpenSleepNight?(record.endDate)
            }
        } label: {
            sleepDetailContent(availability: availability)
        }
        .buttonStyle(.plain)
        .padding(.top, 10)
    }

    @ViewBuilder
    private func sleepDetailContent(availability: HealthMetricAvailability) -> some View {
        let record = availability == .available ? healthRepo.lastNightSleep : nil
        // 开关关闭时回到原界面：时长标题 + 良好／一般／不足
        let outcome: HealthSleepScore.Outcome? = HealthSleepScore.isEnabled
            ? record.map {
                HealthSleepScore.evaluate(record: $0, goalSeconds: HealthMetricType.sleep.dailyGoal * 3600, now: Date())
            }
            : nil
        HStack(spacing: 10) {
            Text("🌙")
                .font(.system(size: 22))

            VStack(alignment: .leading, spacing: 2) {
                Text(
                    availability == .available
                        ? sleepTitle(record: record, outcome: outcome)
                        : sleepUnavailableTitle(availability)
                )
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.holoTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                Text("健康数据由 Apple Health 提供")
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextSecondary)
            }

            Spacer(minLength: 0)

            if availability == .available {
                sleepTrailing(record: record, outcome: outcome)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sleepAccessibilityLabel(record: record, outcome: outcome))
    }

    /// 右侧：有分给分数（不着红绿）；无分给短原因；开关关闭给原质量标签
    @ViewBuilder
    private func sleepTrailing(record: HealthNightSleepRecord?, outcome: HealthSleepScore.Outcome?) -> some View {
        switch outcome {
        case .scored(let scored):
            Text("\(scored.total)分")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.holoTextPrimary.opacity(0.08))
                .foregroundColor(.holoTextPrimary)
                .clipShape(Capsule())
        case .unavailable(let reason):
            Text(reason.shortText)
                .font(.system(size: 12))
                .foregroundColor(.holoTextSecondary)
        case nil:
            Text(sleepQualityLabel)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(sleepQualityColor.opacity(0.15))
                .foregroundColor(sleepQualityColor)
                .clipShape(Capsule())
        }
    }

    // MARK: - Helpers

    /// 底部睡眠明细行：有主睡眠时严格报「昨晚睡眠」（主睡眠）；仅小睡或双长睡时展示当日总睡眠，不留空白
    private var sleepDetailHours: Double? {
        guard let record = healthRepo.lastNightSleep else { return nil }
        return record.mainSession?.asleepHours ?? record.totalAsleepHours
    }

    /// 开关开启：有主睡眠报「主睡眠 时长」，无主睡眠报当日总睡眠；往日的记录带日期，不冒充今天
    private func sleepTitle(record: HealthNightSleepRecord?, outcome: HealthSleepScore.Outcome?) -> String {
        guard let record else { return "" }
        let isToday = Calendar.current.isDateInToday(record.endDate)
        let datePrefix = isToday ? "" : Self.dayFormatter.string(from: record.endDate) + " "
        let mainText = record.mainSession.map { HealthSleepScoreText.durationText(seconds: $0.asleepSeconds) }
        if let mainText {
            return String(localized: "\(datePrefix)主睡眠 \(mainText)")
        }
        let totalText = record.totalAsleepHours.map { String(format: "%.1f", $0) } ?? "0.0"
        return isToday
            ? String(localized: "今日睡眠 \(totalText) 小时")
            : String(localized: "\(datePrefix)睡眠 \(totalText) 小时")
    }

    /// 开关关闭时的原标题
    private var sleepTitle: String {
        guard let record = healthRepo.lastNightSleep, let displayHours = sleepDetailHours else { return "" }
        let hours = String(format: "%.1f", displayHours)
        if Calendar.current.isDateInToday(record.endDate) {
            return record.mainSession != nil
                ? String(localized: "昨晚睡眠 \(hours) 小时")
                : String(localized: "今日睡眠 \(hours) 小时")
        }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return String(localized: "\(formatter.string(from: record.endDate)) 睡了 \(hours) 小时")
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    private func sleepAccessibilityLabel(record: HealthNightSleepRecord?, outcome: HealthSleepScore.Outcome?) -> String {
        guard let record else { return sleepUnavailableTitle(.noData) }
        if case .scored(let scored) = outcome {
            return String(localized: "主睡眠评分 \(scored.total) 分。\(HealthSleepScoreText.summaryText(for: scored))")
        }
        let title = sleepTitle(record: record, outcome: outcome)
        if case .unavailable(let reason) = outcome {
            return String(localized: "\(title)。\(reason.text)")
        }
        return title
    }

    private var sleepQualityLabel: String {
        let hours = sleepDetailHours ?? 0
        if hours >= HealthThresholds.sleepQualityGoodHours { return String(localized: "良好") }
        if hours >= HealthThresholds.sleepQualityFairHours { return String(localized: "一般") }
        return String(localized: "不足")
    }

    private var sleepQualityColor: Color {
        let hours = sleepDetailHours ?? 0
        if hours >= HealthThresholds.sleepQualityGoodHours { return .holoSuccess }
        if hours >= HealthThresholds.sleepQualityFairHours { return Color.orange }
        return .holoError
    }

    private func effectiveAvailability(for snapshot: HealthMetricSnapshot) -> HealthMetricAvailability {
        switch healthRepo.dataSourceState {
        case .notRequested, .denied:
            return .unauthorized
        case .unavailable:
            return .unsupported
        case .connected, .partiallyConnected:
            return snapshot.availability
        }
    }

    private func availabilityText(_ availability: HealthMetricAvailability, fallback: String) -> String {
        switch availability {
        case .available:
            return fallback
        case .unauthorized:
            return String(localized: "未授权")
        case .noData:
            return String(localized: "暂无数据")
        case .unsupported:
            return String(localized: "暂不支持")
        }
    }

    private func sleepUnavailableTitle(_ availability: HealthMetricAvailability) -> String {
        switch availability {
        case .available:
            return ""
        case .unauthorized:
            return String(localized: "尚未授权睡眠数据")
        case .noData:
            return String(localized: "昨晚暂无睡眠数据")
        case .unsupported:
            return String(localized: "当前设备不支持睡眠数据")
        }
    }
}
