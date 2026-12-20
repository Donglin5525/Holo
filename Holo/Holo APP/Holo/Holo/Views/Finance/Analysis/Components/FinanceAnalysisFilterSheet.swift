//
//  FinanceAnalysisFilterSheet.swift
//  Holo
//
//  统计页全局筛选组件：
//  - FinanceAnalysisFilterButton：顶部栏右上角全局筛选入口（带已激活条件角标）
//  - FinanceAnalysisActiveFilterBar：页签栏下方防遗忘状态条（展示生效胶囊与一键清空）
//  - FinanceAnalysisFilterSheet：按维度分块的可扩展底部筛选抽屉
//    （项目整行勾选；对象 / 标签点选胶囊并带本期金额——2026-12-19 原型 ③）
//

import SwiftUI

// MARK: - 顶部全局筛选按钮

struct FinanceAnalysisFilterButton: View {
    let activeCount: Int
    let action: () -> Void

    private var isActive: Bool { activeCount > 0 }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(isActive ? .holoPrimary : .holoToolText)
                    .frame(width: 38, height: 38)
                    .background(
                        Circle()
                            .fill(isActive ? Color.holoPrimary.opacity(0.09) : Color.holoToolSurface)
                            .overlay(
                                Circle().strokeBorder(
                                    isActive ? Color.holoPrimary.opacity(0.34) : Color.holoToolBorder,
                                    lineWidth: 0.5
                                )
                            )
                    )

                if isActive {
                    Text("\(activeCount)")
                        .font(.system(size: 10, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(.holoToolOnAction)
                        .frame(minWidth: 16, minHeight: 16)
                        .padding(.horizontal, 3)
                        .background(
                            Capsule()
                                .fill(Color.holoPrimary)
                                .overlay(
                                    Capsule().strokeBorder(Color.holoToolBackground, lineWidth: 1.5)
                                )
                        )
                        .offset(x: 3, y: -3)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "筛选条件"))
        .accessibilityIdentifier("analysis.globalFilter.button")
    }
}

// MARK: - 防遗忘状态条

struct FinanceAnalysisActiveFilterBar: View {
    @ObservedObject var state: FinanceAnalysisState
    let onTapEdit: () -> Void

    /// 生效中的条件维度（展示顺序与筛选弹层的分段一致：项目 → 对象 → 标签）
    private enum AnalysisFilterDimension: String {
        case project
        case object
        case tag
    }

    var body: some View {
        if state.globalFilter.isActive {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            if !state.globalFilter.projectFilter.isEmpty {
                                conditionChip(.project)
                            }
                            if !state.globalFilter.objectFilter.isEmpty {
                                conditionChip(.object)
                            }
                            if !state.globalFilter.tagFilter.isEmpty {
                                conditionChip(.tag)
                            }
                        }
                    }

                    Button {
                        withAnimation(HoloAnimation.quick) {
                            state.clearGlobalFilter()
                        }
                    } label: {
                        Text(String(localized: "清空"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)
                            .padding(.vertical, 4)
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("analysis.globalFilter.clearAll")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.holoToolInset.opacity(0.65))

                HoloHairlineDivider()
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private func conditionChip(_ dimension: AnalysisFilterDimension) -> some View {
        activeConditionChip(
            label: chipLabel(for: dimension),
            identifier: "analysis.globalFilter.\(dimension.rawValue)",
            onTap: onTapEdit,
            onRemove: {
                withAnimation(HoloAnimation.quick) {
                    switch dimension {
                    case .project: state.clearProjectFilter()
                    case .object: state.clearObjectFilter()
                    case .tag: state.clearTagFilter()
                    }
                }
            }
        )
    }

    private func chipLabel(for dimension: AnalysisFilterDimension) -> String {
        let filter = state.globalFilter
        switch dimension {
        case .project:
            let projectFilter = filter.projectFilter
            let prefix = projectFilter.mode == .exclude
                ? String(localized: "排除项目")
                : String(localized: "仅看项目")
            let nameById = Dictionary(
                state.availableFinanceProjects.renderable.map { ($0.id, $0.name) },
                uniquingKeysWith: { first, _ in first }
            )
            let orderedNames = state.availableFinanceProjects.renderable
                .filter { projectFilter.projectIds.contains($0.id) }
                .map { $0.name }
            let names = orderedNames.isEmpty
                ? projectFilter.projectIds.compactMap { nameById[$0] }
                : orderedNames
            return conditionText(prefix: prefix, names: names, fallbackCount: projectFilter.projectIds.count)
        case .object:
            return tagConditionText(
                filter.objectFilter,
                includePrefix: String(localized: "仅看对象"),
                excludePrefix: String(localized: "排除对象")
            )
        case .tag:
            return tagConditionText(
                filter.tagFilter,
                includePrefix: String(localized: "仅看标签"),
                excludePrefix: String(localized: "排除标签")
            )
        }
    }

    /// 「仅看对象：妈妈」「排除标签：出差、旅行」；目录顺序在前，目录里已不存在的名字排在后面
    private func tagConditionText(_ filter: TagScopeFilter, includePrefix: String, excludePrefix: String) -> String {
        let catalogNames = FinanceTagRepository.shared.allActiveTags.map(\.name)
        let names = catalogNames.filter { filter.names.contains($0) } + filter.names.subtracting(catalogNames).sorted()
        return conditionText(
            prefix: filter.mode == .exclude ? excludePrefix : includePrefix,
            names: names,
            fallbackCount: names.count
        )
    }

    /// 「前缀：名称」；超过 2 个收成「N 个」，一个名字都对不上时按数量显示
    private func conditionText(prefix: String, names: [String], fallbackCount: Int) -> String {
        let text: String
        if names.isEmpty || names.count > 2 {
            let count = names.isEmpty ? fallbackCount : names.count
            text = String(localized: "\(count) 个")
        } else {
            text = names.joined(separator: "、")
        }
        return "\(prefix)：\(text)"
    }

    private func activeConditionChip(
        label: String,
        identifier: String,
        onTap: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 5) {
            Button(action: onTap) {
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.holoPrimary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("analysis.globalFilter.chip.\(identifier)")

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(.holoPrimary)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.holoPrimary.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "移除此筛选条件"))
            .accessibilityIdentifier("analysis.globalFilter.remove.\(identifier)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(Color.holoToolSurface)
                .overlay(
                    Capsule().strokeBorder(Color.holoPrimary.opacity(0.34), lineWidth: 0.5)
                )
        )
    }
}

// MARK: - 底部筛选抽屉

struct FinanceAnalysisFilterSheet: View {
    @ObservedObject var state: FinanceAnalysisState
    @Environment(\.dismiss) private var dismiss

    @State private var draft: FinanceAnalysisFilter
    /// 各标签的本期净支出（统计口径，不受当前筛选影响）：胶囊的排序与金额都读它，弹层出现时取一次
    @State private var periodExpenseByTag: [String: Decimal] = [:]

    init(state: FinanceAnalysisState) {
        self.state = state
        self._draft = State(initialValue: state.globalFilter)
    }

    /// 「对象」「标签」两个条件：同一种点选胶囊结构，只是候选名单不同
    private enum AnalysisTagDimension: String {
        case object
        case tag

        var title: String {
            switch self {
            case .object: return String(localized: "对象")
            case .tag: return String(localized: "标签")
            }
        }

        /// 说明文案随「仅看 / 排除」切换
        func description(for mode: ProjectFilterMode) -> String {
            switch (self, mode) {
            case (.object, .include): return String(localized: "只统计标了这些对象的账")
            case (.object, .exclude): return String(localized: "把标了这些对象的账排除，看其余的花费")
            case (.tag, .include): return String(localized: "只统计带了这些标签的账")
            case (.tag, .exclude): return String(localized: "把带这些标签的账排除，看其余的花费")
            }
        }
    }

    private var projects: [FinanceProject] {
        state.availableFinanceProjects.renderable
    }

    private var periodExpenseByProjectId: [UUID: Decimal] {
        Dictionary(
            state.allPeriodProjectAggregations.map { ($0.project.id, $0.expense) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private var allProjectsSelected: Bool {
        !projects.isEmpty && projects.allSatisfy { draft.projectFilter.projectIds.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader
            HoloHairlineDivider()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    projectFilterSection
                        .padding(.top, 16)
                        .padding(.bottom, 14)
                    HoloHairlineDivider()
                    tagFilterSection(.object)
                        .padding(.vertical, 14)
                    HoloHairlineDivider()
                    tagFilterSection(.tag)
                        .padding(.top, 14)
                        .padding(.bottom, 8)
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.bottom, 20)
            }

            HoloHairlineDivider()
            sheetFooter
        }
        .background(Color.holoToolBackground)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .task { await loadPeriodTagExpenses() }
    }

    // MARK: - 头部

    private var sheetHeader: some View {
        HStack {
            Text(String(localized: "筛选条件"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.holoToolText)
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.holoToolInset))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "关闭"))
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    // MARK: - 维度 1：项目筛选

    private var projectFilterSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Text(String(localized: "项目"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.holoToolText)
                Spacer()
                modeSegmentedControl(mode: $draft.projectFilter.mode)
            }

            HStack(alignment: .center, spacing: 8) {
                Text(projectModeDescription)
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if !projects.isEmpty {
                    Button {
                        toggleSelectAllProjects()
                    } label: {
                        Text(allProjectsSelected ? String(localized: "清空") : String(localized: "全选"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }

            if projects.isEmpty {
                Text(String(localized: "还没有创建项目，记账时可将消费挂到项目上。"))
                    .font(.custom("HoloNoteSerif-Regular", size: 14))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.vertical, 20)
            } else {
                VStack(spacing: 0) {
                    HoloHairlineDivider()
                    ForEach(projects.renderable, id: \.id) { project in
                        projectCheckRow(project)
                        HoloHairlineDivider()
                    }
                }
            }
        }
    }

    // MARK: - 维度 2 / 3：对象、标签筛选（点选胶囊）

    private func tagFilterSection(_ dimension: AnalysisTagDimension) -> some View {
        let items = tagCandidates(for: dimension)
        let filter = tagFilter(for: dimension)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Text(dimension.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.holoToolText)
                Spacer()
                modeSegmentedControl(mode: tagModeBinding(for: dimension))
            }

            HStack(alignment: .center, spacing: 8) {
                Text(dimension.description(for: filter.mode))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if !items.isEmpty {
                    Button {
                        toggleSelectAllTags(items, for: dimension)
                    } label: {
                        Text(items.allSatisfy { filter.names.contains($0.name) }
                             ? String(localized: "清空")
                             : String(localized: "全选"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }

            if items.isEmpty {
                Text(String(localized: "还没有标签，记一笔时可以添加"))
                    .font(.custom("HoloNoteSerif-Regular", size: 14))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.vertical, 20)
            } else {
                FinanceTagFlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(items) { item in
                        FinanceTagChip(
                            title: item.name,
                            isObject: dimension == .object,
                            isSelected: filter.names.contains(item.name),
                            amountText: Self.chipAmountText(periodExpenseByTag[item.name] ?? 0)
                        ) {
                            toggleTag(item.name, for: dimension)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("analysis.globalFilter.section.\(dimension.rawValue)")
    }

    /// 候选胶囊：未归档标签按是否对象组分两段，本期金额从多到少排（同额按目录顺序）
    private func tagCandidates(for dimension: AnalysisTagDimension) -> [FinanceTagItem] {
        let repository = FinanceTagRepository.shared
        let wantsObject = dimension == .object
        let ranked: [(order: Int, item: FinanceTagItem, expense: Decimal)] = repository.allActiveTags.enumerated().compactMap { index, item in
            guard repository.isObjectTagName(item.name) == wantsObject else { return nil }
            return (order: index, item: item, expense: periodExpenseByTag[item.name] ?? 0)
        }
        return ranked
            .sorted { lhs, rhs in
                if lhs.expense != rhs.expense { return lhs.expense > rhs.expense }
                return lhs.order < rhs.order
            }
            .map(\.item)
    }

    /// 胶囊里的本期金额：「¥4,893」（去尾零；退款冲过头也不显示负数）
    private static func chipAmountText(_ amount: Decimal) -> String {
        NumberFormatter.currencyTrimmed.string(from: max(0, amount) as NSDecimalNumber) ?? "¥0"
    }

    /// 弹层出现时取一次：本期（统计口径，不带任何筛选）各标签的净支出
    private func loadPeriodTagExpenses() async {
        let (start, end) = state.currentDateRange
        let transactions = (try? await FinanceRepository.shared.getStatisticsTransactions(from: start, to: end)) ?? []
        var byTag: [String: Decimal] = [:]
        for transaction in transactions where transaction.statisticsType == .expense {
            for name in Set(transaction.tags ?? []) {
                byTag[name, default: 0] += transaction.statisticsAmount
            }
        }
        periodExpenseByTag = byTag
    }

    // MARK: - 共用零件

    /// 「仅看所选 / 排除所选」分段；selection 绑定到某个条件的 mode
    private func modeSegmentedControl(mode: Binding<ProjectFilterMode>) -> some View {
        HStack(spacing: 2) {
            modeSegment(title: String(localized: "仅看所选"), mode: .include, selection: mode)
            modeSegment(title: String(localized: "排除所选"), mode: .exclude, selection: mode)
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.holoToolInset)
        )
    }

    private func modeSegment(title: String, mode: ProjectFilterMode, selection: Binding<ProjectFilterMode>) -> some View {
        let isSelected = selection.wrappedValue == mode
        return Button {
            withAnimation(HoloAnimation.quick) {
                selection.wrappedValue = mode
            }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? Color.holoToolSurface : Color.clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isSelected ? Color.holoToolBorder : Color.clear, lineWidth: 0.5)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private var projectModeDescription: String {
        switch draft.projectFilter.mode {
        case .exclude:
            return String(localized: "勾选的项目将从所有统计中排除，保留其余消费")
        case .include:
            return String(localized: "仅统计勾选项目内的消费，不含未挂项目的日常消费")
        }
    }

    private func projectCheckRow(_ project: FinanceProject) -> some View {
        let isChecked = draft.projectFilter.projectIds.contains(project.id)
        let spent = periodExpenseByProjectId[project.id] ?? 0
        return Button {
            toggleProject(project.id)
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isChecked ? Color.holoPrimary : Color.holoToolSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    isChecked ? Color.holoPrimary : Color.holoToolBorder,
                                    lineWidth: isChecked ? 0 : 1.5
                                )
                        )
                        .frame(width: 20, height: 20)

                    if isChecked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.holoToolOnAction)
                    }
                }

                Text(project.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text(spent > 0
                     ? NumberFormatter.compactCurrency(spent)
                     : String(localized: "本期 ¥0.00"))
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .foregroundColor(spent > 0 ? .holoToolTextSecondary : .holoToolTextSecondary.opacity(0.6))
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 底部操作栏

    private var sheetFooter: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(HoloAnimation.quick) {
                    draft.reset()
                }
            } label: {
                Text(String(localized: "重置"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.holoToolText)
                    .frame(width: 96, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.holoToolSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                            )
                    )
            }
            .buttonStyle(.plain)

            Button {
                state.applyGlobalFilter(draft)
                dismiss()
            } label: {
                Text(String(localized: "应用"))
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(.holoToolOnAction)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.holoToolAction)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("analysis.globalFilter.apply")
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .background(Color.holoToolBackground)
    }

    // MARK: - 草稿操作

    private func toggleProject(_ id: UUID) {
        if draft.projectFilter.projectIds.contains(id) {
            draft.projectFilter.projectIds.remove(id)
        } else {
            draft.projectFilter.projectIds.insert(id)
        }
    }

    private func toggleSelectAllProjects() {
        if allProjectsSelected {
            draft.projectFilter.projectIds = []
        } else {
            draft.projectFilter.projectIds = Set(projects.map(\.id))
        }
    }

    private func tagFilter(for dimension: AnalysisTagDimension) -> TagScopeFilter {
        dimension == .object ? draft.objectFilter : draft.tagFilter
    }

    private func setTagFilter(_ filter: TagScopeFilter, for dimension: AnalysisTagDimension) {
        if dimension == .object {
            draft.objectFilter = filter
        } else {
            draft.tagFilter = filter
        }
    }

    private func tagModeBinding(for dimension: AnalysisTagDimension) -> Binding<ProjectFilterMode> {
        Binding(
            get: { tagFilter(for: dimension).mode },
            set: { mode in
                var filter = tagFilter(for: dimension)
                filter.mode = mode
                setTagFilter(filter, for: dimension)
            }
        )
    }

    private func toggleTag(_ name: String, for dimension: AnalysisTagDimension) {
        var filter = tagFilter(for: dimension)
        if filter.names.contains(name) {
            filter.names.remove(name)
        } else {
            filter.names.insert(name)
        }
        setTagFilter(filter, for: dimension)
    }

    private func toggleSelectAllTags(_ items: [FinanceTagItem], for dimension: AnalysisTagDimension) {
        var filter = tagFilter(for: dimension)
        if items.allSatisfy({ filter.names.contains($0.name) }) {
            filter.names = []
        } else {
            filter.names = Set(items.map(\.name))
        }
        setTagFilter(filter, for: dimension)
    }
}
