//
//  HoloModuleShell.swift
//  Holo
//
//  模块外壳统一件（2026-11-30 风格统一）：底部页签栏 + 右下主操作钮。
//  财务 / 任务 / 习惯此前各写一套（选中橙、阴影、尺寸各异），现统一：
//  - 页签：图标 22 + 文字 11，选中墨色（不再用橙），顶部 0.5pt 发丝线，无阴影
//  - 主操作钮：52pt 朱砂圆钮，无阴影；每页至多一个（一页一橙）
//

import SwiftUI

/// 页签项描述
struct HoloModuleTabItem<TabTag: Hashable>: Identifiable {
    let id: TabTag
    let icon: String
    let title: String
    var accessibilityId: String? = nil
}

/// 模块底部页签栏的尺寸。导航栈里的推入页看不到模块级 safeAreaInset，
/// 贴底的主按钮 / 底部卡要自己让出这一段（如财务「标签与对象」编辑页）
enum HoloModuleTabBarMetrics {
    static let height: CGFloat = 84
}

/// 模块底部页签栏
struct HoloModuleTabBar<TabTag: Hashable>: View {
    let items: [HoloModuleTabItem<TabTag>]
    @Binding var selection: TabTag
    var reduceMotion: Bool = false

    var body: some View {
        GeometryReader { geo in
            let bottomInset = max(geo.safeAreaInsets.bottom, 20)
            HStack(spacing: 0) {
                ForEach(items) { item in
                    tabButton(item)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 9)
            .padding(.bottom, bottomInset)
            .background(Color.holoToolBackground.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) { HoloHairlineDivider() }
        }
        .frame(height: HoloModuleTabBarMetrics.height)
        .frame(maxWidth: .infinity)
        .background(Color.holoToolBackground.ignoresSafeArea(edges: .bottom))
        .zIndex(40)
    }

    private func tabButton(_ item: HoloModuleTabItem<TabTag>) -> some View {
        let isSelected = selection == item.id
        return Button {
            withAnimation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion)) {
                selection = item.id
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.icon)
                    .font(.system(size: 22, weight: isSelected ? .semibold : .regular))
                Text(item.title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityIdentifier(item.accessibilityId ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 右下主操作钮（52pt 朱砂，无阴影）
struct HoloModuleFAB: View {
    var accessibilityId: String
    var accessibilityLabel: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(Color.holoToolAction))
        }
        .buttonStyle(HoloPressStyle())
        .holoHover()
        .accessibilityIdentifier(accessibilityId)
        .accessibilityLabel(Text(accessibilityLabel))
    }
}
