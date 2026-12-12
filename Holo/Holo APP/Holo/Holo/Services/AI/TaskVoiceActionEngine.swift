//
//  TaskVoiceActionEngine.swift
//  Holo
//
//  任务原地语音操控核心引擎（对象锁定 + 组合字段改写 + 推送边界兜底 + 无损撤销 + 开放式求助分流）
//  纯函数规划层与执行层解耦，便于完整单元测试覆盖。
//

import Foundation
import Combine
import UserNotifications

// MARK: - 开放式求助上下文（任务 → 自然对话 → 一键写回）

struct TaskConsultContext: Equatable, Sendable {
    let taskID: UUID
    let taskTitle: String
    let taskDescription: String?
    let dueDateText: String?
    let userQuestion: String
}

// MARK: - 无损撤销快照

struct TaskUndoSnapshot: Equatable, Sendable {
    let taskID: UUID
    let title: String
    let desc: String?
    let dueDate: Date?
    let isAllDay: Bool
    let priority: TaskPriority
    let importance: TaskImportance
    let reminders: Set<TaskReminder>
}

// MARK: - 语音解析输入快照（解耦 CoreData）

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
    var newDueDate: Date? = nil
    /// 仅当 newDueDate 非 nil 时生效
    var newIsAllDay: Bool? = nil
    var setImportant: Bool = false
    var setHighPriority: Bool = false
    var enableReminder: Bool = false
    /// 提前 N 分钟提醒（nil 表示默认：带时间按提前 15 分钟，全天/无日期按当天 09:00）
    var reminderOffsetMinutes: Int? = nil
    var disableReminder: Bool = false
    var appendNote: String? = nil
    var addSubtasks: [String] = []

    var isEmpty: Bool {
        newDueDate == nil
            && !setImportant
            && !setHighPriority
            && !enableReminder
            && !disableReminder
            && (appendNote?.isEmpty ?? true)
            && addSubtasks.isEmpty
    }
}

// MARK: - 原地语音操控计划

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

// MARK: - 回执数据

struct TaskVoiceReceipt: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let undoSnapshot: TaskUndoSnapshot?
    let suggestsNotificationSettings: Bool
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

        // 3. 明确字段改写（支持一句话同时改日期 + 重要度 + 推送提醒 + 备注/子任务）
        var mutation = TaskVoiceMutation()

        // 3a. 时间/日期解析（复用 TaskPendingDefaults.resolveDueDate）
        let (resolvedDate, hasExplicitTime) = resolveDueDateFromTranscript(
            trimmed,
            now: now,
            calendar: calendar
        )
        if let resolvedDate {
            mutation.newDueDate = resolvedDate
            mutation.newIsAllDay = !hasExplicitTime
        }

        // 3b. 重要度 / 优先级识别
        let importantMarkers = ["非常重要", "很重要", "特别重要", "加急", "高优", "标为重要", "标重要", "重点", "紧急"]
        if importantMarkers.contains(where: { trimmed.contains($0) }) {
            mutation.setImportant = true
            mutation.setHighPriority = true
            // 东林场景 2：说「非常重要」但没说关提醒时，若原任务没提醒也顺带开启提醒（说「不要提醒」除外）
            let explicitlyDisable = trimmed.contains("不要提醒") || trimmed.contains("关掉提醒") || trimmed.contains("关闭提醒") || trimmed.contains("关推送")
            if !explicitlyDisable && !target.hasReminders {
                mutation.enableReminder = true
            }
        }

        // 3c. 提醒 / 推送开关识别
        if trimmed.contains("关闭提醒") || trimmed.contains("关掉提醒") || trimmed.contains("取消提醒") || trimmed.contains("关闭推送") || trimmed.contains("关推送") {
            mutation.disableReminder = true
            mutation.enableReminder = false
        } else if trimmed.contains("提醒") || trimmed.contains("推送") || trimmed.contains("通知我") || trimmed.contains("叫我") {
            mutation.enableReminder = true
            mutation.reminderOffsetMinutes = parseReminderOffsetMinutes(from: trimmed)
        }

        // 3d. 追加备注
        if let note = extractAppendNote(from: trimmed) {
            mutation.appendNote = note
        }

        // 3e. 新增子任务（例如「加一步带行驶证」「加个子任务买机油」）
        if let step = extractAddedSubtask(from: trimmed) {
            mutation.addSubtasks = [step]
        }

        if !mutation.isEmpty {
            return .mutate(mutation)
        }

        // 兜底：若是一句较长的自然叙述（>= 10 字），大概率是在聊背景或求助，顺滑转自然对话；太短则提示 unclear
        if trimmed.count >= 10 {
            return .openEndedConsult(question: trimmed)
        }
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
    ) async throws -> TaskVoiceReceipt {
        let snapshot = TaskUndoSnapshot(
            taskID: task.id,
            title: task.title,
            desc: task.desc,
            dueDate: task.dueDate,
            isAllDay: task.isAllDay,
            priority: task.taskPriority,
            importance: task.importance,
            reminders: Set(task.remindersArray)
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

        try repository.updateTask(
            task,
            description: mergedDesc,
            priority: mutation.setHighPriority ? .high : nil,
            importance: mutation.setImportant ? .p1 : nil,
            dueDate: mutation.newDueDate.map { .set($0) },
            isAllDay: mutation.newIsAllDay,
            reminders: reminderCalc.reminders
        )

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
            taskTitle: task.title,
            mutation: mutation,
            reminderSummary: reminderCalc.summary,
            usedDefaultNineAM: reminderCalc.usedDefaultNineAM,
            notificationDenied: notificationDenied,
            calendar: calendar
        )

        return TaskVoiceReceipt(
            title: summary.title,
            subtitle: summary.subtitle,
            undoSnapshot: snapshot,
            suggestsNotificationSettings: notificationDenied
        )
    }

    @MainActor
    static func undo(_ snapshot: TaskUndoSnapshot, in repository: TodoRepository = .shared) throws {
        guard let task = repository.findTask(by: snapshot.taskID) else { return }
        let dueUpdate: TodoRepository.TaskDueDateUpdate = snapshot.dueDate.map { .set($0) } ?? .clear
        try repository.updateTask(
            task,
            title: snapshot.title,
            description: snapshot.desc ?? "",
            priority: snapshot.priority,
            importance: snapshot.importance,
            dueDate: dueUpdate,
            isAllDay: snapshot.isAllDay,
            reminders: snapshot.reminders
        )
    }

    // MARK: - 内部解析辅助

    private static func resolveDueDateFromTranscript(
        _ text: String,
        now: Date,
        calendar: Calendar
    ) -> (Date?, Bool) {
        // 复用项目成熟的 NLDateParser / TaskPendingDefaults 逻辑
        let (parsed, hasTime) = TaskPendingDefaults.resolveDueDate(
            dueDateText: nil,
            originalInput: text
        )
        if let parsed {
            return (parsed, hasTime)
        }

        // 补充常见星期表达（「改到周日」「移到下周五」等）兜底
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

    private static func buildReceiptText(
        taskTitle: String,
        mutation: TaskVoiceMutation,
        reminderSummary: String?,
        usedDefaultNineAM: Bool,
        notificationDenied: Bool,
        calendar: Calendar
    ) -> (title: String, subtitle: String?) {
        var parts: [String] = []
        if let newDate = mutation.newDueDate {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = (mutation.newIsAllDay == false) ? "M月d日 HH:mm" : "M月d日"
            let dateStr: String
            if calendar.isDateInToday(newDate) && mutation.newIsAllDay != false {
                dateStr = String(localized: "今天")
            } else if calendar.isDateInTomorrow(newDate) && mutation.newIsAllDay != false {
                dateStr = String(localized: "明天")
            } else {
                dateStr = f.string(from: newDate)
            }
            parts.append(String(localized: "改到 \(dateStr)"))
        }
        if mutation.setImportant {
            parts.append(String(localized: "标为重要"))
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
            : String(localized: "已将「\(taskTitle)」\(parts.joined(separator: " · "))")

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

// MARK: - 全局回执状态中心（底部轻量撤销条，避免破坏 ToastPassthroughWindow 全穿透契约）

@MainActor
final class TaskVoiceActionCenter: ObservableObject {
    static let shared = TaskVoiceActionCenter()

    @Published var activeReceipt: TaskVoiceReceipt? = nil
    private var dismissTask: Task<Void, Never>? = nil

    private init() {}

    func show(_ receipt: TaskVoiceReceipt, duration: TimeInterval = 4.5) {
        dismissTask?.cancel()
        activeReceipt = receipt
        HapticManager.success()

        let receiptID = receipt.id
        dismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, activeReceipt?.id == receiptID else { return }
            activeReceipt = nil
        }
    }

    func undoCurrent() {
        guard let receipt = activeReceipt, let snapshot = receipt.undoSnapshot else { return }
        dismissTask?.cancel()
        activeReceipt = nil
        do {
            try TaskVoiceActionEngine.undo(snapshot)
            HoloToastCenter.shared.show(String(localized: "已撤销刚才的修改"), type: .info)
        } catch {
            HoloToastCenter.shared.show(String(localized: "撤销失败，请手动调整"), type: .error)
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        activeReceipt = nil
    }
}
