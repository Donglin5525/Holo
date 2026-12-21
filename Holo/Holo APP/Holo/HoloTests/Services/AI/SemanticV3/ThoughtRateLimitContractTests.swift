//
//  ThoughtRateLimitContractTests.swift
//  HoloTests
//
//  想法后台入口等待类 429 的跨端契约（B3，2026-12-19）。
//
//  响应体形状真源：HoloBackend/src/errors.js createErrorResponse（details 展开在 error 内）；
//  各字段取值与样例来自 交接/AI4-B2-接口约定.md §4.3（后端真实服务实例实测）。
//  四类等待——分钟限频、日预算、月预算、同一证据冷却——恢复时间各不相同，
//  客户端此前把它们全部压成一个通用限流、固定等 60 秒。
//

import XCTest
@testable import Holo

final class ThoughtRateLimitContractTests: XCTestCase {
    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        static var body = ""
        static var status = 429
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
            let data = Data(Self.body.utf8)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private struct EmptyResponse: Decodable {}

    /// AI4-B2-接口约定 §4.3 实测响应
    private static let minuteLimit = #"{"error":{"code":"RATE_LIMITED","message":"请求稍密","reason":"minute_limit","resetAt":"2026-12-19T09:07:00.000Z"}}"#
    private static let invalidRequestLimit = #"{"error":{"code":"RATE_LIMITED","message":"请求稍密","reason":"invalid_request_limit","resetAt":"2026-12-19T09:07:00.000Z"}}"#
    private static let subjectDay = #"{"error":{"code":"BUDGET_EXCEEDED","message":"今天的自动整理额度已用完，明天会自动恢复","resetAt":"2026-12-20T00:00:00+08:00","dailyBudgetCNY":0,"scope":"subject_day"}}"#
    private static let backgroundBudget = #"{"error":{"code":"BACKGROUND_BUDGET_EXCEEDED","message":"后台整理额度已用完，将在额度恢复后继续","resetAt":"2026-12-20T16:00:00.000Z","scope":"subject_day"}}"#
    private static let evidenceCooldown = #"{"error":{"code":"BACKGROUND_RETRY_DEFERRED","message":"这批内容暂时无法整理，已暂停重复尝试","resetAt":"2026-12-20T09:22:45.924Z"}}"#
    /// 旧后端：没有任何原因与时间字段
    private static let legacy = #"{"error":{"code":"RATE_LIMITED","message":"请求稍密"}}"#

    private func send(_ body: String, status: Int = 429, path: String = "/v1/thoughts/category-brief") async throws -> APIError {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        StubURLProtocol.body = body
        StubURLProtocol.status = status
        // 关闭传输层自动重试：502 / 503 的夹具 otherwise 会各多等约 7 秒，且与被测的解码无关
        let request = APIRequest(baseURL: "https://contract.local", path: path, method: .post, body: nil,
                                 transportRetriesEnabled: false)
        do {
            let _: EmptyResponse = try await APIClient(urlSession: URLSession(configuration: configuration)).send(request)
            throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "429 未抛错"])
        } catch let error as APIError {
            return error
        }
    }

    private func details(_ error: APIError) throws -> (code: String, reason: String?, scope: String?, resetAt: Date?) {
        guard case .thoughtRateLimited(let code, let reason, let scope, let resetAt, _) = error else {
            throw NSError(domain: "test", code: 2, userInfo: [NSLocalizedDescriptionKey: "预期结构化限流，实际 \(error)"])
        }
        return (code, reason, scope, resetAt)
    }

    func testFourWaitsAreDecodedWithTheirOwnScopeAndRecoveryTime() async throws {
        let minute = try details(try await send(Self.minuteLimit))
        XCTAssertEqual(minute.code, "RATE_LIMITED")
        XCTAssertEqual(minute.reason, "minute_limit")
        XCTAssertEqual(minute.resetAt, Self.utc("2026-12-19T09:07:00.000Z"), "UTC 带毫秒格式可解析")

        let invalid = try details(try await send(Self.invalidRequestLimit))
        XCTAssertEqual(invalid.reason, "invalid_request_limit")

        let day = try details(try await send(Self.subjectDay))
        XCTAssertEqual(day.code, "BUDGET_EXCEEDED")
        XCTAssertEqual(day.scope, "subject_day")
        XCTAssertEqual(day.resetAt, Self.utc("2026-12-19T16:00:00.000Z"), "固定 +08:00 偏移格式可解析：上海次日零点即 UTC 前一日 16:00")

        let background = try details(try await send(Self.backgroundBudget))
        XCTAssertEqual(background.code, "BACKGROUND_BUDGET_EXCEEDED")

        let cooldown = try details(try await send(Self.evidenceCooldown))
        XCTAssertEqual(cooldown.code, "BACKGROUND_RETRY_DEFERRED")
        XCTAssertNil(cooldown.scope, "同一证据冷却只影响这一个对象，没有设备级作用范围")
    }

    // 真源为 backgroundCostGuard.js 和 errors.js，修改任一端须同步对拍。
    func testInvalidOutputAndScopedCooldown() async throws {
        let path = "/v1/thoughts/semantic-relate"
        let fixtures = ThoughtErrorBackendFixtures.items
        let bad = try XCTUnwrap(fixtures.first { $0.response.name == "model_output_invalid" }).response
        let invalid = try await send(bad.body, status: bad.status, path: path)
        XCTAssertEqual(ThoughtSemanticRetryPolicy.relateDelay(invalid, attempt: 1), 86400)
        XCTAssertEqual(ThoughtSemanticRetryPolicy.delay(invalid, attempt: 1), 60)
        for kind in ["semantic_relate", "category_brief"] {
            let pause = try XCTUnwrap(fixtures.first { $0.response.name == "pause_" + kind }).response
            let paused = try await send(pause.body, status: pause.status,
                                        path: kind == "semantic_relate" ? path : "/v1/thoughts/category-brief")
            let wait = try details(paused)
            XCTAssertEqual(wait.scope, kind)
            XCTAssertEqual(wait.resetAt, Self.utc("2026-12-19T09:21:30.000Z"))
        }
    }

    func testLegacyBackendWithoutReasonOrTimeIsTolerated() async throws {
        let legacy = try details(try await send(Self.legacy))
        XCTAssertEqual(legacy.code, "RATE_LIMITED")
        XCTAssertNil(legacy.reason)
        XCTAssertNil(legacy.scope)
        XCTAssertNil(legacy.resetAt)
        // 缺时间也要有等待：按未知限频有限退避，绝不立即重试
        XCTAssertGreaterThan(ThoughtSemanticRetryPolicy.waitLimitDelay(code: nil, reason: nil, scope: nil, resetAt: nil, attempt: 1), 0)
    }

    func testOtherPathsKeepTheirExistingShapes() async throws {
        // 非想法路径：原本走通用限流的仍是通用限流……
        let generic = try await send(Self.evidenceCooldown, path: "/v1/discovery/runs")
        guard case .rateLimited = generic else { return XCTFail("非想法路径的 429 应保持通用形态，实际 \(generic)") }
        // ……原本走带码后端错误的（额度用尽）也保持原样
        let budget = try await send(Self.subjectDay, path: "/v1/discovery/runs")
        guard case .backendError(let status, let code, _, _) = budget, status == 429, code == "BUDGET_EXCEEDED" else {
            return XCTFail("非想法路径的额度错误应保持既有形态，实际 \(budget)")
        }
        // 想法路径上的当日限流保留原有映射
        let daily = try await send(#"{"error":{"code":"BUDGET_EXCEEDED","reason":"daily_limit","message":"请求较频繁"}}"#)
        guard case .backendError(429, "DAILY_RATE_LIMITED", _, _) = daily else { return XCTFail("当日限流应保持 DAILY_RATE_LIMITED，实际 \(daily)") }
    }

    func testThoughtDayLimitPreservesServerResetAcrossDecoding() async throws {
        // 真源 HoloBackend/src/thoughts/thoughtRequestGate.js:91–93,167–169。
        let error = try await send(#"{"error":{"code":"RATE_LIMITED","message":"今天的 AI 使用次数已达上限，稍后再试","reason":"daily_limit","resetAt":"2026-12-20T00:00:00.000Z"}}"#)
        let daily = try details(error)
        XCTAssertEqual(daily.reason, "daily_limit")
        XCTAssertEqual(daily.resetAt, Self.utc("2026-12-20T00:00:00.000Z"))
    }

    func testBackoffPrefersServerResetAtAndFallsBackByKnownBucket() {
        let now = Self.utc("2026-12-19T09:00:00.000Z")   // 上海时间 17:00
        let resetAt = Self.utc("2026-12-19T09:07:00.000Z")
        XCTAssertEqual(ThoughtSemanticRetryPolicy.waitLimitDelay(code: nil, reason: "minute_limit", scope: nil, resetAt: resetAt, attempt: 1, now: now), 420, "优先用服务端恢复时间")

        // 恢复时间已过去（设备时钟偏差）或明显不合理：不采信，按已知桶回退
        XCTAssertEqual(ThoughtSemanticRetryPolicy.waitLimitDelay(code: nil, reason: "minute_limit", scope: nil, resetAt: now.addingTimeInterval(-60), attempt: 1, now: now), 60)
        XCTAssertEqual(
            ThoughtSemanticRetryPolicy.waitLimitDelay(code: nil, reason: nil, scope: "subject_day", resetAt: now.addingTimeInterval(400 * 24 * 3600), attempt: 1, now: now),
            ThoughtSemanticRetryPolicy.secondsUntilNextDay(offsetFromGMT: 8 * 3_600, now: now))

        // 日预算：等到东八区次日零点；月预算：等到下月 1 日零点
        XCTAssertEqual(ThoughtSemanticRetryPolicy.waitLimitDelay(code: nil, reason: nil, scope: "subject_day", resetAt: nil, attempt: 1, now: now), 7 * 3600)
        XCTAssertEqual(ThoughtSemanticRetryPolicy.waitLimitDelay(code: nil, reason: nil, scope: "subject_month", resetAt: nil, attempt: 1, now: now), 12 * 24 * 3600 + 7 * 3600)
        // 同一证据冷却缺时间：有限退避且有上限，不立即重试
        XCTAssertEqual(ThoughtSemanticRetryPolicy.waitLimitDelay(code: nil, reason: nil, scope: nil, resetAt: nil, attempt: 1, now: now), 60)
        XCTAssertEqual(ThoughtSemanticRetryPolicy.waitLimitDelay(code: nil, reason: nil, scope: nil, resetAt: nil, attempt: 9, now: now), 3_600)
        // 同一证据冷却缺时间：按一小时计，只推迟这一个对象
        XCTAssertEqual(ThoughtSemanticRetryPolicy.waitLimitDelay(code: "BACKGROUND_RETRY_DEFERRED", reason: nil, scope: nil, resetAt: nil, attempt: 1, now: now), 3_600)
    }

    /// 客户端识别结果的规范化描述，与后端导出时写入夹具的 expect 采用同一格式
    private func describe(_ error: APIError) -> String {
        switch error {
        case .thoughtRateLimited(let code, let reason, let scope, _, _):
            return "thoughtRateLimited|\(code)|\(reason ?? "nil")|\(scope ?? "nil")"
        case .backendError(let status, let code, _, _):
            return "backendError|\(status)|\(code ?? "nil")"
        case .httpError(let status, _):
            return "httpError|\(status)"
        default:
            return "other:\(error.diagnosticCategory)"
        }
    }

    /// 逐条解码后端真实函数产出的响应（夹具由 scripts/export-thought-error-responses.mjs 导出）。
    /// 识别结果的期望由后端导出时写入，两端共用同一份。
    func testEveryBackendErrorResponseIsDecodedAsIntended() async throws {
        XCTAssertGreaterThanOrEqual(ThoughtErrorBackendFixtures.items.count, 13, "夹具条数变了要同步更新本用例的覆盖说明")
        for item in ThoughtErrorBackendFixtures.items {
            let name = item.response.name
            let error = try await send(item.response.body, status: item.response.status)
            XCTAssertEqual(describe(error), item.expect, name)

            // 恢复时间：后端算好的毫秒时间戳 与 Swift 对两种 ISO 写法的解析必须一致
            if case .thoughtRateLimited(_, _, _, let resetAt, _) = error {
                if let expected = item.resetAtEpochMs {
                    let actual = try XCTUnwrap(resetAt, "\(name)：应解析出恢复时间")
                    XCTAssertEqual(Int64(actual.timeIntervalSince1970 * 1000), expected, name)
                } else {
                    XCTAssertNil(resetAt, "\(name)：不应有恢复时间")
                }
            }
        }
    }

    func testMinuteLimitDoesNotRepeatTheBackendGenericWording() async throws {
        // 真实后端对分钟限频的文案是「今天的 AI 使用次数已达上限」，与「下一分钟恢复」不符：
        // 客户端不采信。见 ThoughtErrorBackendFixtures 的 rate_limited_minute_window。
        let minute = try XCTUnwrap(ThoughtErrorBackendFixtures.items.first { $0.response.name == "rate_limited_minute_window" })
        let error = try await send(minute.response.body)
        let wording = ThoughtSemanticRetryPolicy.message(for: error)
        XCTAssertFalse(wording.contains("今天"), "分钟限频不该说成今天的次数用完：\(wording)")
        XCTAssertFalse(wording.contains("上限"))
        XCTAssertEqual(ThoughtSemanticRetryPolicy.code(error), "RATE_LIMITED")
        // 退避优先用 resetAt 的逻辑见 testBackoffPrefersServerResetAtAndFallsBackByKnownBucket（用固定时间验证）
    }

    func testDailyBudgetIsNotDescribedAsMonthlyCredits() {
        let daily = APIError.thoughtRateLimited(code: "BUDGET_EXCEEDED", reason: nil, scope: "subject_day", resetAt: nil,
                                               message: "今天的自动整理额度已用完，明天会自动恢复")
        XCTAssertTrue(ThoughtSemanticRetryPolicy.message(for: daily).contains("明天"))
        XCTAssertFalse(ThoughtSemanticRetryPolicy.message(for: daily).contains("本月"))

        // 后端没给文案时按作用范围自己说清楚
        let noWording = APIError.thoughtRateLimited(code: "BUDGET_EXCEEDED", reason: nil, scope: "subject_day", resetAt: nil, message: nil)
        XCTAssertTrue(ThoughtSemanticRetryPolicy.message(for: noWording).contains("明天"))
        XCTAssertFalse(ThoughtSemanticRetryPolicy.message(for: noWording).contains("本月"))
        let monthly = APIError.thoughtRateLimited(code: "BUDGET_EXCEEDED", reason: nil, scope: "subject_month", resetAt: nil, message: nil)
        XCTAssertTrue(ThoughtSemanticRetryPolicy.message(for: monthly).contains("本月"))

        XCTAssertTrue(daily.isRateLimited)
        XCTAssertTrue(APIError.rateLimited(nil).isRateLimited)
        XCTAssertFalse(APIError.timeout.isRateLimited)
    }

    private static func utc(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: iso)!
    }
}
