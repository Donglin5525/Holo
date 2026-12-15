//
//  FinanceTagManagementView.swift
//  Holo
//
//  财务标签与分组管理页（默认对象+普通标签，支持自定义分组、别名、合并、归档、高频商户发现）
//

import SwiftUI

struct FinanceTagManagementView: View {
    @State private var groups: [FinanceTagGroup] = []
    @State private var tagsByGroup: [String: [FinanceTagItem]] = [:]
    @State private var archivedTags: [FinanceTagItem] = []
    @State private var countsByName: [String: Int] = [:]

    @State private var showAddGroupAlert = false
    @State private var newGroupName = ""

    @State private var addingTagGroupId: String? = nil
    @State private var newTagName = ""

    @State private var editingTag: FinanceTagItem? = nil
    @State private var showMergeSheet = false
    @State private var merchantAdoptionPayload: FinanceMerchantAdoptionPayload? = nil
    @State private var showArchived = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(groups) { group in
                    groupSection(group)
                }

                utilityActions

                if !archivedTags.isEmpty {
                    archivedSection
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 36)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle("标签与对象")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        // Mac：从财务设置推入时系统工具栏会盖住财务纸本顶栏，改用统一纸本子页头；
        // 在选标签弹层里作根页打开时，子页头返回即关闭该弹层
        .holoMacSubpage(String(localized: "标签与对象")) {
            HoloMacHeaderGhostButton(
                title: String(localized: "+ 分组"),
                foregroundColor: .holoToolText
            ) {
                newGroupName = ""
                showAddGroupAlert = true
            }
        }
        #else
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("+ 分组") {
                    newGroupName = ""
                    showAddGroupAlert = true
                }
                .foregroundStyle(Color.holoToolText)
            }
        }
        #endif
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeTagsDidChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in reload() }
        .alert("新建分组", isPresented: $showAddGroupAlert) {
            TextField("分组名", text: $newGroupName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                FinanceTagRepository.shared.createGroup(name: newGroupName)
                reload()
            }
        }
        .alert("新建标签", isPresented: Binding(
            get: { addingTagGroupId != nil },
            set: { if !$0 { addingTagGroupId = nil } }
        )) {
            TextField("标签名", text: $newTagName)
            Button("取消", role: .cancel) { addingTagGroupId = nil }
            Button("添加") {
                if let gid = addingTagGroupId {
                    FinanceTagRepository.shared.createTag(name: newTagName, groupId: gid)
                    reload()
                }
                addingTagGroupId = nil
            }
        }
        .sheet(item: $editingTag) { item in
            FinanceTagEditorSheet(tag: item) { _ in reload() }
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

    private func groupSection(_ group: FinanceTagGroup) -> some View {
        let items = tagsByGroup[group.id] ?? []
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(group.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Button {
                    newTagName = ""
                    addingTagGroupId = group.id
                } label: {
                    Text("+ 添加")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolAction)
                }
                .buttonStyle(.plain)

                if !group.isBuiltIn {
                    Button {
                        FinanceTagRepository.shared.deleteGroup(id: group.id)
                        reload()
                    } label: {
                        Text("删组")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoToolError)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 10)
                }
            }
            .padding(.bottom, 8)
            .overlay(alignment: .bottom) { HoloHairlineDivider() }

            if items.isEmpty {
                Text("暂无")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
                    .padding(.vertical, 14)
            } else {
                ForEach(items) { item in
                    tagRow(item)
                    HoloHairlineDivider()
                }
            }
        }
    }

    private func tagRow(_ item: FinanceTagItem) -> some View {
        let count = countsByName[item.name] ?? 0
        return HStack(spacing: 10) {
            NavigationLink {
                FinanceTagDetailView(tagName: item.name)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                    if !item.aliases.isEmpty {
                        Text(String(localized: "识别词：\(item.aliases.joined(separator: "、"))"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Text(String(localized: "\(count) 笔"))
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .buttonStyle(.plain)

            Button {
                editingTag = item
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 10)
    }

    private var utilityActions: some View {
        VStack(spacing: 0) {
            Button {
                let candidates = FinanceTagRepository.shared.discoverFrequentMerchants(minCount: 3)
                if candidates.isEmpty {
                    HoloToastCenter.shared.show(String(localized: "暂无新的高频商户"), type: .info)
                } else {
                    merchantAdoptionPayload = FinanceMerchantAdoptionPayload(candidates: candidates)
                }
            } label: {
                HStack {
                    Text("从旧账单整理常用标签")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.holoToolText)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
                }
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .bottom) { HoloHairlineDivider() }

            if FinanceTagRepository.shared.allActiveTags.count >= 2 {
                Button {
                    showMergeSheet = true
                } label: {
                    HStack {
                        Text("合并重复标签")
                            .font(.system(size: 15))
                            .foregroundStyle(Color.holoToolText)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
                    }
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottom) { HoloHairlineDivider() }
            }
        }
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
                .padding(.vertical, 10)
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

// MARK: - 单个标签编辑弹窗（改名、切组、别名、归档、删除）

struct FinanceTagEditorSheet: View {
    let tag: FinanceTagItem
    var onSaved: ((String?) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var groupId: String
    @State private var aliasesText: String
    @State private var showDeleteConfirm = false

    init(tag: FinanceTagItem, onSaved: ((String?) -> Void)? = nil) {
        self.tag = tag
        self.onSaved = onSaved
        _name = State(initialValue: tag.name)
        _groupId = State(initialValue: tag.groupId)
        _aliasesText = State(initialValue: tag.aliases.joined(separator: "、"))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { dismiss() }
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Text("编辑标签")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Button("保存") { save() }
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            HoloHairlineDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("名称")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        TextField("标签名称", text: $name)
                            .font(.system(size: 16))
                            .foregroundStyle(Color.holoToolText)
                            .padding(.vertical, 8)
                            .overlay(alignment: .bottom) { HoloHairlineDivider() }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("所属分组")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        FinanceTagFlowLayout(spacing: 8, lineSpacing: 8) {
                            ForEach(FinanceTagRepository.shared.groups) { group in
                                FinanceTagChip(
                                    title: group.name,
                                    isObject: group.isObjectGroup,
                                    isSelected: groupId == group.id
                                ) {
                                    groupId = group.id
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("自动识别词（顿号或逗号分隔）")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        TextField("如：老妈、Sam's Club", text: $aliasesText)
                            .font(.system(size: 15))
                            .foregroundStyle(Color.holoToolText)
                            .padding(.vertical, 8)
                            .overlay(alignment: .bottom) { HoloHairlineDivider() }
                    }

                    VStack(spacing: 0) {
                        Button {
                            FinanceTagRepository.shared.updateTag(id: tag.id, isArchived: true)
                            onSaved?(nil)
                            dismiss()
                        } label: {
                            HStack {
                                Text("归档标签")
                                    .foregroundStyle(Color.holoToolText)
                                Spacer()
                            }
                            .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .bottom) { HoloHairlineDivider() }

                        Button {
                            showDeleteConfirm = true
                        } label: {
                            HStack {
                                Text("删除标签")
                                    .foregroundStyle(Color.holoToolError)
                                Spacer()
                            }
                            .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .holoBottomConfirm(
            isPresented: $showDeleteConfirm,
            title: String(localized: "删除「\(tag.name)」"),
            message: String(localized: "将从关联账单中移除该标签，不影响账单金额。"),
            confirmTitle: String(localized: "确认删除")
        ) {
            FinanceTagRepository.shared.deleteTag(id: tag.id, removeFromTransactions: true)
            onSaved?(nil)
            dismiss()
        }
    }

    private func save() {
        let parsedAliases = aliasesText
            .components(separatedBy: CharacterSet(charactersIn: ",，、;；"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        FinanceTagRepository.shared.updateTag(
            id: tag.id,
            name: cleanedName,
            groupId: groupId,
            aliases: parsedAliases
        )
        onSaved?(cleanedName)
        dismiss()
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
