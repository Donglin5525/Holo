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

    private let sessionStore: HoloAuthSessionStoring
    private let credentialProvider: ASAuthorizationAppleIDProvider
    private let apiClient: APIClient
    private let baseURL: String
    private var hasLinkedCurrentSessionToBackend = false
    #if DEBUG || INTERNAL_DIAGNOSTICS
    private let internalAccessService: HoloInternalAccessService
    #endif

    #if DEBUG || INTERNAL_DIAGNOSTICS
    init(
        sessionStore: HoloAuthSessionStoring? = nil,
        credentialProvider: ASAuthorizationAppleIDProvider = ASAuthorizationAppleIDProvider(),
        internalAccessService: HoloInternalAccessService? = nil,
        apiClient: APIClient = .shared,
        baseURL: String = HoloBackendEnvironment.baseURL
    ) {
        self.sessionStore = sessionStore ?? KeychainHoloAuthSessionStore()
        self.credentialProvider = credentialProvider
        self.internalAccessService = internalAccessService ?? .shared
        self.apiClient = apiClient
        self.baseURL = baseURL
        loadStoredSession()
        observeCredentialRevocation()
    }
    #else
    init(
        sessionStore: HoloAuthSessionStoring? = nil,
        credentialProvider: ASAuthorizationAppleIDProvider = ASAuthorizationAppleIDProvider(),
        apiClient: APIClient = .shared,
        baseURL: String = HoloBackendEnvironment.baseURL
    ) {
        self.sessionStore = sessionStore ?? KeychainHoloAuthSessionStore()
        self.credentialProvider = credentialProvider
        self.apiClient = apiClient
        self.baseURL = baseURL
        loadStoredSession()
        observeCredentialRevocation()
    }
    #endif

    private func observeCredentialRevocation() {
        NotificationCenter.default.addObserver(
            forName: ASAuthorizationAppleIDProvider.credentialRevokedNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // 系统在 App 启动时，若本 App 名下没有任何 Apple 登录凭证也会发这条通知。
                // 本来就没登录的用户不该被判成「登录已失效」——没有会话就无事可撤。
                guard let self, self.session != nil else { return }
                authLogger.warning("Apple ID 凭证已被用户撤销")
                try? sessionStore.delete()
                #if DEBUG || INTERNAL_DIAGNOSTICS
                internalAccessService.clear()
                #endif
                session = nil
                status = .credentialRevoked
                errorMessage = String(localized: "Apple 登录已失效，请重新登录")
            }
        }
    }

    var isSignedIn: Bool {
        status == .signedIn && session != nil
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
                hasLinkedCurrentSessionToBackend = false
                if let token = authSession.identityToken, !token.isEmpty {
                    Task {
                        await linkDeviceToAppleAccount(identityToken: token)
                    }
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
        guard let session else {
            status = .signedOut
            return
        }

        do {
            let state = try await credentialState(forUserID: session.userIdentifier)
            switch state {
            case .authorized, .transferred:
                status = .signedIn
                errorMessage = nil
                if !hasLinkedCurrentSessionToBackend,
                   let token = session.identityToken, !token.isEmpty {
                    await linkDeviceToAppleAccount(identityToken: token)
                }
            case .revoked, .notFound:
                try? sessionStore.delete()
                #if DEBUG || INTERNAL_DIAGNOSTICS
                internalAccessService.clear()
                #endif
                self.session = nil
                status = .credentialRevoked
                errorMessage = String(localized: "Apple 登录已失效，请重新登录")
            @unknown default:
                status = .signedIn
            }
        } catch {
            authLogger.warning("Apple 凭证状态检查失败：\(error.localizedDescription)")
        }
    }

    func signOut() {
        do {
            try sessionStore.delete()
        } catch {
            errorMessage = String(localized: "退出登录失败：\(error.localizedDescription)")
            authLogger.error("删除 Apple 登录态失败：\(error.localizedDescription)")
            return
        }

        session = nil
        hasLinkedCurrentSessionToBackend = false
        #if DEBUG || INTERNAL_DIAGNOSTICS
        internalAccessService.clear()
        #endif
        status = .signedOut
        errorMessage = nil
        Task {
            await unlinkDeviceFromAppleAccount()
        }
    }

    /// 标记账号删除完成，将状态设为已注销。
    /// 删除前先尽力撤销 Sign in with Apple 凭证（App Store Guideline 5.1.1v）；
    /// 撤销失败不阻断本地数据删除——但必须发起调用。
    func markAccountDeleted() async {
        await unlinkDeviceFromAppleAccount()
        await revokeAppleCredential()

        if let error = tryDeleteSession() {
            authLogger.warning("删除登录态失败（不阻断删除）：\(error.localizedDescription)")
        }

        session = nil
        hasLinkedCurrentSessionToBackend = false
        #if DEBUG || INTERNAL_DIAGNOSTICS
        internalAccessService.clear()
        #endif
        status = .signedOut
        errorMessage = nil
    }

    /// 调后端 /v1/auth/apple/revoke 撤销 Apple 凭证（P02）。
    /// 后端凭登录时留存的 refresh token 调 Apple 撤销（identity token 不是有效撤销凭证）；
    /// 无留存 token 时返回 ok=false（历史账号），调用方继续删除流程。
    /// best-effort：网络/后端失败只记录警告，不抛错，由调用方继续清理本地数据。
    private func revokeAppleCredential() async {
        guard let identityToken = session?.identityToken, !identityToken.isEmpty else {
            authLogger.warning("撤销 Apple 凭证跳过：本地无 identity token（旧版本登录的用户，重新登录后可正常撤销）")
            return
        }
        do {
            let request = APIRequest(
                baseURL: baseURL,
                path: "/v1/auth/apple/revoke",
                method: .post,
                headers: [:],
                body: RevokeRequest(identityToken: identityToken)
            )
            let response: RevokeResponse = try await apiClient.send(request)
            if response.ok {
                authLogger.info("Apple 凭证撤销成功")
            } else {
                authLogger.warning("Apple 凭证撤销返回未确认 ok")
            }
        } catch {
            authLogger.warning("Apple 凭证撤销失败（不阻断删除）：\(error.localizedDescription)")
        }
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

    /// 将当前设备与已登录的 Apple ID 绑定到服务端，使同账号的 iPhone / iPad / Mac 共享 Plus 会员权益。
    func linkDeviceToAppleAccount(identityToken: String) async {
        guard !identityToken.isEmpty else { return }
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/auth/apple/link-device",
            method: .post,
            headers: ["X-Holo-Device-Id": HoloBackendDeviceIdentity.shared.deviceId],
            body: AppleDeviceLinkRequest(identityToken: identityToken)
        )
        do {
            let response: AppleDeviceLinkResponse = try await apiClient.send(request)
            if response.linked {
                hasLinkedCurrentSessionToBackend = true
                await HoloSubscriptionService.shared.refreshStatus()
            }
        } catch {
            authLogger.warning("Apple 账号绑定设备失败（不影响本地登录）：\(error.localizedDescription)")
        }
    }

    /// 退出或注销时解除当前设备的跨端权益绑定并刷新会员状态。
    func unlinkDeviceFromAppleAccount() async {
        hasLinkedCurrentSessionToBackend = false
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/auth/apple/link-device",
            method: .delete,
            headers: ["X-Holo-Device-Id": HoloBackendDeviceIdentity.shared.deviceId],
            body: nil
        )
        do {
            let _: AppleDeviceLinkResponse = try await apiClient.send(request)
        } catch {
            authLogger.warning("解除 Apple 设备绑定失败：\(error.localizedDescription)")
        }
        await HoloSubscriptionService.shared.refreshStatus()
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
}

private struct RegisterRevocationTokenRequest: Encodable {
    let identityToken: String
    let authorizationCode: String
}

private struct RevokeResponse: Decodable {
    let ok: Bool
}

private struct AppleDeviceLinkRequest: Encodable {
    let identityToken: String
}

struct AppleDeviceLinkResponse: Decodable, Equatable {
    let ok: Bool
    let linked: Bool
}
