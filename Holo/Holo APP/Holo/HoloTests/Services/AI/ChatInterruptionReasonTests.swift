//
//  ChatInterruptionReasonTests.swift
//  HoloTests
//
//  聊天中断原因归类（2026-12-22 P2-08）：把一次失败的请求归到受控枚举，供上报与指标汇总。
//

import XCTest
@testable import Holo

final class ChatInterruptionReasonTests: XCTestCase {
    func testNetworkErrorsMapToNetwork() {
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed] {
            XCTAssertEqual(ChatInterruptionReason.classify(error: URLError(code)), .network, "\(code)")
        }
        XCTAssertEqual(ChatInterruptionReason.classify(error: APIError.networkUnavailable), .network)
        XCTAssertEqual(ChatInterruptionReason.classify(error: APIError.timeout), .network)
    }

    func testCancellationMapsToUnknownSourceNotToUserStop() {
        // 只有停止键 / 插话才记 user_stop / superseded；别处的取消来源不明，不得冒充主动停止
        XCTAssertEqual(ChatInterruptionReason.classify(error: URLError(.cancelled)), .cancelledUnknown)
        XCTAssertEqual(ChatInterruptionReason.classify(error: CancellationError()), .cancelledUnknown)
        XCTAssertEqual(ChatInterruptionReason.classify(error: APIError.cancelled), .cancelledUnknown)
    }

    func testServerAndQuotaErrorsMapAccordingly() {
        XCTAssertEqual(ChatInterruptionReason.classify(error: APIError.serverError("bad gateway")), .server)
        XCTAssertEqual(ChatInterruptionReason.classify(error: APIError.backendError(statusCode: 502, code: "UPSTREAM_ERROR", message: "", requestId: nil)), .server)
        XCTAssertEqual(ChatInterruptionReason.classify(error: NSError(domain: "holo", code: 1)), .server)
    }

    func testRawValuesAreStableControlledEnums() {
        XCTAssertEqual(ChatInterruptionReason.userStop.rawValue, "user_stop")
        XCTAssertEqual(ChatInterruptionReason.superseded.rawValue, "superseded")
        XCTAssertEqual(ChatInterruptionReason.clientTimeout.rawValue, "client_timeout")
        for reason in [ChatInterruptionReason.userStop, .superseded, .clientTimeout, .quota, .network, .server, .cancelledUnknown] {
            XCTAssertTrue(reason.rawValue.range(of: "^[a-z_]{1,32}$", options: .regularExpression) != nil, "服务端只接受小写下划线枚举：\(reason.rawValue)")
        }
    }
}
