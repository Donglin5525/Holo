//
//  HoloAdaptiveLayoutDecisionTests.swift
//  HoloTests
//
//  iPad 纸本工作台 v3 外壳 / 弹层的纯决策（HoloAdaptiveLayout）。
//  锁三件事：侧边栏壳层判定（iPhone 恒 false、iPad 恒 true）、
//  弹层限宽门控（iPad 紧凑分屏不退成全宽）、锚定弹层的呈现方式（regular popover / 其余 sheet）。
//

import SwiftUI
import XCTest
@testable import Holo

final class HoloAdaptiveLayoutDecisionTests: XCTestCase {

    // MARK: - 侧边栏壳层判定

    func test_iPad设备恒走侧边栏壳层_含紧凑分屏() {
        XCTAssertTrue(HoloAdaptiveLayout.usesSidebarShell(isPad: true, isRegularWidth: true), "iPad 全屏")
        XCTAssertTrue(HoloAdaptiveLayout.usesSidebarShell(isPad: true, isRegularWidth: false), "iPad 分屏窄窗（compact）")
    }

    func test_非iPad设备只在regular宽度走壳层() {
        XCTAssertFalse(HoloAdaptiveLayout.usesSidebarShell(isPad: false, isRegularWidth: false), "iPhone（恒 compact）")
        XCTAssertTrue(HoloAdaptiveLayout.usesSidebarShell(isPad: false, isRegularWidth: true), "regular 宽度")
    }

    // MARK: - 弹层限宽门控

    func test_iPad任意sizeClass都限宽() {
        XCTAssertTrue(HoloAdaptiveLayout.constrainsSheetWidth(isPad: true, isRegularWidth: true), "iPad 全屏")
        XCTAssertTrue(HoloAdaptiveLayout.constrainsSheetWidth(isPad: true, isRegularWidth: false), "iPad 紧凑分屏")
    }

    func test_非iPad设备限宽与否只看regular宽度() {
        XCTAssertFalse(HoloAdaptiveLayout.constrainsSheetWidth(isPad: false, isRegularWidth: false), "iPhone 直通")
        XCTAssertTrue(HoloAdaptiveLayout.constrainsSheetWidth(isPad: false, isRegularWidth: true), "regular 宽度限宽")
    }

    // MARK: - 锚定弹层呈现方式

    func test_regular宽度用popover_其余回落sheet() {
        XCTAssertEqual(HoloAdaptiveLayout.anchoredPresentationStyle(isRegularWidth: true), .popover)
        XCTAssertEqual(HoloAdaptiveLayout.anchoredPresentationStyle(isRegularWidth: false), .sheet)
    }
}
