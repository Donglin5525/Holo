//
//  HoloPageHeader.swift
//  Holo
//
//  统一页面头（2026-11-30 UI 细节整治）：刊头式
//  第一行：柔和圆形返回钮 ｜ 右侧操作区；
//  第二层：小字刊头（日期·周数）→ 宋体主标题 → 暖灰细线（最左一小段朱砂）。
//  取代各模块手写的「返回行 + 紧贴大标题 + 负 padding」。
//  两档样式（全 App 页面头只有这两种）：
//   .large   刊头大标题（模块首页/内容空间足的页面：习惯、健康、想法、纪念日、记忆中心…）
//   .compact 单行：返回｜居中小标题｜操作区 + 底部细线（内容密集页/二级页：任务、账本、详情、设置…）
//  返回钮与操作钮统一用 HoloIconButton(showsSurface: true)（44pt 圆钮），不再各写各的。
//  标题过长时先等比缩小再换行；最大字体下刊头小字隐藏，保标题。
//

import SwiftUI

struct HoloPageHeader<Trailing: View>: View {
    enum HeaderLayout { case large, compact }

    let title: String
    var style: HeaderLayout = .large
    var kicker: String? = nil
    /// nil = 不显示返回钮（根页面）
    var onBack: (() -> Void)? = nil
    /// 返回/关闭按钮图标（默认左箭头；弹层根页如个人页可传 "xmark"）
    var backSystemName: String = "chevron.left"
    var backAccessibilityId: String = "page.back"
    var backAccessibilityLabel: String = String(localized: "返回")
    /// 模块根页头（返回 = 回到首页 / 关闭模块）才开：iPad 常驻全宽侧边栏在位时，
    /// 侧栏「今天」已经是同一个出口，页头不再放返回钮（图标条 / 抽屉形态照常显示）。
    /// 二级页（返回 = 回上一级）不要开——那颗返回是唯一的上行入口。
    var backReturnsToShellRoot: Bool = false
    var titleAccessibilityId: String = "page.title"
    /// 弹层内页头顶部额外呼吸留白（避免圆钮紧贴 sheet 大圆角曲率；全屏模块页默认 0）
    var topInset: CGFloat = 0
    /// 页头背景色（默认纸底 holoToolBackground；日照纸色页面可传动态纸色消除色差）
    var backgroundColor: Color = .holoToolBackground
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.holoSidebarVisibility) private var sidebarVisibility

    /// 是否显示左上返回钮
    private var showsBackButton: Bool {
        onBack != nil && !(backReturnsToShellRoot
            && HoloAdaptiveLayout.rootBackButtonIsRedundant(sidebarVisibility: sidebarVisibility))
    }

    var body: some View {
        switch style {
        case .large:
            VStack(alignment: .leading, spacing: 0) {
                actionRow
                titleBlock
                    .padding(.horizontal, HoloSpacing.md)
            }
            .padding(.top, topInset)
            .padding(.bottom, HoloSpacing.sm)
            .background(backgroundColor)
        case .compact:
            VStack(spacing: 0) {
                compactRow
                HoloHairlineDivider()
            }
            .padding(.top, topInset)
            .background(backgroundColor)
        }
    }

    private var horizontalRowInset: CGFloat {
        topInset > 0 ? HoloSpacing.sm + 4 : HoloSpacing.sm
    }

    private var backButton: some View {
        HoloIconButton(systemName: backSystemName, title: LocalizedStringKey(backAccessibilityLabel), showsSurface: true) {
            onBack?()
        }
        .accessibilityIdentifier(backAccessibilityId)
    }

    private var actionRow: some View {
        HStack(spacing: 0) {
            if showsBackButton { backButton }
            Spacer(minLength: 0)
            trailing()
        }
        // 与 .compact 同一水平边距与行高：两档的返回钮落在同一个位置
        .padding(.horizontal, horizontalRowInset)
        .frame(minHeight: 52, maxHeight: 52)
    }

    /// 紧凑档：标题绝对居中（左右宽度不等也不偏），过长缩小后截断
    private var compactRow: some View {
        ZStack {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.holoToolText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, 96)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(titleAccessibilityId)
            HStack(spacing: 0) {
                if showsBackButton { backButton }
                Spacer(minLength: 0)
                trailing()
            }
        }
        .padding(.horizontal, horizontalRowInset)
        .frame(minHeight: 52, maxHeight: 52)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let kicker, !dynamicTypeSize.isAccessibilitySize {
                Text(kicker)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(HoloIssueKickerMetrics.tracking)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text(title)
                .font(.holoEditorialSerif(size: HoloPageHeaderMetrics.titleSize, bold: true))
                // 页面头大标题最多放大到「辅助功能 1」档，更大字号只放大正文，避免标题吃掉整屏
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .tracking(1)
                .foregroundColor(.holoToolText)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(titleAccessibilityId)
            rule.padding(.top, HoloSpacing.sm)
        }
        .padding(.leading, HoloSpacing.xs)
        .padding(.top, HoloSpacing.sm)
    }

    /// 暖灰细线，最左一小段朱砂（一页一橙：这是页面头唯一的橙）
    private var rule: some View {
        ZStack(alignment: .leading) {
            HoloHairlineDivider()
            Rectangle()
                .fill(Color.holoToolAction)
                .frame(width: 36, height: 2)
        }
        .accessibilityHidden(true)
    }
}

enum HoloPageHeaderMetrics {
    static let titleSize: CGFloat = 34
    static let backDiameter: CGFloat = 36
}

extension HoloPageHeader where Trailing == EmptyView {
    init(
        title: String,
        style: HeaderLayout = .large,
        kicker: String? = nil,
        onBack: (() -> Void)? = nil,
        backSystemName: String = "chevron.left",
        backAccessibilityId: String = "page.back",
        backAccessibilityLabel: String = String(localized: "返回"),
        backReturnsToShellRoot: Bool = false,
        topInset: CGFloat = 0,
        backgroundColor: Color = .holoToolBackground
    ) {
        self.init(
            title: title,
            style: style,
            kicker: kicker,
            onBack: onBack,
            backSystemName: backSystemName,
            backAccessibilityId: backAccessibilityId,
            backAccessibilityLabel: backAccessibilityLabel,
            backReturnsToShellRoot: backReturnsToShellRoot,
            topInset: topInset,
            backgroundColor: backgroundColor,
            trailing: { EmptyView() }
        )
    }
}

/// 刊头小字生成
enum HoloPageHeaderKicker {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日 · EEEE"
        return formatter
    }()

    /// 「11 月 30 日 · 星期一 · 第 49 周」（周数按 ISO 8601，与 HoloIssueKicker 同口径）
    static func date(_ date: Date) -> String {
        let week = Calendar(identifier: .iso8601).component(.weekOfYear, from: date)
        return "\(formatter.string(from: date)) · 第 \(week) 周"
    }
}
