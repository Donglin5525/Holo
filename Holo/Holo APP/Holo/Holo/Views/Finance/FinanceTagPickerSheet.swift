//
//  FinanceTagPickerSheet.swift
//  Holo
//
//  可复用的财务标签选择器与轻量胶囊组件（纸墨风格，供记一笔、截图复核等入口共用）
//

import SwiftUI

// MARK: - 标签选择器（Sheet）

struct FinanceTagPickerSheet: View {
    @Binding var selectedTags: [String]
    var category: Category? = nil
    var noteHint: String? = nil
    var onOpenManagement: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var groups: [FinanceTagGroup] = []
    @State private var tagsByGroup: [String: [FinanceTagItem]] = [:]
    @State private var recommended: [FinanceTagItem] = []
    @State private var showManagementSheet = false

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canCreateNew: Bool {
        guard !trimmedQuery.isEmpty else { return false }
        let repo = FinanceTagRepository.shared
        return !repo.allActiveTags.contains { $0.name.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            HoloHairlineDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    searchBar

                    if canCreateNew {
                        createQuickBar
                    }

                    if trimmedQuery.isEmpty, !recommended.isEmpty {
                        sectionBlock(title: String(localized: "常用推荐"), items: recommended, group: nil)
                    }

                    ForEach(groups) { group in
                        let items = filteredTags(in: group.id)
                        if !items.isEmpty || trimmedQuery.isEmpty {
                            sectionBlock(title: group.name, items: items, group: group)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }

            HoloHairlineDivider()
            footer
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeTagsDidChange)) { _ in
            reload()
        }
        .sheet(isPresented: $showManagementSheet) {
            // 管理页里点行要推入编辑页，必须自带导航栈；作弹层根页打开时左上带「关闭」
            NavigationStack {
                FinanceTagManagementView(showsCloseButton: true)
            }
        }
    }

    private var header: some View {
        HStack {
            Text("选择标签")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
            Spacer()
            if !selectedTags.isEmpty {
                Button("清空") {
                    selectedTags.removeAll()
                }
                .font(.system(size: 14))
                .foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
            TextField(String(localized: "搜索或新建标签"), text: $searchText)
                .font(.system(size: 15))
                .foregroundStyle(Color.holoToolText)
                .submitLabel(.done)
                .onSubmit {
                    if canCreateNew {
                        createAndSelect(name: trimmedQuery, groupId: FinanceTagGroup.generalGroupId)
                    }
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            HoloHairlineDivider()
        }
    }

    private var createQuickBar: some View {
        HStack(spacing: 8) {
            FinanceTagChip(
                title: String(localized: "+ 新建标签「\(trimmedQuery)」"),
                isDashed: true
            ) {
                createAndSelect(name: trimmedQuery, groupId: FinanceTagGroup.generalGroupId)
            }
            FinanceTagChip(
                title: String(localized: "+ 记为对象"),
                isObject: true,
                isDashed: true
            ) {
                createAndSelect(name: trimmedQuery, groupId: FinanceTagGroup.objectGroupId)
            }
        }
    }

    @ViewBuilder
    private func sectionBlock(title: String, items: [FinanceTagItem], group: FinanceTagGroup?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.holoToolTextSecondary)

            if items.isEmpty {
                Text("暂无")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.55))
            } else {
                FinanceTagFlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(items) { item in
                        let isObj = group?.isObjectGroup ?? FinanceTagRepository.shared.isObjectTagName(item.name)
                        FinanceTagChip(
                            title: item.name,
                            isObject: isObj,
                            isSelected: selectedTags.contains(item.name)
                        ) {
                            toggle(item.name)
                        }
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button {
                if let onOpenManagement {
                    dismiss()
                    onOpenManagement()
                } else {
                    showManagementSheet = true
                }
            } label: {
                HStack(spacing: 4) {
                    Text("管理分组与标签")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                }
                .font(.system(size: 13.5))
                .foregroundStyle(Color.holoToolTextSecondary)
            }
            .buttonStyle(.plain)

            Spacer()

            Button("完成") {
                dismiss()
            }
            .buttonStyle(.holoPrimary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - 逻辑

    private func reload() {
        let repo = FinanceTagRepository.shared
        repo.syncOrphanTagsFromTransactions()
        groups = repo.groups
        var map: [String: [FinanceTagItem]] = [:]
        for g in groups {
            map[g.id] = repo.activeTags(in: g.id)
        }
        tagsByGroup = map
        recommended = repo.recommendedTags(for: category, note: noteHint, limit: 5)
    }

    private func filteredTags(in groupId: String) -> [FinanceTagItem] {
        let list = tagsByGroup[groupId] ?? []
        guard !trimmedQuery.isEmpty else { return list }
        let q = trimmedQuery.lowercased()
        return list.filter {
            $0.name.lowercased().contains(q)
                || $0.aliases.contains { $0.lowercased().contains(q) }
        }
    }

    private func toggle(_ name: String) {
        if let idx = selectedTags.firstIndex(of: name) {
            selectedTags.remove(at: idx)
        } else {
            selectedTags.append(name)
        }
    }

    private func createAndSelect(name: String, groupId: String) {
        if let created = FinanceTagRepository.shared.createTag(name: name, groupId: groupId) {
            if !selectedTags.contains(created.name) {
                selectedTags.append(created.name)
            }
            searchText = ""
            reload()
        }
    }
}
