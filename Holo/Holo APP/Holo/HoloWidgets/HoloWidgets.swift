//
//  HoloWidgets.swift
//  HoloWidgets
//
//  iPhone / iPad 主屏幕小组件（语音启动 / 快捷控制台 / 本月收支 / 想法随机漫步）。
//  纸本高审美设计语言见 HoloWidgetChrome.swift。
//

import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Voice Launch · 呼吸光球（免费开放）

struct HoloVoiceLaunchWidget: Widget {
    let kind = HoloWidgetKind.voiceLaunch.rawValue

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HoloVoiceLaunchProvider()) { entry in
            HoloVoiceLaunchView(entry: entry)
        }
        .configurationDisplayName("HoloAI 语音启动")
        .description("打开 HoloAI，并直接弹出语音输入面板。")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

private struct HoloVoiceLaunchProvider: TimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<Date> {
        HoloWidgetEntry(date: Date(), value: Date(), entitlement: .plusPreview())
    }

    func getSnapshot(in context: Context, completion: @escaping (HoloWidgetEntry<Date>) -> Void) {
        completion(HoloWidgetEntry(date: Date(), value: Date(), entitlement: .plusPreview()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HoloWidgetEntry<Date>>) -> Void) {
        let entry = HoloWidgetEntry(date: Date(), value: Date(), entitlement: .plusPreview())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(60 * 60))))
    }
}

private struct HoloVoiceLaunchView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<Date>

    var body: some View {
        let primaryTint = HoloWidgetBrand.primary(for: colorScheme)
        let textPrimary = HoloWidgetBrand.textPrimary(for: colorScheme)
        let textSecondary = HoloWidgetBrand.textSecondary(for: colorScheme)
        let textTertiary = HoloWidgetBrand.textTertiary(for: colorScheme)

        Link(destination: URL(string: "holo://ai?voiceInput=true")!) {
            if family == .systemMedium {
                HStack(spacing: 14) {
                    voiceCore(size: 70)
                        .frame(width: 112)

                    HoloWidgetHairline(colorScheme: colorScheme, vertical: true)

                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 5) {
                            HoloWidgetSignalDot(color: primaryTint)
                            Text("HoloAI · 语音直达")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(textSecondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 0)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("问 Holo")
                                .font(HoloWidgetTypography.serif(20, weight: .bold))
                                .foregroundStyle(textPrimary)
                            Text("说话，是和 Holo 相处最省力的方式")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(textSecondary)
                                .lineLimit(2)
                                .lineSpacing(2)
                        }

                        Spacer(minLength: 0)

                        HoloWidgetTactileKey(style: .primary, colorScheme: colorScheme) {
                            HStack(spacing: 5) {
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("开始语音输入")
                                    .font(.system(size: 12, weight: .bold))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 31)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 5) {
                        HoloWidgetSignalDot(color: primaryTint)
                        Text("HoloAI")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(textSecondary)
                            .lineLimit(1)
                        Spacer()
                        Text("语音")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(textTertiary)
                    }

                    Spacer(minLength: 0)
                    voiceCore(size: 52)
                    Spacer(minLength: 0)

                    HoloWidgetTactileKey(style: .primary, colorScheme: colorScheme) {
                        HStack(spacing: 5) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text("问 Holo")
                                .font(.system(size: 12, weight: .bold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(14)
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    /// 呼吸光球：品牌核心三层错相位波浪环 + 径向核心
    private func voiceCore(size: CGFloat) -> some View {
        let accent = HoloWidgetBrand.primary(for: colorScheme)
        return ZStack {
            ForEach(0..<3, id: \.self) { index in
                OrganicWaveShape(phase: Double(index) * 0.9)
                    .stroke(
                        index == 0 ? accent : accent.opacity(index == 1 ? 0.40 : 0.22),
                        style: StrokeStyle(
                            lineWidth: index == 0 ? 2.0 : index == 1 ? 1.1 : 0.8,
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )
                    .frame(width: size + CGFloat(index * 14), height: size + CGFloat(index * 11))
            }

            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.white,
                            accent.opacity(0.45),
                            accent.opacity(0.12),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.38, y: 0.34),
                        startRadius: 0,
                        endRadius: size * 0.30
                    )
                )
                .frame(width: size * 0.46, height: size * 0.46)

            Circle()
                .fill(Color.white)
                .frame(width: size * 0.13, height: size * 0.13)
                .offset(x: size * 0.03, y: size * 0.02)
        }
        .frame(width: size + 28, height: size + 24)
    }
}

// MARK: - Quick Actions · 快捷控制台（免费开放，支持 S / M）

struct HoloQuickActionsWidget: Widget {
    let kind = HoloWidgetKind.quickActions.rawValue

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HoloQuickActionsProvider()) { entry in
            HoloQuickActionsView(entry: entry)
        }
        .configurationDisplayName("Holo 快捷控制台")
        .description("问 Holo、记一笔、写想法、加待办。")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

private struct HoloQuickActionsProvider: TimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloWidgetQuickActionsSnapshot> {
        HoloWidgetEntry(date: Date(), value: .defaultSnapshot(), entitlement: .plusPreview())
    }

    func getSnapshot(in context: Context, completion: @escaping (HoloWidgetEntry<HoloWidgetQuickActionsSnapshot>) -> Void) {
        completion(HoloWidgetEntry(date: Date(), value: .defaultSnapshot(), entitlement: .plusPreview()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HoloWidgetEntry<HoloWidgetQuickActionsSnapshot>>) -> Void) {
        let snapshot = HoloWidgetSnapshotStore().readQuickActions() ?? .defaultSnapshot()
        let entry = HoloWidgetEntry(date: Date(), value: snapshot, entitlement: .plusPreview())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(60 * 60))))
    }
}

private struct HoloQuickActionsView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloWidgetQuickActionsSnapshot>

    var body: some View {
        Group {
            if family == .systemSmall {
                smallGrid
            } else {
                mediumGrid
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    private var smallGrid: some View {
        let actions = Array(entry.value.actions.prefix(4))
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                if actions.indices.contains(0) { smallCell(actions[0]) }
                if actions.indices.contains(1) { smallCell(actions[1]) }
            }
            HStack(spacing: 8) {
                if actions.indices.contains(2) { smallCell(actions[2]) }
                if actions.indices.contains(3) { smallCell(actions[3]) }
            }
        }
        .padding(14)
    }

    private func smallCell(_ action: HoloWidgetQuickAction) -> some View {
        let isAccent = action == .askHolo
        return Link(destination: action.deepLink) {
            HoloWidgetTactileKey(style: isAccent ? .primary : .secondary, colorScheme: colorScheme, cornerRadius: 12) {
                VStack(spacing: 5) {
                    Image(systemName: action.paperIconName)
                        .font(.system(size: 16, weight: .medium))
                    Text(action.title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var mediumGrid: some View {
        let actions = Array(entry.value.actions.prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5.5) {
                HoloWidgetSignalDot(color: HoloWidgetBrand.info(for: colorScheme))
                Text("Holo 快捷")
                    .font(HoloWidgetTypography.serif(14.5, weight: .bold))
                    .foregroundStyle(HoloWidgetBrand.textPrimary(for: colorScheme))
                Spacer()
                Text("一键直达")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(HoloWidgetBrand.textTertiary(for: colorScheme))
            }

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    if actions.indices.contains(0) { mediumCell(actions[0]) }
                    if actions.indices.contains(1) { mediumCell(actions[1]) }
                }
                HStack(spacing: 8) {
                    if actions.indices.contains(2) { mediumCell(actions[2]) }
                    if actions.indices.contains(3) { mediumCell(actions[3]) }
                }
            }
        }
        .padding(16)
    }

    private func mediumCell(_ action: HoloWidgetQuickAction) -> some View {
        let isAccent = action == .askHolo
        return Link(destination: action.deepLink) {
            HoloWidgetTactileKey(style: isAccent ? .primary : .secondary, colorScheme: colorScheme, cornerRadius: 11) {
                HStack(spacing: 8) {
                    Image(systemName: action.paperIconName)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 20)
                    Text(action.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private extension HoloWidgetQuickAction {
    /// 线性克制图标，去重色填充感
    var paperIconName: String {
        switch self {
        case .askHolo: return "waveform"
        case .addTransaction: return "yensign.circle"
        case .recordThought: return "square.and.pencil"
        case .addTask: return "checklist"
        }
    }
}

// MARK: - Finance · 收支节奏（默认「今日可用」，可一键切换「本月大盘」，精密直线游标尺）

struct HoloFinanceWidget: Widget {
    let kind = HoloWidgetKind.finance.rawValue

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: HoloFinanceConfigIntent.self,
            provider: HoloFinanceProvider()
        ) { entry in
            HoloFinanceView(entry: entry)
        }
        .configurationDisplayName("收支节奏")
        .description("默认展示今日花销与日均可用，支持一键切换本月大盘与隐私隐藏。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct HoloFinanceDisplayValue {
    let snapshot: HoloWidgetFinanceSnapshot
    let hideAmount: Bool
    let viewMode: HoloWidgetFinanceViewMode
    let defaultMode: HoloWidgetFinanceViewMode
    let familyKey: String
}

private struct HoloFinanceProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloFinanceDisplayValue> {
        HoloWidgetEntry(
            date: Date(),
            value: HoloFinanceDisplayValue(
                snapshot: sampleFinance,
                hideAmount: false,
                viewMode: .today,
                defaultMode: .today,
                familyKey: familyKey(for: context.family)
            ),
            entitlement: .plusPreview()
        )
    }

    func snapshot(for configuration: HoloFinanceConfigIntent, in context: Context) async -> HoloWidgetEntry<HoloFinanceDisplayValue> {
        let baseDefault: HoloWidgetFinanceViewMode = (configuration.defaultMode == .month ? .month : .today)
        let fKey = familyKey(for: context.family)
        let mode = HoloWidgetSnapshotStore().resolvedFinanceViewMode(family: fKey, defaultMode: baseDefault)
        return HoloWidgetEntry(
            date: Date(),
            value: HoloFinanceDisplayValue(
                snapshot: sampleFinance,
                hideAmount: configuration.hideSensitiveAmount,
                viewMode: mode,
                defaultMode: baseDefault,
                familyKey: fKey
            ),
            entitlement: widgetEntitlement(for: context)
        )
    }

    func timeline(for configuration: HoloFinanceConfigIntent, in context: Context) async -> Timeline<HoloWidgetEntry<HoloFinanceDisplayValue>> {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        let snapshot = entitlement.isPlusActive ? (store.readFinance() ?? .empty(date: now)) : .empty(date: now)
        let baseDefault: HoloWidgetFinanceViewMode = (configuration.defaultMode == .month ? .month : .today)
        let fKey = familyKey(for: context.family)
        let mode = store.resolvedFinanceViewMode(family: fKey, defaultMode: baseDefault)
        let entry = HoloWidgetEntry(
            date: now,
            value: HoloFinanceDisplayValue(
                snapshot: snapshot,
                hideAmount: configuration.hideSensitiveAmount,
                viewMode: mode,
                defaultMode: baseDefault,
                familyKey: fKey
            ),
            entitlement: entitlement
        )
        return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30)))
    }

    private func familyKey(for family: WidgetFamily) -> String {
        switch family {
        case .systemSmall: return "small"
        case .systemLarge: return "large"
        default: return "medium"
        }
    }

    private var sampleFinance: HoloWidgetFinanceSnapshot {
        HoloWidgetFinanceSnapshot(
            monthExpense: 2_480,
            monthIncome: 18_500,
            monthBudget: 5_000,
            dayOfMonth: 14,
            daysInMonth: 30,
            weekExpense: (0..<7).map { offset in
                HoloWidgetDailyExpense(
                    weekdayText: [String(localized: "一"), String(localized: "二"), String(localized: "三"), String(localized: "四"), String(localized: "五"), String(localized: "六"), String(localized: "今")][offset],
                    amount: [120, 180, 68, 240, 145, 210, 68][offset],
                    isToday: offset == 6
                )
            },
            topCategories: [
                HoloWidgetCategorySpend(name: String(localized: "餐饮"), amount: 1_120, colorHex: "#D94E1F"),
                HoloWidgetCategorySpend(name: String(localized: "日用"), amount: 640, colorHex: "#41556C"),
                HoloWidgetCategorySpend(name: String(localized: "交通"), amount: 320, colorHex: "#356B49")
            ],
            updatedAt: Date()
        )
    }
}

private struct HoloFinanceView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloFinanceDisplayValue>

    private var finance: HoloWidgetFinanceSnapshot { entry.value.snapshot }
    private var hideAmount: Bool { entry.value.hideAmount }
    private var isTodayMode: Bool { entry.value.viewMode == .today }
    private var budgetRatio: Double? { finance.budgetProgress }

    var body: some View {
        Group {
            if entry.entitlement.isPlusActive {
                if family == .systemSmall {
                    Link(destination: URL(string: "holo://finance/analysis")!) { financeSmall }
                } else if family == .systemLarge {
                    financeLarge
                } else {
                    financeMedium
                }
            } else {
                HoloLockedWidgetView()
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    // MARK: Small（默认今日花销 + 直线进度尺）

    private var financeSmall: some View {
        let primaryVal = isTodayMode ? finance.todayExpense : finance.monthExpense
        let ratio = isTodayMode ? (finance.todayBudgetProgress ?? 0) : (budgetRatio ?? 0)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                HoloWidgetSignalDot(color: budgetTint)
                Text(isTodayMode ? "今日支出" : "\(monthLabel) · 支出")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Spacer()
                if (isTodayMode ? finance.todayBudgetProgress : budgetRatio) != nil {
                    Text("\(Int((ratio * 100).rounded()))%")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(textTertiary)
                }
            }

            Spacer(minLength: 0)

            Text(displayAmount(primaryVal))
                .font(HoloWidgetTypography.serif(30, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(textPrimary)
                .minimumScaleFactor(0.65)
                .lineLimit(1)

            if let sub = smallSubText {
                Text(sub)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .lineLimit(1)
                    .padding(.top, 5)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 5) {
                HoloWidgetPrecisionRuler(
                    progress: ratio,
                    markerFraction: isTodayMode
                        ? (finance.dailyAvailableBudget == nil ? nil : currentDayFraction)
                        : (budgetRatio == nil ? nil : finance.timeProgress),
                    fillColor: budgetTint,
                    markerLabel: nil,
                    colorScheme: colorScheme,
                    trackHeight: 5.5
                )
                .frame(height: 15)

                Text(smallFooterText)
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(14)
    }

    // MARK: Medium（一键切换今日可用 ↔ 本月大盘 + 精密直线游标尺）

    private var financeMedium: some View {
        let primaryVal = isTodayMode ? finance.todayExpense : finance.monthExpense
        let denomText: String = {
            if isTodayMode {
                return finance.dailyAvailableBudget.map { "/ 日均 \(displayAmount($0))" } ?? "· 未设预算"
            }
            return finance.monthBudget.map { "/ 预算 \(displayAmount($0))" } ?? "· 未设预算"
        }()
        let remTitle = isTodayMode ? "今日剩余" : "预算剩余"
        let remValue: String = {
            if isTodayMode {
                return finance.todayRemainingBudget.map { displayAmount($0) } ?? "--"
            }
            return remainingBudgetAmountText ?? "--"
        }()
        let ratio = isTodayMode ? (finance.todayBudgetProgress ?? 0) : (budgetRatio ?? 0)
        let cursor = isTodayMode ? currentDayFraction : finance.timeProgress
        let cursorText = isTodayMode ? currentHourText : "\(finance.dayOfMonth)日 · \(Int((finance.timeProgress * 100).rounded()))%"
        let nextMode = isTodayMode ? "month" : "today"

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5.5) {
                HoloWidgetSignalDot(color: budgetTint)
                Text(isTodayMode ? "今日花销与日均可用" : "本月收支与预算刻度")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Spacer()
                Button(intent: HoloFinanceToggleViewIntent(
                    targetMode: nextMode,
                    familyKey: entry.value.familyKey,
                    defaultModeRaw: entry.value.defaultMode.rawValue
                )) {
                    Text(isTodayMode ? "切本月大盘" : "切今日可用")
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

            Link(destination: URL(string: "holo://finance/analysis")!) {
                HStack(alignment: .firstTextBaseline) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(displayAmount(primaryVal))
                            .font(HoloWidgetTypography.serif(34, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(textPrimary)
                            .minimumScaleFactor(0.65)
                            .lineLimit(1)
                        Text(denomText)
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(textTertiary)
                            .lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(remTitle)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(textSecondary)
                        Text(remValue)
                            .font(.system(size: 13.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(incomeTint)
                    }
                }
            }

            Spacer(minLength: 4)

            HoloWidgetPrecisionRuler(
                progress: ratio,
                markerFraction: cursor,
                fillColor: budgetTint,
                markerLabel: cursorText,
                colorScheme: colorScheme,
                trackHeight: 7
            )
            .frame(height: 30)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    // MARK: Large（保留结构，换装精密直线标尺并支持一键切换）

    private var financeLarge: some View {
        let nextMode = isTodayMode ? "month" : "today"
        let rulerProgress = isTodayMode ? (finance.todayBudgetProgress ?? 0) : (budgetRatio ?? 0)
        let rulerMarker: Double? = isTodayMode
            ? (finance.dailyAvailableBudget == nil ? nil : currentDayFraction)
            : (budgetRatio == nil ? nil : finance.timeProgress)
        let rulerLabel = isTodayMode ? currentHourText : "月度进度 \(Int((finance.timeProgress * 100).rounded()))%"

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5.5) {
                HoloWidgetSignalDot(color: budgetTint)
                Text(isTodayMode ? "今日花销与日均可用" : "\(monthLabel) · 本月收支")
                    .font(HoloWidgetTypography.serif(15, weight: .bold))
                    .foregroundStyle(textPrimary)
                    .lineLimit(1)
                Spacer()
                Button(intent: HoloFinanceToggleViewIntent(
                    targetMode: nextMode,
                    familyKey: entry.value.familyKey,
                    defaultModeRaw: entry.value.defaultMode.rawValue
                )) {
                    Text(isTodayMode ? "切本月大盘" : "切今日可用")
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
            .padding(.bottom, 10)

            Link(destination: URL(string: "holo://finance/analysis")!) {
                VStack(alignment: .leading, spacing: 0) {
                    HoloWidgetHairline(colorScheme: colorScheme)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isTodayMode ? "今日支出" : "本月支出")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(textSecondary)
                                Text(displayAmount(isTodayMode ? finance.todayExpense : finance.monthExpense))
                                    .font(HoloWidgetTypography.serif(36, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(textPrimary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                if isTodayMode, let daily = finance.dailyAvailableBudget {
                                    financeKVRow(String(localized: "日均可用"), displayAmount(daily), tint: textPrimary)
                                    if let remaining = finance.todayRemainingBudget {
                                        financeKVRow(String(localized: "今日剩余"), displayAmount(remaining), tint: incomeTint)
                                    }
                                } else {
                                    financeKVRow(String(localized: "收入"), "+\(displayAmount(finance.monthIncome))", tint: incomeTint)
                                    if let remaining = remainingBudgetAmountText {
                                        financeKVRow(String(localized: "预算剩余"), remaining, tint: budgetTint)
                                    }
                                }
                            }
                            .frame(width: 150)
                        }

                        HoloWidgetPrecisionRuler(
                            progress: rulerProgress,
                            markerFraction: rulerMarker,
                            fillColor: budgetTint,
                            markerLabel: rulerLabel,
                            colorScheme: colorScheme,
                            trackHeight: 7
                        )
                        .frame(height: 30)
                    }
                    .padding(.vertical, 12)

                    HoloWidgetHairline(colorScheme: colorScheme)

                    if let weekExpense = finance.weekExpense, !weekExpense.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("近 7 日支出节奏")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(textSecondary)
                            HStack(alignment: .bottom, spacing: 6) {
                                let maxAmount = max(weekExpense.map(\.amount).max() ?? 0, 1)
                                ForEach(Array(weekExpense.enumerated()), id: \.offset) { _, day in
                                    VStack(spacing: 3) {
                                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                            .fill(day.isToday ? budgetTint : trackTint)
                                            .frame(height: max(4, CGFloat(day.amount / maxAmount) * 48))
                                            .frame(maxWidth: .infinity)
                                        Text(day.weekdayText)
                                            .font(.system(size: 9, weight: day.isToday ? .bold : .medium))
                                            .foregroundStyle(day.isToday ? budgetTint : textTertiary)
                                    }
                                }
                            }
                        }
                        .padding(.top, 12)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("本月尚未记账")
                                .font(HoloWidgetTypography.serif(14, weight: .bold))
                                .foregroundStyle(textPrimary)
                            Text("记下第一笔花销后，这里会呈现你的近 7 日节奏与主要去向。")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(textSecondary)
                        }
                        .padding(.top, 14)
                    }

                    Spacer(minLength: 0)

                    if let categories = finance.topCategories, !categories.isEmpty {
                        HoloWidgetHairline(colorScheme: colorScheme)
                            .padding(.bottom, 9)
                        HStack(spacing: 10) {
                            ForEach(Array(categories.prefix(3).enumerated()), id: \.offset) { _, category in
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(HoloWidgetBrand.color(fromHex: category.colorHex, colorScheme: colorScheme))
                                        .frame(width: 6, height: 6)
                                    Text("\(category.name) \(displayAmount(category.amount))")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(textSecondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                }
                                if category.name != categories.prefix(3).last?.name {
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
    }

    private func financeKVRow(_ title: String, _ value: String, tint: Color) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(textSecondary)
                .lineLimit(1)
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    // MARK: Tints & 文案

    private var smallFooterText: String {
        if !isTodayMode {
            return String(localized: "已过月度 \(Int((finance.timeProgress * 100).rounded()))%")
        }
        guard finance.dailyAvailableBudget != nil else {
            return String(localized: "未设月度预算")
        }
        let ratio = finance.todayBudgetProgress ?? 0
        if ratio > 1.0 {
            return String(localized: "超出日均线 · 留意节奏")
        }
        if ratio >= 0.85 {
            return String(localized: "接近日均线 · 节奏稳")
        }
        return String(localized: "低于日均线 · 节奏稳")
    }

    private var smallSubText: String? {
        if hideAmount { return String(localized: "隐私模式已开启") }
        if isTodayMode {
            return finance.dailyAvailableBudget.map { String(localized: "日均可用 \($0.currencyText)") }
        }
        return remainingBudgetText
    }

    private var currentDayFraction: Double {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: entry.date)
        return min(0.98, max(0.02, (Double(comps.hour ?? 12) + Double(comps.minute ?? 0) / 60.0) / 24.0))
    }

    private var currentHourText: String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: entry.date)
        return String(format: "此刻 %02d:%02d", comps.hour ?? 12, comps.minute ?? 0)
    }

    private func displayAmount(_ value: Double) -> String {
        hideAmount ? "¥****" : value.currencyText
    }

    private var monthLabel: String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM")
        return formatter.string(from: entry.date)
    }

    private var remainingBudgetText: String? {
        guard let budget = finance.monthBudget, budget > 0 else { return nil }
        if hideAmount {
            let pct = Int(((finance.budgetProgress ?? 0) * 100).rounded())
            return String(localized: "预算已用 \(pct)%")
        }
        let remaining = max(0, budget - finance.monthExpense)
        return String(localized: "剩余 \(remaining.currencyText)")
    }

    private var remainingBudgetAmountText: String? {
        guard let budget = finance.monthBudget, budget > 0 else { return nil }
        return hideAmount ? "¥****" : max(0, budget - finance.monthExpense).currencyText
    }

    private var statusTint: Color {
        if isTodayMode, (finance.todayBudgetProgress ?? 0) > 1.0 {
            return HoloWidgetBrand.error(for: colorScheme)
        }
        switch finance.budgetStatus {
        case .noBudget, .onTrack, .aheadOfTime:
            return HoloWidgetBrand.primary(for: colorScheme)
        case .overBudget:
            return HoloWidgetBrand.error(for: colorScheme)
        }
    }

    private var budgetTint: Color { statusTint }
    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
    private var incomeTint: Color { HoloWidgetBrand.success(for: colorScheme) }
    private var trackTint: Color { HoloWidgetBrand.progressTrack(for: colorScheme) }
}

// MARK: - Thought Memory · 想法随机漫步（纸本衬线引言卡）

struct HoloThoughtMemoryWidget: Widget {
    let kind = HoloWidgetKind.thoughtMemory.rawValue

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HoloThoughtMemoryProvider()) { entry in
            HoloThoughtMemoryView(entry: entry)
        }
        .configurationDisplayName("想法随机漫步")
        .description("从过往想法里带回一条关联回忆。")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct HoloThoughtMemoryProvider: TimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloWidgetThoughtMemorySnapshot?> {
        HoloWidgetEntry(date: Date(), value: sampleThought, entitlement: .plusPreview())
    }

    func getSnapshot(in context: Context, completion: @escaping (HoloWidgetEntry<HoloWidgetThoughtMemorySnapshot?>) -> Void) {
        completion(HoloWidgetEntry(
            date: Date(),
            value: sampleThought,
            entitlement: widgetEntitlement(for: context)
        ))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HoloWidgetEntry<HoloWidgetThoughtMemorySnapshot?>>) -> Void) {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        let snapshot: HoloWidgetThoughtMemorySnapshot? = entitlement.isPlusActive ? store.resolvedThoughtWalkItem(on: now) : nil
        let entry = HoloWidgetEntry(date: now, value: snapshot, entitlement: entitlement)
        completion(Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 60 * 6))))
    }

    private var sampleThought: HoloWidgetThoughtMemorySnapshot {
        HoloWidgetThoughtMemorySnapshot(
            thoughtId: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            createdAt: Date(),
            tags: [String(localized: "产品灵感"), String(localized: "自我观察")],
            excerpt: String(localized: "把脑子里转的念头先记下来，晚一点再回看，往往能发现当时没注意到的线索。"),
            sourceHint: String(localized: "来自一次夜间记录"),
            showsOriginalExcerpt: true
        )
    }
}

private struct HoloThoughtMemoryView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloWidgetThoughtMemorySnapshot?>

    var body: some View {
        Group {
            if entry.entitlement.isPlusActive {
                if let thought = entry.value {
                    Group {
                        if family == .systemLarge {
                            thoughtLarge(thought)
                        } else {
                            thoughtMedium(thought)
                        }
                    }
                    .widgetURL(thought.detailDeepLink)
                } else {
                    emptyState
                        .widgetURL(URL(string: "holo://thoughts/new")!)
                }
            } else {
                HoloLockedWidgetView()
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    private func thoughtMedium(_ thought: HoloWidgetThoughtMemorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5.5) {
                HoloWidgetSignalDot(color: accentTint)
                Text("过往想法")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Spacer()
                shuffleButton
            }

            quoteMark(size: 22)
                .padding(.top, 4)

            tagAwareBodyText(thought.displayText)
                .font(HoloWidgetTypography.serif(13.5, weight: .medium))
                .foregroundStyle(textPrimary)
                .lineSpacing(4)
                .lineLimit(3)
                .minimumScaleFactor(0.85)
                .layoutPriority(1)

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                Text(thought.createdAt.widgetDateText)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
                Spacer()
                tagRow(thought: thought, fontSize: 10)
            }
        }
        .padding(16)
    }

    private func thoughtLarge(_ thought: HoloWidgetThoughtMemorySnapshot) -> some View {
        GeometryReader { geo in
            let metrics = ThoughtMemoryMetrics(size: geo.size)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5.5) {
                    HoloWidgetSignalDot(color: accentTint)
                    Text("过往想法")
                        .font(.system(size: metrics.titleFontSize, weight: .semibold))
                        .foregroundStyle(textSecondary)
                    Spacer()
                    shuffleButton
                }

                quoteMark(size: metrics.quoteMarkSize)
                    .padding(.top, metrics.quoteTopPadding)

                Color.clear
                    .overlay(alignment: .topLeading) {
                        tagAwareBodyText(thought.displayText)
                            .font(HoloWidgetTypography.serif(metrics.bodyFontSize, weight: .medium))
                            .foregroundStyle(textPrimary)
                            .lineSpacing(metrics.bodyLineSpacing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .clipped()
                    .mask {
                        VStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(
                                colors: [.black, .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: metrics.bodyFontSize * 1.2 + metrics.bodyLineSpacing)
                        }
                    }
                    .padding(.top, 4)

                Text(thought.createdAt.widgetDateText + timeSuffix(thought.createdAt))
                    .font(.system(size: metrics.captionFontSize, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
                    .padding(.top, metrics.blockSpacing)

                tagRow(thought: thought, fontSize: metrics.tagFontSize)
                    .padding(.top, 8)

                HoloWidgetHairline(colorScheme: colorScheme)
                    .padding(.top, metrics.blockSpacing)

                HStack {
                    if !thought.showsOriginalExcerpt {
                        Text("原文已收好 · 隐私不出 App")
                            .font(.system(size: metrics.captionFontSize - 1, weight: .medium))
                            .foregroundStyle(textTertiary)
                    }
                    Spacer()
                    Text("回到那一天 →")
                        .font(.system(size: metrics.captionFontSize - 0.5, weight: .semibold))
                        .foregroundStyle(accentTint)
                }
                .padding(.top, 8)
            }
            .padding(metrics.padding)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5.5) {
                HoloWidgetSignalDot(color: accentTint)
                Text("过往想法")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
            Text("把脑子里转的念头记下来，过些日子再在这里重逢。")
                .font(HoloWidgetTypography.serif(15, weight: .bold))
                .foregroundStyle(textPrimary)
                .lineSpacing(4)
            Spacer(minLength: 0)
            Text("写第一条想法 →")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(accentTint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(16)
    }

    private struct ThoughtMemoryMetrics {
        let padding: CGFloat
        let titleFontSize: CGFloat
        let quoteMarkSize: CGFloat
        let quoteTopPadding: CGFloat
        let bodyFontSize: CGFloat
        let bodyLineSpacing: CGFloat
        let captionFontSize: CGFloat
        let tagFontSize: CGFloat
        let blockSpacing: CGFloat

        init(size: CGSize) {
            let scale = min(max(size.width / 360, 1), 2.3)
            padding = 16 * min(scale, 1.3)
            titleFontSize = 12 * min(scale, 1.15)
            quoteMarkSize = 48 * min(scale, 1.25)
            quoteTopPadding = 8 * min(scale, 1.2)
            captionFontSize = 11.5 * min(scale, 1.2)
            tagFontSize = 10 * min(scale, 1.2)
            blockSpacing = 11 * min(scale, 1.3)
            bodyFontSize = 15 * min(scale, 1.1)
            bodyLineSpacing = bodyFontSize * 0.35
        }
    }

    private var shuffleButton: some View {
        Button(intent: HoloThoughtWalkShuffleIntent()) {
            HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("换一条")
                        .font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
            }
        }
        .buttonStyle(.plain)
    }

    private func quoteMark(size: CGFloat) -> some View {
        Text("“")
            .font(HoloWidgetTypography.serif(size, weight: .bold))
            .foregroundStyle(accentTint.opacity(0.42))
            .frame(height: size * 0.42, alignment: .topLeading)
            .clipped()
    }

    private func tagRow(thought: HoloWidgetThoughtMemorySnapshot, fontSize: CGFloat) -> some View {
        let inlineNames = Self.inlineTagNames(in: thought.displayText)
        return HStack(spacing: 6) {
            ForEach(thought.tags.filter { !inlineNames.contains($0) }.prefix(2), id: \.self) { tag in
                Text("#\(tag)")
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(HoloWidgetBrand.inset(for: colorScheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(HoloWidgetBrand.hairline(for: colorScheme), lineWidth: 0.6)
                    )
            }
        }
    }

    private static let inlineTagRegex: NSRegularExpression = {
        let pattern = "#[\\p{L}][\\p{L}\\p{N}_]*(/[\\p{L}\\p{N}_]+)*"
        if let regex = try? NSRegularExpression(pattern: pattern) { return regex }
        guard let fallback = try? NSRegularExpression(pattern: "^$") else {
            preconditionFailure("NSRegularExpression init 不可用")
        }
        return fallback
    }()

    private func tagAwareBodyText(_ text: String) -> Text {
        let range = NSRange(text.startIndex..., in: text)
        let matches = Self.inlineTagRegex.matches(in: text, range: range)
        guard !matches.isEmpty else { return Text(text) }

        var segments: [Text] = []
        var cursor = text.startIndex
        for match in matches {
            guard let matchRange = Range(match.range, in: text) else { continue }
            if matchRange.lowerBound > cursor {
                segments.append(Text(String(text[cursor..<matchRange.lowerBound])))
            }
            segments.append(Text(String(text[matchRange])).foregroundColor(accentTint))
            cursor = matchRange.upperBound
        }
        if cursor < text.endIndex {
            segments.append(Text(String(text[cursor...])))
        }
        return segments.reduce(Text(""), +)
    }

    private static func inlineTagNames(in text: String) -> Set<String> {
        let range = NSRange(text.startIndex..., in: text)
        return Set(inlineTagRegex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map {
                String(text[$0]).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            }
        })
    }

    private func timeSuffix(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = " HH:mm"
        return formatter.string(from: date)
    }

    private var accentTint: Color { HoloWidgetBrand.primary(for: colorScheme) }
    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
}
