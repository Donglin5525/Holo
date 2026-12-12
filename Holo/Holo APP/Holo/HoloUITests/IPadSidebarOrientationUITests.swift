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
