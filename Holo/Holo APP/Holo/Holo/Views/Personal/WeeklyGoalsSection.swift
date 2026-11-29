//
//  WeeklyGoalsSection.swift
//  Holo
//
//  每周回顾「GOALS · 目标这周」栏目 + 末尾的储蓄建议（首批 S6）。
//  版式沿用周刊小报：等宽小标题 + 衬线正文 + 细线分隔，不加白卡。没有进行中的目标时整栏不渲染。
//

import CoreData
import SwiftUI

struct WeeklyGoalsSection: View {
    let weekStart: Date
    let referenceDate: Date

    @State private var rows: [WeeklyGoalRow] = []
    @State private var hiddenCount = 0
    @State private var savingSuggestion: GoalSavingSuggestion?
    @State private var adjustModel: (goal: Goal, model: GoalPaceLineModel)?
    @State private var showAdjust = false
    @State private var showSavingCreate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !rows.isEmpty {
                goalsColumn
            }
            if let savingSuggestion {
                savingCard(savingSuggestion).padding(.top, rows.isEmpty ? 0 : 22)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .goalDataDidChange)) { _ in reload() }
        .sheet(isPresented: $showSavingCreate, onDismiss: reload) {
            if let savingSuggestion {
                GoalQuickSavingSheet(monthlyAverage: savingSuggestion.monthlyAverage)
                    .presentationDetents([.large])
            }
        }
        .sheet(isPresented: $showAdjust, onDismiss: reload) {
            if let adjustModel {
                GoalQuickAdjustSheet(goal: adjustModel.goal, model: adjustModel.model)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private func reload() {
        let arranged = WeeklyGoalDigest.arrange(WeeklyGoalDigest.rows(weekStart: weekStart, now: referenceDate))
        rows = arranged.shown
        hiddenCount = arranged.hiddenCount
        savingSuggestion = GoalSuggestionEngine.savingSuggestion(now: referenceDate)
    }

    private var goalsColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("GOALS · 目标这周")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .kerning(1.6)
                .foregroundStyle(Color.holoToolTextSecondary)
                .padding(.bottom, 6)
            ForEach(rows) { row in
                rowView(row)
                if row.id != rows.last?.id { hairline }
            }
            if hiddenCount > 0 {
                Text(String(localized: "还有 \(hiddenCount) 个目标都按计划"))
                    .font(.holoEditorialSerif(size: 13, bold: false))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 16)
        .overlay(alignment: .bottom) { hairline }
        .accessibilityIdentifier("weeklyReview.goals")
    }

    private func rowView(_ row: WeeklyGoalRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(row.icon) \(row.title)")
                    .font(.holoEditorialSerif(size: 15, bold: true))
                    .foregroundStyle(Color.holoAlmanacInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Text(row.change)
                        .font(.system(size: 14, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoAlmanacInk)
                    if let mark = row.mark {
                        Text(mark).font(.system(size: 12)).foregroundStyle(Color.holoSuccess)
                    }
                }
                .lineLimit(1)
                .layoutPriority(1)
            }
            if let note = row.note {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(note)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let action = row.action {
                        Button(action == .adjust ? String(localized: "调整一下") : String(localized: "去安排")) {
                            perform(action, goalID: row.id)
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.holoToolAction)
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("weeklyReview.goal.\(action == .adjust ? "adjust" : "arrange")")
                    }
                }
            }
        }
        .padding(.vertical, 10)
    }

    private func perform(_ action: WeeklyGoalRowAction, goalID: UUID) {
        switch action {
        case .arrange:
            DeepLinkState.shared.navigate(to: .goalDetail(goalId: goalID))
        case .adjust:
            guard let goal = GoalRepository.shared.findGoal(by: goalID), let context = goal.managedObjectContext else { return }
            let configuration = GoalPlanResolver.resultConfiguration(goal: goal, in: context)
            guard let source = configuration.source else { return }
            let observation = GoalEvaluationSnapshotBuilder.makeDefault()
                .resultObservation(goal: goal, source: source, reviewDays: configuration.reviewDays, now: Date())
            guard let model = GoalPaceLineModel.make(goal: goal, observation: observation) else { return }
            adjustModel = (goal, model)
            showAdjust = true
        }
    }

    private func savingCard(_ suggestion: GoalSavingSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Holo 注意到")).font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary)
            Text(String(localized: "最近两个月每月都攒下 \(GoalPaceCopy.money(suggestion.monthlyAverage, roundUp: false)) 左右。要不要给它定个目标？"))
                .font(.holoEditorialSerif(size: 14.5, bold: false))
                .foregroundStyle(Color.holoAlmanacInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(String(localized: "定个储蓄目标")) { showSavingCreate = true }
                .buttonStyle(.holoPrimary)
                Button(String(localized: "不用了")) {
                    GoalSuggestionEngine.dismiss("saving")
                    withAnimation(.easeOut(duration: 0.2)) { savingSuggestion = nil }
                }
                .buttonStyle(.holoSecondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolSurface.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("weeklyReview.savingSuggestion")
    }

    private var hairline: some View {
        Rectangle().fill(Color.holoAlmanacInk.opacity(0.14)).frame(height: 0.5)
    }
}
