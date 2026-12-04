//
//  PersonalPaperRenderSmokeTests.swift
//  HoloTests
//
//  个人页与设置纸本关键组件渲染对拍（ImageRenderer 输出 PNG 到 /tmp/holo_p1_render/，
//  覆盖 Plus 免费/已开通（金线麦穗融合）× 亮暗、外观三张迷你页面 × 选/未选、纸色色带 × 亮暗）。
//

import XCTest
import SwiftUI
@testable import Holo

@MainActor
final class PersonalPaperRenderSmokeTests: XCTestCase {

    private let outputDir = URL(fileURLWithPath: "/tmp/holo_p1_render", isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    func testRenderPersonalPlusEntriesLightAndDark() throws {
        try render(
            VStack(spacing: 16) {
                PersonalPlusEntry(isPlusActive: false)
                PersonalPlusEntry(isPlusActive: true)
            }
            .padding(20)
            .background(Color.holoToolBackground),
            name: "plus_entry_light.png",
            scheme: .light
        )
        try render(
            VStack(spacing: 16) {
                PersonalPlusEntry(isPlusActive: false)
                PersonalPlusEntry(isPlusActive: true)
            }
            .padding(20)
            .background(Color.holoToolBackground),
            name: "plus_entry_dark.png",
            scheme: .dark
        )
    }

    func testRenderAppearanceSwatchesAndPaperToneBand() throws {
        let swatches = HStack(spacing: 12) {
            HoloAppearanceSwatch(setting: .system, isSelected: true, action: {})
            HoloAppearanceSwatch(setting: .light, isSelected: false, action: {})
            HoloAppearanceSwatch(setting: .dark, isSelected: false, action: {})
        }
        try render(
            VStack(alignment: .leading, spacing: 16) {
                swatches
                SettingsPaperToneBand()
            }
            .padding(20)
            .background(Color.holoToolBackground),
            name: "appearance_light.png",
            scheme: .light
        )
        try render(
            VStack(alignment: .leading, spacing: 16) {
                swatches
                SettingsPaperToneBand()
            }
            .padding(20)
            .background(Color.holoToolBackground),
            name: "appearance_dark.png",
            scheme: .dark
        )
    }

    private func render<V: View>(_ view: V, name: String, scheme: ColorScheme) throws {
        let host = view
            .frame(width: 393)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: host)
        renderer.scale = 2
        guard let uiImage = renderer.uiImage, let data = uiImage.pngData(), !data.isEmpty else {
            XCTFail("渲染失败：\(name)")
            return
        }
        try data.write(to: outputDir.appendingPathComponent(name))
    }
}
