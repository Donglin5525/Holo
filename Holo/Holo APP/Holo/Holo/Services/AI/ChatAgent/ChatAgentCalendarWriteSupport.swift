//
//  ChatAgentCalendarWriteSupport.swift
//  Holo
//
//  HoloAI 调整 / 取消日历事件的写支持（iOS + Mac 共享核心）。
//  唯一写入路径：改任务 → ScheduleSyncEngine 对账带动「Holo」日历里的镜像事件；本文件不直接写 EventKit。
//  为什么不直接改事件：同步引擎按「任务变 → 改事件；事件变 → 回流任务；双边变 → 新者胜」对账，
//  AI 直接改事件会落进「事件变」分支——已完成的任务不回流、稍后任务再变就按时间戳判胜负，两边会打架。
//
//  模型侧入口是 manage_tasks 的可选参数 target_task_id（取自 query_life_data domain="calendar" 的 holo_task_id）：
//    - update：按 ID 精确锁定任务，改标题 / 计划时间段；
//    - delete：按 ID 精确锁定，沿用红灯确认卡；确认后删任务（进回收站），引擎移除事件。
//  没带 target_task_id 的 update / delete 仍走通用任务链路，本文件只在两处补日历事实：
//    - 改到了镜像任务的标题 / 时间段 → 立即对账，回执如实写明日历事件是否真的改了；
//    - 任务里没找到、日历里有同名事件 → 如实返回「只读的日历事件」，不许假装成功。
//

import Foundation
import CoreData

@MainActor
enum ChatAgentCalendarWriteSupport {

    /// 一次 manage_tasks 调用与「日历精确锁定」的关系
    enum TargetedRequest {
        /// 已整条处理完（删除链路、目标或参数无效）
        case handled(ChatAgentToolExecutionOutput)
        /// 继续走通用任务更新链路，但用归一后的参数
        case continueUpdate(args: [String: Any], plan: TargetedUpdatePlan)
        /// 与日历精确锁定无关
        case notTargeted
    }

    struct TimeRange: Equatable, Sendable {
        let start: Date
        let end: Date
    }

    /// 按 ID 改镜像事件时要落到事件上的变化
    struct TargetedUpdatePlan: Equatable {
        let taskID: UUID
        let originalTitle: String
        /// 改后的标题；nil = 不改标题
        let newTitle: String?
        /// 改后的时间段；nil = 不改时间
        let newRange: TimeRange?
    }

    /// 改完任务后，镜像事件的实际落地结果
    enum CalendarEventOutcome: Equatable {
        /// 事件已按任务写好（或本来就与任务一致）
        case synced
        /// 事件已随任务删除而移除
        case removed
        /// 事件没改成 / 没移除：如实告诉用户，不能说已同步
        case failed
    }

    /// 日历事件改期的时间归一结果
    enum TimeChangeResolution: Equatable {
        /// 新时间段
        case range(TimeRange)
        /// 没有要改时间
        case unchanged
        /// 时间段不合法；附带给模型的原因
        case invalid(String)
    }

    /// 镜像任务的删除确认卡说明（比普通任务多一句：日历上的事件会一并移除）
    nonisolated static let mirroredDeletionConsequence = String(localized: "删除后 30 天内可在「设置 → 回收站」恢复；日历上的事件会一并移除。")

    // MARK: - 入口

    /// 模型带 target_task_id 时的归位：删除与无效目标在这里闭环，更新归一后交给通用任务链路
    static func resolveTargetedRequest(action: String, args: [String: Any]) async -> TargetedRequest {
        guard let rawID = (args["target_task_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawID.isEmpty,
              action == "update" || action == "delete" else {
            return .notTargeted
        }
        guard let taskID = UUID(uuidString: rawID) else {
            return .handled(boundaryOutput(
                action: action,
                status: "not_found",
                reason: "invalid_target_task_id",
                message: "target_task_id 不是有效的任务 ID。请重新调用 query_life_data(domain=\"calendar\") 查询日历事件，把返回的 holo_task_id 原样传入；不要自行编造 ID，也不要声称已修改。",
                userMessage: nil
            ))
        }
        guard let task = TodoRepository.shared.findTask(by: taskID) else {
            return .handled(boundaryOutput(
                action: action,
                status: "not_found",
                reason: "target_task_missing",
                message: "这个任务已经不存在（可能已被删除或已进回收站）。请如实告诉用户这条日程现在改不了，不要声称已修改或已取消。",
                userMessage: nil
            ))
        }
        // 已完成 / 归档的任务是历史记录：按 ID 精确锁定只对未完成的任务开放。
        // 日历同步开没开不在这里拦——同步没开时这就是一次普通的任务改期 / 删除，只是回执不提日历。
        guard !task.completed, !task.archived else {
            return .handled(notEditableOutput(action: action, editability: .taskClosed, title: task.title))
        }
        if action == "delete" {
            return .handled(await deleteTargetedTask(task, args: args))
        }
        return resolveTargetedUpdate(task: task, args: args)
    }

    /// 通用任务链路跑完后的日历补注：改到了镜像任务就回报事件是否真的改了；
    /// 没找到任务时，若日历里有同名事件，如实说明它是只读的
    static func annotated(
        action: String,
        args: [String: Any],
        plan: TargetedUpdatePlan?,
        output: ChatAgentToolExecutionOutput
    ) async -> ChatAgentToolExecutionOutput {
        if action == "update", output.didApplyWrite,
           let taskID = output.writtenAction?.linkedEntityId.flatMap(UUID.init(uuidString:)),
           let voiced = await annotatedWithCalendarEffect(taskID: taskID, args: args, plan: plan, output: output) {
            return voiced
        }
        if (action == "update" || action == "delete"), !output.didApplyWrite,
           output.dangerConfirm == nil, output.paperCard == nil,
           let bounded = await annotatedWithCalendarBoundary(action: action, args: args, output: output) {
            return bounded
        }
        return output
    }

    // MARK: - 按 ID 改时间 / 改标题

    /// 日历事件改期的时间归一（纯函数）。
    /// 两端都给 → 用两端；只给一端 → 沿用原时长；两端都没给但 due_date 带钟点 → 把它当作新的开始时刻、沿用原时长
    /// （模型习惯用 due_date 表达「改时间」，而日历事件对应的是计划时间段）。
    nonisolated static func resolveTimeChange(
        plannedStart: Date?,
        plannedEnd: Date?,
        dueDate: Date?,
        dueDateHasClock: Bool,
        currentRange: TimeRange?
    ) -> TimeChangeResolution {
        let duration: TimeInterval
        if let currentRange, currentRange.end > currentRange.start {
            duration = currentRange.end.timeIntervalSince(currentRange.start)
        } else {
            duration = 3600
        }
        if let start = plannedStart, let end = plannedEnd {
            return validated(TimeRange(start: start, end: end))
        }
        if let start = plannedStart {
            return validated(TimeRange(start: start, end: start.addingTimeInterval(duration)))
        }
        if let end = plannedEnd {
            return validated(TimeRange(start: end.addingTimeInterval(-duration), end: end))
        }
        if let dueDate, dueDateHasClock {
            return validated(TimeRange(start: dueDate, end: dueDate.addingTimeInterval(duration)))
        }
        return .unchanged
    }

    nonisolated private static func validated(_ range: TimeRange) -> TimeChangeResolution {
        guard TodoTask.isValidPlannedRange(range.start, range.end) else {
            return .invalid("新的时间段不合法：结束必须晚于开始，且开始与结束在同一天内（日历事件不能跨天）。请向用户确认具体时间后再试，不要声称已改。")
        }
        return .range(range)
    }

    /// manage_tasks update 能落到任务上的其余字段（日历事件只镜像标题与时间段）
    nonisolated private static let otherUpdateFieldKeys: Set<String> = [
        "due_date", "priority", "quadrant", "enable_reminder", "strong_reminder",
        "reminder_offsets_minutes", "reminder_times", "list_name", "tags", "notes",
    ]

    private static func resolveTargetedUpdate(task: TodoTask, args: [String: Any]) -> TargetedRequest {
        let action = "update"
        var dates: [String: Date] = [:]
        for key in ["planned_start", "planned_end", "due_date"] {
            guard let raw = (args[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { continue }
            // 这条链路带 ID 精确锁定，时间听不懂必须说，不能像通用链路那样静默跳过
            guard let date = ChatAgentLocalWriteAdapter.parseDateTimeString(raw) else {
                return .handled(boundaryOutput(
                    action: action,
                    status: "error",
                    reason: "unrecognized_time",
                    message: "没听懂时间「\(raw)」。请按用户原话换算成 YYYY-MM-DD HH:mm 后重试，或向用户确认具体时间；不要声称已改。",
                    userMessage: String(localized: "没听懂你说的时间，这次没有修改。")
                ))
            }
            dates[key] = date
        }

        let newRange: TimeRange?
        switch resolveTimeChange(
            plannedStart: dates["planned_start"],
            plannedEnd: dates["planned_end"],
            dueDate: dates["due_date"],
            dueDateHasClock: (args["due_date"] as? String)?.contains(":") == true,
            currentRange: task.plannedStart.flatMap { start in
                task.plannedEnd.map { TimeRange(start: start, end: $0) }
            }
        ) {
        case .range(let range):
            newRange = range
        case .unchanged:
            newRange = nil
        case .invalid(let message):
            return .handled(boundaryOutput(
                action: action,
                status: "error",
                reason: "invalid_time_range",
                message: message,
                userMessage: String(localized: "这个时间段不合理（结束需晚于开始，且在同一天内），这次没有修改。")
            ))
        }

        let requestedTitle = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let plan = TargetedUpdatePlan(
            taskID: task.id,
            originalTitle: task.title,
            newTitle: (requestedTitle?.isEmpty == false && requestedTitle != task.title) ? requestedTitle : nil,
            newRange: newRange
        )
        guard plan.newTitle != nil || plan.newRange != nil || !otherUpdateFieldKeys.isDisjoint(with: args.keys) else {
            return .handled(ChatAgentLocalWriteAdapter.needsClarification(
                action: action,
                message: "没有说要改成什么时间或什么标题，请先向用户确认。"
            ))
        }

        var effectiveArgs = args
        if let range = plan.newRange {
            // 通用链路只认「两端都给」的计划时间段，归一结果回填成机器可读的本地时间
            effectiveArgs["planned_start"] = ChatAgentCalendarQuery.Formatters.machineString(range.start)
            effectiveArgs["planned_end"] = ChatAgentCalendarQuery.Formatters.machineString(range.end)
        }
        return .continueUpdate(args: effectiveArgs, plan: plan)
    }

    // MARK: - 改完后的日历回报

    /// 对账结果 → 事件是否已反映任务（纯函数）：
    /// 写失败、或对账跑完映射基线仍与任务不一致（事件认领不到等），都算没改成
    nonisolated static func updateOutcome(
        result: ScheduleSyncEngine.ReconcileResult?,
        taskID: UUID,
        mirrorInSync: Bool
    ) -> CalendarEventOutcome {
        guard let result, !result.failed.contains(taskID), mirrorInSync else { return .failed }
        return .synced
    }

    nonisolated static func deleteOutcome(
        result: ScheduleSyncEngine.ReconcileResult?,
        taskID: UUID
    ) -> CalendarEventOutcome {
        guard let result else { return .failed }
        return result.failed.contains(taskID) ? .failed : .removed
    }

    private static func annotatedWithCalendarEffect(
        taskID: UUID,
        args: [String: Any],
        plan: TargetedUpdatePlan?,
        output: ChatAgentToolExecutionOutput
    ) async -> ChatAgentToolExecutionOutput? {
        guard var json = decoded(output.modelResultJSON),
              (json["status"] as? String) == "applied",
              let task = TodoRepository.shared.findTask(by: taskID),
              ScheduleSyncEngine.shared.mirrorStatus(forTask: task) == .mirrored else {
            return nil
        }
        // 只有改到会镜像到事件上的字段（标题 / 计划时间段）才提日历
        let touchesTitle = plan?.newTitle != nil || (plan == nil && args["title"] is String)
        let touchesTime = plan?.newRange != nil || (plan == nil && (json["planned_time_set"] as? Bool) == true)
        guard touchesTitle || touchesTime else { return nil }

        let outcome = updateOutcome(
            result: await ScheduleSyncEngine.shared.reconcileImmediately(),
            taskID: taskID,
            mirrorInSync: ScheduleSyncEngine.shared.isMirrorInSync(taskId: taskID)
        )
        let formatters = ChatAgentCalendarQuery.Formatters(calendar: .current, locale: .current)
        let receipt: String
        if let plan {
            receipt = targetedUpdateReceipt(plan, outcome: outcome, formatters: formatters)
        } else {
            receipt = (json["summary"] as? String ?? "")
                + genericUpdateCalendarNote(
                    title: task.title,
                    range: task.plannedStart.flatMap { start in task.plannedEnd.map { TimeRange(start: start, end: $0) } },
                    touchesTitle: touchesTitle,
                    touchesTime: touchesTime,
                    outcome: outcome,
                    formatters: formatters
                )
        }
        json["summary"] = receipt
        json["calendar_event"] = outcome == .synced ? "synced" : "failed"
        if outcome == .failed {
            json["message"] = "任务已改好，但日历上的事件没有同步成功——客户端已把这一点如实写进回执。不要说日历已同步，可以提醒用户打开系统日历确认。"
        }
        return replacingSummary(output, json: json, summary: receipt)
    }

    /// 按 ID 调整的回执：用户说的是「日历上的事件」，回执就按日历事件来说
    nonisolated static func targetedUpdateReceipt(
        _ plan: TargetedUpdatePlan,
        outcome: CalendarEventOutcome,
        formatters: ChatAgentCalendarQuery.Formatters
    ) -> String {
        let title = plan.newTitle ?? plan.originalTitle
        if outcome == .failed {
            return String(localized: "「\(title)」在 Holo 里已改好，但日历上的事件没能同步。可以打开系统日历确认，或稍后再试。")
        }
        let rangeText = plan.newRange.map { formatters.rangeText(start: $0.start, end: $0.end) }
        if let newTitle = plan.newTitle, let rangeText {
            return String(localized: "日历上的「\(plan.originalTitle)」已改名为「\(newTitle)」，并挪到 \(rangeText)。")
        }
        if let newTitle = plan.newTitle {
            return String(localized: "日历上的「\(plan.originalTitle)」已改名为「\(newTitle)」。")
        }
        if let rangeText {
            return String(localized: "日历上的「\(title)」已挪到 \(rangeText)。")
        }
        // 计划里既没改时间也没改标题：调用方不会拿这种计划来配音，兜底只报标题
        return title
    }

    /// 通用任务更新的回执后缀：任务改了，顺带说明镜像事件的下落
    nonisolated static func genericUpdateCalendarNote(
        title: String,
        range: TimeRange?,
        touchesTitle: Bool,
        touchesTime: Bool,
        outcome: CalendarEventOutcome,
        formatters: ChatAgentCalendarQuery.Formatters
    ) -> String {
        if outcome == .failed {
            return String(localized: "，但日历上的事件没能同步，请打开系统日历确认")
        }
        if touchesTime, let range {
            return String(localized: "，日历上的「\(title)」事件已同步到 \(formatters.rangeText(start: range.start, end: range.end))")
        }
        return touchesTitle
            ? String(localized: "，日历上的事件已同步改名")
            : String(localized: "，日历上的事件已同步")
    }

    // MARK: - 取消 / 删除

    /// 按 ID 删除：沿用红灯确认卡；任务是镜像事件时，确认卡与回执都把日历事件的下落说清楚
    private static func deleteTargetedTask(_ task: TodoTask, args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let action = "delete"
        let mirrored = isMirrored(task)
        // 删除必须先确认：首次一律弹红灯确认卡，confirmed 只认用户确认后的下一次调用
        guard (args["confirmed"] as? Bool) == true else {
            let danger = ChatAgentDangerConfirmPayload(
                actionKind: .deleteTask,
                kicker: mirrored
                    ? String(localized: "删除确认 · 任务与日历事件")
                    : "删除确认 · 任务",
                itemTitle: task.title,
                consequenceNote: deletionConsequence(mirrored: mirrored),
                entityId: task.id.uuidString
            )
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encode([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "red",
                    "action": action,
                    "persisted": false,
                    "card_rendered": true,
                    "message": mirrored
                        ? "已在下方展示删除确认卡（会连同日历上的事件一起移除），请简短引导用户在卡片上确认或取消，切勿声称已取消。"
                        : "已在下方展示任务删除确认卡，请简短引导用户在卡片上确认或取消，切勿声称已删除。",
                ]),
                dangerConfirm: danger
            )
        }

        let title = task.title
        let taskID = task.id
        let formatters = ChatAgentCalendarQuery.Formatters(calendar: .current, locale: .current)
        let detail = task.plannedStart.flatMap { start in
            task.plannedEnd.map { String(localized: "（\(formatters.rangeText(start: start, end: $0))）") }
        } ?? ""
        do {
            try TodoRepository.shared.deleteTask(task)
        } catch {
            return ChatAgentLocalWriteAdapter.errorOutput(action: action, message: error.localizedDescription)
        }
        guard mirrored else {
            return ChatAgentLocalWriteAdapter.applied(
                action: action,
                summary: String(localized: "已删除任务「\(title)」（30 天内可在回收站恢复）")
            )
        }
        let outcome = deleteOutcome(
            result: await ScheduleSyncEngine.shared.reconcileImmediately(),
            taskID: taskID
        )
        if outcome == .removed {
            return ChatAgentLocalWriteAdapter.applied(
                action: action,
                summary: String(localized: "已取消日历上的「\(title)」\(detail)，对应的任务一并删除，30 天内可在「设置 → 回收站」恢复。"),
                extra: ["calendar_event": "removed"]
            )
        }
        return ChatAgentLocalWriteAdapter.applied(
            action: action,
            summary: String(localized: "已删除任务「\(title)」，但日历上的事件没能移除，请打开系统日历确认。"),
            extra: ["calendar_event": "failed"]
        )
    }

    // MARK: - 通用删除链路的补注

    /// 通用任务删除前问一句：这个任务是否带生效中的日历镜像
    static func isMirrored(_ task: TodoTask) -> Bool {
        ScheduleSyncEngine.shared.mirrorStatus(forTask: task) == .mirrored
    }

    /// 删除确认卡的说明：镜像任务多一句「日历上的事件会一并移除」
    nonisolated static func deletionConsequence(mirrored: Bool) -> String {
        mirrored ? mirroredDeletionConsequence : "删除后 30 天内可在「设置 → 回收站」恢复。"
    }

    /// 通用任务删除后立即对账，回执后缀如实写明日历事件的移除结果（调用前须确认 isMirrored）
    static func deletedEventSuffix(taskID: UUID) async -> String {
        let outcome = deleteOutcome(
            result: await ScheduleSyncEngine.shared.reconcileImmediately(),
            taskID: taskID
        )
        return outcome == .removed
            ? String(localized: "，日历上的事件已一并移除")
            : String(localized: "，但日历上的事件没能移除，请打开系统日历确认")
    }

    // MARK: - 任务里没找到、日历里有同名事件

    private static func annotatedWithCalendarBoundary(
        action: String,
        args: [String: Any],
        output: ChatAgentToolExecutionOutput
    ) async -> ChatAgentToolExecutionOutput? {
        guard let json = decoded(output.modelResultJSON),
              let status = json["status"] as? String,
              status == "not_found" || status == "needs_clarification",
              json["reason"] == nil,
              json["matched_titles"] == nil,
              (json["matched_count"] as? Int ?? 0) == 0 else {
            return nil
        }
        // update 的 title 是「改成什么」，不能当查找词；delete 沿用通用链路的取词口径
        let keyword = (action == "delete" ? (args["target_keyword"] as? String) ?? (args["title"] as? String) : args["target_keyword"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !keyword.isEmpty, !hasPendingTaskMatch(keyword) else { return nil }

        let now = Date()
        let calendar = Calendar.current
        let fetch = await LiveChatAgentLifeDataProvider.shared.fetchCalendarEvents(
            windowStart: calendar.date(byAdding: .day, value: -31, to: now) ?? now,
            windowEnd: calendar.date(byAdding: .day, value: 92, to: now) ?? now
        )
        guard fetch.availability == .available else { return nil }
        let matched = ChatAgentCalendarQuery.orderedForRelevance(
            fetch.events.filter { ChatAgentCalendarQuery.matchesKeyword($0, keyword) },
            now: now
        )
        guard !matched.isEmpty else { return nil }
        let taskStates = ChatAgentCalendarTaskLookup.taskStates(for: matched.compactMap(\.holoTaskId))
        let assessed = matched.map { event in
            ChatAgentCalendarQuery.AssessedEvent(
                event: event,
                editability: ChatAgentCalendarAssessor.editability(
                    isHoloCalendar: event.isHoloCalendar,
                    holoTaskId: event.holoTaskId,
                    taskState: event.holoTaskId.flatMap { taskStates[$0] }
                )
            )
        }
        // 这条说明只会告诉用户「那些事件是只读的」：命中的事件里没有只读的，就不能这么说
        guard assessed.contains(where: { !$0.editability.isEditable }) else { return nil }
        return boundaryOutput(
            action: action,
            keyword: keyword,
            assessed: assessed,
            formatters: ChatAgentCalendarQuery.Formatters(calendar: calendar, locale: .current)
        )
    }

    /// 与 IntentRouter.searchTasks 的匹配面一致（未完成任务的标题 / 备注）：有任务能对上就不插手，交给原流程
    private static func hasPendingTaskMatch(_ keyword: String) -> Bool {
        TodoRepository.shared.loadActiveTasks()
        return TodoRepository.shared.activeTasks.contains { task in
            guard !task.deletedFlag, !task.completed else { return false }
            return task.title.localizedCaseInsensitiveContains(keyword)
                || (task.desc?.localizedCaseInsensitiveContains(keyword) ?? false)
        }
    }

    /// 模型想改 / 删，但 Holo 里只有日历上那条（只读的）同名事件：如实说做不到，并引导
    nonisolated static func boundaryOutput(
        action: String,
        keyword: String,
        assessed: [ChatAgentCalendarQuery.AssessedEvent],
        formatters: ChatAgentCalendarQuery.Formatters
    ) -> ChatAgentToolExecutionOutput {
        let readOnly = assessed.filter { !$0.editability.isEditable }
        let reasons = Array(Set(readOnly.map(\.editability.reasonCode))).sorted()
        let first = readOnly.first
        let userMessage = first.flatMap {
            $0.editability.userMessage(title: $0.event.title, calendarTitle: $0.event.calendarTitle)
        }
        var json: [String: Any] = [
            "status": "not_found",
            "reason": "calendar_read_only",
            "action": action,
            "persisted": false,
            "matched_count": 0,
            "keyword": keyword,
            "matched_calendar_events": readOnly.prefix(5).map { item in
                var entry: [String: Any] = [
                    "title": item.event.title,
                    "start": formatters.machine(item.event.start, allDay: item.event.isAllDay),
                    "end": formatters.machine(item.event.end, allDay: item.event.isAllDay),
                    "calendar": item.event.calendarTitle,
                    "editable": false,
                    "not_editable_reason": item.editability.reasonCode,
                ]
                if let location = item.event.location, !location.isEmpty { entry["location"] = location }
                return entry
            },
            "not_editable_reasons": reasons,
            "message": "Holo 的任务里没有「\(keyword)」，系统日历里有同名的日程，但它们 Holo 只能查看、不能修改、移动或取消。客户端已把说明直接展示给用户；你只需用一句自然的话补充引导用户去系统日历 App 处理，不要重复罗列细节，严禁声称已修改、已移动或已取消。",
        ]
        if let userMessage { json["user_message"] = userMessage }
        return ChatAgentToolExecutionOutput(modelResultJSON: encode(json))
    }

    /// 目标存在但这条链路不许改：如实返回原因，给用户的说明由客户端直接展示
    nonisolated static func notEditableOutput(
        action: String,
        editability: ChatAgentCalendarEditability,
        title: String,
        holoCalendarTitle: String
    ) -> ChatAgentToolExecutionOutput {
        var json: [String: Any] = [
            "status": "not_found",
            "reason": editability.reasonCode,
            "action": action,
            "persisted": false,
            "matched_count": 0,
            "message": "这条日历事件 Holo 不能改（原因：\(editability.reasonCode)）。客户端已把说明直接展示给用户；你只需用一句自然的话补充引导，严禁声称已修改、已移动或已取消。",
        ]
        if let userMessage = editability.userMessage(title: title, calendarTitle: holoCalendarTitle) {
            json["user_message"] = userMessage
        }
        return ChatAgentToolExecutionOutput(modelResultJSON: encode(json))
    }

    private static func notEditableOutput(
        action: String,
        editability: ChatAgentCalendarEditability,
        title: String
    ) -> ChatAgentToolExecutionOutput {
        notEditableOutput(
            action: action,
            editability: editability,
            title: title,
            holoCalendarTitle: ScheduleSyncEngine.holoCalendarTitle
        )
    }

    // MARK: - 通用的小输出

    nonisolated static func boundaryOutput(
        action: String,
        status: String,
        reason: String,
        message: String,
        userMessage: String?
    ) -> ChatAgentToolExecutionOutput {
        var json: [String: Any] = [
            "status": status,
            "reason": reason,
            "action": action,
            "persisted": false,
            "matched_count": 0,
            "message": message,
        ]
        if let userMessage { json["user_message"] = userMessage }
        return ChatAgentToolExecutionOutput(modelResultJSON: encode(json))
    }

    // MARK: - JSON 与回执改写

    nonisolated static func decoded(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    nonisolated static func encode(_ dict: [String: Any]) -> String {
        ChatAgentLocalWriteAdapter.encodeJSON(dict)
    }

    /// 换掉回给模型的 JSON 与给用户看的回执摘要，卡片等其余部分原样保留
    nonisolated static func replacingSummary(
        _ output: ChatAgentToolExecutionOutput,
        json: [String: Any],
        summary: String
    ) -> ChatAgentToolExecutionOutput {
        let written = output.writtenAction.map {
            ChatAgentWrittenAction(
                intentRawValue: $0.intentRawValue,
                summaryText: summary,
                renderData: $0.renderData,
                linkedEntityType: $0.linkedEntityType,
                linkedEntityId: $0.linkedEntityId
            )
        }
        return ChatAgentToolExecutionOutput(
            modelResultJSON: encode(json),
            paperCard: output.paperCard,
            writtenAction: written,
            focusCard: output.focusCard,
            actionReceipt: output.actionReceipt,
            dangerConfirm: output.dangerConfirm,
            deepAnalysisRequest: output.deepAnalysisRequest,
            receiptContextUpdate: output.receiptContextUpdate,
            stepDetail: output.stepDetail,
            dataSource: output.dataSource,
            recalledMemories: output.recalledMemories,
            isError: output.isError,
            didApplyWrite: output.didApplyWrite
        )
    }
}
