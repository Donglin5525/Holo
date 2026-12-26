//
//  HoloLayoutPolicyStandaloneTests.swift
//  Holo
//
//  运行：
//    cd "Holo/Holo APP/Holo"
//    swiftc Holo/Utils/HoloLayoutPolicy.swift \
//      HoloTests/Utils/HoloLayoutPolicyStandaloneTests.swift \
//      -o /tmp/holo-layout-policy-tests && /tmp/holo-layout-policy-tests
//

import Foundation

#if HOLO_XCTEST_BRIDGE
import XCTest
@testable import Holo
#else
@main
private struct HoloStandaloneLauncher {
    static func main() async throws {
        HoloLayoutPolicyStandaloneTests.main()
    }
}
#endif
struct HoloLayoutPolicyStandaloneTests {

    private static var failures: [String] = []
    private static var passed = 0

    private static func expect(
        _ condition: Bool,
        _ label: String,
        _ detail: String = ""
    ) {
        if condition {
            passed += 1
        } else {
            failures.append(label + (detail.isEmpty ? "" : " — \(detail)"))
        }
    }

    private static func expectEqual<T: Equatable>(
        _ actual: T, _ expected: T, _ label: String
    ) {
        if actual == expected {
            passed += 1
        } else {
            failures.append("\(label) — 期望 \(expected)，实际 \(actual)")
        }
    }

    // MARK: - 侧边栏默认形态决策

    /// 真机尺寸对照：
    /// iPad mini 竖 744 / 11 寸竖 834 / 12.9 寸竖 1024 / 13 寸竖 1032 /
    /// mini 横 1133 / 11 寸横 1194 / 13 寸横 1366
    static func testSidebarPersistence() {
        // 横屏常驻
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1366), .persistent, "13寸横屏常驻侧边栏")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1194), .persistent, "11寸横屏常驻侧边栏")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1133), .persistent, "mini横屏 1133 常驻侧边栏")
        // 竖屏与分屏抽屉
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1032), .drawer, "13寸竖屏 1032 走抽屉释放全宽")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1024), .drawer, "12.9寸竖屏 1024 走抽屉释放全宽")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 834), .drawer, "11寸竖屏 834 默认抽屉释放全宽")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 744), .drawer, "mini 竖屏 744 默认抽屉")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 505), .drawer, "分屏半窗 505 默认抽屉")
        // 分界线必须落在「竖屏最宽 1032」与「横屏最窄 1133」之间，四档响应才只认这一条线
        let boundary = HoloLayoutPolicy.persistentSidebarMinWindowWidth
        expect(boundary > 1032 && boundary <= 1133,
               "分界线落在竖屏最宽 1032 与横屏最窄 1133 之间", "实际 \(boundary)")
        expect(HoloLayoutPolicy.prefersPersistentSidebar(windowWidth: boundary), "边界恰好常驻")
        expect(!HoloLayoutPolicy.prefersPersistentSidebar(windowWidth: boundary - 1), "边界下 1pt 走抽屉")
    }

    /// 壳层偏好落盘（`ipad.sidebarVisibility` 存 rawValue）：往返一致，空串 / 认不出的值 = 未干预
    static func testSidebarVisibilityRawValueRoundTrip() {
        let all: [HoloLayoutPolicy.SidebarVisibility] = [.persistent, .rail, .drawer]
        for visibility in all {
            expectEqual(
                HoloLayoutPolicy.SidebarVisibility(rawValue: visibility.rawValue),
                visibility,
                "rawValue 往返 \(visibility.rawValue)")
        }
        expectEqual(HoloLayoutPolicy.SidebarVisibility(rawValue: ""), nil, "空串（未干预）解析为 nil")
        expectEqual(HoloLayoutPolicy.SidebarVisibility(rawValue: "legacy"), nil, "认不出的值解析为 nil")
    }

    // MARK: - 内容宽度推导

    static func testContentWidth() {
        expectEqual(
            HoloLayoutPolicy.contentWidth(windowWidth: 1194, sidebar: .persistent),
            1194 - 224 - 0.5,
            "1194 常驻侧边栏后主内容 969.5")
        expectEqual(
            HoloLayoutPolicy.contentWidth(windowWidth: 834, sidebar: .drawer),
            834,
            "834 抽屉形态释放完整 834 宽度")
        expectEqual(
            HoloLayoutPolicy.contentWidth(windowWidth: 1032, sidebar: .drawer),
            1032,
            "1032 抽屉形态释放完整 1032 宽度")
        expectEqual(
            HoloLayoutPolicy.contentWidth(windowWidth: 1032, sidebar: .persistent),
            1032 - 224 - 0.5,
            "1032 若常驻侧边栏只剩 807.5")
        expectEqual(
            HoloLayoutPolicy.contentWidth(windowWidth: 1194, sidebar: .rail),
            1194 - 60 - 0.5,
            "1194 收窄条后主内容 1133.5")
        expectEqual(
            HoloLayoutPolicy.contentWidth(windowWidth: 1024, sidebar: .rail),
            1024 - 60 - 0.5,
            "1024 收窄条后主内容 963.5")
        expectEqual(
            HoloLayoutPolicy.contentWidth(windowWidth: 390, sidebar: nil),
            390,
            "iPhone（无侧边栏）contentWidth=窗口宽")
    }

    // MARK: - 双栏就绪判定

    static func testSplitReady() {
        // 11 寸竖屏 834 走抽屉全宽 → 834 ≥ 820 → 紧凑双栏就绪（彻底消除竖屏空白）
        expect(HoloLayoutPolicy.isSplitReady(
            contentWidth: HoloLayoutPolicy.contentWidth(windowWidth: 834, sidebar: .drawer)),
               "11寸竖屏 834 全宽紧凑双栏就绪")
        // 11 寸横屏 1194 常驻 → 969.5 ≥ 820 → 双栏
        expect(HoloLayoutPolicy.isSplitReady(
            contentWidth: HoloLayoutPolicy.contentWidth(windowWidth: 1194, sidebar: .persistent)),
               "11寸横屏 1194 常驻双栏")
        // 13 寸竖屏：默认走抽屉，全宽 ≥ 820 → 宽双栏；
        // 若常驻只剩 807.5 < 820 会落回单列——这正是它改走抽屉的原因
        expect(HoloLayoutPolicy.isSplitReady(
            contentWidth: HoloLayoutPolicy.contentWidth(
                windowWidth: 1032, sidebar: HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1032))),
               "13寸竖屏 1032 默认形态下双栏")
        expect(HoloLayoutPolicy.isSplitReady(
            contentWidth: HoloLayoutPolicy.contentWidth(windowWidth: 1032, sidebar: .drawer)),
               "13寸竖屏 1032 抽屉全宽双栏")
        expect(!HoloLayoutPolicy.isSplitReady(
            contentWidth: HoloLayoutPolicy.contentWidth(windowWidth: 1032, sidebar: .persistent)),
               "13寸竖屏 1032 若常驻侧栏后 807.5 单列")
        expect(HoloLayoutPolicy.isSplitReady(
            contentWidth: HoloLayoutPolicy.contentWidth(
                windowWidth: 1024, sidebar: HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1024))),
               "12.9寸竖屏 1024 默认形态下双栏")
        // 分屏窄窗 505 抽屉 → 505 < 820 → 单列
        expect(!HoloLayoutPolicy.isSplitReady(
            contentWidth: HoloLayoutPolicy.contentWidth(windowWidth: 505, sidebar: .drawer)),
               "分屏窄窗 505 单列")
        // 边界与 nil（iPhone 恒 false）
        expect(HoloLayoutPolicy.isSplitReady(contentWidth: 820), "边界 820 恰好双栏")
        expect(!HoloLayoutPolicy.isSplitReady(contentWidth: 819.9), "边界 819.9 不双栏")
        expect(!HoloLayoutPolicy.isSplitReady(contentWidth: nil), "nil（iPhone/未注入）恒不双栏")
    }

    // MARK: - 双栏栏宽分配

    static func testColumnWidths() {
        // 竖屏紧凑双栏 834pt
        let portraitMaster = HoloLayoutPolicy.masterColumnWidth(forSplitWidth: 834)
        let portraitDetail = HoloLayoutPolicy.detailColumnWidth(forSplitWidth: 834)
        expect(portraitMaster >= HoloLayoutPolicy.compactMasterMinWidth && portraitMaster <= HoloLayoutPolicy.compactMasterMaxWidth,
               "834 竖屏紧凑左栏在 [300, 360]", "实际 \(portraitMaster)")
        expect(portraitDetail >= HoloLayoutPolicy.detailColumnMinWidth,
               "834 竖屏详情栏 ≥ 440", "实际 \(portraitDetail)")

        // 13 寸竖屏抽屉全宽 1032pt：走宽双栏比例
        let thirteenMaster = HoloLayoutPolicy.masterColumnWidth(forSplitWidth: 1032)
        let thirteenDetail = HoloLayoutPolicy.detailColumnWidth(forSplitWidth: 1032)
        expect(thirteenMaster >= HoloLayoutPolicy.masterColumnMinWidth && thirteenMaster <= HoloLayoutPolicy.masterColumnMaxWidth,
               "1032 竖屏左栏在 [360, 480]", "实际 \(thirteenMaster)")
        expect(thirteenDetail >= HoloLayoutPolicy.detailColumnMinWidth,
               "1032 竖屏详情栏 ≥ 440", "实际 \(thirteenDetail)")

        // 宽双栏区间
        let probes: [CGFloat] = [940, 969.5, 1024, 1032, 1141.5, 1366]
        for width in probes {
            let master = HoloLayoutPolicy.masterColumnWidth(forSplitWidth: width)
            let detail = HoloLayoutPolicy.detailColumnWidth(forSplitWidth: width)
            expect(master >= HoloLayoutPolicy.masterColumnMinWidth,
                   "master ≥ 360（宽 \(width)）", "实际 \(master)")
            expect(master <= HoloLayoutPolicy.masterColumnMaxWidth,
                   "master ≤ 480（宽 \(width)）", "实际 \(master)")
            expect(detail >= HoloLayoutPolicy.detailColumnMinWidth,
                   "detail ≥ 440（宽 \(width)）", "实际 \(detail)")
        }
    }

    // MARK: - 画布型页面的栏宽（任务月历）

    static func testCanvasColumnWidths() {
        // 真机档位：11 寸横屏常驻侧栏后 969.5、13 寸横屏 1141.5、11 寸竖屏 834、13 寸竖屏 1032、mini 横屏 908
        let landscape11 = HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: 969.5)
        expectEqual(landscape11, 969.5 * 0.54, "11 寸横屏月历栏 = 54%")
        expect(landscape11 > HoloLayoutPolicy.masterColumnWidth(forSplitWidth: 969.5),
               "11 寸横屏月历栏比普通列表栏宽", "实际 \(landscape11)")
        expect(969.5 - landscape11 >= HoloLayoutPolicy.canvasDetailMinWidth,
               "11 寸横屏月历右栏 ≥ 360", "实际 \(969.5 - landscape11)")

        expectEqual(HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: 1141.5),
                    1141.5 * 0.54, "13 寸横屏月历栏 = 54%")
        // 很宽的内容区封顶 640，其余全给右栏
        expectEqual(HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: 1400),
                    HoloLayoutPolicy.canvasMasterMaxWidth, "1400 宽时月历栏封顶 640")

        // 竖屏 834：54% 只有 450，抬到下限 480，但还要给右栏留 360 → 取两者更小
        expectEqual(HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: 834),
                    834 - HoloLayoutPolicy.canvasDetailMinWidth, "11 寸竖屏月历栏 = 整宽 − 360")
        expectEqual(HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: 1032),
                    1032 * 0.54, "13 寸竖屏月历栏 = 54%")
        expectEqual(HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: 880),
                    HoloLayoutPolicy.canvasMasterMinWidth, "880 宽（54% 只有 475）抬到下限 480")

        // 双栏线两侧：差 0.1pt 就从单栏（整宽）跳到双栏
        expectEqual(HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: 819.9), 819.9,
                    "819.9 不足双栏线：返回整宽（单栏）")
        expectEqual(HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: 820),
                    820 - HoloLayoutPolicy.canvasDetailMinWidth, "820 刚过线：双栏，右栏 360")

        // 全区间扫一遍：月历栏恒在 [480, 640]（或被右栏下限压低），右栏恒 ≥ 360
        var probe: CGFloat = 820
        while probe <= 1400 {
            let master = HoloLayoutPolicy.canvasMasterColumnWidth(forSplitWidth: probe)
            // 下限是 480，但整宽不足 840 时先保右栏 360
            expect(master >= min(HoloLayoutPolicy.canvasMasterMinWidth, probe - HoloLayoutPolicy.canvasDetailMinWidth) - 0.001
                   && master <= HoloLayoutPolicy.canvasMasterMaxWidth,
                   "月历栏在 [480, 640]（窄屏先保右栏）（宽 \(probe)）", "实际 \(master)")
            expect(probe - master >= HoloLayoutPolicy.canvasDetailMinWidth - 0.001,
                   "月历右栏 ≥ 360（宽 \(probe)）", "实际 \(probe - master)")
            expect(master >= HoloLayoutPolicy.masterColumnWidth(forSplitWidth: probe) - 0.001,
                   "月历栏不窄于普通列表栏（宽 \(probe)）", "实际 \(master)")
            probe += 7
        }
    }

    // MARK: - 入口

    static func main() {
        testSidebarPersistence()
        testSidebarVisibilityRawValueRoundTrip()
        testContentWidth()
        testSplitReady()
        testColumnWidths()
        testCanvasColumnWidths()

        if failures.isEmpty {
            print("✅ HoloLayoutPolicyStandaloneTests 全部通过（\(passed) 断言）")
        } else {
            #if HOLO_XCTEST_BRIDGE
            failures.forEach { XCTFail($0) }
            #else
            print("❌ HoloLayoutPolicyStandaloneTests \(failures.count) 项失败：")
            failures.forEach { print("  - \($0)") }
            exit(1)
            #endif
        }
    }
}
