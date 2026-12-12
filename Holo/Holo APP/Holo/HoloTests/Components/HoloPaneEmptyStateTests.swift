//
//  HoloPaneEmptyStateTests.swift
//  HoloTests
//
//  稀疏空右栏组件（iPad 纸本工作台 v3）。组件本批不接业务，没有任何页面会打开它——
//  这里离屏把它渲染出来（PNG 落盘 /tmp/holo-ipad-release/shots/，可由环境变量 HOLO_IPAD_SHOT_DIR 改目录），
//  锁两件事：浅色 / 深色 × 三种参数组合都能出图；
//  内容块落在右栏「纵向居中偏上」的位置（量的是像素，不是猜的）。
//

import SwiftUI
import XCTest
@testable import Holo

@MainActor
final class HoloPaneEmptyStateTests: XCTestCase {

    private static let paneWidth = 440
    private static let paneHeight = 900

    private let outputDir = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["HOLO_IPAD_SHOT_DIR"] ?? "/tmp/holo-ipad-release/shots",
        isDirectory: true
    )

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    // MARK: - 出图

    func test_浅色深色与三种参数组合都能离屏渲染() throws {
        for scheme in [ColorScheme.light, .dark] {
            for variant in 0..<3 {
                let image = try render(variant: variant, scheme: scheme)
                XCTAssertEqual(image.width, Self.paneWidth, "\(scheme) 变体 \(variant) 宽度")
                XCTAssertEqual(image.height, Self.paneHeight, "\(scheme) 变体 \(variant) 高度")
            }
        }
    }

    // MARK: - 版式

    func test_内容块落在右栏纵向居中偏上的位置() throws {
        for scheme in [ColorScheme.light, .dark] {
            for variant in 0..<3 {
                let ink = inkRows(in: try render(variant: variant, scheme: scheme))
                guard let first = ink.first, let last = ink.last else {
                    XCTFail("\(scheme) 变体 \(variant) 画面里要有内容")
                    continue
                }
                // 内容块（主句到引导链接）整体占右栏上半：不贴顶、不过中线
                let top = Double(first) / Double(Self.paneHeight)
                let bottom = Double(last) / Double(Self.paneHeight)
                XCTAssertGreaterThan(top, 0.25, "\(scheme) 变体 \(variant) 顶部留白")
                XCTAssertLessThan(bottom, 0.6, "\(scheme) 变体 \(variant) 底部留白")
            }
        }
    }

    func test_只有主句时内容块中心在锚点附近() throws {
        let ink = inkRows(in: try render(variant: 0, scheme: .light))
        guard let first = ink.first, let last = ink.last else {
            XCTFail("画面里要有内容")
            return
        }
        let center = (Double(first) + Double(last)) / 2 / Double(Self.paneHeight)
        XCTAssertEqual(center, HoloPaneEmptyStateMetrics.verticalAnchor, accuracy: 0.02)
    }

    // MARK: - 渲染与量测

    /// 变体：0 只有主句 / 1 主句 + 说明 / 2 主句 + 说明 + 带快捷键角标的引导链接
    private func render(variant: Int, scheme: ColorScheme) throws -> CGImage {
        let state: HoloPaneEmptyState
        switch variant {
        case 0:
            state = HoloPaneEmptyState(title: "选一笔账，看它的来龙去脉")
        case 1:
            state = HoloPaneEmptyState(
                title: "选一笔账，看它的来龙去脉",
                message: "本月支出都在这儿了"
            )
        default:
            state = HoloPaneEmptyState(
                title: "选一笔账，看它的来龙去脉",
                message: "本月支出都在这儿了",
                actionTitle: "记一笔",
                actionShortcut: "⌘N",
                action: {}
            )
        }

        let renderer = ImageRenderer(
            content: state
                .frame(width: CGFloat(Self.paneWidth), height: CGFloat(Self.paneHeight))
                .background(Color.holoToolBackground)
                .environment(\.colorScheme, scheme)
        )
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage, "\(scheme) 变体 \(variant) 出图")
        let png = try XCTUnwrap(UIImage(cgImage: image).pngData(), "PNG 编码")
        let name = "foundation-pane-empty-v\(variant)-\(scheme == .light ? "light" : "dark").png"
        try png.write(to: outputDir.appendingPathComponent(name))
        return image
    }

    /// 画面里与底色明显不同的像素所在的行号（升序去重）。底色取左上角像素。
    private func inkRows(in image: CGImage) -> [Int] {
        guard let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else {
            return []
        }
        let bytesPerRow = image.bytesPerRow
        let bpp = image.bitsPerPixel / 8
        guard bpp == 4 else { return [] }

        func luminance(_ offset: Int) -> Int {
            (Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2])) / 3
        }

        let background = luminance(0)
        var rows: Set<Int> = []
        let width = image.width
        let height = image.height
        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                let value = luminance(row + x * bpp)
                if abs(value - background) > 40 {
                    rows.insert(y)
                    break
                }
            }
        }
        return rows.sorted()
    }
}
