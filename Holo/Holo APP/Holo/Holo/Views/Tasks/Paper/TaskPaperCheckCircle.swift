//
//  TaskPaperCheckCircle.swift
//  Holo
//
//  R4 纸感勾选圈（.ring）：任务 22pt / 步骤 17pt / 详情 26pt。
//  空心暖墨 1.5pt 描边；完成 = 暖墨实心 + 纸色对勾；紧急 = 朱砂圈；预览 = 石灰圈。
//

import SwiftUI

struct TaskPaperCheckCircle: View {
    enum CircleState: Equatable {
        case open
        case done
        case urgent
        case preview
    }

    let state: CircleState
    var size: CGFloat = 22
    var accessibilityLabelText: String? = nil
    var accessibilityValueText: String? = nil
    var accessibilityID: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        if let action {
            Button(action: action) {
                circleVisual
                    .frame(width: max(44, size), height: max(44, size), alignment: .center)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabelText ?? "")
            .accessibilityValue(accessibilityValueText ?? "")
            .accessibilityAddTraits(state == .done ? .isSelected : [])
            .modifier(OptionalAccessibilityID(id: accessibilityID))
        } else {
            circleVisual
                .accessibilityHidden(true)
        }
    }

    private var circleVisual: some View {
        ZStack {
            switch state {
            case .done:
                Circle()
                    .fill(Color.holoInkDeep)
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.48, weight: .bold))
                    .foregroundStyle(Color.holoToolBackground)
            case .urgent:
                Circle()
                    .strokeBorder(Color.holoToolAction, lineWidth: 1.5)
            case .open:
                Circle()
                    .strokeBorder(Color.holoAlmanacInk, lineWidth: 1.5)
            case .preview:
                Circle()
                    .strokeBorder(Color.holoChartStone, lineWidth: 1.5)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct OptionalAccessibilityID: ViewModifier {
    let id: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}
