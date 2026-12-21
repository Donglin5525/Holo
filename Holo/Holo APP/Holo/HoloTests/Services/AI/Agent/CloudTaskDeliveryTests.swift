//
//  CloudTaskDeliveryTests.swift
//  HoloTests
//
//  云端报告交付回归（2026-12-10 事故：等待超时即 DELETE，删掉已生成未领取的追问报告）。
//  覆盖：超时不取消且保留任务、回前台续领并落盘后签收、签收回包丢失只补签不重复落卡、
//  同一任务只有一路查询、离线停止在恢复时补发取消。
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class FakeCloudTaskAPI: HoloCloudAnalysisTaskAPI {
    var statusProvider: () throws -> HoloCloudAnalysisClient.StatusResponse = {
        try FakeCloudTaskAPI.status("running")
    }
    var ackError: Error?
    var cancelError: Error?
    private(set) var fetchCount = 0
    private(set) var outcomes: [CloudResultOutcome] = []
    private(set) var ackCalls: [String] = []
    private(set) var cancelCalls: [String] = []

    func start(question: String, taskType: String) async throws -> HoloCloudAnalysisClient.StartResponse {
        throw URLError(.notConnectedToInternet)
    }

    func uploadSnapshot(taskId: String, snapshotJSON: Data) async throws {}

    func fetchStatus(taskId: String) async throws -> HoloCloudAnalysisClient.StatusResponse {
        fetchCount += 1
        return try statusProvider()
    }

    func ackResult(taskId: String, outcome: CloudResultOutcome) async throws {
        outcomes.append(outcome)
        ackCalls.append(taskId)
        if let ackError { throw ackError }
    }

    func cancel(taskId: String) async throws {
        cancelCalls.append(taskId)
        if let cancelError { throw cancelError }
    }

    nonisolated static func status(_ value: String, withResult: Bool = false) throws -> HoloCloudAnalysisClient.StatusResponse {
        let result = withResult
            ? #","result":{"title":"追问报告","claims":[{"id":"c1","summary":"本月餐饮支出比上月少","displayText":"本月餐饮支出比上月少了一些","evidenceIDs":[]}]}"#
            : ""
        let json = #"{"status":"\#(value)""# + result + "}"
        return try JSONDecoder().decode(HoloCloudAnalysisClient.StatusResponse.self, from: Data(json.utf8))
    }
}

@MainActor
final class CloudTaskDeliveryTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName = ""
    private var createdMessageIDs: [UUID] = []

    override func setUp() async throws {
        suiteName = "CloudTaskDeliveryTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        await CoreDataStack.shared.waitUntilReady()
    }

    override func tearDown() async throws {
        for id in createdMessageIDs { ChatMessageRepository.shared.deleteMessage(id) }
        createdMessageIDs = []
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - 辅助

    /// 预置一条「云端深度分析中」的追问消息与已登记任务，模拟冷启动/回前台前的状态
    private func registerPendingTask(taskId: String, type: String = "deep_analysis") -> UUID {
        let repo = ChatMessageRepository.shared
        let messageID = repo.addMessage(role: "assistant", content: "云端深度分析中…", intent: "query_analysis")
        createdMessageIDs.append(messageID)
        let payload: [String: [String: String]] = [
            taskId: ["messageID": messageID.uuidString, "question": "那餐饮呢？", "taskType": type],
        ]
        defaults.set(payload, forKey: HoloCloudAnalysisService.activeTasksDefaultsKey)
        return messageID
    }

    private func makeService(_ api: FakeCloudTaskAPI, pollTimeout: TimeInterval = 0) -> HoloCloudAnalysisService {
        HoloCloudAnalysisService(
            client: api,
            repository: .shared,
            defaults: defaults,
            pollInterval: 0,
            pollTimeout: pollTimeout
        )
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func persistedTaskIDs() -> [String] {
        Array((defaults.dictionary(forKey: HoloCloudAnalysisService.activeTasksDefaultsKey) ?? [:]).keys)
    }

    // MARK: - 用例

    func testStoppedMessageDiscardsLateResult() async {
        let id = UUID().uuidString
        let message = registerPendingTask(taskId: id)
        ChatMessageRepository.shared.finishStreaming(message, finalContent: "已停止", messageType: .userCancelled)
        let api = FakeCloudTaskAPI()
        api.statusProvider = { try FakeCloudTaskAPI.status("completed", withResult: true) }
        let service = makeService(api)
        service.recoverIfNeeded()
        await service.awaitPollingForTesting()
        XCTAssertEqual(api.outcomes, [.discarded])
        XCTAssertTrue(ChatMessageRepository.shared.isUserCancelled(message))
    }

    func testReplayInvalidOutputIsDiscarded() async {
        let id = UUID().uuidString
        let message = registerPendingTask(taskId: id, type: "period_replay")
        let job = HoloPeriodReplayJob(periodType: .weekly, periodStart: Date().addingTimeInterval(-604800), periodEnd: Date())
        ChatMessageRepository.shared.updatePeriodReplayJob(message, job: job)
        let api = FakeCloudTaskAPI()
        api.statusProvider = { try FakeCloudTaskAPI.status("completed", withResult: true) }
        let service = makeService(api)
        service.periodReplayFinalizer = { context, result in
            HoloPeriodReplayCoordinator.shared.finalizeCloudReplay(context: context, result: result)
        }
        service.recoverIfNeeded()
        await service.awaitPollingForTesting()
        XCTAssertEqual(api.outcomes, [.discarded])
        XCTAssertEqual(ChatMessageRepository.shared.periodReplayJob(messageId: message)?.state, .failed)
        XCTAssertNil(ChatMessageRepository.shared.committedInsightResultJSON(message))
    }

    func testReplayAckRetryAfterRelaunchDoesNotFinalizeAgainOrHoldSlot() async {
        for outcome in [CloudResultOutcome.persisted, .discarded] {
            let id = UUID().uuidString
            let message = registerPendingTask(taskId: id, type: "period_replay")
            let api = FakeCloudTaskAPI()
            api.statusProvider = { try FakeCloudTaskAPI.status("completed", withResult: true) }
            api.ackError = URLError(.networkConnectionLost)
            let service = makeService(api)
            var released = 0
            service.cloudTaskSlotReleasedHandler = { released += 1 }
            service.periodReplayFinalizer = { _, _ in outcome }
            service.recoverIfNeeded()
            await service.awaitPollingForTesting()
            XCTAssertEqual(persistedTaskIDs(), [id])
            XCTAssertFalse(service.hasActiveTask)
            XCTAssertFalse(service.isActiveTask(forMessageID: message))
            XCTAssertEqual(released, 1)
            api.ackError = nil
            let restored = makeService(api)
            restored.periodReplayFallbackHandler = { _ in XCTFail("已处置的回放不能再报失败") }
            restored.periodReplayFinalizer = { _, _ in XCTFail("不能重复落卡"); return nil }
            restored.cloudTaskSlotReleasedHandler = { XCTFail("补回执不能再次让出任务位") }
            restored.recoverIfNeeded()
            await restored.awaitPollingForTesting()
            XCTAssertEqual(api.fetchCount, 1)
            XCTAssertEqual(api.outcomes, [outcome, outcome])
            XCTAssertTrue(persistedTaskIDs().isEmpty)
        }
    }

    func testReplayUnconfirmedWriteKeepsTaskUntilRealSave() async throws {
        let id = UUID().uuidString
        let message = registerPendingTask(taskId: id, type: "period_replay")
        let repo = ChatMessageRepository.shared
        let job = HoloPeriodReplayJob(periodType: .weekly, periodStart: Date().addingTimeInterval(-604800), periodEnd: Date())
        repo.updatePeriodReplayJob(message, job: job)
        let api = FakeCloudTaskAPI()
        api.statusProvider = {
            let step = ReplayDeliveryBackendFixtures.step("replay_completed_with_result")
            return try JSONDecoder().decode(HoloCloudAnalysisClient.StatusResponse.self, from: Data(step.body.utf8))
        }
        let service = makeService(api)
        service.periodReplayFinalizer = { _, _ in nil }
        service.recoverIfNeeded()
        await service.awaitPollingForTesting()
        XCTAssertTrue(api.outcomes.isEmpty)
        XCTAssertEqual(persistedTaskIDs(), [id])
        service.periodReplayFinalizer = { context, result in
            HoloPeriodReplayCoordinator.shared.finalizeCloudReplay(context: context, result: result)
        }
        service.resumePolling()
        await service.awaitPollingForTesting()
        XCTAssertNotNil(repo.committedInsightResultJSON(message))
        XCTAssertEqual(api.outcomes, [.persisted])
        XCTAssertTrue(persistedTaskIDs().isEmpty)
    }


    /// 事故主路径：本轮等待到上限只停查询，不发 DELETE，任务与恢复记录保留
    func test_waitTimeout_keepsTaskAndNeverCancels() async {
        let taskId = "t-timeout-\(UUID().uuidString.prefix(6))"
        _ = registerPendingTask(taskId: taskId)
        let api = FakeCloudTaskAPI()
        let service = makeService(api)

        service.recoverIfNeeded()
        await service.awaitPollingForTesting()

        XCTAssertEqual(api.fetchCount, 1, "越过上限前也必须先查一次真实状态")
        XCTAssertTrue(api.cancelCalls.isEmpty, "等待超时绝不能删除云端任务")
        XCTAssertTrue(service.hasActiveTask)
        XCTAssertEqual(persistedTaskIDs(), [taskId])
    }

    /// 超时停查后回前台：云端已完成 → 写盘 → 签收，结果进原追问消息
    func test_resumeAfterTimeout_deliversReportThenAcks() async {
        let taskId = "t-resume-\(UUID().uuidString.prefix(6))"
        let messageID = registerPendingTask(taskId: taskId)
        let api = FakeCloudTaskAPI()
        let service = makeService(api)
        service.recoverIfNeeded()
        await service.awaitPollingForTesting()

        api.statusProvider = { try FakeCloudTaskAPI.status("completed", withResult: true) }
        service.resumePolling()
        await service.awaitPollingForTesting()

        XCTAssertEqual(ChatMessageRepository.shared.messageIdForAgentJobID("cloud-\(taskId)"), messageID)
        XCTAssertEqual(api.outcomes, [.persisted])
        XCTAssertEqual(api.ackCalls, [taskId])
        XCTAssertTrue(api.cancelCalls.isEmpty)
        XCTAssertFalse(service.hasActiveTask)
        XCTAssertTrue(persistedTaskIDs().isEmpty)
    }

    /// 网络中断只结束本轮查询，不取消、不丢任务
    func test_networkError_keepsTask() async {
        let taskId = "t-offline-\(UUID().uuidString.prefix(6))"
        _ = registerPendingTask(taskId: taskId)
        let api = FakeCloudTaskAPI()
        api.statusProvider = { throw URLError(.notConnectedToInternet) }
        let service = makeService(api)

        service.recoverIfNeeded()
        await service.awaitPollingForTesting()

        XCTAssertTrue(api.cancelCalls.isEmpty)
        XCTAssertEqual(persistedTaskIDs(), [taskId])
    }

    /// 签收回包丢失：保留任务；再次恢复时本地已有同任务报告 → 只补签收，不重复落卡/通知下游
    func test_ackLost_retriesAckWithoutSecondFinalize() async {
        let taskId = "t-ack-\(UUID().uuidString.prefix(6))"
        let messageID = registerPendingTask(taskId: taskId)
        let api = FakeCloudTaskAPI()
        api.statusProvider = { try FakeCloudTaskAPI.status("completed", withResult: true) }
        api.ackError = URLError(.networkConnectionLost)
        let service = makeService(api)

        final class Counter: @unchecked Sendable { var value = 0 }
        let finalizeCount = Counter()
        let observer = NotificationCenter.default.addObserver(
            forName: .agentReportDidFinalize, object: nil, queue: nil
        ) { note in
            if (note.userInfo?["messageID"] as? UUID) == messageID { finalizeCount.value += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        service.recoverIfNeeded()
        await service.awaitPollingForTesting()
        XCTAssertEqual(persistedTaskIDs(), [taskId], "签收未送达时必须保留任务")

        api.ackError = nil
        // 已签收的服务端可能回 completed 但无正文：应按本地报告补签，而不是标失败
        api.statusProvider = { try FakeCloudTaskAPI.status("completed") }
        service.resumePolling()
        await service.awaitPollingForTesting()

        XCTAssertEqual(api.ackCalls, [taskId, taskId])
        XCTAssertEqual(finalizeCount.value, 1, "补签收不得再次落卡")
        XCTAssertFalse(service.hasActiveTask)
        XCTAssertEqual(ChatMessageRepository.shared.messageIdForAgentJobID("cloud-\(taskId)"), messageID)
    }

    /// 回前台、冷启动、点通知连续触发：同一任务只有一路查询
    func test_repeatedResume_startsSinglePoll() async {
        let taskId = "t-single-\(UUID().uuidString.prefix(6))"
        _ = registerPendingTask(taskId: taskId)
        let api = FakeCloudTaskAPI()
        let service = makeService(api)

        service.recoverIfNeeded()
        service.resumePolling()
        service.resumePolling()
        await service.awaitPollingForTesting()

        XCTAssertEqual(api.fetchCount, 1)
    }

    /// 离线点停止：停止意图持久化，恢复时按同一任务号补发 DELETE
    func test_offlineStop_retriesCancelOnResume() async {
        let taskId = "t-stop-\(UUID().uuidString.prefix(6))"
        let messageID = registerPendingTask(taskId: taskId)
        let api = FakeCloudTaskAPI()
        api.cancelError = URLError(.notConnectedToInternet)
        let service = makeService(api, pollTimeout: 3600)
        service.recoverIfNeeded()

        service.cancelActiveTasks(forMessageIDs: [messageID])
        await waitUntil { api.cancelCalls.count >= 1 }
        await service.awaitPollingForTesting()
        XCTAssertFalse(service.hasActiveTask)
        XCTAssertEqual(defaults.stringArray(forKey: HoloCloudAnalysisService.pendingCancelDefaultsKey), [taskId])

        api.cancelError = nil
        // 等首轮发送收尾（失败的请求留在待补发集合里）
        try? await Task.sleep(for: .milliseconds(50))
        service.resumePolling()
        await waitUntil { api.cancelCalls.count >= 2 }
        await waitUntil { self.defaults.stringArray(forKey: HoloCloudAnalysisService.pendingCancelDefaultsKey)?.isEmpty == true }

        XCTAssertEqual(api.cancelCalls, [taskId, taskId])
        XCTAssertEqual(defaults.stringArray(forKey: HoloCloudAnalysisService.pendingCancelDefaultsKey), [])
    }
}
