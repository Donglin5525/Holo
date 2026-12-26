//
//  AppleCredentialRevocationTests.swift
//  HoloTests
//
//  账号删除时撤销 Sign in with Apple 授权（2026-12-22 P1-05）。
//  用假的网络层与假的系统授权弹窗验证：只有后端明确确认才算撤销成功；
//  未确认时本机登录态照常清掉、结果如实反馈、可重新授权后重试；不撤错账号。
//  不连接任何真实账号或服务器。
//

import AuthenticationServices
import XCTest
@testable import Holo

final class AppleCredentialRevocationTests: XCTestCase {
    private static let revokePath = "/v1/auth/apple/revoke"

    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        /// 第几个参数是本次删除流程里的第几笔撤销请求（从 1 起），用来编排「先拒后成」
        static var responder: ((URLRequest, Int) -> Result<(status: Int, body: Data), Error>)?
        static var revokeBodies: [[String: Any]] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard request.url?.path == AppleCredentialRevocationTests.revokePath else {
                respond(status: 404, body: Data(#"{"error":{"code":"NOT_FOUND","message":"not found"}}"#.utf8))
                return
            }
            Self.revokeBodies.append(Self.body(of: request))
            switch Self.responder?(request, Self.revokeBodies.count) ?? .success((200, Data(#"{"ok":true}"#.utf8))) {
            case .success(let (status, body)):
                respond(status: status, body: body)
            case .failure(let error):
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        /// URLSession 把请求体转成了输入流，这里读回 Data 再解析成 JSON
        private static func body(of request: URLRequest) -> [String: Any] {
            guard let stream = request.httpBodyStream else { return [:] }
            stream.open()
            defer { stream.close() }
            var data = Data()
            let bufferSize = 4096
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: bufferSize)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }

        private func respond(status: Int, body: Data) {
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private final class MemorySessionStore: HoloAuthSessionStoring {
        var stored: HoloAuthSession?
        func save(_ session: HoloAuthSession) throws { stored = session }
        func load() throws -> HoloAuthSession? { stored }
        func delete() throws { stored = nil }
    }

    private final class MemoryProgressStore: AppleDeviceLinkProgressStore {
        var progress = AppleDeviceLinkProgress()
        func load() -> AppleDeviceLinkProgress { progress }
        func save(_ progress: AppleDeviceLinkProgress) { self.progress = progress }
    }

    /// 假的系统授权弹窗：按预设返回凭证或抛错，并记下被调用次数
    private final class StubAuthorizer: AppleCredentialAuthorizer {
        var result: Result<AppleFreshCredential, Error>
        private(set) var calls = 0
        init(result: Result<AppleFreshCredential, Error>) { self.result = result }
        func authorize() async throws -> AppleFreshCredential {
            calls += 1
            return try result.get()
        }
    }

    private static let userIdentifier = "001234.abcdef.5678"
    private static let storedIdentityToken = "stored-identity-token"

    private func makeService(
        signedIn: Bool = true,
        authorizer: StubAuthorizer = StubAuthorizer(result: .success(AppleFreshCredential(
            userIdentifier: userIdentifier, identityToken: "fresh-identity-token", authorizationCode: "fresh-auth-code"))),
        responder: @escaping (URLRequest, Int) -> Result<(status: Int, body: Data), Error>
    ) -> AppleSignInAuthService {
        StubURLProtocol.responder = responder
        StubURLProtocol.revokeBodies = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let store = MemorySessionStore()
        if signedIn {
            store.stored = HoloAuthSession(
                userIdentifier: Self.userIdentifier, fullName: nil, email: nil,
                signedInAt: Date(timeIntervalSince1970: 1_700_000_000),
                identityToken: Self.storedIdentityToken)
        }
        return AppleSignInAuthService(
            sessionStore: store,
            credentialProvider: ASAuthorizationAppleIDProvider(),
            apiClient: APIClient(urlSession: URLSession(configuration: configuration)),
            baseURL: "https://holo.test",
            linkProgressStore: MemoryProgressStore(),
            credentialAuthorizer: authorizer
        )
    }

    private func okResponse() -> Result<(status: Int, body: Data), Error> {
        .success((200, Data(#"{"ok":true}"#.utf8)))
    }

    override func setUp() {
        super.setUp()
        StubURLProtocol.responder = nil
        StubURLProtocol.revokeBodies = []
    }

    // MARK: - 判定

    func testNotSignedInReportsNothingToRevokeAndSendsNothing() async {
        let authorizer = StubAuthorizer(result: .failure(AppleCredentialAuthorizationFailed()))
        let service = makeService(signedIn: false, authorizer: authorizer, responder: { _, _ in self.okResponse() })

        let outcome = await service.completeAccountDeletion()

        XCTAssertEqual(outcome, .notSignedInWithApple)
        XCTAssertEqual(StubURLProtocol.revokeBodies.count, 0)
        XCTAssertEqual(authorizer.calls, 0)
        XCTAssertFalse(service.isSignedIn)
    }

    func testBackendConfirmedIsRevokedAndClearsSignInState() async {
        let service = makeService(responder: { _, _ in self.okResponse() })
        XCTAssertTrue(service.isSignedIn)

        let outcome = await service.completeAccountDeletion()

        XCTAssertEqual(outcome, .revoked)
        XCTAssertEqual(StubURLProtocol.revokeBodies.count, 1)
        XCTAssertEqual(StubURLProtocol.revokeBodies.first?["identityToken"] as? String, Self.storedIdentityToken)
        XCTAssertNil(StubURLProtocol.revokeBodies.first?["authorizationCode"], "用留存凭证撤销时不带授权码")
        XCTAssertNil(service.session, "被删账号的登录态必须清掉")
        XCTAssertEqual(service.status, .signedOut)
        XCTAssertNil(service.pendingRevocationUserIdentifier)
    }

    func testStoredCredentialUnavailableLeadsToFreshAuthorizationThenRevoked() async {
        let authorizer = StubAuthorizer(result: .success(AppleFreshCredential(
            userIdentifier: Self.userIdentifier, identityToken: "fresh-identity-token", authorizationCode: "fresh-auth-code")))
        // 第一笔用留存身份：后端没有这个账号的留存凭证；重新授权后的第二笔带新授权码：成功
        let service = makeService(authorizer: authorizer) { _, call in call == 1 ? Self.noStoredCredential : self.okResponse() }

        let outcome = await service.completeAccountDeletion()

        XCTAssertEqual(outcome, .revoked)
        XCTAssertEqual(authorizer.calls, 1)
        XCTAssertEqual(StubURLProtocol.revokeBodies.count, 2)
        XCTAssertEqual(StubURLProtocol.revokeBodies.first?["identityToken"] as? String, Self.storedIdentityToken)
        XCTAssertNil(StubURLProtocol.revokeBodies.first?["authorizationCode"])
        XCTAssertEqual(StubURLProtocol.revokeBodies.last?["identityToken"] as? String, "fresh-identity-token")
        XCTAssertEqual(StubURLProtocol.revokeBodies.last?["authorizationCode"] as? String, "fresh-auth-code")
        XCTAssertNil(service.session)
        XCTAssertNil(service.pendingRevocationUserIdentifier)
    }

    func testExpiredStoredIdentityLeadsToFreshAuthorization() async {
        let authorizer = StubAuthorizer(result: .success(AppleFreshCredential(
            userIdentifier: Self.userIdentifier, identityToken: "fresh-identity-token", authorizationCode: "fresh-auth-code")))
        // 留存身份已过期被拒（401）：同一凭证不可重试，重新授权后成功
        let service = makeService(authorizer: authorizer) { _, call in call == 1 ? Self.identityRejected : self.okResponse() }

        let outcome = await service.completeAccountDeletion()

        XCTAssertEqual(outcome, .revoked)
        XCTAssertEqual(authorizer.calls, 1)
        XCTAssertEqual(StubURLProtocol.revokeBodies.count, 2)
    }

    func testOfflineOrTimeoutIsUnconfirmedButStillClearsSignInStateAndCanBeRetried() async {
        let authorizer = StubAuthorizer(result: .success(AppleFreshCredential(
            userIdentifier: Self.userIdentifier, identityToken: "fresh-identity-token", authorizationCode: "fresh-auth-code")))
        let service = makeService(authorizer: authorizer) { _, _ in
            .failure(URLError(.notConnectedToInternet))
        }
        let outcome = await service.completeAccountDeletion()
        XCTAssertEqual(outcome, .unconfirmed(.offlineOrTimeout))
        XCTAssertNil(service.session, "撤销未确认也不得留下被删账号的登录态")
        XCTAssertEqual(service.status, .signedOut)
        XCTAssertEqual(service.pendingRevocationUserIdentifier, Self.userIdentifier, "留给重试核对账号")
        XCTAssertEqual(authorizer.calls, 0, "网络问题不该弹系统授权")

        // 网络恢复后重试：登录态已清，走重新授权
        StubURLProtocol.responder = { _, _ in self.okResponse() }
        let retried = await service.retryAppleRevocationAfterDeletion()
        XCTAssertEqual(retried, .revoked)
        XCTAssertEqual(authorizer.calls, 1)
        XCTAssertNil(service.pendingRevocationUserIdentifier, "确认撤销后不再保留待办")
    }

    func testServerRejectionIsUnconfirmed() async {
        let service = makeService { _, _ in Self.revokeFailed }
        let outcome = await service.completeAccountDeletion()
        XCTAssertEqual(outcome, .unconfirmed(.serverRejected))
        XCTAssertNil(service.session)
    }

    func testLegacySessionWithoutIdentityTokenGoesStraightToFreshAuthorization() async {
        // 旧版本登录态没有 identityToken：没有留存身份可用，直接走系统授权，不能报「无需撤销」
        StubURLProtocol.responder = { _, _ in self.okResponse() }
        StubURLProtocol.revokeBodies = []
        let authorizer = StubAuthorizer(result: .success(AppleFreshCredential(
            userIdentifier: Self.userIdentifier, identityToken: "fresh-identity-token", authorizationCode: "fresh-auth-code")))
        let store = MemorySessionStore()
        store.stored = HoloAuthSession(
            userIdentifier: Self.userIdentifier, fullName: nil, email: nil,
            signedInAt: Date(timeIntervalSince1970: 1_700_000_000), identityToken: nil)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let service = AppleSignInAuthService(
            sessionStore: store,
            credentialProvider: ASAuthorizationAppleIDProvider(),
            apiClient: APIClient(urlSession: URLSession(configuration: configuration)),
            baseURL: "https://holo.test",
            linkProgressStore: MemoryProgressStore(),
            credentialAuthorizer: authorizer
        )

        let outcome = await service.completeAccountDeletion()

        XCTAssertEqual(outcome, .revoked)
        XCTAssertEqual(authorizer.calls, 1)
        XCTAssertEqual(StubURLProtocol.revokeBodies.count, 1)
        XCTAssertEqual(StubURLProtocol.revokeBodies.first?["authorizationCode"] as? String, "fresh-auth-code")
        XCTAssertNil(service.session)
    }

    // MARK: - 重新授权

    func testCancelledFreshAuthorizationIsReportedAsCancelled() async {
        let authorizer = StubAuthorizer(result: .failure(AppleCredentialAuthorizationCancelled()))
        let service = makeService(authorizer: authorizer) { _, _ in Self.noStoredCredential }

        let outcome = await service.completeAccountDeletion()
        XCTAssertEqual(outcome, .unconfirmed(.authorizationCancelled))
        XCTAssertEqual(StubURLProtocol.revokeBodies.count, 1)
    }

    func testFreshAuthorizationForAnotherAppleAccountIsNotSent() async {
        let authorizer = StubAuthorizer(result: .success(AppleFreshCredential(
            userIdentifier: "another-apple-user", identityToken: "other-identity", authorizationCode: "other-code")))
        let service = makeService(authorizer: authorizer) { _, _ in Self.noStoredCredential }

        let outcome = await service.completeAccountDeletion()
        XCTAssertEqual(outcome, .unconfirmed(.differentAppleAccount))
        XCTAssertEqual(StubURLProtocol.revokeBodies.count, 1, "换了账号就不该再发撤销请求")
        XCTAssertEqual(authorizer.calls, 1)
    }

    func testFreshCredentialRejectedAgainIsUnconfirmedNotRevoked() async {
        let authorizer = StubAuthorizer(result: .success(AppleFreshCredential(
            userIdentifier: Self.userIdentifier, identityToken: "fresh-identity-token", authorizationCode: "fresh-auth-code")))
        // 新鲜凭证也被拒：不是凭证新旧的问题，如实报未确认，不再反复弹授权
        let service = makeService(authorizer: authorizer) { _, call in call == 1 ? Self.noStoredCredential : Self.revokeFailed }

        let outcome = await service.completeAccountDeletion()

        XCTAssertEqual(outcome, .unconfirmed(.serverRejected))
        XCTAssertEqual(authorizer.calls, 1)
        XCTAssertEqual(StubURLProtocol.revokeBodies.count, 2)
        XCTAssertNil(service.session)
    }

    func testRetryWithoutPendingDeletionReportsNothingToRevoke() async {
        let authorizer = StubAuthorizer(result: .failure(AppleCredentialAuthorizationFailed()))
        let service = makeService(signedIn: false, authorizer: authorizer, responder: { _, _ in self.okResponse() })
        let outcome = await service.retryAppleRevocationAfterDeletion()
        XCTAssertEqual(outcome, .notSignedInWithApple)
        XCTAssertEqual(authorizer.calls, 0)
    }

    // MARK: - 反馈文案

    func testFeedbackSeparatesLocalDeletionICloudSyncAndAppleRevocation() {
        let local = AccountDeletionFeedback.message(deletedObjectCount: 42, revocation: .notSignedInWithApple)
        XCTAssertEqual(local, String(localized: "已删除 42 条本机记录；iCloud 删除同步由系统继续处理。"))

        let revoked = AccountDeletionFeedback.message(deletedObjectCount: 42, revocation: .revoked)
        XCTAssertTrue(revoked.hasPrefix(String(localized: "已删除 42 条本机记录；iCloud 删除同步由系统继续处理。")))
        XCTAssertTrue(revoked.contains(String(localized: "Apple 登录授权已撤销。")))

        for reason in [AppleRevocationUnconfirmedReason.authorizationCancelled, .differentAppleAccount,
                       .authorizationFailed, .offlineOrTimeout, .serverRejected] {
            let unconfirmed = AccountDeletionFeedback.message(deletedObjectCount: 42, revocation: .unconfirmed(reason))
            XCTAssertTrue(unconfirmed.contains("尚未确认撤销"), "未确认必须如实说，原因 \(reason)")
            XCTAssertTrue(unconfirmed.contains("重试"), "未确认必须给出后续操作，原因 \(reason)")
        }
        XCTAssertFalse(AccountDeletionFeedback.retryButtonTitle.isEmpty)
    }

    private static let noStoredCredential: Result<(status: Int, body: Data), Error> =
        .success((200, Data(#"{"ok":false,"reason":"REFRESH_TOKEN_UNAVAILABLE"}"#.utf8)))
    private static let identityRejected: Result<(status: Int, body: Data), Error> =
        .success((401, Data(#"{"error":{"code":"INVALID_APPLE_IDENTITY","message":"invalid"}}"#.utf8)))
    private static let revokeFailed: Result<(status: Int, body: Data), Error> =
        .success((502, Data(#"{"error":{"code":"APPLE_REVOKE_FAILED","message":"failed"}}"#.utf8)))
}
