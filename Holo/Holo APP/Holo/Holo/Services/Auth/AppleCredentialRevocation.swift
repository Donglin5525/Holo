//
//  AppleCredentialRevocation.swift
//  Holo
//
//  账号删除时撤销 Sign in with Apple 授权的结果与反馈（2026-12-22 P1-05）。
//  两个设置入口共用这一套结果与文案；AppleSignInAuthService 负责判定，这里只放类型、
//  系统授权弹窗与给用户看的文字。
//

import AuthenticationServices
import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

/// 撤销结果。只有 `.revoked` 是后端明确确认「Apple 授权已解除」。
enum AppleCredentialRevocationOutcome: Equatable {
    /// 后端确认撤销成功
    case revoked
    /// 本机本来就没有 Apple 登录态，没有授权需要撤销
    case notSignedInWithApple
    /// 未确认撤销，需要告诉用户并给出后续操作
    case unconfirmed(AppleRevocationUnconfirmedReason)

    /// 是否仍需要用户做点什么
    var needsUserAction: Bool {
        if case .unconfirmed = self { return true }
        return false
    }
}

enum AppleRevocationUnconfirmedReason: Equatable {
    /// 系统授权弹窗被取消
    case authorizationCancelled
    /// 重新授权时选了另一个 Apple 账户
    case differentAppleAccount
    /// 系统授权没有成功（非取消）
    case authorizationFailed
    /// 网络不通或超时
    case offlineOrTimeout
    /// 后端或 Apple 拒绝了请求
    case serverRejected
}

/// 重新授权拿到的一次性凭证：只用于本次撤销，不落盘。
struct AppleFreshCredential: Equatable {
    let userIdentifier: String
    let identityToken: String
    let authorizationCode: String
}

/// 一次 Apple 重新授权。可注入，测试用桩替换系统弹窗。
protocol AppleCredentialAuthorizer: Sendable {
    func authorize() async throws -> AppleFreshCredential
}

struct AppleCredentialAuthorizationCancelled: Error {}
struct AppleCredentialAuthorizationFailed: Error {}

/// 系统的「使用 Apple 账户继续」弹窗。只确认身份并取授权码，不申请姓名与邮箱，
/// 不建立登录态——它的唯一用途是给撤销请求换一份新鲜凭证。
nonisolated final class SystemAppleCredentialAuthorizer: NSObject, AppleCredentialAuthorizer, @unchecked Sendable {
    private var retainedController: ASAuthorizationController?
    private var continuation: CheckedContinuation<AppleFreshCredential, Error>?

    func authorize() async throws -> AppleFreshCredential {
        guard continuation == nil else { throw AppleCredentialAuthorizationFailed() }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let request = ASAuthorizationAppleIDProvider().createRequest()
            request.requestedScopes = []
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            retainedController = controller
            controller.performRequests()
        }
    }

    private func finish(_ result: Result<AppleFreshCredential, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        retainedController = nil
        continuation.resume(with: result)
    }
}

extension SystemAppleCredentialAuthorizer: ASAuthorizationControllerDelegate {
    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let identityToken = credential.identityToken,
              let authorizationCode = credential.authorizationCode
        else {
            finish(.failure(AppleCredentialAuthorizationFailed()))
            return
        }
        finish(.success(AppleFreshCredential(
            userIdentifier: credential.user,
            identityToken: String(decoding: identityToken, as: UTF8.self),
            authorizationCode: String(decoding: authorizationCode, as: UTF8.self)
        )))
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        if (error as? ASAuthorizationError)?.code == .canceled {
            finish(.failure(AppleCredentialAuthorizationCancelled()))
        } else {
            finish(.failure(AppleCredentialAuthorizationFailed()))
        }
    }
}

extension SystemAppleCredentialAuthorizer: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        #if canImport(UIKit)
        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        if let keyWindow { return keyWindow }
        #endif
        #if canImport(AppKit)
        if let window = NSApp?.keyWindow ?? NSApp?.windows.first { return window }
        #endif
        return ASPresentationAnchor()
    }
}

/// 删除账号后的反馈文案。本机删除、iCloud 同步、Apple 授权撤销三件事分开说。
enum AccountDeletionFeedback {
    static func message(
        deletedObjectCount: Int,
        revocation: AppleCredentialRevocationOutcome
    ) -> String {
        let localPart = String(localized: "已删除 \(deletedObjectCount) 条本机记录；iCloud 删除同步由系统继续处理。")
        switch revocation {
        case .notSignedInWithApple:
            return localPart
        case .revoked:
            return localPart + String(localized: "Apple 登录授权已撤销。")
        case .unconfirmed:
            return localPart + String(localized: "Apple 登录授权尚未确认撤销，可点下方按钮重试；也可以在系统「设置 › Apple 账户 › 登录方式与安全」里管理使用 Apple 账户登录的 App。")
        }
    }

    static var retryButtonTitle: String {
        String(localized: "重试撤销 Apple 登录授权")
    }
}
