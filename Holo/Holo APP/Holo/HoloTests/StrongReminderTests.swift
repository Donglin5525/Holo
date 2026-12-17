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
}
