//
//  FocusSessionView.swift
//  Holo
//
//  专注中全屏页：意向画面 + 衬线倒计时 + 暂停 / 放下；结算与放下确认以页内浮层呈现
//  （不另起 sheet，避免与全屏覆盖层叠 sheet）。
//

import SwiftUI

struct FocusSessionView: View {
    @ObservedObject var engine: FocusEngine
    let onMinimize: () -> Void

    @State private var showGiveUp = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 本页动画的帧开关：暂停专注时冻结，省电
    @State private var gate = FocusFrameGate()
    @State private var frozenAt: TimeInterval?
    @State private var pausedOffset: TimeInterval = 0

    private var theme: FocusTheme { engine.timerState?.theme ?? resultTheme ?? engine.theme }

    /// 结算阶段（已脱离 running）沿用刚完成那次的意向
    private var resultTheme: FocusTheme? {
        if case .focusFinished(let snap, _) = engine.stage { return snap.theme }
        return nil
    }

    private var isNight: Bool { theme.usesNightPage }
    private var primary: Color { isNight ? FocusPalette.moonLit : Color.holoToolText }
    private var secondary: Color { isNight ? FocusPalette.moonLit.opacity(0.6) : Color.holoToolTextSecondary }

    var body: some View {
        ZStack {
            background
            content()
            overlays
        }
        // 用户一碰屏幕就回到最高帧率；30 秒不碰即进入闲置档（见 FocusPowerGovernor）
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in FocusMotion.noteInteraction() })
        .onChange(of: reduceMotion) { _, on in FocusMotion.setReduceMotion(on) }
        .onChange(of: engine.timerState?.isPaused == true) { _, paused in
            if paused {
                frozenAt = Date().timeIntervalSinceReferenceDate
            } else if let frozen = frozenAt {
                pausedOffset += Date().timeIntervalSinceReferenceDate - frozen
                frozenAt = nil
            }
            gate.isFrozen = paused
        }
        .preferredColorScheme(isNight ? .dark : nil)
        #if os(iOS)
        // 专注中不让屏幕自动熄灭（Forest 同做法）；离开专注页立即恢复系统设置。锁屏后由 Live Activity 接力
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        #endif
        .onAppear {
            FocusMotion.start()
            FocusMotion.setReduceMotion(reduceMotion)
            FocusMotion.noteInteraction()
            FocusMotion.setCovered(true)
            gate.isFrozen = engine.timerState?.isPaused == true
        }
        .onDisappear { FocusMotion.setCovered(false) }
        // fullScreenCover 无系统右滑返回：右滑 = 收起专注页（专注继续在后台计时，细条可回来）
        .swipeBackToDismiss { onMinimize() }
    }

    // MARK: 背景

    @ViewBuilder private var background: some View {
        if isNight {
            LinearGradient(colors: [FocusPalette.night, FocusPalette.nightDeep], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        } else {
            Color.holoToolBackground.ignoresSafeArea()
        }
    }

    // MARK: 主体

    /// 画面层：只有它跟着帧率刷新；倒计时、按钮等其余界面不再每帧重算
    private func artLayer(state: FocusTimerState?) -> some View {
        TimelineView(FocusFrameSchedule(kind: .session, gate: gate)) { timeline in
            let now = timeline.date
            let isRest = state?.kind == .rest
            let progress = state.map { FocusTimerCore.progress($0, now: now) } ?? 1
            let clock = (frozenAt ?? now.timeIntervalSinceReferenceDate) - pausedOffset
            let elapsed = progress * (state?.phaseTotalSeconds ?? 1500)
            let totalMinutes = max(1, Int((Double(state?.plannedSeconds ?? 1500) / 60).rounded()))
            FocusThemeArt(
                theme: theme, progress: progress, isRest: isRest, time: clock, elapsed: elapsed,
                totalMinutes: totalMinutes, detail: FocusFrameSchedule.detail(kind: .session, gate: gate)
            )
        }
    }

    /// 倒计时：每半秒刷新一次，与画面帧率无关
    private func countdown(state: FocusTimerState?, isRest: Bool) -> some View {
        TimelineView(.periodic(from: Date(), by: 0.5)) { timeline in
            let remaining = state.map { FocusTimerCore.remainingSeconds($0, now: timeline.date) } ?? 0
            Text(FocusFormat.clock(seconds: remaining))
                .font(.holoHeroNumber(size: 58))
                .background {
                    // 潮汐上水涨到数字处时，数字下垫一团柔和的纸色，保证读得清
                    if theme == .tide {
                        Ellipse()
                            .fill(RadialGradient(colors: [Color.holoToolBackground.opacity(0.92), Color.holoToolBackground.opacity(0)], center: .center, startRadius: 0, endRadius: 150))
                            .frame(width: 340, height: 190)
                    }
                }
                .monospacedDigit()
                .foregroundStyle(isRest ? (isNight ? FocusPalette.moonLitRest : Color.holoInfo) : primary)
        }
    }

    private func content() -> some View {
        let state = engine.timerState
        let isRest = state?.kind == .rest

        return ZStack {
            if theme == .tide {
                artLayer(state: state)
                    .ignoresSafeArea()
                // 底部垫一层渐隐的纸色，让按钮读得清
                VStack(spacing: 0) {
                    Spacer()
                    LinearGradient(colors: [Color.holoToolBackground.opacity(0), Color.holoToolBackground], startPoint: .top, endPoint: .bottom)
                        .frame(height: 200)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            VStack(spacing: 0) {
                header(state: state)
                Spacer(minLength: 0)
                if theme != .tide {
                    artLayer(state: state)
                        .aspectRatio(FocusArtSpace.design.width / FocusArtSpace.design.height, contentMode: .fit)
                        .frame(maxHeight: 470)
                        .frame(maxWidth: .infinity)
                }
                countdown(state: state, isRest: isRest)
                    .padding(.top, theme == .tide ? 0 : 6)
                Text(subtitle(state: state))
                    .font(.system(size: 12))
                    .foregroundStyle(secondary)
                    .padding(.top, 4)
                Spacer(minLength: 0)
                actions(state: state, isRest: isRest)
                    .padding(.bottom, 46)
            }
        }
    }

    private func header(state: FocusTimerState?) -> some View {
        ZStack {
            Text("\(state?.kind == .rest ? String(localized: "休息") : String(localized: "专注")) · \(state?.binding.title ?? theme.unitName)")
                .font(.system(size: 12.5))
                .foregroundStyle(secondary)
            HStack {
                Button(action: onMinimize) {
                    Image(systemName: "chevron.left")
                        .holoIconSize(.md, weight: .medium)
                        .foregroundStyle(secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(String(localized: "收起专注"))
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func subtitle(state: FocusTimerState?) -> String {
        var text = state?.kind == .rest ? "\(theme.unitName) · \(String(localized: "休息"))" : theme.unitName
        if state?.isPaused == true { text += " · \(String(localized: "已暂停"))" }
        return text
    }

    private func actions(state: FocusTimerState?, isRest: Bool) -> some View {
        HStack(spacing: 34) {
            Button { state?.isPaused == true ? engine.resume() : engine.pause() } label: {
                underlined(state?.isPaused == true ? String(localized: "继续") : String(localized: "暂停"), color: secondary, line: secondary.opacity(0.4))
            }
            Button { showGiveUp = true } label: {
                underlined(isRest ? String(localized: "跳过休息") : String(localized: "放下"), color: primary, line: primary)
            }
        }
        .buttonStyle(.plain)
        .opacity(state == nil ? 0 : 1)
    }

    private func underlined(_ text: String, color: Color, line: Color) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(color)
            .padding(.bottom, 2)
            .overlay(alignment: .bottom) { Rectangle().fill(line).frame(height: 1) }
            .frame(minHeight: 44)
    }

    // MARK: 浮层（放下确认 / 结算 / 休息结束）

    @ViewBuilder private var overlays: some View {
        switch engine.stage {
        case .focusFinished(let snap, let restSeconds):
            FocusResultCard(engine: engine, snapshot: snap, restSeconds: restSeconds)
        case .restFinished:
            FocusRestDoneCard(engine: engine)
        case .running(let s) where showGiveUp:
            giveUpCard(state: s)
        default:
            EmptyView()
        }
    }

    private func giveUpCard(state: FocusTimerState) -> some View {
        let isFocus = state.kind == .focus
        let spent = Int(FocusTimerCore.elapsedSeconds(state, now: Date()) / 60)
        return FocusDimmedCard(onDismiss: { showGiveUp = false }) {
            VStack(alignment: .leading, spacing: 10) {
                Text(isFocus ? String(localized: "放下这一次？") : String(localized: "跳过休息？"))
                    .font(.holoEditorialSerifFixed(size: 19, bold: true))
                    .foregroundStyle(Color.holoToolText)
                Text(isFocus
                     ? String(localized: "已专注 \(spent) 分钟。会记为一次「放下」（\(state.theme.gaveTitle)），不影响习惯打卡，也不会扣什么。")
                     : String(localized: "直接结束这次休息。"))
                    .font(.system(size: 13)).foregroundStyle(Color.holoToolTextSecondary).lineSpacing(3)
                HStack(spacing: 10) {
                    Spacer()
                    Button("继续") { showGiveUp = false }.buttonStyle(.holoSecondary)
                    Button(isFocus ? String(localized: "放下") : String(localized: "跳过")) {
                        showGiveUp = false
                        engine.giveUp()
                    }.buttonStyle(.holoPrimary)
                }
                .padding(.top, 6)
            }
        }
    }
}

// MARK: - 浮层容器

/// 居中纸卡 + 暗幕（专注中页内浮层）
struct FocusDimmedCard<Content: View>: View {
    var onDismiss: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.36).ignoresSafeArea()
                .onTapGesture { onDismiss?() }
            content()
                .padding(22)
                .frame(maxWidth: 360)
                .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.holoToolBackground))
                .padding(.horizontal, 24)
        }
        .transition(.opacity)
    }
}

// MARK: - 结算

struct FocusResultCard: View {
    @ObservedObject var engine: FocusEngine
    let snapshot: FocusSessionSnapshot
    let restSeconds: Int

    @State private var sessions: [FocusSessionSnapshot] = []
    @State private var punched = false
    @State private var taskDone = false

    private var binding: FocusBinding { snapshot.binding }
    private var minutes: Int { snapshot.plannedSeconds / 60 }

    var body: some View {
        FocusDimmedCard {
            VStack(spacing: 0) {
                Text(snapshot.theme.unitName).font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary)
                Text(snapshot.theme.doneTitle)
                    .font(.holoEditorialSerifFixed(size: 24, bold: true))
                    .foregroundStyle(Color.holoToolText)
                    .padding(.top, 2)
                Text(resultSubtitle)
                    .font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary).padding(.top, 2)
                ZStack {
                    (snapshot.theme.usesNightPage ? FocusPalette.night : Color.holoToolInset)
                    FocusThemeArt(
                        theme: snapshot.theme,
                        progress: snapshot.theme == .incense ? 0.97 : 1,
                        time: 3,
                        elapsed: Double(snapshot.plannedSeconds),
                        totalMinutes: max(1, snapshot.plannedSeconds / 60),
                        viewport: snapshot.theme.thumbViewport
                    )
                }
                .frame(width: 96, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.vertical, 14)

                bindingBlock

                Text("今日 \(todayCount)/\(engine.dailyGoal) · 连续 \(streak) 天")
                    .font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.vertical, 12)

                HStack(spacing: 10) {
                    if restSeconds > 0 {
                        Button("休息 \(restSeconds / 60) 分钟") { engine.beginRest() }.buttonStyle(.holoPrimary)
                    }
                    Button("再来一个") { again() }.buttonStyle(.holoSecondary)
                    Button("结束") { engine.finishAll() }.buttonStyle(.holoGhostInk)
                }
            }
        }
        .task { sessions = (try? FocusSessionRepository.shared.allSnapshots()) ?? [] }
    }

    private func punchHint(kind: FocusPunchKind, done: Bool) -> String {
        switch kind {
        case .checkIn: return done ? String(localized: "今天已打卡") : String(localized: "要顺手打卡吗？")
        case .recordMinutes: return done ? String(localized: "今天已有记录") : String(localized: "要把这 \(minutes) 分钟记入今天吗？")
        case .none: return String(localized: "这个习惯需要自己记录")
        }
    }

    private var resultSubtitle: String {
        let base = String(localized: "\(minutes) 分钟")
        guard binding.isBound, let title = binding.title else { return base }
        return "\(base) · \(title)"
    }

    @ViewBuilder private var bindingBlock: some View {
        if binding.kind == .habit, let id = binding.id {
            let kind = FocusIntegration.punchKind(forHabitID: id)
            let done = punched || FocusIntegration.isPunchedToday(forHabitID: id)
            card {
                VStack(alignment: .leading, spacing: 2) {
                    Text("习惯「\(binding.title ?? "")」").font(.system(size: 13)).foregroundStyle(Color.holoToolText)
                    Text(punchHint(kind: kind, done: done))
                        .font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                }
                Spacer()
                if kind != .none, !done {
                    Button(kind == .checkIn ? String(localized: "顺手打卡") : String(localized: "记入")) {
                        punched = FocusIntegration.punchHabit(id: id, minutes: minutes)
                    }.buttonStyle(.holoPrimary)
                }
            }
        } else if binding.kind == .task, let id = binding.id {
            card {
                VStack(alignment: .leading, spacing: 2) {
                    Text("任务「\(binding.title ?? "")」").font(.system(size: 13)).foregroundStyle(Color.holoToolText)
                    Text("已计入实际耗时 +\(minutes) 分").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                }
                Spacer()
                if taskDone {
                    Text("✓ 已完成").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                } else {
                    Button("标记完成") {
                        FocusIntegration.completeTask(id: id)
                        taskDone = true
                    }.buttonStyle(.holoPrimary)
                }
            }
        }
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 8, content: content)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.holoToolSurface))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.holoToolBorder, lineWidth: 0.5))
    }

    private var todayCount: Int {
        FocusStatsCalculator.completedCount(on: Date(), sessions: sessions, calendar: .current)
    }

    private var streak: Int {
        FocusStatsCalculator.streakDays(sessions: sessions, now: Date(), calendar: .current)
    }

    private func again() {
        let b = binding
        engine.finishAll()
        engine.start(binding: b)
    }
}

struct FocusRestDoneCard: View {
    @ObservedObject var engine: FocusEngine

    var body: some View {
        FocusDimmedCard {
            VStack(spacing: 12) {
                Text("休息结束").font(.holoEditorialSerifFixed(size: 20, bold: true)).foregroundStyle(Color.holoToolText)
                Text("要接着来一个吗？").font(.system(size: 13)).foregroundStyle(Color.holoToolTextSecondary)
                HStack(spacing: 10) {
                    Button("再来一个") {
                        engine.finishAll()
                        engine.start(binding: .none)
                    }.buttonStyle(.holoPrimary)
                    Button("结束") { engine.finishAll() }.buttonStyle(.holoGhostInk)
                }
            }
        }
    }
}
