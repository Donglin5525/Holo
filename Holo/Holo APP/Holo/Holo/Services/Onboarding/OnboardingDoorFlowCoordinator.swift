//
//  OnboardingDoorFlowCoordinator.swift
//  Holo
//
//  新手引导 V6「选一扇门」状态协调器（P2）：
//  统一管理首屏 / 四个真实新建页 / 记好页 / 起名页 / 通知说明页接管与埋点。
//  宿主挂载在 ContentView 根层，覆盖 iPad 侧边栏，避免 fullScreenCover 套 sheet 卡死。
//

import Combine
import Foundation

/// 新建习惯后用于记好页文案与提醒时刻修改的快照。
struct OnboardingHabitReminderSnapshot: Equatable {
    let habitId: UUID?
    let isCheckIn: Bool
    let reminderMode: HabitReminderMode
    var hour: Int
    var minute: Int
    var usesExplicitTime: Bool

    init(
        habitId: UUID? = nil,
        isCheckIn: Bool,
        reminderMode: HabitReminderMode,
        hour: Int,
        minute: Int,
        usesExplicitTime: Bool = false
    ) {
        self.habitId = habitId
        self.isCheckIn = isCheckIn
        self.reminderMode = reminderMode
        self.hour = hour
        self.minute = minute
        self.usesExplicitTime = usesExplicitTime
    }

    /// 只有打卡型且开启提醒时，记好页才承诺每日打卡提醒；累计/测量型或不提醒降级为每周回看。
    var usesCheckInReminderCopy: Bool {
        isCheckIn && reminderMode != .none
    }

    @MainActor
    var effectiveTime: (hour: Int, minute: Int) {
        if reminderMode == .solo || usesExplicitTime {
            return (hour, minute)
        }
        return HabitReminderScheduler.shared.reminderTime
    }

    @MainActor
    var effectiveTimeText: String {
        let time = effectiveTime
        return NotificationPrimerPolicy.timeText(hour: time.hour, minute: time.minute)
    }
}

/// 单次门记录完成后的状态载荷，驱动记好页文案与通知来源。
struct OnboardingDoorCompletion: Equatable {
    let door: HoloProductAnalytics.OnboardingDoorKind
    let habitReminder: OnboardingHabitReminderSnapshot?

    var notificationSource: NotificationPromptSource {
        switch door {
        case .money:
            return .firstBooking
        case .habit where habitReminder?.usesCheckInReminderCopy == true:
            return .habitCreated
        default:
            return .onboardingDoor
        }
    }
}

@MainActor
final class OnboardingDoorFlowCoordinator: ObservableObject {
    nonisolated deinit {}

    static let shared = OnboardingDoorFlowCoordinator()

    enum Step: Equatable {
        case doors
        case done(OnboardingDoorCompletion)
        #if os(iOS)
        case appearance
        #endif
        /// 起名页：引导的最后一站（记好页之后 / 「先逛逛」之后），已起过名字的用户不再经过
        case name
    }

    enum ActiveDoorSheet: String, Identifiable, Equatable {
        case money
        case task
        case habit
        case goal

        var id: String { rawValue }

        var doorKind: HoloProductAnalytics.OnboardingDoorKind {
            switch self {
            case .money: return .money
            case .task: return .task
            case .habit: return .habit
            case .goal: return .goal
            }
        }
    }

    @Published var isPresented: Bool = false
    @Published var step: Step = .doors
    @Published var shouldShowNotificationPrimerOnDone: Bool = false
    @Published var activeDoorSheet: ActiveDoorSheet?
    @Published var showThoughtCover: Bool = false
    /// 起名页输入框草稿
    @Published var nameDraft: String = ""
    /// 设置页「重看新人笔记」：独立打开「如何使用 Holo」说明页
    @Published var showGuideSheet: Bool = false

    // Additional stages share the existing onboarding_door envelope; never include record contents.
    enum JourneyStage: String {
        case welcome = "v7_welcome", example = "v7_example", insight = "v7_insight"
        case timeline = "v7_timeline", month = "v7_month", sources = "v7_sources"
        case choices = "v7_choices", reading = "v7_reading", appearance = "v7_appearance"
        case applied = "v7_style_applied", skippedStyle = "v7_style_skipped"
        case scheduled = "v7_reminder_saved", failed = "v7_reminder_failed"
    }
    private var journeyID = UUID()
    private(set) var editorTrace: OnboardingEditorTrace?
    private var journeyContext: [String: String] {
        #if os(iOS)
        let version = "7"
        #else
        let version = "6"
        #endif
        return ["journey": journeyID.uuidString, "version": version,
                "entry": reopened ? "reopened" : "initial"]
    }

    private var seenStages = Set<JourneyStage>()
    func measure(_ stage: JourneyStage) {
        guard HoloProductAnalytics.isOnboardingDoorUploadEnabled,
              seenStages.insert(stage).inserted else { return }
        HoloProductAnalytics.shared.track(.onboardingDoor, journeyContext.merging(["stage": stage.rawValue, "door": "none"]) { _, new in new })
    }

    private(set) var reopened = false
    private(set) var readingExample = false
    var createdTaskID: UUID?
    var excerpt = ""
    private let defaults: UserDefaults
    private let notificationCoordinator: NotificationPermissionCoordinator
    private let primerAvailabilityCheck: @MainActor () async -> Bool
    private let habitReminderTimeUpdater: @MainActor (OnboardingHabitReminderSnapshot, Int, Int) -> Void

    /// 记录正在进行的门，用于区分「保存成功」与「未保存直接关闭」。
    private var inFlightDoor: HoloProductAnalytics.OnboardingDoorKind?
    private var didSaveInFlightDoor: Bool = false
    private var releaseSuppressionTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        notificationCoordinator: NotificationPermissionCoordinator? = nil,
        primerAvailabilityCheck: (@MainActor () async -> Bool)? = nil,
        habitReminderTimeUpdater: (@MainActor (OnboardingHabitReminderSnapshot, Int, Int) -> Void)? = nil
    ) {
        self.defaults = defaults
        let resolvedNotificationCoordinator = notificationCoordinator ?? .shared
        self.notificationCoordinator = resolvedNotificationCoordinator
        self.primerAvailabilityCheck = primerAvailabilityCheck ?? {
            await resolvedNotificationCoordinator.shouldShowOnboardingPrimer()
        }
        self.habitReminderTimeUpdater = habitReminderTimeUpdater ?? Self.defaultHabitReminderTimeUpdater
    }

    @MainActor
    private static func defaultHabitReminderTimeUpdater(
        snapshot: OnboardingHabitReminderSnapshot,
        hour: Int,
        minute: Int
    ) {
        if snapshot.reminderMode == .solo,
           let habitId = snapshot.habitId,
           let habit = HabitRepository.shared.findHabit(by: habitId) {
            try? HabitRepository.shared.updateHabit(
                habit,
                updates: HabitUpdates(reminderTime: (hour: hour, minute: minute))
            )
        } else {
            HabitReminderScheduler.shared.reminderTime = (hour: hour, minute: minute)
        }
    }

    // MARK: - 入口触发

    /// 首次启动满足条件时展示四扇门首屏；已迁移老用户 / Deep Link / DEBUG 模式自动跳过。
    func presentInitialIfNeeded(deepLinkPending: Bool) {
        guard !isPresented else { return }
        guard LightweightOnboardingSettings.shouldPresent(
            deepLinkPending: deepLinkPending,
            defaults: defaults
        ) else { return }
        presentDoors()
    }

    /// 「先逛逛」用户在首页点击底部轻提示条后，重新打开四扇门首屏。
    func reopenFromActionCard() {
        guard !isPresented else { return }
        presentDoors(reopened: true)
    }

    private func presentDoors(reopened: Bool = false) {
        self.reopened = reopened
        journeyID = UUID()
        editorTrace = nil
        seenStages.removeAll()
        excerpt = ""
        createdTaskID = nil
        readingExample = false
        releaseSuppressionTask?.cancel()
        releaseSuppressionTask = nil
        notificationCoordinator.isSuppressingAutoPrimerForOnboarding = true
        shouldShowNotificationPrimerOnDone = false
        inFlightDoor = nil
        didSaveInFlightDoor = false
        step = .doors
        isPresented = true
        HoloProductAnalytics.shared.trackOnboardingDoor(stage: .shown, door: .none, context: journeyContext)
    }

    // MARK: - 四扇门交互

    func selectDoor(_ door: HoloProductAnalytics.OnboardingDoorKind, readingExample: Bool = false) {
        self.readingExample = readingExample
        excerpt = ""
        createdTaskID = nil
        guard door != .none else { return }
        inFlightDoor = door
        didSaveInFlightDoor = false
        var context = journeyContext
        if door == .habit { context["prefill"] = readingExample ? "example" : "none" }
        let trace = OnboardingEditorTrace(door: door, journey: context)
        editorTrace = trace
        HoloProductAnalytics.shared.trackOnboardingDoor(stage: .selected, door: door, context: trace.context)

        switch door {
        case .thought:
            showThoughtCover = true
        case .task:
            activeDoorSheet = .task
        case .money:
            activeDoorSheet = .money
        case .habit:
            activeDoorSheet = .habit
        case .goal:
            activeDoorSheet = .goal
        case .none:
            break
        }
    }

    /// 真实新建页未保存即退出时调用（如点 × 或下拉关闭），上报 closed 并停留在首屏。
    func handleDoorPresentationDismissed(for door: HoloProductAnalytics.OnboardingDoorKind) {
        guard inFlightDoor == door else { return }
        inFlightDoor = nil
        guard !didSaveInFlightDoor else { return }
        var fields = editorTrace?.context ?? journeyContext
        fields["reason"] = editorTrace?.closeReason
        editorTrace = nil
        HoloProductAnalytics.shared.trackOnboardingDoor(stage: .closed, door: door, context: fields)
    }

    // 在保存回调内同步结算，避免弹层先于异步权限检查消失，误记一次放弃。
    func finishEditorSave() {
        editorTrace?.record(.saved)
        didSaveInFlightDoor = true
    }

    /// 真实新建页保存成功后调用：标记引导完成、决定是否展示通知说明并进入记好页。
    func handleDoorSaved(
        door: HoloProductAnalytics.OnboardingDoorKind,
        habitReminder: OnboardingHabitReminderSnapshot? = nil
    ) async {
        guard door != .none else { return }
        didSaveInFlightDoor = true
        let fields = editorTrace?.context ?? journeyContext
        editorTrace?.record(.saved)
        editorTrace = nil
        HoloProductAnalytics.shared.trackOnboardingDoor(stage: .completed, door: door, context: fields)
        inFlightDoor = nil

        if door == .money {
            // 避免走「一笔钱」门时同时弹出全屏首次记录庆祝浮层，与记好页重复。
            OnboardingProgressStore.markSeen(OnboardingProgressStore.firstRecordCelebrationShownKey, defaults: defaults)
        }

        UserDisplayNameSettings(userDefaults: defaults).markOnboardingCompleted()
        LightweightOnboardingSettings.markCompleted(defaults: defaults)
        LightweightOnboardingSettings.setSkippedViaBrowse(false, defaults: defaults)

        let completion = OnboardingDoorCompletion(door: door, habitReminder: habitReminder)
        let shouldShowPrimer = await primerAvailabilityCheck()
        shouldShowNotificationPrimerOnDone = shouldShowPrimer
        step = .done(completion)

        #if !os(iOS)
        if shouldShowPrimer {
            notificationCoordinator.recordOnboardingPrimerShown(source: completion.notificationSource)
        }
        #endif
    }

    // MARK: - 记好页与「先逛逛」动作

    /// 「先逛逛，之后再说」。`showsNameStep` 传 false 用于引导中途转去别处（如目标页转 AI 理目标、
    /// Mac 转 Apple 登录）的场景：这些去向自带下一屏，不再夹一层起名页。
    func chooseBrowseFirst(showsNameStep: Bool = true) {
        UserDisplayNameSettings(userDefaults: defaults).markOnboardingCompleted()
        LightweightOnboardingSettings.markCompleted(defaults: defaults)
        LightweightOnboardingSettings.setSkippedViaBrowse(true, defaults: defaults)
        HoloProductAnalytics.shared.trackOnboardingDoor(stage: .skipped, door: .none, context: journeyContext)
        if showsNameStep {
            presentNameStepIfNeeded()
        } else {
            dismissOnboarding()
        }
    }

    func chooseRemindMe() async {
        if case .done(let completion) = step, shouldShowNotificationPrimerOnDone {
            _ = await notificationCoordinator.acceptOnboardingPrimer(source: completion.notificationSource)
        }
        presentNameStepIfNeeded()
    }

    func chooseSkipReminderAndEnterHome() {
        if case .done(let completion) = step, shouldShowNotificationPrimerOnDone {
            notificationCoordinator.declineOnboardingPrimer(source: completion.notificationSource)
        }
        presentNameStepIfNeeded()
    }

    // MARK: - 起名页

    /// 已起过名字（或云端恢复过名字）的用户直接进首页，不再问
    private var needsNameStep: Bool {
        !nameSettings.hasSetDisplayNameThisInstall
            && !UserDisplayNameSettings.isDisplayNameSet(defaults.string(forKey: UserDisplayNameSettings.displayNameKey))
    }

    private var nameSettings: UserDisplayNameSettings {
        UserDisplayNameSettings(userDefaults: defaults)
    }

    #if os(iOS)
    func finishJourney() {
        shouldShowNotificationPrimerOnDone = false
        if reopened { dismissOnboarding(); return }
        step = .appearance
        measure(.appearance)
    }

    func finishAppearance(_ style: HomeTemplateStyle?) {
        guard isPresented, step == .appearance else { return }
        measure(style == nil ? .skippedStyle : .applied)
        if let style {
            defaults.set(style.rawValue, forKey: HomeTemplateManager.storageKey)
            if defaults === UserDefaults.standard { HomeTemplateManager.shared.updateStyle(style) }
        }
        dismissOnboarding()
    }
    #endif

    private func presentNameStepIfNeeded() {
        #if os(iOS)
        finishJourney()
        #else
        shouldShowNotificationPrimerOnDone = false
        guard needsNameStep else {
            dismissOnboarding()
            return
        }
        nameDraft = ""
        step = .name
        #endif
    }

    /// 起名页确认（名字为空时等同跳过）
    func commitName() {
        nameSettings.saveDisplayName(nameDraft)
        dismissOnboarding()
    }

    func chooseRecordAnother() {
        shouldShowNotificationPrimerOnDone = false
        inFlightDoor = nil
        didSaveInFlightDoor = false
        step = .doors
    }

    /// 记好页原地调整习惯打卡提醒时刻：立即更新展示文案并持久化到真实习惯或全局汇总排期。
    func updateDoneHabitReminderTime(hour: Int, minute: Int) {
        guard case .done(let completion) = step,
              var snapshot = completion.habitReminder,
              snapshot.usesCheckInReminderCopy else { return }
        snapshot.hour = hour
        snapshot.minute = minute
        snapshot.usesExplicitTime = true
        step = .done(OnboardingDoorCompletion(door: completion.door, habitReminder: snapshot))
        habitReminderTimeUpdater(snapshot, hour, minute)
    }

    private func dismissOnboarding() {
        editorTrace = nil
        excerpt = ""
        createdTaskID = nil
        activeDoorSheet = nil
        showThoughtCover = false
        nameDraft = ""
        shouldShowNotificationPrimerOnDone = false
        inFlightDoor = nil
        didSaveInFlightDoor = false
        isPresented = false

        // 延后释放自动通知说明页抑制开关，阻断真实表单关闭后的 450ms async Task 竞态。
        releaseSuppressionTask?.cancel()
        releaseSuppressionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, !self.isPresented else { return }
            self.notificationCoordinator.isSuppressingAutoPrimerForOnboarding = false
        }
    }
}
