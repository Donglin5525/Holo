//
//  ReportOnePageShareCard.swift
//  Holo
//
//  深度报告「一屏结论」分享卡（2026-11-30 减法重构）：
//  遵循反 AI 味减法原则（默认无卡、一页一橙、双轨排印、呼吸留白）：
//  - 360pt 宽、minHeight 580pt 自适应生长：保住一屏比例，绝不强截或裁切任何一行字。
//  - 信息架构大减法：有数据组件时只配导语（或首条要点）与下一步；无组件时才列 2–3 条要点。
//  - 固定浅色暖纸面（.environment(\.colorScheme, .light)），导出不随系统深色模式变。
//

import SwiftUI

struct ReportOnePageShareCard: View {
    let digest: ReportShareDigest
    let question: String?
    let scopeLine: String
    var showsBrandFooter: Bool = true

    static let cardWidth: CGFloat = 360
    static let minCardHeight: CGFloat = 580
    static let maxRenderPixel: CGFloat = 8000

    private let paper = Color(red: 0.980, green: 0.969, blue: 0.945)     // #FAF7F1
    private let ink = Color(red: 0.122, green: 0.110, blue: 0.090)       // #1F1C17
    private let inkBody = Color(red: 0.255, green: 0.227, blue: 0.196)   // #413A32
    private let inkMuted = Color(red: 0.478, green: 0.439, blue: 0.392)  // #7A7064
    private let accent = Color(red: 0.918, green: 0.345, blue: 0.047)    // #EA580C
    private let accentSoft = Color(red: 0.957, green: 0.427, blue: 0.220) // #F46D38

    private var rule: Color { ink.opacity(0.11) }

    private var trimmedQuestion: String? {
        guard let question else { return nil }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var trimmedLede: String? {
        guard let lede = digest.lede else { return nil }
        let trimmed = lede.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var hasVisualComponents: Bool {
        digest.progress != nil || !digest.tiles.isEmpty || !digest.habits.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            masthead

            if let question = trimmedQuestion {
                Text(verbatim: "“\(question)”")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(inkMuted)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16)
            }

            Text(digest.title)
                .font(.holoEditorialSerif(size: 21, bold: true))
                .foregroundColor(ink)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, trimmedQuestion == nil ? 18 : 10)

            if hasVisualComponents {
                hairline
                    .padding(.top, 18)

                if let progress = digest.progress {
                    progressHero(progress)
                        .padding(.top, 16)
                } else if !digest.tiles.isEmpty {
                    tilesRow(digest.tiles)
                        .padding(.top, 16)
                }

                if !digest.habits.isEmpty {
                    habitBars(digest.habits)
                        .padding(.top, (digest.progress != nil || !digest.tiles.isEmpty) ? 18 : 16)
                }

                if let lede = trimmedLede {
                    ledeBlock(lede)
                        .padding(.top, 20)
                } else if let firstPoint = digest.points.first {
                    pointsList([firstPoint])
                        .padding(.top, 20)
                }
            } else {
                if let lede = trimmedLede {
                    ledeBlock(lede)
                        .padding(.top, 18)
                }

                let visiblePoints = Array(digest.points.prefix(trimmedLede == nil ? 3 : 2))
                if !visiblePoints.isEmpty {
                    pointsList(visiblePoints)
                        .padding(.top, trimmedLede == nil ? 20 : 18)
                }
            }

            Spacer(minLength: 20)

            if let nextStep = digest.nextStep {
                nextStepBlock(nextStep)
            }

            if showsBrandFooter {
                footer
                    .padding(.top, digest.nextStep == nil ? 16 : 18)
            } else {
                Spacer().frame(height: 24)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .frame(width: Self.cardWidth, alignment: .topLeading)
        .frame(minHeight: Self.minCardHeight, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(paper)
        .environment(\.colorScheme, .light)
    }

    // MARK: - 刊头与分隔线

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "smallcircle.filled.circle")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(accent)
                Text("HOLO 深度洞察")
                    .font(.system(size: 10.5, weight: .heavy))
                    .kerning(2)
                    .foregroundColor(accent)
                Spacer(minLength: 8)
                if !scopeLine.isEmpty {
                    Text(scopeLine)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(inkMuted)
                        .multilineTextAlignment(.trailing)
                }
            }
            Rectangle()
                .fill(ink)
                .frame(height: 1.5)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(rule)
            .frame(height: 0.5)
    }

    // MARK: - 数据组件（无卡直落纸面）

    private func progressHero(_ progress: HoloReportComponent.Progress) -> some View {
        HStack(alignment: .center, spacing: 16) {
            if let fraction = progress.fraction {
                ZStack {
                    Circle()
                        .stroke(ink.opacity(0.08), lineWidth: 5.5)
                    Circle()
                        .trim(from: 0, to: min(max(fraction, 0), 1))
                        .stroke(
                            progress.isStale == true ? inkMuted : accentSoft,
                            style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 1) {
                        Text(ReportProgressView.percent(fraction))
                            .font(.system(size: 15, weight: .bold))
                            .monospacedDigit()
                            .foregroundColor(ink)
                        Text(String(localized: "已完成"))
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundColor(inkMuted)
                    }
                }
                .frame(width: 64, height: 64)
            }

            VStack(alignment: .leading, spacing: 4) {
                if let current = progress.current {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(ReportProgressView.format(current))
                            .font(.holoHeroNumber(size: 26))
                            .foregroundColor(ink)
                        if let unit = progress.unit, !unit.isEmpty {
                            Text(unit)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(inkMuted)
                        }
                    }
                }

                Text(progress.statusLabel)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor((progress.tone ?? .neutral).color)
                    .fixedSize(horizontal: false, vertical: true)

                if let caption = progress.caption ?? progress.projections?.last.map({ "\($0.label)：\($0.value)" }) {
                    Text(caption)
                        .font(.system(size: 11.5))
                        .foregroundColor(inkMuted)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func tilesRow(_ tiles: [HoloReportComponent.KPITiles.Tile]) -> some View {
        let visibleTiles = Array(tiles.prefix(3))
        return HStack(alignment: .top, spacing: 0) {
            ForEach(Array(visibleTiles.enumerated()), id: \.offset) { index, tile in
                if index > 0 {
                    Rectangle()
                        .fill(rule)
                        .frame(width: 0.5)
                        .padding(.vertical, 2)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(tile.label)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(tile.value + (tile.unit ?? ""))
                        .font(.system(size: 19, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if let delta = tile.delta, !delta.isEmpty {
                        Text(delta)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor((tile.tone ?? .neutral).color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, index == 0 ? 0 : 10)
                .padding(.trailing, index == visibleTiles.count - 1 ? 0 : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func habitBars(_ habits: [ReportShareDigest.HabitBars]) -> some View {
        let weekCount = habits.map(\.weekly.count).max() ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(localized: "关联习惯"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(inkMuted)
                Spacer(minLength: 8)
                if weekCount > 0 {
                    Text(String(localized: "近 \(weekCount) 周 · 每周次数"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(inkMuted)
                }
            }
            .padding(.bottom, 8)

            ForEach(Array(habits.enumerated()), id: \.offset) { index, habit in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(habit.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if let status = habit.statusLabel, !status.isEmpty {
                            Text(status)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor((habit.tone ?? .neutral).color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !habit.weekly.isEmpty {
                        let peak = max(habit.weekly.max() ?? 1, 1)
                        let barFill = habitBarColor(habit.tone)
                        VStack(alignment: .trailing, spacing: 1.5) {
                            HStack(alignment: .bottom, spacing: 4) {
                                ForEach(Array(habit.weekly.suffix(8).enumerated()), id: \.offset) { _, count in
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .fill(count == 0 ? ink.opacity(0.16) : barFill)
                                        .frame(
                                            width: 6,
                                            height: count == 0 ? 2 : max(4, 24 * CGFloat(count) / CGFloat(peak))
                                        )
                                }
                            }
                            .frame(height: 24, alignment: .bottom)

                            Rectangle()
                                .fill(ink.opacity(0.14))
                                .frame(height: 0.5)
                        }
                        .frame(width: 80, alignment: .trailing)
                    }
                }
                .padding(.vertical, 9)

                if index < habits.count - 1 {
                    hairline
                }
            }
        }
    }

    private func habitBarColor(_ tone: HoloReportTone?) -> Color {
        switch tone {
        case .good:
            return Color.holoSuccess.opacity(0.85)
        case .bad:
            return Color.holoError.opacity(0.85)
        case .warn:
            return ReportComponentStyle.amber.opacity(0.9)
        case .neutral, .none:
            return inkMuted.opacity(0.5)
        }
    }

    // MARK: - 导语 / 要点 / 下一步

    private func ledeBlock(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(accent)
                .frame(width: 2.5)
            Text(text)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundColor(inkBody)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func pointsList(_ points: [ReportShareDigest.Point]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(String(format: "%02d", index + 1))
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(point.title)
                            .font(.holoEditorialSerif(size: 14.5, bold: true))
                            .foregroundColor(ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(point.line)
                            .font(.system(size: 12.5))
                            .foregroundColor(inkBody)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func nextStepBlock(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(String(localized: "下一步"))
                .font(.system(size: 10, weight: .heavy))
                .kerning(2)
                .foregroundColor(accent)
            Text(text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(ink)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ink.opacity(0.045))
        )
    }

    private var footer: some View {
        VStack(spacing: 12) {
            hairline
            HStack(spacing: 7) {
                Image("HoloFaceLineArt")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 14)
                    .foregroundColor(inkMuted)
                Text(String(localized: "HOLO · 人生数据库"))
                    .font(.system(size: 9.5, weight: .semibold))
                    .kerning(2.2)
                    .foregroundColor(inkMuted)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.bottom, 20)
    }

    // MARK: - 导出

    /// 3x 导出；自适应文本过长时同样受 8000px 上限保护，防止全透明空图。
    @MainActor static func renderExportImage(_ card: ReportOnePageShareCard) -> UIImage? {
        #if canImport(UIKit)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        var image = renderer.uiImage
        if let first = image {
            let maxDim = max(first.size.width, first.size.height)
            let maxPixel = maxDim * first.scale
            if maxDim > 0, maxPixel > maxRenderPixel {
                let retry = ImageRenderer(content: card)
                retry.scale = maxRenderPixel / maxDim
                image = retry.uiImage
            }
        }
        return image
        #else
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        return renderer.nsImage
        #endif
    }
}
