//
//  AppleSignInAuthService.swift
//  Holo
//
//  使用 Sign in with Apple 管理 Holo 本地登录态。
//

import AuthenticationServices
import Combine
import Foundation
import OSLog

private let authLogger = Logger(subsystem: "com.holo.app", category: "AppleSignInAuthService")

enum HoloAuthStatus: Equatable {
    case signedOut
    case signedIn
    case credentialRevoked
}

@MainActor
protocol HoloAuthSessionStoring {
    func save(_ session: HoloAuthSession) throws
    func load() throws -> HoloAuthSession?
    func delete() throws
}

@MainActor
struct KeychainHoloAuthSessionStore: HoloAuthSessionStoring {
    func save(_ session: HoloAuthSession) throws {
        try KeychainService.shared.saveAppleAuthSession(session)
    }

    func load() throws -> HoloAuthSession? {
        try KeychainService.shared.loadAppleAuthSession()
    }

    func delete() throws {
        try KeychainService.shared.deleteAppleAuthSession()
    }
}

@MainActor
final class AppleSignInAuthService: ObservableObject {
    static let shared = AppleSignInAuthService()

    @Published private(set) var status: HoloAuthStatus = .signedOut
    @Published private(set) var session: HoloAuthSession?
    @Published private(set) var isSigningIn = false
    @Published var errorMessage: String?
    /// 跨设备会员同步状态（B1，2026-12-19）：本机已登录但绑定未同步时，供恢复权益入口决定是否提示
    @Published private(set) var crossDeviceLinkState: AppleDeviceLinkState = .idle

    private let sessionStore: HoloAuthSessionStoring
    private let credentialProvider: ASAuthorizationAppleIDProvider
    private let apiClient: APIClient
    private let baseURL: String
    private let linkCoordinator: AppleDeviceLinkCoordinator
    /// 账号删除时重新走一次 Apple 授权（换取撤销用的新鲜凭证）；可注入，测试用桩
    private let credentialAuthorizer: AppleCredentialAuthorizer
    #if DEBUG || INTERNAL_DIAGNOSTICS
    private let internalAccessService: HoloInternalAccessService
    #endif

    #if DEBUG || INTERNAL_DIAGNOSTICS
    init(
        sessionStore: HoloAuthSessionStoring? = nil,
        credentialProvider: ASAuthorizationAppleIDProvider = ASAuthorizationAppleIDProvider(),
        internalAccessService: HoloInternalAccessService? = nil,
        apiClient: APIClient = .shared,
        baseURL: String = HoloBackendEnvironment.baseURL,
        linkProgressStore: AppleDeviceLinkProgressStore = UserDefaultsAppleDeviceLinkProgressStore(),
        credentialAuthorizer: AppleCredentialAuthorizer = SystemAppleCredentialAuthorizer()
    ) {
        self.sessionStore = sessionStore ?? KeychainHoloAuthSessionStore()
        self.credentialProvider = credentialProvider
        self.credentialAuthorizer = credentialAuthorizer
        self.internalAccessService = internalAccessService ?? .shared
        self.apiClient = apiClient
        self.baseURL = baseURL
        self.linkCoordinator = Self.makeLinkCoordinator(apiClient: apiClient, baseURL: baseURL, progressStore: linkProgressStore)
        loadStoredSession()
        observeCredentialRevocation()
        observeLinkState()
    }
    #else
    init(
        sessionStore: HoloAuthSessionStoring? = nil,
        credentialProvider: ASAuthorizationAppleIDProvider = ASAuthorizationAppleIDProvider(),
        apiClient: APIClient = .shared,
        baseURL: String = HoloBackendEnvironment.baseURL,
        linkProgressStore: AppleDeviceLinkProgressStore = UserDefaultsAppleDeviceLinkProgressStore(),
        credentialAuthorizer: AppleCredentialAuthorizer = SystemAppleCredentialAuthorizer()
    ) {
        self.sessionStore = sessionStore ?? KeychainHoloAuthSessionStore()
        self.credentialProvider = credentialProvider
        self.credentialAuthorizer = credentialAuthorizer
        self.apiClient = apiClient
        self.baseURL = baseURL
        self.linkCoordinator = Self.makeLinkCoordinator(apiClient: apiClient, baseURL: baseURL, progressStore: linkProgressStore)
        loadStoredSession()
        observeCredentialRevocation()
        observeLinkState()
    }
    #endif

    /// 设备绑定状态机：网络发送、落盘、权益回调在这里接好，登录服务只负责调用入口。
    /// 发送闭包只捕获构造参数，不捕获 self（init 期间 self 尚未完成初始化）。
    private static func makeLinkCoordinator(
        apiClient: APIClient,
        baseURL: String,
        progressStore: AppleDeviceLinkProgressStore
    ) -> AppleDeviceLinkCoordinator {
        AppleDeviceLinkCoordinator(
            send: { operation, generation in
                try await sendLinkOperation(operation, generation: generation, apiClient: apiClient, baseURL: baseURL)
            },
            store: progressStore,
            // 绑定 / 解绑确认后只重取权益状态，不再写绑定
            onLinked: { await HoloSubscriptionService.shared.refreshStatus() },
            onUnlinked: { await HoloSubscriptionService.shared.refreshStatus() }
        )
    }

    private func observeLinkState() {
        crossDeviceLinkState = linkCoordinator.state
        linkCoordinator.onStateChange = { [weak self] state in
            self?.crossDeviceLinkState = state
        }
    }

    private func observeCredentialRevocation() {
        NotificationCenter.default.addObserver(
            forName: ASAuthorizationAppleIDProvider.credentialRevokedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // 系统在 App 启动时，若本 App 名下没有任何 Apple 登录凭证也会发这条通知。
                // 本来就没登录的用户不该被判成「登录已失效」——没有会话就无事可撤。
                guard let self, self.session != nil else { return }
                authLogger.warning("Apple ID 凭证已被用户撤销")
                await self.handleCredentialNoLongerValid()
            }
        }
    }

    var isSignedIn: Bool {
        status == .signedIn && session != nil
    }

    /// 绑定状态和账号代次一并比较，防止 A → B → C 时旧网络回调写入新账号。
    var membershipContext: AppleMembershipContext {
        AppleMembershipContext(epoch: linkCoordinator.sessionEpoch,
            generation: linkCoordinator.sharingGeneration(for: isSignedIn ? session?.identityToken : nil))
    }

    func restoreDeviceLink() async {
        if let token = session?.identityToken, !token.isEmpty, isSignedIn {
            if membershipContext.generation == 0 { await linkCoordinator.userRestore(identityToken: token) }
        } else {
            linkCoordinator.retryPendingUnlink()
        }
        await linkCoordinator.drainQueue()
    }

    var statusText: String {
        switch status {
        case .signedOut:
            return String(localized: "本机模式")
        case .signedIn:
            return String(localized: "已通过 Apple 登录")
        case .credentialRevoked:
            return String(localized: "Apple 登录已失效，请重新登录")
        }
    }

    func configureSignInRequest(_ request: ASAuthorizationAppleIDRequest) {
        request.requestedScopes = [.fullName, .email]
    }

    func handleSignInCompletion(_ result: Result<ASAuthorization, Error>) {
        isSigningIn = true
        defer { isSigningIn = false }

        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                errorMessage = String(localized: "Apple 登录返回了无法识别的凭证")
                return
            }

            // 切换账号：本机登录着 A，现在登录 B。必须先解绑 A 再绑定 B——
            // 否则 B 的绑定一旦失败，设备仍挂在 A 名下，B 会继承 A 的共享会员
            let previousUserID = session?.userIdentifier
            let isAccountSwitch = previousUserID != nil && previousUserID != credential.user

            let authSession = HoloAuthSession(
                userIdentifier: credential.user,
                fullName: Self.fullNameString(from: credential.fullName),
                email: credential.email,
                signedInAt: Date(),
                identityToken: Self.identityTokenString(from: credential.identityToken)
            )

            do {
                try sessionStore.save(authSession)
                session = authSession
                status = .signedIn
                errorMessage = nil
                // 同一主线程轮次内先作废旧代次并入队，网络写入由协调器串行执行。
                // 不在登录回调中跨 await 再提交，避免迟到的 B 覆盖 C。
                if isAccountSwitch { linkCoordinator.signOut() }
                if let token = authSession.identityToken, !token.isEmpty {
                    linkCoordinator.newAuthorization(identityToken: token)
                } else if !isAccountSwitch {
                    linkCoordinator.signOut()
                }
                if isAccountSwitch || previousUserID == nil {
                    HoloSubscriptionService.shared.isolateSharedEntitlementOnAccountChange()
                }
                #if DEBUG || INTERNAL_DIAGNOSTICS
                Task {
                    await internalAccessService.establishSession(
                        identityToken: credential.identityToken,
                        authorizationCode: credential.authorizationCode
                    )
                }
                #endif
                // P02（2026-10-04 体检）：把授权码报给后端换 refresh token 加密留存——
                // Apple 撤销接口只认 refresh token，删除账号时的真正撤销依赖它。
                // best-effort：失败只记日志，不影响登录。
                if let identityToken = credential.identityToken,
                   let authorizationCode = credential.authorizationCode {
                    let identityTokenString = Self.identityTokenString(from: identityToken)
                    let codeString = Self.authorizationCodeString(from: authorizationCode)
                    if let identityTokenString, let codeString {
                        Task {
                            await registerRevocationToken(
                                identityToken: identityTokenString,
                                authorizationCode: codeString
                            )
                        }
                    }
                }
            } catch {
                errorMessage = String(localized: "保存登录状态失败：\(error.localizedDescription)")
                authLogger.error("保存 Apple 登录态失败：\(error.localizedDescription)")
            }

        case .failure(let error):
            if let authorizationError = error as? ASAuthorizationError,
               authorizationError.code == .canceled {
                errorMessage = nil
            } else {
                errorMessage = String(localized: "Apple 登录失败：\(error.localizedDescription)")
                authLogger.error("Apple 登录失败：\(error.localizedDescription)")
            }
        }
    }

    func refreshCredentialState() async {
        // 先补发因临时故障搁置的解绑（与登录态无关：离线时退出，联网后服务端绑定必须解掉）
        linkCoordinator.resumePendingWrites()
        guard let session else {
            status = .signedOut
            return
        }

        do {
            let epoch = linkCoordinator.sessionEpoch
            let state = try await credentialState(forUserID: session.userIdentifier)
            guard epoch == linkCoordinator.sessionEpoch, self.session == session else { return }
            switch state {
            case .authorized, .transferred:
                status = .signedIn
                errorMessage = nil
                // 恢复路径不再无条件重提保存的凭证：已绑定 / 被拒 / 本地已过期 / 未到重试时间
                // 都由绑定状态机按落盘进度判定，避免每次冷启动、回前台都提交一张失效凭证
                if let token = session.identityToken, !token.isEmpty {
                    await linkCoordinator.resume(identityToken: token)
                }
            case .revoked, .notFound:
                await handleCredentialNoLongerValid()
            @unknown default:
                status = .signedIn
            }
        } catch {
            authLogger.warning("Apple 凭证状态检查失败：\(error.localizedDescription)")
        }
    }

    /// 凭证在 Apple 侧已失效（撤销 / 查不到）：清本地登录态、解绑本机、隔离共享权益。
    func signOut() {
        do {
            try sessionStore.delete()
        } catch {
            errorMessage = String(localized: "退出登录失败：\(error.localizedDescription)")
            authLogger.error("删除 Apple 登录态失败：\(error.localizedDescription)")
            return
        }

        session = nil
        status = .signedOut
        errorMessage = nil
        linkCoordinator.signOut()
        HoloSubscriptionService.shared.isolateSharedEntitlementOnAccountChange()
    }

    private func handleCredentialNoLongerValid() async {
        try? sessionStore.delete()
        #if DEBUG || INTERNAL_DIAGNOSTICS
        internalAccessService.clear()
        #endif
        session = nil
        status = .credentialRevoked
        errorMessage = String(localized: "Apple 登录已失效，请重新登录")
        linkCoordinator.credentialRevoked()
        HoloSubscriptionService.shared.isolateSharedEntitlementOnAccountChange()
        await linkCoordinator.drainQueue()
    }

    // MARK: - 账号删除：撤销 Apple 登录授权（P1-05）

    /// 待撤销账号的 Apple 用户标识：只在内存里留到 App 下次启动，供「重试撤销」核对
    /// 重新授权的是不是同一个账号。它不是凭证，不能用它调任何接口。
    private(set) var pendingRevocationUserIdentifier: String?

    /// 删除账号的最后一步：先撤销 Apple 登录授权，再清登录态，返回撤销结果供界面分别反馈。
    /// 撤销未确认不阻断清除登录态——本机数据与登录态照常清掉。
    @discardableResult
    func completeAccountDeletion() async -> AppleCredentialRevocationOutcome {
        // 撤销要用登录时保存的凭证，先取出；整个过程中登录代次不能变
        let epoch = linkCoordinator.sessionEpoch
        let userIdentifier = session?.userIdentifier
        let identityToken = session?.identityToken

        var outcome = AppleCredentialRevocationOutcome.notSignedInWithApple
        if let userIdentifier {
            pendingRevocationUserIdentifier = userIdentifier
            if let identityToken, !identityToken.isEmpty {
                switch await requestRevocation(identityToken: identityToken, authorizationCode: nil) {
                case .confirmed:
                    outcome = .revoked
                case .needsFreshAuthorization:
                    if linkCoordinator.sessionEpoch != epoch {
                        // 等待期间账号变了：不再对新账号发起授权
                        outcome = .unconfirmed(.authorizationCancelled)
                    } else {
                        outcome = await revokeWithFreshAuthorization(userIdentifier: userIdentifier)
                    }
                case .failed(let reason):
                    outcome = .unconfirmed(reason)
                }
            } else {
                // 旧版本登录态没有留存身份凭证：直接走重新授权
                outcome = await revokeWithFreshAuthorization(userIdentifier: userIdentifier)
            }
        }

        await clearDeletedAccountState(epochBeforeDeletion: epoch)
        if !outcome.needsUserAction { pendingRevocationUserIdentifier = nil }
        return outcome
    }

    /// 删除后重试撤销：登录态已清，只能重新走一次系统授权拿新鲜凭证。
    @discardableResult
    func retryAppleRevocationAfterDeletion() async -> AppleCredentialRevocationOutcome {
        guard let userIdentifier = pendingRevocationUserIdentifier else {
            return .notSignedInWithApple
        }
        let outcome = await revokeWithFreshAuthorization(userIdentifier: userIdentifier)
        if !outcome.needsUserAction { pendingRevocationUserIdentifier = nil }
        return outcome
    }

    private enum RevocationRequestResult {
        case confirmed
        /// 留存的身份凭证过期，或后端没有这个账号的留存凭证：需要一份新鲜授权再试
        case needsFreshAuthorization
        case failed(AppleRevocationUnconfirmedReason)
    }

    /// 调后端 /v1/auth/apple/revoke。只有后端回 ok=true 才算确认撤销；
    /// 401 与 REFRESH_TOKEN_UNAVAILABLE 说明需要重新授权，其余按未确认处理。
    private func requestRevocation(identityToken: String, authorizationCode: String?) async -> RevocationRequestResult {
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/auth/apple/revoke",
            method: .post,
            headers: [:],
            body: RevokeRequest(identityToken: identityToken, authorizationCode: authorizationCode),
            timeoutInterval: Self.revocationTimeout,
            transportRetriesEnabled: false
        )
        do {
            let response: RevokeResponse = try await apiClient.send(request)
            if response.ok { return .confirmed }
            if response.reason == "REFRESH_TOKEN_UNAVAILABLE" { return .needsFreshAuthorization }
            authLogger.warning("Apple 凭证撤销返回未确认 ok：\(response.reason ?? "-", privacy: .public)")
            return .failed(.serverRejected)
        } catch APIError.appleIdentityRejected {
            // 身份凭证过期：同一凭证不可重试，重新授权后再来
            return .needsFreshAuthorization
        } catch let error as APIError {
            switch error {
            case .backendError(let statusCode, let code, _, _):
                if statusCode == 401 || code == "INVALID_APPLE_IDENTITY" { return .needsFreshAuthorization }
                authLogger.warning("Apple 凭证撤销失败：\(statusCode, privacy: .public)")
                return .failed(.serverRejected)
            case .timeout, .networkUnavailable, .appleIdentityUnavailable:
                return .failed(.offlineOrTimeout)
            default:
                authLogger.warning("Apple 凭证撤销失败：\(error.errorDescription ?? "", privacy: .public)")
                return .failed(.serverRejected)
            }
        } catch is CancellationError {
            return .failed(.offlineOrTimeout)
        } catch {
            authLogger.warning("Apple 凭证撤销失败：\(error.localizedDescription, privacy: .public)")
            return .failed(.serverRejected)
        }
    }

    /// 重新走一次系统授权拿新鲜凭证再撤销。授权必须还是同一个 Apple 账号——
    /// 换了一个账号时不发请求，避免撤错人。
    private func revokeWithFreshAuthorization(userIdentifier: String) async -> AppleCredentialRevocationOutcome {
        let credential: AppleFreshCredential
        do {
            credential = try await credentialAuthorizer.authorize()
        } catch is AppleCredentialAuthorizationCancelled {
            return .unconfirmed(.authorizationCancelled)
        } catch {
            return .unconfirmed(.authorizationFailed)
        }
        guard credential.userIdentifier == userIdentifier else {
            return .unconfirmed(.differentAppleAccount)
        }
        switch await requestRevocation(
            identityToken: credential.identityToken,
            authorizationCode: credential.authorizationCode
        ) {
        case .confirmed:
            authLogger.info("Apple 凭证撤销成功（重新授权后）")
            return .revoked
        case .needsFreshAuthorization, .failed:
            // 新鲜凭证都被拒：不是凭证新旧的问题，交给用户稍后重试或手动处理
            return .unconfirmed(.serverRejected)
        }
    }

    /// 撤销请求的单次总时限：删除账号是用户在等的操作，到点就按未确认反馈，不无限等
    private static let revocationTimeout: TimeInterval = 15

    /// 清除被删账号的登录态。`accountDeleted()` 会递增登录代次，所以以它之后的代次为准：
    /// 期间又发生登录 / 切换账号时不动新账号的状态。
    private func clearDeletedAccountState(epochBeforeDeletion: Int) async {
        let coordinator = linkCoordinator
        guard coordinator.sessionEpoch == epochBeforeDeletion else { return }
        coordinator.accountDeleted()
        let epoch = coordinator.sessionEpoch
        HoloSubscriptionService.shared.isolateSharedEntitlementOnAccountChange()
        await coordinator.drainQueue()

        guard coordinator.sessionEpoch == epoch else { return }
        if let error = tryDeleteSession() {
            authLogger.warning("删除登录态失败（不阻断删除）：\(error.localizedDescription)")
        }

        session = nil
        #if DEBUG || INTERNAL_DIAGNOSTICS
        internalAccessService.clear()
        #endif
        status = .signedOut
        errorMessage = nil
    }

    /// 登录时把授权码上报后端换取 refresh token 留存（P02 撤销链路的凭证来源）。
    /// best-effort：网络/后端失败只记录警告；历史账号无留存 token 时删除流程
    /// 会收到 REFRESH_TOKEN_UNAVAILABLE 并给出官方指引，不在登录期重试。
    private func registerRevocationToken(identityToken: String, authorizationCode: String) async {
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/auth/apple/register-revocation-token",
            method: .post,
            headers: [:],
            body: RegisterRevocationTokenRequest(identityToken: identityToken, authorizationCode: authorizationCode)
        )
        do {
            let response: RevokeResponse = try await apiClient.send(request)
            if response.ok {
                authLogger.info("Apple 撤销凭证已登记")
            } else {
                authLogger.warning("Apple 撤销凭证登记返回未确认 ok")
            }
        } catch {
            authLogger.warning("Apple 撤销凭证登记失败（不影响登录）：\(error.localizedDescription)")
        }
    }

    // MARK: - 设备绑定的网络发送（B1）

    private static let deviceLinkPath = "/v1/auth/apple/link-device"
    /// 绑定族请求超时：短于默认 60s。写操作串行执行，一次卡死会把后面的切换账号拖慢
    private static let deviceLinkTimeout: TimeInterval = 15

    /// 发送一次绑定 / 解绑。关闭传输层自动重试：失败后的退避由绑定状态机按 1 / 5 / 30 分钟掌握。
    /// 写入代次与动作来源走请求头；旧后端忽略这两个头，行为不变。
    private static func sendLinkOperation(
        _ operation: AppleDeviceLinkCoordinator.Operation,
        generation: Int,
        apiClient: APIClient,
        baseURL: String
    ) async throws {
        var headers = [
            "X-Holo-Device-Id": HoloBackendDeviceIdentity.shared.deviceId,
            "x-holo-link-generation": String(generation),
            "x-holo-link-source": operation.source.rawValue,
        ]
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        if let appVersion, !appVersion.isEmpty {
            headers["x-holo-app-version"] = appVersion
        }

        switch operation {
        case .link(let identityToken, _):
            let request = APIRequest(
                baseURL: baseURL,
                path: deviceLinkPath,
                method: .post,
                headers: headers,
                body: AppleDeviceLinkRequest(identityToken: identityToken),
                timeoutInterval: deviceLinkTimeout,
                transportRetriesEnabled: false
            )
            let response: AppleDeviceLinkResponse = try await apiClient.send(request)
            // 未收到服务端明确确认不算绑定成功
            guard response.linked else {
                throw APIError.serverError(String(localized: "设备绑定未获服务端确认"))
            }
        case .unlink:
            let request = APIRequest(
                baseURL: baseURL,
                path: deviceLinkPath,
                method: .delete,
                headers: headers,
                body: nil,
                timeoutInterval: deviceLinkTimeout,
                transportRetriesEnabled: false
            )
            let _: AppleDeviceLinkResponse = try await apiClient.send(request)
        }
    }

    private func tryDeleteSession() -> Error? {
        do {
            try sessionStore.delete()
            return nil
        } catch {
            return error
        }
    }

    private func loadStoredSession() {
        do {
            session = try sessionStore.load()
            status = session == nil ? .signedOut : .signedIn
        } catch {
            session = nil
            status = .signedOut
            errorMessage = String(localized: "读取登录状态失败：\(error.localizedDescription)")
            authLogger.error("读取 Apple 登录态失败：\(error.localizedDescription)")
        }
    }

    private func credentialState(forUserID userID: String) async throws -> ASAuthorizationAppleIDProvider.CredentialState {
        try await withCheckedThrowingContinuation { continuation in
            credentialProvider.getCredentialState(forUserID: userID) { state, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: state)
                }
            }
        }
    }

    private static func fullNameString(from components: PersonNameComponents?) -> String? {
        guard let components else { return nil }
        let formatter = PersonNameComponentsFormatter()
        formatter.style = .default
        let name = formatter.string(from: components).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Apple identity token 是 JWT 字符串（UTF-8），从登录返回的 Data 解出供后续撤销使用。
    private static func identityTokenString(from data: Data?) -> String? {
        guard let data, let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { return nil }
        return token
    }

    /// Apple authorizationCode 是一次性的 JWT 字符串（UTF-8），从登录返回的 Data 解出，
    /// 供后端换取撤销用 refresh token（P02）。
    private static func authorizationCodeString(from data: Data?) -> String? {
        guard let data, let code = String(data: data, encoding: .utf8),
              !code.isEmpty else { return nil }
        return code
    }
}

// MARK: - 撤销 Apple 凭证 DTO

private struct RevokeRequest: Encodable {
    let identityToken: String
    /// 重新授权拿到的一次性授权码：后端据此换取并撤销凭证。不带时只用登录时留存的凭证
    let authorizationCode: String?

    init(identityToken: String, authorizationCode: String?) {
        self.identityToken = identityToken
        self.authorizationCode = authorizationCode
    }

    private enum CodingKeys: String, CodingKey { case identityToken, authorizationCode }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(identityToken, forKey: .identityToken)
        if let authorizationCode { try container.encode(authorizationCode, forKey: .authorizationCode) }
    }
}

private struct RegisterRevocationTokenRequest: Encodable {
    let identityToken: String
    let authorizationCode: String
}

private struct RevokeResponse: Decodable {
    let ok: Bool
    /// ok=false 时的受控原因（如 REFRESH_TOKEN_UNAVAILABLE）；成功时没有
    let reason: String?
}

private struct AppleDeviceLinkRequest: Encodable {
    let identityToken: String
}

struct AppleDeviceLinkResponse: Decodable, Equatable {
    let ok: Bool
    let linked: Bool
}
