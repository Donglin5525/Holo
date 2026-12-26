//
//  TaskVoiceActionEngine.swift
//  Holo
//
//  通用对象语音操控框架（HoloObjectVoiceFramework）的「任务领域」插件：
//  - 纯函数规划层：支持改标题、相对顺延(推迟N天/周)、周末/月底、改期、标重要/降级、
//    开关提醒(含全天默认 09:00 兜底)、补备注、加步骤、删除确认、开放式求助分流
//  - 执行层：实现 HoloObjectVoiceActionHandler，无缝接入通用浮层与通用撤销条
//

import Foundation
import CoreData
import UserNotifications

// MARK: - 任务无损撤销快照

struct TaskUndoSnapshot: Equatable, Sendable {
    let taskID: UUID
    let title: String
    let desc: String?
    let dueDate: Date?
    let isAllDay: Bool
    let priority: TaskPriority
    let importance: TaskImportance
    let urgencyMode: TaskUrgencyMode
    let reminders: Set<TaskReminder>
    let completed: Bool
    let listID: UUID?
    let plannedStart: Date?
    let plannedEnd: Date?
}

// MARK: - 任务语音解析输入快照（解耦 CoreData）

nonisolated struct TaskVoiceTargetSnapshot: Sendable {
    let id: UUID
    let title: String
    let desc: String?
    let dueDate: Date?
    let isAllDay: Bool
    let isImportant: Bool
    let hasReminders: Bool
}

// MARK: - 组合字段修改模型

nonisolated struct TaskVoiceMutation: Equatable, Sendable {
    var newTitle: String? = nil
    var newDueDate: Date? = nil
    /// 仅当 newDueDate 非 nil 时生效
    var newIsAllDay: Bool? = nil
    var setImportant: Bool = false
    var clearImportant: Bool = false
    var setHighPriority: Bool = false
    /// 四象限 / 轻重缓急两轴精确设置（支持把待确认任务直接归入四象限或移回待确认）
    var targetImportance: TaskImportance? = nil
    var targetUrgencyMode: TaskUrgencyMode? = nil
    var targetQuadrantName: String? = nil
    var enableReminder: Bool = false
    /// 提前 N 分钟提醒（nil 表示默认：带时间按提前 15 分钟，全天/无日期按当天 09:00）
    var reminderOffsetMinutes: Int? = nil
    var disableReminder: Bool = false
    var appendNote: String? = nil
    var addSubtasks: [String] = []
    /// 最后一公里高频字段：完成状态 / 今日安排 / 移清单 / 执行时段
    var markCompleted: Bool? = nil
    var todayPlanAction: Bool? = nil
    var targetListKeyword: String? = nil
    var plannedStart: Date? = nil
    var plannedEnd: Date? = nil

    var isEmpty: Bool {
        (newTitle?.isEmpty ?? true)
            && newDueDate == nil
            && !setImportant
            && !clearImportant
            && !setHighPriority
            && targetImportance == nil
            && targetUrgencyMode == nil
            && !enableReminder
            && !disableReminder
            && (appendNote?.isEmpty ?? true)
            && addSubtasks.isEmpty
            && markCompleted == nil
            && todayPlanAction == nil
            && (targetListKeyword?.isEmpty ?? true)
            && plannedStart == nil
    }
}

// MARK: - 任务原地语音操控计划

nonisolated enum TaskVoiceActionPlan: Equatable, Sendable {
    /// 明确字段改写（可直接落库并展示底部撤销条）
    case mutate(TaskVoiceMutation)
    /// 高损删除（绝不静默删，触发底锚定二次确认）
    case confirmDelete(taskID: UUID, title: String)
    /// 开放式求助（顺滑带入 Holo 自然对话，不搞生硬问卷）
    case openEndedConsult(question: String)
    /// 无法明确识别时提示用户换种说法或直接进对话
    case unclear(transcript: String)
}

// MARK: - 纯函数规划引擎

nonisolated enum TaskVoiceActionEngine {

    /// 解析用户对着某条锁定任务说的话，决定：明确改写 / 删除确认 / 开放式求助
    static func plan(
        transcript: String,
        target: TaskVoiceTargetSnapshot,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskVoiceActionPlan {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unclear(transcript: "") }

        // 1. 删除意图（高损操作优先拦截，必须二次确认）
        let deleteMarkers = ["删了", "删掉", "删除", "不要了", "取消这条", "去掉这条", "移除这条"]
        if deleteMarkers.contains(where: { trimmed.contains($0) }) {
            return .confirmDelete(taskID: target.id, title: target.title)
        }

        // 2. 开放式求助意图（先判断是否在问思路/怎么处理/怎么推进/拆解）
        let consultMarkers = [
            "怎么做", "怎么处理", "怎么办", "怎么推进", "怎么谈", "怎么开口",
            "帮我想想", "给点思路", "没思路", "没有思路", "有什么建议", "你怎么看",
            "你觉得", "帮我拆", "拆一下", "怎么准备", "该如何"
        ]
        if consultMarkers.contains(where: { trimmed.contains($0) }) {
            return .openEndedConsult(question: trimmed)
        }

        // 3. 明确字段改写（支持一句话同时改标题 + 日期 + 重要度 + 推送提醒 + 备注/子任务）
        var mutation = TaskVoiceMutation()

        // 3a. 改标题（「把标题改成……」「改名叫……」「标题改为……」「改成去4S店洗车」）
        if let renamed = extractNewTitle(from: trimmed) {
            mutation.newTitle = renamed
        }

        // 3b. 时间/日期解析（含相对顺延「推迟3天/延后一周」、周末/月底、具体星期、时间点）
        let (resolvedDate, hasExplicitTime) = resolveDueDateFromTranscript(
            trimmed,
            currentDueDate: target.dueDate,
            now: now,
            calendar: calendar
        )
        if let resolvedDate {
            mutation.newDueDate = resolvedDate
            mutation.newIsAllDay = !hasExplicitTime
        }

        // 3c. 四象限与轻重缓急两轴识别（优先匹配完整四象限表达，再匹配单轴重要/紧急）
        if let q = extractQuadrantClassification(from: trimmed) {
            mutation.targetImportance = q.importance
            mutation.targetUrgencyMode = q.urgencyMode
            mutation.targetQuadrantName = q.displayName
            if q.importance == .p1 && q.urgencyMode == .p1 {
                mutation.setHighPriority = true
            }
        } else {
            let downgradeMarkers = ["不重要", "取消重要", "取消高优", "降级", "普通就行", "不算重要"]
            let importantMarkers = ["非常重要", "很重要", "特别重要", "加急", "高优", "标为重要", "标重要", "重点", "紧急"]
            if downgradeMarkers.contains(where: { trimmed.contains($0) }) {
                mutation.clearImportant = true
            } else if importantMarkers.contains(where: { trimmed.contains($0) }) {
                mutation.setImportant = true
                mutation.setHighPriority = true
                let explicitlyDisable = trimmed.contains("不要提醒") || trimmed.contains("关掉提醒") || trimmed.contains("关闭提醒") || trimmed.contains("关推送")
                if !explicitlyDisable && !target.hasReminders {
                    mutation.enableReminder = true
                }
            }
            // 单轴紧急性识别
            if trimmed.contains("不急") || trimmed.contains("不紧急") || trimmed.contains("慢慢来") {
                mutation.targetUrgencyMode = .p3
            } else if trimmed.contains("很急") || trimmed.contains("挺急") || trimmed.contains("很紧急") || trimmed.contains("特别急") {
                mutation.targetUrgencyMode = .p1
            }
        }

        // 3d. 提醒 / 推送开关识别
        if trimmed.contains("关闭提醒") || trimmed.contains("关掉提醒") || trimmed.contains("取消提醒") || trimmed.contains("关闭推送") || trimmed.contains("关推送") || trimmed.contains("不要提醒") {
            mutation.disableReminder = true
            mutation.enableReminder = false
        } else if trimmed.contains("提醒") || trimmed.contains("推送") || trimmed.contains("通知我") || trimmed.contains("叫我") {
            mutation.enableReminder = true
            mutation.reminderOffsetMinutes = parseReminderOffsetMinutes(from: trimmed)
        }

        // 3e. 追加备注
        if let note = extractAppendNote(from: trimmed) {
            mutation.appendNote = note
        }

        // 3f. 新增子任务（例如「加一步带行驶证」「加个子任务买机油」）
        if let step = extractAddedSubtask(from: trimmed) {
            mutation.addSubtasks = [step]
        }

        // 3g. 标记完成 / 取消完成
        if trimmed.contains("取消完成") || trimmed.contains("标为未完成") || trimmed.contains("重新打开") {
            mutation.markCompleted = false
        } else if trimmed.contains("标记完成") || trimmed.contains("标为完成") || trimmed.contains("做完了") || trimmed.contains("已完成") || trimmed.contains("搞定了") {
            mutation.markCompleted = true
        }

        // 3h. 加入 / 移出今日安排
        if trimmed.contains("移出今日") || trimmed.contains("放下今日") || trimmed.contains("今天先不做") || trimmed.contains("今天不做") {
            mutation.todayPlanAction = false
        } else if trimmed.contains("加入今日") || trimmed.contains("放到今天做") || trimmed.contains("放进今日") || trimmed.contains("今天要做") {
            mutation.todayPlanAction = true
        }

        // 3i. 移到指定清单（「移到工作清单」「放到生活清单」）
        if let listKW = extractTargetListKeyword(from: trimmed) {
            mutation.targetListKeyword = listKW
        }

        // 3j. 安排执行时段（「明天下午2点到4点」「今天14点到16点做」）
        if let (pStart, pEnd) = extractPlannedRange(from: trimmed, baseDate: mutation.newDueDate ?? target.dueDate ?? now, now: now, calendar: calendar) {
            mutation.plannedStart = pStart
            mutation.plannedEnd = pEnd
        }

        if !mutation.isEmpty {
            return .mutate(mutation)
        }

        // 绝不把未命中的改写指令擅自踢去 HoloAI 对话页；留在原地浮层由用户微调或主动点「去对话聊」
        return .unclear(transcript: trimmed)
    }

    /// 计算最终提醒集合及是否命中了「全天任务默认 09:00 推送」边界规则
    static func computeReminderUpdate(
        mutation: TaskVoiceMutation,
        effectiveDueDate: Date?,
        effectiveIsAllDay: Bool,
        existingReminders: Set<TaskReminder>,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (reminders: Set<TaskReminder>?, usedDefaultNineAM: Bool, summary: String?) {
        if mutation.disableReminder {
            return ([], false, String(localized: "已关闭提醒"))
        }
        guard mutation.enableReminder else {
            return (nil, false, nil)
        }

        var next = existingReminders

        // 情况 A：任务有具体时间点（非全天）→ 使用相对提醒（默认提前 15 分钟，或用户指定的提前分钟数）
        if effectiveDueDate != nil && !effectiveIsAllDay {
            let offset = mutation.reminderOffsetMinutes ?? 15
            let reminder = TaskReminder(offsetMinutes: offset)
            next.insert(reminder)
            let label = offset == 0 ? String(localized: "准点提醒") : reminder.displayTitle
            return (next, false, label)
        }

        // 情况 B：任务为全天或无截止日 → 默认设为当天（无截止日则今天）09:00 绝对提醒
        let anchorDay = effectiveDueDate ?? now
        var comps = calendar.dateComponents([.year, .month, .day], from: anchorDay)
        comps.hour = 9
        comps.minute = 0
        comps.second = 0
        let nineAM = calendar.date(from: comps) ?? anchorDay
        let absoluteReminder = TaskReminder(triggerDate: nineAM)
        next.insert(absoluteReminder)

        let dayLabel: String
        if calendar.isDateInToday(nineAM) {
            dayLabel = String(localized: "今天 09:00")
        } else if calendar.isDateInTomorrow(nineAM) {
            dayLabel = String(localized: "明天 09:00")
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "M月d日 09:00"
            dayLabel = f.string(from: nineAM)
        }
        return (next, true, dayLabel)
    }

    // MARK: - 执行层（主线程落库 + 权限检查）

    @MainActor
    static func executeMutation(
        _ mutation: TaskVoiceMutation,
        on task: TodoTask,
        in repository: TodoRepository = .shared,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async throws -> HoloVoiceReceipt {
        let previousDueDate = task.dueDate
        let previousIsAllDay = task.isAllDay
        let snapshot = TaskUndoSnapshot(
            taskID: task.id,
            title: task.title,
            desc: task.desc,
            dueDate: task.dueDate,
            isAllDay: task.isAllDay,
            priority: task.taskPriority,
            importance: task.importance,
            urgencyMode: task.urgencyMode,
            reminders: Set(task.remindersArray),
            completed: task.completed,
            listID: task.list?.id,
            plannedStart: task.plannedStart,
            plannedEnd: task.plannedEnd
        )

        let effectiveDueDate = mutation.newDueDate ?? task.dueDate
        let effectiveIsAllDay = mutation.newIsAllDay ?? task.isAllDay

        let reminderCalc = computeReminderUpdate(
            mutation: mutation,
            effectiveDueDate: effectiveDueDate,
            effectiveIsAllDay: effectiveIsAllDay,
            existingReminders: Set(task.remindersArray),
            now: now,
            calendar: calendar
        )

        let mergedDesc: String? = {
            guard let append = mutation.appendNote, !append.isEmpty else { return nil }
            let existing = (task.desc ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return existing.isEmpty ? append : "\(existing)\n\(append)"
        }()

        let updatedPriority: TaskPriority? = {
            if mutation.clearImportant { return .medium }
            if mutation.setHighPriority { return .high }
            return nil
        }()
        let updatedImportance: TaskImportance? = {
            if let explicit = mutation.targetImportance { return explicit }
            if mutation.clearImportant { return .p2 }
            if mutation.setImportant { return .p1 }
            return nil
        }()

        var matchedListName: String? = nil
        var listUpdate: TodoRepository.TaskListUpdate? = nil
        if let listKW = mutation.targetListKeyword, !listKW.isEmpty {
            if let found = findList(named: listKW, in: repository) {
                listUpdate = .set(found)
                matchedListName = found.name
            }
        }

        let plannedUpdate: TodoRepository.TaskPlannedTimeUpdate? = {
            if let s = mutation.plannedStart, let e = mutation.plannedEnd, e > s {
                return .set(start: s, end: e)
            }
            return nil
        }()

        try repository.updateTask(
            task,
            title: mutation.newTitle,
            description: mergedDesc,
            priority: updatedPriority,
            importance: updatedImportance,
            urgencyMode: mutation.targetUrgencyMode,
            dueDate: mutation.newDueDate.map { .set($0) },
            isAllDay: mutation.newIsAllDay,
            list: listUpdate,
            reminders: reminderCalc.reminders,
            plannedTime: plannedUpdate
        )

        if let markCompleted = mutation.markCompleted, task.completed != markCompleted {
            _ = try? repository.toggleTaskCompletion(task)
        }

        if let todayAction = mutation.todayPlanAction {
            let scope = HoloTodayDayScope.current()
            let heads = KanbanTaskSection.currentTodayPlanHeadIDs(scope: scope)
            if todayAction {
                _ = try? await HoloTodayPlanService.shared.addTask(
                    taskID: task.id,
                    goal: .taskResult,
                    scope: scope,
                    expectedHeads: heads,
                    operationID: UUID().uuidString
                )
            }
        }

        var nextOrder = Int16(task.checkItems?.count ?? 0)
        for step in mutation.addSubtasks {
            _ = try? repository.addCheckItem(title: step, to: task, order: nextOrder)
            nextOrder += 1
        }

        // 检查系统通知权限（仅当本次开启了提醒时）
        var notificationDenied = false
        if mutation.enableReminder {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationDenied = (settings.authorizationStatus == .denied)
        }

        let summary = buildReceiptText(
            taskTitle: mutation.newTitle ?? task.title,
            previousDueDate: previousDueDate,
            previousIsAllDay: previousIsAllDay,
            matchedListName: matchedListName,
            mutation: mutation,
            reminderSummary: reminderCalc.summary,
            usedDefaultNineAM: reminderCalc.usedDefaultNineAM,
            notificationDenied: notificationDenied,
            calendar: calendar
        )

        return HoloVoiceReceipt(
            title: summary.title,
            subtitle: summary.subtitle,
            suggestsNotificationSettings: notificationDenied,
            undoAction: {
                try Self.undo(snapshot, in: repository)
            }
        )
    }

    @MainActor
    static func undo(_ snapshot: TaskUndoSnapshot, in repository: TodoRepository = .shared) throws {
        guard let task = repository.findTask(by: snapshot.taskID), !task.deletedFlag else { return }
        let dueUpdate: TodoRepository.TaskDueDateUpdate = snapshot.dueDate.map { .set($0) } ?? .clear
        let listUpdate: TodoRepository.TaskListUpdate = {
            if let listID = snapshot.listID,
               let list = findListByID(listID, in: repository) {
                return .set(list)
            }
            return .clear
        }()
        let plannedUpdate: TodoRepository.TaskPlannedTimeUpdate = {
            if let s = snapshot.plannedStart, let e = snapshot.plannedEnd, e > s {
                return .set(start: s, end: e)
            }
            return .clear
        }()
        try repository.updateTask(
            task,
            title: snapshot.title,
            description: snapshot.desc ?? "",
            priority: snapshot.priority,
            importance: snapshot.importance,
            urgencyMode: snapshot.urgencyMode,
            dueDate: dueUpdate,
            isAllDay: snapshot.isAllDay,
            list: listUpdate,
            reminders: snapshot.reminders,
            plannedTime: plannedUpdate
        )
        if task.completed != snapshot.completed {
            _ = try? repository.toggleTaskCompletion(task)
        }
    }

    @MainActor
    static func findList(named keyword: String, in repository: TodoRepository) -> TodoList? {
        // 已进回收站的清单不可选（删除清单后清单仍在库中等待恢复）
        let request = TodoList.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        guard let all = try? repository.context.fetch(request) else { return nil }
        return all.first(where: { $0.name == keyword })
            ?? all.first(where: { $0.name.localizedCaseInsensitiveContains(keyword) })
    }

    @MainActor
    private static func findListByID(_ id: UUID, in repository: TodoRepository) -> TodoList? {
        let request = TodoList.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", id as CVarArg)
        request.fetchLimit = 1
        return try? repository.context.fetch(request).first
    }

    // MARK: - 内部解析辅助

    private static func extractQuadrantClassification(
        from text: String
    ) -> (importance: TaskImportance, urgencyMode: TaskUrgencyMode, displayName: String)? {
        // 移回待确认
        if text.contains("移回待确认") || text.contains("放回待确认") || text.contains("取消分类") || text.contains("回到待确认") {
            return (.unknown, .unknown, TaskQuadrant.unclassified.displayTitle)
        }
        // 注意匹配顺序：含否定词「不重要…」必须先于「重要…」匹配，防止「不重要不紧急」被子串「重要不紧急」抢占
        // 第四象限：稍后再看（不重要不紧急）
        let laterMarkers = ["稍后再看", "不重要不紧急", "既不重要也不紧急", "不重要也不紧急", "不重要不急", "第四象限", "有空再说"]
        if laterMarkers.contains(where: { text.contains($0) }) {
            return (.p3, .p3, TaskQuadrant.reviewLater.displayTitle)
        }
        // 第三象限：集中处理（紧急不重要）
        let batchMarkers = ["集中处理", "紧急不重要", "不重要但紧急", "不重要紧急", "急但不重要", "第三象限"]
        if batchMarkers.contains(where: { text.contains($0) }) {
            return (.p3, .p1, TaskQuadrant.batchHandle.displayTitle)
        }
        // 第二象限：留出时间（重要不紧急）
        let scheduleMarkers = ["留出时间", "重要不紧急", "重要但不紧急", "重要不急", "重要但不急", "第二象限", "计划推进"]
        if scheduleMarkers.contains(where: { text.contains($0) }) {
            return (.p1, .p3, TaskQuadrant.scheduleTime.displayTitle)
        }
        // 第一象限：优先处理（重要且紧急）
        let doFirstMarkers = ["优先处理", "重要且紧急", "又重要又紧急", "重要又紧急", "重要紧急", "紧急重要", "紧急且重要", "第一象限", "马上处理"]
        if doFirstMarkers.contains(where: { text.contains($0) }) {
            return (.p1, .p1, TaskQuadrant.doFirst.displayTitle)
        }
        return nil
    }

    private static func extractNewTitle(from text: String) -> String? {
        let patterns = [
            "(?:把)?(?:标题|名字|名称|内容)(?:改|换)?(?:成|为|叫)[：:]?\\s*「?([^」，,。；;]{2,40})」?",
            "(?:改名|重命名)(?:成|为|叫)?[：:]?\\s*「?([^」，,。；;]{2,40})」?"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: text) {
                let title = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { return title }
            }
        }
        return nil
    }

    private static func resolveDueDateFromTranscript(
        _ text: String,
        currentDueDate: Date?,
        now: Date,
        calendar: Calendar
    ) -> (Date?, Bool) {
        // 1. 相对顺延（「推迟3天」「往后挪两天」「延后一周」）
        if let shifted = resolveRelativeShift(from: text, baseDate: currentDueDate ?? now, calendar: calendar) {
            if let (hour, minute) = extractExplicitTime(from: text) {
                var comps = calendar.dateComponents([.year, .month, .day], from: shifted)
                comps.hour = hour
                comps.minute = minute
                return (calendar.date(from: comps) ?? shifted, true)
            }
            return (calendar.startOfDay(for: shifted), false)
        }

        // 2. 周末 / 月底
        if text.contains("周末") {
            let todayStart = calendar.startOfDay(for: now)
            let weekday = calendar.component(.weekday, from: todayStart) // 7 = 周六
            var delta = 7 - weekday
            if delta <= 0 { delta += 7 }
            if let sat = calendar.date(byAdding: .day, value: delta, to: todayStart) {
                if let (hour, minute) = extractExplicitTime(from: text) {
                    var comps = calendar.dateComponents([.year, .month, .day], from: sat)
                    comps.hour = hour
                    comps.minute = minute
                    return (calendar.date(from: comps) ?? sat, true)
                }
                return (sat, false)
            }
        }
        if text.contains("月底") {
            if let monthInterval = calendar.dateInterval(of: .month, for: now),
               let lastDay = calendar.date(byAdding: .day, value: -1, to: monthInterval.end) {
                return (calendar.startOfDay(for: lastDay), false)
            }
        }

        // 3. 复用项目成熟的 NLDateParser / TaskPendingDefaults 逻辑
        let (parsed, hasTime) = TaskPendingDefaults.resolveDueDate(
            dueDateText: nil,
            originalInput: text
        )
        if let parsed {
            return (parsed, hasTime)
        }

        // 4. 星期表达（「改到周日」「移到下周五」等）
        let weekdayMap: [(String, Int)] = [
            ("周日", 1), ("星期日", 1), ("星期天", 1), ("礼拜天", 1), ("礼拜日", 1),
            ("周一", 2), ("星期一", 2), ("礼拜一", 2),
            ("周二", 3), ("星期二", 3), ("礼拜二", 3),
            ("周三", 4), ("星期三", 4), ("礼拜三", 4),
            ("周四", 5), ("星期四", 5), ("礼拜四", 5),
            ("周五", 6), ("星期五", 6), ("礼拜五", 6),
            ("周六", 7), ("星期六", 7), ("礼拜六", 7)
        ]

        for (token, targetWeekday) in weekdayMap {
            if text.contains(token) {
                let isNextWeek = text.contains("下\(token)")
                let todayStart = calendar.startOfDay(for: now)
                let currentWeekday = calendar.component(.weekday, from: todayStart)
                var delta = targetWeekday - currentWeekday
                if delta <= 0 { delta += 7 }
                if isNextWeek && delta < 7 { delta += 7 }
                guard let targetDay = calendar.date(byAdding: .day, value: delta, to: todayStart) else {
                    return (nil, false)
                }
                if let (hour, minute) = extractExplicitTime(from: text) {
                    var comps = calendar.dateComponents([.year, .month, .day], from: targetDay)
                    comps.hour = hour
                    comps.minute = minute
                    return (calendar.date(from: comps) ?? targetDay, true)
                }
                return (targetDay, false)
            }
        }
        return (nil, false)
    }

    private static func resolveRelativeShift(from text: String, baseDate: Date, calendar: Calendar) -> Date? {
        let dayPattern = "(?:推迟|延后|往后挪|顺延|延迟)\\s*([0-9一二两三四五六七八九十]+)\\s*天"
        if let regex = try? NSRegularExpression(pattern: dayPattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let r = Range(match.range(at: 1), in: text),
           let days = parseSimpleChineseOrArabicNumber(String(text[r])) {
            return calendar.date(byAdding: .day, value: days, to: baseDate)
        }
        let weekPattern = "(?:推迟|延后|往后挪|顺延|延迟)\\s*([0-9一二两三四]+)\\s*(?:个)?(?:周|星期)"
        if let regex = try? NSRegularExpression(pattern: weekPattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let r = Range(match.range(at: 1), in: text),
           let weeks = parseSimpleChineseOrArabicNumber(String(text[r])) {
            return calendar.date(byAdding: .day, value: weeks * 7, to: baseDate)
        }
        return nil
    }

    private static func extractExplicitTime(from text: String) -> (Int, Int)? {
        let pattern = "(上午|早上|下午|晚上|傍晚)?([0-9一二两三四五六七八九十]{1,3})[点时:：]([0-9半]{0,2})"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let hourRange = Range(match.range(at: 2), in: text) else {
            return nil
        }
        guard var hour = parseSimpleChineseOrArabicNumber(String(text[hourRange])) else { return nil }
        let period: String = {
            guard match.range(at: 1).location != NSNotFound,
                  let r = Range(match.range(at: 1), in: text) else { return "" }
            return String(text[r])
        }()
        if (period == "下午" || period == "晚上" || period == "傍晚") && hour < 12 {
            hour += 12
        }
        var minute = 0
        if match.range(at: 3).location != NSNotFound,
           let mRange = Range(match.range(at: 3), in: text) {
            let mStr = String(text[mRange])
            if mStr == "半" {
                minute = 30
            } else if let mVal = Int(mStr), (0..<60).contains(mVal) {
                minute = mVal
            }
        }
        guard (0..<24).contains(hour) else { return nil }
        return (hour, minute)
    }

    private static func parseReminderOffsetMinutes(from text: String) -> Int? {
        if text.contains("准点") || text.contains("到点") { return 0 }
        let hourPattern = "提前\\s*([0-9一二两三四五六七八九十]+)\\s*(?:个)?小时"
        if let regex = try? NSRegularExpression(pattern: hourPattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let r = Range(match.range(at: 1), in: text),
           let n = parseSimpleChineseOrArabicNumber(String(text[r])) {
            return n * 60
        }
        let minPattern = "提前\\s*([0-9一二两三四五六七八九十]+)\\s*分钟"
        if let regex = try? NSRegularExpression(pattern: minPattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let r = Range(match.range(at: 1), in: text),
           let n = parseSimpleChineseOrArabicNumber(String(text[r])) {
            return n
        }
        if text.contains("提前一天") || text.contains("提前1天") { return 1440 }
        return nil
    }

    private static func parseSimpleChineseOrArabicNumber(_ s: String) -> Int? {
        if let n = Int(s) { return n }
        let map: [String: Int] = [
            "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
            "十一": 11, "十二": 12, "十五": 15, "二十": 20, "三十": 30
        ]
        return map[s]
    }

    private static func extractAppendNote(from text: String) -> String? {
        let prefixes = ["备注一下", "加个备注", "补充备注", "备注：", "备注:"]
        for prefix in prefixes {
            if let range = text.range(of: prefix) {
                let content = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty { return content }
            }
        }
        return nil
    }

    private static func extractAddedSubtask(from text: String) -> String? {
        let prefixes = ["加一步", "加个子任务", "添加子任务", "增加一步"]
        for prefix in prefixes {
            if let range = text.range(of: prefix) {
                let content = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty { return content }
            }
        }
        return nil
    }

    private static func extractTargetListKeyword(from text: String) -> String? {
        let patterns = [
            "(?:移到|挪到|放到|放进|归到|改到)「?([^」，,。；;清单]{1,12})」?清单",
            "清单(?:改|换)(?:成|为)[：:]?\\s*「?([^」，,。；;]{1,12})」?"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: text) {
                let name = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { return name }
            }
        }
        return nil
    }

    private static func extractPlannedRange(
        from text: String,
        baseDate: Date,
        now: Date,
        calendar: Calendar
    ) -> (Date, Date)? {
        let pattern = "(上午|早上|下午|晚上)?([0-9一二两三四五六七八九十]{1,3})[点时:：]?([0-9半]{0,2})\\s*(?:到|至|-|~)\\s*(上午|早上|下午|晚上)?([0-9一二两三四五六七八九十]{1,3})[点时:：]?([0-9半]{0,2})"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let h1Range = Range(match.range(at: 2), in: text),
              let h2Range = Range(match.range(at: 5), in: text),
              var h1 = parseSimpleChineseOrArabicNumber(String(text[h1Range])),
              var h2 = parseSimpleChineseOrArabicNumber(String(text[h2Range])) else {
            return nil
        }
        let p1 = match.range(at: 1).location != NSNotFound ? String(text[Range(match.range(at: 1), in: text)!]) : ""
        let p2 = match.range(at: 4).location != NSNotFound ? String(text[Range(match.range(at: 4), in: text)!]) : p1
        if (p1 == "下午" || p1 == "晚上") && h1 < 12 { h1 += 12 }
        if (p2 == "下午" || p2 == "晚上") && h2 < 12 { h2 += 12 }
        let m1: Int = {
            guard match.range(at: 3).location != NSNotFound, let r = Range(match.range(at: 3), in: text) else { return 0 }
            let s = String(text[r]); return s == "半" ? 30 : (Int(s) ?? 0)
        }()
        let m2: Int = {
            guard match.range(at: 6).location != NSNotFound, let r = Range(match.range(at: 6), in: text) else { return 0 }
            let s = String(text[r]); return s == "半" ? 30 : (Int(s) ?? 0)
        }()
        var c1 = calendar.dateComponents([.year, .month, .day], from: baseDate)
        c1.hour = h1; c1.minute = m1; c1.second = 0
        var c2 = calendar.dateComponents([.year, .month, .day], from: baseDate)
        c2.hour = h2; c2.minute = m2; c2.second = 0
        guard let start = calendar.date(from: c1), let end = calendar.date(from: c2), end > start else {
            return nil
        }
        return (start, end)
    }

    private static func formatShortDate(_ date: Date?, isAllDay: Bool, calendar: Calendar) -> String {
        guard let date else { return String(localized: "无日期") }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = isAllDay ? "M月d日" : "M月d日 HH:mm"
        if isAllDay && calendar.isDateInToday(date) { return String(localized: "今天") }
        if isAllDay && calendar.isDateInTomorrow(date) { return String(localized: "明天") }
        return f.string(from: date)
    }

    private static func buildReceiptText(
        taskTitle: String,
        previousDueDate: Date?,
        previousIsAllDay: Bool,
        matchedListName: String?,
        mutation: TaskVoiceMutation,
        reminderSummary: String?,
        usedDefaultNineAM: Bool,
        notificationDenied: Bool,
        calendar: Calendar
    ) -> (title: String, subtitle: String?) {
        var parts: [String] = []
        if mutation.newTitle != nil {
            parts.append(String(localized: "已改名"))
        }
        if let newDate = mutation.newDueDate {
            let oldStr = formatShortDate(previousDueDate, isAllDay: previousIsAllDay, calendar: calendar)
            let newStr = formatShortDate(newDate, isAllDay: mutation.newIsAllDay ?? true, calendar: calendar)
            parts.append(String(localized: "\(oldStr) → \(newStr)"))
        }
        if let qName = mutation.targetQuadrantName {
            parts.append(String(localized: "归入「\(qName)」"))
        } else if mutation.clearImportant {
            parts.append(String(localized: "取消重要标记"))
        } else if mutation.setImportant {
            parts.append(String(localized: "标为重要"))
        }
        if mutation.targetQuadrantName == nil, let u = mutation.targetUrgencyMode {
            if u == .p1 { parts.append(String(localized: "标为紧急")) }
            else if u == .p3 { parts.append(String(localized: "标为不紧急")) }
        }
        if let completed = mutation.markCompleted {
            parts.append(completed ? String(localized: "已标记完成") : String(localized: "已重新打开"))
        }
        if let today = mutation.todayPlanAction {
            parts.append(today ? String(localized: "已加入今日安排") : String(localized: "已移出今日安排"))
        }
        if let listName = matchedListName {
            parts.append(String(localized: "移至「\(listName)」"))
        }
        if let pStart = mutation.plannedStart, let pEnd = mutation.plannedEnd {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            parts.append(String(localized: "时段 \(f.string(from: pStart))–\(f.string(from: pEnd))"))
        }
        if mutation.disableReminder {
            parts.append(String(localized: "关闭提醒"))
        } else if let reminderSummary {
            parts.append(String(localized: "开启 \(reminderSummary) 提醒"))
        }
        if !mutation.addSubtasks.isEmpty {
            parts.append(String(localized: "已添加步骤"))
        }
        if mutation.appendNote != nil {
            parts.append(String(localized: "已补充备注"))
        }

        let title = parts.isEmpty
            ? String(localized: "已更新「\(taskTitle)」")
            : String(localized: "「\(taskTitle)」\(parts.joined(separator: " · "))")

        let subtitle: String?
        if notificationDenied {
            subtitle = String(localized: "系统通知未开启，请前往「设置-通知」允许 Holo 推送")
        } else if usedDefaultNineAM, let reminderSummary {
            subtitle = String(localized: "原为全天任务，默认设为 \(reminderSummary) 推送")
        } else {
            subtitle = nil
        }

        return (title, subtitle)
    }
}

// MARK: - 任务领域插件实现（接入 HoloObjectVoiceFramework）

@MainActor
final class TaskObjectVoiceActionHandler: HoloObjectVoiceActionHandler {
    private let taskID: UUID
    private let repository: TodoRepository

    init(taskID: UUID, repository: TodoRepository = .shared) {
        self.taskID = taskID
        self.repository = repository
    }

    func currentDescriptor() -> HoloVoiceTargetDescriptor? {
        guard let task = repository.findTask(by: taskID) else { return nil }
        return HoloVoiceTargetDescriptor(
            kind: .task,
            entityID: task.id,
            title: task.title,
            subtitle: formatDueSubtitle(for: task)
        )
    }

    func handle(transcript: String) async throws -> HoloVoiceActionOutcome {
        guard let task = repository.findTask(by: taskID) else {
            return .unclear(message: String(localized: "该任务已不存在"), fallbackQuestion: transcript)
        }
        let target = TaskVoiceTargetSnapshot(
            id: task.id,
            title: task.title,
            desc: task.desc,
            dueDate: task.dueDate,
            isAllDay: task.isAllDay,
            isImportant: task.importance == .p1 || task.taskPriority == .high,
            hasReminders: !task.remindersArray.isEmpty
        )
        let plan = TaskVoiceActionEngine.plan(transcript: transcript, target: target)

        switch plan {
        case .confirmDelete(_, let title):
            let repo = repository
            let id = task.id
            return .needsConfirmation(
                title: String(localized: "确定要删除「\(title)」吗？"),
                message: String(localized: "删除属于高损操作，确认后将移入回收站。"),
                confirmTitle: String(localized: "确认删除"),
                isDestructive: true,
                onConfirm: {
                    if let current = repo.findTask(by: id) {
                        try repo.deleteTask(current)
                    }
                    return String(localized: "已删除「\(title)」")
                }
            )

        case .openEndedConsult(let question):
            if let ctx = makeConsultContext(question: question) {
                return .openConsult(ctx)
            }
            return .unclear(message: String(localized: "该任务已不存在"), fallbackQuestion: question)

        case .mutate(let mutation):
            // 黄灯拦截：提到的清单在本地找不到时，绝不静默忽略，停在浮层提示
            if let listKW = mutation.targetListKeyword,
               TaskVoiceActionEngine.findList(named: listKW, in: repository) == nil {
                return .unclear(
                    message: String(localized: "未找到名为「\(listKW)」的清单，请确认清单名或微调后再试"),
                    fallbackQuestion: transcript
                )
            }
            let receipt = try await TaskVoiceActionEngine.executeMutation(mutation, on: task, in: repository)
            return .applied(receipt)

        case .unclear:
            // 本地快速规则未命中时，原地调用 Holo AI 理解任意复杂口语，原地直接修改、绝不跳去 HoloAI
            if let aiPlan = await resolveWithInPlaceAI(transcript: transcript, target: target) {
                switch aiPlan {
                case .mutate(let mutation):
                    let receipt = try await TaskVoiceActionEngine.executeMutation(mutation, on: task, in: repository)
                    return .applied(receipt)
                case .confirmDelete(_, let title):
                    let repo = repository
                    let id = task.id
                    return .needsConfirmation(
                        title: String(localized: "确定要删除「\(title)」吗？"),
                        message: String(localized: "删除属于高损操作，确认后将移入回收站。"),
                        confirmTitle: String(localized: "确认删除"),
                        isDestructive: true,
                        onConfirm: {
                            if let current = repo.findTask(by: id) {
                                try repo.deleteTask(current)
                            }
                            return String(localized: "已删除「\(title)」")
                        }
                    )
                case .openEndedConsult(let question):
                    if let ctx = makeConsultContext(question: question) {
                        return .openConsult(ctx)
                    }
                case .unclear:
                    break
                }
            }
            return .unclear(
                message: String(localized: "没听清具体修改，可微调文字重试或点右侧去对话聊"),
                fallbackQuestion: transcript
            )
        }
    }

    /// 原地 AI 兜底解析：仅输出严格 JSON，用于理解本地规则覆盖不到的复杂口语
    private func resolveWithInPlaceAI(
        transcript: String,
        target: TaskVoiceTargetSnapshot
    ) async -> TaskVoiceActionPlan? {
        let nowStr: String = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "yyyy-MM-dd HH:mm EEEE"
            return f.string(from: Date())
        }()
        let systemPrompt = """
        你是 Holo 任务原地语音修改解析器。当前时间：\(nowStr)。
        只输出一个 JSON 对象，不要任何多余文字。格式：
        {"action":"mutate|delete|consult|unclear","title":null,"dueDate":"YYYY-MM-DD 或 YYYY-MM-DD HH:mm 或 null","quadrant":"doFirst|scheduleTime|batchHandle|reviewLater|unclassified|null","important":null,"enableReminder":null,"reminderOffsetMinutes":null,"appendNote":null,"addSubtasks":[]}
        四象限映射：doFirst=优先处理(重要且紧急), scheduleTime=留出时间(重要不紧急), batchHandle=集中处理(紧急不重要), reviewLater=稍后再看(不重要不紧急), unclassified=待确认。
        规则：用户只要在表达修改任务（改名、改日期、推迟、改四象限/轻重缓急、标重要/取消重要、开关提醒、补备注、加步骤）一律用 action="mutate"；删除用 "delete"；仅在用户明确询问思路/怎么办/如何推进时用 "consult"。
        """
        let userPrompt = "当前锁定任务：「\(target.title)」。用户语音：「\(transcript)」"
        guard let json = await HoloInPlaceVoiceAIResolver.requestStructuredJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt
        ) else {
            return nil
        }

        let action = (json["action"] as? String ?? "").lowercased()
        if action == "delete" {
            return .confirmDelete(taskID: target.id, title: target.title)
        }
        if action == "consult" {
            return .openEndedConsult(question: transcript)
        }
        guard action == "mutate" else { return nil }

        var mutation = TaskVoiceMutation()
        if let title = json["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            mutation.newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let dueText = json["dueDate"] as? String, !dueText.isEmpty {
            let (d, hasTime) = TaskPendingDefaults.resolveDueDate(dueDateText: dueText, originalInput: transcript)
            if let d {
                mutation.newDueDate = d
                mutation.newIsAllDay = !hasTime
            }
        }
        if let q = json["quadrant"] as? String {
            switch q {
            case "doFirst":
                mutation.targetImportance = .p1
                mutation.targetUrgencyMode = .p1
                mutation.targetQuadrantName = TaskQuadrant.doFirst.displayTitle
                mutation.setHighPriority = true
            case "scheduleTime":
                mutation.targetImportance = .p1
                mutation.targetUrgencyMode = .p3
                mutation.targetQuadrantName = TaskQuadrant.scheduleTime.displayTitle
            case "batchHandle":
                mutation.targetImportance = .p3
                mutation.targetUrgencyMode = .p1
                mutation.targetQuadrantName = TaskQuadrant.batchHandle.displayTitle
            case "reviewLater":
                mutation.targetImportance = .p3
                mutation.targetUrgencyMode = .p3
                mutation.targetQuadrantName = TaskQuadrant.reviewLater.displayTitle
            case "unclassified":
                mutation.targetImportance = .unknown
                mutation.targetUrgencyMode = .unknown
                mutation.targetQuadrantName = TaskQuadrant.unclassified.displayTitle
            default:
                break
            }
        }
        if let imp = json["important"] as? Bool, mutation.targetImportance == nil {
            if imp {
                mutation.setImportant = true
                mutation.setHighPriority = true
            } else {
                mutation.clearImportant = true
            }
        }
        if let rem = json["enableReminder"] as? Bool {
            if rem {
                mutation.enableReminder = true
                mutation.reminderOffsetMinutes = json["reminderOffsetMinutes"] as? Int
            } else {
                mutation.disableReminder = true
            }
        }
        if let note = json["appendNote"] as? String, !note.isEmpty {
            mutation.appendNote = note
        }
        if let steps = json["addSubtasks"] as? [String], !steps.isEmpty {
            mutation.addSubtasks = steps.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return mutation.isEmpty ? nil : .mutate(mutation)
    }

    func makeConsultContext(question: String) -> HoloConsultContext? {
        guard let task = repository.findTask(by: taskID) else { return nil }
        return HoloConsultContext(
            kind: .task,
            entityID: task.id,
            entityTitle: task.title,
            entityDetail: task.desc,
            entityMetaText: formatDueSubtitle(for: task),
            userQuestion: question
        )
    }

    private func formatDueSubtitle(for task: TodoTask) -> String {
        guard let due = task.dueDate else { return String(localized: "无截止日期") }
        let cal = Calendar.current
        if cal.isDateInToday(due) {
            return task.isAllDay ? String(localized: "今天 · 全天") : String(localized: "今天 \(Self.formatHHmm(due))")
        }
        if cal.isDateInTomorrow(due) {
            return task.isAllDay ? String(localized: "明天 · 全天") : String(localized: "明天 \(Self.formatHHmm(due))")
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = task.isAllDay ? "M月d日" : "M月d日 HH:mm"
        return f.string(from: due)
    }

    private static func formatHHmm(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}

// MARK: - 任务批量原地语音操控插件（支持对话页卡片底栏锁定一组任务，上限 20 条，强制黄灯勾选预览 + 一键整批安全撤销）

@MainActor
final class TaskBatchVoiceActionHandler: HoloObjectVoiceActionHandler {
    private let taskIDs: [UUID]
    private let groupLabel: String
    private let repository: TodoRepository

    init(taskIDs: [UUID], groupLabel: String, repository: TodoRepository = .shared) {
        self.taskIDs = Array(taskIDs.prefix(20))
        self.groupLabel = groupLabel
        self.repository = repository
    }

    private func liveTasks() -> [TodoTask] {
        taskIDs.compactMap { repository.findTask(by: $0) }.filter { !$0.deletedFlag }
    }

    func currentDescriptor() -> HoloVoiceTargetDescriptor? {
        let count = liveTasks().count
        guard count > 0 else { return nil }
        return HoloVoiceTargetDescriptor(
            kind: .task,
            entityID: taskIDs.first ?? UUID(),
            title: groupLabel,
            subtitle: String(localized: "共 \(count) 项")
        )
    }

    func handle(transcript: String) async throws -> HoloVoiceActionOutcome {
        let current = liveTasks()
        guard !current.isEmpty else {
            return .unclear(message: String(localized: "这组任务已不存在"), fallbackQuestion: transcript)
        }

        // 1. 若用户在组内明确点名了某 1 条任务（而非说「全部/都/这几条」），精准切回单条执行
        let isExplicitBatch = transcript.contains("全部") || transcript.contains("全都") || transcript.contains("都") || transcript.contains("这几") || transcript.contains("所有")
        if !isExplicitBatch,
           let matchedSingle = current.first(where: { !$0.title.isEmpty && transcript.contains($0.title) }) {
            let singleHandler = TaskObjectVoiceActionHandler(taskID: matchedSingle.id, repository: repository)
            return try await singleHandler.handle(transcript: transcript)
        }

        // 2. 用组内首条作为模板解析批量动作意图
        let sample = current[0]
        let sampleTarget = TaskVoiceTargetSnapshot(
            id: sample.id,
            title: sample.title,
            desc: sample.desc,
            dueDate: sample.dueDate,
            isAllDay: sample.isAllDay,
            isImportant: sample.importance == .p1 || sample.taskPriority == .high,
            hasReminders: !sample.remindersArray.isEmpty
        )
        let plan = TaskVoiceActionEngine.plan(transcript: transcript, target: sampleTarget)

        switch plan {
        case .confirmDelete:
            let ids = current.map(\.id)
            let repo = repository
            return .needsConfirmation(
                title: String(localized: "确定要批量删除这 \(ids.count) 项任务吗？"),
                message: String(localized: "删除属于高损操作，确认后将全部移入回收站。"),
                confirmTitle: String(localized: "确认删除 \(ids.count) 项"),
                isDestructive: true,
                onConfirm: {
                    var deleted = 0
                    for id in ids {
                        if let t = repo.findTask(by: id), !t.deletedFlag {
                            try repo.deleteTask(t)
                            deleted += 1
                        }
                    }
                    return String(localized: "已批量删除 \(deleted) 项任务")
                }
            )

        case .mutate(let mutation):
            if let listKW = mutation.targetListKeyword,
               TaskVoiceActionEngine.findList(named: listKW, in: repository) == nil {
                return .unclear(
                    message: String(localized: "未找到名为「\(listKW)」的清单，请确认后重试"),
                    fallbackQuestion: transcript
                )
            }
            // 批量改动强制走黄灯勾选预览（支持剔除不想改的那几项）
            let previewItems = current.map { task in
                HoloVoicePreviewItem(
                    id: task.id,
                    title: task.title,
                    detail: Self.previewSubtitle(for: task),
                    isSelected: true
                )
            }
            let repo = repository
            return .needsPreview(
                summary: String(localized: "将对以下选中的任务执行「\(transcript)」："),
                items: previewItems,
                confirmTitle: String(localized: "确认批量修改"),
                onConfirm: { selectedIDs in
                    var snapshots: [TaskUndoSnapshot] = []
                    for id in selectedIDs {
                        guard let t = repo.findTask(by: id), !t.deletedFlag else { continue }
                        let snap = TaskUndoSnapshot(
                            taskID: t.id,
                            title: t.title,
                            desc: t.desc,
                            dueDate: t.dueDate,
                            isAllDay: t.isAllDay,
                            priority: t.taskPriority,
                            importance: t.importance,
                            urgencyMode: t.urgencyMode,
                            reminders: Set(t.remindersArray),
                            completed: t.completed,
                            listID: t.list?.id,
                            plannedStart: t.plannedStart,
                            plannedEnd: t.plannedEnd
                        )
                        snapshots.append(snap)
                        _ = try await TaskVoiceActionEngine.executeMutation(mutation, on: t, in: repo)
                    }
                    return HoloVoiceReceipt(
                        title: String(localized: "已批量更新 \(snapshots.count) 项任务"),
                        subtitle: String(localized: "支持一键整批撤销"),
                        suggestsNotificationSettings: false,
                        undoAction: {
                            var restored = 0
                            for snap in snapshots {
                                if repo.findTask(by: snap.taskID)?.deletedFlag == false {
                                    try TaskVoiceActionEngine.undo(snap, in: repo)
                                    restored += 1
                                }
                            }
                            if restored < snapshots.count {
                                HoloToastCenter.shared.show(
                                    String(localized: "已撤销 \(restored) 项（\(snapshots.count - restored) 项已被删除）"),
                                    type: .info
                                )
                            }
                        }
                    )
                }
            )

        case .openEndedConsult(let question):
            if let ctx = makeConsultContext(question: question) {
                return .openConsult(ctx)
            }
            return .unclear(message: String(localized: "没听清批量调整指令，请换种说法"), fallbackQuestion: transcript)

        case .unclear:
            return .unclear(
                message: String(localized: "可以说「全部推到下周一」「全标为优先处理」或直接点名其中某一项"),
                fallbackQuestion: transcript
            )
        }
    }

    func makeConsultContext(question: String) -> HoloConsultContext? {
        let titles = liveTasks().prefix(5).map(\.title).joined(separator: "、")
        guard !titles.isEmpty else { return nil }
        return HoloConsultContext(
            kind: .task,
            entityID: taskIDs.first ?? UUID(),
            entityTitle: groupLabel,
            entityDetail: titles,
            entityMetaText: nil,
            userQuestion: question
        )
    }

    private static func previewSubtitle(for task: TodoTask) -> String {
        guard let due = task.dueDate else { return String(localized: "无截止日期") }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = task.isAllDay ? "M月d日" : "M月d日 HH:mm"
        return f.string(from: due)
    }
}
