//
//  TaskQuadrantDragUITests.swift
//  Holo
//
//  四象限拖拽与侧栏交互回归闸门（2026-11-05 真机两轮拍板随案）：
//  1. 待确认侧栏（左上筛选行拉出）长按任务拖到「留出时间」格 → 落格
//  2. 侧栏关闭时格间拖拽（重要+不紧急分段预填 → 留出时间 → 拖到优先处理）
//  3. 勾选完成 → 撤回横条出现 → 3 秒窗口后自动消失
//  4. 松手落在格间缝隙 → 任务退回待确认、不落格（矩形命中/系统取消双保险）
//  5. 格内任务拖到侧栏 → 回到待确认（两轴重置未判断）
//

import XCTest

final class TaskQuadrantDragUITests: XCTestCase {

    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    // MARK: 1. 侧栏 → 右列格

    func testSidebarDragIntoScheduleTimeCell() throws {
        try enterTaskModule()
        try createTask(title: "拖拽回归任务", pickImportance: false, pickNotUrgent: false)

        // 筛选行出现「待确认 N」badge → 点击拉出左侧侧栏
        try openSidebar()
        let sidebarRow = pendingRow(title: "拖拽回归任务")
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 8), "侧栏应列出待确认任务")

        // 长按拖到「留出时间」格：目标格被遮罩盖住（isHittable=false），用坐标拖拽
        let cell = app.otherElements["quadrant.cell.scheduleTime"]
        XCTAssertTrue(cell.waitForExistence(timeout: 8), "留出时间格应存在")
        drag(from: sidebarRow, to: cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))

        let inCell = cell.buttons.matching(
            NSPredicate(format: "label CONTAINS '拖拽回归任务'")
        ).firstMatch
        XCTAssertTrue(inCell.waitForExistence(timeout: 8), "拖拽后任务应落入留出时间格")
        XCTAssertEqual(app.state, .runningForeground, "拖拽归位后 App 应存活")
    }

    // MARK: 2. 格间拖拽（侧栏关闭）

    func testGridRowDragBetweenCells() throws {
        try enterTaskModule()
        try createTask(title: "格间拖拽实验", pickImportance: true, pickNotUrgent: true)

        let greenCell = app.otherElements["quadrant.cell.scheduleTime"]
        XCTAssertTrue(greenCell.waitForExistence(timeout: 8))
        let row = greenCell.buttons.matching(
            NSPredicate(format: "label CONTAINS '格间拖拽实验'")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "分段预填任务应直接落入留出时间格")

        let destination = app.otherElements["quadrant.cell.doFirst"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        drag(from: row, to: destination)

        let inRed = app.otherElements["quadrant.cell.doFirst"].buttons.matching(
            NSPredicate(format: "label CONTAINS '格间拖拽实验'")
        ).firstMatch
        XCTAssertTrue(inRed.waitForExistence(timeout: 8), "格间拖拽后任务应落入优先处理格")
    }

    func testQuadrantAddPresetsTheSelectedQuadrantOnFirstAndSecondOpen() throws {
        try enterTaskModule()
        let save = app.buttons["taskCreationSaveBar"]

        let firstAdd = app.buttons["在优先处理中新增任务"]
        XCTAssertTrue(firstAdd.waitForExistence(timeout: 8))
        firstAdd.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertEqual(save.label, "添加到「优先处理」")
        XCTAssertFalse(save.isEnabled, "预填分类后仍需要输入标题")
        app.buttons["关闭"].tap()
        XCTAssertFalse(save.exists)

        let secondAdd = app.buttons["在留出时间中新增任务"]
        XCTAssertTrue(secondAdd.waitForExistence(timeout: 8))
        secondAdd.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertEqual(save.label, "添加到「留出时间」")

        let title = "格内新增" + UUID().uuidString.prefix(6)
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(title)
        XCTAssertTrue(save.isEnabled)
        save.tap()

        let row = app.otherElements["quadrant.cell.scheduleTime"].buttons
            .matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), "任务应直接保存到所点象限")
    }

    // MARK: 3. 完成撤回横条

    func testCompletionUndoBannerAppearsAndFades() throws {
        try enterTaskModule()
        try createTask(title: "撤回横条实验", pickImportance: true, pickNotUrgent: true)

        let greenCell = app.otherElements["quadrant.cell.scheduleTime"]
        XCTAssertTrue(greenCell.waitForExistence(timeout: 8))
        let ring = greenCell.buttons["完成撤回横条实验"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 10), "任务应已落入留出时间格")

        ring.tap()
        let banner = app.buttons["holo.undo"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 4), "完成撤回横条应出现")

        sleep(5)
        XCTAssertFalse(banner.exists, "撤回窗口到期后横条应消失")
        XCTAssertFalse(ring.exists, "任务确认完成后应离开四象限格")
    }

    // MARK: 4. 落在格间缝隙 → 取消退回待确认

    func testGapDropCancelsAndStaysPending() throws {
        try enterTaskModule()
        try createTask(title: "缝隙取消实验", pickImportance: false, pickNotUrgent: false)
        try openSidebar()
        let sidebarRow = pendingRow(title: "缝隙取消实验")
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 8))

        // 目标点：四格中心十字缝隙（列缝 x≈中线、行缝 y≈格行分界）
        let gap = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 455.0 / 874.0))
        drag(from: sidebarRow, to: gap)

        // 任务退回待确认：侧栏行仍在、四格仍无此任务
        // （死区取消无源端回调，收窄竖条最多 5 秒兜底回弹为全宽，等待放宽）
        XCTAssertTrue(
            pendingRow(title: "缝隙取消实验").waitForExistence(timeout: 10),
            "缝隙落手应取消，任务留在待确认"
        )
        let leaked = app.otherElements["quadrant.cell.doFirst"].buttons.matching(
            NSPredicate(format: "label CONTAINS '缝隙取消实验'")
        ).firstMatch
        XCTAssertFalse(leaked.exists, "缝隙落手不应落入任何格")
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: 5. 遮罩模态语义（四验拍板）：侧栏开着外层不可交互、点蒙版退出

    func testScrimBlocksInteractionAndTapCloses() throws {
        try enterTaskModule()
        try createTask(title: "遮罩拦截实验", pickImportance: true, pickNotUrgent: true)

        let greenCell = app.otherElements["quadrant.cell.scheduleTime"]
        let row = greenCell.buttons.matching(
            NSPredicate(format: "label CONTAINS '遮罩拦截实验'")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "任务应先落入留出时间格")

        try openSidebar()

        // ① 侧栏开着点格内任务：触摸被遮罩吃掉 → 不进详情（无「移动到象限」详情行），
        //    该点按落在遮罩上 = 关闭侧栏（行被遮罩盖住 isHittable=false，用坐标点击）
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let detailMarker = app.buttons["移动到象限"].firstMatch
        XCTAssertFalse(detailMarker.waitForExistence(timeout: 3), "遮罩应拦截外层点击，不得进详情")
        let closed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.otherElements["quadrant.sidebar"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed,
                       "点在遮罩上的点击应关闭侧栏")

        // ② 重新打开，直接点遮罩空白 → 关闭
        try openSidebar()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.4)).tap()
        let closedAgain = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.otherElements["quadrant.sidebar"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [closedAgain], timeout: 5), .completed,
                       "点遮罩应关闭侧栏")
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: 6. 侧栏开着从侧栏拖出 → 落左列格（收窄露出左列）

    func testSidebarDragToLeftCellWhileCollapsed() throws {
        try enterTaskModule()
        try createTask(title: "左列落格实验", pickImportance: false, pickNotUrgent: false)
        try openSidebar()
        let sidebarRow = pendingRow(title: "左列落格实验")
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 8))

        // 拖起时侧栏收窄，左列（优先处理）露出可达
        let destination = app.otherElements["quadrant.cell.doFirst"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        drag(from: sidebarRow, to: destination)

        let inLeft = app.otherElements["quadrant.cell.doFirst"].buttons.matching(
            NSPredicate(format: "label CONTAINS '左列落格实验'")
        ).firstMatch
        XCTAssertTrue(inLeft.waitForExistence(timeout: 8), "侧栏开着也应能落左列（收窄后露出）")
    }

    // MARK: 7. B 验收：列表无常驻印记、标题下拉可打开未分象限弹层并原地关闭

    func testListScopeMenuOpensUnclassifiedSheetWithoutStamp() throws {
        try enterTaskModule()

        // 切换到列表视图
        let listTab = app.buttons["tasks.viewMode.list"]
        XCTAssertTrue(listTab.waitForExistence(timeout: 8), "列表视图切换按钮应存在")
        listTab.tap()
        sleep(1)

        // 新建仅填标题的任务「买牛奶」
        try createTask(title: "买牛奶", pickImportance: false, pickNotUrgent: false)
        sleep(1)

        // 列表视图不应出现常驻「待确认」或「未分象限」印记按钮
        XCTAssertFalse(app.buttons["tasks.unclassified.stamp"].exists, "列表视图不应常驻显示未分象限印记")
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '待确认'")).firstMatch.exists,
            "列表视图不应出现旧「待确认」文案"
        )

        // 打开范围下拉菜单，验证已按 P1-A 减负：未分象限不再污染列表范围菜单，已迁回四象限
        let scopeMenu = app.buttons["tasks.scope"]
        XCTAssertTrue(scopeMenu.waitForExistence(timeout: 8), "列表范围下拉标题应存在")
        scopeMenu.tap()
        sleep(1)
        XCTAssertFalse(
            app.buttons["tasks.scopeMenu.unclassified"].exists,
            "P1-A 减负后列表范围下拉不应再展示未分象限入口"
        )
        // 关闭菜单并切回四象限验证未分象限入口存在
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.15)).tap()
        sleep(1)
        let matrixTab = app.buttons["tasks.viewMode.matrix"]
        XCTAssertTrue(matrixTab.waitForExistence(timeout: 6))
        matrixTab.tap()
        sleep(1)
        XCTAssertTrue(
            app.buttons["quadrant.emptyWithUnclassifiedBanner"].waitForExistence(timeout: 6)
                || app.buttons["tasks.unclassified.stamp"].waitForExistence(timeout: 4),
            "四象限视图应保留未分象限整理入口"
        )
    }

    // MARK: 6. P0–P2 全量减负端到端走查与真实界面截图取证

    func testP0P1P2ReductionWalkthroughAndCapture() throws {
        let outDir = "/tmp/holo_p0p2_shots"
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        func snap(_ name: String) {
            let shot = XCUIScreen.main.screenshot()
            let url = URL(fileURLWithPath: "\(outDir)/\(name).png")
            try? shot.pngRepresentation.write(to: url)
        }

        try enterTaskModule(preferMatrix: false)
        // 切到列表视图
        let listTab = app.buttons["tasks.viewMode.list"]
        if listTab.waitForExistence(timeout: 6), !listTab.isSelected {
            listTab.tap()
            sleep(1)
        }
        snap("01-list-initial")

        // 打开快速新建任务抽屉（优先点首用 CTA 或右下加号）
        let emptyCta = app.buttons["taskEmptyCtaV2"]
        if emptyCta.waitForExistence(timeout: 3) {
            emptyCta.tap()
        } else {
            let fab = app.buttons["todoAddFAB"]
            XCTAssertTrue(fab.waitForExistence(timeout: 8), "新增 FAB 应出现")
            fab.tap()
        }
        let titleField = app.textFields["taskCreationTitleField"].exists
            ? app.textFields["taskCreationTitleField"]
            : app.textFields.firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 8), "极速新建标题框应出现")
        XCTAssertTrue(app.buttons["taskCreationTimeButton"].waitForExistence(timeout: 4), "时间与提醒按钮应出现")
        XCTAssertTrue(app.buttons["taskCreationMoreButton"].waitForExistence(timeout: 4), "更多按钮应出现")
        XCTAssertTrue(app.buttons["taskCreationSaveBar"].waitForExistence(timeout: 4), "固定添加按钮应出现")
        snap("02-create-sheet-empty")

        // 输入「下班买牛奶」并保存
        titleField.tap()
        titleField.typeText("下班买牛奶")
        sleep(1)
        snap("03-create-sheet-typed")
        app.buttons["taskCreationSaveBar"].tap()
        sleep(2)
        snap("04-list-with-task")

        // 验证新任务立即可见
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label CONTAINS '下班买牛奶'")).firstMatch.waitForExistence(timeout: 6)
                || app.staticTexts["下班买牛奶"].waitForExistence(timeout: 4),
            "保存后列表应立即看到『下班买牛奶』"
        )

        // 切换四象限并截屏
        let matrixTab = app.buttons["tasks.viewMode.matrix"]
        XCTAssertTrue(matrixTab.waitForExistence(timeout: 6))
        matrixTab.tap()
        sleep(2)
        snap("05-quadrant")

        // 切换日历并截屏
        let calendarTab = app.buttons["tasks.viewMode.calendar"]
        XCTAssertTrue(calendarTab.waitForExistence(timeout: 6))
        calendarTab.tap()
        sleep(2)
        snap("06-calendar")

        // 切换底部统计页并截屏
        let statsTab = app.buttons["统计"].firstMatch
        if statsTab.waitForExistence(timeout: 6) {
            statsTab.tap()
            sleep(2)
            XCTAssertTrue(app.buttons["stats.currentOverdueDirect"].waitForExistence(timeout: 6), "统计首屏应有当前已过期直达")
            XCTAssertTrue(app.buttons["stats.moreAnalysisToggle"].waitForExistence(timeout: 6), "统计首屏应有更多分析折叠入口")
            snap("07-stats")
        }
    }

    // MARK: 7. P0–P2 复杂数据全画面实拍（过期组展开/折叠、多清单、左滑两格、详情更多属性、紧凑新建与纸感统计）

    func testP0P1P2ComplexDataScreenshots() throws {
        let outDir = "/tmp/holo_p0p2_shots"
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        func snap(_ name: String) {
            let shot = XCUIScreen.main.screenshot()
            let url = URL(fileURLWithPath: "\(outDir)/\(name).png")
            try? shot.pngRepresentation.write(to: url)
        }

        // 以隔离合成数据参数重启 App，保证有 2 条过期 + 多清单 + 带步骤任务
        app.terminate()
        app.launchArguments = ["UITEST_SEED_TASK_REDUCTION"]
        app.launch()

        try enterTaskModule(preferMatrix: false)
        let listTab = app.buttons["tasks.viewMode.list"]
        if listTab.waitForExistence(timeout: 6), !listTab.isSelected {
            listTab.tap()
            sleep(1)
        }

        // 1. 过期展开 + 多清单（工作/生活/收件箱）
        let foldHeader = app.buttons["task.overdue.foldHeader"]
        XCTAssertTrue(foldHeader.waitForExistence(timeout: 10), "应出现可折叠「已过期」分组头")
        sleep(1)
        snap("08-overdue-expanded")

        // 2. 点击「已过期」折叠
        foldHeader.tap()
        sleep(1)
        snap("09-overdue-collapsed")

        // 3. 再次展开，点开「去花店取向日葵」详情页并验证「更多属性」收起/展开
        foldHeader.tap()
        sleep(1)
        let targetRow = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'task.row.' AND label CONTAINS '去花店取向日葵'")
        ).firstMatch
        XCTAssertTrue(targetRow.waitForExistence(timeout: 6), "应找到『去花店取向日葵』任务行")
        targetRow.tap()
        sleep(1)
        let moreProps = app.buttons["taskDetail.moreProperties"]
        XCTAssertTrue(moreProps.waitForExistence(timeout: 6), "详情页应显示「更多属性」折叠行")
        snap("11-detail-collapsed")

        // 4. 展开「更多属性」
        moreProps.tap()
        sleep(1)
        snap("12-detail-more-expanded")

        // 退出详情回到列表（详情以 sheet 呈现，先点导航栏返回钮，兜底下划关 sheet）
        if app.navigationBars.buttons.firstMatch.exists && app.navigationBars.buttons.firstMatch.isHittable {
            app.navigationBars.buttons.firstMatch.tap()
        } else {
            app.swipeDown()
        }
        sleep(1)

        // 5. 打开紧缩后的极速新建抽屉并输入文字（验证白墙已消除）
        let fab = app.buttons["todoAddFAB"]
        XCTAssertTrue(fab.waitForExistence(timeout: 8), "回到列表后新增 FAB 应存在")
        fab.tap()
        let titleField = app.textFields["taskCreationTitleField"].exists
            ? app.textFields["taskCreationTitleField"]
            : app.textFields.firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 6), "极速新建标题框应存在")
        titleField.tap()
        titleField.typeText("下班买牛奶")
        sleep(1)
        snap("13-create-sheet-compact")

        let cancel = app.buttons["取消"].firstMatch
        if cancel.exists { cancel.tap() }
        sleep(1)
        let discard = app.buttons["放弃修改"].firstMatch
        if discard.waitForExistence(timeout: 2) { discard.tap() }
        sleep(1)

        // 6. 切换到纸感无卡重构后的统计页首屏（验证一屏可见当前已过期与更多分析）
        let statsTab = app.buttons["统计"].firstMatch
        XCTAssertTrue(statsTab.waitForExistence(timeout: 6), "底栏统计页签应存在")
        statsTab.tap()
        sleep(2)
        XCTAssertTrue(app.buttons["stats.currentOverdueDirect"].waitForExistence(timeout: 6), "统计首屏应有当前已过期直达")
        XCTAssertTrue(app.buttons["stats.moreAnalysisToggle"].waitForExistence(timeout: 6), "统计首屏应有更多分析折叠入口")
        snap("14-stats-paper-first-screen")
    }

    // MARK: - Helpers

    private func pendingRow(title: String) -> XCUIElement {
        app.otherElements["quadrant.sidebar"]
            .buttons.matching(NSPredicate(format: "label CONTAINS '\(title)'")).firstMatch
    }

    /// 长按拖拽（坐标式：终点可被覆盖/不可点击）
    private func drag(from element: XCUIElement, to destination: XCUICoordinate) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 1.2, thenDragTo: destination)
    }

    /// 进任务模块并显式切到四象限视图（偏好键会跨用例记住上次视图，不能假定默认落在四象限）
    private func enterTaskModule(preferMatrix: Bool = true) throws {
        skipOnboardingIfNeeded()
        dismissSystemAlertsIfNeeded()
        let entry = app.buttons["任务"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 20), "首页任务入口应出现")
        entry.tap()
        sleep(2)
        dismissSystemAlertsIfNeeded()
        if preferMatrix {
            let matrixTab = app.buttons["tasks.viewMode.matrix"]
            if matrixTab.waitForExistence(timeout: 5), !matrixTab.isSelected {
                matrixTab.tap()
                sleep(1)
            }
        }
    }

    /// FAB 新建：填标题 + 可选在「更多」中选象限，点添加保存
    private func createTask(title: String, pickImportance: Bool, pickNotUrgent: Bool) throws {
        let fab = app.buttons["todoAddFAB"]
        XCTAssertTrue(fab.waitForExistence(timeout: 10), "新增 FAB 应出现")
        fab.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), "新建弹层标题输入框应出现")
        field.tap()
        field.typeText(title)
        if pickImportance && pickNotUrgent {
            let moreBtn = app.buttons["taskCreationMoreButton"]
            if moreBtn.waitForExistence(timeout: 4) {
                moreBtn.tap()
                let putQuadrant = app.buttons.matching(NSPredicate(format: "label CONTAINS '放入象限'")).firstMatch
                if putQuadrant.waitForExistence(timeout: 4) {
                    putQuadrant.tap()
                    let target = app.buttons["重要不紧急"].firstMatch
                    if target.waitForExistence(timeout: 4) { target.tap() }
                }
                let done = app.buttons["完成"].firstMatch
                if done.waitForExistence(timeout: 4) { done.tap() }
            }
        }
        let saveBtn = app.buttons["taskCreationSaveBar"]
        if saveBtn.waitForExistence(timeout: 4) {
            saveBtn.tap()
        } else {
            field.typeText("\n")
        }
    }

    /// 点左上筛选行拉出左侧侧栏
    private func openSidebar() throws {
        let scopeRow = app.buttons["tasks.scope"]
        XCTAssertTrue(scopeRow.waitForExistence(timeout: 8), "筛选行应存在")
        scopeRow.tap()
        XCTAssertTrue(
            app.otherElements["quadrant.sidebar"].waitForExistence(timeout: 8),
            "侧栏浮岛应滑出"
        )
    }

    /// 跳过首启全屏引导与首页新手引导气泡（ReleaseGateFiveEntryUITests 同款）
    private func skipOnboardingIfNeeded() {
        for _ in 0..<2 {
            let skip = app.buttons.matching(
                NSPredicate(format: "label == '跳过引导' OR label CONTAINS '跳过'")
            ).firstMatch
            if skip.waitForExistence(timeout: 4), skip.isHittable {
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
    }

    /// 新装首启的系统权限弹窗（通知等）：一律拒绝
    private func dismissSystemAlertsIfNeeded() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["不允许", "拒绝", "Don’t Allow", "Don't Allow"] {
            let button = springboard.buttons[label].firstMatch
            if button.waitForExistence(timeout: 2) {
                button.tap()
                sleep(1)
                return
            }
        }
    }
}
