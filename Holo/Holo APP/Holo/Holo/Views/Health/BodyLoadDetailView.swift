//
//  BodyLoadDetailView.swift
//  Holo
//
//  身体负荷详情页（方向 A · 刻度留痕）：
//  1. 24 小时真实采样刻度轨 + 晨起恢复状态；
//  2. 一秒体感校准（区分生理兴奋与真实心累，支持顺手记入「想法」）；
//  3. 同日全生活记录对照（睡眠作息 / 咖啡账单 / 今日待办密度）；
//  4. 底层生理依据（吸收合并原「身体状态」页的静息心率、HRV、呼吸频率 30 天趋势与基线）；
//  5. Apple Watch 采样频率坦诚说明。
//

import SwiftUI

struct BodyLoadDetailView: View {
    @Binding var selectedDate: Date
    let nightRecord: HealthNightSleepRecord?
    let routineReview: HealthRoutineReview?
    let initialSnapshot: BodyLoadDaySnapshot?
    let initialVitals: [DailyVitals]
    let onCalibrationUpdated: (BodyLoadCalibrationRecord) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var repository = HealthRepository.shared

    @State private var snapshot: BodyLoadDaySnapshot?
    @State private var vitals: [DailyVitals] = []
    @State private var lifeClues: [BodyLoadLifeClue] = []
    @State private var calibration: BodyLoadCalibrationRecord?
    @State private var isLoading = true

    @State private var thoughtDraftTag: BodyLoadCalibrationTag?
    @State private var thoughtDraftText: String = ""
    @State private var showSamplingTip = false
    @State private var showHealthSettingsGuide = false

    private static let baselineMinPoints = 4

    private static let dateLabelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMdEEE")
        return f
    }()

    private static let vitalDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        if let snapshot {
                            heroSection(snapshot)

                            if snapshot.phase.readyTier != nil {
                                calibrationSection(snapshot)
                            }

                            if !lifeClues.isEmpty {
                                lifeCluesSection
                            }

                            vitalsBaselineSection

                            samplingTipEntry
                        } else if isLoading {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.top, 60)
                        }
                    }
                    .padding(.horizontal, HoloSpacing.page)
                    .padding(.bottom, HoloSpacing.xl)
                    .holoContentColumn(paintsBackground: false)
                }
            }
            .background(Color.holoToolBackground)

            if let tag = thoughtDraftTag, let snapshot {
                BodyLoadThoughtCaptureOverlay(
                    tag: tag,
                    peakWindowText: snapshot.peakWindowText,
                    draftText: $thoughtDraftText,
                    onSaveCalibrationOnly: {
                        let record = BodyLoadContextService.saveCalibration(tag: tag, for: selectedDate)
                        calibration = record
                        onCalibrationUpdated(record)
                        thoughtDraftTag = nil
                    },
                    onSaveToThought: {
                        try? BodyLoadContextService.saveCalibrationAsThought(
                            date: selectedDate,
                            snapshot: snapshot,
                            tag: tag,
                            draftText: thoughtDraftText
                        )
                        if let updated = BodyLoadContextService.loadCalibration(for: selectedDate) {
                            calibration = updated
                            onCalibrationUpdated(updated)
                        }
                        thoughtDraftTag = nil
                    },
                    onDismiss: {
                        thoughtDraftTag = nil
                    }
                )
            }

            if showSamplingTip {
                BodyLoadSamplingTipOverlay {
                    showSamplingTip = false
                }
            }
        }
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .swipeBackToDismiss(
            isEnabled: thoughtDraftTag == nil && !showSamplingTip,
            ignoreNavigationStack: true
        ) {
            dismiss()
        }
        .task {
            await loadAll()
        }
        .alert("请在苹果「健康」中开启权限", isPresented: $showHealthSettingsGuide) {
            Button("打开「健康」App") { openAppleHealthApp() }
            Button("好", role: .cancel) {}
        } message: {
            Text("系统已记录过 Holo 的授权请求，无法重复弹窗。请打开「健康」App →「共享」→「App」→「Holo」（或前往「设置 → App → 健康 → 数据访问与设备」），确认读取开关已开启。")
        }
    }

    // MARK: - 顶栏

    private var header: some View {
        HoloPageHeader(title: "身体负荷", style: .compact, onBack: { dismiss() }) {
            Text(Self.dateLabelFormatter.string(from: selectedDate))
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    // MARK: - 主结论与 24h 刻度轨

    private func heroSection(_ snapshot: BodyLoadDaySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: HoloSpacing.sm) {
                Text("与个人 30 天常态对比")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer(minLength: HoloSpacing.sm)
                Text(heroBadgeText(for: snapshot))
                    .holoText(.metadata)
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.holoToolInset)
                    .clipShape(Capsule())
            }
            .padding(.top, HoloSpacing.sm)

            Text(snapshot.phase.heroTitle)
                .font(.holoEditorialSerif(size: 32, bold: true))
                .foregroundStyle(snapshot.phase.semanticColor)
                .padding(.top, 6)

            Text(snapshot.detailLeadText)
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            HealthBodyLoadRulerView(
                snapshot: snapshot,
                rulerHeight: 72,
                showsLegend: true,
                axisStartLabel: "00:00 睡眠"
            )
            .padding(.top, 16)

            HoloHairlineDivider()
                .padding(.top, 16)
        }
    }

    private func heroBadgeText(for snapshot: BodyLoadDaySnapshot) -> String {
        switch snapshot.phase {
        case .buildingBaseline(let recorded, let required):
            return String(localized: "已积累 \(recorded) / \(required) 天")
        case .noWatchData:
            return String(localized: "需佩戴手表")
        case .ready:
            return snapshot.morningRecovery.badgeText
        }
    }

    // MARK: - 体感校准区

    private func calibrationSection(_ snapshot: BodyLoadDaySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HoloSectionHeader(
                "体感校准",
                detail: calibration?.savedToThought == true
                    ? String(localized: "已记入想法")
                    : String(localized: "区分生理兴奋与真实心累")
            )

            BodyLoadFlowChipsLayout(spacing: 8) {
                ForEach(BodyLoadCalibrationTag.allCases) { tag in
                    let isSelected = calibration?.tagRaw == tag.rawValue
                    Button {
                        HapticManager.light()
                        let record = BodyLoadContextService.saveCalibration(tag: tag, for: selectedDate)
                        calibration = record
                        onCalibrationUpdated(record)
                        if tag.suggestsThoughtCapture {
                            thoughtDraftText = BodyLoadContextService.defaultThoughtDraft(for: snapshot, tag: tag)
                            thoughtDraftTag = tag
                        }
                    } label: {
                        Text(tag.title)
                            .holoText(.metadata)
                            .fontWeight(isSelected ? .semibold : .medium)
                            .foregroundStyle(isSelected ? Color.holoToolOnAction : Color.holoToolText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(isSelected ? Color.holoToolAction : Color.holoToolSurface)
                            .clipShape(Capsule())
                            .overlay {
                                if !isSelected {
                                    Capsule()
                                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("health.bodyLoad.detail.calibration.\(tag.rawValue)")
                }
            }

            HoloHairlineDivider()
                .padding(.top, 6)
        }
        .padding(.top, 16)
    }

    // MARK: - 同日生活记录对照

    private var lifeCluesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HoloSectionHeader("同日生活记录对照", detail: String(localized: "仅列可核对事实"))

            ForEach(Array(lifeClues.enumerated()), id: \.element.id) { index, clue in
                HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.sm) {
                    Text(clue.timeText)
                        .holoText(.metadata)
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(width: 48, alignment: .leading)

                    Text(clue.summary)
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text(clue.moduleLabel)
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                }
                .padding(.vertical, 8)

                if index < lifeClues.count - 1 {
                    HoloHairlineDivider()
                }
            }

            HoloHairlineDivider()
                .padding(.top, 8)
        }
        .padding(.top, 16)
    }

    // MARK: - 底层生理依据（原 VitalsView 完整合并）

    private var hasAnyVitalsData: Bool {
        vitals.contains { $0.restingHeartRate != nil || $0.heartRateVariability != nil || $0.respiratoryRate != nil }
    }

    private var vitalsBaselineSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HoloSectionHeader("底层生理依据", detail: String(localized: "近 30 天个人基线"))

            if hasAnyVitalsData {
                vitalRow(
                    title: String(localized: "静息心率"),
                    subtitle: String(localized: "30 天趋势 vs 基线 \(baselineText(\.restingHeartRate))"),
                    unit: "bpm",
                    values: series(\.restingHeartRate)
                )
                vitalRow(
                    title: String(localized: "心率变异性"),
                    subtitle: String(localized: "HRV · 负荷与恢复常态"),
                    unit: "ms",
                    values: series(\.heartRateVariability)
                )
                vitalRow(
                    title: String(localized: "呼吸频率"),
                    subtitle: String(localized: "日均值 · 睡眠区间统计见睡眠详情"),
                    unit: String(localized: "次/分"),
                    values: series(\.respiratoryRate)
                )

                Text("心率偏高与 HRV 偏低同时出现，常与疲劳或恢复不足相关。均与自己的基线比较；趋势观察，非医疗建议。数据来自 Apple Watch。")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(HoloSpacing.md)
                    .background(Color.holoToolInset)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
            } else {
                vitalsEmptyState
            }
        }
        .padding(.top, 16)
    }

    private func vitalRow(title: String, subtitle: String, unit: String, values: [(date: Date, value: Double)]) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.sm) {
                Text(title)
                    .holoText(.body)
                    .foregroundStyle(Color.holoToolText)
                Spacer(minLength: HoloSpacing.sm)
                if let latest = values.last {
                    Text("\(String(format: "%.0f", latest.value)) \(unit)")
                        .holoText(.body)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                        .layoutPriority(1)
                } else {
                    Text("—")
                        .holoText(.body)
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
            }

            Text(subtitle)
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let latest = values.last {
                VitalsTrendChart(values: values, unit: unit, baseline: baseline(values))
                coverageText(values: values, latestDate: latest.date)
                    .holoText(.metadata)
            } else {
                Text("无数据")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .padding(HoloSpacing.md)
        .holoSurface()
    }

    private var vitalsEmptyState: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("暂无体征数据")
                .holoText(.body)
                .foregroundStyle(Color.holoToolText)

            Text("静息心率、心率变异性、夜间呼吸频率需要佩戴 Apple Watch 记录。已佩戴但仍为空，可尝试重新授权健康数据读取。")
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            Button("重新授权健康数据") {
                Task {
                    let outcome = await repository.requestOrCheckAuthorization()
                    if outcome == .openSystemSettings {
                        showHealthSettingsGuide = true
                    } else {
                        await loadAll()
                    }
                }
            }
            .buttonStyle(.holoPrimaryFullWidth)
            .padding(.top, 4)
        }
        .padding(.vertical, HoloSpacing.sm)
    }

    private func openAppleHealthApp() {
        #if canImport(UIKit)
        if let healthURL = URL(string: "x-apple-health://") {
            UIApplication.shared.open(healthURL) { opened in
                if !opened, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(settingsURL)
                }
            }
        } else if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(settingsURL)
        }
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.Health") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    private var samplingTipEntry: some View {
        Button {
            showSamplingTip = true
        } label: {
            HStack {
                Text("为什么白天采样有间隔？如何加密记录")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Text("查看说明 ›")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .accessibilityIdentifier("health.bodyLoad.samplingTip")
    }

    // MARK: - 数据加载与整形

    private func loadAll() async {
        snapshot = initialSnapshot
        vitals = initialVitals
        calibration = BodyLoadContextService.loadCalibration(for: selectedDate)

        if vitals.isEmpty {
            let calendar = Calendar.current
            let end = calendar.startOfDay(for: selectedDate)
            let start = calendar.date(byAdding: .day, value: -(HealthThresholds.vitalsWindowDays - 1), to: end) ?? end
            vitals = await repository.fetchVitalsRange(from: start, to: end)
        }

        #if DEBUG && targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        if env["HOLO_APP_STORE_SCREENSHOT_MODE"] == "1",
           let text = env["HOLO_POLISH_VITALS_POINTS"],
           let count = Int(text),
           (0...3).contains(count) {
            vitals = Array(vitals.suffix(count))
        }
        #endif

        if snapshot == nil {
            let dayData = await repository.fetchDayData(for: selectedDate)
            snapshot = await repository.fetchBodyLoadSnapshot(
                for: selectedDate,
                nightRecord: nightRecord,
                workouts: dayData.workoutSessions,
                vitals30Days: vitals
            )
        }

        lifeClues = await BodyLoadContextService.fetchLifeClues(
            for: selectedDate,
            nightRecord: nightRecord,
            routineReview: routineReview
        )
        isLoading = false
    }

    private func series(_ keyPath: KeyPath<DailyVitals, Double?>) -> [(date: Date, value: Double)] {
        vitals.compactMap { row in
            guard let value = row[keyPath: keyPath] else { return nil }
            return (row.date, value)
        }
    }

    private func baseline(_ values: [(date: Date, value: Double)]) -> Double? {
        guard values.count >= Self.baselineMinPoints else { return nil }
        return values.reduce(0.0) { $0 + $1.value } / Double(values.count)
    }

    private func baselineText(_ keyPath: KeyPath<DailyVitals, Double?>) -> String {
        guard let baseline = baseline(series(keyPath)) else { return "—" }
        return String(format: "%.0f", baseline)
    }

    private func coverageText(values: [(date: Date, value: Double)], latestDate: Date) -> some View {
        let newest = Self.vitalDayFormatter.string(from: latestDate)
        if values.count == 1 {
            return Text(String(localized: "1 天采样 · 最新 \(newest)"))
                .foregroundStyle(Color.holoToolTextSecondary)
        }
        let oldest = Self.vitalDayFormatter.string(from: values.first!.date)
        return Text(String(localized: "\(values.count) 天采样 · \(oldest)–\(newest)"))
            .foregroundStyle(Color.holoToolTextSecondary)
    }
}
