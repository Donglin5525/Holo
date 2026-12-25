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
        // 切到长期记忆设置页入口，验证推入纸本版「长期记忆」页后右滑只 pop 回个人页根层、不关整页
        app.terminate()
        app.launchArguments = ["-holo_memory_center_disabled_v1", "YES"]
        app.launch()
        openPersonalRoot()
        // 入口行文案是「Holo 记住的你」（「长期记忆」是子页标题，不在按钮 label 里）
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
    /// 不能再弹第二个抽屉。判据 = 推入后不再同时存在「个人」根页入口（底栏/标题）、
    /// 左上是返回而不是关闭、返回后回到个人页。
    func test_personal_pageEntries_openAsPushedPages_notStackedSheets() throws {
        openPersonalRoot()

        // 编辑头像与昵称（统一页头 HoloPageHeader：左上圆底返回钮 page.back + 居中标题「个人资料」）
        app.buttons["personal.profile"].tap()
        let editorTitle = app.descendants(matching: .any)["page.title"].firstMatch
        XCTAssertTrue(editorTitle.waitForExistence(timeout: 8) && editorTitle.label == "个人资料", "应推入「个人资料」页")
        XCTAssertFalse(app.buttons["personal.settings"].isHittable, "推入后不应还叠着个人页的设置入口（弹窗套弹窗）")
        let editorBack = app.buttons["page.back"].firstMatch
        XCTAssertTrue(editorBack.exists, "推入页左上应是统一返回钮")
        XCTAssertFalse(app.buttons["关闭"].exists, "推入页不应再显示弹层的关闭钮")
        let shotEditor = XCTAttachment(screenshot: app.screenshot()); shotEditor.name = "个人页-推入个人资料"; shotEditor.lifetime = .keepAlways; add(shotEditor)
        editorBack.tap()
        XCTAssertTrue(app.buttons["personal.settings"].waitForExistence(timeout: 8), "返回应回到个人页")

        // 个人档案（统一页头 HoloPageHeader）
        app.buttons["personal.aiProfile"].tap()
        let profileTitle = app.descendants(matching: .any)["page.title"].firstMatch
        XCTAssertTrue(profileTitle.waitForExistence(timeout: 8) && profileTitle.label == "个人档案", "应推入「个人档案」页")
        let profileBack = app.buttons["page.back"].firstMatch
        XCTAssertTrue(profileBack.exists, "推入页左上应是统一返回钮")
        XCTAssertFalse(app.buttons["page.close"].exists, "推入页不应再显示弹层的关闭钮")
        let shotProfile = XCTAttachment(screenshot: app.screenshot()); shotProfile.name = "个人页-推入个人档案"; shotProfile.lifetime = .keepAlways; add(shotProfile)
        profileBack.tap()
        XCTAssertTrue(app.buttons["personal.settings"].waitForExistence(timeout: 8), "返回应回到个人页")

        // 设置（纸本版使用统一页头 HoloPageHeader：左上圆底返回钮 page.back + 大标题「设置」）
        app.buttons["personal.settings"].tap()
        let settingsAppearance = app.buttons["settings.appearance"]
        XCTAssertTrue(settingsAppearance.waitForExistence(timeout: 8), "应推入「设置」页")
        XCTAssertFalse(app.buttons["personal.settings"].isHittable, "推入后不应还叠着个人页入口（弹窗套弹窗）")
        let settingsBack = app.buttons["page.back"].firstMatch
        XCTAssertTrue(settingsBack.waitForExistence(timeout: 5), "推入设置页左上应是统一返回钮")
        let shotSettings = XCTAttachment(screenshot: app.screenshot()); shotSettings.name = "个人页-推入设置"; shotSettings.lifetime = .keepAlways; add(shotSettings)
        settingsBack.tap()
        XCTAssertTrue(app.buttons["personal.settings"].waitForExistence(timeout: 8), "返回应回到个人页")
    }

    // MARK: - 三级页返回不直跳首页（2026-12-18 全链路排查）

    func test_settings_appearance_edgeSwipeBack_popsToSettingsRoot() throws {
        // 跳过新手引导并从首页直接进入设置（sheet 根）→ 推入「外观」二级页
        let skipOnboarding = app.buttons["跳过引导"].firstMatch
        if skipOnboarding.waitForExistence(timeout: 4) { skipOnboarding.tap() }
        let skipTour = app.buttons["跳过导览"].firstMatch
        if skipTour.waitForExistence(timeout: 4) { skipTour.tap() }
        let bubble = app.buttons.matching(
            NSPredicate(format: "identifier == 'firstStepBubble.dismiss' OR label == '关闭新手引导'")
        ).firstMatch
        if bubble.exists, bubble.isHittable { bubble.tap() }

        let settingsButton = app.buttons["设置"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 12), "首页应有设置入口")
        settingsButton.tap()

        let appearanceEntry = app.buttons["settings.appearance"].firstMatch
        XCTAssertTrue(appearanceEntry.waitForExistence(timeout: 8), "设置页应有外观入口")
        appearanceEntry.tap()

        let appearanceMarker = anyElement(labelContains: ["随时间变换纸色", "隨時間變換紙色"])
        XCTAssertTrue(appearanceMarker.waitForExistence(timeout: 8), "应已推入外观子页面")

        edgeSwipeRight()

        XCTAssertTrue(appearanceEntry.waitForExistence(timeout: 8), "外观页右滑应回到设置页，而不是直跳首页")
        XCTAssertTrue(appearanceEntry.isHittable, "设置页应在屏幕内可交互")
    }

    func test_personal_memoryCenter_edgeSwipeBack_popsToPersonalRoot() throws {
        openPersonalRoot()
        let memoryEntry = app.buttons["personal.memory"].firstMatch
        XCTAssertTrue(memoryEntry.waitForExistence(timeout: 8), "个人页应有 Holo 记住的你入口")
        memoryEntry.tap()

        let memoryCenterTitle = anyElement(labelContains: ["Holo 记忆", "Holo 記憶"])
        XCTAssertTrue(memoryCenterTitle.waitForExistence(timeout: 8), "应已推入 Holo 记忆中心")

        edgeSwipeRight()

        let rootMarker = anyElement(labelContains: ["个人档案", "個人檔案"])
        XCTAssertTrue(rootMarker.waitForExistence(timeout: 8), "Holo 记忆中心右滑应回到个人页根层")
        XCTAssertTrue(rootMarker.isHittable, "个人页根层应在屏幕内可交互")
    }
}
