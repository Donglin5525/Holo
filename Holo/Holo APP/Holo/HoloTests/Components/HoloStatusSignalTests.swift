//
//  HoloStatusSignalTests.swift
//  HoloTests
//
//  方向二「行内字标 + 异常独占胶囊」轻标注原语与卡片字段透传单元测试。
//

import XCTest
@testable import Holo

final class HoloStatusSignalTests: XCTestCase {

    func testSelectorEmptyInput() {
        let selection = HoloStatusSignalSelector.select(from: [])
        XCTAssertTrue(selection.isEmpty)
        XCTAssertEqual(selection.visible, [])
        XCTAssertEqual(selection.overflowCount, 0)
    }

    func testSelectorPlacesP0BeforeP1RegardlessOfInputOrder() {
        let p1a = HoloStatusSignal(id: "repeat", priority: .p1Active, tone: .neutral, text: "每周")
        let p1b = HoloStatusSignal(id: "range", priority: .p1Active, tone: .info, text: "14:00–15:30")
        let p0 = HoloStatusSignal(id: "auth", priority: .p0Exception, tone: .warning, text: "强提醒·待授权")

        let selection = HoloStatusSignalSelector.select(from: [p1a, p1b, p0], maxVisible: 2)
        XCTAssertEqual(selection.visible.map(\.id), ["auth", "repeat"])
        XCTAssertEqual(selection.overflowCount, 1)
    }

    func testSelectorDeduplicatesByID() {
        let first = HoloStatusSignal(id: "installment", priority: .p1Active, tone: .info, text: "分12期")
        let dup = HoloStatusSignal(id: "installment", priority: .p1Active, tone: .info, text: "分6期")
        let project = HoloStatusSignal(id: "project", priority: .p1Active, tone: .neutral, text: "居家焕新")

        let selection = HoloStatusSignalSelector.select(from: [first, dup, project], maxVisible: 2)
        XCTAssertEqual(selection.visible.count, 2)
        XCTAssertEqual(selection.visible.first?.text, "分12期")
        XCTAssertEqual(selection.overflowCount, 0)
    }

    func testStrongReminderSignalDisabledReturnsNil() {
        let result = HoloStatusSignalFormatter.strongReminderSignal(
            enabled: false,
            authStatusIsAuthorized: false,
            isPlatformSupported: true
        )
        XCTAssertNil(result)
    }

    func testStrongReminderSignalUnsupportedPlatformNeverWarns() {
        let result = HoloStatusSignalFormatter.strongReminderSignal(
            enabled: true,
            authStatusIsAuthorized: false,
            isPlatformSupported: false
        )
        XCTAssertNil(result)
    }

    func testStrongReminderSignalUnauthorizedIsP0Exception() {
        let result = HoloStatusSignalFormatter.strongReminderSignal(
            enabled: true,
            authStatusIsAuthorized: false,
            isPlatformSupported: true
        )
        XCTAssertEqual(result?.signal.priority, .p0Exception)
        XCTAssertEqual(result?.signal.tone, .warning)
        XCTAssertEqual(result?.needsAuthorizationAction, true)
    }

    func testStrongReminderSignalAuthorizedIsP1InfoWithOptionalTime() {
        let result = HoloStatusSignalFormatter.strongReminderSignal(
            enabled: true,
            authStatusIsAuthorized: true,
            isPlatformSupported: true,
            timeSuffix: "07:15"
        )
        XCTAssertEqual(result?.signal.priority, .p1Active)
        XCTAssertEqual(result?.signal.tone, .info)
        XCTAssertEqual(result?.signal.text, "强提醒 07:15")
        XCTAssertEqual(result?.needsAuthorizationAction, false)
    }

    func testShortRepeatLabelCompressesLongDescriptions() {
        XCTAssertEqual(HoloStatusSignalFormatter.shortRepeatLabel(from: "每周周一、周三、周五，直到12月31日"), "每周")
        XCTAssertEqual(HoloStatusSignalFormatter.shortRepeatLabel(from: "工作日"), "工作日")
        XCTAssertEqual(HoloStatusSignalFormatter.shortRepeatLabel(from: "每隔 2 周"), "每两周")
        XCTAssertEqual(HoloStatusSignalFormatter.shortRepeatLabel(from: "每天，重复10次"), "每天")
        XCTAssertEqual(HoloStatusSignalFormatter.shortRepeatLabel(from: "每隔 3 天"), "每3天")
        XCTAssertNil(HoloStatusSignalFormatter.shortRepeatLabel(from: "   "))
    }

    func testChatCardDataParsesTransactionProjectAndAnniversaryFields() {
        let txCard = ChatCardData.from(
            intent: .recordExpense,
            data: [
                "amount": "1280.00",
                "note": "山姆采购",
                "financeProjectName": "居家焕新",
                "confirmationStatus": "confirmed"
            ]
        )
        if case .transaction(let tx) = txCard {
            XCTAssertEqual(tx.financeProjectName, "居家焕新")
        } else {
            XCTFail("Expected transaction card")
        }

        let annivCard = ChatCardData.from(
            intent: .createAnniversary,
            data: [
                "anniversaryTitle": "妈妈生日",
                "anniversaryDate": "农历八月初五",
                "typeCandidate": "birthday",
                "repeatYearly": "true",
                "reminderEnabled": "true",
                "reminderDaysBefore": "3",
                "generateTask": "true",
                "confirmationStatus": "confirmed"
            ]
        )
        if case .anniversary(let anniv) = annivCard {
            XCTAssertTrue(anniv.isLunar)
            XCTAssertEqual(anniv.repeatYearly, true)
            XCTAssertTrue(anniv.reminderEnabled)
            XCTAssertEqual(anniv.reminderDaysBefore, 3)
            XCTAssertTrue(anniv.generateTask)
        } else {
            XCTFail("Expected anniversary card")
        }
    }
}
