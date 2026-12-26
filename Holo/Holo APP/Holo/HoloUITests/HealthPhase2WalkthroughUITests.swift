//
//  HealthPhase2WalkthroughUITests.swift
//  HoloUITests
//
//  健康二期四屏走查（无头模拟器；idb tap 在 iOS 26.3 模拟器失灵只有拖拽可用，
//  交互验证走 XCUITest——gallery-clip 审计在档经验）：
//  1. 主看板出现「身体状态」窄入口（方案 A）
//  2. 睡眠详情：阶段卡 + 整晚睡眠时间轴卡
//  3. 步数详情：「一天怎么动的」24 小时分布卡
//  4. 身体状态页：体征三项趋势 + 基线
//  控件定位用 label 简繁双语兜底（模拟器语言可能是 zh-Hant，词表在途会假红）。
//

import XCTest

final class HealthPhase2WalkthroughUITests: XCTestCase {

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

    /// 指标卡（详情入口）：顶部四宫格按钮的 label 为指标名且带 value（如「7.1 小时」），
    /// 底部近 7 天趋势切换分段按钮无 value（2026-12-07 兼容新旧无障碍结构）。
    private func metricChip(_ variants: [String]) -> XCUIElement {
        let exactWithValue = variants.map { "(label == '" + $0 + "' AND value != nil)" }.joined(separator: " OR ")
        let legacyPrefix = variants.map { "label BEGINSWITH '" + $0 + "、'" }.joined(separator: " OR ")
        return app.buttons.matching(NSPredicate(format: "\(exactWithValue) OR \(legacyPrefix)")).firstMatch
    }

    /// 首页 → 健康看板（以「身体负荷」主卡片出现为达位判据）
    private func openHealthDashboard() {
        let health = button(labelContains: ["健康"])
        _ = health.waitForExistence(timeout: 12)
        health.tap()
        _ = bodyLoadCard().waitForExistence(timeout: 12)
    }

    private func bodyLoadCard() -> XCUIElement {
        let byId = app.buttons["health.bodyLoad.card"]
        if byId.exists { return byId }
        return button(labelContains: ["身体负荷", "身體負荷"])
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    // MARK: - 四屏用例

    func test_phase2_dashboard_showsVitalsEntry() throws {
        openHealthDashboard()
        XCTAssertTrue(bodyLoadCard().exists, "看板应有身体负荷平行主卡片")
        XCTAssertFalse(button(labelContains: ["身体状态", "身體狀態"]).exists, "旧底部身体状态窄入口应已合并移除")
        sleep(1)
        attach("01_dashboard_body_load_card")
    }

    func test_phase2_sleepDetail_showsTimelineCard() throws {
        openHealthDashboard()
        let sleepChip = metricChip(["睡眠"])
        _ = sleepChip.waitForExistence(timeout: 8)
        sleepChip.tap()
        let timeline = anyElement(labelContains: ["整晚睡眠时间轴", "整晚睡眠時間軸"])
        XCTAssertTrue(timeline.waitForExistence(timeout: 12), "睡眠详情应有整晚睡眠时间轴卡")
        sleep(1)
        attach("02_sleep_detail_timeline")
        app.scrollViews.firstMatch.swipeUp()
        let stages = anyElement(labelContains: ["各阶段占夜间主睡眠", "按夜间主睡眠计算"])
        XCTAssertTrue(stages.waitForExistence(timeout: 5), "应能滚动查看睡眠阶段比例与时长")
        attach("02_sleep_detail_stages")
    }

    func test_phase2_stepsDetail_showsActivityPatternCard() throws {
        openHealthDashboard()
        let stepsChip = metricChip(["步数", "步數"])
        _ = stepsChip.waitForExistence(timeout: 8)
        stepsChip.tap()
        let pattern = anyElement(labelContains: ["一天怎么动的", "一天怎麼動的"])
        XCTAssertTrue(pattern.waitForExistence(timeout: 12), "步数详情应有 24 小时分布卡")
        sleep(1)
        attach("03_steps_detail_activity_pattern")
    }

    func test_phase2_vitalsView_showsThreeVitals() throws {
        openHealthDashboard()
        bodyLoadCard().tap()
        let calibration = anyElement(labelContains: ["体感校准", "體感校準"])
        XCTAssertTrue(calibration.waitForExistence(timeout: 12), "身体负荷详情页应有体感校准区")
        attach("04_body_load_detail_top")

        app.scrollViews.firstMatch.swipeUp()
        let resting = anyElement(labelContains: ["静息心率", "靜息心率"])
        XCTAssertTrue(resting.waitForExistence(timeout: 12), "身体负荷详情页底部应合并展示静息心率行")
        XCTAssertTrue(anyElement(labelContains: ["心率变异性", "心率變異性"]).exists, "应有 HRV 行")
        XCTAssertTrue(anyElement(labelContains: ["呼吸频率", "呼吸頻率"]).exists, "应有呼吸频率行")
        sleep(1)
        attach("04_body_load_detail_vitals")
    }

    // MARK: - 边缘右滑返回（2026-09-16 睡眠详情黑屏事故回归锁定）
    // 事故：外层常驻根手势在 push 页面时未让位，把整个健康模块连同详情页
    // 滑出屏幕外（黑屏 1.2s + 错位冻结）。修复后详情页右滑只滑详情页本身。
    // 注意：边缘手势验证必须走 XCUITest 注入通道，idb 对这类手势不可靠（在档经验）。

    private func edgeSwipeRight() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// 必须断言 isHittable：事故路径里整个模块被 .offset 滑出屏外后元素仍留在
    /// AX 树上（offset 只挪渲染不挪 AX 存在性），只断言 existence 会假绿。
    /// isHittable 需在窗口内轮询：右滑返回是「滑出动画+延迟回调+pop 转场」的链路，
    /// 拖拽结束瞬间采样会落在转场中途（看板仍被详情页盖住）造成假红；
    /// 若模块真卡死屏外（事故症状），轮询超时仍会失败，防护不弱化。（2026-09-20 验收修正）
    @discardableResult
    private func waitHittable(_ element: XCUIElement, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.isHittable { return true }
            usleep(200_000)
        }
        return element.isHittable
    }

    func test_phase2_sleepDetail_edgeSwipeBack_returnsToDashboard() throws {
        openHealthDashboard()
        let sleepChip = metricChip(["睡眠"])
        _ = sleepChip.waitForExistence(timeout: 8)
        sleepChip.tap()
        XCTAssertTrue(
            anyElement(labelContains: ["整晚睡眠时间轴", "整晚睡眠時間軸"]).waitForExistence(timeout: 12),
            "应已进入睡眠详情页"
        )

        edgeSwipeRight()

        // 必须断言 isHittable：事故路径里整个模块被 .offset 滑出屏外后元素仍留在
        // AX 树上（offset 只挪渲染不挪 AX 存在性），只断言 existence 会假绿。
        let loadCard = bodyLoadCard()
        XCTAssertTrue(loadCard.waitForExistence(timeout: 8), "睡眠详情页边缘右滑应返回健康看板")
        attach("sleep_edge_back_dashboard")
        XCTAssertTrue(waitHittable(metricChip(["睡眠"])), "返回后的睡眠指标卡应在屏幕内可交互")
        XCTAssertFalse(
            anyElement(labelContains: ["整晚睡眠时间轴", "整晚睡眠時間軸"]).exists,
            "不应停留在睡眠详情页"
        )
    }

    func test_phase2_healthRoot_edgeSwipe_closesModule() throws {
        openHealthDashboard()

        edgeSwipeRight()

        XCTAssertTrue(
            button(labelContains: ["记忆长廊", "記憶長廊"]).waitForExistence(timeout: 8),
            "健康页根层边缘右滑应关闭模块回到首页"
        )
    }

    // MARK: - 日期导航三期（2026-09-19）：
    // 1) 日期胶囊可点出日历弹层，跨月跳转任意历史日期（未来置灰的观感走人工走查）
    // 2) 看板/详情内容区左右滑动切天（左缘 24pt 让位边缘返回手势）
    // 定位约定：日期按钮的 label 含「今天 ·」；切走后天导航条出现精确 label「今天」的快捷按钮。

    /// 生成 N 天前的日历格子文案（zh 简/繁同形，附英文兜底）
    private func dayCellLabel(daysAgo: Int) -> [String] {
        guard let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) else { return [] }
        let zh = DateFormatter()
        zh.dateFormat = "M月d日"
        let en = DateFormatter()
        en.dateFormat = "MMM d"
        return [zh.string(from: date), en.string(from: date)]
    }

    /// 内容区横向拖拽（避开左缘排除带与右缘）。
    /// 方向约定与产品一致：右滑 = 手指向右移动 = 切前一天；左滑 = 手指向左移动 = 切后一天。
    /// （2026-09-20 验收修正：原实现方向写反，标称「右滑」实际手指向左，在今天封顶下必失败）
    /// dy 取 0.82：避开指标卡（误触会进详情）与底部趋势标签，落在无点击行为的内容区。
    private func horizontalContentDrag(rightward: Bool, dy: CGFloat = 0.82) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: rightward ? 0.3 : 0.7, dy: dy))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: rightward ? 0.7 : 0.3, dy: dy))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    private func todayQuickButton() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == '今天'")).firstMatch
    }

    func test_health_calendarSheet_jumpToPastDate() throws {
        openHealthDashboard()
        let dateButton = button(labelContains: ["今天 ·"])
        XCTAssertTrue(dateButton.waitForExistence(timeout: 8), "看板应有日期胶囊（今天态）")
        dateButton.tap()

        XCTAssertTrue(
            anyElement(labelContains: ["选择日期", "選擇日期"]).waitForExistence(timeout: 8),
            "点日期文案应弹出日历选择弹层"
        )
        sleep(1)
        attach("10_calendar_sheet")

        let cellVariants = dayCellLabel(daysAgo: 3)
        let subs = cellVariants.map { "label CONTAINS '" + $0 + "'" }.joined(separator: " OR ")
        let cell = app.buttons.matching(NSPredicate(format: subs)).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "日历上应能找到 3 天前的日期格子")
        cell.tap()

        XCTAssertFalse(
            anyElement(labelContains: ["选择日期", "選擇日期"]).waitForExistence(timeout: 4),
            "点选日期后弹层应自动关闭"
        )
        XCTAssertTrue(todayQuickButton().waitForExistence(timeout: 5), "切到历史日期后导航条应出现「今天」快捷按钮")
        sleep(1)
        attach("11_calendar_jumped")

        // 「今天」快捷按钮一键回今天
        todayQuickButton().tap()
        XCTAssertTrue(
            button(labelContains: ["今天 ·"]).waitForExistence(timeout: 5),
            "点「今天」应回到今天"
        )
    }

    func test_healthDashboard_daySwipe_switchesDate() throws {
        openHealthDashboard()
        XCTAssertTrue(button(labelContains: ["今天 ·"]).waitForExistence(timeout: 8))

        // 右滑 → 前一天
        horizontalContentDrag(rightward: true)
        XCTAssertTrue(todayQuickButton().waitForExistence(timeout: 5), "看板右滑应切到前一天")
        XCTAssertFalse(button(labelContains: ["今天 ·"]).exists, "日期胶囊不应仍显示今天")

        // 左滑 → 回今天
        horizontalContentDrag(rightward: false)
        XCTAssertTrue(button(labelContains: ["今天 ·"]).waitForExistence(timeout: 5), "看板左滑应切回今天")

        // 今天封顶：再左滑不越界，仍是今天
        horizontalContentDrag(rightward: false)
        XCTAssertTrue(
            button(labelContains: ["今天 ·"]).waitForExistence(timeout: 5),
            "今天再左滑不应切到未来"
        )
    }

    func test_healthDetail_daySwipe_andEdgeBackCoexist() throws {
        openHealthDashboard()
        let sleepChip = metricChip(["睡眠"])
        _ = sleepChip.waitForExistence(timeout: 8)
        sleepChip.tap()
        XCTAssertTrue(
            anyElement(labelContains: ["整晚睡眠时间轴", "整晚睡眠時間軸"]).waitForExistence(timeout: 12),
            "应已进入睡眠详情页"
        )

        // 详情页右滑 → 前一天（dy = 0.30 落在顶部摘要区，避开下方带 .daySwipeExcluded() 的时间轴卡）
        horizontalContentDrag(rightward: true, dy: 0.30)
        XCTAssertTrue(todayQuickButton().waitForExistence(timeout: 5), "详情页右滑应切到前一天")

        // 左滑 → 回今天
        horizontalContentDrag(rightward: false, dy: 0.30)
        XCTAssertTrue(button(labelContains: ["今天 ·"]).waitForExistence(timeout: 5), "详情页左滑应切回今天")

        // 边缘右滑只应返回看板，不应顺带切天（看板日期仍是今天）
        edgeSwipeRight()
        let loadCard = bodyLoadCard()
        XCTAssertTrue(loadCard.waitForExistence(timeout: 8), "详情页边缘右滑应返回健康看板")
        XCTAssertTrue(waitHittable(metricChip(["睡眠"])), "返回后的睡眠指标卡应在屏幕内可交互")
        XCTAssertTrue(
            button(labelContains: ["今天 ·"]).waitForExistence(timeout: 5),
            "边缘右滑返回不应顺带切换日期"
        )
    }

    // MARK: - AI 洞察卡组接回健康页（2026-12-25）
    // 背景：11-18 起洞察卡与「健康页出现即生成」一并退出，App 内再无入口而无人察觉——
    // 这里把「卡出现在周期段」与「点卡开依据弹层」钉成契约。
    // 授权走启动参数覆盖 UserDefaults（-holo_ai_dataProcessingConsentGranted），不加 App 内调试入口。

    /// 带 AI 数据处理授权覆盖地启动（简体中文）并进入健康看板
    private func launchHealthDashboard(consentGranted: Bool) {
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-holo_ai_dataProcessingConsentGranted", consentGranted ? "YES" : "NO"]
        app.launch()
        openHealthDashboard()
    }

    /// 周期段洞察卡组可能出现的三张卡：现状卡 / 核心洞察卡 / 生活闭环卡
    private func insightCardElements() -> [XCUIElement] {
        ["health.insight.status", "health.insight.core", "health.insight.loops"]
            .map { app.descendants(matching: .any).matching(identifier: $0).firstMatch }
    }

    /// 把洞察卡滚到可见（卡组在周期段、首屏折叠线以下）
    private func scrollIntoView(_ element: XCUIElement, maxSwipes: Int = 3) {
        var swipes = 0
        while !element.isHittable && swipes < maxSwipes {
            app.scrollViews.firstMatch.swipeUp()
            swipes += 1
        }
    }

    func test_insight_cardGroupAppearsWhenConsentGranted() throws {
        launchHealthDashboard(consentGranted: true)
        let cards = insightCardElements()
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline && !cards.contains(where: { $0.exists }) {
            usleep(200_000)
        }
        XCTAssertTrue(
            cards.contains(where: { $0.exists }),
            "已授权 AI 数据处理：健康页周期段应出现洞察卡（现状卡 / 核心洞察卡 / 生活闭环卡任一）"
        )

        // 进页即开始分析，不等卡片滚到可见：首轮无论成功、失败还是数据不足，都应在有限时间内
        // 离开「正在分析」占位。2026-12-25 实测把触发挂在卡片自身时，卡在折叠线以下会永远停在占位上。
        let analyzing = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '正在分析'")).firstMatch
        let analyzingDeadline = Date().addingTimeInterval(30)
        while Date() < analyzingDeadline && analyzing.exists {
            usleep(300_000)
        }
        XCTAssertFalse(analyzing.exists, "进页后洞察应自动开始并结束首轮分析，不应停在「正在分析」")

        scrollIntoView(cards.first(where: { $0.exists }) ?? cards[0])
        sleep(1)
        attach("20_insight_card_group")
    }

    func test_insight_cardGroupHiddenWhenConsentNotGranted() throws {
        launchHealthDashboard(consentGranted: false)
        sleep(2)
        XCTAssertTrue(insightCardElements().allSatisfy { !$0.exists }, "未授权 AI 数据处理：洞察卡组整组不出现")
    }

    func test_insight_tappingCoreCardOpensEvidenceSheet() throws {
        launchHealthDashboard(consentGranted: true)
        let coreCard = app.descendants(matching: .any).matching(identifier: "health.insight.core").firstMatch
        // 折叠线以下的元素也在无障碍树里：不必滚动即可等待；留足首轮生成的时间
        guard coreCard.waitForExistence(timeout: 30) else {
            throw XCTSkip("当前环境没有可展示的核心洞察（无缓存且本轮未生成通过校验的洞察），点卡开依据的链路本次不验")
        }
        scrollIntoView(coreCard)
        sleep(1)
        attach("21_insight_cards_content")
        coreCard.tap()
        XCTAssertTrue(
            anyElement(labelContains: ["为什么这么说"]).waitForExistence(timeout: 8),
            "点核心洞察卡应打开「为什么这么说」依据弹层"
        )
        sleep(1)
        attach("22_insight_evidence_sheet")
    }
}

/// 精修专项：隔离数据下验证真实热区、日期布局与稀疏/空态入口。
final class HoloPolishHealthUITests: XCTestCase {
    private func launch(dark: Bool = false, large: Bool = false, points: Int? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_STORY"] = "life-flow"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_ROUTE"] = "home"
        if let points { app.launchEnvironment["HOLO_POLISH_VITALS_POINTS"] = String(points) }
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-darkModeSetting", dark ? "dark" : "light"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        XCTAssertTrue(app.buttons["健康"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["健康"].firstMatch.tap()
        XCTAssertTrue(app.buttons["health.previousDay"].waitForExistence(timeout: 10))
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func realButton(_ id: String, in app: XCUIApplication) throws -> XCUIElement {
        try XCTUnwrap(app.buttons.allElementsBoundByIndex.first { $0.identifier == id })
    }

    private func verifyDateNavigator(dark: Bool, large: Bool) throws {
        let app = launch(dark: dark, large: large)
        let previous = try realButton("health.previousDay", in: app)
        XCTAssertGreaterThanOrEqual(previous.frame.width, 44)
        XCTAssertGreaterThanOrEqual(previous.frame.height, 44)
        previous.tap()
        XCTAssertTrue(app.buttons["health.returnToToday"].waitForExistence(timeout: 8))
        let date = try realButton("health.datePicker", in: app)
        let today = try realButton("health.returnToToday", in: app)
        capture(app, "精修-健康日期-\(dark ? "深色" : "浅色")-\(large ? "大字号" : "默认字号")")
        XCTAssertFalse(date.frame.intersects(today.frame), "日期与回到今天按钮不能重叠")
        XCTAssertGreaterThanOrEqual(today.frame.height, 44)
        today.tap()
        XCTAssertFalse(app.buttons["health.returnToToday"].exists)
        XCTAssertFalse(app.buttons["health.nextDay"].isEnabled, "不能浏览未来健康日期")
    }

    func testDateNavigatorLight() throws { try verifyDateNavigator(dark: false, large: false) }
    func testDateNavigatorDarkAccessibilitySize() throws { try verifyDateNavigator(dark: true, large: true) }

    private func openBodyLoadDetail(in app: XCUIApplication) {
        let entry = app.buttons["health.bodyLoad.card"].firstMatch
        let fallback = app.buttons.matching(NSPredicate(format: "label CONTAINS '身体负荷'")).firstMatch
        let target = entry.exists ? entry : fallback
        if !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        target.tap()
    }

    func testSparseVitalsHasReadableUnitAndRealPointCount() throws {
        let app = launch(points: 1)
        openBodyLoadDetail(in: app)
        XCTAssertTrue(app.staticTexts["与个人 30 天常态对比"].waitForExistence(timeout: 10))
        app.scrollViews.firstMatch.swipeUp()
        if !app.staticTexts["静息心率"].isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["静息心率"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'bpm'")).firstMatch.exists,
                      "最新值必须连同单位展示")
        let trend = app.descendants(matching: .any).matching(identifier: "health.vitals.trend").firstMatch
        XCTAssertTrue(trend.waitForExistence(timeout: 5))
        capture(app, "精修-身体负荷-单点稀疏态")
        XCTAssertEqual(trend.value as? String, "1 条记录", "最稀疏状态保留真实单点，不填零或伪造基线")
    }

    func testEmptyVitalsShowsAuthorizationExit() throws {
        let app = launch(points: 0)
        openBodyLoadDetail(in: app)
        XCTAssertTrue(app.staticTexts["与个人 30 天常态对比"].waitForExistence(timeout: 10))
        app.scrollViews.firstMatch.swipeUp()
        if !app.buttons["重新授权健康数据"].isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["暂无体征数据"].waitForExistence(timeout: 10))
        let authorize = app.buttons["重新授权健康数据"]
        XCTAssertTrue(authorize.exists)
        XCTAssertTrue(authorize.isHittable)
        capture(app, "精修-身体负荷-空态")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '0 bpm'")).firstMatch.exists)
    }
}
