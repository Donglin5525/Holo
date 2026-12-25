//
//  HoloPaperDialogs.swift
//  Holo
//
//  纸感通用容器与状态件（2026-12-02 精简通用底座）：
//  确认弹窗（.holoConfirmDialog）、选择抽屉（HoloOptionSheet + HoloFittedSheetModifier）、
//  带外框分段（HoloBoxedSegment）、纸感骨架块（HoloSkeletonBlock）、页面错误态（HoloErrorState）。
//

import SwiftUI

// MARK: - 确认弹窗

enum HoloDialogRole { case normal, destructive }

extension View {
    func holoConfirmDialog(
        isPresented: Binding<Bool>,
        title: String,
        message: String,
        cancelTitle: String = "取消",
        confirmTitle: String,
        role: HoloDialogRole = .normal,
        onConfirm: @escaping () -> Void
    ) -> some View {
        modifier(
            HoloConfirmDialogModifier(
                isPresented: isPresented,
                title: title,
                message: message,
                cancelTitle: cancelTitle,
                confirmTitle: confirmTitle,
                role: role,
                onConfirm: onConfirm
            )
        )
    }
}

private struct HoloConfirmDialogModifier: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let message: String
    let cancelTitle: String
    let confirmTitle: String
    let role: HoloDialogRole
    let onConfirm: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if isPresented {
                    ZStack {
                        Color.black.opacity(0.38)
                            .ignoresSafeArea()
                            .onTapGesture { isPresented = false }
                        card
                            .padding(.horizontal, 36)
                            .frame(maxWidth: 340)
                    }
                    .transition(.opacity)
                    .onAppear { if role == .destructive { HapticManager.warning() } }
                    .accessibilityAddTraits(.isModal)
                }
            }
            .animation(HoloAnimation.resolved(HoloAnimation.standard, reduceMotion: reduceMotion), value: isPresented)
    }

    private var card: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text(title)
                    .font(.holoEditorialSerifFixed(size: 18, bold: true))
                    .foregroundStyle(Color.holoInkDeep)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 16)
            Rectangle().fill(Color.holoRuleStrong).frame(height: HoloPaperMetrics.hairline)
            HStack(spacing: 0) {
                dialogButton(cancelTitle, color: .holoInkDeep, weight: .regular) { isPresented = false }
                Rectangle().fill(Color.holoRuleStrong).frame(width: HoloPaperMetrics.hairline)
                dialogButton(
                    confirmTitle,
                    color: role == .destructive ? .holoToolError : .holoInkDeep,
                    weight: .semibold
                ) {
                    isPresented = false
                    onConfirm()
                }
            }
            .frame(height: 46)
        }
        .background(
            RoundedRectangle(cornerRadius: HoloPaperMetrics.dialogCornerRadius, style: .continuous)
                .fill(Color.holoToolSurface)
        )
        .clipShape(RoundedRectangle(cornerRadius: HoloPaperMetrics.dialogCornerRadius, style: .continuous))
    }

    private func dialogButton(
        _ title: String,
        color: Color,
        weight: Font.Weight,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: weight))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
    }
}

// MARK: - 选择类底部抽屉

struct HoloOptionSheetItem: Identifiable, Equatable {
    let id: String
    var title: String
    var detail: String? = nil
    var isSelected: Bool = false
    var showsChevron: Bool = false
}

struct HoloOptionSheet: View {
    let title: String
    let items: [HoloOptionSheetItem]
    var footerItems: [HoloOptionSheetItem] = []
    var primaryTitle: String? = nil
    var onPrimary: (() -> Void)? = nil
    let onSelect: (HoloOptionSheetItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.holoEditorialSerifFixed(size: 21, bold: true))
                .foregroundStyle(Color.holoInkDeep)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                Button {
                    HapticManager.selection()
                    onSelect(item)
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(Color.holoInkDeep)
                            if let detail = item.detail {
                                Text(detail)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Color.holoToolTextSecondary)
                            }
                        }
                        Spacer(minLength: 8)
                        if item.isSelected {
                            Image(systemName: "checkmark").font(.system(size: 17)).foregroundStyle(Color.holoInkDeep)
                        } else if item.showsChevron {
                            Image(systemName: "chevron.right").font(.system(size: 13)).foregroundStyle(Color.holoInkSoft)
                        }
                    }
                    .padding(.vertical, 13)
                    .frame(maxWidth: .infinity, minHeight: HoloPaperMetrics.hitTarget, alignment: .leading)
                    .contentShape(Rectangle())
                    .overlay(alignment: .top) {
                        Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
                    }
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : .isButton)
            }
            if !footerItems.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(footerItems.enumerated()), id: \.element.id) { index, item in
                        Button {
                            HapticManager.selection()
                            onSelect(item)
                        } label: {
                            Text(item.title)
                                .font(.system(size: 15))
                                .foregroundStyle(Color.holoAlmanacInk)
                                .frame(maxWidth: .infinity, minHeight: HoloPaperMetrics.hitTarget)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HoloPressStyle())
                        if index < footerItems.count - 1 {
                            Rectangle().fill(Color.holoRule).frame(width: HoloPaperMetrics.hairline)
                        }
                    }
                }
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
                }
                .padding(.top, 2)
            }
            if let primaryTitle, let onPrimary {
                Button(primaryTitle, action: onPrimary)
                    .buttonStyle(HoloPaperButtonStyle(kind: .accent, fillsWidth: true))
                    .padding(.top, 18)
            }
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, 10)
        .padding(.bottom, 26)
        .modifier(HoloFittedSheetModifier())
    }
}

private struct HoloSheetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct HoloFittedSheetModifier: ViewModifier {
    @State private var height: CGFloat = 320

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { proxy in
                Color.clear.preference(key: HoloSheetHeightKey.self, value: proxy.size.height)
            })
            .onPreferenceChange(HoloSheetHeightKey.self) { if $0 > 0 { height = $0 } }
            .presentationDetents([.height(height)])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(HoloPaperMetrics.sheetCornerRadius)
            .presentationBackground(Color.holoToolBackground)
    }
}

// MARK: - 带外框分段、纸感骨架块、错误态

struct HoloBoxedSegment<SegmentKey: Hashable>: View {
    let items: [HoloSegmentItem<SegmentKey>]
    @Binding var selection: SegmentKey

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                let isOn = selection == item.key
                Button {
                    guard !isOn else { return }
                    HapticManager.selection()
                    selection = item.key
                } label: {
                    Text(item.title)
                        .font(.system(size: 13))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                        .foregroundStyle(isOn ? Color.holoToolBackground : Color.holoToolTextSecondary)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isOn ? Color.holoInkDeep : Color.clear)
                        )
                        .frame(minHeight: HoloPaperMetrics.hitTarget - 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.holoRuleStrong, lineWidth: HoloPaperMetrics.hairline)
        )
    }
}

struct HoloSkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat
    var radius: CGFloat = 3
    @State private var bright = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.holoSkeletonFill)
            .frame(width: width, height: height)
            .opacity(reduceMotion ? 0.7 : (bright ? 1 : 0.45))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: HoloPaperMetrics.skeletonPulse).repeatForever(autoreverses: true)) {
                    bright = true
                }
            }
            .accessibilityHidden(true)
    }
}

struct HoloErrorState: View {
    let line: String
    var detail: String? = nil
    var retryTitle: String? = nil
    var onRetry: (() -> Void)? = nil
    var secondaryTitle: String? = nil
    var onSecondary: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(line)
                .font(.holoEditorialSerifFixed(size: 20))
                .foregroundStyle(Color.holoAlmanacInk)
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.system(size: 13))
                    .lineSpacing(5)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.top, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 22) {
                if let retryTitle, let onRetry {
                    Button(retryTitle, action: onRetry).buttonStyle(.holoPaperInkSmall)
                }
                if let secondaryTitle, let onSecondary {
                    Button(secondaryTitle, action: onSecondary).buttonStyle(HoloTextLinkButtonStyle(fontSize: 13.5))
                }
            }
            .padding(.top, 28)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 日期选项弹层

/// 日期选项弹层（2026-12-13 页面风格统一样板间设立；T2 选项弹层的日期版）：
/// 统一弹层头 + 右上「今天」+ 图形日历 + 贴底「完成」。与截图记账的
/// `ReceiptReviewDatePickerSheet` 同构，新页面一律用这一个。
struct HoloDateOptionSheet: View {
    let title: String
    @Binding var date: Date
    @Environment(\.dismiss) private var dismiss
    @State private var draftDate: Date

    init(_ title: String, date: Binding<Date>) {
        self.title = title
        self._date = date
        self._draftDate = State(initialValue: date.wrappedValue)
    }

    var body: some View {
        HoloSheetScaffold(
            title: title,
            onClose: { dismiss() },
            trailingTitle: String(localized: "今天"),
            trailingAction: {
                withAnimation(HoloAnimation.standard) {
                    draftDate = Date()
                }
            },
            primaryTitle: String(localized: "完成"),
            primaryAction: {
                date = draftDate
                dismiss()
            },
            footerShowsDivider: false
        ) {
            ScrollView(showsIndicators: false) {
                DatePicker("", selection: $draftDate, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .environment(\.locale, SeedLanguage.current.displayLocale)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.top, HoloSpacing.sm)
                    .padding(.bottom, HoloSpacing.sm)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .presentationDetents([.height(520), .large])
    }
}
