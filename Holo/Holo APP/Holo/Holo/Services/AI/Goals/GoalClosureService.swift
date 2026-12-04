//
//  GoalClosureService.swift
//  Holo
//
//  目标达成 / 主动结束后的收尾服务（第三批 ⑥）：
//  - 从真实记录组装回顾卡（天数、记录次数、变化量、走势点、基于真实波动提炼的一句话回顾）
//  - 将回顾卡快照写入 GoalPlanRevision 的 closureRecord（JSON 扩展，零 Core Data / CloudKit Schema 改动，跨设备同步）
//  - 支持「转成保持目标」：完成原目标并新建一个 goalKind == .maintain 的保持目标，沿用同一进度数据源
//  - 供记忆长廊按时间混排读取已保存的回顾卡
//

import CoreData
import Foundation

@MainActor
enum GoalClosureService {

    // MARK: - 组装回顾卡

    static func buildCard(
        for goal: Goal,
        isEarlyStop: Bool,
        isGracefulPivot: Bool = false,
        userReason: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> GoalClosureRecordV1 {
        let context = goal.managedObjectContext ?? CoreDataStack.shared.viewContext
        let startDay = calendar.startOfDay(for: goal.baselineDate ?? goal.createdAt)
        let endDay = calendar.startOfDay(for: now)
        let daysElapsed = max(1, (calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0) + 1)

        let series = loadSeries(for: goal, in: context, since: startDay, through: now)
        let unit = HoloQuantityUnit.label(goal.metricUnit) ?? goal.metricUnit
        let isMoney = goal.metricSourceEnum == .ledger || unit == "¥"
        let startValue = goal.baselineValueDouble ?? series.first?.value
        let endValue = series.last?.value ?? GoalMetricEvaluator.evaluate(goal: goal)?.currentValue

        let formatVal: (Double) -> String = { value in
            if isMoney { return GoalPaceCopy.money(value, roundUp: false) }
            let unitSuffix = unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
            return GoalMetricEvaluator.formatValue(value) + unitSuffix
        }

        let startText = startValue.map(formatVal)
        let endText = endValue.map(formatVal)
        let deltaText: String? = {
            guard let startValue, let endValue else { return nil }
            let diff = abs(endValue - startValue)
            guard diff > 1e-6 else { return nil }
            if isMoney { return GoalPaceCopy.money(diff, roundUp: false) }
            let unitSuffix = unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
            return GoalMetricEvaluator.formatValue(diff) + unitSuffix
        }()

        let sparkline = downsample(series.map(\.value), maxPoints: 16)
        let trimmedReason = userReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanReason = (trimmedReason?.isEmpty == false) ? trimmedReason : nil
        let effectiveEarlyStop = isEarlyStop || isGracefulPivot

        let narrative: String
        if isGracefulPivot {
            if let cleanReason {
                narrative = cleanReason
            } else {
                narrative = String(localized: "放下不再契合当下的旧目标不是失败，而是一次清醒的转向。这 \(daysElapsed) 天里留下的所有记录都会完整保留。")
            }
        } else {
            narrative = makeNarrative(
                goalTitle: goal.title,
                isEarlyStop: effectiveEarlyStop,
                daysElapsed: daysElapsed,
                recordCount: series.count,
                startValue: startValue,
                endValue: endValue,
                unit: unit,
                isMoney: isMoney,
                points: series,
                calendar: calendar
            )
        }

        let title: String = {
            if isGracefulPivot {
                return String(localized: "卸下「\(goal.title)」")
            }
            return effectiveEarlyStop ? String(localized: "\(goal.title) · 这一程") : goal.title
        }()

        return GoalClosureRecordV1(
            goalID: goal.id,
            title: title,
            isEarlyStop: effectiveEarlyStop,
            closedAt: now,
            daysElapsed: daysElapsed,
            recordCount: series.count,
            startValueText: startText,
            endValueText: endText,
            deltaText: deltaText,
            sparklinePoints: sparkline,
            narrative: narrative,
            savedToGallery: true,
            closureKind: isGracefulPivot ? "gracefulPivot" : (effectiveEarlyStop ? "earlyStop" : "achieved"),
            userReason: cleanReason,
            pivotSummary: isGracefulPivot ? String(localized: "卸下「\(goal.title)」") : nil
        )
    }

    /// 纯函数：从真实历史点里提炼一句克制、真实的话（不虚构数据、不消耗额度）
    static func makeNarrative(
        goalTitle: String,
        isEarlyStop: Bool,
        daysElapsed: Int,
        recordCount: Int,
        startValue: Double?,
        endValue: Double?,
        unit: String?,
        isMoney: Bool,
        points: [GoalPacePoint],
        calendar: Calendar = .current
    ) -> String {
        let formatVal: (Double) -> String = { value in
            if isMoney { return GoalPaceCopy.money(value, roundUp: false) }
            let suffix = unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
            return GoalMetricEvaluator.formatValue(value) + suffix
        }

        if isEarlyStop {
            if let startValue, let endValue, abs(endValue - startValue) > 1e-6 {
                let diffText = formatVal(abs(endValue - startValue))
                let direction = endValue < startValue ? String(localized: "少了") : String(localized: "多走了")
                return String(localized: "走到 \(formatVal(endValue))，比开始时\(direction) \(diffText)。这一段路是真实的，记录都会留着。")
            }
            if recordCount > 0 {
                return String(localized: "这 \(daysElapsed) 天里留下了 \(recordCount) 次记录。这一段路是真实的，记录都会留着。")
            }
            return String(localized: "停下来也没关系，这一段路和所有记录都会留在 Holo 里。")
        }

        // 达成模式：尝试从真实点列里找最长停滞/平台期
        if let stall = longestPlateauSegment(points: points, calendar: calendar) {
            let month = calendar.component(.month, from: stall.startDate)
            return String(localized: "最难的是 \(month) 月那阵，连续 \(stall.days) 天几乎没动；你没有停下记录，后来又继续往前走了。")
        }
        if recordCount >= 3 {
            return String(localized: "走了 \(daysElapsed) 天，留下 \(recordCount) 次真实记录。一步一步走到这里，很稳。")
        }
        return String(localized: "用了 \(daysElapsed) 天完成「\(goalTitle)」。这一程已经稳稳收口。")
    }

    /// 找出走势里跨度 ≥ 7 天且变化极小的停滞段（平台期）
    static func longestPlateauSegment(points: [GoalPacePoint], calendar: Calendar = .current) -> (startDate: Date, days: Int)? {
        guard points.count >= 5 else { return nil }
        let values = points.map(\.value)
        guard let minV = values.min(), let maxV = values.max(), maxV - minV > 1e-6 else { return nil }
        let totalSpan = maxV - minV
        let threshold = totalSpan * 0.12

        var bestStart: Date?
        var bestDays = 0
        for i in 0..<(points.count - 2) {
            var high = points[i].value
            var low = points[i].value
            for j in (i + 1)..<points.count {
                high = max(high, points[j].value)
                low = min(low, points[j].value)
                if high - low <= threshold {
                    let days = calendar.dateComponents([.day], from: points[i].date, to: points[j].date).day ?? 0
                    if days >= 7 && days > bestDays {
                        bestDays = days
                        bestStart = points[i].date
                    }
                } else {
                    break
                }
            }
        }
        guard let bestStart, bestDays >= 7 else { return nil }
        return (bestStart, bestDays)
    }

    static func downsample(_ values: [Double], maxPoints: Int) -> [Double] {
        guard values.count > maxPoints, maxPoints >= 2 else { return values }
        let step = Double(values.count - 1) / Double(maxPoints - 1)
        return (0..<maxPoints).map { idx in
            let pos = Int((Double(idx) * step).rounded())
            return values[min(values.count - 1, max(0, pos))]
        }
    }

    // MARK: - 持久化与去向

    static func finishGoal(
        _ goal: Goal,
        card: GoalClosureRecordV1,
        saveToGallery: Bool,
        now: Date = Date()
    ) throws {
        let context = goal.managedObjectContext ?? CoreDataStack.shared.viewContext
        var finalCard = card
        finalCard.savedToGallery = saveToGallery
        finalCard.closedAt = now

        let plan = try GoalPlanResolver.resolveCurrentPlan(goal: goal, now: now, in: context, persist: true)
        var payload = plan.payload
        payload.closureRecord = finalCard
        try GoalPlanRevisionStore.makeRevisionRow(
            in: context,
            goalID: goal.id,
            sourceSessionID: nil,
            revisionNumber: plan.revisionNumber + 1,
            baseRevisionID: plan.revisionID,
            operationID: UUID(),
            effectiveFrom: now,
            payload: payload,
            legacySummary: nil
        )
        goal.lastInsightSummary = finalCard.narrative
        try context.save()
        try GoalRepository.shared.updateStatus(goal, status: .completed)
        GoalNotificationService.broadcastGoalDataChange()
    }

    static func pauseGoal(_ goal: Goal) throws {
        try GoalRepository.shared.updateStatus(goal, status: .paused)
        GoalNotificationService.broadcastGoalDataChange()
    }

    /// 完成原目标并转成「保持型」目标，沿用同一进度数据来源
    static func convertToMaintain(
        from goal: Goal,
        card: GoalClosureRecordV1,
        saveToGallery: Bool,
        now: Date = Date()
    ) throws -> GoalDraftSaveResult {
        try finishGoal(goal, card: card, saveToGallery: saveToGallery, now: now)

        let target = goal.metricTargetValueDouble ?? 0
        let unit = HoloQuantityUnit.label(goal.metricUnit) ?? goal.metricUnit
        let isMoney = goal.metricSourceEnum == .ledger || unit == "¥"
        let comparison = goal.managedObjectContext.flatMap { GoalPlanResolver.resultConfiguration(goal: goal, in: $0).source?.comparison }
        let stayBelow = (comparison == .trendDown || comparison == .stayBelow)

        let targetText: String = {
            if isMoney { return GoalPaceCopy.money(target, roundUp: false) }
            let suffix = unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
            return GoalMetricEvaluator.formatValue(target) + suffix
        }()
        let maintainTitle = stayBelow
            ? String(localized: "保持在 \(targetText) 以下")
            : String(localized: "保持在 \(targetText) 以上")

        var draft = GoalQuickDraft.empty(title: maintainTitle, domain: goal.goalDomain, deadline: nil)
        draft.iconEmoji = goal.iconEmoji
        draft.goalKind = .maintain
        draft.metricSource = goal.metricSourceEnum
        draft.sourceHabitId = goal.sourceHabitId
        draft.ledgerScope = goal.ledgerScopePayload
        draft.healthMetricKind = goal.healthMetricKindEnum
        draft.metricUnit = goal.metricUnit
        draft.metricTargetValue = target
        draft.metricComparison = stayBelow ? .stayBelow : .reach
        draft.metricComparisonIsExplicit = true

        let created = try GoalRepository.shared.saveDraft(draft, allowAIContext: goal.allowAIContext, source: "manual")
        GoalNotificationService.broadcastGoalDataChange()
        return created
    }

    // MARK: - 记忆长廊读取

    nonisolated static func galleryClosureRecords(in context: NSManagedObjectContext) -> [GoalClosureRecordV1] {
        let request = Goal.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil AND status == %@", GoalStatus.completed.rawValue)
        request.sortDescriptors = [NSSortDescriptor(key: "completedAt", ascending: false)]
        request.fetchLimit = 100
        let goals = (try? context.fetch(request)) ?? []
        var records: [GoalClosureRecordV1] = []
        for goal in goals {
            guard let revision = GoalPlanRevisionStore.latestRevisionRow(goalID: goal.id, in: context),
                  case .current(let payload) = revision.planPayloadDecodeResult,
                  let closure = payload.closureRecord,
                  closure.savedToGallery else { continue }
            records.append(closure)
        }
        return records.sorted { $0.closedAt > $1.closedAt }
    }

    // MARK: - 历史序列读取

    private static func loadSeries(for goal: Goal, in context: NSManagedObjectContext, since: Date, through: Date) -> [GoalPacePoint] {
        switch goal.metricSourceEnum {
        case .habit:
            guard let habitID = goal.sourceHabitId else { return [] }
            let request = HabitRecord.fetchRequest()
            request.predicate = NSPredicate(
                format: "habitId == %@ AND value != nil AND deletedAt == nil AND date >= %@ AND date <= %@",
                habitID as CVarArg, since as NSDate, through as NSDate
            )
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            let rows = (try? context.fetch(request)) ?? []
            if goal.goalKindEnum == .cumulative {
                var running = 0.0
                return rows.compactMap { row in
                    guard let value = row.valueDouble else { return nil }
                    running += value
                    return GoalPacePoint(date: row.date, value: running)
                }
            }
            return rows.compactMap { row in
                row.valueDouble.map { GoalPacePoint(date: row.date, value: $0) }
            }
        case .manual:
            let request = GoalMetricLog.fetchRequest()
            request.predicate = NSPredicate(
                format: "goalId == %@ AND date >= %@ AND date <= %@",
                goal.id as CVarArg, since as NSDate, through as NSDate
            )
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            let rows = (try? context.fetch(request)) ?? []
            if goal.goalKindEnum == .cumulative {
                var running = 0.0
                return rows.map { row in
                    running += row.value
                    return GoalPacePoint(date: row.date, value: running)
                }
            }
            return rows.map { GoalPacePoint(date: $0.date, value: $0.value) }
        case .ledger, .healthKit:
            return []
        }
    }
}
