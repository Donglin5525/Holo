//
//  ChatFinanceTrustUITests.swift
//  HoloUITests
//
//  HoloAI 财务可信度专项 · 脚本化端到端走查（2026-12-27）。
//  在已种入合成账本（-HoloFinanceTrustDemoSeed）的模拟器上，真实走一遍：
//  问账 → 气泡与卡片数字 → 「查看全部 N 笔」明细列表 → 点行开原单 → 追问明细 → 历史重开。
//  合成账本（结构与真实事故同构）：宠物 7 笔原单，原价 2410.57，退款 1431，实付 979.57，有效 6 笔。
//  运行：python3 BuildScripts/holo_build.py test --only HoloUITests/ChatFinanceTrustUITests --dest 'platform=iOS Simulator,name=<已播种的模拟器>'
//

import XCTest

final class ChatFinanceTrustUITests: XCTestCase {

    var app: XCUIApplication!
    static let dir = "/tmp/holo-sim/finance/uitest"

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
    }

    // MARK: - Helpers

    @discardableResult
    func shoot(_ name: String) -> Bool {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let ok = (try? png.write(to: URL(fileURLWithPath: "\(Self.dir)/\(name).png"))) != nil
        print("[SHOT] \(name) ok=\(ok)")
        return ok
    }

    func texts(containing text: String) -> XCUIElementQuery {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text))
    }

    /// 中文输入：优先 typeText，失败走剪贴板粘贴（与既有 QA 脚本同一做法）
    func typeChinese(into field: XCUIElement, text: String) {
        var frame: CGRect?
        for _ in 0..<10 {
            if field.exists && field.isHittable {
                frame = field.frame
                break
            }
            sleep(1)
        }
        guard let f = frame else {
            XCTFail("输入框始终不可点")
            return
        }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap()
        sleep(1)
        if field.exists { field.typeText(text) }
        sleep(1)
        let after = (field.exists ? (field.value as? String) : nil) ?? ""
        if after.contains(String(text.prefix(4))) { return }
        UIPasteboard.general.string = text
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).press(forDuration: 1.4)
        sleep(1)
        let paste = app.menuItems["粘贴"].firstMatch.exists ? app.menuItems["粘贴"].firstMatch : app.menuItems["Paste"].firstMatch
        if paste.exists { paste.tap() }
        sleep(1)
    }

    /// 发送一句中文并等待回答里出现指定文本
    func ask(_ text: String, expecting needle: String, timeout: TimeInterval) -> Bool {
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "输入框应存在")
        let before = texts(containing: needle).count
        typeChinese(into: field, text: text)
        let send = app.buttons["发送消息"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        // 历史里可能已有同样的数字（上一次走查留下的回答）：必须等到「多出一条」才算新回答到了
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if texts(containing: needle).count > before {
                return true
            }
            sleep(2)
        }
        return false
    }

    /// 上滑直到元素可点（最多 8 次）
    func scrollTo(_ element: XCUIElement) -> Bool {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return true }
            app.swipeUp(velocity: .fast)
            sleep(1)
        }
        return element.exists && element.isHittable
    }

    func openChat() -> Bool {
        let entry = app.buttons["与 Holo 对话"].firstMatch
        guard entry.waitForExistence(timeout: 20) else { return false }
        entry.tap()
        return app.textFields.firstMatch.waitForExistence(timeout: 15)
    }

    // MARK: - 走查

    func testFinanceChatTrustWalkthrough() throws {
        guard ProcessInfo.processInfo.environment["HOLO_FINANCE_UI_WALK"] == "1" else {
            throw XCTSkip("财务可信度走查只按需运行：设置 HOLO_FINANCE_UI_WALK=1，并在已播种的模拟器上执行")
        }
        app.launchArguments = ["-HoloFinanceTrustDemoSeed"]
        app.launch()
        XCTAssertTrue(openChat(), "应能进入 HoloAI 对话页")

        // 1. 标准问账：回答里必须是实付 979.57，绝不能出现事故里的 2323
        XCTAssertTrue(ask("这个月宠物花了多少钱", expecting: "979.57", timeout: 120), "回答应给出实付 ¥979.57")
        sleep(3)
        XCTAssertFalse(texts(containing: "2,323").firstMatch.exists, "不得出现退款前的 2323")
        XCTAssertFalse(texts(containing: "2323").firstMatch.exists, "不得出现退款前的 2323")
        XCTAssertTrue(texts(containing: "¥979.57").firstMatch.waitForExistence(timeout: 10), "卡片主角数字应为 ¥979.57")
        XCTAssertTrue(texts(containing: "6 笔").firstMatch.exists, "有效消费应为 6 笔（全额退款的不算）")
        shoot("01-answer")

        // 2. 「查看全部 7 笔」→ 真实账单列表（7 条，含已全额退款那笔）
        // 历史里可能有上一轮走查留下的同类卡片：取最后一张（最新回答）的入口
        let viewAllQuery = app.buttons.matching(NSPredicate(format: "label CONTAINS '查看全部 7 笔'"))
        let viewAll = viewAllQuery.element(boundBy: max(viewAllQuery.count - 1, 0))
        XCTAssertTrue(scrollTo(viewAll), "卡片底部应有「查看全部 7 笔」入口")
        shoot("02-view-all-entry")
        viewAll.tap()
        let resultList = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '7 条结果'")).firstMatch
        XCTAssertTrue(resultList.waitForExistence(timeout: 10), "明细页应列出 7 条结果")
        XCTAssertTrue(app.staticTexts["小石头治疗"].firstMatch.waitForExistence(timeout: 5), "明细页应包含治疗那笔")
        shoot("03-detail-list")

        // 3. 点一行 → 打开原账单编辑页（金额 1659，带退款 1343 的那笔）
        app.staticTexts["小石头治疗"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["编辑交易"].firstMatch.waitForExistence(timeout: 8), "点明细行应打开原账单")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transactionSheet.amount'")).firstMatch.exists,
                      "原账单编辑页应带金额输入")
        shoot("04-original-transaction")
        // 关闭编辑页（不保存）：左上角关闭；若弹「放弃修改」确认则点放弃
        let closeEdit = app.buttons["xmark"].firstMatch
        XCTAssertTrue(closeEdit.waitForExistence(timeout: 5), "编辑页应有关闭按钮")
        closeEdit.tap()
        sleep(2)
        for abandon in ["放弃修改", "放弃", "不保存"] where app.buttons[abandon].firstMatch.exists {
            app.buttons[abandon].firstMatch.tap()
            sleep(1)
        }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '7 条结果'")).firstMatch.waitForExistence(timeout: 8),
                      "关闭编辑页应回到明细列表")
        // 退出明细页：左上角返回
        let back = app.navigationBars.buttons.firstMatch
        if back.exists { back.tap() } else {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 24, dy: 67)).tap()
        }
        XCTAssertTrue(app.buttons["发送消息"].firstMatch.waitForExistence(timeout: 10), "应回到对话页")

        // 4. 追问「把明细全部列出来」：明细由卡片承载，气泡里不得出现表格；
        //    同时验证「已核验结果提前展示」：卡片的「查看全部」入口要在这轮回答写完之前就出现在屏幕上
        let followUpField = app.textFields.firstMatch
        XCTAssertTrue(followUpField.waitForExistence(timeout: 10))
        let viewAllButtons = app.buttons.matching(NSPredicate(format: "label CONTAINS '查看全部'"))
        let viewAllBefore = viewAllButtons.count
        typeChinese(into: followUpField, text: "你可以把明细全部列出来吗")
        let sendFollowUp = app.buttons["发送消息"].firstMatch
        XCTAssertTrue(sendFollowUp.waitForExistence(timeout: 5))
        let started = Date()
        sendFollowUp.tap()
        var cardShownAt: TimeInterval?
        var turnDoneAt: TimeInterval?
        var sawStreaming = false
        let followUpDeadline = Date().addingTimeInterval(150)
        while Date() < followUpDeadline {
            let elapsed = Date().timeIntervalSince(started)
            if cardShownAt == nil, viewAllButtons.count > viewAllBefore { cardShownAt = elapsed }
            if app.buttons["停止生成"].firstMatch.exists { sawStreaming = true }
            // 回答写完 = 生成中按钮消失（至少先看到过一次生成中，或已过 3 秒，避免点到发送的瞬间误判）
            if elapsed > 3, !app.buttons["停止生成"].firstMatch.exists, sawStreaming || elapsed > 6 {
                turnDoneAt = elapsed
                break
            }
            usleep(300_000)
        }
        let timing = XCTAttachment(string: "cardShownAt=\(cardShownAt.map { String(format: "%.1f", $0) } ?? "nil")s turnDoneAt=\(turnDoneAt.map { String(format: "%.1f", $0) } ?? "nil")s")
        timing.lifetime = .keepAlways
        add(timing)
        // 同步打印到测试日志：结果包会被构建脚本定期回收，日志留档更稳
        print("EARLY_DISPLAY cardShownAt=\(cardShownAt.map { String(format: "%.1f", $0) } ?? "nil")s turnDoneAt=\(turnDoneAt.map { String(format: "%.1f", $0) } ?? "nil")s")
        XCTAssertNotNil(turnDoneAt, "追问应能答完")
        XCTAssertNotNil(cardShownAt, "追问后屏幕上应出现明细卡片的「查看全部」入口")
        if let shown = cardShownAt, let done = turnDoneAt {
            XCTAssertLessThanOrEqual(shown, done, "已核验的卡片应先于「回答写完」出现在屏幕上（提前展示）")
        }
        XCTAssertTrue(texts(containing: "979.57").firstMatch.waitForExistence(timeout: 15), "追问应再次给出实付 ¥979.57（本轮重新查账）")
        sleep(3)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '|'")).firstMatch.exists,
                       "气泡里不得出现表格")
        shoot("05-follow-up-list")

        // 5. 历史重开：杀掉 App 重新进入，旧回答里的数字仍是正确的实付
        app.terminate()
        app.launch()
        XCTAssertTrue(openChat(), "重启后应能重新进入对话页")
        XCTAssertTrue(texts(containing: "979.57").firstMatch.waitForExistence(timeout: 15), "历史回答应保留正确的实付金额")
        XCTAssertFalse(texts(containing: "2,323").firstMatch.exists, "历史里不得出现退款前的 2323")
        shoot("06-history-reopen")
    }
}
