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
    /// iPad mini 竖 744 / 11 寸竖 834 / 11 寸横 1194 / 13 寸竖 1024 / 13 寸横 1366
    static func testSidebarPersistence() {
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1366), .persistent, "13寸横屏常驻侧边栏")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1194), .persistent, "11寸横屏常驻侧边栏")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 1024), .persistent, "13寸竖屏 1024 常驻侧边栏")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 834), .drawer, "11寸竖屏 834 默认抽屉释放全宽")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 744), .drawer, "mini 竖屏 744 默认抽屉")
        expectEqual(HoloLayoutPolicy.defaultSidebarVisibility(windowWidth: 505), .drawer, "分屏半窗 505 默认抽屉")
        expect(HoloLayoutPolicy.prefersPersistentSidebar(windowWidth: 1024), "边界 1024 恰好常驻")
        expect(!HoloLayoutPolicy.prefersPersistentSidebar(windowWidth: 1023), "边界 1023 走抽屉")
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
        // 13 寸竖屏 1024 常驻 → 799.5 < 820 → 单列；收起为抽屉后 1024 ≥ 820 → 双栏
        expect(!HoloLayoutPolicy.isSplitReady(
            contentWidth: HoloLayoutPolicy.contentWidth(windowWidth: 1024, sidebar: .persistent)),
               "13寸竖屏 1024 常驻侧栏后 799.5 单列")
        expect(HoloLayoutPolicy.isSplitReady(
            contentWidth: HoloLayoutPolicy.contentWidth(windowWidth: 1024, sidebar: .drawer)),
               "13寸竖屏 1024 收起侧栏后双栏")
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

        // 宽双栏区间
        let probes: [CGFloat] = [940, 969.5, 1024, 1141.5, 1366]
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

    // MARK: - 入口

    static func main() {
        testSidebarPersistence()
        testContentWidth()
        testSplitReady()
        testColumnWidths()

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
