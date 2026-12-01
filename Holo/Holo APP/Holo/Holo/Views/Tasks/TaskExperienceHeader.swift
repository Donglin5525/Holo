//
//  TaskExperienceHeader.swift
//  Holo
//
//  任务首页刊头（2026-11-30 风格统一）：版式对齐 HoloPageHeader `.large`
//  （圆形返回钮 + 日期小字刊头 + 宋体标题 + 暖灰细线），差异只有一处——
//  标题本身是按钮（点开范围/待确认侧栏，id `tasks.scope`），HoloPageHeader 的标题不可点，
//  故在此按同一套度量自建，不改公共组件。
//  细线下一行「范围行」：范围名 + 计数纯文字，「待确认 N」为 0.5pt 细框小印记。
//

import SwiftUI

struct TaskExperienceHeader<Trailing: View>: View {
    /// 衬线大标题（四象限=「任务」，列表/日历=范围名）
    let title: String
    let showsTitleChevron: Bool
    /// 范围行左侧粗体文字（nil 不显示）
    let scopeLabel: String?
    /// 范围行计数文字（nil 不显示）
    let countText: String?
    let pendingCount: Int
    /// 范围行右侧轻解释（日历视图「按计划与截止显示」）
    let trailingHint: String?
    let accessibilityScopeTitle: String
    let onBack: () -> Void
    let onToggleScope: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var showsScopeRow: Bool {
        scopeLabel != nil || countText != nil || pendingCount > 0 || trailingHint != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            actionRow
            titleBlock
                .padding(.horizontal, HoloSpacing.md)
            if showsScopeRow {
                scopeRow
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.leading, HoloSpacing.xs)
            }
        }
        .padding(.bottom, showsScopeRow ? 0 : HoloSpacing.sm)
        .background(Color.holoToolBackground)
    }

    // MARK: 返回 + 操作区（与 HoloPageHeader 同一行高与边距）

    private var actionRow: some View {
        HStack(spacing: 0) {
            HoloIconButton(systemName: "chevron.left", title: "返回", showsSurface: true) {
                onBack()
            }
            .accessibilityIdentifier("page.back")
            // 侧栏入口放在最左侧，紧挨返回钮（东林 2026-11-30 指定）
            HoloIconButton(systemName: "sidebar.left", title: "范围与待确认", showsSurface: true) {
                onToggleScope()
            }
            .accessibilityIdentifier("tasks.sidebar")
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, HoloSpacing.sm)
        .frame(minHeight: 52, maxHeight: 52)
    }

    // MARK: 刊头小字 + 可点衬线标题 + 细线

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !dynamicTypeSize.isAccessibilitySize {
                Text(HoloPageHeaderKicker.date(Date()))
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(HoloIssueKickerMetrics.tracking)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            titleButton
                .padding(.top, 6)
            rule.padding(.top, HoloSpacing.sm)
        }
        .padding(.leading, HoloSpacing.xs)
        .padding(.top, HoloSpacing.sm)
    }

    private var titleButton: some View {
        Button(action: onToggleScope) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.holoEditorialSerif(size: HoloPageHeaderMetrics.titleSize, bold: true))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .tracking(1)
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if showsTitleChevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.holoToolTextSecondary)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(String(localized: "查看范围，当前\(accessibilityScopeTitle)"))
        .accessibilityIdentifier("tasks.scope")
    }

    /// 暖灰细线，最左一小段朱砂（与 HoloPageHeader 同款：页面头唯一的橙）
    private var rule: some View {
        ZStack(alignment: .leading) {
            HoloHairlineDivider()
            Rectangle()
                .fill(Color.holoToolAction)
                .frame(width: 36, height: 2)
        }
        .accessibilityHidden(true)
    }

    // MARK: 范围行（整行点击拉出侧栏，行为与旧范围行一致）

    private var scopeRow: some View {
        Button(action: onToggleScope) {
            HStack(alignment: .center, spacing: 14) {
                if scopeLabel != nil || countText != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if let scopeLabel {
                            Text(scopeLabel)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.holoToolText)
                        }
                        if let countText {
                            Text(countText)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundColor(.holoToolTextSecondary)
                        }
                    }
                    .lineLimit(1)
                }
                if pendingCount > 0 {
                    pendingStamp
                }
                Spacer(minLength: 0)
                if let trailingHint {
                    Text(trailingHint)
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                        .lineLimit(1)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "查看范围与待确认，当前\(accessibilityScopeTitle)"))
    }

    /// 「待确认 N」0.5pt 细框小印记（不再用橙色实心胶囊）
    private var pendingStamp: some View {
        Text(String(localized: "待确认 \(pendingCount)"))
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundColor(.holoToolTextSecondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.holoToolText.opacity(0.35), lineWidth: 0.5)
            )
    }
}
