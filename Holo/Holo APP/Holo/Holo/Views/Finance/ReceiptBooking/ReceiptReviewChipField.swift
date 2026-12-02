//
//  ReceiptReviewChipField.swift
//  Holo
//
//  复核确认页 · 2×2 宫格字段 chip（2026-11-11 重设计，原型画板①②）：
//  SF Symbol + 标签 + 值 + 上下选择箭头，44pt 高、内嵌容器圆角 10。
//  纯视觉容器——科目/账户/项目的 Menu 与日期的 Button 由调用方按字段包在 外面，
//  组件不关心交互方式。
//

import SwiftUI

struct ReceiptReviewChipField: View {
    /// 字段标签（科目/账户/项目/日期），LocalizedStringKey 走既有词条
    let label: LocalizedStringKey
    /// 当前值（空值文案由调用方按现状口径给：正在匹配科目…/自动识别/不挂项目）
    let value: String
    /// 收入笔项目等不可编辑态：整格 opacity 0.5、无箭头
    var dimmed: Bool = false

    /// 无卡片发丝字段：上灰标签 + 下墨色值，底部一条发丝线（2026-12-01 与记一笔信息行同语言）
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .fixedSize()
                Spacer(minLength: 0)
                if !dimmed {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10))
                        .foregroundColor(.holoToolTextSecondary.opacity(0.6))
                }
            }
            Text(value)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.holoToolText)
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .overlay(alignment: .bottom) { HoloHairlineDivider() }
        .opacity(dimmed ? 0.5 : 1)
    }
}

/// 收支方向小标签：发丝描边（支出墨灰 / 收入绿），取代原来的橙/绿填充胶囊
struct ReceiptReviewDirectionTag: View {
    let text: String
    let isIncome: Bool

    var body: some View {
        let tint: Color = isIncome ? .holoSuccess : .holoToolTextSecondary
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .overlay(Capsule().stroke(tint.opacity(0.5), lineWidth: 0.5))
            .fixedSize()
    }
}

/// 支出/收入文字页签（选中墨色加粗 + 2pt 墨色下划线），取代系统分段控件；与「记一笔」类型切换同款
struct ReceiptReviewDirectionTabs: View {
    @Binding var isIncome: Bool

    var body: some View {
        HStack(spacing: 20) {
            tab(String(localized: "支出"), selected: !isIncome) { isIncome = false }
            tab(String(localized: "收入"), selected: isIncome) { isIncome = true }
        }
    }

    private func tab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.holoToolText : Color.holoToolTextSecondary)
                .padding(.bottom, 6)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(selected ? Color.holoToolText : Color.clear)
                        .frame(height: 2)
                }
                .frame(minHeight: 36, alignment: .bottom)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
