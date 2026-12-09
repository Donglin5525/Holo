//
//  TodayGoalFocusSection.swift
//  Holo
//
//  「今天」目标脉搏卡（2026-12-07 方向 A · 纸本主舞台）：
//  - 与「今日消费」脉搏卡完全同构：暖沙底 16pt 圆角、衬线主角进展、3pt 细进度轨、一句话节奏；
//  - 保留零参 init()（供 TodayReadOnlySection 兼容复用）与 `today-focus-goal` 标识；
//  - 节奏与进度全部复用目标模块既有观测结果，不在首页重算。
//

import SwiftUI
#if canImport(UIKit)
#else
import AppKit
#endif
import CoreData
import Combine

struct TodayGoalFocusSection: View {
    @ObservedObject private var repository = GoalRepository.shared
    @AppStorage("holo.today.focusGoalID") private var focusID = ""
    @State private var operationError: String?

    private var selected: Goal? {
        let active = repository.goals.filter { !$0.isDeleted && $0.deletedAt == nil && $0.goalStatus == .active }
        return active.first { $0.id.uuidString == focusID } ?? active.first
    }

    var body: some View {
        if let goal = selected {
            TodayFocusedGoalCard(goal: goal, onDelete: { id, cascading in
                do {
                    try repository.deleteGoal(id: id, deletingOwnedEntities: cascading)
                    GoalNotificationService.broadcastGoalDataChange()
                } catch { operationError = error.localizedDescription }
            })
            .id(goal.id)
            .alert("操作失败", isPresented: Binding(get: { operationError != nil }, set: { if !$0 { operationError = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: { Text(operationError ?? "") }
        }
    }
}

private struct TodayFocusedGoalCard: View {
    @ObservedObject var goal: Goal
    var onDelete: (UUID, Bool) -> Void
    @StateObject private var model = GoalProgressFactsModel()
    private let updates = NotificationCenter.default.publisher(for: .goalDataDidChange)
        .merge(with: NotificationCenter.default.publisher(for: .habitDataDidChange),
               NotificationCenter.default.publisher(for: .financeDataDidChange),
               NotificationCenter.default.publisher(for: .todoDataDidChange))

    var body: some View {
        if goal.managedObjectContext != nil, !goal.isDeleted, goal.deletedAt == nil {
            NavigationLink { detailView } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text(goal.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("详情 ›")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }

                    Spacer(minLength: 2)

                    if model.error == nil, let snapshot = model.state?.snapshot {
                        Text(GoalFactsPresentation.result(snapshot))
                            .font(.holoEditorialSerifFixed(size: 22, bold: true))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .foregroundStyle(Color.holoToolText)

                        if let progress = GoalFactsPresentation.progress(snapshot.result) {
                            HoloHairlineProgressTrack(
                                progress: progress.fraction,
                                tint: progress.exceeded ? Color.holoToolError : Color.holoToolText,
                                height: 3
                            )
                            .padding(.vertical, 4)
                        }

                        if let pace = paceSummary(snapshot) {
                            Text(pace)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    } else {
                        Text(model.error ?? "正在读取进展")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(2)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("today-focus-goal")
            .task {
                model.load(goal)
                await GoalHealthKitCache.shared.refreshIfNeeded(for: goal)
            }
            .onReceive(updates) { _ in model.load(goal) }
            #if canImport(UIKit)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in model.load(goal) }
            #else
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.load(goal) }
            #endif
        }
    }

    private func paceSummary(_ snapshot: GoalEvaluationSnapshot) -> String? {
        if let paceModel = GoalPaceLineModel.make(goal: goal, observation: snapshot.result) {
            let snoozed = GoalQuickAdjustService.isSnoozed(goalID: goal.id)
            if !(snoozed && paceModel.sentence.offersAdjustment) {
                return paceModel.sentence.text
            }
        }
        if let firstReq = snapshot.requirements?.first {
            return "\(firstReq.title) · \(firstReq.valueText)"
        }
        return nil
    }

    private var detailView: some View {
        GoalDetailView(goal: goal, onOpenLinkedEntity: { DeepLinkState.shared.navigate(to: $0) }, onDeleteRequested: onDelete)
    }
}
