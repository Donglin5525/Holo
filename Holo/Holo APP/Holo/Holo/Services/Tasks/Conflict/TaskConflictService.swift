//
//  TaskConflictService.swift
//  Holo
//
//  冲突检查入口：取当天与次日的未完成任务 + 系统日程，交给纯函数判定并给出改期建议。
//  只在新建 / 改时间时由界面调用；全部本地计算，不调 AI。
//  方案：docs/todo/plans/2026-11-27-任务日程冲突提示.md §2.4 / §4
//

import Foundation
import CoreData
import os.log

/// 一次检查的结果：只报最早的一处冲突（提示保持一行）
nonisolated struct TaskConflictReport: Equatable, Sendable {
    let candidate: TaskTimeFootprint
    let conflict: TaskConflict
    let suggestions: [TaskRescheduleSuggestion]
}

/// 手动表单里暂存的「挪另一个任务」改期动作：保存/确认时一起落库，取消则丢弃（方案 §3.3）
nonisolated struct PendingTaskConflictMove: Equatable, Sendable {
    let taskId: UUID
    let dueDate: Date
    let window: TaskTimeWindow
    let label: String

    @MainActor
    func apply(using repository: TodoRepository) {
        guard let other = repository.findTask(by: taskId), !other.completed else { return }
        try? repository.updateTask(other, dueDate: .set(dueDate), isAllDay: false, timeWindow: window)
    }
}

/// 「都保留」本地记忆（方案 §3.3）：记住这一对（ID + 各自占用区间），
/// 之后同一对、同样的时间不再提示；任一方时间变了签名变化，自动重新判断。
nonisolated struct TaskConflictDismissalStore: Sendable {

    static let defaultKey = "com.holo.taskConflict.dismissedPairs"
    static let maxEntries = 100

    private let suiteName: String?
    private let key: String

    init(suiteName: String? = nil, key: String = defaultKey) {
        self.suiteName = suiteName
        self.key = key
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    func isDismissed(candidate: TaskTimeFootprint, other: TaskTimeFootprint) -> Bool {
        let pair = Self.pairKey(candidate, other)
        return loadKeys().contains(pair)
    }

    func dismiss(candidate: TaskTimeFootprint, other: TaskTimeFootprint) {
        let pair = Self.pairKey(candidate, other)
        var entries = loadKeys()
        entries.removeAll { $0 == pair }
        entries.append(pair)
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
        defaults.set(entries, forKey: key)
    }

    static func pairKey(_ a: TaskTimeFootprint, _ b: TaskTimeFootprint) -> String {
        let left = footprintToken(a)
        let right = footprintToken(b)
        return left <= right ? "\(left)|\(right)" : "\(right)|\(left)"
    }

    private static func footprintToken(_ fp: TaskTimeFootprint) -> String {
        let id: String
        switch fp.source {
        case .task(let uuid): id = "t:\(uuid.uuidString)"
        case .calendar(let raw): id = "c:\(raw)"
        }
        let start = Int(fp.interval.start.timeIntervalSince1970)
        let end = Int(fp.interval.end.timeIntervalSince1970)
        return "\(id)@\(start)-\(end)"
    }

    private func loadKeys() -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }
}

@MainActor
final class TaskConflictService {

    static let shared = TaskConflictService()

    private let logger = Logger(subsystem: "com.holo.app", category: "TaskConflict")
    private let calendar: Calendar
    private let dismissalStore: TaskConflictDismissalStore

    init(calendar: Calendar = .current, dismissalStore: TaskConflictDismissalStore = TaskConflictDismissalStore()) {
        self.calendar = calendar
        self.dismissalStore = dismissalStore
    }

    /// 记住用户对这一对时间的「都保留」选择
    func dismiss(candidate: TaskTimeFootprint, other: TaskTimeFootprint) {
        dismissalStore.dismiss(candidate: candidate, other: other)
    }

    /// candidate 为待检查的任务快照（新建卡用临时 ID，编辑用真实任务 ID）
    func report(for candidate: TaskTimeInput, now: Date = Date()) async -> TaskConflictReport? {
        guard let footprint = TaskTimeFootprintBuilder.footprint(for: candidate, now: now, calendar: calendar) else {
            return nil
        }
        let day = calendar.startOfDay(for: footprint.interval.start)
        guard let rangeEnd = calendar.date(byAdding: .day, value: 2, to: day) else { return nil }

        let tasks = fetchTaskInputs(from: day, to: rangeEnd, excluding: candidate.id)
            .compactMap { TaskTimeFootprintBuilder.footprint(for: $0, now: now, calendar: calendar) }
        let events = await fetchEventInputs(days: [day, calendar.date(byAdding: .day, value: 1, to: day) ?? day])
            .compactMap { TaskTimeFootprintBuilder.footprint(for: $0, now: now) }
        let busy = tasks + events

        let activeConflicts = TaskConflictDetector.conflicts(for: footprint, among: busy)
            .filter { !dismissalStore.isDismissed(candidate: footprint, other: $0.other) }
        guard let conflict = activeConflicts.first else { return nil }
        let suggestions = TaskSlotFinder.suggestions(
            candidate: footprint, other: conflict.other,
            busy: busy + [footprint], now: now, calendar: calendar
        )
        logger.info("发现时间冲突：建议 \(suggestions.count) 个")
        return TaskConflictReport(candidate: footprint, conflict: conflict, suggestions: suggestions)
    }

    // MARK: - 数据来源

    private func fetchTaskInputs(from start: Date, to end: Date, excluding id: UUID) -> [TaskTimeInput] {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: """
            deletedAt == nil AND deletedFlag == NO AND completed == NO AND archived == NO \
            AND isDailyRitual == NO AND id != %@ \
            AND ((dueDate >= %@ AND dueDate < %@) OR (plannedStart >= %@ AND plannedStart < %@))
            """,
            id as CVarArg, start as NSDate, end as NSDate, start as NSDate, end as NSDate
        )
        do {
            return try TodoRepository.shared.context.fetch(request).map(\.timeInput)
        } catch {
            logger.error("冲突检查读取任务失败：\(error.localizedDescription)")
            return []
        }
    }

    /// 没开日历权限时 ScheduleStore 直接返回空，不弹申请
    private func fetchEventInputs(days: [Date]) async -> [CalendarEventInput] {
        var items: [ScheduleItem] = []
        for day in days {
            items += await ScheduleStore.shared.fetchSchedules(onDay: day)
        }
        let unique = Dictionary(grouping: items, by: \.id).compactMap { $0.value.first }
        return unique.map {
            CalendarEventInput(id: $0.id, title: $0.title, start: $0.startDate, end: $0.endDate,
                               isAllDay: $0.isAllDay, holoTaskId: $0.holoTaskId)
        }
    }
}

// MARK: - TodoTask 桥接

extension TodoTask {

    var timeWindow: TaskTimeWindow {
        TaskTimeWindow(rawValue: timeWindowRaw) ?? .unspecified
    }

    var timeInput: TaskTimeInput {
        TaskTimeInput(id: id, title: title, dueDate: dueDate, isAllDay: isAllDay,
                      plannedStart: plannedStart, plannedEnd: plannedEnd, timeWindow: timeWindow,
                      hasRepeatRule: repeatRule != nil)
    }
}
