//
//  TaskQueryEngine.swift
//  Holo
//
//  通用任务/日程查询引擎（支持任意时间、状态、优先级、关键词、统计概览与跨模块习惯聚合）
//  输出统一的结构化纸面卡片数据 TaskQueryCardPayload，彻底替代写死单场景的纯文本拼接。
//

import Foundation

// MARK: - 通用纸面查询卡数据模型（可持久序列化进 ChatMessage.extractedDataJSON）

nonisolated enum TaskQueryItemKind: String, Codable, Equatable, Sendable {
    case task
    case habit
    case anniversary
    case transaction
    case goal
}

nonisolated struct TaskQueryCardItem: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let entityID: String?
    let kind: TaskQueryItemKind
    let title: String
    let timeText: String
    let isImportant: Bool
    let reminderText: String?
    let isCompleted: Bool
    let isOverdue: Bool
    let subtitleTag: String?
}

nonisolated struct TaskQueryCardSection: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let title: String?
    let countText: String?
    let items: [TaskQueryCardItem]
}

nonisolated struct TaskQueryCardPayload: Codable, Equatable, Sendable {
    let kicker: String
    let title: String
    let heroValue: String
    let heroUnit: String
    let heroAccent: Bool
    /// 0.0 ~ 1.0；非 nil 时卡片眉部下方渲染 2pt 发丝进度轨
    let progressRatio: Double?
    let sections: [TaskQueryCardSection]
    /// 单日日程查询时，额外折叠在卡片下方的已逾期未完成任务
    let overdueItems: [TaskQueryCardItem]
    let isEmpty: Bool
    let emptyKicker: String?
    let emptyTitle: String?
    let emptySubtitle: String?
    /// 对话气泡顶部的简短引导语
    let leadCaption: String
    /// 卡片底栏「语音调整」的锁定范围名称
    let groupVoiceLabel: String
    /// 财务查询卡专用（2026-12-27 财务可信度专项）：完整有序的真实明细 ID 与范围说明，
    /// 供「查看全部 N 笔」按账本原样打开。旧消息没有这个字段，解码为 nil。
    var financeDetail: ChatAgentFinanceCardDetail? = nil

    /// 序列化为 JSON 字符串，写入 extractedData["taskQueryPayload"]
    func toJSONString() -> String? {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func fromJSONString(_ json: String?) -> TaskQueryCardPayload? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TaskQueryCardPayload.self, from: data)
    }
}

/// 财务查询卡的明细入口数据：明细 ID 全集由程序持有，模型不参与。
nonisolated struct ChatAgentFinanceCardDetail: Codable, Equatable, Sendable {
    /// 「查看全部」最多携带的明细 ID 数：再多的账单对逐条查看已无意义，
    /// 而几万个 ID 会让一条聊天消息膨胀到上兆字节（随消息落库并同步）。超出时带最新的这些笔。
    static let maxOrderedTransactionIDs = 500

    /// 有序明细（发生时间倒序、ID 稳定排序）；总数以 totalCount 为准
    let orderedTransactionIDs: [String]
    let totalCount: Int
    let scopeText: String
    let asOfDayText: String
    let isListMode: Bool

    var transactionIDs: [UUID] { orderedTransactionIDs.compactMap(UUID.init(uuidString:)) }
}

// MARK: - 引擎输入快照（解耦 CoreData，便于纯函数单测）

nonisolated struct TaskQuerySourceTask: Sendable {
    let id: UUID
    let title: String
    let desc: String?
    let dueDate: Date?
    let isAllDay: Bool
    let completed: Bool
    let completedAt: Date?
    let isHighPriority: Bool
    let reminderSummary: String?
    let listName: String?
}

nonisolated struct TaskQuerySourceHabit: Sendable {
    let id: UUID
    let name: String
    let isCompletedToday: Bool
    let streakDays: Int
}

nonisolated struct TaskQuerySourceAnniversary: Sendable {
    let id: UUID
    let title: String
    let occurrenceDate: Date
    let reminderText: String?
}

// MARK: - 通用查询条件

nonisolated enum TaskQueryTimeScope: String, Equatable, Sendable {
    case today
    case tomorrow
    case dayAfterTomorrow
    case thisWeek
    case nextWeek
    case thisMonth
    case overdue
    case all
}

nonisolated enum TaskQueryStatusScope: String, Equatable, Sendable {
    case pending
    case completed
    case all
}

nonisolated struct TaskQueryFilter: Equatable, Sendable {
    var timeScope: TaskQueryTimeScope = .all
    var statusScope: TaskQueryStatusScope = .pending
    var highPriorityOnly: Bool = false
    var keyword: String? = nil
    var isStatsQuery: Bool = false
    var includeHabits: Bool = false
    var includeAnniversaries: Bool = false
}

// MARK: - 通用任务查询引擎

nonisolated enum TaskQueryEngine {

    /// 从 AI 提取参数与用户原话中解析通用查询条件（不写死单一问法）
    static func parseFilter(
        extractedData: [String: String]?,
        originalInput: String?
    ) -> TaskQueryFilter {
        var filter = TaskQueryFilter()
        let raw = (originalInput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = raw.lowercased()

        // 1. 时间范围解析（优先读结构化字段，再用自然语言补齐）
        let scopeHint = (extractedData?["timeScope"] ?? extractedData?["dateRange"] ?? extractedData?["date"] ?? "").lowercased()
        let combinedTime = "\(scopeHint) \(lower)"

        if combinedTime.contains("逾期") || combinedTime.contains("过期") || combinedTime.contains("超期") || combinedTime.contains("拖延") || scopeHint == "overdue" {
            filter.timeScope = .overdue
        } else if combinedTime.contains("后天") || scopeHint == "day_after_tomorrow" {
            filter.timeScope = .dayAfterTomorrow
        } else if combinedTime.contains("明天") || combinedTime.contains("明日") || combinedTime.contains("tomorrow") {
            filter.timeScope = .tomorrow
        } else if combinedTime.contains("今天") || combinedTime.contains("今日") || combinedTime.contains("today") {
            filter.timeScope = .today
        } else if combinedTime.contains("下周") || combinedTime.contains("next_week") {
            filter.timeScope = .nextWeek
        } else if combinedTime.contains("这周") || combinedTime.contains("本周") || combinedTime.contains("一周") || combinedTime.contains("this_week") {
            filter.timeScope = .thisWeek
        } else if combinedTime.contains("这个月") || combinedTime.contains("本月") || combinedTime.contains("this_month") {
            filter.timeScope = .thisMonth
        } else {
            filter.timeScope = .all
        }

        // 2. 统计/进度查询识别
        let statsKeywords = ["完成得怎么样", "完成率", "完成了多少", "进度", "怎么样了", "复盘", "汇总", "统计"]
        if statsKeywords.contains(where: { lower.contains($0) }) || extractedData?["queryMode"] == "stats" {
            filter.isStatsQuery = true
            filter.statusScope = .all
        }

        // 3. 状态筛选
        if !filter.isStatsQuery {
            if lower.contains("已完成") || lower.contains("做完了哪些") || lower.contains("完成了哪些") {
                filter.statusScope = .completed
            } else {
                filter.statusScope = .pending
            }
        }

        // 4. 优先级筛选
        if lower.contains("重要") || lower.contains("紧急") || lower.contains("高优") || extractedData?["priority"] == "high" {
            filter.highPriorityOnly = true
        }

        // 5. 关键词提取（优先用结构化字段，其次从「跟XX有关 / 关于XX / XX相关」中提取）
        if let kw = extractedData?["keyword"]?.trimmingCharacters(in: .whitespacesAndNewlines), !kw.isEmpty {
            filter.keyword = kw
        } else if let extractedKeyword = extractTopicKeyword(from: raw) {
            filter.keyword = extractedKeyword
        }

        // 6. 跨模块习惯 / 纪念日聚合（优先读结构化维度，再用自然语言补齐）
        if extractedData?["includeHabits"] == "true" || lower.contains("习惯") || lower.contains("打卡") || lower.contains("全览") {
            filter.includeHabits = true
        }
        if extractedData?["includeAnniversaries"] == "true" || lower.contains("纪念日") || lower.contains("生日") || lower.contains("全览") || lower.contains("留意") {
            filter.includeAnniversaries = true
        }

        return filter
    }

    /// 执行通用查询并组装纸面轻量卡片载荷
    static func buildPayload(
        filter: TaskQueryFilter,
        tasks: [TaskQuerySourceTask],
        habits: [TaskQuerySourceHabit] = [],
        anniversaries: [TaskQuerySourceAnniversary] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskQueryCardPayload {
        let startOfToday = calendar.startOfDay(for: now)

        // 先按关键词和优先级做内容层过滤
        let contentFiltered = tasks.filter { task in
            if filter.highPriorityOnly && !task.isHighPriority {
                return false
            }
            if let kw = filter.keyword, !kw.isEmpty {
                let inTitle = task.title.localizedCaseInsensitiveContains(kw)
                let inDesc = task.desc?.localizedCaseInsensitiveContains(kw) ?? false
                let inList = task.listName?.localizedCaseInsensitiveContains(kw) ?? false
                if !(inTitle || inDesc || inList) {
                    return false
                }
            }
            return true
        }

        // 再按时间范围过滤
        let timeRange = dateInterval(for: filter.timeScope, now: now, calendar: calendar)
        let scopedTasks: [TaskQuerySourceTask] = contentFiltered.filter { task in
            switch filter.timeScope {
            case .all:
                return true
            case .overdue:
                guard let due = task.dueDate else { return false }
                return !task.completed && due < startOfToday
            case .today, .tomorrow, .dayAfterTomorrow, .thisWeek, .nextWeek, .thisMonth:
                guard let interval = timeRange else { return true }
                if let due = task.dueDate {
                    return due >= interval.start && due < interval.end
                }
                // 统计模式下，本周/本月已完成但无截止日的任务按完成时间计入
                if filter.isStatsQuery, task.completed, let doneAt = task.completedAt {
                    return doneAt >= interval.start && doneAt < interval.end
                }
                return false
            }
        }

        // 排序：未完成优先 → 重要优先 → 截止时间升序
        let sortedScoped = scopedTasks.sorted { lhs, rhs in
            if lhs.completed != rhs.completed { return !lhs.completed }
            if lhs.isHighPriority != rhs.isHighPriority { return lhs.isHighPriority }
            let ld = lhs.dueDate ?? .distantFuture
            let rd = rhs.dueDate ?? .distantFuture
            return ld < rd
        }

        // 最终展示列表（按状态过滤）
        let displayTasks: [TaskQuerySourceTask]
        switch filter.statusScope {
        case .pending:
            displayTasks = sortedScoped.filter { !$0.completed }
        case .completed:
            displayTasks = sortedScoped.filter { $0.completed }
        case .all:
            // 统计模式下列表重点展示未完成项；若全已完成则展示已完成项
            let pending = sortedScoped.filter { !$0.completed }
            displayTasks = pending.isEmpty ? sortedScoped : pending
        }

        // 单日日程（今天/明天）顺带计算折叠逾期提示
        let overdueItems: [TaskQueryCardItem]
        if (filter.timeScope == .today || filter.timeScope == .tomorrow),
           filter.keyword == nil,
           !filter.isStatsQuery {
            overdueItems = contentFiltered
                .filter { !$0.completed && ($0.dueDate.map { $0 < startOfToday } ?? false) }
                .sorted { ($0.dueDate ?? .distantPast) < ($1.dueDate ?? .distantPast) }
                .prefix(5)
                .map { makeCardItem(from: $0, now: now, calendar: calendar, showDateInTime: true) }
        } else {
            overdueItems = []
        }

        // 习惯项（仅跨模块问及习惯时附带）
        let habitCardItems: [TaskQueryCardItem] = filter.includeHabits
            ? habits.map { habit in
                TaskQueryCardItem(
                    id: "habit-\(habit.id.uuidString)",
                    entityID: habit.id.uuidString,
                    kind: .habit,
                    title: habit.name,
                    timeText: habit.streakDays > 0 ? String(localized: "连打 \(habit.streakDays) 天") : String(localized: "每日习惯"),
                    isImportant: false,
                    reminderText: nil,
                    isCompleted: habit.isCompletedToday,
                    isOverdue: false,
                    subtitleTag: nil
                )
            }
            : []

        // 纪念日项（仅跨模块问及纪念日/全览/留意时附带，并按时间范围筛选）
        let anniversaryCardItems: [TaskQueryCardItem] = filter.includeAnniversaries
            ? anniversaries.filter { ann in
                guard let interval = timeRange else { return true }
                return ann.occurrenceDate >= interval.start && ann.occurrenceDate < interval.end
            }.map { ann in
                let dateLabel = formatTaskTime(
                    dueDate: ann.occurrenceDate,
                    isAllDay: true,
                    isOverdue: false,
                    showDate: true,
                    now: now,
                    calendar: calendar
                )
                return TaskQueryCardItem(
                    id: "ann-\(ann.id.uuidString)",
                    entityID: ann.id.uuidString,
                    kind: .anniversary,
                    title: ann.title,
                    timeText: dateLabel,
                    isImportant: true,
                    reminderText: ann.reminderText,
                    isCompleted: false,
                    isOverdue: false,
                    subtitleTag: nil
                )
            }
            : []

        let showDateInRow = (filter.timeScope != .today && filter.timeScope != .tomorrow && filter.timeScope != .dayAfterTomorrow)
        let taskCardItems = displayTasks.map {
            makeCardItem(from: $0, now: now, calendar: calendar, showDateInTime: showDateInRow)
        }

        // 组装区块
        var sections: [TaskQueryCardSection] = []
        let isCrossModule = filter.includeHabits || !anniversaryCardItems.isEmpty
        if isCrossModule {
            if !anniversaryCardItems.isEmpty {
                sections.append(TaskQueryCardSection(
                    id: "anniversaries",
                    title: String(localized: "纪念日"),
                    countText: "\(anniversaryCardItems.count)",
                    items: anniversaryCardItems
                ))
            }
            if !taskCardItems.isEmpty {
                sections.append(TaskQueryCardSection(
                    id: "tasks",
                    title: String(localized: "待办任务"),
                    countText: "\(taskCardItems.count)",
                    items: taskCardItems
                ))
            }
            if !habitCardItems.isEmpty {
                sections.append(TaskQueryCardSection(
                    id: "habits",
                    title: String(localized: "每日习惯"),
                    countText: "\(habitCardItems.count)",
                    items: habitCardItems
                ))
            }
        } else if !taskCardItems.isEmpty {
            let sectionTitle: String? = filter.isStatsQuery
                ? (sortedScoped.contains(where: { !$0.completed })
                    ? String(localized: "尚未完成的 \(taskCardItems.count) 项")
                    : String(localized: "已完成的 \(taskCardItems.count) 项"))
                : nil
            sections.append(TaskQueryCardSection(
                id: "tasks",
                title: sectionTitle,
                countText: nil,
                items: taskCardItems
            ))
        }

        // 眉标、标题与主角数字
        let header = makeHeader(
            filter: filter,
            scopedAll: sortedScoped,
            displayTasks: displayTasks,
            extraModuleCount: habitCardItems.count + anniversaryCardItems.count,
            now: now,
            calendar: calendar
        )

        let totalVisibleItems = taskCardItems.count + habitCardItems.count + anniversaryCardItems.count
        let isEmpty = totalVisibleItems == 0 && !filter.isStatsQuery

        let emptyCopy = makeEmptyCopy(filter: filter, now: now, calendar: calendar)
        let caption = makeLeadCaption(
            filter: filter,
            totalCount: totalVisibleItems,
            scopedAllCount: sortedScoped.count,
            completedCount: sortedScoped.filter(\.completed).count
        )

        return TaskQueryCardPayload(
            kicker: header.kicker,
            title: header.title,
            heroValue: header.heroValue,
            heroUnit: header.heroUnit,
            heroAccent: header.heroAccent,
            progressRatio: header.progressRatio,
            sections: sections,
            overdueItems: overdueItems,
            isEmpty: isEmpty,
            emptyKicker: isEmpty ? emptyCopy.kicker : nil,
            emptyTitle: isEmpty ? emptyCopy.title : nil,
            emptySubtitle: isEmpty ? emptyCopy.subtitle : nil,
            leadCaption: caption,
            groupVoiceLabel: header.groupVoiceLabel
        )
    }

    // MARK: - 内部辅助

    private struct HeaderMeta {
        let kicker: String
        let title: String
        let heroValue: String
        let heroUnit: String
        let heroAccent: Bool
        let progressRatio: Double?
        let groupVoiceLabel: String
    }

    private static func makeHeader(
        filter: TaskQueryFilter,
        scopedAll: [TaskQuerySourceTask],
        displayTasks: [TaskQuerySourceTask],
        extraModuleCount: Int,
        now: Date,
        calendar: Calendar
    ) -> HeaderMeta {
        let total = scopedAll.count
        let completed = scopedAll.filter(\.completed).count
        let pending = total - completed

        // 1. 统计/完成率模式
        if filter.isStatsQuery {
            let ratio: Double = total > 0 ? Double(completed) / Double(total) : 0
            let pct = Int(round(ratio * 100))
            let scopeName = scopeDisplayName(filter.timeScope)
            return HeaderMeta(
                kicker: scopeKicker(filter.timeScope, now: now, calendar: calendar),
                title: String(localized: "\(scopeName)任务完成率"),
                heroValue: total > 0 ? "\(pct)%" : "—",
                heroUnit: total > 0 ? String(localized: "\(completed) / \(total) 已完成") : String(localized: "暂无记录"),
                heroAccent: total > 0,
                progressRatio: total > 0 ? ratio : nil,
                groupVoiceLabel: String(localized: "\(scopeName)剩余任务")
            )
        }

        // 2. 关键词筛选模式
        if let kw = filter.keyword, !kw.isEmpty {
            let ratio: Double? = total > 0 ? Double(completed) / Double(total) : nil
            return HeaderMeta(
                kicker: String(localized: "筛选 · 关键词「\(kw)」"),
                title: filter.statusScope == .completed ? String(localized: "已完成清单") : String(localized: "未完成清单"),
                heroValue: "\(displayTasks.count)",
                heroUnit: completed > 0 ? String(localized: "共 \(total) 项已完成 \(completed)") : String(localized: "项待办"),
                heroAccent: !displayTasks.isEmpty,
                progressRatio: ratio,
                groupVoiceLabel: String(localized: "「\(kw)」相关待办")
            )
        }

        // 3. 跨模块聚合模式
        if filter.includeHabits || extraModuleCount > 0 {
            let scopeTitle = scopeMainTitle(filter.timeScope, now: now, calendar: calendar)
            let totalCount = displayTasks.count + extraModuleCount
            return HeaderMeta(
                kicker: String(localized: "\(scopeKicker(filter.timeScope, now: now, calendar: calendar)) · 汇总"),
                title: String(localized: "\(scopeTitle) 全览"),
                heroValue: "\(totalCount)",
                heroUnit: String(localized: "项需留意"),
                heroAccent: totalCount > 0,
                progressRatio: nil,
                groupVoiceLabel: String(localized: "\(scopeDisplayName(filter.timeScope))安排")
            )
        }

        // 4. 常规时间/状态清单
        let kicker: String
        if filter.highPriorityOnly {
            kicker = String(localized: "\(scopeKicker(filter.timeScope, now: now, calendar: calendar)) · 重要优先")
        } else {
            kicker = scopeKicker(filter.timeScope, now: now, calendar: calendar)
        }

        let title = scopeMainTitle(filter.timeScope, now: now, calendar: calendar)
        let heroUnit: String = {
            switch filter.statusScope {
            case .completed: return String(localized: "项已完成")
            case .pending, .all: return filter.timeScope == .overdue ? String(localized: "项已逾期") : String(localized: "项待办")
            }
        }()

        return HeaderMeta(
            kicker: kicker,
            title: title,
            heroValue: "\(displayTasks.count)",
            heroUnit: heroUnit,
            heroAccent: !displayTasks.isEmpty && (filter.timeScope == .overdue || pending > 0),
            progressRatio: nil,
            groupVoiceLabel: String(localized: "\(scopeDisplayName(filter.timeScope))安排")
        )
    }

    private static func makeEmptyCopy(
        filter: TaskQueryFilter,
        now: Date,
        calendar: Calendar
    ) -> (kicker: String, title: String, subtitle: String) {
        let kicker = scopeMainTitle(filter.timeScope, now: now, calendar: calendar)
        if let kw = filter.keyword, !kw.isEmpty {
            return (
                kicker: String(localized: "关键词「\(kw)」"),
                title: String(localized: "没有找到相关待办"),
                subtitle: String(localized: "可以换个词问我，或直接对我说新建一条。")
            )
        }
        switch filter.timeScope {
        case .today:
            return (kicker, String(localized: "今天没有待办安排"), String(localized: "留白的一天，随时可以对我说新增事项。"))
        case .tomorrow:
            return (kicker, String(localized: "明天没有安排待办"), String(localized: "日程是空的，可以安心处理手头的事。"))
        case .overdue:
            return (String(localized: "逾期检查"), String(localized: "没有已逾期的任务"), String(localized: "节奏保持得很稳。"))
        case .thisWeek:
            return (kicker, String(localized: "本周暂无未完成待办"), String(localized: "所有安排都清空了。"))
        default:
            return (kicker, String(localized: "目前没有符合条件的待办"), String(localized: "有新想法随时告诉我。"))
        }
    }

    private static func makeLeadCaption(
        filter: TaskQueryFilter,
        totalCount: Int,
        scopedAllCount: Int,
        completedCount: Int
    ) -> String {
        if filter.isStatsQuery {
            if scopedAllCount == 0 {
                return String(localized: "\(scopeDisplayName(filter.timeScope))暂时没有任务记录。")
            }
            let remain = scopedAllCount - completedCount
            if remain == 0 {
                return String(localized: "\(scopeDisplayName(filter.timeScope))的 \(scopedAllCount) 项任务已全部完成。")
            }
            return String(localized: "\(scopeDisplayName(filter.timeScope))已完成 \(completedCount) / \(scopedAllCount) 项，还剩 \(remain) 项待收尾：")
        }
        if totalCount == 0 {
            return ""
        }
        if let kw = filter.keyword, !kw.isEmpty {
            return String(localized: "按「\(kw)」筛出 \(totalCount) 项，轻点某一行可语音调整或看详情：")
        }
        if filter.includeHabits {
            return String(localized: "把\(scopeDisplayName(filter.timeScope))跨模块的事项收在一张纸面里了：")
        }
        return String(localized: "\(scopeDisplayName(filter.timeScope))共 \(totalCount) 项，轻点某一行可语音修改或看详情：")
    }

    private static func makeCardItem(
        from task: TaskQuerySourceTask,
        now: Date,
        calendar: Calendar,
        showDateInTime: Bool
    ) -> TaskQueryCardItem {
        let startOfToday = calendar.startOfDay(for: now)
        let isOverdue = !task.completed && (task.dueDate.map { $0 < startOfToday } ?? false)
        let timeText = formatTaskTime(
            dueDate: task.dueDate,
            isAllDay: task.isAllDay,
            isOverdue: isOverdue,
            showDate: showDateInTime,
            now: now,
            calendar: calendar
        )
        return TaskQueryCardItem(
            id: "task-\(task.id.uuidString)",
            entityID: task.id.uuidString,
            kind: .task,
            title: task.title,
            timeText: timeText,
            isImportant: task.isHighPriority,
            reminderText: task.reminderSummary,
            isCompleted: task.completed,
            isOverdue: isOverdue,
            subtitleTag: task.listName
        )
    }

    private static func formatTaskTime(
        dueDate: Date?,
        isAllDay: Bool,
        isOverdue: Bool,
        showDate: Bool,
        now: Date,
        calendar: Calendar
    ) -> String {
        guard let dueDate else { return String(localized: "无日期") }
        let startOfToday = calendar.startOfDay(for: now)
        let startOfDue = calendar.startOfDay(for: dueDate)

        if isOverdue {
            let days = max(1, calendar.dateComponents([.day], from: startOfDue, to: startOfToday).day ?? 1)
            return String(localized: "逾期 \(days) 天")
        }

        if !showDate {
            if isAllDay { return String(localized: "全天") }
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            return f.string(from: dueDate)
        }

        if calendar.isDateInToday(dueDate) {
            return isAllDay ? String(localized: "今天") : String(localized: "今天 \(formatHHmm(dueDate))")
        }
        if calendar.isDateInTomorrow(dueDate) {
            return isAllDay ? String(localized: "明天") : String(localized: "明天 \(formatHHmm(dueDate))")
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = isAllDay ? "M月d日" : "M月d日 HH:mm"
        return f.string(from: dueDate)
    }

    private static func formatHHmm(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    private static func dateInterval(
        for scope: TaskQueryTimeScope,
        now: Date,
        calendar: Calendar
    ) -> DateInterval? {
        let todayStart = calendar.startOfDay(for: now)
        switch scope {
        case .today:
            guard let end = calendar.date(byAdding: .day, value: 1, to: todayStart) else { return nil }
            return DateInterval(start: todayStart, end: end)
        case .tomorrow:
            guard let start = calendar.date(byAdding: .day, value: 1, to: todayStart),
                  let end = calendar.date(byAdding: .day, value: 2, to: todayStart) else { return nil }
            return DateInterval(start: start, end: end)
        case .dayAfterTomorrow:
            guard let start = calendar.date(byAdding: .day, value: 2, to: todayStart),
                  let end = calendar.date(byAdding: .day, value: 3, to: todayStart) else { return nil }
            return DateInterval(start: start, end: end)
        case .thisWeek:
            var cal = calendar
            cal.firstWeekday = 2 // 周一为一周起始
            guard let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start,
                  let weekEnd = cal.date(byAdding: .day, value: 7, to: weekStart) else { return nil }
            return DateInterval(start: weekStart, end: weekEnd)
        case .nextWeek:
            var cal = calendar
            cal.firstWeekday = 2
            guard let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start,
                  let nextStart = cal.date(byAdding: .day, value: 7, to: weekStart),
                  let nextEnd = cal.date(byAdding: .day, value: 14, to: weekStart) else { return nil }
            return DateInterval(start: nextStart, end: nextEnd)
        case .thisMonth:
            guard let monthInterval = calendar.dateInterval(of: .month, for: now) else { return nil }
            return monthInterval
        case .overdue, .all:
            return nil
        }
    }

    private static func scopeDisplayName(_ scope: TaskQueryTimeScope) -> String {
        switch scope {
        case .today: return String(localized: "今天")
        case .tomorrow: return String(localized: "明天")
        case .dayAfterTomorrow: return String(localized: "后天")
        case .thisWeek: return String(localized: "本周")
        case .nextWeek: return String(localized: "下周")
        case .thisMonth: return String(localized: "本月")
        case .overdue: return String(localized: "已逾期")
        case .all: return String(localized: "当前")
        }
    }

    private static func scopeKicker(_ scope: TaskQueryTimeScope, now: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "EEEE"
        switch scope {
        case .today:
            return "TODAY · \(f.string(from: now))"
        case .tomorrow:
            let d = calendar.date(byAdding: .day, value: 1, to: now) ?? now
            return "TOMORROW · \(f.string(from: d))"
        case .dayAfterTomorrow:
            let d = calendar.date(byAdding: .day, value: 2, to: now) ?? now
            return "DAY AFTER · \(f.string(from: d))"
        case .thisWeek:
            return "THIS WEEK"
        case .nextWeek:
            return "NEXT WEEK"
        case .thisMonth:
            return "THIS MONTH"
        case .overdue:
            return "OVERDUE"
        case .all:
            return "TASKS"
        }
    }

    private static func scopeMainTitle(_ scope: TaskQueryTimeScope, now: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        switch scope {
        case .today:
            return f.string(from: now)
        case .tomorrow:
            let d = calendar.date(byAdding: .day, value: 1, to: now) ?? now
            return f.string(from: d)
        case .dayAfterTomorrow:
            let d = calendar.date(byAdding: .day, value: 2, to: now) ?? now
            return f.string(from: d)
        case .thisWeek:
            return String(localized: "本周待办")
        case .nextWeek:
            return String(localized: "下周待办")
        case .thisMonth:
            return String(localized: "本月待办")
        case .overdue:
            return String(localized: "已逾期任务")
        case .all:
            return String(localized: "全部待办")
        }
    }

    /// 从「跟装修有关还没搞定的有哪些」「关于买房的待办」等自然语言里提取主题关键词
    private static func extractTopicKeyword(from input: String) -> String? {
        let patterns = [
            "(?:跟|和|关于|与)「?([^」有关相关还没的哪些任务待办？?\\s]{1,12})」?(?:有关|相关|的)",
            "「([^」]{1,12})」"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(input.startIndex..<input.endIndex, in: input)
            if let match = regex.firstMatch(in: input, range: range),
               match.numberOfRanges > 1,
               let kwRange = Range(match.range(at: 1), in: input) {
                let candidate = String(input[kwRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let stopWords: Set<String> = ["明天", "今天", "本周", "这周", "下周", "本月", "我", "任务", "待办"]
                if !candidate.isEmpty && !stopWords.contains(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }
}
