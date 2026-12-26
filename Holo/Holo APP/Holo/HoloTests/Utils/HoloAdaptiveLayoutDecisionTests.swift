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

    // MARK: - 模块根页头的返回钮是否与侧边栏重复（2026-12-25）

    func test_只有常驻全宽侧栏才算与根页头返回重复() {
        XCTAssertTrue(HoloAdaptiveLayout.rootBackButtonIsRedundant(sidebarVisibility: .persistent),
                      "常驻全宽：侧栏「今天」已经是同一个出口")
        XCTAssertFalse(HoloAdaptiveLayout.rootBackButtonIsRedundant(sidebarVisibility: .rail),
                       "图标条只有图标，页内返回钮保留")
        XCTAssertFalse(HoloAdaptiveLayout.rootBackButtonIsRedundant(sidebarVisibility: .drawer),
                       "抽屉不常驻，页内返回钮保留")
        XCTAssertFalse(HoloAdaptiveLayout.rootBackButtonIsRedundant(sidebarVisibility: nil),
                       "iPhone / Mac 没有侧边栏壳层")
    }

    // MARK: - 宽屏交错配对（任务统计 iPad 布局，2026-12-25）

    func test_交错配对_宽屏按奇偶分左右_窄屏同栏顺排() {
        let paired = (0..<6).map { HoloAdaptivePairedColumnsLayout.columnIndex(of: $0, isPaired: true) }
        XCTAssertEqual(paired, [0, 1, 0, 1, 0, 1],
                       "宽屏：第 1、3、5 张在左，第 2、4、6 张在右（与 Mac 配对一致）")
        let stacked = (0..<6).map { HoloAdaptivePairedColumnsLayout.columnIndex(of: $0, isPaired: false) }
        XCTAssertEqual(stacked, Array(repeating: 0, count: 6), "窄屏：全部同栏，按书写顺序堆叠")
        XCTAssertEqual(HoloAdaptiveLayout.twoColumnMinimumWidth, 880)
        XCTAssertEqual(HoloAdaptiveTwoColumn<EmptyView, EmptyView>.minimumWidth,
                       HoloAdaptiveLayout.twoColumnMinimumWidth,
                       "并排容器与交错配对容器用同一条并排线")
    }
}
