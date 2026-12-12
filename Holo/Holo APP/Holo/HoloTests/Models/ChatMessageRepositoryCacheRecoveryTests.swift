//
//  ChatMessageRepositoryCacheRecoveryTests.swift
//  HoloTests
//
//  验证 HoloAI 退出重进后，恢复出来的消息仍能响应确认/取消更新。
//

import XCTest
import Combine
@testable import Holo

@MainActor
final class ChatMessageRepositoryCacheRecoveryTests: XCTestCase {

    override func setUp() async throws {
        await CoreDataStack.shared.waitUntilReady()
        ChatMessageRepository.shared.clearAllMessages()
    }

    override func tearDown() async throws {
        ChatMessageRepository.shared.clearAllMessages()
    }

    func testUpdateMetadataWorksAfterLightweightReloadClearsLiveCache() async throws {
        let repo = ChatMessageRepository.shared
        let messageId = repo.addMessage(role: "assistant", content: "待确认")

        let pendingBatch = makeBatch(confirmationStatus: "pending", finalText: "支出待确认")
        repo.updateMessageMetadata(
            messageId,
            intent: AIIntent.recordExpense.rawValue,
            extractedDataJSON: nil,
            executionBatchJSON: encode(pendingBatch)
        )

        await repo.loadCurrentSessionLightweightMessagesAsync(limit: 10)
        XCTAssertEqual(repo.messages.first?.id, messageId)
        XCTAssertEqual(
            repo.messages.first?.executionBatch?.items.first?.renderData?["confirmationStatus"],
            "pending"
        )

        let confirmedBatch = makeBatch(confirmationStatus: "confirmed", finalText: "已确认")
        repo.updateMessage(messageId, content: "已确认")
        repo.updateMessageMetadata(
            messageId,
            intent: AIIntent.recordExpense.rawValue,
            extractedDataJSON: nil,
            executionBatchJSON: encode(confirmedBatch)
        )

        let reloadedMessage = try XCTUnwrap(repo.messages.first(where: { $0.id == messageId }))
        XCTAssertEqual(reloadedMessage.content, "已确认")
        XCTAssertEqual(
            reloadedMessage.executionBatch?.items.first?.renderData?["confirmationStatus"],
            "confirmed"
        )
    }

    func testFinalizeMessageRefreshesTaskCardCacheImmediately() throws {
        let repo = ChatMessageRepository.shared
        let messageId = repo.addStreamingMessage(role: "assistant")
        let pendingBatch = makeTaskBatch(confirmationStatus: "pending", status: .skipped)

        repo.finalizeMessage(
            messageId,
            finalContent: pendingBatch.finalText,
            intent: AIIntent.createTask.rawValue,
            extractedDataJSON: encode([
                "title": "去山姆购物",
                "confirmationStatus": "pending"
            ]),
            parsedBatchJSON: nil,
            executionBatchJSON: encode(pendingBatch)
        )

        let pendingMessage = try XCTUnwrap(repo.messages.first(where: { $0.id == messageId }))
        XCTAssertEqual(pendingMessage.executionCards.count, 1)
        guard case .task(let pendingCard) = pendingMessage.executionCards[0] else {
            return XCTFail("应立即生成任务卡片")
        }
        XCTAssertTrue(pendingCard.requiresConfirmation)

        let confirmedBatch = makeTaskBatch(confirmationStatus: "confirmed", status: .success)
        repo.updateMessage(messageId, content: confirmedBatch.finalText)
        repo.updateMessageMetadata(
            messageId,
            intent: AIIntent.createTask.rawValue,
            extractedDataJSON: encode([
                "title": "去山姆购物",
                "confirmationStatus": "confirmed"
            ]),
            executionBatchJSON: encode(confirmedBatch)
        )

        let confirmedMessage = try XCTUnwrap(repo.messages.first(where: { $0.id == messageId }))
        XCTAssertEqual(confirmedMessage.executionCards.count, 1)
        guard case .task(let confirmedCard) = confirmedMessage.executionCards[0] else {
            return XCTFail("确认后仍应保留任务卡片")
        }
        XCTAssertFalse(confirmedCard.requiresConfirmation)
    }

    func testRefreshingTaskDeletionStatePublishesCardUpdate() throws {
        let repo = ChatMessageRepository.shared
        let messageId = repo.addMessage(role: "assistant", content: "已创建任务")
        let taskId = UUID()
        let batch = makeTaskBatch(
            confirmationStatus: "confirmed",
            status: .success,
            linkedEntityId: taskId
        )
        repo.updateMessageMetadata(
            messageId,
            intent: AIIntent.createTask.rawValue,
            extractedDataJSON: nil,
            executionBatchJSON: encode(batch)
        )

        var publishedCount = 0
        let cancellable = repo.$messages
            .sink { _ in publishedCount += 1 }
        let initialPublishedCount = publishedCount

        repo.refreshDeletionState(for: messageId, affectedCategories: [.task])

        let message = try XCTUnwrap(repo.messages.first(where: { $0.id == messageId }))
        XCTAssertTrue(message.isEntityDeleted(for: .task))
        XCTAssertGreaterThan(publishedCount, initialPublishedCount)
        withExtendedLifetime(cancellable) {}
    }

    func testPrefillTaskDeletionStatePublishesCardUpdate() async throws {
        let repo = ChatMessageRepository.shared
        let messageId = repo.addMessage(role: "assistant", content: "历史任务")
        let batch = makeTaskBatch(
            confirmationStatus: "confirmed",
            status: .success,
            linkedEntityId: UUID()
        )
        repo.updateMessageMetadata(
            messageId,
            intent: AIIntent.createTask.rawValue,
            extractedDataJSON: nil,
            executionBatchJSON: encode(batch)
        )

        var publishedCount = 0
        let cancellable = repo.$messages
            .sink { _ in publishedCount += 1 }
        let initialPublishedCount = publishedCount

        await repo.prefillDeletionStates()

        let message = try XCTUnwrap(repo.messages.first(where: { $0.id == messageId }))
        XCTAssertTrue(message.isEntityDeleted(for: .task))
        XCTAssertGreaterThan(publishedCount, initialPublishedCount)
        withExtendedLifetime(cancellable) {}
    }

    func testFinalizeAgentMessagePublishesLoadedMetadataImmediately() throws {
        let repo = ChatMessageRepository.shared
        let messageId = repo.addStreamingMessage(role: "assistant")
        let rendered = HoloRenderedAgentResult(
            title: "深度分析",
            summary: "最近一个月，日均 6,991 步",
            sections: [
                HoloRenderedAgentSection(
                    title: "达标情况",
                    body: "达到 10,000 步 1 天",
                    confidence: 0.9
                )
            ],
            evidenceReferences: [],
            headline: "最近一个月的步数",
            directAnswer: "最近一个月，日均 6,991 步"
        )
        let resultData = try JSONEncoder().encode(rendered)
        let resultJSON = try XCTUnwrap(String(data: resultData, encoding: .utf8))

        repo.finalizeMessage(
            messageId,
            finalContent: rendered.summary,
            intent: AIIntent.queryAnalysis.rawValue,
            extractedDataJSON: nil,
            parsedBatchJSON: nil,
            executionBatchJSON: nil,
            agentResultJSON: resultJSON
        )

        let message = try XCTUnwrap(repo.messages.first(where: { $0.id == messageId }))
        XCTAssertFalse(message.isStreaming)
        XCTAssertNotNil(message.agentResult)
        XCTAssertEqual(message.metadataState, .loaded)
    }

    func testDismissPendingCardAfterEditSyncsAllEditedTransactionFields() async throws {
        let financeRepo = FinanceRepository.shared
        financeRepo.setup()
        let categories = try await financeRepo.getCategories(by: .expense)
        let subCategory = try XCTUnwrap(categories.first(where: { $0.isSubCategory }))
        let defaultAccount = try await financeRepo.getDefaultAccount()
        let account = try XCTUnwrap(defaultAccount)

        let repo = ChatMessageRepository.shared
        let messageId = repo.addMessage(role: "assistant", content: "待确认")
        let pendingBatch = AIExecutionBatch(
            mode: .singleAction,
            items: [
                AIExecutionItem(
                    id: "item-edit-1",
                    parseItemId: "parse-edit-1",
                    intent: .recordExpense,
                    status: .skipped,
                    summaryText: "我识别到一笔支出，请确认后记录",
                    renderData: [
                        "amount": "10",
                        "note": "A",
                        "categoryCandidate": "A",
                        "primaryCategory": "餐饮",
                        "subCategory": "午餐",
                        "transactionDate": "2026-11-28",
                        "pendingKind": "transaction",
                        "confirmationStatus": "pending"
                    ],
                    linkedEntityType: nil,
                    linkedEntityId: nil,
                    errorText: nil
                )
            ],
            finalText: "我识别到一笔支出，请确认后记录"
        )
        repo.updateMessageMetadata(
            messageId,
            intent: AIIntent.recordExpense.rawValue,
            extractedDataJSON: nil,
            executionBatchJSON: encode(pendingBatch)
        )

        let viewModel = ChatViewModel()
        await viewModel.setup()

        let createdTx = try await financeRepo.addTransaction(
            amount: Decimal(25),
            type: .expense,
            category: subCategory,
            account: account,
            date: Date(timeIntervalSince1970: 1_764_288_000),
            note: "B"
        )
        defer { Task { try? await financeRepo.deleteTransaction(createdTx) } }

        let messageBefore = try XCTUnwrap(repo.messages.first(where: { $0.id == messageId }))
        viewModel.dismissPendingCardAfterEdit(
            from: messageBefore,
            itemID: "item-edit-1",
            createdTransaction: createdTx
        )

        let updatedMessage = try XCTUnwrap(repo.messages.first(where: { $0.id == messageId }))
        guard case .transaction(let card) = updatedMessage.executionCards.first else {
            return XCTFail("应生成更新后的交易卡片")
        }
        XCTAssertEqual(card.note, "B")
        XCTAssertEqual(card.displayTitle, "B")
        XCTAssertEqual(card.amount, "25")
        XCTAssertFalse(card.requiresConfirmation)
    }

    func testRefreshTransactionCardUpdatesTransactionDateAndClearsCandidateWhenNoteCleared() async throws {
        let financeRepo = FinanceRepository.shared
        financeRepo.setup()
        let expenseCategories = try await financeRepo.getCategories(by: .expense)
        let subCategory = try XCTUnwrap(expenseCategories.first(where: { $0.isSubCategory }))
        let defaultAccount = try await financeRepo.getDefaultAccount()
        let account = try XCTUnwrap(defaultAccount)

        let tx = try await financeRepo.addTransaction(
            amount: Decimal(10),
            type: .expense,
            category: subCategory,
            account: account,
            date: Date(),
            note: "A"
        )
        defer { Task { try? await financeRepo.deleteTransaction(tx) } }

        let repo = ChatMessageRepository.shared
        let messageId = repo.addMessage(role: "assistant", content: "已记录")
        let confirmedBatch = AIExecutionBatch(
            mode: .singleAction,
            items: [
                AIExecutionItem(
                    id: "item-refresh-1",
                    parseItemId: "parse-refresh-1",
                    intent: .recordExpense,
                    status: .success,
                    summaryText: "已记录",
                    renderData: [
                        "amount": "10",
                        "note": "A",
                        "categoryCandidate": "A",
                        "primaryCategory": "餐饮",
                        "subCategory": "午餐",
                        "transactionDate": "2026-11-28",
                        "confirmationStatus": "confirmed",
                        "entityType": "finance",
                        "entityId": tx.id.uuidString,
                        "transactionId": tx.id.uuidString
                    ],
                    linkedEntityType: "finance",
                    linkedEntityId: tx.id.uuidString,
                    errorText: nil
                )
            ],
            finalText: "已记录"
        )
        repo.updateMessageMetadata(
            messageId,
            intent: AIIntent.recordExpense.rawValue,
            extractedDataJSON: nil,
            executionBatchJSON: encode(confirmedBatch)
        )

        var updates = TransactionUpdates()
        updates.amount = Decimal(38)
        updates.note = ""
        let newDate = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        updates.date = newDate
        try await financeRepo.updateTransaction(tx, updates: updates)

        repo.refreshTransactionCard(transactionId: tx.id)

        let updatedMessage = try XCTUnwrap(repo.messages.first(where: { $0.id == messageId }))
        guard case .transaction(let card) = updatedMessage.executionCards.first else {
            return XCTFail("应生成交易卡片")
        }
        XCTAssertEqual(card.amount, "38")
        XCTAssertNil(card.note, "清空备注后不应回退到旧 categoryCandidate 'A'")
        let expectedNames = financeRepo.resolveCategoryNames(from: subCategory)
        XCTAssertEqual(card.displayTitle, expectedNames.sub ?? expectedNames.primary)
    }

    private func makeBatch(confirmationStatus: String, finalText: String) -> AIExecutionBatch {
        AIExecutionBatch(
            mode: .singleAction,
            items: [
                AIExecutionItem(
                    id: "item-1",
                    parseItemId: "parse-1",
                    intent: .recordExpense,
                    status: .skipped,
                    summaryText: finalText,
                    renderData: [
                        "amount": "18",
                        "pendingKind": "transaction",
                        "confirmationStatus": confirmationStatus
                    ],
                    linkedEntityType: nil,
                    linkedEntityId: nil,
                    errorText: nil
                )
            ],
            finalText: finalText
        )
    }

    private func makeTaskBatch(
        confirmationStatus: String,
        status: AIExecutionStatus,
        linkedEntityId: UUID? = nil
    ) -> AIExecutionBatch {
        AIExecutionBatch(
            mode: .singleAction,
            items: [
                AIExecutionItem(
                    id: "task-item-1",
                    parseItemId: "task-parse-1",
                    intent: .createTask,
                    status: status,
                    summaryText: status == .success ? "已创建任务" : "请确认后创建任务",
                    renderData: [
                        "title": "去山姆购物",
                        "confirmationStatus": confirmationStatus
                    ],
                    linkedEntityType: linkedEntityId == nil ? nil : "task",
                    linkedEntityId: linkedEntityId?.uuidString,
                    errorText: nil
                )
            ],
            finalText: status == .success ? "已创建任务" : "请确认后创建任务"
        )
    }

    private func encode(_ batch: AIExecutionBatch) -> String {
        let data = try! JSONEncoder().encode(batch)
        return String(data: data, encoding: .utf8)!
    }

    private func encode(_ dictionary: [String: String]) -> String {
        let data = try! JSONEncoder().encode(dictionary)
        return String(data: data, encoding: .utf8)!
    }
}
