//
//  CategoryLearnedMappingView.swift
//  Holo
//
//  AI 记账记忆（V2 高密度可筛选纸本重构版，iOS + Mac 共享）
//  1:1 落实 V2 高密度重构原型（对齐 FinanceTagManagementView 纸本规范）：
//  - 顶部固定控制坞：双段切换 + 常驻页内搜索框（彻底告别易被吞掉的系统 .searchable）+ 横向分类筛选条；
//  - 两页签 100% 统一无卡纸底（holoToolBackground + 0.5pt holoToolBorder 细线）；
//  - 大几十条分类映射按一级分类分组默认折叠（包含规则置顶展开，搜索或筛选自动展开命中组）；
//  - 编辑抽屉内支持直接删除单条规则；全部删除/清空/有草稿放弃统一走底锚定确认浮层。
//

import SwiftUI

enum BookkeepingMemoryTab: String, CaseIterable, Identifiable {
    case category
    case alias

    var id: String { rawValue }
}

private enum BookkeepingMemoryLayout {
    static let bottomCardPresentation: HoloBottomSheetPresentation = {
        #if os(macOS)
        return .overlay
        #else
        return .sheet
        #endif
    }()
}

struct CategoryLearnedMappingView: View {

    private let initialTab: BookkeepingMemoryTab
    var bottomBarInset: CGFloat = 0

    @State private var activeTab: BookkeepingMemoryTab
    @State private var mappings: [CategoryLearnedMapping.LearnedMappingEntry] = []
    @State private var patternRules: [CategoryLearnedMapping.InductionRule] = []
    @State private var aliasGroups: [ReceiptItemAliasGroup] = []
    @State private var searchText = ""

    /// 分类筛选与分组折叠状态
    @State private var selectedCategoryFilter: BookkeepingCategoryFilter = .all
    @State private var expandedCategoryGroups: Set<String> = [BookkeepingCategoryGroupKey.patternRules]

    @State private var showClearCategoryConfirmation = false
    @State private var showClearAliasConfirmation = false
    @State private var showRebuildConfirmation = false
    @State private var isRebuilding = false
    @State private var rebuildResult: Int?
    @State private var showRebuildResult = false

    /// 待删除的精确分类记忆
    @State private var pendingDeleteEntry: CategoryLearnedMapping.LearnedMappingEntry?
    @State private var showDeleteEntryConfirm = false
    /// 待删除的包含模式规则
    @State private var pendingDeleteRule: CategoryLearnedMapping.InductionRule?
    @State private var showDeleteRuleConfirm = false
    /// 待移除的单条同款商品别名
    @State private var pendingDeleteAlias: ReceiptItemAliasEntry?
    @State private var showDeleteAliasConfirm = false

    /// 统一新建 / 编辑抽屉目标
    @State private var editorTarget: MemoryEditorTarget?

    init(initialTab: BookkeepingMemoryTab = .category, bottomBarInset: CGFloat = 0) {
        self.initialTab = initialTab
        self.bottomBarInset = bottomBarInset
        _activeTab = State(initialValue: initialTab)
    }

    private var categoryTotalCount: Int {
        mappings.count + patternRules.count
    }

    private var totalAliasCount: Int {
        aliasGroups.reduce(0) { $0 + $1.entries.count }
    }

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 各目标一级分类条数统计（按规则数降序排列）
    private var primaryCategoryCounts: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for entry in mappings {
            let key = entry.targetPrimary.isEmpty ? String(localized: "未分类") : entry.targetPrimary
            counts[key, default: 0] += 1
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    private var filteredPatternRules: [CategoryLearnedMapping.InductionRule] {
        guard selectedCategoryFilter == .all || selectedCategoryFilter == .patternRules else {
            return []
        }
        guard !normalizedQuery.isEmpty else { return patternRules }
        return patternRules.filter { rule in
            rule.pattern.lowercased().contains(normalizedQuery)
                || rule.targetPrimary.lowercased().contains(normalizedQuery)
                || rule.targetSub.lowercased().contains(normalizedQuery)
                || rule.matchType.displayName.lowercased().contains(normalizedQuery)
        }
    }

    private var groupedExactEntries: [BookkeepingCategoryGroup] {
        guard selectedCategoryFilter != .patternRules else { return [] }

        var byPrimary: [String: [CategoryLearnedMapping.LearnedMappingEntry]] = [:]
        for entry in mappings {
            let primaryKey = entry.targetPrimary.isEmpty ? String(localized: "未分类") : entry.targetPrimary
            if case .primaryCategory(let filterName) = selectedCategoryFilter, primaryKey != filterName {
                continue
            }
            if !normalizedQuery.isEmpty {
                let hit = entry.candidate.lowercased().contains(normalizedQuery)
                    || entry.targetPrimary.lowercased().contains(normalizedQuery)
                    || entry.targetSub.lowercased().contains(normalizedQuery)
                    || entry.primaryCategory.lowercased().contains(normalizedQuery)
                guard hit else { continue }
            }
            byPrimary[primaryKey, default: []].append(entry)
        }

        return byPrimary
            .map { BookkeepingCategoryGroup(primary: $0.key, entries: $0.value) }
            .sorted { lhs, rhs in
                if lhs.entries.count != rhs.entries.count { return lhs.entries.count > rhs.entries.count }
                return lhs.primary.localizedCompare(rhs.primary) == .orderedAscending
            }
    }

    private var filteredAliasGroups: [ReceiptItemAliasGroup] {
        guard !normalizedQuery.isEmpty else { return aliasGroups }
        return aliasGroups.compactMap { group in
            if group.canonicalName.lowercased().contains(normalizedQuery) {
                return group
            }
            let hits = group.entries.filter {
                $0.displaySource.lowercased().contains(normalizedQuery)
            }
            guard !hits.isEmpty else { return nil }
            return ReceiptItemAliasGroup(canonicalName: group.canonicalName, entries: hits)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topControlDock

            Group {
                if activeTab == .category {
                    BookkeepingCategoryTabContent(
                        totalCount: categoryTotalCount,
                        patternCount: patternRules.count,
                        filteredPatternRules: filteredPatternRules,
                        groupedExactEntries: groupedExactEntries,
                        selectedFilter: selectedCategoryFilter,
                        searchQuery: searchText.trimmingCharacters(in: .whitespacesAndNewlines),
                        expandedGroups: $expandedCategoryGroups,
                        isRebuilding: isRebuilding,
                        bottomBarInset: bottomBarInset,
                        onResetFilterAndSearch: resetFilterAndSearch,
                        onAddNew: { editorTarget = .createUnified(defaultMode: .category) },
                        onRebuild: { showRebuildConfirmation = true },
                        onEditPattern: { rule in editorTarget = .editPattern(rule) },
                        onDeletePattern: { rule in
                            pendingDeleteRule = rule
                            showDeleteRuleConfirm = true
                        },
                        onEditExact: { entry in editorTarget = .editExact(entry) },
                        onDeleteExact: { entry in
                            pendingDeleteEntry = entry
                            showDeleteEntryConfirm = true
                        },
                        onRequestClearAll: { showClearCategoryConfirmation = true }
                    )
                } else {
                    ReceiptItemAliasTabContent(
                        groups: filteredAliasGroups,
                        totalGroupCount: aliasGroups.count,
                        totalAliasCount: totalAliasCount,
                        hasSearchQuery: !normalizedQuery.isEmpty,
                        bottomBarInset: bottomBarInset,
                        onAddNew: { editorTarget = .createUnified(defaultMode: .alias) },
                        onAddAliasToGroup: { canonical in editorTarget = .addAliasToGroup(canonicalName: canonical) },
                        onRequestRemoveEntry: { entry in
                            pendingDeleteAlias = entry
                            showDeleteAliasConfirm = true
                        },
                        onRequestClearAll: { showClearAliasConfirmation = true }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle(String(localized: "AI 记账记忆"))
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        .holoMacSubpage(String(localized: "AI 记账记忆")) {
            HoloMacHeaderIconButton(
                systemName: "plus",
                title: String(localized: "新建记忆")
            ) {
                editorTarget = .createUnified(defaultMode: activeTab)
            }
        }
        #else
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editorTarget = .createUnified(defaultMode: activeTab)
                } label: {
                    Image(systemName: "plus")
                        .foregroundColor(.holoToolAction)
                }
                .accessibilityLabel(String(localized: "新建记忆"))
            }
        }
        #endif
        .onAppear { reload() }
        .sheet(item: $editorTarget, onDismiss: { reload() }) { target in
            BookkeepingMemoryEditorSheet(target: target) { savedTab in
                activeTab = savedTab
                reload()
            }
        }
        .holoBottomConfirm(
            isPresented: $showRebuildConfirmation,
            title: String(localized: "从交易记录重建记忆？"),
            message: String(localized: "将扫描历史 AI 记账及重复出现的手动商户习惯，自动补齐分类记忆。已存在的规则不会被覆盖。"),
            confirmTitle: String(localized: "开始重建"),
            confirmRole: .normal,
            presentation: BookkeepingMemoryLayout.bottomCardPresentation
        ) {
            rebuildFromTransactions()
        }
        .holoBottomConfirm(
            isPresented: $showDeleteEntryConfirm,
            title: String(localized: "删除这条精确记忆？"),
            message: String(localized: "删除后，同类交易将不再自动套用这条分类规则。"),
            confirmTitle: String(localized: "删除"),
            presentation: BookkeepingMemoryLayout.bottomCardPresentation,
            onCancel: { pendingDeleteEntry = nil }
        ) {
            if let entry = pendingDeleteEntry {
                pendingDeleteEntry = nil
                CategoryLearnedMapping.removeByKey(entry.id)
                reload()
            }
        }
        .holoBottomConfirm(
            isPresented: $showDeleteRuleConfirm,
            title: String(localized: "删除这条包含规则？"),
            message: String(localized: "删除后，包含该关键词的交易将不再自动套用这条规则。"),
            confirmTitle: String(localized: "删除"),
            presentation: BookkeepingMemoryLayout.bottomCardPresentation,
            onCancel: { pendingDeleteRule = nil }
        ) {
            if let rule = pendingDeleteRule {
                pendingDeleteRule = nil
                CategoryLearnedMapping.removePatternRule(rule)
                reload()
            }
        }
        .holoBottomConfirm(
            isPresented: $showDeleteAliasConfirm,
            title: pendingDeleteAlias.map { String(localized: "移除「\($0.displaySource)」？") } ?? String(localized: "移除这条别名？"),
            message: pendingDeleteAlias.map { String(localized: "移除后，它不再自动合并到「\($0.canonicalName)」，其余别名不受影响。") }
                ?? String(localized: "移除后，该写法不再自动合并统计。"),
            confirmTitle: String(localized: "移除"),
            presentation: BookkeepingMemoryLayout.bottomCardPresentation,
            onCancel: { pendingDeleteAlias = nil }
        ) {
            if let alias = pendingDeleteAlias {
                pendingDeleteAlias = nil
                ReceiptAIUserPreferenceStore.shared.removeAlias(for: alias.displaySource)
                reload()
            }
        }
        .holoBottomConfirm(
            isPresented: $showClearCategoryConfirmation,
            title: String(localized: "仅清空分类映射？"),
            message: String(localized: "只清空分类映射规则（共 \(categoryTotalCount) 条），你的同款商品词条会完整保留。"),
            confirmTitle: String(localized: "清空"),
            presentation: BookkeepingMemoryLayout.bottomCardPresentation
        ) {
            CategoryLearnedMapping.removeAll()
            CategoryLearnedMapping.removeAllInductionRules()
            selectedCategoryFilter = .all
            reload()
        }
        .holoBottomConfirm(
            isPresented: $showClearAliasConfirmation,
            title: String(localized: "仅清空同款商品？"),
            message: String(localized: "只清空全部同款商品词条（共 \(totalAliasCount) 条别名），你的分类映射规则会完整保留。"),
            confirmTitle: String(localized: "清空"),
            presentation: BookkeepingMemoryLayout.bottomCardPresentation
        ) {
            ReceiptAIUserPreferenceStore.shared.removeAllAliases()
            reload()
        }
        .alert(isPresented: $showRebuildResult) {
            Alert(
                title: Text(rebuildResult == 0 ? String(localized: "没有找到可恢复的记忆") : String(localized: "重建完成")),
                message: Text(rebuildResultMessage)
            )
        }
    }

    // MARK: - 顶部固定控制坞（双段切换 + 常驻页内搜索框 + 分类筛选条）

    private var topControlDock: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                tabButton(
                    tab: .category,
                    title: String(localized: "分类映射"),
                    countText: "\(categoryTotalCount)"
                )
                tabButton(
                    tab: .alias,
                    title: String(localized: "同款商品"),
                    countText: aliasGroups.isEmpty ? "0" : String(localized: "\(aliasGroups.count) 组")
                )
            }
            .padding(3)
            .background(Color.holoToolInset)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 10)

            inPageSearchBox
                .padding(.horizontal, 20)
                .padding(.bottom, 10)

            if activeTab == .category && categoryTotalCount > 0 {
                BookkeepingCategoryFilterBar(
                    totalCount: categoryTotalCount,
                    patternCount: patternRules.count,
                    primaryCounts: primaryCategoryCounts,
                    selectedFilter: $selectedCategoryFilter
                ) { primaryName in
                    expandedCategoryGroups.insert(primaryName)
                }
            }

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)
        }
        .background(Color.holoToolBackground)
    }

    private func tabButton(tab: BookkeepingMemoryTab, title: String, countText: String) -> some View {
        let isSelected = (activeTab == tab)
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                activeTab = tab
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)

                Text(countText)
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, minHeight: 32)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.holoToolSurface)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                        }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 常驻页内搜索框（iOS + Mac 共用，彻底摆脱系统 .searchable 被吞的问题）
    private var inPageSearchBox: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)

            TextField(
                activeTab == .category
                    ? String(localized: "搜索商户名、关键词或分类")
                    : String(localized: "搜索标准商品或别名写法"),
                text: $searchText
            )
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .foregroundColor(.holoToolText)
            #if os(iOS)
            .submitLabel(.search)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            #endif

            Button {
                searchText = ""
            } label: {
                Text(String(localized: "清除"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.horizontal, 2)
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(searchText.isEmpty ? 0 : 1)
            .allowsHitTesting(!searchText.isEmpty)
            .disabled(searchText.isEmpty)
            .accessibilityHidden(searchText.isEmpty)
            .accessibilityLabel(String(localized: "清除搜索"))
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
        .background(Color.holoToolInset)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Helpers

    private func resetFilterAndSearch() {
        selectedCategoryFilter = .all
        searchText = ""
    }

    private var rebuildResultMessage: String {
        if let count = rebuildResult, count > 0 {
            return String(localized: "已从历史交易中恢复 \(count) 条分类记忆。")
        }
        return String(localized: "未找到可补充的新记录，现有记忆已是最新。")
    }

    private func rebuildFromTransactions() {
        isRebuilding = true
        Task {
            let count = await CategoryLearnedMapping.rebuildFromTransactions()
            isRebuilding = false
            rebuildResult = count
            showRebuildResult = true
            reload()
        }
    }

    private func reload() {
        mappings = CategoryLearnedMapping.listAll()
        patternRules = CategoryLearnedMapping.listInductionRules()
        aliasGroups = ReceiptAIUserPreferenceStore.shared.groupedAliases()

        // 若当前选中的筛选分类已无任何规则，自动退回「全部」
        switch selectedCategoryFilter {
        case .all:
            break
        case .patternRules:
            if patternRules.isEmpty { selectedCategoryFilter = .all }
        case .primaryCategory(let name):
            let exists = primaryCategoryCounts.contains { $0.name == name }
            if !exists { selectedCategoryFilter = .all }
        }
    }
}

// MARK: - 统一编辑器目标

private enum MemoryEditorTarget: Identifiable {
    case createUnified(defaultMode: BookkeepingMemoryTab)
    case addAliasToGroup(canonicalName: String)
    case editExact(CategoryLearnedMapping.LearnedMappingEntry)
    case editPattern(CategoryLearnedMapping.InductionRule)

    var id: String {
        switch self {
        case .createUnified(let mode): return "create|\(mode.rawValue)"
        case .addAliasToGroup(let name): return "aliasGroup|\(name)"
        case .editExact(let entry): return "exact|\(entry.id)"
        case .editPattern(let rule): return "pattern|\(rule.id)"
        }
    }
}

private enum CategoryRuleMatchMode: String, CaseIterable, Identifiable {
    case contains
    case exact
    case startsWith
    case endsWith

    var id: String { rawValue }

    var title: String {
        switch self {
        case .contains: return String(localized: "包含")
        case .exact: return String(localized: "精确")
        case .startsWith: return String(localized: "开头")
        case .endsWith: return String(localized: "结尾")
        }
    }

    var hint: String {
        switch self {
        case .contains:
            return String(localized: "交易名称只要包含关键词就自动归类，例如「兴悦超市」可匹配「兴悦超市(高新店)」。")
        case .exact:
            return String(localized: "交易名称与关键词完全一致时才自动归类。")
        case .startsWith:
            return String(localized: "交易名称以该关键词开头时自动归类。")
        case .endsWith:
            return String(localized: "交易名称以该关键词结尾时自动归类。")
        }
    }

    var inductionMatchType: CategoryLearnedMapping.MatchType? {
        switch self {
        case .contains: return .contains
        case .startsWith: return .startsWith
        case .endsWith: return .endsWith
        case .exact: return nil
        }
    }
}

// MARK: - 统一新建 / 编辑抽屉（融合方向 C：抽屉内可切换类型 + 编辑态直删）

private struct BookkeepingMemoryEditorSheet: View {

    @Environment(\.dismiss) private var dismiss

    let target: MemoryEditorTarget
    let onSaved: (BookkeepingMemoryTab) -> Void

    @State private var mode: BookkeepingMemoryTab
    @State private var showDiscardConfirm = false
    @State private var showDeleteCurrentConfirm = false

    // 分类规则状态
    @State private var transactionType: TransactionType
    @State private var matchMode: CategoryRuleMatchMode
    @State private var keyword: String
    @State private var selectedPrimary: String
    @State private var selectedSub: String
    @State private var categorySearch = ""
    @State private var categories: [Category] = []

    // 同款商品别名状态
    @State private var canonicalName: String
    @State private var aliasSource: String

    // 初始快照，用于准确判定「空内容 / 无改动直关」
    private let initialKeyword: String
    private let initialPrimary: String
    private let initialSub: String
    private let initialCanonical: String

    init(target: MemoryEditorTarget, onSaved: @escaping (BookkeepingMemoryTab) -> Void) {
        self.target = target
        self.onSaved = onSaved

        switch target {
        case .createUnified(let defaultMode):
            _mode = State(initialValue: defaultMode)
            _transactionType = State(initialValue: .expense)
            _matchMode = State(initialValue: .contains)
            _keyword = State(initialValue: "")
            _selectedPrimary = State(initialValue: "")
            _selectedSub = State(initialValue: "")
            _canonicalName = State(initialValue: "")
            _aliasSource = State(initialValue: "")
            initialKeyword = ""
            initialPrimary = ""
            initialSub = ""
            initialCanonical = ""
        case .addAliasToGroup(let name):
            _mode = State(initialValue: .alias)
            _transactionType = State(initialValue: .expense)
            _matchMode = State(initialValue: .contains)
            _keyword = State(initialValue: "")
            _selectedPrimary = State(initialValue: "")
            _selectedSub = State(initialValue: "")
            _canonicalName = State(initialValue: name)
            _aliasSource = State(initialValue: "")
            initialKeyword = ""
            initialPrimary = ""
            initialSub = ""
            initialCanonical = name
        case .editExact(let entry):
            _mode = State(initialValue: .category)
            _transactionType = State(initialValue: entry.type)
            _matchMode = State(initialValue: .exact)
            _keyword = State(initialValue: entry.candidate)
            _selectedPrimary = State(initialValue: entry.targetPrimary)
            _selectedSub = State(initialValue: entry.targetSub)
            _canonicalName = State(initialValue: "")
            _aliasSource = State(initialValue: "")
            initialKeyword = entry.candidate
            initialPrimary = entry.targetPrimary
            initialSub = entry.targetSub
            initialCanonical = ""
        case .editPattern(let rule):
            let ruleMode: CategoryRuleMatchMode = switch rule.matchType {
            case .contains: .contains
            case .startsWith: .startsWith
            case .endsWith: .endsWith
            }
            _mode = State(initialValue: .category)
            _transactionType = State(initialValue: rule.transactionTypeEnum ?? .expense)
            _matchMode = State(initialValue: ruleMode)
            _keyword = State(initialValue: rule.pattern)
            _selectedPrimary = State(initialValue: rule.targetPrimary)
            _selectedSub = State(initialValue: rule.targetSub)
            _canonicalName = State(initialValue: "")
            _aliasSource = State(initialValue: "")
            initialKeyword = rule.pattern
            initialPrimary = rule.targetPrimary
            initialSub = rule.targetSub
            initialCanonical = ""
        }
    }

    private var showsModeSwitcher: Bool {
        if case .createUnified = target { return true }
        return false
    }

    private var isEditingExistingCategoryRule: Bool {
        switch target {
        case .editExact, .editPattern: return true
        case .createUnified, .addAliasToGroup: return false
        }
    }

    private var titleText: String {
        switch target {
        case .createUnified: return String(localized: "新建记账记忆")
        case .addAliasToGroup(let name): return String(localized: "给「\(name)」加别名")
        case .editExact, .editPattern: return String(localized: "编辑分类规则")
        }
    }

    private var canSave: Bool {
        if mode == .alias {
            let src = aliasSource.trimmingCharacters(in: .whitespacesAndNewlines)
            let dest = canonicalName.trimmingCharacters(in: .whitespacesAndNewlines)
            return !src.isEmpty
                && !dest.isEmpty
                && ReceiptAIUserPreferenceStore.normalizeAliasKey(src)
                    != ReceiptAIUserPreferenceStore.normalizeAliasKey(dest)
        } else {
            return !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !selectedPrimary.isEmpty
                && !selectedSub.isEmpty
        }
    }

    private var hasUnsavedChanges: Bool {
        if mode == .alias {
            let src = aliasSource.trimmingCharacters(in: .whitespacesAndNewlines)
            let dest = canonicalName.trimmingCharacters(in: .whitespacesAndNewlines)
            return !src.isEmpty || dest != initialCanonical.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            return kw != initialKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
                || selectedPrimary != initialPrimary
                || selectedSub != initialSub
        }
    }

    private struct CategoryChoice: Identifiable {
        let id: UUID
        let primary: String
        let sub: String
        let icon: String
        let color: Color
    }

    private var availableChoices: [CategoryChoice] {
        let selectable = FinanceCategoryIntegrity.selectableCategories(
            in: categories.renderable,
            type: transactionType.rawValue
        )
        let parentsById = Dictionary(
            selectable.filter { $0.isTopLevel }.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        let query = categorySearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return selectable
            .filter { $0.isSubCategory && ![FinancePendingCategory.currentName, FinancePendingCategory.legacyName].contains($0.name) }
            .compactMap { sub -> CategoryChoice? in
                guard let parentId = sub.parentId,
                      let parentName = parentsById[parentId] else { return nil }
                if !query.isEmpty,
                   !sub.name.lowercased().contains(query),
                   !parentName.lowercased().contains(query) {
                    return nil
                }
                return CategoryChoice(
                    id: sub.id,
                    primary: parentName,
                    sub: sub.name,
                    icon: sub.icon,
                    color: sub.swiftUIColor
                )
            }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if showsModeSwitcher {
                    sheetModeSwitcher
                }

                if mode == .alias {
                    ReceiptItemAliasFormBody(
                        canonicalName: $canonicalName,
                        aliasSource: $aliasSource
                    )
                } else {
                    categoryEditorList
                }
            }
            .background(Color.holoToolBackground)
            .navigationTitle(titleText)
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .holoMacSheetHeader(titleText) {
                HoloMacSheetPrimaryButton(title: String(localized: "保存"), isEnabled: canSave) {
                    save()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消")) {
                        handleCloseRequest()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存")) {
                        save()
                    }
                    .fontWeight(.semibold)
                    .foregroundColor(canSave ? .holoToolAction : .holoToolTextSecondary)
                    .disabled(!canSave)
                }
            }
            #endif
            .task(id: transactionType) {
                await loadCategories()
            }
        }
        .sheetDismissGuard {
            handleCloseRequest()
        }
        .holoBottomConfirm(
            isPresented: $showDiscardConfirm,
            title: String(localized: "放弃未保存的内容？"),
            message: String(localized: "已输入的规则还没有保存。"),
            cancelTitle: String(localized: "继续编辑"),
            confirmTitle: String(localized: "放弃")
        ) {
            dismiss()
        }
        .holoBottomConfirm(
            isPresented: $showDeleteCurrentConfirm,
            title: String(localized: "删除这条规则？"),
            message: String(localized: "删除后，同类交易将不再自动套用这条分类规则。"),
            confirmTitle: String(localized: "删除")
        ) {
            deleteCurrentRule()
        }
        .holoSheetShell()
    }

    private var sheetModeSwitcher: some View {
        HStack(spacing: 0) {
            modeSwitchButton(targetMode: .category, title: String(localized: "归到某个分类"))
            modeSwitchButton(targetMode: .alias, title: String(localized: "合并为同款商品"))
        }
        .padding(3)
        .background(Color.holoToolInset)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func modeSwitchButton(targetMode: BookkeepingMemoryTab, title: String) -> some View {
        let isSelected = (mode == targetMode)
        return Button {
            mode = targetMode
        } label: {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                .frame(maxWidth: .infinity, minHeight: 31)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.holoToolSurface)
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                            }
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var categoryEditorList: some View {
        List {
            Section {
                Picker("类型", selection: $transactionType) {
                    Text("支出").tag(TransactionType.expense)
                    Text("收入").tag(TransactionType.income)
                }
                .pickerStyle(.segmented)

                Picker("匹配方式", selection: $matchMode) {
                    ForEach(CategoryRuleMatchMode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                TextField("输入商户名或关键词，如「兴悦超市」", text: $keyword)
                    .font(.system(size: 15))
            } header: {
                Text("匹配条件")
            } footer: {
                Text(matchMode.hint)
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
            }
            .listRowBackground(Color.holoToolSurface)

            Section {
                TextField("搜索目标分类", text: $categorySearch)
                    .font(.system(size: 15))

                ForEach(availableChoices) { choice in
                    Button {
                        selectedPrimary = choice.primary
                        selectedSub = choice.sub
                    } label: {
                        HStack(spacing: HoloSpacing.sm) {
                            categoryIconGlyph(choice.icon, size: 18, color: choice.color)
                                .frame(width: 22, height: 22)

                            Text("\(choice.primary) / \(choice.sub)")
                                .font(.system(size: 15))
                                .foregroundColor(.holoToolText)

                            Spacer()

                            if selectedPrimary == choice.primary && selectedSub == choice.sub {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.holoToolAction)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text(selectedPrimary.isEmpty ? "目标分类" : "目标分类：\(selectedPrimary) / \(selectedSub)")
            }
            .listRowBackground(Color.holoToolSurface)

            if isEditingExistingCategoryRule {
                Section {
                    Button(role: .destructive) {
                        showDeleteCurrentConfirm = true
                    } label: {
                        Text(String(localized: "删除这条规则"))
                            .font(.system(size: 15))
                            .foregroundColor(.holoToolError)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .listRowBackground(Color.holoToolSurface)
            }
        }
        .scrollContentBackground(.hidden)
        .holoFormSurface()
    }

    private func handleCloseRequest() {
        if !hasUnsavedChanges {
            dismiss()
        } else {
            showDiscardConfirm = true
        }
    }

    private func loadCategories() async {
        let fetched = (try? await FinanceRepository.shared.getCategories(by: transactionType)) ?? []
        categories = fetched
    }

    private func deleteCurrentRule() {
        switch target {
        case .editExact(let oldEntry):
            CategoryLearnedMapping.removeByKey(oldEntry.id)
        case .editPattern(let oldRule):
            CategoryLearnedMapping.removePatternRule(oldRule)
        case .createUnified, .addAliasToGroup:
            return
        }
        onSaved(.category)
        dismiss()
    }

    private func save() {
        if mode == .alias {
            guard ReceiptAIUserPreferenceStore.shared.saveAlias(
                from: aliasSource,
                to: canonicalName,
                source: .manual
            ) else { return }
            onSaved(.alias)
            dismiss()
            return
        }

        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKeyword.isEmpty, !selectedPrimary.isEmpty, !selectedSub.isEmpty else { return }

        switch target {
        case .createUnified, .addAliasToGroup:
            break
        case .editExact(let oldEntry):
            CategoryLearnedMapping.removeByKey(oldEntry.id)
        case .editPattern(let oldRule):
            CategoryLearnedMapping.removePatternRule(oldRule)
        }

        if let patternType = matchMode.inductionMatchType {
            CategoryLearnedMapping.addPatternRule(
                pattern: trimmedKeyword,
                matchType: patternType,
                type: transactionType,
                targetPrimary: selectedPrimary,
                targetSub: selectedSub
            )
        } else {
            CategoryLearnedMapping.record(
                candidate: trimmedKeyword,
                type: transactionType,
                targetPrimary: selectedPrimary,
                targetSub: selectedSub
            )
        }

        onSaved(.category)
        dismiss()
    }
}
