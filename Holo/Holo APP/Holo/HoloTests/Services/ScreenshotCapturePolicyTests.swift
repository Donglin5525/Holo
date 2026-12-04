//
//  ScreenshotCapturePolicyTests.swift
//  HoloTests
//
//  全能截图捕捉 · 门禁策略、结果播报与快捷指令文案单元测试
//

import XCTest
@testable import Holo

@MainActor
final class ScreenshotCapturePolicyTests: XCTestCase {

    private func emptyBilling() -> HoloVisionCaptureBilling {
        HoloVisionCaptureBilling(
            paymentStatus: "unknown",
            paymentStatusOriginalText: nil,
            currency: "CNY",
            merchant: nil,
            paidAt: nil,
            paymentChannel: nil,
            amountOriginalText: nil,
            transactions: []
        )
    }

    func testTaskAutoCommitsToInboxWhenConfidentAndUnguarded() {
        let payload = HoloVisionCapturePayload(
            schemaVersion: 5,
            captureIntent: "task",
            imageType: "chat_action",
            confidence: 0.92,
            rejectReason: nil,
            billing: emptyBilling(),
            tasks: [
                HoloVisionCaptureTask(
                    title: "周五前提交 Q4 复盘文档",
                    notes: nil,
                    dueDate: "2026-12-04",
                    dueDateOriginalText: "周五前",
                    isAllDay: true,
                    plannedStart: nil,
                    plannedEnd: nil,
                    subtasks: ["整理营收图"],
                    sourceQuote: nil,
                    confidence: .init(intent: 0.90, title: 0.92, time: 0.85)
                )
            ],
            thought: nil
        )

        let decision = ScreenshotCapturePolicy.evaluate(
            payload: payload,
            guards: [],
            mode: .autoWhenSafe,
            billPolicyDecision: nil,
            billAutoCommitAllowed: false
        )
        XCTAssertEqual(decision, .autoCommit(.task))
    }

    func testThoughtAutoCommitsSilentlyWhenConfidentAndUnguarded() {
        let payload = HoloVisionCapturePayload(
            schemaVersion: 5,
            captureIntent: "thought",
            imageType: "article_clip",
            confidence: 0.95,
            rejectReason: nil,
            billing: emptyBilling(),
            tasks: [],
            thought: HoloVisionCaptureThought(
                title: "设计的克制",
                content: "好的工具不是把按钮摊在桌面上。",
                sourceHint: "微信读书",
                keepOriginalImage: true,
                confidence: .init(intent: 0.95, content: 0.94)
            )
        )

        let decision = ScreenshotCapturePolicy.evaluate(
            payload: payload,
            guards: [],
            mode: .autoWhenSafe,
            billPolicyDecision: nil,
            billAutoCommitAllowed: false
        )
        XCTAssertEqual(decision, .autoCommit(.thought))
    }

    func testMixedIntentAlwaysGoesToReview() {
        let payload = HoloVisionCapturePayload(
            schemaVersion: 5,
            captureIntent: "mixed",
            imageType: "mixed",
            confidence: 0.96,
            rejectReason: nil,
            billing: emptyBilling(),
            tasks: [
                HoloVisionCaptureTask(
                    title: "乘坐 G123",
                    notes: nil,
                    dueDate: "2026-12-05",
                    dueDateOriginalText: nil,
                    isAllDay: false,
                    plannedStart: nil,
                    plannedEnd: nil,
                    subtasks: [],
                    sourceQuote: nil,
                    confidence: .init(intent: 0.98, title: 0.98, time: 0.98)
                )
            ],
            thought: nil
        )

        let decision = ScreenshotCapturePolicy.evaluate(
            payload: payload,
            guards: [],
            mode: .autoWhenSafe,
            billPolicyDecision: .autoCommit,
            billAutoCommitAllowed: true
        )
        XCTAssertEqual(decision, .needsReview([.reviewMixedContent]))
    }

    func testBillFollowsStrictAutoCommitSwitch() {
        let payload = HoloVisionCapturePayload(
            schemaVersion: 5,
            captureIntent: "bill",
            imageType: "payment_screenshot",
            confidence: 0.96,
            rejectReason: nil,
            billing: emptyBilling(),
            tasks: [],
            thought: nil
        )

        let blocked = ScreenshotCapturePolicy.evaluate(
            payload: payload,
            guards: [],
            mode: .autoWhenSafe,
            billPolicyDecision: .autoCommit,
            billAutoCommitAllowed: false
        )
        XCTAssertEqual(blocked, .needsReview([.reviewBillNeedsConfirm]))

        let allowed = ScreenshotCapturePolicy.evaluate(
            payload: payload,
            guards: [],
            mode: .autoWhenSafe,
            billPolicyDecision: .autoCommit,
            billAutoCommitAllowed: true
        )
        XCTAssertEqual(allowed, .autoCommit(.bill))
    }

    func testDisabledDomainAndAlwaysReviewAndGuardedTask() {
        let rejectPayload = HoloVisionCapturePayload(
            schemaVersion: 5,
            captureIntent: "reject",
            imageType: "unrelated",
            confidence: 0.90,
            rejectReason: "当前已在设置中关闭该识别类型",
            billing: emptyBilling(),
            tasks: [],
            thought: nil
        )
        let disabled = ScreenshotCapturePolicy.evaluate(
            payload: rejectPayload,
            guards: [HoloVisionGuard(field: "tasks", reason: "domain_disabled_cleared")],
            mode: .autoWhenSafe,
            billPolicyDecision: nil,
            billAutoCommitAllowed: false
        )
        XCTAssertEqual(disabled, .reject(.rejectDomainDisabled, userMessage: "当前已在设置中关闭该识别类型"))

        let taskPayload = HoloVisionCapturePayload(
            schemaVersion: 5,
            captureIntent: "task",
            imageType: "chat_action",
            confidence: 0.95,
            rejectReason: nil,
            billing: emptyBilling(),
            tasks: [
                HoloVisionCaptureTask(
                    title: "整理设计稿",
                    notes: nil,
                    dueDate: nil,
                    dueDateOriginalText: nil,
                    isAllDay: false,
                    plannedStart: nil,
                    plannedEnd: nil,
                    subtasks: [],
                    sourceQuote: nil,
                    confidence: .init(intent: 0.95, title: 0.95, time: 0.5)
                )
            ],
            thought: nil
        )

        let guarded = ScreenshotCapturePolicy.evaluate(
            payload: taskPayload,
            guards: [HoloVisionGuard(field: "tasks[0].plannedRange", reason: "invalid_planned_range_cleared")],
            mode: .autoWhenSafe,
            billPolicyDecision: nil,
            billAutoCommitAllowed: false
        )
        XCTAssertEqual(guarded, .needsReview([.reviewContractGuarded]))

        let alwaysReview = ScreenshotCapturePolicy.evaluate(
            payload: taskPayload,
            guards: [],
            mode: .alwaysReview,
            billPolicyDecision: nil,
            billAutoCommitAllowed: false
        )
        XCTAssertEqual(alwaysReview, .needsReview([.reviewAlwaysConfirm]))
    }

    func testSurfacerWindowAndCancelSuppression() {
        let now = Date()
        let freshTask = ScreenshotCaptureResultStore.StoredResult(
            id: UUID(),
            createdAt: now.addingTimeInterval(-60),
            kind: .committed,
            targetKind: .task,
            reasonCode: nil,
            title: "取快递",
            summaryText: "取快递",
            sourceKey: "k1",
            transactionIDs: [],
            taskIDs: [UUID()],
            thoughtID: nil,
            draftID: nil,
            attachedOriginalImage: true,
            editableText: "取快递",
            undoneAt: nil
        )
        XCTAssertTrue(ScreenshotCaptureResultSurfacer.shouldSurface(latest: freshTask, lastSurfacedID: nil, now: now))
        XCTAssertFalse(ScreenshotCaptureResultSurfacer.shouldSurface(latest: freshTask, lastSurfacedID: freshTask.id.uuidString, now: now))

        let cancelled = ScreenshotCaptureOutcome.failed(
            ScreenshotCaptureFailure(reason: .failureCancelled, retryable: false, userMessage: "已取消")
        )
        XCTAssertNil(ScreenshotCaptureNotificationService.makeRequest(for: cancelled))
    }

    func testNotificationCategoryAndDeepLinkRouting() {
        let category = ScreenshotCaptureNotificationService.makeNotificationCategory()
        XCTAssertEqual(category.identifier, ScreenshotCaptureNotificationService.categoryIdentifier)
        let actionIds = Set(category.actions.map(\.identifier))
        XCTAssertEqual(actionIds, [
            ScreenshotCaptureNotificationService.actionViewIdentifier,
            ScreenshotCaptureNotificationService.actionConvertToTaskIdentifier,
            ScreenshotCaptureNotificationService.actionConvertToThoughtIdentifier,
            ScreenshotCaptureNotificationService.actionUndoIdentifier,
        ])

        let draftID = UUID()
        let routed = TodoNotificationService.routeDefaultActionTap(
            category: ScreenshotCaptureNotificationService.categoryIdentifier,
            userInfo: ["draftID": draftID.uuidString]
        )
        XCTAssertEqual(routed, "screenshotCaptureDraft")
    }

    func testCoordinatorPlannedRangeValidation() {
        let valid = ScreenshotCaptureCoordinator.resolveValidPlannedRange(
            startText: "2026-12-05T14:30",
            endText: "2026-12-05T18:48"
        )
        XCTAssertNotNil(valid.0)
        XCTAssertNotNil(valid.1)

        // 跨天或结束早于开始必须成对清空，防止落库崩溃
        let crossDay = ScreenshotCaptureCoordinator.resolveValidPlannedRange(
            startText: "2026-12-05T22:00",
            endText: "2026-12-06T01:00"
        )
        XCTAssertNil(crossDay.0)
        XCTAssertNil(crossDay.1)

        let reversed = ScreenshotCaptureCoordinator.resolveValidPlannedRange(
            startText: "2026-12-05T18:00",
            endText: "2026-12-05T14:00"
        )
        XCTAssertNil(reversed.0)
        XCTAssertNil(reversed.1)
    }

    func testResultStoreDraftRoundTripAndFreshWindow() async {
        let draftID = UUID()
        let snapshot = ScreenshotCaptureReviewSnapshot(
            draftID: draftID,
            captureIntent: "mixed",
            imageType: "mixed",
            reasons: [.reviewMixedContent],
            createdAt: Date(),
            sourceKey: "test-source-key",
            attachOriginalImage: true,
            tasks: [
                .init(
                    title: "乘坐 G123 前往上海虹桥",
                    notes: nil,
                    dueDateText: "2026-12-05",
                    isAllDay: false,
                    plannedStartText: "2026-12-05T14:30",
                    plannedEndText: "2026-12-05T18:48",
                    subtasks: [],
                    sourceQuote: nil
                )
            ],
            thought: nil,
            billMerchant: "铁路12306",
            billAmountText: "¥553.00",
            billReceiptDraftID: nil
        )
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0])
        await ScreenshotCaptureResultStore.shared.saveDraft(snapshot, evidenceJPEG: jpeg)

        let loaded = ScreenshotCaptureResultStore.shared.loadDraftSync(id: draftID)
        XCTAssertEqual(loaded?.draftID, draftID)
        XCTAssertEqual(ScreenshotCaptureResultStore.shared.loadEvidenceImageDataSync(draftID: draftID), jpeg)

        await ScreenshotCaptureResultStore.shared.discardDraft(draftID: draftID)
        XCTAssertNil(ScreenshotCaptureResultStore.shared.loadDraftSync(id: draftID))

        let now = Date()
        XCTAssertTrue(ScreenshotCaptureForegroundPresenter.isFreshlyCreated(now.addingTimeInterval(-120), now: now))
        XCTAssertFalse(ScreenshotCaptureForegroundPresenter.isFreshlyCreated(now.addingTimeInterval(-700), now: now))
    }

    func testInvalidImageMessagePointsToShortcutConnection() {
        let captureText = ScreenshotCaptureReason.rejectInvalidImage.userMessage
        XCTAssertTrue(captureText.contains("没有收到有效图片"), "全能捕捉未收到图片文案应明确告知：\(captureText)")
        XCTAssertTrue(captureText.contains("快捷指令"), "全能捕捉应引导检查快捷指令连接：\(captureText)")
    }
}
