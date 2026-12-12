//
//  GoalPaceInputBuilder.swift
//  Holo
//
//  从真实数据组装 GoalPaceJudge 的输入（首批 S1）：按结果来源选推算方式、读历史序列。
//  只读；与 GoalEvaluationSnapshotBuilder 同一套来源配置（GoalPlanResolver.resultConfiguration），
//  current / target / baseline 取自同一次结果观测，保证与列表、详情显示的数字一致。
//

import CoreData
import Foundation

@MainActor
enum GoalPaceInputBuilder {

    private static let day: TimeInterval = 86_400

    /// 组装失败（非量化、来源未观测、配置不完整）返回 nil，调用方视为「不说话」
    static func input(goal: Goal,
                      observation: GoalResultObservation,
                      now: Date = Date(),
                      finance: FinanceRepository? = nil,
                      calendar: Calendar = .current) -> GoalPaceInput? {
        let finance = finance ?? .shared
        guard goal.isQuantitative, goal.goalKindEnum != .maintain, let context = goal.managedObjectContext,
              observation.status == .observed,
              let current = observation.value ?? observation.moneyValue.map({ NSDecimalNumber(decimal: $0).doubleValue }),
              let target = observation.targetValue else { return nil }
        let configuration = GoalPlanResolver.resultConfiguration(goal: goal, in: context)
        guard let source = configuration.source else { return nil }

        let start = source.baselineObservedAt ?? goal.baselineDate ?? goal.createdAt
        let baseline = observation.baselineValue
        let decreasing = source.comparison == .trendDown || (baseline.map { target < $0 } ?? false)
        var input = GoalPaceInput(
            method: .unsupported, start: start, baseline: baseline, current: current, target: target,
            isDecreasing: decreasing, deadline: goal.deadline.map { endOfDay($0, calendar: calendar) }, now: now
        )
        if source.comparison == .stayBelow { return input }

        switch source.sourceType {
        case .ledger:
            input.method = .saving
            fillSaving(&input, goal: goal, source: source, finance: finance, calendar: calendar)
        case .habit:
            if source.aggregation == .sum {
                input.method = .periodSum
                input.baseline = 0
                if source.countsFromBaseline != true {
                    input.start = now.addingTimeInterval(-Double(configuration.reviewDays) * day)
                }
            } else {
                input.method = .measure
                // 习惯在建目标前的记录同样是有效趋势（「从已有数据长出目标」的前提），只按最近 28 天取，不截到建目标那天
                input.points = habitSeries(source: source, context: context, now: now)
            }
        case .manual:
            if goal.goalKindEnum == .cumulative {
                input.method = .periodSum
                input.baseline = 0
            } else {
                input.method = .measure
                input.points = manualSeries(goalID: goal.id, context: context, since: start, now: now)
            }
        case .healthKit:
            input.method = healthMethod(source.healthMetricKind)
            if input.method == .periodSum { input.baseline = 0 }
        }
        return input
    }

    /// UI 与回顾共用：一次给出结论（组装失败 = 拿不准）
    static func verdict(goal: Goal, observation: GoalResultObservation, now: Date = Date()) -> GoalPaceVerdict {
        guard let input = input(goal: goal, observation: observation, now: now) else {
            return .quiet(reason: "无法组装推算输入")
        }
        return GoalPaceJudge.judge(input)
    }

    // MARK: - 方式选择

    private static func healthMethod(_ kind: GoalHealthMetricKind?) -> GoalPaceMethod {
        switch kind {
        case .bodyMass, .bodyFatPercentage: return .twoPoint
        case .stepCount, .distanceWalkingRunning, .activeEnergyBurned, .workoutMinutes: return .periodSum
        case .sleepHours, .sleepAverage, .none: return .unsupported
        }
    }

    // MARK: - 序列

    private static func habitSeries(source: GoalPlanResultSourceV2, context: NSManagedObjectContext,
                                    now: Date) -> [GoalPacePoint] {
        guard let habitID = source.sourceID,
              let habit = HabitRepository.shared.findHabit(by: habitID) else { return [] }
        let habitUnit = HoloQuantityUnit.label(habit.unit)
        let unit = HoloQuantityUnit.label(source.unit) ?? habitUnit ?? HoloQuantityUnit.label(habit.unitText)
        guard let factor = HoloQuantityUnit.storedFactor(from: habitUnit ?? unit, to: unit) else { return [] }
        let windowStart = now.addingTimeInterval(-Double(GoalPaceJudge.measureWindowDays) * day)
        let request = HabitRecord.fetchRequest()
        request.predicate = NSPredicate(format: "habitId == %@ AND value != nil AND deletedAt == nil AND date >= %@ AND date <= %@",
                                        habitID as CVarArg, windowStart as NSDate, now as NSDate)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        let records = (try? context.fetch(request)) ?? []
        return records.compactMap { record in
            record.valueDouble.map { GoalPacePoint(date: record.date, value: $0 * factor) }
        }
    }

    private static func manualSeries(goalID: UUID, context: NSManagedObjectContext,
                                     since: Date, now: Date) -> [GoalPacePoint] {
        let windowStart = now.addingTimeInterval(-Double(GoalPaceJudge.measureWindowDays) * day)
        let request = GoalMetricLog.fetchRequest()
        request.predicate = NSPredicate(format: "goalId == %@ AND date >= %@ AND date <= %@",
                                        goalID as CVarArg, max(since, windowStart) as NSDate, now as NSDate)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        let logs = (try? context.fetch(request)) ?? []
        return logs.map { GoalPacePoint(date: $0.date, value: $0.value) }
    }

    /// 储蓄：起算后每个完整自然月的变化（最多最近 3 个）+ 本月 1 号的数值
    private static func fillSaving(_ input: inout GoalPaceInput, goal: Goal, source: GoalPlanResultSourceV2,
                                   finance: FinanceRepository, calendar: Calendar) {
        let scope = source.resolvedLedgerScope
        let raw: (Date) -> Double? = { date in
            switch scope {
            case .wholeLedgerDelta:
                return NSDecimalNumber(decimal: finance.getCumulativeBalance(before: date)).doubleValue
            case .accountDelta, .accountBalance:
                guard let accountID = source.ledgerScope?.accountID,
                      case .observed(let balance, _, _, _) = finance.accountBalanceObservation(accountId: accountID, before: date)
                else { return nil }
                return NSDecimalNumber(decimal: balance).doubleValue
            }
        }
        let isDelta = scope != .accountBalance
        guard let startRaw = raw(input.start),
              let thisMonth = calendar.dateInterval(of: .month, for: input.now)?.start else { return }
        let offset = isDelta ? startRaw : 0

        var boundaries: [Date] = []
        var cursor = thisMonth
        for _ in 0...GoalPaceJudge.savingMaxMonths {
            guard cursor >= input.start else { break }
            boundaries.insert(cursor, at: 0)
            guard let previous = calendar.date(byAdding: .month, value: -1, to: cursor) else { break }
            cursor = previous
        }
        let values = boundaries.compactMap { date in raw(date).map { (date, $0 - offset) } }
        guard values.count == boundaries.count, let anchor = values.last else { return }
        input.monthlyChanges = zip(values, values.dropFirst()).map { $1.1 - $0.1 }
        input.savingMonthAnchor = GoalPacePoint(date: anchor.0, value: anchor.1)
    }

    private static func endOfDay(_ date: Date, calendar: Calendar) -> Date {
        calendar.startOfDay(for: date).addingTimeInterval(day - 1)
    }
}
