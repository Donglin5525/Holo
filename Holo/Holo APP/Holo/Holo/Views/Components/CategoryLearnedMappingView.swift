//
//  CategoryLearnedMappingView.swift
//  Holo
//
//  分类学习映射管理
//  查看、新增、编辑和删除 AI 自动学习与手动配置的分类匹配规则（支持精确与包含/like 匹配）
//

import SwiftUI

struct CategoryLearnedMappingView: View {

    @State private var mappings: [CategoryLearnedMapping.LearnedMappingEntry] = []
    @State private var patternRules: [CategoryLearnedMapping.InductionRule] = []
    @State private var showClearAllConfirmation = false
    @State private var searchText = ""
    @State private var showRebuildConfirmation = false
    @State private var isRebuilding = false
    @State private var rebuildResult: Int?
    @State private var showRebuildResult = false
    /// 右滑待删除的精确映射（先确认再删，右滑本身只露出按钮）
    @State private var pendingDeleteEntry: CategoryLearnedMapping.LearnedMappingEntry?
    @State private var showDeleteEntryConfirm = false
    /// 右滑待删除的模式规则
    @State private var pendingDeleteRule: CategoryLearnedMapping.InductionRule?
    @State private var showDeleteRuleConfirm = false
    /// 新增/编辑规则弹窗
    @State private var editorTarget: CategoryRuleEditorTarget?

    private var totalCount: Int {
        mappings.count + patternRules.count
    }

    private var filteredPatternRules: [CategoryLearnedMapping.InductionRule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return patternRules }
        return patternRules.filter { rule in
            rule.pattern.lowercased().contains(query)
                || rule.targetPrimary.lowercased().contains(query)
                || rule.targetSub.lowercased().contains(query)
                || rule.matchType.displayName.contains(query)
        }
    }

    private var filteredMappings: [CategoryLearnedMapping.LearnedMappingEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return mappings }
        return mappings.filter { entry in
            entry.candidate.lowercased().contains(query)
                || entry.targetPrimary.lowercased().contains(query)
                || entry.targetSub.lowercased().contains(query)
                || entry.primaryCategory.lowercased().contains(query)
        }
    }

    private var expenseMappings: [CategoryLearnedMapping.LearnedMappingEntry] {
        filteredMappings.filter { $0.type == .expense }
    }

    private var incomeMappings: [CategoryLearnedMapping.LearnedMappingEntry] {
        filteredMappings.filter { $0.type == .income }
    }

    var body: some View {
        Group {
            if totalCount == 0 {
                emptyStateView
            } else if filteredMappings.isEmpty && filteredPatternRules.isEmpty {
                noResultView
            } else {
                mappingList
            }
        }
        .navigationTitle(String(localized: "AI 分类记忆"))
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        // Mac：从财务设置推入时系统工具栏会盖住财务纸本顶栏，改用统一纸本子页头；
        // 工具栏隐藏后 .searchable 无处安放，搜索框改放子页头右侧
        .holoMacSubpage(String(localized: "AI 分类记忆")) {
            HStack(spacing: 6) {
                macSearchField
                HoloMacHeaderIconButton(
                    systemName: "plus",
                    title: String(localized: "添加分类规则")
                ) {
                    editorTarget = .create
                }
            }
        }
        #else
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editorTarget = .create
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(String(localized: "添加分类规则"))
            }
        }
        #endif
        .scrollContentBackground(.hidden)
        .background(Color.holoToolBackground)
        #if !os(macOS)
        .searchable(text: $searchText, prompt: String(localized: "搜索关键词或分类"))
        #endif
        .onAppear { reload() }
        .sheet(item: $editorTarget, onDismiss: { reload() }) { target in
            CategoryRuleEditorSheet(target: target) {
                reload()
            }
        }
        .holoBottomConfirm(
            isPresented: $showRebuildConfirmation,
            title: String(localized: "从交易记录重建记忆？"),
            message: String(localized: "将扫描历史 AI 记账及重复出现的手动商户习惯，自动补齐分类记忆。已存在的规则不会被覆盖。"),
            confirmTitle: String(localized: "开始重建"),
            confirmRole: .normal,
            presentation: .sheet
        ) {
            rebuildFromTransactions()
        }
        .holoBottomConfirm(
            isPresented: $showDeleteEntryConfirm,
            title: String(localized: "删除这条精确记忆？"),
            message: String(localized: "删除后，同类交易将不再自动套用这条分类规则。"),
            confirmTitle: String(localized: "删除"),
            presentation: .sheet,
            onCancel: { pendingDeleteEntry = nil }
        ) {
            if let entry = pendingDeleteEntry {
                pendingDeleteEntry = nil
                deleteEntry(entry)
            }
        }
        .holoBottomConfirm(
            isPresented: $showDeleteRuleConfirm,
            title: String(localized: "删除这条包含规则？"),
            message: String(localized: "删除后，包含该关键词的交易将不再自动套用这条规则。"),
            confirmTitle: String(localized: "删除"),
            presentation: .sheet,
            onCancel: { pendingDeleteRule = nil }
        ) {
            if let rule = pendingDeleteRule {
                pendingDeleteRule = nil
                deletePatternRule(rule)
            }
        }
        .alert(isPresented: $showRebuildResult) {
            Alert(
                title: Text(rebuildResult == 0 ? String(localized: "没有找到可恢复的记忆") : String(localized: "重建完成")),
                message: Text(rebuildResultMessage)
            )
        }
    }

    #if os(macOS)
    /// Mac 子页头内的紧凑搜索框（替代 iOS 的 .searchable）
    private var macSearchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)
            TextField(String(localized: "搜索关键词或分类"), text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundColor(.holoToolText)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.holoToolTextSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "清除搜索"))
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 200, height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.holoToolInset)
        )
    }
    #endif

    // MARK: - Mapping List

    private var mappingList: some View {
        List {
            Group {
                if !filteredPatternRules.isEmpty {
                    Section {
                        ForEach(filteredPatternRules) { rule in
                            patternRuleRow(rule)
                        }
                    } header: {
                        Text("包含 / 模糊匹配规则")
                    } footer: {
                        Text("交易名称只要包含对应关键词就会自动归类，点击可修改或切换匹配方式。")
                            .font(.caption)
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }

                if !expenseMappings.isEmpty {
                    Section("支出精确记忆") {
                        ForEach(expenseMappings) { entry in
                            mappingRow(entry)
                        }
                    }
                }

                if !incomeMappings.isEmpty {
                    Section("收入精确记忆") {
                        ForEach(incomeMappings) { entry in
                            mappingRow(entry)
                        }
                    }
                }

                Section {
                    if isRebuilding {
                        HStack {
                            ProgressView()
                            Text("正在扫描交易记录…")
                                .font(.holoBody)
                                .foregroundColor(.holoToolTextSecondary)
                        }
                    } else {
                        Button("从交易记录重建记忆") {
                            showRebuildConfirmation = true
                        }
                    }

                    Button("清除所有记忆", role: .destructive) {
                        showClearAllConfirmation = true
                    }
                } footer: {
                    Text(summaryFooterText)
                        .font(.caption)
                        .foregroundColor(.holoToolTextSecondary)
                }
            }
            .listRowBackground(Color.holoToolSurface)
        }
        .holoFormSurface()
        .holoBottomConfirm(
            isPresented: $showClearAllConfirmation,
            title: String(localized: "确认清除所有 \(totalCount) 条记忆？"),
            message: String(localized: "此操作不可撤销，精确记忆与包含匹配规则都会被清空。"),
            confirmTitle: String(localized: "清除所有"),
            presentation: .sheet
        ) {
            CategoryLearnedMapping.removeAll()
            CategoryLearnedMapping.removeAllInductionRules()
            reload()
        }
    }

    private func patternRuleRow(_ rule: CategoryLearnedMapping.InductionRule) -> some View {
        Button {
            editorTarget = .editPattern(rule)
        } label: {
            HStack(spacing: HoloSpacing.xs) {
                Text(rule.matchType.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.holoToolInset)
                    .clipShape(Capsule())

                Text(rule.pattern)
                    .font(.holoBody)
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)

                Spacer()

                Image(systemName: "arrow.right")
                    .font(.system(size: 11))
                    .foregroundColor(.holoToolTextSecondary)

                Text("\(rule.targetPrimary) / \(rule.targetSub)")
                    .font(.holoBody)
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDeleteRule = rule
                showDeleteRuleConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func mappingRow(_ entry: CategoryLearnedMapping.LearnedMappingEntry) -> some View {
        Button {
            editorTarget = .editExact(entry)
        } label: {
            HStack(spacing: HoloSpacing.xs) {
                Text(displayCandidate(entry))
                    .font(.holoBody)
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)

                Spacer()

                Image(systemName: "arrow.right")
                    .font(.system(size: 11))
                    .foregroundColor(.holoToolTextSecondary)

                Text("\(entry.targetPrimary) / \(entry.targetSub)")
                    .font(.holoBody)
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDeleteEntry = entry
                showDeleteEntryConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: HoloSpacing.md) {
            Spacer()

            Text("暂无分类记忆")
                .font(.holoBody)
                .foregroundColor(.holoToolText)

            Text("纠正 AI 分类或重复手动记账时会自动沉淀；\n也可以直接手动添加「包含关键词」规则。")
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, HoloSpacing.xl)

            HStack(spacing: HoloSpacing.sm) {
                Button("添加规则") {
                    editorTarget = .create
                }
                .buttonStyle(.holoPrimary)

                Button("从交易重建") {
                    showRebuildConfirmation = true
                }
                .buttonStyle(.holoSecondary)
                .disabled(isRebuilding)
            }
            .padding(.horizontal, HoloSpacing.xl)

            Spacer()
        }
    }

    private var noResultView: some View {
        VStack(spacing: HoloSpacing.md) {
            Spacer()

            Text("未找到匹配的规则")
                .font(.holoBody)
                .foregroundColor(.holoToolTextSecondary)

            Spacer()
        }
    }

    // MARK: - Helpers

    private var summaryFooterText: String {
        if patternRules.isEmpty {
            return String(localized: "共 \(totalCount) 条记忆 · 已随 iCloud 同步")
        }
        return String(localized: "共 \(totalCount) 条记忆（含 \(patternRules.count) 条包含匹配） · 已随 iCloud 同步")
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
    }

    private func deleteEntry(_ entry: CategoryLearnedMapping.LearnedMappingEntry) {
        CategoryLearnedMapping.removeByKey(entry.id)
        reload()
    }

    private func deletePatternRule(_ rule: CategoryLearnedMapping.InductionRule) {
        CategoryLearnedMapping.removePatternRule(rule)
        reload()
    }

    /// 展示候选分类名（空 primary 时只显示 candidate，否则显示 primary/candidate）
    private func displayCandidate(_ entry: CategoryLearnedMapping.LearnedMappingEntry) -> String {
        if entry.primaryCategory.isEmpty {
            return entry.candidate
        }
        return "\(entry.primaryCategory) / \(entry.candidate)"
    }
}

// MARK: - Rule Editor Target

private enum CategoryRuleEditorTarget: Identifiable {
    case create
    case editExact(CategoryLearnedMapping.LearnedMappingEntry)
    case editPattern(CategoryLearnedMapping.InductionRule)

    var id: String {
        switch self {
        case .create: return "create"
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

// MARK: - Rule Editor Sheet

private struct CategoryRuleEditorSheet: View {

    @Environment(\.dismiss) private var dismiss

    let target: CategoryRuleEditorTarget
    let onSaved: () -> Void

    @State private var transactionType: TransactionType
    @State private var matchMode: CategoryRuleMatchMode
    @State private var keyword: String
    @State private var selectedPrimary: String
    @State private var selectedSub: String
    @State private var categorySearch = ""
    @State private var categories: [Category] = []

    init(target: CategoryRuleEditorTarget, onSaved: @escaping () -> Void) {
        self.target = target
        self.onSaved = onSaved

        switch target {
        case .create:
            _transactionType = State(initialValue: .expense)
            _matchMode = State(initialValue: .contains)
            _keyword = State(initialValue: "")
            _selectedPrimary = State(initialValue: "")
            _selectedSub = State(initialValue: "")
        case .editExact(let entry):
            _transactionType = State(initialValue: entry.type)
            _matchMode = State(initialValue: .exact)
            _keyword = State(initialValue: entry.candidate)
            _selectedPrimary = State(initialValue: entry.targetPrimary)
            _selectedSub = State(initialValue: entry.targetSub)
        case .editPattern(let rule):
            _transactionType = State(initialValue: rule.transactionTypeEnum ?? .expense)
            let mode: CategoryRuleMatchMode = switch rule.matchType {
            case .contains: .contains
            case .startsWith: .startsWith
            case .endsWith: .endsWith
            }
            _matchMode = State(initialValue: mode)
            _keyword = State(initialValue: rule.pattern)
            _selectedPrimary = State(initialValue: rule.targetPrimary)
            _selectedSub = State(initialValue: rule.targetSub)
        }
    }

    private var titleText: String {
        switch target {
        case .create: return String(localized: "添加分类规则")
        case .editExact, .editPattern: return String(localized: "编辑分类规则")
        }
    }

    private var canSave: Bool {
        !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !selectedPrimary.isEmpty
            && !selectedSub.isEmpty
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
            List {
                Section {
                    Picker("类型", selection: $transactionType) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                    }
                    .pickerStyle(.segmented)

                    Picker("匹配方式", selection: $matchMode) {
                        ForEach(CategoryRuleMatchMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    TextField("输入商户名或关键词，如「兴悦超市」", text: $keyword)
                        .font(.holoBody)
                } header: {
                    Text("匹配条件")
                } footer: {
                    Text(matchMode.hint)
                        .font(.caption)
                        .foregroundColor(.holoToolTextSecondary)
                }
                .listRowBackground(Color.holoToolSurface)

                Section {
                    TextField("搜索目标分类", text: $categorySearch)
                        .font(.holoBody)

                    ForEach(availableChoices) { choice in
                        Button {
                            selectedPrimary = choice.primary
                            selectedSub = choice.sub
                        } label: {
                            HStack(spacing: HoloSpacing.sm) {
                                categoryIconGlyph(choice.icon, size: 18, color: choice.color)
                                    .frame(width: 22, height: 22)

                                Text("\(choice.primary) / \(choice.sub)")
                                    .font(.holoBody)
                                    .foregroundColor(.holoToolText)

                                Spacer()

                                if selectedPrimary == choice.primary && selectedSub == choice.sub {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.holoPrimary)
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
            }
            .holoFormSurface()
            .navigationTitle(titleText)
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（「取消」只是关掉，由 ✕ / Esc 承担）
            .holoMacSheetHeader(titleText) {
                HoloMacSheetPrimaryButton(title: String(localized: "保存"), isEnabled: canSave) {
                    saveRule()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveRule() }
                        .disabled(!canSave)
                }
            }
            #endif
            .task(id: transactionType) {
                await loadCategories()
            }
        }
        .holoSheetShell()
    }

    private func loadCategories() async {
        let fetched = (try? await FinanceRepository.shared.getCategories(by: transactionType)) ?? []
        categories = fetched
    }

    private func saveRule() {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKeyword.isEmpty, !selectedPrimary.isEmpty, !selectedSub.isEmpty else { return }

        // 若是编辑旧条目，先清理原记录避免残留冲突
        switch target {
        case .create:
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

        onSaved()
        dismiss()
    }
}
