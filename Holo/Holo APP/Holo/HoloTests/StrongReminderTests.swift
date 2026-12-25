//
//  StrongReminderTests.swift
//  HoloTests
//
//  iOS 26 强提醒数据模型、持久化、触发时间解析与铃声资源完整性单测。
//

import Foundation
import XCTest
@testable import Holo

@MainActor
final class StrongReminderTests: XCTestCase {

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let name = "com.holo.tests.strongReminder.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: name) ?? .standard
        ud.removePersistentDomain(forName: name)
        return (ud, name)
    }

    func testStoreDefaultsAndPersistence() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = StrongReminderStore(defaults: defaults)
        XCTAssertEqual(store.ringtone, .classicCall)
        XCTAssertEqual(store.snoozeMinutes, 5)
        XCTAssertEqual(store.totalEnabledCount, 0)

        let taskID = UUID()
        let habitID = UUID()
        store.setTaskEnabled(taskID, enabled: true)
        store.setHabitEnabled(habitID, enabled: true)
        store.ringtone = .gentleFade
        store.snoozeMinutes = 10

        XCTAssertTrue(store.isTaskEnabled(taskID))
        XCTAssertTrue(store.isHabitEnabled(habitID))
        XCTAssertEqual(store.totalEnabledCount, 2)

        // 重新实例化验证持久化恢复
        let reloaded = StrongReminderStore(defaults: defaults)
        XCTAssertTrue(reloaded.isTaskEnabled(taskID))
        XCTAssertTrue(reloaded.isHabitEnabled(habitID))
        XCTAssertEqual(reloaded.ringtone, .gentleFade)
        XCTAssertEqual(reloaded.snoozeMinutes, 10)

        reloaded.setTaskEnabled(taskID, enabled: false)
        XCTAssertFalse(reloaded.isTaskEnabled(taskID))
        XCTAssertEqual(reloaded.totalEnabledCount, 1)
    }

    func testAlarmIDMappingLifecycle() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = StrongReminderStore(defaults: defaults)
        let taskID = UUID()
        let alarmA = UUID()
        let alarmB = UUID()

        store.setAlarmIDs([alarmA, alarmB], for: .task, entityID: taskID)
        XCTAssertEqual(store.alarmIDs(for: .task, entityID: taskID), [alarmA, alarmB])
        XCTAssertEqual(store.allScheduledEntityKeys(kind: .task), [taskID])
        XCTAssertTrue(store.allScheduledEntityKeys(kind: .habit).isEmpty)

        // 清空映射
        store.setAlarmIDs([], for: .task, entityID: taskID)
        XCTAssertTrue(store.alarmIDs(for: .task, entityID: taskID).isEmpty)
        XCTAssertTrue(store.allScheduledEntityKeys(kind: .task).isEmpty)
    }

    func testResolveTaskFireDatesFiltersPastAndDeduplicatesByMinute() {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let due = now.addingTimeInterval(3600) // +60 min

        let rel15 = TaskReminder(offsetMinutes: 15) // +45 min
        let rel120Past = TaskReminder(offsetMinutes: 120) // -60 min (past)
        let absFuture = TaskReminder(triggerDate: now.addingTimeInterval(1800)) // +30 min
        let absDupSameMinute = TaskReminder(triggerDate: now.addingTimeInterval(1805)) // same minute bucket as absFuture
        let absPast = TaskReminder(triggerDate: now.addingTimeInterval(-60)) // past

        let dates = StrongReminderStore.resolveTaskFireDates(
            reminders: [rel15, rel120Past, absFuture, absDupSameMinute, absPast],
            dueDate: due,
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(dates.count, 2)
        XCTAssertLessThan(dates[0], dates[1])
        XCTAssertEqual(Int(dates[0].timeIntervalSince(now) / 60), 30)
        XCTAssertEqual(Int(dates[1].timeIntervalSince(now) / 60), 45)
    }

    func testResolveTaskFireDatesSkipsRelativeWithoutDueDate() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rel = TaskReminder(offsetMinutes: 15)
        let dates = StrongReminderStore.resolveTaskFireDates(
            reminders: [rel],
            dueDate: nil,
            now: now
        )
        XCTAssertTrue(dates.isEmpty)
    }

    func testAllRingtoneAudioFilesExistInMainBundle() {
        for ringtone in StrongReminderRingtone.allCases {
            let url = Bundle.main.url(forResource: ringtone.resourceName, withExtension: "caf")
            XCTAssertNotNil(url, "缺少铃声资源文件: \(ringtone.fileName)")
        }
    }

    func testConcurrentTaskAlarmSchedulingLeavesNoOrphanAlarms() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = StrongReminderStore(defaults: defaults)
        let taskID = UUID()
        store.setTaskEnabled(taskID, enabled: true)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let due = now.addingTimeInterval(3600) // +60 min

        var activeAlarms: [UUID: Date] = [:]
        var firstScheduleContinuation: CheckedContinuation<Void, Never>?
        var callCount = 0

        let scheduler = StrongReminderScheduler(
            store: store,
            scheduleExecutor: { alarmID, fireDate, _, _, _, _ in
                callCount += 1
                if callCount == 1 {
                    // 第一次排期（提前 15 分钟）挂起，让第二次排期（准点）插队完成
                    await withCheckedContinuation { cont in
                        firstScheduleContinuation = cont
                    }
                }
                activeAlarms[alarmID] = fireDate
                return true
            },
            cancelExecutor: { ids in
                for id in ids {
                    activeAlarms.removeValue(forKey: id)
                }
            }
        )

        // 排期 1：提前 15 分钟（+45 min）
        let firstTask = Task {
            await scheduler.scheduleTaskAlarms(
                taskID: taskID,
                title: "下楼去充电",
                dueDate: due,
                reminders: [TaskReminder(offsetMinutes: 15)],
                now: now
            )
        }

        // 等排期 1 进入挂起点
        while firstScheduleContinuation == nil {
            await Task.yield()
        }

        // 排期 2：准点（+60 min）插队完成
        let secondHandled = await scheduler.scheduleTaskAlarms(
            taskID: taskID,
            title: "下楼去充电",
            dueDate: due,
            reminders: [TaskReminder(offsetMinutes: 0)],
            now: now
        )
        XCTAssertTrue(secondHandled)

        // 放行排期 1，模拟慢排期后返回
        firstScheduleContinuation?.resume()
        let firstHandled = await firstTask.value
        XCTAssertFalse(firstHandled, "已被更新代际取代的旧排期应主动放弃")

        // 系统中只能存活 1 个闹钟，且必须是排期 2 的准点闹钟，绝不残留孤儿闹钟
        let storedIDs = store.alarmIDs(for: .task, entityID: taskID)
        XCTAssertEqual(storedIDs.count, 1)
        XCTAssertEqual(activeAlarms.count, 1)
        XCTAssertEqual(activeAlarms[storedIDs[0]], due)
    }

    func testCancelTaskAlarmsCancelsInFlightSchedule() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = StrongReminderStore(defaults: defaults)
        let taskID = UUID()
        store.setTaskEnabled(taskID, enabled: true)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let due = now.addingTimeInterval(3600)

        var activeAlarms: [UUID: Date] = [:]
        var scheduleContinuation: CheckedContinuation<Void, Never>?

        let scheduler = StrongReminderScheduler(
            store: store,
            scheduleExecutor: { alarmID, fireDate, _, _, _, _ in
                await withCheckedContinuation { cont in
                    scheduleContinuation = cont
                }
                activeAlarms[alarmID] = fireDate
                return true
            },
            cancelExecutor: { ids in
                for id in ids {
                    activeAlarms.removeValue(forKey: id)
                }
            }
        )

        let scheduleTask = Task {
            await scheduler.scheduleTaskAlarms(
                taskID: taskID,
                title: "下楼去充电",
                dueDate: due,
                reminders: [TaskReminder(offsetMinutes: 15)],
                now: now
            )
        }

        while scheduleContinuation == nil {
            await Task.yield()
        }

        // 在排期飞行途中取消任务闹钟
        scheduler.cancelTaskAlarms(taskID: taskID)
        scheduleContinuation?.resume()

        let handled = await scheduleTask.value
        XCTAssertFalse(handled)
        XCTAssertTrue(activeAlarms.isEmpty, "飞行途中被取消的排期不应遗留任何存活闹钟")
        XCTAssertTrue(store.alarmIDs(for: .task, entityID: taskID).isEmpty)
    }
}
