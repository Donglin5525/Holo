//
//  HoloPaneEmptyState.swift
//  Holo
//
//  稀疏空右栏（iPad 纸本工作台 v3「最惨稀疏态」规范，
//  docs/_common/plans/2026-12-03-Holo-iPadOS完整适配方案.md §6.2）：
//  右侧详情栏没有选中对象时用——一句克制的衬线短句 + 可选一行次要说明 +
//  一条下划线文字引导链接（可带 ⌘ 快捷键角标）。纵向居中偏上；
//  不放大图标、不放橙色大胶囊、不套卡片：留白本身就是设计。
//

import SwiftUI

/// 空态的局部排版尺寸；不改变全 App 的字号与间距 token。
enum HoloPaneEmptyStateMetrics {
    /// 内容块中心落在右栏可用高度的位置（纵向居中偏上）
    static let verticalAnchor: CGFloat = 0.42
    /// 文字块最大宽度
    static let maxTextWidth: CGFloat = 300
    /// 主句字号 / 字距
    static let titleSize: CGFloat = 18
    static let titleTracking: CGFloat = 0.5
    /// 主句与次要说明间距
    static let messageGap: CGFloat = 10
    /// 次要说明（或主句）与引导链接间距
    static let actionGap: CGFloat = 26
    /// 引导链接最小热区高度
    static let actionMinHeight: CGFloat = 44
    /// 引导链接下划线与文字的距离、线高
    static let underlineGap: CGFloat = 3
    static let underlineHeight: CGFloat = 1
    /// 快捷键角标字号 / 圆角
    static let shortcutSize: CGFloat = 10
    static let shortcutCorner: CGFloat = 4
}

struct HoloPaneEmptyState: View {

    /// 主句（衬线，一句）
    let title: LocalizedStringKey
    /// 一行次要说明
    var message: LocalizedStringKey? = nil
    /// 引导链接文字；与 `action` 成对出现才渲染
    var actionTitle: LocalizedStringKey? = nil
    /// 引导链接右侧的 ⌘ 快捷键角标（如 "⌘N"）
    var actionShortcut: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Text(title)
                    .font(.holoEditorialSerif(size: HoloPaneEmptyStateMetrics.titleSize))
                    .tracking(HoloPaneEmptyStateMetrics.titleTracking)
                    .foregroundStyle(Color.holoToolText)
                    .multilineTextAlignment(.center)
                if let message {
                    Text(message)
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, HoloPaneEmptyStateMetrics.messageGap)
                }
                if let actionTitle, let action {
                    actionLink(actionTitle, action: action)
                        .padding(.top, HoloPaneEmptyStateMetrics.actionGap)
                }
            }
            .frame(width: min(proxy.size.width, HoloPaneEmptyStateMetrics.maxTextWidth))
            // 内容块中心落在可用高度的 verticalAnchor 处
            .position(
                x: proxy.size.width / 2,
                y: proxy.size.height * HoloPaneEmptyStateMetrics.verticalAnchor
            )
        }
    }

    /// 引导链接：墨色文字 + 1pt 细下划线 + 右侧可选 ⌘ 角标（角标不划线），最小 44pt 热区。
    private func actionLink(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: HoloSpacing.sm) {
                Text(title)
                    .holoText(.supporting)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                    .padding(.bottom, HoloPaneEmptyStateMetrics.underlineGap + HoloPaneEmptyStateMetrics.underlineHeight)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(Color.holoToolText.opacity(0.35))
                            .frame(height: HoloPaneEmptyStateMetrics.underlineHeight)
                    }

                if let actionShortcut {
                    Text(verbatim: actionShortcut)
                        .font(.system(size: HoloPaneEmptyStateMetrics.shortcutSize, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .overlay(
                            RoundedRectangle(cornerRadius: HoloPaneEmptyStateMetrics.shortcutCorner, style: .continuous)
                                .stroke(Color.holoToolBorder, lineWidth: 0.5)
                        )
                        // 与左侧文字同补底部留白，两者视觉中心才对齐
                        .padding(.bottom, HoloPaneEmptyStateMetrics.underlineGap + HoloPaneEmptyStateMetrics.underlineHeight)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: HoloPaneEmptyStateMetrics.actionMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
