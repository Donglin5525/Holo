#if os(iOS)
import Foundation
import UserNotifications

/// A one-shot nudge never copies journal or transaction text to the lock screen.
enum JourneyReminder {
    static let thoughtCategory = "HOLO_FIRST_THOUGHT"
    static let moneyCategory = "HOLO_FIRST_MONEY"

    static func tomorrow(at time: Date, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
        return calendar.date(bySettingHour: calendar.component(.hour, from: time),
                             minute: calendar.component(.minute, from: time), second: 0, of: tomorrow)
    }

    static func body(money: Bool) -> String {
        money ? String(localized: "今天还有哪笔开销没记？") : String(localized: "今天有什么想留住的瞬间？")
    }

    @MainActor
    static func scheduleOnce(money: Bool, date: Date) async throws {
        let content = UNMutableNotificationContent()
        content.title = "Holo"
        content.body = body(money: money)
        content.sound = .default
        content.categoryIdentifier = money ? moneyCategory : thoughtCategory
        content.userInfo = ["source": "onboarding_door"]
        let components = Calendar.current.dateComponents([.year,.month,.day,.hour,.minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: "holo.journey.once", content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
            ReminderAnalytics.record(request, result: "scheduled")
        } catch {
            ReminderAnalytics.record(request, result: "failed")
            throw error
        }
    }
}

@MainActor
extension OnboardingDoorFlowCoordinator {
    var journeyTask: TodoTask? {
        guard let createdTaskID else { return nil }
        return TodoRepository.shared.findTask(by: createdTaskID)
    }

    func scheduleJourney(_ completion: OnboardingDoorCompletion, at time: Date) async throws {
        let calendar = Calendar.current
        guard let tomorrow = JourneyReminder.tomorrow(at: time) else { throw JourneyError.unavailable }
        switch completion.door {
        case .thought, .money:
            try await JourneyReminder.scheduleOnce(money: completion.door == .money, date: tomorrow)
        case .habit:
            guard let snapshot = completion.habitReminder, snapshot.usesCheckInReminderCopy,
                  let id = snapshot.habitId, let habit = HabitRepository.shared.findHabit(by: id),
                  HabitReminderScheduler.shared.isEnabled else { throw JourneyError.unavailable }
            // Scope time changes to this new habit, never change the global reminder hour.
            let clock = (hour: calendar.component(.hour, from: time), minute: calendar.component(.minute, from: time))
            try HabitRepository.shared.updateHabit(habit, updates: HabitUpdates(reminderMode: .solo, reminderTime: clock))
            HabitReminderScheduler.shared.refresh()
        case .task:
            guard let task = journeyTask, !task.completed, task.deletedAt == nil else { throw JourneyError.unavailable }
            let service = TodoNotificationService.shared
            // NotificationPermissionCoordinator has just confirmed authorization. Avoid a race
            // with the service's asynchronous refresh when scheduling the first reminder.
            service.isAuthorized = true
            service.isDenied = false
            if task.remindersArray.isEmpty {
                if let due = task.dueDate, !task.isAllDay, tomorrow > due { throw JourneyError.unavailable }
                try TodoRepository.shared.updateTask(task, reminders: [TaskReminder(triggerDate: tomorrow)])
            } else {
                try await service.scheduleReminder(for: task, reminders: task.remindersArray)
            }
        default: throw JourneyError.unavailable
        }
    }
    private enum JourneyError: Error { case unavailable }
}
#endif
