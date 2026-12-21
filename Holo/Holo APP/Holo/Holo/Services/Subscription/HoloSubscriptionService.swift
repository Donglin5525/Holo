//
//  HoloSubscriptionService.swift
//  Holo
//
//  StoreKit 购买、恢复购买与服务端会员状态同步。
//

import Combine
import Foundation
import OSLog
import StoreKit

/// 绑定确认前代次为 0，旧账号的网络响应不能跨过退出或换号。
struct AppleMembershipContext: Equatable {
    let epoch: Int
    let generation: Int

    func acceptsPlus(origin: String?, verifiedLocal: Bool) -> Bool {
        switch origin {
        case "direct": return true
        case "shared": return generation > 0
        default: return verifiedLocal || generation > 0
        }
    }
}

@MainActor
final class HoloSubscriptionService: ObservableObject {
    static let shared = HoloSubscriptionService(entitlementState: .shared)

    @Published private(set) var products: [Product] = []
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoring = false

    private let entitlementState: HoloEntitlementState
    private let baseURL: String
    private let session: URLSession
    private let deviceIdProvider: () -> String
    /// 本机是否有可证明的 Plus 直购凭证；默认读 StoreKit 有效交易，测试可注入
    private let localPurchaseProof: () async -> Bool
    private var updatesTask: Task<Void, Never>?

    init(
        entitlementState: HoloEntitlementState,
        baseURL: String = HoloBackendEnvironment.baseURL,
        session: URLSession = .shared,
        deviceIdProvider: @escaping () -> String = { HoloBackendDeviceIdentity.shared.deviceId },
        localPurchaseProof: (() async -> Bool)? = nil
    ) {
        self.entitlementState = entitlementState
        self.baseURL = baseURL
        self.session = session
        self.deviceIdProvider = deviceIdProvider
        self.localPurchaseProof = localPurchaseProof ?? Self.hasVerifiedPlusTransaction
        startListeningForTransactions()
    }

    deinit {
        updatesTask?.cancel()
    }

    /// 切换 / 退出 Apple 账号时调用：立即隔离共享来源的会员权益（B1，2026-12-19）。
    /// - 本机有可证明的直购凭证：保留，直购不随 Apple 登录状态变化。
    /// - 没有：当前的 Plus 只可能来自与上一账号共享，先降为免费并清快照，
    ///   再由前台链路重取服务端状态对账；对账前不展示未确认的共享权益。
    func isolateSharedEntitlementOnAccountChange() {
        #if DEBUG
        // 截图摆拍 / Plus 验收通道下权益由本地置为 Plus，不参与账号隔离
        if HoloAppStoreScreenshotSeeder.isRequested
            || ProcessInfo.processInfo.environment["HOLO_DEBUG_PLUS"] == "1" {
            return
        }
        #endif
        guard entitlementState.isPlusActive, entitlementState.source == .backend else { return }
        guard !entitlementState.hasDirectPurchase else { return }
        entitlementState.isolateBackendPlusForAccountChange()
        HoloWidgetSnapshotService.shared.refreshEntitlementSnapshot(isPlusActive: false, source: "backend")
        // 旧版缓存不区分来源，先撤回共享快照，再用本机验签凭证恢复直购。
        let context = AppleSignInAuthService.shared.membershipContext
        Task { @MainActor in
            guard await localPurchaseProof(), context == AppleSignInAuthService.shared.membershipContext,
                  !entitlementState.isPlusActive, entitlementState.source == .backend else { return }
            entitlementState.restoreVerifiedLocalPurchase()
            HoloWidgetSnapshotService.shared.refreshEntitlementSnapshot(isPlusActive: true, source: "backend")
        }
    }

    private static func hasVerifiedPlusTransaction() async -> Bool {
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            #if DEBUG
            if isXcodeTransaction(transaction) { continue }
            #endif
            if HoloSubscriptionProduct(rawValue: transaction.productID) != nil { return true }
        }
        return false
    }

    func refreshStatus() async {
        #if DEBUG
        // 截图摆拍 / Plus 功能验收通道（HOLO_DEBUG_PLUS）下权益由本地置为 Plus，
        // 不与服务端同步，避免后端 free 态覆盖摆拍状态（踩坑记录：plus-badge-squash 案）
        if HoloAppStoreScreenshotSeeder.isRequested
            || ProcessInfo.processInfo.environment["HOLO_DEBUG_PLUS"] == "1" {
            entitlementState.markStatusAttemptFinished()
            return
        }
        #endif
        entitlementState.setRefreshing(true)
        let context = AppleSignInAuthService.shared.membershipContext
        // 一次刷新到此为止：成败都算「已落定」，冷启动空窗期等待的门禁据此放行
        defer {
            entitlementState.setRefreshing(false)
            entitlementState.markStatusAttemptFinished()
        }

        do {
            var (status, origin) = try await fetchStatus()
            guard context == AppleSignInAuthService.shared.membershipContext else { return }
            // 权益自愈（2026-11-24）：服务端权益只在购买 / 恢复购买 / Transaction.updates 推送
            // 时更新，订阅到期到新交易回传之间会落后于 Apple 侧事实（判免费）——这个「免费」
            // 还会落盘成快照，之后每次冷启动都先把会员当免费版（东林实报：已开通 Plus 却
            // 处处弹付费墙）。本机 Apple 签发的有效凭证才是事实源：两边不一致就先把凭证
            // 回传再重取，把空档挡在用户看不见的地方。
            if !status.isPlusActive, await syncCurrentEntitlements() {
                guard context == AppleSignInAuthService.shared.membershipContext else { return }
                (status, origin) = try await fetchStatus()
                Self.logger.notice("权益自愈：服务端判免费但本机有有效凭证，已回传并重取，plus=\(status.isPlusActive ? 1 : 0)")
            }
            var verifiedLocal = false
            if status.isPlusActive, status.source != "acceptance" {
                if origin == nil { verifiedLocal = await localPurchaseProof() }
                guard context.acceptsPlus(origin: origin, verifiedLocal: verifiedLocal) else { return }
            }
            guard context == AppleSignInAuthService.shared.membershipContext else { return }
            entitlementState.apply(status: status, directPurchase: origin == "direct" || verifiedLocal, sharingGeneration: context.generation)
            HoloServerFeatureFlags.apply(status.featureFlags)
            HoloWidgetSnapshotService.shared.refreshEntitlementSnapshot(
                isPlusActive: status.isPlusActive,
                source: status.source ?? "backend"
            )
        } catch {
            guard context == AppleSignInAuthService.shared.membershipContext else { return }
            let message = (error as? URLError)?.code == .badServerResponse
                ? String(localized: "会员服务尚未接通，当前按免费版展示")
                : String(localized: "会员状态刷新失败，当前按最近状态展示")
            entitlementState.setError(message)
        }
    }

    private static let logger = Logger(subsystem: "com.holo.app", category: "Subscription")

    /// 取服务端会员状态；非 2xx 抛 badServerResponse（与解码/网络失败区分开文案）
    private func fetchStatus() async throws -> (HoloSubscriptionStatusResponse, String?) {
        guard let url = URL(string: "\(baseURL)/v1/subscription/status") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue(deviceIdProvider(), forHTTPHeaderField: "X-Holo-Device-Id")
        request.setValue(APIRequest.quotaModeCreditsValue, forHTTPHeaderField: APIRequest.quotaModeHeader)
        // S01：设备会话头与 APIClient 主链路同一注入规则
        await HoloDeviceSessionManager.shared.attachAuthorization(to: &request)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return (try JSONDecoder().decode(HoloSubscriptionStatusResponse.self, from: data),
                httpResponse.value(forHTTPHeaderField: "x-holo-plus-origin"))
    }

    func loadProducts() async {
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        do {
            products = try await Product.products(
                for: HoloSubscriptionProduct.allCases.map(\.rawValue)
            )
            .sorted { lhs, rhs in
                lhs.id == HoloSubscriptionProduct.plusYearly.rawValue
                    && rhs.id != HoloSubscriptionProduct.plusYearly.rawValue
            }

            if products.isEmpty {
                entitlementState.setError(String(localized: "未读取到会员商品，请确认 StoreKit 配置"))
            }
        } catch {
            entitlementState.setError(String(localized: "会员商品加载失败"))
        }
    }

    func purchase(_ product: Product) async {
        guard !isPurchasing, !isRestoring else { return }
        isPurchasing = true
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let verified = try checkVerifiedTransaction(verification)

                #if DEBUG
                if Self.isXcodeTransaction(verified.transaction) {
                    await setDebugAcceptanceMode(.plus)
                    await verified.transaction.finish()
                    if entitlementState.isPlusActive {
                        await HoloPlusActionCoordinator.shared.resumeAfterSuccessfulPurchase()
                    }
                    return
                }
                #endif

                do {
                    try await sync(verified)
                    await verified.transaction.finish()
                    await refreshStatus()
                    await HoloPlusActionCoordinator.shared.resumeAfterSuccessfulPurchase()
                    HoloProductAnalytics.shared.track(.paywallPurchaseCompleted, ["result": "purchased"])
                } catch {
                    // 扣款已发生：交易保持未 finish，等 Transaction.updates 重发补偿；
                    // 文案必须与「未扣款失败」区分，否则用户以为被骗
                    entitlementState.setError(String(localized: "购买已成功，会员状态同步中，可能需要几分钟生效"))
                    HoloProductAnalytics.shared.track(.paywallPurchaseCompleted, ["result": "purchased"])
                }

            case .userCancelled:
                HoloProductAnalytics.shared.track(.paywallPurchaseCompleted, ["result": "cancelled"])
                break

            case .pending:
                entitlementState.setError(String(localized: "购买正在等待确认"))
                HoloProductAnalytics.shared.track(.paywallPurchaseCompleted, ["result": "pending"])

            @unknown default:
                break
            }
        } catch {
            entitlementState.setError(String(localized: "购买未完成，请稍后重试"))
            HoloProductAnalytics.shared.track(.paywallPurchaseCompleted, ["result": "failed"])
        }
    }

    func restorePurchases() async {
        guard !isPurchasing, !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            await AppleSignInAuthService.shared.restoreDeviceLink()
            try await AppStore.sync()
            // AppStore.sync 之后必须把 Apple 侧有效凭证逐笔回传服务器：
            // 服务器权益按 deviceId 归属，重装/换设备后 deviceId 变更时，
            // 仅刷新 status 会返回 free；已 finish 的历史交易也不会再经 Transaction.updates 下发
            await syncCurrentEntitlements()
            await refreshStatus()
        } catch {
            entitlementState.setError(String(localized: "恢复购买失败"))
        }
    }

    /// 遍历当前设备上的全部有效权益交易，逐笔同步给服务器并补 finish。
    /// - Returns: 是否至少回传成功一笔（权益自愈据此决定要不要重取状态）
    @discardableResult
    private func syncCurrentEntitlements() async -> Bool {
        var syncedAny = false
        for await result in StoreKit.Transaction.currentEntitlements {
            guard let verified = try? checkVerifiedTransaction(result) else { continue }

            #if DEBUG
            if Self.isXcodeTransaction(verified.transaction) { continue }
            #endif

            do {
                try await sync(verified)
                await verified.transaction.finish()
                syncedAny = true
            } catch {
                // 单笔失败不中断其余交易同步；未 finish 的交易仍可经 updates 补偿
                continue
            }
        }
        return syncedAny
    }

    #if DEBUG
    func setDebugAcceptanceMode(_ mode: HoloAcceptanceMode) async {
        await updateAcceptance(path: "/v1/subscription/acceptance", body: ["mode": mode.rawValue])
    }

    func resetDebugAcceptanceQuotas() async {
        await updateAcceptance(path: "/v1/subscription/acceptance/reset", body: [:])
    }

    private func updateAcceptance(path: String, body: [String: String]) async {
        let context = AppleSignInAuthService.shared.membershipContext
        guard let token = HoloInternalAccessService.shared.session?.token else {
            entitlementState.setError(String(localized: "请先用内部验收账号登录，再切换真机权益"))
            return
        }
        guard let url = URL(string: "\(baseURL)\(path)") else { return }

        entitlementState.setRefreshing(true)
        defer { entitlementState.setRefreshing(false) }
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(deviceIdProvider(), forHTTPHeaderField: "X-Holo-Device-Id")
            request.setValue(APIRequest.quotaModeCreditsValue, forHTTPHeaderField: APIRequest.quotaModeHeader)
            request.setValue(String(context.generation), forHTTPHeaderField: "x-holo-sharing-generation")
            request.httpBody = try JSONEncoder().encode(body)

            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                let message = (try? JSONDecoder().decode(
                    HoloSubscriptionErrorResponse.self,
                    from: data
                ))?.error.message
                entitlementState.setError(message ?? String(localized: "真机验收状态切换失败"))
                return
            }

            let status = try JSONDecoder().decode(HoloSubscriptionStatusResponse.self, from: data)
            guard context == AppleSignInAuthService.shared.membershipContext else { return }
            let origin = httpResponse.value(forHTTPHeaderField: "x-holo-plus-origin")
            guard !status.isPlusActive || status.source == "acceptance" ||
                context.acceptsPlus(origin: origin, verifiedLocal: false) else { return }
            entitlementState.apply(status: status, directPurchase: origin == "direct", sharingGeneration: context.generation)
            HoloWidgetSnapshotService.shared.refreshEntitlementSnapshot(
                isPlusActive: status.isPlusActive,
                source: status.source ?? "acceptance"
            )
        } catch {
            entitlementState.setError(String(localized: "真机验收状态切换失败，请检查网络后重试"))
        }
    }

    private static func isXcodeTransaction(_ transaction: StoreKit.Transaction) -> Bool {
        String(describing: transaction.environment).lowercased() == "xcode"
    }
    #endif

    private func startListeningForTransactions() {
        updatesTask = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                guard let self else { return }

                do {
                    let verified = try self.checkVerifiedTransaction(result)

                    #if DEBUG
                    if Self.isXcodeTransaction(verified.transaction) {
                        await self.setDebugAcceptanceMode(.plus)
                        await verified.transaction.finish()
                        if self.entitlementState.isPlusActive {
                            await HoloPlusActionCoordinator.shared.resumeAfterSuccessfulPurchase()
                        }
                        continue
                    }
                    #endif

                    try await self.sync(verified)
                    await verified.transaction.finish()
                    await self.refreshStatus()
                } catch {
                    self.entitlementState.setError(String(localized: "会员状态同步失败"))
                }
            }
        }
    }

    private func sync(_ verified: VerifiedStoreKitTransaction) async throws {
        guard let url = URL(string: "\(baseURL)/v1/subscription/sync") else {
            throw URLError(.badURL)
        }
        let transaction = verified.transaction

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceIdProvider(), forHTTPHeaderField: "X-Holo-Device-Id")
        request.setValue(APIRequest.quotaModeCreditsValue, forHTTPHeaderField: APIRequest.quotaModeHeader)
        // S01：设备会话头与 APIClient 主链路同一注入规则
        await HoloDeviceSessionManager.shared.attachAuthorization(to: &request)
        request.httpBody = try JSONEncoder().encode(
            HoloSubscriptionSyncRequest(
                productId: transaction.productID,
                originalTransactionId: String(transaction.originalID),
                transactionId: String(transaction.id),
                signedTransactionInfo: verified.signedTransactionInfo,
                environment: String(describing: transaction.environment),
                expiresAt: transaction.expirationDate.map {
                    ISO8601DateFormatter().string(from: $0)
                }
            )
        )

        let (_, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    private func checkVerifiedTransaction(
        _ result: VerificationResult<StoreKit.Transaction>
    ) throws -> VerifiedStoreKitTransaction {
        switch result {
        case .unverified:
            throw URLError(.userAuthenticationRequired)
        case .verified(let transaction):
            return VerifiedStoreKitTransaction(
                transaction: transaction,
                signedTransactionInfo: result.jwsRepresentation
            )
        }
    }
}

private struct VerifiedStoreKitTransaction {
    let transaction: StoreKit.Transaction
    let signedTransactionInfo: String
}

private struct HoloSubscriptionSyncRequest: Encodable {
    let productId: String
    let originalTransactionId: String
    let transactionId: String
    let signedTransactionInfo: String
    let environment: String
    let expiresAt: String?
}

private struct HoloSubscriptionErrorResponse: Decodable {
    let error: Payload

    struct Payload: Decodable {
        let message: String
    }
}
