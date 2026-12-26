//
//  FinanceAnalysisView.swift
//  Holo
//
//  财务分析视图
//

import Combine
import SwiftUI

struct FinanceAnalysisView: View {
    let onBack: () -> Void
    @Binding var externalDeepLink: FinanceAnalysisDeepLink?

    @ObservedObject var state: FinanceAnalysisState
    @Binding var selectedTab: AnalysisTab
    @State private var showCustomDateSheet: Bool = false
    @State private var showGlobalFilterSheet: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// iPad 侧边栏形态：常驻全宽时页头「返回」与侧栏「今天」重复
    @Environment(\.holoSidebarVisibility) private var sidebarVisibility

    /// 同层 push 页进出：右侧滑入滑出；减少动态效果时只淡入淡出
    private var pushTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity)
    }

    /// 顶部内联时间筛选条展开态（点胶囊切换，不弹抽屉）
    @State private var showTimeFilterBlock: Bool = false
    /// 分类明细 push 覆盖层：总览点分类不再切页签，而是推入明细页。
    /// 底层各页签子树全程在场不被销毁，返回时列表位置原样保留（2026-10-16 东林需求）。
    @State private var pushedCategory: Category?
    /// 账户 / 项目页签子视图的分类下钻 push（子视图上报请求，本层统一渲染，
    /// 与分类明细同层保证盖住整个分析页头部）
    @State private var pushedScopeDrillDown: ScopeDrillDownRequest?
    /// 左右滑动切换时段的实时手势状态（与账本共用同一个滑动容器）
    @State private var periodSwipeState = DaySwipeGestureState()

    /// 分类明细 / 分类下钻是否在场。这两个状态类型属于界面层，留在视图里；
    /// 是否要让模块级右滑手势让位，经 state.hasCategoryPushedPage 告诉财务模块根视图
    private var hasCategoryPushedPage: Bool {
        pushedCategory != nil || pushedScopeDrillDown != nil
    }

    init(
        state: FinanceAnalysisState,
        selectedTab: Binding<AnalysisTab>,
        onBack: @escaping () -> Void,
        externalDeepLink: Binding<FinanceAnalysisDeepLink?> = .constant(nil)
    ) {
        self.state = state
        self._selectedTab = selectedTab
        self.onBack = onBack
        self._externalDeepLink = externalDeepLink
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                // 顶部栏（返回 + 居中日期胶囊，省去多余「统计分析」整行大标题）
                headerView

                // 内联时间筛选条：点档位立即生效并收起，数据区全程可见
                if showTimeFilterBlock {
                    TimeFilterBlock(state: state) {
                        withAnimation(HoloAnimation.standard) {
                            showTimeFilterBlock = false
                        }
                    } onCustomTap: {
                        withAnimation(HoloAnimation.standard) {
                            showTimeFilterBlock = false
                        }
                        showCustomDateSheet = true
                    }
                }

                // Tab 栏 + 0.5pt 暖灰细线
                tabBar
                    .holoDashboardColumn()
                #if !os(macOS)
                HoloHairlineDivider()
                #endif

                // 全局筛选生效防遗忘状态条（仅在有条件生效时出现）
                FinanceAnalysisActiveFilterBar(state: state) {
                    showGlobalFilterSheet = true
                }
                .holoDashboardColumn()

                // 内容区：左右滑动切到相邻时段（与账本同一个滑动容器；头部日期胶囊留在原位跟着更新）。
                // macOS 没有触摸滑动，鼠标拖拽不该触发切换，保持原样
                #if os(macOS)
                tabContent
                #else
                DaySwipeContainer(
                    state: periodSwipeState,
                    onDayChange: { forward in
                        state.navigate(forward ? .next : .previous)
                    },
                    canSwipeForward: state.canNavigateToNext
                ) {
                    // 统计页是固定排版，留白处没有可命中的内容；铺一层透明触摸区，
                    // 让手势落在内容区任何位置都能切时段（账本包的是整块滚动列表，天然铺满）
                    tabContent
                        .frame(maxHeight: .infinity, alignment: .top)
                        .contentShape(Rectangle())
                }
                #endif
            }

            // 分类明细 push 层：必须盖住整个分析页（含自身头部与页签），
            // 只盖内容区会露出底层「‹ 统计分析」返回钮形成双返回，误触即退出整个模块
            // （2026-10-16 走查实锤）。底层子树全程在场不被替换，返回即回原位。
            if let category = pushedCategory {
                CategoryDetailPushPage(state: state, category: category) {
                    popCategoryDetail(animated: true)
                }
                .swipeBackToDismiss {
                    // 右滑收尾时整页已滑出屏幕，直接摘除；再叠一次推入转场会多闪一帧
                    popCategoryDetail(animated: false)
                }
                .transition(pushTransition)
            }

            // 账户/项目子视图的分类下钻 push：同层渲染，同一全屏覆盖语义
            if let drill = pushedScopeDrillDown {
                ScopeCategoryDrillDownView(
                    payload: drill.payload,
                    scope: drill.scope,
                    dateRange: { state.currentDateRange }
                ) {
                    popScopeDrillDown(animated: true)
                }
                .swipeBackToDismiss {
                    popScopeDrillDown(animated: false)
                }
                .transition(pushTransition)
            }

            // 「标签」页签点行推入的明细（某个对象 / 标签，或「没有标」的那批账）：
            // 同层渲染，同一全屏覆盖语义。三个推入页都自带右滑返回；推入状态放在 state 上，
            // 财务模块根视图的模块级右滑手势据此让位（见 FinanceView）
            if let target = state.pushedTagDetail {
                let range = state.currentDateRange
                FinanceTagDetailView(
                    target: target,
                    statistics: .init(
                        dateRange: range.start...range.end,
                        rangeLabel: tagDetailRangeLabel,
                        scope: state.globalFilter.statisticsScope,
                        onBack: popTagDetail
                    )
                )
                .swipeBackToDismiss {
                    // 右滑收尾时整页已滑出屏幕，直接摘除；再叠一次推入转场会多闪一帧
                    state.pushedTagDetail = nil
                }
                .transition(pushTransition)
            }
        }
        .background(Color.holoToolBackground)
        .sheet(isPresented: $showCustomDateSheet) {
            CustomDateSheet(
                startDate: .constant(state.currentDateRange.start),
                endDate: .constant(state.currentDateRange.end.addingDays(-1)),
                onConfirm: { start, end in
                    state.setCustomDateRange(start: start, end: end)
                }
            )
            .holoSheetWidth(.form)
        }
        .sheet(isPresented: $showGlobalFilterSheet) {
            FinanceAnalysisFilterSheet(state: state)
                .holoSheetWidth(.form)
        }
        // 节流合并：同步/导入风暴时 financeDataDidChange 连发，每条都全量重算图表会打爆主线程；
        // 首发立即刷（保持「记一笔立刻可见」），风暴窗口内只保留最新一条，终态与逐条刷新一致（体检 R0-11）
        .onReceive(
            NotificationCenter.default
                .publisher(for: .financeDataDidChange)
                .throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
        ) { _ in
            state.refresh()
        }
        .onAppear {
            // 记账发生在账本页时本视图不在层级里，通知收不到；
            // 每次出现都主动对齐一次，保证「记一笔 → 切到统计」看到的是新数据。
            state.refresh()
            applyExternalDeepLinkIfNeeded()
            state.hasCategoryPushedPage = hasCategoryPushedPage
        }
        .onChange(of: hasCategoryPushedPage) { _, isPushed in
            state.hasCategoryPushedPage = isPushed
        }
        .onDisappear {
            // 离开统计页自动恢复默认全部，防止隔几天再打开统计页误看旧筛选结果；
            // 推入的标签明细跟着筛选范围走，筛选清了它也一并收起
            if state.globalFilter.isActive {
                state.clearGlobalFilter()
            }
            // 离开统计页时三个推入页一并收起（标签明细的状态跨页签存活，挂在 state 上）
            pushedCategory = nil
            pushedScopeDrillDown = nil
            state.pushedTagDetail = nil
            state.hasCategoryPushedPage = false
        }
        .onChange(of: externalDeepLink) { _, _ in
            applyExternalDeepLinkIfNeeded()
        }
    }

    private func applyExternalDeepLinkIfNeeded() {
        guard let link = externalDeepLink else { return }
        // 深链带自己的时间范围语义，覆盖层若还开着先收回，避免旧分类筛选横在深链结果上
        withAnimation(HoloAnimation.standard) {
            pushedCategory = nil
            pushedScopeDrillDown = nil
            state.pushedTagDetail = nil
        }
        state.applyDeepLink(link)
        externalDeepLink = nil
    }

    /// 推入明细顶部的范围胶囊文案：与顶栏时间胶囊同一口径（年档带记账年 / 自然年口径小字）
    private var tagDetailRangeLabel: String {
        let (start, end) = state.currentDateRange
        let label = TimeRange.pillLabel(timeRange: state.timeRange, start: start, end: end)
        guard state.timeRange == .year, state.yearBasisSwitchAvailable else { return label }
        return "\(label) · \(state.yearBasis.displayName)"
    }

    // MARK: - 顶部栏

    private var headerView: some View {
        #if os(macOS)
        // macOS：时间范围胶囊 + 全局筛选按钮注入父级 HoloMacWorkspaceHeader 右侧
        Color.clear
            .frame(width: 0, height: 0)
            .holoMacHeaderTrailing(token: "finance.analysis") {
                HStack(spacing: HoloSpacing.xs) {
                    TimeRangeLabel(state: state, isCompactHeader: true) {
                        withAnimation(HoloAnimation.standard) {
                            showTimeFilterBlock.toggle()
                        }
                    }
                    FinanceAnalysisFilterButton(activeCount: state.globalFilter.activeConditionCount) {
                        showGlobalFilterSheet = true
                    }
                }
            }
        #else
        HStack(spacing: HoloSpacing.sm) {
            // iPad 常驻全宽侧边栏在位时，「返回」与侧栏「今天」重复：收起，但保留等宽占位——
            // 这一行靠左右对称保证日期胶囊居中
            if HoloAdaptiveLayout.rootBackButtonIsRedundant(sidebarVisibility: sidebarVisibility) {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            } else {
                HoloIconButton(systemName: "chevron.left", title: "返回", showsSurface: true) {
                    onBack()
                }
                .accessibilityIdentifier("page.back")
            }

            Spacer(minLength: 4)

            TimeRangeLabel(state: state, isCompactHeader: true) {
                withAnimation(HoloAnimation.standard) {
                    showTimeFilterBlock.toggle()
                }
            }

            Spacer(minLength: 4)

            // 右上角全局筛选按钮（与左侧返回按钮严格对称，保证日期胶囊居中）
            FinanceAnalysisFilterButton(activeCount: state.globalFilter.activeConditionCount) {
                showGlobalFilterSheet = true
            }
        }
        .padding(.horizontal, HoloSpacing.sm)
        .padding(.top, 4)
        .padding(.bottom, HoloSpacing.xs)
        #endif
    }

    // MARK: - Tab 栏

    private var tabBar: some View {
        #if os(macOS)
        // Mac：与「账户｜项目」「订阅与周期｜大件持有」同一款居左胶囊分段，
        // 不再把六个下划线页签平摊到整宽（宽窗口下字与字隔出一大截，像另一套界面）
        FocusSegmented(
            items: AnalysisTab.allCases.map { ($0, $0.displayName) },
            selection: $selectedTab
        )
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, HoloSpacing.xs)
        .padding(.bottom, HoloSpacing.sm)
        #else
        HStack(spacing: 0) {
            ForEach(AnalysisTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.top, 2)
        #endif
    }

    private func tabButton(_ tab: AnalysisTab) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            // 切换页签会挂载/销毁含 Swift Charts 的子树，不包 withAnimation（开发规范 §11.6）
            selectedTab = tab
        } label: {
            Text(tab.displayName)
                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .overlay(alignment: .bottom) {
                    if isSelected {
                        Capsule()
                            .fill(Color.holoPrimary)
                            .frame(width: 28, height: 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 内容

    private var tabContent: some View {
        tabContentBody
            .holoDashboardColumn()
            .overlay { if state.isLoading { loadingView } }
    }

    /// 各页签内容。加载态不能走 if/else 分支替换：isLoading 每次刷新（含「看项目全程」
    /// 切范围、记账后数据变更）都会翻真，换分支会把整个页签子树拆掉重建，项目/账户
    /// 子视图的选中态随之丢失、被弹回列表（2026-10-03 模拟器实锤）。
    /// 内容常驻、加载指示做覆盖层，子树身份才稳定。
    @ViewBuilder
    private var tabContentBody: some View {
        switch selectedTab {
        case .overview:
            OverviewTabView(state: state) { category in
                state.selectDetailCategory(category)
                withAnimation(HoloAnimation.standard) {
                    pushedCategory = category
                }
            }
        case .detail:
            DetailTabView(state: state)
        case .category:
            CategoryTabView(state: state)
        case .tag:
            ScrollView {
                FinanceTagAnalysisSection(state: state, onOpenDetail: pushTagDetail)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 100)
                    .holoDashboardColumn()
            }
        case .project:
            ProjectTabView(state: state, onDrillDownCategory: pushScopeDrillDown)
        case .account:
            AccountTabView(state: state, onDrillDownCategory: pushScopeDrillDown)
        }
    }

    private func pushScopeDrillDown(_ request: ScopeDrillDownRequest) {
        withAnimation(HoloAnimation.standard) {
            pushedScopeDrillDown = request
        }
    }

    private func pushTagDetail(_ target: FinanceTagDetailTarget) {
        withAnimation(HoloAnimation.standard) {
            state.pushedTagDetail = target
        }
    }

    private func popTagDetail() {
        withAnimation(HoloAnimation.standard) {
            state.pushedTagDetail = nil
        }
    }

    /// 收起分类明细：顶栏返回带推入转场；右滑返回时页面已在屏外，直接摘除
    private func popCategoryDetail(animated: Bool) {
        state.selectDetailCategory(nil)
        withAnimation(animated ? HoloAnimation.standard : nil) {
            pushedCategory = nil
        }
    }

    /// 收起分类下钻（animated 的含义同 popCategoryDetail）
    private func popScopeDrillDown(animated: Bool) {
        withAnimation(animated ? HoloAnimation.standard : nil) {
            pushedScopeDrillDown = nil
        }
    }

    // MARK: - 加载状态

    private var loadingView: some View {
        VStack(spacing: HoloSpacing.md) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .holoPrimary))

            Text("加载中...")
                .holoText(.supporting)
                .foregroundColor(.holoToolTextSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 分类明细 push 页

/// 总览「分类排行」点入的分类明细页：返回栏 + 明细内容（趋势图/交易明细）。
/// 内容复用 DetailTabView（isPushed 模式下其自带筛选横幅让位给本页返回栏）。
private struct CategoryDetailPushPage: View {
    @ObservedObject var state: FinanceAnalysisState
    let category: Category
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScopeSubHeaderView(title: category.name, onBack: onBack)

            DetailTabView(state: state, isPushed: true)
                .holoContentColumn(paintsBackground: false)
        }
        .background(Color.holoToolBackground)
    }
}

// MARK: - Finance Settings View
