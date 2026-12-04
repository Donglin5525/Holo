//
//  MacDebugWindowSnapshot.swift
//  HoloMac
//
//  DEBUG 验收工具（不进 Release）：`open HoloMac.app --args --snapshot`
//
//  两条能力，都只为「后台走查不抢前台」：
//  1. 窗口铺满屏幕可用区（仍排在其它窗口之后）：只要边缘露在遮挡它的窗口之外，
//     系统就把它算作可见、照常渲染，外部才能截到真实画面；
//  2. 主窗口周期性把内容画到 bitmap 落盘（含弹层时合成弹层；含标题栏与工具栏），
//     窗口被完全盖住、外部截不到像素时的后备画面。
//
//  落盘目录：沙盒临时目录下的 holo-mac-snapshot/latest.png。绝对路径同时写入
//  UserDefaults「debug.snapshotDir」，外部读容器内的偏好文件即可拿到。
//
//  附带一条不依赖辅助功能的外部导航通道（屏幕锁定时辅助功能树读不到窗口内容）：
//  往 UserDefaults「debug.navCommand」写一条命令，下次轮询执行；命令带序号防止重复执行：
//    <n>|dest:<sidebarRawValue>   切到某个侧边栏目的地（today / thoughts / finance / …）
//    <n>|cmd:new                  等同 ⌘N
//    <n>|cmd:palette              打开 ⌘K
//    <n>|cmd:close                等同 Esc（关命令面板 / 结束就地编辑）
//    <n>|deleteThought:<uuid>     走与界面删除同一条通道软删一条想法（进 30 天回收站；
//                                 仅用于清掉走查时自己造出来的测试记录）
//    <n>|purgeBatch:<uuid>         立即清除回收站里的指定批次（与「最近删除」页的清除同一条通道）
//    <n>|cmd:dumpViews             把主窗口的视图树（类名 + 尺寸 + 是否隐藏）写到
//                                  holo-mac-snapshot/views.txt：屏幕锁定拿不到画面时，
//                                  用它判断某块内容是「没排上」还是「排上了只是没画出来」
//

#if DEBUG
import AppKit

nonisolated enum MacDebugWindowSnapshot {

    private static let outputDirectoryKey = "debug.snapshotDir"
    private static let navCommandKey = "debug.navCommand"

    @MainActor private static var lastNavCommandSequence: Int = -1

    /// 启动参数带 --snapshot 时开启
    static func installIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("--snapshot") else { return }
        Task { @MainActor in
            let directory = NSTemporaryDirectory() + "holo-mac-snapshot/"
            try? FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true)
            UserDefaults.standard.set(directory, forKey: outputDirectoryKey)
            // 启动时以磁盘上已有的命令序号为基线：上次会话留下的命令不在这次启动时重放
            if let raw = UserDefaults.standard.string(forKey: navCommandKey),
               let separator = raw.firstIndex(of: "|"),
               let sequence = Int(raw[..<separator]) {
                lastNavCommandSequence = sequence
            }
            var didFitWindowToScreen = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.2))
                if !didFitWindowToScreen, let window = mainWindow(), let screen = NSScreen.main {
                    window.setFrame(screen.visibleFrame, display: false)
                    didFitWindowToScreen = true
                }
                await MainActor.run { performPendingNavCommand() }
                captureMainWindow(to: directory)
            }
        }
    }

    /// 读外部写入的导航命令并执行（见文件头）
    @MainActor
    private static func performPendingNavCommand() {
        guard let raw = UserDefaults.standard.string(forKey: navCommandKey),
              let separator = raw.firstIndex(of: "|"),
              let sequence = Int(raw[..<separator]),
              sequence != lastNavCommandSequence else { return }
        lastNavCommandSequence = sequence
        let command = String(raw[raw.index(after: separator)...])
        if command.hasPrefix("dest:") {
            let rawValue = String(command.dropFirst("dest:".count))
            if let dest = HoloSidebarDestination(rawValue: rawValue) {
                HoloShortcutBus.shared.post(.goToSidebar(dest))
            }
        } else if command == "cmd:new" {
            HoloShortcutBus.shared.post(.newItemAtCurrentModule)
        } else if command == "cmd:palette" {
            HoloShortcutBus.shared.post(.openCommandPalette)
        } else if command == "cmd:close" {
            NSApp?.sendAction(#selector(NSResponder.cancelOperation(_:)), to: nil, from: nil)
        } else if command.hasPrefix("deleteThought:"), let id = UUID(uuidString: String(command.dropFirst("deleteThought:".count))) {
            do {
                try ThoughtRepository().delete(id)
            } catch {
                UserDefaults.standard.set("delete failed: \(error.localizedDescription)", forKey: "debug.lastNavError")
            }
            NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
        } else if command == "cmd:dumpViews", let window = mainWindow(),
                  let themeFrame = window.contentView?.superview {
            var lines: [String] = []
            func walk(_ view: NSView, _ depth: Int) {
                guard depth < 26 else { return }
                let frame = view.frame
                lines.append("\(String(repeating: "  ", count: depth))\(String(describing: type(of: view))) "
                    + "frame=\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width))x\(Int(frame.height))"
                    + (view.isHidden ? " HIDDEN" : ""))
                for subview in view.subviews { walk(subview, depth + 1) }
            }
            walk(themeFrame, 0)
            try? lines.joined(separator: "\n").write(
                to: URL(fileURLWithPath: NSTemporaryDirectory() + "holo-mac-snapshot/views.txt"),
                atomically: true, encoding: .utf8)
        } else if command.hasPrefix("purgeBatch:"), let batchId = UUID(uuidString: String(command.dropFirst("purgeBatch:".count))) {
            Task {
                do {
                    try await RecycleBinService.shared.purgeBatch(batchId)
                } catch {
                    UserDefaults.standard.set("purge failed: \(error.localizedDescription)", forKey: "debug.lastNavError")
                }
            }
        }
    }

    /// 主窗口 = 内容区不窄于窗口最小宽的非弹层窗口
    private static func mainWindow() -> NSWindow? {
        NSApp?.windows.first { window in
            window.isVisible && !window.isSheet && (window.contentView?.bounds.width ?? 0) >= 899
        }
    }

    private static func captureMainWindow(to directory: String) {
        guard let window = mainWindow(),
              let themeFrame = window.contentView?.superview,
              themeFrame.bounds.width > 0, themeFrame.bounds.height > 0 else { return }

        let bounds = themeFrame.bounds
        guard let rep = themeFrame.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        themeFrame.cacheDisplay(in: bounds, to: rep)

        // 弹层是独立的子窗口，不在主窗口的图层树里：单独画一遍再叠到对应位置
        if let sheet = window.attachedSheet, let sheetContent = sheet.contentView {
            let sheetFrameInThemeFrame = themeFrame.convert(
                window.convertFromScreen(sheet.frame), from: nil)
            let sheetBounds = sheetContent.bounds
            if sheetBounds.width > 0, sheetBounds.height > 0,
               let sheetRep = sheetContent.bitmapImageRepForCachingDisplay(in: sheetBounds) {
                sheetContent.cacheDisplay(in: sheetBounds, to: sheetRep)
                if let context = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    // 弹层窗口的底色由窗口自己画，视图层里是透明的：先垫一层再叠内容
                    sheet.backgroundColor.setFill()
                    sheetFrameInThemeFrame.fill()
                    sheetRep.draw(in: sheetFrameInThemeFrame)
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
        }

        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: directory + "latest.png"), options: .atomic)
    }
}
#endif
