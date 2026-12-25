//
//  HoloSettingsSection.swift
//  Holo
//
//  设置类页面统一卡片语言组件家族（2026-09-19 财务设置页重设计定稿）
//  卡片外观统一走 DesignSystem 的 .holoSurface()（16pt 圆角 + 描边 + 轻投影），
//  图标底座统一 36pt 正圆 + 同色 12% 低透明底（深浅模式通用，同 CategoryIconBadge 做法）。
//  推广约定：设置类页面的「区块标题 + 卡片 + 行」一律用本家族组装，
//  禁止再手写 background/clipShape/shadow 三件套与散落的图标底座规格。
//
//  2026-12-15 Mac 调性统一：macOS 上整族改走纸本语言（与设置/个人双栏的 HoloPropertyRow 同源）——
//  不包白卡、不配圆形图标底座、行间 0.5pt 暖灰发丝线、区块标题用字距小标题、开关一律拨动式；
//  iOS / iPadOS 外观不变。用到本族的页面（财务设置、导入导出、通知/AI 设置子页等）在 Mac 上一并对齐。
//

import SwiftUI

// MARK: - 区块（标题 + 标准卡片）

/// 设置页区块：可选标题 + 一张标准卡片，卡内放若干 HoloSettingsRow。
/// title 传 nil 即无标题区块（如危险区）。
struct HoloSettingsSection<Content: View>: View {
    var title: String?
    var content: Content

    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        #if os(macOS)
        // Mac 纸本：无卡片，首尾各一条发丝线，行间由 HoloSettingsDivider 分隔
        VStack(spacing: 0) {
            if let title {
                HoloSectionLabel(text: title)
            }
            HoloHairlineDivider()
            VStack(spacing: 0) {
                content
            }
            // 与设置/个人纸本页同一款暖墨拨动开关（系统 Mac 开关默认是方形勾选框）
            .toggleStyle(.holoPaper)
            HoloHairlineDivider()
        }
        .padding(.horizontal, HoloSpacing.page)
        #else
        VStack(spacing: 0) {
            if let title {
                HStack {
                    Text(title)
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                    Spacer()
                }
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.bottom, HoloSpacing.sm)
            }

            VStack(spacing: 0) {
                content
            }
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, HoloSpacing.xs)
            .holoSurface()
            .padding(.horizontal, HoloSpacing.lg)
        }
        #endif
    }
}

// MARK: - 标准行

/// 设置页标准行：36pt 圆形图标底座 + 标题/副标题 + 尾随自定义视图。
/// 行本身不感知点击行为：NavigationLink / Button 的 label 用本行组装，
/// 点击语义留在调用方；行自带 8pt 垂直内边距。
struct HoloSettingsRow<Trailing: View>: View {
    let icon: String
    var iconColor: Color
    let title: String
    var titleColor: Color
    var subtitle: String?
    let trailing: Trailing

    init(
        icon: String,
        iconColor: Color = .holoPrimary,
        title: String,
        titleColor: Color = .holoToolText,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.titleColor = titleColor
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        #if os(macOS)
        // Mac 纸本行：去掉圆形图标底座（反 AI 味「图标克制」），字号与 HoloPropertyRow 一致
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(titleColor)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: HoloSpacing.sm)

            trailing
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(minHeight: 48)
        .padding(.vertical, 4)
        .holoRowHitArea()
        #else
        HStack(spacing: HoloSpacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(iconColor)
                .frame(width: 36, height: 36)
                .background(Circle().fill(iconColor.opacity(0.12)))
                .fixedSize()
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .holoText(.body)
                    .foregroundColor(titleColor)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: HoloSpacing.sm)

            trailing
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, HoloSpacing.sm)
        .holoRowHitArea()
        #endif
    }
}

// MARK: - 尾随箭头

/// 设置行标准尾随箭头（规格唯一的 chevron，禁止各页散写）
struct HoloSettingsChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(.holoToolTextSecondary)
    }
}

// MARK: - 数量角标

/// 待办数量角标：品牌橙胶囊，≥100 显示 99+ 防无限变宽挤压标题
struct HoloSettingsBadge: View {
    var count: Int

    var body: some View {
        Text(count >= 100 ? "99+" : "\(count)")
            .font(.holoTinyLabel)
            .foregroundColor(.holoPrimary)
            .padding(.horizontal, HoloSpacing.sm)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.holoPrimary.opacity(0.12)))
            .fixedSize()
    }
}

// MARK: - 卡内脚注

/// 卡内说明性脚注：与图标左缘对齐（不额外缩进），颜色用 placeholder 档
struct HoloSettingsFootnote: View {
    var text: String

    var body: some View {
        Text(text)
            .holoText(.metadata)
            .foregroundColor(.holoToolTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, HoloSpacing.xs)
            .padding(.bottom, HoloSpacing.xs)
    }
}

// MARK: - 卡内分隔线

/// HoloSettingsSection 已提供 16pt 内边距，这里只跨过图标与文字间距。
struct HoloSettingsDivider: View {
    var body: some View {
        #if os(macOS)
        // Mac 纸本行无图标底座：发丝线通栏
        HoloHairlineDivider()
        #else
        Divider()
            .padding(.leading, 36 + HoloSpacing.sm)
        #endif
    }
}
