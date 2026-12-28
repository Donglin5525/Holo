//
//  PlusGateAndTopSheetTests.swift
//  HoloTests
//
//  2026-11-24 东林实报三连的回归锁定：
//  ① 已开通 Plus 却处处弹付费墙 → 冷启动空窗期（本进程权益刷新未落定）门禁不拿旧快照拦会员
//  ② 关掉 Plus 页还继续打开页面 → 关闭 = 放弃；购买成功才续接，且等付费墙收起后
//  ③ 截图记账确认页 / Plus 页被别的弹层挡住 → 置顶弹层盖在已开弹层之上，底下的弹层不动
//
//  权益单例用「验收来源」的状态写入：验收态不落盘，不污染测试宿主的权益快照。
//

import SwiftUI
import XCTest
@testable import Holo
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Plus 门禁

@MainActor
final class HoloPlusGateTests: XCTestCase {

    /// 续接动作的探针（闭包要在 Task 里跑，用引用类型避免捕获可变局部变量）
    private final class Probe {
        var resumed = false
    }

    private let entitlement = HoloEntitlementState.shared
    private let coordinator = HoloPlusActionCoordinator.shared

    override func tearDown() async throws {
        coordinator.dismissPaywall()
        coordinator.paywallDidDismiss()
        applyEntitlement(isPlus: false)
        DeepLinkState.shared.pendingTarget = nil
        try await super.tearDown()
    }

    // MARK: 辅助

    private func applyEntitlement(isPlus: Bool) {
        entitlement.apply(status: HoloSubscriptionStatusResponse(
            tier: isPlus ? "plus" : "free",
            isPlusActive: isPlus,
            productId: nil,
            expiresAt: nil,
            products: .init(plusMonthly: "plus.monthly", plusYearly: "plus.yearly"),
            quotas: [:],
            source: "acceptance",
            acceptanceMode: isPlus ? "plus" : "free",
            featureFlags: nil
        ))
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: 关闭 = 放弃

    func testClosingPaywallWithoutPurchaseDoesNotResume() async throws {
        applyEntitlement(isPlus: false)
        entitlement.markStatusAttemptFinished()
        let probe = Probe()
        coordinator.requirePlus(context: .habitPause, resume: { probe.resumed = true })
        XCTAssertTrue(coordinator.isPaywallPresented)

        coordinator.dismissPaywall()
        coordinator.paywallDidDismiss()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertFalse(coordinator.isPaywallPresented)
        XCTAssertFalse(probe.resumed, "未购买直接关闭：不应续做原操作")
    }

    func testPurchaseResumesOnlyAfterPaywallDismissalFinishes() async throws {
        applyEntitlement(isPlus: false)
        entitlement.markStatusAttemptFinished()
        let probe = Probe()
        coordinator.requirePlus(context: .habitPause, resume: { probe.resumed = true })

        await coordinator.resumeAfterSuccessfulPurchase()
        XCTAssertFalse(coordinator.isPaywallPresented)
        XCTAssertFalse(probe.resumed, "付费墙还在收起动画里：续接动作必须等收起之后")

        coordinator.paywallDidDismiss()
        try await waitUntil { probe.resumed }
        XCTAssertTrue(probe.resumed)
    }

    // MARK: 冷启动空窗期

    func testGateWaitsForFirstStatusAndResumesWhenServerSaysPlus() async throws {
        applyEntitlement(isPlus: false)
        entitlement.hasSettledStatus = false
        let probe = Probe()

        coordinator.requirePlus(context: .habitPause, resume: { probe.resumed = true })
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(coordinator.isPaywallPresented, "刷新未落定：不拿旧快照的免费态弹付费墙")
        XCTAssertFalse(probe.resumed)

        // 刷新带回会员身份
        applyEntitlement(isPlus: true)
        entitlement.markStatusAttemptFinished()
        try await waitUntil { probe.resumed }

        XCTAssertTrue(probe.resumed, "会员应直接续做原操作")
        XCTAssertFalse(coordinator.isPaywallPresented, "会员不该看到付费墙")
    }

    func testGateShowsPaywallOnceFirstStatusConfirmsFree() async throws {
        applyEntitlement(isPlus: false)
        entitlement.hasSettledStatus = false
        let probe = Probe()

        coordinator.requirePlus(context: .habitPause, resume: { probe.resumed = true })
        entitlement.markStatusAttemptFinished()
        try await waitUntil { coordinator.isPaywallPresented }

        XCTAssertTrue(coordinator.isPaywallPresented, "刷新确认免费后才弹付费墙")
        XCTAssertFalse(probe.resumed)
    }

    // MARK: 小组件深链

    func testWidgetDeepLinkDoesNotNavigateAfterClosingPaywall() async throws {
        applyEntitlement(isPlus: false)
        entitlement.markStatusAttemptFinished()
        let url = try XCTUnwrap(URL(string: "holo://tasks"))

        DeepLinkState.shared.handle(url: url)
        XCTAssertTrue(coordinator.isPaywallPresented)

        coordinator.dismissPaywall()
        coordinator.paywallDidDismiss()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertNil(DeepLinkState.shared.pendingTarget, "关掉 Plus 页 = 放弃：不跳小组件指向的页面")
    }

    func testWidgetDeepLinkNavigatesDirectlyForPlusMember() async throws {
        applyEntitlement(isPlus: true)
        entitlement.markStatusAttemptFinished()
        let url = try XCTUnwrap(URL(string: "holo://tasks"))

        DeepLinkState.shared.handle(url: url)

        XCTAssertEqual(DeepLinkState.shared.pendingTarget, .tasks)
        XCTAssertFalse(coordinator.isPaywallPresented)
    }

    func testWidgetDeepLinkOnColdStartDoesNotShowPaywallToPlusMember() async throws {
        // 点小组件拉起 App = 冷启动深链：此刻权益刷新还没落定，内存里是旧快照的免费态
        applyEntitlement(isPlus: false)
        entitlement.hasSettledStatus = false
        let url = try XCTUnwrap(URL(string: "holo://tasks"))

        DeepLinkState.shared.handle(url: url)
        XCTAssertFalse(coordinator.isPaywallPresented)

        applyEntitlement(isPlus: true)
        entitlement.markStatusAttemptFinished()
        try await waitUntil { DeepLinkState.shared.pendingTarget == .tasks }

        XCTAssertEqual(DeepLinkState.shared.pendingTarget, .tasks)
        XCTAssertFalse(coordinator.isPaywallPresented, "会员冷启动点小组件不该先看到付费墙")
    }

    // MARK: 场景化付费墙与权益表对齐

    func testPaywallPresentationHighlightsDeepAnalysis1PerDay() {
        let presentation = HoloPlusPaywallPresentation.make(for: .deepAnalysis)
        XCTAssertEqual(presentation.items.count, 2)
        XCTAssertTrue(presentation.items[0].isFeatured)
        XCTAssertEqual(presentation.items[0].axis, .credits)
        XCTAssertTrue(presentation.items[0].title.contains("1,000"))
        // 去重校验：第二条不应重复出现同类别
        let trailingAxes = presentation.items.dropFirst().map(\.axis)
        XCTAssertFalse(trailingAxes.contains(presentation.items[0].axis))
    }

    func testPaywallPresentationHighlightsFinanceForBudgetGate() {
        let presentation = HoloPlusPaywallPresentation.make(for: .budget)
        XCTAssertEqual(presentation.items.count, 2)
        XCTAssertTrue(presentation.items[0].isFeatured)
        XCTAssertEqual(presentation.items[0].axis, .finance)
        XCTAssertTrue(presentation.items[0].title.contains("财务"))
    }

    func testBenefitComparisonTableAlignsWithDeepAnalysisAndAllLocalGates() {
        let all = HoloPlusBenefits.all
        XCTAssertEqual(all.count, 9)
        let credits = all.first { $0.name == "AI 积分额度" }
        XCTAssertEqual(credits?.freeValue, .text("60 / 月"))
        XCTAssertEqual(credits?.plusValue, .text("1,000 / 月"))

        let requiredNames = [
            "AI 积分额度",
            "单条语音时长",
            "账单智能导入",
            "「一个发现」",
            "AI 记忆跨度",
            "财务进阶工具",
            "账单分期",
            "4 类桌面小组件",
            "习惯连胜保护",
        ]
        for name in requiredNames {
            XCTAssertTrue(all.contains { $0.name == name }, "精简权益表缺少项目：\(name)")
        }
    }

    /// 2026-12-16 分期从 Plus 专属改为免费有限开放：权益表与付费墙都说清免费额度
    func testInstallmentIsListedAsLimitedFreeBenefit() {
        let installment = HoloPlusBenefits.all.first { $0.name == "账单分期" }
        // 免费列只放得下短值：额度写格子里，「一次一个」放进行说明
        XCTAssertEqual(installment?.freeValue, .text("3 个"))
        XCTAssertEqual(installment?.plusValue, .text("不限"))
        XCTAssertEqual(installment?.detail, "一次一个，结束再建下一个")

        // 付费墙：分期自成一屏，标题保留、描述讲清免费额度与升级后的差别
        let presentation = HoloPlusPaywallPresentation.make(for: .financeInstallment)
        XCTAssertEqual(presentation.items.count, 2)
        XCTAssertEqual(presentation.headline, HoloPlusGateContext.financeInstallment.title)
        XCTAssertTrue(presentation.subtitle.contains("3 个分期"))
        XCTAssertEqual(presentation.items[0].axis, .finance)

        // 分期不再并入「财务进阶工具全解锁」
        let budget = HoloPlusPaywallPresentation.make(for: .budget)
        XCTAssertTrue(budget.items[0].title.contains("财务进阶工具"))
        XCTAssertFalse(budget.items[0].detail.contains("分期"))
        XCTAssertTrue(budget.items[0].detail.contains("分类预算"))
        XCTAssertTrue(budget.items[0].detail.contains("超支结转"))
        XCTAssertTrue(budget.subtitle.contains("账户总预算"))
        XCTAssertFalse(presentation.items.contains { $0.id == "feat.finance" })

        // 2026-12-28 方案 A：账户总预算放开给免费用户，分类预算与超支结转归 Plus
        let financeTools = HoloPlusBenefits.all.first { $0.name == "财务进阶工具" }
        XCTAssertEqual(financeTools?.detail, "账户总预算免费；Plus 解锁分类预算、超支结转与自定义周期")
    }
}

// MARK: - 置顶弹层

#if canImport(UIKit)
@MainActor
final class HoloTopSheetPresenterTests: XCTestCase {

    private struct Ticket: Identifiable, Equatable {
        let id: String

        init(_ id: String) { self.id = id }
    }

    private var window: UIWindow!
    private var root: UIViewController!
    /// 「挡路」的弹层：模拟用户正开着的页面
    private var blocker: UIViewController!
    private var presenter: HoloTopSheetPresenter<Ticket, Text>!
    private var item: Ticket?
    private var dismissCount = 0

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()

        presenter = HoloTopSheetPresenter<Ticket, Text>()
        root.addChild(presenter)
        root.view.addSubview(presenter.view)
        presenter.didMove(toParent: root)
        // 先空跑一次：让协调器记下宿主窗口（被全屏页盖住后 view.window 会变 nil）
        sync()
        dismissCount = 0
    }

    override func tearDown() async throws {
        presenter.abort()
        root.dismiss(animated: false)
        window.isHidden = true
        window = nil
        root = nil
        blocker = nil
        presenter = nil
    }

    // MARK: 辅助

    private func sync() {
        presenter.sync(
            item: item,
            style: .sheet,
            binding: Binding(
                get: { [unowned self] in self.item },
                set: { [unowned self] in self.item = $0 }
            ),
            onDismiss: { [unowned self] in self.dismissCount += 1 },
            content: { ticket in Text("置顶页 \(ticket.id)") }
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func makeBlocker() {
        blocker = UIViewController()
        blocker.view.backgroundColor = .red
    }

    // MARK: 用例

    /// 等置顶页真正弹出并呈现落定（转场中的请求会排到下一拍，断言前必须等）
    private func waitUntilPresented() async throws -> HoloTopSheetHost<HoloTopSheetPage<Text>> {
        try await waitUntil(timeout: 5) { [weak self] in
            self?.presenter.hosted?.hasAppeared == true
        }
        return try XCTUnwrap(presenter.hosted, "置顶页没有弹出来")
    }

    func testPresentsAboveAlreadyOpenSheetAndKeepsItAfterDismissal() async throws {
        makeBlocker()
        root.present(blocker, animated: false)

        item = Ticket("a")
        sync()
        let host = try await waitUntilPresented()

        XCTAssertTrue(host.presentingViewController === blocker, "应从最顶层（挡路弹层）发起呈现")
        XCTAssertTrue(blocker.presentedViewController === host)

        item = nil
        sync()
        try await waitUntil { [weak self] in self?.presenter.hosted == nil }

        XCTAssertNil(presenter.hosted)
        XCTAssertEqual(dismissCount, 1, "收起动画落定后回调一次")
        XCTAssertTrue(root.presentedViewController === blocker, "底下的页面原样保留")
    }

    func testCloseFromPageDismissesAndSyncsItemBackToNil() async throws {
        makeBlocker()
        root.present(blocker, animated: false)
        item = Ticket("a")
        sync()
        let host = try await waitUntilPresented()

        host.rootView.close()

        try await waitUntil { [weak self] in self?.presenter.hosted == nil }
        XCTAssertNil(item, "页内关闭后 item 同步回空")
        XCTAssertEqual(dismissCount, 1)
        XCTAssertTrue(root.presentedViewController === blocker)
    }

    func testSwappingItemUpdatesPageInPlace() async throws {
        makeBlocker()
        root.present(blocker, animated: false)
        item = Ticket("a")
        sync()
        let first = try await waitUntilPresented()

        item = Ticket("b")
        sync()

        XCTAssertTrue(presenter.hosted === first, "开着期间换内容：不收不重弹")
        XCTAssertTrue(blocker.presentedViewController === first)
        XCTAssertEqual(dismissCount, 0)

        item = nil
    }

    func testRequestArrivingWhilePreviousPageIsDismissingQueuesUp() async throws {
        makeBlocker()
        root.present(blocker, animated: false)
        item = Ticket("a")
        sync()
        let first = try await waitUntilPresented()

        // 程序侧关掉 a，收起动画还没落定就来了 b
        item = nil
        sync()
        item = Ticket("b")
        sync()

        try await waitUntil(timeout: 5) { [weak self] in
            guard let presenter = self?.presenter, let hosted = presenter.hosted else { return false }
            return hosted !== first && hosted.hasAppeared
        }
        let second = try XCTUnwrap(presenter.hosted, "旧页收起后应接着弹出排着队的新页")
        XCTAssertEqual(item, Ticket("b"), "旧页的收尾不能把排着队的新页清掉")
        XCTAssertEqual(dismissCount, 1, "旧页收起只回调一次")
        XCTAssertTrue(second.presentingViewController === blocker)
        XCTAssertTrue(blocker.presentedViewController === second)

        item = nil
    }

    func testDismissRequestedDuringPresentationHappensAfterItSettles() async throws {
        // 页面还在弹出动画里就被要求关闭：请求不能丢，等弹出落定后收起并回调
        makeBlocker()
        root.present(blocker, animated: false)
        item = Ticket("a")
        sync()
        // 等置顶页发起呈现（此刻还在弹出动画里、尚未落定）
        try await waitUntil { [weak self] in self?.presenter.hosted != nil }
        XCTAssertFalse(presenter.hosted?.hasAppeared ?? true, "场景前提：置顶页还在弹出动画里")
        item = nil
        sync()

        try await waitUntil(timeout: 5) { [weak self] in
            self?.presenter.hosted == nil && self?.dismissCount == 1
        }
        XCTAssertNil(presenter.hosted, "弹出落定后应收起")
        XCTAssertEqual(dismissCount, 1, "收起后回调一次")
        XCTAssertTrue(root.presentedViewController === blocker, "底下的页面原样保留")
    }

    func testUserSwipeDismissalDoesNotRequeueTheSamePage() async throws {
        // 用户下滑收起时 owner 不知情、item 没变；期间若 SwiftUI 重算触发了 sync，同一页不能被排回去重弹
        makeBlocker()
        root.present(blocker, animated: false)
        item = Ticket("a")
        sync()
        let host = try await waitUntilPresented()

        host.dismiss(animated: true)
        sync()

        try await waitUntil { [weak self] in self?.presenter.hosted == nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(presenter.hosted, "下滑关闭后不应重弹")
        XCTAssertNil(item, "用户关闭后 item 同步回空")
        XCTAssertEqual(dismissCount, 1)
    }

    func testRequestBeforePresenterIsInWindowIsPresentedOnceItAppears() async throws {
        // 冷启动首帧之前就来了请求（如启动即到的截图记账深链）：不能丢，进窗口后再弹
        let late = HoloTopSheetPresenter<Ticket, Text>()
        item = Ticket("a")
        late.sync(
            item: item,
            style: .sheet,
            binding: Binding(get: { [unowned self] in self.item },
                             set: { [unowned self] in self.item = $0 }),
            onDismiss: { [unowned self] in self.dismissCount += 1 },
            content: { ticket in Text("置顶页 \(ticket.id)") }
        )
        XCTAssertNil(late.hosted, "还没进窗口：此刻弹不出来")

        root.addChild(late)
        root.view.addSubview(late.view)
        late.didMove(toParent: root)

        XCTAssertNotNil(late.hosted, "进窗口后要把排着的请求弹出来")
        XCTAssertTrue(late.hosted?.presentingViewController === root)
        late.abort()
        item = nil
    }

    func testRequestDuringInFlightPresentationIsNotDropped() async throws {
        // 挡路页正在弹出（转场未落定）时请求置顶页：不能被 UIKit 丢弃
        makeBlocker()
        root.present(blocker, animated: true)
        item = Ticket("a")
        sync()

        let host = try await waitUntilPresented()
        XCTAssertTrue(host.presentingViewController === blocker, "转场中发起的呈现不能丢")

        item = nil
    }
}
#endif

// MARK: - 统一月度积分池跨端契约测试

@MainActor
final class SubscriptionCreditsContractTests: XCTestCase {

    func testDecodeSubscriptionStatusWithUnifiedCreditsAndVisionQuota() throws {
        // 响应形状真源：HoloBackend/src/app.js buildSubscriptionStatus()
        let json = """
        {
          "tier": "free",
          "isPlusActive": false,
          "productId": null,
          "expiresAt": null,
          "source": "acceptance",
          "acceptanceMode": "free",
          "products": {
            "plusMonthly": "com.holo.plus.monthly",
            "plusYearly": "com.holo.plus.yearly"
          },
          "quotas": {
            "credits": {
              "limit": 60,
              "used": 12,
              "remaining": 48,
              "period": "month",
              "resetAt": "2027-01-01T00:00:00+08:00"
            },
            "vision": {
              "limit": 60,
              "used": 12,
              "remaining": 48,
              "period": "month",
              "resetAt": "2027-01-01T00:00:00+08:00"
            },
            "asr": {
              "limit": 60,
              "used": 12,
              "remaining": 48,
              "period": "month",
              "resetAt": "2027-01-01T00:00:00+08:00",
              "maxSeconds": 60
            }
          }
        }
        """

        let response = try JSONDecoder().decode(HoloSubscriptionStatusResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.tier, "free")
        XCTAssertFalse(response.isPlusActive)
        XCTAssertEqual(response.quotas["credits"]?.limit, 60)
        XCTAssertEqual(response.quotas["credits"]?.used, 12)
        XCTAssertEqual(response.quotas["credits"]?.remaining, 48)
        XCTAssertEqual(response.quotas["credits"]?.period, "month")
        XCTAssertEqual(response.quotas["vision"]?.remaining, 48)
        XCTAssertEqual(response.quotas["asr"]?.maxSeconds, 60)

        let state = HoloEntitlementState.shared
        state.apply(status: response)
        XCTAssertEqual(state.creditQuota.limit, 60)
        XCTAssertEqual(state.creditQuota.remaining, 48)
        XCTAssertEqual(state.currentAsrMaxSeconds, 60)
    }

    func testDecodeQuotaExceededErrorUsesCalmMonthlyCreditsCopyWithoutRateTable() throws {
        // 响应形状真源：HoloBackend/src/app.js quotaExceededError()
        let freeJson = """
        {
          "error": {
            "code": "QUOTA_EXCEEDED",
            "message": "Membership quota exceeded",
            "quotaType": "credits",
            "tier": "free",
            "limit": 60,
            "used": 60,
            "remaining": 0,
            "resetAt": "2027-01-01T00:00:00+08:00",
            "period": "month",
            "upgradeAvailable": true
          }
        }
        """
        let plusJson = """
        {
          "error": {
            "code": "QUOTA_EXCEEDED",
            "message": "Membership quota exceeded",
            "quotaType": "credits",
            "tier": "plus",
            "limit": 1000,
            "used": 1000,
            "remaining": 0,
            "resetAt": "2027-01-01T00:00:00+08:00",
            "period": "month",
            "upgradeAvailable": false
          }
        }
        """

        let freeError = try XCTUnwrap(HoloQuotaError.decode(from: Data(freeJson.utf8)))
        let plusError = try XCTUnwrap(HoloQuotaError.decode(from: Data(plusJson.utf8)))

        XCTAssertTrue(freeError.upgradeAvailable)
        XCTAssertTrue(freeError.userMessage.contains("高于免费版10倍用量"))
        XCTAssertFalse(freeError.userMessage.contains("/次"))

        XCTAssertFalse(plusError.upgradeAvailable)
        XCTAssertTrue(plusError.userMessage.contains("下月 1 日"))
        XCTAssertFalse(plusError.userMessage.contains("/次"))
    }

    func testScreenshotCapturePaywallPresentationAnd9BenefitsHaveNoPerActionPrices() {
        let presentation = HoloPlusPaywallPresentation.make(for: .screenshotCapture)
        XCTAssertEqual(presentation.items.count, 2)
        XCTAssertEqual(presentation.items[0].axis, .credits)
        XCTAssertTrue(presentation.items[0].title.contains("1,000"))

        XCTAssertEqual(HoloPlusBenefits.all.count, 9)
        for item in HoloPlusBenefits.all {
            XCTAssertFalse(item.name.contains("/次"))
        }
    }

    func testAPIRequestAttachesUnifiedCreditsQuotaModeHeader() throws {
        let request = APIRequest(
            baseURL: "https://example.invalid",
            path: "/v1/ai/vision/capture",
            method: .post
        )
        let urlRequest = try request.toURLRequest()
        XCTAssertEqual(
            urlRequest.value(forHTTPHeaderField: APIRequest.quotaModeHeader),
            APIRequest.quotaModeCreditsValue
        )
    }
}
