//
//  TaskMacSubHeader.swift
//  Holo
//
//  macOS 任务页子页头：位于「主从分栏」之上的整宽一行，
//  左：范围名（列表/时间轴为原生下拉，四象限为侧栏开关）+ 计数 + 待确认印记；
//  右：胶囊分段「四象限｜列表｜时间轴」（与 AI 页「对话｜报告」同款）。
//  位置只跟窗口走，与分栏宽度、有无大标题无关——三个视图切换时纹丝不动。
//

#if os(macOS)
import SwiftUI

struct TaskMacSubHeader<ScopeMenu: View>: View {
    let scopeTitle: String
    let countText: String?
    let pendingCount: Int
    /// 是否显示「未分象限 N」印记（四象限 true，列表/日历 false）
    var showsPendingStamp: Bool = true
    /// true = 四象限：点范围名拉出侧栏；false = 点范围名弹原生下拉
    let isMatrix: Bool
    let activeViewMode: TaskViewMode
    let onSelectViewMode: (TaskViewMode) -> Void
    let onToggleScope: () -> Void
    let onTapPending: () -> Void
    @ViewBuilder var scopeMenu: () -> ScopeMenu

    var body: some View {
        HStack(spacing: HoloSpacing.sm) {
            scopeControl
            if showsPendingStamp && pendingCount > 0 {
                Button(action: onTapPending) {
                    Text(String(localized: "未分象限 \(pendingCount)"))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.holoToolBorder, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "未分象限 \(pendingCount) 项"))
                .accessibilityIdentifier("tasks.unclassified.stamp")
            }
            Spacer(minLength: HoloSpacing.sm)
            segment
        }
        .padding(.horizontal, HoloSpacing.md)
        .frame(height: 40)
        .background(Color.holoToolBackground)
        .overlay(alignment: .bottom) { HoloHairlineDivider() }
    }

    @ViewBuilder
    private var scopeControl: some View {
        if isMatrix {
            Button(action: onToggleScope) { scopeLabel(showsChevron: false) }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "查看范围与未分象限，当前\(scopeTitle)"))
                .accessibilityIdentifier("tasks.scope")
        } else {
            Menu { scopeMenu() } label: { scopeLabel(showsChevron: true) }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel(String(localized: "切换任务范围，当前\(scopeTitle)"))
                .accessibilityIdentifier("tasks.scope")
        }
    }

    private func scopeLabel(showsChevron: Bool) -> some View {
        HStack(spacing: 4) {
            Text(scopeTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.holoToolText)
                .lineLimit(1)
            if let countText {
                Text(countText)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(1)
            }
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.holoToolTextSecondary)
            }
        }
        .contentShape(Rectangle())
    }

    /// 胶囊分段：底槽浅灰、选中项纸底 + 0.5pt 细线（不用阴影）
    private var segment: some View {
        let items: [(mode: TaskViewMode, title: String)] = [
            (.matrix, String(localized: "四象限")),
            (.list, String(localized: "列表")),
            (.calendar, String(localized: "日历"))
        ]
        return HStack(spacing: 2) {
            ForEach(items, id: \.mode) { item in
                let selected = activeViewMode == item.mode
                Button { onSelectViewMode(item.mode) } label: {
                    Text(item.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundColor(selected ? .holoToolText : .holoToolTextSecondary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(selected ? Color.holoToolBackground : Color.clear)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color.holoToolBorder, lineWidth: selected ? 0.5 : 0)
                                )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("tasks.viewMode.\(item.mode.rawValue)")
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.holoToolTextSecondary.opacity(0.12)))
    }
}
#endif
