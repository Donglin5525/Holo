//
//  ThoughtGestureGateUITests.swift
//  HoloUITests
//
//  想法模块手势门禁套件（2026-09-26 五轮整改 R1 建立）：
//  核心手势路径的自动化回归门禁，此后想法模块任何改动必跑：
//  G1 左缘右滑返回 Holo / G2 侧栏开启时卡片滑动被门控（关侧栏不带出归档删除）/
//  G3 关闭态卡片左滑露归档删除 / G4 中部右滑不误退模块 / G5 左缘短划不退出 /
//  G6 编辑器内右滑不退模块（弹出层闸门）。
//
//  纪律（质量红线）：
//  - 全部用例无破坏性操作：只断言归档/删除按钮出现与否，绝不点按，真机跑也不动用户数据。
//  - 边缘手势 idb 合成触摸不可靠，XCUITest press+drag 是唯一可信自动化通道（在档经验）。
//  - 手势门禁必须真机跑才算数；模拟器绿只证明用例链路通，不证明真机手感（0926 整改原则）。
//

import XCTest

final class ThoughtGestureGateUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // 入口测试从首页开始，避免把首次安装引导误判为侧栏或编辑器故障。
        app.launchEnvironment["HOLO_BACKEND_URL"] = "http://127.0.0.1:9"
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-holoHomeTemplateStyle", "moonPhase",
            "-holo_onboarding_lightweight_v1_completed", "YES", "-holo_first_step_card_dismissed_v1", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["想法"].firstMatch.waitForExistence(timeout: 15))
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

    /// 首页 → 想法模块（以「打开导航侧栏」按钮出现为达位判据，侧栏形态特有）
    @discardableResult
    private func openThoughtModule() -> XCUIElement {
        let tile = app.buttons["想法"].firstMatch
        _ = tile.waitForExistence(timeout: 15)
        tile.tap()
        let sidebarButton = button(labelContains: ["打开导航侧栏"])
        _ = sidebarButton.waitForExistence(timeout: 12)
        return sidebarButton
    }

    /// 菜单已经移到右上角，闭合时横坐标也超过 100。左上角返回按钮随整个内容层平移。
    private var contentLeadingX: CGFloat {
        let back = app.buttons["返回 Holo"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(back.frame.width, 0)
        return back.frame.minX - app.frame.minX
    }

    private func sidebarOpenButton() -> XCUIElement {
        button(labelContains: ["打开导航侧栏"])
    }

    // MARK: - 手势

    /// 左缘右滑（标准返回）
    private func edgeSwipeRight() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// 内容层区域左滑（露出归档/删除；侧栏开启/关闭皆可执行）
    private func swipeCardLeft() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.35))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// 屏幕中部右滑（退出模块）
    private func middleSwipeRight() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// 需要卡片数据的用例前置：干净模拟器上现场造一条种子想法
    /// （编辑器自动保存 + onDisappear 兜底，无破坏性；已有卡片则直接复用）
    @discardableResult
    private func ensureThoughtCardExists() -> Bool {
        if anyElement(labelContains: ["想法内容"]).exists { return true }
        let fab = button(labelContains: ["新增想法"])
        guard fab.waitForExistence(timeout: 5), fab.isHittable else { return false }
        fab.tap()
        let editor = anyElement(labelContains: ["记录想法", "编辑想法"])
        guard editor.waitForExistence(timeout: 8) else { return false }
        let field = app.textViews.firstMatch
        guard field.waitForExistence(timeout: 5) else { return false }
        field.tap()
        field.typeText("手势门禁种子：查了一下东京住宿，新宿性价比高")
        sleep(1)
        // 左缘右滑关编辑器（编辑器自带 swipeBackToDismiss，onDisappear 兜底保存）
        edgeSwipeRight()
        return anyElement(labelContains: ["想法内容"]).waitForExistence(timeout: 10)
    }

    // MARK: - G0 首页基线（分辨 HomeView 常驻结构的 isHittable 是否本来就 false）

    func test_g0_homeBaseline_tabHittable() throws {
        _ = app.buttons.matching(NSPredicate(format: "label CONTAINS '记忆长廊' OR label CONTAINS '記憶長廊'")).firstMatch
            .waitForExistence(timeout: 15)
        let home = button(labelContains: ["记忆长廊", "記憶長廊"])
        XCTAssertTrue(home.exists)
        XCTAssertTrue(home.isHittable, "冷启动首页记忆长廊 Tab 的 isHittable 基线")
    }

    // MARK: - G1 边缘右滑返回 Holo

    func test_g1_edgeSwipe_returnsHome() throws {
        let sidebarButton = openThoughtModule()
        XCTAssertTrue(sidebarButton.exists, "应进入想法模块（侧栏形态）")

        edgeSwipeRight()
        sleep(1)

        let home = button(labelContains: ["记忆长廊", "記憶長廊"])
        XCTAssertTrue(home.waitForExistence(timeout: 8), "左缘右滑应返回 Holo")
        XCTAssertTrue(home.isHittable, "返回后首页应可操作")
    }

    // MARK: - G2 侧栏开启时卡片滑动被门控（0926 真机实报问题的门禁锁定）

    func test_g2_sidebarOpen_cardSwipeGated_noArchiveLeak() throws {
        _ = openThoughtModule()

        // 点菜单开侧栏
        sidebarOpenButton().tap()
        sleep(1)
        XCTAssertTrue(contentLeadingX > 100, "前置：侧栏应已开启")

        // 侧栏开着时在内容层左滑（历史上会 100% 带出归档/删除）
        swipeCardLeft()
        sleep(1)

        // 关侧栏（点内容层遮罩区）
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        sleep(1)
        XCTAssertLessThan(contentLeadingX, 100, "侧栏应已关闭")

        // 门控断言（2026-09-26 R1 修正判别通道）：闭合态幽灵按钮（opacity 0）在 iOS 26
        // XCUITest automation 树里常驻且 isHittable 不可靠（exists+hittable 双真，见当日 dump），
        // 泄露判定改用随露出翻转的 revealed 标识——它直接编码用户可见症状「按钮被带出」
        let leakPredicate = NSPredicate(
            format: "identifier == 'swipe-archive-revealed' OR identifier == 'swipe-delete-revealed'")
        let leakedButton = app.buttons.matching(leakPredicate).firstMatch
        let leaked = leakedButton.exists
        if leaked {
            // R1 排障：失败现场 AX 全量 dump（控制台），定位误命中元素真身
            print("=== G2 LEAK DUMP BEGIN ===")
            print("leaked frame=\(leakedButton.frame) identifier=\(leakedButton.identifier)")
            print(app.debugDescription)
            print("=== G2 LEAK DUMP END ===")
        }
        XCTAssertFalse(leaked, "侧栏开启期间的卡片左滑不应带出归档按钮（swipeGesturesEnabled 门控）")
    }

    // MARK: - G3 关闭态卡片左滑正常露出（门控不误伤）

    func test_g3_sidebarClosed_cardSwipe_revealsActions() throws {
        _ = openThoughtModule()
        XCTAssertTrue(ensureThoughtCardExists(), "前置：应有至少一条想法卡片（含现场种子）")

        swipeCardLeft()
        // 露出态标识断言（与 G2 同一判别通道，不依赖 AX 遮挡语义）
        let revealedArchive = app.buttons["swipe-archive-revealed"]
        if !revealedArchive.waitForExistence(timeout: 3) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "g3-swipe-not-revealed"
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertTrue(revealedArchive.exists, "关闭态卡片左滑应露出归档按钮")
        XCTAssertTrue(revealedArchive.isHittable, "露出的归档按钮应可交互")

        // 右滑收起（不点按钮，无破坏性）
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.35))
        start.press(forDuration: 0.05, thenDragTo: end)
        // revealed 标识消失即收起（waitForExistence 已负向轮询，这里留收起动画余量）
        sleep(1)
        let closed = !revealedArchive.exists
        XCTAssertTrue(closed, "右滑应收起操作按钮")
    }

    // MARK: - G4 中部右滑不误退模块（三段分区后口径更新：中部右滑=拉出侧栏属
    // 预期行为（G9 锁定），本条只锁「模块不退出」）

    func test_g4_middleSwipeRight_keepsModule() throws {
        _ = openThoughtModule()

        middleSwipeRight()

        // 侧栏拉出后按钮随内容层右移、被侧栏遮罩盖住，isHittable 不可靠；
        // 模块存续判据 = 按钮元素仍存在
        XCTAssertTrue(sidebarOpenButton().exists, "内容区右滑不得退出想法模块（拉出侧栏属预期，见 G9）")
    }

    // MARK: - G7 标签树无需越过主题长列表

    func test_g7_sidebarTagsImmediatelyAvailable_andTopicsSwitchable() throws {
        let sidebarButton = openThoughtModule()
        sidebarButton.tap()

        let tags = app.buttons["#标签"]
        let topics = app.buttons["主题"]
        XCTAssertTrue(tags.waitForExistence(timeout: 5), "标签入口应固定在侧栏顶部")
        XCTAssertTrue(topics.exists, "主题应与标签并列切换")
        XCTAssertTrue(anyElement(labelContains: ["我的 #标签"]).exists, "默认进入标签树")

        topics.tap()
        let topicHeader = anyElement(labelContains: ["Holo 串起的长期方向"])
        XCTAssertTrue(topicHeader.waitForExistence(timeout: 5), "切换主题后应显示主题分组")
        XCTAssertTrue(topics.isSelected)
        XCTAssertFalse(tags.isSelected)
        tags.tap()
        XCTAssertTrue(anyElement(labelContains: ["我的 #标签"]).waitForExistence(timeout: 5), "返回标签树不用重滚长列表")
        XCTAssertTrue(tags.isSelected)
        XCTAssertFalse(topics.isSelected)
    }

    // MARK: - G8 标签树纵向滚动与侧栏左滑关闭分开

    func test_g8_sidebarVerticalScrollStaysOpen_horizontalDragCloses() throws {
        let sidebarButton = openThoughtModule()
        sidebarButton.tap()
        XCTAssertGreaterThan(contentLeadingX, 100)

        let verticalStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.7))
        let verticalEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35))
        verticalStart.press(forDuration: 0.05, thenDragTo: verticalEnd)
        XCTAssertGreaterThan(contentLeadingX, 100, "滚动标签树不应误关侧栏")

        let horizontalStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.55))
        let horizontalEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.55))
        horizontalStart.press(forDuration: 0.05, thenDragTo: horizontalEnd)
        sleep(1)
        XCTAssertLessThan(contentLeadingX, 100, "在侧栏内左滑应关闭侧栏")
    }

    // MARK: - G5 左缘短划未过阈值时不退出模块

    func test_g5_shortEdgeSwipeDoesNotExit() throws {
        _ = openThoughtModule()

        // 左缘轻扫（小位移，低于开侧栏阈值时应回弹，不断开模块）
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)

        // 模块未退出：侧栏按钮仍在
        XCTAssertTrue(sidebarOpenButton().exists, "左缘小位移不应退出模块")
    }

    // MARK: - G6 编辑器内右滑不得退出模块（2026-09-26 R1 P0 实锤的门禁锁定：
    // 旧版中部右滑的 window pan 曾摸到 fullScreenCover 弹层触摸，
    // 把编辑中的想法连同模块一起退掉；保留回归门禁防止再次引入）

    func test_g6_editorSwipeRight_moduleStaysPut() throws {
        _ = openThoughtModule()

        // 打开编辑器（点首条卡片的正文）
        XCTAssertTrue(ensureThoughtCardExists(), "前置：应有想法卡片（含现场种子）")
        let content = anyElement(labelContains: ["想法内容"])
        content.tap()
        XCTAssertTrue(anyElement(labelContains: ["编辑想法"]).waitForExistence(timeout: 8), "前置：编辑器应打开")

        // 编辑器内中部右滑
        middleSwipeRight()
        sleep(1)

        // 编辑器仍在、模块仍在（修复前：模块+编辑器一起被退掉回首页）
        XCTAssertTrue(anyElement(labelContains: ["编辑想法"]).exists, "编辑器内右滑不应关闭编辑器")
        XCTAssertTrue(sidebarOpenButton().exists, "编辑器内右滑不应退出想法模块")
    }

    // MARK: - G9-G13 三段分区门禁（2026-09-26 手势三段分区：左缘=返回首页 /
    // 中部右滑=拉出标签树 / 侧栏内左滑=收起；拉出与收起对现有手势的三条让位）

    /// G9 中部右滑拉出侧栏并停靠（G4 断言模块不退，本条断言侧栏真被拉出）
    func test_g9_middleSwipeRight_pullsSidebarOpen() throws {
        _ = openThoughtModule()

        middleSwipeRight()
        sleep(1)

        XCTAssertGreaterThan(
            contentLeadingX, 100,
            "中部右滑应把标签树侧栏拉出并停靠（返回按钮随内容层右移）")
    }

    /// G10 侧栏停靠开时左缘右滑一步直达首页（不得只收侧栏），且再进模块侧栏已重置
    func test_g10_sidebarOpen_edgeSwipe_returnsHomeAndResets() throws {
        let sidebarButton = openThoughtModule()
        sidebarButton.tap()
        sleep(1)
        XCTAssertGreaterThan(contentLeadingX, 100, "前置：侧栏应已停靠开")

        edgeSwipeRight()
        sleep(2)

        let home = button(labelContains: ["记忆长廊", "記憶長廊"])
        XCTAssertTrue(home.waitForExistence(timeout: 8), "侧栏开着时左缘右滑应直达首页")
        XCTAssertTrue(home.isHittable, "返回后首页应可操作")

        // 退场重置：再进想法模块（点首页「想法」磁贴），侧栏是收起的（干净的想法流）
        let tile = app.buttons["想法"].firstMatch
        _ = tile.waitForExistence(timeout: 8)
        tile.tap()
        let reopened = sidebarOpenButton()
        XCTAssertTrue(reopened.waitForExistence(timeout: 12), "再次进入想法模块")
        XCTAssertLessThan(contentLeadingX, 100, "再次进入侧栏应为收起态（退场重置）")
    }

    /// 反复选择「全部想法」后，侧栏左边界仍应固定在屏幕左侧。
    func test_g10b_repeatedAllThoughts_keepsSidebarLeftAligned() throws {
        let openButton = openThoughtModule()
        var initialX: CGFloat?

        for _ in 0..<5 {
            openButton.tap()
            let allThoughts = app.buttons.matching(NSPredicate(format: "label == '全部想法'")).firstMatch
            XCTAssertTrue(allThoughts.waitForExistence(timeout: 5), "侧栏应显示全部想法入口")
            let currentX = allThoughts.frame.minX
            if let initialX {
                XCTAssertEqual(currentX, initialX, accuracy: 2,
                               "重复开合侧栏不应逐次改变组织树的左边界")
            } else {
                initialX = currentX
            }
            allThoughts.tap()
            XCTAssertTrue(openButton.waitForExistence(timeout: 5), "选中后应回到想法列表")
        }
    }

    /// G11 筛选 chips 行右滑：chips 容器自己滚，侧栏不被拉出（横向滚动让位①）
    /// 现状（2026-09-26）：侧栏形态下顶部筛选 chips 条不渲染
    /// （ThoughtSidebarRollout.isEnabled 时 filterBarView 退场），想法页暂无
    /// 横向滚动容器 → 让位规则①当前无用户可见触发场景，留位跳过。
    /// 顶部横滚元素回归时（V3 P1）去掉 skip，本条即生效。
    func test_g11_filterChipsSwipe_keepsSidebarClosed() throws {
        throw XCTSkip("侧栏形态暂无横向滚动容器；让位规则①为结构性防线（防横滚与拉出同向双动），顶部 chips 回归时启用")
    }

    func test_g11_filterChipsSwipe_keepsSidebarClosed_standby() throws {
        _ = openThoughtModule()

        // 定位筛选栏「全部」chip（精确等值匹配避免撞「全部想法」），行高内右滑
        let allChip = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == '全部'")).firstMatch
        guard allChip.waitForExistence(timeout: 8) else {
            throw XCTSkip("侧栏形态无筛选 chips，见上")
        }
        let chipFrame = allChip.frame
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: chipFrame.midX + 60, dy: chipFrame.midY))
        let end = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: min(chipFrame.midX + 240, app.frame.width - 8), dy: chipFrame.midY))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)

        XCTAssertLessThan(
            contentLeadingX, 100,
            "在横向滚动的筛选 chips 上右滑应让容器自己滚，不拉出侧栏")
    }

    /// G12 列表纵向滚动不拉侧栏（方向锁：纵向位移不触发横向拉出）
    func test_g12_verticalScroll_keepsSidebarClosed() throws {
        _ = openThoughtModule()

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)

        XCTAssertLessThan(
            contentLeadingX, 100,
            "纵向滚动列表不应把侧栏拉出（轴向锁）")
    }

    /// G13 卡片按钮展开态中部右滑：只收按钮、不拉侧栏（让位防双动）
    func test_g13_revealedCard_rightSwipe_collapsesOnly() throws {
        _ = openThoughtModule()
        XCTAssertTrue(ensureThoughtCardExists(), "前置：应有至少一条想法卡片（含现场种子）")

        // 左滑露出按钮
        swipeCardLeft()
        let revealedArchive = app.buttons["swipe-archive-revealed"]
        XCTAssertTrue(revealedArchive.waitForExistence(timeout: 3), "前置：归档按钮应已露出")

        // 右滑收按钮：起手必须在卡片内容区（卡片左移后按钮露出在右侧，
        // 中部起手会落在按钮上收不动）——与 G3 验证过的收起滑动同款
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.35))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)

        XCTAssertFalse(revealedArchive.exists, "右滑应收起操作按钮")
        XCTAssertLessThan(
            contentLeadingX, 100,
            "卡片展开态右滑只收按钮，不应同时拉出侧栏（防双动让位）")
    }

    // MARK: - C 复制入口门禁（2026-10-12「想法模块没有复制功能」补齐后锁定；
    // 口径本体（markdown 标记渲染掉/token 前缀保留/任务标记不输出）由
    // MarkdownTextViewNodePipelineTests 的 visiblePlainText 系单测锁定，此处锁 UI 入口）

    /// C1 卡片长按菜单含「复制」，点按后有「已复制」反馈
    func test_c1_longPressMenuCopyEntry() throws {
        _ = openThoughtModule()
        XCTAssertTrue(ensureThoughtCardExists(), "前置：应有想法卡片（含现场种子）")

        let card = anyElement(labelContains: ["想法内容"])
        card.press(forDuration: 1.2)

        let copyItem = app.buttons.matching(NSPredicate(format: "label == '复制'")).firstMatch
        XCTAssertTrue(copyItem.waitForExistence(timeout: 5), "长按卡片应弹出含「复制」的菜单")
        copyItem.tap()

        XCTAssertTrue(
            anyElement(labelContains: ["已复制"]).waitForExistence(timeout: 5),
            "点「复制」后应有「已复制」反馈")
    }

    /// C2 卡片「…」更多操作菜单含「复制文字」。
    /// confirmationDialog 的动作无法被合成事件触发（在档坑），只断言出现，不点按。
    func test_c2_moreActionsMenuCopyTextEntry() throws {
        _ = openThoughtModule()
        XCTAssertTrue(ensureThoughtCardExists(), "前置：应有想法卡片（含现场种子）")

        let more = button(labelContains: ["更多操作"])
        XCTAssertTrue(more.waitForExistence(timeout: 5), "前置：应有「更多操作」按钮")
        XCTAssertTrue(more.isHittable, "「更多操作」按钮应可交互")
        more.tap()

        XCTAssertTrue(
            anyElement(labelContains: ["复制文字"]).waitForExistence(timeout: 5),
            "「…」菜单应含「复制文字」")
    }

    // MARK: - C3 P0 验收：新建返回箭头、完成勾、轻保存状态与放弃本次记录确认流程

    func test_c_editorSaveStatusAndDiscardConfirmFlow() throws {
        _ = openThoughtModule()

        let fab = button(labelContains: ["新增想法"])
        XCTAssertTrue(fab.waitForExistence(timeout: 8), "新增想法入口应存在")
        fab.tap()

        // 1. 左上返回箭头 + 右下完成勾
        let backButton = app.buttons["thought.editor.back"].firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 8), "左上应显示保存并返回按钮")
        XCTAssertEqual(backButton.label, "保存并返回")

        let doneButton = app.buttons["thought.editor.done"].firstMatch
        XCTAssertTrue(doneButton.waitForExistence(timeout: 8), "右下应显示完成并保存按钮")
        XCTAssertEqual(doneButton.label, "完成并保存")

        // 2. 输入测试内容并等待自动保存（iOS 26 模拟器上新建编辑器自动聚焦，若 textViews.firstMatch 命中背景非可点节点，直接用坐标点击正文框）
        let token = "放弃验收-\(UUID().uuidString.prefix(6))"
        let textView = app.textViews.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? app.textViews.firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 5), "正文输入框应存在")
        if textView.isHittable {
            textView.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.25)).tap()
        }
        sleep(1)
        app.typeText(token)
        sleep(3)

        let savedShot = XCTAttachment(screenshot: app.screenshot())
        savedShot.name = "C-editor-autosave-status"
        savedShot.lifetime = .keepAlways
        add(savedShot)

        // 3. 点右上「更多操作」→「放弃本次记录」→ 底锚定确认卡
        // （注意：背后列表页也有「更多操作」按钮，这里必须限定在编辑器导航栏内）
        let moreButton = app.navigationBars.buttons["更多操作"].firstMatch
        XCTAssertTrue(moreButton.waitForExistence(timeout: 5), "右上更多操作菜单应存在")
        moreButton.tap()

        let discardMenuItem = app.buttons["thought.editor.discard"].firstMatch
        let discardFallback = app.buttons["放弃本次记录"].firstMatch
        let discardTarget = discardMenuItem.waitForExistence(timeout: 4) ? discardMenuItem : discardFallback
        XCTAssertTrue(discardTarget.waitForExistence(timeout: 4), "新建有内容会话菜单应出现放弃本次记录")
        discardTarget.tap()

        let confirmTitle = app.staticTexts["放弃这次记录？"].firstMatch
        XCTAssertTrue(confirmTitle.waitForExistence(timeout: 5), "应弹出放弃这次记录底锚定确认卡")

        let confirmShot = XCTAttachment(screenshot: app.screenshot())
        confirmShot.name = "C-editor-discard-confirm"
        confirmShot.lifetime = .keepAlways
        add(confirmShot)

        // 4. 点「继续编辑」取消放弃，应留在编辑器
        let continueBtn = app.buttons["继续编辑"].firstMatch
        XCTAssertTrue(continueBtn.waitForExistence(timeout: 4), "确认卡应有继续编辑按钮")
        continueBtn.tap()
        sleep(1)
        XCTAssertTrue(backButton.exists, "取消放弃后应留在编辑器")

        // 5. 再次点击放弃并确认「放弃记录」
        moreButton.tap()
        let discardAgain = discardMenuItem.waitForExistence(timeout: 4) ? discardMenuItem : discardFallback
        XCTAssertTrue(discardAgain.waitForExistence(timeout: 4))
        discardAgain.tap()

        let confirmDiscardBtn = app.buttons["放弃记录"].firstMatch
        XCTAssertTrue(confirmDiscardBtn.waitForExistence(timeout: 5), "确认卡应有放弃记录按钮")
        confirmDiscardBtn.tap()

        let closed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: backButton
        )
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 8), .completed, "确认放弃后应关闭编辑器")
        sleep(1)
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", token)).firstMatch.exists,
            "放弃后的新记录不应出现在列表中"
        )
    }
}

// MARK: - V2 视觉迁移的真实入口回归

/// 使用独立模拟器的虚构种子，不访问生产AI，不改用户记录。
final class HoloVisualV2SmokeUITests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(route: String = "home", dark: Bool = false, large: Bool = false) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_STORY"] = "life-flow"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_ROUTE"] = route
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-darkModeSetting", dark ? "dark" : "light"]
        if large {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
    }

    private func button(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func returnHome() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
        let home = button("记忆长廊")
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        XCTAssertTrue(home.isHittable, "模块退出后首页必须可操作")
    }

    func testHomeModulesAndReturn() {
        launch()
        XCTAssertTrue(button("记忆长廊").waitForExistence(timeout: 20))
        for name in ["任务", "财务", "健康", "想法", "习惯"] {
            XCTAssertTrue(button(name).exists, "品牌首页不能丢失\(name)入口")
            XCTAssertTrue(button(name).isHittable, "\(name)入口必须可点击")
        }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '今天，'")).firstMatch.exists, "中央品牌光球的今天操作不能丢失")
        capture("V2-首页-品牌光球")
        for name in ["任务", "财务", "健康", "想法", "习惯"] {
            button(name).tap()
            // 等真实导航完成，避免把首页截成模块证据。
            XCTAssertTrue(button("返回").waitForExistence(timeout: 10) || !button("记忆长廊").isHittable)
            capture("V2-\(name)")
            returnHome()
        }
    }

    private func diagShot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = "DIAG-" + name
        a.lifetime = .keepAlways
        add(a)
    }

    /// iOS 17/18/26 回归探针：Holo AI、个人页、记忆长廊、五个模块（含任务视图切换与左缘右滑不退化）。
    func testResidentModuleBackCloseAndSwipeRegression() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-holo_onboarding_lightweight_v1_completed", "YES"]
        app.launch()
        let gallery = app.buttons.matching(NSPredicate(format: "label == '记忆长廊'")).firstMatch
        XCTAssertTrue(gallery.waitForExistence(timeout: 15), "DIAG 首页没出现")
        diagShot("00-home")

        // 1. Holo AI：打开 → 点左上角关闭
        app.buttons.matching(NSPredicate(format: "label == '与 Holo 对话'")).firstMatch.tap()
        let aiClose = app.buttons.matching(NSPredicate(format: "label == '关闭'")).firstMatch
        XCTAssertTrue(aiClose.waitForExistence(timeout: 10), "DIAG Holo AI 没打开")
        sleep(2); diagShot("01-open-HoloAI")
        aiClose.tap()
        sleep(2); diagShot("02-after-tap-close-HoloAI")

        // 2. 个人页：打开 → 关闭
        app.buttons.matching(NSPredicate(format: "label == '个人'")).firstMatch.tap()
        let meClose = app.buttons.matching(NSPredicate(format: "label == '关闭个人页'")).firstMatch
        XCTAssertTrue(meClose.waitForExistence(timeout: 10), "DIAG 个人页没打开")
        sleep(2); diagShot("03-open-个人")
        meClose.tap()
        sleep(2); diagShot("04-after-tap-close-个人")

        // 3. 五个模块：打开 →（任务顺带验列表/时间轴切换）→ 点左上角返回
        for (i, name) in ["任务", "想法", "财务", "健康", "习惯"].enumerated() {
            app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch.tap()
            let backQuery = app.buttons.matching(NSPredicate(format: "label == '返回' OR label == '返回 Holo'"))
            XCTAssertTrue(backQuery.firstMatch.waitForExistence(timeout: 10), "DIAG " + name + " 模块页没打开")
            sleep(2)
            if name == "任务" {
                let listBtn = app.buttons.matching(NSPredicate(format: "label == '列表'")).firstMatch
                XCTAssertTrue(listBtn.waitForExistence(timeout: 5), "DIAG 任务列表按钮不存在")
                listBtn.tap()
                sleep(1); diagShot("05a-task-list")
                let timelineBtn = app.buttons.matching(NSPredicate(format: "label == '时间轴'")).firstMatch
                if timelineBtn.exists {
                    timelineBtn.tap()
                    sleep(1); diagShot("05b-task-timeline")
                }
            }
            // 优先按当前可见页头返回钮的 frame（左上角 y < 140）精确点击，避免常驻栈隐藏页残留元素干扰
            let candidates = backQuery.allElementsBoundByIndex.filter {
                $0.frame.width > 0 && $0.frame.height > 0 && $0.frame.minY < 140 && $0.frame.minX < 80
            }
            let targetBack = candidates.first(where: { $0.isHittable }) ?? candidates.last ?? backQuery.firstMatch
            let rect = targetBack.frame
            if rect.width > 0 && rect.height > 0 {
                app.coordinate(withNormalizedOffset: CGVector(dx: rect.midX / app.frame.width, dy: rect.midY / app.frame.height)).tap()
            } else {
                targetBack.tap()
            }
            sleep(2); diagShot(String(format: "%02d-after-back-", i + 6) + name)
        }

        // 4. 记忆长廊：打开 → 点返回
        gallery.tap()
        sleep(2)
        let backQuery = app.buttons.matching(NSPredicate(format: "label == '返回' OR label == '返回 Holo'"))
        if let visibleBack = backQuery.allElementsBoundByIndex.last(where: { $0.isHittable }) {
            visibleBack.tap()
            sleep(2); diagShot("11-after-back-记忆长廊")
        }

        // 5. 右滑退出不退化：再进任务 → 从左边缘右滑退出
        app.buttons.matching(NSPredicate(format: "label == '任务'")).firstMatch.tap()
        sleep(2); diagShot("12-open-任务-for-swipe")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(2); diagShot("13-after-swipe-任务")

        XCTAssertTrue(app.state == .runningForeground, "DIAG App 不在前台")
    }

    private func calendarScale(_ name: String) throws -> XCUIElement {
        // iOS 26 的单元素优化查询会返回无限坐标；完整查询保留真实窗口坐标。
        let element = app.buttons.allElementsBoundByIndex.first {
            $0.identifier == "calendar.scale.\(name)"
        }
        return try XCTUnwrap(element, "日历刻度入口必须存在")
    }

    private func tapCalendarScale(_ name: String) throws {
        let target = try calendarScale(name)
        let rect = target.frame
        XCTAssertTrue(rect.origin.x.isFinite && rect.origin.y.isFinite && !rect.isEmpty)
        XCTAssertTrue(app.frame.intersects(rect), "刻度必须位于可见屏幕内")
        // 模拟器的hittable查询异常，使用完整快照的真实坐标发出触摸，并验证实际选中状态。
        let point = app.coordinate(withNormalizedOffset: CGVector(
            dx: rect.midX / app.frame.width, dy: rect.midY / app.frame.height))
        point.tap()
        XCTAssertTrue(try calendarScale(name).isSelected, "触摸后必须实际切换刻度")
    }

    func testDarkLargeTypeAndCalendarContext() throws {
        launch(route: "memory-calendar", dark: true, large: true)
        XCTAssertTrue(app.buttons["calendar.scale.week"].waitForExistence(timeout: 20))
        capture("V2-深色大字体-长廊日")
        try tapCalendarScale("week")
        capture("V2-深色大字体-长廊周")
        try tapCalendarScale("month")
        try tapCalendarScale("day")
        capture("V2-深色大字体-长廊返回日")
    }

    func testTodayAndChatInputRemainAvailable() {
        launch(route: "daily-kanban")
        XCTAssertTrue(app.staticTexts["今天的安排"].waitForExistence(timeout: 20))
        capture("V2-今天")
        launch(route: "ai-actions")
        XCTAssertTrue(button("语音输入").waitForExistence(timeout: 20))
        XCTAssertTrue(button("图片识别记账").exists)
        XCTAssertTrue(app.textFields.firstMatch.exists || app.textViews.firstMatch.exists)
        capture("V2-对话")
        // 安装前入口闸门覆盖异步初始化和实际发送，不能只证明输入框存在。
        sleep(3)
        let input = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        input.tap()
        input.typeText("你好")
        let send = button("发送消息")
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        XCTAssertTrue(app.staticTexts["你好"].waitForExistence(timeout: 10))
    }
}

/// 动效不能改变完成与撤回行为；在真实入口验证，避免只测展示组件。
final class HoloMotionInteractionUITests: XCTestCase {
    private func verifyCompletionUndo(disableMotion: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_STORY"] = "life-flow"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_ROUTE"] = "home"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-holo.motion.completionFeedbackEnabled", disableMotion ? "NO" : "YES",
                               "-holo.motion.interactionEnabled", disableMotion ? "NO" : "YES"]
        app.launch()
        let tasks = app.buttons.matching(NSPredicate(format: "label == '任务'")).firstMatch
        XCTAssertTrue(tasks.waitForExistence(timeout: 20))
        tasks.tap()
        // 生活故事夹具的任务不一定到期于今天，明确进入全部清单，避免依赖当天日期和上次筛选。
        // 2026-11-05 拍板：筛选行整行点击拉出左侧侧栏，范围选择在侧栏顶部；选完点 ✕ 关闭。
        let scope = app.buttons["tasks.scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 10))
        scope.tap()
        let sidebar = app.otherElements["quadrant.sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 8))
        let allTasks = sidebar.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '全部未完成'")
        ).firstMatch
        XCTAssertTrue(allTasks.waitForExistence(timeout: 8))
        allTasks.tap()
        let closeButton = app.buttons["quadrant.sidebar.close"]
        XCTAssertTrue(closeButton.waitForExistence(timeout: 4))
        closeButton.tap()
        let scopeClosed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                   object: sidebar)
        XCTAssertEqual(XCTWaiter.wait(for: [scopeClosed], timeout: 5), .completed,
                       "关闭后侧栏必须真正消失，不能继续点击背后的幽灵元素")
        // 2026-11-05 拍板后默认四象限；本用例验证列表行完成链路，先切到列表视图
        let more = app.buttons["更多"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 4))
        more.tap()
        let listSwitch = app.buttons["列表"].firstMatch
        XCTAssertTrue(listSwitch.waitForExistence(timeout: 4), "菜单应列出视图切换")
        listSwitch.tap()
        sleep(1)
        let completion = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.completion.' AND label BEGINSWITH '完成'")).firstMatch
        // 远期任务按产品规则默认折叠，测试通过分组按钮展开真实记录。
        for title in ["本周", "稍后", "未安排"] where !completion.exists {
            let group = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + "、")).firstMatch
            if group.exists { group.tap() }
        }
        XCTAssertTrue(completion.waitForExistence(timeout: 15), "应能找到真实任务完成入口")
        let identifier = completion.identifier
        let originalLabel = completion.label
        // iOS 26 的局部元素查询可能给出错误 hittable；用完整快照坐标实际触摸，
        // 最终仍必须看到撤回并验证真实状态恢复，不能以坐标发送成功代替业务成功。
        guard let target = app.buttons.allElementsBoundByIndex.first(where: { $0.identifier == identifier }) else {
            return XCTFail("完成入口应存在")
        }
        let rect = target.frame
        // 宿主布局管线会给出 44-1e-13 级的浮点尾差；断言意图是「≥44 热区」，留半点容差
        XCTAssertGreaterThanOrEqual(rect.width, 43.5)
        XCTAssertGreaterThanOrEqual(rect.height, 43.5)
        XCTAssertTrue(app.frame.intersects(rect))
        app.coordinate(withNormalizedOffset: CGVector(dx: rect.midX / app.frame.width,
                                                      dy: rect.midY / app.frame.height)).tap()
        let undo = app.buttons["holo.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 2), "动画开启或关闭时都必须可撤回")
        undo.tap()
        let restored = app.buttons[identifier]
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@ AND value == '未完成'", originalLabel), object: restored)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "撤回后必须恢复未完成，不得残留完成状态")
        app.terminate()
    }

    func testExpandedStepControlsRemainIndependent() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_STORY"] = "life-flow"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_ROUTE"] = "home"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let tasks = app.buttons["任务"].firstMatch
        XCTAssertTrue(tasks.waitForExistence(timeout: 20))
        tasks.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.row.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let rowID = row.identifier
        row.tap()
        let detailLink = app.buttons["详情 ›"].firstMatch
        if detailLink.exists { detailLink.tap() }
        let detailInput = app.textFields["task.detail.addStep"].exists ? app.textFields["task.detail.addStep"] : app.textViews["task.detail.addStep"]
        XCTAssertTrue(detailInput.waitForExistence(timeout: 8))
        for _ in 0..<4 where !detailInput.isHittable { app.swipeUp() }
        let initialStepCount = app.buttons.matching(identifier: "checkItemMenuButton").count
        detailInput.tap()
        detailInput.typeText("polish step A\n")
        let firstStepAdded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count >= %d", initialStepCount + 1),
                                                      object: app.buttons.matching(identifier: "checkItemMenuButton"))
        XCTAssertEqual(XCTWaiter.wait(for: [firstStepAdded], timeout: 5), .completed)
        detailInput.typeText("polish step B\n")
        let secondStepAdded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count >= %d", initialStepCount + 2),
                                                       object: app.buttons.matching(identifier: "checkItemMenuButton"))
        XCTAssertEqual(XCTWaiter.wait(for: [secondStepAdded], timeout: 5), .completed)
        let detailShot = XCTAttachment(screenshot: app.screenshot())
        detailShot.name = "精修-任务详情-连续添加步骤"
        detailShot.lifetime = .keepAlways
        add(detailShot)
        app.navigationBars.buttons.firstMatch.tap()
        let detailClosed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: detailInput)
        XCTAssertEqual(XCTWaiter.wait(for: [detailClosed], timeout: 5), .completed)
        XCTAssertTrue(app.buttons[rowID].waitForExistence(timeout: 8))
        if !app.textFields["加一步，回车保存"].exists { app.buttons[rowID].tap() }
        let step = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.step.' AND value == '未完成'")).firstMatch
        XCTAssertTrue(step.waitForExistence(timeout: 5))
        let stepID = step.identifier
        step.tap()
        let checked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '已完成'"), object: app.buttons[stepID])
        XCTAssertEqual(XCTWaiter.wait(for: [checked], timeout: 5), .completed)
        let inlineInput = app.textFields["加一步，回车保存"]
        XCTAssertTrue(inlineInput.exists, "勾子任务不得触发标题按钮收起整行")
        let inlineStepCount = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.step.'")).count
        inlineInput.tap()
        inlineInput.typeText("polish step C\n")
        let thirdStepAdded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count >= %d", inlineStepCount + 1),
                                                      object: app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.step.'")))
        XCTAssertEqual(XCTWaiter.wait(for: [thirdStepAdded], timeout: 5), .completed,
                       "展开态输入必须独立接收并真实保存")
        let expandedShot = XCTAttachment(screenshot: app.screenshot())
        expandedShot.name = "精修-任务展开-独立操作"
        expandedShot.lifetime = .keepAlways
        add(expandedShot)
    }

    func testCompletionCanBeUndoneWithMotion() {
        verifyCompletionUndo(disableMotion: false)
    }

    func testCompletionCanBeUndoneWithoutMotion() {
        verifyCompletionUndo(disableMotion: true)
    }
}

/// 专用 iPad 模拟器横竖屏验证，覆盖共享可见性环境下的主要操作入口。
final class HoloMotionIPadUITests: XCTestCase {
    func testPortraitAndLandscapeEntrypoints() {
        continueAfterFailure = false
        defer { XCUIDevice.shared.orientation = .portrait }
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            for route in ["home", "daily-kanban", "ai-actions", "memory-calendar"] {
                let app = XCUIApplication()
                app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
                app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_STORY"] = "life-flow"
                app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_ROUTE"] = route
                app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
                app.launch()
                switch route {
                case "home":
                    XCTAssertTrue(app.buttons["记忆长廊"].firstMatch.waitForExistence(timeout: 20))
                    for label in ["任务", "财务", "想法", "习惯", "健康"] {
                        XCTAssertTrue(app.buttons[label].firstMatch.isHittable, "宽屏首页的\(label)必须可操作")
                    }
                case "daily-kanban":
                    XCTAssertTrue(app.staticTexts["今天的安排"].waitForExistence(timeout: 20))
                case "ai-actions":
                    XCTAssertTrue(app.buttons["语音输入"].firstMatch.waitForExistence(timeout: 20))
                    XCTAssertTrue(app.textFields.firstMatch.exists || app.textViews.firstMatch.exists)
                default:
                    XCTAssertTrue(app.buttons["calendar.scale.week"].waitForExistence(timeout: 20))
                }
                XCTAssertEqual(app.state, .runningForeground)
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "动效复验-iPad-\(orientation.rawValue)-\(route)"
                attachment.lifetime = .keepAlways
                add(attachment)
                app.terminate()
            }
        }
    }
}

/// 通过系统设置启用减少动态效果，不用 App 内假开关替代真实无障碍环境。
final class HoloMotionAccessibilityUITests: XCTestCase {
    func testSystemReduceMotionKeepsEntrypointsAvailable() {
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launchArguments = ["-AppleLanguages", "(en)"]
        settings.launch()
        let accessibility = settings.buttons.matching(NSPredicate(format: "label == 'Accessibility' OR label == '辅助功能'")).firstMatch
        for _ in 0..<5 { settings.swipeDown() }
        for _ in 0..<6 where !accessibility.isHittable { settings.swipeUp() }
        XCTAssertTrue(accessibility.waitForExistence(timeout: 10), settings.debugDescription)
        accessibility.tap()
        let motion = settings.descendants(matching: .any).matching(NSPredicate(format: "label == 'Motion' OR label == '动态效果'")).firstMatch
        XCTAssertTrue(motion.waitForExistence(timeout: 10), settings.debugDescription)
        motion.tap()
        let reduced = settings.switches.matching(NSPredicate(format: "label == 'Reduce Motion' OR label == '减弱动态效果'")).firstMatch
        XCTAssertTrue(reduced.waitForExistence(timeout: 10), settings.debugDescription)
        // iOS 26 将含文字的整行暴露为 Switch；默认 tap 实际点在行中央，不能切换右侧开关。
        func tapReducedSwitch() {
            guard let control = settings.switches.allElementsBoundByIndex.first(where: {
                $0.identifier == "REDUCE_MOTION" || $0.label == "Reduce Motion" || $0.label == "减弱动态效果"
            }) else { XCTFail("应能定位系统减少动态效果开关"); return }
            let rect = control.frame
            XCTAssertTrue(rect.origin.x.isFinite && rect.origin.y.isFinite && !rect.isEmpty)
            settings.coordinate(withNormalizedOffset: CGVector(
                dx: (rect.maxX - 28) / settings.frame.width,
                dy: rect.midY / settings.frame.height)).tap()
        }
        let originallyEnabled = reduced.value as? String == "1"
        defer {
            settings.activate()
            if !originallyEnabled, reduced.value as? String == "1" { tapReducedSwitch() }
            settings.terminate()
        }
        if !originallyEnabled { tapReducedSwitch() }
        let enabledExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: reduced)
        XCTAssertEqual(XCTWaiter.wait(for: [enabledExpectation], timeout: 3), .completed, settings.debugDescription)
        for route in ["daily-kanban", "ai-actions", "memory-calendar"] {
            let app = XCUIApplication()
            app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
            app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_STORY"] = "life-flow"
            app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_ROUTE"] = route
            app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            app.launch()
            if route == "daily-kanban" {
                XCTAssertTrue(app.staticTexts["今天的安排"].waitForExistence(timeout: 20))
            } else if route == "ai-actions" {
                XCTAssertTrue(app.buttons["语音输入"].firstMatch.waitForExistence(timeout: 20))
                XCTAssertTrue(app.textFields.firstMatch.exists || app.textViews.firstMatch.exists)
            } else {
                XCTAssertTrue(app.buttons["calendar.scale.week"].waitForExistence(timeout: 20))
            }
            XCTAssertEqual(app.state, .runningForeground)
            app.terminate()
        }
    }
}

// MARK: - 主题徽章宽度与滚动顺序回归


final class ThoughtTopicBadgeUITests: XCTestCase {
    private func verifyBadges(largeType: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
        app.launchEnvironment["HOLO_THOUGHT_TOPIC_BADGE_GATE"] = "1"
        // 只测显示和滚动；不要让自动整理在测试中修改虚构关系。
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-holo_coach_home_tour_v1_seen", "YES",
                               "-thoughts.automaticOrganization.enabled", "NO",
                               "-isThoughtAutoOrganizationEnabled", "NO"]
        if largeType {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let thoughts = app.buttons.matching(NSPredicate(format: "label == '想法'")).firstMatch
        XCTAssertTrue(thoughts.waitForExistence(timeout: 20))
        thoughts.tap()
        // 最大辅助字号下徽章可能在首屏以下，先滚动再等待惰性列表加载测试卡片。
        let scroll = app.scrollViews.firstMatch
        let fixtureBadge = app.buttons.matching(NSPredicate(format:
            "identifier BEGINSWITH 'thought.topic.BAD6E100-0000-0000-0000-'")).firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        for _ in 0..<4 where !fixtureBadge.exists { scroll.swipeUp() }
        XCTAssertTrue(fixtureBadge.waitForExistence(timeout: 5))

        func visibleBadges() -> [XCUIElement] {
            // 完整快照避免 iOS 26 单元素优化查询返回无限坐标。
            app.buttons.allElementsBoundByIndex.filter {
                $0.identifier.hasPrefix("thought.topic.BAD6E100") && app.frame.intersects($0.frame)
            }
        }
        var observedKinds = Set<Int>()
        func verifyVisible() {
            let badges = visibleBadges()
            XCTAssertFalse(badges.isEmpty)
            for badge in badges {
                XCTAssertGreaterThanOrEqual(badge.frame.minX, app.frame.minX + 20)
                XCTAssertLessThanOrEqual(badge.frame.maxX, app.frame.maxX - 20,
                                         "主题徽章不能撑宽卡片或越出页面")
            }
            let groups = Dictionary(grouping: badges) { String($0.identifier.split(separator: ".")[2]) }
            for (thought, group) in groups where group.count == 2 {
                guard let index = Int(thought.suffix(12)) else { continue }
                observedKinds.insert(index % 3)
                let ordered = group.sorted {
                    if abs($0.frame.minY - $1.frame.minY) > 1 { return $0.frame.minY < $1.frame.minY }
                    return $0.frame.minX < $1.frame.minX
                }
                let firstTitles = ["Holo 产品开发与运营", "持续记录产品开发过程与用户反馈", String(repeating: "超长主题名称", count: 12)]
                XCTAssertTrue(ordered[0].label.hasPrefix("主题 \(firstTitles[index % 3])"),
                              "滚动和换行后，主题名称的显示顺序必须稳定")
            }
            XCTAssertFalse(app.staticTexts["Holo 已归入"].exists)
            XCTAssertFalse(app.staticTexts["已加入"].exists)
        }
        for _ in 0..<4 where visibleBadges().isEmpty { scroll.swipeUp() }
        verifyVisible()
        for _ in 0..<3 {
            scroll.swipeUp()
            verifyVisible()
        }
        for _ in 0..<3 { scroll.swipeDown(); if !visibleBadges().isEmpty { verifyVisible() } }
        XCTAssertEqual(observedKinds, [0, 1, 2], "必须覆盖双主题、长名称与超长名称三类卡片")
        app.terminate()
    }

    func testTwoTopicsRemainBoundedAndOrderedWhileScrolling() throws {
        try verifyBadges(largeType: false)
    }

    func testLongTopicsRemainBoundedAtAccessibilitySize() throws {
        try verifyBadges(largeType: true)
    }
}

/// 真机只读取现有卡片并滚动，不播种、不编辑用户记录。
final class ThoughtTopicBadgeDeviceUITests: XCTestCase {
    func testExistingTopicsKeepTheirPositionsAndStayInsideScreen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let thoughts = app.buttons.matching(NSPredicate(format: "label == '想法'")).firstMatch
        XCTAssertTrue(thoughts.waitForExistence(timeout: 20))
        thoughts.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'thought.topic.'"))
            .firstMatch.waitForExistence(timeout: 15))
        var orderByThought: [String: [String]] = [:]
        var repeatedPairCount = 0
        func inspect() {
            let badges = app.buttons.allElementsBoundByIndex.filter {
                $0.identifier.hasPrefix("thought.topic.") && app.frame.intersects($0.frame)
            }
            for badge in badges {
                XCTAssertGreaterThanOrEqual(badge.frame.minX, app.frame.minX + 20)
                XCTAssertLessThanOrEqual(badge.frame.maxX, app.frame.maxX - 20)
            }
            let groups = Dictionary(grouping: badges) { String($0.identifier.split(separator: ".")[2]) }
            for (thought, group) in groups where group.count == 2 {
                let order = group.sorted {
                    if abs($0.frame.minY - $1.frame.minY) > 1 { return $0.frame.minY < $1.frame.minY }
                    return $0.frame.minX < $1.frame.minX
                }.map(\.identifier)
                if let previous = orderByThought[thought] {
                    XCTAssertEqual(order, previous, "真实双主题卡片滚动重绘后不能交换位置")
                    repeatedPairCount += 1
                }
                orderByThought[thought] = order
            }
        }
        inspect()
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<3 { scroll.swipeUp(); inspect() }
        for _ in 0..<3 { scroll.swipeDown(); inspect() }
        XCTAssertGreaterThan(repeatedPairCount, 0, "必须实际复查至少一张双主题卡片")
        app.terminate()
    }
}


/// 性能修复的交互回归：切档确实生效，照片上的纵向拖动仍带动日回放。
final class MemoryGalleryPerformanceSmokeUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_ROUTE"] = "memory-gallery-multi-photo"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["calendar.scale.day"].waitForExistence(timeout: 30))
        return app
    }

    private func scale(_ name: String, in app: XCUIApplication) throws -> XCUIElement {
        try XCTUnwrap(app.buttons.allElementsBoundByIndex.first { $0.identifier == "calendar.scale.\(name)" })
    }

    func testRepeatedScaleSwitchAndScrollRemainAvailable() throws {
        let app = launch()
        for _ in 0..<3 {
            for name in ["week", "month", "day"] {
                let rect = try scale(name, in: app).frame
                XCTAssertTrue(rect.midX.isFinite && rect.midY.isFinite && app.frame.intersects(rect))
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: rect.midX, dy: rect.midY)).tap()
                let selected = try scale(name, in: app)
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: selected)
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
                if name == "day" {
                    app.swipeUp()
                    app.swipeDown()
                }
            }
        }
    }

    func testVerticalDragOnPhotoMovesReplay() throws {
        let app = launch()
        let photo = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'daily.replay.photo.'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        let rect = photo.frame
        XCTAssertTrue(rect.midX.isFinite && rect.midY.isFinite && app.frame.intersects(rect))
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: rect.midX, dy: rect.midY))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: rect.midX, dy: max(150, rect.midY - 240)))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(!photo.isHittable || photo.frame.midY < rect.midY - 30, "照片上的上滑必须实际移动列表")
    }
}
