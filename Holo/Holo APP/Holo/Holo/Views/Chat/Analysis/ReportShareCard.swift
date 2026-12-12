//
//  ReportShareCard.swift
//  Holo
//
//  深度分析报告分享卡：把一份报告（提问＋标题＋核心结论＋优先建议＋观察章节）
//  排成暖纸手账风长图，与想法分享卡同一「HOLO 出品」识别，导出图不随系统深浅模式变。
//  双档内容：完整报告＝含全部观察章节（长图随内容生长）；核心摘要＝一屏短卡。
//  渲染/降采样策略与 ThoughtShareCard 同源（超 8000px 降 scale 重渲、预览降采样）。
//

import SwiftUI

// MARK: - 分享卡（渲染目标）

struct ReportShareCard: View {

    enum ContentMode {
        /// 提问＋标题＋核心结论＋优先建议＋全部观察章节
        case full
        /// 提问＋标题＋核心结论＋优先建议（一屏短卡，适合快速转发）
        case summary
    }

    let narrative: AgentDeepAnalysisNarrativeModel
    let question: String?
    let scopeLabel: String?
    let generatedAt: Date?
    let mode: ContentMode
    /// 品牌尾注开关（用户可在分享面板取消）
    var showsBrandFooter: Bool = true
    /// 完整报告数据与预加载趋势图（有 reportStructure 时与详情页同源渲染，所见即所得）
    var result: HoloRenderedAgentResult? = nil
    var preloadedTrends: [String: HoloReportTrendSeries] = [:]

    /// 导出宽度固定 375pt（与手机详情页内容宽一致，保证图表/热力条/换行与页面所见一致）
    static let cardWidth: CGFloat = 375

    /// 单次 ImageRenderer 渲染上限约 8192px（超限会得到尺寸正确但全透明的空图）；
    /// 完整结构化长图改为按「开篇 / 各章节 / 尾注」分片 3x 渲染再无缝整数像素拼接，
    /// 彻底解除 8000px 降清限制（1125px 宽真 3x）；总像素高度上限 18000px。
    static let maxRenderPixel: CGFloat = 8000
    static let maxExportPixel: CGFloat = 18000

    /// 导出渲染：完整报告有 reportStructure 时走 3x 分块拼接，其余走单次 3x 渲染（超 8000px 兜底降 scale）
    @MainActor static func renderExportImage(_ card: ReportShareCard) -> UIImage? {
        #if canImport(UIKit)
        if card.mode == .full, let result = card.result, let report = result.reportStructure {
            return renderStitchedStructuredImage(card, result: result, report: report)
        }
        return renderSingleSliceImage(card)
        #else
        // macOS：ImageRenderer 走 NSImage 出口（3x）
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        return renderer.nsImage
        #endif
    }

    #if canImport(UIKit)
    @MainActor private static func renderSingleSliceImage<V: View>(_ content: V) -> UIImage? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 3
        var image = renderer.uiImage
        if let first = image {
            let maxDim = max(first.size.width, first.size.height)
            let maxPixel = maxDim * first.scale
            if maxDim > 0, maxPixel > maxRenderPixel {
                let retry = ImageRenderer(content: content)
                retry.scale = maxRenderPixel / maxDim
                image = retry.uiImage
            }
        }
        return image
    }

    @MainActor private static func renderStitchedStructuredImage(
        _ card: ReportShareCard,
        result: HoloRenderedAgentResult,
        report: HoloRenderedReportStructure
    ) -> UIImage? {
        var sliceImages: [CGImage] = []

        let openingSlice = card.structuredOpeningSlice(result: result, report: report)
        guard let openingCG = renderSingleSliceImage(openingSlice)?.cgImage else { return nil }
        sliceImages.append(openingCG)

        for index in report.sections.indices {
            let sectionSlice = card.structuredSectionSlice(result: result, report: report, index: index)
            guard let sectionCG = renderSingleSliceImage(sectionSlice)?.cgImage else { return nil }
            sliceImages.append(sectionCG)
        }

        let tailSlice = card.structuredTailSlice(result: result, report: report)
        guard let tailCG = renderSingleSliceImage(tailSlice)?.cgImage else { return nil }
        sliceImages.append(tailCG)

        let rawWidthPx = sliceImages.map(\.width).max() ?? Int(cardWidth * 3)
        let rawTotalHeightPx = sliceImages.reduce(0) { $0 + $1.height }
        guard rawWidthPx > 0, rawTotalHeightPx > 0 else { return nil }

        let exceedsMax = CGFloat(rawTotalHeightPx) > maxExportPixel
        let ratio: CGFloat = exceedsMax ? (maxExportPixel / CGFloat(rawTotalHeightPx)) : 1
        let canvasWidthPx = exceedsMax ? max(1, Int((CGFloat(rawWidthPx) * ratio).rounded())) : rawWidthPx
        let canvasHeightPx = exceedsMax ? max(1, Int((CGFloat(rawTotalHeightPx) * ratio).rounded())) : rawTotalHeightPx

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let paperColor = UIColor(Color.holoBackground)
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: canvasWidthPx, height: canvasHeightPx),
            format: format
        )
        let stitched = renderer.image { ctx in
            paperColor.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: canvasWidthPx, height: canvasHeightPx))

            var currentY: CGFloat = 0
            for (idx, cg) in sliceImages.enumerated() {
                let sliceHeight: CGFloat
                if !exceedsMax {
                    sliceHeight = CGFloat(cg.height)
                } else if idx == sliceImages.count - 1 {
                    sliceHeight = CGFloat(canvasHeightPx) - currentY
                } else {
                    sliceHeight = (CGFloat(cg.height) * ratio).rounded()
                }
                UIImage(cgImage: cg, scale: 1, orientation: .up).draw(
                    in: CGRect(x: 0, y: currentY, width: CGFloat(canvasWidthPx), height: sliceHeight)
                )
                currentY += sliceHeight
            }
        }
        guard let finalCG = stitched.cgImage else { return stitched }
        return UIImage(cgImage: finalCG, scale: 3 * ratio, orientation: .up)
    }
    #endif

    // 暖纸手账固定色板（与 ThoughtShareCard 同源，刻意不随系统深色模式变）
    private let ink = Color(red: 0.239, green: 0.196, blue: 0.161)          // #3D3229
    private let inkSoft = Color(red: 0.627, green: 0.541, blue: 0.455)      // #A08D77 附近
    private let holo = Color(red: 0.957, green: 0.427, blue: 0.220)         // #F46D38
    private let holoDeep = Color(red: 0.918, green: 0.345, blue: 0.047)     // #EA580C

    private let titleFont = Font.custom("Songti SC", size: 21)
    private let bodyFont = Font.custom("Songti SC", size: 13)
    private let questionFont = Font.custom("Songti SC", size: 14.5)

    /// 观察章节左侧竖条轮换色（与详情页 accentColor 同一节奏）
    private let accentPalette: [Color] = [
        Color(red: 0.43, green: 0.55, blue: 0.49),
        Color(red: 0.957, green: 0.427, blue: 0.220),
        Color(red: 0.72, green: 0.52, blue: 0.38)
    ]

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("yMMM")
        return formatter
    }()

    var body: some View {
        Group {
            if mode == .full, let result, let report = result.reportStructure {
                structuredReportBody(result: result, report: report)
            } else {
                legacyNarrativeBody
            }
        }
        .environment(\.colorScheme, .light)
    }

    // MARK: - 完整报告主轨（直接复用详情页 AgentDeepReportView）

    private func structuredOpeningSlice(result: HoloRenderedAgentResult, report: HoloRenderedReportStructure) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let question = trimmedQuestion {
                structuredQuestionBlock(question)
                    .padding(.horizontal, 23)
                    .padding(.top, 24)
                    .padding(.bottom, 18)
            }
            AgentDeepReportView(
                result: result,
                report: report,
                scopeLabel: resolvedScopeLine,
                isStaticExport: true,
                preloadedTrends: preloadedTrends,
                exportSlice: .opening
            )
            .padding(.horizontal, 23)
            .padding(.top, trimmedQuestion == nil ? 26 : 0)
        }
        .frame(width: Self.cardWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.holoBackground)
        .environment(\.colorScheme, .light)
    }

    private func structuredSectionSlice(
        result: HoloRenderedAgentResult,
        report: HoloRenderedReportStructure,
        index: Int
    ) -> some View {
        AgentDeepReportView(
            result: result,
            report: report,
            scopeLabel: resolvedScopeLine,
            isStaticExport: true,
            preloadedTrends: preloadedTrends,
            exportSlice: .section(index)
        )
        .padding(.horizontal, 23)
        .frame(width: Self.cardWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.holoBackground)
        .environment(\.colorScheme, .light)
    }

    private func structuredTailSlice(result: HoloRenderedAgentResult, report: HoloRenderedReportStructure) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            AgentDeepReportView(
                result: result,
                report: report,
                scopeLabel: resolvedScopeLine,
                isStaticExport: true,
                preloadedTrends: preloadedTrends,
                exportSlice: .tail
            )
            .padding(.horizontal, 23)

            if showsBrandFooter {
                editorialFooter
                    .padding(.horizontal, 23)
                    .padding(.top, 28)
                    .padding(.bottom, 26)
            } else {
                Spacer().frame(height: 28)
            }
        }
        .frame(width: Self.cardWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.holoBackground)
        .environment(\.colorScheme, .light)
    }

    private func structuredReportBody(result: HoloRenderedAgentResult, report: HoloRenderedReportStructure) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let question = trimmedQuestion {
                structuredQuestionBlock(question)
                    .padding(.horizontal, 23)
                    .padding(.top, 24)
                    .padding(.bottom, 18)
            }

            AgentDeepReportView(
                result: result,
                report: report,
                scopeLabel: resolvedScopeLine,
                isStaticExport: true,
                preloadedTrends: preloadedTrends
            )
            .padding(.horizontal, 23)
            .padding(.top, trimmedQuestion == nil ? 26 : 0)

            if showsBrandFooter {
                editorialFooter
                    .padding(.horizontal, 23)
                    .padding(.top, 28)
                    .padding(.bottom, 26)
            } else {
                Spacer().frame(height: 28)
            }
        }
        .frame(width: Self.cardWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.holoBackground)
    }

    private var trimmedQuestion: String? {
        guard let question else { return nil }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var resolvedScopeLine: String? {
        let line = Self.scopeLine(scopeLabel: scopeLabel, generatedAt: generatedAt)
        return line.isEmpty ? scopeLabel : line
    }

    private func structuredQuestionBlock(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "提问"))
                .font(.system(size: 10.5, weight: .bold))
                .tracking(2)
                .foregroundColor(.holoPrimary)
            Text(question)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundColor(.holoTextPrimary)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.holoToolBorder, lineWidth: 0.75)
        )
    }

    private var editorialFooter: some View {
        VStack(spacing: 14) {
            Rectangle()
                .fill(Color.holoTextSecondary.opacity(0.18))
                .frame(height: 0.5)
            HStack(spacing: 7) {
                Image("HoloFaceLineArt")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 14)
                    .foregroundColor(.holoTextSecondary)
                Text(String(localized: "HOLO · 人生数据库"))
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(2.2)
                    .foregroundColor(.holoTextSecondary)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - 旧报告兼容轨（无 reportStructure 或无摘要退回）

    private var legacyNarrativeBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 28)

            dashedDivider
                .padding(.horizontal, 28)
                .padding(.top, 16)

            if let question = trimmedQuestion {
                questionBlock(question)
                    .padding(.horizontal, 28)
                    .padding(.top, 16)
                    .padding(.bottom, 4)

                dashedDivider
                    .padding(.horizontal, 28)
                    .padding(.top, 12)
            }

            mainContent
                .padding(.horizontal, 28)
                .padding(.top, 16)

            Spacer().frame(height: 24)

            if showsBrandFooter {
                brandFooter
            }
        }
        .frame(width: Self.cardWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.992, green: 0.976, blue: 0.941), Color(red: 0.980, green: 0.953, blue: 0.902)],
                    startPoint: UnitPoint(x: 0.3, y: 0), endPoint: UnitPoint(x: 0.7, y: 1)
                )
                RadialGradient(
                    colors: [holo.opacity(0.06), .clear],
                    center: UnitPoint(x: 0.1, y: 0.02), startRadius: 8, endRadius: 240
                )
                RadialGradient(
                    colors: [holo.opacity(0.07), .clear],
                    center: UnitPoint(x: 0.92, y: 0.98), startRadius: 8, endRadius: 220
                )
            }
        )
    }

    // MARK: 头部（品牌 + 深度分析章 + 范围行）

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Image(systemName: "smallcircle.filled.circle")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(holo)
                Text("HOLO")
                    .font(.system(size: 14, weight: .heavy))
                    .kerning(2.5)
                    .foregroundColor(ink)
                Spacer()
                Text(String(localized: "深度分析"))
                    .font(.system(size: 10, weight: .bold))
                    .kerning(2)
                    .foregroundColor(holoDeep)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(holo.opacity(0.07)))
                    .overlay(Capsule().stroke(holoDeep.opacity(0.45), lineWidth: 1))
                    .rotationEffect(.degrees(-2))
            }

            Text(scopeLine)
                .font(.system(size: 10, weight: .semibold))
                .kerning(1.5)
                .foregroundColor(inkSoft)
        }
    }

    private var scopeLine: String {
        Self.scopeLine(scopeLabel: scopeLabel, generatedAt: generatedAt)
    }

    /// 范围行「近 8 周 · 2026年11月」：长图与一屏卡共用
    static func scopeLine(scopeLabel: String?, generatedAt: Date?) -> String {
        var parts: [String] = []
        if let scopeLabel, !scopeLabel.isEmpty {
            parts.append(scopeLabel)
        }
        if let generatedAt {
            parts.append(Self.monthFormatter.string(from: generatedAt))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 提问引文块（先看到问的是什么，再读答的是什么）

    private func questionBlock(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(String(localized: "提问"))
                .font(.system(size: 10, weight: .heavy))
                .kerning(3)
                .foregroundColor(holoDeep)
            Text(question)
                .font(questionFont.weight(.semibold))
                .foregroundColor(ink)
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 13)
                .overlay(alignment: .topLeading) {
                    Text(verbatim: "“")
                        .font(.system(size: 20, weight: .bold, design: .serif))
                        .foregroundColor(holo)
                        .offset(x: -2, y: -5)
                }
        }
    }

    // MARK: 主体（标题 / 核心结论 / 建议 / 观察章节）

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(narrative.openingTitle)
                .font(titleFont.weight(.bold))
                .foregroundColor(ink)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            let highlightText = narrative.keyInsight ?? (narrative.openingBody.isEmpty ? nil : narrative.openingBody)
            if let highlightText {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(holo)
                        .frame(width: 3)
                    Text(highlightText)
                        .font(bodyFont.weight(.semibold))
                        .foregroundColor(ink.opacity(0.88))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 10)
                .padding(.trailing, 12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(holo.opacity(0.08))
                )
            }

            if mode == .full, let result, !result.components.isEmpty {
                VStack(spacing: 10) {
                    ForEach(result.components) { component in
                        ReportComponentView(component: component)
                    }
                }
            }

            if !narrative.recommendations.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    sectionLabel(String(localized: "优先建议"))
                    ForEach(Array(narrative.recommendations.enumerated()), id: \.offset) { index, recommendation in
                        HStack(alignment: .top, spacing: 9) {
                            Text("\(index + 1)")
                                .font(.system(size: 11, weight: .heavy))
                                .foregroundColor(holoDeep)
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(holo.opacity(0.13)))
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(recommendation.title)
                                    .font(Font.custom("Songti SC", size: 14).weight(.bold))
                                    .foregroundColor(ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(recommendation.body)
                                    .font(bodyFont)
                                    .foregroundColor(ink.opacity(0.82))
                                    .lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }

            if mode == .full {
                observationSection
            }
        }
    }

    @ViewBuilder
    private var observationSection: some View {
        if !narrative.observations.isEmpty {
            VStack(alignment: .leading, spacing: 13) {
                sectionLabel(String(localized: "观察"))
                ForEach(Array(narrative.observations.enumerated()), id: \.offset) { _, observation in
                    observationChapter(observation)
                }
            }
        }
    }

    private func observationChapter(_ observation: AgentDeepAnalysisNarrativeModel.Observation) -> some View {
        let accent = accentPalette[observation.accentIndex % accentPalette.count]
        return VStack(alignment: .leading, spacing: 6) {
            if !observation.title.isEmpty {
                HStack(alignment: .top, spacing: 7) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(accent)
                        .frame(width: 3, height: 14)
                        .padding(.top, 3)
                    Text(observation.title)
                        .font(Font.custom("Songti SC", size: 14.5).weight(.bold))
                        .foregroundColor(ink)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(observation.body)
                    .font(bodyFont)
                    .foregroundColor(ink.opacity(0.82))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(accent.opacity(0.75))
                        .frame(width: 2.5)
                        .padding(.vertical, 3)
                    Text(observation.body)
                        .font(bodyFont)
                        .foregroundColor(ink.opacity(0.85))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let interpretation = observation.interpretation {
                Text(interpretation)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(inkSoft)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 10)
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .heavy))
            .kerning(3)
            .foregroundColor(inkSoft)
    }

    // MARK: 品牌尾注（金线侧脸 + slogan，可被用户取消）

    private var brandFooter: some View {
        VStack(spacing: 0) {
            dashedDivider
                .padding(.horizontal, 28)

            HStack(spacing: 7) {
                Image("HoloFaceLineArt")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 15)
                    .foregroundColor(Color(red: 0.659, green: 0.573, blue: 0.478))
                Text(String(localized: "HOLO · 人生数据库"))
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(2.5)
                    .foregroundColor(Color(red: 0.659, green: 0.573, blue: 0.478))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
            .padding(.bottom, 26)
        }
    }

    // MARK: 虚线分隔（手账缝线感）

    private var dashedDivider: some View {
        HoloDashedDivider()
            .stroke(
                LinearGradient(
                    colors: [holo.opacity(0.55), Color(red: 0.784, green: 0.667, blue: 0.510).opacity(0.18), .clear],
                    startPoint: .leading, endPoint: .trailing
                ),
                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
            )
            .frame(height: 1)
    }
}

// MARK: - 分享面板（深色舞台：双档切换 + 预览 + 尾注开关 + 分享/存相册）

struct ReportShareSheet: View {

    let narrative: AgentDeepAnalysisNarrativeModel
    let question: String?
    let scopeLabel: String?
    let generatedAt: Date?
    /// 一屏结论的内容摘要；nil 时「一屏」档退回旧版核心摘要长卡
    var digest: ReportShareDigest? = nil
    /// 完整报告结构与组件源数据（传入后完整长图与详情页同源渲染）
    var result: HoloRenderedAgentResult? = nil

    @AppStorage("reportShareCard.showsBrandFooter") private var showsBrandFooter = true
    /// 默认一屏结论：转发场景要的是「一眼看完」，完整长图作为可选档
    @State private var mode: ReportShareCard.ContentMode = .summary
    @State private var renderedImage: UIImage?
    /// 预览切片（零降采样）：长图按 2400px 纵切为多张等宽切片连续展示，避开 GPU 纹理上限的同时保住真 3x 锐度。
    @State private var previewTiles: [UIImage] = []
    @State private var shareFileURL: URL?
    @State private var preloadedTrends: [String: HoloReportTrendSeries] = [:]
    @State private var didLoadTrends = false
    @State private var saveState: ShareSaveState = .idle

    private enum ShareSaveState {
        case idle, saved, failed
    }

    private let holoOrange = Color(red: 0.957, green: 0.427, blue: 0.220)
    private let stageTop = Color(red: 0.090, green: 0.071, blue: 0.102)
    private let stageBottom = Color(red: 0.141, green: 0.102, blue: 0.125)

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.25))
                .frame(width: 36, height: 4.5)
                .padding(.top, 10)

            Text(String(localized: "分享报告"))
                .font(.system(size: 15, weight: .heavy))
                .foregroundColor(.white)
                .padding(.top, 14)

            modeSwitcher
                .padding(.top, 14)

            ZStack {
                if !previewTiles.isEmpty {
                    // 长图零降采样分片预览：等宽连续切片绕过单张纹理上限，预览区内 1:1 清晰度滚动查看
                    GeometryReader { geo in
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(previewTiles.enumerated()), id: \.offset) { _, tile in
                                    #if canImport(UIKit)
                                    Image(uiImage: tile)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: geo.size.width)
                                    #else
                                    Image(nsImage: tile)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: geo.size.width)
                                    #endif
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .clipped()
                            .background(
                                previewPaperBackground
                                    .shadow(color: .black.opacity(0.55), radius: 24, y: 12)
                            )
                        }
                        .scrollIndicators(.hidden)
                    }
                    .padding(.horizontal, 30)
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(.white)
                        Text(String(localized: "正在生成分享图…"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity, minHeight: 300)
                }
            }
            .padding(.top, 18)
            .frame(maxHeight: .infinity, alignment: .center)

            HStack {
                Image("HoloFaceLineArt")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 14)
                Text(String(localized: "显示 Holo 品牌尾注"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                Spacer()
                Toggle("", isOn: $showsBrandFooter)
                    .labelsHidden()
                    .tint(holoOrange)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
            .padding(.horizontal, 24)

            HStack(spacing: 10) {
                if let renderedImage {
                    #if canImport(UIKit)
                    let shareItemImage = Image(uiImage: renderedImage)
                    #else
                    let shareItemImage = Image(nsImage: renderedImage)
                    #endif
                    if let shareFileURL {
                        ShareLink(
                            item: shareFileURL,
                            preview: SharePreview(
                                String(localized: "HOLO · 人生数据库"),
                                image: shareItemImage
                            )
                        ) {
                            actionLabel(title: String(localized: "分享图片"), icon: "square.and.arrow.up", filled: true)
                        }
                    } else {
                        ShareLink(
                            item: shareItemImage,
                            preview: SharePreview(
                                String(localized: "HOLO · 人生数据库"),
                                image: shareItemImage
                            )
                        ) {
                            actionLabel(title: String(localized: "分享图片"), icon: "square.and.arrow.up", filled: true)
                        }
                    }
                    Button {
                        saveToAlbum(renderedImage)
                    } label: {
                        actionLabel(
                            title: saveState == .saved ? String(localized: "已保存") : String(localized: "保存到相册"),
                            icon: saveState == .saved ? "checkmark" : "square.and.arrow.down",
                            filled: false
                        )
                    }
                    .disabled(saveState == .saved)
                } else {
                    actionLabel(title: String(localized: "分享图片"), icon: "square.and.arrow.up", filled: true)
                        .opacity(0.4)
                    actionLabel(title: String(localized: "保存到相册"), icon: "square.and.arrow.down", filled: false)
                        .opacity(0.4)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)

            Text(String(localized: "分享图包含你的个人数据分析，请确认后再发送"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.white.opacity(0.45))
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
                .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [stageTop, stageBottom], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .task(id: renderKey) {
            saveState = .idle
            if mode == .full, !didLoadTrends, let result, let report = result.reportStructure {
                preloadedTrends = await AgentDeepReportView.resolveTrendSeries(for: result, report: report)
                didLoadTrends = true
            }
            regenerateImage()
        }
    }

    // MARK: 双档切换（完整报告 / 核心摘要）

    private var modeSwitcher: some View {
        HStack(spacing: 3) {
            modeButton(String(localized: "一屏结论"), target: .summary)
            modeButton(String(localized: "完整长图"), target: .full)
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .padding(.horizontal, 24)
    }

    private func modeButton(_ title: String, target: ReportShareCard.ContentMode) -> some View {
        Button {
            guard mode != target else { return }
            mode = target
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(mode == target ? .white : Color.white.opacity(0.65))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill(mode == target ? holoOrange : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    private var renderKey: String {
        "\(mode == .full ? "full" : "summary")-\(showsBrandFooter)"
    }

    private func actionLabel(title: String, icon: String, filled: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
            Text(title)
        }
        .font(.system(size: 14, weight: .heavy))
        .foregroundColor(filled ? .white : holoOrange)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(filled ? holoOrange : Color.white.opacity(0.10))
        )
    }

    private var previewPaperBackground: Color {
        mode == .full && result?.reportStructure != nil
            ? Color.holoBackground
            : Color(red: 0.980, green: 0.969, blue: 0.945)
    }

    /// 渲染导出图。ImageRenderer 仅主线程可用；长报告分片 3x 渲染再无缝拼接。
    private func regenerateImage() {
        if mode == .summary, let digest {
            let card = ReportOnePageShareCard(
                digest: digest,
                question: question,
                scopeLine: ReportShareCard.scopeLine(scopeLabel: scopeLabel, generatedAt: generatedAt),
                showsBrandFooter: showsBrandFooter
            )
            let output = ReportOnePageShareCard.renderExportImage(card)
            renderedImage = output
            previewTiles = output.map { [$0] } ?? []
            persistSharePNG(output)
            return
        }
        let card = ReportShareCard(
            narrative: narrative,
            question: question,
            scopeLabel: scopeLabel,
            generatedAt: generatedAt,
            mode: mode,
            showsBrandFooter: showsBrandFooter,
            result: result,
            preloadedTrends: preloadedTrends
        )
        let output = ReportShareCard.renderExportImage(card)
        renderedImage = output
        previewTiles = output.map { Self.slicePreviewTiles($0) } ?? []
        persistSharePNG(output)
    }

    private func persistSharePNG(_ image: UIImage?) {
        #if canImport(UIKit)
        guard let data = image?.pngData() else {
            shareFileURL = nil
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("holo-report-share-\(mode == .full ? "full" : "summary").png")
        do {
            try data.write(to: url, options: .atomic)
            shareFileURL = url
        } catch {
            shareFileURL = nil
        }
        #else
        shareFileURL = nil
        #endif
    }

    /// 把超长高清位图在精确整数像素边界纵向切成若干张安全尺寸纹理切片，供预览零降采样流畅滚动
    static func slicePreviewTiles(_ image: UIImage, maxTilePixel: Int = 2400) -> [UIImage] {
        #if canImport(UIKit)
        guard maxTilePixel > 0, let cg = image.cgImage else { return [image] }
        let totalHeight = cg.height
        let width = cg.width
        guard totalHeight > maxTilePixel, width > 0 else { return [image] }

        var tiles: [UIImage] = []
        var offsetY = 0
        while offsetY < totalHeight {
            let sliceHeight = min(maxTilePixel, totalHeight - offsetY)
            if let cropped = cg.cropping(to: CGRect(x: 0, y: offsetY, width: width, height: sliceHeight)) {
                tiles.append(UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation))
            }
            offsetY += sliceHeight
        }
        return tiles.isEmpty ? [image] : tiles
        #else
        return [image]
        #endif
    }

    private func saveToAlbum(_ image: UIImage) {
        #if canImport(UIKit)
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        #else
        // macOS：无系统相册 API；分享走 ShareLink（保存图片可用分享面板落盘）
        #endif
        // 写入请求已提交；系统仅在没有相册写入授权时弹窗，结果通过回调不可用于此简化入口
        saveState = .saved
        HapticManager.success()
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            saveState = .idle
        }
    }
}
