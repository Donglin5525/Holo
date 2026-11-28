//
//  GoalQuickDraft.swift
//  Holo
//
//  快速建目标的草案工厂（首批 S5 / S6）：习惯单项页「定个目标」、每周回顾「定个储蓄目标」共用。
//  只组装 GoalDraft，保存仍走 GoalRepository.saveDraft（与手动表单同一路径）；
//  截止日用保存端解析时的同一个格式器写出，读写一个口径。
//

import Foundation

enum GoalQuickDraft {

    static func empty(title: String, domain: GoalDomain, deadline: Date?) -> GoalDraft {
        GoalDraft(
            id: UUID().uuidString, title: title, summary: nil, domain: domain, iconEmoji: nil,
            desiredOutcome: nil, motivation: nil,
            deadlineText: deadline.map { GoalWorkshopValidator.strictDayFormatter.string(from: $0) },
            tasks: [], habits: [], missingInfoWarnings: []
        )
    }

    /// 测量类习惯 → 达标型目标（起点 = 最新记录）
    static func habitTarget(title: String, habitID: UUID, unit: String?, baseline: Double, target: Double,
                            decreasing: Bool, deadline: Date?) -> GoalDraft {
        var draft = empty(title: title, domain: GoalDomain.infer(from: title), deadline: deadline)
        draft.goalKind = .target
        draft.metricSource = .habit
        draft.sourceHabitId = habitID
        draft.metricUnit = unit
        draft.metricTargetValue = target
        draft.metricBaselineValue = baseline
        draft.metricComparison = decreasing ? .trendDown : .trendUp
        draft.metricComparisonIsExplicit = true
        return draft
    }

    /// 累计类习惯 → 累积型目标（按周/按月累计）
    static func habitCumulative(title: String, habitID: UUID, unit: String?, target: Double,
                                periodStart: Date, deadline: Date?) -> GoalDraft {
        var draft = empty(title: title, domain: GoalDomain.infer(from: title), deadline: deadline)
        draft.goalKind = .cumulative
        draft.metricSource = .habit
        draft.sourceHabitId = habitID
        draft.metricUnit = unit
        draft.metricTargetValue = target
        draft.metricStartDate = periodStart
        draft.metricComparison = .reach
        return draft
    }

    /// 储蓄 → 累积型目标（全部账户余额增加，从 start 起算）
    static func saving(title: String, amount: Double, start: Date, deadline: Date?) -> GoalDraft {
        var draft = empty(title: title, domain: .finance, deadline: deadline)
        draft.goalKind = .cumulative
        draft.metricSource = .ledger
        draft.ledgerScope = GoalLedgerScopePayload(kind: .wholeLedgerDelta, accountID: nil)
        draft.metricUnit = "¥"
        draft.metricTargetValue = amount
        draft.metricStartDate = start
        draft.metricComparison = .reach   // 与新建表单累积型口径一致（GoalEditForm 选来源时置 .reach）
        return draft
    }

    /// 苹果健康运动时长（或降级手动记录）→ 累积型目标
    static func workout(title: String, minutes: Double, periodStart: Date, deadline: Date?, useHealthKit: Bool) -> GoalDraft {
        var draft = empty(title: title, domain: .health, deadline: deadline)
        draft.goalKind = .cumulative
        draft.metricSource = useHealthKit ? .healthKit : .manual
        draft.healthMetricKind = useHealthKit ? .workoutMinutes : nil
        draft.metricUnit = GoalHealthMetricKind.workoutMinutes.defaultUnit
        draft.metricTargetValue = minutes
        draft.metricStartDate = periodStart
        draft.metricComparison = .reach
        return draft
    }

    /// 苹果健康最近 7 晚平均睡眠（或降级手动记录）→ 达标型目标
    static func sleep(title: String, hours: Double, useHealthKit: Bool) -> GoalDraft {
        var draft = empty(title: title, domain: .health, deadline: nil)
        draft.goalKind = .target
        draft.metricSource = useHealthKit ? .healthKit : .manual
        draft.healthMetricKind = useHealthKit ? .sleepAverage : nil
        draft.metricUnit = GoalHealthMetricKind.sleepAverage.defaultUnit
        draft.metricTargetValue = hours
        draft.metricComparison = .trendUp
        draft.metricComparisonIsExplicit = true
        return draft
    }
}
