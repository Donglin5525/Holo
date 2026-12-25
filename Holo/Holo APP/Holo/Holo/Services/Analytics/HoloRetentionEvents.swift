import Foundation
import SwiftUI
import CryptoKit
import UserNotifications
import os

nonisolated extension HoloProductAnalytics {
    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    static func launchFields(defaults: UserDefaults, version: String, build: String) -> [String: String] {
        let previous = defaults.string(forKey: "holo.analytics.version")
        let priorBuild = defaults.string(forKey: "holo.analytics.build")
        let kind: String
        if let previous {
            kind = previous == version && priorBuild == build ? "returning" : "version_changed"
        } else {
            // 首次启用新版埋点的存量用户，无法推出上一版本。
            kind = defaults.bool(forKey: "holo.analytics.firstLaunchDone") ? "existing_unknown" : "first_observed"
        }
        defaults.set(version, forKey: "holo.analytics.version")
        defaults.set(build, forKey: "holo.analytics.build")
        return ["stage": "attempt", "kind": kind, "build": build,
                "previousVersion": previous ?? "unknown", "previousBuild": priorBuild ?? "unknown",
                "model": diagnosticDeviceModel, "osVersion": diagnosticOSVersion]
    }

    // 输入仅限本机随机生成的操作编号，绝不使用图片摘要、文案或业务记录内容。
    static func operationKey(_ identifier: UUID) -> String {
        SHA256.hash(data: Data(identifier.uuidString.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
    }

    func receiptOutcome(_ id: UUID, step: String, result: String, reason: String? = nil) {
        var fields = ["operation": Self.operationKey(id), "step": step, "result": result]
        fields["reason"] = reason
        track(.receiptBookingOutcome, fields)
    }
}

// 仅从引导展示的编辑页注入，普通新建页与其他窗口没有此上下文。
@MainActor
final class OnboardingEditorTrace {
    // 无界面资源需要释放。绕开旧运行时主线程隔离析构的非法释放路径。
    nonisolated deinit {}

    enum Stage: String {
        case ready, input, save, failed, saved, background, plan
    }

    let context: [String: String]
    private let send: ([String: String]) -> Void
    private(set) var hasInput = false
    private(set) var saved = false
    private var ready = false
    private var attempts = 0

    init(door: HoloProductAnalytics.OnboardingDoorKind, journey: [String: String],
         send: @escaping ([String: String]) -> Void = { HoloProductAnalytics.shared.track(.onboardingEditor, $0) }) {
        context = journey.merging(["door": door.rawValue, "selection": UUID().uuidString]) { _, new in new }
        self.send = send
    }

    func record(_ stage: Stage) {
        guard !saved, HoloProductAnalytics.isOnboardingDoorUploadEnabled else { return }
        switch stage {
        case .ready:
            guard !ready else { return }
            ready = true
        case .input:
            guard !hasInput else { return }
            hasInput = true
        case .save: attempts += 1
        case .saved: saved = true
        default: break
        }
        var fields = context
        fields["stage"] = stage.rawValue
        fields["attempt"] = String(attempts)
        send(fields)
    }

    var closeReason: String {
        attempts > 0 ? "after_save_attempt" : (hasInput ? "after_input" : (ready ? "without_input" : "before_ready"))
    }
}

private struct OnboardingEditorTraceKey: EnvironmentKey {
    static let defaultValue: OnboardingEditorTrace? = nil
}

extension EnvironmentValues {
    var onboardingTrace: OnboardingEditorTrace? {
        get { self[OnboardingEditorTraceKey.self] }
        set { self[OnboardingEditorTraceKey.self] = newValue }
    }
}

// 点击后的同类操作仅作时序关联，不推断提醒导致了行为。每次打开最多记一次。
nonisolated struct ReminderFollowup: Sendable {
    let key: String
    let kind: String
    let openedAt: Date

    func matches(_ event: HoloProductEventName, now: Date) -> Bool {
        guard (0...600).contains(now.timeIntervalSince(openedAt)) else { return false }
        switch kind {
        case "task": return event == .taskCompleted
        case "habit": return event == .habitCheckin
        case "money": return event == .billCreated
        case "thought": return event == .thoughtCreated || event == .thoughtRevisited || event == .thoughtEdited
        case "weekly": return event == .weeklyReviewViewed
        default: return false
        }
    }

    private static let pending = OSAllocatedUnfairLock(initialState: ReminderFollowup?.none)

    static func open(_ item: Self?) {
        pending.withLock { $0 = item }
    }

    static func consume(_ event: HoloProductEventName, now: Date = Date()) -> Self? {
        pending.withLock { value in
            guard let item = value, item.matches(event, now: now) else { return nil }
            value = nil
            return item
        }
    }
}

@MainActor
enum ReminderAnalytics {
    // 用计划时刻和系统请求编号计算短码。通知标题、正文、原任务 ID 均不上传。
    static func fields(_ request: UNNotificationRequest) -> [String: String]? {
        let kind: String
        switch request.content.categoryIdentifier {
        case TodoNotificationCategory.task: kind = "task"
        case TodoNotificationCategory.habitReminder: kind = "habit"
        case TodoNotificationCategory.weeklyReview: kind = "weekly"
        case TodoNotificationCategory.dailyReminder: kind = "daily"
        #if os(iOS)
        case JourneyReminder.thoughtCategory: kind = "thought"
        case JourneyReminder.moneyCategory: kind = "money"
        #endif
        default: return nil
        }
        guard let trigger = request.trigger as? UNCalendarNotificationTrigger,
              !trigger.repeats, let due = Calendar.current.date(from: trigger.dateComponents) else { return nil }
        let minute = String(Int(due.timeIntervalSince1970 / 60))
        let input = request.identifier + "/" + minute
        let key = SHA256.hash(data: Data(input.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return ["reminder": key, "kind": kind, "dueMinute": minute]
    }

    static func record(_ request: UNNotificationRequest, result: String) {
        guard var params = fields(request) else { return }
        params["result"] = result
        HoloProductAnalytics.shared.track(.notificationSchedule, params)
    }

    static func opened(_ request: UNNotificationRequest, action: String, target: String?) -> [String: String] {
        ReminderFollowup.open(nil)
        guard var params = fields(request), let key = params["reminder"], let kind = params["kind"] else { return [:] }
        params["action"] = action
        params["target"] = target ?? "none"
        ReminderFollowup.open(ReminderFollowup(key: key, kind: kind, openedAt: Date()))
        return params
    }
}
