//
//  GoalClosureSheet.swift
//  Holo
//
//  目标收尾页（第三批 ⑥）：
//  - 暖纸质感「HOLO · 目标回顾」卡：衬线标题、真实走势折线、变化量/记录次数/天数、一句真实回顾
//  - 达成模式三去向：存进记忆长廊并完成 / 转成保持目标 / 再定一个
//  - 主动结束模式二去向：存进记忆长廊并结束 / 先暂停
//  - 分享这张卡：ImageRenderer 导出高分辨率 PNG 分享
//

import OSLog
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct GoalClosureSheet: View {
    @ObservedObject var goal: Goal
    let isEarlyStop: Bool
    var isGracefulPivot: Bool = false
    var onFinished: ((_ nextGoalID: UUID?) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var card: GoalClosureRecordV1?
    @State private var pivotReason: String = ""
    @State private var isSaving = false
    @State private var errorText: String?
    @State private var shareImageURL: URL?

    private static let logger = Logger(subsystem: "com.holo.app", category: "GoalClosure")

    private var sheetTitle: String {
        if isGracefulPivot { return String(localized: "体面放下") }
        return isEarlyStop ? String(localized: "结束这个目标") : String(localized: "收个尾")
    }

    var body: some View {
        HoloSheetScaffold(
            title: sheetTitle,
            onClose: { dismiss() }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    if isGracefulPivot, let card {
                        gracefulPivotContent(card: card)
                    } else if let card {
                        GoalClosureCardView(card: card)
                            .accessibilityIdentifier("goal-closure-card")

                        VStack(spacing: 10) {
                            if isEarlyStop {
                                actionRow(
                                    title: String(localized: "存进记忆长廊并结束"),
                                    subtitle: String(localized: "目标移到「已完成」，标注「主动结束」"),
                                    highlighted: true,
                                    identifier: "goal-closure-early-finish"
                                ) { complete(card: card) }

                                actionRow(
                                    title: String(localized: "先暂停"),
                                    subtitle: String(localized: "保留目标，暂停后不出现在 Today"),
                                    highlighted: false,
                                    identifier: "goal-closure-pause"
                                ) { pause() }
                            } else {
                                actionRow(
                                    title: String(localized: "存进记忆长廊并完成"),
                                    subtitle: String(localized: "目标移到「已完成」"),
                                    highlighted: true,
                                    identifier: "goal-closure-complete"
                                ) { complete(card: card) }

                                if goal.isQuantitative && goal.goalKindEnum != .maintain {
                                    actionRow(
                                        title: String(localized: "转成保持目标"),
                                        subtitle: String(localized: "继续用同一份数据，把成果稳住"),
                                        highlighted: false,
                                        identifier: "goal-closure-maintain"
                                    ) { convertToMaintain(card: card) }
                                }
                            }
                        }
                        .disabled(isSaving)

                        if let url = shareImageURL {
                            ShareLink(item: url) {
                                Text(String(localized: "分享这张卡"))
                                    .holoText(.supporting)
                                    .foregroundStyle(Color.holoToolTextSecondary)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .accessibilityIdentifier("goal-closure-share")
                        }
                    }

                    if let errorText {
                        Text(errorText)
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolWarning)
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, HoloSpacing.md)
            }
        }
        .onAppear {
            let built = GoalClosureService.buildCard(
                for: goal,
                isEarlyStop: isEarlyStop || isGracefulPivot,
                isGracefulPivot: isGracefulPivot
            )
            card = built
            if !isGracefulPivot {
                renderShareImage(card: built)
            }
        }
    }

    @ViewBuilder
    private func gracefulPivotContent(card: GoalClosureRecordV1) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "GRACEFUL PIVOT · 卸下旧惯性"))
                    .holoText(.metadata)
                    .fontWeight(.semibold)
                    .tracking(1.1)
                    .foregroundStyle(Color.holoToolAction)

                Text(String(localized: "体面放下「\(goal.title)」"))
                    .font(.custom("Songti SC", size: 22, relativeTo: .title2))
                    .fontWeight(.bold)
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)

                Text(String(localized: "放下不再契合当下的旧目标不是失败，而是一次清醒的转向。已留下的记录会完整保留。"))
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "当时为什么立下它，现在又为什么决定放下？（选填）"))
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)

                ZStack(alignment: .topLeading) {
                    if pivotReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(String(localized: "写给现在的自己一句话，比如重心已经转向了更让你充实的事…"))
                            .holoText(.supporting)
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.65))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                    TextEditor(text: $pivotReason)
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolText)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 96)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.holoToolBorder, lineWidth: 0.5)
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "将作为一枚「航向校准」印记收入记忆长廊"))
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)

                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "航向校准"))
                            .holoText(.metadata)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.holoToolAction)
                        Text(String(localized: "卸下「\(goal.title)」"))
                            .font(.custom("Songti SC", size: 15, relativeTo: .subheadline))
                            .fontWeight(.bold)
                            .foregroundStyle(Color.holoToolText)
                    }
                    Spacer(minLength: 8)
                    Text(String(localized: "陪伴 \(card.daysElapsed) 天"))
                        .holoText(.metadata)
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.holoToolBorder, lineWidth: 0.75)
                )
            }

            Button(String(localized: "封存旧目标，轻装前行")) {
                let finalCard = GoalClosureService.buildCard(
                    for: goal,
                    isEarlyStop: true,
                    isGracefulPivot: true,
                    userReason: pivotReason
                )
                complete(card: finalCard)
            }
            .buttonStyle(.holoPrimaryFullWidth)
            .disabled(isSaving)
            .accessibilityIdentifier("goal-closure-graceful-pivot-confirm")
        }
    }

    private func actionRow(
        title: String,
        subtitle: String,
        highlighted: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            HapticManager.light()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .holoText(.body)
                    .foregroundStyle(Color.holoToolText)
                Text(subtitle)
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(HoloSpacing.md)
            .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(highlighted ? Color.holoToolAction : Color.holoToolBorder, lineWidth: highlighted ? 1.5 : 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func complete(card: GoalClosureRecordV1) {
        isSaving = true
        errorText = nil
        do {
            try GoalClosureService.finishGoal(goal, card: card, saveToGallery: true)
            HapticManager.success()
            HoloToastCenter.shared.show(String(localized: "已存进记忆长廊"), type: .success)
            dismiss()
            onFinished?(nil)
        } catch {
            Self.logger.error("收尾保存失败: \(String(describing: error), privacy: .public)")
            isSaving = false
            errorText = String(localized: "没有保存成功，请稍后再试")
        }
    }

    private func convertToMaintain(card: GoalClosureRecordV1) {
        isSaving = true
        errorText = nil
        do {
            let created = try GoalClosureService.convertToMaintain(from: goal, card: card, saveToGallery: true)
            HapticManager.success()
            HoloToastCenter.shared.show(String(localized: "已转成「\(created.goal.title)」"), type: .success)
            dismiss()
            if created.goal.isRenderable { onFinished?(created.goal.id) }
        } catch {
            Self.logger.error("转成保持目标失败: \(String(describing: error), privacy: .public)")
            isSaving = false
            errorText = String(localized: "没有转换成功，请稍后再试")
        }
    }

    private func pause() {
        isSaving = true
        errorText = nil
        do {
            try GoalClosureService.pauseGoal(goal)
            HapticManager.success()
            HoloToastCenter.shared.show(String(localized: "已暂停这个目标"), type: .info)
            dismiss()
            onFinished?(nil)
        } catch {
            Self.logger.error("暂停目标失败: \(String(describing: error), privacy: .public)")
            isSaving = false
            errorText = String(localized: "没有暂停成功，请稍后再试")
        }
    }

    private func renderShareImage(card: GoalClosureRecordV1) {
        #if canImport(UIKit)
        let view = GoalClosureCardView(card: card)
            .frame(width: 360)
            .padding(20)
            .background(Color.holoToolBackground)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3.0
        guard let image = renderer.uiImage, let data = image.pngData() else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("holo-goal-closure-\(card.goalID.uuidString).png")
        if (try? data.write(to: url)) != nil {
            shareImageURL = url
        }
        #endif
    }
}

/// 可复用回顾卡：收尾页、分享导出图、记忆长廊共用
struct GoalClosureCardView: View {
    let card: GoalClosureRecordV1

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "HOLO · 目标回顾"))
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.6)
                .foregroundStyle(Color.holoToolTextSecondary)

            Text(card.title)
                .font(.custom("Songti SC", size: 24, relativeTo: .title2))
                .fontWeight(.bold)
                .foregroundStyle(Color.holoToolText)
                .fixedSize(horizontal: false, vertical: true)

            if card.sparklinePoints.count >= 2 {
                sparkline(card.sparklinePoints)
                    .frame(height: 54)
            }

            HStack(spacing: 20) {
                if let delta = card.deltaText {
                    statColumn(value: delta, label: String(localized: "变化"))
                }
                if card.recordCount > 0 {
                    statColumn(value: "\(card.recordCount)", label: String(localized: "次记录"))
                }
                statColumn(value: "\(card.daysElapsed)", label: String(localized: "天"))
            }

            HoloHairlineDivider()

            Text(card.narrative)
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.holoToolBorder, lineWidth: 0.5))
    }

    private func statColumn(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .holoText(.sectionTitle)
                .monospacedDigit()
                .foregroundStyle(Color.holoToolText)
            Text(label)
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
        }
    }

    private func sparkline(_ points: [Double]) -> some View {
        GeometryReader { geo in
            let minV = points.min() ?? 0
            let maxV = points.max() ?? 1
            let span = max(maxV - minV, 1e-6)
            Path { path in
                for (index, value) in points.enumerated() {
                    let x = geo.size.width * CGFloat(index) / CGFloat(max(points.count - 1, 1))
                    let y = geo.size.height * (1 - CGFloat((value - minV) / span)) * 0.8 + geo.size.height * 0.1
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }
            .stroke(Color.holoToolAction, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }
}
