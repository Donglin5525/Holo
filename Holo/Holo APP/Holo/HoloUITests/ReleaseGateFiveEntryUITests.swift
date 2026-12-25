//
//  ReleaseGateFiveEntryUITests.swift
//  Holo
//
//  发版闸门·五大入口走查（脚本化，零模型成本；失败归因才派代理）：
//  今日/看板 → HoloAI（进页 + 停留 3 秒覆盖异步初始化 + 发一条消息）→ 想法 → 任务 → 财务，另查首页设置的 Apple 登录入口。
//  断言口径：各入口进入并停留后 App 存活（.runningForeground）+ 关键导航元素存在；任一入口崩溃即闸门不通过。
//  依据 docs/standards/quality-redlines.md §1 五大入口定义。
//

import XCTest

final class ReleaseGateFiveEntryUITests: XCTestCase {

    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    // MARK: - Helpers

    /// 跳过引导：首启全屏引导 + 首页新手引导气泡（盖住环形入口热区，2026-09-23 dump 实证）
    func skipOnboardingIfNeeded() {
        let skip = app.buttons.matching(
            NSPredicate(format: "label == '跳过引导' OR label CONTAINS '跳过'")
        ).firstMatch
        if skip.exists, skip.isHittable {
            skip.tap()
            sleep(2)
        }
        let bubble = app.buttons.matching(
            NSPredicate(format: "identifier == 'firstStepBubble.dismiss' OR label == '关闭新手引导'")
        ).firstMatch
        if bubble.exists, bubble.isHittable {
            bubble.tap()
            sleep(1)
        }
    }

    /// 首页和访问过的模块都不会卸载。以首次进入时特有控件从无到有证明真正切换，
    /// 避免手势层导致首页元素的 isHittable 误报。点击位置来自当前入口的无障碍坐标。
    func enterModule(_ label: String, marker: String) {
        let entry = app.buttons[label].firstMatch
        let target = app.buttons[marker].firstMatch
        XCTAssertFalse(target.exists, "走查前不应已经加载 \(label)")
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(target.waitForExistence(timeout: 8), "进入 \(label) 后应出现 \(marker)")
        assertAlive(label)
    }

    func goHome(_ label: String) {
        let controls = app.buttons.matching(NSPredicate(format: "label == %@", label))
        guard let back = controls.allElementsBoundByIndex.last(where: { $0.isHittable }) else {
            XCTFail("找不到可点的返回按钮 \(label)")
            return
        }
        back.tap()
    }

    func assertAlive(_ entry: String) {
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "\(entry)：入口停留 3 秒后 App 应存活")
    }

    // MARK: - 五大入口闸门

    func testChatConsentKeepsNavigationAtTop() {
        app.launchEnvironment["HOLO_BACKEND_URL"] = "http://127.0.0.1:9"
        app.launchArguments += [
            "-AppleLanguages", "(zh-Hans)",
            "-holoHomeTemplateStyle", "moonPhase",
            "-holo_onboarding_lightweight_v1_completed", "YES",
            "-holo_ai_dataProcessingConsentGranted", "NO"
        ]
        app.launch()

        let chatEntry = app.buttons["与 Holo 对话"].firstMatch
        XCTAssertTrue(chatEntry.waitForExistence(timeout: 20))
        chatEntry.tap()

        let settings = app.buttons["chat.nav.aiSettings"]
        let openConsent = app.buttons["开启授权"]
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(openConsent.waitForExistence(timeout: 10))
        XCTAssertTrue(settings.isHittable)
        XCTAssertLessThan(settings.frame.midY - window.minY, window.height * 0.15)
        XCTAssertGreaterThan(openConsent.frame.minY, settings.frame.maxY)

        openConsent.tap()
        let decline = app.buttons["aiConsent.decline"]
        XCTAssertTrue(decline.waitForExistence(timeout: 5))
        decline.tap()
        XCTAssertTrue(openConsent.waitForExistence(timeout: 5))
        XCTAssertLessThan(settings.frame.midY - window.minY, window.height * 0.15)
    }

    func testFiveEntryReleaseGate() throws {
        // 专用模拟器使用本地断网地址，验证输入、发送及失败后的存活，不触发线上计费。
        app.launchEnvironment["HOLO_BACKEND_URL"] = "http://127.0.0.1:9"
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-holoHomeTemplateStyle", "moonPhase",
            "-holo_onboarding_lightweight_v1_completed", "YES", "-holo_first_step_card_dismissed_v1", "YES",
            "-holo_ai_dataProcessingConsentGranted", "YES"]
        app.launch()
        skipOnboardingIfNeeded()

        // ===== 入口一：今日/看板（启动默认页）=====
        let taskEntry = app.buttons["任务"].firstMatch
        XCTAssertTrue(taskEntry.waitForExistence(timeout: 20), "首页环形布局应出现（今日模块存活）")
        assertAlive("今日/看板")

        // ===== 入口二：HoloAI（进页 + 停留 3 秒 + 发一条消息）=====
        let orb = app.buttons["与 Holo 对话"].firstMatch
        XCTAssertTrue(orb.waitForExistence(timeout: 8))
        XCTAssertTrue(orb.isHittable)
        orb.tap()
        assertAlive("HoloAI 进页")

        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("发版走查")
        let send = app.buttons["发送消息"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(send.isHittable)
        send.tap()
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "HoloAI：发消息后 App 应存活")
        goHome("关闭")

        // ===== 入口三：想法 =====
        enterModule("想法", marker: "新增想法")
        goHome("返回 Holo")

        // ===== 入口四：任务 =====
        enterModule("任务", marker: "todoAddFAB")
        goHome("返回")

        // ===== 入口五：财务 =====
        enterModule("财务", marker: "finance.fab.addTransaction")
        // 任务与账本常驻时有两个同名 page.back。用账本支持的左缘返回，随后实际进入首页设置验证。
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.16))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.16))
        edge.press(forDuration: 0.1, thenDragTo: end)
        sleep(1)

        // 首页的设置入口才通往 Apple 账号页，财务模块内的设置不覆盖该路径。
        let window = app.windows.firstMatch.frame
        let settings = app.buttons.matching(NSPredicate(format: "label == '设置'"))
            .allElementsBoundByIndex.first {
                $0.frame.midY < window.minY + window.height * 0.25 && $0.frame.midX > window.midX
            }
        let homeSettings = try XCTUnwrap(settings, "首页右上角设置入口应可见")
        homeSettings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let signIn = app.buttons.matching(NSPredicate(
            format: "identifier == 'settings.signInWithApple' OR (label CONTAINS 'Apple' AND label CONTAINS '登录')"
        )).firstMatch
        guard signIn.waitForExistence(timeout: 10) else {
            add(XCTAttachment(screenshot: XCUIScreen.main.screenshot()))
            XCTFail("未找到设置页的 Apple 登录按钮")
            return
        }
        XCTAssertTrue(signIn.isHittable)
        assertAlive("设置·Apple 账号")
        goHome("关闭设置")
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: signIn)
        wait(for: [closed], timeout: 6)

        // 收口：回首页后 App 仍存活
        XCTAssertEqual(app.state, .runningForeground, "五入口走完后回首页 App 应存活")
        print("[GATE] 五大入口走查全部通过")
    }
}
