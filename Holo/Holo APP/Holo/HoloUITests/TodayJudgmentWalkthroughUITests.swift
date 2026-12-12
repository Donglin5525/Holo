//
//  TodayJudgmentWalkthroughUITests.swift
//  HoloUITests
//
//  「今日判断」走查（2026-12-06 今天页重做）：播种缓存判断 → 进入今天 → 截图 → 点开依据 → 选「不准」→ 选原因 → 截图。
//  截图落到 /tmp/holo_shots 供人工审阅（仅本机开发用）。
//

import XCTest

final class TodayJudgmentWalkthroughUITests: XCTestCase {

    override func setUpWithError() throws { continueAfterFailure = false }

    private func shot(_ name: String) {
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: URL(fileURLWithPath: "/tmp/holo_shots/\(name).png"))
    }

    func test_walkthrough() throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "UITEST_SEED_TODAY_JUDGMENT",
            "UITEST_SEED_GOAL_PACE",
            "-holo_ai_dataProcessingConsentGranted", "NO"
        ]
        app.launch()

        var btn = app.buttons["前往今天"].firstMatch
        if !btn.exists { btn = app.buttons["今天"].firstMatch }
        XCTAssertTrue(btn.waitForExistence(timeout: 15), "今天入口")
        for _ in 0..<3 where !btn.isHittable { sleep(2) }
        if btn.isHittable { btn.tap() } else { btn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }

        XCTAssertTrue(app.staticTexts["today-brief-opening"].waitForExistence(timeout: 15), "判断正文")
        sleep(2)
        shot("01-today")

        let link = app.links.firstMatch
        if link.waitForExistence(timeout: 3) {
            link.tap()
            sleep(1)
            shot("02-evidence")
            let bad = app.buttons["不准"].firstMatch
            if bad.waitForExistence(timeout: 3) {
                bad.tap()
                sleep(1)
                shot("03-reasons")
            }
        } else {
            shot("02-no-link")
        }

        // 下半页：日常 / 今天还有 / 钱
        app.swipeUp()
        sleep(1)
        shot("04-lower")
        app.swipeUp()
        sleep(1)
        shot("05-bottom")
        app.swipeUp()
        sleep(1)
        shot("05b-bottom2")

        // 底部悬浮快记：模拟器未授权 AI → 点「交给 Holo」必须本地存下并如实告知（对抗评审 #7）
        let fab = app.buttons["today-fab-capture"].firstMatch
        XCTAssertTrue(fab.waitForExistence(timeout: 5), "悬浮快记按钮")
        fab.tap()
        let field = app.textFields["today-capture-input"].firstMatch
        let textView = app.textViews["today-capture-input"].firstMatch
        if field.waitForExistence(timeout: 3) {
            field.tap()
            field.typeText("待办 UITEST买牛奶")
        } else {
            XCTAssertTrue(textView.waitForExistence(timeout: 3), "快记输入框")
            textView.tap()
            textView.typeText("待办 UITEST买牛奶")
        }
        app.buttons["交给 Holo"].firstMatch.tap()
        let receipt = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'AI 未开启'")).firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 5), "无 AI 授权时必须有本地存下的回执")
        shot("06-local-save")
    }

    func test_dark_mode_and_task_undo() throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "UITEST_SEED_TODAY_JUDGMENT",
            "UITEST_SEED_GOAL_PACE",
            "UITEST_GOAL_DARK",
            "-holo_ai_dataProcessingConsentGranted", "NO"
        ]
        app.launch()

        var btn = app.buttons["前往今天"].firstMatch
        if !btn.exists { btn = app.buttons["今天"].firstMatch }
        XCTAssertTrue(btn.waitForExistence(timeout: 15), "今天入口")
        for _ in 0..<3 where !btn.isHittable { sleep(2) }
        if btn.isHittable { btn.tap() } else { btn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }

        XCTAssertTrue(app.staticTexts["today-brief-opening"].waitForExistence(timeout: 15), "判断正文")
        sleep(1)
        shot("07-dark-today")

        let completeButton = app.buttons["完成任务"].firstMatch
        XCTAssertTrue(completeButton.waitForExistence(timeout: 5), "应有可完成的任务圆圈")
        completeButton.tap()

        let undoButton = app.buttons["撤回"].firstMatch
        XCTAssertTrue(undoButton.waitForExistence(timeout: 3), "勾选任务后应立即出现撤回条")
        shot("08-dark-undo")

        undoButton.tap()
        let disappeared = NSPredicate(format: "exists == false")
        expectation(for: disappeared, evaluatedWith: undoButton)
        waitForExpectations(timeout: 3)
        XCTAssertTrue(app.staticTexts["提交周报"].firstMatch.exists, "撤回后任务应恢复")
    }
}
