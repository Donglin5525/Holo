//
//  AppleDeviceLinkContractTests.swift
//  HoloTests
//
//  Apple 设备绑定接口的跨端契约测试（B1，2026-12-19）。
//
//  响应体不是手写的：AppleDeviceLinkBackendFixtures.swift 由后端模块实际运行后导出
//  （scripts/export-apple-device-link-fixtures.mjs），后端侧另有防漂移测试比对同一份数据。
//  这里把每条后端真实响应喂给真实的 APIClient，断言客户端把它识别成什么。
//

import XCTest
@testable import Holo

final class AppleDeviceLinkContractTests: XCTestCase {
    private static let linkPath = "/v1/auth/apple/link-device"

    /// 只对绑定接口路径计数；设备会话预热等旁路请求一律 404，让会话管理器尽快进入冷却
    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        static var responder: ((URLRequest) -> (status: Int, body: Data))?
        static var linkRequests: [URLRequest] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard request.url?.path == linkPath else {
                respond(status: 404, body: Data(#"{"error":{"code":"NOT_FOUND","message":"not found"}}"#.utf8))
                return
            }
            Self.linkRequests.append(request)
            let (status, body) = Self.responder?(request) ?? (500, Data())
            respond(status: status, body: body)
        }

        private func respond(status: Int, body: Data) {
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func makeClient() -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return APIClient(urlSession: URLSession(configuration: configuration))
    }

    private func linkRequest(
        method: APIRequest.HTTPMethod = .post,
        generation: Int? = 7,
        source: AppleDeviceLinkSource = .newAuthorization,
        transportRetries: Bool = false
    ) -> APIRequest {
        var headers = ["X-Holo-Device-Id": "contract-test-device"]
        if let generation {
            headers["x-holo-link-generation"] = String(generation)
            headers["x-holo-link-source"] = source.rawValue
        }
        return APIRequest(
            baseURL: "https://contract.local",
            path: Self.linkPath,
            method: method,
            headers: headers,
            body: method == .post ? LinkBody(identityToken: "contract-identity-token") : nil,
            transportRetriesEnabled: transportRetries
        )
    }

    private struct LinkBody: Encodable {
        let identityToken: String
    }

    override func setUp() {
        super.setUp()
        StubURLProtocol.linkRequests = []
        StubURLProtocol.responder = nil
    }

    /// 夹具名 → 期望客户端识别结果（每个夹具都必须在表里，新增夹具不补 expectation 会让本测试失败）
    private func expectation(for name: String) -> String {
        switch name {
        case "linked_success": return "linked"
        case "unlinked_success": return "unlinked"
        case "identity_rejected_expired", "identity_rejected_audience", "identity_rejected_malformed": return "appleIdentityRejected"
        case "key_unavailable": return "appleIdentityUnavailable"
        case "link_stale": return "appleLinkStale(3)"
        case "device_session_required", "device_session_invalid": return "deviceSessionRejected"
        case "device_session_mismatch": return "httpError(403)"
        default: return "未登记的夹具：\(name)"
        }
    }

    func testEveryBackendResponseIsRecognizedAsIntended() async {
        let client = makeClient()
        for fixture in AppleDeviceLinkBackendFixtures.responses {
            StubURLProtocol.linkRequests = []
            StubURLProtocol.responder = { _ in (fixture.status, Data(fixture.body.utf8)) }
            let method: APIRequest.HTTPMethod = fixture.name == "unlinked_success" ? .delete : .post
            var actual = "未抛错也未产出结果"
            do {
                let response: AppleDeviceLinkResponse = try await client.send(linkRequest(method: method))
                actual = response.linked ? "linked" : "unlinked"
            } catch let error as APIError {
                switch error {
                case .appleIdentityRejected: actual = "appleIdentityRejected"
                case .appleIdentityUnavailable: actual = "appleIdentityUnavailable"
                case .appleLinkStale(let generation): actual = "appleLinkStale(\(generation.map(String.init) ?? "nil"))"
                case .deviceSessionRejected: actual = "deviceSessionRejected"
                case .httpError(let status, _): actual = "httpError(\(status))"
                default: actual = "其他 APIError：\(error)"
                }
            } catch {
                actual = "非 APIError：\(error)"
            }
            XCTAssertEqual(actual, expectation(for: fixture.name), "夹具 \(fixture.name)：\(fixture.body)")

            // 公钥服务不可用是临时故障：传输层不自动重试，一次失败只外发一次
            if fixture.name == "key_unavailable" {
                XCTAssertEqual(StubURLProtocol.linkRequests.count, 1)
            }
        }
    }

    func testStaleWithoutCurrentGenerationDoesNotCrash() async {
        // 旧后端或异常响应：code 在、字段缺——不得崩溃，也不得当成成功
        let client = makeClient()
        StubURLProtocol.responder = { _ in
            (409, Data(#"{"error":{"code":"APPLE_LINK_STALE","message":"superseded"}}"#.utf8))
        }
        do {
            let _: AppleDeviceLinkResponse = try await client.send(linkRequest())
            XCTFail("冲突响应不得解码为成功")
        } catch let error as APIError {
            guard case .appleLinkStale(let generation) = error else { return XCTFail("预期 appleLinkStale，实际 \(error)") }
            XCTAssertNil(generation)
        } catch {
            XCTFail("预期 APIError，实际 \(error)")
        }
    }

    func testSuccessResponseMissingLinkedFieldIsNotReportedAsLinked() async {
        let client = makeClient()
        StubURLProtocol.responder = { _ in (200, Data(#"{"ok":true}"#.utf8)) }
        do {
            let _: AppleDeviceLinkResponse = try await client.send(linkRequest())
            XCTFail("缺 linked 字段不得解码为绑定成功")
        } catch {
            // 解码失败即符合预期：协调器按未知错误退避，不会标记已绑定
        }
    }

    func testOldBackendErrorShapesKeepTheirExistingMapping() async {
        let client = makeClient()
        let cases: [(body: String, status: Int, expected: String)] = [
            (#"{"error":{"code":"STEP_IN_PROGRESS","message":"processing"}}"#, 409, "stepInProgress"),
            (#"{"error":{"code":"APP_ATTEST_REQUIRED","message":"attest"}}"#, 401, "httpError(401)"),
            (#"{"error":{"code":"UNKNOWN_CODE","message":"x"}}"#, 401, "httpError(401)"),
            // 现有 429 分支：带后端原因的额度错误抛带码的后端错误，不是通用限流（本批未改该分支）
            (#"{"error":{"code":"BUDGET_EXCEEDED","reason":"daily_limit","message":"x"}}"#, 429, "backendError(429,DAILY_RATE_LIMITED)"),
        ]
        for item in cases {
            StubURLProtocol.responder = { _ in (item.status, Data(item.body.utf8)) }
            var actual = ""
            do {
                let _: AppleDeviceLinkResponse = try await client.send(linkRequest())
                actual = "未抛错"
            } catch let error as APIError {
                switch error {
                case .stepInProgress: actual = "stepInProgress"
                case .httpError(let status, _): actual = "httpError(\(status))"
                case .rateLimited: actual = "rateLimited"
                case .backendError(let status, let code, _, _): actual = "backendError(\(status),\(code ?? "nil"))"
                default: actual = "其他：\(error)"
                }
            } catch {
                actual = "非 APIError"
            }
            XCTAssertEqual(actual, item.expected, item.body)
        }
    }

    func testLinkRequestsCarryGenerationAndSourceHeaders() async throws {
        // 请求头名与取值的跨端契约——后端真源：
        // HoloBackend/src/auth/appleDeviceLinkService.js（APPLE_LINK_SOURCE、APPLE_DEVICE_LINK_HEADERS）
        let client = makeClient()
        StubURLProtocol.responder = { _ in (200, Data(#"{"ok":true,"linked":true}"#.utf8)) }
        let _: AppleDeviceLinkResponse = try await client.send(linkRequest(generation: 12, source: .resume))
        let request = try XCTUnwrap(StubURLProtocol.linkRequests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-holo-link-generation"), "12")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-holo-link-source"), "resume")

        // 动作来源的原始值必须与后端枚举逐项一致（后端只认这些值，其余归 unknown）
        XCTAssertEqual(
            [AppleDeviceLinkSource.newAuthorization, .resume, .userRestore, .signOut, .credentialRevoked, .accountDeletion].map(\.rawValue),
            ["new_authorization", "resume", "user_restore", "sign_out", "credential_revoked", "account_deletion"]
        )
    }

    func testTransportRetriesCanBeDisabledPerRequest() async {
        let client = makeClient()
        StubURLProtocol.responder = { _ in (503, Data(#"{"error":{"code":"UPSTREAM_UNAVAILABLE","message":"x"}}"#.utf8)) }

        StubURLProtocol.linkRequests = []
        do {
            let _: AppleDeviceLinkResponse = try await client.send(linkRequest(transportRetries: false))
        } catch {}
        XCTAssertEqual(StubURLProtocol.linkRequests.count, 1, "关闭传输层重试：一次失败只外发一次")

        // 默认行为不变（回归保护）：首试 + 3 次自动重试，APIClient 的退避合计约 7 秒
        StubURLProtocol.linkRequests = []
        do {
            let _: AppleDeviceLinkResponse = try await client.send(linkRequest(transportRetries: true))
        } catch {}
        XCTAssertEqual(StubURLProtocol.linkRequests.count, 4, "默认行为不变：首试 + 3 次自动重试")
    }
}
