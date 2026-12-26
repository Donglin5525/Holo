//
//  IPadAuditDriverUITests.swift
//  HoloUITests
//
//  iPad 全局勘察的脚本驱动器（验收工具，不进 App；也用来在同一批路径上回归 iPhone）。无窗口模拟器上 idb 转不了屏，
//  只有 XCUITest 能改设备朝向；本用例按脚本文件逐步执行「旋转 / 点击 / 输入 / 截图 / 导出元素表」，
//  让走查既能横竖屏切换，又能把每一步的界面证据落盘。
//
//  用法：
//    TEST_RUNNER_HOLO_IPAD_AUDIT=/tmp/script.json \
//    python3 BuildScripts/holo_build.py test --only HoloUITests/IPadAuditDriverUITests --dest 'platform=iOS Simulator,id=<UDID>'
//  脚本是步骤数组，每步一个动作：
//    {"a":"rot","o":"L"|"P"}                     横屏 / 竖屏
//    {"a":"launch","seed":true}                   启动 App（seed=true 时用 App 自带「生活流」虚构剧本播种）
//    {"a":"home","s":秒} / {"a":"activate","s":秒}  退到桌面再回到 App（切后台恢复）
//    {"a":"relaunch"}                             杀掉后普通重启（保留已播种的数据）
//    {"a":"tap","id":"…"} / {"a":"tap","label":"…"} 点无障碍标识 / 文字（含子串）
//    {"a":"xy","x":…,"y":…}                       按点坐标点击
//    {"a":"long","x":…,"y":…}                     长按
//    {"a":"type","t":"…"}                         向当前焦点输入
//    {"a":"key","k":"…"}                          按键（如 escape / return）
//    {"a":"swipe","x1":…,"y1":…,"x2":…,"y2":…,"d":秒} 轻扫
//    {"a":"wait","s":秒}
//    {"a":"shot","n":"名字"}                      截图到 HOLO_IPAD_SHOT_DIR/<名字>.png
//    {"a":"ax","n":"名字"}                        把当前元素表（类型/文字/标识/位置）写到 <名字>.ax.txt
//    {"a":"at","ids":["…","…"]}               打印指定标识元素的位置（只问几个，别列多）
//    {"a":"assert","id":"…"} / {"a":"assert","label":"…"} 断言元素存在（找不到即用例失败）
//    {"a":"assertNot","id":"…"}                    断言元素不存在
//    {"a":"log","t":"…"}                          打印一行到控制台（记录观察用）
//

import XCTest

final class IPadAuditDriverUITests: XCTestCase {

    private var app: XCUIApplication!
    private static let dir = ProcessInfo.processInfo.environment["HOLO_IPAD_SHOT_DIR"] ?? "/tmp/holo-ipad/shots"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        app = XCUIApplication()
        app.launchArguments += [
            "-holo_onboarding_lightweight_v1_completed", "YES",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
        ]
    }

    func test_按脚本走查() throws {
        guard let path = ProcessInfo.processInfo.environment["HOLO_IPAD_AUDIT"],
              let data = FileManager.default.contents(atPath: path),
              let steps = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw XCTSkip("未提供脚本（TEST_RUNNER_HOLO_IPAD_AUDIT）")
        }
        for (index, step) in steps.enumerated() {
            let action = step["a"] as? String ?? ""
            let tag = "[step \(index)] \(action)"
            switch action {
            case "rot":
                XCUIDevice.shared.orientation = (step["o"] as? String) == "L" ? .landscapeLeft : .portrait
                sleep(3)
            case "launch":
                // 可选启动参数（如大字号：["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityL"]）
                app.launchArguments += step["args"] as? [String] ?? []
                if step["seed"] as? Bool == true {
                    app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_MODE"] = "1"
                    app.launchEnvironment["HOLO_APP_STORE_SCREENSHOT_STORY"] = step["story"] as? String ?? "life-flow"
                }
                app.launch()
                sleep(UInt32(step["s"] as? Double ?? 12))
            case "home":
                // 退到桌面（切后台），再由 "activate" 回到 App
                XCUIDevice.shared.press(.home)
                sleep(UInt32(step["s"] as? Double ?? 4))
            case "activate":
                app.activate()
                sleep(UInt32(step["s"] as? Double ?? 5))
            case "relaunch":
                app.terminate()
                sleep(2)
                app.launch()
                sleep(UInt32(step["s"] as? Double ?? 8))
            case "tap":
                let target = element(for: step)
                guard target.waitForExistence(timeout: 8) else {
                    print("[AUDIT] 找不到元素，跳过：\(step)")
                    break
                }
                target.tap()
                sleep(UInt32(step["s"] as? Double ?? 2))
            case "xy":
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: step["x"] as? Double ?? 0, dy: step["y"] as? Double ?? 0))
                    .tap()
                sleep(UInt32(step["s"] as? Double ?? 2))
            case "long":
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: step["x"] as? Double ?? 0, dy: step["y"] as? Double ?? 0))
                    .press(forDuration: 1.2)
                sleep(UInt32(step["s"] as? Double ?? 2))
            case "type":
                app.typeText(step["t"] as? String ?? "")
                sleep(1)
            case "key":
                if let key = step["k"] as? String { app.keys[key].firstMatch.tap() }
                sleep(1)
            case "swipe":
                let d = step["d"] as? Double ?? 0.5
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: step["x1"] as? Double ?? 0, dy: step["y1"] as? Double ?? 0))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero)
                        .withOffset(CGVector(dx: step["x2"] as? Double ?? 0, dy: step["y2"] as? Double ?? 0)),
                        withVelocity: .slow, thenHoldForDuration: d * 0.2)
                sleep(2)
            case "wait":
                sleep(UInt32(step["s"] as? Double ?? 1))
            case "shot":
                let name = step["n"] as? String ?? "shot-\(index)"
                let png = XCUIScreen.main.screenshot().pngRepresentation
                try png.write(to: URL(fileURLWithPath: "\(Self.dir)/\(name).png"))
                print("[AUDIT] shot \(name) 窗口 \(app.frame.size)")
            case "ax":
                let name = step["n"] as? String ?? "ax-\(index)"
                dumpAccessibility(to: "\(Self.dir)/\(name).ax.txt")
            case "lf":
                // 按文字查一个元素的位置（只查几个）
                for key in (step["labels"] as? [String] ?? []) {
                    let target = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", key)).firstMatch
                    let exists = target.exists
                    print("[AUDIT] lf \(key) exists=\(exists) frame=\(exists ? target.frame : .zero)")
                }
            case "at":
                // 只问指定几个元素的位置（逐个问是往返，列多了会慢）
                for key in (step["ids"] as? [String] ?? []) {
                    let target = app.descendants(matching: .any)[key].firstMatch
                    let exists = target.exists
                    print("[AUDIT] at \(key) exists=\(exists) frame=\(exists ? target.frame : .zero)")
                }
            case "assert":
                let target = element(for: step)
                XCTAssertTrue(target.waitForExistence(timeout: step["s"] as? Double ?? 6), "\(tag) 应存在：\(step)")
            case "assertNot":
                let target = element(for: step)
                sleep(2)
                XCTAssertFalse(target.exists, "\(tag) 不应存在：\(step)")
            case "log":
                print("[AUDIT] \(step["t"] as? String ?? "") 窗口 \(app.frame.size)")
            default:
                XCTFail("未知动作 \(action)")
            }
        }
    }

    private func element(for step: [String: Any]) -> XCUIElement {
        if let id = step["id"] as? String { return app.descendants(matching: .any)[id].firstMatch }
        let label = step["label"] as? String ?? ""
        return app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }

    /// 把当前界面的全部元素按「类型 | 文字 | 标识 | 位置」写成一行一个，供走查时读文字与量位置。
    /// 用 `debugDescription` 一次性取整棵树（逐个元素问 frame 每次都是一个往返，大页面要几分钟）。
    private func dumpAccessibility(to path: String) {
        let pattern = #"(\w+), 0x[0-9a-f]+(?:(?!frame).)*?label: '((?:[^'\\]|\\.)*)'(?:, identifier: '([^']*)')?(?:(?!frame).)*?frame: \(\{([\d.]+), ([\d.]+)\}, \{([\d.]+), ([\d.]+)\}\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return XCTFail("元素表解析表达式无效")
        }
        let text = app.debugDescription
        let range = NSRange(text.startIndex..., in: text)
        let lines = regex.matches(in: text, options: [], range: range).compactMap { match -> String? in
            func group(_ i: Int) -> String {
                guard let r = Range(match.range(at: i), in: text) else { return "" }
                return String(text[r]).replacingOccurrences(of: "\\'", with: "'")
            }
            let label = group(2), identifier = group(3)
            guard !label.isEmpty || !identifier.isEmpty else { return nil }
            return "\(group(1))|\(label)|\(identifier)|\(group(4)),\(group(5)) \(group(6))x\(group(7))"
        }
        try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        print("[AUDIT] ax \((path as NSString).lastPathComponent) 元素 \(lines.count)")
    }
}
