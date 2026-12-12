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
        Link(destination: URL(string: "holo://ai?voiceInput=true")!) {
            if family == .systemMedium {
                HStack(spacing: 18) {
                    voiceCore(size: 80)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("问 Holo")
                            .font(HoloWidgetTypography.serif(22, weight: .bold))
                            .foregroundStyle(HoloWidgetBrand.textPrimary(for: colorScheme))
                        Text("说话，是和 Holo 相处最省力的方式")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(HoloWidgetBrand.textSecondary(for: colorScheme))
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
            } else {
                VStack(spacing: 10) {
                    Spacer(minLength: 0)
                    voiceCore(size: 74)
                    VStack(spacing: 2) {
                        Text("问 Holo")
                            .font(HoloWidgetTypography.serif(16, weight: .bold))
                            .foregroundStyle(HoloWidgetBrand.textPrimary(for: colorScheme))
                        Text("语音输入")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HoloWidgetBrand.textSecondary(for: colorScheme))
                    }
                    Spacer(minLength: 0)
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
            VStack(spacing: 5) {
                Image(systemName: action.paperIconName)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isAccent ? HoloWidgetBrand.primary(for: colorScheme) : HoloWidgetBrand.textPrimary(for: colorScheme))
                Text(action.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isAccent ? HoloWidgetBrand.primary(for: colorScheme) : HoloWidgetBrand.textPrimary(for: colorScheme))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isAccent ? HoloWidgetBrand.primarySubtle(for: colorScheme) : HoloWidgetBrand.inset(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isAccent ? Color.clear : HoloWidgetBrand.hairline(for: colorScheme), lineWidth: 0.5)
            )
        }
    }

    private var mediumGrid: some View {
        let actions = Array(entry.value.actions.prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Holo 快捷")
                    .font(HoloWidgetTypography.serif(14.5, weight: .bold))
                    .foregroundStyle(HoloWidgetBrand.textPrimary(for: colorScheme))
                Spacer()
                Text("一键直达")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(HoloWidgetBrand.textTertiary(for: colorScheme))
            }

            VStack(spacing: 9) {
                HStack(spacing: 9) {
                    if actions.indices.contains(0) { mediumCell(actions[0]) }
                    if actions.indices.contains(1) { mediumCell(actions[1]) }
                }
                HStack(spacing: 9) {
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
            HStack(spacing: 9) {
                Image(systemName: action.paperIconName)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isAccent ? HoloWidgetBrand.primary(for: colorScheme) : HoloWidgetBrand.textPrimary(for: colorScheme))
                    .frame(width: 20)
                Text(action.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isAccent ? HoloWidgetBrand.primary(for: colorScheme) : HoloWidgetBrand.textPrimary(for: colorScheme))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isAccent ? HoloWidgetBrand.primarySubtle(for: colorScheme) : HoloWidgetBrand.inset(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isAccent ? Color.clear : HoloWidgetBrand.hairline(for: colorScheme), lineWidth: 0.5)
            )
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

// MARK: - Finance · 本月收支（接通长按隐藏具体金额 + 跨天刷新 + 纸本化）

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
        .configurationDisplayName("本月收支")
        .description("查看本月收入、支出和预算节奏；长按编辑可隐藏具体金额。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct HoloFinanceDisplayValue {
    let snapshot: HoloWidgetFinanceSnapshot
    let hideAmount: Bool
}

private struct HoloFinanceProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloFinanceDisplayValue> {
        HoloWidgetEntry(
            date: Date(),
            value: HoloFinanceDisplayValue(snapshot: sampleFinance, hideAmount: false),
            entitlement: .plusPreview()
        )
    }

    func snapshot(for configuration: HoloFinanceConfigIntent, in context: Context) async -> HoloWidgetEntry<HoloFinanceDisplayValue> {
        HoloWidgetEntry(
            date: Date(),
            value: HoloFinanceDisplayValue(snapshot: sampleFinance, hideAmount: configuration.hideSensitiveAmount),
            entitlement: widgetEntitlement(for: context)
        )
    }

    func timeline(for configuration: HoloFinanceConfigIntent, in context: Context) async -> Timeline<HoloWidgetEntry<HoloFinanceDisplayValue>> {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        let snapshot = entitlement.isPlusActive ? (store.readFinance() ?? .empty(date: now)) : .empty(date: now)
        let entry = HoloWidgetEntry(
            date: now,
            value: HoloFinanceDisplayValue(snapshot: snapshot, hideAmount: configuration.hideSensitiveAmount),
            entitlement: entitlement
        )
        return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30)))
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
                    amount: [120, 180, 68, 240, 145, 210, 165][offset],
                    isToday: offset == 6
                )
            },
            topCategories: [
                HoloWidgetCategorySpend(name: String(localized: "餐饮"), amount: 1_120, colorHex: "#EA580C"),
                HoloWidgetCategorySpend(name: String(localized: "日用"), amount: 640, colorHex: "#40546B"),
                HoloWidgetCategorySpend(name: String(localized: "交通"), amount: 320, colorHex: "#3A6E4D")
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
    private var budgetRatio: Double? { finance.budgetProgress }

    var body: some View {
        Group {
            if entry.entitlement.isPlusActive {
                Link(destination: URL(string: "holo://finance/analysis")!) {
                    if family == .systemSmall {
                        financeSmall
                    } else if family == .systemLarge {
                        financeLarge
                    } else {
                        financeMedium
                    }
                }
            } else {
                HoloLockedWidgetView()
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    // MARK: Small

    private var financeSmall: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(monthLabel) · 支出")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(textSecondary)
            Text(displayAmount(finance.monthExpense))
                .font(.system(size: 25, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(textPrimary)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .padding(.top, 4)

            if let remaining = remainingBudgetText {
                Text(remaining)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, 4)
            } else if finance.monthExpense == 0 {
                Text("本月尚未记账")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(textTertiary)
                    .padding(.top, 4)
            }

            Spacer(minLength: 0)

            HStack(alignment: .bottom) {
                Text(entry.date.widgetDateText)
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
                Spacer(minLength: 0)
                if let ratio = budgetRatio {
                    ZStack {
                        HoloWidgetRingGauge(
                            progress: ratio,
                            lineWidth: 6.5,
                            trackColor: trackTint,
                            progressColor: budgetTint,
                            markerFraction: finance.timeProgress,
                            markerFill: markerFill
                        )
                        Text("\(Int((ratio * 100).rounded()))%")
                            .font(.system(size: 11, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(textPrimary)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(width: 54, height: 54)
                }
            }
        }
        .padding(14)
    }

    // MARK: Medium

    private var financeMedium: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(monthLabel) · 本月支出")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Text(displayAmount(finance.monthExpense))
                    .font(.system(size: 28, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(textPrimary)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .padding(.top, 4)

                Spacer(minLength: 0)

                HStack(spacing: 5) {
                    Text("收入")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(textSecondary)
                    Text("+\(displayAmount(finance.monthIncome))")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(finance.monthIncome > 0 ? incomeTint : textTertiary)
                }

                Text(statusText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(budgetRatio == nil ? textTertiary : statusTint)
                    .padding(.top, 3)
            }

            Spacer(minLength: 0)

            ZStack {
                HoloWidgetRingGauge(
                    progress: budgetRatio ?? 0,
                    lineWidth: 7,
                    trackColor: trackTint,
                    progressColor: budgetTint,
                    markerFraction: budgetRatio == nil ? nil : finance.timeProgress,
                    markerFill: markerFill
                )
                if let ratio = budgetRatio {
                    VStack(spacing: 1) {
                        Text("\(Int((ratio * 100).rounded()))%")
                            .font(.system(size: 16.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(textPrimary)
                            .minimumScaleFactor(0.7)
                        Text("预算已用")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(textSecondary)
                    }
                } else {
                    Text("无预算")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textTertiary)
                }
            }
            .frame(width: 92, height: 92)
        }
        .padding(16)
    }

    // MARK: Large

    private var financeLarge: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(monthLabel) · 本月收支")
                    .font(HoloWidgetTypography.serif(15.5, weight: .bold))
                    .foregroundStyle(textPrimary)
                Spacer()
                Text(entry.date.widgetDateText)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textTertiary)
            }
            .padding(.bottom, 10)

            HoloWidgetHairline(colorScheme: colorScheme)

            HStack(alignment: .center, spacing: 18) {
                ZStack {
                    HoloWidgetRingGauge(
                        progress: budgetRatio ?? 0,
                        lineWidth: 7.5,
                        trackColor: trackTint,
                        progressColor: budgetTint,
                        markerFraction: budgetRatio == nil ? nil : finance.timeProgress,
                        markerFill: markerFill
                    )
                    if let ratio = budgetRatio {
                        VStack(spacing: 1) {
                            Text("\(Int((ratio * 100).rounded()))%")
                                .font(.system(size: 17, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(textPrimary)
                            Text("预算已用")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(textSecondary)
                        }
                    } else {
                        Text("无预算")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(textTertiary)
                    }
                }
                .frame(width: 100, height: 100)

                VStack(alignment: .leading, spacing: 8) {
                    financeKVRow(String(localized: "支出"), displayAmount(finance.monthExpense), tint: textPrimary)
                    financeKVRow(String(localized: "收入"), "+\(displayAmount(finance.monthIncome))", tint: incomeTint)
                    if let remaining = remainingBudgetAmountText {
                        financeKVRow(String(localized: "预算剩余"), remaining, tint: budgetTint)
                    }
                    financeKVRow(
                        String(localized: "时间进度"),
                        "\(Int((finance.timeProgress * 100).rounded()))%",
                        tint: textSecondary
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
                                    .frame(height: max(4, CGFloat(day.amount / maxAmount) * 42))
                                    .frame(maxWidth: .infinity)
                                Text(day.weekdayText)
                                    .font(.system(size: 9, weight: day.isToday ? .bold : .medium))
                                    .foregroundStyle(day.isToday ? budgetTint : textTertiary)
                            }
                        }
                    }
                }
                .padding(.top, 11)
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
        .padding(16)
    }

    private func financeKVRow(_ title: String, _ value: String, tint: Color) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(textSecondary)
                .lineLimit(1)
            Spacer()
            Text(value)
                .font(.system(size: 13.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    // MARK: Tints & 文案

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

    private var statusText: String {
        if hideAmount, let ratio = budgetRatio {
            return String(localized: "隐私模式 · 预算已用 \(Int((ratio * 100).rounded()))%")
        }
        switch finance.budgetStatus {
        case .noBudget: return String(localized: "未设预算 · 随时记一笔")
        case .onTrack: return String(localized: "节奏正常 · 预算已用 \(Int(((finance.budgetProgress ?? 0) * 100).rounded()))%")
        case .aheadOfTime: return String(localized: "花得略快 · 预算已用 \(Int(((finance.budgetProgress ?? 0) * 100).rounded()))%")
        case .overBudget: return String(localized: "已超预算")
        }
    }

    private var statusTint: Color {
        switch finance.budgetStatus {
        case .noBudget, .onTrack, .aheadOfTime:
            return HoloWidgetBrand.primary(for: colorScheme)
        case .overBudget:
            return HoloWidgetBrand.error(for: colorScheme)
        }
    }

    private var budgetTint: Color { statusTint }
    private var markerFill: Color { HoloWidgetBrand.background(for: colorScheme) }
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
            HStack {
                Text("过往想法")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(textSecondary)
                Spacer()
                shuffleButton(iconSize: 12.5, frameSize: CGSize(width: 30, height: 22))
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
                HStack {
                    Text("过往想法")
                        .font(.system(size: metrics.titleFontSize, weight: .semibold))
                        .foregroundStyle(textSecondary)
                    Spacer()
                    shuffleButton(
                        iconSize: metrics.titleFontSize,
                        frameSize: CGSize(width: 32, height: 24)
                    )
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
            Text("过往想法")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(textSecondary)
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

    private func shuffleButton(iconSize: CGFloat, frameSize: CGSize) -> some View {
        Button(intent: HoloThoughtWalkShuffleIntent()) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(textSecondary)
                .frame(width: frameSize.width, height: frameSize.height)
                .contentShape(Rectangle())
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
                    .background(HoloWidgetBrand.inset(for: colorScheme))
                    .clipShape(Capsule())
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
