//
//  VisionCaptureContractTests.swift
//  HoloTests
//
//  全能截图捕捉 · 跨端契约测试（POST /v1/ai/vision/capture）
//  变更义务：
//  - 响应形状真源在 HoloBackend/src/app.js (L2077-L2085) 与 HoloBackend/src/vision/captureContract.js (L271-L283)；
//  - 改任一端必须同步另一端与本文件；禁止为了让测试变绿而单方面修改字面量迁就 iOS 模型。
//

import XCTest
@testable import Holo

@MainActor
final class VisionCaptureContractTests: XCTestCase {

    private let decoder = JSONDecoder()

    func testDecodePureBillResponse() throws {
        // 真源：app.js L2077-L2085 + captureContract.js L271-L283
        let json = """
        {
          "ok": true,
          "capture": {
            "schemaVersion": 5,
            "captureIntent": "bill",
            "imageType": "payment_screenshot",
            "confidence": 0.96,
            "rejectReason": null,
            "billing": {
              "paymentStatus": "completed",
              "paymentStatusOriginalText": "支付成功",
              "currency": "CNY",
              "merchant": "街角手工咖啡",
              "paidAt": "2026-11-30",
              "paymentChannel": "微信零钱",
              "amountOriginalText": "¥38.00",
              "transactions": [
                {
                  "type": "expense",
                  "amount": 38,
                  "note": "手工咖啡",
                  "date": "2026-11-30",
                  "amountOriginalText": "¥38.00",
                  "paymentChannel": "微信零钱",
                  "confidence": {
                    "amount": 0.99,
                    "direction": 0.99,
                    "paymentStatus": 0.98,
                    "date": 0.95,
                    "merchant": 0.96,
                    "paymentChannel": 0.97
                  },
                  "categoryCandidate": "街角手工咖啡",
                  "normalizedCategoryCandidate": "咖啡",
                  "semanticCategoryHint": "餐饮",
                  "transfer": null
                }
              ]
            },
            "tasks": [],
            "thought": null
          },
          "guards": [],
          "automationPolicy": {
            "autoCommitAllowed": false,
            "policyVersion": "v2"
          }
        }
        """

        let response = try decoder.decode(HoloVisionCaptureResponse.self, from: Data(json.utf8))
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.capture.schemaVersion, 5)
        XCTAssertEqual(response.capture.captureIntent, "bill")
        XCTAssertEqual(response.capture.billing.transactions.count, 1)
        XCTAssertEqual(response.capture.billing.transactions.first?.amount, 38)
        XCTAssertEqual(response.capture.billing.transactions.first?.paymentChannel, "微信零钱")
        XCTAssertTrue(response.capture.tasks.isEmpty)
        XCTAssertNil(response.capture.thought)
        XCTAssertEqual(response.automationPolicy?.autoCommitAllowed, false)
    }

    // MARK: - 契约 v5（2026-12-02 用户实报）：部分退款净支出 + 全额退款不记账

    func testDecodePartialRefundNetExpense() throws {
        // 真源：understandingContract.js normalizeUnderstanding 部分退款后处理 + app.js /v1/ai/vision/capture
        // 模型按旧口径输出 income 1338.9，服务端按 originalAmount/refundedAmount 复算成支出 3661.10
        let json = """
        {
          "ok": true,
          "capture": {
            "schemaVersion": 5,
            "captureIntent": "bill",
            "imageType": "payment_screenshot",
            "confidence": 0.95,
            "rejectReason": null,
            "billing": {
              "paymentStatus": "completed",
              "paymentStatusOriginalText": "已退款(¥1338.90)",
              "currency": "CNY",
              "merchant": "解放军第九医学中心-消费",
              "paidAt": "2026-08-03",
              "paymentChannel": "工商银行储蓄卡1060",
              "amountOriginalText": "-5000.00",
              "transactions": [
                {
                  "type": "expense",
                  "amount": 3661.1,
                  "originalAmount": 5000,
                  "refundedAmount": 1338.9,
                  "note": "解放军第九医学中心-消费",
                  "date": "2026-08-03",
                  "amountOriginalText": "¥5000.00（已退¥1338.90）",
                  "paymentChannel": "工商银行储蓄卡1060",
                  "confidence": {
                    "amount": 0.98,
                    "direction": 0.98,
                    "paymentStatus": 0.96,
                    "date": 0.96,
                    "merchant": 0.95,
                    "paymentChannel": 0.97
                  },
                  "categoryCandidate": "解放军第九医学中心-消费",
                  "normalizedCategoryCandidate": "医疗",
                  "semanticCategoryHint": "医疗",
                  "transfer": null
                }
              ]
            },
            "tasks": [],
            "thought": null
          },
          "guards": [],
          "automationPolicy": { "autoCommitAllowed": false, "policyVersion": "v2" }
        }
        """
        let response = try decoder.decode(HoloVisionCaptureResponse.self, from: Data(json.utf8))
        let transaction = try XCTUnwrap(response.capture.billing.transactions.first)
        XCTAssertEqual(transaction.amount, 3661.1, "服务端已按分精确复算 5000 - 1338.90")
        XCTAssertFalse(transaction.isIncome, "部分退款必须记支出")
        XCTAssertEqual(transaction.amountOriginalText, "¥5000.00（已退¥1338.90）")
        XCTAssertEqual(response.capture.billing.paymentStatus, "completed", "仅含部分退款净支出时服务端归一为 completed")
    }

    func testDecodeFullyRefundedBillRejectsWithReason() throws {
        // 全额退款：服务端清空交易、置 refunded，并给「已全额退款」拒识文案
        let json = """
        {
          "ok": true,
          "capture": {
            "schemaVersion": 5,
            "captureIntent": "reject",
            "imageType": "payment_screenshot",
            "confidence": 0.95,
            "rejectReason": "这笔订单已全额退款，不用记账",
            "billing": {
              "paymentStatus": "refunded",
              "paymentStatusOriginalText": "已退款(¥299.00)",
              "currency": "CNY",
              "merchant": "蓝牙耳机订单",
              "paidAt": "2026-08-01",
              "paymentChannel": null,
              "amountOriginalText": "-299.00",
              "transactions": []
            },
            "tasks": [],
            "thought": null
          },
          "guards": [],
          "automationPolicy": { "autoCommitAllowed": false, "policyVersion": "v2" }
        }
        """
        let response = try decoder.decode(HoloVisionCaptureResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.capture.captureIntent, "reject")
        XCTAssertEqual(response.capture.billing.paymentStatus, "refunded")
        XCTAssertTrue(response.capture.billing.transactions.isEmpty)
        XCTAssertEqual(response.capture.rejectReason, "这笔订单已全额退款，不用记账")
    }

    func testDecodePureTaskWithSubtasksAndPlannedRange() throws {
        let json = """
        {
          "ok": true,
          "capture": {
            "schemaVersion": 5,
            "captureIntent": "task",
            "imageType": "chat_action",
            "confidence": 0.93,
            "rejectReason": null,
            "billing": {
              "paymentStatus": "unknown",
              "paymentStatusOriginalText": null,
              "currency": "CNY",
              "merchant": null,
              "paidAt": null,
              "paymentChannel": null,
              "amountOriginalText": null,
              "transactions": []
            },
            "tasks": [
              {
                "title": "周五前提交 Q4 复盘文档",
                "notes": "同步设计稿与营收数据",
                "dueDate": "2026-12-04",
                "dueDateOriginalText": "周五下班前",
                "isAllDay": false,
                "plannedStart": "2026-12-04T14:00",
                "plannedEnd": "2026-12-04T15:30",
                "subtasks": ["整理营收数据图", "附上首页设计稿"],
                "sourceQuote": "林经理：周五下班前把 Q4 复盘文档发我",
                "confidence": {
                  "intent": 0.94,
                  "title": 0.95,
                  "time": 0.88
                }
              }
            ],
            "thought": null
          },
          "guards": [],
          "automationPolicy": {
            "autoCommitAllowed": false,
            "policyVersion": "v2"
          }
        }
        """

        let response = try decoder.decode(HoloVisionCaptureResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.capture.captureIntent, "task")
        XCTAssertEqual(response.capture.tasks.count, 1)
        let task = try XCTUnwrap(response.capture.tasks.first)
        XCTAssertEqual(task.title, "周五前提交 Q4 复盘文档")
        XCTAssertEqual(task.subtasks, ["整理营收数据图", "附上首页设计稿"])
        XCTAssertEqual(task.plannedStart, "2026-12-04T14:00")
        XCTAssertEqual(task.confidence.intent, 0.94)
    }

    func testDecodePureThoughtResponse() throws {
        let json = """
        {
          "ok": true,
          "capture": {
            "schemaVersion": 5,
            "captureIntent": "thought",
            "imageType": "article_clip",
            "confidence": 0.95,
            "rejectReason": null,
            "billing": {
              "paymentStatus": "unknown",
              "paymentStatusOriginalText": null,
              "currency": "CNY",
              "merchant": null,
              "paidAt": null,
              "paymentChannel": null,
              "amountOriginalText": null,
              "transactions": []
            },
            "tasks": [],
            "thought": {
              "title": "设计的克制",
              "content": "好的工具不是把所有按钮摊在桌面上，而是在你伸手的那一秒刚好接住你。",
              "sourceHint": "微信读书",
              "keepOriginalImage": true,
              "confidence": {
                "intent": 0.96,
                "content": 0.95
              }
            }
          },
          "guards": [],
          "automationPolicy": {
            "autoCommitAllowed": true,
            "policyVersion": "v2"
          }
        }
        """

        let response = try decoder.decode(HoloVisionCaptureResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.capture.captureIntent, "thought")
        let thought = try XCTUnwrap(response.capture.thought)
        XCTAssertEqual(thought.title, "设计的克制")
        XCTAssertTrue(thought.keepOriginalImage)
        XCTAssertEqual(thought.confidence.content, 0.95)
    }

    func testDecodeMixedTrainTicketAndRejectResponse() throws {
        let mixedJson = """
        {
          "ok": true,
          "capture": {
            "schemaVersion": 5,
            "captureIntent": "mixed",
            "imageType": "mixed",
            "confidence": 0.93,
            "rejectReason": null,
            "billing": {
              "paymentStatus": "completed",
              "paymentStatusOriginalText": "出票成功",
              "currency": "CNY",
              "merchant": "铁路12306",
              "paidAt": "2026-11-30",
              "paymentChannel": "招商信用卡3088",
              "amountOriginalText": "¥553.00",
              "transactions": [
                {
                  "type": "expense",
                  "amount": 553,
                  "note": "G123 北京南→上海虹桥",
                  "date": "2026-11-30",
                  "amountOriginalText": "¥553.00",
                  "paymentChannel": "招商信用卡3088",
                  "confidence": {
                    "amount": 0.98,
                    "direction": 0.98,
                    "paymentStatus": 0.97,
                    "date": 0.95,
                    "merchant": 0.95,
                    "paymentChannel": 0.95
                  },
                  "categoryCandidate": "铁路12306",
                  "normalizedCategoryCandidate": "高铁",
                  "semanticCategoryHint": "交通",
                  "transfer": null
                }
              ]
            },
            "tasks": [
              {
                "title": "乘坐 G123 前往上海虹桥",
                "notes": null,
                "dueDate": "2026-12-05",
                "dueDateOriginalText": "12-05 14:30",
                "isAllDay": false,
                "plannedStart": "2026-12-05T14:30",
                "plannedEnd": "2026-12-05T18:48",
                "subtasks": [],
                "sourceQuote": null,
                "confidence": { "intent": 0.95, "title": 0.96, "time": 0.95 }
              }
            ],
            "thought": null
          },
          "guards": [
            { "field": "currency", "reason": "foreign_settled_in_cny_allowed" }
          ],
          "automationPolicy": {
            "autoCommitAllowed": false,
            "policyVersion": "v2"
          }
        }
        """

        let mixed = try decoder.decode(HoloVisionCaptureResponse.self, from: Data(mixedJson.utf8))
        XCTAssertEqual(mixed.capture.captureIntent, "mixed")
        XCTAssertEqual(mixed.capture.billing.transactions.count, 1)
        XCTAssertEqual(mixed.capture.tasks.count, 1)
        XCTAssertEqual(mixed.guards?.first?.reason, "foreign_settled_in_cny_allowed")

        let rejectJson = """
        {
          "ok": true,
          "capture": {
            "schemaVersion": 5,
            "captureIntent": "reject",
            "imageType": "unrelated",
            "confidence": 0.91,
            "rejectReason": "这张截图里没有可识别的账单、待办或想法内容",
            "billing": {
              "paymentStatus": "unknown",
              "paymentStatusOriginalText": null,
              "currency": "CNY",
              "merchant": null,
              "paidAt": null,
              "paymentChannel": null,
              "amountOriginalText": null,
              "transactions": []
            },
            "tasks": [],
            "thought": null
          },
          "guards": [],
          "automationPolicy": {
            "autoCommitAllowed": false,
            "policyVersion": "v2"
          }
        }
        """

        let rejected = try decoder.decode(HoloVisionCaptureResponse.self, from: Data(rejectJson.utf8))
        XCTAssertEqual(rejected.capture.captureIntent, "reject")
        XCTAssertEqual(rejected.capture.rejectReason, "这张截图里没有可识别的账单、待办或想法内容")
    }

    // MARK: - 一期 M1（2026-12-20）：全能截图捕捉透传购物小账明细（字面量来自后端 normalizeCapture 实测输出原文）

    func testDecodeCaptureReceiptDetailVerbatimFromBackend() throws {
        let json = """
        {"ok":true,"capture":{"schemaVersion":5,"captureIntent":"bill","imageType":"receipt","confidence":0.95,"rejectReason":null,"billing":{"paymentStatus":"completed","paymentStatusOriginalText":"支付成功","currency":"CNY","merchant":"山姆会员店","paidAt":"2026-12-20","paymentChannel":"招商信用卡","amountOriginalText":"¥48.80","transactions":[{"type":"expense","amount":48.8,"originalAmount":null,"refundedAmount":null,"note":"山姆会员店","date":"2026-12-20","amountOriginalText":"¥48.80","paymentChannel":"招商信用卡","confidence":{"amount":0.99,"direction":0.99,"paymentStatus":0.98,"date":0.95,"merchant":0.96,"paymentChannel":0.97},"categoryCandidate":"山姆会员店","normalizedCategoryCandidate":"超市","semanticCategoryHint":"购物","transfer":null,"receiptDetail":{"merchant":"山姆会员店","listTotal":48.8,"shippingFee":0,"discountTotal":0,"paidTotal":48.8,"allocationMode":"exact","residualAmount":0,"warningReason":null,"items":[{"index":0,"rawName":"MM鲜牛奶","normalizedName":"鲜牛奶","brand":null,"specText":"2L","standardAmount":2000,"standardUnit":"ml","quantity":1,"listAmount":22.9,"paidAmount":22.9,"unitPricePerStandard":11.45,"unitPriceLabel":"¥11.45/L","categoryCandidate":"鲜牛奶","normalizedCategoryCandidate":null,"semanticCategoryHint":null,"attributeTags":["fresh_dairy"],"needsReview":false,"reviewHint":null},{"index":1,"rawName":"可生食鲜鸡蛋","normalizedName":"鲜鸡蛋","brand":null,"specText":"30枚","standardAmount":30,"standardUnit":"pcs","quantity":1,"listAmount":25.9,"paidAmount":25.9,"unitPricePerStandard":0.86,"unitPriceLabel":"¥0.86/枚","categoryCandidate":"鲜鸡蛋","normalizedCategoryCandidate":null,"semanticCategoryHint":null,"attributeTags":["egg_tofu"],"needsReview":false,"reviewHint":null}]}}]},"tasks":[],"thought":null},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v2"}}
        """
        let response = try decoder.decode(HoloVisionCaptureResponse.self, from: Data(json.utf8))
        let detail = try XCTUnwrap(response.capture.billing.transactions.first?.receiptDetail)
        XCTAssertEqual(detail.allocationMode, "exact")
        XCTAssertEqual(detail.items.count, 2)
        XCTAssertEqual(detail.items[0].unitPriceLabel, "¥11.45/L")
        XCTAssertEqual(detail.items[1].unitPriceLabel, "¥0.86/枚")
    }

    func testDecodeCaptureCanonicalItemAndEncodeKnownItemsHint() throws {
        let json = """
        {"ok":true,"capture":{"schemaVersion":5,"captureIntent":"bill","imageType":"payment_screenshot","confidence":0.96,"rejectReason":null,"billing":{"paymentStatus":"completed","paymentStatusOriginalText":"支付成功","currency":"CNY","merchant":"天猫超市","paidAt":"2026-12-25","paymentChannel":"微信零钱","amountOriginalText":"¥106.57","transactions":[{"type":"expense","amount":106.57,"originalAmount":null,"refundedAmount":null,"note":"PIDAN木薯猫砂","canonicalItem":"猫砂","date":"2026-12-25","amountOriginalText":"¥106.57","paymentChannel":"微信零钱","confidence":{"amount":0.99,"direction":0.99,"paymentStatus":0.98,"date":0.96,"merchant":0.95,"paymentChannel":0.97},"categoryCandidate":"猫砂","normalizedCategoryCandidate":"宠物","semanticCategoryHint":"宠物","transfer":null,"receiptDetail":null}]},"tasks":[],"thought":null},"guards":[],"automationPolicy":{"autoCommitAllowed":false,"policyVersion":"v2"}}
        """
        let response = try decoder.decode(HoloVisionCaptureResponse.self, from: Data(json.utf8))
        let tx = try XCTUnwrap(response.capture.billing.transactions.first)
        XCTAssertEqual(tx.note, "PIDAN木薯猫砂")
        XCTAssertEqual(tx.canonicalItem, "猫砂")

        let req = HoloVisionCaptureRequest(image: "<jpeg>", text: nil, enabledDomains: ["bill"], knownItemsHint: "棉签、猫砂")
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(req), encoding: .utf8))
        XCTAssertTrue(encoded.contains("\"knownItemsHint\":\"棉签、猫砂\""))
    }
}
