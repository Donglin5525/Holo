//
//  HoloWidgetHabitTodoSnapshot.swift
//  Holo
//
//  「今日习惯 / 今日待办」小组件快照的生成与落盘。
//  自 HoloWidgetSnapshotService 搬移而来，供主 App 与小组件扩展进程共用：
//  小组件上的打卡/勾选意图执行后，由本文件在同一进程内重写快照并刷新时间线。
//

import CoreData
import Foundation
import WidgetKit

@MainActor
enum HoloWidgetHabitTodoSnapshotWriter {

    // MARK: - 今日习惯

    static func refreshHabitSnapshot(
        repository: HabitRepository,
        store: HoloWidgetSnapshotStore = HoloWidgetSnapshotStore(),
        date: Date = Date(),
        reloadTimelines: Bool = true
    ) {
        let progress = repository.getTodayCheckInProgress()
        let weekPatterns = repository.getWeekCompletionPatterns()

        var longestStreakText = ""
        var longestStreak = 0
        let items = repository.getActiveHabits().prefix(5).map { habit -> HoloWidgetHabitItem in
            let streak = repository.calculateStreakInfo(for: habit)
            if streak.value > longestStreak {
                longestStreak = streak.value
                longestStreakText = streak.displayText
            }
            // 数值型「今日有记录即算完成」与 getTodayCheckInProgress 口径一致
            let isCompleted = habit.isCheckInType
                ? repository.isTodayCompleted(for: habit)
                : repository.getTodayValue(for: habit) != nil
            return HoloWidgetHabitItem(
                id: habit.id,
                name: habit.name,
                icon: habit.icon,
                streakText: streak.value > 0 ? streak.displayText : "",
                isCompletedToday: isCompleted,
                weekPattern: weekPatterns[habit.id] ?? []
            )
        }

        let snapshot = HoloWidgetHabitSnapshot(
            completedToday: progress.completed,
            totalToday: progress.total,
            longestStreakText: longestStreakText,
            habits: Array(items),
            updatedAt: date
        )
        try? store.writeHabit(snapshot)
        if reloadTimelines {
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.habit.rawValue)
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
        }
    }

    // MARK: - 今日待办

    static func refreshTodoSnapshot(
        context: NSManagedObjectContext,
        store: HoloWidgetSnapshotStore = HoloWidgetSnapshotStore(),
        date: Date = Date(),
        reloadTimelines: Bool = true
    ) {
        // 与任务页「今日」筛选同口径：今天到期 + 逾期未完成。
        // 两个列表存在交集（今天到期且已逾期），按 id 去重，避免组件出现重复行。
        var seen = Set<UUID>()
        var pending = (TodoCompletionCore.getTodayTasks(in: context) + TodoCompletionCore.getOverdueTasks(in: context)).filter {
            seen.insert($0.id).inserted
        }
        let calendar = Calendar.current
        pending.sort { lhs, rhs in
            if lhs.isOverdue != rhs.isOverdue { return lhs.isOverdue }
            let lhsScore = urgencyScore(for: lhs, now: date, calendar: calendar)
            let rhsScore = urgencyScore(for: rhs, now: date, calendar: calendar)
            if lhsScore != rhsScore { return lhsScore > rhsScore }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            let lhsDue = lhs.dueDate ?? .distantFuture
            let rhsDue = rhs.dueDate ?? .distantFuture
            if lhsDue != rhsDue { return lhsDue < rhsDue }
            return lhs.title < rhs.title
        }

        // 末尾带一条今日已完成的划线样本，桌面能看到「今天推进了什么」
        let completedToday = TodoCompletionCore.fetchActiveTasks(in: context)
            .filter { $0.completed && $0.isDueToday }
            .max { $0.updatedAt < $1.updatedAt }

        var items = pending.prefix(5).map { task in
            let score = urgencyScore(for: task, now: date, calendar: calendar)
            return HoloWidgetTodoItem(
                id: task.id,
                title: task.title,
                isCompleted: false,
                priority: Int(task.priority),
                isOverdue: task.isOverdue,
                priorityTag: priorityTag(for: task),
                urgencyScore: score > 0 ? score : nil
            )
        }
        if let completedToday {
            items.append(HoloWidgetTodoItem(
                id: completedToday.id,
                title: completedToday.title,
                isCompleted: true,
                priority: Int(completedToday.priority),
                isOverdue: false,
                priorityTag: priorityTag(for: completedToday),
                urgencyScore: nil
            ))
        }

        let progress = TodoCompletionCore.getTodayTaskProgress(in: context)
        let snapshot = HoloWidgetTodoSnapshot(
            completedToday: progress.completed,
            totalToday: progress.total,
            items: items,
            dateText: shortDateText(date),
            updatedAt: date,
            // 标题「剩 N 项」与列表同口径（今天到期 + 逾期未完成，去重全量计数，
            // 不含末尾的已完成划线样本）
            pendingCount: pending.count
        )
        try? store.writeTodo(snapshot)
        if reloadTimelines {
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.todo.rawValue)
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
        }
    }

    private static let weekdayShortNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    /// 与主 App TaskQuadrantResolver 同口径的紧急分（重要×2 + 紧急，3–9 分）；未分类时回退 0
    private static func urgencyScore(for task: TodoTask, now: Date, calendar: Calendar) -> Int {
        let impValue: Int
        switch task.importance {
        case .p1: impValue = 3
        case .p2: impValue = 2
        case .p3: impValue = 1
        case .unknown: return 0
        }
        let urgValue: Int
        switch task.urgencyMode {
        case .p1: urgValue = 3
        case .p2: urgValue = 2
        case .p3: urgValue = 1
        case .unknown: return 0
        case .auto:
            guard let due = task.dueDate else {
                urgValue = 1
                break
            }
            let todayStart = calendar.startOfDay(for: now)
            let p1Line = calendar.date(byAdding: .day, value: 3, to: todayStart) ?? todayStart
            let p2Line = calendar.date(byAdding: .day, value: 8, to: todayStart) ?? todayStart
            if due < p1Line {
                urgValue = 3
            } else if due < p2Line {
                urgValue = 2
            } else {
                urgValue = 1
            }
        }
        return impValue * 2 + urgValue
    }

    /// 优先取新四象限重要度 P 档；未分类时兼容老优先级（3/2→P1，1→P2，0→nil）
    private static func priorityTag(for task: TodoTask) -> String? {
        switch task.importance {
        case .p1: return "P1"
        case .p2: return "P2"
        case .p3: return "P3"
        case .unknown:
            switch task.priority {
            case 3, 2: return "P1"
            case 1: return "P2"
            default: return nil
            }
        }
    }

    /// "9.9 周二"（与原 HoloWidgetSnapshotService 口径一致）
    private static func shortDateText(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.month, .day, .weekday], from: date)
        guard let month = components.month, let day = components.day, let weekday = components.weekday else {
            return ""
        }
        return "\(month).\(day) \(weekdayShortNames[weekday - 1])"
    }
}
