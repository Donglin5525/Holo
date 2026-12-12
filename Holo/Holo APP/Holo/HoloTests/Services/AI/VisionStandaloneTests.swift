//
//  VisionStandaloneTests.swift
//  Holo
//
//  截图识别记账单元测试：图片管线 / 缩略图存储 / 理解单 DTO 解码 /
//  第二段拼装 / 拒识文案映射（docs/plans/2026-09-09-screenshot-receipt-billing-plan.md §4）
//

import Foundation
import UIKit

#if HOLO_XCTEST_BRIDGE
import XCTest
@testable import Holo

final class VisionStandaloneTests: XCTestCase {

    // MARK: - 图片管线

    func testCompressedJPEGKeepsUnderBudgetAndDecodable() throws {
        // 生成 3600×2700 噪声图（PNG 压不动的类型，逼真模拟相机原图）
        let width = 3600, height = 2700
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        let big = renderer.image { context in
            for x in stride(from: 0, to: width, by: 24) {
                for y in stride(from: 0, to: height, by: 24) {
                    let color = UIColor(red: CGFloat(x % 255) / 255, green: CGFloat(y % 255) / 255, blue: 0.4, alpha: 1)
                    context.fill(CGRect(x: x, y: y, width: 24, height: 24))
                }
            }
        }
        let rawData = big.jpegData(compressionQuality: 0.95)!
        let compressed = try XCTUnwrap(HoloVisionImagePipeline.compressedJPEG(from: rawData))
        XCTAssertLessThanOrEqual(compressed.count, FeedbackImageCompressor.maxBytes, "压缩后必须 ≤1MB 上行承诺")
        XCTAssertNotNil(UIImage(data: compressed), "压缩产物必须可解码")
        let decoded = UIImage(data: compressed)!
        let longestSide = max(decoded.size.width, decoded.size.height) * decoded.scale
        XCTAssertLessThanOrEqual(longestSide, 2001, "最长边按像素降采样到 2000（scale 不放大）")
    }

    // MARK: - 缩略图存储

    func testVisionImageStoreRoundtrip() {
        let messageID = UUID()
        defer { try? FileManager.default.removeItem(at: VisionImageStore.thumbnailURL(for: messageID) ?? URL(fileURLWithPath: "/nonexistent")) }
        XCTAssertNil(VisionImageStore.thumbnailURL(for: messageID), "未保存前探测必须为 nil")
        let data = Data("vision-test-jpeg".utf8)
        VisionImageStore.save(data, messageID: messageID)
        let url = VisionImageStore.thumbnailURL(for: messageID)
        XCTAssertNotNil(url, "保存后必须能探测到")
        XCTAssertEqual(try? Data(contentsOf: url!), data, "落盘内容必须一致")
        XCTAssertNil(VisionImageStore.thumbnailURL(for: UUID()), "其他消息 ID 必须为 nil")
    }

    // MARK: - 理解单 DTO 解码

    private func decode(_ json: String) throws -> HoloVisionExtractionResponse {
        try JSONDecoder().decode(HoloVisionExtractionResponse.self, from: Data(json.utf8))
    }

    func testUnderstandingDecodeWithGuards() throws {
        let json = """
        {"ok":true,"understanding":{"imageType":"receipt","confidence":0.9,"summary":"盒马","merchant":"盒马鲜生","paidAt":"2026-09-01","paymentChannel":"支付宝","currency":"CNY","amountOriginalText":"¥98.60","items":[{"name":"菠菜","amount":6.9}],"transactions":[{"type":"expense","amount":98.6,"note":"盒马鲜生","date":"2026-09-01"}],"rejectReason":null},"guards":[{"field":"transactions","reason":"foreign_currency_forced_reject"}]}
        """
        let response = try decode(json)
        XCTAssertTrue(response.ok)
        XCTAssertTrue(response.understanding.isBillable)
        XCTAssertEqual(response.understanding.transactions.first?.amount, 98.6)
        XCTAssertEqual(response.guards?.first?.reason, "foreign_currency_forced_reject")
    }

    func testUnderstandingNonBillableAndIncomeDecode() throws {
        let json = """
        {"ok":true,"understanding":{"imageType":"transfer_screenshot","confidence":0.95,"summary":null,"merchant":"张三","paidAt":null,"paymentChannel":null,"amountOriginalText":"¥500.00","items":[],"transactions":[],"rejectReason":"资金流转"},"guards":[]}
        """
        let response = try decode(json)
        XCTAssertFalse(response.understanding.isBillable)
        XCTAssertTrue(response.understanding.transactions.isEmpty)
    }

    // MARK: - 第二段拼装

    private func makeReceipt() throws -> HoloVisionUnderstanding {
        let json = """
        {"ok":true,"understanding":{"imageType":"receipt","confidence":0.92,"summary":"瑞幸","merchant":"瑞幸咖啡","paidAt":"2026-08-28","paymentChannel":"微信支付","currency":"CNY","amountOriginalText":"¥19.90","items":[{"name":"生椰拿铁","amount":9.9}],"transactions":[{"type":"expense","amount":19.9,"note":"瑞幸咖啡","date":"2026-08-28"}],"rejectReason":null},"guards":[]}
        """
        return try decode(json).understanding
    }

    @MainActor
    func testStage2TextCarriesAmountMerchantChannelAndCaption() throws {
        let text = HoloVisionExtractionService.shared.stage2Text(for: try makeReceipt(), caption: "昨天买的")
        XCTAssertTrue(text.contains("¥19.90"), "金额必须出现")
        XCTAssertTrue(text.contains("瑞幸咖啡"), "商户必须出现")
        XCTAssertTrue(text.contains("微信支付"), "支付通道必须出现（账户自动匹配依据）")
        XCTAssertTrue(text.contains("2026-08-28"), "日期必须出现")
        XCTAssertTrue(text.contains("昨天买的"), "随图附言必须出现")
        XCTAssertTrue(text.contains("生椰拿铁"), "明细必须出现")
    }

    // MARK: - 拒识文案映射

    @MainActor
    func testRejectionForNonBillableTypes() throws {
        let transfer = """
        {"ok":true,"understanding":{"imageType":"transfer_screenshot","confidence":0.95,"summary":null,"merchant":null,"paidAt":null,"paymentChannel":null,"amountOriginalText":null,"items":[],"transactions":[],"rejectReason":null},"guards":[]}
        """
        let rejection = HoloVisionExtractionService.shared.rejectionText(for: try decode(transfer).understanding)
        XCTAssertNotNil(rejection)
        // v4 起 transfer_screenshot 收窄为自己账户间挪钱（与他人之间的转账/红包另走 personal_transfer 记账）
        XCTAssertTrue(rejection?.contains("资金挪动") == true, "自己账户间挪钱必须拒识并说明不算收支")

        let foreign = """
        {"ok":true,"understanding":{"imageType":"foreign_currency","confidence":0.9,"summary":null,"merchant":null,"paidAt":null,"paymentChannel":null,"amountOriginalText":"$14.47","items":[],"transactions":[],"rejectReason":null},"guards":[]}
        """
        let foreignRejection = HoloVisionExtractionService.shared.rejectionText(for: try decode(foreign).understanding)
        XCTAssertNotNil(foreignRejection)
        XCTAssertTrue(foreignRejection?.contains("外币") == true, "外币必须拒识并说明仅支持人民币")
    }

    @MainActor
    func testNoRejectionForBillableWithTransactions() throws {
        let service = HoloVisionExtractionService.shared
        XCTAssertNil(service.rejectionText(for: try makeReceipt()), "可记账且低置信达标 → 不拒识")
    }

    @MainActor
    func testLowConfidenceBillableIsRejected() throws {
        let json = """
        {"ok":true,"understanding":{"imageType":"receipt","confidence":0.3,"summary":null,"merchant":null,"paidAt":null,"paymentChannel":null,"amountOriginalText":null,"items":[],"transactions":[{"type":"expense","amount":12,"note":null,"date":null}],"rejectReason":null},"guards":[]}
        """
        let rejection = HoloVisionExtractionService.shared.rejectionText(for: try decode(json).understanding)
        XCTAssertNotNil(rejection, "低置信红线：金额不确定必须拒识引导重拍")
    }

    // MARK: - 全额退款（契约 v5，2026-12-02 用户实报：含退款账单被一刀切记成退款收入）

    private func makePaymentScreenshot(paymentStatus: String, transactionsJSON: String) throws -> HoloVisionUnderstanding {
        let json = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"payment_screenshot","confidence":0.95,"paymentStatus":"\(paymentStatus)","summary":null,"merchant":"市第一医院","paidAt":"2026-08-03","paymentChannel":null,"currency":"CNY","amountOriginalText":null,"items":[],"transactions":\(transactionsJSON),"rejectReason":null},"guards":[]}
        """
        return try decode(json).understanding
    }

    @MainActor
    func testFullyRefundedBillSaysFullyRefundedNotUnreadable() throws {
        // 后端对全额退款清空交易并置 refunded：聊天入口必须说「已全额退款」，不能落成「没认出金额」误导重拍
        let fullyRefunded = try makePaymentScreenshot(paymentStatus: "refunded", transactionsJSON: "[]")
        let text = HoloVisionExtractionService.shared.rejectionText(for: fullyRefunded)
        XCTAssertTrue(text?.contains("全额退款") == true, "实际文案：\(text ?? "nil")")
        XCTAssertFalse(text?.contains("认出金额") == true, "不得误导用户重拍")
    }

    @MainActor
    func testPartialRefundNetExpenseDecodesAndIsNotRejected() throws {
        // 部分退款：后端已算好净支出 3661.10 并把方向归一为 expense，新增 originalAmount/refundedAmount 不破坏解码
        let json = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"payment_screenshot","confidence":0.95,"paymentStatus":"completed","paymentStatusOriginalText":"已退款(¥1338.90)","summary":null,"merchant":"解放军第九医学中心-消费","paidAt":"2026-08-03","paymentChannel":"工商银行储蓄卡1060","currency":"CNY","amountOriginalText":"-5000.00","items":[],"transactions":[{"type":"expense","amount":3661.1,"originalAmount":5000,"refundedAmount":1338.9,"note":"解放军第九医学中心-消费","date":"2026-08-03","amountOriginalText":"¥5000.00（已退¥1338.90）","paymentChannel":"工商银行储蓄卡1060","confidence":{"amount":0.98,"direction":0.98,"paymentStatus":0.96,"date":0.96,"merchant":0.95,"paymentChannel":0.97},"categoryCandidate":"解放军第九医学中心-消费","normalizedCategoryCandidate":"医疗","semanticCategoryHint":"医疗","transfer":null}],"rejectReason":null},"guards":[]}
        """
        let understanding = try decode(json).understanding
        XCTAssertNil(HoloVisionExtractionService.shared.rejectionText(for: understanding), "部分退款净支出是正常可记账账单，不得拒识")
        XCTAssertEqual(understanding.transactions.count, 1)
        XCTAssertEqual(understanding.transactions[0].amount, 3661.1)
        XCTAssertFalse(understanding.transactions[0].isIncome, "必须记支出")
        XCTAssertEqual(
            understanding.transactions[0].amountOriginalText, "¥5000.00（已退¥1338.90）",
            "票面脚注直接露出核算依据"
        )
    }

    // MARK: - 转账/红包（契约 v4，2026-11-06 开放 A 类）

    private func makeTransfer(paymentStatus: String = "completed", transactionsJSON: String) throws -> HoloVisionUnderstanding {
        let json = """
        {"ok":true,"understanding":{"schemaVersion":4,"imageType":"personal_transfer","confidence":0.94,"paymentStatus":"\(paymentStatus)","summary":null,"merchant":"王小明","paidAt":"2026-11-02","paymentChannel":"微信零钱","currency":"CNY","amountOriginalText":"¥200.00","items":[],"transactions":\(transactionsJSON),"rejectReason":null},"guards":[]}
        """
        return try decode(json).understanding
    }

    @MainActor
    func testStage2TextDescribesTransferCounterpartyAndNote() throws {
        let understanding = try makeTransfer(transactionsJSON: """
        [{"type":"expense","amount":200,"note":"生活费","date":"2026-11-02","transfer":{"kind":"transfer","counterparty":"王小明","counterpartyAccount":null,"awaitingReceipt":true}},
         {"type":"income","amount":18.8,"note":null,"date":null,"transfer":{"kind":"red_packet","counterparty":"周婷","counterpartyAccount":null,"awaitingReceipt":false}}]
        """)
        XCTAssertTrue(understanding.isBillable)
        let text = HoloVisionExtractionService.shared.stage2Text(for: understanding, caption: nil)
        XCTAssertTrue(text.contains("转账给「王小明」"), "转出必须说清对方，记账管道才会落到转账科目")
        XCTAssertTrue(text.contains("说明「生活费」"), "转账说明单独给出")
        XCTAssertFalse(text.contains("商户「生活费」"), "旧拼法会把转账说明当商户、丢掉对方名")
        XCTAssertTrue(text.contains("收到「周婷」的红包"), "收红包的方向与对方必须出现")
    }

    @MainActor
    func testPersonalTransferWithoutTransactionsExplainsByStatus() throws {
        let service = HoloVisionExtractionService.shared
        let returned = try makeTransfer(paymentStatus: "refunded", transactionsJSON: "[]")
        XCTAssertTrue(service.rejectionText(for: returned)?.contains("退回") == true, "已退回要说清楚，而不是「没找到能记的账」")
        let unreadable = try makeTransfer(paymentStatus: "completed", transactionsJSON: "[]")
        XCTAssertTrue(service.rejectionText(for: unreadable)?.contains("看得清金额") == true, "没退回却没交易 = 没认出金额")
    }

    @MainActor
    func testOwnAccountTransfersAreRemovedAndAllOwnBecomesFundMove() throws {
        let ownCard = #"{"type":"expense","amount":1000,"note":null,"date":null,"transfer":{"kind":"transfer","counterparty":"我","counterpartyAccount":"招商银行(1234)","awaitingReceipt":false}}"#
        let toFriend = #"{"type":"expense","amount":200,"note":null,"date":null,"transfer":{"kind":"transfer","counterparty":"王小明","counterpartyAccount":null,"awaitingReceipt":false}}"#
        let isOwn: (String?) -> Bool = { $0?.contains("1234") == true }

        var mixed = try makeTransfer(transactionsJSON: "[\(ownCard),\(toFriend)]")
        XCTAssertEqual(mixed.removeOwnAccountTransfers(isOwnAccount: isOwn), 1)
        XCTAssertEqual(mixed.imageType, "personal_transfer", "还有真实转账时图型不变")
        XCTAssertEqual(mixed.transactions.map(\.amount), [200])

        var ownOnly = try makeTransfer(transactionsJSON: "[\(ownCard)]")
        XCTAssertEqual(ownOnly.removeOwnAccountTransfers(isOwnAccount: isOwn), 1)
        XCTAssertEqual(ownOnly.imageType, "transfer_screenshot", "全是转给自己 = 自己账户之间挪钱")
        XCTAssertTrue(HoloVisionExtractionService.shared.rejectionText(for: ownOnly)?.contains("资金挪动") == true)

        var receipt = try makeReceipt()
        XCTAssertEqual(receipt.removeOwnAccountTransfers(isOwnAccount: { _ in true }), 0, "非转账图型不受影响")
        XCTAssertEqual(receipt.transactions.count, 1)
    }

    func testAwaitingReceiptHintFollowsDirection() {
        XCTAssertTrue(HoloVisionTransferInfo.awaitingReceiptHint(isIncome: false).contains("对方还没收款"))
        XCTAssertTrue(HoloVisionTransferInfo.awaitingReceiptHint(isIncome: true).contains("你还没收款"))
    }
}

#else
@main
private struct HoloVisionStandaloneLauncher {
    static func main() async throws {
        VisionStandaloneTests().testCompressedJPEGKeepsUnderBudgetAndDecodable()
        VisionStandaloneTests().testVisionImageStoreRoundtrip()
    }
}
#endif
