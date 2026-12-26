//
//  TaskExperienceSnapshot.swift
//  Holo
//
//  任务记录的不可变纯值快照（方案 §9.1/§9.2）：context 队列内完成唯一副本选择、
//  删除契约过滤与清单归属解析后转纯值；首页分组/计数、新增归属预览、统计聚合
//  全部从同一份快照派生，不跨队列暴露 NSManagedObject。
//

import Foundation
import CoreData

// MARK: - 单任务记录快照

/// 任务已链接的事项事实（统计「按事项分组」用；ID 逻辑外键，不跨域建关系）
nonisolated struct TaskMatterLinkFact: Equatable, Sendable {
    let matterID: UUID
    let title: String
}

/// 子任务纯值快照（任务行展开态：就地勾选与「加一步」的数据面）
nonisolated struct CheckItemSnapshot: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let isChecked: Bool
    let order: Int16
}

nonisolated struct TaskRecordSnapshot: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let note: String?
    let importance: TaskImportance
    let urgencyMode: TaskUrgencyMode
    let dueDate: Date?
    let isAllDay: Bool
    let completed: Bool
    let completedAt: Date?
    let createdAt: Date
    let updatedAt: Date
    let archived: Bool
    /// 删除契约：deletedAt 或 deletedFlag 任一标记即删除（方案 §7.3）
    let deleted: Bool
    let listID: UUID?
    /// 当前保存清单名；list == nil 时为 nil（显示「收件箱」）
    let listName: String?
    /// 清单引用存在且未删除（false → 未归属清单桶）
    let listAvailable: Bool
    /// 归档但未删除的清单：保留名称并可标记（方案 §7.3）
    let listIsArchived: Bool
    /// 所属清单颜色 hex（listAvailable 时透传；nil 走默认配色）
    var listColorHex: String? = nil
    /// 是否有合法成对的计划时段（非法/半缺按未安排，方案 §6.3）
    let hasValidPlannedRange: Bool
    /// 计划时段原值（非法/半缺时仍有值，合法性看 hasValidPlannedRange；
    /// 日历投影只从快照取值，不反查 Core Data——多视图方案 §4.1。
    /// var + 默认值与 matterLinks 同法：旧构造入口免改）
    var plannedStart: Date? = nil
    var plannedEnd: Date? = nil
    let priorityRaw: Int16
    /// 子任务数（派生口径同 checkItems）
    var checkItemCount: Int { checkItems.count }
    /// 子任务全列表（按 order；任务行展开态渲染与勾选用）
    let checkItems: [CheckItemSnapshot]
    /// 已链接事项（entityID=本任务、linked 且未删；同一事项多行链接由读取端去重）
    var matterLinks: [TaskMatterLinkFact] = []
    /// 外层轻标注纯值字段（2026-12-20：重复短词与计划时段；不引用 Services/）
    var repeatShortSummary: String? = nil
    var plannedRangeText: String? = nil
    /// 重复规则纯值与完整描述（2026-12-25：日历「未来期」投影用，见 RepeatOccurrenceProjection；
    /// 非重复任务为 nil。与 repeatShortSummary 同法：var + 默认值，旧构造入口免改）
    var repeatRuleSpec: RepeatRuleSpec? = nil
    var repeatDescription: String? = nil

    static func make(
        from task: TodoTask,
        matterLinks: [TaskMatterLinkFact] = []
    ) -> TaskRecordSnapshot {
        let list = task.list
        // 已删除清单不再冒充有效归属：软删清单名不进快照（方案 §7.3）
        let listAvailable = list != nil && list!.deletedAt == nil
        // 子任务快照（按 order 排序；进度环与展开态共用同一份数据）
        let orderedCheckItems = (task.checkItems?.allObjects as? [CheckItem] ?? [])
            .sorted { $0.order < $1.order }
            .map { CheckItemSnapshot(id: $0.id, title: $0.title, isChecked: $0.isChecked, order: $0.order) }
        let validPlanned: Bool = {
            guard let start = task.plannedStart, let end = task.plannedEnd else { return false }
            return TodoTask.isValidPlannedRange(start, end)
        }()
        let plannedRange: String? = {
            guard validPlanned, let start = task.plannedStart, let end = task.plannedEnd else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "HH:mm"
            return "\(formatter.string(from: start))–\(formatter.string(from: end))"
        }()
        return TaskRecordSnapshot(
            id: task.id,
            title: task.title,
            note: task.desc,
            importance: task.importance,
            urgencyMode: task.urgencyMode,
            dueDate: task.dueDate,
            isAllDay: task.isAllDay,
            completed: task.completed,
            completedAt: task.completedAt,
            createdAt: task.createdAt,
            updatedAt: task.updatedAt,
            archived: task.archived,
            deleted: task.deletedAt != nil || task.deletedFlag,
            listID: list?.id,
            listName: listAvailable ? list?.name : nil,
            listAvailable: listAvailable,
            listIsArchived: listAvailable && (list?.archived ?? false),
            listColorHex: listAvailable ? list?.color : nil,
            hasValidPlannedRange: validPlanned,
            plannedStart: task.plannedStart,
            plannedEnd: task.plannedEnd,
            priorityRaw: task.priority,
            checkItems: orderedCheckItems,
            matterLinks: matterLinks,
            repeatShortSummary: task.repeatRule?.shortSignalLabel,
            plannedRangeText: plannedRange,
            repeatRuleSpec: task.repeatRule.map(RepeatRuleSpec.init(rule:)),
            repeatDescription: task.repeatRule?.displayDescription
        )
    }
}

nonisolated extension TaskRecordSnapshot {

    /// 未完成子任务数（进度环与展开态共用派生口径）
    var pendingCheckItemCount: Int {
        checkItems.filter { !$0.isChecked }.count
    }
}

// MARK: - 快照派生规则

nonisolated extension TaskRecordSnapshot {

    /// 有效截止时刻（全天按当天 23:59:59；与所有新读路径同一规则，方案 §2/§3.2）
    func effectiveDue(calendar: Calendar) -> Date? {
        TodoTaskDatePolicy.effectiveDueDate(dueDate: dueDate, isAllDay: isAllDay, calendar: calendar)
    }

    /// 象限解析（注入 now/calendar）
    func quadrant(now: Date, calendar: Calendar) -> TaskQuadrant {
        TaskQuadrantResolver.quadrant(
            importance: importance,
            mode: urgencyMode,
            effectiveDue: effectiveDue(calendar: calendar),
            now: now,
            calendar: calendar
        )
    }

    /// 紧急分（2026-10-07）：重要性未判断 → nil（待确认无分）
    func urgencyScore(now: Date, calendar: Calendar) -> Int? {
        TaskQuadrantResolver.urgencyScore(
            importance: importance,
            mode: urgencyMode,
            effectiveDue: effectiveDue(calendar: calendar),
            now: now,
            calendar: calendar
        )
    }

    /// 未完成且有效截止早于 asOf（逾期事实，不含完成态判断——调用方组合）
    func isOverdue(asOf: Date, calendar: Calendar) -> Bool {
        guard let due = effectiveDue(calendar: calendar) else { return false }
        return due < asOf
    }

    /// 组内默认排序（2026-10-07 紧急分版）：分数降序、无分末尾；
    /// 同分回退原稳定序——有效截止升序、无截止末尾；再创建时间升序、UUID 钉死稳定（方案 §4.3）
    static func defaultOrder(_ lhs: TaskRecordSnapshot, _ rhs: TaskRecordSnapshot, now: Date, calendar: Calendar) -> Bool {
        let lScore = lhs.urgencyScore(now: now, calendar: calendar)
        let rScore = rhs.urgencyScore(now: now, calendar: calendar)
        switch (lScore, rScore) {
        case let (l?, r?) where l != r:
            return l > r
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            return stableOrder(lhs, rhs, calendar: calendar)
        }
    }

    /// 原稳定序（紧急分同分/无分时的回退）
    private static func stableOrder(_ lhs: TaskRecordSnapshot, _ rhs: TaskRecordSnapshot, calendar: Calendar) -> Bool {
        let lDue = lhs.effectiveDue(calendar: calendar)
        let rDue = rhs.effectiveDue(calendar: calendar)
        switch (lDue, rDue) {
        case let (l?, r?) where l != r:
            return l < r
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

// MARK: - 批量默认排序（主线程治理 2026-12-06）

/// 批量排序用：把每个任务的紧急分/有效截止预先算好
private nonisolated struct TaskSortKeyed {
    let item: TaskRecordSnapshot
    let score: Int?
    let due: Date?
}

nonisolated extension Sequence where Element == TaskRecordSnapshot {

    /// 与 `TaskRecordSnapshot.defaultOrder` 完全同序，但每个任务只算一次紧急分与有效截止。
    /// 逐次比较的写法每比一对就要各重算两遍（含 Calendar 日期运算），象限看板这类每次 body
    /// 重算都要排序的位置，真机录制里单次占用主线程最长 230ms。
    func sortedByDefaultOrder(now: Date, calendar: Calendar) -> [TaskRecordSnapshot] {
        let keyed = map {
            TaskSortKeyed(item: $0,
                  score: $0.urgencyScore(now: now, calendar: calendar),
                  due: $0.effectiveDue(calendar: calendar))
        }
        return keyed.sorted { lhs, rhs in
            switch (lhs.score, rhs.score) {
            case let (l?, r?) where l != r:
                return l > r
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                switch (lhs.due, rhs.due) {
                case let (l?, r?) where l != r:
                    return l < r
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    if lhs.item.createdAt != rhs.item.createdAt { return lhs.item.createdAt < rhs.item.createdAt }
                    return lhs.item.id.uuidString < rhs.item.id.uuidString
                }
            }
        }.map { $0.item }
    }
}

// MARK: - 快照集合读取（唯一副本 → 纯值）

nonisolated enum TaskSnapshotReader {

    /// 读取全部任务（含已完成/归档/已删除——统计与搜索需要），完成：
    /// 同 id 唯一副本选择（先选规范行再过滤，方案 §7.3）→ 纯值化。
    /// fetch 失败原样抛出，不返回空数组伪装无数据（方案 §9.4）。
    static func readAllSnapshots(in context: NSManagedObjectContext) throws -> [TaskRecordSnapshot] {
        let request = TodoTask.fetchRequest()
        let rows = try context.fetch(request)
        let unique = DuplicateRowFilter.deduplicatingCopies(rows)
        let mattersByTaskID = try readLinkedMatters(in: context)
        return unique.map { task in
            TaskRecordSnapshot.make(from: task, matterLinks: mattersByTaskID[task.id.uuidString] ?? [])
        }
    }

    /// 后台上下文读取全部任务快照：零主线程 SQLite 阻塞，结果均为纯值类型。
    static func readAllSnapshotsInBackground() async throws -> [TaskRecordSnapshot] {
        let bgContext = CoreDataStack.shared.newBackgroundContext()
        return try await bgContext.perform {
            try readAllSnapshots(in: bgContext)
        }
    }

    /// 已链接事项事实：entityType=todoTask、linked 且未删的 link 行，
    /// 带事项当前标题；同一任务的同一事项多行链接去重（首见为准）。
    private static func readLinkedMatters(in context: NSManagedObjectContext) throws -> [String: [TaskMatterLinkFact]] {
        let linkRequest = NSFetchRequest<HoloMatterLink>(entityName: "HoloMatterLink")
        linkRequest.predicate = NSPredicate(
            format: "entityTypeRaw == %@ AND statusRaw == %@ AND deletedAt == nil",
            HoloMatterLinkEntityType.todoTask.rawValue,
            HoloMatterLinkStatus.linked.rawValue
        )
        let links = try context.fetch(linkRequest)
        guard !links.isEmpty else { return [:] }

        // 事项标题一次取齐（id 天然可重复，禁 uniqueKeysWithValues，首见为准）
        var titles: [UUID: String] = [:]
        let matterRequest = NSFetchRequest<HoloMatter>(entityName: "HoloMatter")
        matterRequest.predicate = NSPredicate(format: "id IN %@", Array(Set(links.map(\.matterID))))
        for matter in try context.fetch(matterRequest) where titles[matter.id] == nil {
            titles[matter.id] = matter.title
        }

        var result: [String: [TaskMatterLinkFact]] = [:]
        for link in links {
            guard let title = titles[link.matterID],
                  let entityID = UUID(uuidString: link.entityID) else { continue }
            var facts = result[entityID.uuidString] ?? []
            guard !facts.contains(where: { $0.matterID == link.matterID }) else { continue }
            facts.append(TaskMatterLinkFact(matterID: link.matterID, title: title))
            result[entityID.uuidString] = facts
        }
        return result
    }
}

// MARK: - 首页范围（方案 §4.2）

nonisolated enum TaskExperienceScope: Equatable, Hashable {
    /// 全部未完成（默认）
    case allUncompleted
    /// 今天到期
    case todayDue
    /// 逾期
    case overdue
    /// 收件箱（无清单归属）
    case inbox
    /// 指定清单
    case list(UUID)
    /// 已完成（历史）
    case completed
    /// 归档（历史）
    case archived

    var title: String {
        switch self {
        case .allUncompleted: return String(localized: "全部未完成")
        case .todayDue: return String(localized: "今天到期")
        case .overdue: return String(localized: "逾期")
        case .inbox: return String(localized: "收件箱")
        case .list: return String(localized: "清单")
        case .completed: return String(localized: "已完成")
        case .archived: return String(localized: "归档")
        }
    }

    /// 历史（已完成/归档）范围：连续列表模式，不显示四象限
    var isHistorical: Bool {
        switch self {
        case .completed, .archived: return true
        default: return false
        }
    }

    /// 四象限范围：纳入当前范围的活动未完成任务
    func activeMembers(
        from snapshots: [TaskRecordSnapshot],
        now: Date,
        calendar: Calendar
    ) -> [TaskRecordSnapshot] {
        let active = snapshots.filter { !$0.deleted && !$0.archived && !$0.completed }
        switch self {
        case .allUncompleted:
            return active
        case .todayDue:
            return active.filter { snapshot in
                guard let due = snapshot.effectiveDue(calendar: calendar) else { return false }
                return calendar.isDate(due, inSameDayAs: now)
            }
        case .overdue:
            return active.filter { $0.isOverdue(asOf: now, calendar: calendar) }
        case .inbox:
            return active.filter { $0.listID == nil }
        case .list(let listID):
            return active.filter { $0.listID == listID }
        case .completed, .archived:
            return []
        }
    }

    /// 同范围已完成成员（日历「显示已完成」用，多视图方案 §3.3/§4.2）：
    /// 同一范围条件补入完成任务，不取全库完成项混进具体清单；
    /// 归档/删除仍排除；逾期范围不补（已完成不再属于当前逾期事实）。
    func completedMembersInScope(
        from snapshots: [TaskRecordSnapshot],
        now: Date,
        calendar: Calendar
    ) -> [TaskRecordSnapshot] {
        let done = snapshots.filter { !$0.deleted && !$0.archived && $0.completed }
        switch self {
        case .allUncompleted:
            return done
        case .todayDue:
            return done.filter { snapshot in
                guard let due = snapshot.effectiveDue(calendar: calendar) else { return false }
                return calendar.isDate(due, inSameDayAs: now)
            }
        case .overdue:
            return []
        case .inbox:
            return done.filter { $0.listID == nil }
        case .list(let listID):
            return done.filter { $0.listID == listID }
        case .completed, .archived:
            return []
        }
    }

    /// 历史范围成员：已完成按完成时间降序（缺失完成时间沉底）；归档按更新时间降序
    func historicalMembers(
        from snapshots: [TaskRecordSnapshot],
        calendar: Calendar
    ) -> [TaskRecordSnapshot] {
        switch self {
        case .completed:
            let done = snapshots.filter { !$0.deleted && !$0.archived && $0.completed }
            return done.sorted { lhs, rhs in
                switch (lhs.completedAt, rhs.completedAt) {
                case let (l?, r?) where l != r:
                    return l > r
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    return lhs.updatedAt > rhs.updatedAt
                }
            }
        case .archived:
            let archived = snapshots.filter { !$0.deleted && $0.archived }
            return archived.sorted { $0.updatedAt > $1.updatedAt }
        default:
            return []
        }
    }
}
