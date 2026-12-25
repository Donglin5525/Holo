//
//  TodoNotificationService.swift
//  Holo
//
//  待办模块通知服务
//  负责管理本地通知提醒
//

import Foundation
import UserNotifications
import Combine
import OSLog

// MARK: - Notification Category & Action Identifiers

enum TodoNotificationCategory {
    static let task = "TODO_TASK"
    static let dailyReminder = "DAILY_REMINDER"
    static let memoryInsight = "MEMORY_INSIGHT"
    static let anniversary = "ANNIVERSARY"
    static let goalRisk = "GOAL_RISK"
    static let habitReminder = "HABIT_REMINDER"
    static let weeklyBrief = "WEEKLY_BRIEF"
    /// 每周回顾（周四晚本地通知，点击直达回顾页）
    static let weeklyReview = "WEEKLY_REVIEW"
    static let billDue = "TODO_BILL_DUE"
    /// 信用卡还款提醒（每卡独立排程，点击直达该卡详情页）
    static let ccDue = "TODO_CC_DUE"
    static let budgetOverrun = "TODO_BUDGET_OVERRUN"
    /// 严格预算模式 · 月初结转回执（点击直达预算详情页）
    static let budgetCarryover = "TODO_BUDGET_CARRYOVER"
    /// 云端分析/回放/方案完成推送（后端 APNs 远程推送，payload 随带 taskId/taskType）
    static let cloudAnalysisDone = "CLOUD_ANALYSIS_DONE"
}

enum TodoNotificationAction: String {
    case complete = "COMPLETE_TASK"
    case snooze = "SNOOZE_15"
}

/// 待办通知服务
@MainActor
class TodoNotificationService: NSObject, ObservableObject {

    // MARK: - Singleton

    static let shared = TodoNotificationService()

    // MARK: - Published Properties

    @Published var isAuthorized = false
    @Published var isDenied = false

    // MARK: - Properties

    private static let logger = Logger(subsystem: "com.holo.app", category: "TodoNotification")

    // MARK: - Initialization

    override init() {
        super.init()
        checkAuthorizationStatus()
    }

    // MARK: - Authorization

    /// 检查通知授权状态
    func checkAuthorizationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                switch settings.authorizationStatus {
                case .authorized, .provisional:
                    self.isAuthorized = true
                    self.isDenied = false
                case .denied:
                    self.isAuthorized = false
                    self.isDenied = true
                case .notDetermined, .ephemeral:
                    self.isAuthorized = false
                    self.isDenied = false
                @unknown default:
                    self.isAuthorized = false
                    self.isDenied = false
                }
            }
        }
    }

    /// 请求通知授权。统一经 NotificationPermissionCoordinator 出口：只在「未询问」时弹系统窗，
    /// 并按 source 上报询问结果；授权后协调器会立即重排各类本地通知。
    @discardableResult
    func requestAuthorization(source: NotificationPromptSource) async -> Bool {
        await NotificationPermissionCoordinator.shared.requestSystemAuthorization(source: source)
    }

    // MARK: - Register Categories

    /// 注册通知分类和操作按钮
    func registerNotificationCategories() {
        // 任务通知的操作按钮
        let completeAction = UNNotificationAction(
            identifier: TodoNotificationAction.complete.rawValue,
            title: String(localized: "✅ 完成任务"),
            options: [.foreground]
        )

        let snoozeAction = UNNotificationAction(
            identifier: TodoNotificationAction.snooze.rawValue,
            title: String(localized: "⏰ 延期15分钟"),
            options: []
        )

        let taskCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.task,
            actions: [completeAction, snoozeAction],
            intentIdentifiers: [],
            options: []
        )

        // 每日提醒分类（无操作按钮）
        let dailyCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.dailyReminder,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 洞察提醒分类（无操作按钮）
        let memoryInsightCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.memoryInsight,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 纪念日提醒分类（无操作按钮）
        let anniversaryCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.anniversary,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 目标风险提醒分类（无操作按钮，点击直达目标详情）
        let goalRiskCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.goalRisk,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 习惯打卡提醒（无操作按钮，点击直达习惯页）
        let habitReminderCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.habitReminder,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 周一晨报（无操作按钮，点击打开今日看板的上周小结卡）
        let weeklyBriefCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.weeklyBrief,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 每周回顾（无操作按钮，点击直达每周回顾页）
        let weeklyReviewCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.weeklyReview,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 周期账单到期提醒（无操作按钮，点击直达记一笔）
        let billDueCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.billDue,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 预算超支提醒（无操作按钮，点击直达财务页）
        let budgetOverrunCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.budgetOverrun,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 信用卡还款提醒（无操作按钮，点击直达该卡详情页）
        let ccDueCategory = UNNotificationCategory(
            identifier: TodoNotificationCategory.ccDue,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 严格预算模式 · 月初结转回执（无操作按钮，点击直达预算详情页）
        let budgetCarryoverCategory = UNNotificationCategory(
            identifier: BudgetCarryoverNotificationService.categoryIdentifier,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 图片自动记账结果（无操作按钮，点击直达待复核项/最近结果；2026-09-14 方案 §25.3）
        let receiptBookingCategory = UNNotificationCategory(
            identifier: ReceiptBookingNotificationService.categoryIdentifier,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        // 全能截图捕捉结果（支持查看 / 改存为待办 / 改存为想法 / 撤回）
        let screenshotCaptureCategory = ScreenshotCaptureNotificationService.makeNotificationCategory()

        UNUserNotificationCenter.current().setNotificationCategories([
            taskCategory, dailyCategory, memoryInsightCategory,
            anniversaryCategory, goalRiskCategory, habitReminderCategory, weeklyBriefCategory,
            weeklyReviewCategory,
            billDueCategory, budgetOverrunCategory, receiptBookingCategory, screenshotCaptureCategory,
            budgetCarryoverCategory, ccDueCategory
        ])
        // 监听 iCloud 远端变更，自动重排/清理多设备同步过来的补货提醒本地通知
        Task { @MainActor in
            ReceiptReplenishmentReminderSyncObserver.shared.start()
        }
        Self.logger.info("已注册通知分类")
    }

    // MARK: - Schedule Notifications

    /// 为任务创建提醒
    func scheduleReminder(for task: TodoTask, reminders: [TaskReminder]) async throws {
        // iOS 26+ 已开启强提醒的任务优先走 AlarmKit，接管后同步清理残留的普通推送避免双响
        if StrongReminderScheduler.isPlatformSupported,
           StrongReminderScheduler.shared.store.isTaskEnabled(task.id) {
            let handled = await StrongReminderScheduler.shared.scheduleTaskAlarms(
                taskID: task.id,
                title: task.title,
                dueDate: task.dueDate,
                reminders: reminders
            )
            if handled {
                await cancelLocalNotificationsOnly(taskIDs: [task.id])
                return
            }
        }

        guard isAuthorized else {
            throw TodoNotificationError.permissionDenied
        }

        for reminder in reminders {
            // 绝对提醒（triggerDate）不需要 dueDate；相对提醒需要 dueDate 来推算
            if reminder.isAbsolute {
                try await scheduleSingleReminder(task: task, reminder: reminder, dueDate: nil)
            } else if let dueDate = task.dueDate {
                try await scheduleSingleReminder(task: task, reminder: reminder, dueDate: dueDate)
            }
        }
    }

    /// 创建单个提醒
    private func scheduleSingleReminder(
        task: TodoTask,
        reminder: TaskReminder,
        dueDate: Date?
    ) async throws {
        let calendar = Calendar.current

        // 计算触发时间：绝对模式直接用 triggerDate；相对模式用 dueDate - offsetMinutes
        let triggerDate: Date
        if let absoluteDate = reminder.triggerDate {
            triggerDate = absoluteDate
        } else {
            guard let dueDate = dueDate else { return }
            guard let calculated = calendar.date(
                byAdding: .minute,
                value: -reminder.offsetMinutes,
                to: dueDate
            ) else { return }
            triggerDate = calculated
        }

        // 不创建已过期的提醒
        guard triggerDate > Date() else { return }

        let content = UNMutableNotificationContent()
        content.title = String(localized: "⏰ 任务提醒")
        content.body = task.title
        content.sound = .default
        content.categoryIdentifier = TodoNotificationCategory.task
        content.userInfo = ["taskId": task.id.uuidString]

        let dateComponents = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: triggerDate
        )

        let trigger = UNCalendarNotificationTrigger(
            dateMatching: dateComponents,
            repeats: false
        )

        // 用 reminder.id 作为唯一标识（绝对模式下 offsetMinutes 可能重复）
        let request = UNNotificationRequest(
            identifier: "\(task.id.uuidString)-\(reminder.id.uuidString)",
            content: content,
            trigger: trigger
        )

        do {
            try await UNUserNotificationCenter.current().add(request)
            ReminderAnalytics.record(request, result: "scheduled")
        } catch {
            ReminderAnalytics.record(request, result: "failed")
            throw error
        }
        Self.logger.info("已创建提醒：\(task.title) - \(reminder.displayTitle)")
    }

    /// 为任务创建所有提醒（使用任务存储的提醒设置）
    func scheduleReminders(for task: TodoTask) {
        let reminders = task.remindersArray
        guard !reminders.isEmpty else { return }

        Task {
            try? await scheduleReminder(for: task, reminders: reminders)
        }
    }

    // MARK: - Test Notification

    /// 发送测试通知
    func sendTestNotification() async throws {
        guard isAuthorized else {
            throw TodoNotificationError.permissionDenied
        }

        let content = UNMutableNotificationContent()
        content.title = String(localized: "🔔 测试通知")
        content.body = String(localized: "这是一条测试通知，通知功能正常工作")
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: 2,
            repeats: false
        )

        let request = UNNotificationRequest(
            identifier: "test-notification",
            content: content,
            trigger: trigger
        )

        try await UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 子任务等待提醒（2026-10-11 拆开瘦身：等待挂在子任务行上）

    /// 等待检查提醒：到点只提示「可以检查一下」，不认定事情已完成。
    /// 标识 = <taskID>-checkItemWait-<itemID>：与任务提醒同前缀族，
    /// 任务完成/删除时现有 cancelReminders 前缀过滤会一并清理（操作重放不重复安排：add 同 id 覆盖）。
    /// category 走任务族 + userInfo.taskId：点开直达任务详情（落在子任务清单上）。
    func scheduleCheckItemWaitingReminder(taskID: UUID, itemID: UUID, fireAt: Date, note: String) async {
        guard isAuthorized else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "可以检查一下")
        content.body = note.isEmpty
            ? String(localized: "之前在等的事，看看有没有进展")
            : String(localized: "之前在等「\(note)」，看看有没有进展")
        content.sound = .default
        content.categoryIdentifier = TodoNotificationCategory.task
        content.userInfo = [
            "taskId": taskID.uuidString,
            "checkItemID": itemID.uuidString,
        ]
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireAt)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: "\(taskID.uuidString)-checkItemWait-\(itemID.uuidString)",
            content: content,
            trigger: trigger
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            Self.logger.error("等待检查提醒创建失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 恢复/改期时取消等待检查提醒
    func cancelCheckItemWaitingReminder(taskID: UUID, itemID: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: ["\(taskID.uuidString)-checkItemWait-\(itemID.uuidString)"]
        )
    }

    // MARK: - Cancel Notifications

    /// 取消任务的所有提醒
    func cancelReminders(for task: TodoTask) async {
        await cancelReminders(taskIDs: [task.id])
    }

    /// 按任务 ID 批量取消提醒（同时取消强提醒闹钟与普通本地推送；
    /// 通知 id 以「任务UUID-」开头，UUID 自带连字符，不能按第一个连字符切前缀——见 2026-10-31 审计 A1）
    func cancelReminders(taskIDs: [UUID]) async {
        guard !taskIDs.isEmpty else { return }
        for taskID in taskIDs {
            StrongReminderScheduler.shared.cancelTaskAlarms(taskID: taskID)
        }
        await cancelLocalNotificationsOnly(taskIDs: taskIDs)
    }

    /// 仅取消任务的普通本地推送（不动 AlarmKit 强提醒闹钟），供强提醒接管后清理旧推送使用
    func cancelLocalNotificationsOnly(taskIDs: [UUID]) async {
        guard !taskIDs.isEmpty else { return }
        let prefixes = taskIDs.map { "\($0.uuidString)-" }
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()

        let taskRequestIds = requests
            .map(\.identifier)
            .filter { identifier in prefixes.contains { identifier.hasPrefix($0) } }

        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: taskRequestIds
        )
        for request in requests where taskRequestIds.contains(request.identifier) {
            ReminderAnalytics.record(request, result: "cancelled")
        }
    }

    /// 删除任务时移除提醒
    func removeReminders(for task: TodoTask) {
        Task {
            await cancelReminders(for: task)
        }
    }

    // MARK: - Update Notifications

    /// 更新任务的提醒（先取消再重新创建）
    func updateReminders(for task: TodoTask, reminders: [TaskReminder]) async throws {
        await cancelReminders(for: task)

        if !task.completed && task.deletedAt == nil {
            try await scheduleReminder(for: task, reminders: reminders)
        }
    }

    // MARK: - Handle Notification Actions

    /// 处理任务完成操作：通知按钮的语义是「完成」——
    /// 循环任务按 UI 惯例生成下一实例，普通任务直接完成；
    /// 仓库负责保存、刷新列表并清除该任务的剩余提醒。
    func handleCompleteTask(taskId: UUID) {
        guard let task = TodoRepository.shared.findTask(by: taskId) else {
            Self.logger.warning("通知完成任务：任务不存在 \(taskId.uuidString)")
            return
        }
        do {
            if task.repeatRule != nil {
                _ = try TodoRepository.shared.completeRepeatingTask(task)
            } else {
                try TodoRepository.shared.completeTask(task)
            }
            Self.logger.info("通知完成任务成功：\(taskId.uuidString)")
        } catch {
            Self.logger.error("通知完成任务失败：\(error.localizedDescription)")
        }
    }

    /// 处理「延期15分钟」操作：真改截止时间（与 App 内延期同一落库路径，计数、提醒重排一致）。
    /// 无截止日（绝对提醒）或重复任务一期不接延期：退回纯贪睡，15 分钟后重发提醒。
    func handleSnoozeTask(taskId: UUID) {
        Self.logger.info("处理延期15分钟：\(taskId.uuidString)")

        Task { @MainActor in
            guard let task = TodoRepository.shared.findTask(by: taskId),
                  !task.completed, task.deletedAt == nil else { return }

            if task.dueDate != nil, task.repeatRule == nil,
               let newDate = Calendar.current.date(byAdding: .minute, value: 15, to: task.dueDate!) {
                do {
                    _ = try TodoRepository.shared.postpone(
                        task: task, toDate: newDate, isAllDay: task.isAllDay
                    )
                } catch {
                    Self.logger.error("通知延期失败：\(error.localizedDescription)")
                    await scheduleSnoozeReminder(taskId: taskId)
                }
            } else {
                await scheduleSnoozeReminder(taskId: taskId)
            }
        }
    }

    /// 创建稍后提醒
    private func scheduleSnoozeReminder(taskId: UUID) async {
        // 贪睡通知必须带任务名，否则用户不知道在提醒什么；
        // 任务已被完成或删除时不再打扰
        guard let task = TodoRepository.shared.findTask(by: taskId),
              !task.completed, task.deletedAt == nil else { return }

        let content = UNMutableNotificationContent()
        content.title = String(localized: "⏰ 稍后提醒")
        content.body = task.title
        content.sound = .default
        content.categoryIdentifier = TodoNotificationCategory.task
        content.userInfo = ["taskId": taskId.uuidString]

        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: 15 * 60, // 15分钟
            repeats: false
        )

        let request = UNNotificationRequest(
            identifier: "\(taskId.uuidString)-snooze",
            content: content,
            trigger: trigger
        )

        try? await UNUserNotificationCenter.current().add(request)
    }
}

// MARK: - Notification Error

enum TodoNotificationError: LocalizedError {
    case permissionDenied
    case authorizationFailed(Error)
    case scheduleFailed(Error)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return String(localized: "请在设置中开启通知权限")
        case .authorizationFailed(let error):
            return String(localized: "获取通知授权失败：\(error.localizedDescription)")
        case .scheduleFailed(let error):
            return String(localized: "创建提醒失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - UNUserNotificationCenter Delegate

extension TodoNotificationService: UNUserNotificationCenterDelegate {

    /// 处理前台收到的通知
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // 远程推送（云端分析完成）：前台时轮询每 5 秒领取结果，无需横幅打扰，静默即可；
        // 点按通知回前台的路径不受影响（scenePhase 恢复链自动领取）
        if notification.request.trigger is UNPushNotificationTrigger {
            completionHandler([])
            return
        }
        // 前台也显示横幅和声音
        completionHandler([.banner, .sound])
    }

    /// 处理用户点击通知或操作按钮
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let taskIdString = userInfo["taskId"] as? String
        Self.logger.notice("通知点击 action=\(response.actionIdentifier, privacy: .public) category=\(response.notification.request.content.categoryIdentifier, privacy: .public) keys=\(userInfo.keys.map(String.init).sorted().joined(separator: ","), privacy: .public)")

        switch response.actionIdentifier {
        case TodoNotificationAction.complete.rawValue:
            let fields = ReminderAnalytics.opened(response.notification.request, action: "complete", target: "task")
            if !fields.isEmpty { HoloProductAnalytics.shared.track(.notificationOpened, fields) }
            // 点击"完成任务"按钮
            if let taskIdString = taskIdString, let taskId = UUID(uuidString: taskIdString) {
                handleCompleteTask(taskId: taskId)
            }

        case TodoNotificationAction.snooze.rawValue:
            // 点击"15分钟后提醒"按钮
            if let taskIdString = taskIdString, let taskId = UUID(uuidString: taskIdString) {
                handleSnoozeTask(taskId: taskId)
            }

        case ScreenshotCaptureNotificationService.actionUndoIdentifier:
            if let resultIDRaw = userInfo["resultID"] as? String,
               let resultID = UUID(uuidString: resultIDRaw) {
                Task { @MainActor in
                    _ = await ScreenshotCaptureCoordinator.shared.undo(resultID: resultID)
                    completionHandler()
                }
                return
            }

        case ScreenshotCaptureNotificationService.actionConvertToTaskIdentifier:
            if let resultIDRaw = userInfo["resultID"] as? String,
               let resultID = UUID(uuidString: resultIDRaw) {
                Task { @MainActor in
                    _ = await ScreenshotCaptureCoordinator.shared.convert(resultID: resultID, to: .task)
                    completionHandler()
                }
                return
            }

        case ScreenshotCaptureNotificationService.actionConvertToThoughtIdentifier:
            if let resultIDRaw = userInfo["resultID"] as? String,
               let resultID = UUID(uuidString: resultIDRaw) {
                Task { @MainActor in
                    _ = await ScreenshotCaptureCoordinator.shared.convert(resultID: resultID, to: .thought)
                    completionHandler()
                }
                return
            }

        case ScreenshotCaptureNotificationService.actionViewIdentifier, UNNotificationDefaultActionIdentifier:
            // 直接点击通知（打开应用）→ 按 category 触发对应的 Deep Link；同时记通知
            // 打开埋点（第二周留存钩子漏斗起点）：source=推送来源标识（payload source
            // 或通知 category，取不到 system），target=深链落地面（无路由 none）
            let category = response.notification.request.content.categoryIdentifier
            let target = Self.routeDefaultActionTap(category: category, userInfo: userInfo)
            let source = (userInfo["source"] as? String) ?? (category.isEmpty ? nil : category) ?? "system"
            var fields = ReminderAnalytics.opened(response.notification.request, action: "tap", target: target)
            fields["source"] = source
            fields["target"] = target ?? "none"
            HoloProductAnalytics.shared.track(.notificationOpened, fields)

        default:
            break
        }

        completionHandler()
    }

    /// 点开通知（default action）的 category 路由。
    /// 抽成独立静态函数：UNNotificationResponse 只能由系统构造，单测无法实例化，
    /// 路由逻辑在此可直接喂 (category, userInfo) 断言深链目标。
    /// 返回值 = 深链落地面标识（notification_opened 埋点的 target，取 DeepLink 目标名），
    /// 无路由返回 nil。
    @MainActor
    @discardableResult
    static func routeDefaultActionTap(category: String, userInfo: [AnyHashable: Any]) -> String? {
        let taskIdString = userInfo["taskId"] as? String
        switch category {
        #if os(iOS)
        case JourneyReminder.thoughtCategory:
            DeepLinkState.shared.navigate(to: .recordThought)
            return "recordThought"
        case JourneyReminder.moneyCategory:
            DeepLinkState.shared.navigate(to: .addTransaction)
            return "addTransaction"
        #endif
        case TodoNotificationCategory.task:
            if let taskIdString = taskIdString, let taskId = UUID(uuidString: taskIdString) {
                Self.logger.info("任务通知 Deep Link：\(taskIdString)")
                DeepLinkState.shared.navigate(to: .taskDetail(taskId: taskId))
                return "taskDetail"
            }
            return nil
        case TodoNotificationCategory.dailyReminder:
            Self.logger.info("每日提醒 Deep Link")
            DeepLinkState.shared.navigate(to: .dailyReminder)
            return "dailyReminder"
        case TodoNotificationCategory.memoryInsight:
            Self.logger.info("洞察通知 Deep Link")
            let period = WeeklyObservationPeriod.previousCompletedWeek(containing: Date())
            // 不在此处 markRead：已读由 ChatView 打开回放卡片时落（与首页胶囊同口径），
            // 点通知没看到内容时胶囊仍在。
            if let insight = try? MemoryInsightRepository().fetchInsight(
                periodType: .weekly,
                start: period.start,
                end: period.end
            ) {
                DeepLinkState.shared.navigate(to: .memoryInsight(insightId: insight.id))
                return "memoryInsight"
            } else {
                DeepLinkState.shared.navigate(to: .memoryGallery(focusNewMemories: false))
                return "memoryGallery"
            }
        case TodoNotificationCategory.goalRisk:
            if let goalIdString = userInfo["goalId"] as? String, let goalId = UUID(uuidString: goalIdString) {
                Self.logger.info("目标风险通知 Deep Link：\(goalIdString)")
                DeepLinkState.shared.navigate(to: .goalDetail(goalId: goalId))
                return "goalDetail"
            }
            return nil
        case TodoNotificationCategory.anniversary:
            if let anniversaryIdString = userInfo["anniversaryId"] as? String,
               let anniversaryId = UUID(uuidString: anniversaryIdString) {
                Self.logger.info("纪念日通知 Deep Link：\(anniversaryIdString)")
                DeepLinkState.shared.navigate(to: .anniversaryDetail(anniversaryId: anniversaryId))
                return "anniversaryDetail"
            }
            return nil
        case TodoNotificationCategory.habitReminder:
            Self.logger.info("习惯提醒 Deep Link")
            DeepLinkState.shared.navigate(to: .habits)
            return "habits"
        case TodoNotificationCategory.weeklyBrief:
            Self.logger.info("周一晨报 Deep Link")
            DeepLinkState.shared.navigate(to: .weeklyBrief)
            return "weeklyBrief"
        case TodoNotificationCategory.weeklyReview:
            Self.logger.info("每周回顾 Deep Link")
            DeepLinkState.shared.navigate(to: .weeklyReview)
            return "weeklyReview"
        case TodoNotificationCategory.billDue:
            Self.logger.info("订阅/账单到期通知 Deep Link")
            DeepLinkState.shared.navigate(to: .finance)
            return "finance"
        case TodoNotificationCategory.ccDue:
            if let accountIdString = userInfo["accountId"] as? String,
               let accountId = UUID(uuidString: accountIdString) {
                Self.logger.info("信用卡还款提醒 Deep Link：\(accountIdString, privacy: .public)")
                DeepLinkState.shared.navigate(to: .accountDetail(accountId: accountId))
                return "accountDetail"
            }
            return nil
        case TodoNotificationCategory.budgetOverrun:
            Self.logger.info("预算超支通知 Deep Link")
            DeepLinkState.shared.navigate(to: .finance)
            return "finance"
        case BudgetCarryoverNotificationService.categoryIdentifier:
            Self.logger.info("结转回执通知 Deep Link")
            DeepLinkState.shared.navigate(to: .budgetDetail)
            return "budgetDetail"
        case TodoNotificationCategory.cloudAnalysisDone:
            // 云端分析完成推送：点开 = 要看结果。立即恢复轮询领取（幂等，
            // 不等 scenePhase 钩子的节奏），再按任务号定位消息直达到结果卡
            Self.logger.info("云端分析完成通知 Deep Link：\(taskIdString ?? "无taskId", privacy: .public)")
            HoloCloudAnalysisService.shared.resumePolling()
            let messageID = HoloCloudAnalysisService.shared.messageID(forCloudTaskId: taskIdString)
            DeepLinkState.shared.navigate(to: .cloudAnalysisReport(messageID: messageID))
            return "cloudAnalysisReport"
        case ReceiptBookingNotificationService.categoryIdentifier:
            Self.logger.info("图片自动记账通知 Deep Link")
            if userInfo["action"] as? String == "openQuotaPaywall" {
                _ = ScreenshotQuotaPaywallSurfacer.openFromNotification()
                return "receiptQuotaPaywall"
            } else if let draftIDString = userInfo["draftID"] as? String,
               let draftID = UUID(uuidString: draftIDString) {
                // 统一走 Presenter：导航同时落「已自动弹过」标记，关掉后回前台兜底不再重复弹
                ReceiptBookingForegroundPresenter.present(draftID: draftID)
                return "receiptDraft"
            } else if let transactionIDString = userInfo["transactionID"] as? String,
                      let transactionID = UUID(uuidString: transactionIDString) {
                DeepLinkState.shared.navigate(to: .transactionDetail(transactionId: transactionID))
                return "transactionDetail"
            } else if let resultIDString = userInfo["resultID"] as? String,
                      let resultID = UUID(uuidString: resultIDString) {
                DeepLinkState.shared.navigate(to: .receiptBookingResult(resultID: resultID))
                return "receiptBookingResult"
            }
            return nil
        case ScreenshotCaptureNotificationService.categoryIdentifier:
            Self.logger.info("全能截图捕捉通知 Deep Link")
            if userInfo["action"] as? String == "openQuotaPaywall" {
                _ = ScreenshotQuotaPaywallSurfacer.openFromNotification()
                return "screenshotQuotaPaywall"
            } else if let draftIDString = userInfo["draftID"] as? String,
               let draftID = UUID(uuidString: draftIDString) {
                ScreenshotCaptureForegroundPresenter.present(draftID: draftID)
                return "screenshotCaptureDraft"
            } else if let resultIDString = userInfo["resultID"] as? String,
                      let resultID = UUID(uuidString: resultIDString),
                      let record = ScreenshotCaptureResultStore.shared.loadResultsSync().first(where: { $0.id == resultID }) {
                if let taskID = record.taskIDs.first {
                    DeepLinkState.shared.navigate(to: .taskDetail(taskId: taskID))
                    return "taskDetail"
                } else if let thoughtID = record.thoughtID {
                    DeepLinkState.shared.navigate(to: .thoughtDetail(thoughtId: thoughtID))
                    return "thoughtDetail"
                } else if let txID = record.transactionIDs.first {
                    DeepLinkState.shared.navigate(to: .transactionDetail(transactionId: txID))
                    return "transactionDetail"
                }
            }
            ReceiptBookingPagePresenter.shared.present(.bookingSettings(resultID: UUID()))
            return "screenshotCaptureSettings"
        default:
            return nil
        }
    }

    /// 设置代理
    func setupDelegate() {
        UNUserNotificationCenter.current().delegate = self
    }

    // MARK: - 纪念日提醒

    /// 纪念日通知的纯值快照（不依赖 Core Data 上下文，跨线程安全）
    struct AnniversaryReminderPayload {
        let id: UUID
        let title: String
        let date: Date
        let repeatYearly: Bool
        let isLunar: Bool
        let reminderDaysBefore: Int16
        let reminderEnabled: Bool
        /// 自原始日期至今的总天数（里程碑通知用）
        let totalDaysSinceStart: Int
        /// 最近一次在年轮里写下的话（当天提醒带上，让通知是「你自己的话」而不是通用提醒）
        let memoryLine: String?

        init(_ a: Anniversary, memoryLine: String? = nil) {
            id = a.id
            title = a.title
            date = a.date
            repeatYearly = a.repeatYearly
            isLunar = a.isLunar
            reminderDaysBefore = a.reminderDaysBefore
            reminderEnabled = a.reminderEnabled
            totalDaysSinceStart = a.totalDaysSinceStart
            self.memoryLine = memoryLine
        }
    }

    /// 为一条纪念日排全部通知：提醒（可选）+ 里程碑（默认开启）
    func scheduleAnniversaryNotifications(for payload: AnniversaryReminderPayload) async {
        await scheduleAnniversaryReminder(for: payload)
        scheduleAnniversaryMilestone(for: payload)
    }

    /// 取消一条纪念日的全部通知（提醒 + 里程碑）
    func cancelAnniversaryNotifications(for anniversaryId: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [anniversaryReminderId(anniversaryId), anniversaryMilestoneId(anniversaryId)]
        )
        Self.logger.info("已取消纪念日通知：\(anniversaryId)")
    }

    /// 为纪念日调度本地通知。
    /// - 每年重复（公历）：按 DateComponents(month, day) 排一条每年触发的通知
    /// - 每年重复（农历）：农历日期每年对应的公历日不同，排一次性通知，由冷启动全量重排兜底
    /// - 不重复：按具体日期排一条一次性通知
    func scheduleAnniversaryReminder(for payload: AnniversaryReminderPayload) async {
        guard payload.reminderEnabled else { return }
        let center = UNUserNotificationCenter.current()
        let calendar = Calendar.current

        // 每年重复时取下一个周年（农历按农历月日推算）；否则取原始日期
        let baseDate: Date
        if payload.repeatYearly {
            baseDate = payload.isLunar
                ? ChineseLunarCalendar.nextLunarOccurrence(of: payload.date, onOrAfter: Date())
                : Self.nextYearlyOccurrence(of: payload.date)
        } else {
            baseDate = payload.date
        }
        let baseComp = calendar.dateComponents([.year, .month, .day], from: baseDate)

        // 提前 N 天的触发日期
        let triggerOffset = -Int(payload.reminderDaysBefore)
        guard let rawTrigger = calendar.date(from: baseComp),
              let triggerDate = calendar.date(byAdding: .day, value: triggerOffset, to: rawTrigger) else { return }
        // 提醒统一落在触发日 9:00（此前取日期零点，会在凌晨 0 点响）；时刻已过则不排，避免立即触发历史通知
        var triggerComp = calendar.dateComponents([.year, .month, .day], from: triggerDate)
        triggerComp.hour = Self.anniversaryReminderHour
        guard let fireDate = calendar.date(from: triggerComp), fireDate > Date() else { return }

        let content = UNMutableNotificationContent()
        content.title = payload.title
        if payload.reminderDaysBefore == 0 {
            if let line = payload.memoryLine, !line.isEmpty {
                content.body = String(localized: "今天是\(payload.title)。你上次写下：“\(line)”")
            } else {
                content.body = payload.repeatYearly ? String(localized: "今天是\(payload.title)") : String(localized: "\(payload.title) 就是今天")
            }
        } else {
            content.body = String(localized: "\(payload.title) 还有 \(payload.reminderDaysBefore) 天后")
        }
        content.sound = .default
        content.categoryIdentifier = TodoNotificationCategory.anniversary
        content.userInfo = ["anniversaryId": payload.id.uuidString]

        // 带年轮文案的当天提醒必须是一次性（重复通知正文每年相同），由冷启动全量重排续排下一年
        if payload.repeatYearly && !payload.isLunar && payload.memoryLine == nil {
            // 每年重复（公历）：只取 month/day/hour，repeats=true
            var repeatComp = DateComponents()
            repeatComp.month = triggerComp.month
            repeatComp.day = triggerComp.day
            repeatComp.hour = triggerComp.hour ?? 9
            let trigger = UNCalendarNotificationTrigger(dateMatching: repeatComp, repeats: true)
            let request = UNNotificationRequest(identifier: anniversaryReminderId(payload.id), content: content, trigger: trigger)
            do {
                try await center.add(request)
                Self.logger.info("已调度每年重复纪念日通知：\(payload.title)")
            } catch {
                Self.logger.error("调度纪念日通知失败：\(error.localizedDescription)")
            }
        } else {
            // 不重复 / 农历重复：一次性通知（农历每年公历日不同，冷启动全量重排兜底）
            let trigger = UNCalendarNotificationTrigger(dateMatching: triggerComp, repeats: false)
            let request = UNNotificationRequest(identifier: anniversaryReminderId(payload.id), content: content, trigger: trigger)
            do {
                try await center.add(request)
                Self.logger.info("已调度纪念日通知：\(payload.title)")
            } catch {
                Self.logger.error("调度纪念日通知失败：\(error.localizedDescription)")
            }
        }
    }

    /// 里程碑通知：只排「下一个里程碑」当天 9:00 一条（100/365/520/1000/2000/3650 天）。
    /// 一次性通知，由冷启动全量重排滚动续排。
    private func scheduleAnniversaryMilestone(for payload: AnniversaryReminderPayload) {
        let info = AnniversaryMilestoneInfo(totalDays: payload.totalDaysSinceStart)
        guard let threshold = info.nextThreshold else { return }

        let calendar = Calendar.current
        let start = calendar.startOfDay(for: payload.date)
        guard let milestoneDay = calendar.date(byAdding: .day, value: threshold, to: start),
              milestoneDay > Date() else { return }

        var comps = calendar.dateComponents([.year, .month, .day], from: milestoneDay)
        comps.hour = 9

        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = String(localized: "今天是「\(payload.title)」的第 \(threshold) 天 ✦")
        content.sound = .default
        content.categoryIdentifier = TodoNotificationCategory.anniversary
        content.userInfo = ["anniversaryId": payload.id.uuidString]

        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: anniversaryMilestoneId(payload.id), content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
        Self.logger.info("已调度里程碑通知：\(payload.title) 第\(threshold)天")
    }

    /// 计算某日期在未来的下一个周年（含今年未到的）
    static func nextYearlyOccurrence(of date: Date) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let originalDay = calendar.startOfDay(for: date)
        let origComp = calendar.dateComponents([.month, .day], from: originalDay)
        let nowYear = calendar.dateComponents([.year], from: Date()).year ?? 0

        var comp = DateComponents()
        comp.year = nowYear
        comp.month = origComp.month
        comp.day = origComp.day
        guard let thisYear = calendar.date(from: comp) else { return originalDay }
        if calendar.startOfDay(for: thisYear) >= today {
            return thisYear
        }
        comp.year = nowYear + 1
        return calendar.date(from: comp) ?? originalDay
    }

    /// 纪念日提醒的触发时刻（小时）
    static let anniversaryReminderHour = 9

    /// 纪念日通知 ID
    private func anniversaryReminderId(_ id: UUID) -> String {
        "holo-anniversary-\(id.uuidString)"
    }

    /// 纪念日里程碑通知 ID
    private func anniversaryMilestoneId(_ id: UUID) -> String {
        "holo-anniversary-milestone-\(id.uuidString)"
    }
}
