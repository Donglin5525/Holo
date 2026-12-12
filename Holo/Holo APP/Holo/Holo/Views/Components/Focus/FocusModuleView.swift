//
//  FocusModuleView.swift
//  Holo
//
//  习惯模块「专注」页签：开始 | 统计 两栏（功能在左、分析在右，全模块统一规则）。
//

import SwiftUI

struct FocusModuleView: View {

    enum Sub: Hashable { case start, stats }

    /// 第二个参数 true = 直接按当前设置开始；false = 打开弹层调整
    let onRequestStart: (FocusBinding, Bool) -> Void

    @ObservedObject private var engine = FocusEngine.shared
    @State private var sub: Sub = .start
    @State private var sessions: [FocusSessionSnapshot] = []

    var body: some View {
        VStack(spacing: 0) {
            FocusSegmented(
                items: [(Sub.start, String(localized: "开始")), (.stats, String(localized: "统计"))],
                selection: $sub
            )
            #if os(macOS)
            .frame(maxWidth: 260)
            #endif
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .holoContentColumn(paintsBackground: false)

            Group {
                switch sub {
                case .start:
                    FocusStartPage(sessions: sessions, onRequestStart: onRequestStart, onOpenStats: { sub = .stats })
                case .stats:
                    FocusStatsView(sessions: sessions)
                }
            }
        }
        .task { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .focusDataDidChange)) { _ in reload() }
    }

    private func reload() {
        sessions = (try? FocusSessionRepository.shared.allSnapshots()) ?? []
    }
}

// MARK: - 开始页

private struct FocusStartPage: View {
    let sessions: [FocusSessionSnapshot]
    let onRequestStart: (FocusBinding, Bool) -> Void
    let onOpenStats: () -> Void

    @ObservedObject private var engine = FocusEngine.shared
    @State private var selected: FocusBinding = .none
    @State private var tiles: [FocusHabitTile] = []

    private var todayDone: Int { FocusStatsCalculator.completedCount(on: Date(), sessions: sessions, calendar: .current) }
    private var streak: Int { FocusStatsCalculator.streakDays(sessions: sessions, now: Date(), calendar: .current) }
    private var todays: [FocusSessionSnapshot] {
        sessions.filter { Calendar.current.isDateInToday($0.startedAt) }.sorted { $0.startedAt > $1.startedAt }.prefix(3).map { $0 }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                heroCard
                HStack(alignment: .bottom) {
                    Menu {
                        ForEach([2, 3, 4, 5, 6, 8], id: \.self) { n in
                            Button {
                                engine.dailyGoal = n
                            } label: {
                                Text("每天 \(n) 个")
                                if engine.dailyGoal == n { Image(systemName: "checkmark") }
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 4) {
                                Text("今日目标").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Color.holoToolTextSecondary)
                            }
                            FocusGoalDots(done: todayDone, goal: engine.dailyGoal)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(String(localized: "点按调整每天的专注目标"))
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("连续专注").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                        Text("\(streak) 天").font(.holoHeroNumber(size: 22)).foregroundStyle(Color.holoToolText)
                    }
                }
                .padding(.horizontal, 4)
                HoloHairlineDivider()
                todayList
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .holoContentColumn(paintsBackground: false)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            startBar
                .holoContentColumn(paintsBackground: false)
        }
    }

    /// 贴底的开始区：主按钮永远在拇指够得着的地方，不随内容滚走
    private var startBar: some View {
        VStack(spacing: 2) {
            if engine.isActive {
                Button {
                    NotificationCenter.default.post(name: .focusOpenSessionRequested, object: nil)
                } label: {
                    Text("回到专注 · \(FocusFormat.clock(seconds: engine.remainingSeconds()))").monospacedDigit()
                }
                .buttonStyle(.holoPrimaryFullWidth)
            } else {
                Button {
                    onRequestStart(selected, true)
                } label: {
                    Text(selected.isBound ? String(localized: "开始专注 · \(selected.title ?? "")") : String(localized: "开始专注"))
                        .lineLimit(1)
                }
                .buttonStyle(.holoPrimaryFullWidth)
                Button {
                    onRequestStart(selected, false)
                } label: {
                    Text(engine.restMinutes == 0 ? String(localized: "不休息 · 更多设置 ›") : String(localized: "休息 \(engine.restMinutes) 分钟 · 更多设置 ›"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(minHeight: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "调整时长、休息与意向"))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .background(Color.holoToolBackground)
    }

    private var heroCard: some View {
        VStack(spacing: 12) {
            FocusLivePreview(theme: engine.theme, progress: heroProgress, height: 104)

            FocusThemePicker(selection: $engine.theme)
            Text(engine.theme.blurb).font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary)

            if !engine.isActive {
                FocusDurationDial(minutes: $engine.plannedMinutes, range: 1...180, presets: [15, 25, 45, 60, 90])
                FocusHabitTileStrip(tiles: tiles, selected: $selected)
            }
        }
        .task { tiles = FocusIntegration.habitTiles() }
    }

    /// 开始页展示一个最能认出这款意向的进度；专注进行中展示真实进度
    private var heroProgress: Double {
        if engine.isActive { return engine.progress() }
        switch engine.theme {
        case .incense: return 0.3
        case .moon: return 0.5
        case .ink: return 0.35
        case .tide: return 0.45
        case .ring: return 0.6
        }
    }

    private var todayList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("今天的记录").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.holoToolText)
                Spacer()
                Button("统计 ›", action: onOpenStats).buttonStyle(.holoGhostInk)
            }
            if todays.isEmpty {
                Text("今天还没有").font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary)
            }
            ForEach(todays) { s in
                HStack(spacing: 10) {
                    Circle()
                        .fill(s.completed ? Color.holoToolText : Color.clear)
                        .overlay(Circle().stroke(Color.holoToolText.opacity(s.completed ? 1 : 0.4), style: StrokeStyle(lineWidth: 1, dash: s.completed ? [] : [2, 2])))
                        .frame(width: 14, height: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.binding.title ?? String(localized: "未关联")).font(.system(size: 13)).foregroundStyle(Color.holoToolText)
                        Text("\(FocusFormat.time(s.startedAt)) · \(s.completed ? FocusFormat.duration(minutes: s.plannedSeconds / 60) : String(localized: "放下"))")
                            .font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                    }
                }
                .contentShape(Rectangle())
                .contextMenu {
                    Button(role: .destructive) {
                        try? FocusSessionRepository.shared.delete(id: s.id)
                    } label: {
                        Label(String(localized: "删除这条记录"), systemImage: "trash")
                    }
                }
            }
        }
    }
}
