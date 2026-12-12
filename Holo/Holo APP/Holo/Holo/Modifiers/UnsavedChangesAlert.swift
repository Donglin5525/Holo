//
//  UnsavedChangesAlert.swift
//  Holo
//
//  全 App 统一底锚定确认与操作浮层：
//  - UnsavedChangesAlert / .unsavedChangesAlert(...)：新建/编辑抽屉的退出确认；
//  - .holoBottomConfirm(...)：二元确认（删除、放弃、撤销、重录、清理等）；
//  - .holoBottomActionSheet(...)：多选项底部操作卡（2+ 非取消操作 + 取消）。
//
//  设计目标：
//  - 页面/抽屉层级默认用 `.overlay` 锚定在当前抽屉内部底部，严格跟随 200pt/360pt/全屏等
//    各种高度抽屉，杜绝系统 `.alert` 与 iOS 26 `.confirmationDialog` 浮在半空中的问题；
//  - 行/卡片层级（List/ScrollView 内小控件）传 `presentation: .sheet`，以自适应高度贴底
//    sheet 呈现，既不裁切在行内也不浮空；
//  - 弹出时自动收起键盘，零 UIKit 失焦竞态。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 通用底锚定确认 / 操作数据模型

/// 底锚定确认/操作卡的呈现方式
enum HoloBottomSheetPresentation {
    /// 锚定在当前页面或抽屉内部底部（推荐用于全页与抽屉根节点）
    case overlay
    /// 以贴底自适应 sheet 呈现（用于 List / ScrollView 内的行或卡片组件，避免被行高裁切）
    case sheet
}

/// 底部操作卡的单个按钮项
struct HoloBottomAction: Identifiable {
    enum ActionRole {
        case normal
        case destructive
        case cancel
    }

    let id = UUID()
    let title: String
    let role: ActionRole
    let accessibilityIdentifier: String?
    let action: () -> Void

    init(
        _ title: String,
        role: ActionRole = .normal,
        accessibilityIdentifier: String? = nil,
        action: @escaping () -> Void = {}
    ) {
        self.title = title
        self.role = role
        self.accessibilityIdentifier = accessibilityIdentifier
        self.action = action
    }
}

// MARK: - 统一底锚定确认卡（二元确认：取消 + 主确认）

struct HoloBottomConfirmModifier: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let message: String?
    let cancelTitle: String
    let confirmTitle: String
    let confirmRole: HoloBottomAction.ActionRole
    let presentation: HoloBottomSheetPresentation
    let cancelIdentifier: String?
    let confirmIdentifier: String?
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measuredSheetHeight: CGFloat = 0
    @State private var didConfirmInSheet = false

    func body(content: Content) -> some View {
        switch presentation {
        case .overlay:
            content
                .overlay {
                    if isPresented {
                        ZStack(alignment: .bottom) {
                            Color.black.opacity(0.32)
                                .ignoresSafeArea()
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    dismissWithCancel()
                                }
                                .accessibilityHidden(true)

                            confirmCard(inSheet: false)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .move(edge: .bottom).combined(with: .opacity)
                                )
                        }
                        .ignoresSafeArea(.keyboard)
                        .accessibilityAddTraits(.isModal)
                    }
                }
                .animation(reduceMotion ? nil : HoloAnimation.quick, value: isPresented)
                .onChange(of: isPresented) { _, presented in
                    guard presented else { return }
                    resignKeyboardIfNeeded()
                }

        case .sheet:
            content
                .sheet(
                    isPresented: $isPresented,
                    onDismiss: {
                        if didConfirmInSheet {
                            didConfirmInSheet = false
                            onConfirm()
                        } else {
                            onCancel()
                        }
                    }
                ) {
                    confirmCard(inSheet: true)
                        #if os(macOS)
                        .frame(minWidth: 380, idealWidth: 420, maxWidth: 440)
                        .background(Color.holoToolSurface)
                        #endif
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                            if height > 0 {
                                measuredSheetHeight = height
                            }
                        }
                        .presentationDetents([.height(max(measuredSheetHeight, estimatedSheetHeight))])
                        .presentationDragIndicator(.hidden)
                        .presentationBackground(Color.holoToolSurface)
                        .presentationCornerRadius(22)
                }
                .onChange(of: isPresented) { _, presented in
                    guard presented else { return }
                    didConfirmInSheet = false
                    resignKeyboardIfNeeded()
                }
        }
    }

    private var estimatedSheetHeight: CGFloat {
        let hasMessage = !(message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasMessage ? 186 : 148
    }

    private func confirmCard(inSheet: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
                .fixedSize(horizontal: false, vertical: true)

            if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(message)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }

            HStack(spacing: 10) {
                Button {
                    dismissWithCancel()
                } label: {
                    Text(cancelTitle)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.holoToolInset)
                        )
                }
                .buttonStyle(HoloPressStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(cancelIdentifier ?? "holoBottomConfirm.cancel")

                Button(role: confirmRole == .destructive ? .destructive : nil) {
                    if presentation == .sheet {
                        didConfirmInSheet = true
                        isPresented = false
                    } else {
                        isPresented = false
                        onConfirm()
                    }
                } label: {
                    Text(confirmTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.holoToolOnAction)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(confirmRole == .destructive ? Color.holoToolError : Color.holoToolAction)
                        )
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityIdentifier(confirmIdentifier ?? "holoBottomConfirm.confirm")
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        .frame(maxWidth: inSheet ? .infinity : 460)
        #endif
        .background {
            if !inSheet {
                UnevenRoundedRectangle(
                    topLeadingRadius: 22,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 22,
                    style: .continuous
                )
                .fill(Color.holoToolSurface)
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .overlay(alignment: .top) {
            if !inSheet {
                UnevenRoundedRectangle(
                    topLeadingRadius: 22,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 22,
                    style: .continuous
                )
                .stroke(Color.holoToolBorder, lineWidth: 0.5)
                .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    private func dismissWithCancel() {
        if presentation == .sheet {
            didConfirmInSheet = false
            isPresented = false
        } else {
            isPresented = false
            onCancel()
        }
    }
}

// MARK: - 统一底锚定多选项操作卡（2+ 操作项 + 取消）

struct HoloBottomActionSheetModifier: ViewModifier {
    @Binding var isPresented: Bool
    let title: String?
    let message: String?
    let cancelTitle: String
    let presentation: HoloBottomSheetPresentation
    let actions: () -> [HoloBottomAction]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measuredSheetHeight: CGFloat = 0

    func body(content: Content) -> some View {
        switch presentation {
        case .overlay:
            content
                .overlay {
                    if isPresented {
                        let resolved = actions()
                        ZStack(alignment: .bottom) {
                            Color.black.opacity(0.32)
                                .ignoresSafeArea()
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    isPresented = false
                                }
                                .accessibilityHidden(true)

                            actionCard(resolvedActions: resolved, inSheet: false)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .move(edge: .bottom).combined(with: .opacity)
                                )
                        }
                        .ignoresSafeArea(.keyboard)
                        .accessibilityAddTraits(.isModal)
                    }
                }
                .animation(reduceMotion ? nil : HoloAnimation.quick, value: isPresented)
                .onChange(of: isPresented) { _, presented in
                    guard presented else { return }
                    resignKeyboardIfNeeded()
                }

        case .sheet:
            content
                .sheet(isPresented: $isPresented) {
                    let resolved = actions()
                    actionCard(resolvedActions: resolved, inSheet: true)
                        #if os(macOS)
                        .frame(minWidth: 360, idealWidth: 400, maxWidth: 440)
                        .background(Color.holoToolSurface)
                        #endif
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                            if height > 0 {
                                measuredSheetHeight = height
                            }
                        }
                        .presentationDetents([.height(max(measuredSheetHeight, estimatedHeight(for: resolved)))])
                        .presentationDragIndicator(.hidden)
                        .presentationBackground(Color.holoToolSurface)
                        .presentationCornerRadius(22)
                }
                .onChange(of: isPresented) { _, presented in
                    guard presented else { return }
                    resignKeyboardIfNeeded()
                }
        }
    }

    private func estimatedHeight(for resolved: [HoloBottomAction]) -> CGFloat {
        let nonCancelCount = resolved.filter { $0.role != .cancel }.count
        let hasTitle = !(title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasMessage = !(message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        var h: CGFloat = 34 // top + bottom padding
        if hasTitle { h += 26 }
        if hasMessage { h += 34 }
        if hasTitle || hasMessage { h += 12 }
        h += CGFloat(max(nonCancelCount, 1)) * 48
        h += 10 + 44 // cancel gap + cancel button
        return min(h, 480)
    }

    private func actionCard(resolvedActions: [HoloBottomAction], inSheet: Bool) -> some View {
        let mainActions = resolvedActions.filter { $0.role != .cancel }
        let cancelAction = resolvedActions.first { $0.role == .cancel }

        return VStack(alignment: .leading, spacing: 0) {
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(message)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, title == nil ? 0 : 6)
            }

            VStack(spacing: 0) {
                ForEach(Array(mainActions.enumerated()), id: \.element.id) { idx, item in
                    Button(role: item.role == .destructive ? .destructive : nil) {
                        isPresented = false
                        item.action()
                    } label: {
                        Text(item.title)
                            .font(.system(size: 15.5, weight: item.role == .destructive ? .semibold : .medium))
                            .foregroundStyle(item.role == .destructive ? Color.holoToolError : Color.holoToolText)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HoloPressStyle())
                    .accessibilityIdentifier(item.accessibilityIdentifier ?? "holoBottomAction.\(idx)")

                    if idx < mainActions.count - 1 {
                        Rectangle()
                            .fill(Color.holoToolBorder.opacity(0.6))
                            .frame(height: 0.5)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.holoToolBackground)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.top, (title != nil || message != nil) ? 14 : 0)

            Button {
                isPresented = false
                cancelAction?.action()
            } label: {
                Text(cancelAction?.title ?? cancelTitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.holoToolInset)
                    )
            }
            .buttonStyle(HoloPressStyle())
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier(cancelAction?.accessibilityIdentifier ?? "holoBottomAction.cancel")
            .padding(.top, 10)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        .frame(maxWidth: inSheet ? .infinity : 460)
        #endif
        .background {
            if !inSheet {
                UnevenRoundedRectangle(
                    topLeadingRadius: 22,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 22,
                    style: .continuous
                )
                .fill(Color.holoToolSurface)
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .overlay(alignment: .top) {
            if !inSheet {
                UnevenRoundedRectangle(
                    topLeadingRadius: 22,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 22,
                    style: .continuous
                )
                .stroke(Color.holoToolBorder, lineWidth: 0.5)
                .ignoresSafeArea(edges: .bottom)
            }
        }
    }
}

private func resignKeyboardIfNeeded() {
    #if canImport(UIKit)
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil,
        from: nil,
        for: nil
    )
    #endif
}

// MARK: - 未保存修改确认浮层（复用底锚定确认卡）

/// 未保存修改确认浮层 Modifier
/// 当用户尝试退出编辑抽屉且确实有未保存内容时，在当前抽屉内部底部弹出确认卡。
struct UnsavedChangesAlert: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let message: String
    let confirmTitle: String
    let onConfirmDismiss: () -> Void

    func body(content: Content) -> some View {
        content.modifier(
            HoloBottomConfirmModifier(
                isPresented: $isPresented,
                title: title,
                message: message,
                cancelTitle: String(localized: "继续编辑"),
                confirmTitle: confirmTitle,
                confirmRole: .destructive,
                presentation: .overlay,
                cancelIdentifier: "unsavedChanges.continueEditing",
                confirmIdentifier: "unsavedChanges.discard",
                onCancel: {},
                onConfirm: onConfirmDismiss
            )
        )
    }
}

extension View {
    /// 添加未保存修改确认浮层（锚定在当前抽屉内部底部）
    func unsavedChangesAlert(
        isPresented: Binding<Bool>,
        title: String = String(localized: "放弃修改？"),
        message: String = String(localized: "你有未保存的修改，确定要退出吗？"),
        confirmTitle: String = String(localized: "放弃"),
        onConfirmDismiss: @escaping () -> Void
    ) -> some View {
        self.modifier(UnsavedChangesAlert(
            isPresented: isPresented,
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            onConfirmDismiss: onConfirmDismiss
        ))
    }

    /// 通用底锚定二元确认卡（替代 iOS 26 浮空 `.confirmationDialog`）
    func holoBottomConfirm(
        isPresented: Binding<Bool>,
        title: String,
        message: String? = nil,
        cancelTitle: String = String(localized: "取消"),
        confirmTitle: String,
        confirmRole: HoloBottomAction.ActionRole = .destructive,
        presentation: HoloBottomSheetPresentation = .overlay,
        onCancel: @escaping () -> Void = {},
        onConfirm: @escaping () -> Void
    ) -> some View {
        self.modifier(HoloBottomConfirmModifier(
            isPresented: isPresented,
            title: title,
            message: message,
            cancelTitle: cancelTitle,
            confirmTitle: confirmTitle,
            confirmRole: confirmRole,
            presentation: presentation,
            cancelIdentifier: nil,
            confirmIdentifier: nil,
            onCancel: onCancel,
            onConfirm: onConfirm
        ))
    }

    /// 通用底锚定多选项操作卡（替代 iOS 26 浮空 `.confirmationDialog`）
    func holoBottomActionSheet(
        isPresented: Binding<Bool>,
        title: String? = nil,
        message: String? = nil,
        cancelTitle: String = String(localized: "取消"),
        presentation: HoloBottomSheetPresentation = .overlay,
        actions: @escaping () -> [HoloBottomAction]
    ) -> some View {
        self.modifier(HoloBottomActionSheetModifier(
            isPresented: isPresented,
            title: title,
            message: message,
            cancelTitle: cancelTitle,
            presentation: presentation,
            actions: actions
        ))
    }
}
