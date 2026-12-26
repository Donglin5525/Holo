//
//  TaskExperienceHeader.swift
//  Holo
//
//  任务首页刊头（2026-11-30 风格统一）：版式对齐 HoloPageHeader `.large`
//  （圆形返回钮 + 日期小字刊头 + 宋体标题 + 暖灰细线）。
//  - 四象限视图：左上保留侧栏按钮，点标题/范围行拉出待确认+范围侧栏（不改四象限交互）；
//  - 列表/时间轴视图：隐藏四象限侧栏按钮，点大标题「今天 ▾」直接呼出原生下拉菜单切换维度与清单，
//    点击「待确认 N」印记可直达四象限待确认侧栏；
//  - 范围行右侧常驻极简下划线三段切换「四象限 · 列表 · 时间轴」。
//

import SwiftUI

struct TaskExperienceHeader<Trailing: View, ScopeMenu: View>: View {
    /// 衬线大标题（四象限=「任务」，列表/时间轴=当前范围名）
    let title: String
    let showsTitleChevron: Bool
    /// 是否在左上角显示侧栏图标按钮（仅四象限视图显示，列表/时间轴走标题下拉菜单）
    var showsSidebarButton: Bool = true
    /// true = 点大标题直接弹出 scopeMenu 原生菜单；false = 调用 onToggleScope 拉侧栏
    var usesNativeScopeMenu: Bool = false
    /// 范围行左侧粗体文字（nil 不显示）
    let scopeLabel: String?
    /// 范围行计数文字（nil 不显示）
    let countText: String?
    let pendingCount: Int
    /// 是否在范围行显示「未分象限 N」常驻印记（四象限 true，列表/时间轴 false）
    var showsPendingStamp: Bool = true
    /// 范围行右侧轻解释（未传视图切换时兜底）
    let trailingHint: String?
    /// 范围行右侧极简视图切换（四象限 / 列表 / 日历）
    var activeViewMode: TaskViewMode? = nil
    var onSelectViewMode: ((TaskViewMode) -> Void)? = nil
    /// 日历刊头定制（nil/false 时四象限与列表完全保持原样）
    var customKicker: String? = nil
    var onStepBackward: (() -> Void)? = nil
    var onStepForward: (() -> Void)? = nil
    var activeCalendarMode: TaskCalendarMode? = nil
    var onSelectCalendarMode: ((TaskCalendarMode) -> Void)? = nil
    var showsBackToToday: Bool = false
    var onGoToday: (() -> Void)? = nil
    var calendarFilterLabel: String? = nil
    var onClearCalendarFilter: (() -> Void)? = nil
    let accessibilityScopeTitle: String
    let onBack: () -> Void
    let onToggleScope: () -> Void
    /// 点「待确认 N」印记时的动作（默认同 onToggleScope；列表/时间轴可切去四象限并拉出待确认）
    var onTapPending: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var scopeMenu: () -> ScopeMenu

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// iPad 侧边栏形态：常驻全宽时页头「返回」与侧栏「今天」重复，不再放
    @Environment(\.holoSidebarVisibility) private var sidebarVisibility

    private var showsBackButton: Bool {
        !HoloAdaptiveLayout.rootBackButtonIsRedundant(sidebarVisibility: sidebarVisibility)
    }

    private var showsScopeRow: Bool {
        #if os(macOS)
        scopeLabel != nil || countText != nil || (showsPendingStamp && pendingCount > 0) || trailingHint != nil
        #else
        scopeLabel != nil || countText != nil || (showsPendingStamp && pendingCount > 0) || trailingHint != nil || onSelectViewMode != nil
        #endif
    }

    var body: some View {
        #if os(macOS)
        macBody
        #else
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
        #endif
    }

    #if os(macOS)
    /// macOS：操作钮（搜索 / 更多 / 四象限范围侧栏）统一注入父级 HoloMacWorkspaceHeader 右侧，
    /// 不再走系统窗口工具栏 .toolbar。
    private var macBody: some View {
        Color.clear
            .frame(height: 0)
            .holoMacHeaderTrailing(token: "tasks-\(showsSidebarButton)") {
                HStack(spacing: 4) {
                    trailing()
                    if showsSidebarButton {
                        HoloMacHeaderIconButton(
                            systemName: "sidebar.right",
                            title: String(localized: "范围与未分象限"),
                            accessibilityId: "tasks.sidebar"
                        ) {
                            onToggleScope()
                        }
                    }
                }
            }
    }
    #endif

    // MARK: 返回 + 操作区（相邻圆钮保持 HoloSpacing.xs + 36pt 视觉圆 = 12pt 呼吸感间距）

    private var actionRow: some View {
        HStack(spacing: HoloSpacing.xs) {
            // macOS：任务是侧边栏的一级页面，没有「返回」所言（窗口标题栏也不放返回）；
            // iPad 常驻全宽侧边栏同理（见 showsBackButton）
            #if !os(macOS)
            if showsBackButton {
                HoloIconButton(systemName: "chevron.left", title: "返回", showsSurface: true) {
                    onBack()
                }
                .accessibilityIdentifier("page.back")
            }
            #endif

            if showsSidebarButton {
                HoloIconButton(systemName: "sidebar.left", title: "范围与未分象限", showsSurface: true) {
                    onToggleScope()
                }
                .accessibilityIdentifier("tasks.sidebar")
            }

            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, HoloSpacing.sm)
        .frame(minHeight: 52, maxHeight: 52)
    }

    // MARK: 刊头小字 + 可点衬线标题 + 细线

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if !os(macOS)
            // macOS：日期刊头小字不显示（侧边栏品牌区已有今天的日期）
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 6) {
                    Text(customKicker ?? HoloPageHeaderKicker.date(Date()))
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(HoloIssueKickerMetrics.tracking)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .monospacedDigit()

                    if let onStepBackward, let onStepForward {
                        HStack(spacing: 0) {
                            Button(action: onStepBackward) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.holoInkSoft)
                                    .frame(width: 28, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "上一周期"))

                            Button(action: onStepForward) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.holoInkSoft)
                                    .frame(width: 28, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "下一周期"))
                        }
                    }
                }
            }
            #endif
            titleControl
                .padding(.top, 6)
            rule.padding(.top, HoloSpacing.sm)
        }
        .padding(.leading, HoloSpacing.xs)
        .padding(.top, HoloSpacing.sm)
    }

    @ViewBuilder
    private var titleControl: some View {
        if let activeCalendarMode, let onSelectCalendarMode {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .font(.holoEditorialSerif(size: HoloPageHeaderMetrics.titleSize, bold: true))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .tracking(0.8)
                    .foregroundColor(.holoToolText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("tasks.calendarTitle")

                Spacer(minLength: 4)

                calendarScaleStrip(active: activeCalendarMode, onSelect: onSelectCalendarMode)
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        } else if usesNativeScopeMenu {
            Menu {
                scopeMenu()
            } label: {
                titleLabel
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(String(localized: "切换任务范围，当前\(accessibilityScopeTitle)"))
            .accessibilityIdentifier("tasks.scope")
        } else {
            Button(action: onToggleScope) {
                titleLabel
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(String(localized: "查看范围，当前\(accessibilityScopeTitle)"))
            .accessibilityIdentifier("tasks.scope")
        }
    }

    /// 零胶囊纯纸本尺度切换（日 / 周 / 月）：暖墨下划线，与大标题底线齐平
    private func calendarScaleStrip(
        active: TaskCalendarMode,
        onSelect: @escaping (TaskCalendarMode) -> Void
    ) -> some View {
        HStack(spacing: 16) {
            ForEach(TaskCalendarMode.allCases) { mode in
                let isSelected = active == mode
                Button {
                    onSelect(mode)
                } label: {
                    Text(mode.displayTitle)
                        .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.holoInkDeep : Color.holoInkSoft)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.bottom, 4)
                        .overlay(alignment: .bottom) {
                            if isSelected {
                                Rectangle()
                                    .fill(Color.holoInkDeep)
                                    .frame(height: 1.5)
                            }
                        }
                        .frame(minWidth: 24, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("tasks.calendarMode.\(mode.rawValue)")
            }
        }
    }

    private var titleLabel: some View {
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
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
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

    // MARK: 范围行（左侧范围/待确认；右侧极简切换「四象限 / 列表 / 时间轴」）

    private var scopeRow: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                if scopeLabel != nil || countText != nil {
                    Button(action: onToggleScope) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if let scopeLabel {
                                Text(scopeLabel)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.holoToolText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            if let countText {
                                Text(countText)
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundColor(.holoToolTextSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "查看范围与未分象限，当前\(accessibilityScopeTitle)"))
                }

                if showsBackToToday, let onGoToday {
                    Button(action: onGoToday) {
                        Text(String(localized: "回今天"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.holoToolAction)
                            .lineLimit(1)
                            .fixedSize()
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tasks.calendar.goToday")
                }

                if let calendarFilterLabel, let onClearCalendarFilter {
                    Button(action: onClearCalendarFilter) {
                        HStack(spacing: 4) {
                            Text(String(localized: "只看\(calendarFilterLabel)"))
                                .foregroundStyle(Color.holoToolTextSecondary)
                            Text("·")
                                .foregroundStyle(Color.holoInkSoft)
                            Text(String(localized: "全部"))
                                .foregroundStyle(Color.holoInkDeep)
                                .underline()
                        }
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if showsPendingStamp && pendingCount > 0 {
                    Button(action: onTapPending ?? onToggleScope) {
                        pendingStamp
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "未分象限 \(pendingCount) 项"))
                    .accessibilityIdentifier("tasks.unclassified.stamp")
                }
            }

            Spacer(minLength: 4)

            if let activeViewMode, let onSelectViewMode {
                #if !os(macOS)
                viewModeStrip(active: activeViewMode, onSelect: onSelectViewMode)
                    .layoutPriority(1)
                #endif
            } else if let trailingHint {
                Text(trailingHint)
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(1)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    /// 极简纸感三段切换（四象限 / 列表 / 日历）：暖墨下划线选中态，零胶囊零橙色
    private func viewModeStrip(active: TaskViewMode, onSelect: @escaping (TaskViewMode) -> Void) -> some View {
        let items: [(mode: TaskViewMode, title: String)] = [
            (.matrix, String(localized: "四象限")),
            (.list, String(localized: "列表")),
            (.calendar, String(localized: "日历"))
        ]
        return HStack(spacing: 12) {
            ForEach(items, id: \.mode) { item in
                let isSelected = active == item.mode
                Button {
                    onSelect(item.mode)
                } label: {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.holoInkDeep : Color.holoInkSoft)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) {
                            if isSelected {
                                Rectangle()
                                    .fill(Color.holoInkDeep)
                                    .frame(height: 1.5)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("tasks.viewMode.\(item.mode.rawValue)")
            }
        }
    }

    /// 「未分象限 N」0.5pt 细框小印记（不再用橙色实心胶囊）
    private var pendingStamp: some View {
        Text(String(localized: "未分象限 \(pendingCount)"))
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundColor(.holoToolTextSecondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.holoToolText.opacity(0.35), lineWidth: 0.5)
            )
    }
}
