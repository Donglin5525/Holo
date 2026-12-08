//
//  ScreenshotCaptureForegroundPresenter.swift
//  Holo
//
//  全能截图捕捉 · 统一复核页必达（对齐 ReceiptBookingForegroundPresenter）
//  - 回前台检查最近 10 分钟内尚未弹出过的复核草案，置顶呈现，不依赖快捷指令拉起 App
//  - 每条草案只在真正呈现（onAppear acknowledge）后记录，防止反复弹出打扰
//

import Foundation

@MainActor
enum ScreenshotCaptureForegroundPresenter {

    private static let lastPresentedKey = "screenshotCaptureLastAutoPresentedDraftID"
    nonisolated static let freshDraftPresentationWindow: TimeInterval = 10 * 60

    static func present(draftID: UUID) {
        ReceiptBookingPagePresenter.shared.present(.captureReview(draftID: draftID))
    }

    static func acknowledge(draftID: UUID) {
        UserDefaults.standard.set(draftID.uuidString, forKey: lastPresentedKey)
    }

    @discardableResult
    static func presentIfNeeded(now: Date = Date()) -> Bool {
        guard let latest = ScreenshotCaptureResultStore.shared.loadDraftsSync(now: now).first else {
            return false
        }
        guard isFreshlyCreated(latest.createdAt, now: now) else { return false }
        guard latest.draftID.uuidString != UserDefaults.standard.string(forKey: lastPresentedKey) else {
            return false
        }
        present(draftID: latest.draftID)
        return true
    }

    nonisolated static func isFreshlyCreated(_ createdAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return age >= 0 && age <= freshDraftPresentationWindow
    }
}
