//
//  FinanceTagChip.swift
//  Holo
//
//  共用财务标签胶囊与流式布局组件（供记一笔、截图复核、标签选择器与详情复用）
//

import SwiftUI

struct FinanceTagChip: View {
    let title: String
    var isObject: Bool = false
    var isSelected: Bool = false
    var isDashed: Bool = false
    var compact: Bool = false
    /// 名字后面的辅助小字（如统计筛选里的本期金额）；nil 不显示
    var amountText: String? = nil
    var onTap: (() -> Void)? = nil

    var body: some View {
        Group {
            if let onTap {
                Button(action: onTap) { content }
                    .buttonStyle(.plain)
            } else {
                content
            }
        }
    }

    private var content: some View {
        HStack(spacing: 5) {
            if isObject {
                Circle()
                    .fill(isSelected ? Color.holoToolAction : Color.holoToolTextSecondary)
                    .frame(width: 5, height: 5)
            }
            Text(title)
                .font(.system(size: compact ? 12 : 13, weight: isSelected ? .medium : .regular))
                .lineLimit(1)
            if let amountText {
                Text(amountText)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? Color.holoToolBackground.opacity(0.85) : Color.holoToolTextSecondary)
                    .padding(.leading, 3)
            }
        }
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, compact ? 9 : 11)
        .padding(.vertical, compact ? 5 : 6)
        .background(
            Capsule()
                .fill(backgroundColor)
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    borderColor,
                    style: isDashed
                        ? StrokeStyle(lineWidth: 0.8, dash: [3, 2])
                        : StrokeStyle(lineWidth: 0.6)
                )
        )
        .contentShape(Capsule())
    }

    private var foregroundColor: Color {
        if isDashed { return .holoToolAction }
        if isSelected { return .holoToolBackground }
        return .holoToolText
    }

    private var backgroundColor: Color {
        if isDashed { return Color.holoToolAction.opacity(0.08) }
        if isSelected { return .holoToolText }
        return .clear
    }

    private var borderColor: Color {
        if isDashed { return .holoToolAction }
        if isSelected { return .holoToolText }
        return isObject ? Color.holoToolText.opacity(0.35) : Color.holoToolBorder
    }
}

struct FinanceTagFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : x, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
