//
//  DailyKanbanEntryButton.swift
//  Holo
//
//  首页中心「今天」入口按钮
//
//  球体视觉保持原版：数据驱动三环轨道（总进度/习惯/任务）+ 中心呼吸光点，布局不动。
//  新版增量（todayCommandCenterEnabled + viewModel 注入）只有一处：
//  球体正下方显示「今天」标题与状态摘要（偏浅灰小字，位置由东林拍板 2026-09-14），
//  不把摘要压进球体中央。
//
//  持续动画由 TimelineView 以绝对时间为相位驱动（东林 2026-10-06 拍板：光球永转、
//  不受系统减少动态效果约束）——角度只由时间戳决定，暂停恢复/页面遮挡/门控翻转
//  都从当前时刻继续，不存在「转一半跳回起点」的相位重置。
//

import Combine
import SwiftUI

struct DailyKanbanEntryButton: View {

    @AppStorage(HoloMotionRollout.interactionKey) private var motionEnabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.holoMotionSurfaceIsActive) private var surfaceActive

    let action: () -> Void
    /// 新版统一 ViewModel（HomeView 持有唯一实例；注入后才显示下方标题+摘要）。
    var todayViewModel: HoloTodayViewModel? = nil
    // Onboarding previews must not write the selected skin or query live progress.
    var previewStyle: HomeTemplateStyle? = nil
    var previewHour: Int? = nil
    var previewCaption: String? = nil
    private var dialDate: Date {
        guard let hour = previewHour else { return Date() }
        return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
    }

    @ObservedObject private var displaySettings = HabitStatsDisplaySettings.shared
    @ObservedObject private var homeTemplate = HomeTemplateManager.shared

    @State private var animatedOverall: Double = 0
    @State private var animatedHabit: Double = 0
    @State private var animatedTask: Double = 0

    // MARK: - 进度缓存

    /// 缓存进度值，避免动画驱动的 body 重渲染触发重复 Core Data 查询
    @State private var cachedTaskPercent: Double = 0
    @State private var cachedHabitPercent: Double = 0
    @State private var cachedOverallPercent: Double = 0
    /// 首页被常驻模块遮挡时收到数据变更只标脏，恢复露面时补刷（不抢占前台打卡/完成动效帧）
    @State private var needsProgressRefresh = false

    /// 统一刷新三环进度（仅在数据变更时调用，而非每次 body 求值）
    private func refreshProgress() {
        guard previewStyle == nil else { return }
        let todoRepo = TodoRepository.shared
        let habitRepo = HabitRepository.shared
        let t = todoRepo.getDailyKanbanProgress()
        // 显式全部关闭（configured 标记）→ 看板进度归零，不回退成「显示全部」
        let h: (completed: Int, total: Int)
        if let visibleIds = displaySettings.effectiveDashboardVisibleIds(), visibleIds.isEmpty {
            h = (0, 0)
        } else {
            let visibleIds = displaySettings.dashboardVisibleHabitIds
            let visibleSet = Set(visibleIds)
            // 过期白名单（习惯 UUID 重建后）一个都匹配不上时回退全部，防止看板进度莫名归零
            let effectiveIds: [UUID]? = visibleIds.isEmpty
                ? nil
                : (habitRepo.activeHabits.contains { visibleSet.contains($0.id) } ? visibleIds : nil)
            h = habitRepo.getTodayCheckInProgress(visibleHabitIds: effectiveIds)
        }
        cachedTaskPercent = t.total > 0 ? Double(t.completed) / Double(t.total) : 0
        cachedHabitPercent = h.total > 0 ? Double(h.completed) / Double(h.total) : 0
        let overall = Double(t.total + h.total)
        cachedOverallPercent = overall > 0 ? Double(t.completed + h.completed) / overall : 0
    }

    /// 是否显示下方「今天」标题与摘要（新版增量；球体两种形态完全一致）。
    private var showsCaption: Bool {
        HoloTodayRolloutPolicy.isEnabled && todayViewModel != nil
    }

    /// 持续运转的门：动效开关开启、首页可见、App 前台。减少动态效果不停转（2026-10-06 拍板）。
    private var ambientMotionActive: Bool {
        motionEnabled && surfaceActive && scenePhase == .active && (previewStyle == nil || !reduceMotion)
    }

    // MARK: - Body

    var body: some View {
        Group {
            switch previewStyle ?? homeTemplate.currentStyle {
            case .classic:
                sphere
            case .sundial:
                sundialCenterpiece
            case .moonPhase:
                moonPhaseCenterpiece
            }
        }
        .buttonStyle(HoloPressStyle())
        .onAppear {
            refreshProgress()
            animatedOverall = cachedOverallPercent
            animatedHabit = cachedHabitPercent
            animatedTask = cachedTaskPercent
        }
        .onReceive(NotificationCenter.default.publisher(for: .todoDataDidChange)) { _ in
            if surfaceActive {
                refreshProgress()
            } else {
                needsProgressRefresh = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .habitDataDidChange)) { _ in
            if surfaceActive {
                refreshProgress()
            } else {
                needsProgressRefresh = true
            }
        }
        .onChange(of: surfaceActive) { _, isActive in
            if isActive && needsProgressRefresh {
                needsProgressRefresh = false
                refreshProgress()
            }
        }
        .onChange(of: displaySettings.dashboardVisibleHabitIds) { _, _ in
            refreshProgress()
        }
        // activeHabits 由 HomeView.task 异步 setup 加载，onAppear 时仍为空；
        // 仅监听数量变化而非整个 HabitRepository.objectWillChange，避免隐藏期间打卡触发重绘
        .onReceive(HabitRepository.shared.$activeHabits.map(\.count).removeDuplicates().dropFirst()) { _ in
            if surfaceActive {
                refreshProgress()
            } else {
                needsProgressRefresh = true
            }
        }
        .onChange(of: cachedOverallPercent) { _, newValue in
            withAnimation(reduceMotion || !motionEnabled ? nil : .spring(response: 0.8, dampingFraction: 0.7)) {
                animatedOverall = newValue
            }
        }
        .onChange(of: cachedHabitPercent) { _, newValue in
            withAnimation(reduceMotion || !motionEnabled ? nil : .spring(response: 0.8, dampingFraction: 0.7)) {
                animatedHabit = newValue
            }
        }
        .onChange(of: cachedTaskPercent) { _, newValue in
            withAnimation(reduceMotion || !motionEnabled ? nil : .spring(response: 0.8, dampingFraction: 0.7)) {
                animatedTask = newValue
            }
        }
    }

    // MARK: - 球体（原版布局：三环轨道 + 中心呼吸光点）

    private var sphere: some View {
        TimelineView(.animation(paused: !ambientMotionActive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                // 外环（320pt）— 缓慢旋转
                Circle()
                    .stroke(
                        Color.holoPrimary.opacity(0.08),
                        style: StrokeStyle(lineWidth: 0.5, dash: [4, 8])
                    )
                    .frame(width: 320, height: 320)
                    .rotationEffect(.degrees(Self.orbitAngle(t, period: 90) * 0.3))
                    .allowsHitTesting(false)

                // 外环（256pt）— 较快旋转
                Circle()
                    .stroke(
                        Color.holoPrimary.opacity(0.15),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 8])
                    )
                    .frame(width: 256, height: 256)
                    .rotationEffect(.degrees(Self.orbitAngle(t, period: 90) * 0.5))
                    .allowsHitTesting(false)

                mainButton(at: t)
            }
            .frame(width: 192, height: 192)
        }
    }

    /// 环绕角度只由绝对时间决定：每 period 秒一圈，相位跨任何中断连续。
    private static func orbitAngle(_ t: Double, period: Double) -> Double {
        (t / period).truncatingRemainder(dividingBy: 1) * 360
    }

    private func mainButton(at t: Double) -> some View {
        let ring1 = Self.orbitAngle(t, period: 90)
        let ring2 = -Self.orbitAngle(t, period: 60)
        let ring3 = Self.orbitAngle(t, period: 45)
        // 呼吸沿用原参数：中心光点 0.6↔1.0、整体 1↔1.03，周期 4s 正弦往返
        let centerPulse = 0.8 + 0.2 * sin(2 * .pi * t / 4)
        let breathScale = 1.015 + 0.015 * sin(2 * .pi * t / 4)
        return Button(action: action) {
            ZStack {
                // 渐变填充
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [.holoPrimaryLight, .holoPrimary, .holoPrimaryDark],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                // 外环（104pt，原 80 放大 30%）— 总体进度（素四终稿：细金丝降调）
                progressOrbit(size: 104, progress: animatedOverall, opacity: 0.55, lineWidth: 3.5, rotation: ring1)

                // 中环（75pt，原 58 放大 30%）— 习惯进度
                progressOrbit(size: 75, progress: animatedHabit, opacity: 0.38, lineWidth: 2.8, rotation: ring2)

                // 内环（49pt，原 38 放大 30%）— 任务进度
                progressOrbit(size: 49, progress: animatedTask, opacity: 0.26, lineWidth: 2.2, rotation: ring3)

                // 中心呼吸光点
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.6), Color.white.opacity(0)],
                            center: .center,
                            startRadius: 0,
                            endRadius: 10
                        )
                    )
                    .frame(width: 20, height: 20)
                    .scaleEffect(centerPulse)

                // 状态铭文：沿球内下弧逐字排布（素四终稿，弧 r=72）
                ArcInscriptionText(text: captionText)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 192, height: 192)
        .contentShape(Circle())
        .shadow(color: .holoPrimary.opacity(0.3), radius: 30)
        .scaleEffect(breathScale)
        .accessibilityLabel(Text("今天，\(captionText)，按钮"))
    }

    private var captionText: String {
        if let previewCaption { return previewCaption }
        guard let vm = todayViewModel else {
            return String(localized: "查看今天")
        }
        if case .ready(let snapshot) = vm.state {
            if snapshot.primaryFocus?.severity == .risk {
                return String(localized: "1 件事需要关注")
            }
            let agendaCount = snapshot.agenda.count
            if agendaCount > 0 {
                return String(localized: "今天有\(agendaCount)项安排")
            }
            if snapshot.primaryFocus != nil {
                return String(localized: "1 件事值得推进")
            }
            return String(localized: "今天暂无紧急事项")
        }
        if vm.lastSnapshot != nil {
            return String(localized: "查看今天")
        }
        return String(localized: "正在整理今天")
    }

    // MARK: - 数据驱动三环

    /// 进度轨道（素四终稿：细金丝，无末端光点）
    private func progressOrbit(
        size: CGFloat, progress: Double,
        opacity: Double, lineWidth: CGFloat,
        rotation: Double
    ) -> some View {
        ZStack {
            // 底层轨道
            Circle()
                .stroke(Color.white.opacity(opacity * 0.15), lineWidth: lineWidth)
                .frame(width: size, height: size)

            // 进度弧
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.white.opacity(opacity), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .frame(width: size, height: size)
                .rotationEffect(.degrees(-90))

            // 末端光点
            let tipAngle = (-90 + progress * 360) * .pi / 180
            let tipRadius = size / 2
            Circle()
                .fill(Color.white.opacity(opacity))
                .frame(width: lineWidth + 2, height: lineWidth + 2)
                .blur(radius: 1)
                .offset(x: tipRadius * cos(tipAngle), y: tipRadius * sin(tipAngle))
        }
        .rotationEffect(.degrees(rotation))
    }
}

/// 弧形铭文：文字沿下弧逐字排布，字顶朝圆心（素四终稿「今天有 3 项安排」形态）。
/// 弧半径 72pt（三环 104 外、球缘 88 内的安全环带），字号 10.5。
private struct ArcInscriptionText: View {
    let text: String
    var radius: CGFloat = 72
    var fontSize: CGFloat = 10.5

    var body: some View {
        let chars = Array(text)
        // 每字弧向步进（度）：字宽+字距 ≈ 13pt / 72pt 半径 ≈ 10.4°
        let step: Double = 10.4
        let n = Double(chars.count)
        return ZStack {
            ForEach(0..<chars.count, id: \.self) { index in
                let theta = (Double(index) - (n - 1) / 2) * step
                let rad = theta * .pi / 180
                Text(String(chars[index]))
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .rotationEffect(.degrees(-theta))
                    .offset(
                        x: radius * sin(rad),
                        y: radius * cos(rad)
                    )
            }
        }
        .lineLimit(1)
        .accessibilityHidden(true) // 摘要语义已并入球体按钮 accessibility label
    }
}

// MARK: - 首页高审美模板中心件（2026-11-24：方案 ② 日晷时间针 & 方案 ④ 盈亏月相）

extension DailyKanbanEntryButton {

    // MARK: 方案 ② · 纸本星象 · 日晷时间针

    private var sundialCenterpiece: some View {
        TimelineView(.animation(paused: !ambientMotionActive)) { timeline in
            let now = timeline.date
            let t = now.timeIntervalSinceReferenceDate
            let outerRotate = Self.orbitAngle(t, period: 120)
            // 参考经典光球进度环，两条进度弧均朝光点头部方向（顺时针）差速巡游，避免橙色彗尾倒退飞行
            let taskArcOrbit = Self.orbitAngle(t, period: 84)
            let habitArcOrbit = Self.orbitAngle(t, period: 56) + 135.0
            let tipBreath = 0.72 + 0.28 * sin(2 * .pi * t / 4.2)
            let dialHalo = 0.85 + 0.15 * sin(2 * .pi * t / 5.5)
            // 实时日晷指针角：按 24 小时完整 360° 表盘平滑推进（正午 12:00 指顶 0°，18:00 指右 90°，00:00 指底 180°，06:00 指左 270°） + 极轻微秒级游丝摆动
            let baseDegrees = Self.sundialHandDegrees(at: previewHour == nil ? now : dialDate)
            let microSweep = 0.45 * sin(2 * .pi * t / 3.2)
            let handDegrees = baseDegrees + microSweep

            VStack(spacing: 10) {
                Button(action: action) {
                    ZStack {
                        sundialPaperHalo(halo: dialHalo)
                        sundialDashedRing(rotation: outerRotate)
                        sundialDialTicks()
                        // 外进度弧：任务（渐变暖墨，随轨道缓慢滚动）
                        editorialGradientArc(
                            size: 162,
                            progress: animatedTask,
                            trackOpacity: 0.08,
                            colors: [Color.holoAlmanacInk.opacity(0.20), Color.holoAlmanacInk.opacity(0.78)],
                            tipColor: Color.holoAlmanacInk,
                            lineWidth: 1.8,
                            tipGlow: false,
                            rotation: taskArcOrbit
                        )
                        // 内进度弧：习惯（渐进朱砂橙 + 微光尾点，随轨道对向滚动）
                        editorialGradientArc(
                            size: 138,
                            progress: animatedHabit,
                            trackOpacity: 0.07,
                            colors: [Color.holoPrimaryLight.opacity(0.45), Color.holoPrimary],
                            tipColor: Color.holoPrimary,
                            lineWidth: 2.2,
                            tipGlow: true,
                            tipPulse: tipBreath,
                            rotation: habitArcOrbit
                        )
                        sundialDialFace()
                        sundialHand(degrees: handDegrees, breath: tipBreath)
                        sundialCenterAxis()
                    }
                    .frame(width: 196, height: 196)
                    .contentShape(Circle())
                }
                .accessibilityLabel(Text("今天，\(captionText)，按钮"))

                editorialBelowCaption
            }
        }
    }

    /// 24 小时日晷天象表盘角度：正午 12:00 指正上方（0°），18:00 指正右（+90°），午夜 00:00 指正下（±180°），清晨 06:00 指正左（-90°）
    static func sundialHandDegrees(at date: Date, calendar: Calendar = .current) -> Double {
        let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hourFloat = Double(comps.hour ?? 12)
            + Double(comps.minute ?? 0) / 60.0
            + Double(comps.second ?? 0) / 3600.0
        return ((hourFloat - 12.0) / 24.0) * 360.0
    }

    // MARK: 方案 ② 图层函数（按视觉图层拆小类型检查单元，修饰符/顺序/数值与原实现一致）

    /// 极柔纸面底光晕（236pt 径向渐变）
    private func sundialPaperHalo(halo: Double) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [
                        Color.holoPrimary.opacity(0.08 * halo),
                        Color.holoAlmanacInk.opacity(0.03),
                        Color.clear
                    ],
                    center: .center,
                    startRadius: 24,
                    endRadius: 118
                )
            )
            .frame(width: 236, height: 236)
            .allowsHitTesting(false)
    }

    /// 外虚线天象环（216pt，120s 缓慢匀速旋转 + 对向天象星点）
    private func sundialDashedRing(rotation: Double) -> some View {
        ZStack {
            Circle()
                .stroke(
                    Color.holoAlmanacInk.opacity(0.14),
                    style: StrokeStyle(lineWidth: 0.75, dash: [2, 6])
                )
                .frame(width: 216, height: 216)

            Circle()
                .fill(Color.holoPrimary.opacity(0.72))
                .frame(width: 3.5, height: 3.5)
                .offset(y: -108)

            Circle()
                .fill(Color.holoAlmanacInk.opacity(0.38))
                .frame(width: 2.8, height: 2.8)
                .offset(y: 108)
        }
        .rotationEffect(.degrees(rotation))
        .allowsHitTesting(false)
    }

    /// 60 枚精密表盘刻度（Canvas 零开销绘制；角度统一 CGFloat，避免 Double/CGFloat 混算拖慢类型检查）
    private func sundialDialTicks() -> some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outerR: CGFloat = 95
            for i in 0..<60 {
                let angle = CGFloat(i) * 6.0 * .pi / 180.0
                let isCardinal = i % 15 == 0
                let isHour = i % 5 == 0
                let len: CGFloat = isCardinal ? 7.5 : (isHour ? 4.5 : 2.2)
                let p1 = CGPoint(x: center.x + (outerR - len) * cos(angle), y: center.y + (outerR - len) * sin(angle))
                let p2 = CGPoint(x: center.x + outerR * cos(angle), y: center.y + outerR * sin(angle))
                var path = Path()
                path.move(to: p1)
                path.addLine(to: p2)
                ctx.stroke(
                    path,
                    with: .color(Color.holoAlmanacInk.opacity(isCardinal ? 0.36 : (isHour ? 0.22 : 0.11))),
                    lineWidth: isCardinal ? 1.1 : 0.65
                )
            }
        }
        .frame(width: 196, height: 196)
        .allowsHitTesting(false)
    }

    /// 中央陶瓷/纸质微凸盘面（108pt + 描边 overlay + 阴影，零文字纯留白）
    private func sundialDialFace() -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [
                        Color.holoCardBackground,
                        Color.holoPaper
                    ],
                    center: UnitPoint(x: 0.38, y: 0.32),
                    startRadius: 4,
                    endRadius: 62
                )
            )
            .frame(width: 108, height: 108)
            .overlay(
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.65), Color.holoAlmanacInk.opacity(0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.85
                    )
            )
            .shadow(color: Color.holoAlmanacInk.opacity(0.08), radius: 12, x: 0, y: 5)
    }

    /// 精工日晷时间针（胶囊 + 两个圆点，随当下真实时刻平滑指向）
    private func sundialHand(degrees: Double, breath: Double) -> some View {
        ZStack {
            // 指针主体（细锥形 + 尾平衡针）
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [Color.holoAlmanacInk, Color.holoAlmanacInk.opacity(0.75)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 1.7, height: 42)
                .offset(y: -14)
                .shadow(color: Color.holoAlmanacInk.opacity(0.22), radius: 2, x: 1, y: 2)

            // 针尖朱砂微光点（4.2s 呼吸）
            Circle()
                .fill(Color.holoPrimary.opacity(0.32 * breath))
                .frame(width: 11, height: 11)
                .blur(radius: 2.5)
                .offset(y: -35)

            Circle()
                .fill(Color.holoPrimary)
                .frame(width: 4.5, height: 4.5)
                .offset(y: -35)
        }
        .rotationEffect(.degrees(degrees))
        .allowsHitTesting(false)
    }

    /// 中心表轴（双层同心圆）
    private func sundialCenterAxis() -> some View {
        ZStack {
            Circle()
                .fill(Color.holoAlmanacInk)
                .frame(width: 7.5, height: 7.5)
            Circle()
                .fill(Color.holoPaper)
                .frame(width: 2.5, height: 2.5)
        }
    }

    // MARK: 方案 ④ · 盈亏月相 · 晨昏切面

    private var moonPhaseCenterpiece: some View {
        TimelineView(.animation(paused: !ambientMotionActive)) { timeline in
            let now = timeline.date
            let t = now.timeIntervalSinceReferenceDate
            let starOrbit1 = Self.orbitAngle(t, period: 95)
            let starOrbit2 = -Self.orbitAngle(t, period: 130)
            // 两条进度弧均朝光点头部方向（顺时针）差速巡游，让高亮光点始终领航在最前方、拖尾在后
            let taskArcOrbit = Self.orbitAngle(t, period: 80)
            let habitArcOrbit = Self.orbitAngle(t, period: 54) + 135.0
            let meridianOrbit = Self.orbitAngle(t, period: 110)
            let lunarBreath = 0.82 + 0.18 * sin(2 * .pi * t / 5.0)
            let starPulse = 0.55 + 0.45 * sin(2 * .pi * t / 3.8)
            // 清晨 06:00 起步（一弯细眉月）→ 傍晚 18:00 半月 → 夜间 21:00 约七分满 → 24:00 满月
            let phaseProgress = Self.moonDayPhaseProgress(at: previewHour == nil ? now : dialDate)

            VStack(spacing: 10) {
                Button(action: action) {
                    ZStack {
                        moonPhaseHalo(breath: lunarBreath)
                        moonStarOrbitOuter(orbit: starOrbit1, pulse: starPulse)
                        moonStarOrbitInner(orbit: starOrbit2, pulse: starPulse)
                        // 外进度弧：任务（暮蓝-暖墨渐变，随轨道缓慢滚动）
                        editorialGradientArc(
                            size: 160,
                            progress: animatedTask,
                            trackOpacity: 0.08,
                            colors: [Color.holoInfo.opacity(0.22), Color.holoAlmanacInk.opacity(0.72)],
                            tipColor: Color.holoAlmanacInk,
                            lineWidth: 1.6,
                            tipGlow: false,
                            rotation: taskArcOrbit
                        )
                        // 内进度弧：习惯（暖金-朱砂渐变，随轨道对向滚动）
                        editorialGradientArc(
                            size: 140,
                            progress: animatedHabit,
                            trackOpacity: 0.07,
                            colors: [Color.holoPrimaryLight.opacity(0.4), Color.holoPrimary],
                            tipColor: Color.holoPrimary,
                            lineWidth: 2.0,
                            tipGlow: true,
                            tipPulse: starPulse,
                            rotation: habitArcOrbit
                        )
                        moonPhaseDial(phase: phaseProgress, breath: lunarBreath, meridianOrbit: meridianOrbit)
                    }
                    .frame(width: 196, height: 196)
                    .contentShape(Circle())
                }
                .accessibilityLabel(Text("今天，\(captionText)，按钮"))

                editorialBelowCaption
            }
        }
    }

    /// 24 小时清醒作息月相盈满度（视觉面积均匀映射）：
    /// - 清晨 06:00 起步：一弯细眉月（phase = 0.12，亮面面积约 4%）
    /// - 正午 12:00：上峨眉月（phase = 0.31，亮面面积约 22%）
    /// - 傍晚 18:00：上弦半月（phase = 0.50，亮面与暗面刚好各占 50%）
    /// - 夜间 21:00：七分盈凸月（phase = 0.67，亮面约 73%，左侧保留约 27% 清晰暗面月牙）
    /// - 午夜 24:00：满月（phase = 1.00）；凌晨 00:00–06:00 守夜归寂为细眉月（0.08 → 0.12）
    static func moonDayPhaseProgress(at date: Date, calendar: Calendar = .current) -> Double {
        let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hourFloat = Double(comps.hour ?? 0)
            + Double(comps.minute ?? 0) / 60.0
            + Double(comps.second ?? 0) / 3600.0
        if hourFloat < 6.0 {
            let dawnProgress = max(0.0, min(1.0, hourFloat / 6.0))
            return 0.08 + 0.04 * dawnProgress
        }
        // 06:00 -> 24:00 共 18 小时清醒活跃期：
        // 采用 p < 0.5 与 p > 0.5 分段且对凸月段做幂次柔化（exponent 1.35），抵消球面余弦在中点附近的陡峭膨胀，让晚 9 点依然保留约 1/4 鲜明暗面
        let activeProgress = max(0.0, min(1.0, (hourFloat - 6.0) / 18.0))
        if activeProgress <= (2.0 / 3.0) {
            // 06:00 (0.0) -> 18:00 (2/3)：从 0.12 线性推进至 0.50（18:00 精准半月）
            let t = activeProgress / (2.0 / 3.0)
            return 0.12 + 0.38 * t
        } else {
            // 18:00 (2/3) -> 24:00 (1.0)：从 0.50 柔化推进至 1.00（21:00 时 t=0.5，phase ≈ 0.67，亮面面积 73%、暗面面积 27%）
            let t = (activeProgress - 2.0 / 3.0) / (1.0 / 3.0)
            return 0.50 + 0.50 * pow(t, 1.35)
        }
    }

    /// 真实天文球面月相切面路径（rect 内的亮面区域：0 = 极细眉月，0.5 = 上弦半月，1.0 = 满月）
    static func lunarLitPath(in rect: CGRect, phase: Double) -> Path {
        let p = max(0.0, min(1.0, phase))
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) / 2.0
        guard p < 0.999 else {
            return Path(ellipseIn: rect)
        }
        // 晨昏线半短轴：cos(pi * p)，p < 0.5 时向左凹（眉月），p = 0.5 为垂直直线（半月），p > 0.5 向左凸（盈凸月）
        let terminatorRx = CGFloat(cos(.pi * p)) * r
        let steps = 48
        var path = Path()
        // 右侧外圆弧（从顶到底：-pi/2 -> +pi/2）
        for i in 0...steps {
            let theta = -.pi / 2.0 + (.pi * Double(i) / Double(steps))
            let x = cx + r * CGFloat(cos(theta))
            let y = cy + r * CGFloat(sin(theta))
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        // 晨昏分界椭圆弧（从底回顶：+pi/2 -> -pi/2）
        for i in 1...steps {
            let theta = .pi / 2.0 - (.pi * Double(i) / Double(steps))
            let x = cx + terminatorRx * CGFloat(cos(theta))
            let y = cy + r * CGFloat(sin(theta))
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.closeSubpath()
        return path
    }

    // MARK: 方案 ④ 图层函数（按视觉图层拆小类型检查单元，修饰符/顺序/数值与原实现一致）

    /// 柔和呼吸月晕（236pt 径向渐变光环）
    private func moonPhaseHalo(breath: Double) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [
                        Color.holoPrimaryLight.opacity(0.24 * breath),
                        Color.holoInfo.opacity(0.08 * breath),
                        Color.clear
                    ],
                    center: .center,
                    startRadius: 34,
                    endRadius: 118
                )
            )
            .frame(width: 236, height: 236)
            .scaleEffect(0.98 + 0.03 * breath)
            .allowsHitTesting(false)
    }

    /// 外星轨细环 + 2 颗缓慢巡游的微光星点（外轨 212pt）
    private func moonStarOrbitOuter(orbit: Double, pulse: Double) -> some View {
        ZStack {
            Circle()
                .stroke(
                    Color.holoAlmanacInk.opacity(0.12),
                    style: StrokeStyle(lineWidth: 0.65, dash: [1.5, 7])
                )
                .frame(width: 212, height: 212)

            Circle()
                .fill(Color.holoPrimary.opacity(0.75 * pulse))
                .frame(width: 4, height: 4)
                .shadow(color: Color.holoPrimary.opacity(0.5), radius: 4)
                .offset(y: -106)
        }
        .rotationEffect(.degrees(orbit))
        .allowsHitTesting(false)
    }

    /// 内星轨细环（184pt）+ 对向巡游星点
    private func moonStarOrbitInner(orbit: Double, pulse: Double) -> some View {
        ZStack {
            Circle()
                .stroke(Color.holoAlmanacInk.opacity(0.07), lineWidth: 0.6)
                .frame(width: 184, height: 184)

            Circle()
                .fill(Color.holoAlmanacInk.opacity(0.45 * pulse))
                .frame(width: 3, height: 3)
                .offset(y: 92)
        }
        .rotationEffect(.degrees(orbit))
        .allowsHitTesting(false)
    }

    /// 立体月相表盘（106pt，随 24 小时呈现新月 → 峨眉月 → 上弦半月 → 盈凸月 → 满月的真实球面晨昏切面）
    private func moonPhaseDial(phase: Double, breath: Double, meridianOrbit: Double) -> some View {
        ZStack {
            // 表盘基底（晨昏微光）
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.holoInfo.opacity(0.16),
                            Color.holoAlmanacInk.opacity(0.10)
                        ],
                        center: UnitPoint(x: 0.35, y: 0.35),
                        startRadius: 6,
                        endRadius: 56
                    )
                )
                .frame(width: 106, height: 106)
                .background(Color.holoPaper, in: Circle())

            // 立体月轮（58pt：深炭暗面底盘 + 暖银白亮面球体切面，浅色与深色模式均保持真实月球明暗对比）
            ZStack {
                // 月球暗面（未被照亮的背光面，保留微弱地球反照灰阶）
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.holoMoonShadowEdge,
                                Color.holoMoonShadowBase
                            ],
                            center: UnitPoint(x: 0.28, y: 0.30),
                            startRadius: 4,
                            endRadius: 38
                        )
                    )
                    .frame(width: 58, height: 58)

                // 月球亮面（随 24 小时逐渐盈满的暖银月白切面）
                Canvas { ctx, size in
                    let rect = CGRect(origin: .zero, size: size)
                    let litPath = Self.lunarLitPath(in: rect, phase: phase)
                    ctx.fill(
                        litPath,
                        with: .radialGradient(
                            Gradient(colors: [
                                Color.holoMoonLitHighlight,
                                Color.holoMoonLitBody,
                                Color.holoMoonLitRim
                            ]),
                            center: CGPoint(x: size.width * 0.65, y: size.height * 0.35),
                            startRadius: 2,
                            endRadius: size.width * 0.65
                        )
                    )
                }
                .frame(width: 58, height: 58)

                // 月轮外极细银边
                Circle()
                    .stroke(Color.holoAlmanacInk.opacity(0.24), lineWidth: 0.75)
                    .frame(width: 58, height: 58)
            }
            .shadow(color: Color.holoAlmanacInk.opacity(0.12), radius: 8, x: 0, y: 3)

            // 经线朱砂星点（沿月轮外轨缓慢巡游）
            Circle()
                .fill(Color.holoPrimary)
                .frame(width: 4, height: 4)
                .shadow(color: Color.holoPrimary.opacity(0.45 * breath), radius: 4)
                .offset(y: -41)
                .rotationEffect(.degrees(meridianOrbit))

            // 外环高光描边
            Circle()
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.55), Color.holoAlmanacInk.opacity(0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
                .frame(width: 106, height: 106)
        }
        .shadow(color: Color.holoAlmanacInk.opacity(0.08), radius: 14, x: 0, y: 6)
    }

    // MARK: 公共组件：渐变进度弧 + 圆环下方静谧摘要

    private func editorialGradientArc(
        size: CGFloat,
        progress: Double,
        trackOpacity: Double,
        colors: [Color],
        tipColor: Color,
        lineWidth: CGFloat,
        tipGlow: Bool,
        tipPulse: Double = 1.0,
        rotation: Double = 0
    ) -> some View {
        let clamped = max(0, min(1, progress))
        let tipAngle = (-90 + clamped * 360) * .pi / 180
        let tipRadius = size / 2
        return ZStack {
            Circle()
                .stroke(Color.holoAlmanacInk.opacity(trackOpacity), lineWidth: 0.9)
                .frame(width: size, height: size)

            if clamped > 0.005 {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: colors),
                            center: .center,
                            startAngle: .degrees(0),
                            endAngle: .degrees(max(12, clamped * 360))
                        ),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .frame(width: size, height: size)
                    .rotationEffect(.degrees(-90))

                if tipGlow {
                    Circle()
                        .fill(tipColor.opacity(0.32 * tipPulse))
                        .frame(width: lineWidth + 6, height: lineWidth + 6)
                        .blur(radius: 2.5)
                        .offset(x: tipRadius * cos(tipAngle), y: tipRadius * sin(tipAngle))
                }

                Circle()
                    .fill(tipColor)
                    .frame(width: lineWidth + 1.5, height: lineWidth + 1.5)
                    .offset(x: tipRadius * cos(tipAngle), y: tipRadius * sin(tipAngle))
            }
        }
        .rotationEffect(.degrees(rotation))
        .allowsHitTesting(false)
    }

    /// 圆环正下方摘要：衬线「今天」+ 克制细字状态，绝不压进圆内
    private var editorialBelowCaption: some View {
        VStack(spacing: 2) {
            Text(String(localized: "今天"))
                .font(.holoEditorialSerif(size: 13, bold: false))
                .kerning(1.6)
                .foregroundStyle(Color.holoAlmanacInk.opacity(0.82))

            Text(captionText)
                .font(.system(size: 11, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineLimit(1)
        }
        .accessibilityHidden(true)
    }
}

#Preview {
    ZStack {
        Color.holoBackground.ignoresSafeArea()
        DailyKanbanEntryButton { }
    }
}
