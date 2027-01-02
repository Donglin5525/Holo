//
//  QuickTagBar.swift
//  Holo
//
//  智能快捷标签栏
//  根据当前选中科目与输入内容，展示历史金额和名称标签
//  点击标签自动填充到记账表单
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// MARK: - Quick Tag Bar Style

/// 快捷标签栏呈现样式
enum QuickTagBarStyle {
    /// iOS 贴合系统键盘上方：44pt 纸本轻衬底条 + 上下发丝线
    case keyboardBar
    /// Mac 端紧贴名称输入框正下方：无外层底栏，紧凑单行
    case inline
}

// MARK: - Quick Tag Bar

/// 智能快捷标签栏（纯展示组件）
/// 数据由父视图传入，不持有标签状态
struct QuickTagBar: View {

    /// 标签数据（由父视图提供）
    let tags: [QuickTagItem]

    /// 当前输入关键词（用于实时联想命中高亮）
    var highlightQuery: String = ""

    /// 呈现样式（iOS 贴键盘 / Mac 输入框正下方内联）
    var style: QuickTagBarStyle = .keyboardBar

    /// 点击标签回调
    let onTagTap: (_ value: String, _ kind: QuickTagKind) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        if !tags.isEmpty {
            switch style {
            case .keyboardBar:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tags) { tag in
                            QuickTagChip(
                                item: tag,
                                highlightQuery: highlightQuery,
                                compact: false
                            ) {
                                onTagTap(tag.value, tag.kind)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .frame(height: 44)
                .background(
                    Color.holoToolBackground
                        .overlay(Color.holoToolInset.opacity(0.55))
                )
                .overlay(alignment: .top) {
                    HoloHairlineDivider()
                }
                .overlay(alignment: .bottom) {
                    HoloHairlineDivider()
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                .accessibilityIdentifier("transactionSheet.quickTagBar")

            case .inline:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(tags) { tag in
                            QuickTagChip(
                                item: tag,
                                highlightQuery: highlightQuery,
                                compact: true
                            ) {
                                onTagTap(tag.value, tag.kind)
                            }
                        }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 2)
                .transition(.opacity)
                .accessibilityIdentifier("transactionSheet.quickTagBar")
            }
        }
    }
}

extension Color {
    static var transactionKeypadTrayBackground: Color {
        Color.holoToolBackground
    }

    static var transactionQuickTagBarBackground: Color {
        Color.holoToolBackground
    }

    static var transactionQuickTagChipBackground: Color {
        Color.holoToolSurface
    }
}

// MARK: - Quick Tag Chip

/// 快捷标签胶囊视图
struct QuickTagChip: View {

    let item: QuickTagItem
    var highlightQuery: String = ""
    var compact: Bool = false
    let onTap: () -> Void

    private var chipFontSize: CGFloat {
        compact ? 12 : 13
    }

    private var foregroundColor: Color {
        item.isFallback ? .holoToolTextSecondary : .holoToolText
    }

    private var fillColor: Color {
        item.isFallback ? .holoToolInset : .holoToolSurface
    }

    private var borderLineWidth: CGFloat {
        item.isFallback ? 0.5 : 0.75
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                if case .amount = item.kind {
                    Image(systemName: "yensign")
                        .font(.system(size: 10, weight: .medium))
                }
                labelText
                    .lineLimit(1)
            }
            .foregroundColor(foregroundColor)
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, compact ? 4 : 6)
            .background(
                Capsule()
                    .fill(fillColor)
            )
            .overlay(
                Capsule()
                    .stroke(Color.holoToolBorder, lineWidth: borderLineWidth)
            )
            // 标签内容来自用户数据，横向滚动时按内容取宽，避免首字符被压缩裁掉
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(HoloPressStyle())
        .holoHover()
    }

    @ViewBuilder
    private var labelText: some View {
        let trimmed = highlightQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if item.kind == .note, !trimmed.isEmpty, let attributed = highlightedAttributedString(query: trimmed) {
            Text(attributed)
        } else {
            Text(item.value)
                .font(.system(size: chipFontSize, weight: .medium))
        }
    }

    private func highlightedAttributedString(query: String) -> AttributedString? {
        var attributed = AttributedString(item.value)
        attributed.font = .system(size: chipFontSize, weight: .medium)
        attributed.foregroundColor = foregroundColor

        guard let range = attributed.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return nil
        }
        attributed[range].foregroundColor = .holoToolAction
        attributed[range].font = .system(size: chipFontSize, weight: .semibold)
        return attributed
    }
}

// MARK: - Preview

#Preview {
    VStack {
        Spacer()
        QuickTagBar(
            tags: [
                QuickTagItem(value: "瑞幸咖啡", kind: .note, frequency: 8, isFallback: false),
                QuickTagItem(value: "星巴克", kind: .note, frequency: 5, isFallback: false),
                QuickTagItem(value: "美团外卖", kind: .note, frequency: 4, isFallback: true)
            ],
            highlightQuery: "瑞"
        ) { _, _ in }
    }
}
