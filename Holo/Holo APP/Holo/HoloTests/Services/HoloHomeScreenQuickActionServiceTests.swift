//
//  HoloHomeScreenQuickActionServiceTests.swift
//  HoloTests
//
//  桌面长按快捷操作（Home Screen Quick Actions）单测：
//  覆盖 4 项数量上限、顺序、iOS 原生线性图标、隐私友好动态副标题与深链路由。
//

import UIKit
import XCTest
@testable import Holo

@MainActor
final class HoloHomeScreenQuickActionServiceTests: XCTestCase {

    override func tearDown() {
        DeepLinkState.shared.pendingTarget = nil
        super.tearDown()
    }

    func testAllQuickActionsRespectIOSSystemLimitAndOrder() {
        let items = HoloHomeScreenQuickActionService.buildShortcutItems(snapshot: .empty)

        XCTAssertEqual(items.count, 4, "iOS 桌面长按快捷菜单上限为 4 项")
        XCTAssertEqual(
            items.map(\.type),
            [
                "com.holo.shortcut.addTransaction",
                "com.holo.shortcut.voiceAI",
                "com.holo.shortcut.recordThought",
                "com.holo.shortcut.addTask",
            ]
        )
        XCTAssertEqual(
            HoloHomeScreenQuickAction.allCases.map(\.systemImageName),
            [
                "yensign.circle",
                "waveform",
                "square.and.pencil",
                "checklist",
            ]
        )
    }

    func testEmptySnapshotUsesFallbackSubtitles() {
        let items = HoloHomeScreenQuickActionService.buildShortcutItems(snapshot: .empty)

        XCTAssertEqual(items[0].localizedTitle, "记一笔")
        XCTAssertEqual(items[0].localizedSubtitle, "快速记录收支")
        XCTAssertEqual(items[1].localizedTitle, "语音问 Holo")
        XCTAssertEqual(items[1].localizedSubtitle, "直接开口说")
        XCTAssertEqual(items[2].localizedTitle, "写想法")
        XCTAssertEqual(items[2].localizedSubtitle, "捕捉此刻灵感")
        XCTAssertEqual(items[3].localizedTitle, "加待办")
        XCTAssertEqual(items[3].localizedSubtitle, "记下要做的事")
    }

    func testDynamicSubtitlesShowCountsWithoutExposingAmounts() {
        let snapshot = HoloHomeScreenQuickActionSnapshot(
            todayTransactionCount: 3,
            todayRemainingTaskCount: 5
        )
        let items = HoloHomeScreenQuickActionService.buildShortcutItems(snapshot: snapshot)

        XCTAssertEqual(items[0].localizedSubtitle, "今日已记 3 笔")
        XCTAssertFalse(items[0].localizedSubtitle?.contains("¥") ?? false)
        XCTAssertEqual(items[1].localizedSubtitle, "直接开口说")
        XCTAssertEqual(items[2].localizedSubtitle, "捕捉此刻灵感")
        XCTAssertEqual(items[3].localizedSubtitle, "今日剩余 5 项未完成")
    }

    func testResolveTargetMapsEachShortcutToExpectedDeepLink() {
        XCTAssertEqual(
            HoloHomeScreenQuickActionService.resolveTarget(forType: "com.holo.shortcut.addTransaction"),
            .addTransaction
        )
        XCTAssertEqual(
            HoloHomeScreenQuickActionService.resolveTarget(forType: "com.holo.shortcut.voiceAI"),
            .ai(voiceInput: true)
        )
        XCTAssertEqual(
            HoloHomeScreenQuickActionService.resolveTarget(forType: "com.holo.shortcut.recordThought"),
            .recordThought
        )
        XCTAssertEqual(
            HoloHomeScreenQuickActionService.resolveTarget(forType: "com.holo.shortcut.addTask"),
            .addTask
        )
        XCTAssertNil(
            HoloHomeScreenQuickActionService.resolveTarget(forType: "com.holo.shortcut.unknown")
        )
    }

    func testHandleShortcutItemRoutesThroughDeepLinkState() {
        let item = HoloHomeScreenQuickAction.voiceAI.makeShortcutItem(snapshot: .empty)
        let handled = HoloHomeScreenQuickActionService.shared.handle(item)

        XCTAssertTrue(handled)
        XCTAssertEqual(DeepLinkState.shared.pendingTarget, .ai(voiceInput: true))

        let unknownItem = UIApplicationShortcutItem(
            type: "com.holo.shortcut.invalid",
            localizedTitle: "未知"
        )
        XCTAssertFalse(HoloHomeScreenQuickActionService.shared.handle(unknownItem))
    }
}
