//
//  PersonalPaperLogicTests.swift
//  HoloTests
//
//  个人页与设置纸本改版纯逻辑单测：
//  覆盖 HoloUIRollout、PersonalPageSummary、SettingsRowValues、
//  SettingsTimeStepping、PaperToneBand、String.holoSerifSafe 与 GraceStyle.shortName。
//

import XCTest
@testable import Holo

final class PersonalPaperLogicTests: XCTestCase {

    // MARK: - HoloUIRollout

    func testPersonalRolloutDefaultsAndOverrides() {
        let suiteName = "com.holo.tests.rollout.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建隔离 UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(HoloUIRollout.isPersonalV3Enabled(defaults: defaults))

        defaults.set(true, forKey: HoloUIRollout.personalV3Key)
        XCTAssertTrue(HoloUIRollout.isPersonalV3Enabled(defaults: defaults))

        defaults.set(false, forKey: HoloUIRollout.personalV3Key)
        XCTAssertFalse(HoloUIRollout.isPersonalV3Enabled(defaults: defaults))

        // 启动参数传入字符串 "NO" / "YES"
        defaults.set("NO", forKey: HoloUIRollout.personalV3Key)
        XCTAssertFalse(HoloUIRollout.isPersonalV3Enabled(defaults: defaults))

        defaults.set("YES", forKey: HoloUIRollout.personalV3Key)
        XCTAssertTrue(HoloUIRollout.isPersonalV3Enabled(defaults: defaults))

        defaults.set(0 as NSNumber, forKey: HoloUIRollout.personalV3Key)
        XCTAssertFalse(HoloUIRollout.isPersonalV3Enabled(defaults: defaults))
    }

    // MARK: - String.holoSerifSafe

    func testSerifSafeReplacesMathMinus() {
        XCTAssertEqual("\u{2212}¥61.40".holoSerifSafe, "-¥61.40")
        XCTAssertEqual("-¥61.40".holoSerifSafe, "-¥61.40")
    }

    // MARK: - PersonalPageSummary

    func testGoalsValue() {
        XCTAssertEqual(PersonalPageSummary.goalsValue(activeCount: 0), "还没有")
        XCTAssertEqual(PersonalPageSummary.goalsValue(activeCount: -1), "还没有")
        XCTAssertEqual(PersonalPageSummary.goalsValue(activeCount: 1), "1 个进行中")
        XCTAssertEqual(PersonalPageSummary.goalsValue(activeCount: 2), "2 个进行中")
        XCTAssertEqual(PersonalPageSummary.goalsValue(activeCount: 100), "100 个进行中")
    }

    func testMemoryValue() {
        XCTAssertEqual(PersonalPageSummary.memoryValue(automaticEnabled: false, assistedEnabled: false, inboxSummary: ""), "已关闭")
        XCTAssertEqual(PersonalPageSummary.memoryValue(automaticEnabled: false, assistedEnabled: false, inboxSummary: "新记住 2 件"), "已关闭")
        XCTAssertEqual(PersonalPageSummary.memoryValue(automaticEnabled: true, assistedEnabled: true, inboxSummary: ""), "已开启")
        XCTAssertEqual(PersonalPageSummary.memoryValue(automaticEnabled: false, assistedEnabled: true, inboxSummary: ""), "已开启")
        XCTAssertEqual(PersonalPageSummary.memoryValue(automaticEnabled: true, assistedEnabled: false, inboxSummary: ""), "已开启")
        XCTAssertEqual(PersonalPageSummary.memoryValue(automaticEnabled: true, assistedEnabled: true, inboxSummary: "新记住 2 件"), "新记住 2 件")
        XCTAssertEqual(PersonalPageSummary.memoryValue(automaticEnabled: true, assistedEnabled: true, inboxSummary: "待确认 1 件"), "待确认 1 件")
    }

    func testGrowthAndProfileAndNickname() {
        XCTAssertEqual(PersonalPageSummary.growthValue(recordedDays: nil), .hidden)
        XCTAssertEqual(PersonalPageSummary.growthValue(recordedDays: 0), .empty)
        XCTAssertEqual(PersonalPageSummary.growthValue(recordedDays: -3), .empty)
        XCTAssertEqual(PersonalPageSummary.growthValue(recordedDays: 1), .days(1))
        XCTAssertEqual(PersonalPageSummary.growthValue(recordedDays: 227), .days(227))

        XCTAssertEqual(PersonalPageSummary.profileValue(hasProfile: true), "已填写")
        XCTAssertEqual(PersonalPageSummary.profileValue(hasProfile: false), "未填写")

        let setLine = PersonalPageSummary.nicknameLine(rawName: " 小满 ")
        XCTAssertEqual(setLine.lead, "小满")
        XCTAssertEqual(setLine.action, "编辑资料")

        for unset in [nil, "", "   ", "你"] {
            let line = PersonalPageSummary.nicknameLine(rawName: unset)
            XCTAssertEqual(line.lead, "未设置昵称")
            XCTAssertEqual(line.action, "去填写")
        }
    }

    func testShowsGrowHint() {
        XCTAssertTrue(PersonalPageSummary.showsGrowHint(nicknameSet: false, activeGoalCount: 0, hasProfile: false, recordedDays: nil))
        XCTAssertTrue(PersonalPageSummary.showsGrowHint(nicknameSet: false, activeGoalCount: 0, hasProfile: false, recordedDays: 0))
        XCTAssertTrue(PersonalPageSummary.showsGrowHint(nicknameSet: false, activeGoalCount: 0, hasProfile: false, recordedDays: 1))
        XCTAssertFalse(PersonalPageSummary.showsGrowHint(nicknameSet: false, activeGoalCount: 0, hasProfile: false, recordedDays: 2))
        XCTAssertFalse(PersonalPageSummary.showsGrowHint(nicknameSet: true, activeGoalCount: 0, hasProfile: false, recordedDays: nil))
        XCTAssertFalse(PersonalPageSummary.showsGrowHint(nicknameSet: false, activeGoalCount: 1, hasProfile: false, recordedDays: nil))
        XCTAssertFalse(PersonalPageSummary.showsGrowHint(nicknameSet: false, activeGoalCount: 0, hasProfile: true, recordedDays: nil))
    }

    // MARK: - SettingsRowValues

    func testNotificationValue() {
        XCTAssertEqual(SettingsRowValues.notificationValue(authorized: false, dailyEnabled: true, dailyTime: (8, 0), enabledCount: 5), "未开启")
        XCTAssertEqual(SettingsRowValues.notificationValue(authorized: true, dailyEnabled: true, dailyTime: (8, 0), enabledCount: 0), "每天 08:00")
        XCTAssertEqual(SettingsRowValues.notificationValue(authorized: true, dailyEnabled: true, dailyTime: (9, 5), enabledCount: 2), "每天 09:05")
        XCTAssertEqual(SettingsRowValues.notificationValue(authorized: true, dailyEnabled: false, dailyTime: (8, 0), enabledCount: 3), "3 项已开启")
        XCTAssertEqual(SettingsRowValues.notificationValue(authorized: true, dailyEnabled: false, dailyTime: (8, 0), enabledCount: 0), "已关闭")
    }

    func testICloudValueAndHeadlinePriority() {
        let disabled = SettingsRowValues.SyncInput(isCloudKitAvailable: false, hasError: true, isSyncing: true, isInitialSyncPending: true, account: .available)
        XCTAssertEqual(SettingsRowValues.iCloudValue(disabled), "未启用")
        XCTAssertEqual(SettingsRowValues.syncHeadline(disabled).tone, .muted)

        let errorSync = SettingsRowValues.SyncInput(isCloudKitAvailable: true, hasError: true, isSyncing: true, isInitialSyncPending: true, account: .available)
        XCTAssertEqual(SettingsRowValues.iCloudValue(errorSync), "有问题")
        XCTAssertEqual(SettingsRowValues.syncHeadline(errorSync).tone, .problem)

        let syncing = SettingsRowValues.SyncInput(isCloudKitAvailable: true, hasError: false, isSyncing: true, isInitialSyncPending: true, account: .available)
        XCTAssertEqual(SettingsRowValues.iCloudValue(syncing), "同步中")
        XCTAssertEqual(SettingsRowValues.syncHeadline(syncing).tone, .normal)

        let pending = SettingsRowValues.SyncInput(isCloudKitAvailable: true, hasError: false, isSyncing: false, isInitialSyncPending: true, account: .available)
        XCTAssertEqual(SettingsRowValues.iCloudValue(pending), "等待首次同步")

        let synced = SettingsRowValues.SyncInput(isCloudKitAvailable: true, hasError: false, isSyncing: false, isInitialSyncPending: false, account: .available)
        XCTAssertEqual(SettingsRowValues.iCloudValue(synced), "已同步")

        let noAccount = SettingsRowValues.SyncInput(isCloudKitAvailable: true, hasError: false, isSyncing: false, isInitialSyncPending: false, account: .noAccount)
        XCTAssertEqual(SettingsRowValues.iCloudValue(noAccount), "未登录")
        XCTAssertEqual(SettingsRowValues.syncHeadline(noAccount).title, "未登录 iCloud")
        XCTAssertEqual(SettingsRowValues.syncHeadline(noAccount).tone, .muted)

        let checking = SettingsRowValues.SyncInput(isCloudKitAvailable: true, hasError: false, isSyncing: false, isInitialSyncPending: false, account: .other)
        XCTAssertEqual(SettingsRowValues.iCloudValue(checking), "检查中")
    }

    func testSyncLastTimeFormatting() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min)) ?? Date()
        }

        let now = date(2026, 12, 2, 14, 0)
        XCTAssertNil(SettingsRowValues.syncLastTimeText(last: nil, now: now, calendar: calendar))
        XCTAssertEqual(SettingsRowValues.syncLastTimeText(last: date(2026, 12, 2, 9, 12), now: now, calendar: calendar), "今天 09:12")
        XCTAssertEqual(SettingsRowValues.syncLastTimeText(last: date(2026, 12, 1, 23, 50), now: now, calendar: calendar), "昨天 23:50")
        XCTAssertEqual(SettingsRowValues.syncLastTimeText(last: date(2026, 11, 20, 8, 5), now: now, calendar: calendar), "11月20日 08:05")
        XCTAssertEqual(SettingsRowValues.syncLastTimeText(last: date(2025, 12, 31, 8, 0), now: date(2026, 1, 2, 10, 0), calendar: calendar), "2025年12月31日 08:00")
        XCTAssertEqual(SettingsRowValues.syncLastTimeText(last: date(2026, 12, 2, 14, 5), now: now, calendar: calendar), "今天 14:05")
        XCTAssertEqual(SettingsRowValues.syncLastTimeText(last: date(2026, 12, 1, 23, 58), now: date(2026, 12, 2, 0, 5), calendar: calendar), "昨天 23:58")
    }

    func testSingleRowValuesAndShortNames() {
        XCTAssertEqual(SettingsRowValues.appLockValue(enabled: true), "已开启")
        XCTAssertEqual(SettingsRowValues.appLockValue(enabled: false), "未开启")
        XCTAssertEqual(SettingsRowValues.aiConsentValue(granted: true), "已授权")
        XCTAssertEqual(SettingsRowValues.aiConsentValue(granted: false), "未授权")
        XCTAssertNil(SettingsRowValues.thoughtScopeValue(tagCount: nil))
        XCTAssertEqual(SettingsRowValues.thoughtScopeValue(tagCount: 0), "还没有")
        XCTAssertEqual(SettingsRowValues.thoughtScopeValue(tagCount: 3), "3 个标签")
        XCTAssertNil(SettingsRowValues.stickerValue(count: 0))
        XCTAssertEqual(SettingsRowValues.stickerValue(count: 12), "12 个")
        XCTAssertNil(SettingsRowValues.dataRecordsValue(total: nil))
        XCTAssertEqual(SettingsRowValues.dataRecordsValue(total: 428), "428 条记录")
        XCTAssertNil(SettingsRowValues.calendarValue(sourceCount: nil))
        XCTAssertEqual(SettingsRowValues.calendarValue(sourceCount: 0), "未接入")
        XCTAssertEqual(SettingsRowValues.calendarValue(sourceCount: 2), "已接入 2 个")
        XCTAssertEqual(SettingsRowValues.versionValue(short: nil), "-")
        XCTAssertEqual(SettingsRowValues.versionValue(short: "1.2.1"), "1.2.1")
        XCTAssertEqual(SettingsRowValues.appearanceSwatchTitle(.system), "跟随系统")
        XCTAssertEqual(SettingsRowValues.appearanceSwatchTitle(.light), "浅色")
        XCTAssertEqual(SettingsRowValues.appearanceSwatchTitle(.dark), "深色")
        XCTAssertEqual(AppLockSettings.GraceStyle.immediate.shortName, "立即")
        XCTAssertEqual(AppLockSettings.GraceStyle.oneMinute.shortName, "1 分钟")
        XCTAssertEqual(AppLockSettings.GraceStyle.fiveMinutes.shortName, "5 分钟")
    }

    // MARK: - SettingsTimeStepping

    func testTimeStepping() {
        XCTAssertEqual(SettingsTimeStepping.format(minutes: 0), "00:00")
        XCTAssertEqual(SettingsTimeStepping.format(minutes: 1260), "21:00")
        XCTAssertEqual(SettingsTimeStepping.format(minutes: 1439), "23:59")
        XCTAssertEqual(SettingsTimeStepping.format(minutes: 5), "00:05")
        XCTAssertEqual(SettingsTimeStepping.minutes(hour: 21, minute: 0), 1260)
        XCTAssertEqual(SettingsTimeStepping.components(minutes: 1260).hour, 21)
        XCTAssertEqual(SettingsTimeStepping.components(minutes: 1260).minute, 0)
        XCTAssertEqual(SettingsTimeStepping.next(from: 480), 510)
        XCTAssertEqual(SettingsTimeStepping.next(from: 495), 510)
        XCTAssertEqual(SettingsTimeStepping.next(from: 1410), 1410)
        XCTAssertEqual(SettingsTimeStepping.next(from: 1439), 1410)
        XCTAssertEqual(SettingsTimeStepping.previous(from: 480), 450)
        XCTAssertEqual(SettingsTimeStepping.previous(from: 495), 480)
        XCTAssertEqual(SettingsTimeStepping.previous(from: 0), 0)
        XCTAssertEqual(SettingsTimeStepping.previous(from: 10), 0)
    }

    // MARK: - PaperToneBand

    func testPaperToneBand() {
        let hexes = PaperToneBand.cellHexes()
        XCTAssertEqual(hexes.count, 24)
        XCTAssertEqual(hexes[0], "F8F1E3")
        XCTAssertEqual(hexes[4], "F8F1E3")
        XCTAssertEqual(hexes[5], "FDFBF4")
        XCTAssertEqual(hexes[10], "FDFBF4")
        XCTAssertEqual(hexes[11], "FDFCF8")
        XCTAssertEqual(hexes[16], "FDFCF8")
        XCTAssertEqual(hexes[17], "FAF3E6")
        XCTAssertEqual(hexes[22], "F8F1E3")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let d1420 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 14, minute: 20)) ?? Date()
        XCTAssertEqual(PaperToneBand.markerFraction(at: d1420, calendar: calendar), (14.0 + 20.0 / 60.0) / 24.0, accuracy: 1e-6)
        XCTAssertEqual(PaperToneBand.nowLabel(at: d1420, calendar: calendar), "14:20")

        let d0905 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 9, minute: 5)) ?? Date()
        XCTAssertEqual(PaperToneBand.nowLabel(at: d0905, calendar: calendar), "09:05")
    }
}
