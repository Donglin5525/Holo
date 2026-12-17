//
//  ReceiptBookingResultSurfacerTests.swift
//  HoloTests
//
//  图片快捷记账「结果播报必达」（2026-10-14 东林实锤：转账截图等拒识图
//  什么都不提示）：纯逻辑锁定——
//  - message：拒识带原因、失败区分限流、重复/已记有摘要、删除留痕与
//    needsReview/undone 不播报
//  - shouldSurface：窗口内 + 未播过 + 该播的种类三闸
//  - isFresh：边界与未来时间
//

import XCTest
@testable import Holo

@MainActor
final class ReceiptBookingResultSurfacerTests: XCTestCase {

    private let key = "receiptBookingLastSurfacedResultID"
    private let captureKey = "screenshotCaptureLastSurfacedResultID"

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: captureKey)
        try await super.tearDown()
    }

    // MARK: - 构造辅助

    private func makeResult(
        kind: ReceiptBookingResultStore.StoredOutcomeKind,
        reasonCode: String? = nil,
        summaryText: String? = nil,
        createdAt: Date = Date()
    ) -> ReceiptBookingResultStore.StoredResult {
        ReceiptBookingResultStore.StoredResult(
            id: UUID(),
            createdAt: createdAt,
            kind: kind,
            reasonCode: reasonCode,
            summaryText: summaryText,
            transactionID: nil,
            additionalTransactionIDs: nil,
            draftID: nil,
            undoToken: nil,
            usedDefaultAccount: false,
            undoneAt: nil
        )
    }

    // MARK: - message（播报文案）

    func testRejectedTransferMessage() {
        let result = makeResult(kind: .rejected, reasonCode: ReceiptBookingReason.rejectTransfer.rawValue)

        let toast = ReceiptBookingResultSurfacer.message(for: result)

        XCTAssertNotNil(toast)
        XCTAssertEqual(toast?.type, .warning)
        XCTAssertTrue(toast?.text.contains("这笔没有入账") == true, "必须点明没入账")
        XCTAssertTrue(
            toast?.text.contains(ReceiptBookingReason.rejectTransfer.rejectionUserText) == true,
            "原因文案与通知/快捷指令结果文字同一口径"
        )
    }

    func testRejectedImageUnreadableMessagePointsToShortcut() {
        let result = makeResult(kind: .rejected, reasonCode: ReceiptBookingReason.rejectImageUnreadable.rawValue)

        let toast = ReceiptBookingResultSurfacer.message(for: result)

        XCTAssertNotNil(toast)
        XCTAssertEqual(toast?.type, .warning)
        XCTAssertTrue(toast?.text.contains("这笔没有入账") == true)
        XCTAssertTrue(toast?.text.contains("没有收到有效图片") == true)
        XCTAssertTrue(toast?.text.contains("快捷指令") == true)
        XCTAssertFalse(toast?.text.contains("没认出可靠的金额") == true)
    }

    func testRejectedWithoutReasonCodeIsOperationLogNotSurfaced() {
        // 列表里删掉待复核的留痕（kind=rejected 但无原因码）：用户自己删的不播报
        let result = makeResult(kind: .rejected, reasonCode: nil, summaryText: "已删除一条待复核记录")

        XCTAssertNil(ReceiptBookingResultSurfacer.message(for: result))
    }

    func testFailedQuotaExceededUsesUnifiedMessage() {
        let freeMessage = HoloQuotaError.monthlyCreditsExhaustedMessage(isPlusActive: false)
        let result = makeResult(
            kind: .failed,
            reasonCode: ReceiptBookingReason.failureQuotaExceeded.rawValue,
            summaryText: freeMessage
        )

        let toast = ReceiptBookingResultSurfacer.message(for: result)

        XCTAssertEqual(toast?.type, .warning)
        XCTAssertEqual(toast?.text, freeMessage)
        XCTAssertFalse(toast?.text.contains("稍后再试") == true)
    }

    func testFailedRateLimitedUsesRateLimitText() {
        let result = makeResult(kind: .failed, reasonCode: ReceiptBookingReason.failureRateLimited.rawValue)

        let toast = ReceiptBookingResultSurfacer.message(for: result)

        XCTAssertEqual(toast?.type, .error)
        XCTAssertTrue(toast?.text.contains("请求过于频繁") == true)
        XCTAssertFalse(toast?.text.contains("积分") == true)
    }

    func testFailedGenericUsesRetryText() {
        let result = makeResult(kind: .failed, reasonCode: ReceiptBookingReason.failureNetwork.rawValue)

        let toast = ReceiptBookingResultSurfacer.message(for: result)

        XCTAssertEqual(toast?.type, .error)
        XCTAssertTrue(toast?.text.contains("截图仍在照片里") == true)
    }

    func testDuplicateWithSummarySurfaced() {
        let result = makeResult(kind: .duplicate, summaryText: "¥35.00 · 测试商户")

        let toast = ReceiptBookingResultSurfacer.message(for: result)

        XCTAssertEqual(toast?.type, .info)
        XCTAssertTrue(toast?.text.contains("¥35.00") == true)
    }

    func testDuplicateWithoutSummaryNotSurfaced() {
        XCTAssertNil(ReceiptBookingResultSurfacer.message(for: makeResult(kind: .duplicate)))
    }

    func testNeedsReviewAndUndoneNotSurfaced() {
        // needsReview 由复核页必达通道负责；undone 是用户自己撤销的
        XCTAssertNil(ReceiptBookingResultSurfacer.message(for: makeResult(kind: .needsReview)))
        XCTAssertNil(ReceiptBookingResultSurfacer.message(for: makeResult(kind: .undone)))
    }

    func testBookedSurfacesSummary() {
        let result = makeResult(kind: .booked, summaryText: "已记 ¥19.90 · 瑞幸咖啡")

        let toast = ReceiptBookingResultSurfacer.message(for: result)

        XCTAssertEqual(toast?.text, "已记 ¥19.90 · 瑞幸咖啡")
        XCTAssertEqual(toast?.type, .success)
    }

    // MARK: - shouldSurface（三闸：新鲜 + 未播过 + 该播）

    func testShouldSurfaceFreshUnseenRejection() {
        let result = makeResult(kind: .rejected, reasonCode: ReceiptBookingReason.rejectUnrelated.rawValue)

        XCTAssertTrue(ReceiptBookingResultSurfacer.shouldSurface(latest: result, lastSurfacedID: nil, now: Date()))
    }

    func testShouldNotSurfaceAlreadySurfacedResult() {
        let result = makeResult(kind: .rejected, reasonCode: ReceiptBookingReason.rejectUnrelated.rawValue)

        XCTAssertFalse(
            ReceiptBookingResultSurfacer.shouldSurface(
                latest: result, lastSurfacedID: result.id.uuidString, now: Date()
            ),
            "同一条结果只播一次"
        )
    }

    func testShouldNotSurfaceStaleResult() {
        let result = makeResult(
            kind: .rejected,
            reasonCode: ReceiptBookingReason.rejectUnrelated.rawValue,
            createdAt: Date().addingTimeInterval(-11 * 60)
        )

        XCTAssertFalse(
            ReceiptBookingResultSurfacer.shouldSurface(latest: result, lastSurfacedID: nil, now: Date()),
            "10 分钟外的历史结果不翻旧账"
        )
    }

    func testShouldNotSurfaceWhenNothingToSay() {
        // 最新一条是不该播的种类（如 needsReview）时整条通道静默
        let result = makeResult(kind: .needsReview)

        XCTAssertFalse(ReceiptBookingResultSurfacer.shouldSurface(latest: result, lastSurfacedID: nil, now: Date()))
        XCTAssertFalse(ReceiptBookingResultSurfacer.shouldSurface(latest: nil, lastSurfacedID: nil, now: Date()))
    }

    // MARK: - isFresh 边界

    func testFreshnessWindowBoundary() {
        let now = Date()
        XCTAssertTrue(ReceiptBookingResultSurfacer.isFresh(now.addingTimeInterval(-10 * 60), now: now))
        XCTAssertFalse(ReceiptBookingResultSurfacer.isFresh(now.addingTimeInterval(-10 * 60 - 1), now: now))
        XCTAssertFalse(
            ReceiptBookingResultSurfacer.isFresh(now.addingTimeInterval(5), now: now),
            "未来时间（时钟偏差）不算新鲜"
        )
    }

    // MARK: - 前台复核确认落已播标记（不延迟到下次打开 App 补弹）

    func testAcknowledgePreventsForegroundResurfaceForReceiptBooking() {
        let result = makeResult(kind: .booked, summaryText: "复核入账 1 笔")
        ReceiptBookingResultSurfacer.acknowledge(resultID: result.id)

        let stored = UserDefaults.standard.string(forKey: key)
        XCTAssertEqual(stored, result.id.uuidString)
        XCTAssertFalse(
            ReceiptBookingResultSurfacer.shouldSurface(latest: result, lastSurfacedID: stored, now: Date()),
            "前台复核页已当场播报并 acknowledge 后，回前台兜底不得再次补弹"
        )
    }

    func testAcknowledgePreventsForegroundResurfaceForScreenshotCapture() {
        let resultID = UUID()
        let result = ScreenshotCaptureResultStore.StoredResult(
            id: resultID,
            createdAt: Date(),
            kind: .committed,
            targetKind: .bill,
            reasonCode: nil,
            title: "瑞幸咖啡",
            summaryText: "已记 ¥19.90",
            sourceKey: "test-source",
            transactionIDs: [UUID()],
            taskIDs: [],
            thoughtID: nil,
            draftID: nil,
            attachedOriginalImage: false,
            editableText: nil,
            undoneAt: nil
        )
        ScreenshotCaptureResultSurfacer.acknowledge(resultID: resultID)

        let stored = UserDefaults.standard.string(forKey: captureKey)
        XCTAssertEqual(stored, resultID.uuidString)
        XCTAssertFalse(
            ScreenshotCaptureResultSurfacer.shouldSurface(latest: result, lastSurfacedID: stored, now: Date()),
            "全能截图捕捉复核页已当场播报并 acknowledge 后，回前台兜底不得重复补弹"
        )
    }

    // MARK: - 积分用尽通知与回前台每月一次付费墙补弹

    func testQuotaPaywallSurfacerRespectsWindowMonthCapAndPlusStatus() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let dec16 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 11, minute: 12))!
        let pending31MinAgo = dec16.addingTimeInterval(-31 * 60)

        // 免费用户 24 小时内被拒且本月未弹过 → 允许自动补弹
        XCTAssertTrue(
            ScreenshotQuotaPaywallSurfacer.shouldAutoPresent(
                pendingAt: pending31MinAgo,
                lastAutoPresentedMonth: nil,
                isPlusActive: false,
                now: dec16,
                calendar: calendar
            )
        )

        // 同一自然月已弹过 1 次 → 不再打扰
        XCTAssertFalse(
            ScreenshotQuotaPaywallSurfacer.shouldAutoPresent(
                pendingAt: pending31MinAgo,
                lastAutoPresentedMonth: "2026-12",
                isPlusActive: false,
                now: dec16,
                calendar: calendar
            )
        )

        // 跨到下个自然月 → 重新允许弹 1 次
        let jan02 = calendar.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 10, minute: 0))!
        XCTAssertTrue(
            ScreenshotQuotaPaywallSurfacer.shouldAutoPresent(
                pendingAt: jan02.addingTimeInterval(-60 * 60),
                lastAutoPresentedMonth: "2026-12",
                isPlusActive: false,
                now: jan02,
                calendar: calendar
            )
        )

        // 超过 24 小时窗口 → 不翻旧账
        XCTAssertFalse(
            ScreenshotQuotaPaywallSurfacer.shouldAutoPresent(
                pendingAt: dec16.addingTimeInterval(-25 * 3600),
                lastAutoPresentedMonth: nil,
                isPlusActive: false,
                now: dec16,
                calendar: calendar
            )
        )

        // Plus 用户 → 绝不弹付费墙
        XCTAssertFalse(
            ScreenshotQuotaPaywallSurfacer.shouldAutoPresent(
                pendingAt: pending31MinAgo,
                lastAutoPresentedMonth: nil,
                isPlusActive: true,
                now: dec16,
                calendar: calendar
            )
        )
    }

    func testQuotaNotificationsAttachPaywallActionOnlyForUpgradeableUsers() {
        let freeMsg = HoloQuotaError.monthlyCreditsExhaustedMessage(isPlusActive: false)
        let plusMsg = HoloQuotaError.monthlyCreditsExhaustedMessage(isPlusActive: true)

        // 快捷指令识图记账：免费用户带 openQuotaPaywall，Plus 不带
        let freeReceiptReq = ReceiptBookingNotificationService.makeRequest(
            for: .failed(ReceiptBookingFailure(
                reason: .failureQuotaExceeded,
                retryable: false,
                userMessage: freeMsg,
                upgradeAvailable: true
            )),
            deferredReviewReminder: false
        )
        XCTAssertEqual(freeReceiptReq?.content.title, String(localized: "本月 AI 积分已用完"))
        XCTAssertEqual(freeReceiptReq?.content.body, freeMsg)
        XCTAssertEqual(freeReceiptReq?.content.userInfo["action"] as? String, "openQuotaPaywall")

        let plusReceiptReq = ReceiptBookingNotificationService.makeRequest(
            for: .failed(ReceiptBookingFailure(
                reason: .failureQuotaExceeded,
                retryable: false,
                userMessage: plusMsg,
                upgradeAvailable: false
            )),
            deferredReviewReminder: false
        )
        XCTAssertEqual(plusReceiptReq?.content.title, String(localized: "本月 AI 积分已用完"))
        XCTAssertEqual(plusReceiptReq?.content.body, plusMsg)
        XCTAssertNil(plusReceiptReq?.content.userInfo["action"])

        // 全能截图捕捉：免费用户带 openQuotaPaywall，Plus 不带
        let freeCaptureReq = ScreenshotCaptureNotificationService.makeRequest(
            for: .failed(ScreenshotCaptureFailure(
                reason: .failureQuotaExceeded,
                retryable: false,
                userMessage: freeMsg,
                upgradeAvailable: true
            ))
        )
        XCTAssertEqual(freeCaptureReq?.content.title, String(localized: "本月 AI 积分已用完"))
        XCTAssertEqual(freeCaptureReq?.content.body, freeMsg)
        XCTAssertEqual(freeCaptureReq?.content.userInfo["action"] as? String, "openQuotaPaywall")

        let plusCaptureReq = ScreenshotCaptureNotificationService.makeRequest(
            for: .failed(ScreenshotCaptureFailure(
                reason: .failureQuotaExceeded,
                retryable: false,
                userMessage: plusMsg,
                upgradeAvailable: false
            ))
        )
        XCTAssertEqual(plusCaptureReq?.content.title, String(localized: "本月 AI 积分已用完"))
        XCTAssertEqual(plusCaptureReq?.content.body, plusMsg)
        XCTAssertNil(plusCaptureReq?.content.userInfo["action"])
    }
}
