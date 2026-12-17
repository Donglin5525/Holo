//
//  ScreenshotCaptureResultSurfacer.swift
//  Holo
//
//  全能截图捕捉 · 第 2 层 App 内独立悬浮兜底播报
//  （通知权限关闭或 App 恰好在前台时，回到 Holo 10 分钟内播报刚保存/拒识的结果，不改首页布局）
//

import Foundation
import os.log

@MainActor
enum ScreenshotCaptureResultSurfacer {

    private static let logger = Logger(subsystem: "com.holo.app", category: "ScreenshotCaptureSurfacer")
    private static let lastSurfacedKey = "screenshotCaptureLastSurfacedResultID"
    nonisolated static let freshResultWindow: TimeInterval = 10 * 60

    @discardableResult
    static func surfaceIfNeeded(now: Date = Date()) -> Bool {
        let latest = ScreenshotCaptureResultStore.shared.loadResultsSync(now: now).first
        guard let latest,
              shouldSurface(
                latest: latest,
                lastSurfacedID: UserDefaults.standard.string(forKey: lastSurfacedKey),
                now: now
              ),
              let toast = message(for: latest) else {
            return false
        }
        acknowledge(resultID: latest.id)
        logger.info("Surface screenshot capture result: \(latest.id.uuidString, privacy: .public)")
        HoloToastCenter.shared.show(toast.text, type: toast.type, duration: 5)
        return true
    }

    /// 落「已播报」标记：前台复核确认当场已播过的结果不再被回前台兜底补弹。
    static func acknowledge(resultID: UUID) {
        UserDefaults.standard.set(resultID.uuidString, forKey: lastSurfacedKey)
    }

    nonisolated static func shouldSurface(
        latest: ScreenshotCaptureResultStore.StoredResult?,
        lastSurfacedID: String?,
        now: Date
    ) -> Bool {
        guard let latest else { return false }
        let age = now.timeIntervalSince(latest.createdAt)
        guard age >= 0 && age <= freshResultWindow else { return false }
        guard latest.id.uuidString != lastSurfacedID else { return false }
        return message(for: latest) != nil
    }

    nonisolated static func message(
        for result: ScreenshotCaptureResultStore.StoredResult
    ) -> (text: String, type: ToastType)? {
        switch result.kind {
        case .committed:
            guard let summary = result.summaryText, !summary.isEmpty else { return nil }
            switch result.targetKind {
            case .task:
                return (String(localized: "已记入待办收件箱") + "：" + summary, .success)
            case .thought:
                return (String(localized: "已存入想法") + "：" + summary, .success)
            case .bill, .mixed, .none:
                return (summary, .success)
            }
        case .duplicate:
            guard let summary = result.summaryText, !summary.isEmpty else { return nil }
            return (String(localized: "这张截图已经保存过") + "：" + summary, .info)
        case .needsReview:
            return (result.summaryText ?? String(localized: "有截图捕捉结果待确认"), .warning)
        case .rejected:
            return (result.summaryText ?? String(localized: "没有保存捕捉内容"), .warning)
        case .failed:
            guard result.reasonCode != ScreenshotCaptureReason.failureCancelled.rawValue else { return nil }
            let toastType: ToastType = result.reasonCode == ScreenshotCaptureReason.failureQuotaExceeded.rawValue ? .warning : .error
            return (result.summaryText ?? String(localized: "截图识别没有成功"), toastType)
        case .undone:
            return nil
        }
    }
}
