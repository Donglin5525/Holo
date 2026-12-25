//
//  StrongReminderModels.swift
//  Holo
//
//  iOS 26 强提醒（AlarmKit）数据模型与本地持久化状态库。
//  不修改 CoreData/CloudKit Schema，零迁移风险；仅在 iOS 26+ 启用。
//

import Combine
import Foundation
import SwiftUI

#if canImport(AlarmKit) && os(iOS)
import AlarmKit
#endif

// MARK: - 强提醒类别

nonisolated enum StrongReminderKind: String, Codable, Hashable, Sendable {
    case task
    case habit

    var displayLabel: String {
        switch self {
        case .task: return String(localized: "任务")
        case .habit: return String(localized: "习惯")
        }
    }

    var primaryActionTitle: String {
        switch self {
        case .task: return String(localized: "去处理")
        case .habit: return String(localized: "去打卡")
        }
    }
}

// MARK: - 铃声风格

nonisolated enum StrongReminderRingtone: String, CaseIterable, Identifiable, Codable, Sendable {
    case classicCall = "classic_call"
    case crispAlarm = "crisp_alarm"
    case gentleFade = "gentle_fade"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classicCall: return String(localized: "经典来电")
        case .crispAlarm: return String(localized: "清脆闹钟")
        case .gentleFade: return String(localized: "柔和渐变")
        }
    }

    var resourceName: String {
        switch self {
        case .classicCall: return "holo_ring_classic_call"
        case .crispAlarm: return "holo_ring_crisp_alarm"
        case .gentleFade: return "holo_ring_gentle_fade"
        }
    }

    var fileName: String {
        "\(resourceName).caf"
    }
}

// MARK: - 默认贪睡间隔

nonisolated enum StrongReminderSnoozeOption: Int, CaseIterable, Identifiable, Codable, Sendable {
    case five = 5
    case ten = 10
    case fifteen = 15

    var id: Int { rawValue }

    var displayTitle: String {
        String(localized: "\(rawValue) 分钟")
    }
}

// MARK: - 授权状态（跨版本安全）

enum StrongReminderAuthorizationStatus: Equatable, Sendable {
    case unsupported
    case notDetermined
    case authorized
    case denied
}

// MARK: - App 内直达闭环载体

struct StrongReminderArrivalPayload: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: StrongReminderKind
    let entityID: UUID
    let title: String
    let scheduledTimeText: String

    init(
        id: UUID = UUID(),
        kind: StrongReminderKind,
        entityID: UUID,
        title: String,
        scheduledTimeText: String
    ) {
        self.id = id
        self.kind = kind
        self.entityID = entityID
        self.title = title
        self.scheduledTimeText = scheduledTimeText
    }
}

// MARK: - 习惯强提醒调度输入

struct StrongHabitScheduleInput: Equatable, Sendable {
    let habitID: UUID
    let name: String
    let hour: Int
    let minute: Int
    let nextFireDates: [Date]
}

// MARK: - AlarmKit Metadata 扩展（实体定义在 StrongReminderAlarmMetadata.swift，主 App 与 HoloWidgets 共享）

#if canImport(AlarmKit) && os(iOS)
@available(iOS 26.0, *)
extension StrongReminderAlarmMetadata {
    var kind: StrongReminderKind {
        StrongReminderKind(rawValue: kindRawValue) ?? .task
    }

    var entityID: UUID? {
        UUID(uuidString: entityIDString)
    }
}
#endif

// MARK: - 持久化存储（可注入 UserDefaults 供单测）

@MainActor
final class StrongReminderStore: ObservableObject {

    static let shared = StrongReminderStore()

    private enum Keys {
        static let taskIDs = "holo.strongReminder.taskIDs"
        static let habitIDs = "holo.strongReminder.habitIDs"
        static let ringtone = "holo.strongReminder.ringtone"
        static let snoozeMinutes = "holo.strongReminder.snoozeMinutes"
        static let scheduledAlarmMap = "holo.strongReminder.scheduledAlarmMap"
    }

    private let defaults: UserDefaults

    @Published private(set) var strongTaskIDs: Set<UUID>
    @Published private(set) var strongHabitIDs: Set<UUID>
    @Published var ringtone: StrongReminderRingtone {
        didSet {
            guard ringtone != oldValue else { return }
            defaults.set(ringtone.rawValue, forKey: Keys.ringtone)
        }
    }
    @Published var snoozeMinutes: Int {
        didSet {
            guard snoozeMinutes != oldValue else { return }
            defaults.set(snoozeMinutes, forKey: Keys.snoozeMinutes)
        }
    }

    /// entityKey（如 "task:<uuid>" / "habit:<uuid>"）→ 已注册的 AlarmKit UUID 列表
    private var scheduledAlarmMap: [String: [String]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedTasks = defaults.stringArray(forKey: Keys.taskIDs) ?? []
        let savedHabits = defaults.stringArray(forKey: Keys.habitIDs) ?? []
        self.strongTaskIDs = Set(savedTasks.compactMap(UUID.init(uuidString:)))
        self.strongHabitIDs = Set(savedHabits.compactMap(UUID.init(uuidString:)))
        self.ringtone = StrongReminderRingtone(
            rawValue: defaults.string(forKey: Keys.ringtone) ?? ""
        ) ?? .classicCall
        let savedSnooze = defaults.integer(forKey: Keys.snoozeMinutes)
        self.snoozeMinutes = StrongReminderSnoozeOption(rawValue: savedSnooze)?.rawValue ?? StrongReminderSnoozeOption.five.rawValue

        if let data = defaults.data(forKey: Keys.scheduledAlarmMap),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            self.scheduledAlarmMap = decoded
        } else {
            self.scheduledAlarmMap = [:]
        }
    }

    nonisolated deinit {}

    // MARK: - 任务开关

    func isTaskEnabled(_ taskID: UUID) -> Bool {
        strongTaskIDs.contains(taskID)
    }

    func setTaskEnabled(_ taskID: UUID, enabled: Bool) {
        if enabled {
            guard strongTaskIDs.insert(taskID).inserted else { return }
        } else {
            guard strongTaskIDs.remove(taskID) != nil else { return }
        }
        persistTaskIDs()
    }

    // MARK: - 习惯开关

    func isHabitEnabled(_ habitID: UUID) -> Bool {
        strongHabitIDs.contains(habitID)
    }

    func setHabitEnabled(_ habitID: UUID, enabled: Bool) {
        if enabled {
            guard strongHabitIDs.insert(habitID).inserted else { return }
        } else {
            guard strongHabitIDs.remove(habitID) != nil else { return }
        }
        persistHabitIDs()
    }

    // MARK: - 闹钟映射管理

    static func entityKey(kind: StrongReminderKind, id: UUID) -> String {
        "\(kind.rawValue):\(id.uuidString)"
    }

    func alarmIDs(for kind: StrongReminderKind, entityID: UUID) -> [UUID] {
        let key = Self.entityKey(kind: kind, id: entityID)
        return (scheduledAlarmMap[key] ?? []).compactMap(UUID.init(uuidString:))
    }

    func setAlarmIDs(_ ids: [UUID], for kind: StrongReminderKind, entityID: UUID) {
        let key = Self.entityKey(kind: kind, id: entityID)
        if ids.isEmpty {
            scheduledAlarmMap.removeValue(forKey: key)
        } else {
            scheduledAlarmMap[key] = ids.map(\.uuidString)
        }
        persistAlarmMap()
    }

    func allScheduledEntityKeys(kind: StrongReminderKind) -> [UUID] {
        let prefix = "\(kind.rawValue):"
        return scheduledAlarmMap.keys.compactMap { key in
            guard key.hasPrefix(prefix) else { return nil }
            return UUID(uuidString: String(key.dropFirst(prefix.count)))
        }
    }

    /// 计算任务提醒对应的未来触发时间（纯函数，便于单测）
    nonisolated static func resolveTaskFireDates(
        reminders: [TaskReminder],
        dueDate: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [Date] {
        var result: [Date] = []
        var seenMinutes: Set<Int> = []
        for reminder in reminders {
            let fireDate: Date?
            if let absolute = reminder.triggerDate {
                fireDate = absolute
            } else if let dueDate {
                fireDate = calendar.date(byAdding: .minute, value: -reminder.offsetMinutes, to: dueDate)
            } else {
                fireDate = nil
            }
            guard let date = fireDate, date > now else { continue }
            let minuteBucket = Int(date.timeIntervalSince1970 / 60)
            if seenMinutes.insert(minuteBucket).inserted {
                result.append(date)
            }
        }
        return result.sorted()
    }

    var summaryText: String {
        "\(ringtone.displayName) · \(snoozeMinutes) 分钟"
    }

    var totalEnabledCount: Int {
        strongTaskIDs.count + strongHabitIDs.count
    }

    // MARK: - Private

    private func persistTaskIDs() {
        defaults.set(strongTaskIDs.map(\.uuidString).sorted(), forKey: Keys.taskIDs)
    }

    private func persistHabitIDs() {
        defaults.set(strongHabitIDs.map(\.uuidString).sorted(), forKey: Keys.habitIDs)
    }

    private func persistAlarmMap() {
        if let encoded = try? JSONEncoder().encode(scheduledAlarmMap) {
            defaults.set(encoded, forKey: Keys.scheduledAlarmMap)
        }
    }
}
