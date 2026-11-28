//
//  GoalQuickSavingSheet.swift
//  Holo
//
//  每周回顾里的储蓄建议 →「定个储蓄目标」（首批 S6）。
//  名字 / 金额 / 期限三组选项，金额按最近月均推算（约 4 个月、约 1 年），从今天起按全部账户余额增加计算。
//  保存与手动表单同一路径（GoalRepository.saveDraft），口径与表单「账本 · 全部账户余额增加」一致。
//

import OSLog
import SwiftUI

struct GoalQuickSavingSheet: View {
    let monthlyAverage: Double

    @Environment(\.dismiss) private var dismiss
    @State private var name = String(localized: "旅行")
    @State private var customName = ""
    @State private var usesCustomName = false
    @State private var amount: Double?
    @State private var deadlineMonths: Int? = 12
    @State private var isSaving = false
    @State private var errorText: String?

    private static let logger = Logger(subsystem: "com.holo.app", category: "GoalQuickSaving")
    private static let presetNames = [String(localized: "旅行"), String(localized: "应急金"), String(localized: "换电脑")]

    /// 约 4 个月 / 约 1 年，按千元取整
    static func amountOptions(monthlyAverage: Double) -> [(value: Double, hint: String)] {
        let round: (Double) -> Double = { max(1000, ($0 / 1000).rounded() * 1000) }
        return [(round(monthlyAverage * 4), String(localized: "约 4 个月")), (round(monthlyAverage * 12), String(localized: "约 1 年"))]
    }

    private var finalName: String { usesCustomName ? customName.trimmingCharacters(in: .whitespacesAndNewlines) : name }

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "定个储蓄目标"),
            onClose: { dismiss() },
            primaryTitle: String(localized: "创建目标"),
            primaryAction: { save() },
            primaryDisabled: amount == nil || finalName.isEmpty || isSaving,
            primaryIdentifier: "goal-quick-saving-confirm"
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    Text(String(localized: "按全部账户余额的增加计算，从今天起算"))
                        .holoText(.metadata).foregroundStyle(Color.holoToolTextSecondary)
                    group(String(localized: "给这笔钱起个名字")) {
                        FlowLayout(spacing: 8) {
                            ForEach(Self.presetNames, id: \.self) { preset in
                                chip(preset, selected: !usesCustomName && name == preset) { name = preset; usesCustomName = false }
                            }
                            chip(String(localized: "自己写"), selected: usesCustomName) { usesCustomName = true }
                        }
                        if usesCustomName {
                            TextField(String(localized: "比如：换相机"), text: $customName)
                                .holoText(.body)
                                .padding(.top, 4)
                        }
                    }
                    group(String(localized: "攒多少")) {
                        FlowLayout(spacing: 8) {
                            ForEach(Self.amountOptions(monthlyAverage: monthlyAverage), id: \.value) { option in
                                chip(GoalPaceCopy.money(option.value, roundUp: false), detail: option.hint, selected: amount == option.value) { amount = option.value }
                            }
                        }
                    }
                    group(String(localized: "什么时候")) {
                        FlowLayout(spacing: 8) {
                            ForEach([(6, String(localized: "半年后")), (12, String(localized: "一年后"))], id: \.0) { months, title in
                                chip(title, selected: deadlineMonths == months) { deadlineMonths = months }
                            }
                            chip(String(localized: "不设期限"), selected: deadlineMonths == nil) { deadlineMonths = nil }
                        }
                    }
                    if let errorText {
                        Text(errorText).holoText(.metadata).foregroundStyle(Color.holoToolWarning)
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, HoloSpacing.md)
            }
        }
        .onAppear { amount = amount ?? Self.amountOptions(monthlyAverage: monthlyAverage).last?.value }
    }

    private func group<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func chip(_ title: String, detail: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            HapticManager.light()
        } label: {
            HStack(spacing: 4) {
                Text(title).holoText(.supporting).monospacedDigit()
                if let detail {
                    Text(detail).holoText(.metadata).foregroundStyle(Color.holoToolTextSecondary)
                }
            }
            .foregroundStyle(Color.holoToolText)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(selected ? Color.holoToolSurface : Color.holoToolInset, in: Capsule())
            .overlay(Capsule().stroke(selected ? Color.holoToolAction : .clear, lineWidth: 1.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func save() {
        guard let amount, !finalName.isEmpty else { return }
        isSaving = true
        errorText = nil
        let draft = GoalQuickDraft.saving(
            title: String(localized: "\(finalName)基金 \(GoalPaceCopy.money(amount, roundUp: false))"),
            amount: amount, start: Date().startOfDay,
            deadline: deadlineMonths.flatMap { Calendar.current.date(byAdding: .month, value: $0, to: Date()) }
        )
        do {
            let result = try GoalRepository.shared.saveDraft(draft, allowAIContext: true, source: "manual")
            GoalNotificationService.broadcastGoalDataChange()
            HapticManager.success()
            HoloToastCenter.shared.show(String(localized: "已创建「\(result.goal.title)」"), type: .success)
            dismiss()
        } catch {
            Self.logger.error("从周回顾快速建储蓄目标失败: \(String(describing: error), privacy: .public)")
            isSaving = false
            errorText = String(localized: "没有创建成功，请稍后再试")
        }
    }
}
