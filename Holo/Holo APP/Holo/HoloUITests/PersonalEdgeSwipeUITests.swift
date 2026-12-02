//
//  PersonalEdgeSwipeUITests.swift
//  HoloUITests
//
//  个人页边缘右滑返回回归（2026-09-16 健康页睡眠详情黑屏同款隐患根治锁定）：
//  1. 根层右滑=关闭整个个人页回主页（原有关闭行为不回归）
//  2. 子页面（长期记忆）右滑=系统 pop 回个人页根层，而不是把整个模块关掉
//  手势必须挂在 NavigationStack 内部让位判断才有效（见 SwipeBackModifier 文档）。
//  边缘手势验证必须走 XCUITest 注入通道，idb 对这类手势不可靠（在档经验）；
//  导航断言必须 isHittable——.offset 滑出屏外只挪渲染，AX 元素仍在树里（健康页事故假绿教训）。
//

import XCTest

final class PersonalEdgeSwipeUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    // MARK: - 定位工具

    private func button(labelContains variants: [String]) -> XCUIElement {
        let subs = variants.map { "label CONTAINS '" + $0 + "'" }.joined(separator: " OR ")
        return app.buttons.matching(NSPredicate(format: subs)).firstMatch
    }

    private func anyElement(labelContains variants: [String]) -> XCUIElement {
        let subs = variants.map { "label CONTAINS '" + $0 + "'" }.joined(separator: " OR ")
        return app.descendants(matching: .any).matching(NSPredicate(format: subs)).firstMatch
    }

    private func edgeSwipeRight() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// 首页 → 个人页（以「个人档案」区出现为达位判据）。
    /// 全新安装首启有两层引导盖住首页入口，且两个跳过钮的无障碍标签不同：
    /// 全屏引导=「跳过引导」、首页导览=「跳过导览」（写法同 ReleaseGateFiveEntryUITests.skipOnboardingIfNeeded）。
    /// 达位要断言，不能默默继续。
    private func openPersonalRoot() {
        let skipOnboarding = app.buttons["跳过引导"].firstMatch
        if skipOnboarding.waitForExistence(timeout: 4) { skipOnboarding.tap() }
        let skipTour = app.buttons["跳过导览"].firstMatch
        if skipTour.waitForExistence(timeout: 4) { skipTour.tap() }
        let bubble = app.buttons.matching(
            NSPredicate(format: "identifier == 'firstStepBubble.dismiss' OR label == '关闭新手引导'")
        ).firstMatch
        if bubble.exists, bubble.isHittable { bubble.tap() }
        let personal = button(labelContains: ["个人"])
        XCTAssertTrue(personal.waitForExistence(timeout: 12), "首页应有「个人」入口")
        personal.tap()
        XCTAssertTrue(anyElement(labelContains: ["个人档案"]).waitForExistence(timeout: 12), "应进入个人页")
    }

    // MARK: - 用例

    func test_personal_memorySettings_edgeSwipeBack_popsToRoot() throws {
        openPersonalRoot()
        // 入口卡文案是「Holo 记住的你」（「长期记忆」是 section 标题，不在按钮 label 里）
        let entry = button(labelContains: ["Holo 记住的你", "Holo 記住的你"])
        XCTAssertTrue(entry.waitForExistence(timeout: 8), "个人页应有长期记忆入口")
        entry.tap()
        XCTAssertTrue(
            anyElement(labelContains: ["不会删除已有记忆", "不會刪除已有記憶"]).waitForExistence(timeout: 8),
            "应已推入长期记忆子页面"
        )

        edgeSwipeRight()

        // 根层特征必须回到「可见且可交互」：事故路径（手势挂栈外劫持）会把
        // 整个个人页滑出屏外——元素仍在 AX 树但不可交互，existence 断言挡不住。
        let rootMarker = anyElement(labelContains: ["个人档案"])
        XCTAssertTrue(rootMarker.waitForExistence(timeout: 8), "长期记忆页右滑应回到个人页根层")
        XCTAssertTrue(rootMarker.isHittable, "个人页根层应在屏幕内可交互（隐患症状=整个模块被滑出屏外）")
    }

    func test_personal_root_edgeSwipe_closesModule() throws {
        openPersonalRoot()

        edgeSwipeRight()

        XCTAssertTrue(
            button(labelContains: ["记忆长廊", "記憶長廊"]).waitForExistence(timeout: 8),
            "个人页根层边缘右滑应关闭模块回到首页"
        )
    }

    // MARK: - 弹层内「进入页面」不叠第二个抽屉（2026-11-30 抽屉套抽屉整治）

    /// 个人页本身是弹层：编辑头像与昵称 / 个人档案 / 设置 这三个页面入口必须推入本页导航栈，
    /// 不能再弹第二个抽屉。判据 = 推入后导航栏只剩新页面（底下不再挂着「个人」弹窗的导航栏）、
    /// 左上是返回而不是关闭、返回后回到个人页。
    func test_personal_pageEntries_openAsPushedPages_notStackedSheets() throws {
        openPersonalRoot()

        // 编辑头像与昵称
        app.buttons["personal.profile"].tap()
        let editor = app.navigationBars["个人资料"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8), "应进入「个人资料」页")
        XCTAssertFalse(app.navigationBars["个人"].exists, "推入后不应还叠着一个「个人」弹窗的导航栏（弹窗套弹窗）")
        XCTAssertTrue(editor.buttons["page.back"].exists, "推入页左上应是返回")
        XCTAssertFalse(editor.buttons["关闭"].exists, "推入页不应再显示弹层的关闭钮")
        // 返回钮底座必须保持正圆且不超出导航栏（导航栏布局压缩会把圆底压成扁胶囊）
        let editorBack = editor.buttons["page.back"]
        XCTAssertEqual(editorBack.frame.width, editorBack.frame.height, accuracy: 1, "返回钮底座应保持正圆")
        XCTAssertTrue(editorBack.frame.minY >= editor.frame.minY && editorBack.frame.maxY <= editor.frame.maxY, "返回钮不应超出导航栏")
        let shotEditor = XCTAttachment(screenshot: app.screenshot()); shotEditor.name = "个人页-推入个人资料"; shotEditor.lifetime = .keepAlways; add(shotEditor)
        editor.buttons["page.back"].tap()
        XCTAssertTrue(app.navigationBars["个人"].waitForExistence(timeout: 8), "返回应回到个人页")

        // 个人档案
        app.buttons["personal.aiProfile"].tap()
        let profile = app.navigationBars["个人档案"]
        XCTAssertTrue(profile.waitForExistence(timeout: 8), "应进入「个人档案」页")
        XCTAssertTrue(profile.buttons["page.back"].exists, "推入页左上应是返回")
        XCTAssertFalse(profile.buttons["page.close"].exists, "推入页不应再显示弹层的关闭钮")
        let profileBack = profile.buttons["page.back"]
        XCTAssertEqual(profileBack.frame.width, profileBack.frame.height, accuracy: 1, "返回钮底座应保持正圆")
        XCTAssertTrue(profileBack.frame.minY >= profile.frame.minY && profileBack.frame.maxY <= profile.frame.maxY, "返回钮不应超出导航栏")
        let shotProfile = XCTAttachment(screenshot: app.screenshot()); shotProfile.name = "个人页-推入个人档案"; shotProfile.lifetime = .keepAlways; add(shotProfile)
        profile.buttons["page.back"].tap()
        XCTAssertTrue(app.navigationBars["个人"].waitForExistence(timeout: 8), "返回应回到个人页")

        // 设置（无未保存修改，用系统返回键）
        app.buttons["personal.settings"].tap()
        let settings = app.navigationBars["设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "应进入「设置」页")
        XCTAssertFalse(app.navigationBars["个人"].exists, "推入后不应还叠着一个「个人」弹窗的导航栏（弹窗套弹窗）")
        let shotSettings = XCTAttachment(screenshot: app.screenshot()); shotSettings.name = "个人页-推入设置-系统返回键"; shotSettings.lifetime = .keepAlways; add(shotSettings)
        settings.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["个人"].waitForExistence(timeout: 8), "返回应回到个人页")
    }
}
