//
//  HoloTodayBriefDeterministicBuilder.swift
//  Holo
//
//  Phase 2：离线 / 后端未发版 / 终检拦截时的确定性今日编排兜底生成器（纯 Swift）。
//

import Foundation

nonisolated enum HoloTodayBriefDeterministicBuilder {

    private static let lightKeywords = ["累", "忙", "加班", "轻", "休息", "没空", "困", "缓"]

    static func build(
        from snapshot: HoloSharedUnderstandingSnapshot,
        userNote: String? = nil
    ) -> HoloTodayBriefPayload {
        let trimmedNote = userNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let wantsLighterDay = !trimmedNote.isEmpty && lightKeywords.contains { trimmedNote.contains($0) }
        let maxItems = wantsLighterDay ? (trimmedNote.contains("很累") ? 1 : 2) : 3

        let skippedSet = Set(snapshot.temporarilySkippedKeys)
        let rejectedSet = snapshot.rejectedPortraitStatements

        let openingLine = buildOpeningLine(
            from: snapshot,
            wantsLighterDay: wantsLighterDay,
            skippedKeys: skippedSet,
            rejectedStatements: rejectedSet
        )

        var items: [HoloTodayBriefActionItem] = []

        let pendingHabits = snapshot.habitRhythms.filter { profile in
            let title = habitActionTitle(profile)
            return !profile.completedToday
                && !profile.isBadHabit
                && !skippedSet.contains("habit:\(profile.habitID)")
                && !isRejected(statement: profile.habitName, rejectedStatements: rejectedSet)
                && !isRejected(statement: title, rejectedStatements: rejectedSet)
        }

        // 1) 周频滞后习惯优先提醒
        for profile in pendingHabits where profile.weeklyLagSignal {
            guard items.count < maxItems else { break }
            items.append(HoloTodayBriefActionItem(
                id: "habit:\(profile.habitID)",
                title: "补上本周「\(profile.habitName)」",
                reason: profile.deterministicConclusion ?? "本周进度偏后，有空可以顺手完成",
                kind: .habit,
                habitID: profile.habitID
            ))
        }

        // 2) 未完成的常规习惯（优先有稳定时段的，但绝不给无稳定时段者瞎猜时段）
        let pickedIDs = Set(items.map(\.id))
        let remainingHabits = pendingHabits
            .filter { !pickedIDs.contains("habit:\($0.habitID)") }
            .sorted { lhs, rhs in
                if (lhs.reliableWindow != nil) != (rhs.reliableWindow != nil) {
                    return lhs.reliableWindow != nil
                }
                return lhs.realtimeSampleCount30d > rhs.realtimeSampleCount30d
            }

        for profile in remainingHabits {
            guard items.count < maxItems else { break }
            let actionTitle = habitActionTitle(profile)
            let reason = habitReason(profile)
            items.append(HoloTodayBriefActionItem(
                id: "habit:\(profile.habitID)",
                title: actionTitle,
                reason: reason,
                kind: .habit,
                habitID: profile.habitID
            ))
        }

        // 3) 若仍有空位，承接今日待办（优先逾期，再到期），方便纯待办导向用户
        for task in snapshot.todayTasks {
            guard items.count < maxItems else { break }
            guard !skippedSet.contains("task:\(task.taskID)") && !skippedSet.contains(task.taskID),
                  !isRejected(statement: task.title, rejectedStatements: rejectedSet) else {
                continue
            }
            items.append(HoloTodayBriefActionItem(
                id: "task:\(task.taskID)",
                title: String(task.title.prefix(28)),
                reason: task.isOverdue ? "已逾期，先处理掉会轻松些" : "今天到期",
                kind: .task,
                habitID: nil,
                taskID: task.taskID
            ))
        }

        // 4) 离线兜底严禁把近况/游记写成「抽几分钟理一下……」或硬塞 rest:pace 填充条；
        //    无确定日常/待办时直接保持 items = []，由页面自然展示干净空态。

        let avoidNote = buildAvoidNote(from: snapshot, rejectedStatements: rejectedSet)

        return HoloTodayBriefPayload(
            schemaVersion: 3,
            openingLine: openingLine,
            items: items,
            avoidNote: avoidNote
        )
    }

    // MARK: - Helpers

    static func buildOpeningLine(
        from snapshot: HoloSharedUnderstandingSnapshot,
        userNote: String? = nil
    ) -> String {
        let trimmedNote = userNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let wantsLighterDay = !trimmedNote.isEmpty && lightKeywords.contains { trimmedNote.contains($0) }
        return buildOpeningLine(
            from: snapshot,
            wantsLighterDay: wantsLighterDay,
            skippedKeys: Set(snapshot.temporarilySkippedKeys),
            rejectedStatements: snapshot.rejectedPortraitStatements
        )
    }

    private static func buildOpeningLine(
        from snapshot: HoloSharedUnderstandingSnapshot,
        wantsLighterDay: Bool,
        skippedKeys: Set<String>,
        rejectedStatements: [String]
    ) -> String {
        if wantsLighterDay {
            return "今天节奏紧，挑最顺手的一两件完成就行，不用硬撑。"
        }
        if snapshot.activeTodayEvents.contains(where: {
            $0.kind == .transientState && !isEventSuppressed($0, skippedKeys: skippedKeys, rejectedStatements: rejectedStatements)
        }) {
            return "最近节奏有些紧，今天先顾好最重要的事，不用硬撑。"
        }
        if let measurement = snapshot.habitRhythms.first(where: { $0.isMeasurement && $0.deterministicConclusion != nil }),
           let conclusion = measurement.deterministicConclusion {
            return "\(measurement.habitName)\(conclusion)，今天稳住自己的节奏。"
        }
        let positiveHabits = snapshot.habitRhythms.filter { !$0.isBadHabit }
        let allPositiveDone = !positiveHabits.isEmpty && positiveHabits.allSatisfy(\.completedToday)
        if allPositiveDone && snapshot.todayTasks.isEmpty {
            return "今天的日常节奏都稳稳收尾了，安心放松一下。"
        }
        if positiveHabits.allSatisfy(\.completedToday) && !snapshot.todayTasks.isEmpty {
            return "今天有几件到期待办，挑最重要的一件先推进一步。"
        }
        if snapshot.isWeekend {
            return "周末节奏可以放缓，挑几件顺手的日常慢慢做。"
        }
        return "今天把顺手的日常稳住，有余力再往前推一步。"
    }

    private static func habitActionTitle(_ profile: HabitRhythmProfile) -> String {
        if let window = profile.reliableWindow {
            if let typical = profile.typicalDailyValue {
                return "\(window.rawValue)顺手记 \(formatNumber(typical)) \(profile.unit ?? "")「\(profile.habitName)」"
                    .replacingOccurrences(of: "  ", with: " ")
            }
            return "\(window.rawValue)顺手完成「\(profile.habitName)」"
        }
        if let typical = profile.typicalDailyValue {
            let unit = profile.unit ?? ""
            return "记一笔「\(profile.habitName)」（平时约 \(formatNumber(typical))\(unit)）"
        }
        return "有空完成「\(profile.habitName)」"
    }

    private static func habitReason(_ profile: HabitRhythmProfile) -> String {
        if let window = profile.reliableWindow {
            return "近30天多数集中在\(window.rawValue)完成"
        }
        if let conclusion = profile.deterministicConclusion, !conclusion.isEmpty {
            return conclusion
        }
        return "今天还没记录"
    }

    private static func buildAvoidNote(
        from snapshot: HoloSharedUnderstandingSnapshot,
        rejectedStatements: [String]
    ) -> String? {
        if let bad = snapshot.habitRhythms.first(where: { $0.yesterdayBadHabitOverLimit }),
           !isRejected(statement: bad.habitName, rejectedStatements: rejectedStatements) {
            return "昨日「\(bad.habitName)」略超上限，今天顺手收一收。"
        }
        if snapshot.financeDiscretionary.yesterdayVsBaselineLevel == "much_higher",
           !isRejected(statement: "可控消费", rejectedStatements: rejectedStatements) {
            return "昨日日常可控消费偏高，今天买零碎东西前多停一秒。"
        }
        return nil
    }

    private static func isEventSuppressed(
        _ event: TodayEventPromptItem,
        skippedKeys: Set<String>,
        rejectedStatements: [String]
    ) -> Bool {
        if skippedKeys.contains(event.eventID) || skippedKeys.contains("event:\(event.eventID)") {
            return true
        }
        return isRejected(statement: event.summary, rejectedStatements: rejectedStatements)
    }

    private static func isRejected(statement: String, rejectedStatements: [String]) -> Bool {
        let candidate = statement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return false }
        return rejectedStatements.contains { raw in
            let rejected = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rejected.isEmpty else { return false }
            if candidate == rejected { return true }
            guard candidate.count >= 2 && rejected.count >= 2 else { return false }
            return rejected.contains(candidate) || candidate.contains(rejected)
        }
    }

    private static func formatNumber(_ value: Double) -> String {
        let roundedInt = value.rounded()
        if abs(value - roundedInt) < 0.01 {
            return "\(Int(roundedInt))"
        }
        return String(format: "%.1f", value)
    }
}
