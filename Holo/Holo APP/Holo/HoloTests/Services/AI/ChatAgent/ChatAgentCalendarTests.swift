//
//  ChatAgentCalendarTests.swift
//  HoloTests
//
//  HoloAI × 系统日历（镜像事件可改）回归：
//  - 可改性判定：只有「未完成任务 + 镜像生效」的事件能改，其余一律只读并说明原因；
//  - query_life_data(domain="calendar") 的结果形状（给模型的标注 + 给用户的纸面卡）；
//  - manage_tasks target_task_id：按 ID 改时间段 / 改标题 / 删除先确认；
//  - 日历事件没写成功时，回执不许说「已同步」。
//  不依赖 EventKit 授权：日历读取结果与对账结果都从纯函数入参模拟；
//  真机链路（EventKit 落地、同步引擎带动事件）由 ScheduleSyncPlannerTests 锁决策、真机走查锁落地。
//

import XCTest
import CoreData
@testable import Holo

final class ChatAgentCalendarTests: XCTestCase {

    override func setUp() async throws {
        try await super.setUp()
        await CoreDataStack.shared.waitUntilReady()
        await MainActor.run { TodoRepository.shared.setup() }
    }

    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        c.firstWeekday = 2
        return c
    }()
    private var locale: Locale { Locale(identifier: "zh_CN") }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))
            ?? Date(timeIntervalSince1970: 0)
    }

    private func event(
        _ title: String, _ day: Int, _ startHour: Int, _ endHour: Int,
        holo: Bool, task: UUID? = nil, calendarName: String? = nil
    ) -> ChatAgentCalendarEventSnapshot {
        ChatAgentCalendarEventSnapshot(
            id: "evt-\(title)-\(day)",
            title: title,
            start: date(day, startHour),
            end: date(day, endHour),
            isAllDay: false,
            calendarTitle: calendarName ?? (holo ? "Holo" : "iCloud"),
            location: nil,
            isHoloCalendar: holo,
            holoTaskId: task
        )
    }

    private func state(_ status: ScheduleSyncEngine.TaskMirrorStatus, pending: Bool = true) -> ChatAgentCalendarTaskState {
        ChatAgentCalendarTaskState(isPending: pending, mirrorStatus: status)
    }

    private func formatters() -> ChatAgentCalendarQuery.Formatters {
        ChatAgentCalendarQuery.Formatters(calendar: calendar, locale: locale)
    }

    private func decoded(_ output: ChatAgentToolExecutionOutput) throws -> [String: Any] {
        try XCTUnwrap(ChatAgentCalendarWriteSupport.decoded(output.modelResultJSON))
    }

    // MARK: - 镜像状态与可改性（纯函数）

    func testMirrorStatusFollowsSyncPlannerRules() {
        typealias Engine = ScheduleSyncEngine
        // 同步没开：任务什么状态都不算镜像（改任务不会动日历）
        XCTAssertEqual(
            Engine.mirrorStatus(hasPlannedRange: true, isRemoved: false, isCompleted: false, mirrorState: "active", syncReady: false),
            .syncOff
        )
        // 没时间段 / 已删除归档：没有镜像
        XCTAssertEqual(
            Engine.mirrorStatus(hasPlannedRange: false, isRemoved: false, isCompleted: false, mirrorState: "active", syncReady: true),
            .notMirrored
        )
        XCTAssertEqual(
            Engine.mirrorStatus(hasPlannedRange: true, isRemoved: true, isCompleted: false, mirrorState: "active", syncReady: true),
            .notMirrored
        )
        // 生效中的映射 ↔ 已断开
        XCTAssertEqual(
            Engine.mirrorStatus(hasPlannedRange: true, isRemoved: false, isCompleted: false, mirrorState: "active", syncReady: true),
            .mirrored
        )
        XCTAssertEqual(
            Engine.mirrorStatus(hasPlannedRange: true, isRemoved: false, isCompleted: false, mirrorState: "disconnected", syncReady: true),
            .notMirrored
        )
        // 没有映射：未完成任务下一轮对账会建事件；已完成任务不回灌
        XCTAssertEqual(
            Engine.mirrorStatus(hasPlannedRange: true, isRemoved: false, isCompleted: false, mirrorState: nil, syncReady: true),
            .mirrored
        )
        XCTAssertEqual(
            Engine.mirrorStatus(hasPlannedRange: true, isRemoved: false, isCompleted: true, mirrorState: nil, syncReady: true),
            .notMirrored
        )
    }

    func testEditabilityOnlyForLiveMirrorsOfPendingTasks() throws {
        typealias Assessor = ChatAgentCalendarAssessor
        typealias Editability = ChatAgentCalendarEditability
        let taskID = UUID()

        // 外部日历：只读
        XCTAssertEqual(Assessor.editability(isHoloCalendar: false, holoTaskId: nil, taskState: nil), .external)
        // Holo 日历里不是任务镜像的事件（用户手动建的）：只读
        XCTAssertEqual(Assessor.editability(isHoloCalendar: true, holoTaskId: nil, taskState: nil), .notTaskMirror)
        // 镜像事件被移出 Holo 日历：引擎不再跟踪，只读
        XCTAssertEqual(Assessor.editability(isHoloCalendar: false, holoTaskId: taskID, taskState: state(.mirrored)), .notTaskMirror)
        // 任务找不到 / 已完成：只读
        XCTAssertEqual(Assessor.editability(isHoloCalendar: true, holoTaskId: taskID, taskState: nil), .taskMissing)
        XCTAssertEqual(Assessor.editability(isHoloCalendar: true, holoTaskId: taskID, taskState: state(.mirrored, pending: false)), .taskClosed)
        // 同步没开 / 镜像已断开：只读
        XCTAssertEqual(Assessor.editability(isHoloCalendar: true, holoTaskId: taskID, taskState: state(.syncOff)), .syncOff)
        XCTAssertEqual(Assessor.editability(isHoloCalendar: true, holoTaskId: taskID, taskState: state(.notMirrored)), .notMirrored)
        // 未完成任务 + 镜像生效：唯一可改的情形
        XCTAssertEqual(Assessor.editability(isHoloCalendar: true, holoTaskId: taskID, taskState: state(.mirrored)), .editable)

        // 原因码稳定（模型据此引导）
        XCTAssertEqual(Editability.editable.reasonCode, "editable")
        XCTAssertEqual(Editability.external.reasonCode, "external_calendar")
        XCTAssertEqual(Editability.taskClosed.reasonCode, "task_closed")

        // 只读必须带「给用户的说明」，可改不需要
        XCTAssertNil(Editability.editable.userMessage(title: "周会", calendarTitle: "Holo"))
        let readOnly: [Editability] = [.external, .notTaskMirror, .taskMissing, .taskClosed, .syncOff, .notMirrored]
        for verdict in readOnly {
            let message = try XCTUnwrap(verdict.userMessage(title: "周会", calendarTitle: "iCloud"), "\(verdict) 缺少用户说明")
            XCTAssertTrue(message.contains("周会"), "\(verdict) 的说明要点名是哪条日程")
        }
        let external = try XCTUnwrap(Editability.external.userMessage(title: "牙医", calendarTitle: "iCloud"))
        XCTAssertTrue(external.contains("牙医") && external.contains("iCloud"))
        XCTAssertTrue(external.contains("系统日历"), "外部事件要引导去系统日历处理")
    }

    // MARK: - query_life_data(domain="calendar")

    func testCalendarQueryAnnotatesEditableEventsAndBuildsPaperCard() throws {
        let mirroredTaskID = UUID()
        let doneTaskID = UUID()
        let now = date(25, 9)
        let request = ChatAgentCalendarQuery.Request(
            availability: .available,
            events: [
                event("周会", 25, 20, 21, holo: true, task: mirroredTaskID),
                event("牙医", 26, 14, 15, holo: false),
                event("旧例会", 24, 10, 11, holo: true, task: doneTaskID),
                event("晨跑", 25, 7, 8, holo: false),
            ],
            taskStates: [
                mirroredTaskID: state(.mirrored),
                doneTaskID: state(.mirrored, pending: false),
            ],
            timeScope: "this_week",
            scopeLabel: "本周",
            keyword: nil,
            windowStart: calendar.startOfDay(for: date(24, 0)),
            windowEnd: date(27, 0),
            now: now
        )

        let output = ChatAgentCalendarQuery.execute(request, calendar: calendar, locale: locale)
        let json = try decoded(output)
        XCTAssertEqual(json["status"] as? String, "ok")
        XCTAssertEqual(json["domain"] as? String, "calendar")
        XCTAssertEqual(json["total_count"] as? Int, 4)
        XCTAssertEqual(json["editable_count"] as? Int, 1)

        // 还没结束的按开始时间升序在前，已结束的越近越靠前
        let events = try XCTUnwrap(json["events"] as? [[String: Any]])
        XCTAssertEqual(events.map { $0["title"] as? String }, ["周会", "牙医", "晨跑", "旧例会"])
        // 一律按标题取条目：清单不对时断言失败即可，不能让下标越界把整个测试进程带崩
        func eventJSON(_ title: String) throws -> [String: Any] {
            try XCTUnwrap(events.first { $0["title"] as? String == title }, "结果里缺少「\(title)」")
        }

        let mirror = try eventJSON("周会")
        XCTAssertEqual(mirror["editable"] as? Bool, true)
        XCTAssertEqual(mirror["holo_task_id"] as? String, mirroredTaskID.uuidString)
        XCTAssertEqual(mirror["source"] as? String, "holo")
        XCTAssertEqual(mirror["start"] as? String, "2026-12-25 20:00")
        XCTAssertEqual(mirror["duration_minutes"] as? Int, 60)
        XCTAssertEqual(mirror["calendar"] as? String, "Holo")

        let dental = try eventJSON("牙医")
        XCTAssertEqual(dental["editable"] as? Bool, false)
        XCTAssertEqual(dental["not_editable_reason"] as? String, "external_calendar")
        XCTAssertEqual(dental["source"] as? String, "external")
        // 已完成任务的镜像事件：历史记录，只读
        let oldMeeting = try eventJSON("旧例会")
        XCTAssertEqual(oldMeeting["editable"] as? Bool, false)
        XCTAssertEqual(oldMeeting["not_editable_reason"] as? String, "task_closed")

        // 模型同时拿到「谁能改、怎么改、谁不能碰」
        XCTAssertTrue(try XCTUnwrap(json["write_guide"] as? String).contains("target_task_id"))
        XCTAssertNotNil(json["read_only_guide"])

        // 纸面卡：可调整的走任务行（可点开对应任务），只读的走无勾选框的只读行
        let card = try XCTUnwrap(output.paperCard)
        XCTAssertEqual(card.heroValue, "4")
        let editableSection = try XCTUnwrap(card.sections.first)
        let readOnlySection = try XCTUnwrap(card.sections.count == 2 ? card.sections[1] : nil, "纸面卡应为两段")
        XCTAssertEqual(editableSection.items.map(\.title), ["周会"])
        XCTAssertEqual(editableSection.items.first?.kind, .task)
        XCTAssertEqual(editableSection.items.first?.entityID, mirroredTaskID.uuidString)
        // 跨多日的范围：时间段带日期
        XCTAssertEqual(editableSection.items.first?.timeText.hasSuffix("20:00–21:00"), true)
        XCTAssertEqual(readOnlySection.items.map(\.title), ["牙医", "晨跑", "旧例会"])
        XCTAssertTrue(readOnlySection.items.allSatisfy { $0.entityID == nil && $0.kind != .task })
    }

    func testCalendarQueryFiltersByKeywordAndCapsModelPayload() throws {
        let now = date(25, 9)
        let many = (0..<35).map { index in
            event("例会\(index)", 26, 8, 9, holo: false, calendarName: "Google")
        }
        let truncated = ChatAgentCalendarQuery.execute(
            ChatAgentCalendarQuery.Request(
                availability: .available, events: many, taskStates: [:],
                timeScope: "all", scopeLabel: "近期与未来三个月", keyword: nil,
                windowStart: now, windowEnd: date(31, 0), now: now
            ),
            calendar: calendar, locale: locale
        )
        let truncatedJSON = try decoded(truncated)
        XCTAssertEqual(truncatedJSON["total_count"] as? Int, 35)
        XCTAssertEqual((truncatedJSON["events"] as? [[String: Any]])?.count, ChatAgentCalendarQuery.maxEventsForModel)
        XCTAssertEqual(truncatedJSON["truncated"] as? Bool, true)
        XCTAssertEqual((truncatedJSON["read_only_guide"] as? String)?.isEmpty, false)

        let filtered = ChatAgentCalendarQuery.execute(
            ChatAgentCalendarQuery.Request(
                availability: .available,
                events: [event("旧例会", 24, 10, 11, holo: true), event("牙医", 26, 14, 15, holo: false)],
                taskStates: [:],
                timeScope: "all", scopeLabel: "近期与未来三个月", keyword: "牙医",
                windowStart: now, windowEnd: date(31, 0), now: now
            ),
            calendar: calendar, locale: locale
        )
        XCTAssertEqual((try decoded(filtered)["events"] as? [[String: Any]])?.count, 1)
        // 全是只读事件时不给写操作指引
        XCTAssertNil(try decoded(filtered)["write_guide"])
    }

    func testCalendarQueryIsHonestWhenCalendarIsUnavailableOrEmpty() throws {
        let now = date(25, 9)
        func request(_ availability: ChatAgentCalendarAvailability) -> ChatAgentCalendarQuery.Request {
            ChatAgentCalendarQuery.Request(
                availability: availability, events: [], taskStates: [:],
                timeScope: "today", scopeLabel: "今天", keyword: nil,
                windowStart: calendar.startOfDay(for: now), windowEnd: date(26, 0), now: now
            )
        }

        let disabled = ChatAgentCalendarQuery.execute(request(.disabled), calendar: calendar, locale: locale)
        let disabledJSON = try decoded(disabled)
        XCTAssertEqual(disabledJSON["status"] as? String, "calendar_unavailable")
        XCTAssertEqual(disabledJSON["reason"] as? String, "calendar_disabled")
        XCTAssertEqual(disabledJSON["total_count"] as? Int, 0)
        XCTAssertNil(disabled.paperCard)
        XCTAssertTrue(try XCTUnwrap(disabledJSON["message"] as? String).contains("不要编造"))

        let unauthorized = ChatAgentCalendarQuery.execute(request(.unauthorized), calendar: calendar, locale: locale)
        XCTAssertEqual(try decoded(unauthorized)["reason"] as? String, "calendar_unauthorized")

        // 日历开着但这段没有日程：如实为空，不贴空卡
        let empty = ChatAgentCalendarQuery.execute(request(.available), calendar: calendar, locale: locale)
        let emptyJSON = try decoded(empty)
        XCTAssertEqual(emptyJSON["status"] as? String, "ok")
        XCTAssertEqual(emptyJSON["total_count"] as? Int, 0)
        XCTAssertEqual(emptyJSON["card_rendered"] as? Bool, false)
        XCTAssertNil(empty.paperCard)
        XCTAssertNil(emptyJSON["write_guide"])
    }

    // MARK: - 调度器：calendar 域路由与任务快照带出时间段

    func testDispatcherRoutesCalendarDomainAndExposesPlannedBlockOnTasks() async throws {
        let now = date(25, 9)
        let taskID = UUID()
        let stub = CalendarStubProvider(
            calendar: ChatAgentCalendarFetchResult(
                availability: .available,
                events: [event("周会", 26, 10, 11, holo: true, task: taskID)]
            ),
            tasks: [
                ChatAgentTaskSnapshot(
                    id: taskID, title: "周会", desc: nil, dueDate: date(26, 10), isAllDay: false,
                    completed: false, completedAt: nil, priorityLabel: "中", isHighPriority: false,
                    listName: nil, goalTitle: nil, tags: [], subtasks: [], reminderSummary: nil,
                    plannedStart: date(26, 10), plannedEnd: date(26, 11), calendarSynced: false
                ),
            ]
        )
        let dispatcher = ChatAgentLocalToolDispatcher(writeHandler: nil, dataProvider: stub, nowProvider: { now })
        let calendarCall = ChatAgentToolCall(
            id: "q_cal", name: "query_life_data",
            arguments: #"{"domain":"calendar","time_scope":"tomorrow","query_mode":"list"}"#
        )
        XCTAssertEqual(dispatcher.statusHint(for: calendarCall), "正在查看日历日程…")
        XCTAssertEqual(dispatcher.stepDomainLabel(for: calendarCall), "日历")
        let calendarOutput = await dispatcher.execute(toolCall: calendarCall)
        let calendarJSON = try decoded(calendarOutput)
        XCTAssertEqual(calendarJSON["domain"] as? String, "calendar")
        XCTAssertEqual(calendarJSON["total_count"] as? Int, 1)
        // 测试库里没有这个任务：镜像孤儿事件只读，不假装能改
        XCTAssertEqual((calendarJSON["events"] as? [[String: Any]])?.first?["not_editable_reason"] as? String, "task_missing")
        XCTAssertFalse(calendarOutput.isError)

        // 任务域：带计划时间段的任务把时间段、task_id、是否已同步日历一并给模型
        let tasksOutput = await dispatcher.execute(toolCall: ChatAgentToolCall(
            id: "q_tasks", name: "query_life_data",
            arguments: #"{"domain":"tasks","time_scope":"tomorrow","query_mode":"list","keyword":"周会"}"#
        ))
        let taskJSON = try XCTUnwrap(decoded(tasksOutput)["tasks"] as? [[String: Any]]).first
        XCTAssertEqual(taskJSON?["planned_start"] as? String, "2026-12-26 10:00")
        XCTAssertEqual(taskJSON?["planned_end"] as? String, "2026-12-26 11:00")
        XCTAssertEqual(taskJSON?["task_id"] as? String, taskID.uuidString)
        XCTAssertEqual(taskJSON?["calendar_synced"] as? Bool, false)
    }

    func testToolCatalogExposesCalendarDomainAndTargetTaskID() throws {
        let data = try JSONEncoder().encode(ChatAgentToolCatalog.allTools)
        let tools = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        func properties(of toolName: String) throws -> [String: Any] {
            let tool = try XCTUnwrap(tools.first { ($0["function"] as? [String: Any])?["name"] as? String == toolName })
            let parameters = try XCTUnwrap((tool["function"] as? [String: Any])?["parameters"] as? [String: Any])
            return try XCTUnwrap(parameters["properties"] as? [String: Any])
        }
        let query = try properties(of: "query_life_data")
        let domain = try XCTUnwrap(query["domain"] as? [String: Any])
        XCTAssertTrue(try XCTUnwrap(domain["enum"] as? [String]).contains("calendar"))
        let manageTasks = try properties(of: "manage_tasks")
        XCTAssertNotNil(manageTasks["target_task_id"])
    }

    // MARK: - 改期时间归一（纯函数）

    func testResolveTimeChangeKeepsDurationAndRejectsCrossDayRanges() {
        typealias Support = ChatAgentCalendarWriteSupport
        let current = Support.TimeRange(start: date(26, 10), end: date(26, 11, 30))   // 90 分钟

        // 两端都给：按两端
        XCTAssertEqual(
            Support.resolveTimeChange(plannedStart: date(27, 14), plannedEnd: date(27, 15), dueDate: nil, dueDateHasClock: false, currentRange: current),
            .range(Support.TimeRange(start: date(27, 14), end: date(27, 15)))
        )
        // 只给开始：沿用原时长
        XCTAssertEqual(
            Support.resolveTimeChange(plannedStart: date(27, 14), plannedEnd: nil, dueDate: nil, dueDateHasClock: false, currentRange: current),
            .range(Support.TimeRange(start: date(27, 14), end: date(27, 15, 30)))
        )
        // 只给结束：沿用原时长
        XCTAssertEqual(
            Support.resolveTimeChange(plannedStart: nil, plannedEnd: date(27, 15), dueDate: nil, dueDateHasClock: false, currentRange: current),
            .range(Support.TimeRange(start: date(27, 13, 30), end: date(27, 15)))
        )
        // 模型用带钟点的 due_date 表达「挪到三点」：当作新的开始时刻
        XCTAssertEqual(
            Support.resolveTimeChange(plannedStart: nil, plannedEnd: nil, dueDate: date(27, 15), dueDateHasClock: true, currentRange: current),
            .range(Support.TimeRange(start: date(27, 15), end: date(27, 16, 30)))
        )
        // 没给时间：不改时间
        XCTAssertEqual(
            Support.resolveTimeChange(plannedStart: nil, plannedEnd: nil, dueDate: date(27, 0), dueDateHasClock: false, currentRange: current),
            .unchanged
        )
        // 跨天 / 结束不晚于开始：拒绝
        if case .invalid = Support.resolveTimeChange(plannedStart: date(26, 23), plannedEnd: date(27, 1), dueDate: nil, dueDateHasClock: false, currentRange: current) {
        } else {
            XCTFail("跨天的时间段必须被拒绝")
        }
        if case .invalid = Support.resolveTimeChange(plannedStart: date(26, 15), plannedEnd: date(26, 15), dueDate: nil, dueDateHasClock: false, currentRange: current) {
        } else {
            XCTFail("零长的时间段必须被拒绝")
        }
        // 没有原时长可用（任务原本没有时间段）：默认一小时
        XCTAssertEqual(
            Support.resolveTimeChange(plannedStart: date(27, 9), plannedEnd: nil, dueDate: nil, dueDateHasClock: false, currentRange: nil),
            .range(Support.TimeRange(start: date(27, 9), end: date(27, 10)))
        )
    }

    // MARK: - 对账结果 → 回执（没写成功不许说已同步）

    func testOutcomesRequireTheSyncEngineToActuallyLandTheChange() {
        typealias Support = ChatAgentCalendarWriteSupport
        let taskID = UUID()
        let otherID = UUID()
        typealias Result = ScheduleSyncEngine.ReconcileResult

        // 同步没就绪（没对账）→ 没改成
        XCTAssertEqual(Support.updateOutcome(result: nil, taskID: taskID, mirrorInSync: true), .failed)
        // 本任务写失败 → 没改成（别的任务失败不影响）
        XCTAssertEqual(Support.updateOutcome(result: Result(failed: [taskID]), taskID: taskID, mirrorInSync: false), .failed)
        XCTAssertEqual(Support.updateOutcome(result: Result(failed: [otherID]), taskID: taskID, mirrorInSync: true), .synced)
        // 对账跑完基线仍与任务不一致（事件认领不到等）→ 没改成
        XCTAssertEqual(Support.updateOutcome(result: Result(), taskID: taskID, mirrorInSync: false), .failed)
        // 本来就一致（没有变化）或写成功 → 已同步
        XCTAssertEqual(Support.updateOutcome(result: Result(applied: [taskID]), taskID: taskID, mirrorInSync: true), .synced)

        XCTAssertEqual(Support.deleteOutcome(result: nil, taskID: taskID), .failed)
        XCTAssertEqual(Support.deleteOutcome(result: Result(failed: [taskID]), taskID: taskID), .failed)
        XCTAssertEqual(Support.deleteOutcome(result: Result(applied: [taskID]), taskID: taskID), .removed)
    }

    func testReceiptsSpeakAboutTheCalendarEventOnlyWhenItReallySynced() {
        typealias Support = ChatAgentCalendarWriteSupport
        let formatters = formatters()

        let moved = Support.TargetedUpdatePlan(
            taskID: UUID(), originalTitle: "周会", newTitle: nil,
            newRange: Support.TimeRange(start: date(26, 15), end: date(26, 16))
        )
        let synced = Support.targetedUpdateReceipt(moved, outcome: .synced, formatters: formatters)
        XCTAssertTrue(synced.contains("日历上的「周会」已挪到"), synced)
        XCTAssertTrue(synced.contains("15:00–16:00"), synced)
        let failed = Support.targetedUpdateReceipt(moved, outcome: .failed, formatters: formatters)
        XCTAssertFalse(failed.contains("已挪到"), failed)
        XCTAssertTrue(failed.contains("没能同步"), failed)

        let renamed = Support.TargetedUpdatePlan(
            taskID: UUID(), originalTitle: "周会", newTitle: "产品评审", newRange: nil
        )
        XCTAssertTrue(Support.targetedUpdateReceipt(renamed, outcome: .synced, formatters: formatters).contains("已改名为「产品评审」"))

        // 通用任务更新的回执后缀
        let range = Support.TimeRange(start: date(26, 15), end: date(26, 16))
        let syncedNote = Support.genericUpdateCalendarNote(title: "周会", range: range, touchesTitle: false, touchesTime: true, outcome: .synced, formatters: formatters)
        XCTAssertTrue(syncedNote.contains("已同步到") && syncedNote.contains("15:00–16:00"), syncedNote)
        let failedNote = Support.genericUpdateCalendarNote(title: "周会", range: range, touchesTitle: false, touchesTime: true, outcome: .failed, formatters: formatters)
        XCTAssertFalse(failedNote.contains("已同步"), failedNote)
        XCTAssertTrue(failedNote.contains("没能同步"), failedNote)
        XCTAssertTrue(Support.genericUpdateCalendarNote(title: "周会", range: nil, touchesTitle: true, touchesTime: false, outcome: .synced, formatters: formatters).contains("改名"))
    }

    func testBoundaryOutputTellsTheUserTheEventIsReadOnly() throws {
        let output = ChatAgentCalendarWriteSupport.boundaryOutput(
            action: "update",
            keyword: "牙医",
            assessed: [
                ChatAgentCalendarQuery.AssessedEvent(event: event("牙医", 26, 14, 15, holo: false), editability: .external),
            ],
            formatters: formatters()
        )
        let json = try decoded(output)
        XCTAssertEqual(json["status"] as? String, "not_found")
        XCTAssertEqual(json["reason"] as? String, "calendar_read_only")
        XCTAssertEqual(json["persisted"] as? Bool, false)
        XCTAssertEqual(json["matched_count"] as? Int, 0)
        XCTAssertFalse(output.didApplyWrite)
        // 给用户的说明：点名事件、点名日历、引导去系统日历
        let userMessage = try XCTUnwrap(json["user_message"] as? String)
        XCTAssertTrue(userMessage.contains("牙医") && userMessage.contains("iCloud") && userMessage.contains("系统日历"), userMessage)
        // 给模型的事实：这些事件只读
        let matched = try XCTUnwrap(json["matched_calendar_events"] as? [[String: Any]])
        XCTAssertEqual(matched.count, 1)
        XCTAssertEqual(matched.first?["editable"] as? Bool, false)
        XCTAssertEqual(matched.first?["not_editable_reason"] as? String, "external_calendar")
        XCTAssertTrue(try XCTUnwrap(json["message"] as? String).contains("严禁声称已修改"))
        XCTAssertEqual(json["not_editable_reasons"] as? [String], ["external_calendar"])
    }

    func testManageTasksFieldsCarryTargetTaskID() {
        let taskID = UUID().uuidString
        let fields = ChatAgentLocalWriteAdapter.buildManageTasksFields(
            action: "update", args: ["target_task_id": taskID, "title": "新名字"]
        )
        XCTAssertEqual(fields["taskId"], taskID)
        XCTAssertEqual(fields["title"], "新名字")
        XCTAssertNil(ChatAgentLocalWriteAdapter.buildManageTasksFields(action: "update", args: ["target_keyword": "周会"])["taskId"])
    }

    // MARK: - manage_tasks target_task_id 全链路（写路径只动任务；测试环境日历同步未开启，回执不得提日历）

    @MainActor
    private func makePlannedTask(_ title: String, day: Int, startHour: Int = 10, endHour: Int = 11) throws -> TodoTask {
        TodoRepository.shared.setup()
        return try TodoRepository.shared.createTask(
            title: title,
            plannedStart: date(day, startHour),
            plannedEnd: date(day, endHour)
        )
    }

    private func manageTasks(_ arguments: [String: Any], id: String = "call") async -> ChatAgentToolExecutionOutput {
        let data = try? JSONSerialization.data(withJSONObject: arguments)
        let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return await ChatAgentLocalWriteAdapter.handle(
            toolName: .manageTasks,
            args: arguments,
            toolCall: ChatAgentToolCall(id: id, name: ChatAgentToolName.manageTasks.rawValue, arguments: json)
        )
    }

    @MainActor
    func testUpdateByTargetTaskIDMovesPlannedBlockAndLeavesSameTitleTwinAlone() async throws {
        let suffix = String(UUID().uuidString.prefix(6))
        // 标题里刻意不含「日历」二字：下面要断言回执里没出现日历字样，不能被任务名自己撞上
        let title = "镜像事件改期_\(suffix)"
        let task = try makePlannedTask(title, day: 26)
        let twin = try makePlannedTask(title, day: 27)
        defer {
            try? TodoRepository.shared.deleteTask(task)
            try? TodoRepository.shared.deleteTask(twin)
        }

        // 只给开始时间：沿用原时长；不传 title 不改名
        let moved = await manageTasks(["action": "update", "target_task_id": task.id.uuidString, "planned_start": "2026-12-26 15:00"])
        XCTAssertTrue(moved.didApplyWrite, moved.modelResultJSON)
        XCTAssertEqual(task.plannedStart, date(26, 15))
        XCTAssertEqual(task.plannedEnd, date(26, 16))
        XCTAssertEqual(task.title, title)
        // 同名的另一条任务不受影响（按 ID 锁定，不靠标题匹配）
        XCTAssertEqual(twin.plannedStart, date(27, 10))
        let movedJSON = try decoded(moved)
        XCTAssertEqual(movedJSON["status"] as? String, "applied")
        XCTAssertNil(movedJSON["calendar_event"], "日历同步未开启时回执不得声称日历事件已同步")
        XCTAssertFalse(try XCTUnwrap(movedJSON["summary"] as? String).contains("日历"))

        // 只改标题：时间段不动
        let renamedTitle = "产品评审_\(suffix)"
        let renamed = await manageTasks(["action": "update", "target_task_id": task.id.uuidString, "title": renamedTitle], id: "call_rename")
        XCTAssertTrue(renamed.didApplyWrite, renamed.modelResultJSON)
        XCTAssertEqual(task.title, renamedTitle)
        XCTAssertEqual(task.plannedStart, date(26, 15))
    }

    @MainActor
    func testUpdateByTargetTaskIDRejectsBadTimeWithoutWriting() async throws {
        let task = try makePlannedTask("镜像事件拒绝_\(String(UUID().uuidString.prefix(6)))", day: 26)
        defer { try? TodoRepository.shared.deleteTask(task) }

        // 跨天：任务时间块与日历事件都不能跨天
        let crossDay = await manageTasks([
            "action": "update", "target_task_id": task.id.uuidString,
            "planned_start": "2026-12-26 23:00", "planned_end": "2026-12-27 01:00",
        ])
        XCTAssertFalse(crossDay.didApplyWrite)
        XCTAssertEqual(try decoded(crossDay)["reason"] as? String, "invalid_time_range")
        XCTAssertEqual(task.plannedStart, date(26, 10))

        // 听不懂的时间：这条链路不静默跳过
        let unreadable = await manageTasks(["action": "update", "target_task_id": task.id.uuidString, "planned_start": "下周五吧大概"], id: "call_unreadable")
        XCTAssertFalse(unreadable.didApplyWrite)
        XCTAssertEqual(try decoded(unreadable)["reason"] as? String, "unrecognized_time")
        XCTAssertEqual(task.plannedStart, date(26, 10))

        // 什么都没说要改：追问，不落库
        let empty = await manageTasks(["action": "update", "target_task_id": task.id.uuidString], id: "call_empty")
        XCTAssertFalse(empty.didApplyWrite)
        XCTAssertEqual(try decoded(empty)["status"] as? String, "needs_clarification")
    }

    @MainActor
    func testDeleteByTargetTaskIDRequiresConfirmationFirst() async throws {
        let task = try makePlannedTask("镜像事件取消_\(String(UUID().uuidString.prefix(6)))", day: 26)
        defer { try? TodoRepository.shared.deleteTask(task) }

        // 首次：只弹确认卡，绝不静默删除
        let unconfirmed = await manageTasks(["action": "delete", "target_task_id": task.id.uuidString])
        XCTAssertFalse(unconfirmed.didApplyWrite)
        XCTAssertEqual(try decoded(unconfirmed)["status"] as? String, "awaiting_user_confirmation")
        XCTAssertEqual(unconfirmed.dangerConfirm?.actionKind, .deleteTask)
        XCTAssertEqual(unconfirmed.dangerConfirm?.entityId, task.id.uuidString)
        XCTAssertFalse(task.deletedFlag)

        // 确认后：删除（进回收站）
        let confirmed = await manageTasks(["action": "delete", "target_task_id": task.id.uuidString, "confirmed": true], id: "call_confirmed")
        XCTAssertTrue(confirmed.didApplyWrite, confirmed.modelResultJSON)
        XCTAssertTrue(task.deletedFlag)
        let confirmedJSON = try decoded(confirmed)
        XCTAssertNil(confirmedJSON["calendar_event"], "日历同步未开启时回执不得提日历事件")
        XCTAssertTrue(try XCTUnwrap(confirmedJSON["summary"] as? String).contains("回收站"))
    }

    @MainActor
    func testTargetTaskIDRefusesMissingOrClosedTasksAndInvalidIDs() async throws {
        // 不合法的 ID
        let invalid = await manageTasks(["action": "update", "target_task_id": "not-a-uuid", "planned_start": "2026-12-26 15:00"])
        XCTAssertFalse(invalid.didApplyWrite)
        XCTAssertEqual(try decoded(invalid)["reason"] as? String, "invalid_target_task_id")

        // 任务已不存在
        let missing = await manageTasks(["action": "delete", "target_task_id": UUID().uuidString], id: "call_missing")
        XCTAssertFalse(missing.didApplyWrite)
        XCTAssertEqual(try decoded(missing)["reason"] as? String, "target_task_missing")

        // 已完成的任务是历史记录：按 ID 改时间 / 删除一律拦下，并给用户说明
        let done = try makePlannedTask("镜像事件历史_\(String(UUID().uuidString.prefix(6)))", day: 24)
        try TodoRepository.shared.completeTask(done)
        defer { try? TodoRepository.shared.deleteTask(done) }
        let closed = await manageTasks(["action": "update", "target_task_id": done.id.uuidString, "planned_start": "2026-12-25 15:00"], id: "call_closed")
        XCTAssertFalse(closed.didApplyWrite)
        let closedJSON = try decoded(closed)
        XCTAssertEqual(closedJSON["reason"] as? String, "task_closed")
        XCTAssertNotNil(closedJSON["user_message"])
        XCTAssertEqual(done.plannedStart, date(24, 10))
    }

    @MainActor
    func testKeywordUpdateOnOrdinaryTaskKeepsGenericBehavior() async throws {
        // 不带 target_task_id 的普通改期：仍走原关键词链路，不带任何日历字样
        let task = try makePlannedTask("普通改期_\(String(UUID().uuidString.prefix(6)))", day: 26)
        defer { try? TodoRepository.shared.deleteTask(task) }
        let output = await manageTasks(["action": "update", "target_keyword": task.title, "due_date": "2026-12-28 18:00"])
        XCTAssertTrue(output.didApplyWrite, output.modelResultJSON)
        XCTAssertNil(try decoded(output)["calendar_event"])
        XCTAssertEqual(Calendar.current.component(.day, from: try XCTUnwrap(task.dueDate)), 28)
    }
}

// MARK: - Test Doubles

private struct CalendarStubProvider: ChatAgentLifeDataProviding {
    var calendar: ChatAgentCalendarFetchResult
    var tasks: [ChatAgentTaskSnapshot] = []

    func fetchTasks(includeArchived: Bool, now: Date) async -> [ChatAgentTaskSnapshot] { tasks }
    func fetchCalendarEvents(windowStart: Date, windowEnd: Date) async -> ChatAgentCalendarFetchResult { calendar }
    func fetchHabits(windowStart: Date, windowEnd: Date, now: Date) async -> [ChatAgentHabitSnapshot] { [] }
    func fetchGoals() async -> [ChatAgentGoalSnapshot] { [] }
    func fetchFinance(startDate: Date?, endDate: Date, asOf: Date, budgetKeyword: String?) async throws -> ChatAgentFinanceDataset {
        ChatAgentFinanceDataset(transactions: [], accounts: [], projects: [], objectTagNames: [], budgetSummary: nil)
    }
    func fetchAIVisibleThoughts() async -> [ChatAgentThoughtSnapshot] { [] }
    func fetchAnniversaries(now: Date) async -> [ChatAgentAnniversarySnapshot] { [] }
    func fetchFocusSessions(startDate: Date?, endDate: Date) async -> [ChatAgentFocusSnapshot] { [] }
    func fetchTodayPlan(now: Date, calendar: Calendar) async -> ChatAgentTodayPlanSnapshot {
        ChatAgentTodayPlanSnapshot(stateLabel: "", hasActivePlan: false, focusEntries: [], deferredTaskTitles: [])
    }
    func fetchHealth(startDate: Date, endDate: Date, now: Date) async -> ChatAgentHealthSnapshot {
        ChatAgentHealthSnapshot(
            availability: .unavailableOnPlatform, message: nil,
            totalSteps: nil, avgDailySteps: nil, avgActiveMinutes: nil, avgStandHours: nil,
            latestWeightKg: nil, latestBodyFatPercent: nil, avgRestingHeartRate: nil, avgHrvMs: nil,
            bodyLoadSummary: nil, bodyLoadPeakWindow: nil, bodyLoadCalibration: nil,
            sleepNights: [], workouts: [], moodDistribution: [:], recentMoodRecords: []
        )
    }
}
