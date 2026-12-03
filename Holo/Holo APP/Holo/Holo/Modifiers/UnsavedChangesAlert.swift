//
//  UnsavedChangesAlert.swift
//  Holo
//
//  未保存修改确认弹窗
//  用于所有新建/编辑抽屉的退出确认：锚定在当前抽屉内部底部，
//  跟随抽屉高度与位置（杜绝系统 .alert 在半高/矮抽屉中浮在半空中的问题）。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 未保存修改确认浮层 Modifier
/// 当用户尝试退出编辑抽屉且确实有未保存内容时，在当前抽屉内部底部弹出确认卡。
struct UnsavedChangesAlert: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let message: String
    let confirmTitle: String
    let onConfirmDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if isPresented {
                    ZStack(alignment: .bottom) {
                        Color.black.opacity(0.32)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                closeOverlay()
                            }
                            .accessibilityHidden(true)

                        confirmationCard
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
                dismissKeyboardIfNeeded()
            }
    }

    private var confirmationCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)

            Text(message)
                .font(.system(size: 13.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            HStack(spacing: 10) {
                Button {
                    closeOverlay()
                } label: {
                    Text(String(localized: "继续编辑"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.holoToolInset)
                        )
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityIdentifier("unsavedChanges.continueEditing")

                Button(role: .destructive) {
                    isPresented = false
                    onConfirmDismiss()
                } label: {
                    Text(confirmTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.holoToolOnAction)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.holoToolError)
                        )
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityIdentifier("unsavedChanges.discard")
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 22,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 22,
                style: .continuous
            )
            .fill(Color.holoToolSurface)
            .ignoresSafeArea(edges: .bottom)
        )
        .overlay(alignment: .top) {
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

    private func closeOverlay() {
        isPresented = false
    }

    private func dismissKeyboardIfNeeded() {
        #if canImport(UIKit)
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
        #endif
    }
}

extension View {
    /// 添加未保存修改确认浮层（锚定在当前抽屉内部底部）
    /// - Parameters:
    ///   - isPresented: 控制浮层显示的绑定
    ///   - title: 确认卡标题；默认「放弃修改？」
    ///   - message: 说明文案；默认通用文案，编辑页可按自身语义覆盖
    ///   - confirmTitle: 确认放弃按钮文案；默认「放弃」
    ///   - onConfirmDismiss: 确认放弃后执行的关闭操作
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
}
