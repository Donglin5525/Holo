//
//  StrongReminderScheduler.swift
//  Holo
//
//  iOS 26 强提醒调度器：统一封装 AlarmKit 授权、任务/习惯闹钟排期、
//  取消与重排、App 内直达闭环承接及铃声试听。
//  iOS 17–25 及 macOS 上自动降级为不可用，不触发任何 AlarmKit 调用。
//

import AVFoundation
import Combine
import Foundation
import OSLog
import SwiftUI

#if canImport(AlarmKit) && os(iOS)
import ActivityKit
import AlarmKit
import AppIntents
#endif

// MARK: - 锁屏点击「去打卡 / 去处理」后拉起 Holo 的 AppIntent

#if canImport(AlarmKit) && os(iOS)
@available(iOS 26.0, *)
struct StrongReminderOpenIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "打开 Holo 处理强提醒"
    static var openAppWhenRun: Bool = true

    @Parameter(title: "闹钟标识")
    var alarmIDString: String

    @Parameter(title: "类型")
    var kindRawValue: String

    @Parameter(title: "事项标识")
    var entityIDString: String

    @Parameter(title: "标题")
    var itemTitle: String

    @Parameter(title: "时间")
    var scheduledTimeText: String

    init() {
        self.alarmIDString = ""
        self.kindRawValue = StrongReminderKind.task.rawValue
        self.entityIDString = ""
        self.itemTitle = ""
        self.scheduledTimeText = ""
    }

    init(
        alarmID: UUID,
        kind: StrongReminderKind,
        entityID: UUID,
        title: String,
        scheduledTimeText: String
    ) {
        self.alarmIDString = alarmID.uuidString
        self.kindRawValue = kind.rawValue
        self.entityIDString = entityID.uuidString
        self.itemTitle = title
        self.scheduledTimeText = scheduledTimeText
    }

    func perform() async throws -> some IntentResult {
        if let alarmID = UUID(uuidString: alarmIDString) {
            try? AlarmManager.shared.stop(id: alarmID)
        }
        let kind = StrongReminderKind(rawValue: kindRawValue) ?? .task
        if let alarmID = UUID(uuidString: alarmIDString) {
            let key = HoloProductAnalytics.operationKey(alarmID)
            ReminderFollowup.open(.init(key: key, kind: kind.rawValue, openedAt: Date()))
            HoloProductAnalytics.shared.track(.notificationOpened, ["reminder": key, "kind": kind.rawValue, "source": "alarm", "action": "stop"])
        }
        if let entityID = UUID(uuidString: entityIDString) {
            let payload = StrongReminderArrivalPayload(
                kind: kind,
                entityID: entityID,
                title: itemTitle,
                scheduledTimeText: scheduledTimeText
            )
            await MainActor.run {
                StrongReminderScheduler.shared.presentArrival(payload)
            }
        }
        return .result()
    }
}
#endif

// MARK: - 强提醒调度器

@MainActor
final class StrongReminderScheduler: ObservableObject {

    static let shared = StrongReminderScheduler()

    private static let logger = Logger(subsystem: "com.holo.app", category: "StrongReminder")

    /// 当前设备是否支持 iOS 26 强提醒
    static var isPlatformSupported: Bool {
        #if canImport(AlarmKit) && os(iOS)
        if #available(iOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    @Published private(set) var authorizationStatus: StrongReminderAuthorizationStatus = .unsupported
    @Published var pendingArrival: StrongReminderArrivalPayload?

    let store: StrongReminderStore

    /// 每个实体（"task:<uuid>" / "habit:<uuid>"）的排期代际号：
    /// 用于拦截并发排期交错时后发先至/先发后至遗留的「孤儿闹钟」。
    private var scheduleGenerations: [String: UInt64] = [:]

    /// 可注入的底层闹钟排期/取消执行器（生产默认直连系统 AlarmKit，单测可注入内存桩验证并发防重）。
    typealias AlarmScheduleExecutor = @MainActor (UUID, Date, StrongReminderKind, UUID, String, String) async -> Bool
    typealias AlarmCancelExecutor = @MainActor ([UUID]) -> Void

    private let scheduleExecutor: AlarmScheduleExecutor?
    private let cancelExecutor: AlarmCancelExecutor?

    private var previewPlayer: AVAudioPlayer?
    private var previewStopTask: Task<Void, Never>?

    init(
        store: StrongReminderStore = .shared,
        scheduleExecutor: AlarmScheduleExecutor? = nil,
        cancelExecutor: AlarmCancelExecutor? = nil
    ) {
        self.store = store
        self.scheduleExecutor = scheduleExecutor
        self.cancelExecutor = cancelExecutor
        if scheduleExecutor != nil {
            self.authorizationStatus = .authorized
        } else {
            refreshAuthorizationStatus()
        }
    }

    private func bumpGeneration(for kind: StrongReminderKind, entityID: UUID) -> UInt64 {
        let key = StrongReminderStore.entityKey(kind: kind, id: entityID)
        let next = (scheduleGenerations[key] ?? 0) &+ 1
        scheduleGenerations[key] = next
        return next
    }

    private func isCurrentGeneration(_ generation: UInt64, for kind: StrongReminderKind, entityID: UUID) -> Bool {
        let key = StrongReminderStore.entityKey(kind: kind, id: entityID)
        return scheduleGenerations[key] == generation
    }

    private var isSchedulerAvailable: Bool {
        scheduleExecutor != nil || Self.isPlatformSupported
    }

    nonisolated deinit {}

    // MARK: - 权限管理

    func refreshAuthorizationStatus() {
        if scheduleExecutor != nil {
            authorizationStatus = .authorized
            return
        }
        #if canImport(AlarmKit) && os(iOS)
        if #available(iOS 26.0, *) {
            switch AlarmManager.shared.authorizationState {
            case .authorized:
                authorizationStatus = .authorized
            case .denied:
                authorizationStatus = .denied
            case .notDetermined:
                authorizationStatus = .notDetermined
            @unknown default:
                authorizationStatus = .notDetermined
            }
            return
        }
        #endif
        authorizationStatus = .unsupported
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        #if canImport(AlarmKit) && os(iOS)
        if #available(iOS 26.0, *) {
            do {
                let state = try await AlarmManager.shared.requestAuthorization()
                refreshAuthorizationStatus()
                return state == .authorized
            } catch {
                Self.logger.error("请求系统闹钟权限失败：\(error.localizedDescription, privacy: .public)")
                refreshAuthorizationStatus()
                return false
            }
        }
        #endif
        authorizationStatus = .unsupported
        return false
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorized
    }

    // MARK: - 任务强提醒调度

    /// 为任务排期 AlarmKit 强提醒；返回 true 表示已由强提醒接管（调用方可跳过重复普通推送）。
    @discardableResult
    func scheduleTaskAlarms(
        taskID: UUID,
        title: String,
        dueDate: Date?,
        reminders: [TaskReminder],
        now: Date = Date()
    ) async -> Bool {
        guard isSchedulerAvailable else { return false }
        refreshAuthorizationStatus()
        guard store.isTaskEnabled(taskID) else {
            cancelTaskAlarms(taskID: taskID)
            return false
        }
        guard isAuthorized else { return false }

        // 递增代际号并先清旧闹钟：若有并发的旧排期尚未结束，醒来后会自动撤回自己注册的过时闹钟
        let generation = bumpGeneration(for: .task, entityID: taskID)
        cancelStoredAlarms(kind: .task, entityID: taskID)

        let fireDates = StrongReminderStore.resolveTaskFireDates(
            reminders: reminders,
            dueDate: dueDate,
            now: now
        )
        guard !fireDates.isEmpty else { return true }

        var scheduledIDs: [UUID] = []
        for fireDate in fireDates {
            guard isCurrentGeneration(generation, for: .task, entityID: taskID) else {
                cancelAlarmIDs(scheduledIDs)
                return false
            }
            let alarmID = UUID()
            let timeText = Self.formatTime(fireDate)
            let scheduled = await performScheduleFixedAlarm(
                alarmID: alarmID,
                fireDate: fireDate,
                kind: .task,
                entityID: taskID,
                title: title,
                scheduledTimeText: timeText
            )
            // await 回来后若已被更新的排期或取消抢占，立即撤销刚注册的过时闹钟，杜绝孤儿闹钟
            guard isCurrentGeneration(generation, for: .task, entityID: taskID) else {
                var staleIDs = scheduledIDs
                if scheduled { staleIDs.append(alarmID) }
                cancelAlarmIDs(staleIDs)
                return false
            }
            if scheduled {
                scheduledIDs.append(alarmID)
                store.setAlarmIDs(scheduledIDs, for: .task, entityID: taskID)
            }
        }
        store.setAlarmIDs(scheduledIDs, for: .task, entityID: taskID)
        return !scheduledIDs.isEmpty
    }

    func cancelTaskAlarms(taskID: UUID) {
        _ = bumpGeneration(for: .task, entityID: taskID)
        cancelStoredAlarms(kind: .task, entityID: taskID)
    }

    private func cancelStoredAlarms(kind: StrongReminderKind, entityID: UUID) {
        let existing = store.alarmIDs(for: kind, entityID: entityID)
        cancelAlarmIDs(existing)
        store.setAlarmIDs([], for: kind, entityID: entityID)
    }

    private func performScheduleFixedAlarm(
        alarmID: UUID,
        fireDate: Date,
        kind: StrongReminderKind,
        entityID: UUID,
        title: String,
        scheduledTimeText: String
    ) async -> Bool {
        if let scheduleExecutor {
            return await scheduleExecutor(alarmID, fireDate, kind, entityID, title, scheduledTimeText)
        }
        #if canImport(AlarmKit) && os(iOS)
        if #available(iOS 26.0, *) {
            return await scheduleFixedAlarm(
                alarmID: alarmID,
                fireDate: fireDate,
                kind: kind,
                entityID: entityID,
                title: title,
                scheduledTimeText: scheduledTimeText
            )
        }
        #endif
        return false
    }

    func disableTaskStrongReminder(taskID: UUID) {
        store.setTaskEnabled(taskID, enabled: false)
        cancelTaskAlarms(taskID: taskID)
    }

    // MARK: - 习惯强提醒调度

    /// 同步所有打卡型单独时间习惯的强提醒闹钟。
    /// 返回已由 AlarmKit 接管的 habitID 集合，供 HabitReminderScheduler 跳过重复普通推送。
    func syncHabitAlarms(
        inputs: [StrongHabitScheduleInput],
        isGlobalHabitReminderEnabled: Bool
    ) async -> Set<UUID> {
        guard Self.isPlatformSupported else { return [] }
        refreshAuthorizationStatus()

        let previouslyScheduled = Set(store.allScheduledEntityKeys(kind: .habit))
        guard isGlobalHabitReminderEnabled, isAuthorized else {
            for habitID in previouslyScheduled {
                cancelHabitAlarms(habitID: habitID)
            }
            return []
        }

        let inputMap = Dictionary(inputs.map { ($0.habitID, $0) }, uniquingKeysWith: { first, _ in first })
        let activeStrongIDs = store.strongHabitIDs.filter { inputMap[$0] != nil }

        // 取消不再启用或已停用/非 solo 的习惯闹钟
        for oldID in previouslyScheduled where !activeStrongIDs.contains(oldID) {
            cancelHabitAlarms(habitID: oldID)
        }

        var handled: Set<UUID> = []
        if isSchedulerAvailable {
            for habitID in activeStrongIDs {
                guard let input = inputMap[habitID] else { continue }
                let generation = bumpGeneration(for: .habit, entityID: habitID)
                cancelStoredAlarms(kind: .habit, entityID: habitID)
                let timeText = String(format: "%02d:%02d", input.hour, input.minute)

                // 为未来窗口内符合提醒条件的最近日期排期（最多排 7 天，与 HabitReminderScheduler 窗口对齐）
                var scheduledIDs: [UUID] = []
                var superseded = false
                for fireDate in input.nextFireDates.prefix(7) {
                    guard isCurrentGeneration(generation, for: .habit, entityID: habitID) else {
                        superseded = true
                        break
                    }
                    let alarmID = UUID()
                    let ok = await performScheduleFixedAlarm(
                        alarmID: alarmID,
                        fireDate: fireDate,
                        kind: .habit,
                        entityID: habitID,
                        title: input.name,
                        scheduledTimeText: timeText
                    )
                    guard isCurrentGeneration(generation, for: .habit, entityID: habitID) else {
                        var staleIDs = scheduledIDs
                        if ok { staleIDs.append(alarmID) }
                        cancelAlarmIDs(staleIDs)
                        superseded = true
                        break
                    }
                    if ok {
                        scheduledIDs.append(alarmID)
                        store.setAlarmIDs(scheduledIDs, for: .habit, entityID: habitID)
                    }
                }
                if superseded { continue }
                store.setAlarmIDs(scheduledIDs, for: .habit, entityID: habitID)
                if !scheduledIDs.isEmpty || input.nextFireDates.isEmpty {
                    // nextFireDates 为空说明今天已打卡或周期达标，同样视为已接管，不发普通推送
                    handled.insert(habitID)
                }
            }
        }
        return handled
    }

    func cancelHabitAlarms(habitID: UUID) {
        _ = bumpGeneration(for: .habit, entityID: habitID)
        cancelStoredAlarms(kind: .habit, entityID: habitID)
    }

    func disableHabitStrongReminder(habitID: UUID) {
        store.setHabitEnabled(habitID, enabled: false)
        cancelHabitAlarms(habitID: habitID)
    }

    // MARK: - 顺延闹钟（App 内直达卡「10 分钟后再响」）

    func scheduleQuickSnooze(for payload: StrongReminderArrivalPayload, minutes: Int = 10) async {
        guard Self.isPlatformSupported else { return }
        refreshAuthorizationStatus()
        guard isAuthorized else { return }

        #if canImport(AlarmKit) && os(iOS)
        if #available(iOS 26.0, *) {
            let fireDate = Date().addingTimeInterval(TimeInterval(minutes * 60))
            let alarmID = UUID()
            let ok = await scheduleFixedAlarm(
                alarmID: alarmID,
                fireDate: fireDate,
                kind: payload.kind,
                entityID: payload.entityID,
                title: payload.title,
                scheduledTimeText: Self.formatTime(fireDate)
            )
            if ok {
                var current = store.alarmIDs(for: payload.kind, entityID: payload.entityID)
                current.append(alarmID)
                store.setAlarmIDs(current, for: payload.kind, entityID: payload.entityID)
            }
        }
        #endif
    }

    // MARK: - 全局配置变更后全量重排

    func rescheduleAllActiveAlarms() async {
        guard Self.isPlatformSupported else { return }
        refreshAuthorizationStatus()
        guard isAuthorized else { return }

        // 重排已开启强提醒的未完成任务
        let tasks = TodoRepository.shared.activeTasks.filter { !$0.completed && $0.deletedAt == nil }
        for task in tasks where store.isTaskEnabled(task.id) {
            let reminders = task.remindersArray
            if !reminders.isEmpty {
                await scheduleTaskAlarms(
                    taskID: task.id,
                    title: task.title,
                    dueDate: task.dueDate,
                    reminders: reminders
                )
            }
        }

        // 重排习惯强提醒（通过 HabitReminderScheduler 统一窗口刷新）
        HabitReminderScheduler.shared.refresh()
    }

    // MARK: - App 内直达闭环

    func presentArrival(_ payload: StrongReminderArrivalPayload) {
        pendingArrival = payload
    }

    func dismissArrival() {
        pendingArrival = nil
    }

    // MARK: - 铃声试听

    func previewRingtone(_ ringtone: StrongReminderRingtone) {
        stopPreview()
        guard let url = Bundle.main.url(forResource: ringtone.resourceName, withExtension: "caf") else {
            Self.logger.warning("未找到铃声资源：\(ringtone.fileName, privacy: .public)")
            return
        }
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            player.play()
            previewPlayer = player
            previewStopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.6))
                guard !Task.isCancelled else { return }
                self?.stopPreview()
            }
        } catch {
            Self.logger.error("铃声试听失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    func stopPreview() {
        previewStopTask?.cancel()
        previewStopTask = nil
        previewPlayer?.stop()
        previewPlayer = nil
    }

    // MARK: - AlarmKit 底层封装

    #if canImport(AlarmKit) && os(iOS)
    @available(iOS 26.0, *)
    private func scheduleFixedAlarm(
        alarmID: UUID,
        fireDate: Date,
        kind: StrongReminderKind,
        entityID: UUID,
        title: String,
        scheduledTimeText: String
    ) async -> Bool {
        let snoozeSeconds = TimeInterval(store.snoozeMinutes * 60)
        let snoozeButton = AlarmButton(
            text: LocalizedStringResource(stringLiteral: "\(store.snoozeMinutes) 分钟后再叫我"),
            textColor: .white,
            systemImageName: "clock.arrow.circlepath"
        )

        let alertPresentation: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alertPresentation = AlarmPresentation.Alert(
                title: LocalizedStringResource(stringLiteral: title),
                secondaryButton: snoozeButton,
                secondaryButtonBehavior: .countdown
            )
        } else {
            let stopButton = AlarmButton(
                text: LocalizedStringResource(stringLiteral: kind.primaryActionTitle),
                textColor: .white,
                systemImageName: "checkmark.circle"
            )
            alertPresentation = AlarmPresentation.Alert(
                title: LocalizedStringResource(stringLiteral: title),
                stopButton: stopButton,
                secondaryButton: snoozeButton,
                secondaryButtonBehavior: .countdown
            )
        }

        let countdownPresentation = AlarmPresentation.Countdown(
            title: LocalizedStringResource(stringLiteral: title)
        )

        let presentation = AlarmPresentation(
            alert: alertPresentation,
            countdown: countdownPresentation
        )

        let metadata = StrongReminderAlarmMetadata(
            kindRawValue: kind.rawValue,
            entityIDString: entityID.uuidString,
            title: title,
            scheduledTimeText: scheduledTimeText
        )

        let attributes = AlarmAttributes<StrongReminderAlarmMetadata>(
            presentation: presentation,
            metadata: metadata,
            tintColor: Color.holoPrimary
        )

        let stopIntent = StrongReminderOpenIntent(
            alarmID: alarmID,
            kind: kind,
            entityID: entityID,
            title: title,
            scheduledTimeText: scheduledTimeText
        )

        let configuration = AlarmManager.AlarmConfiguration<StrongReminderAlarmMetadata>(
            countdownDuration: Alarm.CountdownDuration(preAlert: nil, postAlert: snoozeSeconds),
            schedule: .fixed(fireDate),
            attributes: attributes,
            stopIntent: stopIntent,
            sound: .named(store.ringtone.fileName)
        )

        var fields = ["reminder": HoloProductAnalytics.operationKey(alarmID), "kind": kind.rawValue,
                      "source": "alarm", "dueMinute": String(Int(fireDate.timeIntervalSince1970 / 60))]
        do {
            _ = try await AlarmManager.shared.schedule(id: alarmID, configuration: configuration)
            fields["result"] = "scheduled"
            HoloProductAnalytics.shared.track(.notificationSchedule, fields)
            Self.logger.info("已排期强提醒：\(title, privacy: .public) @ \(scheduledTimeText, privacy: .public)")
            return true
        } catch {
            fields["result"] = "failed"
            HoloProductAnalytics.shared.track(.notificationSchedule, fields)
            Self.logger.error("排期强提醒失败：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }
    #endif

    private func cancelAlarmIDs(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        if let cancelExecutor {
            cancelExecutor(ids)
            return
        }
        #if canImport(AlarmKit) && os(iOS)
        if #available(iOS 26.0, *) {
            for id in ids {
                if (try? AlarmManager.shared.cancel(id: id)) != nil {
                    HoloProductAnalytics.shared.track(.notificationSchedule, [
                        "reminder": HoloProductAnalytics.operationKey(id), "source": "alarm", "result": "cancelled"
                    ])
                }
            }
        }
        #endif
    }

    private static func formatTime(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }
}
