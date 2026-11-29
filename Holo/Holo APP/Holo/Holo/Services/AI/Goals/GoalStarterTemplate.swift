//
//  GoalStarterTemplate.swift
//  Holo
//
//  常见目标一键起步（第二批 ②）：5 个高频起点（减重 / 存钱 / 读书 / 运动 / 睡够）。
//  负责：匹配已有习惯、无习惯时按需补建、组装 GoalDraft（走与手动表单相同的保存路径）。
//

import CoreData
import Foundation

enum GoalStarterTemplateKind: String, CaseIterable, Identifiable, Equatable {
    case loseWeight
    case saveMoney
    case reading
    case workout
    case sleep

    var id: String { rawValue }

    var name: String {
        switch self {
        case .loseWeight: return String(localized: "减重")
        case .saveMoney: return String(localized: "存钱")
        case .reading: return String(localized: "读书")
        case .workout: return String(localized: "运动")
        case .sleep: return String(localized: "睡够")
        }
    }

    var emoji: String {
        switch self {
        case .loseWeight: return "💪"
        case .saveMoney: return "💰"
        case .reading: return "📚"
        case .workout: return "🏃"
        case .sleep: return "😴"
        }
    }

    var systemImage: String {
        switch self {
        case .loseWeight: return "scalemass"
        case .saveMoney: return "banknote"
        case .reading: return "book"
        case .workout: return "figure.run"
        case .sleep: return "moon.zzz"
        }
    }

    var unit: String {
        switch self {
        case .loseWeight: return "kg"
        case .saveMoney: return "¥"
        case .reading: return String(localized: "分钟")
        case .workout: return String(localized: "分钟")
        case .sleep: return String(localized: "小时")
        }
    }

    var presetTargets: [Double] {
        switch self {
        case .loseWeight: return [70, 65, 60]
        case .saveMoney: return [10_000, 30_000, 50_000]
        case .reading: return [300, 600, 900]
        case .workout: return [90, 150, 240]
        case .sleep: return [7, 7.5, 8]
        }
    }

    var usesHealthKit: Bool {
        self == .workout || self == .sleep
    }

    var healthMetricKind: GoalHealthMetricKind? {
        switch self {
        case .workout: return .workoutMinutes
        case .sleep: return .sleepAverage
        default: return nil
        }
    }
}

struct GoalStarterHabitMatch: Equatable {
    let habitID: UUID
    let habitName: String
    let unit: String?
    let latestValue: Double?
}

@MainActor
enum GoalStarterTemplateService {

    /// 查找可复用的体重习惯（测量类 + 名称含「体重/weight」或质量单位）
    static func matchWeightHabit(from habits: [Habit], context: NSManagedObjectContext) -> GoalStarterHabitMatch? {
        let matched = habits.renderable.first { habit in
            guard habit.isMeasureType, !habit.isBadHabit, !habit.isArchived else { return false }
            let lower = habit.name.lowercased()
            let unit = HoloQuantityUnit.label(habit.unit) ?? HoloQuantityUnit.label(habit.unitText)
            return lower.contains("体重") || lower.contains("weight") || HoloQuantityUnit.isMass(unit)
        }
        guard let habit = matched else { return nil }
        let latest = GoalEvaluationSnapshotBuilder.valuedHabitRecord(habitID: habit.id, in: context, before: Date())?.value
        let unit = HoloQuantityUnit.label(habit.unit) ?? HoloQuantityUnit.label(habit.unitText)
        return GoalStarterHabitMatch(habitID: habit.id, habitName: habit.name, unit: unit, latestValue: latest)
    }

    /// 查找可复用的阅读习惯（累计类 + 名称含「阅读/读书/read」）
    static func matchReadingHabit(from habits: [Habit]) -> GoalStarterHabitMatch? {
        let matched = habits.renderable.first { habit in
            guard habit.isCountType, !habit.isBadHabit, !habit.isArchived else { return false }
            let lower = habit.name.lowercased()
            return lower.contains("阅读") || lower.contains("读书") || lower.contains("read")
        }
        guard let habit = matched else { return nil }
        let unit = HoloQuantityUnit.label(habit.unit) ?? HoloQuantityUnit.label(habit.unitText)
        return GoalStarterHabitMatch(habitID: habit.id, habitName: habit.name, unit: unit, latestValue: nil)
    }

    /// 纯标题生成（便于单测与界面预览复用）
    static func makeTitle(kind: GoalStarterTemplateKind, target: Double?, customName: String = "", unit: String? = nil) -> String {
        let formatted = target.map { GoalMetricEvaluator.formatValue($0) }
        switch kind {
        case .loseWeight:
            let u = (unit?.isEmpty == false ? unit! : kind.unit)
            if let formatted { return String(localized: "减重到 \(formatted) \(u)") }
            return String(localized: "减重到 __ \(u)")
        case .saveMoney:
            let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            let nameText = trimmed.isEmpty ? "__" : trimmed
            let amountText = target.map { GoalPaceCopy.money($0, roundUp: false) } ?? "¥__"
            return String(localized: "给\(nameText)攒 \(amountText)")
        case .reading:
            let u = (unit?.isEmpty == false ? unit! : kind.unit)
            if let formatted { return String(localized: "每月读书 \(formatted) \(u)") }
            return String(localized: "每月读书 __ \(u)")
        case .workout:
            if let formatted { return String(localized: "每周运动 \(formatted) \(kind.unit)") }
            return String(localized: "每周运动 __ \(kind.unit)")
        case .sleep:
            if let formatted { return String(localized: "最近 7 晚平均睡 \(formatted) \(kind.unit)") }
            return String(localized: "最近 7 晚平均睡 __ \(kind.unit)")
        }
    }

    /// 组装草案（若减重/读书没有现成习惯，自动新建对应习惯后再绑定）
    static func buildDraftAndSave(
        kind: GoalStarterTemplateKind,
        target: Double,
        customName: String = "",
        deadlineMonths: Int? = nil,
        matchedHabit: GoalStarterHabitMatch? = nil,
        useHealthKit: Bool = true,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> GoalDraftSaveResult {
        let deadline = deadlineMonths.flatMap { calendar.date(byAdding: .month, value: $0, to: now) }
        let draft: GoalDraft
        switch kind {
        case .loseWeight:
            let habitID: UUID
            let unit: String
            let baseline: Double?
            if let matchedHabit {
                habitID = matchedHabit.habitID
                unit = matchedHabit.unit ?? "kg"
                baseline = matchedHabit.latestValue
            } else {
                let created = try createStarterHabit(
                    name: String(localized: "体重"), icon: "scalemass", color: "#EA580C",
                    unit: "kg", aggregation: .latest
                )
                habitID = created.id
                unit = "kg"
                baseline = nil
            }
            var built = GoalQuickDraft.habitTarget(
                title: makeTitle(kind: .loseWeight, target: target, unit: unit),
                habitID: habitID, unit: unit, baseline: baseline ?? target,
                target: target, decreasing: true, deadline: deadline
            )
            if baseline == nil { built.metricBaselineValue = nil }
            built.domain = .health
            built.iconEmoji = kind.emoji
            draft = built

        case .saveMoney:
            var built = GoalQuickDraft.saving(
                title: makeTitle(kind: .saveMoney, target: target, customName: customName),
                amount: target, start: now, deadline: deadline
            )
            built.iconEmoji = kind.emoji
            draft = built

        case .reading:
            let habitID: UUID
            let unit: String
            if let matchedHabit {
                habitID = matchedHabit.habitID
                unit = matchedHabit.unit ?? String(localized: "分钟")
            } else {
                let created = try createStarterHabit(
                    name: String(localized: "阅读"), icon: "book", color: "#3B82F6",
                    unit: String(localized: "分钟"), aggregation: .sum
                )
                habitID = created.id
                unit = String(localized: "分钟")
            }
            let bounds = GoalCumulativePeriod.monthly.bounds(containing: now, calendar: calendar)
            var built = GoalQuickDraft.habitCumulative(
                title: makeTitle(kind: .reading, target: target, unit: unit),
                habitID: habitID, unit: unit, target: target,
                periodStart: bounds?.start ?? now, deadline: bounds?.deadline
            )
            built.domain = .learning
            built.iconEmoji = kind.emoji
            draft = built

        case .workout:
            let bounds = GoalCumulativePeriod.weekly.bounds(containing: now, calendar: calendar)
            var built = GoalQuickDraft.workout(
                title: makeTitle(kind: .workout, target: target),
                minutes: target, periodStart: bounds?.start ?? now,
                deadline: bounds?.deadline, useHealthKit: useHealthKit
            )
            built.iconEmoji = kind.emoji
            draft = built

        case .sleep:
            var built = GoalQuickDraft.sleep(
                title: makeTitle(kind: .sleep, target: target),
                hours: target, useHealthKit: useHealthKit
            )
            built.iconEmoji = kind.emoji
            draft = built
        }

        let result = try GoalRepository.shared.saveDraft(draft, allowAIContext: true, source: "manual")
        GoalNotificationService.broadcastGoalDataChange()
        return result
    }

    private static func createStarterHabit(
        name: String, icon: String, color: String, unit: String, aggregation: HabitAggregationType
    ) throws -> Habit {
        let context = CoreDataStack.shared.viewContext
        let habit = Habit.create(
            in: context, name: name, icon: icon, color: color,
            type: .numeric, unit: unit, aggregationType: aggregation
        )
        try context.save()
        HabitRepository.shared.loadActiveHabits()
        NotificationCenter.default.post(name: .habitDataDidChange, object: nil)
        return habit
    }
}
