//
//  TaskPaperListLogic.swift
//  Holo
//
//  纸感任务列表的纯逻辑：结论句、时间段分组、紧急圈挑选、
//  今天页并入逾期、今日已完成、明天预览。全部注入 now 与 calendar。
//

import Foundation

nonisolated enum TaskPaperHeroSegment: Equatable, Sendable {
    case plain(String)
    case emphasis(String)
}

nonisolated enum TaskPaperTimeBucket: Int, CaseIterable, Identifiable, Sendable {
    case overdue = 0
    case allDay = 1
    case morning = 2
    case afternoon = 3
    case evening = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .overdue: return String(localized: "已过期")
        case .allDay: return String(localized: "全天")
        case .morning: return String(localized: "上午")
        case .afternoon: return String(localized: "下午")
        case .evening: return String(localized: "晚上")
        }
    }
}

nonisolated enum TaskPaperHeroKind: Equatable, Sendable {
    case today
    case allUncompleted
    case overdue
    case inbox
    case list
    case history
}

nonisolated enum TaskPaperListLogic {

    /// 结论句；返回 nil 表示本状态不显示结论句（收尾态 / 空态另有版式）
    static func hero(
        kind: TaskPaperHeroKind,
        remaining: Int,
        overdue: Int,
        completedToday: Int
    ) -> [TaskPaperHeroSegment]? {
        switch kind {
        case .today:
            guard remaining > 0 else { return nil }
            if remaining == 1 {
                return overdue > 0
                    ? [.plain(String(localized: "只有一件事，已经过期了。"))]
                    : [.plain(String(localized: "只有一件事。"))]
            }
            if overdue <= 0 {
                return [.plain(String(localized: "还剩 \(remaining) 件。"))]
            }
            if overdue >= remaining {
                return [
                    .plain(String(localized: "还剩 \(remaining) 件，")),
                    .emphasis(String(localized: "都已经过期")),
                    .plain(String(localized: "，先看最久的那件。"))
                ]
            }
            if overdue == 1 {
                return [
                    .plain(String(localized: "还剩 \(remaining) 件。其中 ")),
                    .emphasis(String(localized: "1 件已经过期")),
                    .plain(String(localized: "，先看它。"))
                ]
            }
            return [
                .plain(String(localized: "还剩 \(remaining) 件。其中 ")),
                .emphasis(String(localized: "\(overdue) 件已经过期")),
                .plain(String(localized: "，先看它们。"))
            ]

        case .allUncompleted:
            if remaining == 0 {
                return completedToday > 0
                    ? [.plain(String(localized: "手头的事，都放下了。"))]
                    : nil
            }
            if overdue <= 0 {
                return [.plain(String(localized: "共 \(remaining) 件未完成。"))]
            }
            if overdue == 1 {
                return [
                    .plain(String(localized: "共 \(remaining) 件未完成。其中 ")),
                    .emphasis(String(localized: "1 件已经过期")),
                    .plain(String(localized: "，先看它。"))
                ]
            }
            return [
                .plain(String(localized: "共 \(remaining) 件未完成。其中 ")),
                .emphasis(String(localized: "\(overdue) 件已经过期")),
                .plain(String(localized: "，先看它们。"))
            ]

        case .overdue:
            guard remaining > 0 else { return nil }
            return [.plain(String(localized: "共 \(remaining) 件已经过期。"))]

        case .inbox:
            guard remaining > 0 else { return nil }
            return [.plain(String(localized: "收件箱是先放着的地方。"))]

        case .list, .history:
            guard remaining > 0 else { return nil }
            return [.plain(String(localized: "共 \(remaining) 件。"))]
        }
    }

    /// 时间段分组（仅 .todayDue 使用）：有合法计划时段优先取 plannedStart，否则取 dueDate
    static func bucket(
        for task: TaskRecordSnapshot,
        now: Date,
        calendar: Calendar
    ) -> TaskPaperTimeBucket {
        if task.isOverdue(asOf: now, calendar: calendar) {
            return .overdue
        }
        if task.hasValidPlannedRange, let plannedStart = task.plannedStart {
            return timeOfDayBucket(for: plannedStart, calendar: calendar)
        }
        guard let due = task.dueDate else { return .allDay }
        if task.isAllDay {
            return .allDay
        }
        return timeOfDayBucket(for: due, calendar: calendar)
    }

    private static func timeOfDayBucket(for date: Date, calendar: Calendar) -> TaskPaperTimeBucket {
        let hour = calendar.component(.hour, from: date)
        if hour < 12 { return .morning }
        if hour < 18 { return .afternoon }
        return .evening
    }

    /// 把成员按 bucket 分组并排好序（空组不返回）
    static func groups(
        _ members: [TaskRecordSnapshot],
        now: Date,
        calendar: Calendar
    ) -> [(bucket: TaskPaperTimeBucket, members: [TaskRecordSnapshot])] {
        var map: [TaskPaperTimeBucket: [TaskRecordSnapshot]] = [:]
        for member in members {
            let b = bucket(for: member, now: now, calendar: calendar)
            map[b, default: []].append(member)
        }
        return TaskPaperTimeBucket.allCases.compactMap { b in
            guard let items = map[b], !items.isEmpty else { return nil }
            let sorted = sortMembers(items, in: b, now: now, calendar: calendar)
            return (bucket: b, members: sorted)
        }
    }

    private static func sortMembers(
        _ members: [TaskRecordSnapshot],
        in bucket: TaskPaperTimeBucket,
        now: Date,
        calendar: Calendar
    ) -> [TaskRecordSnapshot] {
        switch bucket {
        case .overdue:
            return members.sorted { lhs, rhs in
                let lDue = lhs.effectiveDue(calendar: calendar) ?? .distantFuture
                let rDue = rhs.effectiveDue(calendar: calendar) ?? .distantFuture
                if lDue != rDue { return lDue < rDue }
                return TaskRecordSnapshot.defaultOrder(lhs, rhs, now: now, calendar: calendar)
            }
        case .allDay:
            return members.sorted {
                TaskRecordSnapshot.defaultOrder($0, $1, now: now, calendar: calendar)
            }
        case .morning, .afternoon, .evening:
            return members.sorted { lhs, rhs in
                let lRef = referenceClock(for: lhs) ?? .distantFuture
                let rRef = referenceClock(for: rhs) ?? .distantFuture
                if lRef != rRef { return lRef < rRef }
                return TaskRecordSnapshot.defaultOrder(lhs, rhs, now: now, calendar: calendar)
            }
        }
    }

    private static func referenceClock(for task: TaskRecordSnapshot) -> Date? {
        if task.hasValidPlannedRange, let plannedStart = task.plannedStart {
            return plannedStart
        }
        return task.dueDate
    }

    /// 本页「最该先做」：已过期里最久的一件；无过期返回 nil
    static func urgentTaskID(
        in members: [TaskRecordSnapshot],
        now: Date,
        calendar: Calendar
    ) -> UUID? {
        let overdue = members.filter { $0.isOverdue(asOf: now, calendar: calendar) }
        guard !overdue.isEmpty else { return nil }
        return sortMembers(overdue, in: .overdue, now: now, calendar: calendar).first?.id
    }

    /// 「今天」页并入的全部逾期任务（不受范围限制，排除已删 / 归档 / 已完成）
    static func overdueAll(
        from snapshots: [TaskRecordSnapshot],
        now: Date,
        calendar: Calendar
    ) -> [TaskRecordSnapshot] {
        let items = snapshots.filter {
            !$0.deleted && !$0.archived && !$0.completed && $0.isOverdue(asOf: now, calendar: calendar)
        }
        return sortMembers(items, in: .overdue, now: now, calendar: calendar)
    }

    /// 今天已完成的任务（按 completedAt 当天；.inbox / .list(id) 范围按归属过滤；其余范围不过滤）
    static func completedToday(
        from snapshots: [TaskRecordSnapshot],
        scope: TaskExperienceScope,
        now: Date,
        calendar: Calendar
    ) -> [TaskRecordSnapshot] {
        snapshots
            .filter { snap in
                guard !snap.deleted && !snap.archived && snap.completed else { return false }
                guard let completedAt = snap.completedAt,
                      calendar.isDate(completedAt, inSameDayAs: now) else { return false }
                switch scope {
                case .inbox:
                    return snap.listID == nil
                case .list(let id):
                    return snap.listID == id
                default:
                    return true
                }
            }
            .sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }

    /// 明天预览：未完成、有效截止在明天、最多 2 件；定时按时间升序，全天排后
    static func tomorrowPreview(
        from snapshots: [TaskRecordSnapshot],
        now: Date,
        calendar: Calendar
    ) -> [TaskRecordSnapshot] {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else {
            return []
        }
        let items = snapshots.filter { snap in
            guard !snap.deleted && !snap.archived && !snap.completed else { return false }
            guard let due = snap.dueDate else { return false }
            return calendar.isDate(due, inSameDayAs: tomorrow)
        }
        let sorted = items.sorted { lhs, rhs in
            if lhs.isAllDay != rhs.isAllDay {
                return !lhs.isAllDay
            }
            if !lhs.isAllDay, let lDue = lhs.dueDate, let rDue = rhs.dueDate, lDue != rDue {
                return lDue < rDue
            }
            return TaskRecordSnapshot.defaultOrder(lhs, rhs, now: now, calendar: calendar)
        }
        return Array(sorted.prefix(2))
    }
}
