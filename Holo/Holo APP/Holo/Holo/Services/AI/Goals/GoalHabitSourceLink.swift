//
//  GoalHabitSourceLink.swift
//  Holo
//
//  习惯 → 以它为进度数据的目标（首批 S3）。习惯行副标题（HabitRowView）、习惯回顾页的目标入口与建议判定共用。
//  一个习惯同时是多个目标的进度数据时，取最早截止的那个（没有截止日的排最后）。
//

import CoreData
import Foundation

@MainActor
enum GoalHabitSourceLink {

    /// 以该习惯为结果来源的进行中目标（最早截止优先）
    static func goals(usingHabit habitID: UUID, repository: GoalRepository? = nil) -> [Goal] {
        let repository = repository ?? .shared
        repository.loadIfNeeded()
        return repository.goals
            .filter { goal in
                guard !goal.isDeleted, goal.deletedAt == nil, goal.goalStatus == .active,
                      let context = goal.managedObjectContext,
                      let source = GoalPlanResolver.resultConfiguration(goal: goal, in: context).source else { return false }
                return source.sourceType == .habit && source.sourceID == habitID
            }
            .sorted { ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
    }

    /// 批量计算多个习惯的目标副标题（单次遍历活跃目标，避免每行重复全表扫描与目标解码）
    static func tileSublines(
        for habitIDs: Set<UUID>,
        repository: GoalRepository? = nil,
        habitRepository: HabitRepository? = nil,
        now: Date = Date()
    ) -> [UUID: String] {
        let repository = repository ?? .shared
        let habitRepository = habitRepository ?? .shared
        guard !habitIDs.isEmpty else { return [:] }
        repository.loadIfNeeded()
        var bestByHabit: [UUID: (goal: Goal, source: GoalPlanResultSourceV2, reviewDays: Int)] = [:]
        for goal in repository.goals {
            guard !goal.isDeleted, goal.deletedAt == nil, goal.goalStatus == .active,
                  let context = goal.managedObjectContext else { continue }
            let configuration = GoalPlanResolver.resultConfiguration(goal: goal, in: context)
            guard let source = configuration.source,
                  source.sourceType == .habit,
                  let sourceID = source.sourceID,
                  habitIDs.contains(sourceID) else { continue }
            if let existing = bestByHabit[sourceID] {
                if (goal.deadline ?? .distantFuture) < (existing.goal.deadline ?? .distantFuture) {
                    bestByHabit[sourceID] = (goal, source, configuration.reviewDays)
                }
            } else {
                bestByHabit[sourceID] = (goal, source, configuration.reviewDays)
            }
        }
        guard !bestByHabit.isEmpty else { return [:] }

        let builder = GoalEvaluationSnapshotBuilder(
            context: habitRepository.context,
            financeRepository: .shared,
            budgetRepository: .shared,
            habitRepository: habitRepository
        )
        var result: [UUID: String] = [:]
        for (habitID, match) in bestByHabit {
            guard let habit = habitRepository.findHabit(by: habitID), !habit.isInvalidated else { continue }
            let observation = builder.resultObservation(
                goal: match.goal, source: match.source, reviewDays: match.reviewDays, now: now
            )
            guard observation.status == .observed,
                  let value = observation.value,
                  let target = observation.targetValue else { continue }
            result[habitID] = subline(
                value: value, target: target, unit: observation.unit,
                isSum: match.source.aggregation == .sum, isAchieved: observation.isAchieved == true
            )
        }
        return result
    }

    /// 习惯行副标题：「离 65 kg 还差 7.4 kg」/「本期还差 130 分钟」/「已达到 65 kg」；拿不到观测时 nil
    static func tileSubline(for habit: Habit, now: Date = Date()) -> String? {
        guard let goal = goals(usingHabit: habit.id).first, let context = goal.managedObjectContext else { return nil }
        let configuration = GoalPlanResolver.resultConfiguration(goal: goal, in: context)
        guard let source = configuration.source else { return nil }
        let observation = GoalEvaluationSnapshotBuilder.makeDefault()
            .resultObservation(goal: goal, source: source, reviewDays: configuration.reviewDays, now: now)
        guard observation.status == .observed, let value = observation.value, let target = observation.targetValue else { return nil }
        return subline(value: value, target: target, unit: observation.unit,
                       isSum: source.aggregation == .sum, isAchieved: observation.isAchieved == true)
    }

    static func subline(value: Double, target: Double, unit: String?, isSum: Bool, isAchieved: Bool) -> String {
        let unitText = unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
        let targetText = GoalMetricEvaluator.formatValue(target) + unitText
        if isAchieved { return String(localized: "已达到 \(targetText)") }
        let remaining = GoalMetricEvaluator.formatValue((abs(target - value) * 10).rounded() / 10) + unitText
        return isSum ? String(localized: "还差 \(remaining)") : String(localized: "离 \(targetText) 还差 \(remaining)")
    }
}
