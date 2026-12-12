//
//  HoloAnchoredPresentation.swift
//  Holo
//
//  弹层包装件（iPad 纸本工作台 v3 · docs/_common/plans/2026-12-03-Holo-iPadOS完整适配方案.md §6.1）：
//  轻量选择（日期 / 时间 / 优先级 / 项目等）在 iPad regular 宽度下用 popover 锚定在触发控件旁弹出，
//  不遮挡上下文；窄屏（iPhone、iPad 紧凑分屏）自动回落居中 / 底部 sheet。
//  呈现方式只看 regular 宽度，是纯决策，见 `HoloAdaptiveLayout.anchoredPresentationStyle`。
//

import SwiftUI

/// `holoAnchoredSheet` 的呈现方式
enum HoloAnchoredPresentationStyle: Equatable {
    /// regular 宽度：popover 锚定弹出
    case popover
    /// 其余：sheet
    case sheet
}

extension HoloAdaptiveLayout {

    /// 宽屏 popover 锚定、窄屏回落 sheet。只看 regular 宽度：
    /// iPad 紧凑分屏的 size class 落到 compact，与 iPhone 一样走 sheet。
    static func anchoredPresentationStyle(isRegularWidth: Bool) -> HoloAnchoredPresentationStyle {
        isRegularWidth ? .popover : .sheet
    }
}

struct HoloAnchoredSheetModifier<SheetContent: View>: ViewModifier {

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @Binding var isPresented: Bool
    let arrowEdge: Edge
    @ViewBuilder let content: () -> SheetContent

    func body(content: Content) -> some View {
        switch HoloAdaptiveLayout.anchoredPresentationStyle(
            isRegularWidth: HoloAdaptiveLayout.isRegularWidth(horizontalSizeClass)
        ) {
        case .popover:
            content
                .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
                    sheetContent
                }
        case .sheet:
            content
                .sheet(isPresented: $isPresented) {
                    sheetContent
                }
        }
    }

    /// 两种呈现方式共用同一份内容；popover 内是系统材质底，纸本内容请自带底色（如 `.holoSheetShell()`）
    private var sheetContent: some View {
        content()
    }
}

extension View {

    /// 锚定弹层：iPad regular 宽度下 popover 锚定在本视图旁弹出，否则回落 sheet。
    /// 用于轻量选择（日期 / 时间 / 优先级 / 项目），同一处调用在 iPhone 上就是普通 sheet。
    /// 用法：`triggerButton.holoAnchoredSheet(isPresented: $showPicker, arrowEdge: .top) { DatePickerView() }`
    /// 内容在 popover 下按自身理想尺寸呈现，需自带宽度（如 `.frame(width: 320)`）。
    func holoAnchoredSheet<SheetContent: View>(
        isPresented: Binding<Bool>,
        arrowEdge: Edge = .top,
        @ViewBuilder content: @escaping () -> SheetContent
    ) -> some View {
        modifier(HoloAnchoredSheetModifier(
            isPresented: isPresented,
            arrowEdge: arrowEdge,
            content: content
        ))
    }
}
