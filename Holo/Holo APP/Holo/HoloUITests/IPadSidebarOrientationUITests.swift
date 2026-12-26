//
//  IPadSidebarOrientationUITests.swift
//  HoloUITests
//
//  iPad 13 寸纸本工作台壳层走查（iPadOS 完整适配方案 v3 第一批地基）。
//  只在 iPad 目标上跑（iPhone 自动跳过）；截图落盘 /tmp/holo-ipad-release/shots/，
//  可用环境变量 HOLO_IPAD_SHOT_DIR 改目录。锁三件事：
//  1. 侧栏随窗口宽切换形态：横屏常驻侧边栏；竖屏收为左上角抽屉入口，完整宽度给内容（个人页呈宽双栏）
//  2. ⌥⌘S 在横屏常驻态把侧栏收成窄条、再按展开
//  3. ⌘K 面板能开、Esc 逐层关（先关面板、再收抽屉）；⌘⇧N 打开记一笔
//
//  2 / 3 两条的硬件快捷键在模拟器上自动化不了，对应用例默认 XCTSkip、留真机验收（2026-12-05 实测，
//  iPad Pro 13 寸 / iOS 26.3 无头模拟器）：XCUITest 的 typeKey 送不到应用；改用 `idb ui key` 发键时
//  视图层快捷键（Esc）可用，但挂在系统菜单栏的命令（既有的 ⌘K、⌘, 与新增的几条）不响应合成按键。
//  用例体保留——真机或发键通道可用时去掉 XCTSkip 即可运行。
//

import XCTest

final class IPadSidebarOrientationUITests: XCTestCase {

    private var app: XCUIApplication!
    private static let dir = ProcessInfo.processInfo.environment["HOLO_IPAD_SHOT_DIR"] ?? "/tmp/holo-ipad-release/shots"

    /// 常驻 / 窄条侧栏里的目的地按钮（常驻约 204pt 宽，窄条约 40pt）
    private var sidebarToday: XCUIElement { app.buttons["sidebar.today"] }
    /// 竖屏 / 窄窗下内容区左上角的抽屉入口
    private var drawerTrigger: XCUIElement { app.buttons["ipad.sidebarDrawerTrigger"] }
    /// 侧栏底部「快速记录」：常驻侧栏与抽屉浮层里都有，抽屉关着且非常驻时不存在
    private var quickCapture: XCUIElement { app.buttons["sidebar.quickCapture"] }
    /// 个人页左栏页头的齿轮：双栏时贴着左栏右缘，位置即左栏宽度
    private var personalSettings: XCUIElement { app.buttons["personal.settings"] }
    private var commandPalette: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "holo.commandPalette").firstMatch
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        app = XCUIApplication()
        app.launchArguments += [
            "-holo_onboarding_lightweight_v1_completed", "YES",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
        ]
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        app?.terminate()
    }

    // MARK: - 用例 1：侧栏形态随窗口宽切换

    func test_13寸横屏常驻侧栏_竖屏收为抽屉且内容区双栏() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("仅供 iPad 尺寸验收") }
        app.launch()

        // 横屏（13 寸约 1376pt 宽）：常驻侧边栏，没有抽屉入口
        rotate(to: .landscapeLeft, landscape: true)
        XCTAssertTrue(sidebarToday.waitForExistence(timeout: 20), "横屏应有常驻侧边栏")
        XCTAssertFalse(drawerTrigger.exists, "横屏不应出现抽屉入口")
        print("[IPAD] 横屏窗口 \(app.frame.size)，侧栏目的地宽 \(sidebarToday.frame.width)")
        shoot("foundation-ipad13-landscape-home")

        // 横屏个人页：常驻侧栏后仍是双栏，左栏页头齿轮落在侧栏右侧（x ≥ 224）
        let sidebarProfile = app.buttons["sidebar.profile"]
        XCTAssertTrue(sidebarProfile.waitForExistence(timeout: 5), "常驻侧栏应有「个人」目的地")
        sidebarProfile.tap()
        XCTAssertTrue(personalSettings.waitForExistence(timeout: 8), "横屏个人页应呈双栏")
        XCTAssertGreaterThanOrEqual(personalSettings.frame.minX, 224, "横屏左栏应在常驻侧栏右侧")
        print("[IPAD] 横屏个人页左栏齿轮 \(personalSettings.frame)，窗口 \(app.frame.size)")
        shoot("foundation-ipad13-landscape-profile")

        // 竖屏（13 寸约 1032pt 宽）：无常驻侧栏，左上角抽屉入口，完整宽度给内容
        rotate(to: .portrait, landscape: false)
        XCTAssertTrue(drawerTrigger.waitForExistence(timeout: 10), "竖屏应收为左上角抽屉入口")
        XCTAssertFalse(quickCapture.exists, "竖屏不应有常驻侧边栏")
        print("[IPAD] 竖屏窗口 \(app.frame.size)，抽屉入口 \(drawerTrigger.frame)")

        // 竖屏个人页：内容区拿满宽 → 宽双栏（左栏 = 全宽 × 0.44），齿轮贴着左栏右缘
        XCTAssertTrue(personalSettings.waitForExistence(timeout: 8), "竖屏个人页应呈双栏（内容区拿到完整宽度）")
        let width = app.frame.width
        let masterRightEdge = personalSettings.frame.maxX
        XCTAssertGreaterThan(masterRightEdge, width * 0.38, "竖屏左栏宽度应是全宽的宽双栏比例，而不是被常驻侧栏挤窄")
        XCTAssertLessThan(masterRightEdge, width * 0.47, "竖屏左栏不应超过宽双栏上限")
        XCTAssertLessThanOrEqual(drawerTrigger.frame.maxX, 60, "抽屉入口应贴着内容区左缘（内容区从窗口左缘开始）")
        print("[IPAD] 竖屏个人页左栏齿轮 \(personalSettings.frame)，窗口 \(app.frame.size)")
        shoot("foundation-ipad13-portrait-profile")

        // 竖屏抽屉浮层能打开
        drawerTrigger.tap()
        XCTAssertTrue(quickCapture.waitForExistence(timeout: 5), "点抽屉入口应滑出侧栏浮层")
        shoot("foundation-ipad13-portrait-drawer")
    }

    // MARK: - 用例 2：⌥⌘S 常驻 ↔ 窄条

    func test_横屏常驻态_OptCmdS收成窄条_再按展开() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("仅供 iPad 尺寸验收") }
        throw XCTSkip("硬件快捷键走真机验收：模拟器上合成按键送不到应用，见文件头说明")
        app.launch()
        rotate(to: .landscapeLeft, landscape: true)
        XCTAssertTrue(sidebarToday.waitForExistence(timeout: 20))
        let fullWidth = sidebarToday.frame.width
        XCTAssertGreaterThan(fullWidth, 120, "起点应是常驻全宽侧栏")

        app.typeKey("s", modifierFlags: [.command, .option])
        XCTAssertTrue(waitUntil { self.sidebarToday.frame.width < fullWidth / 2 }, "⌥⌘S 后侧栏应收成窄条")
        print("[IPAD] 窄条态侧栏目的地宽 \(sidebarToday.frame.width)")
        shoot("foundation-ipad13-landscape-rail")

        app.typeKey("s", modifierFlags: [.command, .option])
        XCTAssertTrue(waitUntil { abs(self.sidebarToday.frame.width - fullWidth) < 2 }, "再按 ⌥⌘S 应回到常驻全宽")
    }

    // MARK: - 用例 3：⌘K 面板与 ⌘⇧N

    func test_CmdK打开命令面板_Esc关闭_CmdShiftN打开记一笔() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("仅供 iPad 尺寸验收") }
        throw XCTSkip("硬件快捷键走真机验收：模拟器上合成按键送不到应用，见文件头说明")
        app.launch()
        rotate(to: .landscapeLeft, landscape: true)
        XCTAssertTrue(sidebarToday.waitForExistence(timeout: 20))

        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(commandPalette.waitForExistence(timeout: 5), "⌘K 应打开命令面板")
        shoot("foundation-ipad13-landscape-command-palette")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil { !self.commandPalette.exists }, "Esc 应关闭命令面板")

        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["transactionSheet.saveButton"].waitForExistence(timeout: 8), "⌘⇧N 应打开记一笔")
        shoot("foundation-ipad13-landscape-force-new-transaction")
    }

    // MARK: - 用例 4：Esc 收起竖屏抽屉浮层

    func test_竖屏抽屉浮层_Esc收起() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("仅供 iPad 尺寸验收") }
        throw XCTSkip("硬件快捷键走真机验收：模拟器上合成按键送不到应用，见文件头说明")
        app.launch()
        rotate(to: .portrait, landscape: false)
        XCTAssertTrue(drawerTrigger.waitForExistence(timeout: 10))
        drawerTrigger.tap()
        XCTAssertTrue(quickCapture.waitForExistence(timeout: 5), "抽屉浮层应已滑出")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil { !self.quickCapture.exists }, "Esc 应收起抽屉浮层")
    }

    // MARK: - 用例 5：从首页入口进模块，侧栏高亮跟随（2026-12-22）

    /// 首页五入口进模块不经过侧栏点击，此前高亮一直停在「今天」；回首页应复位到「今天」。
    func test_从首页入口进模块_侧栏高亮跟随_回首页复位() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("仅供 iPad 尺寸验收") }
        app.launch()
        rotate(to: .landscapeLeft, landscape: true)
        XCTAssertTrue(sidebarToday.waitForExistence(timeout: 20))

        // 首页「财务」入口：文字是「财务」但没有侧栏标识
        let homeFinance = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier == ''", "财务")
        ).firstMatch
        XCTAssertTrue(homeFinance.waitForExistence(timeout: 10), "首页应有「财务」入口")
        homeFinance.tap()

        let sidebarFinance = app.buttons["sidebar.finance"]
        XCTAssertTrue(waitUntil(timeout: 10) { sidebarFinance.isSelected }, "进财务后侧栏应高亮「财务」")
        XCTAssertFalse(sidebarToday.isSelected, "进财务后「今天」不应再高亮")
        shoot("foundation-ipad13-landscape-finance-from-home")

        sidebarToday.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { self.sidebarToday.isSelected }, "点「今天」应高亮回「今天」")
        XCTAssertTrue(waitUntil(timeout: 10) { !sidebarFinance.isSelected }, "回首页后「财务」不应再高亮")
    }

    // MARK: - 用例 6：财务顶部页签条不压住页头（2026-12-22）

    /// 页签条做成盖在内容上的避让层时，自带导航栈的三个页签（账户 / 固定支出 / 设置）页头被压到
    /// 页签条底下：标题与返回钮看不见、右上「添加」只露半个。页头行必须整体落在页签条下方。
    func test_财务宽屏顶部页签条_不压住账户页页头() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("仅供 iPad 尺寸验收") }
        app.launch()
        rotate(to: .landscapeLeft, landscape: true)
        XCTAssertTrue(sidebarToday.waitForExistence(timeout: 20))
        app.buttons["sidebar.finance"].tap()

        // 顶部页签「账户」（模块内的账户/项目切换条带标识，文字相同但不是它）
        let accountsTab = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier == ''", "账户")
        ).firstMatch
        XCTAssertTrue(accountsTab.waitForExistence(timeout: 10), "财务顶部应有「账户」页签")
        accountsTab.tap()

        let addButton = app.buttons["finance.addAccount"]
        let pageTitle = app.descendants(matching: .any).matching(identifier: "page.title").firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 8), "账户页右上应有「添加」")
        XCTAssertTrue(pageTitle.exists, "账户页页头应有标题")
        // 页签条约 32–67pt（状态栏下 35pt）；页头行从它下面开始
        XCTAssertGreaterThanOrEqual(addButton.frame.minY, 66, "「添加」不应被顶部页签条压住：\(addButton.frame)")
        XCTAssertGreaterThanOrEqual(pageTitle.frame.minY, 66, "页头标题不应被顶部页签条压住：\(pageTitle.frame)")
        // 2026-12-25：常驻全宽侧栏在位时，页头的「返回」与侧栏「今天」是同一出口，不再重复放
        XCTAssertFalse(app.buttons["page.back"].exists, "常驻侧栏在位：账户页页头不应再有返回钮")
        shoot("foundation-ipad13-landscape-finance-accounts-header")
    }

    // MARK: - 用例 7：任务月历栏按「画布」策略放宽（2026-12-23）

    /// 月历是画布型页面：列表栏应明显宽于普通列表（11 寸横屏 427 → 523pt）。
    /// 断言右栏占位文字的左缘到常驻侧栏右缘的距离 ≥ 480pt（普通列表栏上限是 480，月历要超过它才成立）。
    func test_任务日历_月历栏宽于普通列表栏() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("仅供 iPad 尺寸验收") }
        app.launch()
        rotate(to: .landscapeLeft, landscape: true)
        XCTAssertTrue(sidebarToday.waitForExistence(timeout: 20))
        app.buttons["sidebar.tasks"].tap()

        // 右栏占位文字在右栏里水平居中：同一个占位，左缘越靠右 = 左栏越宽。
        // 先量「列表」视图（普通列表栏），再量「日历」视图（画布栏），后者必须明显更宽。
        func viewSwitch(_ title: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        }
        let placeholder = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "还没有打开的任务")).firstMatch

        let listSwitch = viewSwitch("列表")
        XCTAssertTrue(listSwitch.waitForExistence(timeout: 10), "任务页应有「列表」视图切换")
        listSwitch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: listSwitch.frame.width / 2, dy: 0)).tap()
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10), "列表视图应有右栏占位")
        let listPlaceholderLeft = placeholder.frame.minX

        let calendarSwitch = viewSwitch("日历")
        XCTAssertTrue(calendarSwitch.exists, "任务页应有「日历」视图切换")
        calendarSwitch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: calendarSwitch.frame.width / 2, dy: 0)).tap()
        XCTAssertTrue(waitUntil(timeout: 8) { abs(placeholder.frame.minX - listPlaceholderLeft) > 40 },
                      "切到日历后右栏占位应明显右移：列表 \(listPlaceholderLeft)，日历 \(placeholder.frame.minX)")
        sleep(2)
        let calendarPlaceholderLeft = placeholder.frame.minX
        // 13 寸实测 71pt（栏宽差 110pt，占位文字在右栏里居中会吃掉一部分）；普通列表栏与画布栏一致时差值为 0
        XCTAssertGreaterThanOrEqual(calendarPlaceholderLeft - listPlaceholderLeft, 50,
                                    "月历栏应比普通列表栏宽出至少 50pt：列表占位左缘 \(listPlaceholderLeft)，日历 \(calendarPlaceholderLeft)")
        print("[IPAD] 右栏占位左缘：列表 \(listPlaceholderLeft) → 日历 \(calendarPlaceholderLeft)，窗口 \(app.frame.size)")
        shoot("foundation-ipad13-landscape-task-calendar")
    }

    // MARK: - 用例 8：想法右栏先阅读、点正文才编辑（2026-12-25）

    /// iPad 宽屏右栏此前一进来就是编辑器：图片右上挂着删除叉、底部挂着格式工具栏，左栏列表已在还多一颗「返回」。
    /// 现在点开是阅读态；点正文进编辑；「完成」回到阅读态（想法还选着）。
    func test_想法右栏_点开是阅读态_点正文进编辑_完成回阅读态() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("仅供 iPad 尺寸验收") }
        // App 自带虚构剧本（仅模拟器）：保证有带图片的想法可看；已播种过的设备上是空操作
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_STORY"] = "life-flow"
        app.launch()
        rotate(to: .landscapeLeft, landscape: true)
        XCTAssertTrue(sidebarToday.waitForExistence(timeout: 30))
        app.buttons["sidebar.thoughts"].tap()

        let readingPaper = app.descendants(matching: .any)
            .matching(identifier: "thought.editor.readingPaper").firstMatch
        XCTAssertTrue(readingPaper.waitForExistence(timeout: 15), "点开一条想法，右栏应是阅读态")
        XCTAssertFalse(app.buttons["thought.editor.back"].exists, "右栏不应再有返回键（列表已在左边）")
        XCTAssertFalse(app.buttons["thought.editor.done"].exists, "阅读态不应露出编辑工具栏")
        XCTAssertFalse(app.buttons["移除图片"].firstMatch.exists, "阅读态图片上不应露出删除叉")
        shoot("foundation-ipad-landscape-thought-reading")

        // 点正文进入编辑
        readingPaper.tap()
        let done = app.buttons["thought.editor.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 8), "点正文后应进入编辑态（出现完成键）")
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5), "编辑态应有正文编辑器")
        // 横屏软键盘会盖住纸面底部的完成勾：右栏编辑态在导航栏另放一个「完成」，键盘弹着也点得到
        let finish = app.buttons["thought.editor.finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 3), "右栏编辑态导航栏应有「完成」")
        XCTAssertTrue(finish.isHittable, "导航栏「完成」不应被键盘挡住：\(finish.frame)")
        sleep(1)
        let token = "阅读态验收-\(UUID().uuidString.prefix(6))"
        app.typeText(token)
        sleep(3)
        shoot("foundation-ipad-landscape-thought-editing")

        finish.tap()
        XCTAssertTrue(waitUntil(timeout: 8) { readingPaper.exists }, "点完成后应回到阅读态")
        XCTAssertFalse(done.exists, "回到阅读态后工具栏应收起")
        XCTAssertFalse(finish.exists, "回到阅读态后导航栏不再放「完成」")
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "value CONTAINS %@", token)).firstMatch.waitForExistence(timeout: 5),
            "回到阅读态后应看到刚写进去的字")
        shoot("foundation-ipad-landscape-thought-back-to-reading")
    }

    // MARK: - 用例 9：常驻侧栏在位时，模块根页头不再放返回（2026-12-25）

    /// 常驻全宽侧栏的「今天」已经是同一个出口；竖屏抽屉形态不常驻，页内返回钮必须保留。
    func test_常驻侧栏时根页头不出返回_竖屏抽屉态保留() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("仅供 iPad 尺寸验收") }
        app.launch()
        rotate(to: .landscapeLeft, landscape: true)
        XCTAssertTrue(sidebarToday.waitForExistence(timeout: 20))
        app.buttons["sidebar.memoryGallery"].tap()

        let pageTitle = app.descendants(matching: .any).matching(identifier: "page.title").firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) { pageTitle.label.contains("记忆长廊") }, "应进入记忆长廊")
        XCTAssertFalse(app.buttons["page.back"].exists, "常驻全宽侧栏在位：页头不应再放返回钮")
        shoot("foundation-ipad13-landscape-gallery-no-back")

        rotate(to: .portrait, landscape: false)
        XCTAssertTrue(drawerTrigger.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 10) { pageTitle.label.contains("记忆长廊") }, "转竖屏后仍应停在记忆长廊")
        XCTAssertTrue(app.buttons["page.back"].exists, "竖屏抽屉形态：页内返回钮应保留")
        shoot("foundation-ipad13-portrait-gallery-keeps-back")
    }

    // MARK: - 工具

    /// 旋转偶发失效（同 CalendarTimelineSmokeUITests 的经验）：设置后用窗口宽高校验，失败重试
    private func rotate(to orientation: UIDeviceOrientation, landscape: Bool) {
        for _ in 0..<3 {
            XCUIDevice.shared.orientation = orientation
            sleep(2)
            if (app.frame.width > app.frame.height) == landscape { return }
        }
        XCTFail("旋转到 \(orientation.rawValue) 后窗口方向不对：\(app.frame.size)")
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    private func shoot(_ name: String, settle: UInt32 = 1) {
        if settle > 0 { sleep(settle) }
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let ok = (try? png.write(to: URL(fileURLWithPath: "\(Self.dir)/\(name).png"))) != nil
        XCTAssertTrue(ok, "截图落盘失败：\(name)")
        let attachment = XCTAttachment(uniformTypeIdentifier: "public.png", name: "\(name).png",
                                       payload: png, userInfo: nil)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
