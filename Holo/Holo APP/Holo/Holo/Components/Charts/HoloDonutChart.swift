import SwiftUI
import Charts
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct HoloDonutSegment: Identifiable {
    let id: String
    let name: String
    let weight: Double
    let valueText: String
    let color: Color
}

struct HoloDonutChart: View {
    let segments: [HoloDonutSegment]
    let selectedID: String?
    var centerText = ""
    /// 未选中时圆环中心顶部标题（默认「合计」，财务可传「本期支出」「本期收入」或下钻父分类名）
    var centerIdleTitle: String = String(localized: "合计")
    /// 未选中时圆环中心第三行辅助文字（如「共 53 笔」）；nil 不显示
    var centerSubtitle: String? = nil
    /// 选中某扇区时圆环中心第三行辅助文字（如「36.1% · 24 笔」）；nil 不显示
    var focusedSubtitle: ((HoloDonutSegment) -> String)? = nil
    /// 圆环正中数字走 New York 衬线主角体（对齐 1.2 纸本编辑风）
    var usesHeroSerifNumber = true
    /// 所有标签统一放在环外引导线末端，保持 0.68 细环带纯净无字（2026-12-01 方案 A 原型拍板）
    var outerLabelsOnly = true
    /// 选中某扇区时其余扇区柔和退淡，突出焦点
    var dimsUnfocused = true
    var showsList = true
    /// 环外引导线标注（名称/占比示意线）。2026-11-01 东林反馈找回：
    /// 10-17 组件化时旧自绘版「名称在环内 + 引导线 + 占比在环外」被原生 SectorMark 替换后遗失，
    /// 图例又被隐藏，颜色与内容失去对应。引导线与标注由本组件统一承担（图表规范：唯一实现）。
    var showsLeaderLabels = true
    var onSelect: ((String?) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @State private var inspectedID: String?
    private var focused: String? { selectedID ?? inspectedID }
    private var validSegments: [HoloDonutSegment] { segments.filter { $0.weight.isFinite && $0.weight > 0 } }
    private var total: Double { validSegments.reduce(0) { $0 + $1.weight } }
    private var focusedSegment: HoloDonutSegment? {
        guard let focused else { return nil }
        return validSegments.first { $0.id == focused }
    }

    var body: some View {
        let dimmedSectorOpacity: Double = colorScheme == .dark ? 0.38 : 0.30
        VStack(spacing: 12) {
            Chart(validSegments) { segment in
                let isDimmed = dimsUnfocused && focused != nil && focused != segment.id
                SectorMark(angle: .value("占比", segment.weight), innerRadius: .ratio(0.68), angularInset: 1.5)
                    .cornerRadius(3)
                    .foregroundStyle(segment.color)
                    .opacity(isDimmed ? dimmedSectorOpacity : 1)
                    .annotation(position: .overlay) {
                        // 引导线模式下选中态由末端标签高亮表达，小圆点只在无标注时兜底
                        if focused == segment.id && !showsLeaderLabels {
                            Circle().fill(Color.holoToolSurface).frame(width: 7, height: 7)
                        }
                    }
                    .accessibilityLabel(segment.name)
                    .accessibilityValue("\(segment.valueText)，\(percentage(segment))")
            }
            .transaction { $0.animation = nil }
            .chartLegend(.hidden)
            .chartPlotStyle { plot in
                // 引导线模式压缩圆径、上下留出折线空间。
                // 不加水平 padding：plot 矩形加宽不会放大圆（圆径由高度决定且居中），
                // 标签列挂圆边缘（见 DonutLeaderLabelCanvas），两侧空白自然成为标签区
                plot.padding(.vertical, showsLeaderLabels ? 20 : 0)
            }
            .chartBackground { _ in
                VStack(spacing: 2) {
                    Text(focusedSegment?.name ?? centerIdleTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                    Text(focusedSegment?.valueText ?? centerText)
                        .font(usesHeroSerifNumber ? .holoHeroNumber(size: 20) : .title2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.62)
                        .contentTransition(.numericText())
                    if let sub = activeCenterSubtitle {
                        Text(sub)
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .padding(.horizontal, 26)
                .allowsHitTesting(false)
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let anchor = proxy.plotFrame {
                        let frame = geometry[anchor]
                        ZStack {
                            if showsLeaderLabels {
                                DonutLeaderLabelCanvas(segments: validSegments, focused: focused,
                                                       outerLabelsOnly: outerLabelsOnly,
                                                       dimsUnfocused: dimsUnfocused,
                                                       plotFrame: frame, canvasSize: geometry.size)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                            DirectionalChartGestureOverlay(
                                onChanged: { select($0, frame: frame, allowToggleClear: false) },
                                onEnded: { _ in },
                                onCancelled: {},
                                onTap: { select($0, frame: frame, allowToggleClear: true) }
                            )
                        }
                    }
                }
            }
            .frame(height: 214)
            if showsList {
            ForEach(segments) { segment in
                Button { apply(segment.id, toggleIfSame: true) } label: {
                    HStack(spacing: 8) {
                        Circle().fill(segment.color).frame(width: 8, height: 8)
                        Text(segment.name).foregroundStyle(Color.holoToolText)
                        Spacer(minLength: 4)
                        Text(segment.valueText).foregroundStyle(Color.holoToolText).monospacedDigit()
                        Text(percentage(segment)).foregroundStyle(Color.holoToolTextSecondary).monospacedDigit()
                    }
                    .font(.subheadline).padding(.horizontal, 8).frame(minHeight: 44)
                    .background(focused == segment.id ? Color.holoToolInset : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("holo.donut.segment.\(segment.id)")
            }
            }
        }
        .onChange(of: segments.map { "\($0.id):\($0.weight)" }) { _, _ in inspectedID = nil }
        .onChange(of: selectedID) { _, id in inspectedID = id }
    }

    private var activeCenterSubtitle: String? {
        if let seg = focusedSegment {
            return focusedSubtitle?(seg)
        }
        return centerSubtitle
    }

    private func percentage(_ segment: HoloDonutSegment) -> String {
        String(format: "%.1f%%", total > 0 ? segment.weight / total * 100 : 0)
    }

    private func select(_ point: CGPoint, frame: CGRect, allowToggleClear: Bool) {
        let dx = point.x - frame.midX, dy = point.y - frame.midY
        let radius = min(frame.width, frame.height) / 2
        let distance = hypot(dx, dy)
        // 点圆环中心空白区域可快速取消选中恢复全览
        if distance < radius * 0.68 {
            if allowToggleClear, focused != nil {
                clearSelection()
            }
            return
        }
        guard distance <= radius, total > 0 else { return }
        var angle = atan2(dy, dx) + .pi / 2
        if angle < 0 { angle += .pi * 2 }
        let weight = angle / (.pi * 2) * total
        var cumulative = 0.0
        for segment in validSegments {
            cumulative += segment.weight
            if weight <= cumulative { apply(segment.id, toggleIfSame: allowToggleClear); return }
        }
    }

    private func apply(_ id: String, toggleIfSame: Bool) {
        if focused == id {
            if toggleIfSame {
                clearSelection()
            }
            return
        }
        // 不在 UIKit 手势回调里包 withAnimation（开发规范 §11.6：避免驱动 Charts 内部 Mark 插值触发 SIGTRAP）
        inspectedID = id
        onSelect?(id)
    }

    private func clearSelection() {
        inspectedID = nil
        onSelect?(nil)
    }
}

// MARK: - 引导线标注层

/// 环形图引导线：扇区外缘 → 折点 → 水平段 → 末端「名称+占比」。
/// 默认 `outerLabelsOnly = true`：所有名称与占比统一放环外，保持 0.68 细环带纯净无字、深浅色退淡可读性一致；
/// 若关闭 `outerLabelsOnly`，则沿用旧自绘版策略将大扇区名称放入环带。
/// 末端标签按左右分列，列内按锚点 Y 排序防碰撞。
private struct DonutLeaderLabelCanvas: View {
    let segments: [HoloDonutSegment]
    let focused: String?
    let outerLabelsOnly: Bool
    let dimsUnfocused: Bool
    /// 绘图区（含扇形圆）在画布坐标系中的位置
    let plotFrame: CGRect
    let canvasSize: CGSize

    /// 环带内名称的最小角跨度（弧度，约 36°）：低于它环带里放不下名字，名字并入末端文本
    private static let inRingNameSpan: Double = 0.62
    /// 列内末端标签的目标行距（11pt 文本的可读下限）
    private static let rowSpacing: CGFloat = 14
    /// 引导线折点距绘图区边缘的水平距离（标签列位置）
    private static let columnInset: CGFloat = 10
    /// 水平段长度
    private static let tailLength: CGFloat = 4

    var body: some View {
        Canvas { context, size in
            let total = segments.reduce(0) { $0 + $1.weight }
            guard total > 0, plotFrame.width > 10, plotFrame.height > 10 else { return }
            let center = CGPoint(x: plotFrame.midX, y: plotFrame.midY)
            let radius = min(plotFrame.width, plotFrame.height) / 2
            let ringMid = radius * 0.84

            struct Item {
                let segment: HoloDonutSegment
                let mid: Double          // 中角，0=正上，顺时针
                let span: Double
                let anchor: CGPoint      // 扇区外缘锚点
                let side: Int            // +1 右列 / -1 左列
                let fraction: Double
                let nameFitsRing: Bool   // 名字整个落在环带内；长名硬塞会横穿环带，与引导线、行末占比叠成一团
                let outerLabelsOnly: Bool
                var nameInRing: Bool { !outerLabelsOnly && span >= DonutLeaderLabelCanvas.inRingNameSpan && nameFitsRing && !segment.name.isEmpty }
            }

            var items: [Item] = []
            var cumulative = 0.0
            for segment in segments where segment.weight > 0 {
                let span = segment.weight / total * .pi * 2
                let mid = cumulative + span / 2
                // 按选中加粗后的宽度测，选中/取消时名字不在环内外之间跳位
                let nameSize = (outerLabelsOnly || segment.name.isEmpty) ? .zero : context.resolve(
                    Text(segment.name).font(.system(size: 11, weight: .semibold))
                ).measure(in: CGSize(width: 400, height: 20))
                items.append(Item(
                    segment: segment,
                    mid: mid,
                    span: span,
                    anchor: CGPoint(x: center.x + sin(mid) * radius, y: center.y - cos(mid) * radius),
                    side: sin(mid) >= 0 ? 1 : -1,
                    fraction: segment.weight / total,
                    // 0.68 与 SectorMark innerRadius 对应
                    nameFitsRing: !outerLabelsOnly && Self.textFitsRing(nameSize, mid: mid, ringMid: ringMid,
                                                    inner: radius * 0.68, outer: radius),
                    outerLabelsOnly: outerLabelsOnly
                ))
                cumulative += span
            }
            guard !items.isEmpty else { return }

            let colorScheme = context.environment.colorScheme
            let dimmedLineOpacity: Double = colorScheme == .dark ? 0.34 : 0.24
            let dimmedTextOpacity: Double = colorScheme == .dark ? 0.68 : 0.55

            // 1) 环带内名称（仅 outerLabelsOnly == false 时启用）
            for item in items where item.nameInRing {
                let point = CGPoint(x: center.x + sin(item.mid) * ringMid, y: center.y - cos(item.mid) * ringMid)
                let isDimmed = dimsUnfocused && focused != nil && focused != item.segment.id
                let textColor: Color = Self.readableNameColor(on: item.segment.color, colorScheme: colorScheme)
                    .opacity(isDimmed ? (colorScheme == .dark ? 0.72 : 0.55) : (focused == item.segment.id ? 1 : 0.92))
                context.draw(
                    Text(item.segment.name)
                        .font(.system(size: 11, weight: focused == item.segment.id ? .semibold : .regular))
                        .foregroundColor(textColor),
                    at: point
                )
            }

            // 2) 引导线 + 末端标签，左右分列
            for side in [1, -1] {
                let column = items.filter { $0.side == side }.sorted { $0.anchor.y < $1.anchor.y }
                guard !column.isEmpty else { continue }
                let ys = Self.resolvedLabelYs(anchors: column.map { $0.anchor.y },
                                              spacing: Self.rowSpacing,
                                              top: 6, bottom: size.height - 6)
                // 标签列挂「圆的边缘」而非 plot 矩形边缘：圆径由高度限制、居中于 plot，
                // 矩形与圆之间的空白是标签区的一部分，按矩形算会把可用宽度低估 ~26pt
                let columnX = side == 1 ? center.x + radius + Self.columnInset : center.x - radius - Self.columnInset
                let tailX = columnX + CGFloat(side) * Self.tailLength
                let textPointX = columnX + CGFloat(side) * (Self.tailLength + 3)

                for (index, item) in column.enumerated() {
                    let y = ys[index]
                    let isFocused = focused == item.segment.id
                    let isDimmed = dimsUnfocused && focused != nil && !isFocused
                    let lineOpacity = isFocused ? 0.9 : (isDimmed ? dimmedLineOpacity : 0.45)
                    let lineColor = Color.holoToolTextSecondary.opacity(lineOpacity)

                    var path = Path()
                    path.move(to: item.anchor)
                    path.addLine(to: CGPoint(x: columnX, y: y))
                    path.addLine(to: CGPoint(x: tailX, y: y))
                    context.stroke(path, with: .color(lineColor), lineWidth: isFocused ? 1.2 : 0.9)

                    let percent = String(format: "%.1f%%", item.fraction * 100)
                    let weight: Font.Weight = isFocused ? .semibold : .regular
                    let textColor = (isFocused ? Color.holoToolText : Color.holoToolTextSecondary)
                        .opacity(isDimmed ? dimmedTextOpacity : 1)
                    // 小扇区末端「名字(11pt) + 占比(小一号)」；大扇区名字在环内，末端只标占比
                    var text: Text
                    if item.nameInRing {
                        text = Text(percent).font(.system(size: 11, weight: weight)).monospacedDigit()
                    } else {
                        text = Text(item.segment.name).font(.system(size: 11, weight: weight))
                            + Text(" \(percent)").font(.system(size: 9.5, weight: weight)).monospacedDigit()
                    }
                    let styled = text.foregroundColor(textColor)
                    // 侧栏宽度兜底：标签放不下时保名字（颜色对应关系的刚需）、弃占比；
                    // 纯名字也放不下则按宽截断加省略号，不再画出界压到环上（全名在图例行）。
                    // measure 须传有限宽度（无限宽下返回值异常，会让兜底被全部误触发）
                    let measured = context.resolve(styled)
                        .measure(in: CGSize(width: 400, height: 20)).width
                    let available = side == 1 ? size.width - textPointX - 2 : textPointX - 2
                    if measured > available && !item.nameInRing && !item.segment.name.isEmpty {
                        let nameFont = Font.system(size: 11, weight: weight)
                        let nameOnly = Text(item.segment.name).font(nameFont)
                        let nameOnlyWidth = context.resolve(nameOnly)
                            .measure(in: CGSize(width: 400, height: 20)).width
                        let nameText = nameOnlyWidth <= available
                            ? nameOnly
                            : Text(Self.ellipsized(item.segment.name, font: nameFont,
                                                   maxWidth: available, context: context)).font(nameFont)
                        context.draw(
                            nameText.foregroundColor(textColor),
                            at: CGPoint(x: textPointX, y: y),
                            anchor: side == 1 ? .leading : .trailing
                        )
                    } else {
                        context.draw(styled, at: CGPoint(x: textPointX, y: y),
                                     anchor: side == 1 ? .leading : .trailing)
                    }
                }
            }
        }
    }

    /// 列内防碰撞：先按锚点自然 Y 正向压行距，若溢出画布则按可用高度均布重排
    private static func resolvedLabelYs(anchors: [CGFloat], spacing: CGFloat, top: CGFloat, bottom: CGFloat) -> [CGFloat] {
        guard !anchors.isEmpty else { return [] }
        var ys: [CGFloat] = []
        for anchorY in anchors {
            let natural = min(max(anchorY, top), bottom)
            ys.append(ys.last.map { max(natural, $0 + spacing) } ?? natural)
        }
        if let last = ys.last, last > bottom, ys.count > 1 {
            // 行距下限 12pt：低于它 11pt 文本会互相压字，宁可首行让位整体上提
            let compressed = max(12, (bottom - top) / CGFloat(ys.count - 1))
            ys = ys.enumerated().map { index, _ in top + CGFloat(index) * compressed }
        }
        return ys
    }

    /// 以环带中线点为中心的名字文本框是否整个落在环带内：最远角不出外缘、最近点不进内圈（各留 1pt）。
    /// 按真实几何算——同一个名字在环顶/环底（环带横向）放得下，在左右两侧（环带竖向）可能放不下
    private static func textFitsRing(_ size: CGSize, mid: Double, ringMid: CGFloat, inner: CGFloat, outer: CGFloat) -> Bool {
        let px = abs(sin(mid)) * ringMid, py = abs(cos(mid)) * ringMid
        let halfWidth = size.width / 2, halfHeight = size.height / 2
        let farthest = hypot(px + halfWidth, py + halfHeight)
        let nearest = hypot(max(0, px - halfWidth), max(0, py - halfHeight))
        return farthest <= outer - 1 && nearest >= inner + 1
    }

    /// 名字超宽时逐字截断补「…」直到塞进 maxWidth；全名始终可从图例行读到
    private static func ellipsized(_ name: String, font: Font, maxWidth: CGFloat, context: GraphicsContext) -> String {
        var chars = Array(name)
        while chars.count > 1 {
            chars.removeLast()
            var candidate = String(chars)
            if candidate.hasSuffix("…") { candidate.removeLast() }
            candidate += "…"
            let width = context.resolve(Text(candidate).font(font))
                .measure(in: CGSize(width: 400, height: 20)).width
            if width <= maxWidth { return candidate }
        }
        return String(chars)
    }

    /// 扇区名称在彩色底上的可读色：按底色亮度取深/浅
    private static func readableNameColor(on background: Color, colorScheme: ColorScheme) -> Color {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        #if canImport(UIKit)
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let uiColor = UIColor(background).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #elseif canImport(AppKit)
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        var resolved = NSColor(background)
        appearance?.performAsCurrentDrawingAppearance {
            resolved = NSColor(background).usingColorSpace(.sRGB) ?? NSColor(background)
        }
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #endif
        let luminance = 0.299 * red + 0.587 * green + 0.114 * blue
        return luminance > 0.62 ? .black.opacity(0.78) : .white.opacity(0.95)
    }
}
