//
//  ChatSlimCardPrimitives.swift
//  Holo
//
//  HoloAI 对话页瘦身公共原语（严格对齐 2026-12-20 拍板的 A+C 融合 V2 真机写实版原型）：
//  - ChatFocusCardShell：待确认焦点纸笺（16pt 圆角 / 26pt 暖纸眉条 / 1pt 细边 / 无阴影）
//  - ChatFocusActionBar：底部独立三按钮操作栏（取消 / 调整 / 朱砂实底确认）
//  - ChatSlimReceiptRow：已确认 54pt 无卡发丝线回执（直接落纸底，上下 0.5pt 细线）
//  - ChatFoldedStatusRow：已取消 / 已删除 34pt 无框灰字轻提示（仅已取消可重新打开）
//  - ChatCompactVisionStrip：单图 54pt 横向微图条 / 多图 48×48 横排 + 全屏原图预览
//

import SwiftUI
import ImageIO
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// MARK: - 1. 焦点纸笺外壳（取方向 C）

struct ChatFocusCardShell<HeaderTrailing: View, Content: View>: View {
    let headerTitle: String
    var headerTint: Color = .holoToolAction
    var borderColor: Color = .holoToolBorder
    var headerBackground: Color = .holoToolInset
    @ViewBuilder let headerTrailing: () -> HeaderTrailing
    @ViewBuilder let content: () -> Content

    init(
        headerTitle: String,
        headerTint: Color = .holoToolAction,
        borderColor: Color = .holoToolBorder,
        headerBackground: Color = .holoToolInset,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.headerTitle = headerTitle
        self.headerTint = headerTint
        self.borderColor = borderColor
        self.headerBackground = headerBackground
        self.headerTrailing = headerTrailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: HoloSpacing.sm) {
                Text(headerTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(headerTint)
                    .lineLimit(1)

                Spacer(minLength: HoloSpacing.xs)

                headerTrailing()
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 26)
            .background(headerBackground)
            .overlay(alignment: .bottom) {
                HoloHairlineDivider()
            }

            VStack(alignment: .leading, spacing: 9) {
                content()
            }
            .padding(.horizontal, 13)
            .padding(.top, 10)
            .padding(.bottom, 10)
        }
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        }
    }
}

extension ChatFocusCardShell where HeaderTrailing == EmptyView {
    init(
        headerTitle: String,
        headerTint: Color = .holoToolAction,
        borderColor: Color = .holoToolBorder,
        headerBackground: Color = .holoToolInset,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            headerTitle: headerTitle,
            headerTint: headerTint,
            borderColor: borderColor,
            headerBackground: headerBackground,
            headerTrailing: { EmptyView() },
            content: content
        )
    }
}

/// 焦点纸笺眉条右侧次要文字标签
struct ChatFocusMetaLabel: View {
    let text: String
    var color: Color = .holoToolTextSecondary

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

// MARK: - 2. 底部紧凑三按钮操作栏（取消 / 调整 / 主确认）

struct ChatFocusActionBar: View {
    var cancelTitle: String? = String(localized: "取消")
    var adjustTitle: String? = nil
    let confirmTitle: String
    var confirmBackground: Color = .holoToolAction
    var confirmForeground: Color = .holoToolOnAction
    var isDisabled: Bool = false
    var onCancel: (() -> Void)? = nil
    var onAdjust: (() -> Void)? = nil
    let onConfirm: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            if let cancelTitle, let onCancel {
                Button {
                    HapticManager.selection()
                    onCancel()
                } label: {
                    Text(cancelTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(Color.holoToolInset)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
            }

            if let adjustTitle, let onAdjust {
                Button {
                    HapticManager.selection()
                    onAdjust()
                } label: {
                    Text(adjustTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(Color.holoToolSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
            }

            Button {
                HapticManager.selection()
                onConfirm()
            } label: {
                Text(confirmTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(confirmForeground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(isDisabled ? confirmBackground.opacity(0.5) : confirmBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .layoutPriority(1)
        }
    }
}

// MARK: - 3. 已确认实体票根（2026-12-31 iOS 精修定稿：16pt 连续圆角 + 双层纸面 + 精准半圆咬口虚线 + 柔和科目微徽章，零中点）

/// 柔和科目色微徽章（单笔 30pt r=9；多笔合票 26pt r=7.5）
/// 统一走 categoryIconGlyph 渲染链（支持 Holo 线性资产图标、Emoji、SF Symbol 与兜底图标），绝不因非 SF Symbol 名字渲染成空方块。
struct ChatTicketGlyphBadge: View {
    let systemName: String
    let tint: Color
    var compact: Bool = false

    private var boxSize: CGFloat { compact ? 26 : 30 }
    private var cornerRadius: CGFloat { compact ? 7.5 : 9 }
    private var iconSize: CGFloat { compact ? 14 : 15.5 }

    private var normalizedIconName: String {
        let trimmed = systemName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "entity_tag" }
        return trimmed.hasPrefix("icon_") ? "entity_tag" : trimmed
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(tint.opacity(0.12))
            categoryIconGlyph(normalizedIconName, size: iconSize, color: tint)
        }
        .frame(width: boxSize, height: boxSize)
    }
}

/// 精排等宽金额视图（单笔 20pt / 多笔 17pt；¥ 13pt 轻色贴齐基线；支出纯净无负号，收入苔绿带 +）
struct ChatTicketAmountView: View {
    let amount: String
    var isIncome: Bool = false
    var compact: Bool = false

    private var numberSize: CGFloat { compact ? 17 : 20 }
    private var primaryColor: Color { isIncome ? .holoToolSuccess : .holoToolText }
    private var symbolColor: Color { isIncome ? .holoToolSuccess.opacity(0.85) : .holoToolTextSecondary.opacity(0.72) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1.5) {
            if isIncome {
                Text("+")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(primaryColor)
            }
            Text("¥")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(symbolColor)
            Text(amount)
                .font(.system(size: numberSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(primaryColor)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// 实体票根中轴：左右精准 5.5pt 半径内凹半圆咬口 + 3.5pt 虚线撕痕
struct ChatTicketNotchDivider: View {
    private let notchRadius: CGFloat = 5.5

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Color.holoToolSurface
                Color.holoToolInset.opacity(0.62)
            }

            GeometryReader { geo in
                let midY = geo.size.height / 2
                let width = geo.size.width

                // 中轴虚线（左右避开半圆咬口）
                Path { path in
                    path.move(to: CGPoint(x: 11, y: midY))
                    path.addLine(to: CGPoint(x: max(11, width - 11), y: midY))
                }
                .stroke(
                    Color.holoToolBorder,
                    style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [3.5, 3.5])
                )

                // 左内凹半圆咬口（底色与对话纸底严丝合缝）
                Circle()
                    .fill(Color.holoToolBackground)
                    .frame(width: notchRadius * 2, height: notchRadius * 2)
                    .overlay {
                        Circle()
                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                    }
                    .position(x: 0, y: midY)

                // 右内凹半圆咬口
                Circle()
                    .fill(Color.holoToolBackground)
                    .frame(width: notchRadius * 2, height: notchRadius * 2)
                    .overlay {
                        Circle()
                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                    }
                    .position(x: width, y: midY)
            }
        }
        .frame(height: 12)
        .clipped()
    }
}

/// 实体票根外框容器（16pt 连续圆角 + 0.5pt 暖灰描边 + 上下双层纸面）
struct ChatTicketShell<Top: View, Foot: View>: View {
    @ViewBuilder let top: () -> Top
    @ViewBuilder let foot: () -> Foot

    var body: some View {
        VStack(spacing: 0) {
            top()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.holoToolSurface)

            ChatTicketNotchDivider()

            foot()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.holoToolInset.opacity(0.62))
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
        }
        .padding(.vertical, 3)
    }
}

struct ChatTicketPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 单项已确认实体票根（全家族回执统一底座：记账 / 待办 / 习惯 / 预算 / 纪念日 / 体重 / 心情）
struct ChatSlimReceiptRow: View {
    let dotColor: Color
    var iconName: String? = nil
    var iconTint: Color? = nil
    let title: String
    var subtitle: String? = nil
    var badgeText: String? = nil
    var footerLeadingText: String? = nil
    var footerLeadingMuted: Bool = false
    var footerTrailingText: String? = nil
    var footerTrailingSecondary: String? = nil
    var signals: [HoloStatusSignal] = []
    var signalActionTitle: String? = nil
    var onSignalAction: (() -> Void)? = nil
    let trailingText: String
    var trailingColor: Color = .holoToolText
    var trailingIsMonospaced: Bool = true
    var amountDisplay: (amount: String, isIncome: Bool)? = nil
    var showsCheckmark: Bool = true
    var showsTopDivider: Bool = true
    var showsBottomDivider: Bool = true
    var onTap: (() -> Void)? = nil

    private var effectiveTint: Color { iconTint ?? dotColor }

    private var effectiveFootLeading: String? {
        if let footerLeadingText { return footerLeadingText }
        return subtitle
    }

    var body: some View {
        Group {
            if let onTap {
                Button {
                    HapticManager.selection()
                    onTap()
                } label: {
                    ticketContent
                }
                .buttonStyle(ChatTicketPressStyle())
            } else {
                ticketContent
            }
        }
    }

    private var ticketContent: some View {
        ChatTicketShell {
            HStack(alignment: .center, spacing: 10) {
                if let iconName, !iconName.isEmpty {
                    ChatTicketGlyphBadge(systemName: iconName, tint: effectiveTint)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let badgeText, !badgeText.isEmpty {
                        Text(badgeText)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let amountDisplay {
                    ChatTicketAmountView(amount: amountDisplay.amount, isIncome: amountDisplay.isIncome)
                } else {
                    Text(trailingText)
                        .font(.system(size: trailingIsMonospaced ? 15 : 13.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(trailingColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.top, 13)
            .padding(.bottom, 12)
            .padding(.leading, iconName != nil ? 13 : 16)
            .padding(.trailing, 16)
        } foot: {
            ticketFooter
        }
    }

    private var ticketFooter: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                if let leading = effectiveFootLeading, !leading.isEmpty {
                    Text(leading)
                        .font(.system(size: 12, weight: footerLeadingMuted ? .regular : .medium))
                        .foregroundStyle(footerLeadingMuted ? Color.holoToolTextSecondary.opacity(0.78) : Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                ForEach(signals.prefix(2)) { signal in
                    Text(signal.text)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(signalForeground(signal.tone))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(signalBackground(signal.tone), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if let actionTitle = signalActionTitle, let onSignalAction {
                    Button {
                        HapticManager.selection()
                        onSignalAction()
                    } label: {
                        Text(actionTitle)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolAction)
                    }
                    .buttonStyle(.plain)
                }

                if let secondary = footerTrailingSecondary, !secondary.isEmpty {
                    Text(secondary)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.78))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let trailing = footerTrailingText, !trailing.isEmpty {
                    Text(trailing)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.78))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.top, 7)
        .padding(.bottom, 10)
        .padding(.leading, 15)
        .padding(.trailing, 16)
    }

    private func signalForeground(_ tone: HoloStatusSignalTone) -> Color {
        switch tone {
        case .warning: return .holoToolWarning
        case .error: return .holoToolError
        case .success: return .holoToolSuccess
        case .info: return .holoToolInfo
        case .neutral: return .holoToolTextSecondary
        }
    }

    private func signalBackground(_ tone: HoloStatusSignalTone) -> Color {
        switch tone {
        case .warning: return Color.holoToolWarning.opacity(0.11)
        case .error: return Color.holoToolError.opacity(0.11)
        case .success: return Color.holoToolSuccess.opacity(0.11)
        case .info: return Color.holoToolInfo.opacity(0.10)
        case .neutral: return Color.holoToolBorder.opacity(0.55)
        }
    }
}

/// 多笔合并实体票根：同一轮对话连记多笔已入账交易自动合进一张小票，底栏左右留白分列账户与总计（零中点）
struct ChatTicketBatchTransactionCard: View {
    struct Entry: Identifiable {
        let id: String
        let data: TransactionCardData
        let iconName: String
        let iconTint: Color
        let title: String
        let categoryLabel: String?
        let formattedAmount: String
        let isIncome: Bool
    }

    let entries: [Entry]
    let accountLabel: String?
    let totalAmountText: String
    let isAllIncome: Bool
    var onTapEntry: ((TransactionCardData) -> Void)? = nil

    var body: some View {
        ChatTicketShell {
            VStack(spacing: 10) {
                ForEach(entries) { entry in
                    Button {
                        HapticManager.selection()
                        onTapEntry?(entry.data)
                    } label: {
                        HStack(alignment: .center, spacing: 10) {
                            ChatTicketGlyphBadge(
                                systemName: entry.iconName,
                                tint: entry.iconTint,
                                compact: true
                            )

                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(entry.title)
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundStyle(Color.holoToolText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                if let cat = entry.categoryLabel, !cat.isEmpty {
                                    Text(cat)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            ChatTicketAmountView(
                                amount: entry.formattedAmount,
                                isIncome: entry.isIncome,
                                compact: true
                            )
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 13)
            .padding(.bottom, 12)
            .padding(.leading, 13)
            .padding(.trailing, 16)
        } foot: {
            HStack(alignment: .center, spacing: 8) {
                if let accountLabel, !accountLabel.isEmpty {
                    Text(accountLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.78))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(String(localized: "共 \(entries.count) 笔"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.78))
                    Text("\(isAllIncome ? "+" : "")¥\(totalAmountText)")
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(isAllIncome ? Color.holoToolSuccess : Color.holoToolText)
                }
            }
            .padding(.top, 7)
            .padding(.bottom, 10)
            .padding(.leading, 15)
            .padding(.trailing, 16)
        }
    }
}

private struct ChatSlimRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.holoToolInset : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - 4. 已取消 / 已删除 34pt 无框灰字轻提示（仅已取消可重新打开）

struct ChatFoldedStatusRow: View {
    let text: String
    var onReopen: (() -> Void)? = nil
    var showsBottomDivider: Bool = true

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.82))
                .strikethrough()
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if let onReopen {
                Button {
                    HapticManager.selection()
                    onReopen()
                } label: {
                    Text(String(localized: "重新打开"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.holoToolInfo)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 34)
        .overlay(alignment: .bottom) {
            if showsBottomDivider {
                HoloHairlineDivider()
            }
        }
    }
}

// MARK: - 5. 紧凑截图缩略图条（单图 54pt 横条 / 多图 48×48 横排 + 全屏原图预览）

struct ChatCompactVisionStrip: View {
    let urls: [URL]
    var hintText: String? = nil

    @State private var viewingImage: ViewerItem? = nil

    private struct ViewerItem: Identifiable {
        let id: URL
        var url: URL { id }
    }

    var body: some View {
        Group {
            if urls.count == 1, let onlyURL = urls.first {
                Button {
                    HapticManager.selection()
                    viewingImage = ViewerItem(id: onlyURL)
                } label: {
                    HStack(spacing: 9) {
                        DownsampledVisionThumb(url: onlyURL, width: 50, height: 42, cornerRadius: 8)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "识别的图片"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color.holoToolText)
                                .lineLimit(1)
                            Text(hintText ?? String(localized: "点击查看原图"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .lineLimit(1)
                        }

                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .padding(.leading, 2)
                    }
                    .padding(.leading, 6)
                    .padding(.trailing, 11)
                    .padding(.vertical, 6)
                    .frame(height: 54)
                    .background(Color.holoToolInset)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "识别的图片，点击查看原图"))
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(urls.prefix(3).enumerated()), id: \.offset) { idx, itemURL in
                        Button {
                            HapticManager.selection()
                            viewingImage = ViewerItem(id: itemURL)
                        } label: {
                            DownsampledVisionThumb(url: itemURL, width: 48, height: 48, cornerRadius: 10)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "第 \(idx + 1) 张识别图片，点击查看原图"))
                    }
                }
            }
        }
        #if canImport(UIKit)
        .fullScreenCover(item: $viewingImage) { item in
            ChatVisionFullImageViewer(url: item.url)
        }
        #else
        .sheet(item: $viewingImage) { item in
            ChatVisionFullImageViewer(url: item.url)
                .frame(minWidth: 480, minHeight: 560)
        }
        #endif
    }
}

private struct DownsampledVisionThumb: View {
    let url: URL
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat

    #if canImport(UIKit)
    @State private var image: UIImage?
    #else
    @State private var image: NSImage?
    #endif

    var body: some View {
        Group {
            if let image {
                #if canImport(UIKit)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                #else
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                #endif
            } else {
                Color.holoToolSurface
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
        }
        .task(id: url) {
            let fileURL = url
            image = await Task.detached(priority: .utility) {
                ChatVisionImageLoader.downsample(at: fileURL, maxPixel: 300)
            }.value
        }
    }
}

private struct ChatVisionFullImageViewer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    #if canImport(UIKit)
    @State private var image: UIImage?
    #else
    @State private var image: NSImage?
    #endif

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let image {
                #if canImport(UIKit)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(16)
                #else
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(16)
                #endif
            } else {
                ProgressView()
                    .tint(.white)
            }

            VStack {
                HStack {
                    Text(String(localized: "原图预览"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.9))
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Text(String(localized: "关闭"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                Spacer()
            }
        }
        .onTapGesture { dismiss() }
        .task(id: url) {
            let fileURL = url
            image = await Task.detached(priority: .userInitiated) {
                ChatVisionImageLoader.downsample(at: fileURL, maxPixel: 2200)
            }.value
        }
    }
}

enum ChatVisionImageLoader {
    #if canImport(UIKit)
    nonisolated static func downsample(at url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }
    #else
    nonisolated static func downsample(at url: URL, maxPixel: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
    #endif
}
