//
//  ChatBestPracticeGuideSmokeUITests.swift
//  HoloUITests
//
//  HoloAI 首次进入三步最佳实践引导蒙版 — 无头模拟器端到端冒烟与视觉验收。
//

import XCTest

final class ChatBestPracticeGuideSmokeUITests: XCTestCase {

    private var app: XCUIApplication!
    private static let shotDir = "/Users/tangyuxuan/.gemini/antigravity/brain/2bd8eab1-e7c8-4ecc-988a-5b9b0c6be06d/scratch/sim_qa"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        try? FileManager.default.createDirectory(atPath: Self.shotDir, withIntermediateDirectories: true)
    }

    private func shoot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let url = URL(fileURLWithPath: "\(Self.shotDir)/\(name).png")
        try? png.write(to: url)
    }

    private func openHoloAIChat() {
        let entry = app.buttons["与 Holo 对话"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 25), "首页应出现「与 Holo 对话」入口")
        entry.tap()
    }

    func testThreeStepBestPracticeOverlayFlow() throws {
        app.launchArguments = ["--show-holoai-guide"]
        app.launch()

        openHoloAIChat()

        // 第 1 步：截图记账（模拟微信支付成功截图 + Holo 待确认支出卡）
        let primaryBtn = app.buttons["chat.bestPractice.primary"].firstMatch
        XCTAssertTrue(primaryBtn.waitForExistence(timeout: 15), "首次最佳实践引导蒙版应自动展示")
        XCTAssertTrue(app.staticTexts["支付成功"].firstMatch.waitForExistence(timeout: 5), "第 1 步应显示模拟微信支付成功截图")
        XCTAssertTrue(app.staticTexts["待确认支出"].firstMatch.exists, "第 1 步应显示 Holo 待确认支出卡片")
        sleep(1)
        shoot("01-step1-screenshot")

        // 第 2 步：复杂生活碎碎念一次拆解 4 条跨模块记录
        primaryBtn.tap()
        XCTAssertTrue(app.staticTexts["美式咖啡"].firstMatch.waitForExistence(timeout: 5), "第 2 步应显示美式咖啡财务行")
        XCTAssertTrue(app.staticTexts["跑步 5 公里"].firstMatch.exists, "第 2 步应显示跑步习惯打卡行")
        XCTAssertTrue(app.staticTexts["准备产品评审"].firstMatch.exists, "第 2 步应显示待办提醒行")
        XCTAssertTrue(app.staticTexts["新手引导可以做成三步示范"].firstMatch.exists, "第 2 步应显示想法收录行")
        sleep(1)
        shoot("02-step2-multi-record")

        // 第 3 步：王牌深度分析卡片
        primaryBtn.tap()
        XCTAssertTrue(app.staticTexts["熬夜正在悄悄推高你的餐饮支出"].firstMatch.waitForExistence(timeout: 5), "第 3 步应显示深度分析标题")
        XCTAssertTrue(app.staticTexts["查看完整分析"].firstMatch.exists, "第 3 步应显示查看完整分析入口")
        sleep(1)
        shoot("03-step3-deep-analysis")

        // 点「从头再看一遍」回到第 1 步，再切到第 2 步点「带进输入框试试 →」
        let secondaryBtn = app.buttons["chat.bestPractice.secondary"].firstMatch
        XCTAssertTrue(secondaryBtn.exists, "底部应有次操作按钮")
        secondaryBtn.tap()
        XCTAssertTrue(app.staticTexts["支付成功"].firstMatch.waitForExistence(timeout: 5), "应回到第 1 步")

        primaryBtn.tap()
        XCTAssertTrue(app.staticTexts["美式咖啡"].firstMatch.waitForExistence(timeout: 5), "应切到第 2 步")
        secondaryBtn.tap()

        // 验证蒙版收起
        XCTAssertTrue(primaryBtn.waitForNonExistence(timeout: 5), "点击「带进输入框试试」后蒙版应收起")
        sleep(1)
        shoot("04-after-try-complex-input")
    }
}
