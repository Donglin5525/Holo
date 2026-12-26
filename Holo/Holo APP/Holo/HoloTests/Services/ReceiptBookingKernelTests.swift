//
//  ReceiptBookingKernelTests.swift
//  HoloTests
//
//  图片快捷指令自动记账 M1 内核测试（2026-09-14 完整方案 §28-M1/§29.1/§29.2）：
//  - 门禁纯逻辑：autoCommit / needsReview / reject 三态与全部边界
//  - 幂等键：规范化图片摘要稳定、条目键格式
//  - 原子写入：同图并发/串行各 N 次只产生一笔；save 成功后重跑返回既有交易
//  - Decimal 金额转换不受二进制浮点尾数污染
//

import XCTest
import AppIntents
import CoreData
import SwiftUI
import UserNotifications
import UIKit
import UniformTypeIdentifiers
@testable import Holo

@MainActor
final class ReceiptBookingKernelTests: XCTestCase {

    /// 进程唯一测试容器（CoreDataTestSupport R4-1 政策）：落库三测不再依赖
    /// CoreDataStack.shared 真栈——真栈测试与独立容器测试在同进程混跑时，
    /// sharedModel 反复 load 会触发实体映射歧义，fetch 失败被 try? 吞成
    /// nil，误报「账户不存在」。
    private var repo: FinanceRepository!
    private var topLevelCategory: Holo.Category!
    private var subCategory: Holo.Category!

    override func setUp() async throws {
        try await super.setUp()
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Category", "Account"])

        repo = FinanceRepository(context: context)
        // 普通交易分类必须是二级（validateTransactionCategory 的规则），手工种一对
        let parent = Holo.Category.create(
            in: context, name: "餐饮", icon: "fork.knife", color: "#FF9500",
            type: TransactionType.expense.rawValue
        )
        topLevelCategory = parent
        subCategory = Holo.Category.create(
            in: context, name: "午餐", icon: "fork.knife", color: "#FF9500",
            type: TransactionType.expense.rawValue, parentId: parent.id
        )
        try context.save()
    }

    // MARK: - 门禁纯逻辑（§8 自动落账规则）

    private func makeInput(
        imageType: String = "receipt",
        currency: String? = "CNY",
        paymentStatus: String? = "completed",
        schemaVersion: Int = 2,
        guardsPresent: Bool = false,
        transactions: [ReceiptBookingPolicyTransaction] = [ReceiptBookingPolicyTransaction(
            amount: Decimal(string: "19.90")!,
            typeIsIncome: false,
            confidenceAmount: 0.99,
            confidenceDirection: 0.98,
            confidencePaymentStatus: 0.97
        )],
        fixedAccountUnavailable: Bool = false,
        projectChoiceUnavailable: Bool = false,
        projectAmbiguous: Bool = false,
        transactionDateOutsideProjectRange: Bool = false,
        hasHighCertaintyDuplicate: Bool = false,
        hasAmbiguousDuplicate: Bool = false,
        transactionHasExplicitDate: Bool = true,
        source: ReceiptBookingSource = .shortcutScreenshot
    ) -> ReceiptBookingPolicyInput {
        ReceiptBookingPolicyInput(
            imageType: imageType,
            currency: currency,
            paymentStatus: paymentStatus,
            schemaVersion: schemaVersion,
            guardsPresent: guardsPresent,
            transactions: transactions,
            fixedAccountUnavailable: fixedAccountUnavailable,
            projectChoiceUnavailable: projectChoiceUnavailable,
            projectAmbiguous: projectAmbiguous,
            transactionDateOutsideProjectRange: transactionDateOutsideProjectRange,
            hasHighCertaintyDuplicate: hasHighCertaintyDuplicate,
            hasAmbiguousDuplicate: hasAmbiguousDuplicate,
            transactionHasExplicitDate: transactionHasExplicitDate,
            source: source
        )
    }

    func testAutoCommitForCleanBillableScreenshot() {
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(), mode: .autoWhenSafe)
        XCTAssertEqual(decision, .autoCommit)
    }

    func testAlwaysReviewNeverAutoCommits() {
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(), mode: .alwaysReview)
        XCTAssertEqual(decision, .needsReview([]))
    }

    func testMultipleTransactionsRequireReview() {
        let two = [
            ReceiptBookingPolicyTransaction(amount: 8, typeIsIncome: false, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99),
            ReceiptBookingPolicyTransaction(amount: 25.5, typeIsIncome: false, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99),
        ]
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(transactions: two), mode: .autoWhenSafe)
        XCTAssertEqual(decision, .needsReview([.reviewMultipleTransactions]))
    }

    func testRejectsForFundFlowAndUnfinishedPayments() {
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(imageType: "transfer_screenshot", paymentStatus: "completed"), mode: .autoWhenSafe),
            .reject(.rejectTransfer)
        )
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(imageType: "wealth_screenshot"), mode: .autoWhenSafe),
            .reject(.rejectWealth)
        )
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(imageType: "pending_order"), mode: .autoWhenSafe),
            .reject(.rejectPending)
        )
        // 可记账图型但支付状态为未完成（服务端护栏被绕过的兜底）
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(paymentStatus: "failed"), mode: .autoWhenSafe),
            .reject(.rejectFailedPayment)
        )
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(paymentStatus: "pending"), mode: .autoWhenSafe),
            .reject(.rejectPending)
        )
    }

    func testRejectsForeignCurrencyEvenWithCleanTransaction() {
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(currency: "USD"), mode: .autoWhenSafe)
        XCTAssertEqual(decision, .reject(.rejectForeignCurrency))
    }

    // MARK: - 转账/红包（2026-11-06 截图记账开放转账与红包识别方案 §5.2）

    func testPersonalTransferAlwaysNeedsReviewEvenWhenClean() {
        // 方向认反账面差两倍金额：置信度再高也不自动写，两种模式都转确认页
        let clean = makeInput(imageType: "personal_transfer")
        XCTAssertEqual(ReceiptBookingPolicy.evaluate(input: clean, mode: .autoWhenSafe), .needsReview([.reviewTransferConfirm]))
        XCTAssertEqual(ReceiptBookingPolicy.evaluate(input: clean, mode: .alwaysReview), .needsReview([.reviewTransferConfirm]),
                       "干净转账也不能落进协调器「空原因→识别信息不完整」的注入")
    }

    func testTransferConfirmReasonGoesAfterSpecificReasons() {
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(imageType: "personal_transfer", guardsPresent: true), mode: .autoWhenSafe),
            .needsReview([.reviewContractGuarded, .reviewTransferConfirm]),
            "更具体的原因排前面，页面首条提示显示它"
        )
        let sentAndReceived = [
            ReceiptBookingPolicyTransaction(amount: 200, typeIsIncome: false, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99),
            ReceiptBookingPolicyTransaction(amount: Decimal(string: "18.80")!, typeIsIncome: true, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99),
        ]
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(imageType: "personal_transfer", transactions: sentAndReceived), mode: .autoWhenSafe),
            .needsReview([.reviewMultipleTransactions, .reviewTransferConfirm]),
            "多笔转账同样带转账确认原因"
        )
        let mixedStatement = [
            ReceiptBookingPolicyTransaction(amount: 500, typeIsIncome: true, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99, isTransfer: true),
            ReceiptBookingPolicyTransaction(amount: Decimal(string: "33.19")!, typeIsIncome: false, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99, isTransfer: false),
        ]
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(imageType: "payment_screenshot", transactions: mixedStatement), mode: .autoWhenSafe),
            .needsReview([.reviewMultipleTransactions, .reviewTransferConfirm]),
            "混合账单明细含个人转账笔同样带转账确认原因"
        )
    }

    func testEmptyPersonalTransferRejectsByStatus() {
        // 已退回/失败/取消：不得落成订单口径的「支付没有完成或已取消」
        for status in ["refunded", "failed", "cancelled"] {
            XCTAssertEqual(
                ReceiptBookingPolicy.evaluate(input: makeInput(imageType: "personal_transfer", paymentStatus: status, transactions: []), mode: .autoWhenSafe),
                .reject(.rejectTransferNotCompleted),
                status
            )
        }
        // 没退回却没交易 = 没认出金额（与小票同口径）
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(imageType: "personal_transfer", paymentStatus: "completed", transactions: []), mode: .autoWhenSafe),
            .reject(.rejectInvalidImage)
        )
        // 自己账户间挪钱仍拦截
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(imageType: "transfer_screenshot", transactions: []), mode: .autoWhenSafe),
            .reject(.rejectTransfer)
        )
    }

    func testCardTailMatchingSharedRule() {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        let merchantsCard = Account.create(in: context, name: "招商银行储蓄卡1234", type: AccountType.bank.rawValue)
        let wechat = Account.create(in: context, name: "微信", type: AccountType.digital.rawValue)
        let accounts = [wechat, merchantsCard]
        XCTAssertEqual(FinanceTransactionDraftResolver.account(matchingCardTailIn: "招商银行(1234)", among: accounts)?.id, merchantsCard.id,
                       "转给尾号命中自己账户的卡 = 自己账户间挪钱")
        XCTAssertNil(FinanceTransactionDraftResolver.account(matchingCardTailIn: "工商银行(9999)", among: accounts))
        XCTAssertNil(FinanceTransactionDraftResolver.account(matchingCardTailIn: "微信零钱", among: accounts), "无 4 位数字不按尾号匹配")
        XCTAssertNil(FinanceTransactionDraftResolver.account(matchingCardTailIn: nil, among: accounts))
    }

    func testBillableWithNoTransactionRejectsAsInvalidImage() {
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(transactions: []), mode: .autoWhenSafe)
        XCTAssertEqual(decision, .reject(.rejectInvalidImage))
    }

    // MARK: - 全额退款（契约 v5，2026-12-02 用户实报）

    func testFullyRefundedBillRejectsWithDedicatedReason() {
        // 消费账单已全额退款：后端清空交易并置 refunded，净支出为 0 不记账
        let decision = ReceiptBookingPolicy.evaluate(
            input: makeInput(paymentStatus: "refunded", transactions: []),
            mode: .autoWhenSafe
        )
        XCTAssertEqual(decision, .reject(.rejectFullyRefunded))
        XCTAssertEqual(
            ReceiptBookingReason.rejectFullyRefunded.rejectionUserText,
            String(localized: "这笔订单已全额退款，不用记账。"),
            "拒识文案必须说清「已全额退款」，不得落成「没认出金额」误导重拍"
        )
    }

    func testFullyRefundedRejectTextIsNotSwallowedByOtherEntryPoints() {
        // 转账「没成」仍走专属码，不被全额退款码抢走
        let returned = ReceiptBookingPolicy.evaluate(
            input: makeInput(imageType: "personal_transfer", paymentStatus: "refunded", transactions: []),
            mode: .autoWhenSafe
        )
        XCTAssertEqual(returned, .reject(.rejectTransferNotCompleted))
        // 待付款/未完成支付仍各自归位
        XCTAssertEqual(
            ReceiptBookingPolicy.evaluate(input: makeInput(paymentStatus: "pending", transactions: []), mode: .autoWhenSafe),
            .reject(.rejectPending)
        )
    }

    // MARK: - 确认页名称优先级 + 金额搜索 + 退款反查原消费（2026-12-02 用户实报）

    func testReceiptReviewPreferredNotePrioritizesProductOverCorporateMerchant() {
        XCTAssertEqual(
            ReceiptReviewDetailView.preferredNote(
                itemNote: "高德打车",
                merchant: "北京易行出行旅游有限公司",
                transferCounterparty: nil
            ),
            "高德打车",
            "单笔商品名必须优先于顶层商户全称"
        )
        XCTAssertEqual(
            ReceiptReviewDetailView.preferredNote(
                itemNote: "  ",
                merchant: "瑞幸咖啡",
                transferCounterparty: nil
            ),
            "瑞幸咖啡",
            "无单笔商品名时回落整单商户名"
        )
        XCTAssertEqual(
            ReceiptReviewDetailView.preferredNote(
                itemNote: "十月房租",
                merchant: "张三",
                transferCounterparty: "张三"
            ),
            "张三",
            "转账/红包保持对方名优先"
        )
    }

    func testSearchTransactionsMatchesAmountExactPrefixAndNumericNote() async throws {
        let account = try repo.addAccount(name: "测试搜索账户", type: .cash)
        let hospital = try await repo.addTransaction(
            amount: Decimal(string: "5000.00")!,
            type: .expense,
            category: subCategory,
            account: account,
            note: "解放军第九医学中心-消费"
        )
        let taxi = try await repo.addTransaction(
            amount: Decimal(string: "13.75")!,
            type: .expense,
            category: subCategory,
            account: account,
            note: "高德打车"
        )
        let cardNote = try await repo.addTransaction(
            amount: Decimal(string: "28.00")!,
            type: .expense,
            category: subCategory,
            account: account,
            note: "工行尾号1060充值"
        )

        let byExactInt = try await repo.searchTransactions(keyword: "5000")
        XCTAssertTrue(byExactInt.contains(where: { $0.id == hospital.id }), "搜 5000 必须命中 5000.00")
        XCTAssertFalse(byExactInt.contains(where: { $0.id == taxi.id }))

        let bySignedCurrency = try await repo.searchTransactions(keyword: "-¥5,000")
        XCTAssertTrue(bySignedCurrency.contains(where: { $0.id == hospital.id }), "带货币/符号/千分位应正常解析金额")

        let byDecimalPrefix = try await repo.searchTransactions(keyword: "13.7")
        XCTAssertTrue(byDecimalPrefix.contains(where: { $0.id == taxi.id }), "小数前缀 13.7 必须命中 13.75")

        let byNumericNote = try await repo.searchTransactions(keyword: "1060")
        XCTAssertTrue(byNumericNote.contains(where: { $0.id == cardNote.id }), "纯数字关键词也必须兼容名称含数字的记录")

        let byName = try await repo.searchTransactions(keyword: "高德")
        XCTAssertEqual(byName.map(\.id), [taxi.id])
    }

    func testRefundOriginStateResolvesLinkedDeletedAndNonRefund() async throws {
        let account = try repo.addAccount(name: "测试退款溯源账户", type: .cash)
        let origDate = Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 3))!
        let original = try await repo.addTransaction(
            amount: Decimal(string: "5000.00")!,
            type: .expense,
            category: subCategory,
            account: account,
            date: origDate,
            note: "解放军第九医学中心-消费"
        )
        let refund = try await repo.addTransaction(
            amount: Decimal(string: "1338.90")!,
            type: .income,
            category: subCategory,
            account: account,
            date: Date(),
            note: "解放军第九医学中心-退款"
        )
        refund.refundOfTransactionId = original.id
        try repo.context.save()

        // 普通支出不显示关联原消费
        XCTAssertNil(FinanceRefundOriginState.resolve(for: original, repository: repo))

        // 关联原消费存活 → 返回完整摘要
        let linked = FinanceRefundOriginState.resolve(for: refund, repository: repo)
        guard case .linked(let summary) = linked else {
            return XCTFail("关联退款应解析出原消费摘要，实际：\(String(describing: linked))")
        }
        XCTAssertEqual(summary.transactionID, original.id)
        XCTAssertEqual(summary.name, "解放军第九医学中心-消费")
        XCTAssertEqual(summary.amount, Decimal(string: "5000.00"))
        XCTAssertEqual(summary.date, origDate)

        // 原消费软删 → 返回 .deleted（菜单置灰提示「原消费已删除」，不死链）
        original.deletedAt = Date()
        try repo.context.save()
        XCTAssertEqual(FinanceRefundOriginState.resolve(for: refund, repository: repo), .deleted)
    }

    func testLegacyContractAlwaysReviews() {
        // v1 响应：无 paymentStatus、无字段级置信度（§26.2：缺字段一律复核，不用整体 confidence 冒充）
        let legacyTx = ReceiptBookingPolicyTransaction(
            amount: 19.9, typeIsIncome: false,
            confidenceAmount: nil, confidenceDirection: nil, confidencePaymentStatus: nil
        )
        let legacy = makeInput(paymentStatus: nil, schemaVersion: 1, transactions: [legacyTx])
        let decision = ReceiptBookingPolicy.evaluate(input: legacy, mode: .autoWhenSafe)
        guard case .needsReview(let reasons) = decision else {
            return XCTFail("v1 契约必须转复核")
        }
        XCTAssertTrue(reasons.contains(.reviewLegacyContract))
        XCTAssertTrue(reasons.contains(.reviewAmountLowConfidence), "缺失置信度不得冒充达标")
        XCTAssertTrue(reasons.contains(.reviewDirectionLowConfidence))
    }

    func testMissingFieldConfidenceBlocksAutoCommit() {
        let tx = ReceiptBookingPolicyTransaction(amount: 19.9, typeIsIncome: false, confidenceAmount: nil, confidenceDirection: 0.99, confidencePaymentStatus: 0.99)
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(transactions: [tx]), mode: .autoWhenSafe)
        guard case .needsReview(let reasons) = decision else { return XCTFail("缺金额置信度必须复核") }
        XCTAssertTrue(reasons.contains(.reviewAmountLowConfidence))
    }

    func testLowConfidenceFieldsRequireReview() {
        let tx = ReceiptBookingPolicyTransaction(amount: 19.9, typeIsIncome: false, confidenceAmount: 0.7, confidenceDirection: 0.99, confidencePaymentStatus: 0.99)
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(transactions: [tx]), mode: .autoWhenSafe)
        guard case .needsReview(let reasons) = decision else { return XCTFail("低置信必须复核") }
        XCTAssertTrue(reasons.contains(.reviewAmountLowConfidence))
    }

    func testServerGuardForcesReview() {
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(guardsPresent: true), mode: .autoWhenSafe)
        guard case .needsReview(let reasons) = decision else { return XCTFail("护栏改写必须复核") }
        XCTAssertTrue(reasons.contains(.reviewContractGuarded))
    }

    func testFixedAccountUnavailableNeverFallsBackToDefault() {
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(fixedAccountUnavailable: true), mode: .autoWhenSafe)
        guard case .needsReview(let reasons) = decision else { return XCTFail("固定账户失效必须复核") }
        XCTAssertTrue(reasons.contains(.reviewAccountChoiceUnavailable))
    }

    func testIncomeWithAttachedProjectCanAutoCommit() {
        // 2026-10-04 项目收支同权：收入挂项目不再触发复核，高置信直接自动写
        let tx = ReceiptBookingPolicyTransaction(amount: 39.9, typeIsIncome: true, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99)
        let decision = ReceiptBookingPolicy.evaluate(
            input: makeInput(paymentStatus: "refunded", transactions: [tx]),
            mode: .autoWhenSafe
        )
        XCTAssertEqual(decision, .autoCommit)
    }

    func testRefundWithEvidenceCanAutoCommit() {
        // 退款=refunded+income+高置信 → 允许自动写（评测 r09 实证口径）
        let tx = ReceiptBookingPolicyTransaction(amount: 39.9, typeIsIncome: true, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.98)
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(paymentStatus: "refunded", transactions: [tx]), mode: .autoWhenSafe)
        XCTAssertEqual(decision, .autoCommit)
    }

    func testRefundWrongDirectionRequiresReview() {
        let tx = ReceiptBookingPolicyTransaction(amount: 39.9, typeIsIncome: false, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99)
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(paymentStatus: "refunded", transactions: [tx]), mode: .autoWhenSafe)
        guard case .needsReview(let reasons) = decision else { return XCTFail("退款方向不对必须复核") }
        XCTAssertTrue(reasons.contains(.reviewDirectionLowConfidence))
    }

    func testUnknownPaymentStatusRequiresReview() {
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(paymentStatus: "unknown"), mode: .autoWhenSafe)
        guard case .needsReview(let reasons) = decision else { return XCTFail("unknown 必须复核") }
        XCTAssertTrue(reasons.contains(.reviewPaymentStatusLowConfidence))
    }

    func testHistoricalImageWithoutDateRequiresReview() {
        // 相册旧图/分享导入无票面日期 → 复核（不能默认今天，§24.2）
        for source in [ReceiptBookingSource.shareSheet, .chat] {
            let decision = ReceiptBookingPolicy.evaluate(
                input: makeInput(transactionHasExplicitDate: false, source: source),
                mode: .autoWhenSafe
            )
            guard case .needsReview(let reasons) = decision else { return XCTFail("\(source) 无日期必须复核") }
            XCTAssertTrue(reasons.contains(.reviewDateMissingForHistoricalImage))
        }
        // 截图/拍小票来源用捕获当天推断 → 可自动写
        for source in [ReceiptBookingSource.shortcutScreenshot, .shortcutCamera] {
            let decision = ReceiptBookingPolicy.evaluate(
                input: makeInput(transactionHasExplicitDate: false, source: source),
                mode: .autoWhenSafe
            )
            XCTAssertEqual(decision, .autoCommit, "\(source) 无票面日期可用捕获当天")
        }
    }

    func testPossibleDuplicateRequiresReview() {
        let decision = ReceiptBookingPolicy.evaluate(input: makeInput(hasAmbiguousDuplicate: true), mode: .autoWhenSafe)
        guard case .needsReview(let reasons) = decision else { return XCTFail("疑似重复必须复核") }
        XCTAssertTrue(reasons.contains(.reviewPossibleDuplicate))
    }

    // MARK: - 幂等键（§9.1）

    func testSourceKeyStableAndDistinct() {
        let a = Data("jpeg-bytes-a".utf8)
        let b = Data("jpeg-bytes-b".utf8)
        let keyA1 = ReceiptBookingIdempotency.sourceKey(forNormalizedJPEG: a)
        let keyA2 = ReceiptBookingIdempotency.sourceKey(forNormalizedJPEG: a)
        let keyB = ReceiptBookingIdempotency.sourceKey(forNormalizedJPEG: b)
        XCTAssertEqual(keyA1, keyA2, "同图摘要必须稳定")
        XCTAssertNotEqual(keyA1, keyB, "不同图必须不同键")
        XCTAssertTrue(keyA1.hasPrefix("vision:v2:"), "来源键必须带契约版本段")
    }

    func testItemKeyFormat() {
        XCTAssertEqual(ReceiptBookingIdempotency.itemKey(index: 0), "transaction:0")
    }

    // MARK: - 金额转换

    func testDecimalConversionAvoidsFloatNoise() {
        XCTAssertEqual(ReceiptBookingCoordinator.decimal(from: 19.9), Decimal(string: "19.90"))
        XCTAssertEqual(ReceiptBookingCoordinator.decimal(from: 98.6), Decimal(string: "98.60"))
        XCTAssertEqual(ReceiptBookingCoordinator.decimal(from: 0.1), Decimal(string: "0.10"))
    }

    // MARK: - 原子写入与幂等（§29.2，独立内存栈，setUp 每用例清库）

    private var createdTransactionIDs: [UUID] = []
    private var createdAccount: Account?

    override func tearDown() async throws {
        // setUp 每用例清库兜底，这里只复位用例状态
        createdTransactionIDs = []
        createdAccount = nil
        repo = nil
        try await super.tearDown()
    }

    /// 组一个可入账的最小草案；账户为栈内即建对象，分类用 setUp 种好的一对
    private func makeDraft(sourceKey: String) throws -> ResolvedTransactionDraft {
        let account = try repo.addAccount(name: "测试原子写\(UUID().uuidString.prefix(6))", type: .cash)
        createdAccount = account
        return ResolvedTransactionDraft(
            itemKey: ReceiptBookingIdempotency.itemKey(index: 0),
            amount: Decimal(string: "19.90")!,
            typeIsIncome: false,
            date: Date(),
            dateInferredFromCapture: false,
            note: "瑞幸咖啡",
            remark: nil,
            categoryID: subCategory.id,
            categoryPrimaryName: topLevelCategory.name,
            categorySubName: subCategory.name,
            categoryIsPendingFallback: false,
            accountID: account.id,
            accountName: account.name,
            usedDefaultAccount: false,
            financeProjectID: nil,
            financeProjectName: nil,
            amountOriginalText: "¥19.90",
            paymentStatusOriginalText: "支付成功",
            paymentChannelOriginalText: "微信支付",
            confidenceAmount: 0.99,
            confidenceDirection: 0.99,
            confidencePaymentStatus: 0.98,
            confidenceDate: 0.94,
            imageDigest: sourceKey,
            sourceKey: sourceKey,
            schemaVersion: 2,
            aiCandidate: "瑞幸咖啡"
        )
    }

    func testAtomicCommitCreatesTransactionWithAllFields() async throws {
        let draft = try makeDraft(sourceKey: ReceiptBookingIdempotency.sourceKey(forNormalizedJPEG: Data("atomic-test".utf8)))
        let result = try FinanceTransactionCommandService.shared.commit(draft: draft, postNotification: false, repository: repo)
        createdTransactionIDs.append(result.transactionID)

        XCTAssertTrue(result.created)
        let tx = try XCTUnwrap(repo.findTransaction(by: result.transactionID))
        XCTAssertEqual(tx.amount.decimalValue, Decimal(string: "19.90"))
        XCTAssertEqual(tx.type, "expense")
        XCTAssertEqual(tx.aiSourceMessageId, draft.sourceKey, "来源键必须与交易同次保存")
        XCTAssertEqual(tx.aiSourceItemId, "transaction:0")
        XCTAssertTrue(tx.isAICreated)
        XCTAssertEqual(tx.account?.id, draft.accountID, "账户必须首次落库即正确（不能先默认再搬运）")
        XCTAssertEqual(tx.note, "瑞幸咖啡")
    }

    func testRepeatCommitReturnsExistingTransaction() async throws {
        let draft = try makeDraft(sourceKey: ReceiptBookingIdempotency.sourceKey(forNormalizedJPEG: Data("repeat-test".utf8)))
        let service = FinanceTransactionCommandService.shared

        let first = try service.commit(draft: draft, postNotification: false, repository: repo)
        createdTransactionIDs.append(first.transactionID)
        // 模拟「save 成功、回执存储失败、再次运行」（§28-M1 门禁）
        let second = try service.commit(draft: draft, postNotification: false, repository: repo)

        XCTAssertFalse(second.created, "重跑必须命中来源键返回既有交易")
        XCTAssertEqual(first.transactionID, second.transactionID, "两次运行必须是同一笔")

        let request = Transaction.fetchRequest()
        request.predicate = NSPredicate(format: "aiSourceMessageId == %@", draft.sourceKey)
        let rows = try repo.context.fetch(request)
        XCTAssertEqual(rows.count, 1, "同图重跑只允许一笔交易")
    }

    // MARK: - 结果文字映射（§22.1）

    func testIntentResultTextMapping() {
        let booked = ReceiptBookingOutcome.booked(ReceiptBookingReceipt(
            transactionID: UUID(), summaryText: "已记 ¥19.90 · 瑞幸咖啡",
            usedDefaultAccount: false, categoryNeedsConfirmation: false,
            dateInferredFromCapture: false, sourceKey: "k", itemKey: "transaction:0",
            undoToken: UUID(), createdAt: Date()
        ))
        XCTAssertTrue(RecognizeAndBookReceiptIntent.text(for: booked).contains("已记"))

        let transfer = RecognizeAndBookReceiptIntent.text(for: .rejected(.rejectTransfer))
        XCTAssertTrue(transfer.contains("资金挪动"), "自己账户间挪钱的拦截必须说明不计收支")

        let failure = RecognizeAndBookReceiptIntent.text(for: .failed(ReceiptBookingFailure(
            reason: .failureNetwork, retryable: true, userMessage: "")))
        XCTAssertTrue(failure.contains("网络"), "网络失败必须说明可重试")

        let review = RecognizeAndBookReceiptIntent.text(for: .needsReview(ReceiptReviewSnapshot(
            draftID: UUID(), reasons: [.reviewMultipleTransactions],
            items: [ReceiptReviewItemSnapshot(
                itemKey: "transaction:0", amountText: "19.90", typeIsIncome: false,
                dateText: nil, note: nil, paymentChannel: nil, amountOriginalText: nil,
                categoryCandidate: nil, normalizedCategoryCandidate: nil,
                semanticCategoryHint: nil, reviewNotes: []
            )],
            merchant: nil, paymentStatusOriginalText: nil,
            sourceKey: "k", createdAt: Date())))
        XCTAssertTrue(review.contains("未入账"), "复核文案不得说「成功」")
    }

    func testRecognizedTimeTextFormatting() {
        // 识别时间必显（2026-09-23）：今天/昨天相对表述，更早给绝对日期，旧草案一眼可辨
        let calendar = Calendar.current
        let now = Date()
        let morning = calendar.date(bySettingHour: 9, minute: 27, second: 0, of: now)!

        XCTAssertTrue(
            ReceiptRecognizedTimeText.text(for: morning, now: now).contains("今天"),
            "当天的草案用「今天 HH:mm」"
        )
        let yesterday = calendar.date(byAdding: .day, value: -1, to: morning)!
        XCTAssertTrue(
            ReceiptRecognizedTimeText.text(for: yesterday, now: now).contains("昨天"),
            "昨天的草案用「昨天 HH:mm」"
        )
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: now)!
        let older = ReceiptRecognizedTimeText.text(for: lastMonth, now: now)
        XCTAssertFalse(older.contains("今天"), "更早的草案给绝对日期")
        XCTAssertFalse(older.isEmpty)
    }

    func testMultipleTransactionSnapshotTextMentionsCount() {
        // 2026-09-19 一图多笔：快捷指令回执必须说清笔数与合计，不再只提第一笔
        let items = (0..<2).map { index in
            ReceiptReviewItemSnapshot(
                itemKey: "transaction:\(index)", amountText: index == 0 ? "71.77" : "183.00",
                typeIsIncome: false, dateText: nil, note: nil, paymentChannel: nil,
                amountOriginalText: nil, categoryCandidate: nil,
                normalizedCategoryCandidate: nil, semanticCategoryHint: nil, reviewNotes: []
            )
        }
        let outcome = ReceiptBookingOutcome.needsReview(ReceiptReviewSnapshot(
            draftID: UUID(), reasons: [.reviewMultipleTransactions], items: items,
            merchant: "蒙自源", paymentStatusOriginalText: nil,
            sourceKey: "k", createdAt: Date()))
        let text = RecognizeAndBookReceiptIntent.text(for: outcome)
        XCTAssertTrue(text.contains("2"), "多笔回执必须说清笔数")
        XCTAssertTrue(text.contains("254.77"), "同向多笔回执必须给合计")
    }

    func testTransferReviewAndIncomeBatchTexts() {
        // 转账确认原因的快捷指令回执不能落「这笔需要确认」兜底
        let transferItem = ReceiptReviewItemSnapshot(
            itemKey: "transaction:0", amountText: "200.00", typeIsIncome: false,
            dateText: nil, note: "生活费", paymentChannel: "微信零钱", amountOriginalText: "¥200.00",
            categoryCandidate: "王小明", normalizedCategoryCandidate: "生活费", semanticCategoryHint: "其他",
            reviewNotes: [], transferKind: "transfer", transferCounterparty: "王小明", transferAwaitingReceipt: true
        )
        let single = RecognizeAndBookReceiptIntent.text(for: .needsReview(ReceiptReviewSnapshot(
            draftID: UUID(), reasons: [.reviewTransferConfirm], items: [transferItem],
            merchant: "王小明", paymentStatusOriginalText: nil, sourceKey: "k", createdAt: Date())))
        XCTAssertTrue(single.contains("转账或红包"), "转账回执必须点明是转账/红包")

        // 收红包也会多笔：合计文案方向跟着笔走，不能写死「支出」
        let incomes = (0..<2).map { index in
            ReceiptReviewItemSnapshot(
                itemKey: "transaction:\(index)", amountText: index == 0 ? "8.88" : "10.00",
                typeIsIncome: true, dateText: nil, note: nil, paymentChannel: nil,
                amountOriginalText: nil, categoryCandidate: nil,
                normalizedCategoryCandidate: nil, semanticCategoryHint: nil, reviewNotes: [],
                transferKind: "red_packet"
            )
        }
        let batch = RecognizeAndBookReceiptIntent.text(for: .needsReview(ReceiptReviewSnapshot(
            draftID: UUID(), reasons: [.reviewMultipleTransactions, .reviewTransferConfirm], items: incomes,
            merchant: nil, paymentStatusOriginalText: nil, sourceKey: "k", createdAt: Date())))
        XCTAssertTrue(batch.contains("笔收入"), "全是收入时回执说收入")
        XCTAssertTrue(batch.contains("18.88"))
        XCTAssertFalse(batch.contains("支出"))
    }

    // MARK: - 结果存储往返（§25.1）

    func testResultStoreDraftRoundtrip() async {
        let store = ReceiptBookingResultStore.shared
        let draftID = UUID()
        let snapshot = ReceiptReviewSnapshot(
            draftID: draftID, reasons: [.reviewAmountLowConfidence],
            items: [ReceiptReviewItemSnapshot(
                itemKey: "transaction:0", amountText: "19.90", typeIsIncome: false,
                dateText: "2026-09-15", note: nil, paymentChannel: "微信支付",
                amountOriginalText: "¥19.90", categoryCandidate: "瑞幸咖啡",
                normalizedCategoryCandidate: "咖啡", semanticCategoryHint: "餐饮",
                reviewNotes: [.reviewAmountLowConfidence]
            )],
            merchant: "瑞幸咖啡", paymentStatusOriginalText: "支付成功",
            sourceKey: "vision:v2:test", createdAt: Date()
        )
        await store.saveReviewDraft(
            snapshot: snapshot,
            choices: (accountRaw: "account:auto", projectRaw: "project:none", modeRaw: "autoWhenSafe"),
            sourceKey: "vision:v2:test",
            itemKey: "transaction:0",
            evidenceJPEG: Data("evidence".utf8)
        )

        let drafts = store.loadDrafts()
        let loaded = drafts.first(where: { $0.id == draftID })
        XCTAssertNotNil(loaded, "草案必须能读回")
        XCTAssertEqual(loaded?.amountText, "19.90", "顶层摘要字段冗余首笔（列表行用）")
        XCTAssertEqual(loaded?.effectiveItems.count, 1)
        XCTAssertEqual(loaded?.effectiveItems.first?.categoryCandidate, "瑞幸咖啡")
        XCTAssertEqual(loaded?.sourceKey, "vision:v2:test")

        // 清理测试草案
        ReceiptBookingResultStore.shared.purgeExpired(now: Date().addingTimeInterval(8 * 24 * 3600))
        let after = store.loadDrafts().first(where: { $0.id == draftID })
        XCTAssertNil(after, "过期清理必须移除草案")
    }

    func testResultStoreDraftKeepsTransferFields() async {
        // 转账信息必须随草案落盘读回，确认页才能显示方向行与待收款提示
        let store = ReceiptBookingResultStore.shared
        let draftID = UUID()
        let snapshot = ReceiptReviewSnapshot(
            draftID: draftID, reasons: [.reviewTransferConfirm],
            items: [
                ReceiptReviewItemSnapshot(
                    itemKey: "transaction:0", amountText: "200.00", typeIsIncome: false,
                    dateText: "2026-11-02", note: "生活费", paymentChannel: "微信零钱",
                    amountOriginalText: "¥200.00", categoryCandidate: "王小明",
                    normalizedCategoryCandidate: "生活费", semanticCategoryHint: "其他", reviewNotes: [],
                    transferKind: "transfer", transferCounterparty: "王小明", transferAwaitingReceipt: true
                ),
                ReceiptReviewItemSnapshot(
                    itemKey: "transaction:1", amountText: "19.90", typeIsIncome: false,
                    dateText: nil, note: nil, paymentChannel: nil, amountOriginalText: nil,
                    categoryCandidate: nil, normalizedCategoryCandidate: nil, semanticCategoryHint: nil,
                    reviewNotes: []
                ),
            ],
            merchant: "王小明", paymentStatusOriginalText: "待王小明确认收款",
            sourceKey: "vision:v2:transfer-test", createdAt: Date()
        )
        await store.saveReviewDraft(
            snapshot: snapshot,
            choices: (accountRaw: "account:auto", projectRaw: "project:none", modeRaw: "alwaysReview"),
            sourceKey: "vision:v2:transfer-test",
            itemKey: "transaction:0",
            evidenceJPEG: nil
        )
        let items = store.loadDrafts().first(where: { $0.id == draftID })?.effectiveItems
        XCTAssertEqual(items?.first?.transferKind, "transfer")
        XCTAssertEqual(items?.first?.transferCounterparty, "王小明")
        XCTAssertEqual(items?.first?.transferAwaitingReceipt, true)
        XCTAssertNil(items?.last?.transferKind, "非转账笔不带转账信息")
        XCTAssertNil(items?.last?.transferAwaitingReceipt)

        ReceiptBookingResultStore.shared.purgeExpired(now: Date().addingTimeInterval(8 * 24 * 3600))
    }

    func testPreTransferDraftItemsDecodeWithoutTransferKeys() throws {
        // 升级前存下的逐笔草案（v3 格式，items 无转账键）必须照常读出，转账字段为空
        let json = """
        {"itemKey":"transaction:0","amountText":"19.90","typeIsIncome":false,"dateText":null,"note":null,
        "paymentChannel":"微信支付","amountOriginalText":"¥19.90","categoryCandidate":"瑞幸咖啡",
        "normalizedCategoryCandidate":"咖啡","semanticCategoryHint":"餐饮","reviewNotes":[]}
        """
        let item = try JSONDecoder().decode(ReceiptBookingResultStore.StoredDraftItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.amountText, "19.90")
        XCTAssertNil(item.transferKind)
        XCTAssertNil(item.transferCounterparty)
        XCTAssertNil(item.transferAwaitingReceipt)
    }

    func testDraftMutationsPostDraftsDidChangeForLedgerBadge() async {
        // 红点残留根治（2026-11-07 东林实锤）：确认/删除可发生在财务模块层的复核页，
        // 账本角标只能靠 draftsDidChange 通知刷新——草案增删必须发通知
        let name = ReceiptBookingResultStore.draftsDidChange
        let draftID = UUID()
        let snapshot = ReceiptReviewSnapshot(
            draftID: draftID, reasons: [],
            items: [ReceiptReviewItemSnapshot(
                itemKey: "transaction:0", amountText: "19.90", typeIsIncome: false,
                dateText: nil, note: nil, paymentChannel: nil, amountOriginalText: nil,
                categoryCandidate: nil, normalizedCategoryCandidate: nil, semanticCategoryHint: nil,
                reviewNotes: []
            )],
            merchant: nil, paymentStatusOriginalText: nil,
            sourceKey: "vision:v2:notify-test", createdAt: Date()
        )
        let saveExpectation = XCTNSNotificationExpectation(name: name)
        await ReceiptBookingResultStore.shared.saveReviewDraft(
            snapshot: snapshot,
            choices: (accountRaw: "account:auto", projectRaw: "project:none", modeRaw: "alwaysReview"),
            sourceKey: "vision:v2:notify-test",
            itemKey: "transaction:0",
            evidenceJPEG: nil
        )
        await fulfillment(of: [saveExpectation], timeout: 2, enforceOrder: false)

        let discardExpectation = XCTNSNotificationExpectation(name: name)
        ReceiptBookingCoordinator.discardDraftFiles(draftID: draftID)
        await fulfillment(of: [discardExpectation], timeout: 2, enforceOrder: false)
    }

    // MARK: - 一图多笔（2026-09-19）

    func testMultiTransactionRejectChecksRunBeforeCountSplit() {
        // 多笔的外币图必须走拒绝而不是转复核（拒绝语义与笔数无关）
        let two = [
            ReceiptBookingPolicyTransaction(amount: 8, typeIsIncome: false, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99),
            ReceiptBookingPolicyTransaction(amount: 25.5, typeIsIncome: false, confidenceAmount: 0.99, confidenceDirection: 0.99, confidencePaymentStatus: 0.99),
        ]
        let decision = ReceiptBookingPolicy.evaluate(
            input: makeInput(imageType: "receipt", currency: "USD", transactions: two), mode: .autoWhenSafe
        )
        XCTAssertEqual(decision, .reject(.rejectForeignCurrency))
    }

    func testLegacyDraftJSONBackwardCompatibility() throws {
        // 旧格式 JSON（顶层单笔、无 items 键，createdAt 为默认 timeIntervalSinceReferenceDate）
        let draftID = UUID()
        let legacy = """
        {"id":"\(draftID.uuidString)","createdAt":7200.0,"reasons":[],"amountText":"19.90",
        "typeIsIncome":false,"merchant":null,"dateText":null,"note":null,"paymentChannel":null,
        "amountOriginalText":null,"paymentStatusOriginalText":null,"categoryCandidate":null,
        "normalizedCategoryCandidate":null,"semanticCategoryHint":null,"imageType":"",
        "sourceKey":"vision:v2:legacy","itemKey":"transaction:0","accountChoiceRaw":"account:auto",
        "projectChoiceRaw":"project:none","modeRaw":"alwaysReview"}
        """
        let draft = try JSONDecoder().decode(ReceiptBookingResultStore.StoredDraft.self, from: Data(legacy.utf8))
        XCTAssertEqual(draft.id, draftID)
        XCTAssertEqual(draft.effectiveItems.count, 1, "旧格式必须合成单条有效条目")
        XCTAssertEqual(draft.effectiveItems.first?.itemKey, "transaction:0")
        XCTAssertEqual(draft.effectiveItems.first?.amountText, "19.90")
    }

    func testUniformTotalOnlyForSameDirection() {
        func item(index: Int, amount: String, income: Bool) -> ReceiptReviewItemSnapshot {
            ReceiptReviewItemSnapshot(
                itemKey: "transaction:\(index)", amountText: amount, typeIsIncome: income,
                dateText: nil, note: nil, paymentChannel: nil, amountOriginalText: nil,
                categoryCandidate: nil, normalizedCategoryCandidate: nil,
                semanticCategoryHint: nil, reviewNotes: []
            )
        }
        let sameDirection = ReceiptReviewSnapshot(
            draftID: UUID(), reasons: [], items: [
                item(index: 0, amount: "71.77", income: false),
                item(index: 1, amount: "183.00", income: false),
            ],
            merchant: nil, paymentStatusOriginalText: nil, sourceKey: "k", createdAt: Date())
        XCTAssertEqual(sameDirection.uniformTotalAmountText, "254.77", "同向合计")

        let mixed = ReceiptReviewSnapshot(
            draftID: UUID(), reasons: [], items: [
                item(index: 0, amount: "71.77", income: false),
                item(index: 1, amount: "10.00", income: true),
            ],
            merchant: nil, paymentStatusOriginalText: nil, sourceKey: "k", createdAt: Date())
        XCTAssertNil(mixed.uniformTotalAmountText, "混合方向不给合计（口径歧义）")
    }

    func testConcurrentCommitsProduceSingleTransaction() async throws {
        let draft = try makeDraft(sourceKey: ReceiptBookingIdempotency.sourceKey(forNormalizedJPEG: Data("concurrent-test".utf8)))
        let service = FinanceTransactionCommandService.shared
        let injectedRepo: FinanceRepository = repo

        // 十路并发提交（MainActor 串行执行但每次都走完整幂等查询路径）
        let results = try await withThrowingTaskGroup(of: FinanceTransactionCommandService.CommitResult.self) { group in
            for _ in 0..<10 {
                group.addTask { @MainActor in
                    try service.commit(draft: draft, postNotification: false, repository: injectedRepo)
                }
            }
            var collected: [FinanceTransactionCommandService.CommitResult] = []
            for try await result in group {
                collected.append(result)
                if result.created {
                    self.createdTransactionIDs.append(result.transactionID)
                }
            }
            collected.sort { $0.transactionID.uuidString < $1.transactionID.uuidString }
            return collected
        }

        XCTAssertEqual(results.count, 10)
        let created = results.filter(\.created)
        XCTAssertEqual(created.count, 1, "十路并发只允许一笔真正创建")
        XCTAssertEqual(Set(results.map(\.transactionID)).count, 1, "所有调用方拿到同一笔交易")
    }

    // MARK: - 待复核提醒通知（押后 5 分钟 + 稳定标识可撤回，东林 2026-09-16 拍板）

    private func makeSnapshot(draftID: UUID = UUID()) -> ReceiptReviewSnapshot {
        ReceiptReviewSnapshot(
            draftID: draftID, reasons: [.reviewAmountLowConfidence],
            items: [ReceiptReviewItemSnapshot(
                itemKey: "transaction:0", amountText: "19.90", typeIsIncome: false,
                dateText: nil, note: nil, paymentChannel: "微信支付",
                amountOriginalText: "¥19.90", categoryCandidate: nil,
                normalizedCategoryCandidate: nil, semanticCategoryHint: nil, reviewNotes: []
            )],
            merchant: "瑞幸咖啡", paymentStatusOriginalText: "支付成功",
            sourceKey: "vision:v2:test", createdAt: Date()
        )
    }

    func testDeferredReviewReminderUsesStableIdentifierAndFiveMinuteDelay() {
        let draftID = UUID()
        let request = ReceiptBookingNotificationService.makeRequest(
            for: .needsReview(makeSnapshot(draftID: draftID)),
            deferredReviewReminder: true
        )
        XCTAssertNotNil(request, "待复核必须产通知")
        XCTAssertEqual(request?.identifier, "receipt-booking-review-\(draftID.uuidString)", "押后提醒标识必须绑定 draftID 供撤回")
        let trigger = request?.trigger as? UNTimeIntervalNotificationTrigger
        XCTAssertEqual(trigger?.timeInterval, 5 * 60, "押后时长=5 分钟")
        XCTAssertEqual(trigger?.repeats, false, "只提醒一次")
        XCTAssertEqual(request?.content.userInfo["draftID"] as? String, draftID.uuidString, "点击通知仍按 draftID 深链")
    }

    func testImmediateReviewReminderFiresWithoutDelay() {
        // 不打开 App 的模式（autoWhenSafe）：通知是唯一反馈渠道，必须立即投递
        let draftID = UUID()
        let request = ReceiptBookingNotificationService.makeRequest(
            for: .needsReview(makeSnapshot(draftID: draftID)),
            deferredReviewReminder: false
        )
        XCTAssertNotNil(request)
        XCTAssertNil(request?.trigger, "非押后场景必须立即投递")
        XCTAssertNotEqual(
            request?.identifier,
            "receipt-booking-review-\(draftID.uuidString)",
            "立即投递的结果通知用一次性标识，不占用可撤回标识"
        )
    }

    func testBookedOutcomeNeverDefers() {
        // 结果类通知（已记/重复/失败）即使传了 deferred 也一律立即：它们不是提醒，是即时反馈
        let booked = ReceiptBookingOutcome.booked(ReceiptBookingReceipt(
            transactionID: UUID(), summaryText: "已记 ¥19.90 · 瑞幸咖啡",
            usedDefaultAccount: false, categoryNeedsConfirmation: false,
            dateInferredFromCapture: false, sourceKey: "k", itemKey: "transaction:0",
            undoToken: UUID(), createdAt: Date()
        ))
        let request = ReceiptBookingNotificationService.makeRequest(for: booked, deferredReviewReminder: true)
        XCTAssertNil(request?.trigger, "已记账通知不得押后")
    }

    func testRejectedOutcomeNotifiesWithReason() {
        // 2026-09-23 拒识反馈必达（东林拍板）：后台/自动化运行时快捷指令的结果文字
        // 用户看不到，拒识静默会让用户以为记上了或以为功能坏了——拒绝类一律通知
        // 说清原因；仅用户主动取消保持静默。
        let request = ReceiptBookingNotificationService.makeRequest(
            for: .rejected(.rejectTransfer), deferredReviewReminder: false
        )
        XCTAssertNotNil(request, "拒识必须发通知，不允许静默")
        XCTAssertEqual(request?.content.title, String(localized: "这笔没有入账"))
        XCTAssertEqual(request?.content.body, ReceiptBookingReason.rejectTransfer.rejectionUserText)
        XCTAssertEqual(
            request?.content.body,
            RecognizeAndBookReceiptIntent.text(for: .rejected(.rejectTransfer)),
            "通知与快捷指令结果文字必须同一份口径"
        )
        XCTAssertNil(
            ReceiptBookingNotificationService.makeRequest(
                for: .failed(ReceiptBookingFailure(reason: .failureCancelled, retryable: false, userMessage: "")),
                deferredReviewReminder: false
            ),
            "用户取消不发失败通知"
        )
    }

    func testRejectionUserTextCoversAllRejectReasons() {
        for reason in ReceiptBookingReason.allCases where reason.isReject {
            let text = reason.rejectionUserText
            XCTAssertFalse(text.isEmpty, "\(reason.rawValue) 必须有用户文案")
            XCTAssertFalse(text.contains("reject."), "用户文案不得泄漏机器码")
        }
    }

    func testReviewReminderIdentifierMatchesCancelKey() {
        let draftID = UUID()
        XCTAssertEqual(
            ReceiptBookingNotificationService.reviewReminderIdentifier(for: draftID),
            "receipt-booking-review-\(draftID.uuidString)"
        )
        // 撤回入口可直接调用不崩（removePending/removeDelivered 为空列表时无副作用）
        ReceiptBookingNotificationService.cancelReviewReminders(for: draftID)
    }

    // MARK: - ImageDownsampler（识图确认页原图降采样，防全尺寸解码内存尖峰）

    func testDownsamplerCapsLargeImagePixelSize() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("downsampler-test-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }

        try writeJPEG(size: CGSize(width: 5000, height: 4000), color: .systemRed, to: url)

        let image = await ImageDownsampler.image(at: url)
        let pixels = [image?.size.width, image?.size.height].compactMap { $0 }
        XCTAssertEqual(pixels.count, 2)
        XCTAssertEqual(pixels.max() ?? 0, 2048, accuracy: 2)
    }

    func testDownsamplerNeverUpsamplesSmallImage() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("downsampler-small-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }

        try writeJPEG(size: CGSize(width: 800, height: 600), color: .systemBlue, to: url)

        let image = await ImageDownsampler.image(at: url)
        XCTAssertEqual(image?.size.width ?? 0, 800, accuracy: 2)
        XCTAssertEqual(image?.size.height ?? 0, 600, accuracy: 2)
    }

    private func writeJPEG(size: CGSize, color: UIColor, to url: URL) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let data = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }.jpegData(compressionQuality: 0.9)
        try XCTUnwrap(data).write(to: url, options: .atomic)
    }

    // MARK: - 复核页分类学习写回（与聊天/手动记账同闭环，2026-10-13）

    /// 守卫：用户未改选科目不学；无锚点（候选词与商户名皆空）不学
    func testReviewCategoryLearningGuardsSkipLearning() {
        // AI 建议被直接确认（未改选）→ 不学，防止模型猜测自我强化
        XCTAssertFalse(ReceiptBookingCoordinator.recordCategoryLearningIfNeeded(
            userSelectedCategoryID: nil,
            categoryCandidate: "美团", merchant: "美团外卖",
            typeIsIncome: false, targetPrimary: "餐饮", targetSub: "午餐"
        ))
        // 候选词与商户名都空 → 无锚点不学
        XCTAssertFalse(ReceiptBookingCoordinator.recordCategoryLearningIfNeeded(
            userSelectedCategoryID: UUID(),
            categoryCandidate: nil, merchant: nil,
            typeIsIncome: false, targetPrimary: "餐饮", targetSub: "午餐"
        ))
        // 空白串同样视为无锚点
        XCTAssertFalse(ReceiptBookingCoordinator.recordCategoryLearningIfNeeded(
            userSelectedCategoryID: UUID(),
            categoryCandidate: "  ", merchant: "",
            typeIsIncome: false, targetPrimary: "餐饮", targetSub: "午餐"
        ))
    }

    /// 端到端：改选后写回精确映射，科目建议链第 1 步即可命中（缓存同步更新）
    func testReviewCategoryLearningWritesMappingLookupHits() {
        CategoryLearnedMapping.removeAll()
        defer { CategoryLearnedMapping.removeAll() }

        let candidate = "识图复核学习测试-\(UUID().uuidString.prefix(6))"
        let learned = ReceiptBookingCoordinator.recordCategoryLearningIfNeeded(
            userSelectedCategoryID: UUID(),
            categoryCandidate: candidate, merchant: nil,
            typeIsIncome: false, targetPrimary: "餐饮", targetSub: "午餐"
        )
        XCTAssertTrue(learned)
        let hit = CategoryLearnedMapping.lookup(candidate: candidate, type: .expense)
        XCTAssertEqual(hit?.primary, "餐饮")
        XCTAssertEqual(hit?.sub, "午餐")
    }

    /// 锚点优先级：商户名优先于 AI 泛品类词（如「兴悦超市」优先于「超市」）；商户名缺失时回退 AI 候选词
    func testReviewCategoryLearningAnchorPriority() {
        CategoryLearnedMapping.removeAll()
        CategoryLearnedMapping.removeAllInductionRules()
        defer {
            CategoryLearnedMapping.removeAll()
            CategoryLearnedMapping.removeAllInductionRules()
        }

        let merchant = "兴悦超市测试-\(UUID().uuidString.prefix(6))"

        // 商户名与泛品类词同时存在 → 学到具体商户名上，不污染泛品类词
        XCTAssertTrue(ReceiptBookingCoordinator.recordCategoryLearningIfNeeded(
            userSelectedCategoryID: UUID(),
            categoryCandidate: "超市", merchant: merchant,
            typeIsIncome: false, targetPrimary: "生活", targetSub: "烟酒"
        ))
        let merchantHit = CategoryLearnedMapping.lookup(candidate: merchant, type: .expense)
        XCTAssertEqual(merchantHit?.primary, "生活")
        XCTAssertEqual(merchantHit?.sub, "烟酒")
        XCTAssertNil(CategoryLearnedMapping.lookup(candidate: "超市", type: .expense))

        // 商户名缺失 → 回退 AI 候选词作为锚点
        let fallbackCandidate = "专用测试词-\(UUID().uuidString.prefix(6))"
        XCTAssertTrue(ReceiptBookingCoordinator.recordCategoryLearningIfNeeded(
            userSelectedCategoryID: UUID(),
            categoryCandidate: fallbackCandidate, merchant: nil,
            typeIsIncome: false, targetPrimary: "餐饮", targetSub: "饮品"
        ))
        let fallbackHit = CategoryLearnedMapping.lookup(candidate: fallbackCandidate, type: .expense)
        XCTAssertEqual(fallbackHit?.primary, "餐饮")
        XCTAssertEqual(fallbackHit?.sub, "饮品")
    }

    /// 包含（like）匹配、最长关键词优先与泛词防误伤
    func testCategoryLearningLikeMatchLongestWinsAndStopwordGuard() {
        CategoryLearnedMapping.removeAll()
        CategoryLearnedMapping.removeAllInductionRules()
        defer {
            CategoryLearnedMapping.removeAll()
            CategoryLearnedMapping.removeAllInductionRules()
        }

        // 1. 手动包含规则：最长关键词优先
        CategoryLearnedMapping.addPatternRule(
            pattern: "超市",
            matchType: .contains,
            type: .expense,
            targetPrimary: "购物",
            targetSub: "日用品"
        )
        CategoryLearnedMapping.addPatternRule(
            pattern: "兴悦超市",
            matchType: .contains,
            type: .expense,
            targetPrimary: "生活",
            targetSub: "烟酒"
        )

        let branchHit = CategoryLearnedMapping.lookup(candidate: "兴悦超市(高新店)", type: .expense)
        XCTAssertEqual(branchHit?.primary, "生活")
        XCTAssertEqual(branchHit?.sub, "烟酒")

        let otherHit = CategoryLearnedMapping.lookup(candidate: "山姆超市", type: .expense)
        XCTAssertEqual(otherHit?.primary, "购物")
        XCTAssertEqual(otherHit?.sub, "日用品")

        // 2. 精确映射的安全包含兜底：≥3 字具体商户自动包含匹配，泛词「超市」不触发兜底误伤
        CategoryLearnedMapping.removeAllInductionRules()
        CategoryLearnedMapping.record(candidate: "兴悦超市", type: .expense, targetPrimary: "生活", targetSub: "烟酒")
        CategoryLearnedMapping.record(candidate: "超市", type: .expense, targetPrimary: "购物", targetSub: "日用品")

        let safeContainsHit = CategoryLearnedMapping.lookup(candidate: "美团-兴悦超市便利店", type: .expense)
        XCTAssertEqual(safeContainsHit?.primary, "生活")
        XCTAssertEqual(safeContainsHit?.sub, "烟酒")

        XCTAssertNil(CategoryLearnedMapping.lookup(candidate: "山姆会员超市", type: .expense))

        // 3. 手动记账锚点资格校验
        XCTAssertTrue(CategoryLearnedMapping.isEligibleManualAnchor("兴悦超市", categoryName: "生活", subName: "烟酒"))
        XCTAssertFalse(CategoryLearnedMapping.isEligibleManualAnchor("烟", categoryName: "生活", subName: "烟酒"))
        XCTAssertFalse(CategoryLearnedMapping.isEligibleManualAnchor("123.45", categoryName: "生活", subName: "烟酒"))
        XCTAssertFalse(CategoryLearnedMapping.isEligibleManualAnchor("烟酒", categoryName: "生活", subName: "烟酒"))
    }

    /// 失败分类（10-15 qwen 密钥失效事故）：后端故障必须归 failureServer 报
    /// 「服务暂时不可用」，不得误报「网络不可用」误导用户排查自己的网络
    func testFailureClassifierSeparatesConnectivityFromServerFault() {
        // 连接层失败（设备没网/超时）→ 网络类
        XCTAssertEqual(ReceiptBookingFailureClassifier.reason(for: APIError.networkUnavailable), .failureNetwork)
        XCTAssertEqual(ReceiptBookingFailureClassifier.reason(for: APIError.timeout), .failureNetwork)
        XCTAssertEqual(
            ReceiptBookingFailureClassifier.reason(for: URLError(.notConnectedToInternet)),
            .failureNetwork
        )

        // 后端/上游故障（上游密钥失效时后端返回 503）→ 服务类
        XCTAssertEqual(
            ReceiptBookingFailureClassifier.reason(for: APIError.httpError(statusCode: 503, message: "upstream")),
            .failureServer
        )
        XCTAssertEqual(
            ReceiptBookingFailureClassifier.reason(for: APIError.backendError(statusCode: 503, code: "UPSTREAM_AUTH_FAILED", message: "upstream", requestId: nil)),
            .failureServer
        )
        XCTAssertEqual(ReceiptBookingFailureClassifier.reason(for: APIError.serverError("upstream")), .failureServer)

        // 限流/取消各归其类
        XCTAssertEqual(ReceiptBookingFailureClassifier.reason(for: APIError.rateLimited(nil)), .failureRateLimited)
        XCTAssertEqual(ReceiptBookingFailureClassifier.reason(for: APIError.cancelled), .failureCancelled)
        XCTAssertEqual(ReceiptBookingFailureClassifier.reason(for: CancellationError()), .failureCancelled)

        // 额度用尽（后端 QUOTA_EXCEEDED → HoloQuotaError）→ 独立 failureQuotaExceeded，不得落到兜底也不得与限流混用
        let quotaJSON = #"{"error":{"code":"QUOTA_EXCEEDED","message":"本月免费 AI 积分额度已用完","quotaType":"credits","tier":"free","limit":60,"used":60,"remaining":0,"period":"month","upgradeAvailable":true}}"#
        let quotaError = HoloQuotaError.decode(from: Data(quotaJSON.utf8))
        XCTAssertNotNil(quotaError)
        XCTAssertEqual(ReceiptBookingFailureClassifier.reason(for: quotaError!), .failureQuotaExceeded)

        let freeQuotaText = RecognizeAndBookReceiptIntent.text(for: .failed(ReceiptBookingFailure(
            reason: .failureQuotaExceeded, retryable: false, userMessage: quotaError!.userMessage, upgradeAvailable: true
        )))
        XCTAssertTrue(freeQuotaText.contains("高于免费版10倍用量"), "免费用户积分用尽应提示升级：\(freeQuotaText)")
        XCTAssertFalse(freeQuotaText.contains("稍后再试"), "积分用尽不得诱导用户稍后重试：\(freeQuotaText)")

        let plusQuotaJSON = #"{"error":{"code":"QUOTA_EXCEEDED","message":"本月的 AI 积分额度已用完","quotaType":"credits","tier":"plus","limit":1000,"used":1000,"remaining":0,"period":"month","upgradeAvailable":false}}"#
        let plusQuotaError = HoloQuotaError.decode(from: Data(plusQuotaJSON.utf8))
        XCTAssertNotNil(plusQuotaError)
        let plusQuotaText = RecognizeAndBookReceiptIntent.text(for: .failed(ReceiptBookingFailure(
            reason: .failureQuotaExceeded, retryable: false, userMessage: plusQuotaError!.userMessage, upgradeAvailable: false
        )))
        XCTAssertFalse(plusQuotaText.contains("升级"), "Plus 用户积分用尽不得出现升级字样：\(plusQuotaText)")
        XCTAssertFalse(plusQuotaText.contains("免费"), "Plus 用户积分用尽不得出现免费字样：\(plusQuotaText)")
        XCTAssertFalse(plusQuotaText.contains("稍后再试"), "Plus 用户积分用尽不得诱导稍后重试：\(plusQuotaText)")

        let rateLimitText = RecognizeAndBookReceiptIntent.text(for: .failed(ReceiptBookingFailure(
            reason: .failureRateLimited, retryable: true, userMessage: ""
        )))
        XCTAssertTrue(rateLimitText.contains("稍后再试"), "请求过频应提示稍后再试：\(rateLimitText)")
        XCTAssertFalse(rateLimitText.contains("积分"), "请求过频不得与积分混在一起：\(rateLimitText)")

        // 展示层口径：服务类失败不得出现「网络不可用」文案
        let serverFailure = RecognizeAndBookReceiptIntent.text(for: .failed(ReceiptBookingFailure(
            reason: .failureServer, retryable: true, userMessage: "")))
        XCTAssertFalse(serverFailure.contains("网络不可用"), "服务端故障不得报网络不可用：\(serverFailure)")
        XCTAssertTrue(serverFailure.contains("服务暂时不可用"), "服务端故障必须说明服务暂不可用：\(serverFailure)")
    }

    // MARK: - 快捷指令未收到有效图片防呆（2026-12-03 线上实锤：综合操作把「获取方向」文本传进来）

    func testIntentFileHoloReadImageDataHandlesMemoryAndFileURL() throws {
        // 1. 内存型 IntentFile 直接读取原始字节
        let payload = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        let memoryFile = IntentFile(data: payload, filename: "receipt.jpg", type: .jpeg)
        XCTAssertEqual(memoryFile.holoReadImageData(), payload)

        // 2. 文件型 IntentFile 从磁盘路径读取
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("intent-file-test-\(UUID().uuidString).jpg")
        try payload.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let diskFile = IntentFile(fileURL: tempURL, filename: "receipt.jpg", type: .jpeg)
        XCTAssertEqual(diskFile.holoReadImageData(), payload)
    }

    func testUnreadableImageRejectReasonIsDistinctFromUnrecognizedAmount() {
        // 快捷指令误传文本（如「面朝上」）→ 本地压图直接返回 nil，不调用后端
        let textBytes = Data("面朝上".utf8)
        XCTAssertNil(HoloVisionImagePipeline.compressedJPEG(from: textBytes))
        XCTAssertNil(HoloVisionImagePipeline.compressedJPEG(from: Data()))

        // 专属拒识码与文案：必须指向检查快捷指令截屏，不得误报「没认出可靠的金额」
        let text = ReceiptBookingReason.rejectImageUnreadable.rejectionUserText
        XCTAssertTrue(text.contains("没有收到有效图片"), "应明确告知未收到有效图片：\(text)")
        XCTAssertTrue(text.contains("快捷指令"), "应引导排查快捷指令连接：\(text)")
        XCTAssertFalse(text.contains("没认出可靠的金额"), "不得与 AI 拒识金额文案混淆：\(text)")
    }

    // MARK: - 快捷指令冷启动就绪检查与提示区分

    func testReadinessEvaluationDistinguishesConsentStoreAndAccounts() {
        // 1. 未开启 AI 数据处理授权 → 明确提示开启 AI 图片识别，不可重试
        let noConsent = ReceiptBookingFeaturePolicy.evaluateReadiness(
            consentGranted: false, storeReady: true, hasActiveAccount: true
        )
        XCTAssertEqual(noConsent?.reason, .failureNotConfigured)
        XCTAssertEqual(noConsent?.retryable, false)
        XCTAssertTrue(noConsent?.userMessage.contains("AI 图片识别") == true, "应明确提示 AI 授权：\(String(describing: noConsent?.userMessage))")

        // 2. 数据库尚未就绪 → 提示完成数据加载，可重试
        let storeNotReady = ReceiptBookingFeaturePolicy.evaluateReadiness(
            consentGranted: true, storeReady: false, hasActiveAccount: false
        )
        XCTAssertEqual(storeNotReady?.reason, .failureNotConfigured)
        XCTAssertEqual(storeNotReady?.retryable, true)
        XCTAssertTrue(storeNotReady?.userMessage.contains("数据加载") == true, "应明确提示数据加载：\(String(describing: storeNotReady?.userMessage))")

        // 3. 数据库已就绪但没有可用账户 → 提示完成设置，不可重试
        let noAccount = ReceiptBookingFeaturePolicy.evaluateReadiness(
            consentGranted: true, storeReady: true, hasActiveAccount: false
        )
        XCTAssertEqual(noAccount?.reason, .failureNotConfigured)
        XCTAssertEqual(noAccount?.retryable, false)
        XCTAssertTrue(noAccount?.userMessage.contains("完成设置") == true, "应提示完成设置：\(String(describing: noAccount?.userMessage))")

        // 4. 三项均就绪 → 放行
        XCTAssertNil(ReceiptBookingFeaturePolicy.evaluateReadiness(
            consentGranted: true, storeReady: true, hasActiveAccount: true
        ))

        // 5. Intent 文案展示：非空 userMessage 原样保留；空字符串回落到默认文案
        XCTAssertEqual(
            RecognizeAndBookReceiptIntent.text(for: .failed(noConsent!)),
            noConsent!.userMessage
        )
        XCTAssertEqual(
            RecognizeAndBookReceiptIntent.text(for: .failed(storeNotReady!)),
            storeNotReady!.userMessage
        )
        let emptyFallback = RecognizeAndBookReceiptIntent.text(for: .failed(ReceiptBookingFailure(
            reason: .failureNotConfigured, retryable: false, userMessage: ""
        )))
        XCTAssertEqual(emptyFallback, "请先打开 Holo 完成设置。")
    }

    /// 回归测试：原图弹层加载超屏幕尺寸的截屏原图（如 1170x2532 @1x）时，
    /// 必须完整居中缩放适配可视区，不能按原始像素尺寸撑爆导致只显示左上角。
    func testEvidenceSheetFitsOversizedScreenshotWithinViewport() {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let oversizedImage = UIGraphicsImageRenderer(size: CGSize(width: 1170, height: 2532), format: format).image { ctx in
            UIColor.systemGray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1170, height: 2532))
        }

        let hosting = UIHostingController(rootView: ReceiptReviewEvidenceSheet(image: oversizedImage))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 800))
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        hosting.view.layoutIfNeeded()

        func findScrollView(in view: UIView) -> GalleryScrollView? {
            if let target = view as? GalleryScrollView { return target }
            for sub in view.subviews {
                if let found = findScrollView(in: sub) { return found }
            }
            return nil
        }

        guard let scrollView = findScrollView(in: hosting.view),
              let imageView = scrollView.subviews.first as? UIImageView else {
            XCTFail("原图弹层未渲染 GalleryScrollView 与图片视图")
            return
        }

        XCTAssertGreaterThan(scrollView.bounds.width, 0)
        XCTAssertGreaterThan(scrollView.bounds.height, 0)
        XCTAssertLessThanOrEqual(imageView.frame.width, scrollView.bounds.width + 0.5)
        XCTAssertLessThanOrEqual(imageView.frame.height, scrollView.bounds.height + 0.5)
        XCTAssertGreaterThan(imageView.frame.width, 100)
        XCTAssertGreaterThan(imageView.frame.height, 100)
        XCTAssertEqual(imageView.frame.midX, scrollView.bounds.midX, accuracy: 1.0)
        XCTAssertEqual(imageView.frame.midY, scrollView.bounds.midY, accuracy: 1.0)

        let expectedAspect = 1170.0 / 2532.0
        let actualAspect = Double(imageView.frame.width / imageView.frame.height)
        XCTAssertEqual(actualAspect, expectedAspect, accuracy: 0.02)
    }
}
