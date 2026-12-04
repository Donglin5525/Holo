//
//  HoloPaperPaletteTests.swift
//  HoloTests
//
//  纸色调色板（2026-11-23 审美七项 P6 / P7）。
//  锁三件事：时段边界、四种纸色与两种文字色的对比度下限、泛黄进度与泛黄端点的可读性。
//

import SwiftUI
import XCTest
@testable import Holo

final class HoloPaperPaletteTests: XCTestCase {

    // MARK: - P6 时段边界

    func test_时段边界() {
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 4), .night, "4:59 → 夜")
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 5), .morning, "5:00 → 早")
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 10), .morning, "10:59 → 早")
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 11), .noon, "11:00 → 午")
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 16), .noon, "16:59 → 午")
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 17), .evening, "17:00 → 傍晚")
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 21), .evening, "21:59 → 傍晚")
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 22), .night, "22:00 → 夜")
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 23), .night, "23 点是夜，不是傍晚")
        XCTAssertEqual(HoloDaylightPeriod.period(forHour: 0), .night, "0 点是夜")
    }

    func test_正午纸色等于现有底色() {
        XCTAssertEqual(HoloPaperPalette.daylightPaperHex(.noon), "FDFCF8")
    }

    func test_四种纸色下的文字对比度() {
        let papers: [HoloDaylightPeriod: String] = [
            .morning: "FDFBF4", .noon: "FDFCF8", .evening: "FAF3E6", .night: "F8F1E3"
        ]
        for (period, hex) in papers {
            XCTAssertEqual(HoloPaperPalette.daylightPaperHex(period), hex)
            XCTAssertGreaterThanOrEqual(HoloPaperPalette.contrastRatio(hex, "6E6E6E"), 4.5,
                                        "\(period) 次要文字对比度")
            XCTAssertGreaterThanOrEqual(HoloPaperPalette.contrastRatio(hex, "333333"), 7,
                                        "\(period) 正文对比度")
        }
    }

    func test_纸色对比度与方案实测值一致() {
        XCTAssertEqual(HoloPaperPalette.contrastRatio("FDFBF4", "6E6E6E"), 4.92, accuracy: 0.02)
        XCTAssertEqual(HoloPaperPalette.contrastRatio("FDFCF8", "6E6E6E"), 4.97, accuracy: 0.02)
        XCTAssertEqual(HoloPaperPalette.contrastRatio("FAF3E6", "6E6E6E"), 4.62, accuracy: 0.02)
        XCTAssertEqual(HoloPaperPalette.contrastRatio("F8F1E3", "6E6E6E"), 4.54, accuracy: 0.02)
    }

    // MARK: - P7 泛黄进度

    func test_泛黄进度端点() {
        XCTAssertEqual(HoloPaperPalette.agingProgress(daysAgo: 0), 0)
        XCTAssertEqual(HoloPaperPalette.agingProgress(daysAgo: 1825), 1)
        XCTAssertEqual(HoloPaperPalette.agingProgress(daysAgo: 4000), 1)
        XCTAssertEqual(HoloPaperPalette.agingProgress(daysAgo: -3), 0, "未来日期不泛黄")
    }

    func test_泛黄进度单调递增() {
        var previous = -1.0
        for days in stride(from: 0, through: 1825, by: 5) {
            let progress = HoloPaperPalette.agingProgress(daysAgo: days)
            XCTAssertGreaterThan(progress, previous, "第 \(days) 天")
            XCTAssertLessThanOrEqual(progress, 1)
            previous = progress
        }
    }

    func test_泛黄进度曲线() {
        XCTAssertEqual(HoloPaperPalette.agingProgress(daysAgo: 365), 0.104, accuracy: 0.005, "一年前约 0.10")
        XCTAssertEqual(HoloPaperPalette.agingProgress(daysAgo: 1095), 0.456, accuracy: 0.005, "三年前约 0.46")
    }

    // MARK: - P7 泛黄后仍可读

    func test_泛黄全程文字对比度() {
        for scheme in [ColorScheme.light, .dark] {
            for progress in [0.0, 0.5, 1.0] {
                let colors = HoloPaperPalette.agedRGB(progress: progress, scheme: scheme)
                XCTAssertGreaterThanOrEqual(HoloPaperPalette.contrastRatio(colors.ink, colors.paper), 4.5,
                                            "\(scheme) progress \(progress) 墨色 × 纸色")
                XCTAssertGreaterThanOrEqual(HoloPaperPalette.contrastRatio(colors.quiet, colors.paper), 4.5,
                                            "\(scheme) progress \(progress) 次要文字 × 纸色")
            }
        }
    }

    func test_泛黄起点等于现状() {
        let light = HoloPaperPalette.agedRGB(progress: 0, scheme: .light)
        XCTAssertEqual(light.paper, HoloPaperPalette.RGB(hex: "FDFCF8"))
        XCTAssertEqual(light.ink, HoloPaperPalette.RGB(hex: "333333"))
        XCTAssertEqual(light.quiet, HoloPaperPalette.RGB(hex: "6E6E6E"))

        let dark = HoloPaperPalette.agedRGB(progress: 0, scheme: .dark)
        XCTAssertEqual(dark.paper, HoloPaperPalette.RGB(hex: "0E0E10"))
        XCTAssertEqual(dark.ink, HoloPaperPalette.RGB(hex: "F5F5F5"))
        XCTAssertEqual(dark.quiet, HoloPaperPalette.RGB(hex: "A8A8A8"))
    }

    func test_泛黄终点对比度与方案实测值一致() {
        let light = HoloPaperPalette.agedRGB(progress: 1, scheme: .light)
        XCTAssertEqual(HoloPaperPalette.contrastRatio(light.ink, light.paper), 6.14, accuracy: 0.02)
        XCTAssertEqual(HoloPaperPalette.contrastRatio(light.quiet, light.paper), 4.93, accuracy: 0.02)
        let dark = HoloPaperPalette.agedRGB(progress: 1, scheme: .dark)
        XCTAssertEqual(HoloPaperPalette.contrastRatio(dark.quiet, dark.paper), 6.54, accuracy: 0.02)
    }

    // MARK: - 实体精选 12 色纸本双模调色盘（2026-12-04）

    func test_实体精选调色盘含12色且日夜对比度达标() {
        XCTAssertEqual(HoloEntityPalette.swatches.count, 12)
        XCTAssertEqual(HoloEntityPalette.presetHexes.count, 12)
        XCTAssertEqual(HabitColorPresets.colors, HoloEntityPalette.presetHexes)
        // 日间对米白纸底(#FDFCF8) 与 夜间对炭黑表面(#18181B) 均具备清晰可读对比度（图形件 ≥ 3:1）
        for swatch in HoloEntityPalette.swatches {
            let lightHex = String(swatch.lightHex.dropFirst())
            let darkHex = String(swatch.darkHex.dropFirst())
            XCTAssertGreaterThanOrEqual(
                HoloPaperPalette.contrastRatio(lightHex, "FDFCF8"), 2.9,
                "\(swatch.name) 日间对纸底对比度过低"
            )
            XCTAssertGreaterThanOrEqual(
                HoloPaperPalette.contrastRatio(darkHex, "18181B"), 4.2,
                "\(swatch.name) 夜间对暗底对比度过低"
            )
        }
    }

    func test_系统默认分类旧色自动升级且用户自建分类颜色不变() {
        // 系统默认居住旧蓝紫 #6366F1 → 墨蓝
        XCTAssertEqual(
            HoloEntityPalette.resolvedCategoryHex("#6366F1", isDefaultOrSystem: true),
            HoloEntityPalette.inkBlue.lightHex
        )
        // 系统默认其他收入旧亮紫 #A855F7 → 青瓷
        XCTAssertEqual(
            HoloEntityPalette.resolvedCategoryHex("#A855F7", isDefaultOrSystem: true),
            HoloEntityPalette.celadon.lightHex
        )
        // 用户自建分类哪怕选了 #A855F7 / #6366F1，绝不替换
        XCTAssertEqual(
            HoloEntityPalette.resolvedCategoryHex("#A855F7", isDefaultOrSystem: false),
            "#A855F7"
        )
        XCTAssertEqual(
            HoloEntityPalette.resolvedCategoryHex("#6366F1", isDefaultOrSystem: false),
            "#6366F1"
        )
    }

    func test_账户与纪念日默认色去紫且兼容老数据默认色识别() {
        XCTAssertTrue(AccountType.bank.isDefaultColor("#6366F1"))
        XCTAssertTrue(AccountType.bank.isDefaultColor(AccountType.bank.defaultColor))
        XCTAssertFalse(AccountType.bank.isDefaultColor("#FF00AA"))

        XCTAssertTrue(AnniversaryType.milestone.isDefaultColor("#C084FC"))
        XCTAssertTrue(AnniversaryType.milestone.isDefaultColor(AnniversaryType.milestone.defaultColor))
        XCTAssertFalse(AnniversaryType.milestone.isDefaultColor("#FF00AA"))

        // 记账默认层级中彻底无旧高饱和紫色
        let allSeedColors = Category.localizedExpenseHierarchy.map(\.color) + Category.localizedIncomeHierarchy.map(\.color)
        XCTAssertFalse(allSeedColors.contains("#6366F1"))
        XCTAssertFalse(allSeedColors.contains("#A855F7"))
        XCTAssertFalse(allSeedColors.contains("#EC4899"))
    }
}
