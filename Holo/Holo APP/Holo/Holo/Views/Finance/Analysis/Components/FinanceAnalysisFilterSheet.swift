//
//  FinanceAnalysisFilterSheet.swift
//  Holo
//
//  统计页全局筛选组件：
//  - FinanceAnalysisFilterButton：顶部栏右上角全局筛选入口（带已激活条件角标）
//  - FinanceAnalysisActiveFilterBar：页签栏下方防遗忘状态条（展示生效胶囊与一键清空）
//  - FinanceAnalysisFilterSheet：按维度分块的可扩展底部筛选抽屉（首期支持项目仅看/排除多选）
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

    var body: some View {
        if state.globalFilter.isActive {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            if !state.globalFilter.projectFilter.isEmpty {
                                activeConditionChip(
                                    label: projectChipLabel,
                                    onTap: onTapEdit,
                                    onRemove: {
                                        withAnimation(HoloAnimation.quick) {
                                            state.clearProjectFilter()
                                        }
                                    }
                                )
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

    private var projectChipLabel: String {
        let filter = state.globalFilter.projectFilter
        let prefix = filter.mode == .exclude
            ? String(localized: "排除项目")
            : String(localized: "仅看项目")
        let nameById = Dictionary(
            state.availableFinanceProjects.renderable.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        let orderedNames = state.availableFinanceProjects.renderable
            .filter { filter.projectIds.contains($0.id) }
            .map { $0.name }
        let names = orderedNames.isEmpty
            ? filter.projectIds.compactMap { nameById[$0] }
            : orderedNames

        if names.isEmpty {
            return "\(prefix)：\(filter.projectIds.count) 个"
        } else if names.count <= 2 {
            return "\(prefix)：\(names.joined(separator: "、"))"
        } else {
            return "\(prefix)：\(names.count) 个"
        }
    }

    private func activeConditionChip(
        label: String,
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

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(.holoPrimary)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.holoPrimary.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "移除此筛选条件"))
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

    init(state: FinanceAnalysisState) {
        self.state = state
        self._draft = State(initialValue: state.globalFilter)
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
                VStack(alignment: .leading, spacing: 22) {
                    projectFilterSection
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 16)
                .padding(.bottom, 20)
            }

            HoloHairlineDivider()
            sheetFooter
        }
        .background(Color.holoToolBackground)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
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
                modeSegmentedControl
            }

            HStack(alignment: .center, spacing: 8) {
                Text(modeDescription)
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

    private var modeSegmentedControl: some View {
        HStack(spacing: 2) {
            modeSegment(title: String(localized: "仅看所选"), mode: .include)
            modeSegment(title: String(localized: "排除所选"), mode: .exclude)
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.holoToolInset)
        )
    }

    private func modeSegment(title: String, mode: ProjectFilterMode) -> some View {
        let isSelected = draft.projectFilter.mode == mode
        return Button {
            withAnimation(HoloAnimation.quick) {
                draft.projectFilter.mode = mode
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

    private var modeDescription: String {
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
}
