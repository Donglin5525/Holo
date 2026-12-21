//
//  ReplayDeliveryContractTests.swift
//  HoloTests
//
//  云端任务领取 / 回执生命周期的跨端契约（A2 客户端验收，2026-12-19）。
//
//  响应体不是手写的：ReplayDeliveryBackendFixtures.swift 由后端真实装配（预算包装层 + 供应商适配器 +
//  额度台账，上游为桩）实际运行后导出，见 scripts/export-replay-delivery-responses.mjs。
//  这里把每一步喂给客户端真实的解码模型，断言领取状态机的输入与客户端对它的理解一致。
//
//  对应 AI2 交接单的客户端验收清单中可以脱离数据库验证的部分：
//  回执后不可再取、重复回执幂等、取消后 404、失败原因是受控文案不含上游正文、
//  摘要预算墙的识别。持久化与恢复路径（HoloCloudAnalysisService）的注入测试未包含在内。
//

import XCTest
@testable import Holo

final class ReplayDeliveryContractTests: XCTestCase {
    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        static var body = ""
        static var status = 200
        static var outcome: String?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.outcome = request.value(forHTTPHeaderField: "X-Holo-Result-Outcome")
            let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
            let data = Data(Self.body.utf8)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private struct AckResponse: Decodable {
        let ok: Bool
        let status: String?
    }

    private func decode<T: Decodable>(_ type: T.Type, _ step: AppleDeviceLinkBackendResponse) throws -> T {
        try JSONDecoder().decode(type, from: Data(step.body.utf8))
    }

    @MainActor
    func testResultOutcomeUsesControlledHeaderAndUnchangedResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let fixture = ReplayDeliveryBackendFixtures.step("replay_ack")
        StubURLProtocol.body = fixture.body
        StubURLProtocol.status = fixture.status
        let client = HoloCloudAnalysisClient(baseURL: "https://contract.local",
            apiClient: APIClient(urlSession: URLSession(configuration: configuration)), deviceIdProvider: { "test-device" })
        for outcome in [CloudResultOutcome.persisted, .discarded, .unknown] {
            try await client.ackResult(taskId: "test", outcome: outcome)
            XCTAssertEqual(StubURLProtocol.outcome, outcome == .unknown ? nil : outcome.rawValue)
        }
    }

    func testLegacyReplayWithoutEmptyListsCanRenderButInvalidCardsCannot() throws {
        let step = ReplayDeliveryBackendFixtures.step("replay_completed_with_result")
        let response = try decode(HoloCloudAnalysisClient.StatusResponse.self, step)
        let output = try XCTUnwrap(response.result?.output)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        var cards = try XCTUnwrap(payload["cards"] as? [[String: Any]])
        payload.removeValue(forKey: "suggestedQuestions")
        cards[0].removeValue(forKey: "evidence")
        payload["cards"] = cards
        let oldOutput = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        let legacy = try MemoryInsightResponseParser.parseResult(oldOutput).get()
        XCTAssertEqual(legacy.cards.count, 1)
        XCTAssertTrue(legacy.cards[0].evidence.isEmpty)
        XCTAssertTrue(legacy.suggestedQuestions.isEmpty)
        for (key, value) in [("evidence", "bad"), ("body", ""), ("type", "unknown")] {
            var bad = cards[0]
            bad[key] = value
            payload["cards"] = [bad]
            let raw = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            XCTAssertNil(MemoryInsightResponseParser.parse(raw))
        }
        cards[0]["evidence"] = [["id": "e1", "label": "合成证据"]]
        payload["cards"] = cards
        let valid = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        XCTAssertEqual(MemoryInsightResponseParser.parse(valid)?.cards.first?.evidence.first?.id, "e1")
    }

    func testEveryLifecycleStepIsDecodedAsTheClientExpects() throws {
        let names = ReplayDeliveryBackendFixtures.steps.map(\.name)
        XCTAssertEqual(names.count, 13, "生命周期步数变了要同步更新本用例")
        XCTAssertEqual(Set(names).count, names.count, "步骤名唯一")
        let step = ReplayDeliveryBackendFixtures.step

        // 发起：未上传快照前是 uploading，带任务编号与过期时间
        let start = try decode(HoloCloudAnalysisClient.StartResponse.self, step("replay_start"))
        XCTAssertFalse(start.taskId.isEmpty)
        XCTAssertEqual(start.status, "uploading")
        XCTAssertGreaterThan(start.expiresAt, 0)

        // 上传快照后进入队列；回执与重复回执都成功；取消成功
        XCTAssertEqual(try decode(AckResponse.self, step("replay_snapshot_uploaded")).status, "queued")
        for name in ["replay_ack", "replay_ack_repeated", "replay_cancel"] {
            XCTAssertTrue(try decode(AckResponse.self, step(name)).ok, name)
        }

        // 生成完成、尚未回执：结果可领取
        let completed = try decode(HoloCloudAnalysisClient.StatusResponse.self, step("replay_completed_with_result"))
        XCTAssertEqual(completed.status, "completed")
        XCTAssertEqual(completed.result?.kind, "period_replay")
        let output = try XCTUnwrap(completed.result?.output)
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        XCTAssertEqual(report["title"] as? String, "平稳的一周")
        XCTAssertEqual(report["suggestedQuestions"] as? [String], [])
        let cards = try XCTUnwrap(report["cards"] as? [[String: Any]])
        XCTAssertEqual(cards.first?["evidence"] as? [String], [])
        XCTAssertNotNil(completed.stageTrace, "步骤轨迹随状态下发")
        XCTAssertEqual(completed.stageTrace?.map(\.status), ["done", "done", "done", "done"])

        // 回执后再领取：仍是 completed，但不再带 result —— 仅表示服务端已清理
        let afterAck = try decode(HoloCloudAnalysisClient.StatusResponse.self, step("replay_completed_after_ack"))
        XCTAssertEqual(afterAck.status, "completed")
        XCTAssertNil(afterAck.result)
        XCTAssertNil(afterAck.failureReason)

        // 失败：受控文案 + 错误码，不含上游正文；失败步骤在轨迹里标出
        let upstreamFailure = try decode(HoloCloudAnalysisClient.StatusResponse.self, step("replay_failed_upstream_400"))
        XCTAssertEqual(upstreamFailure.status, "failed")
        XCTAssertEqual(upstreamFailure.failureReason, "云端回放生成失败：MODEL_UNAVAILABLE")
        XCTAssertEqual(upstreamFailure.stageTrace?.last?.status, "failed")
        let quotaFailure = try decode(HoloCloudAnalysisClient.StatusResponse.self, step("replay_failed_quota_exceeded"))
        XCTAssertEqual(quotaFailure.status, "failed")
        XCTAssertTrue(quotaFailure.failureReason?.hasSuffix("（QUOTA_EXCEEDED）") ?? false, "错误码以括号追加在末尾")
        for name in ["replay_failed_upstream_400", "replay_failed_quota_exceeded"] {
            XCTAssertFalse(step(name).body.contains("SYNTH-UPSTREAM-BODY-MARKER"), "\(name)：不得回显上游正文")
        }

        // 回放摘要信封
        for name in ["digest_completed_with_result", "digest_completed_despite_quota_ledger_denied"] {
            let digest = try decode(HoloCloudAnalysisClient.StatusResponse.self, step(name))
            XCTAssertEqual(digest.status, "completed", "\(name)：摘要任务不受会员回放额度台账约束")
            XCTAssertEqual(digest.result?.kind, "replay_digest")
            XCTAssertFalse(digest.result?.output?.isEmpty ?? true)
        }
        let budgetWall = try decode(HoloCloudAnalysisClient.StatusResponse.self, step("digest_failed_background_budget"))
        XCTAssertEqual(budgetWall.status, "failed")
    }

    func testCancelledTaskIsReportedAsNotFoundThroughTheAPIClient() async throws {
        // 取消后再领取：真实 404 形状经 APIClient 必须被识别为「不存在」，客户端据此结束领取
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        StubURLProtocol.body = ReplayDeliveryBackendFixtures.step("replay_get_after_cancel").body
        StubURLProtocol.status = ReplayDeliveryBackendFixtures.step("replay_get_after_cancel").status
        let request = APIRequest(baseURL: "https://contract.local", path: "/v1/ai/agent/cloud/x", method: .get, body: nil,
                                 transportRetriesEnabled: false)
        do {
            let _: HoloCloudAnalysisClient.StatusResponse = try await APIClient(urlSession: URLSession(configuration: configuration)).send(request)
            XCTFail("404 不应解码为状态")
        } catch let error as APIError {
            guard case .httpError(404, _) = error else { return XCTFail("预期 httpError(404)，实际 \(error)") }
        }
    }

    func testBudgetWallDetectionMatchesRealBackendFailureReasons() throws {
        // 客户端依赖的唯一情形：后台成本预算墙。后端改了这条文案、子串消失时本用例会红。
        let wall = try decode(HoloCloudAnalysisClient.StatusResponse.self, ReplayDeliveryBackendFixtures.step("digest_failed_background_budget"))
        let wallReason = try XCTUnwrap(wall.failureReason)
        XCTAssertEqual(wallReason, "云端摘要归纳失败：BACKGROUND_BUDGET_EXCEEDED")
        XCTAssertTrue(HoloReplayDigestService.isBudgetWallFailure(wallReason), "预算墙：不回落直调，等额度恢复")

        // 其余失败不是预算墙：回落直调或按临时故障处理
        for name in ["replay_failed_upstream_400", "replay_failed_quota_exceeded"] {
            let reason = try decode(HoloCloudAnalysisClient.StatusResponse.self, ReplayDeliveryBackendFixtures.step(name)).failureReason
            XCTAssertFalse(HoloReplayDigestService.isBudgetWallFailure(reason ?? ""), name)
        }
    }
}
