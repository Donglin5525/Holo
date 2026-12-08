//
//  GoalQuickAdjustService.swift
//  Holo
//
//  「调整一下」（首批 S2）：按时完不成时，给两个算好的现实选项 + 先不改。
//  - 延后截止日：目标值不变，按最近速度推算能达成的日期（储蓄取到下个月 1 号；期内累计目标不提供）
//  - 改目标值：截止日不变，按最近速度推算截止时能到的数（按单位取整到「做得到」的一侧）
//  - 先不改：本机静默 7 天，这期间 Today / 详情 / 每周回顾都不再给「调整一下」
//  写入复用目标调整提交（changeSuccessCriteria，单独确认 = 用户在弹层点「确定」），进入调整记录与版本历史。
//

import Foundation

enum GoalQuickAdjustChoice: Equatable, Hashable {
    case extendDeadline(Date)
    case changeTarget(Double)
    case keep
}

@MainActor
enum GoalQuickAdjustService {

    static let snoozeDays = 7
    private static let snoozeKeyPrefix = "holo.goal.paceSnooze."

    // MARK: - 选项

    static func choices(verdict: GoalPaceVerdict, input: GoalPaceInput, calendar: Calendar = .current) -> [GoalQuickAdjustChoice] {
        guard case .short(_, _, _, let adjustment) = verdict else { return [] }
        var result: [GoalQuickAdjustChoice] = []
        if input.method != .periodSum, let reachable = adjustment.reachableDate,
           let date = roundedDeadline(reachable, method: input.method, calendar: calendar) {
            result.append(.extendDeadline(date))
        }
        if let value = roundedTarget(adjustment.valueAtDeadline, input: input) {
            result.append(.changeTarget(value))
        }
        result.append(.keep)
        return result
    }

    private static func roundedDeadline(_ date: Date, method: GoalPaceMethod, calendar: Calendar) -> Date? {
        guard method == .saving else { return calendar.startOfDay(for: date) }
        guard let monthStart = calendar.dateInterval(of: .month, for: date)?.start else { return nil }
        return calendar.date(byAdding: .month, value: 1, to: monthStart)
    }

    /// 取整到「做得到」的一侧；与当前值、原目标值没有实质差别时不提供
    private static func roundedTarget(_ value: Double, input: GoalPaceInput) -> Double? {
        let step: Double
        switch input.method {
        case .saving: step = 1000
        case .periodSum: step = 10
        default: step = abs(input.target) >= 100 ? 5 : 0.5
        }
        let rounded = input.isDecreasing ? (value / step).rounded(.up) * step : (value / step).rounded(.down) * step
        let meaningful = abs(rounded - input.target) >= step && abs(rounded - input.current) >= step
        let towardTarget = input.isDecreasing ? rounded < input.current : rounded > input.current
        return meaningful && towardTarget ? rounded : nil
    }

    /// 改目标值后同步更新标题里的旧数字（例如「本月读书 600 分钟」改到 500 →「本月读书 500 分钟」）。
    /// 仅当旧数字在标题里按数字边界唯一出现一次时替换；未出现或出现多次（有歧义）则原样保留。
    nonisolated static func updatedTitle(_ title: String, oldTarget: Double, newTarget: Double) -> String {
        guard oldTarget.isFinite, newTarget.isFinite, abs(oldTarget - newTarget) > 1e-9 else { return title }
        let plainOld = GoalMetricEvaluator.formatValue(oldTarget)
        let plainNew = GoalMetricEvaluator.formatValue(newTarget)
        var candidates: [(old: String, new: String)] = [(plainOld, plainNew)]
        if let groupedOld = groupedNumber(oldTarget), groupedOld != plainOld,
           let groupedNew = groupedNumber(newTarget) {
            candidates.insert((groupedOld, groupedNew), at: 0)
        }
        for pair in candidates {
            let escaped = NSRegularExpression.escapedPattern(for: pair.old)
            let pattern = "(?<![0-9.,])" + escaped + "(?![0-9.,])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(title.startIndex..., in: title)
            let matches = regex.matches(in: title, range: range)
            if matches.count == 1, let matchRange = Range(matches[0].range, in: title) {
                var result = title
                result.replaceSubrange(matchRange, with: pair.new)
                return result
            }
            if matches.count > 1 { return title }
        }
        return title
    }

    private nonisolated static func groupedNumber(_ value: Double) -> String? {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        formatter.maximumFractionDigits = abs(value.rounded() - value) < 1e-6 ? 0 : 1
        return formatter.string(from: NSNumber(value: value))
    }

    // MARK: - 先不改

    static func isSnoozed(goalID: UUID, now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard let until = defaults.object(forKey: snoozeKeyPrefix + goalID.uuidString) as? Date else { return false }
        return until > now
    }

    static func snooze(goalID: UUID, now: Date = Date(), defaults: UserDefaults = .standard) {
        defaults.set(now.addingTimeInterval(Double(snoozeDays) * 86_400), forKey: snoozeKeyPrefix + goalID.uuidString)
    }

    // MARK: - 写入

    static func apply(_ choice: GoalQuickAdjustChoice, goal: Goal, now: Date = Date()) async throws {
        let criteria: GoalAdjustmentCriteriaChangeV2
        let summary: String
        switch choice {
        case .keep:
            snooze(goalID: goal.id, now: now)
            return
        case .extendDeadline(let date):
            criteria = GoalAdjustmentCriteriaChangeV2(newSuccessCriteria: nil, newTargetValue: nil, newDeadline: date,
                                                      reason: String(localized: "按最近的节奏延后截止日"))
            summary = String(localized: "截止日改到 \(GoalPaceCopy.dayText(date))")
        case .changeTarget(let value):
            criteria = GoalAdjustmentCriteriaChangeV2(newSuccessCriteria: nil, newTargetValue: value, newDeadline: nil,
                                                      reason: String(localized: "按最近的节奏调整目标值"))
            summary = String(localized: "目标值改成 \(GoalMetricEvaluator.formatValue(value))")
        }
        let plan = try GoalPlanResolver.resolveCurrentPlan(goal: goal, now: now, in: CoreDataStack.shared.viewContext, persist: true)
        let operation = GoalAdjustmentOperationV2(id: UUID().uuidString, kind: .changeSuccessCriteria,
                                                  criteriaChange: criteria, proposedSummary: summary, reason: criteria.reason)
        let draft = GoalAdjustmentDraftV2(
            draftID: UUID(), goalID: goal.id, baseRevisionID: plan.revisionID, sourceReportMessageID: nil,
            sourceDigest: "quick-adjust", createdAt: now, expiresAt: now.addingTimeInterval(GoalAdjustmentDraftV2.defaultValidity),
            operations: [operation], expectedObservation: nil
        )
        _ = try await GoalAdjustmentCommitService.shared.commit(
            input: GoalAdjustmentCommitInput(goalID: goal.id, draft: draft, criteriaChangeConfirmed: true, now: now)
        )
    }
}
