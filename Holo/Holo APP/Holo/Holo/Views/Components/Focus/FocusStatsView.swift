//
//  FocusStatsView.swift
//  Holo
//
//  专注统计：版式对齐财务统计（日期胶囊、衬线大数字 + 三读数、走势图、排行），
//  不套卡片、纸底、发丝线分段、一页一橙（只有选中的柱子用朱砂橙）。
//  本模块的创新在走势图：每根柱子由一次次专注堆成，放下是空心虚线块（见 FocusTrendChart）。
//

import SwiftUI

struct FocusStatsView: View {
    let sessions: [FocusSessionSnapshot]

    private enum Metric: Hashable { case minutes, count }
    private enum SourceKind: Hashable { case all, habit, task }

    @State private var period: FocusPeriod = .month
    @State private var offset = 0
    @State private var metric: Metric = .minutes
    @State private var sourceKind: SourceKind = .all
    @State private var filter: FocusBinding?
    @State private var selectedBar: Int?
    @State private var contrast: FocusHabitContrast?

    @ObservedObject private var engine = FocusEngine.shared
    private let calendar = Calendar.current

    private var result: FocusStatsResult {
        FocusStatsCalculator.compute(sessions: sessions, period: period, offset: offset, filter: filter, now: Date(), calendar: calendar)
    }

    /// 左右滑动切换周期的实时手势状态（与账本共用同一个滑动容器）
    @State private var periodSwipeState = DaySwipeGestureState()

    var body: some View {
        let r = result
        #if os(macOS)
        // macOS 没有触摸滑动，鼠标拖拽不该触发切换
        scroll(r)
        #else
        DaySwipeContainer(
            state: periodSwipeState,
            onDayChange: { forward in shift(forward ? 1 : -1) },
            canSwipeForward: offset < 0
        ) {
            scroll(r)
        }
        #endif
    }

    private func scroll(_ r: FocusStatsResult) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                datePill(r)
                    .padding(.bottom, 12)
                if let f = filter {
                    FocusChip(title: String(localized: "只看 \(f.kind == .none ? String(localized: "未关联") : (f.title ?? "")) ✕"), isOn: true) { filter = nil }
                        .padding(.bottom, 10)
                }
                if sessions.isEmpty {
                    Text("还没有专注记录。完成第一次专注后，这里会长出你的走势。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineSpacing(3)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.holoToolInset))
                        .padding(.bottom, 14)
                }
                hero(r)
                #if os(macOS)
                // Mac 宽窗口：走势+时段在左，来源+洞察在右；窄窗退回单栏
                HoloAdaptiveTwoColumn(spacing: 32) {
                    VStack(alignment: .leading, spacing: 0) {
                        section { trend(r) }
                        section { hours(r) }
                    }
                } right: {
                    VStack(alignment: .leading, spacing: 0) {
                        section { sources(r) }
                        insight
                    }
                }
                #elseif os(iOS)
                // iPad 宽屏：走势+来源在左，时段+洞察在右；窄屏退回单栏时上下顺序与手机一致
                if HoloAdaptiveLayout.isPadDevice {
                    HoloAdaptiveTwoColumn(spacing: HoloSpacing.lg) {
                        VStack(alignment: .leading, spacing: 0) {
                            section { trend(r) }
                            section { sources(r) }
                        }
                    } right: {
                        VStack(alignment: .leading, spacing: 0) {
                            section { hours(r) }
                            insight
                        }
                    }
                } else {
                    section { trend(r) }
                    section { sources(r) }
                    section { hours(r) }
                    insight
                }
                #else
                section { trend(r) }
                section { sources(r) }
                section { hours(r) }
                insight
                #endif
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
            .holoDashboardColumn()
        }
        .task(id: sessions.count) { loadContrast() }
    }

    // MARK: 洞察（专注 × 习惯，打通之后才算得出来）

    @ViewBuilder private var insight: some View {
        if let c = contrast {
            Text("有专注的日子，习惯完成率 \(c.withFocusPercent)%；没专注的日子 \(c.withoutFocusPercent)%（近 90 天）。")
                .font(.system(size: 12.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(3)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.holoToolInset))
        }
    }

    private func loadContrast() {
        let today = calendar.startOfDay(for: Date())
        let window = (1...90).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        let focusDays = Set(sessions.filter(\.completed).map { calendar.startOfDay(for: $0.startedAt) })
        contrast = FocusInsightCalculator.habitContrast(
            focusDays: focusDays,
            completionByDay: FocusIntegration.habitCompletionByDay(days: 91, calendar: calendar),
            window: window
        )
    }

    // MARK: 日期胶囊 + 周期

    private func datePill(_ r: FocusStatsResult) -> some View {
        HStack(spacing: 8) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.left").holoIconSize(.sm).frame(width: 36, height: 36) }
                Spacer()
                Text(rangeLabel(r)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.holoToolText)
                Spacer()
                Button { shift(1) } label: { Image(systemName: "chevron.right").holoIconSize(.sm).frame(width: 36, height: 36) }
                    .opacity(offset >= 0 ? 0.25 : 1)
                    .disabled(offset >= 0)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.holoToolTextSecondary)
            .padding(.horizontal, 6)
            .background(Capsule().fill(Color.holoToolSurface))
            .overlay(Capsule().stroke(Color.holoToolBorder, lineWidth: 0.5))

            FocusSegmented(
                items: [(FocusPeriod.week, String(localized: "周")), (.month, String(localized: "月")), (.year, String(localized: "年"))],
                selection: Binding(get: { period }, set: { period = $0; offset = 0; selectedBar = nil }),
                compact: true
            )
            .fixedSize()
        }
    }

    private func shift(_ d: Int) {
        let v = offset + d
        guard v <= 0 else { return }
        offset = v
        selectedBar = nil
    }

    // MARK: 主角数字 + 三读数

    private func hero(_ r: FocusStatsResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(kicker(r)).font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Text("\(r.completedCount) 次").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
            }
            bigDuration(r.totalMinutes)
                .padding(.bottom, 10)
            HStack(alignment: .top) {
                reading("完成", "\(r.completedCount) 次")
                reading("日均", "\(r.averageMinutesPerDay) 分")
                reading("放下", "\(r.abandonedCount) 次")
            }
        }
        .padding(.bottom, 18)
    }

    private func bigDuration(_ minutes: Int) -> some View {
        let h = minutes / 60, m = minutes % 60
        func n(_ v: Int) -> Text { Text("\(v)").font(.holoHeroNumber(size: 40)).foregroundColor(Color.holoToolText) }
        func u(_ s: String) -> Text { Text(" \(s) ").font(.system(size: 15)).foregroundColor(Color.holoToolTextSecondary) }
        return (h > 0 ? n(h) + u(String(localized: "时")) : Text("")) + n(m) + u(String(localized: "分"))
    }

    private func reading(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
            Text(value).font(.system(size: 16, weight: .semibold)).monospacedDigit().foregroundStyle(Color.holoToolText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 区块容器（无卡片，发丝线分段）

    private func section<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloHairlineDivider().padding(.bottom, 16)
            content()
        }
        .padding(.bottom, 16)
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(Color.holoToolText)
    }

    // MARK: 走势

    private func trend(_ r: FocusStatsResult) -> some View {
        let sel = selectedBar.flatMap { i in r.bars.indices.contains(i) ? r.bars[i] : nil }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("专注走势")
                Spacer()
                FocusSegmented(
                    items: [(Metric.minutes, String(localized: "时长")), (.count, String(localized: "次数"))],
                    selection: $metric, compact: true
                ).fixedSize()
            }
            HStack {
                Text(sel.map { readout($0, r.period) } ?? String(localized: "截止今日（\(todayShort)）"))
                    .font(.system(size: 11)).foregroundStyle(sel == nil ? Color.holoToolTextSecondary : Color.holoToolText)
                Spacer()
                if sel == nil { Text("点柱看当天").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary) }
            }
            legend
            FocusTrendChart(
                bars: r.bars, period: r.period, byCount: metric == .count,
                goalMinutes: engine.dailyGoal * 25, goalCount: engine.dailyGoal, selected: $selectedBar
            )
            .frame(height: 164)
        }
    }

    private var legend: some View {
        HStack(spacing: 10) {
            legendItem(opacity: 0.86, title: "习惯")
            legendItem(opacity: 0.5, title: "任务")
            legendItem(opacity: 0.22, title: "未关联")
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).stroke(Color.holoToolText.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 2])).frame(width: 8, height: 8)
                Text("放下")
            }
            Spacer()
            Text("每一块 = 一次专注")
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Color.holoToolTextSecondary)
    }

    private func legendItem(opacity: Double, title: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(Color.holoToolText.opacity(opacity)).frame(width: 8, height: 8)
            Text(title)
        }
    }

    private func readout(_ bar: FocusBar, _ period: FocusPeriod) -> String {
        let label = period == .year ? FocusStatsFormat.monthTitle(bar.start) : FocusStatsFormat.dayTitle(bar.start)
        let habit = bar.completedSessions.filter { $0.binding.kind == .habit }.count
        let task = bar.completedSessions.filter { $0.binding.kind == .task }.count
        return String(localized: "\(label) · \(bar.completedMinutes) 分 · 习惯 \(habit) / 任务 \(task) 次")
    }

    private var todayShort: String { FocusStatsFormat.shortDate(Date()) }

    // MARK: 花在哪

    private func sources(_ r: FocusStatsResult) -> some View {
        let rows = r.sources.filter {
            switch sourceKind {
            case .all: return true
            case .habit: return $0.binding.kind == .habit
            case .task: return $0.binding.kind == .task
            }
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionTitle("花在哪")
                Spacer()
                FocusSegmented(
                    items: [(SourceKind.all, String(localized: "全部")), (.habit, String(localized: "习惯")), (.task, String(localized: "任务"))],
                    selection: $sourceKind, compact: true
                ).fixedSize()
            }
            Text("点一项，只看它的走势").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
            if rows.isEmpty {
                Text("这段时间没有记录").font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary).padding(.vertical, 10)
            }
            let top = rows.map(\.minutes).max() ?? 1
            ForEach(rows) { row in
                let on = filter.map { f in f.kind == .none ? row.binding.kind == .none : row.binding.isSameTarget(as: f) } ?? false
                Button { toggleFilter(row.binding) } label: {
                    sourceRow(row, top: top)
                        .opacity(filter != nil && !on ? 0.35 : 1)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func toggleFilter(_ b: FocusBinding) {
        if let f = filter, (f.kind == .none ? b.kind == .none : b.isSameTarget(as: f)) { filter = nil } else { filter = b.isBound ? b : FocusBinding.none }
        selectedBar = nil
    }

    private func sourceRow(_ row: FocusSourceRow, top: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: row.binding.kind == .habit ? "leaf" : row.binding.kind == .task ? "checkmark.square" : "circle.dashed")
                .holoIconSize(.sm)
                .foregroundStyle(Color.holoToolText)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.holoToolInset))
            VStack(spacing: 5) {
                HStack {
                    Text(row.binding.title ?? String(localized: "未关联")).font(.system(size: 14.5)).foregroundStyle(Color.holoToolText).lineLimit(1)
                    Spacer()
                    Text(FocusFormat.duration(minutes: row.minutes)).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(Color.holoToolText)
                }
                HoloHairlineProgressTrack(progress: Double(row.minutes) / Double(max(top, 1)))
                Text("\(Int((row.share * 100).rounded()))%").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: 一天里的时段

    private func hours(_ r: FocusStatsResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionTitle("一天里的时段")
                Spacer()
                if let best = r.bestHour {
                    Text("黄金时段 \(best):00 前后").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                }
            }
            FocusHourDots(hourMinutes: r.hourMinutes, bestHour: r.bestHour).frame(height: 60)
        }
    }

    // MARK: 文案

    private func rangeLabel(_ r: FocusStatsResult) -> String {
        switch period {
        case .week: return offset == 0 ? String(localized: "本周") : "\(FocusStatsFormat.shortDate(r.start)) – \(FocusStatsFormat.shortDate(r.endInclusive))"
        case .month: return offset == 0 ? String(localized: "本月") : FocusStatsFormat.monthTitle(r.start)
        case .year: return offset == 0 ? String(localized: "今年") : FocusStatsFormat.yearTitle(r.start)
        }
    }

    private func kicker(_ r: FocusStatsResult) -> String {
        guard offset == 0 else { return String(localized: "\(rangeLabel(r))专注") }
        let noun: String
        switch period {
        case .week: noun = String(localized: "本周")
        case .month: noun = String(localized: "本月")
        case .year: noun = String(localized: "今年")
        }
        return String(localized: "\(noun)专注 · 已过 \(r.passedDays)/\(r.totalDays) 天")
    }
}

// MARK: - 日期文案（统一 zh_CN DateFormatter）

enum FocusStatsFormat {
    private static let short: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日"; return f
    }()
    private static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日 EEE"; return f
    }()
    private static let month: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy年M月"; return f
    }()
    private static let year: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy 年"; return f
    }()

    static func shortDate(_ d: Date) -> String { short.string(from: d) }
    static func dayTitle(_ d: Date) -> String { day.string(from: d) }
    static func monthTitle(_ d: Date) -> String { month.string(from: d) }
    static func yearTitle(_ d: Date) -> String { year.string(from: d) }
}
