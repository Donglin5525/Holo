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

        let calendar = Calendar.current
        var longestStreakText = ""
        var longestStreak = 0
        let allItems = repository.getActiveHabits().prefix(24).map { habit -> HoloWidgetHabitItem in
            let streak = repository.calculateStreakInfo(for: habit)
            if streak.value > longestStreak {
                longestStreak = streak.value
                longestStreakText = streak.displayText
            }
            let habitToday = habit.currentDay(now: date, calendar: calendar)
            let isCompleted = habit.isCheckInType
                ? repository.isTodayCompleted(for: habit)
                : repository.getTodayValue(for: habit) != nil

            let kind: HoloWidgetHabitKind = habit.isCheckInType
                ? .checkIn
                : (habit.isCountType(on: habitToday) ? .count : .measure)

            let todayRecords = repository.getTodayRecords(for: habit)
            let lastRecordAt = todayRecords.map(\.date).max() ?? {
                guard let latestStart = calendar.date(byAdding: .day, value: -6, to: habitToday) else { return nil }
                return repository.records(for: habit, from: latestStart, through: habitToday).map(\.date).max()
            }()

            let todayVal: Double? = {
                switch kind {
                case .checkIn: return isCompleted ? 1 : 0
                case .count: return repository.getTodayValue(for: habit) ?? 0
                case .measure: return repository.getTodayValue(for: habit) ?? repository.getLatestValue(for: habit)
                }
            }()

            let targetVal: Double? = {
                switch kind {
                case .checkIn: return Double(habit.targetCount?.intValue ?? 1)
                case .count, .measure: return habit.targetValue?.doubleValue
                }
            }()

            // 近 7 天逐日值（末位 = 今天）& 近 28 天打卡状态（末位 = 今天）
            let start28 = calendar.date(byAdding: .day, value: -27, to: habitToday) ?? habitToday
            let recentRecords = repository.records(for: habit, from: start28, through: habitToday)
            let dayEnd = habit.dayEndMinutes
            var values7 = Array(repeating: 0.0, count: 7)
            var done28 = Array(repeating: false, count: 28)

            if kind == .checkIn {
                var doneDays = Set<Date>()
                for rec in recentRecords where rec.isCompleted {
                    doneDays.insert(rec.attributedDay(dayEndMinutes: dayEnd, calendar: calendar))
                }
                for idx in 0..<28 {
                    if let d = calendar.date(byAdding: .day, value: idx - 27, to: habitToday) {
                        done28[idx] = doneDays.contains(calendar.startOfDay(for: d))
                    }
                }
                for idx in 0..<7 {
                    values7[idx] = done28[21 + idx] ? 1.0 : 0.0
                }
            } else {
                let aggregated = repository.aggregateDailyNumericValues(for: habit, records: recentRecords, calendar: calendar)
                var byDay: [Date: Double] = [:]
                for point in aggregated {
                    byDay[calendar.startOfDay(for: point.date)] = point.value
                }
                for idx in 0..<28 {
                    if let d = calendar.date(byAdding: .day, value: idx - 27, to: habitToday) {
                        done28[idx] = byDay[calendar.startOfDay(for: d)] != nil
                    }
                }
                for idx in 0..<7 {
                    if let d = calendar.date(byAdding: .day, value: idx - 6, to: habitToday) {
                        values7[idx] = byDay[calendar.startOfDay(for: d)] ?? 0
                    }
                }
            }

            let creationDay = habit.creationDay(calendar: calendar)
            let hasHistoryBeforeToday = recentRecords.contains {
                $0.attributedDay(dayEndMinutes: dayEnd, calendar: calendar) < habitToday
            }
            let isFirstDay = creationDay >= habitToday && !hasHistoryBeforeToday

            let deltaText: String? = {
                if isFirstDay { return String(localized: "第1天") }
                let unitSuffix = (habit.unit ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let unitLabel = unitSuffix.isEmpty ? String(localized: "次") : unitSuffix
                switch kind {
                case .count:
                    let current = todayVal ?? 0
                    let target = targetVal ?? 0
                    if habit.isBadHabit {
                        if target > 0 && current > target {
                            return String(localized: "超 \(habit.formatValue(current - target)) \(unitLabel)")
                        }
                        if target > 0 && current == target {
                            return String(localized: "触及上限")
                        }
                        if current == 0 {
                            return String(localized: "零\(unitLabel)")
                        }
                        let yesterday = values7[5]
                        if yesterday > current {
                            return String(localized: "少 \(habit.formatValue(yesterday - current)) \(unitLabel)")
                        }
                        if target > current {
                            return String(localized: "余 \(habit.formatValue(target - current)) \(unitLabel)")
                        }
                        return nil
                    } else {
                        if target > 0 && current >= target {
                            return String(localized: "已达标")
                        }
                        if target > 0 {
                            return String(localized: "差 \(habit.formatValue(target - current)) \(unitLabel)")
                        }
                        return nil
                    }
                case .measure:
                    guard let current = todayVal else { return nil }
                    let nonZeroHistory = values7.dropLast().filter { $0 > 0 }
                    guard let prev = nonZeroHistory.last else { return nil }
                    let diff = current - prev
                    guard abs(diff) > 0.01 else { return String(localized: "持平") }
                    let sign = diff > 0 ? "+" : ""
                    return "\(sign)\(habit.formatValue(diff)) \(unitSuffix)"
                case .checkIn:
                    return isCompleted ? String(localized: "已打卡") : String(localized: "待打卡")
                }
            }()

            return HoloWidgetHabitItem(
                id: habit.id,
                name: habit.name,
                icon: habit.icon,
                streakText: streak.value > 0 ? streak.displayText : "",
                isCompletedToday: isCompleted,
                weekPattern: weekPatterns[habit.id] ?? [],
                kindRaw: kind.rawValue,
                isBadHabit: habit.isBadHabit,
                unit: habit.unit,
                todayValue: todayVal,
                targetValue: targetVal,
                lastRecordAt: lastRecordAt,
                recent7DaysValues: values7,
                recent28DaysDone: done28,
                deltaText: deltaText,
                isFirstDay: isFirstDay,
                prefersQuantityInput: habit.prefersQuantityInput?.boolValue ?? false
            )
        }

        let snapshot = HoloWidgetHabitSnapshot(
            completedToday: progress.completed,
            totalToday: progress.total,
            longestStreakText: longestStreakText,
            habits: Array(allItems.prefix(5)),
            updatedAt: date,
            allHabits: Array(allItems)
        )
        try? store.writeHabit(snapshot)
        if reloadTimelines {
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.habit.rawValue)
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.singleHabit.rawValue)
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
            #if os(iOS)
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadControls(ofKind: HoloWidgetKind.controlHabitIncrement.rawValue)
            }
            #endif
        }
    }

    /// 异步后台版习惯小组件快照：在主线程仅提取 ≤24 个习惯的标量元数据（<1ms），
    /// 随后在独立后台 NSManagedObjectContext 用标量字典投影一次性读取打卡记录并完成连续天数/近28天聚合，
    /// 彻底消除十年重度数据（100,000+ 条打卡）下在主线程同步阻塞 1~2 秒的问题。
    static func refreshHabitSnapshotAsync(
        repository: HabitRepository,
        container: NSPersistentContainer,
        store: HoloWidgetSnapshotStore = HoloWidgetSnapshotStore(),
        date: Date = Date(),
        reloadTimelines: Bool = true
    ) async {
        struct HabitMeta: Sendable {
            let id: UUID
            let name: String
            let icon: String
            let kind: HoloWidgetHabitKind
            let isCheckIn: Bool
            let isBadHabit: Bool
            let unit: String?
            let targetCount: Double
            let targetValue: Double?
            let dayEndMinutes: Int
            let habitToday: Date
            let creationDay: Date
            let prefersQuantityInput: Bool
            let isDueToday: Bool
        }

        let calendar = Calendar.current
        let activeHabits = repository.getActiveHabits()
        let metas: [HabitMeta] = activeHabits.map { habit in
            let habitToday = habit.currentDay(now: date, calendar: calendar)
            let kind: HoloWidgetHabitKind = habit.isCheckInType
                ? .checkIn
                : (habit.isCountType(on: habitToday) ? .count : .measure)
            return HabitMeta(
                id: habit.id,
                name: habit.name,
                icon: habit.icon,
                kind: kind,
                isCheckIn: habit.isCheckInType,
                isBadHabit: habit.isBadHabit,
                unit: habit.unit,
                targetCount: Double(habit.targetCount?.intValue ?? 1),
                targetValue: habit.targetValue?.doubleValue,
                dayEndMinutes: habit.dayEndMinutes,
                habitToday: habitToday,
                creationDay: habit.creationDay(calendar: calendar),
                prefersQuantityInput: habit.prefersQuantityInput?.boolValue ?? false,
                isDueToday: habit.isCheckInType || habit.isNumericType
            )
        }

        guard !metas.isEmpty else {
            let empty = HoloWidgetHabitSnapshot(
                completedToday: 0, totalToday: 0, longestStreakText: "",
                habits: [], updatedAt: date, allHabits: []
            )
            try? store.writeHabit(empty)
            if reloadTimelines {
                WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.habit.rawValue)
                WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.singleHabit.rawValue)
                WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
            }
            return
        }

        let allIDs = metas.map(\.id)
        let snapshot: HoloWidgetHabitSnapshot = await Task.detached(priority: .utility) {
            let bgContext = container.newBackgroundContext()
            bgContext.undoManager = nil

            struct RawRec {
                let date: Date
                let isCompleted: Bool
                let value: Double?
            }

            let recordsByHabit: [UUID: [RawRec]] = await bgContext.perform {
                let req = NSFetchRequest<NSDictionary>(entityName: "HabitRecord")
                req.resultType = .dictionaryResultType
                req.predicate = NSPredicate(format: "deletedAt == nil AND habitId IN %@", allIDs)
                req.propertiesToFetch = ["habitId", "date", "isCompleted", "value"]
                let rows = (try? bgContext.fetch(req)) ?? []
                var map: [UUID: [RawRec]] = [:]
                map.reserveCapacity(allIDs.count)
                for row in rows {
                    guard let hid = row["habitId"] as? UUID,
                          let dt = row["date"] as? Date else { continue }
                    let completed = (row["isCompleted"] as? Bool) ?? false
                    let val = (row["value"] as? NSNumber)?.doubleValue
                    map[hid, default: []].append(RawRec(date: dt, isCompleted: completed, value: val))
                }
                return map
            }

            let cal = Calendar.current
            var completedTodayCount = 0
            var totalTodayCount = 0
            var longestStreak = 0
            var longestStreakText = ""
            var allItems: [HoloWidgetHabitItem] = []
            allItems.reserveCapacity(min(metas.count, 24))

            for (idx, meta) in metas.enumerated() {
                let recs = recordsByHabit[meta.id] ?? []
                let offsetSeconds = Double(meta.dayEndMinutes * 60)

                // 归属自然日集合 + 当天记录聚合
                var doneDays = Set<Date>()
                var dailyNumericSum: [Date: Double] = [:]
                var dailyMeasureLatest: [Date: (date: Date, val: Double)] = [:]
                var latestRecordDate: Date?
                var latestMeasureVal: Double?
                var latestMeasureDate: Date?
                var hasHistoryBeforeToday = false

                for r in recs {
                    let shifted = offsetSeconds > 0 ? r.date.addingTimeInterval(-offsetSeconds) : r.date
                    let day = cal.startOfDay(for: shifted)
                    if day < meta.habitToday {
                        hasHistoryBeforeToday = true
                    }
                    if let prev = latestRecordDate {
                        if r.date > prev { latestRecordDate = r.date }
                    } else {
                        latestRecordDate = r.date
                    }

                    if meta.isCheckIn {
                        if r.isCompleted {
                            doneDays.insert(day)
                        }
                    } else if let v = r.value {
                        doneDays.insert(day)
                        if meta.kind == .count {
                            dailyNumericSum[day, default: 0] += v
                        } else {
                            if let cur = dailyMeasureLatest[day] {
                                if r.date >= cur.date { dailyMeasureLatest[day] = (r.date, v) }
                            } else {
                                dailyMeasureLatest[day] = (r.date, v)
                            }
                            if let curL = latestMeasureDate {
                                if r.date >= curL { latestMeasureDate = r.date; latestMeasureVal = v }
                            } else {
                                latestMeasureDate = r.date; latestMeasureVal = v
                            }
                        }
                    }
                }

                let isCompletedToday = doneDays.contains(meta.habitToday)
                if meta.isDueToday {
                    totalTodayCount += 1
                    if isCompletedToday { completedTodayCount += 1 }
                }

                guard idx < 24 else { continue }

                // 连续天数：从今天（未打卡则从昨天）倒推连续完成天数
                var streak = 0
                var probeDay = isCompletedToday
                    ? meta.habitToday
                    : (cal.date(byAdding: .day, value: -1, to: meta.habitToday) ?? meta.habitToday)
                while doneDays.contains(probeDay) {
                    streak += 1
                    guard let prev = cal.date(byAdding: .day, value: -1, to: probeDay) else { break }
                    probeDay = prev
                }
                let streakText = streak > 0 ? String(localized: "连续 \(streak) 天") : ""
                if streak > longestStreak {
                    longestStreak = streak
                    longestStreakText = streakText
                }

                // 本周 7 天（周一到周日）完成模式
                let weekday = cal.component(.weekday, from: meta.habitToday)
                let daysFromMonday = (weekday + 5) % 7
                let monday = cal.date(byAdding: .day, value: -daysFromMonday, to: meta.habitToday) ?? meta.habitToday
                var weekPattern: [Bool] = []
                weekPattern.reserveCapacity(7)
                for offset in 0..<7 {
                    if let d = cal.date(byAdding: .day, value: offset, to: monday) {
                        weekPattern.append(doneDays.contains(cal.startOfDay(for: d)))
                    } else {
                        weekPattern.append(false)
                    }
                }

                var values7 = Array(repeating: 0.0, count: 7)
                var done28 = Array(repeating: false, count: 28)
                for dIdx in 0..<28 {
                    if let d = cal.date(byAdding: .day, value: dIdx - 27, to: meta.habitToday) {
                        let dayStart = cal.startOfDay(for: d)
                        done28[dIdx] = doneDays.contains(dayStart)
                        if dIdx >= 21 {
                            let vIdx = dIdx - 21
                            switch meta.kind {
                            case .checkIn:
                                values7[vIdx] = done28[dIdx] ? 1.0 : 0.0
                            case .count:
                                values7[vIdx] = dailyNumericSum[dayStart] ?? 0
                            case .measure:
                                values7[vIdx] = dailyMeasureLatest[dayStart]?.val ?? 0
                            }
                        }
                    }
                }

                let todayVal: Double?
                switch meta.kind {
                case .checkIn:
                    todayVal = isCompletedToday ? 1 : 0
                case .count:
                    todayVal = dailyNumericSum[meta.habitToday] ?? 0
                case .measure:
                    todayVal = dailyMeasureLatest[meta.habitToday]?.val ?? latestMeasureVal
                }

                let targetVal: Double? = meta.isCheckIn ? meta.targetCount : meta.targetValue
                let isFirstDay = meta.creationDay >= meta.habitToday && !hasHistoryBeforeToday
                let deltaText: String? = isFirstDay
                    ? String(localized: "第1天")
                    : (meta.kind == .checkIn ? (isCompletedToday ? String(localized: "已打卡") : String(localized: "待打卡")) : nil)

                allItems.append(HoloWidgetHabitItem(
                    id: meta.id,
                    name: meta.name,
                    icon: meta.icon,
                    streakText: streakText,
                    isCompletedToday: isCompletedToday,
                    weekPattern: weekPattern,
                    kindRaw: meta.kind.rawValue,
                    isBadHabit: meta.isBadHabit,
                    unit: meta.unit,
                    todayValue: todayVal,
                    targetValue: targetVal,
                    lastRecordAt: latestRecordDate,
                    recent7DaysValues: values7,
                    recent28DaysDone: done28,
                    deltaText: deltaText,
                    isFirstDay: isFirstDay,
                    prefersQuantityInput: meta.prefersQuantityInput
                ))
            }

            return HoloWidgetHabitSnapshot(
                completedToday: completedTodayCount,
                totalToday: totalTodayCount,
                longestStreakText: longestStreakText,
                habits: Array(allItems.prefix(5)),
                updatedAt: date,
                allHabits: allItems
            )
        }.value

        try? store.writeHabit(snapshot)
        if reloadTimelines {
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.habit.rawValue)
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.singleHabit.rawValue)
            WidgetCenter.shared.reloadTimelines(ofKind: HoloWidgetKind.dailyKanban.rawValue)
            #if os(iOS)
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadControls(ofKind: HoloWidgetKind.controlHabitIncrement.rawValue)
            }
            #endif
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
