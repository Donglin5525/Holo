//
//  ReceiptBookkeepingMemoryCategoryViews.swift
//  Holo
//
//  「AI 记账记忆 · 分类映射」高密度可筛选纸本子视图（iOS + Mac 共享）。
//  1:1 落实 V2 高密度重构原型（对齐 FinanceTagManagementView 纸本规范）：
//  - 默认无卡：holoToolBackground 纸底 + 0.5pt holoToolBorder 细线 + 20pt 左右边距；
//  - 横向大类筛选条：全部 / 包含规则 / 各一级分类按规则数降序排列；
//  - 默认折叠：包含规则优先置顶展开，其余大类默认收起，搜索或单类筛选自动展开命中组；
//  - 行内减噪：组头写一级分类，精确行右侧只显示二级分类，点击整行编辑、长按快捷删除。
//

import SwiftUI

enum BookkeepingCategoryGroupKey {
    static let patternRules = "__pattern_rules__"
}

enum BookkeepingCategoryFilter: Hashable {
    case all
    case patternRules
    case primaryCategory(String)
}

struct BookkeepingCategoryGroup: Identifiable {
    let primary: String
    let entries: [CategoryLearnedMapping.LearnedMappingEntry]
    var id: String { primary }
}

// MARK: - 横向分类筛选胶囊条

struct BookkeepingCategoryFilterBar: View {
    let totalCount: Int
    let patternCount: Int
    let primaryCounts: [(name: String, count: Int)]
    @Binding var selectedFilter: BookkeepingCategoryFilter
    let onSelectPrimary: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                filterChip(
                    label: String(localized: "全部"),
                    count: totalCount,
                    isSelected: selectedFilter == .all
                ) {
                    selectedFilter = .all
                }

                if patternCount > 0 {
                    filterChip(
                        label: String(localized: "包含规则"),
                        count: patternCount,
                        isSelected: selectedFilter == .patternRules
                    ) {
                        selectedFilter = .patternRules
                    }
                }

                ForEach(primaryCounts, id: \.name) { item in
                    filterChip(
                        label: item.name,
                        count: item.count,
                        isSelected: selectedFilter == .primaryCategory(item.name)
                    ) {
                        selectedFilter = .primaryCategory(item.name)
                        onSelectPrimary(item.name)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 11)
        }
    }

    private func filterChip(
        label: String,
        count: Int,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                Text("\(count)")
                    .font(.system(size: 11.5))
                    .opacity(isSelected ? 0.8 : 0.72)
                    .monospacedDigit()
            }
            .foregroundColor(isSelected ? .holoToolBackground : .holoToolTextSecondary)
            .padding(.horizontal, 11)
            .frame(height: 29)
            .background(isSelected ? Color.holoToolText : Color.clear)
            .clipShape(Capsule())
            .overlay {
                if !isSelected {
                    Capsule()
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 分类映射无卡纸本主体

struct BookkeepingCategoryTabContent: View {
    let totalCount: Int
    let patternCount: Int
    let filteredPatternRules: [CategoryLearnedMapping.InductionRule]
    let groupedExactEntries: [BookkeepingCategoryGroup]
    let selectedFilter: BookkeepingCategoryFilter
    let searchQuery: String
    @Binding var expandedGroups: Set<String>
    let isRebuilding: Bool
    let bottomBarInset: CGFloat

    let onResetFilterAndSearch: () -> Void
    let onAddNew: () -> Void
    let onRebuild: () -> Void
    let onEditPattern: (CategoryLearnedMapping.InductionRule) -> Void
    let onDeletePattern: (CategoryLearnedMapping.InductionRule) -> Void
    let onEditExact: (CategoryLearnedMapping.LearnedMappingEntry) -> Void
    let onDeleteExact: (CategoryLearnedMapping.LearnedMappingEntry) -> Void
    let onRequestClearAll: () -> Void

    private var hasActiveFilterOrSearch: Bool {
        !searchQuery.isEmpty || selectedFilter != .all
    }

    private var totalHitCount: Int {
        filteredPatternRules.count + groupedExactEntries.reduce(0) { $0 + $1.entries.count }
    }

    private var scopeLabel: String {
        switch selectedFilter {
        case .all: return String(localized: "全部")
        case .patternRules: return String(localized: "包含规则")
        case .primaryCategory(let name): return name
        }
    }

    private var summaryFooterText: String {
        if patternCount == 0 {
            return String(localized: "共 \(totalCount) 条分类映射 · 已随 iCloud 同步；清空不影响同款商品。")
        }
        return String(localized: "共 \(totalCount) 条分类映射（含 \(patternCount) 条包含匹配） · 已随 iCloud 同步；清空不影响同款商品。")
    }

    var body: some View {
        if totalCount == 0 {
            emptyStateView
        } else if totalHitCount == 0 {
            noResultView
        } else {
            categoryScrollBody
        }
    }

    private var categoryScrollBody: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if hasActiveFilterOrSearch {
                    hitSummaryBar
                }

                if !filteredPatternRules.isEmpty {
                    patternSection
                }

                ForEach(groupedExactEntries) { group in
                    exactGroupSection(group)
                }

                footerOperations
            }
            .padding(.horizontal, 20)
            .padding(.bottom, bottomBarInset + 32)
        }
        .background(Color.holoToolBackground)
    }

    private var hitSummaryBar: some View {
        HStack {
            Group {
                if !searchQuery.isEmpty {
                    Text(String(localized: "搜索「\(searchQuery)」· 共 \(totalHitCount) 条"))
                } else {
                    Text(String(localized: "筛选「\(scopeLabel)」· 共 \(totalHitCount) 条"))
                }
            }
            .font(.system(size: 12))
            .foregroundColor(.holoToolTextSecondary)
            .monospacedDigit()

            Spacer()

            Button(action: onResetFilterAndSearch) {
                Text(String(localized: "重置"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .underline()
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 12)
    }

    private var patternSection: some View {
        let isOpen = hasActiveFilterOrSearch || expandedGroups.contains(BookkeepingCategoryGroupKey.patternRules)
        return VStack(alignment: .leading, spacing: 0) {
            groupHeader(
                title: String(localized: "包含 / 模糊匹配规则"),
                count: filteredPatternRules.count,
                isOpen: isOpen
            ) {
                toggleGroup(BookkeepingCategoryGroupKey.patternRules)
            }

            if isOpen {
                ForEach(filteredPatternRules) { rule in
                    patternRuleRow(rule)
                }

                Text(String(localized: "交易名称命中关键词时优先自动归类；点击进入编辑或长按删除。"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.top, 8)
            }
        }
        .padding(.top, 16)
    }

    private func exactGroupSection(_ group: BookkeepingCategoryGroup) -> some View {
        let isOpen = hasActiveFilterOrSearch || expandedGroups.contains(group.primary)
        return VStack(alignment: .leading, spacing: 0) {
            groupHeader(
                title: group.primary,
                count: group.entries.count,
                isOpen: isOpen
            ) {
                toggleGroup(group.primary)
            }

            if isOpen {
                ForEach(group.entries) { entry in
                    exactEntryRow(entry)
                }
            }
        }
        .padding(.top, 16)
    }

    private func groupHeader(
        title: String,
        count: Int,
        isOpen: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.holoToolText)
                    Text(String(localized: "\(count) 条"))
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                        .monospacedDigit()
                }

                Spacer()

                HStack(spacing: 4) {
                    Text(isOpen ? String(localized: "收起") : String(localized: "展开"))
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, minHeight: 36)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(height: 0.5)
            }
        }
        .buttonStyle(.plain)
    }

    private func patternRuleRow(_ rule: CategoryLearnedMapping.InductionRule) -> some View {
        Button {
            onEditPattern(rule)
        } label: {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Text(rule.matchType.displayName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.holoToolInset)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                    Text(rule.pattern)
                        .font(.system(size: 15))
                        .foregroundColor(.holoToolText)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Text("\(rule.targetPrimary) · \(rule.targetSub)")
                        .font(.system(size: 13))
                        .foregroundColor(.holoToolTextSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11))
                        .foregroundColor(.holoToolTextSecondary.opacity(0.6))
                }
            }
            .padding(.vertical, 10)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(height: 0.5)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(String(localized: "编辑")) { onEditPattern(rule) }
            Button(String(localized: "删除"), role: .destructive) { onDeletePattern(rule) }
        }
    }

    private func exactEntryRow(_ entry: CategoryLearnedMapping.LearnedMappingEntry) -> some View {
        Button {
            onEditExact(entry)
        } label: {
            HStack(spacing: 10) {
                Text(displayCandidate(entry))
                    .font(.system(size: 15))
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Text(entry.targetSub.isEmpty ? entry.targetPrimary : entry.targetSub)
                        .font(.system(size: 13))
                        .foregroundColor(.holoToolTextSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11))
                        .foregroundColor(.holoToolTextSecondary.opacity(0.6))
                }
            }
            .padding(.vertical, 10)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(height: 0.5)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(String(localized: "编辑")) { onEditExact(entry) }
            Button(String(localized: "删除"), role: .destructive) { onDeleteExact(entry) }
        }
    }

    private var footerOperations: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)

            if isRebuilding {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(String(localized: "正在扫描交易记录…"))
                        .font(.system(size: 15))
                        .foregroundColor(.holoToolTextSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            } else {
                Button(action: onRebuild) {
                    Text(String(localized: "从交易记录重建记忆"))
                        .font(.system(size: 15))
                        .foregroundColor(.holoToolText)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)

            Button(action: onRequestClearAll) {
                Text(String(localized: "仅清空分类映射"))
                    .font(.system(size: 15))
                    .foregroundColor(.holoToolError)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)

            Text(summaryFooterText)
                .font(.system(size: 12))
                .foregroundColor(.holoToolTextSecondary)
                .padding(.top, 11)
        }
        .padding(.top, 24)
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Spacer()

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 38, height: 1)
                .padding(.bottom, 4)

            Text(String(localized: "暂无分类记忆"))
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(.holoToolText)

            Text(String(localized: "纠正 AI 分类或重复手动记账时会自动沉淀，也可手动添加匹配规则。"))
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .frame(maxWidth: 268)

            VStack(spacing: 4) {
                Button(String(localized: "添加分类规则"), action: onAddNew)
                    .buttonStyle(.holoPrimary)

                Button(String(localized: "从交易记录重建"), action: onRebuild)
                    .buttonStyle(.holoGhostInk)
                    .disabled(isRebuilding)
            }
            .padding(.top, 8)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, bottomBarInset)
        .background(Color.holoToolBackground)
    }

    private var noResultView: some View {
        VStack(spacing: 12) {
            Spacer()

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 38, height: 1)
                .padding(.bottom, 4)

            Text(String(localized: "未找到匹配的分类规则"))
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(.holoToolText)

            Text(String(localized: "试试清空搜索词或切换上方分类筛选。"))
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)

            Button(String(localized: "重置筛选"), action: onResetFilterAndSearch)
                .buttonStyle(.holoGhostInk)
                .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, bottomBarInset)
        .background(Color.holoToolBackground)
    }

    private func toggleGroup(_ key: String) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if expandedGroups.contains(key) {
                expandedGroups.remove(key)
            } else {
                expandedGroups.insert(key)
            }
        }
    }

    private func displayCandidate(_ entry: CategoryLearnedMapping.LearnedMappingEntry) -> String {
        if entry.primaryCategory.isEmpty {
            return entry.candidate
        }
        return "\(entry.primaryCategory) / \(entry.candidate)"
    }
}
