//
//  HoloKeyboardModeTests.swift
//  HoloTests
//
//  全局键盘模式（iPad 纸本工作台 v3）：外接硬件键盘在位状态的检测与环境值。
//

import SwiftUI
import GameController
import XCTest
@testable import Holo

final class HoloKeyboardModeTests: XCTestCase {

    func test_初值与系统当前键盘状态一致() {
        let mode = HoloKeyboardMode()
        XCTAssertEqual(mode.hasHardwareKeyboard, GCKeyboard.coalesced != nil)
    }

    func test_未注入环境的视图默认是触控模式() {
        var values = EnvironmentValues()
        XCTAssertFalse(values.holoHasHardwareKeyboard)

        values.holoHasHardwareKeyboard = true
        XCTAssertTrue(values.holoHasHardwareKeyboard, "环境值可由根部写入")
    }
}
