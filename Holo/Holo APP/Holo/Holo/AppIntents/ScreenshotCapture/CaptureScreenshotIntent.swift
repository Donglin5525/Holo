//
//  CaptureScreenshotIntent.swift
//  Holo
//
//  全能截图捕捉 · 系统快捷指令动作「用 Holo 识别图片」
//  后台运行不拉起 Holo；识别范围默认自动判断（账单 / 待办 / 想法），支持用户随图附言。
//

import AppIntents
import Foundation
#if canImport(UIKit)
import UIKit
#endif

#if os(macOS)
private extension IntentFile {
    /// macOS 目标未编入 ReceiptBooking 快捷指令文件，独立提供同口径安全读图兜底。
    nonisolated func holoReadImageData() -> Data {
        let direct = data
        if !direct.isEmpty { return direct }
        guard let url = fileURL else { return direct }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        return (try? Data(contentsOf: url)) ?? direct
    }
}
#endif

extension ScreenshotCaptureScope: AppEnum {
    nonisolated static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "识别范围")
    }
    nonisolated static var caseDisplayRepresentations: [ScreenshotCaptureScope: DisplayRepresentation] {
        [
            .auto: DisplayRepresentation(title: "自动判断", subtitle: "自动识别账单、待办与想法"),
            .billOnly: DisplayRepresentation(title: "仅记账", subtitle: "只按账单凭证处理"),
            .taskOnly: DisplayRepresentation(title: "仅待办", subtitle: "只提取任务落入收件箱"),
            .thoughtOnly: DisplayRepresentation(title: "仅想法", subtitle: "只收藏为想法灵感"),
        ]
    }
}

extension ScreenshotCaptureMode: AppEnum {
    nonisolated static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "处理方式")
    }
    nonisolated static var caseDisplayRepresentations: [ScreenshotCaptureMode: DisplayRepresentation] {
        [
            .autoWhenSafe: DisplayRepresentation(title: "安全时自动处理", subtitle: "清晰时直接落库，存疑进待复核"),
            .alwaysReview: DisplayRepresentation(title: "始终先确认", subtitle: "识别后等你确认再保存"),
        ]
    }
}

struct CaptureScreenshotIntent: AppIntent {

    static let title: LocalizedStringResource = "用 Holo 识别图片"
    static let description = IntentDescription(
        "把截图或照片交给 Holo 识别：支付账单自动记账、待办安排直落收件箱、书摘灵感静默存为想法。"
    )
    static let openAppWhenRun = false

    @Parameter(
        title: "图片",
        description: "截屏或照片（会自动接上一步截屏结果）",
        supportedTypeIdentifiers: ["public.image"],
        requestValueDialog: "选择要交给 Holo 识别的图片",
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var image: IntentFile

    @Parameter(title: "识别范围", description: "自动判断，或限定只识别某一类", default: ScreenshotCaptureScope.auto)
    var scope: ScreenshotCaptureScope

    @Parameter(title: "处理方式", description: "安全时自动处理，或始终先确认", default: ScreenshotCaptureMode.autoWhenSafe)
    var mode: ScreenshotCaptureMode

    @Parameter(title: "附言", description: "可选：补充说明，如「记成周五前的待办」", default: nil)
    var caption: String?

    static var parameterSummary: some ParameterSummary {
        Summary("用 Holo 识别 \(\.$image)，范围 \(\.$scope)，方式 \(\.$mode)")
    }

    @MainActor
    // 默认模式在后台完成；用户明确选“始终先确认”且结果待复核时，才拉起 Holo 确认页。
    func perform() async throws -> IntentResultContainer<String, OpenCaptureReviewIntent, Never, Never> {
        let trimmedCaption = (caption ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let request = ScreenshotCaptureRequest(
            rawImageData: image.holoReadImageData(),
            source: .shortcutScreenshot,
            scope: scope,
            mode: mode,
            caption: trimmedCaption.isEmpty ? nil : String(trimmedCaption.prefix(200)),
            capturedAt: Date(),
            invocationID: UUID(),
            attachOriginalImage: ScreenshotCaptureSettings.attachOriginalImageEnabled
        )

        let outcome = await ScreenshotCaptureCoordinator.shared.capture(request)
        #if canImport(UIKit)
        let appInForeground = UIApplication.shared.applicationState == .active
        #else
        let appInForeground = false
        #endif

        if case .needsReview(let snapshot) = outcome {
            if appInForeground {
                ScreenshotCaptureForegroundPresenter.present(draftID: snapshot.draftID)
            } else {
                await ScreenshotCaptureNotificationService.shared.notifyIfNeeded(for: outcome)
            }
            if mode == .alwaysReview {
                return .result(
                    value: Self.resultText(for: outcome),
                    opensIntent: OpenCaptureReviewIntent(draftIDRaw: snapshot.draftID.uuidString)
                )
            }
            return Self.backgroundResult(Self.resultText(for: outcome))
        }

        if appInForeground {
            if ScreenshotQuotaPaywallSurfacer.presentPaywallIfNeeded() {
                if let latest = ScreenshotCaptureResultStore.shared.loadResultsSync().first {
                    ScreenshotCaptureResultSurfacer.acknowledge(resultID: latest.id)
                }
            } else {
                ScreenshotCaptureResultSurfacer.surfaceIfNeeded()
            }
        } else {
            await ScreenshotCaptureNotificationService.shared.notifyIfNeeded(for: outcome)
        }

        return Self.backgroundResult(Self.resultText(for: outcome))
    }

    /// iOS 17 的结果容器以可选 opensIntent 表达条件打开 App。先构造同一返回类型，
    /// 再清空打开动作，避免自动保存/拒识/失败时也把 Holo 拉到前台。
    private static func backgroundResult(
        _ value: String
    ) -> IntentResultContainer<String, OpenCaptureReviewIntent, Never, Never> {
        var result: IntentResultContainer<String, OpenCaptureReviewIntent, Never, Never> = .result(
            value: value,
            opensIntent: OpenCaptureReviewIntent(draftIDRaw: nil)
        )
        result.opensIntent = nil
        return result
    }

    nonisolated static func resultText(for outcome: ScreenshotCaptureOutcome) -> String {
        switch outcome {
        case .committed(let receipt):
            switch receipt.targetKind {
            case .bill:
                return receipt.summaryText
            case .task:
                return String(localized: "已记入待办收件箱：\(receipt.summaryText)")
            case .thought:
                return String(localized: "已存入想法：\(receipt.summaryText)")
            case .mixed:
                return receipt.summaryText
            }
        case .duplicate(_, let summaryText):
            return String(localized: "这张截图已经保存过：\(summaryText)")
        case .needsReview(let snapshot):
            return snapshot.reasons.first?.userMessage
                ?? String(localized: "需要你确认后保存，请打开 Holo 查看。")
        case .rejected(_, let userMessage):
            return userMessage
        case .failed(let failure):
            return failure.userMessage
        }
    }
}
