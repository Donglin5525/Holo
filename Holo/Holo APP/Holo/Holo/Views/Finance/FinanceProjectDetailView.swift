//
//  FinanceProjectDetailView.swift
//  Holo
//
//  财务项目详情页
//  头卡（总支出 + 笔数/日均三指标 + 预算进度）→ 分类构成（点击下钻筛选交易流）→ 交易流（按日分组）
//  菜单：编辑 / 添加交易（新记一笔预挂项目、从历史批量补挂）/ 完结 / 归档 / 删除（只解除关联，不删交易）
//

import SwiftUI
import CoreData

struct FinanceProjectDetailView: View {

    let project: FinanceProject

    @Environment(\.dismiss) private var dismiss

    @State private var totalExpense: Decimal = 0
    @State private var totalIncome: Decimal = 0
    @State private var expenseCount: Int = 0
    @State private var categoryAggregations: [CategoryAggregation] = []
    @State private var transactions: [Transaction] = []
    @State private var cachedDayGroups: [(date: Date, label: String, items: [Transaction])] = []
    @State private var cachedRefundTotals: [UUID: Decimal] = [:]
    @State private var cachedTransferRecords: [UUID: FinanceRepository.TransferRecord] = [:]

    @State private var editingProject = false
    @State private var editingTransaction: Transaction?
    @State private var showAddTransaction = false
    @State private var showHistoryPicker = false
    @State private var showDeleteConfirm = false
    /// 惰性删除（与 SpendingProjectDetailView 同款）：dismiss 动画期间 body 仍会读
    /// project 的属性，先删库会触发已删对象 fault 崩溃——先记 objectID，onDisappear 再真删
    @State private var pendingDeletionID: NSManagedObjectID?
    /// 分类下钻筛选（nil=显示全部；点击分类构成行切换）
    @State private var categoryFilter: Category?

    private var projectRepo: FinanceProjectRepository { .shared }

    var body: some View {
        Group {
            if project.isRenderable {
                ScrollView(showsIndicators: false) {
            #if os(macOS)
            // Mac 宽窗口：项目概况与分类在左、交易在右（与账户详情同构）；窄窗自动堆叠
            HoloMacTwoColumn(spacing: HoloSpacing.lg) {
                VStack(spacing: HoloSpacing.md) {
                    headerCard
                    categorySection
                }
            } right: {
                transactionSection
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.vertical, HoloSpacing.md)
            .holoDashboardColumn()
            #else
            LazyVStack(spacing: HoloSpacing.md) {
                headerCard
                categorySection
                transactionSection
            }
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.top, HoloSpacing.xs)
            #endif
                }
            } else {
                Color.holoToolBackground.ignoresSafeArea()
            }
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // 让位 FinanceView 的「记一笔」浮钮（本页经账户 Tab 的项目列表进入，浮钮仍在）：
            // 交易列表滚到底时最后一笔金额不再被浮钮压住（2026-10-17 设计审查 C4）
            Color.clear.frame(height: 160)
        }
        .navigationTitle(project.isRenderable ? project.name : "")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if canImport(UIKit)
        .toolbarBackground(Color.holoToolBackground, for: .navigationBar)
        #else
        // macOS：导航栏背景恒等
        #endif
        #if canImport(UIKit)
        .toolbarBackground(.visible, for: .navigationBar)
        #else
        // macOS：导航栏背景恒等
        #endif
        #if os(macOS)
        // Mac：系统工具栏会盖住财务纸本顶栏，改用统一纸本子页头（项目操作菜单迁到右侧）
        .holoMacSubpage(project.isRenderable ? project.name : "") {
            projectActionsMenu {
                HoloMacHeaderMenuGlyph()
            }
            .holoMacHeaderMenuStyle(help: String(localized: "项目操作菜单"))
            .accessibilityLabel("项目操作菜单")
            .accessibilityIdentifier("projectDetail.menu")
        }
        #else
        .toolbar {
            ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                projectActionsMenu {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.holoToolText)
                }
                .accessibilityLabel("项目操作菜单")
                .accessibilityIdentifier("projectDetail.menu")
            }
        }
        #endif
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        #else
        .sheet(isPresented: $editingProject) {
            AddProjectSheet(mode: .edit(project)) { loadData() }
        }
        .sheet(isPresented: $showAddTransaction) {
            AddTransactionSheet(editingTransaction: nil, presetFinanceProject: project) { _ in
                loadData()
            }
        }
        .sheet(isPresented: $showHistoryPicker) {
            ProjectHistoryPickerSheet(project: project) {
                loadData()
            }
        }
        .sheet(item: $editingTransaction) { tx in
            AddTransactionSheet(editingTransaction: tx) { _ in
                loadData()
            }
        }
        #endif
        .holoBottomConfirm(
            isPresented: $showDeleteConfirm,
            title: String(localized: "删除项目「\(project.isRenderable ? project.name : "")」？"),
            message: String(localized: "该项目下 \(transactions.count) 笔交易会保留，只是不再算进这个项目；项目本身可随时重新创建。"),
            confirmTitle: String(localized: "只解除关联并删除项目"),
            presentation: {
                #if os(macOS)
                return .overlay
                #else
                return .sheet
                #endif
            }()
        ) {
            pendingDeletionID = project.objectID
            dismiss()
        }
        .onDisappear { performPendingDeletion() }
        .onAppear { loadData() }
        .onChange(of: categoryFilter.renderable?.id) { _, _ in
            rebuildDayGroups()
        }
    }

    #if os(macOS)
    private enum MacFinanceProjectSheet: Identifiable {
        case editProject
        case addTransaction
        case historyPicker
        case editTransaction(Transaction)

        var id: String {
            switch self {
            case .editProject: return "editProject"
            case .addTransaction: return "addTransaction"
            case .historyPicker: return "historyPicker"
            case .editTransaction(let tx): return "editTx-\(tx.id.uuidString)"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacFinanceProjectSheet?> {
        Binding(
            get: {
                if editingProject { return .editProject }
                if showAddTransaction { return .addTransaction }
                if showHistoryPicker { return .historyPicker }
                if let tx = editingTransaction { return .editTransaction(tx) }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if editingProject { editingProject = false; return }
                if showAddTransaction { showAddTransaction = false; return }
                if showHistoryPicker { showHistoryPicker = false; return }
                if editingTransaction != nil { editingTransaction = nil; return }
            }
        )
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacFinanceProjectSheet) -> some View {
        switch sheet {
        case .editProject:
            AddProjectSheet(mode: .edit(project)) { loadData() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .addTransaction:
            AddTransactionSheet(editingTransaction: nil, presetFinanceProject: project) { _ in loadData() }
                .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 540, idealHeight: 640)
        case .historyPicker:
            ProjectHistoryPickerSheet(project: project) { loadData() }
                .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 480, idealHeight: 560)
        case .editTransaction(let tx):
            AddTransactionSheet(editingTransaction: tx) { _ in loadData() }
                .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 540, idealHeight: 640)
        }
    }
    #endif

    /// 页面完全消失后才执行删除（dismiss 动画期间对象必须还活着）
    private func performPendingDeletion() {
        guard let projectID = pendingDeletionID else { return }
        pendingDeletionID = nil
        guard let project = try? projectRepo.context.existingObject(with: projectID) as? FinanceProject else { return }
        try? projectRepo.deleteProject(project)
    }

    /// 状态流转统一出口：存库 → 全局 toast（成功态自带触觉）→ 头卡状态胶囊随动画切换。
    /// 原先只改库不吭声，点「完结项目」后页面毫无动静（2026-10-29 东林实报）
    private func changeStatus(to status: FinanceProjectStatus, toast: String, type: ToastType) {
        do {
            try projectRepo.updateStatus(project, status: status)
        } catch {
            HoloToastCenter.shared.show(String(localized: "操作没有成功，状态保持原样。请重试。"), type: .error)
            return
        }
        HoloToastCenter.shared.show(toast, type: type)
        withAnimation(HoloAnimation.quick) { loadData() }
    }

    /// 项目操作菜单（iOS 走导航栏「⋯」，Mac 走纸本子页头右侧）
    private func projectActionsMenu<MenuLabel: View>(@ViewBuilder label: () -> MenuLabel) -> some View {
        Menu {
            Section {
                Button {
                    showAddTransaction = true
                } label: {
                    Label("记一笔挂到项目", systemImage: "plus.circle")
                }
                Button {
                    showHistoryPicker = true
                } label: {
                    Label("从历史挑一笔补挂", systemImage: "clock.arrow.circlepath")
                }
            }
            Section {
                Button { editingProject = true } label: {
                    Label("编辑项目", systemImage: "pencil")
                }
                .accessibilityIdentifier("projectDetail.edit")
                if project.statusEnum == .active {
                    Button {
                        changeStatus(to: .completed, toast: String(localized: "「\(project.name)」已完结"), type: .success)
                    } label: {
                        Label("完结项目", systemImage: "checkmark.circle")
                    }
                    .accessibilityIdentifier("projectDetail.complete")
                } else if project.statusEnum == .completed {
                    Button {
                        changeStatus(to: .active, toast: String(localized: "「\(project.name)」已重新开启"), type: .info)
                    } label: {
                        Label("重新开启", systemImage: "arrow.counterclockwise")
                    }
                }
                if project.statusEnum == .archived {
                    Button {
                        changeStatus(to: .active, toast: String(localized: "「\(project.name)」已取消归档"), type: .info)
                    } label: {
                        Label("取消归档", systemImage: "tray.and.arrow.up")
                    }
                } else {
                    Button {
                        changeStatus(to: .archived, toast: String(localized: "「\(project.name)」已归档"), type: .info)
                        dismiss()
                    } label: {
                        Label("归档项目", systemImage: "archivebox")
                    }
                }
            }
            Section {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("删除项目", systemImage: "trash")
                }
                .accessibilityIdentifier("projectDetail.delete")
            }
        } label: {
            label()
        }
    }

    // MARK: - 头卡

    private var headerCard: some View {
        VStack(spacing: HoloSpacing.md) {
            HStack(spacing: 10) {
                entityIconGlyph(project.icon, size: 22, color: Color(hex: project.color))
                    .frame(width: 44, height: 44)
                    .background(Color(hex: project.color).opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(project.name)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.holoToolText)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let range = FinanceProjectListView.dateRangeLabel(for: project) {
                            Text(range)
                                .holoText(.metadata)
                                .foregroundColor(.holoToolTextSecondary)
                        }
                        if project.statusEnum == .completed {
                            statusCapsule("已完结")
                        } else if project.statusEnum == .archived {
                            statusCapsule("已归档")
                        }
                    }
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(netAmount >= 0 ? "净投入（支出−收入）" : "净收益（收入−支出）")
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary)
                Text("¥\(AccountCardFormat.amount(abs(netAmount)))")
                    .font(.holoHeroNumber(size: 30))
                    .monospacedDigit()
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("\(expenseCount) 笔支出 · 日均 ¥\(AccountCardFormat.amount(dailyAverage))")
                    .holoText(.metadata)
                    .monospacedDigit()
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 0) {
                metricItem("总支出", "¥\(AccountCardFormat.amount(totalExpense))")
                Divider().frame(height: 30)
                metricItem("总收入", "¥\(AccountCardFormat.amount(totalIncome))")
                Divider().frame(height: 30)
                metricItem("预算", project.budgetDecimal.map { "¥\(AccountCardFormat.amount($0))" } ?? "未设置")
            }

            if let budget = project.budgetDecimal, budget > 0 {
                budgetProgressBar(budget: budget)
            }
        }
        .padding(16)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.lg)
                .strokeBorder(Color.holoDivider.opacity(0.4), lineWidth: 0.5)
        )
    }

    private func metricItem(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundColor(.holoToolTextSecondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.holoToolText)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
    }

    private func budgetProgressBar(budget: Decimal) -> some View {
        let ratio: Double = {
            guard budget > 0 else { return 0 }
            return min(max(NSDecimalNumber(decimal: totalExpense / budget).doubleValue, 0), 1)
        }()
        let remaining = budget - totalExpense
        return VStack(alignment: .leading, spacing: 6) {
            HoloProgress(value: ratio, color: progressColor(ratio: ratio), lineWidth: 5)

            Text(ratio >= 1
                 ? "已超支 ¥\(AccountCardFormat.amount(-remaining))"
                 : "剩余 ¥\(AccountCardFormat.amount(remaining)) · \(Int((ratio * 100).rounded()))%")
                .holoText(.metadata)
                .monospacedDigit()
                .foregroundColor(ratio >= 1 ? .holoError : .holoToolTextSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    /// 进度配色（<0.6 绿、≥0.8 品牌橙、≥1 红）
    private func progressColor(ratio: Double) -> Color {
        if ratio >= 1 { return .holoError }
        if ratio >= 0.8 { return .holoPrimary }
        return .holoSuccess
    }

    private func statusCapsule(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundColor(.holoToolTextSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(Color.holoGlassBackground))
    }

    // MARK: - 分类构成

    @ViewBuilder
    private var categorySection: some View {
        if !categoryAggregations.isEmpty {
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                Text("分类构成")
                    .font(.holoLabel)
                    .foregroundColor(.holoToolTextSecondary)

                VStack(spacing: 0) {
                    let renderableCategories = categoryAggregations.filter { $0.category.isRenderable }
                    ForEach(renderableCategories, id: \.category.id) { aggregation in
                        categoryRow(aggregation)
                        if aggregation.category.id != renderableCategories.last?.category.id {
                            Divider()
                                .background(Color.holoDivider.opacity(0.55))
                                .padding(.leading, 52)
                        }
                    }
                }
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: HoloRadius.lg)
                        .strokeBorder(Color.holoDivider.opacity(0.4), lineWidth: 0.5)
                )
            }
        }
    }

    private func categoryRow(_ aggregation: CategoryAggregation) -> some View {
        let isSelected = categoryFilter?.id == aggregation.category.id
        return Button {
            withAnimation(HoloAnimation.quick) {
                categoryFilter = isSelected ? nil : aggregation.category
            }
        } label: {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    CategoryIconBadge(
                        iconName: aggregation.category.icon,
                        color: aggregation.category.swiftUIColor,
                        diameter: 32
                    )

                    Text(aggregation.category.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.holoToolText)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Text("¥\(AccountCardFormat.amount(aggregation.amount))")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.holoToolText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .layoutPriority(1)
                    Text(String(format: "%.0f%%", aggregation.percentage))
                        .holoText(.metadata)
                        .monospacedDigit()
                        .foregroundColor(.holoToolTextSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(minWidth: 34, alignment: .trailing)
                }

                HoloProgress(value: aggregation.percentage / 100, color: aggregation.category.swiftUIColor, lineWidth: 3)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 交易流

    private var visibleTransactions: [Transaction] {
        guard let filter = categoryFilter else { return transactions }
        return transactions.filter { tx in
            guard let category = tx.category else { return false }
            if category.id == filter.id { return true }
            // 二级分类交易归入其一级分类一起展示
            return category.parentId == filter.id
        }
    }

    private var transactionSection: some View {
        LazyVStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack {
                Text("交易记录 · \(visibleTransactions.count) 笔")
                    .font(.holoLabel)
                    .foregroundColor(.holoToolTextSecondary)
                if categoryFilter != nil {
                    Button {
                        withAnimation(HoloAnimation.quick) { categoryFilter = nil }
                    } label: {
                        HStack(spacing: 3) {
                            Text(categoryFilter?.name ?? "")
                            Image(systemName: "xmark.circle.fill")
                                .holoText(.metadata)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.holoPrimary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            if cachedDayGroups.isEmpty {
                VStack(spacing: HoloSpacing.md) {
                    Image(systemName: "receipt")
                        .font(.system(size: 32))
                        .foregroundColor(.holoToolTextSecondary)
                    Text("暂无交易记录")
                        .font(.holoBody)
                        .foregroundColor(.holoToolTextSecondary)
                    Text("点右上角菜单，记一笔或从历史补挂")
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(HoloSpacing.xl)
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
            } else {
                ForEach(cachedDayGroups, id: \.date) { group in
                    Text(group.label)
                        .font(.holoCaption)
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.leading, HoloSpacing.sm)
                        .padding(.top, group.date == cachedDayGroups.first?.date ? 0 : HoloSpacing.xs)

                    ForEach(group.items.renderable, id: \.objectID) { tx in
                        TransactionRowView(
                            transaction: tx,
                            preloadedRefundTotal: .some(cachedRefundTotals[tx.id]),
                            preloadedTransferRecord: .some(tx.transferGroupId.flatMap { cachedTransferRecords[$0] })
                        ) {
                            editingTransaction = tx
                        }
                        .contextMenu {
                            Button {
                                editingTransaction = tx
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            Button {
                                try? projectRepo.detach([tx])
                                loadData()
                            } label: {
                                Label("移出项目", systemImage: "minus.circle")
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 数据

    private func loadData() {
        guard project.isRenderable else { return }
        totalExpense = projectRepo.totalExpense(forProject: project.id)
        totalIncome = projectRepo.totalIncome(forProject: project.id)
        expenseCount = projectRepo.fetchExpenseTransactions(forProject: project.id).count
        categoryAggregations = projectRepo.categoryAggregations(forProject: project.id)
        let fetched = projectRepo.fetchTransactions(forProject: project.id)
        transactions = fetched
        let expenseIDs = fetched.compactMap { ($0.transactionType == .expense && !$0.isRefund && !$0.isTransfer) ? $0.id : nil }
        cachedRefundTotals = FinanceRepository.shared.fetchRefundTotalsByOriginalID(expenseIDs)
        let transferGroupIDs = fetched.compactMap(\.transferGroupId)
        cachedTransferRecords = FinanceRepository.shared.fetchTransferRecordsByGroupId(transferGroupIDs)
        // 被过滤的分类可能已不在聚合里或已失效，兜底清空筛选
        if let filter = categoryFilter,
           (!filter.isRenderable || !categoryAggregations.contains(where: { $0.category.id == filter.id })) {
            categoryFilter = nil
        }
        rebuildDayGroups()
    }

    private func rebuildDayGroups() {
        let grouped = groupByDate(visibleTransactions)
        cachedDayGroups = grouped.keys.sorted(by: >).compactMap { date in
            guard let items = grouped[date], !items.isEmpty else { return nil }
            return (date: date, label: Self.dateFormatter.string(from: date), items: items)
        }
    }

    private var dailyAverage: Decimal {
        let calendar = Calendar.current
        // 起点优先用项目开始日，否则用最早一笔交易；终点用结束日或今天
        let firstDay = calendar.startOfDay(for: project.startDate ?? transactions.last?.date ?? project.createdAt)
        let lastDay = calendar.startOfDay(for: project.endDate ?? Date())
        let days = max(1, (calendar.dateComponents([.day], from: firstDay, to: lastDay).day ?? 0) + 1)
        return totalExpense / Decimal(days)
    }

    /// 净投入 = 总支出 − 总收入（负值即项目回血超过投入）
    private var netAmount: Decimal {
        totalExpense - totalIncome
    }

    private func groupByDate(_ source: [Transaction]) -> [Date: [Transaction]] {
        Dictionary(grouping: source) { Calendar.current.startOfDay(for: $0.date) }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()
}

// MARK: - 从历史挑交易批量补挂

/// 列出未挂任何项目的支出交易，多选批量挂到本项目
struct ProjectHistoryPickerSheet: View {

    let project: FinanceProject
    let onComplete: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var candidates: [Transaction] = []
    @State private var selectedIds: Set<UUID> = []

    var body: some View {
        NavigationStack {
            Group {
                if candidates.isEmpty {
                    VStack(spacing: HoloSpacing.md) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 40, weight: .light))
                            .foregroundColor(.holoToolTextSecondary.opacity(0.5))
                        Text("近期没有可补挂的支出")
                            .font(.holoBody)
                            .foregroundColor(.holoToolTextSecondary)
                        Text("已挂到其他项目的交易不会出现在这里")
                            .holoText(.metadata)
                            .foregroundColor(.holoToolTextSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: HoloSpacing.xs) {
                            ForEach(candidates.renderable, id: \.objectID) { tx in
                                historyRow(tx)
                            }
                        }
                        .padding(.horizontal, HoloSpacing.lg)
                    }
                }
            }
            .background(Color.holoToolBackground)
            .navigationTitle("选择交易")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（左 ✕ 关闭 / 右「挂到项目 (n)」）
            .holoMacSheetHeader(String(localized: "选择交易")) {
                HoloMacSheetPrimaryButton(
                    title: String(localized: "挂到项目 (\(selectedIds.count))"),
                    isEnabled: !selectedIds.isEmpty
                ) { attachSelected() }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundColor(.holoToolTextSecondary) }
                            .accessibilityLabel(Text("关闭"))
                        .foregroundColor(.holoToolTextSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("挂到项目 (\(selectedIds.count))") { attachSelected() }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(selectedIds.isEmpty ? .holoToolTextSecondary : .holoPrimary)
                        .disabled(selectedIds.isEmpty)
                }
            }
            #endif
            .onAppear {
                Task { await loadCandidates() }
            }
        }
        .presentationDetents([.large])
    }

    private func historyRow(_ tx: Transaction) -> some View {
        let isSelected = selectedIds.contains(tx.id)
        return Button {
            if isSelected {
                selectedIds.remove(tx.id)
            } else {
                selectedIds.insert(tx.id)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundColor(isSelected ? .holoPrimary : .holoToolTextSecondary.opacity(0.5))
                    .contentTransition(.symbolEffect(.replace))
                    .animation(HoloAnimation.quick, value: isSelected)

                // 内层 TransactionRowView 自带 Button，关闭命中测试避免吞掉外层整行勾选点击
                TransactionRowView(transaction: tx, showsDate: true) {}
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func loadCandidates() async {
        // 定向查询（谓词下推+截断，见 FinanceProjectRepository.fetchUnassignedExpenseCandidates）：
        // 旧实现全库物化上万条只为用 200 条，是打开本弹层的卡顿源
        candidates = FinanceProjectRepository.shared.fetchUnassignedExpenseCandidates()
    }

    private func attachSelected() {
        let targets = candidates.filter { selectedIds.contains($0.id) }
        try? FinanceProjectRepository.shared.attach(targets, to: project)
        onComplete()
        dismiss()
    }
}
