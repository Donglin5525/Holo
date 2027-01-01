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
            return members.sortedByDefaultOrder(now: now, calendar: calendar)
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

    // MARK: - P0-B 统一过期划分与列表分组纯逻辑

    /// 活动清单元数据（用于解耦 CoreData TodoList，便于纯函数单测）
    nonisolated struct ListDescriptor: Equatable, Sendable {
        let id: UUID
        let name: String
        let colorHex: String?
    }

    /// 常规清单分组（非过期）
    nonisolated struct RegularListSection: Identifiable, Equatable, Sendable {
        let id: String
        let listID: UUID?
        let title: String
        let colorHex: String?
        let showsHeader: Bool
        let hidesRowListName: Bool
        let members: [TaskRecordSnapshot]
        let activeCount: Int
    }

    /// 统一划分结果（同一时刻、同一去重集合派生，保证计数守恒）
    nonisolated struct OverduePartition: Equatable, Sendable {
        /// 当前展示范围内的唯一活动成员（含待完成过渡行）
        let deduplicatedDisplayMembers: [TaskRecordSnapshot]
        /// 过期展示行（按有效截止升序；含正在完成过渡行）
        let overdueDisplayMembers: [TaskRecordSnapshot]
        /// 过期活跃计数（已扣除 completingIDs）
        let overdueActiveCount: Int
        /// 非过期展示行（含正在完成过渡行）
        let regularDisplayMembers: [TaskRecordSnapshot]
        /// 非过期活跃计数（已扣除 completingIDs）
        let regularActiveCount: Int

        /// 范围未完成活跃总数 = 过期活跃数 + 非过期活跃数
        var totalActiveCount: Int { overdueActiveCount + regularActiveCount }
    }

    /// 过滤历史/删除/归档/已完成，按 ID 去重后拆成互斥的过期集合与非过期集合
    static func partitionOverdue(
        displayMembers: [TaskRecordSnapshot],
        completingIDs: Set<UUID>,
        now: Date,
        calendar: Calendar
    ) -> OverduePartition {
        var seen = Set<UUID>()
        var unique: [TaskRecordSnapshot] = []
        unique.reserveCapacity(displayMembers.count)
        for member in displayMembers {
            guard !member.deleted && !member.archived && !member.completed else { continue }
            if seen.insert(member.id).inserted {
                unique.append(member)
            }
        }

        var overdue: [TaskRecordSnapshot] = []
        var regular: [TaskRecordSnapshot] = []
        for member in unique {
            if member.isOverdue(asOf: now, calendar: calendar) {
                overdue.append(member)
            } else {
                regular.append(member)
            }
        }
        let sortedOverdue = sortMembers(overdue, in: .overdue, now: now, calendar: calendar)
        let overdueActive = sortedOverdue.filter { !completingIDs.contains($0.id) }.count
        let regularActive = regular.filter { !completingIDs.contains($0.id) }.count
        return OverduePartition(
            deduplicatedDisplayMembers: unique,
            overdueDisplayMembers: sortedOverdue,
            overdueActiveCount: overdueActive,
            regularDisplayMembers: regular,
            regularActiveCount: regularActive
        )
    }

    /// 按范围组装常规（非过期）清单分组：
    /// - .allUncompleted: 收件箱 → 自建清单（原序）→ 失效归属；仅有收件箱且无自建清单/失效归属且无过期时省组头
    /// - .inbox / .list: 单组，不显示与标题重名的清单头
    /// - .overdue: 不拆分常规组（所有项都在过期组，平铺直出）
    static func regularListSections(
        scope: TaskExperienceScope,
        regularMembers: [TaskRecordSnapshot],
        completingIDs: Set<UUID>,
        activeLists: [ListDescriptor],
        hasOverdueSection: Bool,
        now: Date,
        calendar: Calendar
    ) -> [RegularListSection] {
        guard !regularMembers.isEmpty else { return [] }

        switch scope {
        case .inbox:
            let sorted = regularMembers.sortedByDefaultOrder(now: now, calendar: calendar)
            return [RegularListSection(
                id: "inbox",
                listID: nil,
                title: String(localized: "收件箱"),
                colorHex: nil,
                showsHeader: false,
                hidesRowListName: true,
                members: sorted,
                activeCount: sorted.filter { !completingIDs.contains($0.id) }.count
            )]

        case .list(let listID):
            let sorted = regularMembers.sortedByDefaultOrder(now: now, calendar: calendar)
            return [RegularListSection(
                id: listID.uuidString,
                listID: listID,
                title: "",
                colorHex: nil,
                showsHeader: false,
                hidesRowListName: true,
                members: sorted,
                activeCount: sorted.filter { !completingIDs.contains($0.id) }.count
            )]

        case .overdue, .completed, .archived, .todayDue:
            return []

        case .allUncompleted:
            var sections: [RegularListSection] = []
            let inbox = regularMembers.filter { $0.listID == nil }
            let activeListIDs = Set(activeLists.map(\.id))
            let hasOtherGroups = activeLists.contains { list in
                regularMembers.contains { $0.listID == list.id }
            } || regularMembers.contains { member in
                guard let lid = member.listID else { return false }
                return !activeListIDs.contains(lid)
            }

            if !inbox.isEmpty {
                let sorted = inbox.sortedByDefaultOrder(now: now, calendar: calendar)
                // 没建清单 / 仅有收件箱且无其他清单和过期组时省去唯一的收件箱组头
                let showHeader = hasOtherGroups || hasOverdueSection || !activeLists.isEmpty
                sections.append(RegularListSection(
                    id: "inbox",
                    listID: nil,
                    title: String(localized: "收件箱"),
                    colorHex: nil,
                    showsHeader: showHeader,
                    hidesRowListName: true,
                    members: sorted,
                    activeCount: sorted.filter { !completingIDs.contains($0.id) }.count
                ))
            }

            for list in activeLists {
                let subset = regularMembers.filter { $0.listID == list.id }
                if !subset.isEmpty {
                    let sorted = subset.sortedByDefaultOrder(now: now, calendar: calendar)
                    sections.append(RegularListSection(
                        id: list.id.uuidString,
                        listID: list.id,
                        title: list.name,
                        colorHex: list.colorHex,
                        showsHeader: true,
                        hidesRowListName: true,
                        members: sorted,
                        activeCount: sorted.filter { !completingIDs.contains($0.id) }.count
                    ))
                }
            }

            let covered = sections.reduce(into: Set<UUID>()) { set, sec in
                sec.members.forEach { set.insert($0.id) }
            }
            let orphans = regularMembers.filter { !covered.contains($0.id) }
            if !orphans.isEmpty {
                let sorted = orphans.sortedByDefaultOrder(now: now, calendar: calendar)
                sections.append(RegularListSection(
                    id: "orphan",
                    listID: nil,
                    title: String(localized: "未归属清单"),
                    colorHex: nil,
                    showsHeader: true,
                    hidesRowListName: true,
                    members: sorted,
                    activeCount: sorted.filter { !completingIDs.contains($0.id) }.count
                ))
            }

            return sections
        }
    }
}

// MARK: - 过期组折叠状态机（按范围在会话内记忆，跨日或新增过期自动展开）

nonisolated struct TaskPaperOverdueFoldTracker: Equatable, Sendable {
    private var collapsedScopes: Set<TaskExperienceScope> = []
    private var knownOverdueIDsByScope: [TaskExperienceScope: Set<UUID>] = [:]
    private var lastBusinessDayKey: String? = nil

    mutating func isCollapsed(for scope: TaskExperienceScope) -> Bool {
        collapsedScopes.contains(scope)
    }

    mutating func toggle(scope: TaskExperienceScope) {
        if collapsedScopes.contains(scope) {
            collapsedScopes.remove(scope)
        } else {
            collapsedScopes.insert(scope)
        }
    }

    /// 每次快照或日期变化时同步：
    /// - 跨业务日 → 全部重置为展开
    /// - 某范围过期清空 → 移除折叠记录，下次再出现默认展开
    /// - 某范围出现新的过期 ID → 自动展开
    /// - 已有过期项减少（如完成一条）→ 不打扰用户折叠状态
    mutating func sync(
        scope: TaskExperienceScope,
        overdueIDs: Set<UUID>,
        now: Date,
        calendar: Calendar
    ) {
        let dayKey = Self.dayKey(for: now, calendar: calendar)
        if let last = lastBusinessDayKey, last != dayKey {
            collapsedScopes.removeAll()
            knownOverdueIDsByScope.removeAll()
        }
        lastBusinessDayKey = dayKey

        if overdueIDs.isEmpty {
            collapsedScopes.remove(scope)
            knownOverdueIDsByScope[scope] = []
            return
        }

        if let previous = knownOverdueIDsByScope[scope] {
            let newlyAdded = overdueIDs.subtracting(previous)
            if !newlyAdded.isEmpty {
                collapsedScopes.remove(scope)
            }
        }
        knownOverdueIDsByScope[scope] = overdueIDs
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
}
