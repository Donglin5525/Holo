//
//  NotificationPrimerPolicyTests.swift
//  HoloTests
//
//  通知权限说明页的展示判断与时刻文案（2026-12-02：30 台新设备里 28 台从未被询问）。
//

import UserNotifications
import XCTest
@testable import Holo

final class NotificationPrimerPolicyTests: XCTestCase {

    // MARK: - 是否展示说明页

    func testPresentsForFirstCheckInHabitWithReminderWhenNeverAsked() {
        for mode in [HabitReminderMode.follow, .solo] {
            XCTAssertTrue(NotificationPrimerPolicy.shouldPresent(
                status: .notDetermined, alreadyShown: false, isCheckInHabit: true, reminderMode: mode
            ), "未询问 + 打卡型 + 提醒模式 \(mode) 应展示")
        }
    }

    func testNeverPresentsTwice() {
        XCTAssertFalse(NotificationPrimerPolicy.shouldPresent(
            status: .notDetermined, alreadyShown: true, isCheckInHabit: true, reminderMode: .follow
        ), "说明页只出现一次，拒绝或下滑后不再追问")
    }

    func testSkipsWhenSystemAlreadyDecided() {
        for status in [UNAuthorizationStatus.authorized, .denied, .provisional, .ephemeral] {
            XCTAssertFalse(NotificationPrimerPolicy.shouldPresent(
                status: status, alreadyShown: false, isCheckInHabit: true, reminderMode: .follow
            ), "系统状态 \(status.rawValue) 已决定，说明页没有意义")
        }
    }

    func testSkipsWhenHabitWillNotRemind() {
        XCTAssertFalse(NotificationPrimerPolicy.shouldPresent(
            status: .notDetermined, alreadyShown: false, isCheckInHabit: true, reminderMode: .none
        ), "选了「不提醒」再问要不要提醒会自相矛盾")
        XCTAssertFalse(NotificationPrimerPolicy.shouldPresent(
            status: .notDetermined, alreadyShown: false, isCheckInHabit: false, reminderMode: .follow
        ), "数值型习惯不进习惯提醒，不该出说明页")
    }

    // MARK: - 首次记账后的说明页

    func testBookingPrimerPresentsOnlyWhenNeverAskedAndNeverShown() {
        XCTAssertTrue(NotificationPrimerPolicy.shouldPresentAfterBooking(status: .notDetermined, alreadyShown: false))
        XCTAssertFalse(NotificationPrimerPolicy.shouldPresentAfterBooking(status: .notDetermined, alreadyShown: true),
                       "建习惯时已问过的人，记账后不再重复问")
    }

    func testBookingPrimerSkipsWhenSystemAlreadyDecided() {
        for status in [UNAuthorizationStatus.authorized, .denied, .provisional, .ephemeral] {
            XCTAssertFalse(NotificationPrimerPolicy.shouldPresentAfterBooking(status: status, alreadyShown: false))
        }
    }

    func testPrimerRequestKindMapsToAnalyticsSource() {
        XCTAssertEqual(NotificationPrimerRequest(hour: 20, minute: 30).source, .habitCreated)
        XCTAssertEqual(NotificationPrimerRequest.firstBooking().source, .firstBooking)
        XCTAssertEqual(NotificationPromptSource.firstBooking.rawValue, "first_booking")
    }

    // MARK: - 时刻文案

    func testTimeTextUsesPeriodWordAnd12HourClock() {
        XCTAssertEqual(NotificationPrimerPolicy.timeText(hour: 20, minute: 30), "晚上 8:30")
        XCTAssertEqual(NotificationPrimerPolicy.timeText(hour: 8, minute: 5), "早上 8:05")
        XCTAssertEqual(NotificationPrimerPolicy.timeText(hour: 12, minute: 0), "下午 12:00")
        XCTAssertEqual(NotificationPrimerPolicy.timeText(hour: 0, minute: 15), "凌晨 12:15")
        XCTAssertEqual(NotificationPrimerPolicy.timeText(hour: 18, minute: 0), "晚上 6:00")
    }

    // MARK: - 来源与阶段的埋点口径

    func testPromptSourceAndStageRawValuesAreStable() {
        // rawValue 直接进埋点与后端字典，改名等于换口径
        XCTAssertEqual(NotificationPromptSource.habitCreated.rawValue, "habit_created")
        XCTAssertEqual(NotificationPromptSource.onboardingDoor.rawValue, "onboarding_door")
        XCTAssertEqual(NotificationPromptStage.primerShown.rawValue, "primer_shown")
        XCTAssertEqual(NotificationPromptStage.systemGranted.rawValue, "system_granted")
        XCTAssertEqual(HoloProductEventName.notificationPrompt.rawValue, "notification_prompt")
    }

    // MARK: - V6 引导记好页接管判断

    func testOnboardingPrimerPolicyPresentsOnlyWhenNotDeterminedAndUnshown() {
        XCTAssertTrue(NotificationPrimerPolicy.shouldPresentOnboardingPrimer(status: .notDetermined, alreadyShown: false))
        XCTAssertFalse(NotificationPrimerPolicy.shouldPresentOnboardingPrimer(status: .notDetermined, alreadyShown: true))
        for status in [UNAuthorizationStatus.authorized, .denied, .provisional, .ephemeral] {
            XCTAssertFalse(NotificationPrimerPolicy.shouldPresentOnboardingPrimer(status: status, alreadyShown: false))
        }
    }

    func testOnboardingSuppressionBlocksAutoPrimerAndDeclineMarksShownKey() {
        let suiteName = "NotificationPrimerPolicyTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = NotificationPermissionCoordinator(defaults: defaults)
        CoreDataTestSupport.retain(coordinator)
        coordinator.isSuppressingAutoPrimerForOnboarding = true
        coordinator.presentPrimerAfterFirstBooking()
        coordinator.presentPrimerAfterHabitCreated(isCheckInHabit: true, reminderMode: .follow, soloTime: (20, 30))
        XCTAssertNil(coordinator.primerRequest)

        XCTAssertFalse(defaults.bool(forKey: NotificationPrimerPolicy.shownKey))
        coordinator.declineOnboardingPrimer(source: .onboardingDoor)
        XCTAssertTrue(defaults.bool(forKey: NotificationPrimerPolicy.shownKey))
    }

    func testUpdatePrimerReminderTimeUpdatesRequestAndPersists() {
        let suiteName = "NotificationPrimerPolicyTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var captured: (mode: HabitReminderMode, habitId: UUID?, hour: Int, minute: Int)?
        let habitId = UUID()
        let coordinator = NotificationPermissionCoordinator(defaults: defaults) { mode, id, hour, minute in
            captured = (mode, id, hour, minute)
        }
        CoreDataTestSupport.retain(coordinator)

        coordinator.primerRequest = NotificationPrimerRequest(
            hour: 20,
            minute: 30,
            kind: .habit,
            reminderMode: .solo,
            habitId: habitId
        )
        coordinator.updatePrimerReminderTime(hour: 7, minute: 45)

        XCTAssertEqual(coordinator.primerRequest?.hour, 7)
        XCTAssertEqual(coordinator.primerRequest?.minute, 45)
        XCTAssertEqual(coordinator.primerRequest?.timeText, "早上 7:45")
        XCTAssertEqual(captured?.mode, .solo)
        XCTAssertEqual(captured?.habitId, habitId)
        XCTAssertEqual(captured?.hour, 7)
        XCTAssertEqual(captured?.minute, 45)
    }
}
