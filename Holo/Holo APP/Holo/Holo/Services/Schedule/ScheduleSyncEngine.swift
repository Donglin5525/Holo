//
//  ScheduleSyncEngine.swift
//  Holo
//
//  任务→日历写入引擎（二期「写回去」执行层）
//  对账式同步：ScheduleSyncPlanner 出决策，本引擎采集三方快照、落地操作。
//  多设备一致性：映射经 CloudKit 共享；事件认领以 url 埋的任务 ID 为最终依据；
//  认领不到不重建（宽限后断开）——避免多设备双写。
//

import Foundation
import EventKit
import CoreData
import SwiftUI

@MainActor
final class ScheduleSyncEngine {

    static let shared = ScheduleSyncEngine()

    /// 任务写入日历开关（挂在日历集成总开关之下，默认开——东林拍板「带时间段自动同步」）
    @AppStorage("com.holo.schedule.taskSyncEnabled") var isTaskSyncEnabled: Bool = true

    /// Holo 专属日历名
    static let holoCalendarTitle = "Holo"

    /// 对账防抖
    private static let reconcileDebounce: TimeInterval = 1.0

    private var reconcileTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let calendar = Calendar.current

    private init() {
        // 任务数据变化 → 对账（覆盖所有写任务入口：详情页/Agent/想法转任务…）
        observers.append(NotificationCenter.default.addObserver(
            forName: .todoDataDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            let owner = self
            Task { @MainActor in owner?.scheduleReconcile() }
        })
        // 系统日历变化（含用户在日历 App 改 Holo 日历事件）→ 对账
        observers.append(NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: .main
        ) { [weak self] _ in
            let owner = self
            Task { @MainActor in owner?.scheduleReconcile() }
        })
    }

    // MARK: - 触发

    func scheduleReconcile() {
        reconcileTask?.cancel()
        reconcileTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.reconcileDebounce * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.reconcile()
        }
    }

    /// 立即对账（写入开关开启/回前台时调用，同样经防抖合并）
    func reconcileNow() {
        scheduleReconcile()
    }

    var isReady: Bool {
        ScheduleStore.shared.isEnabled
            && ScheduleStore.shared.authorizationStatus == .fullAccess
            && isTaskSyncEnabled
    }

    // MARK: - 对账主流程

    /// 对账主流程；返回本轮 EventKit 落地结果（同步未就绪时没有对账，返回 nil）
    @discardableResult
    func reconcile() async -> ReconcileResult? {
        guard isReady else { return nil }
        let store = ScheduleStore.shared
        guard let eventStore = await store.ensureEventStoreForSync() else { return nil }
        guard let holoCalendar = ensureHoloCalendar(in: eventStore) else { return nil }

        let tasks = collectTaskSnapshots()
        let events = collectEventSnapshots(in: holoCalendar, store: eventStore)
        let mirrors = collectMirrors()

        let operations = ScheduleSyncPlanner.plan(tasks: tasks, events: events, mirrors: mirrors)

        let result = apply(operations, eventStore: eventStore, holoCalendar: holoCalendar)

        // 本轮认领到的映射刷新确认时间（宽限窗口滚动）
        refreshConfirmations(now: Date())
        return result
    }

    // MARK: - 镜像状态与对账结果（HoloAI 调整日历事件用：改任务 → 本引擎带动事件 → 如实回报）

    /// 任务的日历镜像状态
    enum TaskMirrorStatus: Equatable {
        /// 日历同步未就绪（日历集成关 / 未授权 / 任务写入日历关）：改任务不会动日历
        case syncOff
        /// 任务没有生效中的镜像事件
        case notMirrored
        /// 镜像生效：改任务的标题 / 计划时间段会同步改日历事件
        case mirrored
    }

    /// 一轮对账的 EventKit 落地结果（按任务 ID 记；只记事件侧的建 / 改 / 删，映射簿记类操作不计入）
    struct ReconcileResult: Equatable {
        var applied: Set<UUID> = []
        var failed: Set<UUID> = []
    }

    /// 镜像是否生效的判定（纯函数）：与 ScheduleSyncPlanner「哪种任务变化会触发写事件」同口径
    nonisolated static func mirrorStatus(
        hasPlannedRange: Bool,
        isRemoved: Bool,
        isCompleted: Bool,
        mirrorState: String?,
        syncReady: Bool
    ) -> TaskMirrorStatus {
        guard syncReady else { return .syncOff }
        guard hasPlannedRange, !isRemoved else { return .notMirrored }
        if let mirrorState {
            return mirrorState == "active" ? .mirrored : .notMirrored
        }
        // 没有映射的未完成任务：下一轮对账会建事件（已完成任务不回灌）
        return isCompleted ? .notMirrored : .mirrored
    }

    func mirrorStatus(forTask task: TodoTask) -> TaskMirrorStatus {
        Self.mirrorStatus(
            hasPlannedRange: task.hasPlannedTimeRange,
            isRemoved: task.deletedFlag || task.deletedAt != nil || task.archived,
            isCompleted: task.completed,
            mirrorState: fetchMirror(taskId: task.id)?.state,
            syncReady: isReady
        )
    }

    /// 立即对账（取消防抖）并返回落地结果——供 HoloAI 改完任务后如实回报日历事件是否真的改了
    func reconcileImmediately() async -> ReconcileResult? {
        reconcileTask?.cancel()
        reconcileTask = nil
        return await reconcile()
    }

    /// 映射基线与任务当前值一致——对账后判定「日历事件已反映任务」的依据（updateEvent 成功后会同步刷新基线）
    func isMirrorInSync(taskId: UUID) -> Bool {
        guard let mirror = fetchMirror(taskId: taskId), mirror.state == "active",
              let task = fetchTask(id: taskId) else { return false }
        return task.title == mirror.lastSyncedTitle
            && task.plannedStart == mirror.lastSyncedStart
            && task.plannedEnd == mirror.lastSyncedEnd
    }

    // MARK: - Holo 日历管理

    /// 找或建专属「Holo」日历；iCloud 源优先（事件跨设备），无则本地
    private func ensureHoloCalendar(in store: EKEventStore) -> EKCalendar? {
        let existing = store.calendars(for: .event).first {
            $0.title == Self.holoCalendarTitle && $0.allowsContentModifications
        }
        if let existing { return existing }

        // 被用户改名/删除后重建：允许写入的源里选 iCloud，退而求其次 local
        let source = store.sources.first { $0.sourceType == .calDAV && $0.title.contains("iCloud") }
            ?? store.sources.first { $0.sourceType == .calDAV }
            ?? store.sources.first { $0.sourceType == .local }
        guard let source else { return nil }

        let newCalendar = EKCalendar(for: .event, eventStore: store)
        newCalendar.title = Self.holoCalendarTitle
        newCalendar.source = source
        do {
            try store.saveCalendar(newCalendar, commit: true)
            return newCalendar
        } catch {
            return nil
        }
    }

    // MARK: - 快照采集

    private func collectTaskSnapshots() -> [SyncTaskSnapshot] {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<TodoTask>(entityName: "TodoTask")
        request.predicate = NSPredicate(format: "plannedStart != nil")
        guard let tasks = try? context.fetch(request) else { return [] }
        return tasks.map { task in
            SyncTaskSnapshot(
                taskId: task.id,
                title: task.title,
                plannedStart: task.plannedStart,
                plannedEnd: task.plannedEnd,
                completed: task.completed,
                deleted: task.deletedFlag || task.deletedAt != nil,
                archived: task.archived,
                updatedAt: task.updatedAt
            )
        }
    }

    private func collectEventSnapshots(in holoCalendar: EKCalendar, store: EKEventStore) -> [SyncEventSnapshot] {
        let start = calendar.date(byAdding: .year, value: -3, to: Date()) ?? Date()
        let end = calendar.date(byAdding: .year, value: 3, to: Date()) ?? Date()
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: [holoCalendar])
        return store.events(matching: predicate).map { event in
            SyncEventSnapshot(
                eventIdentifier: event.eventIdentifier,
                claimedTaskId: Self.taskId(fromEventURL: event.url),
                title: event.title ?? "",
                startDate: event.startDate,
                endDate: event.endDate,
                lastModifiedDate: event.lastModifiedDate
            )
        }
    }

    private func collectMirrors() -> [SyncMirrorSnapshot] {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<TaskScheduleMirror>(entityName: "TaskScheduleMirror")
        guard let mirrors = try? context.fetch(request) else { return [] }
        return mirrors.map { mirror in
            SyncMirrorSnapshot(
                taskId: mirror.taskId,
                eventIdentifier: mirror.eventIdentifier,
                state: mirror.state,
                lastSyncedStart: mirror.lastSyncedStart,
                lastSyncedEnd: mirror.lastSyncedEnd,
                lastSyncedTitle: mirror.lastSyncedTitle,
                lastSyncedAt: mirror.lastSyncedAt,
                lastConfirmedAt: mirror.lastConfirmedAt
            )
        }
    }

    /// 事件 url 埋的任务标识：holo-task://<uuid>
    nonisolated static func taskId(fromEventURL url: URL?) -> UUID? {
        ScheduleItem.holoTaskId(fromEventURL: url)
    }

    static func eventURL(for taskId: UUID) -> URL {
        URL(string: "holo-task://\(taskId.uuidString)")!
    }

    // MARK: - 操作落地

    /// 落地对账操作；返回事件侧真正建 / 改 / 删成功与失败的任务（映射簿记类操作不计入）
    private func apply(_ operations: [ScheduleSyncOperation], eventStore: EKEventStore, holoCalendar: EKCalendar) -> ReconcileResult {
        var result = ReconcileResult()
        guard !operations.isEmpty else { return result }
        let context = CoreDataStack.shared.viewContext

        for operation in operations {
            switch operation {
            case .createEvent(let task):
                let event = EKEvent(eventStore: eventStore)
                event.calendar = holoCalendar
                event.title = task.title
                event.startDate = task.plannedStart ?? Date()
                event.endDate = task.plannedEnd ?? Date()
                event.url = Self.eventURL(for: task.taskId)
                do {
                    try eventStore.save(event, span: .thisEvent)
                    let mirror = TaskScheduleMirror(context: context)
                    mirror.id = UUID()
                    mirror.taskId = task.taskId
                    mirror.eventIdentifier = event.eventIdentifier
                    mirror.calendarIdentifier = holoCalendar.calendarIdentifier
                    mirror.lastSyncedStart = task.plannedStart
                    mirror.lastSyncedEnd = task.plannedEnd
                    mirror.lastSyncedTitle = task.title
                    mirror.lastSyncedAt = Date()
                    mirror.lastConfirmedAt = Date()
                    mirror.state = "active"
                    mirror.createdAt = Date()
                    try? context.save()
                    result.applied.insert(task.taskId)
                } catch {
                    result.failed.insert(task.taskId)
                    continue
                }

            case .updateEvent(let task, let eventIdentifier):
                guard let event = eventStore.event(withIdentifier: eventIdentifier) else {
                    result.failed.insert(task.taskId)
                    continue
                }
                event.title = task.title
                event.startDate = task.plannedStart ?? event.startDate
                event.endDate = task.plannedEnd ?? event.endDate
                do {
                    try eventStore.save(event, span: .thisEvent)
                    updateMirror(taskId: task.taskId, context: context) { mirror in
                        mirror.lastSyncedStart = task.plannedStart
                        mirror.lastSyncedEnd = task.plannedEnd
                        mirror.lastSyncedTitle = task.title
                        mirror.lastSyncedAt = Date()
                    }
                    result.applied.insert(task.taskId)
                } catch {
                    result.failed.insert(task.taskId)
                    continue
                }

            case .updateTask(let taskId, let title, let plannedStart, let plannedEnd):
                // 回流任务：不触发通知循环（repository.updateTask 会发 todoDataDidChange → 防抖后再对账为 no-op）
                guard let task = fetchTask(id: taskId) else { continue }
                try? TodoRepository.shared.updateTask(
                    task,
                    title: title,
                    plannedTime: .set(start: plannedStart, end: plannedEnd)
                )
                updateMirror(taskId: taskId, context: context) { mirror in
                    mirror.lastSyncedStart = plannedStart
                    mirror.lastSyncedEnd = plannedEnd
                    mirror.lastSyncedTitle = title
                    mirror.lastSyncedAt = Date()
                }

            case .deleteEventAndMirror(let eventIdentifier, let taskId):
                if let event = eventStore.event(withIdentifier: eventIdentifier) {
                    do {
                        try eventStore.remove(event, span: .thisEvent)
                        result.applied.insert(taskId)
                    } catch {
                        result.failed.insert(taskId)
                    }
                }
                if let mirror = fetchMirror(taskId: taskId) {
                    context.delete(mirror)
                    try? context.save()
                }

            case .disconnectMirror(let taskId):
                updateMirror(taskId: taskId, context: context) { mirror in
                    mirror.state = "disconnected"
                    mirror.lastSyncedAt = Date()
                }
                // 设计稿：断开轻提示一次（断开后 state=disconnected 不再进对账，天然只提示这一回）
                let taskTitle = fetchTask(id: taskId)?.title ?? String(localized: "任务")
                HoloToastCenter.shared.show(String(localized: "「\(taskTitle)」的日历事件已删除，任务保留、同步已断开"), type: .warning)

            case .detachCrossDayMirror(let taskId, let eventIdentifier):
                // 事件被改成跨天：任务计划时间段（当天时间块语义）一并清掉，撤镜像；任务本体保留
                if let event = eventStore.event(withIdentifier: eventIdentifier) {
                    do {
                        try eventStore.remove(event, span: .thisEvent)
                        result.applied.insert(taskId)
                    } catch {
                        result.failed.insert(taskId)
                    }
                }
                let detachedTask = fetchTask(id: taskId)
                if let task = detachedTask {
                    try? TodoRepository.shared.updateTask(task, plannedTime: .clear)
                }
                if let mirror = fetchMirror(taskId: taskId) {
                    context.delete(mirror)
                    try? context.save()
                }
                let taskTitle = detachedTask?.title ?? String(localized: "任务")
                HoloToastCenter.shared.show(String(localized: "「\(taskTitle)」的事件已改为跨天，超出任务时间块范围，已解除同步"), type: .warning)
            }
        }
        return result
    }

    // MARK: - 持久化辅助

    private func updateMirror(taskId: UUID, context: NSManagedObjectContext, _ mutate: (TaskScheduleMirror) -> Void) {
        guard let mirror = fetchMirror(taskId: taskId) else { return }
        mutate(mirror)
        try? context.save()
    }

    private func fetchMirror(taskId: UUID) -> TaskScheduleMirror? {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<TaskScheduleMirror>(entityName: "TaskScheduleMirror")
        request.predicate = NSPredicate(format: "taskId == %@", taskId as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    private func fetchTask(id: UUID) -> TodoTask? {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<TodoTask>(entityName: "TodoTask")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    /// 本轮认领到的 active 映射统一刷新确认时间
    private func refreshConfirmations(now: Date) {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<TaskScheduleMirror>(entityName: "TaskScheduleMirror")
        request.predicate = NSPredicate(format: "state == %@ AND lastConfirmedAt < %@", "active", now as NSDate)
        guard let mirrors = try? context.fetch(request), !mirrors.isEmpty else { return }
        mirrors.forEach { $0.lastConfirmedAt = now }
        try? context.save()
    }
}
