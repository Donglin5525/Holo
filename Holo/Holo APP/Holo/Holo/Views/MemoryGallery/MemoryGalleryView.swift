//
//  MemoryGalleryView.swift
//  Holo
//
//  记忆长廊主视图 — 日历 / 洞察 两 tab（L1 轻头部：tab 并入标题栏右侧 + 两 tab 常驻不销毁）
//  日历（日/周/月三档时间刻度，逐条事实）/ 洞察（理解档案 + 热力图 + 回放叙事）
//

import SwiftUI

/// 记忆长廊主视图
struct MemoryGalleryView: View {

    // MARK: - Environment

    @Environment(\.dismiss) private var dismiss
    /// ZStack 平级常驻模式下的关闭动作（由 HomeView 注入）。
    /// 未注入时（旧 sheet/cover 场景）fallback 到 @Environment(\.dismiss)。
    @Environment(\.holoDismiss) private var holoDismiss
    /// 统一关闭入口：优先 holoDismiss，否则 dismiss。
    /// 关闭=离开长廊会话：清随机漫步本轮已看集合（§5.2）。
    /// 注意不走 onDisappear——想法深链等临时离开不应清轮次（交互审查 P0）。
    private var close: () -> Void {
        let leave = holoDismiss ?? { dismiss() }
        return {
            findDateModel.endGallerySession()
            leave()
        }
    }

    // MARK: - State

    @StateObject private var viewModel = MemoryGalleryViewModel()
    /// 「找日期」面板（含随机漫步会话）：顶栏按钮与日历页共用同一展示宿主。
    @StateObject private var findDateModel = MemoryGalleryFindDateModel()
    /// 「我的积累 · 人生年鉴」发起的「在长廊里看这一天」
    @ObservedObject private var dayRequest = MemoryGalleryDayRequest.shared
    @State private var selectedTab: MemoryGalleryTab = .calendar
    @State private var hasMountedInsight = false
    @State private var showGrowth = false
    @Environment(\.holoMotionSurfaceIsActive) private var presentationIsVisible
    private var insightIsVisible: Bool { presentationIsVisible && selectedTab == .insight }
    @ObservedObject private var deepLinkState = DeepLinkState.shared
    /// expanded 档放宽内容列（720→920），减少两侧留白；其余档维持全局列宽
    @Environment(\.holoContentWidth) private var galleryWindowWidth
    private var contentColumnWidth: CGFloat {
        HoloAdaptiveLayout.isExpandedWidth(galleryWindowWidth)
            ? HoloAdaptiveLayout.galleryColumnMaxWidth
            : HoloAdaptiveLayout.contentColumnMaxWidth
    }

    #if DEBUG
    /// 是否显示 AI 设置页
    @State private var showAISettings = false
    #endif

    // MARK: - Body

    var body: some View {
        ZStack {
            // 背景独立铺层（与任务/财务等模块同一模式）。
            // 不能写成 .background(Color.ignoresSafeArea())：该写法会把「忽略安全区」
            // 包装住整个内容 VStack，突破骨架层 720 列的布局上限，导致长廊通铺全宽。
            Color.galleryPaper.ignoresSafeArea()

            VStack(spacing: 0) {
                // 顶部导航（原型 appnav 1:1：返回｜记忆长廊｜找日期；2026-11-14 东林拍板
                // 洞察拨动开关撤出长廊、欢迎条与「我的积累」卡按减法设计撤出，归个人页/记忆中心）
                navigationBar

                // 主内容区：两 tab 常驻不销毁（切走仅隐藏），
                // 日历侧的取数与网格状态跨切换存活，消除切回卡顿
                tabContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .holoContentColumn(maxWidth: contentColumnWidth, paintsBackground: false)
            }
            // iPad 限宽必须挂在内容层自身：外层包裹（HomeView 常驻出口）会被上面
            // ignoresSafeArea 的背景层撑回全屏宽（背景理想宽度=安全区，不吃 720 提议），
            // 内容跟着通铺。背景通铺 + 内容限宽分离后， iPad 列宽恢复正常。
            .holoContentColumn(maxWidth: contentColumnWidth, paintsBackground: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .swipeBackToDismiss(isResidentScreenRoot: true) { close() }
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding, onDismiss: {
            viewModel.abandonPendingCloudGeneration()
        }) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        #else
        .sheet(isPresented: $showGrowth) {
            NavigationStack {
                HoloGrowthView(onOpenModule: { target in
                    showGrowth = false
                    close()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { DeepLinkState.shared.navigate(to: target) }
                })
                .toolbar {
                    ToolbarItem(placement: HoloToolbarPlacement.topBarLeading) {
                        Button("关闭") { showGrowth = false }
                    }
                }
            }
        }
        // 云端洞察首次启用前的隐私说明（与聊天里深度分析/周期回放同一份）
        .sheet(isPresented: $viewModel.showCloudPrivacySheet, onDismiss: {
            viewModel.abandonPendingCloudGeneration()
        }) {
            CloudAnalysisPrivacySheet {
                viewModel.confirmCloudPrivacyAndGenerate()
            }
            // 说明条目多且内部为撑满型布局，补全屏档避免半屏读不全
            .presentationDetents([.medium, .large])
        }
        #if DEBUG
        .sheet(isPresented: $showAISettings) {
            NavigationStack {
                AISettingsView()
            }
        }
        #endif
        #endif
        .task {
            #if DEBUG
            if HoloAppStoreScreenshotSeeder.requestedRoute == .memoryInsight ||
               HoloAppStoreScreenshotSeeder.requestedRoute == .memoryExtraction {
                selectedTab = .insight
            }
            #endif
            consumeMemoryFocus()
        }
        .task(id: insightIsVisible) {
            await viewModel.setPresentationVisible(insightIsVisible)
        }
        .onChange(of: deepLinkState.pendingTarget) { _, _ in
            consumeMemoryFocus()
        }
        .onAppear { consumeDayRequest() }
        .onChange(of: dayRequest.pendingDay) { _, _ in consumeDayRequest() }
    }

    #if os(macOS)
    private enum MacMemoryGallerySheet: String, Identifiable {
        case growth
        case cloudPrivacy
        #if DEBUG
        case aiSettings
        #endif
        var id: String { rawValue }
    }

    private var macUnifiedSheetBinding: Binding<MacMemoryGallerySheet?> {
        Binding(
            get: {
                if showGrowth { return .growth }
                if viewModel.showCloudPrivacySheet { return .cloudPrivacy }
                #if DEBUG
                if showAISettings { return .aiSettings }
                #endif
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showGrowth { showGrowth = false; return }
                if viewModel.showCloudPrivacySheet { viewModel.showCloudPrivacySheet = false; return }
                #if DEBUG
                if showAISettings { showAISettings = false; return }
                #endif
            }
        )
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacMemoryGallerySheet) -> some View {
        switch sheet {
        case .growth:
            NavigationStack {
                HoloGrowthView(onOpenModule: { target in
                    showGrowth = false
                    close()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { DeepLinkState.shared.navigate(to: target) }
                })
                .toolbar {
                    ToolbarItem(placement: HoloToolbarPlacement.topBarLeading) {
                        Button("关闭") { showGrowth = false }
                    }
                }
            }
            .holoMacSheetContainer(minWidth: 540, idealWidth: 620, minHeight: 520, idealHeight: 620)
        case .cloudPrivacy:
            CloudAnalysisPrivacySheet {
                viewModel.confirmCloudPrivacyAndGenerate()
            }
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        #if DEBUG
        case .aiSettings:
            NavigationStack { AISettingsView() }
                .holoMacSheetContainer(minWidth: 520, idealWidth: 600, minHeight: 520, idealHeight: 620)
        #endif
        }
    }
    #endif

    /// 消费「在长廊里看这一天」：切回时间线（日历 Tab），交给找日期同一条定位路径
    private func consumeDayRequest() {
        guard let day = dayRequest.consume() else { return }
        selectedTab = .calendar
        findDateModel.requestJump(to: day)
    }

    /// 消费「聚焦新记忆」跳转：切到洞察 Tab，新记忆由列表既有的「新」徽章高亮。
    private func consumeMemoryFocus() {
        guard case .memoryGallery(let focusNewMemories) = deepLinkState.pendingTarget,
              focusNewMemories else { return }
        selectedTab = .insight
        deepLinkState.pendingTarget = nil
    }

    // MARK: - Navigation Bar

    private var navigationBar: some View {
        #if os(macOS)
        // macOS：「记忆长廊」是侧边栏一级页面，没有「返回」；标题在窗口标题栏，
        // 随机漫步与找日期进窗口工具栏，页内不占一行
        Color.clear
            .frame(width: 0, height: 0)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if selectedTab == .insight {
                        MemoryViewToggleSwitch(selectedTab: $selectedTab)
                    } else {
                        Button {
                            findDateModel.openWalkDirectly()
                        } label: {
                            Label(String(localized: "随机漫步"), systemImage: "smallcircle.filled.circle")
                                .labelStyle(.titleAndIcon)
                        }
                        .help(String(localized: "随机漫步"))
                        .accessibilityLabel(String(localized: "随机漫步"))
                        .accessibilityIdentifier("memoryGallery.randomWalkEntry")
                        .padding(.trailing, 12)

                        Button {
                            findDateModel.open()
                        } label: {
                            Label(String(localized: "找日期"), systemImage: "calendar")
                                .labelStyle(.titleAndIcon)
                        }
                        .help(String(localized: "找日期"))
                        .accessibilityIdentifier("memoryGallery.findDate")
                    }
                }
            }
        #else
        // 统一页面头（compact）：返回｜居中「记忆长廊」｜随机漫步 + 找日期；
        // 洞察 Tab 只经旧深链可达：落进来后给拨动开关作出口，此态下「找日期」对洞察无意义故不显示。
        HoloPageHeader(
            title: String(localized: "记忆长廊"),
            style: .compact,
            onBack: { close() }
        ) {
            if selectedTab == .insight {
                MemoryViewToggleSwitch(selectedTab: $selectedTab)
            } else {
                HStack(spacing: 2) {
                    // 随机漫步直达（11-15 东林实报「藏太深」）：顶栏常驻，面板内入口保留
                    HoloIconButton(systemName: "smallcircle.filled.circle", title: "随机漫步", showsSurface: true) {
                        findDateModel.openWalkDirectly()
                    }
                    .accessibilityIdentifier("memoryGallery.randomWalkEntry")
                    Button {
                        findDateModel.open()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "calendar")
                                .font(.system(size: 16, weight: .medium))
                            Text("找日期")
                                .font(.system(size: 13))
                        }
                        .foregroundStyle(Color.galleryAccent)
                        .padding(.horizontal, 5)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("memoryGallery.findDate")
                }
            }
        }
        #endif
    }

    // MARK: - Tab Content

    /// 两 tab 常驻：隐藏而非销毁。若用 switch 切换，CalendarRootView 的
    /// @StateObject 会随切走释放、切回重建，触发 ±60 天全量重载 —— 切换动画同帧
    /// 跑四模块取数 + 泳道重建，即此前「洞察切回日历肉眼可见卡顿」的根因。
    /// 两 tab 必须用 GeometryReader 锁定到实际列宽：ZStack 取子项理想宽度的最大值，
    /// 隐藏 tab 的单行不换行文案（章节头/统计行）会以完整理想宽参与取最大，
    /// 把整个容器撑到比屏幕宽（2026-09-08 实测 426pt，右缘的「今天」「全部」全被挤出屏）。
    private var tabContent: some View {
        GeometryReader { geo in
            ZStack {
                calendarTab
                    .environment(\.holoMotionSurfaceIsActive, presentationIsVisible && selectedTab == .calendar)
                    .frame(width: geo.size.width)
                    .opacity(selectedTab == .calendar ? 1 : 0)
                    .allowsHitTesting(selectedTab == .calendar)
                    .accessibilityHidden(selectedTab != .calendar)

                if selectedTab == .insight || hasMountedInsight {
                    insightTab
                        .frame(width: geo.size.width)
                        .opacity(selectedTab == .insight ? 1 : 0)
                        .allowsHitTesting(selectedTab == .insight)
                        .accessibilityHidden(selectedTab != .insight)
                        .environment(\.holoMotionSurfaceIsActive, insightIsVisible)
                        .onAppear { hasMountedInsight = true }
                }
            }
        }
    }

    // MARK: - 日历 Tab（日回放 / 周网格 / 月月历）

    private var calendarTab: some View {
        CalendarRootView(findDate: findDateModel)
    }

    // MARK: - 洞察 Tab

    @ViewBuilder
    private var insightTab: some View {
        if viewModel.isLoading && viewModel.timelineSections.isEmpty {
            skeletonView
        } else if let errorMessage = viewModel.errorMessage {
            errorView(message: errorMessage)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    insightChapterHeader

                    if HoloAdaptiveLayout.isExpandedWidth(galleryWindowWidth) {
                        // 通宵冲刺 D4（v2 三批欠账）：expanded 档洞察分双栏——
                        // 左「理解档案」（报告门/域记忆/DailySense）、右「行为层」（热力图/计划/精选故事）
                        HStack(alignment: .top, spacing: HoloSpacing.lg) {
                            insightUnderstandingColumn
                                .frame(maxWidth: .infinity)
                            insightActivityColumn
                                .frame(maxWidth: .infinity)
                        }
                        .padding(.horizontal, HoloSpacing.md)
                        .padding(.bottom, HoloSpacing.lg)
                    } else {
                        // 窄屏：区块拍平为 LazyVStack 直接行。此前「理解/行为」两列各是
                        // 一个 VStack，整列成为单个懒加载单元，域记忆全部卡片（真机
                        // 2500+ 条记忆、约 1900 张卡）同帧构建——洞察页滚动卡顿的根因。
                        // 拍平后每张卡独立懒加载，视口外不构建、滚出即回收。
                        flatInsightContent
                    }
                }
                // 不加 containerRelativeFrame(.horizontal)：它按容器全宽定宽，
                // 在 iPad 上无视 720 列提议并沿安全区链把整个 tab 层撑回全屏（通铺根因）
            }
        }
    }

    /// 窄屏洞察页拍平内容：区块间距规则——首区块与章节头之间由章节头自带
    /// bottom padding 承担；区块之间由下一区块的 top(lg) 承担；尾部兜底 lg。
    @ViewBuilder
    private var flatInsightContent: some View {
        // 报告门卡（一个家两个门）：最新一份报告的轻入口，直达 Holo AI 报告 Tab。
        // 无报告时不展示，长廊对无报告用户保持零噪音。
        if let reportEntry = viewModel.latestReportEntry {
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                sectionHeading(title: String(localized: "它看懂了你"), icon: "smallcircle.filled.circle")
                ReportDoorCard(entry: reportEntry) {
                    DeepLinkState.shared.navigate(to: .ai(voiceInput: false))
                    ChatReportTabRouter.shared.openReportTab()
                }
            }
            .padding(.horizontal, HoloSpacing.md)
        }

        // 域记忆（用户可理解的记忆中心）：flat 形态下组头与每张卡均为懒加载行。
        // 上方有报告门卡时间距 lg，直接顶在章节头下时间距 md，与原列布局等价。
        // （2026-11-22：原活跃热力图 / 人生年鉴按《记忆长廊减法设计》退役出长廊，年鉴移至个人页「我的积累」）
        DomainMemorySection(
            flat: true,
            headerTopSpacing: viewModel.latestReportEntry == nil ? HoloSpacing.md : HoloSpacing.lg
        )

        // Daily Sense 状态卡片
        if InsightFeatureFlags.dailySenseEnabled,
           let snapshot = viewModel.dailySenseSnapshot,
           !snapshot.signals.isEmpty {
            DailySenseStatusCard(snapshot: snapshot)
                .padding(.horizontal, HoloSpacing.md)
                .padding(.top, HoloSpacing.lg)
        }

        // 一起做的计划（LifePlan 台账）：理解档案第三块
        LifePlanGallerySection()
            .padding(.horizontal, HoloSpacing.md)
            .padding(.top, HoloSpacing.lg)
            .padding(.bottom, viewModel.featuredNarrativeNodes().isEmpty ? HoloSpacing.lg : 0)

        featuredStoriesSection
            .padding(.horizontal, HoloSpacing.md)
            .padding(.top, HoloSpacing.lg)
            .padding(.bottom, HoloSpacing.lg)
    }

    /// 洞察与日/周/月共用「章节开场」语法：一个大主题、一句解释、一行事实证据。
    private var insightChapterHeader: some View {
        let typeScale = HoloAdaptiveLayout.galleryTypeScale(forWindowWidth: galleryWindowWidth)
        return HStack(spacing: 12) {
            Text("理解")
                .font(.system(size: 42 * typeScale, weight: .medium, design: .serif))
                .foregroundColor(.holoToolText)
                .tracking(-2)
                .frame(minWidth: 78 * typeScale, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                Text("Holo 看见的你")
                    .font(.system(size: 15 * typeScale, weight: .semibold, design: .serif))
                    .foregroundColor(.holoToolText)
                Text("从生活记录里，慢慢认识自己")
                    .font(.system(size: 10 * typeScale, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Image(systemName: "smallcircle.filled.circle")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.holoPrimary)
                .frame(width: 34, height: 34)
                .background(Color.holoPrimary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
        }
        .padding(.horizontal, HoloSpacing.md)
        .frame(minHeight: 92)
        .background(
            LinearGradient(
                colors: [Color.holoToolBackground.opacity(0.99), Color.holoToolBackground.opacity(0.94)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .overlay(alignment: .bottomLeading) {
            LinearGradient(
                colors: [Color.holoPrimary.opacity(0.68), Color.holoPrimary.opacity(0)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 104, height: 1)
            .padding(.leading, HoloSpacing.md)
        }
        .padding(.bottom, HoloSpacing.md)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var featuredStoriesSection: some View {
        let stories = viewModel.featuredNarrativeNodes()

        if !stories.isEmpty {
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                sectionHeading(title: String(localized: "可回看的片段"), icon: "bookmark.fill")

                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    ForEach(stories) { item in
                        featuredStoryRow(item)
                    }
                }
            }
        }
    }

    private func sectionHeading(title: String, icon: String) -> some View {
        HStack(spacing: HoloSpacing.xs) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.holoPrimary)

            Text(title)
                .holoText(.body)
                .foregroundColor(.holoToolText)

            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func featuredStoryRow(_ item: FeaturedMemoryNode) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            HStack(spacing: HoloSpacing.xs) {
                Text(item.section.formattedDate)
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary)

                Text(item.section.displayLabel)
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoToolWarning)
                    .padding(.horizontal, HoloSpacing.xs)
                    .padding(.vertical, 2)
                    .background(Color.holoPrimary.opacity(0.1))
                    .clipShape(Capsule())
            }

            switch item.node.data {
            case .milestone(let milestoneData):
                MilestoneNode(data: milestoneData)
            case .highlight(let highlightData):
                GentleHighlightNode(data: highlightData)
            case .summary:
                EmptyView()
            }
        }
    }

    // MARK: - 洞察双栏内容（通宵冲刺 D4）

    /// 左栏「理解档案」：报告门 + 域记忆 + Daily Sense
    private var insightUnderstandingColumn: some View {
        VStack(spacing: HoloSpacing.lg) {
            // 报告门卡（一个家两个门）：最新一份报告的轻入口，直达 Holo AI 报告 Tab。
            // 无报告时不展示，长廊对无报告用户保持零噪音。
            if let reportEntry = viewModel.latestReportEntry {
                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    sectionHeading(title: String(localized: "它看懂了你"), icon: "smallcircle.filled.circle")
                    ReportDoorCard(entry: reportEntry) {
                        DeepLinkState.shared.navigate(to: .ai(voiceInput: false))
                        ChatReportTabRouter.shared.openReportTab()
                    }
                }
            }

            // 用户只看到可理解的记忆结论与控制，不暴露内部评分参数。
            DomainMemorySection()

            // Daily Sense 状态卡片
            if InsightFeatureFlags.dailySenseEnabled,
               let snapshot = viewModel.dailySenseSnapshot,
               !snapshot.signals.isEmpty {
                DailySenseStatusCard(snapshot: snapshot)
            }
        }
    }

    /// 右栏「行为层」：计划台账 + 精选故事
    private var insightActivityColumn: some View {
        VStack(spacing: HoloSpacing.lg) {
            // 一起做的计划（LifePlan 台账）：理解档案第三块
            LifePlanGallerySection()

            featuredStoriesSection
        }
    }

    // MARK: - Error View

    private func errorView(message: String) -> some View {
        VStack(spacing: HoloSpacing.lg) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 36))
                .foregroundColor(.holoTextPlaceholder)

            Text(message)
                .holoText(.body)
                .foregroundColor(.holoToolTextSecondary)
                .multilineTextAlignment(.center)

            Button {
                Task { await viewModel.refresh() }
            } label: {
                Text("重试")
                    .holoText(.body)
                    .foregroundColor(.holoPrimary)
                    .padding(.horizontal, HoloSpacing.xl)
                    .padding(.vertical, HoloSpacing.sm)
                    .overlay(
                        Capsule().stroke(Color.holoPrimary, lineWidth: 1)
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Skeleton View

    private var skeletonView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: HoloSpacing.lg) {
                ForEach(0..<4, id: \.self) { _ in
                    skeletonCard
                        .shimmer()
                }
            }
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, HoloSpacing.lg)
        }
    }

    private var skeletonCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.holoToolBorder)
                    .frame(width: 12, height: 12)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.holoToolBorder)
                    .frame(width: 100, height: 14)
            }

            HStack(spacing: 18) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.holoToolBorder)
                    .frame(width: 80, height: 20)
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.holoToolBorder)
                    .frame(width: 60, height: 20)
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.holoToolBorder)
                    .frame(width: 40, height: 20)
            }
        }
        .padding(16)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    // MARK: - Formatter

    private func formatExpense(_ value: Decimal) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.maximumFractionDigits = 0
        return formatter.string(from: value as NSDecimalNumber) ?? "¥0"
    }
}

// MARK: - Preview

#Preview {
    MemoryGalleryView()
}
