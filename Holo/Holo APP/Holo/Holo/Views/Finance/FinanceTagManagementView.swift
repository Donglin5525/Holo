//
//  FinanceTagManagementView.swift
//  Holo
//
//  财务「标签与对象」管理页（2026-12-19 原型 ⑦：点一行 = 进入编辑页；「对象」「标签」各配一句人话；
//  识别词挪进编辑页；「新建分组」收到页面下方。编辑页见 FinanceTagEditorView.swift）
//  + 合并重复标签弹窗
//

import SwiftUI

private enum FinanceTagManagementLayout {
    /// 底部卡的呈现方式：财务模块的推入页压在模块底部页签栏下面，页内 overlay 会被页签栏盖住，
    /// iPhone 上一律用贴底 sheet；Mac 没有底部页签栏，用页内 overlay（与账户详情等推入页同口径）
    static let bottomCardPresentation: HoloBottomSheetPresentation = {
        #if os(macOS)
        return .overlay
        #else
        return .sheet
        #endif
    }()
}

/// 页内三个单行输入弹层的身份：新建分组 / 在某组下新建标签 / 重命名某个分组
/// （弹层本体见 FinanceTagNameInputSheet）
private enum FinanceTagNameInput: Identifiable {
    case newGroup
    case newTag(groupId: String)
    case renameGroup(id: String, name: String)

    var id: String {
        switch self {
        case .newGroup: return "newGroup"
        case .newTag(let groupId): return "newTag:\(groupId)"
        case .renameGroup(let id, _): return "renameGroup:\(id)"
        }
    }
}

#if os(macOS)
fileprivate extension View {
    /// 本页在 Mac 上按呈现方式二选一：被财务设置推入时走纸本子页头（‹ 返回）；
    /// 在「选择标签」弹层里作根页打开时走弹层头（✕ / Esc 关闭该弹层）
    @ViewBuilder
    func financeTagManagementMacChrome(showsCloseButton: Bool) -> some View {
        if showsCloseButton {
            holoMacSheetHeader(String(localized: "标签与对象"))
        } else {
            holoMacSubpage(String(localized: "标签与对象"))
        }
    }
}
#endif

struct FinanceTagManagementView: View {
    /// 页面底部被模块页签栏占住的高度：从财务设置进入时由宿主传入；
    /// 「选择标签」弹层里没有页签栏，保持 0。导航栈里的推入页看不到模块级 safeAreaInset，
    /// 滚动末尾与编辑页贴底的「保存」要自己让出这一段
    var bottomBarInset: CGFloat = 0
    /// 以弹层（「选择标签」里的管理页）方式打开时显示左上「关闭」；被推入进入时保持系统返回
    var showsCloseButton: Bool = false

    @Environment(\.dismiss) private var dismiss

    @State private var groups: [FinanceTagGroup] = []
    @State private var tagsByGroup: [String: [FinanceTagItem]] = [:]
    @State private var archivedTags: [FinanceTagItem] = []
    @State private var countsByName: [String: Int] = [:]

    @State private var nameInput: FinanceTagNameInput? = nil

    /// 自定义分组的「改名或删除」操作卡，以及之后的删组确认
    @State private var groupActionTarget: FinanceTagGroup? = nil
    @State private var deletingGroup: FinanceTagGroup? = nil
    @State private var showDeleteGroupConfirm = false

    @State private var showMergeSheet = false
    @State private var merchantAdoptionPayload: FinanceMerchantAdoptionPayload? = nil
    @State private var showArchived = false

    #if os(macOS)
    /// Mac 没有推入式编辑页：点行以弹层打开编辑
    @State private var editingTag: FinanceTagItem? = nil
    #endif

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text("给账单做个标记，之后可以按人、按事查看花了多少。")
                    .font(.system(size: 13))
                    .lineSpacing(5)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    // 原型按 1.6 倍行高排版：单行时上下各补半个行距
                    .padding(.vertical, 2.5)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                ForEach(groups) { group in
                    groupSection(group)
                }

                utilitySection

                if !archivedTags.isEmpty {
                    archivedSection
                }
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.bottom, bottomBarInset + 28)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle("标签与对象")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        .financeTagManagementMacChrome(showsCloseButton: showsCloseButton)
        .sheet(item: $editingTag) { item in
            FinanceTagEditorSheet(tag: item) { _ in reload() }
        }
        #else
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .cancellationAction) {
                    HoloIconButton(systemName: "xmark", title: "关闭", showsSurface: true) { dismiss() }
                        .accessibilityIdentifier("finance.tagManagement.close")
                }
            }
        }
        #endif
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeTagsDidChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in reload() }
        .sheet(item: $nameInput) { input in
            nameInputSheet(input)
        }
        .holoBottomActionSheet(
            isPresented: Binding(
                get: { groupActionTarget != nil },
                set: { if !$0 { groupActionTarget = nil } }
            ),
            title: groupActionTarget?.name,
            presentation: FinanceTagManagementLayout.bottomCardPresentation,
            actions: {
                // 操作卡的按钮会在卡片收起之后才执行，届时 groupActionTarget 已清空，这里先把它记下来
                guard let group = groupActionTarget else { return [] }
                return [
                    HoloBottomAction(String(localized: "改名")) {
                        nameInput = .renameGroup(id: group.id, name: group.name)
                    },
                    HoloBottomAction(String(localized: "删除分组"), role: .destructive) {
                        deletingGroup = group
                        showDeleteGroupConfirm = true
                    },
                ]
            }
        )
        .holoBottomConfirm(
            isPresented: $showDeleteGroupConfirm,
            title: deletingGroup.map { String(localized: "删除分组「\($0.name)」？") } ?? "",
            message: String(localized: "组里的标签会移到「标签」里"),
            confirmTitle: String(localized: "删除"),
            presentation: FinanceTagManagementLayout.bottomCardPresentation
        ) {
            if let group = deletingGroup {
                FinanceTagRepository.shared.deleteGroup(id: group.id)
            }
            deletingGroup = nil
        }
        .sheet(isPresented: $showMergeSheet) {
            FinanceTagMergeSheet { reload() }
        }
        .sheet(item: $merchantAdoptionPayload) { payload in
            FinanceFrequentMerchantAdoptionSheet(candidates: payload.candidates) {
                reload()
            }
        }
    }

    // MARK: - 单行输入弹层

    /// 新建分组 / 在某组下新建标签（类型即所在组）/ 重命名分组，共用同一个输入弹层
    @ViewBuilder
    private func nameInputSheet(_ input: FinanceTagNameInput) -> some View {
        switch input {
        case .newGroup:
            FinanceTagNameInputSheet(
                title: String(localized: "新建分组"),
                placeholder: String(localized: "分组名"),
                confirmTitle: String(localized: "创建")
            ) { name in
                FinanceTagRepository.shared.createGroup(name: name)
                reload()
            }
        case .newTag(let groupId):
            FinanceTagNameInputSheet(
                title: String(localized: "新建标签"),
                placeholder: String(localized: "标签名"),
                confirmTitle: String(localized: "创建")
            ) { name in
                FinanceTagRepository.shared.createTag(name: name, groupId: groupId)
                reload()
            }
        case .renameGroup(let id, let name):
            FinanceTagNameInputSheet(
                title: String(localized: "重命名分组"),
                placeholder: String(localized: "分组名"),
                confirmTitle: String(localized: "保存"),
                initialText: name
            ) { newName in
                FinanceTagRepository.shared.renameGroup(id: id, newName: newName)
            }
        }
    }

    // MARK: - 分组

    private func groupSection(_ group: FinanceTagGroup) -> some View {
        let items = tagsByGroup[group.id] ?? []
        return VStack(alignment: .leading, spacing: 0) {
            groupHeader(group)

            if let hint = groupHint(group) {
                Text(hint)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.bottom, 6)
            }

            if items.isEmpty {
                Text(emptyHint(group))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                    .overlay(alignment: .bottom) { HoloHairlineDivider() }
            } else {
                ForEach(items) { item in
                    tagRow(item, group: group)
                }
            }
        }
        .padding(.top, 14)
    }

    /// 组名行：左侧组名（对象组带圆点，其余带 tag 图标），右侧「+ 新建」或「改名或删除」
    private func groupHeader(_ group: FinanceTagGroup) -> some View {
        HStack {
            HStack(spacing: 7) {
                if group.isObjectGroup {
                    Circle()
                        .fill(Color.holoToolAction)
                        .frame(width: 7, height: 7)
                } else {
                    Image(systemName: "tag")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                Text(group.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
            }

            Spacer()

            if group.isBuiltIn {
                groupActionButton("+ 新建") {
                    nameInput = .newTag(groupId: group.id)
                }
            } else {
                groupActionButton("改名或删除") {
                    groupActionTarget = group
                }
            }
        }
        .padding(.bottom, 2)
    }

    /// 内置分组名下的一句解释；自定义分组不写
    private func groupHint(_ group: FinanceTagGroup) -> LocalizedStringKey? {
        if group.isObjectGroup { return "这笔钱花给某个人时用它，比如妈妈、孩子" }
        if group.isBuiltIn { return "商铺、场景、爱好都可以，比如星巴克、出差" }
        return nil
    }

    /// 空分组的一句提示。自定义分组没有「+ 新建」，标签是从编辑页的「类型」归进来的
    private func emptyHint(_ group: FinanceTagGroup) -> LocalizedStringKey {
        group.isBuiltIn
            ? "还没有，点「+ 新建」添加"
            : "还没有，编辑标签时把「类型」选成这一组就会出现在这里"
    }

    /// 组名行右侧的文字按钮（13pt 操作色）。原型里只有 13pt 字 + 6pt 上下内边距，
    /// 这里把可点区域撑到 44pt 再用负内边距抵掉，排版不变、热区够大
    private func groupActionButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolAction)
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .padding(.vertical, 6)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -8)
    }

    /// 标签行：32pt 圆底 + 名称 + N 笔 + chevron；点整行进入编辑
    @ViewBuilder
    private func tagRow(_ item: FinanceTagItem, group: FinanceTagGroup) -> some View {
        let count = countsByName[item.name] ?? 0
        let label = HStack(spacing: 12) {
            avatar(for: item, group: group)
            Text(item.name)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Text(String(localized: "\(count) 笔"))
                .font(.system(size: 13))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolTextSecondary)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { HoloHairlineDivider() }

        #if os(iOS)
        NavigationLink {
            FinanceTagEditorPage(tag: item, bottomBarInset: bottomBarInset)
        } label: {
            label
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("finance.tagManagement.row.\(item.name)")
        #else
        Button {
            editingTag = item
        } label: {
            label
        }
        .buttonStyle(.plain)
        #endif
    }

    /// 32pt 圆底：对象放名字首字，其余放 tag 图标（首字只是装饰，读屏时只读后面的标签名）
    private func avatar(for item: FinanceTagItem, group: FinanceTagGroup) -> some View {
        Group {
            if group.isObjectGroup {
                Text(String(item.name.prefix(1)))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
            } else {
                Image(systemName: "tag")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .frame(width: 32, height: 32)
        .background(Circle().fill(Color.holoToolInset))
        .accessibilityHidden(true)
    }

    // MARK: - 工具区

    private var utilitySection: some View {
        VStack(spacing: 0) {
            utilityRow(title: "从旧账单里找标签", subtitle: "把常出现的商铺一键变成标签") {
                let candidates = FinanceTagRepository.shared.discoverFrequentMerchants(minCount: 3)
                if candidates.isEmpty {
                    HoloToastCenter.shared.show(String(localized: "暂无新的高频商户"), type: .info)
                } else {
                    merchantAdoptionPayload = FinanceMerchantAdoptionPayload(candidates: candidates)
                }
            }

            if FinanceTagRepository.shared.allActiveTags.count >= 2 {
                utilityRow(title: "合并重复的标签", subtitle: nil) {
                    showMergeSheet = true
                }
            }

            utilityRow(title: "新建分组", subtitle: "用不太到，需要时再建") {
                nameInput = .newGroup
            }
        }
        .padding(.top, 18)
    }

    private func utilityRow(title: LocalizedStringKey, subtitle: LocalizedStringKey?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 14.5))
                        .foregroundStyle(Color.holoToolText)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { HoloHairlineDivider() }
        }
        .buttonStyle(.plain)
    }

    private var archivedSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                showArchived.toggle()
            } label: {
                HStack {
                    Text(String(localized: "已归档（\(archivedTags.count)）"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    Image(systemName: showArchived ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .padding(.top, 12)
                .padding(.bottom, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showArchived {
                ForEach(archivedTags) { item in
                    HStack {
                        Text(item.name)
                            .font(.system(size: 14.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Spacer()
                        Button("恢复") {
                            FinanceTagRepository.shared.updateTag(id: item.id, isArchived: false)
                            reload()
                        }
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolAction)
                    }
                    .padding(.vertical, 10)
                    .overlay(alignment: .bottom) { HoloHairlineDivider() }
                }
            }
        }
    }

    private func reload() {
        let repo = FinanceTagRepository.shared
        repo.syncOrphanTagsFromTransactions()
        groups = repo.groups
        var map: [String: [FinanceTagItem]] = [:]
        var countMap: [String: Int] = [:]
        for g in groups {
            let list = repo.activeTags(in: g.id)
            map[g.id] = list
            for item in list {
                countMap[item.name] = repo.transactionCount(forTag: item.name)
            }
        }
        tagsByGroup = map
        countsByName = countMap
        archivedTags = repo.archivedTags
    }
}

// MARK: - 合并重复标签弹窗

struct FinanceTagMergeSheet: View {
    var onMerged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var targetId: UUID? = nil
    @State private var sourceIds: Set<UUID> = []

    private var tags: [FinanceTagItem] {
        FinanceTagRepository.shared.allActiveTags
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { dismiss() }
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Text("合并标签")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Button("合并") {
                    guard let targetId, !sourceIds.isEmpty else { return }
                    FinanceTagRepository.shared.mergeTags(sourceIds: Array(sourceIds), into: targetId)
                    HoloToastCenter.shared.show(String(localized: "标签已合并"), type: .success)
                    onMerged?()
                    dismiss()
                }
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color.holoToolAction)
                .disabled(targetId == nil || sourceIds.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            HoloHairlineDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("保留的目标标签")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        FinanceTagFlowLayout(spacing: 8, lineSpacing: 8) {
                            ForEach(tags) { item in
                                FinanceTagChip(
                                    title: item.name,
                                    isObject: FinanceTagRepository.shared.isObjectTagName(item.name),
                                    isSelected: targetId == item.id
                                ) {
                                    targetId = item.id
                                    sourceIds.remove(item.id)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("要合并进去的标签")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        FinanceTagFlowLayout(spacing: 8, lineSpacing: 8) {
                            ForEach(tags.filter { $0.id != targetId }) { item in
                                FinanceTagChip(
                                    title: item.name,
                                    isObject: FinanceTagRepository.shared.isObjectTagName(item.name),
                                    isSelected: sourceIds.contains(item.id)
                                ) {
                                    if sourceIds.contains(item.id) { sourceIds.remove(item.id) }
                                    else { sourceIds.insert(item.id) }
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
    }
}
