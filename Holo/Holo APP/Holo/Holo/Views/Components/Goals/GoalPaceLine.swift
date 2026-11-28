//
//  GoalPaceLine.swift
//  Holo
//
//  目标节奏「一句话 + 调整一下」（首批 S2）。Today 关注中的目标卡、目标详情共用。
//  拿不准 / 已达成时整行不渲染；点「先不改」后 7 天内不再给「调整一下」，Today 卡上整句也一起收起。
//

import OSLog
import SwiftUI

/// 一次算好：结论、句子、调整选项（视图只负责展示）
struct GoalPaceLineModel {
    let verdict: GoalPaceVerdict
    let input: GoalPaceInput
    let sentence: GoalPaceSentence
    let choices: [GoalQuickAdjustChoice]
    let unit: String?
    let isMoney: Bool

    @MainActor
    static func make(goal: Goal, observation: GoalResultObservation, now: Date = Date()) -> GoalPaceLineModel? {
        guard goal.goalStatus == .active,
              let input = GoalPaceInputBuilder.input(goal: goal, observation: observation, now: now) else { return nil }
        let verdict = GoalPaceJudge.judge(input)
        let isMoney = observation.moneyValue != nil
        guard let sentence = GoalPaceCopy.sentence(verdict: verdict, input: input, unit: observation.unit, isMoney: isMoney) else {
            return nil
        }
        return GoalPaceLineModel(verdict: verdict, input: input, sentence: sentence,
                                 choices: GoalQuickAdjustService.choices(verdict: verdict, input: input),
                                 unit: observation.unit, isMoney: isMoney)
    }
}

struct GoalPaceLine: View {
    @ObservedObject var goal: Goal
    let observation: GoalResultObservation
    /// Today 卡：先不改后整句收起；详情页：句子保留，只收起「调整一下」
    var hidesSentenceWhenSnoozed = false

    @State private var showAdjust = false
    @State private var showClosure = false
    @State private var refreshToken = 0

    var body: some View {
        let _ = refreshToken
        let snoozed = GoalQuickAdjustService.isSnoozed(goalID: goal.id)
        if goal.goalStatus == .active,
           let input = GoalPaceInputBuilder.input(goal: goal, observation: observation),
           GoalPaceJudge.judge(input) == .achieved {
            let days = max(1, (Calendar.current.dateComponents([.day], from: goal.baselineDate ?? goal.createdAt, to: Date()).day ?? 0) + 1)
            HStack(spacing: 6) {
                Text(String(localized: "达成了，用了 \(days) 天。"))
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                Button {
                    showClosure = true
                } label: {
                    HStack(spacing: 2) {
                        Text(String(localized: "收个尾"))
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolAction)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("goal-pace-closure")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .sheet(isPresented: $showClosure, onDismiss: { refreshToken += 1 }) {
                GoalClosureSheet(goal: goal, isEarlyStop: false)
                    .presentationDetents([.large])
            }
        } else if let model = GoalPaceLineModel.make(goal: goal, observation: observation),
           !(snoozed && hidesSentenceWhenSnoozed && model.sentence.offersAdjustment) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.sentence.text)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)
                if model.sentence.offersAdjustment, !snoozed, model.choices.count > 1 {
                    Button {
                        showAdjust = true
                    } label: {
                        HStack(spacing: 2) {
                            Text(String(localized: "调整一下"))
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        }
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolAction)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("goal-pace-adjust")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("goal-pace-line")
            .sheet(isPresented: $showAdjust, onDismiss: { refreshToken += 1 }) {
                GoalQuickAdjustSheet(goal: goal, model: model)
                    .presentationDetents([.medium, .large])
            }
        }
    }
}

// MARK: - 调整一下

struct GoalQuickAdjustSheet: View {
    @ObservedObject var goal: Goal
    let model: GoalPaceLineModel

    @Environment(\.dismiss) private var dismiss
    @State private var selection: GoalQuickAdjustChoice?
    @State private var isSaving = false
    @State private var errorText: String?

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "调整「\(goal.title)」"),
            onClose: { dismiss() },
            primaryTitle: String(localized: "确定"),
            primaryAction: { save() },
            primaryDisabled: selection == nil || isSaving,
            primaryIdentifier: "goal-quick-adjust-confirm"
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    Text(model.sentence.text)
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(model.choices, id: \.self) { choice in
                        optionRow(choice)
                    }
                    Text(String(localized: "改动会记在目标的调整记录里，之后能看到改过什么。"))
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary)
                    if let errorText {
                        Text(errorText).holoText(.metadata).foregroundStyle(Color.holoToolWarning)
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, HoloSpacing.md)
            }
        }
        .onAppear { selection = selection ?? model.choices.first }
    }

    private func optionRow(_ choice: GoalQuickAdjustChoice) -> some View {
        let selected = selection == choice
        let texts = Self.texts(for: choice, goal: goal, model: model)
        return Button {
            selection = choice
            HapticManager.light()
        } label: {
            HStack(alignment: .center, spacing: HoloSpacing.sm) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(texts.title).holoText(.body).foregroundStyle(Color.holoToolText)
                    Text(texts.detail).holoText(.metadata).foregroundStyle(Color.holoToolTextSecondary)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.holoToolAction : Color.holoToolBorder)
            }
            .padding(HoloSpacing.md)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.holoToolAction : Color.holoToolBorder, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func texts(for choice: GoalQuickAdjustChoice, goal: Goal, model: GoalPaceLineModel) -> (title: String, detail: String) {
        switch choice {
        case .extendDeadline(let date):
            return (String(localized: "截止日改到 \(yearDayText(date))"),
                    String(localized: "目标 \(valueText(model.input.target, model: model)) 不变，照最近的节奏大约那时能到"))
        case .changeTarget(let value):
            let deadline = goal.deadline.map { GoalPaceCopy.dayText($0) } ?? ""
            return (String(localized: "目标改成 \(valueText(value, model: model))"),
                    String(localized: "截止日 \(deadline) 不变，照最近的节奏大约能到这里"))
        case .keep:
            return (String(localized: "先不改"),
                    String(localized: "7 天内不再提醒调整，下周再看看"))
        }
    }

    private static func valueText(_ value: Double, model: GoalPaceLineModel) -> String {
        if model.isMoney { return GoalPaceCopy.money(value, roundUp: false) }
        let unit = model.unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
        return GoalMetricEvaluator.formatValue(value) + unit
    }

    private static let logger = Logger(subsystem: "com.holo.app", category: "GoalQuickAdjust")

    private static let yearDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    private static func yearDayText(_ date: Date) -> String { yearDayFormatter.string(from: date) }

    private func save() {
        guard let selection else { return }
        isSaving = true
        errorText = nil
        Task {
            do {
                try await GoalQuickAdjustService.apply(selection, goal: goal)
                HapticManager.success()
                HoloToastCenter.shared.show(selection == .keep ? String(localized: "好的，下周再看") : String(localized: "已调整"), type: .success)
                GoalNotificationService.broadcastGoalDataChange()
                dismiss()
            } catch {
                Self.logger.error("快速调整目标失败: \(String(describing: error), privacy: .public)")
                isSaving = false
                errorText = String(localized: "没有调整成功，请稍后再试")
            }
        }
    }
}
