//
//  HoloVisionCaptureService.swift
//  Holo
//
//  全能截图捕捉 · 视觉抽取客户端（POST /v1/ai/vision/capture，Schema v5）
//  响应形状真源：HoloBackend/src/app.js + HoloBackend/src/vision/captureContract.js
//  与旧版 /v1/ai/vision/extract 完全隔离，保障原有截图记账零退化。
//

import Foundation
import os.log

// MARK: - 请求 / 响应 DTO（强类型对齐后端真源）

struct HoloVisionCaptureRequest: Encodable {
    let image: String
    /// 多图合单（长图切片或连续小票，1~4 张 base64 JPEG；nil 时不编码，兼容老后端）
    var images: [String]? = nil
    let text: String?
    var capabilities: [String] = HoloVisionExtractionRequest.supportedCapabilities
    let enabledDomains: [String]
    /// 用户自定义记账分类紧凑树（可选；无自定义分类时不编码该键，兼容老后端）
    var customCategoriesHint: String? = nil
    /// 用户历史高频标准物品词（可选；供后端对齐 canonicalItem，无历史词时不编码该键，兼容老后端）
    var knownItemsHint: String? = nil
}

struct HoloVisionCaptureResponse: Decodable {
    let ok: Bool
    let capture: HoloVisionCapturePayload
    let guards: [HoloVisionGuard]?
    let automationPolicy: HoloVisionAutomationPolicy?
}

struct HoloVisionCapturePayload: Decodable {
    let schemaVersion: Int
    /// "bill" | "task" | "thought" | "mixed" | "reject"
    let captureIntent: String
    let imageType: String
    let confidence: Double
    let rejectReason: String?
    let billing: HoloVisionCaptureBilling
    let tasks: [HoloVisionCaptureTask]
    let thought: HoloVisionCaptureThought?
}

struct HoloVisionCaptureBilling: Decodable {
    let paymentStatus: String
    let paymentStatusOriginalText: String?
    let currency: String
    let merchant: String?
    let paidAt: String?
    let paymentChannel: String?
    let amountOriginalText: String?
    let transactions: [HoloVisionTransaction]

    /// 桥接为现有 ReceiptBooking / 账单解析可消费的 HoloVisionUnderstanding
    func asUnderstanding(
        imageType: String,
        confidence: Double,
        schemaVersion: Int,
        rejectReason: String?
    ) -> HoloVisionUnderstanding {
        HoloVisionUnderstanding(
            imageType: imageType,
            confidence: confidence,
            schemaVersion: schemaVersion,
            paymentStatus: paymentStatus,
            paymentStatusOriginalText: paymentStatusOriginalText,
            currency: currency,
            summary: merchant,
            merchant: merchant,
            paidAt: paidAt,
            paymentChannel: paymentChannel,
            amountOriginalText: amountOriginalText,
            items: nil,
            transactions: transactions,
            rejectReason: rejectReason
        )
    }
}

struct HoloVisionCaptureTaskConfidence: Decodable, Equatable {
    let intent: Double?
    let title: Double?
    let time: Double?
}

struct HoloVisionCaptureTask: Decodable, Equatable {
    let title: String
    let notes: String?
    let dueDate: String?
    let dueDateOriginalText: String?
    let isAllDay: Bool
    let plannedStart: String?
    let plannedEnd: String?
    let subtasks: [String]
    let sourceQuote: String?
    let confidence: HoloVisionCaptureTaskConfidence
}

struct HoloVisionCaptureThoughtConfidence: Decodable, Equatable {
    let intent: Double?
    let content: Double?
}

struct HoloVisionCaptureThought: Decodable, Equatable {
    let title: String?
    let content: String
    let sourceHint: String?
    let keepOriginalImage: Bool
    let confidence: HoloVisionCaptureThoughtConfidence
}

// MARK: - 服务

@MainActor
final class HoloVisionCaptureService {

    static let shared = HoloVisionCaptureService()

    private let logger = Logger(subsystem: "com.holo.app", category: "HoloVisionCapture")
    private let apiClient = APIClient.shared

    struct CaptureOutcome {
        let capture: HoloVisionCapturePayload
        let guards: [HoloVisionGuard]
        let automationPolicy: HoloVisionAutomationPolicy?
    }

    private init() {}

    func capture(
        rawImageData: Data,
        caption: String?,
        enabledDomains: [String],
        precompressedJPEG: Data? = nil
    ) async throws -> CaptureOutcome {
        do {
            return try await runWithTransientRetry(
                rawImageData: rawImageData,
                caption: caption,
                enabledDomains: enabledDomains,
                precompressedJPEG: precompressedJPEG
            )
        } catch let error as APIError {
            guard case .httpError(let statusCode, _) = error, statusCode == 413 else {
                throw error
            }
            do {
                return try await runWithTransientRetry(
                    rawImageData: rawImageData,
                    caption: caption,
                    enabledDomains: enabledDomains,
                    precompressedJPEG: nil,
                    aggressive: true
                )
            } catch APIError.httpError(413, _) {
                throw HoloVisionExtractionService.VisionError(
                    userMessage: String(localized: "这张图太大了，处理不了。换一张小一点的试试。")
                )
            }
        }
    }

    private func runWithTransientRetry(
        rawImageData: Data,
        caption: String?,
        enabledDomains: [String],
        precompressedJPEG: Data?,
        aggressive: Bool = false
    ) async throws -> CaptureOutcome {
        do {
            return try await performRequest(
                rawImageData: rawImageData,
                caption: caption,
                enabledDomains: enabledDomains,
                precompressedJPEG: precompressedJPEG,
                aggressive: aggressive
            )
        } catch let error as APIError {
            guard case .httpError(let statusCode, _) = error,
                  statusCode == 502 || statusCode == 503 || statusCode == 504 else {
                throw error
            }
            return try await performRequest(
                rawImageData: rawImageData,
                caption: caption,
                enabledDomains: enabledDomains,
                precompressedJPEG: precompressedJPEG,
                aggressive: aggressive
            )
        }
    }

    private func performRequest(
        rawImageData: Data,
        caption: String?,
        enabledDomains: [String],
        precompressedJPEG: Data?,
        aggressive: Bool
    ) async throws -> CaptureOutcome {
        let jpegs: [Data]
        let prepared = await HoloVisionImagePipeline.preparedVisionJPEGPayloadsInBackground(
            from: [rawImageData],
            aggressive: aggressive
        )
        if !prepared.isEmpty {
            jpegs = prepared
        } else if let precompressedJPEG {
            jpegs = [precompressedJPEG]
        } else {
            throw HoloVisionExtractionService.VisionError(
                userMessage: String(localized: "图片读取失败，请换一张试试")
            )
        }

        let trimmedCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let (customCategoriesHint, knownItemsHint) = await MainActor.run {
            (
                HoloCustomCategoryPromptBuilder.currentHint(queryText: trimmedCaption),
                TransactionLineItemRepository.shared.fetchTopNormalizedItemNamesHint()
            )
        }
        let encodedImages = jpegs.map { $0.base64EncodedString() }
        let request = APIRequest(
            baseURL: HoloBackendEnvironment.baseURL,
            path: "/v1/ai/vision/capture",
            method: .post,
            headers: [
                "Content-Type": "application/json",
                "X-Holo-Device-Id": HoloBackendDeviceIdentity.shared.deviceId,
            ],
            body: HoloVisionCaptureRequest(
                image: encodedImages[0],
                images: encodedImages.count > 1 ? encodedImages : nil,
                text: (trimmedCaption?.isEmpty == false) ? trimmedCaption : nil,
                enabledDomains: enabledDomains,
                customCategoriesHint: customCategoriesHint,
                knownItemsHint: knownItemsHint
            ),
            bodySizeLimitBytes: 10 * 1024 * 1024
        )
        let response: HoloVisionCaptureResponse = try await apiClient.send(request)
        var capture = response.capture
        var guards = response.guards ?? []

        // 自己名下卡转账护栏：剔除转给自己名下银行卡的笔，对齐现有账单安全线
        if capture.imageType == HoloVisionUnderstanding.personalTransfer {
            var understanding = capture.billing.asUnderstanding(
                imageType: capture.imageType,
                confidence: capture.confidence,
                schemaVersion: capture.schemaVersion,
                rejectReason: capture.rejectReason
            )
            let removed = understanding.removeOwnAccountTransfers {
                FinanceTransactionDraftResolver.shared.isOwnAccount(cardText: $0)
            }
            if removed > 0 {
                guards.append(HoloVisionGuard(field: "billing.transactions", reason: "own_account_transfer_removed"))
                let updatedBilling = HoloVisionCaptureBilling(
                    paymentStatus: understanding.paymentStatus ?? capture.billing.paymentStatus,
                    paymentStatusOriginalText: understanding.paymentStatusOriginalText,
                    currency: understanding.currency ?? capture.billing.currency,
                    merchant: understanding.merchant,
                    paidAt: understanding.paidAt,
                    paymentChannel: understanding.paymentChannel,
                    amountOriginalText: understanding.amountOriginalText,
                    transactions: understanding.transactions
                )
                let newIntent: String
                if !updatedBilling.transactions.isEmpty && !capture.tasks.isEmpty {
                    newIntent = "mixed"
                } else if !updatedBilling.transactions.isEmpty {
                    newIntent = "bill"
                } else if !capture.tasks.isEmpty {
                    newIntent = "task"
                } else if capture.thought != nil {
                    newIntent = "thought"
                } else {
                    newIntent = "reject"
                }
                capture = HoloVisionCapturePayload(
                    schemaVersion: capture.schemaVersion,
                    captureIntent: newIntent,
                    imageType: understanding.imageType,
                    confidence: capture.confidence,
                    rejectReason: newIntent == "reject"
                        ? String(localized: "这是自己账户之间的资金挪动，不计入收支。")
                        : capture.rejectReason,
                    billing: updatedBilling,
                    tasks: capture.tasks,
                    thought: capture.thought
                )
                logger.info("Removed \(removed) own-account transfer(s) in vision capture")
            }
        }

        return CaptureOutcome(
            capture: capture,
            guards: guards,
            automationPolicy: response.automationPolicy
        )
    }
}
