//
//  AestheticSevenProbeUITests.swift
//  HoloUITests
//
//  审美七项验收探针（临时文件，验收后删除，不入库）：
//  用 UI 自动化走一遍关键动作并把截图落到 /tmp/holo-aesthetic-shots/xct，供只读判读。
//

import XCTest

final class AestheticSevenProbeUITests: XCTestCase {

    private var app: XCUIApplication!
    private let outDir = "/tmp/holo-aesthetic-shots/xct"
    private var notes: [String] = []

    override func setUpWithError() throws {
        continueAfterFailure = true
        notes = []
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        coldLaunch()
    }

    override func tearDownWithError() throws {
        note("---- end ----")
    }

    // MARK: 工具

    private func coldLaunch() {
        app.terminate()
        app.launch()
        sleep(4)
    }

    private func note(_ line: String) {
        let text = line + "\n"
        let url = URL(fileURLWithPath: outDir + "/notes.txt")
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(text.data(using: .utf8) ?? Data())
            try? handle.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func snap(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        do {
            try png.write(to: URL(fileURLWithPath: outDir + "/" + name + ".png"))
        } catch {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    /// 连拍：点击后立刻连拍 count 张，并记录相对时间
    private func tapAndBurst(_ target: XCUIElement, prefix: String, count: Int) {
        let start = Date()
        target.tap()
        for index in 0..<count {
            snap(String(format: "%@_%02d", prefix, index))
            note("burst \(prefix) #\(index) at \(String(format: "%.2f", Date().timeIntervalSince(start)))s")
        }
    }

    private func waitFor(_ identifier: String, _ timeout: TimeInterval) -> Bool {
        app.otherElements[identifier].firstMatch.waitForExistence(timeout: timeout)
            || app.buttons[identifier].firstMatch.waitForExistence(timeout: timeout)
            || app.staticTexts[identifier].firstMatch.waitForExistence(timeout: timeout)
    }

    /// 首页入口按钮（任务 / 想法 / 财务 / 习惯 / 个人 / 记忆长廊）
    private func enterHomeButton(_ label: String) -> Bool {
        let match = app.buttons[label].firstMatch
        guard match.waitForExistence(timeout: 15) else {
            note("home button missing: \(label)")
            return false
        }
        match.tap()
        return true
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.buttons[identifier].firstMatch
    }

    private func buttonsMatching(_ predicateFormat: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: predicateFormat))
    }

    private func habitLampCountText() -> String {
        let query = app.otherElements.matching(NSPredicate(format: "label BEGINSWITH '今天点亮了'"))
        if query.firstMatch.exists { return query.firstMatch.label }
        let texts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '今天点亮了'"))
        return texts.firstMatch.exists ? texts.firstMatch.label : "(未找到页头灯计数)"
    }

    // MARK: 1 习惯：首次打卡点亮 + 光归处；取消；重勾不重播

    func test1_habitLampAndFlight() throws {
        XCTAssertTrue(enterHomeButton("习惯"), "首页没有习惯入口")
        XCTAssertTrue(waitFor("habit.tab.review", 15), "未进入习惯模块")
        sleep(2)
        snap("a1_habit_before")
        note("habit header before: \(habitLampCountText())")

        let unrecorded = buttonsMatching(
            "identifier BEGINSWITH 'habit.row.' AND identifier CONTAINS '.record' AND label == '打卡'"
        ).firstMatch
        XCTAssertTrue(unrecorded.waitForExistence(timeout: 10), "没有未打卡的好习惯")
        // 查询是惰性的：标识要立刻取成常量，否则行变成「取消打卡」后原查询就匹配不到了
        let rowId = unrecorded.identifier
        note("habit target id: \(rowId)")
        tapAndBurst(app.buttons[rowId].firstMatch, prefix: "a2_ignite", count: 14)
        sleep(2)
        snap("a3_habit_after")
        note("habit header after first check-in: \(habitLampCountText()) row label: \(app.buttons[rowId].firstMatch.label)")

        // 取消打卡：灯淡回胶囊、页头小灯熄灭，不播反向动画
        XCTAssertTrue(app.buttons[rowId].firstMatch.waitForExistence(timeout: 5))
        tapAndBurst(app.buttons[rowId].firstMatch, prefix: "a4_cancel", count: 4)
        sleep(1)
        snap("a5_habit_cancelled")
        note("habit header after cancel: \(habitLampCountText()) row label: \(app.buttons[rowId].firstMatch.label)")

        // 再打卡：撤销后重勾，只有静态变亮，不重播
        tapAndBurst(app.buttons[rowId].firstMatch, prefix: "a6_recheck", count: 4)
        sleep(1)
        snap("a7_habit_rechecked")
        note("habit header after re-check: \(habitLampCountText()) row label: \(app.buttons[rowId].firstMatch.label)")

        // 数值型习惯：点「＋」首次记录，光点应从「＋」起飞
        let increment = buttonsMatching(
            "identifier BEGINSWITH 'habit.row.' AND identifier CONTAINS '.increment'"
        ).firstMatch
        if increment.exists {
            tapAndBurst(increment, prefix: "a8_numeric", count: 8)
            sleep(2)
            snap("a9_numeric_after")
            note("habit header after numeric increment: \(habitLampCountText())")
        } else {
            note("no numeric increment button found")
        }
    }

    // MARK: 2 任务：完成一笔划掉
    // 四象限视图里完成环点不到（会进详情），沿用既有用例的做法：先切到列表视图再按坐标点完成环

    func test2_taskInkStrike() throws {
        XCTAssertTrue(enterHomeButton("任务"), "首页没有任务入口")
        sleep(5)
        snap("b1_tasks_before")
        let more = app.buttons["更多"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 8), "任务页没有「更多」")
        more.tap()
        let listSwitch = app.buttons["列表"].firstMatch
        XCTAssertTrue(listSwitch.waitForExistence(timeout: 6), "菜单里没有「列表」")
        listSwitch.tap()
        sleep(2)
        snap("b1_tasks_list")
        for index in 0..<2 {
            let completion = buttonsMatching(
                "identifier BEGINSWITH 'task.completion.' AND label BEGINSWITH '完成'"
            ).firstMatch
            // 远期任务按产品规则默认折叠，逐个展开分组
            for title in ["本周", "稍后", "未安排"] where !completion.exists {
                let group = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + "、")).firstMatch
                if group.exists { group.tap(); sleep(1) }
            }
            guard completion.waitForExistence(timeout: 10) else {
                note("no more uncompleted task (\(index))")
                break
            }
            let identifier = completion.identifier
            guard let target = app.buttons.allElementsBoundByIndex.first(where: { $0.identifier == identifier }) else {
                note("completion button vanished: \(identifier)")
                break
            }
            let rect = target.frame
            note("completion \(index): \(identifier) frame=\(rect) label=\(target.label)")
            let start = Date()
            app.coordinate(withNormalizedOffset: CGVector(dx: rect.midX / app.frame.width,
                                                          dy: rect.midY / app.frame.height)).tap()
            for burst in 0..<10 {
                snap(String(format: "b%02d_strike_%02d", 2 + index * 3, burst))
                note("burst b\(2 + index * 3) #\(burst) at \(String(format: "%.2f", Date().timeIntervalSince(start)))s")
            }
            sleep(1)
            snap("b\(3 + index * 3)_tasks_after_\(index)")
            note("undo button exists: \(app.buttons["holo.undo"].exists)")
        }
        sleep(4)
        snap("b7_tasks_settled")
        app.swipeUp(velocity: .fast)
        sleep(1)
        snap("b8_tasks_scrolled")
    }

    // MARK: 3 各页面静态截图

    func test3_pages() throws {
        // 想法
        XCTAssertTrue(enterHomeButton("想法"), "首页没有想法入口")
        sleep(5)
        snap("c1_thoughts")
        coldLaunch()
        // 财务账本
        XCTAssertTrue(enterHomeButton("财务"), "首页没有财务入口")
        sleep(6)
        snap("c2_finance_ledger")
        coldLaunch()
        // 记忆长廊
        XCTAssertTrue(enterHomeButton("记忆长廊"), "首页没有记忆长廊入口")
        sleep(6)
        snap("c3_gallery_top")
        for index in 1...4 {
            app.swipeUp(velocity: .fast)
            sleep(2)
            snap("c3_gallery_\(index)")
        }
        coldLaunch()
        // 个人页 → 我的积累
        XCTAssertTrue(enterHomeButton("个人"), "首页没有个人入口")
        sleep(4)
        snap("c4_personal")
        let growth = element("personal.growth")
        if growth.exists {
            growth.tap()
            sleep(5)
            snap("c5_growth")
            app.swipeUp(velocity: .fast)
            sleep(2)
            snap("c5_growth_2")
        } else {
            note("personal.growth not found; buttons: \(app.buttons.allElementsBoundByIndex.prefix(30).map(\.identifier).filter { !$0.isEmpty })")
        }
        coldLaunch()
        // 设置
        let settings = element("gearshape.fill")
        if settings.waitForExistence(timeout: 15) {
            settings.tap()
            sleep(4)
            snap("c6_settings_top")
            app.swipeUp(velocity: .fast)
            sleep(2)
            snap("c7_settings_paper")
            app.swipeUp(velocity: .fast)
            sleep(2)
            snap("c8_settings_lower")
        } else {
            note("settings button not found")
        }
    }

    // MARK: 4 记忆长廊：翻到最早的记录，看旧记忆泛黄（浅色 + 深色）

    private func dragUp() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)))
        sleep(1)
    }

    func test4_galleryAging() throws {
        let modes: [(String, XCUIDevice.Appearance)] = [("light", .light), ("dark", .dark)]
        for (suffix, appearance) in modes {
            XCUIDevice.shared.appearance = appearance
            coldLaunch()
            XCTAssertTrue(enterHomeButton("记忆长廊"), "首页没有记忆长廊入口")
            sleep(6)
            snap("g_\(suffix)_top")
            for index in 0...9 {
                dragUp()
                if app.staticTexts["已到最早的记录"].exists {
                    note("gallery \(suffix): reached earliest at step \(index)")
                    break
                }
            }
            sleep(1)
            snap("g_\(suffix)_earliest")
            dragUp()
            snap("g_\(suffix)_end")
        }
        XCUIDevice.shared.appearance = .light
    }

    // MARK: 5 空状态（在没有任何数据的模拟器上跑）

    func test5_emptyStates() throws {
        // 任务（V2）空态 + 归档管理两处
        XCTAssertTrue(enterHomeButton("任务"), "首页没有任务入口")
        sleep(5)
        snap("e1_tasks_empty")
        let more = app.buttons["更多"].firstMatch
        if more.waitForExistence(timeout: 8) {
            more.tap()
            let archive = app.buttons["归档管理"].firstMatch
            if archive.waitForExistence(timeout: 6) {
                archive.tap()
                sleep(3)
                snap("e2_archive_tasks_empty")
                let lists = app.buttons["清单"].firstMatch
                if lists.exists {
                    lists.tap()
                    sleep(2)
                    snap("e3_archive_lists_empty")
                } else {
                    note("archive: 清单 segment missing; buttons: \(app.buttons.allElementsBoundByIndex.prefix(20).map(\.label))")
                }
            } else {
                note("archive: 归档管理 item missing; buttons: \(app.buttons.allElementsBoundByIndex.prefix(20).map(\.label))")
            }
        } else {
            note("tasks: 更多 missing")
        }
        // 习惯空态
        coldLaunch()
        XCTAssertTrue(enterHomeButton("习惯"), "首页没有习惯入口")
        XCTAssertTrue(waitFor("habit.tab.review", 15), "未进入习惯模块")
        sleep(2)
        snap("e4_habit_empty")
        // 记忆长廊空态
        coldLaunch()
        XCTAssertTrue(enterHomeButton("记忆长廊"), "首页没有记忆长廊入口")
        sleep(6)
        snap("e5_gallery_empty")
        // 想法：初始态 + 搜索无结果
        coldLaunch()
        XCTAssertTrue(enterHomeButton("想法"), "首页没有想法入口")
        sleep(5)
        snap("e6_thoughts_initial")
        let search = app.searchFields.firstMatch.exists ? app.searchFields.firstMatch : app.textFields.firstMatch
        if search.waitForExistence(timeout: 6) {
            search.tap()
            sleep(1)
            search.typeText("zzzz")
            sleep(2)
            snap("e7_thought_search_empty")
            note("thoughts search: static texts: \(app.staticTexts.allElementsBoundByIndex.prefix(14).map(\.label))")
        } else {
            note("thoughts: search field missing")
        }
        // 设置 → 我的贴纸 → 收藏
        coldLaunch()
        let settings = element("gearshape.fill")
        if settings.waitForExistence(timeout: 15) {
            settings.tap()
            sleep(4)
            let stickers = app.buttons.matching(NSPredicate(format: "label CONTAINS '我的贴纸'")).firstMatch
            if stickers.waitForExistence(timeout: 8) {
                stickers.tap()
                sleep(4)
                snap("e8_sticker_library")
                let favorite = app.buttons["收藏"].firstMatch
                if favorite.waitForExistence(timeout: 5) {
                    favorite.tap()
                    sleep(2)
                    snap("e9_sticker_fav_empty")
                } else {
                    note("stickers: 收藏 chip missing; buttons: \(app.buttons.allElementsBoundByIndex.prefix(24).map(\.label))")
                }
            } else {
                note("settings: 我的贴纸 row missing; buttons: \(app.buttons.allElementsBoundByIndex.prefix(30).map(\.label))")
            }
        } else {
            note("settings button not found")
        }
    }

    // MARK: 7 已完成任务的静态删除线（历史范围）

    func test7_completedRowsStrike() throws {
        XCTAssertTrue(enterHomeButton("任务"), "首页没有任务入口")
        sleep(5)
        let more = app.buttons["更多"].firstMatch
        if more.waitForExistence(timeout: 8) {
            more.tap()
            let listSwitch = app.buttons["列表"].firstMatch
            if listSwitch.waitForExistence(timeout: 6) { listSwitch.tap(); sleep(2) }
        }
        let scope = app.buttons["tasks.scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 8), "没找到范围按钮")
        scope.tap()
        let sidebar = app.otherElements["quadrant.sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 8), "范围侧栏未出现")
        sleep(1)
        snap("k1_scope_sidebar")
        note("scope sidebar buttons: \(sidebar.buttons.allElementsBoundByIndex.prefix(30).map(\.label))")
        let close = app.buttons["quadrant.sidebar.close"]
        let completed = sidebar.buttons.matching(NSPredicate(format: "label BEGINSWITH '已完成'")).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 5), "侧栏里没有「已完成」")
        completed.tap()
        sleep(1)
        if close.exists { close.tap() }
        sleep(3)
        snap("k2_completed_rows")
        note("completed rows: \(app.staticTexts.allElementsBoundByIndex.prefix(16).map(\.label))")
    }

    // MARK: 8 记忆长廊泛黄：用 DEBUG 启动参数把「今天」换成五年后

    func test8_galleryAgingForced() throws {
        app.launchArguments += ["-HoloPaperAgingToday=2031-11-24"]
        let modes: [(String, XCUIDevice.Appearance)] = [("light", .light), ("dark", .dark)]
        for (suffix, appearance) in modes {
            XCUIDevice.shared.appearance = appearance
            coldLaunch()
            XCTAssertTrue(enterHomeButton("记忆长廊"), "首页没有记忆长廊入口")
            sleep(6)
            snap("h_\(suffix)_aged_top")
            dragUp()
            snap("h_\(suffix)_aged_1")
            dragUp()
            snap("h_\(suffix)_aged_end")
        }
        XCUIDevice.shared.appearance = .light
    }

    // MARK: 9 五大入口冒烟（发版闸门口径）：每个入口进出后 App 仍在前台

    func test9_fiveEntrySmoke() throws {
        func alive(_ label: String) {
            note("smoke \(label): foreground=\(app.state == .runningForeground)")
            snap("s_\(label)")
        }
        alive("home")
        // 今日看板：首页中央光球
        let kanban = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '今天' AND label CONTAINS '按钮'")
        ).firstMatch
        if kanban.waitForExistence(timeout: 8) {
            kanban.tap()
            sleep(3)
            alive("kanban")
            coldLaunch()
        } else {
            note("smoke: kanban button not found")
        }
        // HoloAI：进页 + 停留 3 秒 + 发一条消息。
        // 全新安装没有授权 AI 数据处理时聊天输入框不会出现，所以这一段沿用既有用例的做法：
        // 用截图模式启动（已授权、带演示数据）。
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_STORY"] = "life-flow"
        app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_ROUTE"] = "home"
        coldLaunch()
        let ai = app.buttons["闪光"].firstMatch
        XCTAssertTrue(ai.waitForExistence(timeout: 20), "首页没有 HoloAI 入口")
        ai.tap()
        sleep(4)
        for label in ["允许", "Allow", "OK"] {
            let button = app.buttons[label].firstMatch
            if button.exists { button.tap(); sleep(1) }
        }
        alive("ai_open")
        let input = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        if input.waitForExistence(timeout: 10) {
            input.tap()
            sleep(1)
            input.typeText("你好")
            sleep(1)
            let send = app.buttons.matching(NSPredicate(format: "label == '发送消息'")).firstMatch
            if send.waitForExistence(timeout: 5) {
                send.tap()
            } else {
                input.typeText("\n")
            }
            sleep(4)
            alive("ai_sent")
        } else {
            note("smoke: ai input not found; textViews=\(app.textViews.count) textFields=\(app.textFields.count) alerts=\(app.alerts.count)")
        }
        app.launchEnvironment = [:]
        coldLaunch()
        let entries: [(String, String)] = [("thoughts", "想法"), ("tasks", "任务"), ("finance", "财务")]
        for (label, button) in entries {
            XCTAssertTrue(enterHomeButton(button), "首页没有\(button)入口")
            sleep(3)
            alive(label)
            coldLaunch()
        }
        let settings = element("gearshape.fill")
        if settings.waitForExistence(timeout: 10) {
            settings.tap()
            sleep(3)
            alive("settings")
        } else {
            note("smoke: settings not found")
        }
        XCTAssertTrue(app.state == .runningForeground, "五大入口走完后 App 应仍在前台")
    }

    // MARK: 10 纸色不得透给模块页：强制傍晚时段，逐页截图（主会话用脚本量底色）

    func test10_paperStaysOnHome() throws {
        app.launchArguments += ["-HoloDaylightPeriod=evening"]
        coldLaunch()
        sleep(3)
        XCTAssertTrue(app.buttons["习惯"].firstMatch.waitForExistence(timeout: 15), "启动后应停在首页")
        XCTAssertTrue(app.buttons["习惯"].firstMatch.isHittable, "首页入口应可点（不应被引导页挡住）")
        snap("p_home")
        let entries: [(String, String)] = [("habits", "习惯"), ("tasks", "任务"), ("thoughts", "想法"),
                                           ("finance", "财务"), ("health", "健康")]
        for (label, button) in entries {
            XCTAssertTrue(enterHomeButton(button), "首页没有\(button)入口")
            sleep(3)
            // 首页内容在模块页下面是透明且不可点的：必须确认真的离开了首页（防引导页挡住点击的假通过）
            XCTAssertFalse(app.buttons[button].firstMatch.isHittable, "点了「\(button)」之后应离开首页")
            snap("p_\(label)")
            coldLaunch()
            XCTAssertTrue(app.buttons[button].firstMatch.waitForExistence(timeout: 10), "回到首页后入口应可见可点")
            XCTAssertTrue(app.buttons[button].firstMatch.isHittable)
        }
        // 设置与个人页在 iPhone 上是系统弹层，首页仍在它们后面
        let settings = element("gearshape.fill")
        if settings.waitForExistence(timeout: 10) {
            settings.tap()
            sleep(3)
            snap("p_settings")
        }
        coldLaunch()
        XCTAssertTrue(enterHomeButton("个人"), "首页没有个人入口")
        sleep(3)
        snap("p_personal")
    }

    // MARK: 11 习惯：页头小灯被滚出屏幕后，打卡照样有光点往上飞（2026-11-25 东林拍板）
    // 剧本 story_upward.json：12 个同色（蓝）打卡型好习惯 + 4 个坏习惯（只用来把列表撑长）
    // 小灯排上限 12，所以好习惯不能更多

    /// 「今天点亮了 N / M」那行的屏幕位置（单位：点）
    private func tallyFrame() -> CGRect {
        let query = app.otherElements.matching(NSPredicate(format: "label BEGINSWITH '今天点亮了'"))
        return query.firstMatch.exists ? query.firstMatch.frame : .null
    }

    private func describe(_ frame: CGRect) -> String {
        String(format: "(%.0f, %.0f, %.0f×%.0f)", frame.minX, frame.minY, frame.width, frame.height)
    }

    /// 挑一颗没点的灯：整颗都在屏幕里（上下各留 120），位置最接近屏幕某个高度比例的那颗
    private func pickUnrecordedLamp(nearHeightFraction fraction: CGFloat) -> (id: String, frame: CGRect)? {
        let screen = app.frame
        var best: (id: String, frame: CGRect, distance: CGFloat)?
        let lamps = buttonsMatching(
            "identifier BEGINSWITH 'habit.row.' AND identifier CONTAINS '.record' AND label == '打卡'"
        ).allElementsBoundByIndex
        for lamp in lamps where lamp.isHittable {
            let frame = lamp.frame
            guard frame.minY > screen.minY + 120, frame.maxY < screen.maxY - 120 else { continue }
            let distance = abs(frame.midY - (screen.minY + screen.height * fraction))
            if best.map({ distance < $0.distance }) ?? true {
                best = (lamp.identifier, frame, distance)
            }
        }
        return best.map { (id: $0.id, frame: $0.frame) }
    }

    /// 慢速拖动让内容上移 dy 点，到位后停一下再松手：不带惯性，位置可控
    private func nudgeUp(_ dy: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4 - dy / app.frame.height))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
        usleep(500_000)
    }

    func test11_upwardFlight() throws {
        app.launchEnvironment["HOLO_STORY_FILE"] = "story_upward.json"
        app.launchArguments += ["-HoloDaylightPeriod=noon"]
        // 第一次启动只负责把剧本写进库（首启现写要好几秒，页面等不到）；写完重启一次再走查
        coldLaunch()
        sleep(8)
        coldLaunch()
        note("==== test11 begin ====")
        XCTAssertTrue(enterHomeButton("习惯"), "首页没有习惯入口")
        XCTAssertTrue(waitFor("habit.tab.review", 15), "未进入习惯模块")
        sleep(3)
        let scrollView = app.scrollViews.firstMatch
        let scrollTop = scrollView.frame.minY
        note("screen \(describe(app.frame)) scroll \(describe(scrollView.frame))")
        note("0 at top: \(habitLampCountText()) tally \(describe(tallyFrame()))")
        snap("u1_top")

        // A2. 先滑到底：离顶边最近的没点的灯 → 短距离往上飞、就地淡尽
        app.swipeUp()
        sleep(2)
        note("A2 bottom: tally \(describe(tallyFrame()))")
        snap("u11_bottom")
        for lamp in buttonsMatching("identifier BEGINSWITH 'habit.row.' AND identifier CONTAINS '.record'").allElementsBoundByIndex {
            note("A2 row \(lamp.label) \(describe(lamp.frame)) hittable=\(lamp.isHittable)")
        }
        guard let edgeLamp = pickUnrecordedLamp(nearHeightFraction: 0.5) else {
            note("A2 没有可点的灯")
            XCTFail("滑到底后没有可点的灯")
            return
        }
        note("A2 lamp \(edgeLamp.id) \(describe(edgeLamp.frame))")
        tapAndBurst(app.buttons[edgeLamp.id].firstMatch, prefix: "u12_upward_short", count: 18)
        sleep(2)
        snap("u13_upward_short_after")
        note("A2 after: label \(app.buttons[edgeLamp.id].firstMatch.label)")

        // A1. 回顶部后只往上挪 3×60 点：页头小灯排滚出屏幕，好习惯还在屏幕下半部分 → 长距离往上飞
        app.swipeDown()
        sleep(1)
        app.swipeDown()
        sleep(2)
        note("A1 back top: \(habitLampCountText())")
        for _ in 0..<3 { nudgeUp(60) }
        sleep(2)
        note("A1 part-scrolled: tally \(describe(tallyFrame()))")
        snap("u2_scrolled")
        guard let first = pickUnrecordedLamp(nearHeightFraction: 0.6) else {
            note("A1 没有可点的灯")
            XCTFail("往上挪之后没有可点的灯")
            return
        }
        note("A1 lamp \(first.id) \(describe(first.frame))")
        tapAndBurst(app.buttons[first.id].firstMatch, prefix: "u3_upward", count: 18)
        sleep(2)
        snap("u4_upward_after")
        note("A1 after: label \(app.buttons[first.id].firstMatch.label)")

        // B. 滑回顶部：两次都没看到落地，但计数已经是 2
        app.swipeDown()
        sleep(1)
        app.swipeDown()
        sleep(2)
        snap("u5_back_top")
        note("B back top: \(habitLampCountText()) tally \(describe(tallyFrame()))")

        // C. 小灯完整可见：照常飞向小灯、落地
        guard let second = pickUnrecordedLamp(nearHeightFraction: 0.5) else {
            note("C 没有可点的灯")
            XCTFail("回到顶部后没有可点的灯")
            return
        }
        note("C lamp \(second.id) \(describe(second.frame))")
        tapAndBurst(app.buttons[second.id].firstMatch, prefix: "u6_landing", count: 16)
        sleep(2)
        snap("u7_landing_after")
        note("C after: \(habitLampCountText())")

        // D. 小灯排只剩一条边（底边露出约 8 点）：按「滚出屏幕」处理，往上飞走而不是飞向小灯
        //    一次拖到位（小步拖动滚动区不认，还会触发长按菜单），不够再补一次
        for _ in 0..<3 {
            let frame = tallyFrame()
            let visible = frame.isNull ? 0 : frame.maxY - scrollTop
            if visible <= 10 || visible > 60 { break }
            nudgeUp(visible - 8)
        }
        sleep(2)
        snap("u8_sliver_before")
        note("D sliver: tally \(describe(tallyFrame())) scroll \(describe(scrollView.frame))")
        for lamp in buttonsMatching("identifier BEGINSWITH 'habit.row.' AND identifier CONTAINS '.record'").allElementsBoundByIndex {
            note("D row \(lamp.label) \(describe(lamp.frame)) hittable=\(lamp.isHittable)")
        }
        guard let third = pickUnrecordedLamp(nearHeightFraction: 0.5) else {
            note("D 没有可点的灯")
            XCTFail("小灯排只剩一条边时没有可点的灯")
            return
        }
        note("D lamp \(third.id) \(describe(third.frame))")
        tapAndBurst(app.buttons[third.id].firstMatch, prefix: "u9_sliver", count: 18)
        sleep(2)
        snap("u10_sliver_after")
        note("D after: label \(app.buttons[third.id].firstMatch.label)")
    }

    // MARK: 12 只补拍「小灯排只剩一条边」（慢速拖动会触发长按菜单，这里改用快拖 + 按住不放）

    func test12_sliverOnly() throws {
        app.launchEnvironment["HOLO_STORY_FILE"] = "story_upward.json"
        app.launchArguments += ["-HoloDaylightPeriod=noon"]
        // 全新安装：第一次启动只负责写剧本，写完重启一次
        coldLaunch()
        sleep(8)
        coldLaunch()
        note("==== test12 begin ====")
        XCTAssertTrue(enterHomeButton("习惯"), "首页没有习惯入口")
        XCTAssertTrue(waitFor("habit.tab.review", 15), "未进入习惯模块")
        sleep(3)
        let scrollView = app.scrollViews.firstMatch
        let scrollTop = scrollView.frame.minY
        note("screen \(describe(app.frame)) scroll \(describe(scrollView.frame))")
        note("0 at top: \(habitLampCountText()) tally \(describe(tallyFrame()))")

        var reached = false
        for distance in [58, 61, 56, 63, 59, 57] where !reached {
            // 手指落在「没打卡」的那一行上（落在已打卡的行上会弹长按菜单），慢速拖动、到位后停一下再松手
            var y: CGFloat = 0.4
            for lamp in buttonsMatching(
                "identifier BEGINSWITH 'habit.row.' AND identifier CONTAINS '.record' AND label == '打卡'"
            ).allElementsBoundByIndex {
                let f = lamp.frame
                if f.minY > scrollTop + 80, f.maxY < app.frame.maxY - 140 {
                    y = (f.midY - 10) / app.frame.height
                    break
                }
            }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y - CGFloat(distance) / app.frame.height))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
            sleep(2)
            let frame = tallyFrame()
            let visible = frame.isNull ? -1 : frame.maxY - scrollTop
            note("D try \(distance): tally \(describe(frame)) visible=\(visible)")
            if visible >= 6 && visible <= 14 { reached = true }   // 行高 20、小灯 9 且居中：露出 6~14 点 = 小灯被切
        }
        if !reached { app.swipeDown(); sleep(2) }
        sleep(1)
        // 万一仍弹着长按菜单：点一下页头空白处收掉
        if pickUnrecordedLamp(nearHeightFraction: 0.5) == nil {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
            sleep(2)
            note("D dismissed overlay: tally \(describe(tallyFrame()))")
        }
        snap("u8_sliver_before")
        note("D sliver: tally \(describe(tallyFrame())) scroll \(describe(scrollView.frame))")
        for lamp in buttonsMatching("identifier BEGINSWITH 'habit.row.' AND identifier CONTAINS '.record'").allElementsBoundByIndex {
            note("D row \(lamp.label) \(describe(lamp.frame)) hittable=\(lamp.isHittable)")
        }
        guard let third = pickUnrecordedLamp(nearHeightFraction: 0.5) else {
            note("D 没有可点的灯")
            XCTFail("小灯排只剩一条边时没有可点的灯")
            return
        }
        note("D lamp \(third.id) \(describe(third.frame))")
        tapAndBurst(app.buttons[third.id].firstMatch, prefix: "u9_sliver", count: 18)
        sleep(2)
        snap("u10_sliver_after")
        note("D after: label \(app.buttons[third.id].firstMatch.label)")
    }
}
