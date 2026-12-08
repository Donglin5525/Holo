//
//  WeeklyGoalDigest.swift
//  Holo
//
//  每周回顾「目标这周」（首批 S6）：每个进行中的目标一行。
//  左边目标名，右边这周的变化；跟得上的只加「按计划 / 下一步已排」小标记，需要关注的才多一行短句。
//  - 测量值：这周的变化（−0.6 kg）
//  - 储蓄：本月已攒（工资按月到账，按周看没有意义）
//  - 期内累计：这周新增
//  - 行动型：这周完成几步；下一步没排时「下一步还没排 · 去安排」
//  需要关注的排前面，最多列 6 个，其余收成「还有 N 个目标都按计划」。
//

import CoreData
import Foundation

enum WeeklyGoalRowAction: Equatable {
    case adjust
    case arrange
}

struct WeeklyGoalRow: Identifiable, Equatable {
    let id: UUID
    let icon: String
    let title: String
    let change: String
    var mark: String?
    var note: String?
    var action: WeeklyGoalRowAction?
    var needsAttention: Bool { note != nil }
}

@MainActor
enum WeeklyGoalDigest {

    nonisolated static let visibleLimit = 6

    static func rows(weekStart: Date, now: Date = Date(), calendar: Calendar = .current) -> [WeeklyGoalRow] {
        GoalRepository.shared.loadIfNeeded()
        return GoalRepository.shared.goals
            .filter { !$0.isInvalidated && $0.deletedAt == nil && $0.goalStatus == .active }
            .compactMap { goal in
                goal.isQuantitative
                    ? quantitativeRow(goal: goal, weekStart: weekStart, now: now, calendar: calendar)
                    : processRow(goal: goal, weekStart: weekStart, now: now)
            }
    }

    /// 需要关注的在前（保持原有相对顺序），超过上限的收起
    static func arrange(_ rows: [WeeklyGoalRow], limit: Int = visibleLimit) -> (shown: [WeeklyGoalRow], hiddenCount: Int) {
        let ordered = rows.filter(\.needsAttention) + rows.filter { !$0.needsAttention }
        return (Array(ordered.prefix(limit)), max(0, ordered.count - limit))
    }

    // MARK: - 量化目标

    private static func quantitativeRow(goal: Goal, weekStart: Date, now: Date, calendar: Calendar) -> WeeklyGoalRow? {
        guard let context = goal.managedObjectContext else { return nil }
        let configuration = GoalPlanResolver.resultConfiguration(goal: goal, in: context)
        guard let source = configuration.source else { return nil }
        let builder = GoalEvaluationSnapshotBuilder.makeDefault()
        let current = builder.resultObservation(goal: goal, source: source, reviewDays: configuration.reviewDays, now: now)
        guard current.status == .observed, let value = numeric(current) else {
            return WeeklyGoalRow(id: goal.id, icon: goal.displayIcon, title: goal.title, change: String(localized: "这周没有记录"))
        }

        let change: String
        switch source.sourceType {
        case .ledger:
            let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? weekStart
            let start = numeric(builder.resultObservation(goal: goal, source: source, reviewDays: configuration.reviewDays, now: monthStart)) ?? 0
            change = String(localized: "本月 \(signedMoney(value - start))")
        case .habit where source.aggregation == .sum:
            let added = weekSum(habitID: source.sourceID, weekStart: weekStart, now: now, context: context)
            change = added > 0 ? "+" + GoalPaceCopy.amount(added, unit: current.unit, roundUp: false) : String(localized: "这周没有记录")
        default:
            if let observedAt = current.observedAt, observedAt < weekStart {
                change = String(localized: "这周没有记录")
            } else {
                let start = numeric(builder.resultObservation(goal: goal, source: source, reviewDays: configuration.reviewDays, now: weekStart))
                change = start.map { signedAmount(value - $0, unit: current.unit) } ?? GoalPaceCopy.amount(value, unit: current.unit, roundUp: false)
            }
        }

        var row = WeeklyGoalRow(id: goal.id, icon: goal.displayIcon, title: goal.title, change: change)
        guard let input = GoalPaceInputBuilder.input(goal: goal, observation: current, now: now) else { return row }
        let verdict = GoalPaceJudge.judge(input)
        switch verdict {
        case .onTrack:
            row.mark = String(localized: "按计划")
        case .achieved:
            row.mark = String(localized: "已达成")
        case .short:
            row.note = GoalPaceCopy.sentence(verdict: verdict, input: input, unit: current.unit, isMoney: current.moneyValue != nil)?.text
            row.action = GoalQuickAdjustService.isSnoozed(goalID: goal.id, now: now) ? nil : .adjust
        case .quiet:
            break
        }
        return row
    }

    // MARK: - 行动型目标

    private static func processRow(goal: Goal, weekStart: Date, now: Date) -> WeeklyGoalRow {
        let tasks = goal.sortedTasks
        let doneThisWeek = tasks.filter { task in task.completed && (task.completedAt.map { $0 >= weekStart && $0 <= now } ?? false) }.count
        let hasOpen = tasks.contains { !$0.completed }
        var row = WeeklyGoalRow(id: goal.id, icon: goal.displayIcon, title: goal.title,
                                change: doneThisWeek > 0 ? String(localized: "完成 \(doneThisWeek) 步") : String(localized: "这周没有记录"))
        if hasOpen || !goal.sortedHabits.isEmpty {
            row.mark = hasOpen ? String(localized: "下一步已排") : nil
        } else {
            row.note = String(localized: "下一步还没排")
            row.action = .arrange
        }
        return row
    }

    // MARK: - 数值与格式

    private static func numeric(_ observation: GoalResultObservation) -> Double? {
        guard observation.status == .observed else { return nil }
        return observation.value ?? observation.moneyValue.map { NSDecimalNumber(decimal: $0).doubleValue }
    }

    private static func weekSum(habitID: UUID?, weekStart: Date, now: Date, context: NSManagedObjectContext) -> Double {
        guard let habitID else { return 0 }
        let request = HabitRecord.fetchRequest()
        request.predicate = NSPredicate(format: "habitId == %@ AND value != nil AND deletedAt == nil AND date >= %@ AND date <= %@",
                                        habitID as CVarArg, weekStart as NSDate, now as NSDate)
        return ((try? context.fetch(request)) ?? []).compactMap(\.valueDouble).reduce(0, +)
    }

    static func signedAmount(_ delta: Double, unit: String?) -> String {
        let rounded = (delta * 10).rounded() / 10
        let unitText = unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
        if rounded == 0 { return "0" + unitText }
        return (rounded > 0 ? "+" : "−") + GoalMetricEvaluator.formatValue(abs(rounded)) + unitText
    }

    static func signedMoney(_ delta: Double) -> String {
        let text = NumberFormatter.currencyTrimmed.string(from: NSNumber(value: abs(delta.rounded()))) ?? "¥\(Int(abs(delta)))"
        return (delta < 0 ? "−" : "+") + text
    }
}
