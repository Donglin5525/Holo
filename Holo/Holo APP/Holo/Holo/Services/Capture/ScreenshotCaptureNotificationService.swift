//
//  ScreenshotCaptureNotificationService.swift
//  Holo
//
//  全能截图捕捉 · 第 1 层外部感知通知
//  - 任务落收件箱 / 想法静默收藏后推送结果通知，长按支持「查看 / 改存为待办或想法 / 撤回」
//  - 拒识绝不静默；用户取消不打扰
//

import Foundation
import UserNotifications
import os.log

@MainActor
final class ScreenshotCaptureNotificationService {

    static let shared = ScreenshotCaptureNotificationService()

    nonisolated static let categoryIdentifier = "SCREENSHOT_CAPTURE"
    nonisolated static let actionViewIdentifier = "SCREENSHOT_CAPTURE_VIEW"
    nonisolated static let actionConvertToTaskIdentifier = "SCREENSHOT_CAPTURE_CONVERT_TASK"
    nonisolated static let actionConvertToThoughtIdentifier = "SCREENSHOT_CAPTURE_CONVERT_THOUGHT"
    nonisolated static let actionUndoIdentifier = "SCREENSHOT_CAPTURE_UNDO"

    private let logger = Logger(subsystem: "com.holo.app", category: "ScreenshotCaptureNotify")

    private init() {}

    /// 供通知中心注册分类与快捷按钮（M2 接进 TodoNotificationService 统一注册列表）
    nonisolated static func makeNotificationCategory() -> UNNotificationCategory {
        let viewAction = UNNotificationAction(
            identifier: actionViewIdentifier,
            title: String(localized: "查看详情"),
            options: [.foreground]
        )
        let convertToTask = UNNotificationAction(
            identifier: actionConvertToTaskIdentifier,
            title: String(localized: "改存为待办"),
            options: []
        )
        let convertToThought = UNNotificationAction(
            identifier: actionConvertToThoughtIdentifier,
            title: String(localized: "改存为想法"),
            options: []
        )
        let undoAction = UNNotificationAction(
            identifier: actionUndoIdentifier,
            title: String(localized: "撤回"),
            options: [.destructive]
        )
        return UNNotificationCategory(
            identifier: categoryIdentifier,
            actions: [viewAction, convertToTask, convertToThought, undoAction],
            intentIdentifiers: [],
            options: []
        )
    }

    func notifyIfNeeded(for outcome: ScreenshotCaptureOutcome) async {
        guard ScreenshotCaptureSettings.notificationsEnabled else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        #if canImport(UIKit)
        let ephemeralAuthorized = settings.authorizationStatus == .ephemeral
        #else
        let ephemeralAuthorized = false
        #endif
        guard settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || ephemeralAuthorized else {
            return
        }
        guard let request = Self.makeRequest(for: outcome) else { return }
        try? await center.add(request)
    }

    nonisolated static func makeRequest(for outcome: ScreenshotCaptureOutcome) -> UNNotificationRequest? {
        let content = UNMutableNotificationContent()
        content.sound = .default
        content.categoryIdentifier = categoryIdentifier
        var userInfo: [String: String] = [:]

        switch outcome {
        case .committed(let receipt):
            userInfo["resultID"] = receipt.resultID.uuidString
            userInfo["targetKind"] = receipt.targetKind.rawValue
            switch receipt.targetKind {
            case .bill:
                content.title = String(localized: "已记账")
                content.body = receipt.summaryText
            case .task:
                content.title = String(localized: "已记入待办 · 收件箱")
                content.body = receipt.summaryText
            case .thought:
                content.title = String(localized: "已存入想法")
                content.body = receipt.summaryText
            case .mixed:
                content.title = String(localized: "已保存捕捉内容")
                content.body = receipt.summaryText
            }
        case .duplicate(_, let summaryText):
            content.title = String(localized: "这张截图已经保存过")
            content.body = summaryText
        case .needsReview(let snapshot):
            userInfo["draftID"] = snapshot.draftID.uuidString
            content.title = snapshot.captureIntent == "mixed"
                ? String(localized: "识别到多类内容待你确认")
                : String(localized: "有截图捕捉结果待你确认")
            content.body = snapshot.reasons.first?.userMessage
                ?? String(localized: "点按打开 Holo 确认后保存。")
        case .rejected(_, let userMessage):
            content.title = String(localized: "没有保存捕捉内容")
            content.body = userMessage
        case .failed(let failure):
            guard failure.reason != .failureCancelled else { return nil }
            if failure.reason == .failureQuotaExceeded {
                content.title = String(localized: "本月 AI 积分已用完")
                content.body = failure.userMessage
                if failure.upgradeAvailable {
                    userInfo["action"] = "openQuotaPaywall"
                }
            } else {
                content.title = String(localized: "截图识别没有成功")
                content.body = failure.userMessage
            }
        }

        content.userInfo = userInfo
        return UNNotificationRequest(
            identifier: "screenshot-capture-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
    }
}
