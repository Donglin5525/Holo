//
//  HabitGoalSuggestionCard.swift
//  Holo
//
//  习惯单项页顶部（首批 S5）：
//  - 这个习惯已是目标的进度数据 → 「关联目标」入口（点进目标详情）
//  - 满足建议条件 → 「Holo 注意到 … 要不要定个目标？」[定个目标] [不用了]
//  - 都不满足 → 不渲染
//  「定个目标」弹层：起点取最新记录，选降到多少（附照最近速度大约哪天到）与期限，复用 saveDraft 保存。
//

import OSLog
import SwiftUI

struct HabitGoalSuggestionCard: View {
    let habitId: UUID

    @State private var linkedGoal: (id: UUID, title: String)?
    @State private var suggestion: GoalHabitSuggestion?
    @State private var showCreate = false

    var body: some View {
        // 不能用 Group：两项都为空时 Group 没有子视图，onAppear 永远不触发、判定永远不跑（走查实锤）
        VStack(spacing: 0) {
            if let linkedGoal {
                linkedRow(linkedGoal)
            } else if let suggestion {
                suggestionCard(suggestion)
            }
        }
        .frame(maxWidth: .infinity)
        // 定个目标回来时，建议卡淡换为「关联目标」行，不硬切
        .animation(HoloAnimation.standard, value: linkedGoal?.id)
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .goalDataDidChange)) { _ in reload() }
        .sheet(isPresented: $showCreate, onDismiss: reload) {
            if let suggestion {
                GoalQuickCreateSheet(suggestion: suggestion)
                    .presentationDetents([.large])
            }
        }
    }

    private func reload() {
        guard let habit = HabitRepository.shared.findHabit(by: habitId), !habit.isInvalidated else {
            linkedGoal = nil; suggestion = nil; return
        }
        if let goal = GoalHabitSourceLink.goals(usingHabit: habitId).first {
            linkedGoal = (goal.id, goal.title)
            suggestion = nil
        } else {
            linkedGoal = nil
            suggestion = GoalSuggestionEngine.habitSuggestion(for: habit)
        }
    }

    private func linkedRow(_ goal: (id: UUID, title: String)) -> some View {
        Button {
            DeepLinkState.shared.navigate(to: .goalDetail(goalId: goal.id))
        } label: {
            HStack(spacing: HoloSpacing.sm) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "关联目标")).holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
                    Text(goal.title).holoText(.body).foregroundStyle(Color.holoToolText).lineLimit(2)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(HoloSpacing.md)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 10)
        .accessibilityIdentifier("habit-linked-goal")
    }

    private func suggestionCard(_ suggestion: GoalHabitSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Holo 注意到")).holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
            Text(Self.suggestionText(suggestion))
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(String(localized: "定个目标")) { showCreate = true }
                    .buttonStyle(.holoPrimary)
                    .accessibilityIdentifier("habit-goal-suggestion-create")
                Button(String(localized: "不用了")) {
                    GoalSuggestionEngine.dismiss(GoalSuggestionEngine.habitKey(habitId))
                    HoloToastCenter.shared.show(String(localized: "好的，不再提这个"), type: .info)
                    withAnimation(HoloAnimation.standard) { self.suggestion = nil }
                }
                .buttonStyle(.holoSecondary)
                .accessibilityIdentifier("habit-goal-suggestion-dismiss")
            }
        }
        .padding(HoloSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 16))
        .padding(.top, 10)
        .accessibilityIdentifier("habit-goal-suggestion")
    }

    static func suggestionText(_ s: GoalHabitSuggestion) -> String {
        let unit = s.unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
        switch s.kind {
        case .measure(let firstValue, let latestValue, let weeks, _):
            let first = String(format: "%.1f", firstValue)
            let latest = String(format: "%.1f", latestValue)
            if abs(latestValue - firstValue) < 0.05 {
                return String(localized: "已经记了 \(weeks) 周「\(s.habitName)」，最近 \(latest)\(unit)。要不要定个目标？")
            }
            let verb = latestValue < firstValue ? String(localized: "降到") : String(localized: "升到")
            return String(localized: "\(weeks) 周里从 \(first) \(verb) \(latest)\(unit)。要不要定个目标？")
        case .cumulative(let activeDays, let total):
            let totalText = GoalMetricEvaluator.formatValue(total)
            return String(localized: "最近 30 天记了 \(activeDays) 天「\(s.habitName)」，共 \(totalText)\(unit)。要不要定个目标？")
        }
    }
}

// MARK: - 定个目标

struct GoalQuickCreateSheet: View {
    let suggestion: GoalHabitSuggestion

    @Environment(\.dismiss) private var dismiss
    @State private var target: Double?
    @State private var customTargetText = ""
    @State private var usesCustomTarget = false
    @State private var deadlineMonths: Int? = 3
    @State private var cumulativePeriod: GoalCumulativePeriod = .monthly
    @State private var isSaving = false
    @State private var errorText: String?

    private static let logger = Logger(subsystem: "com.holo.app", category: "GoalQuickCreate")
    private var decreasing: Bool { suggestion.isDecreasing || abs(suggestion.latestValue - suggestion.firstValue) < 0.05 && HoloQuantityUnit.isMass(suggestion.unit) }
    private var unitText: String { suggestion.unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? "" }
    private var deadline: Date? { deadlineMonths.flatMap { Calendar.current.date(byAdding: .month, value: $0, to: Date()) } }

    private var measureOptions: [Double] {
        GoalSuggestionEngine.targetOptions(latest: suggestion.latestValue, decreasing: decreasing)
    }

    private var cumulativeOptions: [Double] {
        guard case .cumulative(_, let total) = suggestion.kind else { return [] }
        return GoalSuggestionEngine.cumulativeTargetOptions(totalIn30Days: total, period: cumulativePeriod)
    }

    private var resolvedTarget: Double? {
        if usesCustomTarget {
            let trimmed = customTargetText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = Double(trimmed), parsed.isFinite, parsed > 0 else { return nil }
            return parsed
        }
        return target
    }

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "定个「\(suggestion.habitName)」目标"),
            onClose: { dismiss() },
            primaryTitle: String(localized: "创建目标"),
            primaryAction: { save() },
            primaryDisabled: resolvedTarget == nil || isSaving,
            primaryIdentifier: "goal-quick-create-confirm"
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    switch suggestion.kind {
                    case .measure:
                        measureContent
                    case .cumulative(_, let total):
                        cumulativeContent(totalIn30Days: total)
                    }
                    if let errorText {
                        Text(errorText).holoText(.metadata).foregroundStyle(Color.holoToolWarning)
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, HoloSpacing.md)
            }
        }
        .onAppear { applyDefaultTarget() }
    }

    @ViewBuilder
    private var measureContent: some View {
        field(String(localized: "起点")) {
            Text(String(localized: "\(GoalMetricEvaluator.formatValue(suggestion.latestValue))\(unitText) · 取自「\(suggestion.habitName)」"))
                .holoText(.body).foregroundStyle(Color.holoToolText)
        }
        field(decreasing ? String(localized: "降到") : String(localized: "达到")) {
            chips(measureOptions.map { value in
                let eta = GoalSuggestionEngine.eta(to: value, latest: suggestion.latestValue, slopePerDay: suggestion.slopePerDay)
                return (GoalMetricEvaluator.formatValue(value) + unitText, eta.map { String(localized: "约 \(GoalPaceCopy.dayText($0))") }, !usesCustomTarget && target == value, {
                    usesCustomTarget = false
                    target = value
                })
            } + [(String(localized: "自己填"), nil, usesCustomTarget, { usesCustomTarget = true })])
            if usesCustomTarget {
                customNumberInput
            }
        }
        field(String(localized: "什么时候")) {
            chips([(3, String(localized: "3 个月后")), (6, String(localized: "半年后")), (nil, String(localized: "不设期限"))].map { months, title in
                (title, nil, deadlineMonths == months, { deadlineMonths = months })
            })
        }
        if let warning = lateWarning {
            Text(warning).holoText(.metadata).foregroundStyle(Color.holoToolAction)
        }
    }

    @ViewBuilder
    private func cumulativeContent(totalIn30Days: Double) -> some View {
        field(String(localized: "进度数据")) {
            Text(String(localized: "取自「\(suggestion.habitName)」· 最近 30 天共 \(GoalMetricEvaluator.formatValue(totalIn30Days))\(unitText)"))
                .holoText(.body).foregroundStyle(Color.holoToolText)
        }
        field(String(localized: "累计周期")) {
            chips(GoalCumulativePeriod.allCases.map { period in
                (period.displayName, nil, cumulativePeriod == period, {
                    cumulativePeriod = period
                    if !usesCustomTarget {
                        target = GoalSuggestionEngine.cumulativeTargetOptions(totalIn30Days: totalIn30Days, period: period).first
                    }
                })
            })
        }
        field(String(localized: "\(cumulativePeriod.displayName)目标")) {
            chips(cumulativeOptions.map { value in
                (GoalMetricEvaluator.formatValue(value) + unitText, nil, !usesCustomTarget && target == value, {
                    usesCustomTarget = false
                    target = value
                })
            } + [(String(localized: "自己填"), nil, usesCustomTarget, { usesCustomTarget = true })])
            if usesCustomTarget {
                customNumberInput
            }
        }
    }

    private var customNumberInput: some View {
        HStack(spacing: 8) {
            TextField(String(localized: "输入数字"), text: $customTargetText)
                #if canImport(UIKit)
                .keyboardType(.decimalPad)
                #endif
                .holoText(.body)
                .monospacedDigit()
                .foregroundStyle(Color.holoToolText)
            if !unitText.isEmpty {
                Text(unitText.trimmingCharacters(in: .whitespaces))
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .padding(.top, 4)
    }

    private func applyDefaultTarget() {
        guard target == nil else { return }
        switch suggestion.kind {
        case .measure:
            target = measureOptions.last
        case .cumulative:
            target = cumulativeOptions.first
        }
    }

    /// 期限比推算晚时只提醒，不拦
    private var lateWarning: String? {
        guard suggestion.isMeasure, let target = resolvedTarget, let deadline,
              let eta = GoalSuggestionEngine.eta(to: target, latest: suggestion.latestValue, slopePerDay: suggestion.slopePerDay),
              eta > deadline else { return nil }
        return String(localized: "照最近的速度要到 \(GoalPaceCopy.dayText(eta))，比期限晚一些。可以先这样定，之后再调。")
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func chips(_ items: [(title: String, detail: String?, selected: Bool, action: () -> Void)]) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button {
                    item.action()
                    HapticManager.light()
                } label: {
                    HStack(spacing: 4) {
                        Text(item.title).holoText(.supporting).monospacedDigit()
                        if let detail = item.detail {
                            Text(detail).holoText(.metadata).foregroundStyle(Color.holoToolTextSecondary)
                        }
                    }
                    .foregroundStyle(Color.holoToolText)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(item.selected ? Color.holoToolSurface : Color.holoToolInset, in: Capsule())
                    .overlay(Capsule().stroke(item.selected ? Color.holoToolAction : .clear, lineWidth: 1.5))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(item.selected ? .isSelected : [])
            }
        }
    }

    private func save() {
        guard let target = resolvedTarget else { return }
        isSaving = true
        errorText = nil
        let draft: GoalDraft
        switch suggestion.kind {
        case .measure:
            let verb = decreasing ? String(localized: "降到") : String(localized: "达到")
            draft = GoalQuickDraft.habitTarget(
                title: "\(suggestion.habitName)\(verb) \(GoalMetricEvaluator.formatValue(target))\(unitText)",
                habitID: suggestion.habitID, unit: suggestion.unit, baseline: suggestion.latestValue,
                target: target, decreasing: decreasing, deadline: deadline
            )
        case .cumulative:
            let bounds = cumulativePeriod.bounds(containing: Date())
            draft = GoalQuickDraft.habitCumulative(
                title: "\(cumulativePeriod.titlePrefix)\(suggestion.habitName) \(GoalMetricEvaluator.formatValue(target))\(unitText)",
                habitID: suggestion.habitID, unit: suggestion.unit, target: target,
                periodStart: bounds?.start ?? Date(), deadline: bounds?.deadline
            )
        }
        do {
            let result = try GoalRepository.shared.saveDraft(draft, allowAIContext: true, source: "manual")
            GoalNotificationService.broadcastGoalDataChange()
            HapticManager.success()
            HoloToastCenter.shared.show(String(localized: "已创建「\(result.goal.title)」"), type: .success)
            dismiss()
        } catch {
            Self.logger.error("从习惯快速建目标失败: \(String(describing: error), privacy: .public)")
            isSaving = false
            errorText = String(localized: "没有创建成功，请稍后再试")
        }
    }
}
