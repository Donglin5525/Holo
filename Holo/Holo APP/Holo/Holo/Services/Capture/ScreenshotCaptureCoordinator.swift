//
//  ScreenshotCaptureCoordinator.swift
//  Holo
//
//  全能截图捕捉 · 统一业务编排器（记账 / 任务待办 / 想法灵感）
//  唯一主链：运行资格 → 后台压图 → 指纹防重 → 视觉捕捉 → 纯函数门禁 → 落库/复核 → 存结果。
//  附带：10 分钟精确撤回 undo(resultID:) 与原地互转 convert(resultID:to:)（不重调识图）。
//

import Foundation
import os.log

@MainActor
final class ScreenshotCaptureCoordinator {

    static let shared = ScreenshotCaptureCoordinator()

    private let logger = Logger(subsystem: "com.holo.app", category: "ScreenshotCapture")
    private let undoWindow: TimeInterval = 10 * 60

    private init() {}

    // MARK: - 主编排

    func capture(_ request: ScreenshotCaptureRequest) async -> ScreenshotCaptureOutcome {
        let analytics = HoloProductAnalytics.shared
        var fields = ["operation": HoloProductAnalytics.operationKey(request.invocationID),
                      "entry": request.source.rawValue, "stage": "started"]
        analytics.track(.screenshotCapture, fields)
        let outcome = await performCapture(request)
        fields["stage"] = "processed"
        switch outcome {
        case .committed(let receipt):
            fields["result"] = "saved"
            fields["kind"] = receipt.targetKind.rawValue
        case .duplicate(let kind, _):
            fields["result"] = "duplicate"
            fields["kind"] = kind.rawValue
        case .needsReview(let snapshot):
            fields["result"] = "needs_review"
            fields["reviewOperation"] = HoloProductAnalytics.operationKey(snapshot.draftID)
        case .failed(let failure):
            fields["result"] = failure.reason == .failureCancelled ? "cancelled" : "failed"
            fields["reason"] = failure.reason.rawValue
        case .rejected(let reason, _):
            fields["result"] = "rejected"
            fields["reason"] = reason.rawValue
        }
        analytics.track(.screenshotCapture, fields)
        return outcome
    }

    private func performCapture(_ request: ScreenshotCaptureRequest) async -> ScreenshotCaptureOutcome {
        guard HoloAIFeatureFlags.aiDataProcessingConsentGranted else {
            let failure = ScreenshotCaptureFailure(
                reason: .failureNotConfigured,
                retryable: false,
                userMessage: ScreenshotCaptureReason.failureNotConfigured.userMessage
            )
            await persistFailure(failure)
            return .failed(failure)
        }
        guard HoloAIModuleSettings.isCaptureAndVoiceAIEnabled else {
            let failure = ScreenshotCaptureFailure(
                reason: .failureNotConfigured,
                retryable: false,
                userMessage: String(localized: "已在 HoloAI 设置中关闭截图捕捉与语音识别，可在 HoloAI 设置中开启。")
            )
            await persistFailure(failure)
            return .failed(failure)
        }

        // 后台冷启动唤醒时 HoloApp.body.task 不会执行，须先等数据库加载就绪再幂等初始化账本
        await CoreDataStack.shared.waitUntilReady()
        guard CoreDataStack.shared.isReady else {
            let failure = ScreenshotCaptureFailure(
                reason: .failureNotConfigured,
                retryable: true,
                userMessage: String(localized: "请先打开 Holo 完成数据加载后再试。")
            )
            await persistFailure(failure)
            return .failed(failure)
        }
        FinanceRepository.shared.setup()

        let jpeg = await HoloVisionImagePipeline.compressedJPEGInBackground(from: request.rawImageData)
        guard let jpeg else {
            let message = ScreenshotCaptureReason.rejectInvalidImage.userMessage
            await persistRejection(reason: .rejectInvalidImage, message: message)
            return .rejected(reason: .rejectInvalidImage, userMessage: message)
        }

        let sourceKey = ReceiptBookingIdempotency.sourceKey(forNormalizedJPEG: jpeg, contractVersion: 5)

        // 幂等防重：同图已保存则不再重复创建，也不再多花一次视觉调用
        if let existing = await ScreenshotCaptureResultStore.shared.findCommitted(sourceKey: sourceKey) {
            let kind = existing.targetKind ?? .thought
            let summary = existing.summaryText ?? String(localized: "已保存过这张截图的内容")
            await ScreenshotCaptureResultStore.shared.append(result: .init(
                id: UUID(),
                createdAt: Date(),
                kind: .duplicate,
                targetKind: kind,
                reasonCode: nil,
                title: existing.title,
                summaryText: summary,
                sourceKey: sourceKey,
                transactionIDs: existing.transactionIDs,
                taskIDs: existing.taskIDs,
                thoughtID: existing.thoughtID,
                draftID: nil,
                attachedOriginalImage: existing.attachedOriginalImage,
                editableText: existing.editableText,
                undoneAt: nil
            ))
            return .duplicate(targetKind: kind, summaryText: summary)
        }

        let enabledDomains = ScreenshotCaptureSettings.enabledDomains(for: request.scope)
        do {
            let outcome = try await HoloVisionCaptureService.shared.capture(
                rawImageData: request.rawImageData,
                caption: request.caption,
                enabledDomains: enabledDomains,
                precompressedJPEG: jpeg
            )
            return await evaluateAndCommit(
                outcome: outcome,
                request: request,
                jpeg: jpeg,
                sourceKey: sourceKey
            )
        } catch let error as HoloVisionExtractionService.VisionError {
            let failure = ScreenshotCaptureFailure(
                reason: .rejectInvalidImage,
                retryable: false,
                userMessage: error.userMessage
            )
            await persistFailure(failure)
            return .failed(failure)
        } catch let quotaError as HoloQuotaError {
            if quotaError.upgradeAvailable {
                ScreenshotQuotaPaywallSurfacer.recordQuotaExhausted()
            }
            let failure = ScreenshotCaptureFailure(
                reason: .failureQuotaExceeded,
                retryable: false,
                userMessage: quotaError.userMessage,
                upgradeAvailable: quotaError.upgradeAvailable
            )
            await persistFailure(failure)
            Task { await HoloSubscriptionService.shared.refreshStatus() }
            return .failed(failure)
        } catch {
            let mapped = mapFailureReason(ReceiptBookingFailureClassifier.reason(for: error))
            let failure = ScreenshotCaptureFailure(
                reason: mapped,
                retryable: mapped != .failureCancelled && mapped != .failureNotConfigured,
                userMessage: mapped.userMessage
            )
            await persistFailure(failure)
            return .failed(failure)
        }
    }

    private func evaluateAndCommit(
        outcome: HoloVisionCaptureService.CaptureOutcome,
        request: ScreenshotCaptureRequest,
        jpeg: Data,
        sourceKey: String
    ) async -> ScreenshotCaptureOutcome {
        let payload = outcome.capture
        let understanding = payload.billing.asUnderstanding(
            imageType: payload.imageType,
            confidence: payload.confidence,
            schemaVersion: payload.schemaVersion,
            rejectReason: payload.rejectReason
        )

        var billPolicyDecision: ReceiptBookingPolicyDecision? = nil
        var accountResolution: ReceiptAccountResolution = .noAccountAvailable
        var projectResolution: (resolution: ReceiptProjectResolution, dateOutsideRange: Bool) = (.none, false)

        if payload.captureIntent == "bill" || !payload.billing.transactions.isEmpty {
            if FinanceRepository.shared.getAccounts(includeArchived: false).isEmpty {
                billPolicyDecision = .needsReview([.reviewAccountChoiceUnavailable])
            } else {
                accountResolution = FinanceTransactionDraftResolver.shared.resolveAccount(
                    channel: understanding.paymentChannel,
                    choice: .automatic
                )
                let primaryTx = understanding.transactions.first
                projectResolution = FinanceProjectRepository.shared.activeProjects().isEmpty
                    ? (.none, false)
                    : FinanceTransactionDraftResolver.shared.resolveProject(
                        choice: .noProject,
                        caption: request.caption,
                        imageCandidateTexts: [understanding.merchant, primaryTx?.note],
                        transactionDate: ReceiptBookingCoordinator.resolveTransactionDate(
                            understanding: understanding,
                            capturedAt: request.capturedAt
                        )
                    )
                let input = ReceiptBookingPolicyInput(
                    imageType: understanding.imageType,
                    currency: understanding.currency,
                    paymentStatus: understanding.paymentStatus,
                    schemaVersion: understanding.schemaVersion ?? 1,
                    guardsPresent: !outcome.guards.isEmpty,
                    transactions: understanding.transactions.map { tx in
                        ReceiptBookingPolicyTransaction(
                            amount: ReceiptBookingCoordinator.decimal(from: tx.amount),
                            typeIsIncome: tx.isIncome,
                            confidenceAmount: tx.confidence?.amount,
                            confidenceDirection: tx.confidence?.direction,
                            confidencePaymentStatus: tx.confidence?.paymentStatus
                        )
                    },
                    fixedAccountUnavailable: false,
                    projectChoiceUnavailable: false,
                    projectAmbiguous: projectResolution.resolution == .ambiguous,
                    transactionDateOutsideProjectRange: projectResolution.dateOutsideRange,
                    hasHighCertaintyDuplicate: false,
                    hasAmbiguousDuplicate: false,
                    transactionHasExplicitDate: primaryTx?.date != nil,
                    source: .shortcutScreenshot
                )
                billPolicyDecision = ReceiptBookingPolicy.evaluate(
                    input: input,
                    mode: request.mode == .alwaysReview ? .alwaysReview : .autoWhenSafe
                )
            }
        }

        let decision = ScreenshotCapturePolicy.evaluate(
            payload: payload,
            guards: outcome.guards,
            mode: request.mode,
            billPolicyDecision: billPolicyDecision,
            billAutoCommitAllowed: ReceiptBookingAutomationSwitches.autoCommitEnabled
                && outcome.automationPolicy?.autoCommitAllowed == true
        )

        switch decision {
        case .reject(let reason, let customMessage):
            let message = (customMessage?.isEmpty == false) ? customMessage! : reason.userMessage
            await persistRejection(reason: reason, message: message)
            return .rejected(reason: reason, userMessage: message)

        case .needsReview(let reasons):
            let snapshot = await makeReviewSnapshot(
                payload: payload,
                understanding: understanding,
                reasons: reasons,
                request: request,
                sourceKey: sourceKey,
                jpeg: jpeg
            )
            await ScreenshotCaptureResultStore.shared.saveDraft(snapshot, evidenceJPEG: jpeg)
            await ScreenshotCaptureResultStore.shared.append(result: .init(
                id: UUID(),
                createdAt: Date(),
                kind: .needsReview,
                targetKind: payload.captureIntent == "mixed" ? .mixed : nil,
                reasonCode: reasons.first?.rawValue,
                title: payload.tasks.first?.title ?? payload.thought?.title ?? payload.billing.merchant,
                summaryText: reasons.first?.userMessage,
                sourceKey: sourceKey,
                transactionIDs: [],
                taskIDs: [],
                thoughtID: nil,
                draftID: snapshot.draftID,
                attachedOriginalImage: request.attachOriginalImage,
                editableText: buildEditableText(from: payload),
                undoneAt: nil
            ))
            return .needsReview(snapshot)

        case .autoCommit(let targetKind):
            switch targetKind {
            case .bill:
                return await commitBill(
                    understanding: understanding,
                    accountResolution: accountResolution,
                    projectResolution: projectResolution,
                    request: request,
                    sourceKey: sourceKey
                )
            case .task:
                return await commitTasks(
                    payload.tasks,
                    request: request,
                    jpeg: jpeg,
                    sourceKey: sourceKey
                )
            case .thought:
                if let thought = payload.thought {
                    return await commitThought(
                        thought,
                        request: request,
                        jpeg: jpeg,
                        sourceKey: sourceKey
                    )
                }
                let message = ScreenshotCaptureReason.rejectNoActionableContent.userMessage
                await persistRejection(reason: .rejectNoActionableContent, message: message)
                return .rejected(reason: .rejectNoActionableContent, userMessage: message)
            case .mixed:
                let snapshot = await makeReviewSnapshot(
                    payload: payload,
                    understanding: understanding,
                    reasons: [.reviewMixedContent],
                    request: request,
                    sourceKey: sourceKey,
                    jpeg: jpeg
                )
                await ScreenshotCaptureResultStore.shared.saveDraft(snapshot, evidenceJPEG: jpeg)
                return .needsReview(snapshot)
            }
        }
    }

    // MARK: - 分域写入实现

    private func commitBill(
        understanding: HoloVisionUnderstanding,
        accountResolution: ReceiptAccountResolution,
        projectResolution: (resolution: ReceiptProjectResolution, dateOutsideRange: Bool),
        request: ScreenshotCaptureRequest,
        sourceKey: String
    ) async -> ScreenshotCaptureOutcome {
        let bookingRequest = ReceiptBookingRequest(
            rawImageData: request.rawImageData,
            source: .shortcutScreenshot,
            mode: .autoWhenSafe,
            caption: request.caption,
            capturedAt: request.capturedAt,
            invocationID: request.invocationID,
            accountChoice: .automatic,
            projectChoice: .noProject
        )
        let bookingOutcome = await ReceiptBookingCoordinator.commitDraft(
            understanding: understanding,
            accountResolution: accountResolution,
            projectResolution: projectResolution,
            request: bookingRequest,
            sourceKey: sourceKey,
            itemKey: ReceiptBookingIdempotency.itemKey(index: 0)
        )
        switch bookingOutcome {
        case .booked(let receipt):
            let resultID = UUID()
            let commitReceipt = ScreenshotCaptureCommitReceipt(
                resultID: resultID,
                targetKind: .bill,
                title: understanding.merchant ?? String(localized: "记一笔"),
                summaryText: receipt.summaryText,
                attachedOriginalImage: false,
                transactionIDs: [receipt.transactionID],
                taskIDs: [],
                thoughtID: nil,
                sourceKey: sourceKey
            )
            await ScreenshotCaptureResultStore.shared.append(result: .init(
                id: resultID,
                createdAt: Date(),
                kind: .committed,
                targetKind: .bill,
                reasonCode: nil,
                title: commitReceipt.title,
                summaryText: receipt.summaryText,
                sourceKey: sourceKey,
                transactionIDs: [receipt.transactionID],
                taskIDs: [],
                thoughtID: nil,
                draftID: nil,
                attachedOriginalImage: false,
                editableText: nil,
                undoneAt: nil
            ))
            return .committed(commitReceipt)
        case .duplicate(let receipt):
            return .duplicate(targetKind: .bill, summaryText: receipt.summaryText)
        case .rejected(let reason):
            await persistRejection(reason: .rejectBill, message: reason.rejectionUserText)
            return .rejected(reason: .rejectBill, userMessage: reason.rejectionUserText)
        case .needsReview(let snapshot):
            let review = ScreenshotCaptureReviewSnapshot(
                draftID: snapshot.draftID,
                captureIntent: "bill",
                imageType: understanding.imageType,
                reasons: [.reviewBillNeedsConfirm],
                createdAt: Date(),
                sourceKey: sourceKey,
                attachOriginalImage: false,
                tasks: [],
                thought: nil,
                billMerchant: understanding.merchant,
                billAmountText: snapshot.primaryItem?.amountText,
                billReceiptDraftID: snapshot.draftID
            )
            return .needsReview(review)
        case .failed(let failure):
            let mapped = ScreenshotCaptureFailure(
                reason: .failureServer,
                retryable: failure.retryable,
                userMessage: failure.userMessage
            )
            await persistFailure(mapped)
            return .failed(mapped)
        }
    }

    private func commitTasks(
        _ capturedTasks: [HoloVisionCaptureTask],
        request: ScreenshotCaptureRequest,
        jpeg: Data,
        sourceKey: String
    ) async -> ScreenshotCaptureOutcome {
        let todoRepo = TodoRepository.shared
        var createdIDs: [UUID] = []
        var firstTitle = ""
        var firstSubtaskCount = 0

        for (index, item) in capturedTasks.enumerated() {
            let dueDate = item.dueDate.flatMap { Self.parseISODate($0) }
            let (plannedStart, plannedEnd) = Self.resolveValidPlannedRange(
                startText: item.plannedStart,
                endText: item.plannedEnd
            )
            let isAllDay = plannedStart == nil ? (dueDate != nil ? item.isAllDay : false) : false

            do {
                let task = try todoRepo.createTask(
                    title: item.title,
                    description: item.notes,
                    list: nil, // 东林拍板：默认直接落入收件箱
                    dueDate: dueDate,
                    isAllDay: isAllDay,
                    checkItemTitles: item.subtasks.isEmpty ? nil : item.subtasks,
                    sourceTextSnippet: item.sourceQuote,
                    plannedStart: plannedStart,
                    plannedEnd: plannedEnd
                )
                if index == 0 {
                    firstTitle = item.title
                    firstSubtaskCount = item.subtasks.count
                }
                createdIDs.append(task.id)

                if request.attachOriginalImage {
                    _ = try? await todoRepo.addAttachment(
                        imageData: jpeg,
                        to: task,
                        sourceType: "screenshotCapture"
                    )
                }
            } catch {
                logger.error("Failed to create captured task: \(error.localizedDescription, privacy: .public)")
            }
        }

        guard !createdIDs.isEmpty else {
            let failure = ScreenshotCaptureFailure(
                reason: .failureServer,
                retryable: true,
                userMessage: ScreenshotCaptureReason.failureServer.userMessage
            )
            await persistFailure(failure)
            return .failed(failure)
        }

        let summary: String
        if createdIDs.count == 1 {
            if firstSubtaskCount > 0 {
                summary = String(localized: "\(firstTitle)（含 \(firstSubtaskCount) 项子任务）")
            } else {
                summary = firstTitle
            }
        } else {
            summary = String(localized: "\(firstTitle) 等 \(createdIDs.count) 条待办")
        }

        let fullText = capturedTasks.map { task in
            var parts = [task.title]
            if let notes = task.notes, !notes.isEmpty { parts.append(notes) }
            if !task.subtasks.isEmpty { parts.append(task.subtasks.joined(separator: "\n")) }
            return parts.joined(separator: "\n")
        }.joined(separator: "\n\n")

        let resultID = UUID()
        let receipt = ScreenshotCaptureCommitReceipt(
            resultID: resultID,
            targetKind: .task,
            title: firstTitle,
            summaryText: summary,
            attachedOriginalImage: request.attachOriginalImage,
            transactionIDs: [],
            taskIDs: createdIDs,
            thoughtID: nil,
            sourceKey: sourceKey
        )
        await ScreenshotCaptureResultStore.shared.append(
            result: .init(
                id: resultID,
                createdAt: Date(),
                kind: .committed,
                targetKind: .task,
                reasonCode: nil,
                title: firstTitle,
                summaryText: summary,
                sourceKey: sourceKey,
                transactionIDs: [],
                taskIDs: createdIDs,
                thoughtID: nil,
                draftID: nil,
                attachedOriginalImage: request.attachOriginalImage,
                editableText: fullText,
                undoneAt: nil
            ),
            quickEvidenceJPEG: jpeg
        )
        return .committed(receipt)
    }

    private func commitThought(
        _ captured: HoloVisionCaptureThought,
        request: ScreenshotCaptureRequest,
        jpeg: Data,
        sourceKey: String
    ) async -> ScreenshotCaptureOutcome {
        let thoughtRepo = ThoughtRepository()
        let fullContent: String
        if let title = captured.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty,
           !captured.content.hasPrefix(title) {
            fullContent = "\(title)\n\n\(captured.content)"
        } else {
            fullContent = captured.content
        }

        do {
            let thought = try thoughtRepo.create(content: fullContent)
            let shouldAttach = request.attachOriginalImage && captured.keepOriginalImage
            if shouldAttach {
                _ = try? await thoughtRepo.addAttachment(
                    imageData: jpeg,
                    to: thought,
                    sourceType: "screenshotCapture"
                )
            }
            NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
            if ThoughtAIClassificationPolicy.isEnabled() {
                ThoughtOrganizationQueue.shared.enqueue(thoughtId: thought.id)
            }

            let displayTitle = captured.title?.isEmpty == false
                ? captured.title!
                : String(captured.content.prefix(28))
            let summary = shouldAttach
                ? String(localized: "\(displayTitle) · 已附原图")
                : displayTitle

            let resultID = UUID()
            let receipt = ScreenshotCaptureCommitReceipt(
                resultID: resultID,
                targetKind: .thought,
                title: displayTitle,
                summaryText: summary,
                attachedOriginalImage: shouldAttach,
                transactionIDs: [],
                taskIDs: [],
                thoughtID: thought.id,
                sourceKey: sourceKey
            )
            await ScreenshotCaptureResultStore.shared.append(
                result: .init(
                    id: resultID,
                    createdAt: Date(),
                    kind: .committed,
                    targetKind: .thought,
                    reasonCode: nil,
                    title: displayTitle,
                    summaryText: summary,
                    sourceKey: sourceKey,
                    transactionIDs: [],
                    taskIDs: [],
                    thoughtID: thought.id,
                    draftID: nil,
                    attachedOriginalImage: shouldAttach,
                    editableText: fullContent,
                    undoneAt: nil
                ),
                quickEvidenceJPEG: jpeg
            )
            return .committed(receipt)
        } catch {
            logger.error("Failed to create captured thought: \(error.localizedDescription, privacy: .public)")
            let failure = ScreenshotCaptureFailure(
                reason: .failureServer,
                retryable: true,
                userMessage: ScreenshotCaptureReason.failureServer.userMessage
            )
            await persistFailure(failure)
            return .failed(failure)
        }
    }

    // MARK: - 复核确认落库与丢弃（M2 统一复核页共用）

    @discardableResult
    func commitReviewDraft(
        draftID: UUID,
        includeBill: Bool,
        selectedTaskIndices: Set<Int>,
        attachOriginalImage: Bool,
        overrideThoughtTitle: String? = nil,
        overrideThoughtContent: String? = nil
    ) async -> ScreenshotCaptureCommitReceipt? {
        var result = "failed"
        defer {
            HoloProductAnalytics.shared.track(.screenshotCapture, [
                "operation": HoloProductAnalytics.operationKey(draftID), "stage": "review", "result": result
            ])
        }
        guard let draft = ScreenshotCaptureResultStore.shared.loadDraftSync(id: draftID) else {
            return nil
        }
        let jpeg = ScreenshotCaptureResultStore.shared.loadEvidenceImageDataSync(draftID: draftID)

        // 分支 1：纯想法确认，或从待办原地「改存为想法」
        if let overrideContent = overrideThoughtContent?.trimmingCharacters(in: .whitespacesAndNewlines),
           !overrideContent.isEmpty {
            let repo = ThoughtRepository()
            let title = overrideThoughtTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fullContent: String
            if let title, !title.isEmpty, !overrideContent.hasPrefix(title) {
                fullContent = "\(title)\n\n\(overrideContent)"
            } else {
                fullContent = overrideContent
            }
            guard let thought = try? repo.create(content: fullContent) else { return nil }
            if attachOriginalImage, let jpeg {
                _ = try? await repo.addAttachment(imageData: jpeg, to: thought, sourceType: "screenshotCapture")
            }
            NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
            if ThoughtAIClassificationPolicy.isEnabled() {
                ThoughtOrganizationQueue.shared.enqueue(thoughtId: thought.id)
            }
            let displayTitle = (title?.isEmpty == false ? title! : String(overrideContent.prefix(28)))
            let summary = attachOriginalImage
                ? String(localized: "\(displayTitle) · 已附原图")
                : displayTitle
            let resultID = UUID()
            let receipt = ScreenshotCaptureCommitReceipt(
                resultID: resultID,
                targetKind: .thought,
                title: displayTitle,
                summaryText: summary,
                attachedOriginalImage: attachOriginalImage,
                transactionIDs: [],
                taskIDs: [],
                thoughtID: thought.id,
                sourceKey: draft.sourceKey
            )
            await ScreenshotCaptureResultStore.shared.append(
                result: .init(
                    id: resultID,
                    createdAt: Date(),
                    kind: .committed,
                    targetKind: .thought,
                    reasonCode: nil,
                    title: displayTitle,
                    summaryText: summary,
                    sourceKey: draft.sourceKey,
                    transactionIDs: [],
                    taskIDs: [],
                    thoughtID: thought.id,
                    draftID: nil,
                    attachedOriginalImage: attachOriginalImage,
                    editableText: fullContent,
                    undoneAt: nil
                ),
                quickEvidenceJPEG: jpeg
            )
            result = "saved"
            await clearReviewDraft(draftID: draftID)
            return receipt
        }

        var committedTransactionIDs: [UUID] = []
        var committedTaskIDs: [UUID] = []
        var summaryParts: [String] = []

        // 分支 2：账单勾选落账（走既有 FinanceTransactionCommandService 幂等/票根链）
        if includeBill,
           let billDraftID = draft.billReceiptDraftID,
           let billDraft = ReceiptBookingResultStore.shared.loadDrafts().first(where: { $0.id == billDraftID }) {
            let repo = FinanceRepository.shared
            let resolver = FinanceTransactionDraftResolver.shared
            for item in billDraft.effectiveItems {
                guard let amount = ReceiptBookingCoordinator.decimal(fromText: item.amountText) else { continue }
                let typeIsIncome = item.typeIsIncome
                let accountResolution = resolver.resolveAccount(channel: item.paymentChannel, choice: .automatic)
                let accountID: UUID
                let accountName: String
                let usedDefaultAccount: Bool
                switch accountResolution {
                case .resolved(let id, let name, let usedDefault):
                    accountID = id
                    accountName = name
                    usedDefaultAccount = usedDefault
                case .fixedUnavailable, .noAccountAvailable:
                    continue
                }
                let matchedCategory = try? await resolver.matchCategory(
                    primaryCategory: nil,
                    subCategory: nil,
                    categoryCandidate: item.categoryCandidate,
                    normalizedCategoryCandidate: item.normalizedCategoryCandidate,
                    semanticCategoryHint: item.semanticCategoryHint,
                    note: item.note ?? billDraft.merchant ?? "",
                    type: typeIsIncome ? .income : .expense
                )
                let finalCategory = matchedCategory ?? repo.ensurePendingCategory(type: typeIsIncome ? .income : .expense)
                let names = repo.resolveCategoryNames(from: finalCategory)
                let parsedDate = item.dateText.flatMap { Self.parseISODate($0) } ?? draft.createdAt
                let resolvedDraft = ResolvedTransactionDraft(
                    itemKey: item.itemKey,
                    amount: amount,
                    typeIsIncome: typeIsIncome,
                    date: parsedDate,
                    dateInferredFromCapture: item.dateText == nil,
                    note: item.note ?? billDraft.merchant,
                    remark: nil,
                    categoryID: finalCategory.id,
                    categoryPrimaryName: names.primary,
                    categorySubName: names.sub,
                    categoryIsPendingFallback: matchedCategory == nil,
                    accountID: accountID,
                    accountName: accountName,
                    usedDefaultAccount: usedDefaultAccount,
                    financeProjectID: nil,
                    financeProjectName: nil,
                    amountOriginalText: item.amountOriginalText,
                    paymentStatusOriginalText: billDraft.paymentStatusOriginalText,
                    paymentChannelOriginalText: item.paymentChannel,
                    confidenceAmount: nil,
                    confidenceDirection: nil,
                    confidencePaymentStatus: nil,
                    confidenceDate: nil,
                    imageDigest: billDraft.sourceKey,
                    sourceKey: billDraft.sourceKey,
                    schemaVersion: 2,
                    aiCandidate: item.note ?? billDraft.merchant ?? item.categoryCandidate,
                    canonicalItem: item.canonicalItem
                )
                if let result = try? FinanceTransactionCommandService.shared.commit(draft: resolvedDraft, postNotification: false),
                   result.created {
                    committedTransactionIDs.append(result.transactionID)
                    HoloProductAnalytics.shared.track(.billCreated, ["source": "receipt", "operation": HoloProductAnalytics.operationKey(draftID)])
                    await FinanceTransactionCommandService.shared.archiveEvidenceIfNeeded(
                        draftID: billDraft.id,
                        transactionID: result.transactionID
                    )
                }
            }
            if !committedTransactionIDs.isEmpty {
                NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                let amountLabel = draft.billAmountText ?? ""
                summaryParts.append(amountLabel.isEmpty ? String(localized: "已记账") : String(localized: "已记 \(amountLabel)"))
            }
        }

        // 分支 3：任务勾选落收件箱
        let todoRepo = TodoRepository.shared
        var firstTaskTitle = ""
        for index in selectedTaskIndices.sorted() where index >= 0 && index < draft.tasks.count {
            let item = draft.tasks[index]
            let dueDate = item.dueDateText.flatMap { Self.parseISODate($0) }
            let (plannedStart, plannedEnd) = Self.resolveValidPlannedRange(
                startText: item.plannedStartText,
                endText: item.plannedEndText
            )
            let isAllDay = plannedStart == nil ? (dueDate != nil ? item.isAllDay : false) : false
            if let task = try? todoRepo.createTask(
                title: item.title,
                description: item.notes,
                list: nil,
                dueDate: dueDate,
                isAllDay: isAllDay,
                checkItemTitles: item.subtasks.isEmpty ? nil : item.subtasks,
                sourceTextSnippet: item.sourceQuote,
                plannedStart: plannedStart,
                plannedEnd: plannedEnd
            ) {
                if firstTaskTitle.isEmpty { firstTaskTitle = item.title }
                committedTaskIDs.append(task.id)
                if attachOriginalImage, let jpeg {
                    _ = try? await todoRepo.addAttachment(imageData: jpeg, to: task, sourceType: "screenshotCapture")
                }
            }
        }
        if !committedTaskIDs.isEmpty {
            summaryParts.append(
                committedTaskIDs.count == 1
                    ? String(localized: "已入收件箱：\(firstTaskTitle)")
                    : String(localized: "已入收件箱 \(committedTaskIDs.count) 条待办")
            )
        }

        guard !committedTransactionIDs.isEmpty || !committedTaskIDs.isEmpty else {
            return nil
        }

        let targetKind: ScreenshotCaptureTargetKind
        if !committedTransactionIDs.isEmpty && !committedTaskIDs.isEmpty {
            targetKind = .mixed
        } else if !committedTransactionIDs.isEmpty {
            targetKind = .bill
        } else {
            targetKind = .task
        }

        let summaryText = summaryParts.joined(separator: " · ")
        let mainTitle = firstTaskTitle.isEmpty ? (draft.billMerchant ?? summaryText) : firstTaskTitle
        let resultID = UUID()
        let receipt = ScreenshotCaptureCommitReceipt(
            resultID: resultID,
            targetKind: targetKind,
            title: mainTitle,
            summaryText: summaryText,
            attachedOriginalImage: attachOriginalImage && !committedTaskIDs.isEmpty,
            transactionIDs: committedTransactionIDs,
            taskIDs: committedTaskIDs,
            thoughtID: nil,
            sourceKey: draft.sourceKey
        )
        await ScreenshotCaptureResultStore.shared.append(
            result: .init(
                id: resultID,
                createdAt: Date(),
                kind: .committed,
                targetKind: targetKind,
                reasonCode: nil,
                title: mainTitle,
                summaryText: summaryText,
                sourceKey: draft.sourceKey,
                transactionIDs: committedTransactionIDs,
                taskIDs: committedTaskIDs,
                thoughtID: nil,
                draftID: nil,
                attachedOriginalImage: attachOriginalImage && !committedTaskIDs.isEmpty,
                editableText: draft.tasks.map { $0.title }.joined(separator: "\n"),
                undoneAt: nil
            ),
            quickEvidenceJPEG: jpeg
        )
        result = includeBill && committedTransactionIDs.isEmpty ? "partial" : "saved"
        await clearReviewDraft(draftID: draftID)
        return receipt
    }

    func discardReviewDraft(draftID: UUID) async {
        HoloProductAnalytics.shared.track(.screenshotCapture, [
            "operation": HoloProductAnalytics.operationKey(draftID), "stage": "review", "result": "cancelled"
        ])
        await clearReviewDraft(draftID: draftID)
    }

    private func clearReviewDraft(draftID: UUID) async {
        if let draft = ScreenshotCaptureResultStore.shared.loadDraftSync(id: draftID),
           let billDraftID = draft.billReceiptDraftID {
            ReceiptBookingCoordinator.discardDraftFiles(draftID: billDraftID)
        }
        await ScreenshotCaptureResultStore.shared.discardDraft(draftID: draftID)
    }

    // MARK: - 10 分钟精确撤回与原地转换（待办 ↔ 想法）

    @discardableResult
    func undo(resultID: UUID, now: Date = Date()) async -> Bool {
        guard let record = await ScreenshotCaptureResultStore.shared.findResult(id: resultID),
              record.kind == .committed,
              now.timeIntervalSince(record.createdAt) <= undoWindow else {
            return false
        }

        if !record.transactionIDs.isEmpty {
            let txs = FinanceRepository.shared.findTransactions(by: record.transactionIDs)
            for tx in txs {
                try? await FinanceRepository.shared.deleteTransaction(tx)
            }
        }
        if !record.taskIDs.isEmpty {
            for taskID in record.taskIDs {
                if let task = TodoRepository.shared.findTask(by: taskID) {
                    try? TodoRepository.shared.deleteTask(task)
                }
            }
        }
        if let thoughtID = record.thoughtID {
            let repo = ThoughtRepository()
            try? repo.delete(thoughtID)
            NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
        }

        await ScreenshotCaptureResultStore.shared.markUndone(resultID: resultID, now: now)
        return true
    }

    /// 判错意图一键原地改存（通知长按 / 复核纠偏共用，不重新联网识图）
    @discardableResult
    func convert(resultID: UUID, to target: ScreenshotCaptureTargetKind) async -> Bool {
        guard target == .task || target == .thought,
              let record = await ScreenshotCaptureResultStore.shared.findResult(id: resultID),
              record.kind == .committed,
              record.targetKind != target else {
            return false
        }

        let jpeg = await ScreenshotCaptureResultStore.shared.loadQuickEvidenceJPEG(resultID: resultID)
        let text = record.editableText ?? record.title ?? record.summaryText ?? String(localized: "截图捕捉记录")
        let titleLine = record.title ?? String(text.prefix(40))

        // 1. 删除旧记录实体（暂不标 undone，直接迁移到新目标实体）
        for taskID in record.taskIDs {
            if let task = TodoRepository.shared.findTask(by: taskID) {
                try? TodoRepository.shared.deleteTask(task)
            }
        }
        if let thoughtID = record.thoughtID {
            try? ThoughtRepository().delete(thoughtID)
            NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
        }
        if !record.transactionIDs.isEmpty {
            let txs = FinanceRepository.shared.findTransactions(by: record.transactionIDs)
            for tx in txs {
                try? await FinanceRepository.shared.deleteTransaction(tx)
            }
        }

        // 2. 创建新目标实体并迁移附件
        if target == .thought {
            let repo = ThoughtRepository()
            guard let thought = try? repo.create(content: text) else { return false }
            if let jpeg, record.attachedOriginalImage {
                _ = try? await repo.addAttachment(imageData: jpeg, to: thought, sourceType: "screenshotCapture")
            }
            NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
            if ThoughtAIClassificationPolicy.isEnabled() {
                ThoughtOrganizationQueue.shared.enqueue(thoughtId: thought.id)
            }
            await ScreenshotCaptureResultStore.shared.updateConverted(
                resultID: resultID,
                newTargetKind: .thought,
                title: titleLine,
                summaryText: String(localized: "已改存为想法：\(titleLine)"),
                taskIDs: [],
                thoughtID: thought.id,
                transactionIDs: []
            )
            return true
        } else {
            guard let task = try? TodoRepository.shared.createTask(
                title: titleLine,
                description: text == titleLine ? nil : text,
                list: nil
            ) else {
                return false
            }
            if let jpeg, record.attachedOriginalImage {
                _ = try? await TodoRepository.shared.addAttachment(imageData: jpeg, to: task, sourceType: "screenshotCapture")
            }
            await ScreenshotCaptureResultStore.shared.updateConverted(
                resultID: resultID,
                newTargetKind: .task,
                title: titleLine,
                summaryText: String(localized: "已改存为待办：\(titleLine)"),
                taskIDs: [task.id],
                thoughtID: nil,
                transactionIDs: []
            )
            return true
        }
    }

    // MARK: - 私有辅助

    private func makeReviewSnapshot(
        payload: HoloVisionCapturePayload,
        understanding: HoloVisionUnderstanding,
        reasons: [ScreenshotCaptureReason],
        request: ScreenshotCaptureRequest,
        sourceKey: String,
        jpeg: Data
    ) async -> ScreenshotCaptureReviewSnapshot {
        var billDraftID: UUID? = nil
        if !payload.billing.transactions.isEmpty {
            let receiptSnap = ReceiptBookingCoordinator.makeReviewSnapshot(
                understanding: understanding,
                reasons: [.reviewMultipleTransactions],
                capturedAt: request.capturedAt,
                sourceKey: sourceKey
            )
            billDraftID = receiptSnap.draftID
            await ReceiptBookingResultStore.shared.saveReviewDraft(
                snapshot: receiptSnap,
                choices: (accountRaw: "account:auto", projectRaw: "project:none", modeRaw: "alwaysReview"),
                sourceKey: sourceKey,
                itemKey: ReceiptBookingIdempotency.itemKey(index: 0),
                evidenceJPEG: jpeg
            )
        }

        return ScreenshotCaptureReviewSnapshot(
            draftID: UUID(),
            captureIntent: payload.captureIntent,
            imageType: payload.imageType,
            reasons: reasons,
            createdAt: request.capturedAt,
            sourceKey: sourceKey,
            attachOriginalImage: request.attachOriginalImage,
            tasks: payload.tasks.map { task in
                .init(
                    title: task.title,
                    notes: task.notes,
                    dueDateText: task.dueDate,
                    isAllDay: task.isAllDay,
                    plannedStartText: task.plannedStart,
                    plannedEndText: task.plannedEnd,
                    subtasks: task.subtasks,
                    sourceQuote: task.sourceQuote
                )
            },
            thought: payload.thought.map {
                .init(title: $0.title, content: $0.content, sourceHint: $0.sourceHint)
            },
            billMerchant: payload.billing.merchant,
            billAmountText: payload.billing.amountOriginalText,
            billReceiptDraftID: billDraftID
        )
    }

    private func buildEditableText(from payload: HoloVisionCapturePayload) -> String? {
        if let thought = payload.thought {
            if let title = thought.title, !title.isEmpty {
                return "\(title)\n\n\(thought.content)"
            }
            return thought.content
        }
        if !payload.tasks.isEmpty {
            return payload.tasks.map { $0.title }.joined(separator: "\n")
        }
        return payload.billing.merchant
    }

    private func persistRejection(reason: ScreenshotCaptureReason, message: String) async {
        await ScreenshotCaptureResultStore.shared.append(result: .init(
            id: UUID(),
            createdAt: Date(),
            kind: .rejected,
            targetKind: nil,
            reasonCode: reason.rawValue,
            title: nil,
            summaryText: message,
            sourceKey: nil,
            transactionIDs: [],
            taskIDs: [],
            thoughtID: nil,
            draftID: nil,
            attachedOriginalImage: false,
            editableText: nil,
            undoneAt: nil
        ))
    }

    private func persistFailure(_ failure: ScreenshotCaptureFailure) async {
        await ScreenshotCaptureResultStore.shared.append(result: .init(
            id: UUID(),
            createdAt: Date(),
            kind: .failed,
            targetKind: nil,
            reasonCode: failure.reason.rawValue,
            title: nil,
            summaryText: failure.userMessage,
            sourceKey: nil,
            transactionIDs: [],
            taskIDs: [],
            thoughtID: nil,
            draftID: nil,
            attachedOriginalImage: false,
            editableText: nil,
            undoneAt: nil
        ))
    }

    private func mapFailureReason(_ reason: ReceiptBookingReason) -> ScreenshotCaptureReason {
        switch reason {
        case .failureNetwork: return .failureNetwork
        case .failureQuotaExceeded: return .failureQuotaExceeded
        case .failureRateLimited: return .failureRateLimited
        case .failureCancelled: return .failureCancelled
        case .failureNotConfigured: return .failureNotConfigured
        default: return .failureServer
        }
    }

    static func parseISODate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: text)
    }

    static func resolveValidPlannedRange(startText: String?, endText: String?) -> (Date?, Date?) {
        guard let startText, let endText else { return (nil, nil) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let start = formatter.date(from: startText) ?? {
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            return formatter.date(from: startText)
        }()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let end = formatter.date(from: endText) ?? {
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            return formatter.date(from: endText)
        }()
        guard let start, let end, TodoTask.isValidPlannedRange(start, end) else {
            return (nil, nil)
        }
        return (start, end)
    }
}
