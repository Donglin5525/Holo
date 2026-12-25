//
//  OnboardingDoorFlowCoordinatorTests.swift
//  HoloTests
//
//  新手引导 V6「选一扇门」状态流转与通知接管单测。
//

import CoreData
import XCTest
@testable import Holo

@MainActor
final class OnboardingDoorFlowCoordinatorTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var notificationCoordinator: NotificationPermissionCoordinator!

    override func setUp() async throws {
        suiteName = "OnboardingDoorFlowCoordinatorTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        notificationCoordinator = NotificationPermissionCoordinator(defaults: defaults)
        CoreDataTestSupport.retain(notificationCoordinator)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        notificationCoordinator = nil
    }

    private func makeCoordinator(
        primerAvailable: Bool = true,
        habitReminderTimeUpdater: (@MainActor (OnboardingHabitReminderSnapshot, Int, Int) -> Void)? = nil
    ) -> OnboardingDoorFlowCoordinator {
        let coordinator = OnboardingDoorFlowCoordinator(
            defaults: defaults,
            notificationCoordinator: notificationCoordinator,
            primerAvailabilityCheck: { primerAvailable },
            habitReminderTimeUpdater: habitReminderTimeUpdater
        )
        CoreDataTestSupport.retain(coordinator)
        return coordinator
    }

    func testInitialPresentShowsDoorsAndSuppressesAutoPrimer() {
        let coordinator = makeCoordinator()
        coordinator.presentInitialIfNeeded(deepLinkPending: false)

        XCTAssertTrue(coordinator.isPresented)
        XCTAssertEqual(coordinator.step, .doors)
        XCTAssertTrue(notificationCoordinator.isSuppressingAutoPrimerForOnboarding)
    }

    func testMigratedOldUserNeverPresentsDoors() {
        UserDisplayNameSettings(userDefaults: defaults).markOnboardingCompleted()
        let coordinator = makeCoordinator()
        coordinator.presentInitialIfNeeded(deepLinkPending: false)

        XCTAssertFalse(coordinator.isPresented)
        XCTAssertTrue(defaults.bool(forKey: LightweightOnboardingSettings.completedKey))
    }

    func testSelectAndDismissWithoutSaveReturnsToDoors() {
        let coordinator = makeCoordinator()
        coordinator.presentInitialIfNeeded(deepLinkPending: false)

        coordinator.selectDoor(.thought)
        XCTAssertTrue(coordinator.showThoughtCover)

        coordinator.showThoughtCover = false
        coordinator.handleDoorPresentationDismissed(for: .thought)

        XCTAssertTrue(coordinator.isPresented)
        XCTAssertEqual(coordinator.step, .doors)
        XCTAssertFalse(defaults.bool(forKey: LightweightOnboardingSettings.completedKey))
    }

    func testTraceSwitchDoorAndDismissBeforeAsyncSuccess() async throws {
        let coordinator = makeCoordinator()
        coordinator.presentInitialIfNeeded(deepLinkPending: false)
        coordinator.selectDoor(.goal)
        let first = try XCTUnwrap(coordinator.editorTrace)
        coordinator.handleDoorPresentationDismissed(for: .goal)
        XCTAssertNil(coordinator.editorTrace)
        coordinator.selectDoor(.task)
        let second = try XCTUnwrap(coordinator.editorTrace)
        XCTAssertEqual(first.context["journey"], second.context["journey"])
        XCTAssertNotEqual(first.context["selection"], second.context["selection"])
        coordinator.finishEditorSave()
        coordinator.handleDoorPresentationDismissed(for: .task)
        XCTAssertTrue(second.saved)
        XCTAssertTrue(coordinator.editorTrace === second)
        await coordinator.handleDoorSaved(door: .task)
        XCTAssertNil(coordinator.editorTrace)
    }

    func testSavedDoorMovesToDoneAndRecordAnotherDoesNotLockPrimerShownKey() async {
        let coordinator = makeCoordinator(primerAvailable: true)
        coordinator.presentInitialIfNeeded(deepLinkPending: false)
        coordinator.selectDoor(.money)

        await coordinator.handleDoorSaved(door: .money)

        XCTAssertEqual(coordinator.step, .done(OnboardingDoorCompletion(door: .money, habitReminder: nil)))
        XCTAssertTrue(coordinator.shouldShowNotificationPrimerOnDone)
        XCTAssertTrue(defaults.bool(forKey: LightweightOnboardingSettings.completedKey))
        XCTAssertTrue(defaults.bool(forKey: OnboardingProgressStore.firstRecordCelebrationShownKey))
        XCTAssertFalse(defaults.bool(forKey: NotificationPrimerPolicy.shownKey), "进入记好页不提前封死通知说明机会")

        coordinator.chooseRecordAnother()
        XCTAssertEqual(coordinator.step, .doors)
        XCTAssertFalse(defaults.bool(forKey: NotificationPrimerPolicy.shownKey))
    }

    func testSkipReminderMarksPrimerShownAndOffersAppearance() async {
        let coordinator = makeCoordinator(primerAvailable: true)
        coordinator.presentInitialIfNeeded(deepLinkPending: false)

        await coordinator.handleDoorSaved(door: .task)
        coordinator.chooseSkipReminderAndEnterHome()

        XCTAssertTrue(coordinator.isPresented)
        XCTAssertEqual(coordinator.step, .appearance)
        XCTAssertTrue(defaults.bool(forKey: NotificationPrimerPolicy.shownKey))
    }

    func testStyleCommitsOnlyAfterConfirmationAndDoesNotChangeName() async {
        defaults.set("阿林", forKey: UserDisplayNameSettings.displayNameKey)
        let coordinator = makeCoordinator(primerAvailable: false)
        coordinator.presentInitialIfNeeded(deepLinkPending: false)
        await coordinator.handleDoorSaved(door: .money)
        coordinator.finishJourney()
        XCTAssertEqual(coordinator.step, .appearance)
        XCTAssertNil(defaults.string(forKey: HomeTemplateManager.storageKey))
        coordinator.finishAppearance(.sundial)
        XCTAssertFalse(coordinator.isPresented)
        XCTAssertEqual(defaults.string(forKey: HomeTemplateManager.storageKey), "sundial")
        XCTAssertEqual(defaults.string(forKey: UserDisplayNameSettings.displayNameKey), "阿林")
        coordinator.presentInitialIfNeeded(deepLinkPending: false)
        XCTAssertFalse(coordinator.isPresented)
    }

    func testSkipStylePreservesExistingChoiceAndDoesNotConsumePermission() {
        defaults.set("classic", forKey: HomeTemplateManager.storageKey)
        let coordinator = makeCoordinator()
        coordinator.presentInitialIfNeeded(deepLinkPending: false)
        coordinator.chooseBrowseFirst()
        XCTAssertEqual(coordinator.step, .appearance)
        coordinator.finishAppearance(nil)
        XCTAssertFalse(coordinator.isPresented)
        XCTAssertEqual(defaults.string(forKey: HomeTemplateManager.storageKey), "classic")
        XCTAssertFalse(defaults.bool(forKey: NotificationPrimerPolicy.shownKey))
    }

    func testReopenedJourneyDoesNotAskForStyleAgain() async {
        let coordinator = makeCoordinator(primerAvailable: false)
        coordinator.presentInitialIfNeeded(deepLinkPending: false)
        coordinator.chooseBrowseFirst()
        coordinator.finishAppearance(.moonPhase)
        coordinator.reopenFromActionCard()
        await coordinator.handleDoorSaved(door: .thought)
        coordinator.finishJourney()
        XCTAssertFalse(coordinator.isPresented)
        XCTAssertTrue(coordinator.reopened)
    }

    func testTimelineUsesOnlyVisibleRecords() {
        for day in 1...30 {
            let sample = JourneySample(day: day)
            XCTAssertEqual(sample.records.count, day)
            XCTAssertFalse(sample.finding.title.isEmpty)
            XCTAssertEqual(sample.recordCount, sample.records.flatMap { $0.compactMap { $0 } }.count)
            if day < 30 {
                XCTAssertFalse(sample.finding.lines.joined().contains("二十分钟"))
            }
        }
        XCTAssertEqual(JourneySample(day: 1).recordCount, 2)
        XCTAssertEqual(JourneySample(day: 30).moduleCount, 5)
        XCTAssertEqual(JourneySample(day: 30).recordCount, 82)
        XCTAssertTrue(JourneySample(day: 30).finding.lines.joined().contains("366"))
    }

    func testOneShotUsesTomorrowEvenWhenSelectedTimeIsLaterToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 8)))
        let selected = try XCTUnwrap(calendar.date(bySettingHour: 21, minute: 15, second: 0, of: now))
        let next = try XCTUnwrap(JourneyReminder.tomorrow(at: selected, now: now, calendar: calendar))
        XCTAssertEqual(calendar.dateComponents([.year,.month,.day,.hour,.minute], from: next),
                       DateComponents(year: 2027, month: 1, day: 1, hour: 21, minute: 15))
    }

    func testReadingExampleDoesNotLeakIntoManualCreation() {
        let coordinator = makeCoordinator()
        coordinator.presentInitialIfNeeded(deepLinkPending: false)
        coordinator.selectDoor(.habit, readingExample: true)
        XCTAssertTrue(coordinator.readingExample)
        XCTAssertEqual(coordinator.editorTrace?.context["prefill"], "example")
        coordinator.handleDoorPresentationDismissed(for: .habit)
        coordinator.selectDoor(.habit)
        XCTAssertEqual(coordinator.editorTrace?.context["prefill"], "none")
        XCTAssertFalse(coordinator.readingExample)
    }

    func testBrowseFirstToExternalDestinationSkipsNameStep() {
        let coordinator = makeCoordinator()
        coordinator.presentInitialIfNeeded(deepLinkPending: false)
        coordinator.chooseBrowseFirst(showsNameStep: false)

        XCTAssertFalse(coordinator.isPresented)
        XCTAssertTrue(LightweightOnboardingSettings.didSkipViaBrowse(defaults: defaults))
    }

    func testAlreadyDecidedNotificationHidesPrimerBlockOnDone() async {
        let coordinator = makeCoordinator(primerAvailable: false)
        coordinator.presentInitialIfNeeded(deepLinkPending: false)

        await coordinator.handleDoorSaved(door: .thought)

        XCTAssertFalse(coordinator.shouldShowNotificationPrimerOnDone)
        coordinator.chooseSkipReminderAndEnterHome()
        XCTAssertEqual(coordinator.step, .appearance)
        XCTAssertFalse(defaults.bool(forKey: NotificationPrimerPolicy.shownKey))
    }

    func testHabitReminderSnapshotCopyAndNotificationSourceRules() {
        let checkInFollow = OnboardingHabitReminderSnapshot(isCheckIn: true, reminderMode: .follow, hour: 20, minute: 30)
        XCTAssertTrue(checkInFollow.usesCheckInReminderCopy)
        XCTAssertEqual(OnboardingDoorCompletion(door: .habit, habitReminder: checkInFollow).notificationSource, .habitCreated)

        let checkInSolo = OnboardingHabitReminderSnapshot(isCheckIn: true, reminderMode: .solo, hour: 7, minute: 5)
        XCTAssertTrue(checkInSolo.usesCheckInReminderCopy)
        XCTAssertEqual(checkInSolo.effectiveTimeText, "早上 7:05")

        let checkInDisabled = OnboardingHabitReminderSnapshot(isCheckIn: true, reminderMode: .none, hour: 20, minute: 30)
        XCTAssertFalse(checkInDisabled.usesCheckInReminderCopy)
        XCTAssertEqual(OnboardingDoorCompletion(door: .habit, habitReminder: checkInDisabled).notificationSource, .onboardingDoor)

        let numericHabit = OnboardingHabitReminderSnapshot(isCheckIn: false, reminderMode: .follow, hour: 20, minute: 30)
        XCTAssertFalse(numericHabit.usesCheckInReminderCopy)
        XCTAssertEqual(OnboardingDoorCompletion(door: .habit, habitReminder: numericHabit).notificationSource, .onboardingDoor)
    }

    func testBrowseFirstSetsSkippedFlagAndReopenClearsOnSave() async {
        let coordinator = makeCoordinator(primerAvailable: true)
        coordinator.presentInitialIfNeeded(deepLinkPending: false)
        coordinator.chooseBrowseFirst()

        XCTAssertTrue(coordinator.isPresented)
        XCTAssertEqual(coordinator.step, .appearance)
        XCTAssertTrue(LightweightOnboardingSettings.didSkipViaBrowse(defaults: defaults))
        XCTAssertTrue(defaults.bool(forKey: LightweightOnboardingSettings.completedKey))

        coordinator.finishAppearance(.moonPhase)
        XCTAssertFalse(coordinator.isPresented)

        coordinator.reopenFromActionCard()
        XCTAssertTrue(coordinator.isPresented)
        XCTAssertEqual(coordinator.step, .doors)

        await coordinator.handleDoorSaved(door: .thought)
        XCTAssertFalse(LightweightOnboardingSettings.didSkipViaBrowse(defaults: defaults))
        XCTAssertEqual(coordinator.step, .done(OnboardingDoorCompletion(door: .thought, habitReminder: nil)))
    }

    func testGoalDoorSelectionAndSaveMovesToGoalDoneState() async {
        let coordinator = makeCoordinator(primerAvailable: true)
        coordinator.presentInitialIfNeeded(deepLinkPending: false)

        coordinator.selectDoor(.goal)
        XCTAssertEqual(coordinator.activeDoorSheet, .goal)

        await coordinator.handleDoorSaved(door: .goal)
        let expectedCompletion = OnboardingDoorCompletion(door: .goal, habitReminder: nil)
        XCTAssertEqual(coordinator.step, .done(expectedCompletion))
        XCTAssertEqual(expectedCompletion.notificationSource, .onboardingDoor)
        XCTAssertTrue(coordinator.shouldShowNotificationPrimerOnDone)
    }

    func testUpdateDoneHabitReminderTimeInFollowAndSoloModes() async {
        var updates: [(habitId: UUID?, mode: HabitReminderMode, hour: Int, minute: Int)] = []
        let coordinator = makeCoordinator(primerAvailable: true) { snapshot, hour, minute in
            updates.append((snapshot.habitId, snapshot.reminderMode, hour, minute))
        }
        coordinator.presentInitialIfNeeded(deepLinkPending: false)

        // 1. follow 模式修改时间：文案更新且回写回调携带 follow
        let followSnapshot = OnboardingHabitReminderSnapshot(
            habitId: nil,
            isCheckIn: true,
            reminderMode: .follow,
            hour: 20,
            minute: 30
        )
        await coordinator.handleDoorSaved(door: .habit, habitReminder: followSnapshot)
        coordinator.updateDoneHabitReminderTime(hour: 21, minute: 15)

        guard case .done(let followDone) = coordinator.step else {
            return XCTFail("Expected done step for follow habit")
        }
        XCTAssertEqual(followDone.habitReminder?.effectiveTimeText, "晚上 9:15")
        XCTAssertEqual(followDone.habitReminder?.usesExplicitTime, true)
        XCTAssertEqual(updates.last?.mode, .follow)
        XCTAssertEqual(updates.last?.hour, 21)
        XCTAssertEqual(updates.last?.minute, 15)

        // 2. solo 模式修改时间：保留 habitId 并更新单独时刻
        let soloHabitId = UUID()
        let soloSnapshot = OnboardingHabitReminderSnapshot(
            habitId: soloHabitId,
            isCheckIn: true,
            reminderMode: .solo,
            hour: 9,
            minute: 0
        )
        coordinator.chooseRecordAnother()
        await coordinator.handleDoorSaved(door: .habit, habitReminder: soloSnapshot)
        coordinator.updateDoneHabitReminderTime(hour: 7, minute: 30)

        guard case .done(let soloDone) = coordinator.step else {
            return XCTFail("Expected done step for solo habit")
        }
        XCTAssertEqual(soloDone.habitReminder?.effectiveTimeText, "早上 7:30")
        XCTAssertEqual(updates.last?.habitId, soloHabitId)
        XCTAssertEqual(updates.last?.mode, .solo)
        XCTAssertEqual(updates.last?.hour, 7)
        XCTAssertEqual(updates.last?.minute, 30)
    }

    func testNewUserActivationStateTreatsActiveGoalAsActivatedAndIgnoresSoftDeletedGoal() throws {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "TodoTask", "Thought", "Habit", "Goal"])
        XCTAssertFalse(NewUserActivationState.hasAnyRecord(context: context))

        let goal = context.insertTestObject(Goal.self)
        goal.id = UUID()
        goal.title = "完成一次半马"
        try context.save()

        XCTAssertTrue(NewUserActivationState.hasAnyRecord(context: context))

        goal.deletedAt = Date()
        try context.save()

        XCTAssertFalse(NewUserActivationState.hasAnyRecord(context: context))
    }
}
