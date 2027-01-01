//
//  CategoryManagementView.swift
//  Holo
//
//  分类管理页面
//  支持支出/收入 Tab、一级与二级分类展示、新增/编辑/删除（预设不可删）
//

import SwiftUI
import CoreData
import OSLog

/// 分类管理视图
struct CategoryManagementView: View {

    @Environment(\.dismiss) var dismiss
    private let repository = FinanceRepository.shared
    private static let logger = Logger(subsystem: "com.holo.app", category: "CategoryManagement")

    /// 以弹层（sheet）方式打开时显示「完成」关闭按钮；被 push 进入时保持系统返回
    var showsDoneButton: Bool = false
    
    @State private var transactionType: TransactionType = .expense
    @State private var topLevelCategories: [Category] = []
    @State private var subCategoriesMap: [UUID: [Category]] = [:]
    @State private var showAddCategory = false
    @State private var addCategoryParentId: UUID?
    @State private var editingCategory: Category?
    @State private var categoryToDelete: Category?
    @State private var showDeleteConfirmation = false
    /// 删除影响预检快照（纯值，弹层与执行都不持有可失效的托管对象）
    @State private var deletionSnapshot: CategoryDeletionImpactSnapshot?
    @State private var showDeletionImpact = false
    /// 被删分类的展示快照（删除执行后源对象失效，弹层渲染只读这些值）
    @State private var deleteDisplayName = ""
    @State private var deleteDisplayIcon = ""
    @State private var deleteDisplayColor = Color.holoPrimary
    @State private var deleteDisplayType = TransactionType.expense
    /// 简单确认页的说明文案（无引用分类）
    @State private var deleteConfirmSummary = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isSorting = false
    @State private var visibleParentID: UUID?
    @State private var showDuplicateMergeNotice = CategoryDuplicateRepair.pendingMergeNoticeCount() > 0
    
    var body: some View {
        VStack(spacing: 0) {
            // 支出/收入 Tab
            typePicker

            if showDuplicateMergeNotice {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(.holoPrimary)
                    Text("已自动整理重复的默认分类，所有账单与预算均已完整保留")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        CategoryDuplicateRepair.consumePendingMergeNotice()
                        showDuplicateMergeNotice = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.holoTextSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            if isLoading {
                Spacer()
                ProgressView()
                Spacer()
            } else {
                categoryList
            }
        }
        .navigationTitle("分类管理")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        // Mac：被 push 进入时系统工具栏会盖住财务纸本顶栏，改用统一纸本子页头；
        // 以弹层根页打开（showsDoneButton）时没有可返回的上级，保留原工具栏
        .categoryManagementMacChrome(isPushed: !showsDoneButton) { pushed in
            pushed.holoMacSubpage(String(localized: "分类管理")) {
                HStack(spacing: 4) {
                    macSortingButton(count: topLevelCategories.count)
                    HoloMacHeaderIconButton(
                        systemName: "plus",
                        title: String(localized: "新增一级分类")
                    ) {
                        openAddTopLevelCategory()
                    }
                    .disabled(isSorting)
                }
            }
        } sheetRoot: { root in
            // 弹层根页：纸本弹层头（「完成」只是关闭，由 ✕ / Esc 承担）
            root.holoMacSheetHeader(String(localized: "分类管理")) {
                HStack(spacing: 4) {
                    macSortingButton(count: topLevelCategories.count)
                    HoloMacHeaderIconButton(
                        systemName: "plus",
                        title: String(localized: "新增一级分类")
                    ) {
                        openAddTopLevelCategory()
                    }
                    .disabled(isSorting)
                }
            }
        }
        #else
        .toolbar { rootToolbarContent }
        #endif
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        #else
        .sheet(isPresented: $showAddCategory) {
            AddCategorySheet(parentId: addCategoryParentId, type: transactionType) {
                Task { await loadData() }
            }
        }
        .sheet(item: $editingCategory) { category in
            EditCategorySheet(category: category) {
                Task { await loadData() }
            }
        }
        // 有引用分类的影响处理页：二级走明细去向页，一级走子分类去向页（纯值快照）
        .sheet(isPresented: $showDeletionImpact) {
            if let snapshot = deletionSnapshot {
                if snapshot.isSecondary {
                    CategoryDeletionImpactView(
                        snapshot: snapshot,
                        sourceName: deleteDisplayName,
                        sourceIcon: deleteDisplayIcon,
                        sourceColor: deleteDisplayColor,
                        sourceType: deleteDisplayType
                    ) {
                        HoloToastCenter.shared.show(String(localized: "已删除，30 天内可从最近删除恢复"), type: .success)
                        categoryToDelete = nil
                        deletionSnapshot = nil
                        Task { await loadData() }
                    }
                } else {
                    PrimaryCategoryDispositionView(
                        snapshot: snapshot,
                        sourceName: deleteDisplayName,
                        sourceIcon: deleteDisplayIcon,
                        sourceColor: deleteDisplayColor,
                        sourceType: deleteDisplayType
                    ) {
                        HoloToastCenter.shared.show(String(localized: "已删除，30 天内可从最近删除恢复"), type: .success)
                        categoryToDelete = nil
                        deletionSnapshot = nil
                        Task { await loadData() }
                    }
                }
            }
        }
        #endif
        .onChange(of: editingCategory) { _, _ in
            categoryToDelete = nil
            showDeleteConfirmation = false
        }
        .onChange(of: showAddCategory) { _, newValue in
            if newValue {
                categoryToDelete = nil
                showDeleteConfirmation = false
            }
        }
        .alert("错误", isPresented: .constant(errorMessage != nil)) {
            Button("确定") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .holoBottomConfirm(
            isPresented: $showDeleteConfirmation,
            title: String(localized: "删除「\(deleteDisplayName)」"),
            message: deleteConfirmSummary.isEmpty
                ? String(localized: "删除后 30 天内可在最近删除中恢复。")
                : deleteConfirmSummary,
            confirmTitle: String(localized: "删除"),
            presentation: {
                #if os(macOS)
                return .overlay
                #else
                return .sheet
                #endif
            }(),
            onCancel: {
                categoryToDelete = nil
                deletionSnapshot = nil
            }
        ) {
            confirmSimpleDelete()
        }
        .task {
            await loadData()
        }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
            Task { await loadData(showsLoading: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)) { _ in
            Task { await loadData(showsLoading: false) }
        }
    }

    #if os(macOS)
    private enum MacCategorySheet: Identifiable {
        case addCategory
        case editCategory(Category)
        case deletionImpact

        var id: String {
            switch self {
            case .addCategory: return "addCategory"
            case .editCategory(let c): return "edit-\(c.id.uuidString)"
            case .deletionImpact: return "deletionImpact"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacCategorySheet?> {
        Binding(
            get: {
                if showAddCategory { return .addCategory }
                if let c = editingCategory { return .editCategory(c) }
                if showDeletionImpact { return .deletionImpact }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showAddCategory { showAddCategory = false; return }
                if editingCategory != nil { editingCategory = nil; return }
                if showDeletionImpact { showDeletionImpact = false; return }
            }
        )
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacCategorySheet) -> some View {
        switch sheet {
        case .addCategory:
            AddCategorySheet(parentId: addCategoryParentId, type: transactionType) {
                Task { await loadData() }
            }
            .holoMacSheetContainer(minWidth: 440, idealWidth: 480, minHeight: 460, idealHeight: 540)
        case .editCategory(let category):
            EditCategorySheet(category: category) {
                Task { await loadData() }
            }
            .holoMacSheetContainer(minWidth: 440, idealWidth: 480, minHeight: 460, idealHeight: 540)
        case .deletionImpact:
            if let snapshot = deletionSnapshot {
                Group {
                    if snapshot.isSecondary {
                        CategoryDeletionImpactView(
                            snapshot: snapshot,
                            sourceName: deleteDisplayName,
                            sourceIcon: deleteDisplayIcon,
                            sourceColor: deleteDisplayColor,
                            sourceType: deleteDisplayType
                        ) {
                            HoloToastCenter.shared.show(String(localized: "已删除，30 天内可从最近删除恢复"), type: .success)
                            categoryToDelete = nil
                            deletionSnapshot = nil
                            Task { await loadData() }
                        }
                    } else {
                        PrimaryCategoryDispositionView(
                            snapshot: snapshot,
                            sourceName: deleteDisplayName,
                            sourceIcon: deleteDisplayIcon,
                            sourceColor: deleteDisplayColor,
                            sourceType: deleteDisplayType
                        ) {
                            HoloToastCenter.shared.show(String(localized: "已删除，30 天内可从最近删除恢复"), type: .success)
                            categoryToDelete = nil
                            deletionSnapshot = nil
                            Task { await loadData() }
                        }
                    }
                }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 440, idealHeight: 520)
            }
        }
    }
    #endif
    
    /// 列表行底色：iOS 白卡行；Mac 行直接落在纸底上（与财务其它页的无卡纸本一致）
    static var listRowFill: Color {
        #if os(macOS)
        return .holoToolBackground
        #else
        return .holoToolSurface
        #endif
    }

    private var typePicker: some View {
        Group {
            #if os(macOS)
            // Mac：与财务各页签同款居左胶囊分段（系统分段在 Mac 上是居中的橙色小药丸）
            FocusSegmented(
                items: [(TransactionType.expense, String(localized: "支出")),
                        (TransactionType.income, String(localized: "收入"))],
                selection: $transactionType
            )
            .frame(maxWidth: 200)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HoloSpacing.page)
            .padding(.vertical, HoloSpacing.sm)
            #else
            Picker("类型", selection: $transactionType) {
                Text("支出").tag(TransactionType.expense)
                Text("收入").tag(TransactionType.income)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.vertical, HoloSpacing.sm)
            #endif
        }
        .background(Color.holoBackground)
        .onChange(of: transactionType) { _, _ in
            isSorting = false
            Task { await loadData() }
        }
    }
    
    private func topLevelCategoryRow(_ category: Category) -> some View {
        HStack(spacing: HoloSpacing.md) {
            CategoryIconBadge(category: category, diameter: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(category.name)
                    .font(.holoBody)
                    .foregroundColor(.holoTextPrimary)
                Text("\(subCategoriesMap[category.id]?.count ?? 0) 个子分类")
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)
            }

            Spacer()

        }
        .padding(.vertical, 4)
        .holoRowHitArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(category.name)，\(subCategoriesMap[category.id]?.count ?? 0) 个子分类"))
    }

    // MARK: - Category List

    private var categoryList: some View {
        List {
            Section {
                ForEach(topLevelCategories.renderable, id: \.id) { parent in
                    Group {
                        // 二级页排序时保留背后 NavigationLink 的身份，避免导航被移除后复位。
                        if isSorting && visibleParentID == nil {
                            topLevelCategoryRow(parent)
                        } else {
                            NavigationLink {
                                subCategoryList(for: parent)
                            } label: {
                                topLevelCategoryRow(parent)
                            }
                            .accessibilityIdentifier("finance.category.primary.\(parent.id.uuidString)")
                        }
                    }
                    .moveDisabled(topLevelCategories.count < 2)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !parent.isSystem {
                            Button {
                                editingCategory = parent
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(.holoPrimary)
                        }
                        if !parent.isSystem {
                            Button(role: .destructive) {
                                Task { await prepareDelete(parent) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                    .contextMenu {
                        if !parent.isSystem {
                            Button {
                                editingCategory = parent
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                Task { await prepareDelete(parent) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .onMove(perform: moveTopLevelCategories)
            } header: {
                sortingHint
            }
            .listRowBackground(Self.listRowFill)
            if !isSorting {
                Button {
                    openAddTopLevelCategory()
                } label: {
                    addCategoryRow(
                        title: String(localized: "新增一级分类"),
                        subtitle: String(localized: "创建新的一级科目分组")
                    )
                }
                .buttonStyle(.plain)
                .listRowBackground(Self.listRowFill)
            }
        }
        .categorySortingMode(isSorting)
        #if canImport(UIKit)
        .listStyle(.insetGrouped)
        #else
        .listStyle(.inset)
        #endif
        .scrollContentBackground(.hidden)
        .background(Color.holoBackground)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: 88)
        }
    }

    private func categoryRow(_ category: Category) -> some View {
        HStack(spacing: HoloSpacing.md) {
            CategoryIconBadge(category: category, diameter: 40)

            Text(category.name)
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)

            Spacer()

            if !category.isSystem && !isSorting {
                Image(systemName: "pencil")
                    .foregroundColor(.holoTextSecondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .holoRowHitArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(category.name)
    }

    private func addCategoryRow(title: String, subtitle: String) -> some View {
        HStack(spacing: HoloSpacing.md) {
            ZStack {
                Circle()
                    .fill(Color.holoPrimary.opacity(0.12))
                    .frame(width: 40, height: 40)
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.holoPrimary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.holoBody)
                    .fontWeight(.semibold)
                    .foregroundColor(.holoPrimary)
                Text(subtitle)
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.holoTextPlaceholder)
        }
        .padding(.vertical, 4)
        .holoRowHitArea()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }

    private func subCategoryList(for parent: Category) -> some View {
        let subs = subCategoriesMap[parent.id] ?? []
        return subCategoryContent(for: parent, subs: subs)
        .navigationTitle(parent.name)
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        // Mac：二级分类页一律是推入页（无论根页是 push 还是弹层），用纸本子页头提供返回
        .holoMacSubpage(parent.name) {
            HStack(spacing: 4) {
                HoloMacHeaderIconButton(
                    systemName: "plus",
                    title: String(localized: "新增二级分类")
                ) {
                    openAddSubCategory(parent)
                }
                .disabled(isSorting)
                macSortingButton(count: subCategoriesMap[parent.id]?.count ?? 0)
                if !parent.isSystem {
                    HoloMacHeaderIconButton(
                        systemName: "ellipsis",
                        title: String(localized: "编辑当前一级分类")
                    ) {
                        editingCategory = parent
                    }
                    .disabled(isSorting)
                }
                if showsDoneButton {
                    HoloMacHeaderGhostButton(title: String(localized: "完成")) { dismiss() }
                }
            }
        }
        #else
        .toolbar {
            ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                Button {
                    openAddSubCategory(parent)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(.holoPrimary)
                }
                .disabled(isSorting)
                .accessibilityLabel("新增二级分类")
            }
            ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                sortingButton(count: subCategoriesMap[parent.id]?.count ?? 0)
            }
            if !parent.isSystem {
                ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                    Button {
                        editingCategory = parent
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .disabled(isSorting)
                    .accessibilityLabel("编辑当前一级分类")
                }
            }
            if showsDoneButton {
                ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #endif
        .onAppear {
            visibleParentID = parent.id
            isSorting = false
        }
        .onDisappear {
            visibleParentID = nil
            isSorting = false
        }
        // 删除确认弹窗统一挂在根页：本页曾重复挂载同一 showDeleteConfirmation，
        // 双 alert 会触发双次执行（先成功后 notFound），造成「假成功」与错误弹窗
    }

    @ViewBuilder
    private func subCategoryContent(for parent: Category, subs: [Category]) -> some View {
        if subs.isEmpty {
            emptySubCategoryView(for: parent)
        } else {
            subCategoryRowsList(for: parent, subs: subs)
        }
    }

    private func emptySubCategoryView(for parent: Category) -> some View {
        VStack(spacing: HoloSpacing.md) {
            Spacer()
            Button {
                openAddSubCategory(parent)
            } label: {
                emptySubCategoryAddCard(parentName: parent.name)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, HoloSpacing.lg)
            Spacer()
        }
    }

    private func emptySubCategoryAddCard(parentName: String) -> some View {
        VStack(spacing: HoloSpacing.sm) {
            ZStack {
                Circle()
                    .fill(Color.holoPrimary.opacity(0.12))
                    .frame(width: 72, height: 72)
                Image(systemName: "plus")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundColor(.holoPrimary)
            }

            Text("新增第一个二级分类")
                .font(.holoBody.bold())
                .foregroundColor(.holoPrimary)

            Text("会创建在「\(parentName)」这个一级科目下")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, HoloSpacing.xl)
        .padding(.horizontal, HoloSpacing.lg)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.lg)
                .fill(Color.holoPrimary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.lg)
                .stroke(Color.holoPrimary.opacity(0.22), style: StrokeStyle(lineWidth: 1.5, dash: [6]))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "新增第一个二级分类"))
    }

    private func subCategoryRowsList(for parent: Category, subs: [Category]) -> some View {
        List {
            Section {
                ForEach(subs.renderable, id: \.id) { child in
                    Group {
                        if child.isSystem || isSorting {
                            categoryRow(child)
                        } else {
                            Button { editingCategory = child } label: { categoryRow(child) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("finance.category.secondary.\(child.id.uuidString)")
                        }
                    }
                    .moveDisabled(subs.count < 2)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !child.isSystem {
                            Button {
                                editingCategory = child
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(.holoPrimary)
                        }
                        if !child.isSystem {
                            Button(role: .destructive) {
                                Task { await prepareDelete(child) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                    .contextMenu {
                        if !child.isSystem {
                            Button {
                                editingCategory = child
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                Task { await prepareDelete(child) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .onMove { source, destination in
                    moveSubCategories(parentID: parent.id, from: source, to: destination)
                }
            } header: {
                sortingHint
            }
            .listRowBackground(Self.listRowFill)
            if !isSorting {
                Button {
                    openAddSubCategory(parent)
                } label: {
                    addCategoryRow(
                        title: String(localized: "在「\(parent.name)」下新增二级分类"),
                        subtitle: String(localized: "会自动归属到当前一级分类")
                    )
                }
                .buttonStyle(.plain)
                .listRowBackground(Self.listRowFill)
            }
        }
        .categorySortingMode(isSorting)
        #if canImport(UIKit)
        .listStyle(.insetGrouped)
        #else
        .listStyle(.inset)
        #endif
        .scrollContentBackground(.hidden)
        .background(Color.holoBackground)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: 88)
        }
    }

    private func openAddTopLevelCategory() {
        addCategoryParentId = nil
        showAddCategory = true
    }

    private var sortingHint: some View {
        Text(isSorting ? "拖动右侧手柄调整顺序" : "长按整行拖动排序")
            .font(.holoLabel)
            .textCase(nil)
    }

    /// 分类管理根页的导航栏动作（iOS；Mac 仅弹层根页使用）
    @ToolbarContentBuilder
    private var rootToolbarContent: some ToolbarContent {
        if visibleParentID == nil {
            ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                HStack(spacing: HoloSpacing.sm) {
                    sortingButton(count: topLevelCategories.count)
                    // 编辑、删除从具体分类行侧滑发起，避免行内嵌套按钮。
                    Button {
                        openAddTopLevelCategory()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 22))
                            .foregroundColor(.holoPrimary)
                    }
                    .disabled(isSorting)
                    .accessibilityLabel("新增一级分类")
                }
            }
            // 「完成」是主动作，放在导航栏最右（声明顺序决定同侧多个按钮的左右排列）
            if showsDoneButton {
                ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func sortingButton(count: Int) -> some View {
        if count > 1 || isSorting {
            Button(isSorting ? "完成排序" : "排序") {
                withAnimation(HoloAnimation.standard) { isSorting.toggle() }
            }
            .accessibilityIdentifier("finance.category.sort")
        }
    }

    #if os(macOS)
    /// Mac 纸本子页头里的「排序 / 完成排序」文字按钮（与 sortingButton 同条件、同标识）
    @ViewBuilder
    private func macSortingButton(count: Int) -> some View {
        if count > 1 || isSorting {
            HoloMacHeaderGhostButton(
                title: isSorting ? String(localized: "完成排序") : String(localized: "排序"),
                accessibilityId: "finance.category.sort"
            ) {
                withAnimation(HoloAnimation.standard) { isSorting.toggle() }
            }
        }
    }
    #endif

    private func moveTopLevelCategories(from source: IndexSet, to destination: Int) {
        var reordered = topLevelCategories
        reordered.move(fromOffsets: source, toOffset: destination)
        do {
            try repository.reorderCategories(ids: reordered.map(\.id), type: transactionType, parentID: nil)
            topLevelCategories = reordered
        } catch {
            errorMessage = error.localizedDescription
            Task { await loadData(showsLoading: false) }
        }
    }

    private func moveSubCategories(parentID: UUID, from source: IndexSet, to destination: Int) {
        var reordered = subCategoriesMap[parentID] ?? []
        reordered.move(fromOffsets: source, toOffset: destination)
        do {
            try repository.reorderCategories(ids: reordered.map(\.id), type: transactionType, parentID: parentID)
            subCategoriesMap[parentID] = reordered
        } catch {
            errorMessage = error.localizedDescription
            Task { await loadData(showsLoading: false) }
        }
    }

    private func openAddSubCategory(_ parent: Category) {
        addCategoryParentId = parent.id
        showAddCategory = true
    }
    
    /// 删除入口：先跑统一预检（引用全景 + 版本指纹），再按引用情况分流——
    /// 无引用走简单确认，有引用走影响处理页（方案 §3）
    private func prepareDelete(_ category: Category) async {
        do {
            let snapshot = try await repository.categoryDeletionImpact(categoryID: category.id)
            categoryToDelete = category
            deletionSnapshot = snapshot
            // ⚠️ 趁对象仍有效先把展示内容拷成值快照，删除执行后源对象会失效
            deleteDisplayName = category.name
            deleteDisplayIcon = category.icon
            deleteDisplayColor = category.swiftUIColor
            deleteDisplayType = category.transactionType
            if snapshot.requiresImpactFlow {
                showDeletionImpact = true
            } else {
                if snapshot.scope == .primary, !snapshot.childCategories.isEmpty {
                    deleteConfirmSummary = String(localized: "将同时删除 \(snapshot.childCategories.count) 个空子分类。删除后 30 天内可在最近删除中恢复。")
                } else {
                    deleteConfirmSummary = ""
                }
                showDeleteConfirmation = true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 无引用分类的简单确认：直接软删除进回收站（空子分类分组逐个入批）
    private func confirmSimpleDelete() {
        guard let snapshot = deletionSnapshot else {
            categoryToDelete = nil
            return
        }
        let disposition: CategoryDeletionDisposition
        if snapshot.isSecondary {
            disposition = .secondary(.deleteWithReferences)
        } else {
            let dispositions = Dictionary(
                snapshot.childCategories.map {
                    ($0.id, SecondaryCategoryDisposition.deleteWithReferences)
                },
                uniquingKeysWith: { first, _ in first }
            )
            disposition = .primary(.disposeChildren(dispositions))
        }
        performDelete(disposition: disposition)
    }

    /// 统一执行入口：ID + 值指令 + 版本指纹，不跨弹层持有托管对象。
    /// 本地列表只在执行成功后才移除——失败时保持数据可见，避免「假成功」
    /// （曾实证：先移除后失败，用户以为删掉了，冷启动数据又回来）。
    private func performDelete(disposition: CategoryDeletionDisposition) {
        guard let snapshot = deletionSnapshot else { return }
        let command = CategoryDeletionCommand(
            sourceCategoryID: snapshot.sourceCategoryID,
            expectedRevision: snapshot.sourceRevision,
            disposition: disposition
        )
        Task {
            do {
                try await repository.executeCategoryDeletion(command)
                if let category = categoryToDelete {
                    topLevelCategories.removeAll { $0.id == category.id }
                    if category.isTopLevel {
                        subCategoriesMap.removeValue(forKey: category.id)
                    } else if let parentId = category.parentId {
                        subCategoriesMap[parentId]?.removeAll { $0.id == category.id }
                    }
                }
                HoloToastCenter.shared.show(String(localized: "已删除，30 天内可从最近删除恢复"), type: .success)
            } catch {
                Self.logger.error("分类删除执行失败 id=\(snapshot.sourceCategoryID, privacy: .public)：\(error.localizedDescription)")
                errorMessage = error.localizedDescription
            }
            categoryToDelete = nil
            deletionSnapshot = nil
            await loadData()
        }
    }
    
    @MainActor
    private func loadData(showsLoading: Bool = true) async {
        if showsLoading { isLoading = true }
        defer { if showsLoading { isLoading = false } }
        do {
            topLevelCategories = try await repository.getTopLevelCategories(by: transactionType)
                .filter { !$0.isDeleted }
            var map: [UUID: [Category]] = [:]
            for parent in topLevelCategories {
                map[parent.id] = try await repository.getSubCategories(parentId: parent.id)
                    .filter { !$0.isDeleted }
            }
            subCategoriesMap = map
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private extension View {
    /// iOS 使用系统列表手柄；macOS 保留 List 自带的拖动排序，不依赖 EditMode。
    @ViewBuilder
    func categorySortingMode(_ isSorting: Bool) -> some View {
        #if canImport(UIKit)
        environment(\.editMode, .constant(isSorting ? .active : .inactive))
        #else
        self
        #endif
    }
}

// MARK: - Add Category Sheet

/// 新增分类 Sheet
struct AddCategorySheet: View {
    @Environment(\.dismiss) var dismiss
    private let repository = FinanceRepository.shared
    private static let logger = Logger(subsystem: "com.holo.app", category: "AddCategorySheet")

    let parentId: UUID?
    let type: TransactionType
    let onSave: () -> Void

    @State private var name = ""
    @State private var iconName = "tag.fill"
    @State private var selectedColorHex = HoloEntityPalette.terracotta.lightHex
    @State private var parentCategory: Category?
    @State private var isSaving = false
    @State private var showDismissAlert: Bool = false
    @State private var duplicateNameError: String?

    private let presetColors = HoloEntityPalette.presetHexes

    var body: some View {
        NavigationStack {
            Form {
                if let parent = parentCategory {
                    Section("所属一级分类") {
                        HStack {
                            CategoryIconBadge(category: parent, diameter: 32)
                            Text(parent.name)
                                .foregroundColor(.holoTextPrimary)
                        }
                    }
                    .listRowBackground(Color.holoToolSurface)
                }

                Section {
                    TextField("请输入名称", text: $name)
                        .onChange(of: name) { _, _ in
                            if duplicateNameError != nil { duplicateNameError = nil }
                        }
                } header: {
                    Text("分类名称")
                } footer: {
                    if let duplicateNameError {
                        Text(duplicateNameError)
                            .font(.holoCaption)
                            .foregroundColor(.holoError)
                    }
                }
                .listRowBackground(Color.holoToolSurface)

                Section("图标") {
                    NavigationLink(value: UnifiedIconPickerRoute.iconPicker) {
                        UnifiedIconEntryRow(iconName: iconName, color: Color(hex: selectedColorHex))
                    }
                }
                .listRowBackground(Color.holoToolSurface)

                Section("颜色") {
                    HoloColorPaletteGrid(selectedHex: selectedColorHex, dotSize: 36) { hex in
                        selectedColorHex = hex
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(Color.holoToolSurface)
            }
            .holoFormSurface()
            .navigationDestination(for: UnifiedIconPickerRoute.self) { _ in
                UnifiedIconPickerPage(currentIcon: iconName, tint: Color(hex: selectedColorHex)) { iconName = $0 }
            }
            .navigationTitle(parentId != nil ? String(localized: "新增二级分类") : String(localized: "新增一级分类"))
            #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（✕ 走原「取消」的未保存确认，右「保存」）
            .holoMacSheetHeader(
                parentId != nil ? String(localized: "新增二级分类") : String(localized: "新增一级分类"),
                onClose: {
                    if hasUnsavedChanges {
                        showDismissAlert = true
                    } else {
                        dismiss()
                    }
                }
            ) {
                HoloMacSheetPrimaryButton(
                    title: String(localized: "保存"),
                    isEnabled: !(name.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
                ) { saveCategory() }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasUnsavedChanges {
                            showDismissAlert = true
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveCategory()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
                }
            }
            #endif
            .task {
                if let pid = parentId {
                    do {
                        let categories = try await repository.getTopLevelCategories(by: type)
                        parentCategory = categories.first { $0.id == pid }
                    } catch {
                        Self.logger.error("加载一级分类失败：\(error.localizedDescription)")
                    }
                }
            }
        }
        .interactiveDismissDisabled(hasUnsavedChanges || isSaving)
        .sheetDismissGuard {
            guard !isSaving else { return }
            if hasUnsavedChanges { showDismissAlert = true } else { dismiss() }
        }
        .unsavedChangesAlert(isPresented: $showDismissAlert) {
            dismiss()
        }
        .presentationBackground(Color.holoToolBackground)
    }

    private var hasUnsavedChanges: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveCategory() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        isSaving = true
        Task {
            let isDuplicate = await repository.hasDuplicateSiblingCategoryName(
                trimmed,
                type: type,
                parentId: parentId
            )
            if isDuplicate {
                duplicateNameError = String(localized: "已存在同名分类，请更换名称")
                isSaving = false
                return
            }
            do {
                _ = try await repository.addCategory(
                    name: trimmed,
                    icon: iconName,
                    color: selectedColorHex,
                    type: type,
                    isDefault: false,
                    parentId: parentId
                )
                onSave()
                dismiss()
            } catch {
                Self.logger.error("保存分类失败：\(error.localizedDescription)")
            }
            isSaving = false
        }
    }
}

// MARK: - Edit Category Sheet

/// 编辑分类 Sheet（仅支持改名称与图标，预设可编辑）
struct EditCategorySheet: View {
    @Environment(\.dismiss) var dismiss
    private let repository = FinanceRepository.shared
    private static let logger = Logger(subsystem: "com.holo.app", category: "EditCategorySheet")

    let category: Category
    let onSave: () -> Void
    
    @State private var name: String = ""
    @State private var iconName: String = ""
    @State private var defaultIconName: String?
    @State private var isSaving = false
    @State private var showDismissAlert: Bool = false
    @State private var duplicateNameError: String?

    private var canRestoreDefaultIcon: Bool {
        guard let defaultIconName else { return false }
        return iconName != defaultIconName
    }
    
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name)
                        .onChange(of: name) { _, _ in
                            if duplicateNameError != nil { duplicateNameError = nil }
                        }
                } header: {
                    Text("分类名称")
                } footer: {
                    if let duplicateNameError {
                        Text(duplicateNameError)
                            .font(.holoCaption)
                            .foregroundColor(.holoError)
                    }
                }
                .listRowBackground(Color.holoToolSurface)
                Section("图标") {
                    NavigationLink(value: UnifiedIconPickerRoute.iconPicker) {
                        UnifiedIconEntryRow(iconName: iconName, color: category.swiftUIColor)
                    }

                    if canRestoreDefaultIcon {
                        Button("恢复默认") {
                            if let defaultIconName {
                                iconName = defaultIconName
                            }
                        }
                        .font(.holoCaption)
                        .buttonStyle(.borderless)
                    }
                }
                .listRowBackground(Color.holoToolSurface)
            }
            .holoFormSurface()
            .navigationDestination(for: UnifiedIconPickerRoute.self) { _ in
                UnifiedIconPickerPage(currentIcon: iconName, tint: category.swiftUIColor) { iconName = $0 }
            }
            .navigationTitle("编辑分类")
            #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
            #endif
            .onAppear {
                name = category.name
                iconName = category.icon
            }
            .task {
                await loadDefaultIconName()
            }
            #if os(macOS)
            // Mac：纸本弹层头（✕ 走原「取消」的未保存确认，右「保存」）
            .holoMacSheetHeader(
                String(localized: "编辑分类"),
                onClose: {
                    if name != category.name || iconName != category.icon {
                        showDismissAlert = true
                    } else {
                        dismiss()
                    }
                }
            ) {
                HoloMacSheetPrimaryButton(
                    title: String(localized: "保存"),
                    isEnabled: !(name.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
                ) { saveChanges() }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if name != category.name || iconName != category.icon {
                            showDismissAlert = true
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveChanges()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
                }
            }
            #endif
        }
        .interactiveDismissDisabled((category.isRenderable && (name != category.name || iconName != category.icon)) || isSaving)
        .sheetDismissGuard {
            guard !isSaving else { return }
            if category.isRenderable && (name != category.name || iconName != category.icon) {
                showDismissAlert = true
            } else {
                dismiss()
            }
        }
        .unsavedChangesAlert(isPresented: $showDismissAlert) {
            dismiss()
        }
        .presentationBackground(Color.holoToolBackground)
    }

    private func saveChanges() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        isSaving = true
        Task {
            let isDuplicate = await repository.hasDuplicateSiblingCategoryName(
                trimmed,
                type: category.transactionType,
                parentId: category.parentId,
                excludingCategoryId: category.id
            )
            if isDuplicate {
                duplicateNameError = String(localized: "已存在同名分类，请更换名称")
                isSaving = false
                return
            }
            do {
                var updates = CategoryUpdates()
                updates.name = trimmed
                updates.icon = iconName
                try await repository.updateCategory(category, updates: updates)
                onSave()
                dismiss()
            } catch {
                Self.logger.error("更新分类失败：\(error.localizedDescription)")
            }
            isSaving = false
        }
    }

    @MainActor
    private func loadDefaultIconName() async {
        var parentName: String?
        if let parentId = category.parentId {
            do {
                parentName = try await repository.getAllCategories()
                    .first { $0.id == parentId }?
                    .name
            } catch {
                Self.logger.error("加载父分类失败：\(error.localizedDescription)")
            }
        }

        defaultIconName = Category.defaultIconName(
            name: category.name,
            type: category.transactionType,
            parentName: parentName
        )
    }
}

// MARK: - Category Identifiable

extension Category: Identifiable {}

#if os(macOS)
fileprivate extension View {
    /// 分类管理在 Mac 上按呈现方式二选一：被 push 进入走纸本子页头，弹层根页保留原工具栏
    @ViewBuilder
    func categoryManagementMacChrome<Pushed: View, SheetRoot: View>(
        isPushed: Bool,
        @ViewBuilder pushed: (Self) -> Pushed,
        @ViewBuilder sheetRoot: (Self) -> SheetRoot
    ) -> some View {
        if isPushed {
            pushed(self)
        } else {
            sheetRoot(self)
        }
    }
}
#endif
