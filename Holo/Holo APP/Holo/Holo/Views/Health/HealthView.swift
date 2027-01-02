//
//  HealthView.swift
//  Holo
//
//  健康主视图
//

import SwiftUI
#if canImport(UIKit)
#else
import AppKit
#endif

// MARK: - HealthView

struct HealthView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var motionScenePhase
    @Environment(\.holoMotionSurfaceIsActive) private var motionSurfaceActive
    @AppStorage(HoloMotionRollout.interactionKey) private var motionEnabled = true
    private var animateSync: Bool { isRefreshing && motionEnabled && !reduceMotion && motionScenePhase == .active && motionSurfaceActive }
    @Environment(\.dismiss) private var dismiss
    /// ZStack 平级常驻模式下的关闭动作（由 HomeView 注入）。
    /// 未注入时（旧 sheet/cover 场景）fallback 到 @Environment(\.dismiss)。
    @Environment(\.holoDismiss) private var holoDismiss
    /// 统一关闭入口：优先 holoDismiss，否则 dismiss。
    private var close: () -> Void { holoDismiss ?? { dismiss() } }
    @ObservedObject private var repository = HealthRepository.shared
    /// 直达入口（今日看板睡眠行）：打开后切到该结束日并进入睡眠详情；消费后由调用方清空，下次打开回今天
    var initialSleepEndDay: Date? = nil
    var onInitialSleepConsumed: (() -> Void)? = nil
    @State private var selectedMetric: HealthMetricType?
    @State private var showBodyLoad = false
    @State private var weeklySleepData: [DailyHealthData] = []
    @State private var weeklyStepsData: [DailyHealthData] = []
    @State private var weeklyWorkoutData: [DailyHealthData] = []
    /// 趋势卡当前指标（睡眠/步数/运动可切换，默认睡眠）
    @State private var trendMetric: HealthMetricType = .sleep
    @State private var isRefreshing = false
    @State private var selectedDate: Date = Calendar.current.startOfDay(for: Date())
    /// 切天内容滑入方向：切明天从右进、切昨天从左进（switchDay 里更新）
    @State private var dayContentEdge: Edge = .leading
    /// 左右滑动切天的实时手势标记：快速轻扫时点击回调需同步读取，防止误触进详情/弹层
    @State private var daySwipeState = DaySwipeGestureState()
    @State private var dayData = HealthDayData()
    /// 所选结束日的按晚结果（方案第三步：主睡眠/额外记录与详情、「今日」同源）
    @State private var nightRecord: HealthNightSleepRecord?
    /// 身体负荷（方向 A 平行主卡片，吸收原「身体状态」三项体征）
    @State private var bodyLoadSnapshot: BodyLoadDaySnapshot?
    @State private var vitals30Days: [DailyVitals] = []
    @State private var vitalsCacheWindow: (start: Date, end: Date)?
    @State private var bodyLoadCalibration: BodyLoadCalibrationRecord?
    @State private var bodyLoadThoughtTag: BodyLoadCalibrationTag?
    @State private var bodyLoadThoughtDraft: String = ""
    /// 近期作息回顾（周期区，锚定今天不随切日变化）
    @State private var routineReview: HealthRoutineReview?
    @State private var showRoutineDetail = false
    @State private var showHealthSettingsGuide = false
    /// 周期段 AI 洞察的页面状态。进页触发挂在本页 .task 上而不是卡片自身：
    /// 洞察卡在首屏折叠线以下，卡片自己的出现回调要等滚到可见才触发（2026-12-25 模拟器实测），
    /// 挂在卡上会一直停在「正在分析」、迟迟不开始生成。
    @State private var insightViewModel = HealthInsightViewModel()
    /// 日期数据加载代数（R10，2026-10-04 体检）：快速切天时旧请求不得覆盖新日期
    @State private var dateLoadGeneration = 0

    /// 宽屏双栏（通宵冲刺 D1）：expanded 档左（hero+指标+数据源）/右（洞察+生活闭环+周趋势），
    /// 修复单列卡片流在 iPad 全宽拉伸的「放大版 iPhone」观感；iPhone/竖屏单列不变。
    @Environment(\.holoContentWidth) private var healthWindowWidth
    private var isExpandedWidth: Bool {
        HoloAdaptiveLayout.isExpandedWidth(healthWindowWidth)
    }

    private var snapshot: HealthDashboardSnapshot {
        let stepsAvail: HealthMetricAvailability = dayData.steps > 0 ? .available : .noData
        // 睡眠走按记录结束日归属的当日总睡眠（主睡眠 + 可采信小睡/额外睡眠），
        // 无可用记录时如实缺数，保证首页与详情页顶部总睡眠及近 7 天趋势一致
        let totalSleepHours = nightRecord?.totalAsleepHours
        let sleepAvail: HealthMetricAvailability = totalSleepHours != nil ? .available : .noData
        let workoutAvail: HealthMetricAvailability = dayData.workoutMinutes > 0 ? .available : .noData
        let standAvail: HealthMetricAvailability
        if dayData.standHours > 0 {
            standAvail = .available
        } else if dayData.activeMinutes > 0 {
            standAvail = .unsupported
        } else {
            standAvail = .noData
        }

        return HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(type: .steps, value: dayData.steps, availability: stepsAvail),
            sleep: HealthMetricSnapshot(type: .sleep, value: totalSleepHours ?? 0, availability: sleepAvail),
            workout: HealthMetricSnapshot(type: .workout, value: dayData.workoutMinutes, availability: workoutAvail),
            standOrActivity: HealthDashboardSnapshot.standOrActivitySnapshot(
                standHours: dayData.standHours,
                activeMinutes: dayData.activeMinutes,
                standAvailability: standAvail
            ),
            dataSourceState: repository.dataSourceState
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if shouldShowPermissionView {
                    topBackBar
                    HealthPermissionView(
                        onAuthorize: requestPermission,
                        onDismiss: { close() }
                    )
                } else if shouldShowUnavailableView {
                    topBackBar
                    unavailableView
                } else {
                    // 健康首页是密集仪表盘（环/指标格/芯片都按固定框排版），放大上限收在 xxxLarge 档，
                    // 再大会出现标题吃掉日期行、指标格挤出屏等溢出（2026-11-30 巡检实拍）
                    healthContent
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            }
            .navigationDestination(item: $selectedMetric) { metric in
                HealthDetailView(type: metric, selectedDate: $selectedDate)
            }
            .navigationDestination(isPresented: $showBodyLoad) {
                BodyLoadDetailView(
                    selectedDate: $selectedDate,
                    nightRecord: nightRecord,
                    routineReview: routineReview,
                    initialSnapshot: bodyLoadSnapshot,
                    initialVitals: vitals30DaysForSelectedDate,
                    onCalibrationUpdated: { updated in
                        bodyLoadCalibration = updated
                    }
                )
            }
            #if canImport(UIKit)
            .toolbar(.hidden, for: .navigationBar)
            #endif
        }
        // 手势挂在 NavigationStack 外面时让位判断恒失效（见 SwipeBackModifier 文档），
        // 必须按 push 状态显式门控：详情页/身体负荷页在前台时整层失效，
        // 边缘右滑交给两个子页面各自的 swipeBackToDismiss(ignoreNavigationStack: true)
        .swipeBackToDismiss(
            isEnabled: selectedMetric == nil && !showBodyLoad && bodyLoadThoughtTag == nil,
            isResidentScreenRoot: true
        ) {
            if selectedMetric != nil {
                selectedMetric = nil
            } else {
                close()
            }
        }
        .task {
            if let endDay = initialSleepEndDay {
                selectedDate = endDay
                selectedMetric = .sleep
                onInitialSleepConsumed?()
            }
            // 洞察先播种（有缓存立即显示）并发起后台按需生成，不等它；再刷新健康数据
            insightViewModel.load()
            await refreshAll()
        }
        .onChange(of: motionScenePhase) { _, phase in
            if phase == .active && (shouldShowUnavailableView || shouldShowPermissionView || showsTodayReauthorizePrompt) {
                Task { await refreshAll() }
            }
        }
        .onChange(of: selectedDate) {
            Task { await loadDateData(for: selectedDate) }
        }
        .sheet(isPresented: $showRoutineDetail) {
            HealthRoutineReviewDetailSheet(review: routineReview)
        }
        .alert("请在苹果「健康」中开启权限", isPresented: $showHealthSettingsGuide) {
            Button("打开「健康」App") { openAppleHealthApp() }
            Button("好", role: .cancel) {}
        } message: {
            Text("系统已记录过 Holo 的授权请求，无法重复弹窗。请打开「健康」App →「共享」→「App」→「Holo」（或前往「设置 → App → 健康 → 数据访问与设备」），确认读取开关已开启。")
        }
    }

    private var shouldShowPermissionView: Bool {
        !repository.hasRequestedPermission && repository.dataSourceState == .notRequested
    }

    private var shouldShowUnavailableView: Bool {
        repository.dataSourceState == .denied || repository.dataSourceState == .unavailable
    }

    private var showsTodayReauthorizePrompt: Bool {
        Calendar.current.isDateInToday(selectedDate)
            && snapshot.metrics.allSatisfy { $0.availability != .available }
            && !isRefreshing
    }

    /// 跳转苹果「健康」App（iOS 健康权限位于「健康」App 内，而非「设置 → Holo」）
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

    private var healthContent: some View {
        ZStack {
            VStack(spacing: 0) {
                headerView
                // 左右滑动切天（与账本页共用容器）：左缘 24pt 让位给右滑返回手势
                DaySwipeContainer(
                    state: daySwipeState,
                    onDayChange: { forward in switchDay(forward: forward) },
                    canSwipeForward: !Calendar.current.isDateInToday(selectedDate),
                    edgeExclusionWidth: 24
                ) {
                    // 方案甲拆段后 .id 不再挂在内容根上（周期段不随日期换身份），
                    // 滚动复位改由锚点 scrollTo 承担，ScrollViewReader 提供锚点滚动
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            if isExpandedWidth {
                                expandedColumns
                            } else {
                                singleColumnStack
                            }
                        }
                        .onChange(of: selectedDate) {
                            scrollToDateTop(proxy)
                        }
                    }
                }
            }
            .background(Color.holoToolBackground)

            if let tag = bodyLoadThoughtTag, let snapshot = bodyLoadSnapshot {
                BodyLoadThoughtCaptureOverlay(
                    tag: tag,
                    peakWindowText: snapshot.peakWindowText,
                    draftText: $bodyLoadThoughtDraft,
                    onSaveCalibrationOnly: {
                        bodyLoadCalibration = BodyLoadContextService.saveCalibration(tag: tag, for: selectedDate)
                        bodyLoadThoughtTag = nil
                    },
                    onSaveToThought: {
                        try? BodyLoadContextService.saveCalibrationAsThought(
                            date: selectedDate,
                            snapshot: snapshot,
                            tag: tag,
                            draftText: bodyLoadThoughtDraft
                        )
                        bodyLoadCalibration = BodyLoadContextService.loadCalibration(for: selectedDate)
                        bodyLoadThoughtTag = nil
                    },
                    onDismiss: {
                        bodyLoadThoughtTag = nil
                    }
                )
            }
        }
    }

    /// 单列阅读动线：日期段①（今天 + 身体负荷 + 近 7 天趋势）→ 周期段（洞察，不随日期滑动）
    /// → 数据源异常卡（如有）→ 页脚
    private var singleColumnStack: some View {
        VStack(spacing: HoloSpacing.md) {
            dateSwipeSection(anchor: healthDateTopAnchorID) {
                VStack(spacing: HoloSpacing.md) {
                    todayCard
                    bodyLoadSection
                    weeklyTrendCard
                }
            }

            periodSection

            if shouldShowDataSourceCard {
                dateSwipeSection {
                    dataSourceCard
                }
            }

            healthFootnote
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.vertical, HoloSpacing.md)
    }

    /// 宽屏双栏：左栏为日期段（今天 + 身体负荷 + 数据源，随切天滑动）；
    /// 右栏上部日期段（趋势）+ 下部周期段（AI 洞察 + 作息回顾 + 页脚，不随日期滑动）
    private var expandedColumns: some View {
        HStack(alignment: .top, spacing: HoloSpacing.md) {
            dateSwipeSection(anchor: healthDateTopAnchorID) {
                VStack(spacing: HoloSpacing.md) {
                    todayCard
                    bodyLoadSection
                    if shouldShowDataSourceCard {
                        dataSourceCard
                    }
                }
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: HoloSpacing.md) {
                dateSwipeSection {
                    weeklyTrendCard
                }
                periodSection
                healthFootnote
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.vertical, HoloSpacing.md)
    }

    /// 周期段：AI 洞察与近期作息回顾都是跨天的周期结论，与所选日期无关，
    /// 不挂 .id 不参与切天过渡（方案甲：切天时只有日期段滑动）。
    /// AI 洞察卡组紧跟趋势卡（11-10 健康页方案 A 拍板③「洞察卡挪到趋势之后」；
    /// 11-11 整改「周期洞察卡拆出日期流原地不动、带真实日期范围徽章」），作息回顾卡排在其后。
    private var periodSection: some View {
        VStack(spacing: HoloSpacing.md) {
            HealthInsightCards(viewModel: insightViewModel)
            routineReviewCard
        }
    }

    /// 日期段容器：段内容随切天换身份整段方向性滑入。
    /// 必须包 ZStack(alignment: .top)——.id 换身份过渡期间新旧两份视图同时存在，
    /// VStack 兄弟会把两份上下堆叠穿帮，ZStack 让它们重叠过渡，段高按 max(旧,新) 平滑变化。
    /// anchor 非 nil 时在段容器上暴露滚动复位锚点（日期段① 挂顶部锚点）。
    @ViewBuilder
    private func dateSwipeSection<Content: View>(
        anchor: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let section = ZStack(alignment: .top) {
            content()
                // 切天内容方向性滑入：id 随日期切换换身份触发过渡
                .id(selectedDate)
                .transition(.asymmetric(
                    insertion: .move(edge: dayContentEdge).combined(with: .opacity),
                    removal: .opacity
                ))
        }
        if let anchor {
            section.id(anchor)
        } else {
            section
        }
    }

    /// 切天滚动复位：三个切天入口（滑动/箭头/日历）都写 selectedDate，
    /// 统一在此一处复位到日期段① 顶部（与切天同一动画节奏）
    private func scrollToDateTop(_ proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo(healthDateTopAnchorID, anchor: .top)
        } else {
            withAnimation(HoloAnimation.standard) {
                proxy.scrollTo(healthDateTopAnchorID, anchor: .top)
            }
        }
    }

    /// 日期段① 的滚动复位锚点（scrollTo 目标）
    private let healthDateTopAnchorID = "healthDateTop"

    /// 数据源状态卡只在异常（部分连接）时常驻展示；
    /// 正常连接的同步状态已由头部副标题承载，不再打断内容动线。
    private var shouldShowDataSourceCard: Bool {
        repository.dataSourceState == .partiallyConnected
    }

    private var healthFootnote: some View {
        Text("数据来自 Apple Health · 睡眠项按当天总时长计算，包含小睡；目标达成度仅反映睡眠、步数和站立或活动的完成情况，不代表身体恢复状态；洞察仅供参考。")
            .holoText(.metadata)
            .foregroundColor(.holoToolTextSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 返回首页按钮（对齐全局 fullScreenCover 模块约定，复用于各分支）
    private var backButton: some View {
        HoloIconButton(systemName: "chevron.left", title: "返回", showsSurface: true) {
            close()
        }
    }

    /// 权限引导 / 不可用兜底分支的固定返回栏
    private var topBackBar: some View {
        HStack {
            backButton
            Spacer()
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.top, HoloSpacing.sm)
    }

    /// 顶栏一行（返回/标题/同步）+ 日期行；所有日期状态下高度一致，切天不跳动。
    /// 数据来源与免责说明由页脚承载，不再占副标题位（「刚刚」写死问题随副标题一并移除）。
    private var headerView: some View {
        VStack(spacing: HoloSpacing.xs) {
            HoloPageHeader(
                title: "健康",
                style: .large,
                kicker: HoloPageHeaderKicker.date(selectedDate),
                onBack: { close() },
                backReturnsToShellRoot: true
            ) {
                syncButton
            }

            HealthDateNavigator(selectedDate: $selectedDate)
                .padding(.horizontal, HoloSpacing.page)
        }
        .padding(.bottom, HoloSpacing.sm)
    }

    /// 同步按钮：中性色 44pt 圆钮（与返回钮同款底），刷新时图标旋转。
    /// 主色橙只留给「今天」芯片，不再同时承担同步/步数多个语义。
    private var syncButton: some View {
        Button {
            Task {
                await runRefresh()
            }
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isRefreshing ? Color.holoToolTextSecondary : Color.holoToolText)
                .rotationEffect(.degrees(animateSync ? 360 : 0))
                .animation(animateSync ? HoloAnimation.loadingRotation : nil, value: animateSync)
                .frame(width: 44, height: 44)
                .background(Color.holoToolSurface, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .disabled(isRefreshing)
        .accessibilityLabel(Text(isRefreshing ? "同步中" : "同步健康数据"))
        .accessibilityIdentifier("health.sync")
    }

    /// 今天卡（方案 A）：三环 + 判词 + 四项数值合一，一张卡回答「这一天怎么样、差在哪」。
    /// 取代原「三环卡 + 四宫格」：同一组进度不再画两遍，近 7 天趋势得以进首屏。
    private var todayCard: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: HoloSpacing.md) {
                TripleHealthRingView(snapshot: snapshot)

                VStack(alignment: .leading, spacing: 6) {
                    Text("目标达成度")
                        .font(.holoTinyLabel)
                        .foregroundColor(.holoToolTextSecondary)
                        .accessibilityHidden(true)

                    Text(snapshot.statusTitle)
                        .holoText(.body)
                        .fontWeight(.semibold)
                        .foregroundColor(.holoToolText)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)

                    // 判词按句分行（达标一句、差距一句）：整段自动换行会把「睡眠」拆到两行
                    if !snapshot.verdictClauses.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(snapshot.verdictClauses.enumerated()), id: \.offset) { _, clause in
                                Text(clause)
                                    .holoText(.supporting)
                                    .foregroundColor(.holoToolTextSecondary)
                                    .lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    if let badge = snapshot.scoringBadgeText {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))

                            Text(badge)
                        }
                        .font(.system(.caption2, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.holoToolInset)
                        .clipShape(Capsule())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(HoloSpacing.md)
            .accessibilityElement(children: .combine)

            if showsTodayReauthorizePrompt {
                Button {
                    Task {
                        let outcome = await repository.requestOrCheckAuthorization()
                        if outcome == .openSystemSettings {
                            showHealthSettingsGuide = true
                        } else {
                            await loadDateData(for: selectedDate)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("重新授权健康数据")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .holoText(.supporting)
                    .foregroundColor(.holoPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.bottom, HoloSpacing.sm)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("health.reauthorize")
            }

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 0),
                    GridItem(.flexible(), spacing: 0)
                ],
                spacing: 0
            ) {
                ForEach(Array(snapshot.metrics.enumerated()), id: \.element.id) { index, metric in
                    metricCell(metric, showsTrailingDivider: index % 2 == 0, showsBottomDivider: index < 2)
                }
            }
        }
        .holoSurface()
    }

    /// 今天卡四格：整格可点进对应指标详情，右上徽章说达标/差距/缺数据
    private func metricCell(
        _ metric: HealthMetricSnapshot,
        showsTrailingDivider: Bool,
        showsBottomDivider: Bool
    ) -> some View {
        Button {
            guard !daySwipeState.isSwiping else { return }
            selectedMetric = metric.type
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: metric.type.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(metric.type.color)

                    Text(metric.title)
                        .font(.holoTinyLabel)
                        .foregroundColor(.holoToolTextSecondary)
                        // 标题单行不拆字：大字号下徽标让位（徽标可缩），不再把「睡眠」竖着排成两行
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 4)

                    metricBadge(metric)
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(metric.valueText)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundColor(.holoToolText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    if metric.availability == .available {
                        Text(metric.type.unit)
                            .font(.holoTinyLabel)
                            .foregroundColor(.holoToolTextSecondary)
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.holoToolTextSecondary.opacity(0.5))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .overlay(alignment: .trailing) {
            if showsTrailingDivider {
                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(width: 0.5)
                    .padding(.vertical, 8)
            }
        }
        .overlay(alignment: .bottom) {
            if showsBottomDivider {
                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(height: 0.5)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(metric.title))
        .accessibilityValue(Text(metricCellAccessibilityValue(metric)))
    }

    /// 格内徽章：达标 / 差多少 / 缺数据原因（不再显示无解释的「--」）
    private func metricBadge(_ metric: HealthMetricSnapshot) -> some View {
        let (text, color): (String, Color) = {
            if metric.isGoalMet {
                return (String(localized: "达标"), Color.holoToolSuccess)
            }
            if let gap = metric.gapText {
                return (String(localized: "差 \(gap)"), Color.holoToolWarning)
            }
            return (metric.statusText, Color.holoToolTextSecondary)
        }()
        return Text(text)
            .font(.system(.caption2, weight: .medium))
            .foregroundColor(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.10))
            .clipShape(Capsule())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private func metricCellAccessibilityValue(_ metric: HealthMetricSnapshot) -> String {
        var parts = [metric.valueText]
        if metric.availability == .available {
            parts.append(metric.type.unit)
        }
        if metric.isGoalMet {
            parts.append(String(localized: "达标"))
        } else if let gap = metric.gapText {
            parts.append(String(localized: "差 \(gap)"))
        } else {
            parts.append(metric.statusText)
        }
        return parts.joined(separator: " ")
    }

    /// 身体负荷平行主卡片（方向 A · 刻度留痕），替代原底部「身体状态」窄条。
    @ViewBuilder
    private var bodyLoadSection: some View {
        if let snapshot = bodyLoadSnapshot {
            HealthBodyLoadCard(
                snapshot: snapshot,
                calibration: bodyLoadCalibration,
                onOpenDetail: {
                    guard !daySwipeState.isSwiping else { return }
                    showBodyLoad = true
                },
                onSelectCalibration: { tag in
                    guard !daySwipeState.isSwiping else { return }
                    bodyLoadCalibration = BodyLoadContextService.saveCalibration(tag: tag, for: selectedDate)
                    if tag.suggestsThoughtCapture {
                        bodyLoadThoughtDraft = BodyLoadContextService.defaultThoughtDraft(for: snapshot, tag: tag)
                        bodyLoadThoughtTag = tag
                    }
                }
            )
        }
    }

    private var dataSourceCard: some View {
        HStack(spacing: HoloSpacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: HoloRadius.md)
                    .fill(Color.holoToolText)
                    .frame(width: 42, height: 42)

                Image(systemName: "apple.logo")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.holoToolSurface)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(repository.dataSourceState.title)
                    .holoText(.body)
                    .foregroundColor(.holoToolText)

                Text(repository.dataSourceState.subtitle)
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary)
            }

            Spacer()

            Text(repository.dataSourceState.badgeText)
                .holoText(.metadata)
                .foregroundColor(repository.dataSourceState.badgeColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(repository.dataSourceState.badgeColor.opacity(0.12))
                .clipShape(Capsule())

            // 部分连接时提示可点击进入系统设置补权限
            if repository.dataSourceState == .partiallyConnected {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.holoToolTextSecondary)
            }
        }
        .padding(HoloSpacing.md)
        .holoSurface()
        .contentShape(Rectangle())
        .onTapGesture {
            // 存在未请求过的新增指标时，优先尝试拉起系统健康授权弹窗；已请求过则弹出「健康」App 路径指引
            guard !daySwipeState.isSwiping, repository.dataSourceState == .partiallyConnected else { return }
            Task {
                let outcome = await repository.requestOrCheckAuthorization()
                if outcome == .openSystemSettings {
                    showHealthSettingsGuide = true
                } else {
                    await loadDateData(for: selectedDate)
                }
            }
        }
    }

    // MARK: - 近期作息回顾（周期区，方案第三步）

    /// 近 14 天作息回顾卡：首屏只突出一条最重要的变化；无明显变化时给近期事实。
    /// 点击查看依据（两段窗口、参与晚数、中位数与对应日期）。
    private var routineReviewCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("近 14 天作息回顾")
                    .holoText(.body)
                    .fontWeight(.semibold)
                    .foregroundColor(.holoToolText)
                    .layoutPriority(1)
                Spacer()
                Text(routineRangeText)
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Text(routineHeadlineText)
                .holoText(.supporting)
                .foregroundColor(.holoToolText)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            if routineReview != nil {
                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(height: 0.5)

                HStack(spacing: 4) {
                    Text("查看依据")
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.holoToolTextSecondary.opacity(0.5))
                }
            }
        }
        .padding(HoloSpacing.md)
        .holoSurface()
        .contentShape(Rectangle())
        .onTapGesture {
            guard !daySwipeState.isSwiping, routineReview != nil else { return }
            showRoutineDetail = true
        }
    }

    /// 窗口徽标：明确「截至昨天」的日期范围
    private var routineRangeText: String {
        guard let review = routineReview else { return "" }
        let formatter = Self.routineDayFormatter
        return "\(formatter.string(from: review.recentRange.start))–\(formatter.string(from: review.recentRange.end))"
    }

    /// 一句话结论：有达标变化突出变化（时长 > 入睡 > 记录结束），否则给近期事实
    private var routineHeadlineText: String {
        guard let review = routineReview else {
            return String(localized: "正在读取近 14 天的睡眠记录。")
        }
        if let headline = review.headline {
            var sentence = routineChangeSentence(headline)
            if let companion = review.headlineCompanion {
                sentence += String(localized: "；") + routineChangeSentence(companion)
            }
            return sentence
        }
        // 事实结尾：有什么展示什么，不把缺数据说成变化
        var facts: [String] = []
        facts.append(String(localized: "近 14 天有 \(review.recentNightsTotal) 晚记录"))
        if let onset = review.onsetSummary.typical {
            facts.append(String(localized: "典型入睡 \(Self.clockText(onset))"))
        } else if review.onsetSummary.nights > 0 {
            facts.append(String(localized: "入睡时间分散，暂无典型值"))
        }
        if review.recentNightsTotal < 4 {
            facts.append(String(localized: "更多可比较的记录将用于判断作息变化"))
        }
        return facts.joined(separator: " · ")
    }

    /// 钟点文本（HealthClockMinute → HH:mm）
    static func clockText(_ clock: HealthClockMinute) -> String {
        String(format: "%02d:%02d", clock.minutes / 60, clock.minutes % 60)
    }

    /// 单条变化的展示句（方向 + 幅度 + 是否持续）：
    /// 时长用「多/少」、钟点用「晚/早」，避免把时长说成「晚」
    private func routineChangeSentence(_ change: HealthRoutineReview.MetricChange) -> String {
        let name: String
        switch change.metric {
        case .duration: name = String(localized: "主睡眠时长")
        case .onset: name = String(localized: "入睡时间")
        case .recordEnd: name = String(localized: "记录结束时间")
        }
        let direction: String
        if change.metric == .duration {
            direction = change.deltaMinutes >= 0 ? String(localized: "多") : String(localized: "少")
        } else {
            direction = change.deltaMinutes >= 0 ? String(localized: "晚") : String(localized: "早")
        }
        let magnitude = Self.routineMinutesFormatter.string(from: abs(change.deltaMinutes) as NSNumber) ?? "0"
        let sustained = change.sustained ? String(localized: "（近两周持续）") : ""
        return String(localized: "\(name)比此前\(direction)约 \(magnitude) 分钟\(sustained)")
    }

    /// 「MMMd」按 App 语言取模板（沿用既有种子语言做法）
    private static let routineDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = SeedLanguage.current.displayLocale
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    private static let routineMinutesFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    /// 近 7 天趋势卡：指标切换用系统分段控件（§8.8 口径），卡头带「详情」入口
    private var weeklyTrendCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(alignment: .center) {
                Text("近 7 天 · \(trendMetric.displayName)")
                    .holoText(.body)
                    .fontWeight(.semibold)
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)

                Spacer()

                Button {
                    guard !daySwipeState.isSwiping else { return }
                    selectedMetric = trendMetric
                } label: {
                    HStack(spacing: 2) {
                        Text("详情")
                            .holoText(.metadata)
                            .foregroundColor(.holoToolTextSecondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.holoToolTextSecondary.opacity(0.5))
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Picker("指标", selection: $trendMetric) {
                ForEach([HealthMetricType.sleep, .steps, .workout], id: \.self) { metric in
                    Text(metric.displayName).tag(metric)
                }
            }
            .pickerStyle(.segmented)

            HealthTrendChart(data: trendData, type: trendMetric, endingOn: selectedDate, showsTitle: false)
        }
        .padding(.top, 6)
        .padding(.horizontal, HoloSpacing.md)
        .padding(.bottom, HoloSpacing.md)
        .holoSurface()
        .daySwipeExcluded()
    }

    private var trendData: [DailyHealthData] {
        switch trendMetric {
        case .sleep: return weeklySleepData
        case .steps: return weeklyStepsData
        case .workout: return weeklyWorkoutData
        default: return weeklySleepData
        }
    }

    private var unavailableView: some View {
        VStack(spacing: HoloSpacing.lg) {
            Image(systemName: repository.dataSourceState == .denied ? "heart.slash.fill" : "iphone.slash")
                .font(.system(size: 48, weight: .light))
                .foregroundColor(.holoToolTextSecondary.opacity(0.55))

            VStack(spacing: HoloSpacing.sm) {
                Text(repository.dataSourceState.title)
                    .holoText(.sectionTitle)
                    .foregroundColor(.holoToolText)

                Text(repository.dataSourceState.subtitle)
                    .holoText(.supporting)
                    .foregroundColor(.holoToolTextSecondary)
                    .multilineTextAlignment(.center)
            }

            if repository.dataSourceState == .denied {
                VStack(spacing: HoloSpacing.sm) {
                    if !repository.hasRequestedPermission {
                        Button("重新授权 Apple Health") {
                            requestPermission()
                        }
                        .holoText(.body)
                        .foregroundColor(.holoPrimary)
                    }

                    Button("打开「健康」App") {
                        openAppleHealthApp()
                    }
                    .holoText(.body)
                    .foregroundColor(.holoPrimary)

                    Button("我已开启，重新检查") {
                        HapticManager.light()
                        Task { await refreshAll() }
                    }
                    .holoText(.supporting)
                    .foregroundColor(.holoToolTextSecondary)
                }
            }
        }
        .padding(HoloSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.holoToolBackground)
    }

    private func requestPermission() {
        repository.requestAuthorization()
    }

    private func refreshAll() async {
        vitalsCacheWindow = nil
        await repository.refresh()
        await loadDateData(for: selectedDate)
        await loadRoutineReview()
    }

    /// 周期区作息回顾：一次取齐 42 天窗口的按晚结果，端上计算，锚定今天
    private func loadRoutineReview() async {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let windowStart = calendar.date(byAdding: .day, value: -(HealthRoutineReviewAnalyzer.referenceDays + HealthRoutineReviewAnalyzer.recentDays - 1), to: today) ?? today
        switch await repository.fetchNightSleepRangeStrict(from: windowStart, to: today) {
        case .value(let records):
            let nights = records.compactMap { record -> (Date, HealthNightSession)? in
                guard let main = record.mainSession else { return nil }
                return (record.endDate, main)
            }
            routineReview = HealthRoutineReviewAnalyzer.analyze(nights: nights, today: today)
        case .noData, .waitingForUnlock, .unavailable:
            routineReview = nil
        }
    }

    private var vitals30DaysForSelectedDate: [DailyVitals] {
        let calendar = Calendar.current
        let end = calendar.startOfDay(for: selectedDate)
        let start = calendar.date(byAdding: .day, value: -(HealthThresholds.vitalsWindowDays - 1), to: end) ?? end
        return vitals30Days.filter {
            let d = calendar.startOfDay(for: $0.date)
            return d >= start && d <= end
        }
    }

    private func loadDateData(for date: Date) async {
        // R10（2026-10-04 体检）：日期作为请求身份——四路查询一律用捕获的日期，
        // 不在 await 后读变化中的 selectedDate；发布前核对代数，过期请求整体丢弃，
        // 不再出现「标题是新日期、数值来自旧日期」或「日数据与周数据来自不同日期」
        dateLoadGeneration += 1
        let generation = dateLoadGeneration
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let neededStart = calendar.date(byAdding: .day, value: -HealthThresholds.vitalsWindowDays, to: dayStart) ?? dayStart

        let cachedVitals: [DailyVitals]
        if let window = vitalsCacheWindow, neededStart >= window.start, dayStart <= window.end, !vitals30Days.isEmpty {
            cachedVitals = vitals30Days
        } else {
            let fetchEnd = max(dayStart, calendar.startOfDay(for: Date()))
            let fetchStart = calendar.date(byAdding: .day, value: -(HealthThresholds.vitalsWindowDays + 14), to: min(neededStart, fetchEnd)) ?? neededStart
            let fetched = await repository.fetchVitalsRange(from: fetchStart, to: fetchEnd)
            guard generation == dateLoadGeneration else { return }
            vitals30Days = fetched
            vitalsCacheWindow = (start: fetchStart, end: fetchEnd)
            cachedVitals = fetched
        }

        let day = await repository.fetchDayData(for: date)
        let sleep = await repository.fetchChartWeeklyData(for: .sleep, endingOn: date)
        let steps = await repository.fetchChartWeeklyData(for: .steps, endingOn: date)
        let workout = await repository.fetchChartWeeklyData(for: .workout, endingOn: date)
        let night = await repository.fetchNightSleepStrict(forEndDay: date)
        guard generation == dateLoadGeneration else { return }

        let resolvedNight: HealthNightSleepRecord? = {
            switch night {
            case .value(let record): return record
            case .noData, .waitingForUnlock, .unavailable: return nil
            }
        }()

        let loadSnapshot = await repository.fetchBodyLoadSnapshot(
            for: date,
            nightRecord: resolvedNight,
            workouts: day.workoutSessions,
            vitals30Days: cachedVitals
        )
        guard generation == dateLoadGeneration else { return }

        dayData = day
        weeklySleepData = sleep
        weeklyStepsData = steps
        weeklyWorkoutData = workout
        nightRecord = resolvedNight
        bodyLoadSnapshot = loadSnapshot
        bodyLoadCalibration = BodyLoadContextService.loadCalibration(for: date)
    }

    /// 左右滑动切天：与日期胶囊共用同一条边界规则（不越过今天）
    private func switchDay(forward: Bool) {
        guard let newDate = HealthDateNavigator.steppedDate(from: selectedDate, forward: forward) else { return }
        // 内容方向性过渡：切到明天新内容从右缘进，切到昨天从左缘进（与滑动方向一致）
        dayContentEdge = forward ? .trailing : .leading
        withAnimation(HoloAnimation.standard) {
            selectedDate = newDate
        }
    }

    @MainActor
    private func runRefresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        await refreshAll()
        isRefreshing = false
    }

}

#Preview {
    HealthView()
}
