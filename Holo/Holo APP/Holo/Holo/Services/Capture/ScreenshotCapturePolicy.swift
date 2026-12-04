//
//  ScreenshotCapturePolicy.swift
//  Holo
//
//  全能截图捕捉 · 纯函数自动落库门禁（不碰 UI / 网络 / CoreData）
//  口径：
//  - 账单：沿用最严置信度与既有自动写总闸
//  - 任务：安全时直接落入收件箱（intent >= 0.80 && title >= 0.80 && 无 guards）
//  - 想法：安全时后台静默收藏（intent >= 0.80 && content >= 0.80 && 无 guards）
//  - 复合图（mixed）：一律进入统一复核页
//

import Foundation

enum ScreenshotCapturePolicyThresholds {
    static let taskIntent: Double = 0.80
    static let taskTitle: Double = 0.80
    static let thoughtIntent: Double = 0.80
    static let thoughtContent: Double = 0.80
}

enum ScreenshotCapturePolicyDecision: Sendable, Equatable {
    case autoCommit(ScreenshotCaptureTargetKind)
    case needsReview([ScreenshotCaptureReason])
    case reject(ScreenshotCaptureReason, userMessage: String?)
}

enum ScreenshotCapturePolicy {

    static func evaluate(
        payload: HoloVisionCapturePayload,
        guards: [HoloVisionGuard],
        mode: ScreenshotCaptureMode,
        billPolicyDecision: ReceiptBookingPolicyDecision?,
        billAutoCommitAllowed: Bool
    ) -> ScreenshotCapturePolicyDecision {
        // 1. 拒识优先级最高
        if payload.captureIntent == "reject" {
            if guards.contains(where: { $0.reason == "domain_disabled_cleared" }) {
                return .reject(.rejectDomainDisabled, userMessage: payload.rejectReason)
            }
            if payload.imageType == "foreign_currency"
                || payload.imageType == "transfer_screenshot"
                || payload.imageType == "wealth_screenshot"
                || payload.imageType == "pending_order" {
                return .reject(.rejectBill, userMessage: payload.rejectReason)
            }
            return .reject(.rejectNoActionableContent, userMessage: payload.rejectReason)
        }

        // 2. 复合图一律走统一复核页
        if payload.captureIntent == "mixed" {
            return .needsReview([.reviewMixedContent])
        }

        // 3. 用户显式要求「始终先确认」
        if mode == .alwaysReview {
            return .needsReview([.reviewAlwaysConfirm])
        }

        let hasGuards = !guards.isEmpty

        // 4. 分域门禁
        switch payload.captureIntent {
        case "bill":
            guard let billPolicyDecision else {
                return .needsReview([.reviewBillNeedsConfirm])
            }
            switch billPolicyDecision {
            case .reject:
                return .reject(.rejectBill, userMessage: payload.rejectReason)
            case .needsReview:
                return .needsReview([.reviewBillNeedsConfirm])
            case .autoCommit:
                guard billAutoCommitAllowed else {
                    return .needsReview([.reviewBillNeedsConfirm])
                }
                return .autoCommit(.bill)
            }

        case "task":
            guard !payload.tasks.isEmpty else {
                return .reject(.rejectNoActionableContent, userMessage: payload.rejectReason)
            }
            if hasGuards {
                return .needsReview([.reviewContractGuarded])
            }
            let confident = payload.tasks.allSatisfy { task in
                (task.confidence.intent ?? 0) >= ScreenshotCapturePolicyThresholds.taskIntent
                    && (task.confidence.title ?? 0) >= ScreenshotCapturePolicyThresholds.taskTitle
            }
            return confident ? .autoCommit(.task) : .needsReview([.reviewTaskLowConfidence])

        case "thought":
            guard let thought = payload.thought,
                  !thought.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .reject(.rejectNoActionableContent, userMessage: payload.rejectReason)
            }
            if hasGuards {
                return .needsReview([.reviewContractGuarded])
            }
            let intentConf = thought.confidence.intent ?? 0
            let contentConf = thought.confidence.content ?? 0
            if intentConf >= ScreenshotCapturePolicyThresholds.thoughtIntent
                && contentConf >= ScreenshotCapturePolicyThresholds.thoughtContent {
                return .autoCommit(.thought)
            }
            return .needsReview([.reviewThoughtLowConfidence])

        default:
            return .reject(.rejectNoActionableContent, userMessage: payload.rejectReason)
        }
    }
}
