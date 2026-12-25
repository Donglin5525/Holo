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

// MARK: - 3. 已确认 54pt 无卡发丝线回执（取方向 A：剥壳落纸）

struct ChatSlimReceiptRow: View {
    let dotColor: Color
    let title: String
    var subtitle: String? = nil
    var badgeText: String? = nil
    var signals: [HoloStatusSignal] = []
    var signalActionTitle: String? = nil
    var onSignalAction: (() -> Void)? = nil
    let trailingText: String
    var trailingColor: Color = .holoToolText
    var trailingIsMonospaced: Bool = true
    var showsCheckmark: Bool = true
    var showsTopDivider: Bool = true
    var showsBottomDivider: Bool = true
    var onTap: (() -> Void)? = nil

    private var hasSignals: Bool {
        !signals.isEmpty || (signalActionTitle != nil && onSignalAction != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: hasSignals ? 5 : 0) {
            if let onTap {
                Button {
                    HapticManager.selection()
                    onTap()
                } label: {
                    rowContent(showsChevron: true)
                }
                .buttonStyle(ChatSlimRowPressStyle())
            } else {
                rowContent(showsChevron: false)
            }

            if hasSignals {
                HoloStatusSignalStrip(
                    signals: signals,
                    leadingInset: 15,
                    actionTitle: signalActionTitle,
                    onAction: onSignalAction
                )
                .padding(.horizontal, 2)
                .padding(.bottom, 8)
                .contentShape(Rectangle())
                .onTapGesture {
                    if let onTap {
                        HapticManager.selection()
                        onTap()
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if showsTopDivider {
                HoloHairlineDivider()
            }
        }
        .overlay(alignment: .bottom) {
            if showsBottomDivider {
                HoloHairlineDivider()
            }
        }
    }

    private func rowContent(showsChevron: Bool) -> some View {
        HStack(alignment: .center, spacing: 9) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let badgeText, !badgeText.isEmpty {
                        Text(badgeText)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.holoToolInset)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Text(trailingText)
                    .font(.system(size: trailingIsMonospaced ? 14 : 11.5, weight: trailingIsMonospaced ? .semibold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(trailingColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if showsCheckmark {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolSuccess)
                }

                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.65))
                }
            }
        }
        .padding(.top, 9)
        .padding(.bottom, hasSignals ? 2 : 9)
        .padding(.horizontal, 2)
        .frame(minHeight: hasSignals ? 38 : 52)
        .contentShape(Rectangle())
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
