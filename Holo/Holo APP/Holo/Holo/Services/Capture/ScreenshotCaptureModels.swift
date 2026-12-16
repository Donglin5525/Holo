//
//  ScreenshotCaptureModels.swift
//  Holo
//
//  全能截图捕捉 · 纯值领域契约（不承载 CoreData 对象或 UIImage）
//

import Foundation

/// 快捷指令识别范围
enum ScreenshotCaptureScope: String, Codable, Sendable, Equatable, CaseIterable {
    case auto
    case billOnly
    case taskOnly
    case thoughtOnly
}

/// 处理方式：安全时自动处理 / 始终先确认
enum ScreenshotCaptureMode: String, Codable, Sendable, Equatable, CaseIterable {
    case autoWhenSafe
    case alwaysReview
}

/// 捕捉来源
enum ScreenshotCaptureSource: String, Codable, Sendable, Equatable {
    case shortcutScreenshot
    case shareSheet
}

/// 捕捉请求
struct ScreenshotCaptureRequest: Sendable {
    let rawImageData: Data
    let source: ScreenshotCaptureSource
    let scope: ScreenshotCaptureScope
    let mode: ScreenshotCaptureMode
    let caption: String?
    let capturedAt: Date
    let invocationID: UUID
    let attachOriginalImage: Bool
}

/// 目标模块类型
enum ScreenshotCaptureTargetKind: String, Codable, Sendable, Equatable {
    case bill
    case task
    case thought
    case mixed
}

/// 稳定原因码（复核 / 拒识 / 失败）
enum ScreenshotCaptureReason: String, Codable, Sendable, Equatable, CaseIterable {
    case reviewAlwaysConfirm = "review.alwaysConfirm"
    case reviewMixedContent = "review.mixedContent"
    case reviewBillNeedsConfirm = "review.billNeedsConfirm"
    case reviewTaskLowConfidence = "review.taskLowConfidence"
    case reviewThoughtLowConfidence = "review.thoughtLowConfidence"
    case reviewContractGuarded = "review.contractGuarded"
    case rejectNoActionableContent = "reject.noActionableContent"
    case rejectBill = "reject.bill"
    case rejectDomainDisabled = "reject.domainDisabled"
    case rejectInvalidImage = "reject.invalidImage"
    case failureNotConfigured = "failure.notConfigured"
    case failureNetwork = "failure.network"
    case failureRateLimited = "failure.rateLimited"
    case failureQuotaExceeded = "failure.quotaExceeded"
    case failureServer = "failure.server"
    case failureCancelled = "failure.cancelled"

    nonisolated var userMessage: String {
        switch self {
        case .reviewAlwaysConfirm:
            return String(localized: "已识别完成，等你确认后保存。")
        case .reviewMixedContent:
            return String(localized: "识别到多类内容，请在 Holo 内勾选保存。")
        case .reviewBillNeedsConfirm:
            return String(localized: "账单需要核对后入账。")
        case .reviewTaskLowConfidence:
            return String(localized: "待办内容不够明确，请核对后存入收件箱。")
        case .reviewThoughtLowConfidence:
            return String(localized: "想法内容不够明确，请核对后保存。")
        case .reviewContractGuarded:
            return String(localized: "识别结果有调整，请打开 Holo 核对。")
        case .rejectNoActionableContent:
            return String(localized: "这张截图里没有可识别的账单、待办或想法。")
        case .rejectBill:
            return String(localized: "这张图不符合记账条件，未入账。")
        case .rejectDomainDisabled:
            return String(localized: "当前在设置中关闭了对应识别类型，未保存。")
        case .rejectInvalidImage:
            return String(localized: "没有收到有效图片，未保存。请检查快捷指令是否已添加并连接「截屏」。")
        case .failureNotConfigured:
            return String(localized: "请先打开 Holo 开启 AI 图片识别。")
        case .failureNetwork:
            return String(localized: "网络不可用，截图仍在照片里，可稍后重试。")
        case .failureRateLimited:
            return String(localized: "识别请求过于频繁，请稍后再试。")
        case .failureQuotaExceeded:
            return HoloQuotaError.monthlyCreditsExhaustedMessage(isPlusActive: false)
        case .failureServer:
            return String(localized: "识别没有成功，可稍后重试。")
        case .failureCancelled:
            return String(localized: "已取消识别。")
        }
    }
}

/// 成功写入回执
struct ScreenshotCaptureCommitReceipt: Codable, Sendable, Equatable {
    let resultID: UUID
    let targetKind: ScreenshotCaptureTargetKind
    let title: String
    let summaryText: String
    let attachedOriginalImage: Bool
    let transactionIDs: [UUID]
    let taskIDs: [UUID]
    let thoughtID: UUID?
    let sourceKey: String
}

/// 复核草案快照
nonisolated struct ScreenshotCaptureReviewSnapshot: Codable, Sendable, Equatable, Identifiable, Hashable {
    var id: UUID { draftID }
    let draftID: UUID
    let captureIntent: String
    let imageType: String
    let reasons: [ScreenshotCaptureReason]
    let createdAt: Date
    let sourceKey: String
    let attachOriginalImage: Bool
    let tasks: [CapturedTaskDraft]
    let thought: CapturedThoughtDraft?
    let billMerchant: String?
    let billAmountText: String?
    let billReceiptDraftID: UUID?

    struct CapturedTaskDraft: Codable, Sendable, Equatable, Hashable {
        let title: String
        let notes: String?
        let dueDateText: String?
        let isAllDay: Bool
        let plannedStartText: String?
        let plannedEndText: String?
        let subtasks: [String]
        let sourceQuote: String?
    }

    struct CapturedThoughtDraft: Codable, Sendable, Equatable, Hashable {
        let title: String?
        let content: String
        let sourceHint: String?
    }
}

struct ScreenshotCaptureFailure: Sendable, Equatable {
    let reason: ScreenshotCaptureReason
    let retryable: Bool
    let userMessage: String
    var upgradeAvailable: Bool = false
}

enum ScreenshotCaptureOutcome: Sendable {
    case committed(ScreenshotCaptureCommitReceipt)
    case duplicate(targetKind: ScreenshotCaptureTargetKind, summaryText: String)
    case needsReview(ScreenshotCaptureReviewSnapshot)
    case rejected(reason: ScreenshotCaptureReason, userMessage: String)
    case failed(ScreenshotCaptureFailure)
}
