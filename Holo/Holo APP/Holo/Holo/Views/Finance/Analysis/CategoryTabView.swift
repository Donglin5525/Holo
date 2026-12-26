//
//  CategoryTabView.swift
//  Holo
//
//  类别 Tab 视图
//  包含饼图 + 分类列表 + 下钻 + 交易明细弹窗
//

import SwiftUI

// MARK: - CategoryTabView

/// 类别页构成视图形态（2026-12-01 东林拍板方案 A：饼图 ⇄ 比例条双视图并记住上次偏好）
private enum CategoryCompositionMode: String {
    case donut
    case bar
}

/// 类别 Tab 视图
struct CategoryTabView: View {
    @ObservedObject var state: FinanceAnalysisState

    @State private var selectedCategory: Category?
    @State private var showIncomeView: Bool = false
    /// 构成区视图偏好（默认饼图，持久化记住用户选择）
    @AppStorage("finance.category.compositionMode") private var compositionModeRaw: String = CategoryCompositionMode.donut.rawValue

    // 交易明细弹窗状态
    @State private var transactionSheetData: TransactionSheetData?

    private var compositionMode: CategoryCompositionMode {
        CategoryCompositionMode(rawValue: compositionModeRaw) ?? .donut
    }

    // 图表颜色（饼图/比例条和下方分类列表共享，视觉 V4「纸本调性」）：
    // 统一走 V4 分类色板（赭橙 / 墨蓝 / 麦金 / 藕紫 / 青瓷 / 砖粉，不含流入绿），
    // 「其他」或第 6 类之后退石灰色，保持全页色板语言一致。
    private var chartColors: [Color] {
        let palette = Color.holoChartCategoryPalette
        return currentAggregations.enumerated().map { index, aggregation in
            if aggregation.category.name == "其他" && currentAggregations.count > 1 {
                return .holoChartStone
            }
            return palette.indices.contains(index) ? palette[index] : .holoChartStone
        }
    }

    private var compositionSectionTitle: String {
        if state.isDrillingDown, let top = state.selectedTopCategory {
            return String(localized: "\(top.name)明细构成")
        }
        return showIncomeView ? String(localized: "收入构成") : String(localized: "支出构成")
    }

    private var donutCenterIdleTitle: String {
        if state.isDrillingDown, let top = state.selectedTopCategory {
            return top.name
        }
        return showIncomeView ? String(localized: "本期收入") : String(localized: "本期支出")
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // 清爽单行类型切换（项目筛选已收口至统计页右上角全局筛选；一期 M3 仅在有小账时露出拆类切换）
                HStack(alignment: .center, spacing: HoloSpacing.sm) {
                    typeSwitcher
                    Spacer(minLength: HoloSpacing.sm)
                    if !showIncomeView && state.hasLineItemTransactionsInPeriod {
                        lineItemSplitSwitch
                    }
                }
                .padding(.top, 14)
                .padding(.bottom, 6)

                // 下钻导航栏
                if state.isDrillingDown {
                    drillDownHeader
                        .padding(.top, 8)
                }

                // 无卡构成区：饼图 ⇄ 比例条（2026-12-01 方案 A 原型 1:1）
                if currentAggregations.isEmpty && state.globalFilter.isActive {
                    filteredEmptyState
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center) {
                            Text(compositionSectionTitle)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.holoToolText)
                            Spacer()
                            compositionSwitch
                        }
                        if compositionMode == .donut {
                            compositionDonutPane
                        } else {
                            compositionBarPane
                        }
                    }
                    .padding(.top, 14)
                    .padding(.bottom, 16)

                    HoloHairlineDivider()

                    // 无卡分类列表（带 3pt 极细占比进度条）
                    CategoryLegendList(
                        aggregations: currentAggregations,
                        selectedCategory: selectedCategory,
                        colors: chartColors
                    ) { category in
                        handleCategoryTap(category)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.bottom, HoloSpacing.xxl)
        }
        .background(Color.holoToolBackground)
        .onChange(of: showIncomeView) { _, _ in
            // 切换类型时清除选中状态和下钻
            selectedCategory = nil
            transactionSheetData = nil
            state.exitDrillDown()
        }
        .onChange(of: currentAggregations.map { "\($0.category.id)-\($0.amount)" }) { _, _ in
            selectedCategory = nil
            transactionSheetData = nil
        }
        .onChange(of: state.timeRange) { _, _ in selectedCategory = nil }
        .onChange(of: state.customDateRange.map { DateInterval(start: $0.start, end: $0.end) }) { _, _ in selectedCategory = nil }
        .sheet(item: $transactionSheetData) { data in
            CategoryDetailSheet(
                category: data.category,
                transactions: data.transactions,
                lineItemContributions: data.lineItemContributions
            )
        }
    }

    // MARK: - 当前聚合数据

    private var currentAggregations: [CategoryAggregation] {
        // 全局筛选已直接驱动 state 的共享聚合与下钻聚合
        if state.isDrillingDown {
            return state.drillDownAggregations
        }
        if showIncomeView {
            return state.incomeCategoryAggregations
        }
        return state.currentCategoryAggregations
    }

    // MARK: - 筛选空态（克制纸本留白）

    private var filteredEmptyState: some View {
        VStack(spacing: 10) {
            Text(String(localized: "当前筛选条件下暂无记录"))
                .font(.custom("HoloNoteSerif-Regular", size: 17))
                .foregroundColor(.holoToolText)

            Text(String(localized: "该时段内没有符合所选条件的账单，可调整筛选范围或切换其他月份查看。"))
                .font(.system(size: 12.5))
                .foregroundColor(.holoToolTextSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)

            Button {
                state.clearGlobalFilter()
            } label: {
                Text(String(localized: "恢复全部数据"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.holoToolText)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(
                        Capsule()
                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                    )
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
        .padding(.horizontal, 20)
    }

    // MARK: - 构成区视图切换（灰轨白块 + 0.5pt 描边，无裸阴影）

    private var compositionSwitch: some View {
        HStack(spacing: 1) {
            compositionSegment(String(localized: "饼图"), active: compositionMode == .donut) {
                if compositionMode == .donut { return }
                compositionModeRaw = CategoryCompositionMode.donut.rawValue
            }
            compositionSegment(String(localized: "比例条"), active: compositionMode == .bar) {
                if compositionMode == .bar { return }
                compositionModeRaw = CategoryCompositionMode.bar.rawValue
            }
        }
        .padding(2.5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.holoToolInset))
    }

    private var lineItemSplitSwitch: some View {
        HStack(spacing: 1) {
            compositionSegment(String(localized: "按明细"), active: state.useLineItemCategorySplit) {
                guard !state.useLineItemCategorySplit else { return }
                state.useLineItemCategorySplit = true
                Task { await state.loadData() }
            }
            compositionSegment(String(localized: "按整单"), active: !state.useLineItemCategorySplit) {
                guard state.useLineItemCategorySplit else { return }
                state.useLineItemCategorySplit = false
                Task { await state.loadData() }
            }
        }
        .padding(2.5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.holoToolInset))
    }

    private func compositionSegment(_ text: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundColor(active ? .holoToolText : .holoToolTextSecondary)
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.holoToolSurface : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(active ? Color.holoToolBorder : .clear, lineWidth: 0.5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? [.isSelected, .isButton] : .isButton)
    }

    /// 饼图档（2026-12-01 方案 A 原型 1:1：无卡纸本环形图 + 中心衬线大数字 + 环外引导线 + 底部轻提示条）
    @ViewBuilder private var compositionDonutPane: some View {
        let positive = currentAggregations.filter { $0.amount > 0 }
        if positive.isEmpty {
            Text(String(localized: "暂无数据，这就开始记一笔吧！"))
                .font(.caption)
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 160)
        } else {
            let focusedAgg = selectedCategory.flatMap { sel in positive.first { $0.category.id == sel.id } }
            VStack(spacing: 4) {
                PieChartView(
                    aggregations: currentAggregations,
                    selectedCategory: selectedCategory,
                    colors: chartColors,
                    centerIdleTitle: donutCenterIdleTitle,
                    onSelectCategory: { category in
                        selectedCategory = category
                    }
                )

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let focusedAgg {
                        Text("\(focusedAgg.category.name) · \(focusedAgg.formattedCompactAmount)（占 \(focusedAgg.formattedPercentage)）")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 4)
                        Button {
                            selectedCategory = nil
                        } label: {
                            Text("查看全部")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color.holoPrimary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else if let top = positive.first {
                        Text("最大项：\(top.category.name) 占 \(top.formattedPercentage)")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("点击扇区看占比")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: 18)
            }
        }
    }

    /// 当期构成（2026-11-26 原型 1:1：28pt 衬线主角大数字 + 10pt 全宽交互比例条）
    @ViewBuilder private var compositionBarPane: some View {
        let positive = Array(currentAggregations.enumerated()).filter {
            $0.element.amount > 0 && $0.element.category.isRenderable
        }
        if positive.isEmpty {
            Text(String(localized: "暂无数据，这就开始记一笔吧！"))
                .font(.caption)
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 100)
        } else {
            let total = positive.reduce(Decimal(0)) { $0 + $1.element.amount }
            let totalDouble = max(Double(truncating: total as NSDecimalNumber), 0.0001)
            let totalCount = positive.reduce(0) { $0 + $1.element.transactionCount }
            let focusedAgg = selectedCategory.flatMap { sel in positive.first { $0.element.category.id == sel.id }?.element }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(focusedAgg?.category.name ?? (showIncomeView ? String(localized: "本期收入") : String(localized: "本期支出")))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer(minLength: 8)
                    if let focusedAgg {
                        Text("占 \(focusedAgg.formattedPercentage) · \(focusedAgg.transactionCount) 笔")
                            .font(.system(size: 12)).monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                    } else if let top = positive.first?.element {
                        Text("\(top.category.name)占 \(top.formattedPercentage) · 共 \(totalCount) 笔")
                            .font(.system(size: 12)).monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }
                Text(NumberFormatter.currency.string(from: (focusedAgg?.amount ?? total) as NSDecimalNumber) ?? "¥0.00")
                    .font(.holoHeroNumber(size: 28)).monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                GeometryReader { geo in
                    let gap: CGFloat = 2
                    let usable = max(geo.size.width - gap * CGFloat(max(positive.count - 1, 0)), 0)
                    HStack(spacing: gap) {
                        ForEach(positive, id: \.element.id) { index, agg in
                            let weight = Double(truncating: agg.amount as NSDecimalNumber)
                            let width = max(usable * CGFloat(weight / totalDouble), 3)
                            let color = chartColors.indices.contains(index) ? chartColors[index] : .holoChartStone
                            let dimmed = selectedCategory != nil && selectedCategory?.id != agg.category.id
                            Rectangle()
                                .fill(color)
                                .opacity(dimmed ? 0.28 : 1)
                                .frame(width: width, height: 10)
                                .onTapGesture {
                                    withAnimation(HoloAnimation.quick) {
                                        selectedCategory = (selectedCategory?.id == agg.category.id) ? nil : agg.category
                                    }
                                }
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)
                .padding(.top, 2)
            }
        }
    }

    // MARK: - 轻量类型切换器（与项目筛选并排，告别橙色大通栏）

    private var typeSwitcher: some View {
        HStack(spacing: 1) {
            typeButton(title: String(localized: "支出"), isSelected: !showIncomeView) {
                showIncomeView = false
            }

            typeButton(title: String(localized: "收入"), isSelected: showIncomeView) {
                showIncomeView = true
            }
        }
        .padding(2.5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.holoToolInset))
    }

    private func typeButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? Color.holoToolSurface : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isSelected ? Color.holoToolBorder : .clear, lineWidth: 0.5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 下钻导航栏

    private var drillDownHeader: some View {
        HStack {
            Button {
                state.exitDrillDown()
                selectedCategory = nil
            } label: {
                HStack(spacing: HoloSpacing.xs) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .medium))
                    Text("返回")
                        .holoText(.body)
                }
                .foregroundColor(.holoPrimary)
            }

            Spacer()

            if let topCategory = state.selectedTopCategory {
                HStack(spacing: HoloSpacing.xs) {
                    transactionCategoryIcon(topCategory, size: 16)
                    Text(topCategory.name)
                        .holoText(.supporting)
                        .foregroundColor(.holoToolText)
                }
            }
        }
    }

    // MARK: - 处理分类点击

    private func handleCategoryTap(_ category: Category?) {
        guard let category = category else {
            selectedCategory = nil
            return
        }

        // 如果已在下钻模式，展示该二级分类的交易明细
        if state.isDrillingDown {
            selectedCategory = category
            showTransactionDetail(for: category)
            return
        }

        // 一级科目：下钻
        if category.isTopLevel {
            selectedCategory = nil
            state.drillDown(category: category)
        } else {
            selectedCategory = category
        }
    }

    // MARK: - 交易明细弹窗

    private func showTransactionDetail(for category: Category) {
        let txns: [Transaction]
        if category.isTopLevel {
            txns = state.transactions.filter {
                $0.category?.id == category.id || $0.category?.parentId == category.id
            }
        } else {
            txns = state.transactions.filter {
                $0.category?.id == category.id
            }
        }
        let range = state.currentDateRange
        let isTop = category.isTopLevel
        let catId = category.id
        if state.useLineItemCategorySplit && !showIncomeView && state.hasLineItemTransactionsInPeriod {
            Task {
                let contributions = await FinanceRepository.shared.fetchLineItemContributions(
                    forCategoryId: catId,
                    isTopLevel: isTop,
                    from: range.start,
                    to: range.end,
                    scope: state.categoryScope
                )
                let splitTxIDs = Set(contributions.map(\.transactionId))
                let regularTxns = txns.filter { !splitTxIDs.contains($0.id) }
                await MainActor.run {
                    transactionSheetData = TransactionSheetData(
                        category: category,
                        transactions: regularTxns,
                        lineItemContributions: contributions
                    )
                }
            }
        } else {
            transactionSheetData = TransactionSheetData(
                category: category,
                transactions: txns,
                lineItemContributions: []
            )
        }
    }
}

// MARK: - Preview

#Preview {
    CategoryTabView(state: FinanceAnalysisState())
}

// MARK: - Sheet Data

/// 交易明细弹窗数据（用 .sheet(item:) 确保数据完整性）
struct TransactionSheetData: Identifiable {
    let id = UUID()
    let category: Category
    let transactions: [Transaction]
    var lineItemContributions: [LineItemCategoryContribution] = []
}
