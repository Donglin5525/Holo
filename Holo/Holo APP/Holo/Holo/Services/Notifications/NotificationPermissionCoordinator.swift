//
//  NotificationPermissionCoordinator.swift
//  Holo
//
//  通知权限询问的统一出口（2026-12-02）。
//
//  背景：11-09 之后首次出现的 30 台新设备里 28 台从未被系统询问过通知权限——启动时只读
//  状态上报，询问藏在设置深处、云任务、账单/还款提醒等入口，各自为政、没有说明页、
//  只有 2/5 个入口上报结果；每周四的留存推送因此根本没到大多数人手上。
//
//  做法：
//  1. 全 App 唯一调用系统 `requestAuthorization` 的地方就在这里，所有入口经 source 区分，
//     每次系统弹窗的「弹出 / 允许 / 拒绝」都上报（notification_prompt 事件）。
//  2. 用户建完第一个打卡习惯后，先给一屏说明（为什么要通知、会发什么），同意才弹系统询问；
//     说明页「只出现一次」——弹出即落盘，拒绝/下滑关闭后不再追问。
//  3. 授权成功后立刻重排各类本地通知，避免「授权了但要等下次冷启动才排」。
//

import Combine
import Foundation
import OSLog
import UserNotifications

// MARK: - 来源与阶段

/// 通知询问入口。rawValue 直接进埋点，改名即改口径。
enum NotificationPromptSource: String {
    /// 新建打卡习惯后的说明页 → 系统询问
    case habitCreated = "habit_created"
    /// 首次记账成功后的说明页 → 系统询问（覆盖只记账、从不建习惯的用户）
    case firstBooking = "first_booking"
    /// 新手引导 V6 记好页里的通知说明页 → 系统询问（覆盖「一句话」/「一件待办」门）
    case onboardingDoor = "onboarding_door"
    /// 通知设置页顶部「授权」按钮
    case settings
    /// 订阅/周期支出到期提醒开关
    case billDue = "bill_due"
    /// 信用卡还款提醒开关
    case creditCard = "credit_card"
    /// 识图记账结果通知开关
    case receiptBooking = "receipt_booking"
    /// 记忆洞察定时推送开关
    case memoryInsight = "memory_insight"
    /// 发起云端深度分析（要靠推送通知完成）
    case cloudAnalysis = "cloud_analysis"
}

/// 询问漏斗阶段。rawValue 直接进埋点。
enum NotificationPromptStage: String {
    case primerShown = "primer_shown"
    case primerAccepted = "primer_accepted"
    case primerDeclined = "primer_declined"
    /// 没点按钮、下滑关掉说明页
    case primerDismissed = "primer_dismissed"
    case systemShown = "system_shown"
    case systemGranted = "system_granted"
    case systemDenied = "system_denied"
}

// MARK: - 说明页决策与文案（纯逻辑，便于单测）

enum NotificationPrimerPolicy {

    /// 说明页是否已出现过（弹出即落盘：只问一次，拒绝后不再问）
    static let shownKey = "holo_notification_primer_shown_v1"

    /// 首次记账成功后是否展示说明页：只看系统状态与「只出现一次」，
    /// 与习惯说明页共用同一个已展示标记——建过习惯被问过的人不会再被记账重复问。
    static func shouldPresentAfterBooking(status: UNAuthorizationStatus, alreadyShown: Bool) -> Bool {
        status == .notDetermined && !alreadyShown
    }

    /// 新手引导 V6 记好页是否展示通知提醒区块：系统状态未询问且说明页未展示过。
    static func shouldPresentOnboardingPrimer(status: UNAuthorizationStatus, alreadyShown: Bool) -> Bool {
        status == .notDetermined && !alreadyShown
    }

    /// 新建习惯后是否展示说明页。
    /// - 系统状态必须是「未询问」：已授权无需说明，已拒绝说明页也救不回来（系统不再弹窗）；
    /// - 只对会真正发提醒的习惯出现：打卡型 + 提醒模式不是「不提醒」，否则说明页会自相矛盾；
    /// - 只出现一次。
    static func shouldPresent(
        status: UNAuthorizationStatus,
        alreadyShown: Bool,
        isCheckInHabit: Bool,
        reminderMode: HabitReminderMode
    ) -> Bool {
        guard status == .notDetermined, !alreadyShown else { return false }
        return isCheckInHabit && reminderMode != .none
    }

    /// 「晚上 8:30」式时刻文案：时段词 + 12 小时制，分钟补零。
    static func timeText(hour: Int, minute: Int) -> String {
        let period: String
        switch hour {
        case 0..<6: period = String(localized: "凌晨")
        case 6..<12: period = String(localized: "早上")
        case 12..<18: period = String(localized: "下午")
        default: period = String(localized: "晚上")
        }
        let hour12 = hour % 12 == 0 ? 12 : hour % 12
        return "\(period) \(hour12):" + String(format: "%02d", minute)
    }
}

/// 说明页的呈现请求（置顶弹层的 item）
struct NotificationPrimerRequest: Identifiable, Equatable {
    /// 说明页的触发场景：决定文案与埋点来源
    enum Kind: Equatable {
        case habit
        case firstBooking
    }

    let id = UUID()
    let kind: Kind
    let hour: Int
    let minute: Int
    let reminderMode: HabitReminderMode
    let habitId: UUID?

    init(
        hour: Int,
        minute: Int,
        kind: Kind = .habit,
        reminderMode: HabitReminderMode = .follow,
        habitId: UUID? = nil
    ) {
        self.hour = hour
        self.minute = minute
        self.kind = kind
        self.reminderMode = reminderMode
        self.habitId = habitId
    }

    /// 首次记账场景不展示具体时刻
    static func firstBooking() -> NotificationPrimerRequest {
        NotificationPrimerRequest(hour: 0, minute: 0, kind: .firstBooking)
    }

    var source: NotificationPromptSource {
        switch kind {
        case .habit: return .habitCreated
        case .firstBooking: return .firstBooking
        }
    }

    var timeText: String { NotificationPrimerPolicy.timeText(hour: hour, minute: minute) }
}

// MARK: - 协调器

@MainActor
final class NotificationPermissionCoordinator: ObservableObject {

    static let shared = NotificationPermissionCoordinator()

    /// 非空时由 App 根视图用置顶弹层呈现说明页
    @Published var primerRequest: NotificationPrimerRequest?

    /// 首次引导期间由引导记好页统一承接通知说明页，抑制真实新建页的自动触发（防双弹与竞态）
    var isSuppressingAutoPrimerForOnboarding: Bool = false

    private static let logger = Logger(subsystem: "com.holo.app", category: "NotificationPermission")
    private let defaults: UserDefaults
    private let habitReminderTimeUpdater: @MainActor (HabitReminderMode, UUID?, Int, Int) -> Void
    /// 说明页是否已有明确选择（区分「点了按钮」与「下滑关掉」）
    private var primerChoiceMade = false
    /// 当前说明页的触发来源（accepted / declined / dismissed 的埋点与系统询问都归到它）
    private var primerSource: NotificationPromptSource = .habitCreated

    init(
        defaults: UserDefaults = .standard,
        habitReminderTimeUpdater: (@MainActor (HabitReminderMode, UUID?, Int, Int) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.habitReminderTimeUpdater = habitReminderTimeUpdater ?? Self.defaultHabitReminderTimeUpdater
    }

    @MainActor
    private static func defaultHabitReminderTimeUpdater(
        mode: HabitReminderMode,
        habitId: UUID?,
        hour: Int,
        minute: Int
    ) {
        if mode == .solo, let habitId, let habit = HabitRepository.shared.findHabit(by: habitId) {
            try? HabitRepository.shared.updateHabit(
                habit,
                updates: HabitUpdates(reminderTime: (hour: hour, minute: minute))
            )
        } else {
            HabitReminderScheduler.shared.reminderTime = (hour: hour, minute: minute)
        }
    }

    // MARK: 系统询问（全 App 唯一出口）

    /// 请求系统通知授权。仅「未询问」时才真正弹系统窗；已决定过直接返回当前结果。
    /// - Returns: 当前是否可发通知
    @discardableResult
    func requestSystemAuthorization(source: NotificationPromptSource) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .notDetermined else {
            #if os(iOS)
            return status == .authorized || status == .provisional || status == .ephemeral
            #else
            return status == .authorized || status == .provisional
            #endif
        }

        HoloProductAnalytics.shared.trackNotificationPrompt(stage: .systemShown, source: source)
        let granted: Bool
        do {
            granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            Self.logger.error("系统通知授权请求失败: \(error.localizedDescription)")
            granted = false
        }
        HoloProductAnalytics.shared.trackNotificationPrompt(
            stage: granted ? .systemGranted : .systemDenied,
            source: source
        )
        // 授权弹窗返回瞬间补一次状态快照（与冷启动快照共用「变化才上报」去重闸）
        await HoloProductAnalytics.shared.trackNotificationPermissionSnapshot()
        TodoNotificationService.shared.checkAuthorizationStatus()
        if granted { refreshAllSchedulers() }
        return granted
    }

    /// 授权成功后把各类本地通知立即排起来（原先只有设置页授权按钮会做，其他入口授权后要等下次冷启动）
    func refreshAllSchedulers() {
        DailyBriefScheduler.shared.refresh()
        HabitReminderScheduler.shared.refresh()
        WeeklyBriefScheduler.shared.refresh()
        WeeklyReviewScheduler.shared.refresh()
        BillDueReminderScheduler.shared.refresh()
        BudgetOverrunNotificationService.shared.refresh()
        CreditCardDueReminderScheduler.shared.refresh()
    }

    // MARK: 说明页（建完习惯后）

    /// 新建习惯保存成功后调用；满足条件才出说明页。
    /// - Parameter soloTime: 习惯「单独时间」模式下选的提醒时刻；跟随汇总时取全局习惯提醒时间
    func presentPrimerAfterHabitCreated(
        isCheckInHabit: Bool,
        reminderMode: HabitReminderMode,
        soloTime: (hour: Int, minute: Int),
        habitId: UUID? = nil
    ) {
        guard !isSuppressingAutoPrimerForOnboarding else { return }
        Task { @MainActor in
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard !isSuppressingAutoPrimerForOnboarding,
                  NotificationPrimerPolicy.shouldPresent(
                status: status,
                alreadyShown: defaults.bool(forKey: NotificationPrimerPolicy.shownKey),
                isCheckInHabit: isCheckInHabit,
                reminderMode: reminderMode
            ) else { return }

            // 习惯表单此刻刚调了 dismiss()：给收起动画一个起步，免得说明页先盖上去又被一并收掉
            // （置顶弹层自己只处理「转场已在飞」的情况，不知道上一层还没开始收）
            try? await Task.sleep(nanoseconds: 450_000_000)
            // 等待期间别的入口可能已经把权限问掉了，再确认一次
            let latest = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard !isSuppressingAutoPrimerForOnboarding,
                  latest == .notDetermined,
                  primerRequest == nil else { return }

            defaults.set(true, forKey: NotificationPrimerPolicy.shownKey)
            primerChoiceMade = false
            let time = reminderMode == .solo ? soloTime : HabitReminderScheduler.shared.reminderTime
            primerSource = .habitCreated
            primerRequest = NotificationPrimerRequest(
                hour: time.hour,
                minute: time.minute,
                kind: .habit,
                reminderMode: reminderMode,
                habitId: habitId
            )
            HoloProductAnalytics.shared.trackNotificationPrompt(stage: .primerShown, source: .habitCreated)
        }
    }

    /// 用户在独立通知说明页原地修改习惯提醒时间：同步更新 UI 文案并落盘真实习惯或全局汇总时刻。
    func updatePrimerReminderTime(hour: Int, minute: Int) {
        guard let current = primerRequest, current.kind == .habit else { return }
        primerRequest = NotificationPrimerRequest(
            hour: hour,
            minute: minute,
            kind: current.kind,
            reminderMode: current.reminderMode,
            habitId: current.habitId
        )
        habitReminderTimeUpdater(current.reminderMode, current.habitId, hour, minute)
    }

    // MARK: 说明页（首次记账后）

    /// 新建一笔记账保存成功后调用；满足条件才出说明页（整个 App 只出一次，与习惯说明页共用标记）。
    func presentPrimerAfterFirstBooking() {
        guard !isSuppressingAutoPrimerForOnboarding else { return }
        Task { @MainActor in
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard !isSuppressingAutoPrimerForOnboarding,
                  NotificationPrimerPolicy.shouldPresentAfterBooking(
                status: status,
                alreadyShown: defaults.bool(forKey: NotificationPrimerPolicy.shownKey)
            ) else { return }

            // 记账页刚调了 dismiss()：留出约 2 秒让用户先看到账本新增行与「记账已保存」提示，再平滑拉起引导
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let latest = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard !isSuppressingAutoPrimerForOnboarding,
                  latest == .notDetermined,
                  primerRequest == nil,
                  !defaults.bool(forKey: NotificationPrimerPolicy.shownKey) else { return }

            defaults.set(true, forKey: NotificationPrimerPolicy.shownKey)
            primerChoiceMade = false
            primerSource = .firstBooking
            primerRequest = .firstBooking()
            HoloProductAnalytics.shared.trackNotificationPrompt(stage: .primerShown, source: .firstBooking)
        }
    }

    /// 点「好，提醒我」：收起说明页并弹系统询问
    func primerAccepted() {
        primerChoiceMade = true
        primerRequest = nil
        HoloProductAnalytics.shared.trackNotificationPrompt(stage: .primerAccepted, source: primerSource)
        let source = primerSource
        Task { await requestSystemAuthorization(source: source) }
    }

    /// 点「先不用」：不再追问；之后仍可在设置页或提醒类开关处按需授权
    func primerDeclined() {
        primerChoiceMade = true
        primerRequest = nil
        HoloProductAnalytics.shared.trackNotificationPrompt(stage: .primerDeclined, source: primerSource)
    }

    /// 说明页被收起（任意方式）后的兜底：没点按钮就是下滑关闭，单独记一档
    func primerDidDismiss() {
        guard !primerChoiceMade else { return }
        primerChoiceMade = true
        HoloProductAnalytics.shared.trackNotificationPrompt(stage: .primerDismissed, source: primerSource)
    }

    // MARK: 引导记好页接管（新手引导 V6）

    /// 记好页是否应呈现通知说明区块（系统尚未询问且未展示过）。
    func shouldShowOnboardingPrimer() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return NotificationPrimerPolicy.shouldPresentOnboardingPrimer(
            status: status,
            alreadyShown: defaults.bool(forKey: NotificationPrimerPolicy.shownKey)
        )
    }

    /// 记好页展示通知说明区块时上报曝光（不提前写 shownKey，避免点「再记一件」时丢掉习惯提醒说明机会）。
    func recordOnboardingPrimerShown(source: NotificationPromptSource) {
        HoloProductAnalytics.shared.trackNotificationPrompt(stage: .primerShown, source: source)
    }

    /// 记好页点「好，提醒我」：封存 shownKey、上报并拉起系统通知权限弹窗。
    @discardableResult
    func acceptOnboardingPrimer(source: NotificationPromptSource) async -> Bool {
        defaults.set(true, forKey: NotificationPrimerPolicy.shownKey)
        HoloProductAnalytics.shared.trackNotificationPrompt(stage: .primerAccepted, source: source)
        return await requestSystemAuthorization(source: source)
    }

    /// 记好页点「先不提醒，进入 Holo」：封存 shownKey 并上报拒绝。
    func declineOnboardingPrimer(source: NotificationPromptSource) {
        defaults.set(true, forKey: NotificationPrimerPolicy.shownKey)
        HoloProductAnalytics.shared.trackNotificationPrompt(stage: .primerDeclined, source: source)
    }
}
