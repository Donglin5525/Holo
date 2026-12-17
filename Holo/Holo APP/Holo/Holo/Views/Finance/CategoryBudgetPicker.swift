//
//  CategoryBudgetPicker.swift
//  Holo
//
//  分类预算设置 - 分类选择器（支持一级 + 二级分类选择）
//
//  2026-12-13 接入统一底座（页面风格统一样板间，原型：
//  docs/design/2026-12-13-页面风格统一原型/index.html 第 01 节「展开子分类」）：
//  一级分类直接排在纸面上，用发丝线分隔；点行主体＝选中这一大类，点行尾箭头＝展开子分类；
//  选了哪个只用一个暖墨对勾表示。子分类仍是图标宫格（与记一笔的 CategoryPicker 同款）。
//

import SwiftUI

struct CategoryBudgetPicker: View {

    @Binding var selectedCategory: Category?
    let categories: [Category]
    @Binding var expandedParentId: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var topLevelCategories: [Category] {
        categories
            .filter { $0.isTopLevel && !$0.isSystem }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(topLevelCategories.renderable, id: \.objectID) { parent in
                parentRow(parent)

                if expandedParentId == parent.id {
                    childSection(parent)
                }
            }
            HoloHairlineDivider()
        }
    }

    // MARK: - Parent Category Row

    /// 一级分类行：图标 36 + 名称 / 范围说明；右侧依次是对勾（这一大类被选中时）与展开钮。
    /// 点击主体区域＝选中该一级分类（覆盖全部子分类）；展开钮独立，控制子分类显隐。
    private func parentRow(_ parent: Category) -> some View {
        let isExpanded = expandedParentId == parent.id
        let isSelected = selectedCategory?.id == parent.id
        let hasChildren = !children(of: parent).isEmpty

        return HStack(spacing: 0) {
            Button {
                selectedCategory = parent
            } label: {
                HStack(spacing: 10) {
                    CategoryIconBadge(category: parent, diameter: 36)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(parent.name)
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundStyle(Color.holoInkDeep)
                            .lineLimit(2)

                        // 范围说明：含哪些子分类
                        if let scope = categoryScopeText(parent) {
                            Text(scope)
                                .font(.system(size: 12))
                                .foregroundStyle(Color.holoInkSoft)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .holoRowHitArea()
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(Color.holoInkDeep)
                    .accessibilityHidden(true)
            }

            if hasChildren {
                Button {
                    withAnimation(HoloAnimation.resolved(HoloAnimation.standard, reduceMotion: reduceMotion)) {
                        expandedParentId = isExpanded ? nil : parent.id
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Color.holoInkSoft)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityLabel(isExpanded ? String(localized: "收起子分类") : String(localized: "展开子分类"))
            }
        }
        .frame(minHeight: HoloPaperMetrics.propertyRowHeight)
        .overlay(alignment: .top) { HoloHairlineDivider() }
        // 展开钮的热区向右外扩，让箭头与普通属性行的右箭头落在同一列（原型 .exp 负外边距）
        .padding(.trailing, -12)
    }

    // MARK: - Helpers

    /// 某一级分类下的子分类列表
    private func children(of parent: Category) -> [Category] {
        categories
            .filter { $0.parentId == parent.id }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    /// 一级分类的范围说明文案，如「含 餐饮·交通·购物 等 5 项」。
    /// 子分类 ≤3 个时全部列出；>3 个时列前 3 个并显示总数。
    private func categoryScopeText(_ parent: Category) -> String? {
        let children = children(of: parent)
        guard !children.isEmpty else { return nil }
        let names = children.prefix(3).map(\.name)
        if children.count <= 3 {
            return String(localized: "含 \(names.joined(separator: "·"))")
        } else {
            return String(localized: "含 \(names.joined(separator: "·")) 等 \(children.count) 项")
        }
    }

    // MARK: - Child Category Section

    /// 展开的子分类区：首行「全部子分类 N 项」（点它＝选回这一大类），下接 4 列图标宫格。
    private func childSection(_ parent: Category) -> some View {
        let items = children(of: parent)

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                selectedCategory = parent
            } label: {
                HStack(spacing: 6) {
                    Text("全部子分类")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoInkDeep)
                    Text(String(localized: "\(items.count) 项"))
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoInkSoft)
                    Spacer(minLength: 0)
                    if selectedCategory?.id == parent.id {
                        Image(systemName: "checkmark")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(Color.holoInkDeep)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 36)
                .padding(.trailing, 8)
                .holoRowHitArea(minHeight: 40)
            }
            .buttonStyle(HoloPressStyle())

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 12) {
                ForEach(items.renderable, id: \.objectID) { child in
                    let isChildSelected = selectedCategory?.id == child.id
                    Button {
                        selectedCategory = child
                    } label: {
                        VStack(spacing: 4) {
                            CategoryIconBadge(category: child, diameter: 40, isSelected: isChildSelected)
                            Text(child.name)
                                .font(.holoLabel)
                                .foregroundStyle(isChildSelected ? child.swiftUIColor : Color.holoTextSecondary)
                                .lineLimit(1)
                        }
                        .holoRowHitArea(minHeight: 60, alignment: .center)
                    }
                    .buttonStyle(HoloPressStyle())
                    .accessibilityAddTraits(isChildSelected ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.leading, 32)
        }
        .padding(.vertical, 8)
    }
}
