//
//  HoloDailyKanbanWidget.swift
//  HoloWidgets
//
//  负一屏大号小组件「今日全览」（systemLarge · 方案 A：今日行动控制台）。
//  1:1 对照 2026-12-02 原型：报头 + 三栏生活指标 + 待办/习惯就地行动区 + 底部三联快捷条。
//

import AppIntents
import SwiftUI
import WidgetKit

struct HoloDailyKanbanWidget: Widget {
    let kind = HoloWidgetKind.dailyKanban.rawValue

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: HoloDailyKanbanConfigIntent.self,
            provider: HoloDailyKanbanProvider()
        ) { entry in
            HoloDailyKanbanView(entry: entry)
        }
        .configurationDisplayName("今日全览")
        .description("负一屏与桌面大卡：一屏看清今日收支、习惯与待办，支持直接勾选打卡与快捷录入。")
        .supportedFamilies([.systemLarge])
        .contentMarginsDisabled()
    }
}

private struct HoloDailyKanbanValue {
    let finance: HoloWidgetFinanceSnapshot
    let habit: HoloWidgetHabitSnapshot
    let todo: HoloWidgetTodoSnapshot
    let health: HoloWidgetHealthSnapshot?
    let sleep: HoloWidgetSleepSnapshot?
    let anniversary: HoloWidgetAnniversarySnapshot
    let goal: HoloWidgetGoalSnapshot
    let hideAmount: Bool

    static func sample(hideAmount: Bool = false) -> HoloDailyKanbanValue {
        HoloDailyKanbanValue(
            finance: HoloWidgetFinanceSnapshot(
                monthExpense: 2_480,
                monthIncome: 18_500,
                monthBudget: 5_000,
                dayOfMonth: 14,
                daysInMonth: 30,
                weekExpense: nil,
                topCategories: nil,
                updatedAt: Date()
            ),
            habit: .sample(),
            todo: .sample(),
            health: .sample(),
            sleep: .sample(),
            anniversary: .sample(),
            goal: .sample(),
            hideAmount: hideAmount
        )
    }
}

private struct HoloDailyKanbanProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloDailyKanbanValue> {
        HoloWidgetEntry(date: Date(), value: .sample(), entitlement: .plusPreview())
    }

    func snapshot(for configuration: HoloDailyKanbanConfigIntent, in context: Context) async -> HoloWidgetEntry<HoloDailyKanbanValue> {
        HoloWidgetEntry(
            date: Date(),
            value: .sample(hideAmount: configuration.hideSensitiveAmount),
            entitlement: widgetEntitlement(for: context)
        )
    }

    func timeline(for configuration: HoloDailyKanbanConfigIntent, in context: Context) async -> Timeline<HoloWidgetEntry<HoloDailyKanbanValue>> {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()

        guard entitlement.isPlusActive else {
            let entry = HoloWidgetEntry(
                date: now,
                value: HoloDailyKanbanValue(
                    finance: .empty(date: now),
                    habit: .empty(date: now),
                    todo: .empty(date: now),
                    health: nil,
                    sleep: nil,
                    anniversary: .empty(date: now),
                    goal: .empty(date: now),
                    hideAmount: configuration.hideSensitiveAmount
                ),
                entitlement: entitlement
            )
            return Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30)))
        }

        let (habit, todo) = await MainActor.run {
            let h = HoloWidgetDataStore.shared.freshHabitSnapshot(now: now, store: store)
            let t = HoloWidgetDataStore.shared.freshTodoSnapshot(now: now, store: store)
            return (h, t)
        }
        let finance = store.readFinance() ?? .empty(date: now)
        let health = store.readHealth()
        let sleep = store.readSleep()
        let anniversary = store.readAnniversary() ?? .empty(date: now)
        let goal = store.readGoal() ?? .empty(date: now)

        let entry = HoloWidgetEntry(
            date: now,
            value: HoloDailyKanbanValue(
                finance: finance,
                habit: habit,
                todo: todo,
                health: health,
                sleep: sleep,
                anniversary: anniversary,
                goal: goal,
                hideAmount: configuration.hideSensitiveAmount
            ),
            entitlement: entitlement
        )
        // 预先排程下一个时段切换（11:00 / 20:00 / 00:02）
        let cal = Calendar.current
        var refreshAt = nextWidgetRefreshDate(from: now, interval: 60 * 30)
        for hour in [11, 20] {
            if let boundary = cal.nextDate(after: now, matching: DateComponents(hour: hour, minute: 0), matchingPolicy: .nextTime) {
                refreshAt = min(refreshAt, boundary)
            }
        }
        return Timeline(entries: [entry], policy: .after(refreshAt))
    }
}

private struct HoloDailyKanbanView: View {
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloDailyKanbanValue>

    private var value: HoloDailyKanbanValue { entry.value }

    var body: some View {
        Group {
            if entry.entitlement.isPlusActive {
                VStack(alignment: .leading, spacing: 0) {
                    headerSection
                    HoloWidgetHairline(colorScheme: colorScheme)
                    metricsSection
                    HoloWidgetHairline(colorScheme: colorScheme)
                    actionBodySection
                    HoloWidgetHairline(colorScheme: colorScheme)
                    quickBarSection
                }
                .padding(16)
            } else {
                HoloLockedWidgetView()
            }
        }
        .holoWidgetBackground(colorScheme: colorScheme)
    }

    // MARK: ① 顶部报头（含清晨/白天/夜间动态时段徽标）

    private enum DayPeriod {
        case morning, day, night
    }

    private var period: DayPeriod {
        let hour = Calendar.current.component(.hour, from: entry.date)
        if hour < 11 { return .morning }
        if hour < 20 { return .day }
        return .night
    }

    private var periodLabel: String {
        switch period {
        case .morning: return String(localized: "清晨焦点")
        case .day: return String(localized: "白天推进")
        case .night: return String(localized: "夜间收尾")
        }
    }

    private var headerSection: some View {
        Link(destination: URL(string: "holo://home")!) {
            HStack(spacing: 6) {
                HoloWidgetSignalDot(color: primaryTint)
                Text("\(entry.date.widgetMonthDayCN) · \(entry.date.widgetWeekdayCN)")
                    .font(HoloWidgetTypography.serif(15.5, weight: .bold))
                    .foregroundStyle(textPrimary)
                Spacer()
                Text(periodLabel)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(primaryTint)
            }
        }
        .padding(.bottom, 10)
    }

    // MARK: ② 三栏生活指标（随清晨 / 白天 / 夜间动态聚焦）

    private var metricsSection: some View {
        HStack(spacing: 10) {
            // 第一栏：清晨聚焦昨晚睡眠；白天聚焦今日支出；夜间聚焦待收尾
            switch period {
            case .morning:
                if let sleep = value.sleep, sleep.hasLastNight {
                    Link(destination: URL(string: "holo://health")!) {
                        metricColumn(
                            label: String(localized: "昨晚睡眠"),
                            value: sleep.durationText,
                            valueUnit: nil,
                            isAccent: false,
                            subtitle: sleep.recoveryTitle,
                            subtitleColor: sleep.isRecoveryPositive ? successTint : textSecondary
                        )
                    }
                } else {
                    defaultFinanceColumn
                }
            case .day:
                defaultFinanceColumn
            case .night:
                Link(destination: URL(string: "holo://habits")!) {
                    let remain = value.habit.remainingCount
                    metricColumn(
                        label: String(localized: "待收尾习惯"),
                        value: "\(remain)",
                        valueUnit: String(localized: "项"),
                        isAccent: remain > 0,
                        subtitle: remain == 0 ? String(localized: "已全部完成") : String(localized: "今晚收口"),
                        subtitleColor: remain == 0 ? successTint : textSecondary
                    )
                }
            }

            HoloWidgetHairline(colorScheme: colorScheme, vertical: true)
                .padding(.vertical, 2)

            // 第二栏：优先展示可 +1 的控量计数习惯（如戒烟），否则今日习惯完成度
            if let smoking = value.habit.availableHabits.first(where: { $0.supportsQuickIncrement && $0.isBadHabit == true }) {
                let cur = smoking.todayValue ?? 0
                let lim = smoking.targetValue ?? 0
                let curStr = cur.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", cur) : String(format: "%.1f", cur)
                let limStr = lim > 0 ? "/\(lim.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", lim) : String(format: "%.1f", lim))" : nil
                Link(destination: smoking.detailDeepLink) {
                    metricColumn(
                        label: smoking.name,
                        value: curStr,
                        valueUnit: limStr,
                        isAccent: lim > 0 && cur > lim,
                        subtitle: smoking.deltaText ?? String(localized: "点击记录"),
                        subtitleColor: lim > 0 && cur > lim ? errorTint : textSecondary
                    )
                }
            } else {
                Link(destination: URL(string: "holo://habits")!) {
                    metricColumn(
                        label: String(localized: "今日习惯"),
                        value: "\(value.habit.completedToday)",
                        valueUnit: "/\(value.habit.totalToday)",
                        isAccent: value.habit.totalToday > 0,
                        subtitle: habitSubtitle,
                        subtitleColor: value.habit.totalToday > 0 && value.habit.remainingCount == 0 ? successTint : textSecondary
                    )
                }
            }

            HoloWidgetHairline(colorScheme: colorScheme, vertical: true)
                .padding(.vertical, 2)

            // 第三栏：健康/纪念日/主目标
            thirdMetricColumn
        }
        .padding(.vertical, 11)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var defaultFinanceColumn: some View {
        Link(destination: URL(string: "holo://finance/analysis")!) {
            metricColumn(
                label: value.finance.dailyAvailableBudget != nil ? String(localized: "今日支出") : String(localized: "本月支出"),
                value: value.hideAmount ? "¥****" : (value.finance.dailyAvailableBudget != nil ? value.finance.todayExpense.currencyText : value.finance.monthExpense.currencyText),
                valueUnit: nil,
                isAccent: false,
                subtitle: value.finance.dailyAvailableBudget.map { value.hideAmount ? String(localized: "隐私已隐藏") : String(localized: "日均可用 \($0.currencyText)") } ?? financeSubtitle,
                subtitleColor: financeSubtitleColor
            )
        }
    }

    @ViewBuilder
    private var thirdMetricColumn: some View {
        if let health = value.health, health.isAuthorized {
            Link(destination: URL(string: "holo://health")!) {
                metricColumn(
                    label: String(localized: "步数 · 睡眠"),
                    value: health.stepsShortText,
                    valueUnit: "·\(health.sleepShortText)",
                    isAccent: false,
                    subtitle: health.statusLabel,
                    subtitleColor: health.vitalityScore >= 80 ? successTint : textSecondary
                )
            }
        } else if let nearest = value.anniversary.items.first {
            Link(destination: URL(string: "holo://anniversaries")!) {
                metricColumn(
                    label: String(localized: "最近纪念日"),
                    value: nearest.isToday ? String(localized: "今天") : "\(nearest.displayDays)",
                    valueUnit: nearest.isToday ? nil : (nearest.days > 0 ? String(localized: "天后") : String(localized: "天")),
                    isAccent: false,
                    subtitle: nearest.title,
                    subtitleColor: textSecondary
                )
            }
        } else if let goal = value.goal.goal {
            Link(destination: goal.detailDeepLink) {
                metricColumn(
                    label: String(localized: "主目标"),
                    value: goal.percentText ?? String(localized: "行动中"),
                    valueUnit: nil,
                    isAccent: false,
                    subtitle: goal.title,
                    subtitleColor: textSecondary
                )
            }
        } else {
            Link(destination: URL(string: "holo://anniversaries")!) {
                metricColumn(
                    label: String(localized: "纪念日"),
                    value: "--",
                    valueUnit: nil,
                    isAccent: false,
                    subtitle: String(localized: "暂未添加"),
                    subtitleColor: textTertiary
                )
            }
        }
    }

    private func metricColumn(
        label: String,
        value: String,
        valueUnit: String?,
        isAccent: Bool,
        subtitle: String,
        subtitleColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(textSecondary)
                .lineLimit(1)

            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value)
                    .font(.system(size: 19, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(isAccent ? primaryTint : textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if let valueUnit {
                    Text(valueUnit)
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .padding(.top, 1)

            Text(subtitle)
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(subtitleColor)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var financeSubtitle: String {
        if let ratio = value.finance.budgetProgress {
            let pct = Int((ratio * 100).rounded())
            return ratio >= 1
                ? String(localized: "已超预算 \(pct)%")
                : String(localized: "预算已用 \(pct)%")
        }
        return value.finance.monthExpense > 0
            ? String(localized: "未设预算")
            : String(localized: "本月尚未记账")
    }

    private var financeSubtitleColor: Color {
        if value.finance.budgetStatus == .overBudget { return errorTint }
        return textSecondary
    }

    private var habitSubtitle: String {
        guard value.habit.totalToday > 0 else { return String(localized: "暂无进行中习惯") }
        let remain = value.habit.remainingCount
        return remain == 0 ? String(localized: "已全部完成") : String(localized: "还差 \(remain) 项")
    }

    // MARK: ③ 中段行动区（待办前 3 条 + 待打卡习惯胶囊）

    private var actionBodySection: some View {
        let pendingTodos = Array(value.todo.items.filter { !$0.isCompleted }.prefix(3))
        let pendingHabits = Array(value.habit.habits.filter { $0.habitKind == .checkIn && !$0.isCompletedToday }.prefix(2))
        let isTotallyEmpty = pendingTodos.isEmpty && value.habit.totalToday == 0

        return VStack(alignment: .leading, spacing: 0) {
            if isTotallyEmpty {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text("今日清朗，暂无待办与待打卡。")
                        .font(HoloWidgetTypography.serif(15, weight: .bold))
                        .foregroundStyle(textPrimary)
                    Text("有新念头或花销时，直接从下方随手记一笔。")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(textSecondary)
                }
                Spacer(minLength: 0)
            } else {
                // 待办区标题行
                HStack(alignment: .center) {
                    Link(destination: URL(string: "holo://tasks")!) {
                        Text(value.todo.pendingCount == 0
                             ? String(localized: "今日待办 · 已清零")
                             : String(localized: "今日待办 · 剩 \(value.todo.pendingCount) 项"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(textSecondary)
                    }
                    Spacer()
                    Link(destination: URL(string: "holo://tasks/new")!) {
                        Text("+ 新建")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(primaryTint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(HoloWidgetBrand.primarySubtle(for: colorScheme))
                            .clipShape(Capsule())
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 5)

                if pendingTodos.isEmpty {
                    Text("今天的待办已全部清空。")
                        .font(HoloWidgetTypography.serif(13.5, weight: .medium))
                        .foregroundStyle(textSecondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(pendingTodos) { item in
                            kanbanTodoRow(item)
                        }
                    }
                }

                Spacer(minLength: 4)

                // 快捷操作条（优先呈现支持直接 +1 的计数习惯，再接待打卡型习惯）
                let countHabit = value.habit.availableHabits.first(where: { $0.supportsQuickIncrement })
                if countHabit != nil || !pendingHabits.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 7) {
                            if let ch = countHabit {
                                let cur = ch.todayValue ?? 0
                                let curStr = cur.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", cur) : String(format: "%.1f", cur)
                                Button(intent: HoloHabitIncrementIntent(habitID: ch.id.uuidString)) {
                                    HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme, cornerRadius: 8) {
                                        Text("\(ch.name) +1 (\(curStr))")
                                            .font(.system(size: 11, weight: .semibold))
                                            .monospacedDigit()
                                            .lineLimit(1)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            ForEach(pendingHabits.filter { $0.id != countHabit?.id }.prefix(countHabit == nil ? 2 : 1)) { habit in
                                Button(intent: HoloHabitToggleIntent(habitID: habit.id.uuidString)) {
                                    HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme, cornerRadius: 8) {
                                        HStack(spacing: 5) {
                                            Circle()
                                                .strokeBorder(primaryTint, lineWidth: 1.4)
                                                .frame(width: 11, height: 11)
                                            Text(habit.name)
                                                .font(.system(size: 11, weight: .semibold))
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.bottom, 10)
                } else if value.habit.totalToday > 0 {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(successTint)
                        Text("今日习惯已全部完成")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(successTint)
                    }
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func kanbanTodoRow(_ item: HoloWidgetTodoItem) -> some View {
        HStack(spacing: 4) {
            Button(intent: HoloTodoToggleIntent(taskID: item.id.uuidString)) {
                Circle()
                    .strokeBorder(textTertiary, lineWidth: 1.5)
                    .frame(width: 18, height: 18)
                    .frame(width: 32, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, -7)

            Link(destination: item.detailDeepLink) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HoloWidgetTodoPriorityTag(item: item, colorScheme: colorScheme)
                }
                .contentShape(Rectangle())
            }
        }
    }

    // MARK: ④ 底部三联快捷条

    private var quickBarSection: some View {
        HStack(spacing: 8) {
            quickButton(title: String(localized: "记一笔"), icon: "yensign.circle", url: "holo://finance/add", isPrimary: false)
            quickButton(title: String(localized: "写想法"), icon: "square.and.pencil", url: "holo://thoughts/new", isPrimary: false)
            quickButton(title: String(localized: "问 Holo"), icon: "waveform", url: "holo://ai?voiceInput=true", isPrimary: true)
        }
        .padding(.top, 10)
    }

    private func quickButton(title: String, icon: String, url: String, isPrimary: Bool) -> some View {
        Link(destination: URL(string: url)!) {
            HoloWidgetTactileKey(style: isPrimary ? .primary : .secondary, colorScheme: colorScheme, cornerRadius: 9) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: .medium))
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 32)
            }
        }
    }

    private var primaryTint: Color { HoloWidgetBrand.primary(for: colorScheme) }
    private var successTint: Color { HoloWidgetBrand.success(for: colorScheme) }
    private var errorTint: Color { HoloWidgetBrand.error(for: colorScheme) }
    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
}
