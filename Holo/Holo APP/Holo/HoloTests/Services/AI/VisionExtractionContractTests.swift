//
//  VisionExtractionContractTests.swift
//  HoloTests
//
//  截图识别记账 /v1/ai/vision/extract 跨端契约回归（2026-11-06 转账/红包开放随案设立）。
//  本文件用**后端真实响应形状的 JSON 字面量**走 JSONDecoder 真实解码对拍 iOS 模型。
//  字面量唯一真源 = HoloBackend/src/app.js（:1810 识图路由 context.json 返回体）与
//  HoloBackend/src/vision/understandingContract.js（normalizeUnderstanding 输出；下列
//  字面量为该函数在四个代表输入上的实测输出原文，生成于 2026-11-06）。capabilities
//  请求字段真源 = 同文件 resolveVisionCapabilities（老后端 readJson 忽略未知字段）。
//
//  ⚠️ 变更义务：改任何一端，必须同步改另一端与本文件；禁止为了让测试变绿而
//  单方面修改这里的字面量去迁就 iOS 模型。
//

import XCTest
@testable import Holo

final class VisionExtractionContractTests: XCTestCase {

    private func decode(_ json: String) throws -> HoloVisionExtractionResponse {
        let data = try XCTUnwrap(json.data(using: .utf8))
        return try JSONDecoder().decode(HoloVisionExtractionResponse.self, from: data)
    }

    // MARK: - 响应包（app.js :1810：ok + understanding + guards + automationPolicy）

    private static let allowedPendingTransfer = """
    {"ok":true,"understanding":{"schemaVersion":4,"imageType":"personal_transfer","confidence":0.94,"paymentStatus":"completed","paymentStatusOriginalText":"待王小明确认收款","summary":"微信转账给王小明200元，待对方收款","merchant":"王小明","paidAt":"2026-11-02","paymentChannel":"微信零钱","currency":"CNY","amountOriginalText":"¥200.00","items":[],"transactions":[{"type":"expense","amount":200,"note":"生活费","date":"2026-11-02","amountOriginalText":"¥200.00","paymentChannel":"微信零钱","confidence":{"amount":0.98,"direction":0.95,"paymentStatus":0.9,"date":0.9,"merchant":0.95,"paymentChannel":0.9},"categoryCandidate":"王小明","normalizedCategoryCandidate":"生活费","semanticCategoryHint":"其他","transfer":{"kind":"transfer","counterparty":"王小明","counterpartyAccount":null,"awaitingReceipt":true}}],"rejectReason":null},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
    """

    func testAllowedTransferDecodesWithTransferObject() throws {
        // 客户端声明能力且总闸开：personal_transfer 放行，待收款(pending)被后端钳成
        // completed+awaitingReceipt=true（领域口径，无 guard）
        let r = try decode(Self.allowedPendingTransfer)
        XCTAssertTrue(r.ok)
        let u = r.understanding
        XCTAssertTrue(u.isBillable, "personal_transfer 是可记账图型")
        XCTAssertEqual(u.imageType, "personal_transfer")
        XCTAssertEqual(u.schemaVersion, 4)
        XCTAssertEqual(u.paymentStatus, "completed")
        let tx = try XCTUnwrap(u.transactions.first)
        XCTAssertEqual(tx.amount, 200)
        XCTAssertFalse(tx.isIncome)
        XCTAssertEqual(tx.effectivePaymentChannel(fallback: nil), "微信零钱")
        let transfer = try XCTUnwrap(tx.transfer, "转账对象必须解码出（transfer 键恒在）")
        XCTAssertEqual(transfer.kind, "transfer")
        XCTAssertEqual(transfer.counterparty, "王小明")
        XCTAssertNil(transfer.counterpartyAccount)
        XCTAssertTrue(transfer.awaitingReceipt, "待对方收款：后端已钳成 awaitingReceipt=true")
        XCTAssertNil(r.guards?.first, "待收款不是异常，不产生 guard")
        XCTAssertEqual(r.automationPolicy?.autoCommitAllowed, false)
        XCTAssertEqual(r.automationPolicy?.policyVersion, "v1")
    }

    func testDowngradedResponseMatchesLegacyTransferScreenshot() throws {
        // 老客户端/总闸关：降级为 transfer_screenshot + 清空交易 + guard（v3 老口径）
        let payload = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"transfer_screenshot","confidence":0.94,"paymentStatus":"pending","paymentStatusOriginalText":"待王小明确认收款","summary":"微信转账给王小明200元，待对方收款","merchant":"王小明","paidAt":"2026-11-02","paymentChannel":"微信零钱","currency":"CNY","amountOriginalText":"¥200.00","items":[],"transactions":[],"rejectReason":"这是还款、提现或理财这类资金挪动，不计入收支"},"guards":[{"field":"imageType","reason":"personal_transfer_not_enabled","from":"personal_transfer","to":"transfer_screenshot"}],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
        """
        let r = try decode(payload)
        let u = r.understanding
        XCTAssertFalse(u.isBillable, "老口径下 transfer_screenshot 不可记账")
        XCTAssertEqual(u.imageType, "transfer_screenshot")
        XCTAssertTrue(u.transactions.isEmpty)
        XCTAssertEqual(r.guards?.first?.reason, "personal_transfer_not_enabled")
    }

    func testReturnedTransferKeepsImageTypeAndRejects() throws {
        // 已退回：交易被清空但图型保持 personal_transfer（客户端说「已退回」而不是「未支付」）
        let payload = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"personal_transfer","confidence":0.94,"paymentStatus":"refunded","paymentStatusOriginalText":"已退还","summary":"微信转账给王小明200元，待对方收款","merchant":"王小明","paidAt":"2026-11-02","paymentChannel":"微信零钱","currency":"CNY","amountOriginalText":"¥200.00","items":[],"transactions":[],"rejectReason":"这笔转账或红包已经退回、过期或没有完成，不用记账"},"guards":[{"field":"transactions","reason":"transfer_not_completed_cleared","paymentStatus":"refunded"}],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
        """
        let r = try decode(payload)
        XCTAssertEqual(r.understanding.imageType, "personal_transfer")
        XCTAssertTrue(r.understanding.transactions.isEmpty)
        XCTAssertEqual(r.guards?.first?.reason, "transfer_not_completed_cleared")
    }

    func testReceiptCarriesNullTransferKey() throws {
        // 普通小票：transfer 键恒在但为 null（非转账图型强制 null）
        let payload = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"receipt","confidence":0.95,"paymentStatus":"completed","paymentStatusOriginalText":"支付成功","summary":"瑞幸咖啡微信支付小票","merchant":"瑞幸咖啡","paidAt":"2026-09-14","paymentChannel":"微信支付","currency":"CNY","amountOriginalText":"¥19.90","items":[{"name":"生椰拿铁","amount":19.9}],"transactions":[{"type":"expense","amount":19.9,"note":"瑞幸咖啡","date":"2026-09-14","amountOriginalText":"¥19.90","paymentChannel":"微信支付","confidence":{"amount":0.99,"direction":0.99,"paymentStatus":0.98,"date":0.94,"merchant":0.96,"paymentChannel":0.97},"categoryCandidate":"瑞幸咖啡","normalizedCategoryCandidate":"咖啡","semanticCategoryHint":"餐饮","transfer":null}],"rejectReason":null},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
        """
        let r = try decode(payload)
        XCTAssertEqual(r.understanding.imageType, "receipt")
        let tx = try XCTUnwrap(r.understanding.transactions.first)
        XCTAssertNil(tx.transfer, "非转账交易的 transfer 必须是 null")
        XCTAssertNil(r.understanding.unrelatedCategory, "非 unrelated 图型 unrelatedCategory 必须是 nil")
        XCTAssertEqual(tx.categoryCandidate, "瑞幸咖啡")
    }

    func testUnrelatedResponseDecodesUnrelatedCategoryVerbatimFromBackend() throws {
        // 无关图细分类枚举（2026-12-28，真源：understandingContract.js normalizeUnderstanding）：
        // 仅 imageType == "unrelated" 时填充受控枚举，不含任何图片内容
        let payload = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"unrelated","unrelatedCategory":"system_screen","confidence":0.95,"paymentStatus":"unknown","paymentStatusOriginalText":null,"summary":"手机锁屏界面","merchant":null,"paidAt":null,"paymentChannel":null,"currency":"CNY","amountOriginalText":null,"items":[],"transactions":[],"hasLineItems":false,"rejectReason":"这张图里没有可记账的内容"},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
        """
        let r = try decode(payload)
        XCTAssertFalse(r.understanding.isBillable)
        XCTAssertEqual(r.understanding.imageType, "unrelated")
        XCTAssertEqual(r.understanding.unrelatedCategory, "system_screen")
        XCTAssertTrue(r.understanding.transactions.isEmpty)
    }

    func testMixedPaymentStatementDecodesIncomeTransferAndExpense() throws {
        // 混合账单明细（微信零钱明细，2026-12-04）：payment_screenshot 中收入转账带 transfer，消费笔 transfer 为 null
        let payload = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"payment_screenshot","confidence":0.95,"paymentStatus":"completed","paymentStatusOriginalText":null,"summary":"微信零钱明细","merchant":null,"paidAt":"2026-08-09","paymentChannel":"微信零钱","currency":"CNY","amountOriginalText":"+500.00","items":[],"transactions":[{"type":"income","amount":500,"note":"转账-来自阿姨","date":"2026-08-09","amountOriginalText":"+500.00","paymentChannel":"微信零钱","confidence":{"amount":0.98,"direction":0.97,"paymentStatus":0.96,"date":0.95,"merchant":0.95,"paymentChannel":0.96},"categoryCandidate":"阿姨","normalizedCategoryCandidate":"转入","semanticCategoryHint":"人情来往","transfer":{"kind":"transfer","counterparty":"阿姨","counterpartyAccount":null,"awaitingReceipt":false}},{"type":"expense","amount":33.19,"note":"滴滴出行","date":"2026-08-06","amountOriginalText":"-33.19","paymentChannel":"微信零钱","confidence":{"amount":0.98,"direction":0.98,"paymentStatus":0.96,"date":0.95,"merchant":0.96,"paymentChannel":0.96},"categoryCandidate":"滴滴出行","normalizedCategoryCandidate":"打车","semanticCategoryHint":"交通","transfer":null}],"rejectReason":null},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
        """
        let r = try decode(payload)
        XCTAssertEqual(r.understanding.imageType, "payment_screenshot")
        XCTAssertEqual(r.understanding.transactions.count, 2)
        let incomeTx = r.understanding.transactions[0]
        XCTAssertTrue(incomeTx.isIncome, "收到转账必须算收入")
        XCTAssertEqual(incomeTx.amount, 500)
        XCTAssertEqual(incomeTx.transfer?.counterparty, "阿姨")
        let expenseTx = r.understanding.transactions[1]
        XCTAssertFalse(expenseTx.isIncome)
        XCTAssertNil(expenseTx.transfer, "普通消费笔 transfer 为 nil")
    }

    // MARK: - 请求包（HoloVisionExtractionRequest：能力声明字段）

    func testRequestEncodesCapabilityDeclaration() throws {
        let request = HoloVisionExtractionRequest(image: "<jpeg>", text: nil)
        let data = try JSONEncoder().encode(request)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("\"capabilities\":[\"personal_transfer\",\"receipt_line_items\"]"),
                      "新版客户端必须声明 personal_transfer 与 receipt_line_items 能力（老后端忽略未知字段）")
        XCTAssertFalse(json.contains("\"images\""), "可选 images 为 nil 时不出现（兼容老单图请求）")
        XCTAssertFalse(json.contains("\"text\""), "可选 text 为 nil 时不出现（既有行为不变）")
        XCTAssertFalse(json.contains("\"customCategoriesHint\""), "无自定义分类时不得编码 customCategoriesHint 键")
    }

    // MARK: - 一期 M1（2026-12-20）：购物小账明细跨端契约（字面量来自后端 normalizeUnderstanding 实测输出原文）

    func testProportionalReceiptDetailDecodesVerbatimFromBackend() throws {
        let payload = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"receipt","confidence":0.96,"paymentStatus":"completed","paymentStatusOriginalText":"支付成功","summary":"山姆会员店采购","merchant":"山姆会员店","paidAt":"2026-12-20","paymentChannel":"招商信用卡","currency":"CNY","amountOriginalText":"¥312.90","items":[],"transactions":[{"type":"expense","amount":312.9,"originalAmount":null,"refundedAmount":null,"note":"山姆会员店","date":"2026-12-20","amountOriginalText":"¥312.90","paymentChannel":"招商信用卡","confidence":{"amount":0.99,"direction":0.99,"paymentStatus":0.98,"date":0.95,"merchant":0.97,"paymentChannel":0.95},"categoryCandidate":"山姆会员店","normalizedCategoryCandidate":"超市","semanticCategoryHint":"购物","transfer":null,"receiptDetail":{"merchant":"山姆会员店","listTotal":367.9,"shippingFee":10,"discountTotal":65,"paidTotal":312.9,"allocationMode":"proportional","residualAmount":0,"warningReason":null,"items":[{"index":0,"rawName":"MM鲜牛奶 2L","normalizedName":"鲜牛奶","brand":"Member's Mark","specText":"2L","standardAmount":2000,"standardUnit":"ml","quantity":1,"listAmount":24.9,"paidAmount":21.18,"unitPricePerStandard":10.59,"unitPriceLabel":"¥10.59/L","categoryCandidate":"牛奶","normalizedCategoryCandidate":"饮品","semanticCategoryHint":"餐饮","attributeTags":["fresh_dairy"],"needsReview":false,"reviewHint":null},{"index":1,"rawName":"谷饲眼肉牛排 1.2kg","normalizedName":"眼肉牛排","brand":null,"specText":"1.2kg","standardAmount":1200,"standardUnit":"g","quantity":1,"listAmount":142,"paidAmount":120.77,"unitPricePerStandard":100.64,"unitPriceLabel":"¥100.64/kg","categoryCandidate":"牛肉","normalizedCategoryCandidate":"买菜","semanticCategoryHint":"购物","attributeTags":["fresh_meat_seafood"],"needsReview":false,"reviewHint":null},{"index":2,"rawName":"进口混合坚果","normalizedName":"混合坚果","brand":null,"specText":null,"standardAmount":null,"standardUnit":null,"quantity":1,"listAmount":72,"paidAmount":61.24,"unitPricePerStandard":null,"unitPriceLabel":null,"categoryCandidate":"坚果","normalizedCategoryCandidate":"零食","semanticCategoryHint":"餐饮","attributeTags":["snack_savory"],"needsReview":true,"reviewHint":"规格待核对"},{"index":3,"rawName":"智利车厘子 2.5kg","normalizedName":"车厘子","brand":null,"specText":"2.5kg","standardAmount":2500,"standardUnit":"g","quantity":1,"listAmount":129,"paidAmount":109.71,"unitPricePerStandard":43.88,"unitPriceLabel":"¥43.88/kg","categoryCandidate":"车厘子","normalizedCategoryCandidate":"水果","semanticCategoryHint":"餐饮","attributeTags":["fresh_produce"],"needsReview":false,"reviewHint":null}]}}],"rejectReason":null},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
        """
        let r = try decode(payload)
        let detail = try XCTUnwrap(r.understanding.transactions.first?.receiptDetail)
        XCTAssertEqual(detail.allocationMode, "proportional")
        XCTAssertEqual(detail.shippingFee, 10)
        XCTAssertEqual(detail.discountTotal, 65)
        XCTAssertEqual(detail.paidTotal, 312.9)
        XCTAssertEqual(detail.residualAmount, 0)
        XCTAssertNil(detail.warningReason)
        XCTAssertEqual(detail.items.count, 4)
        XCTAssertEqual(detail.items[0].brand, "Member's Mark")
        XCTAssertEqual(detail.items[0].unitPriceLabel, "¥10.59/L")
        XCTAssertEqual(detail.items[0].attributeTags, ["fresh_dairy"])
        XCTAssertTrue(detail.items[2].needsReview)
        XCTAssertEqual(detail.items[2].reviewHint, "规格待核对")
        let sumPaid = detail.items.reduce(0.0) { $0 + $1.paidAmount }
        XCTAssertEqual(sumPaid, 312.9, accuracy: 0.001)
    }

    func testPartialResidualReceiptDetailDecodesVerbatimFromBackend() throws {
        let payload = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"receipt","confidence":0.92,"paymentStatus":"completed","paymentStatusOriginalText":"支付成功","summary":"山姆会员店采购","merchant":"山姆会员店","paidAt":"2026-12-20","paymentChannel":"招商信用卡","currency":"CNY","amountOriginalText":"¥800.00","items":[],"transactions":[{"type":"expense","amount":800,"originalAmount":null,"refundedAmount":null,"note":"山姆会员店","date":"2026-12-20","amountOriginalText":"¥800.00","paymentChannel":"招商信用卡","confidence":{"amount":0.98,"direction":0.99,"paymentStatus":0.98,"date":0.95,"merchant":0.96,"paymentChannel":0.95},"categoryCandidate":"山姆会员店","normalizedCategoryCandidate":"超市","semanticCategoryHint":"购物","transfer":null,"receiptDetail":{"merchant":"山姆会员店","listTotal":50,"shippingFee":0,"discountTotal":0,"paidTotal":800,"allocationMode":"partial_with_residual","residualAmount":750,"warningReason":"小票可能有部分商品未拍全或未看清，差额已单独记为未识别金额","items":[{"index":0,"rawName":"MM鲜牛奶","normalizedName":"鲜牛奶","brand":null,"specText":"2L","standardAmount":2000,"standardUnit":"ml","quantity":1,"listAmount":20,"paidAmount":20,"unitPricePerStandard":10,"unitPriceLabel":"¥10.00/L","categoryCandidate":"鲜牛奶","normalizedCategoryCandidate":null,"semanticCategoryHint":null,"attributeTags":["fresh_dairy"],"needsReview":false,"reviewHint":null},{"index":1,"rawName":"可生食鲜鸡蛋","normalizedName":"鲜鸡蛋","brand":null,"specText":"30枚","standardAmount":30,"standardUnit":"pcs","quantity":1,"listAmount":30,"paidAmount":30,"unitPricePerStandard":1,"unitPriceLabel":"¥1.00/枚","categoryCandidate":"鲜鸡蛋","normalizedCategoryCandidate":null,"semanticCategoryHint":null,"attributeTags":["egg_tofu"],"needsReview":false,"reviewHint":null}]}}],"rejectReason":null},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
        """
        let r = try decode(payload)
        let detail = try XCTUnwrap(r.understanding.transactions.first?.receiptDetail)
        XCTAssertEqual(detail.allocationMode, "partial_with_residual")
        XCTAssertEqual(detail.residualAmount, 750)
        XCTAssertEqual(detail.warningReason, "小票可能有部分商品未拍全或未看清，差额已单独记为未识别金额")
        XCTAssertEqual(detail.items[0].paidAmount, 20)
        XCTAssertEqual(detail.items[1].unitPriceLabel, "¥1.00/枚")
    }

    func testRequestEncodesCustomCategoriesHintWhenPresent() throws {
        let request = HoloVisionExtractionRequest(
            image: "<jpeg>",
            text: "买猫砂",
            customCategoriesHint: "- 支出：宠物（猫粮、猫砂）"
        )
        let data = try JSONEncoder().encode(request)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("\"customCategoriesHint\":\"- 支出：宠物（猫粮、猫砂）\""))
    }

    // MARK: - 自定义分类紧凑树构建（全量 + 超 200 智能召回）

    func testCustomCategoryPromptBuilderReturnsNilWhenOnlyDefaults() {
        let food = HoloCustomCategoryPromptBuilder.Item(
            id: UUID(), name: "餐饮", type: .expense, parentId: nil,
            isDefault: true, isSystem: false, sortIndex: 0
        )
        let pending = HoloCustomCategoryPromptBuilder.Item(
            id: UUID(), name: "待分类", type: .expense, parentId: nil,
            isDefault: true, isSystem: true, sortIndex: 1
        )
        XCTAssertNil(HoloCustomCategoryPromptBuilder.buildCompactTree(from: [food, pending]))
    }

    func testCustomCategoryPromptBuilderGroupsCustomSubUnderSystemParent() {
        let foodID = UUID()
        let petID = UUID()
        let items: [HoloCustomCategoryPromptBuilder.Item] = [
            .init(id: foodID, name: "餐饮", type: .expense, parentId: nil, isDefault: true, isSystem: false, sortIndex: 0),
            .init(id: UUID(), name: "手冲咖啡", type: .expense, parentId: foodID, isDefault: false, isSystem: false, sortIndex: 1),
            .init(id: petID, name: "宠物", type: .expense, parentId: nil, isDefault: false, isSystem: false, sortIndex: 2),
            .init(id: UUID(), name: "猫砂", type: .expense, parentId: petID, isDefault: false, isSystem: false, sortIndex: 3),
            .init(id: UUID(), name: "副业咨询", type: .income, parentId: nil, isDefault: false, isSystem: false, sortIndex: 4),
        ]
        let tree = HoloCustomCategoryPromptBuilder.buildCompactTree(from: items)
        XCTAssertEqual(tree, "- 支出：宠物（猫砂）、餐饮（手冲咖啡）\n- 收入：副业咨询")
    }

    func testCustomCategoryPromptBuilderIncludesAllUnder200AndRecallsColdSubOver200() {
        let parentID = UUID()
        var items: [HoloCustomCategoryPromptBuilder.Item] = [
            .init(id: parentID, name: "爱好", type: .expense, parentId: nil, isDefault: false, isSystem: false, sortIndex: 0)
        ]
        for i in 1...220 {
            let name = i == 220 ? "黑胶唱片" : "自定义子项\(i)"
            items.append(.init(
                id: UUID(), name: name, type: .expense, parentId: parentID,
                isDefault: false, isSystem: false, sortIndex: i
            ))
        }
        // 超过 200 时，排在最末尾（第 220 位）的冷门分类在语境命中“黑胶”时必须被召回
        let tree = HoloCustomCategoryPromptBuilder.buildCompactTree(from: items, queryText: "刚买了张黑胶")
        XCTAssertNotNil(tree)
        XCTAssertTrue(tree?.contains("爱好（") == true, "自定义一级分类必须保留")
        XCTAssertTrue(tree?.contains("黑胶唱片") == true, "超过 200 时与当前输入沾边的冷门二级分类必须被智能召回")
    }

    func testFastProbeAndLineItemsResponseDecodeAndRoundTrip() throws {
        let probeJSON = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"receipt","confidence":0.95,"paymentStatus":"completed","paymentStatusOriginalText":"支付成功","summary":"山姆采购","merchant":"山姆会员店","paidAt":"2026-12-20","paymentChannel":"招商银行","currency":"CNY","amountOriginalText":"¥48.80","items":[],"hasLineItems":true,"transactions":[{"type":"expense","amount":48.8,"note":"山姆会员店","date":"2026-12-20","amountOriginalText":"¥48.80","paymentChannel":"招商银行","confidence":{"amount":0.98,"direction":0.98,"paymentStatus":0.96,"date":0.95,"merchant":0.95,"paymentChannel":0.95},"categoryCandidate":"山姆会员店","normalizedCategoryCandidate":"超市","semanticCategoryHint":"购物","transfer":null}],"rejectReason":null},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
        """
        let probe = try decode(probeJSON)
        XCTAssertEqual(probe.understanding.hasLineItems, true)
        XCTAssertNil(probe.understanding.transactions.first?.receiptDetail)

        let lineItemsJSON = """
        {"ok":true,"receiptDetail":{"merchant":"山姆会员店","listTotal":48.8,"shippingFee":0,"discountTotal":0,"paidTotal":48.8,"allocationMode":"exact","residualAmount":0,"warningReason":null,"items":[{"index":0,"rawName":"MM鲜牛奶","normalizedName":"鲜牛奶","brand":"MM","specText":"2L","standardAmount":2000,"standardUnit":"ml","quantity":1,"listAmount":22.9,"paidAmount":22.9,"unitPricePerStandard":11.45,"unitPriceLabel":"¥11.45/L","categoryCandidate":"乳品","normalizedCategoryCandidate":"乳品","semanticCategoryHint":"餐饮","attributeTags":["fresh_dairy"],"needsReview":false,"reviewHint":null},{"index":1,"rawName":"可生食鲜鸡蛋","normalizedName":"鲜鸡蛋","brand":null,"specText":"30枚","standardAmount":30,"standardUnit":"pcs","quantity":1,"listAmount":25.9,"paidAmount":25.9,"unitPricePerStandard":0.86,"unitPriceLabel":"¥0.86/枚","categoryCandidate":"蛋豆","normalizedCategoryCandidate":"蛋豆","semanticCategoryHint":"餐饮","attributeTags":["egg_tofu"],"needsReview":false,"reviewHint":null}]}}
        """
        let lineResp = try JSONDecoder().decode(HoloVisionLineItemsResponse.self, from: XCTUnwrap(lineItemsJSON.data(using: .utf8)))
        XCTAssertTrue(lineResp.ok)
        var detail = try XCTUnwrap(lineResp.receiptDetail)
        XCTAssertEqual(detail.items.count, 2)
        let overrideID = UUID()
        detail.items[0].userSelectedCategoryId = overrideID
        let roundTrip = try JSONDecoder().decode(HoloVisionReceiptDetail.self, from: JSONEncoder().encode(detail))
        XCTAssertEqual(roundTrip.items[0].userSelectedCategoryId, overrideID, "确认前改选分类 ID 必须在草稿落盘后完整保留")
    }

    func testCanonicalItemAndKnownItemsHintContract() throws {
        // 真源：understandingContract.js normalizeUnderstanding（2026-12-25 新增 canonicalItem）
        let payload = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"payment_screenshot","confidence":0.96,"paymentStatus":"completed","paymentStatusOriginalText":"实付款 ¥5.6","summary":"天猫超市购买棉签与猫砂","merchant":"天猫超市","paidAt":"2026-12-25","paymentChannel":"现金","currency":"CNY","amountOriginalText":"¥112.17","items":[],"transactions":[{"type":"expense","amount":5.6,"originalAmount":null,"refundedAmount":null,"note":"千屿双头棉签","canonicalItem":"棉签","date":"2026-12-25","amountOriginalText":"¥5.6","paymentChannel":"现金","confidence":{"amount":0.99,"direction":0.99,"paymentStatus":0.98,"date":0.96,"merchant":0.95,"paymentChannel":0.95},"categoryCandidate":"棉签","normalizedCategoryCandidate":"日用","semanticCategoryHint":"日用","transfer":null,"receiptDetail":null},{"type":"expense","amount":20,"originalAmount":null,"refundedAmount":null,"note":"定制补差价","canonicalItem":null,"date":"2026-12-25","amountOriginalText":"¥20.00","paymentChannel":"现金","confidence":{"amount":0.99,"direction":0.99,"paymentStatus":0.98,"date":0.96,"merchant":0.95,"paymentChannel":0.95},"categoryCandidate":"补差价","normalizedCategoryCandidate":"其他","semanticCategoryHint":"其他","transfer":null,"receiptDetail":null}],"rejectReason":null},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v1"}}
        """
        let r = try decode(payload)
        XCTAssertEqual(r.understanding.transactions.count, 2)
        XCTAssertEqual(r.understanding.transactions[0].note, "千屿双头棉签")
        XCTAssertEqual(r.understanding.transactions[0].canonicalItem, "棉签")
        XCTAssertEqual(r.understanding.transactions[1].note, "定制补差价")
        XCTAssertNil(r.understanding.transactions[1].canonicalItem)

        let reqWithHint = HoloVisionExtractionRequest(image: "<jpeg>", text: nil, knownItemsHint: "棉签、猫砂")
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(reqWithHint), encoding: .utf8))
        XCTAssertTrue(encoded.contains("\"knownItemsHint\":\"棉签、猫砂\""))
    }
}
