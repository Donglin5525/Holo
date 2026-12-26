//
//  ChatAgentCalendarSupport.swift
//  Holo
//
//  HoloAI × 系统日历（iOS + Mac 共享核心）——「看得见、分得清」。
//  用户眼里的「日历事件」有两种：
//    - 镜像事件：带计划时间段的 Holo 任务同步到「Holo」专属日历的那条事件（ScheduleSyncEngine 双向镜像）；
//    - 外部事件：用户其他日历（iCloud / Google / Exchange…）里的事件。
//  本文件只读：
//    1. 事件快照与生产读取（勾选的日历 ∪ Holo 专属日历）；
//    2. 可改性判定（纯函数）：只有镜像事件可改，其余一律只读并说明原因；
//    3. query_life_data(domain="calendar") 的结果组装（给模型的 JSON + 给用户的纸面卡）。
//  写侧（改 / 取消镜像事件）在 ChatAgentCalendarWriteSupport：一律改任务，由同步引擎带动事件。
//

import Foundation
import CoreData

// MARK: - 只读快照

nonisolated struct ChatAgentCalendarEventSnapshot: Sendable, Equatable, Identifiable {
    /// eventIdentifier + 开始时刻（重复日程的多场各自唯一）
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarTitle: String
    let location: String?
    /// 是否在 Holo 专属日历里
    let isHoloCalendar: Bool
    /// 镜像事件对应的任务 ID（事件 url 里埋的 holo-task://<uuid>）；外部事件为 nil
    let holoTaskId: UUID?
}

/// 日历接入状态
nonisolated enum ChatAgentCalendarAvailability: Sendable, Equatable {
    case available
    /// 设置里没开日历
    case disabled
    /// 没授权，或授权被收回
    case unauthorized
}

nonisolated struct ChatAgentCalendarFetchResult: Sendable, Equatable {
    let availability: ChatAgentCalendarAvailability
    let events: [ChatAgentCalendarEventSnapshot]
}

/// 镜像事件对应任务的当前状态
nonisolated struct ChatAgentCalendarTaskState: Sendable, Equatable {
    /// 未完成、未归档
    let isPending: Bool
    let mirrorStatus: ScheduleSyncEngine.TaskMirrorStatus
}

// MARK: - 生产读取

extension LiveChatAgentLifeDataProvider {
    func fetchCalendarEvents(windowStart: Date, windowEnd: Date) async -> ChatAgentCalendarFetchResult {
        let store = await ScheduleStore.shared
        switch await store.accessState {
        case .disabled:
            return ChatAgentCalendarFetchResult(availability: .disabled, events: [])
        case .unauthorized:
            return ChatAgentCalendarFetchResult(availability: .unauthorized, events: [])
        case .available:
            break
        }
        let holoCalendarIDs = await store.holoCalendarIdentifiers()
        let items = await store.fetchEventsIncludingHoloCalendar(from: windowStart, to: windowEnd)
        return ChatAgentCalendarFetchResult(
            availability: .available,
            events: items.map { item in
                ChatAgentCalendarEventSnapshot(
                    id: item.id,
                    title: item.title,
                    start: item.startDate,
                    end: item.endDate,
                    isAllDay: item.isAllDay,
                    calendarTitle: item.calendarTitle,
                    location: item.location,
                    isHoloCalendar: holoCalendarIDs.contains(item.calendarIdentifier),
                    holoTaskId: item.holoTaskId
                )
            }
        )
    }
}

// MARK: - 任务与镜像状态查库（主线程）

/// 一批任务的日历镜像上下文（值拷贝，离开主线程后仍可用）
nonisolated struct ChatAgentCalendarMirrorContext: Sendable, Equatable {
    let syncReady: Bool
    /// 任务 ID → 映射状态（active / disconnected）；从没有过映射的任务不在表里
    let mirrorStates: [UUID: String]

    /// 只对带计划时间段、未进回收站的任务有意义（调用方已保证）
    func isMirrored(taskID: UUID, isCompleted: Bool, isRemoved: Bool) -> Bool {
        ScheduleSyncEngine.mirrorStatus(
            hasPlannedRange: true,
            isRemoved: isRemoved,
            isCompleted: isCompleted,
            mirrorState: mirrorStates[taskID],
            syncReady: syncReady
        ) == .mirrored
    }
}

@MainActor
enum ChatAgentCalendarTaskLookup {

    /// 映射表一次取齐（行数 = 有过镜像的任务数，很小）
    static func mirrorContext() -> ChatAgentCalendarMirrorContext {
        let request = NSFetchRequest<TaskScheduleMirror>(entityName: "TaskScheduleMirror")
        let mirrors = (try? CoreDataStack.shared.viewContext.fetch(request)) ?? []
        var states: [UUID: String] = [:]
        for mirror in mirrors where states[mirror.taskId] == nil {
            states[mirror.taskId] = mirror.state
        }
        return ChatAgentCalendarMirrorContext(
            syncReady: ScheduleSyncEngine.shared.isReady,
            mirrorStates: states
        )
    }

    /// 镜像事件对应任务的当前状态；找不到的任务不在表里
    static func taskStates(for holoTaskIds: [UUID]) -> [UUID: ChatAgentCalendarTaskState] {
        let context = mirrorContext()
        var result: [UUID: ChatAgentCalendarTaskState] = [:]
        for taskID in Set(holoTaskIds) {
            guard let task = TodoRepository.shared.findTask(by: taskID) else { continue }
            result[taskID] = ChatAgentCalendarTaskState(
                isPending: !task.completed && !task.archived,
                mirrorStatus: ScheduleSyncEngine.mirrorStatus(
                    hasPlannedRange: task.hasPlannedTimeRange,
                    isRemoved: task.deletedFlag || task.deletedAt != nil || task.archived,
                    isCompleted: task.completed,
                    mirrorState: context.mirrorStates[taskID],
                    syncReady: context.syncReady
                )
            )
        }
        return result
    }
}

// MARK: - 可改性判定（纯函数）

    /// 一条日历事件的归属与可改性
nonisolated enum ChatAgentCalendarEditability: Equatable, Sendable {
    /// 镜像事件：由未完成的 Holo 任务同步而来，改任务即改事件
    case editable
    /// 外部日历（iCloud / Google / Exchange…）里的事件
    case external
    /// 在 Holo 日历里但不是任务镜像（用户在日历 App 里手动建的），或镜像事件被移出了 Holo 日历
    case notTaskMirror
    /// 镜像对应的任务已不存在
    case taskMissing
    /// 镜像对应的任务已完成 / 归档，作为历史记录保留
    case taskClosed
    /// 任务写入日历未开启 / 日历未就绪：改任务不会带动事件
    case syncOff
    /// 镜像当前没有与任务保持同步（例如之前在日历里删过事件）
    case notMirrored

    var isEditable: Bool { self == .editable }

    /// 给模型的原因码
    var reasonCode: String {
        switch self {
        case .editable: return "editable"
        case .external: return "external_calendar"
        case .notTaskMirror: return "not_task_mirror"
        case .taskMissing: return "task_missing"
        case .taskClosed: return "task_closed"
        case .syncOff: return "sync_off"
        case .notMirrored: return "not_mirrored"
        }
    }

    /// 给用户的说明：做不到的原因，以及该去哪里处理（可改的事件没有说明）
    func userMessage(title: String, calendarTitle: String) -> String? {
        switch self {
        case .editable:
            return nil
        case .external:
            return String(localized: "「\(title)」在你的「\(calendarTitle)」日历里，Holo 目前只能查看、不能替你修改或取消，可以到系统日历 App 里调整。")
        case .notTaskMirror:
            return String(localized: "「\(title)」不是由 Holo 任务同步生成的，Holo 暂不支持调整，可以在系统日历 App 里修改。")
        case .taskMissing:
            return String(localized: "「\(title)」对应的 Holo 任务已经不存在，Holo 暂不支持调整这条事件，可以在系统日历 App 里修改。")
        case .taskClosed:
            return String(localized: "「\(title)」对应的任务已经完成，作为历史记录保留，Holo 暂不支持修改。")
        case .syncOff:
            return String(localized: "「\(title)」对应的任务当前没有同步到日历（「任务同步到日历」没有开启），Holo 改任务不会带动这条事件；可以在「设置 → 日历」里开启后再试。")
        case .notMirrored:
            return String(localized: "「\(title)」与对应的任务已经不再同步（比如之前在日历里改动过），Holo 暂不支持调整，可以在系统日历 App 里修改。")
        }
    }
}

nonisolated enum ChatAgentCalendarAssessor {

    /// 判定一条事件的归属与可改性。
    /// 认领依据与同步引擎一致：事件 url 里埋的任务 ID；不在 Holo 日历里的镜像事件引擎已不再跟踪，同样只读。
    static func editability(
        isHoloCalendar: Bool,
        holoTaskId: UUID?,
        taskState: ChatAgentCalendarTaskState?
    ) -> ChatAgentCalendarEditability {
        guard holoTaskId != nil else {
            return isHoloCalendar ? .notTaskMirror : .external
        }
        guard isHoloCalendar else { return .notTaskMirror }
        guard let taskState else { return .taskMissing }
        guard taskState.isPending else { return .taskClosed }
        switch taskState.mirrorStatus {
        case .syncOff: return .syncOff
        case .notMirrored: return .notMirrored
        case .mirrored: return .editable
        }
    }
}

// MARK: - query_life_data(domain="calendar")

nonisolated enum ChatAgentCalendarQuery {

    /// 一次日历查询的全部输入（值类型，查库已在主线程完成）
    struct Request: Sendable {
        var availability: ChatAgentCalendarAvailability
        var events: [ChatAgentCalendarEventSnapshot]
        /// 镜像事件对应的任务状态，按任务 ID
        var taskStates: [UUID: ChatAgentCalendarTaskState]
        var timeScope: String
        var scopeLabel: String
        var keyword: String?
        /// 实际读取的时间范围
        var windowStart: Date
        var windowEnd: Date
        var now: Date
    }

    struct AssessedEvent: Equatable, Sendable {
        let event: ChatAgentCalendarEventSnapshot
        let editability: ChatAgentCalendarEditability
    }

    /// 给模型的事件条数上限（完整日历可能有成百上千条）
    static let maxEventsForModel = 30
    static let maxEventsForCard = 12

    static func execute(
        _ request: Request,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> ChatAgentToolExecutionOutput {
        switch request.availability {
        case .disabled, .unauthorized:
            return ChatAgentToolExecutionOutput(modelResultJSON: encode([
                "status": "calendar_unavailable",
                "domain": "calendar",
                "reason": request.availability == .disabled ? "calendar_disabled" : "calendar_unauthorized",
                "card_rendered": false,
                "total_count": 0,
                "message": request.availability == .disabled
                    ? "系统日历没有接入 Holo（设置里的「日历」开关未开启），当前看不到任何日历事件。如实告诉用户现在读不到系统日历，引导到「设置 → 日历」开启后再试；不要编造任何日程。"
                    : "Holo 没有系统日历的访问权限，当前看不到任何日历事件。如实告诉用户现在读不到系统日历，引导到系统设置里给 Holo 开启日历权限；不要编造任何日程。",
            ]))
        case .available:
            break
        }

        let formatters = Formatters(calendar: calendar, locale: locale)
        let matching = request.events
            .filter { $0.end > request.windowStart && $0.start < request.windowEnd }
            .filter { event in
                guard let keyword = request.keyword, !keyword.isEmpty else { return true }
                return matchesKeyword(event, keyword)
            }
        let assessed = orderedForRelevance(matching, now: request.now).map { event in
            AssessedEvent(
                event: event,
                editability: ChatAgentCalendarAssessor.editability(
                    isHoloCalendar: event.isHoloCalendar,
                    holoTaskId: event.holoTaskId,
                    taskState: event.holoTaskId.flatMap { request.taskStates[$0] }
                )
            )
        }
        let editableCount = assessed.filter { $0.editability.isEditable }.count
        let visible = Array(assessed.prefix(maxEventsForModel))
        let card = makePaperCard(
            events: Array(assessed.prefix(maxEventsForCard)),
            scopeLabel: request.scopeLabel,
            keyword: request.keyword,
            showsDate: !calendar.isDate(request.windowStart, inSameDayAs: request.windowEnd),
            formatters: formatters
        )

        var result: [String: Any] = [
            "status": "ok",
            "domain": "calendar",
            "time_scope": request.timeScope,
            "scope_label": request.scopeLabel,
            "window_start": formatters.machine(request.windowStart, allDay: false),
            "window_end": formatters.machine(request.windowEnd, allDay: false),
            "card_rendered": card != nil,
            "total_count": assessed.count,
            "editable_count": editableCount,
            "events": visible.map { serialize($0, formatters: formatters) },
        ]
        if let keyword = request.keyword, !keyword.isEmpty { result["keyword"] = keyword }
        if assessed.isEmpty {
            result["message"] = "这段时间的系统日历里没有日程。如实告诉用户即可，不要编造。"
        }
        if assessed.count > visible.count { result["truncated"] = true }
        if editableCount > 0 { result["write_guide"] = writeGuide }
        if editableCount < assessed.count { result["read_only_guide"] = readOnlyGuide }

        return ChatAgentToolExecutionOutput(modelResultJSON: encode(result), paperCard: card)
    }

    /// 排序：还没结束的按开始时间升序在前，已结束的按开始时间降序在后（越近越靠前）
    static func orderedForRelevance(
        _ events: [ChatAgentCalendarEventSnapshot],
        now: Date
    ) -> [ChatAgentCalendarEventSnapshot] {
        let upcoming = events.filter { $0.end > now }.sorted { $0.start < $1.start }
        let past = events.filter { $0.end <= now }.sorted { $0.start > $1.start }
        return upcoming + past
    }

    static func matchesKeyword(_ event: ChatAgentCalendarEventSnapshot, _ keyword: String) -> Bool {
        event.title.localizedCaseInsensitiveContains(keyword)
            || (event.location?.localizedCaseInsensitiveContains(keyword) ?? false)
    }

    /// 给模型的操作说明（模型看到事件清单的同时看到「谁能改、怎么改、谁不能碰」）
    static let writeGuide = "editable=true 的事件是 Holo 任务同步到「Holo」日历的镜像，可以直接调整：改时间调 manage_tasks(action=\"update\", target_task_id=该事件的 holo_task_id, planned_start=新的开始时间, planned_end=新的结束时间；只给开始时间则沿用原时长，不要用 due_date 改期)，改标题再加 title；取消或删除调 manage_tasks(action=\"delete\", target_task_id=同样的 holo_task_id)，首次不要传 confirmed，等用户在确认卡上确认。"

    static let readOnlyGuide = "editable=false 的事件 Holo 只能查看，不能修改、移动或删除（原因见 not_editable_reason）。用户要求调整这类事件时，必须如实说明做不到并按原因引导（外部日历的去系统日历 App 处理），严禁声称已修改、已移动或已取消。"

    /// 查询范围的用户可读名称（跟随语言）；标准范围之外回落到调度器算出的标签
    static func scopeLabel(timeScope: String, fallback: String) -> String {
        switch timeScope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "today": return String(localized: "今天")
        case "tomorrow": return String(localized: "明天")
        case "yesterday": return String(localized: "昨天")
        case "this_week": return String(localized: "本周")
        case "last_week": return String(localized: "上周")
        case "next_week": return String(localized: "下周")
        case "this_month": return String(localized: "本月")
        case "last_month": return String(localized: "上月")
        case "recent_7d": return String(localized: "近 7 天")
        case "recent_30d": return String(localized: "近 30 天")
        default: return fallback
        }
    }

    // MARK: 序列化

    private static func serialize(_ assessed: AssessedEvent, formatters: Formatters) -> [String: Any] {
        let event = assessed.event
        var dict: [String: Any] = [
            "id": event.id,
            "title": event.title,
            "start": formatters.machine(event.start, allDay: event.isAllDay),
            "end": formatters.machine(event.end, allDay: event.isAllDay),
            "all_day": event.isAllDay,
            "duration_minutes": max(0, Int(event.end.timeIntervalSince(event.start) / 60)),
            "calendar": event.calendarTitle,
            "source": event.isHoloCalendar ? "holo" : "external",
            "editable": assessed.editability.isEditable,
        ]
        if assessed.editability.isEditable, let taskId = event.holoTaskId {
            dict["holo_task_id"] = taskId.uuidString
        } else {
            dict["not_editable_reason"] = assessed.editability.reasonCode
        }
        if let location = event.location, !location.isEmpty { dict["location"] = location }
        return dict
    }

    // MARK: 纸面卡

    /// 纸面查询卡：可调整的镜像事件用任务行形态（可点开改任务）；只读事件沿用无勾选框的只读行形态。
    static func makePaperCard(
        events: [AssessedEvent],
        scopeLabel: String,
        keyword: String?,
        showsDate: Bool,
        formatters: Formatters
    ) -> TaskQueryCardPayload? {
        guard !events.isEmpty else { return nil }

        let editable = events.filter(\.editability.isEditable)
        let readOnly = events.filter { !$0.editability.isEditable }
        let title = keyword.map { String(localized: "「\($0)」相关日程") }
            ?? String(localized: "\(scopeLabel)日程")

        var sections: [TaskQueryCardSection] = []
        if !editable.isEmpty {
            sections.append(TaskQueryCardSection(
                id: "calendar-editable",
                title: String(localized: "Holo 日历 · 可调整"),
                countText: "\(editable.count)",
                items: editable.map { item($0, showsDate: showsDate, formatters: formatters, entityID: $0.event.holoTaskId?.uuidString) }
            ))
        }
        if !readOnly.isEmpty {
            sections.append(TaskQueryCardSection(
                id: "calendar-read-only",
                title: String(localized: "只读 · 到系统日历调整"),
                countText: "\(readOnly.count)",
                items: readOnly.map { item($0, showsDate: showsDate, formatters: formatters, entityID: nil) }
            ))
        }

        return TaskQueryCardPayload(
            kicker: String(localized: "系统日历 · \(scopeLabel)"),
            title: title,
            heroValue: "\(events.count)",
            heroUnit: editable.isEmpty
                ? String(localized: "项日程")
                : String(localized: "项日程 · \(editable.count) 项可调整"),
            heroAccent: !editable.isEmpty,
            progressRatio: nil,
            sections: sections,
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: String(localized: "\(scopeLabel)共 \(events.count) 项日历日程。"),
            groupVoiceLabel: title
        )
    }

    /// entityID 有值 = 任务行（可点开查看 / 调整对应任务）；为 nil = 只读行
    private static func item(
        _ assessed: AssessedEvent,
        showsDate: Bool,
        formatters: Formatters,
        entityID: String?
    ) -> TaskQueryCardItem {
        let event = assessed.event
        let subtitle = entityID == nil
            ? event.calendarTitle
            : event.location
        return TaskQueryCardItem(
            id: event.id,
            entityID: entityID,
            kind: entityID == nil ? .anniversary : .task,
            title: event.title,
            timeText: formatters.range(event, showsDate: showsDate),
            isImportant: false,
            reminderText: nil,
            isCompleted: false,
            isOverdue: false,
            subtitleTag: subtitle
        )
    }

    private static func encode(_ dict: [String: Any]) -> String {
        ChatAgentLocalWriteAdapter.encodeJSON(dict)
    }

    // MARK: 日期格式（用户可见文案跟随语言；给模型的时间固定机器可读）

    /// 一次查询内现建现用（查询频率低，不值得做全局缓存）
    struct Formatters {
        private let calendar: Calendar
        private let machineDateTime: DateFormatter
        private let machineDate: DateFormatter
        private let day: DateFormatter
        private let weekday: DateFormatter
        private let time: DateFormatter

        init(calendar: Calendar, locale: Locale) {
            self.calendar = calendar
            func machine(_ format: String) -> DateFormatter {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = calendar
                formatter.timeZone = calendar.timeZone
                formatter.dateFormat = format
                return formatter
            }
            func user(_ template: String) -> DateFormatter {
                let formatter = DateFormatter()
                formatter.calendar = calendar
                formatter.locale = locale
                formatter.timeZone = calendar.timeZone
                formatter.setLocalizedDateFormatFromTemplate(template)
                return formatter
            }

            machineDateTime = machine("yyyy-MM-dd HH:mm")
            machineDate = machine("yyyy-MM-dd")
            day = user("Md")
            weekday = user("EEE")
            time = user("HHmm")
        }

        /// 机器可读的本地时间（与 ChatAgentLocalWriteAdapter.parseDateTimeString 的入参格式一致）
        static func machineString(_ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.string(from: date)
        }

        func machine(_ date: Date, allDay: Bool) -> String {
            (allDay ? machineDate : machineDateTime).string(from: date)
        }

        /// 带周几的日期（「12月26日 (周五)」）
        func dayWithWeekday(_ date: Date) -> String {
            "\(day.string(from: date)) (\(weekday.string(from: date)))"
        }

        /// 时间段的用户可读写法；跨天时两端都带日期
        func rangeText(start: Date, end: Date) -> String {
            if calendar.isDate(start, inSameDayAs: end) {
                return "\(dayWithWeekday(start)) \(time.string(from: start))–\(time.string(from: end))"
            }
            return "\(day.string(from: start)) \(time.string(from: start))–\(day.string(from: end)) \(time.string(from: end))"
        }

        /// 同一天的时间段只显示时刻；跨天范围两端都带日期
        func range(_ event: ChatAgentCalendarEventSnapshot, showsDate: Bool) -> String {
            if event.isAllDay {
                // EventKit 全天事件的结束时刻是「次日的零点」，展示时收回一天
                let inclusiveEnd = event.end.addingTimeInterval(-1)
                if calendar.isDate(event.start, inSameDayAs: inclusiveEnd) {
                    return day.string(from: event.start)
                }
                return "\(day.string(from: event.start))–\(day.string(from: inclusiveEnd))"
            }
            if calendar.isDate(event.start, inSameDayAs: event.end) {
                let start = showsDate ? "\(day.string(from: event.start)) " : ""
                return "\(start)\(time.string(from: event.start))–\(time.string(from: event.end))"
            }
            return "\(day.string(from: event.start)) \(time.string(from: event.start))–\(day.string(from: event.end)) \(time.string(from: event.end))"
        }
    }
}
