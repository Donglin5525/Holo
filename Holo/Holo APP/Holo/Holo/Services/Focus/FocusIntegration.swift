//
//  FocusIntegration.swift
//  Holo
//
//  专注与习惯、任务的打通：可选关联对象列表、结束后顺手打卡、任务时长回写。
//  只做「触发」，不改习惯完成口径：数值型习惯仍按「有记录即完成」，专注只是追加一条记录。
//

import Foundation
import CoreData
import os.log

/// 开始专注时可选的关联对象
nonisolated struct FocusBindingCandidate: Identifiable, Equatable, Sendable {
    var binding: FocusBinding
    var id: String { "\(binding.kind.rawValue):\(binding.id?.uuidString ?? "-")" }
}

/// 开始页「今日习惯」横向卡片的一张
struct FocusHabitTile: Identifiable {
    var binding: FocusBinding
    var icon: String
    var isCustomIcon: Bool
    var colorHex: String
    /// 今天已经打过卡 / 有记录
    var isDoneToday: Bool
    var id: String { binding.listID }
}

/// 专注结束后对习惯的「顺手」动作类型（决定结算页的文案）
enum FocusPunchKind {
    /// 打卡型：顺手打卡
    case checkIn
    /// 分钟型数值：把这次专注时长记入今天
    case recordMinutes
    /// 不适合自动记录（计次等）
    case none
}

@MainActor
enum FocusIntegration {

    private static let logger = Logger(subsystem: "com.holo.app", category: "FocusIntegration")

    // MARK: - 习惯

    /// 习惯是否适合「专注结束顺手打卡」：打卡型，或单位是分钟的数值型（专注时长可直接作为记录值）
    static func canPunch(_ habit: Habit) -> Bool {
        if habit.isCheckInType { return true }
        guard habit.isNumericType else { return false }
        let unit = (habit.unit ?? "").lowercased()
        return unit.contains("分") || unit.contains("min")
    }

    /// 今天是否已经打过卡（打卡型看完成记录；数值型看今天有无记录）
    static func isPunchedToday(_ habit: Habit, repository: HabitRepository? = nil) -> Bool {
        let repository = repository ?? .shared
        if habit.isCheckInType {
            return repository.findTodayCheckInRecord(for: habit)?.isCompleted ?? false
        }
        return !repository.records(for: habit, on: Date()).isEmpty
    }

    /// 按 id 判断（结算页只有 id，没有 Habit 对象）
    static func canPunch(forHabitID id: UUID, repository: HabitRepository? = nil) -> Bool {
        (repository ?? .shared).findHabit(by: id).map(canPunch) ?? false
    }

    static func isPunchedToday(forHabitID id: UUID, repository: HabitRepository? = nil) -> Bool {
        let repository = repository ?? .shared
        return repository.findHabit(by: id).map { isPunchedToday($0, repository: repository) } ?? false
    }

    /// 顺手打卡。返回是否真的写入了记录。
    @discardableResult
    static func punchHabit(id: UUID, minutes: Int, repository: HabitRepository? = nil) -> Bool {
        let repository = repository ?? .shared
        guard let habit = repository.findHabit(by: id), canPunch(habit), !isPunchedToday(habit, repository: repository) else {
            return false
        }
        do {
            if habit.isCheckInType {
                return try repository.toggleCheckIn(for: habit, analyticsSource: "focus")
            }
            try repository.addNumericRecord(for: habit, value: Double(minutes), analyticsSource: "focus")
            return true
        } catch {
            logger.error("专注顺手打卡失败：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: - 候选对象（开始弹层的「关联到」列表）

    /// 可关联的习惯：未归档、未暂停，且专注能顺手打卡的
    static func habitCandidates(repository: HabitRepository? = nil) -> [FocusBinding] {
        let repository = repository ?? .shared
        if !repository.isReady { repository.setup() }
        return repository.activeHabits
            .filter { !$0.isArchived && !$0.isPaused && canPunch($0) }
            .map { FocusBinding.habit(id: $0.id, title: $0.name) }
    }

    /// 可关联的任务：未完成，按截止时间近的在前，最多 40 条
    static func taskCandidates(repository: TodoRepository? = nil) -> [FocusBinding] {
        let repository = repository ?? .shared
        if !repository.isReady { repository.loadActiveTasks() }
        return repository.activeTasks
            .filter { !$0.completed }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
            .prefix(40)
            .map { FocusBinding.task(id: $0.id, title: $0.title) }
    }

    // MARK: - 开始页「今日习惯」卡片

    /// 今天要做的习惯在前（还没打卡的），已完成的在后；最多 12 张
    static func habitTiles(repository: HabitRepository? = nil) -> [FocusHabitTile] {
        let repository = repository ?? .shared
        if !repository.isReady { repository.setup() }
        let tiles = repository.activeHabits
            .filter { !$0.isArchived && !$0.isPaused && canPunch($0) }
            .map { habit in
                FocusHabitTile(
                    binding: .habit(id: habit.id, title: habit.name),
                    icon: habit.icon,
                    isCustomIcon: habit.isCustomIcon,
                    colorHex: habit.color,
                    isDoneToday: isPunchedToday(habit, repository: repository)
                )
            }
        return Array((tiles.filter { !$0.isDoneToday } + tiles.filter(\.isDoneToday)).prefix(12))
    }

    static func punchKind(forHabitID id: UUID, repository: HabitRepository? = nil) -> FocusPunchKind {
        guard let habit = (repository ?? .shared).findHabit(by: id), canPunch(habit) else { return .none }
        return habit.isCheckInType ? .checkIn : .recordMinutes
    }

    // MARK: - 洞察数据

    /// 近 N 天每天的习惯完成比例（分母 = 当前在用的好习惯数）。打卡型看完成记录，数值型「有记录即完成」。
    static func habitCompletionByDay(
        days: Int = 90,
        now: Date = Date(),
        calendar: Calendar = .current,
        repository: HabitRepository? = nil
    ) -> [Date: Double] {
        let repository = repository ?? .shared
        if !repository.isReady { repository.setup() }
        let habits = repository.activeHabits.filter { !$0.isArchived && !$0.isPaused && !$0.isBadHabit }
        let last = calendar.startOfDay(for: now)
        guard !habits.isEmpty, let first = calendar.date(byAdding: .day, value: -(days - 1), to: last) else { return [:] }
        var doneCount: [Date: Int] = [:]
        for habit in habits {
            var doneDays = Set<Date>()
            for row in repository.records(for: habit, from: first, through: last) {
                let completed = habit.isCheckInType ? row.isCompleted : true
                if completed { doneDays.insert(row.attributedDay(dayEndMinutes: habit.dayEndMinutes, calendar: calendar)) }
            }
            for day in doneDays { doneCount[day, default: 0] += 1 }
        }
        return doneCount.mapValues { Double($0) / Double(habits.count) }
    }

    // MARK: - 任务

    /// 把本次专注时长累计进任务的实际耗时
    static func addTaskDuration(id: UUID, minutes: Int, repository: TodoRepository? = nil) {
        guard let task = (repository ?? .shared).findTask(by: id) else { return }
        let repository = repository ?? .shared
        let current = task.actualDurationMinutes?.intValue ?? 0
        do {
            try repository.setActualDuration(task, minutes: current + minutes)
        } catch {
            logger.error("专注时长回写任务失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 顺手把任务标记完成
    static func completeTask(id: UUID, repository: TodoRepository? = nil) {
        let repository = repository ?? .shared
        guard let task = repository.findTask(by: id), !task.completed else { return }
        do {
            try repository.completeTask(task)
        } catch {
            logger.error("专注后标记任务完成失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
