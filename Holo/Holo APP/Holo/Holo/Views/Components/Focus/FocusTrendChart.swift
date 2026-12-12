//
//  FocusTrendChart.swift
//  Holo
//
//  专注走势图（本模块自己的创新，其余版式对齐 Holo 图表规范）：
//  - 沿用细线刻度、右侧标尺、点柱看当天、选中柱子朱砂橙
//  - 每根柱子由一次次专注「一块一块」堆成：一块 = 一次，能数出当天专注了几次
//  - 深浅区分习惯 / 任务 / 未关联；「放下」是空心虚线块，留一个安静的缺口
//  - 一条虚线日目标；次数模式下每块等高
//  - 年视图（每柱一个月）按类型合并，不逐块拆分
//

import SwiftUI

struct FocusTrendChart: View {
    let bars: [FocusBar]
    let period: FocusPeriod
    let byCount: Bool
    let goalMinutes: Int
    let goalCount: Int
    @Binding var selected: Int?

    private let axisWidth: CGFloat = 34
    private let bottomPad: CGFloat = 20
    private let topPad: CGFloat = 10

    private struct Block: Identifiable {
        let id = UUID()
        var kind: FocusBindingKind
        var value: Double
        var completed: Bool
    }

    var body: some View {
        GeometryReader { geo in
            let plotW = geo.size.width - axisWidth
            let plotH = geo.size.height - bottomPad - topPad
            let barW = plotW / CGFloat(max(bars.count, 1))
            let stacks = bars.map(blocks(for:))
            let totals = stacks.map { $0.reduce(0) { $0 + $1.value } }
            let goal: Double? = period == .year ? nil : Double(byCount ? goalCount : goalMinutes)
            let maxV = niceMax(max(totals.max() ?? 0, goal ?? 0, 1))

            Canvas { ctx, _ in
                drawAxes(&ctx, plotW: plotW, plotH: plotH, maxV: maxV, width: geo.size.width)
                if let goal { drawGoal(&ctx, plotW: plotW, plotH: plotH, maxV: maxV, goal: goal) }
                for (i, bar) in bars.enumerated() {
                    drawBar(&ctx, index: i, bar: bar, blocks: stacks[i], barW: barW, plotH: plotH, maxV: maxV)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture().onEnded { value in
                    guard value.location.x <= plotW else { return }
                    let i = Int(value.location.x / barW)
                    guard bars.indices.contains(i) else { return }
                    selected = selected == i ? nil : i
                }
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "专注走势图"))
    }

    // MARK: 数据

    private func blocks(for bar: FocusBar) -> [Block] {
        if period == .year {
            var sum: [FocusBindingKind: Double] = [:]
            for s in bar.completedSessions {
                sum[s.binding.isBound ? s.binding.kind : .none, default: 0] += byCount ? 1 : Double(s.countedMinutes)
            }
            return [FocusBindingKind.habit, .task, .none].compactMap { k in sum[k].map { Block(kind: k, value: $0, completed: true) } }
        }
        let value: (FocusSessionSnapshot) -> Double = { byCount ? 1 : Double($0.plannedSeconds / 60) }
        let done = bar.completedSessions.map { Block(kind: $0.binding.isBound ? $0.binding.kind : .none, value: value($0), completed: true) }
        let gave = bar.sessions.filter { !$0.completed }.map { Block(kind: $0.binding.isBound ? $0.binding.kind : .none, value: value($0), completed: false) }
        return done + gave
    }

    private func niceMax(_ v: Double) -> Double {
        let steps: [Double] = byCount ? [4, 8, 12, 20, 40, 80, 160, 320, 640] : [30, 60, 120, 180, 240, 300, 480, 900, 1800, 3600, 7200]
        return steps.first { $0 >= v } ?? v
    }

    private func opacity(_ kind: FocusBindingKind) -> Double {
        switch kind {
        case .habit: return 0.86
        case .task: return 0.5
        case .none: return 0.22
        }
    }

    // MARK: 绘制

    private func drawAxes(_ ctx: inout GraphicsContext, plotW: CGFloat, plotH: CGFloat, maxV: Double, width: CGFloat) {
        for k in [0.0, 0.5, 1.0] {
            let y = topPad + plotH * (1 - k)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: plotW, y: y))
            ctx.stroke(line, with: .color(Color.holoToolText.opacity(k == 0 ? 0.22 : 0.08)), lineWidth: 0.7)
            ctx.draw(Text(axisLabel(maxV * k)).font(.system(size: 9)).foregroundColor(Color.holoToolTextSecondary),
                     at: CGPoint(x: width, y: y), anchor: .trailing)
        }
    }

    private func axisLabel(_ v: Double) -> String {
        if byCount { return "\(Int(v))" }
        if v == 0 { return "0" }
        return v >= 60 ? "\(Int(v / 60))\(String(localized: "时"))" : "\(Int(v))\(String(localized: "分"))"
    }

    private func drawGoal(_ ctx: inout GraphicsContext, plotW: CGFloat, plotH: CGFloat, maxV: Double, goal: Double) {
        let y = topPad + plotH * (1 - goal / maxV)
        var line = Path()
        line.move(to: CGPoint(x: 0, y: y))
        line.addLine(to: CGPoint(x: plotW, y: y))
        ctx.stroke(line, with: .color(Color.holoToolText.opacity(0.38)), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
        let text = byCount ? String(localized: "日目标 \(goalCount) 次") : String(localized: "日目标 \(goalMinutes) 分")
        ctx.draw(Text(text).font(.system(size: 8.5)).foregroundColor(Color.holoToolTextSecondary), at: CGPoint(x: 0, y: y - 3), anchor: .bottomLeading)
    }

    private func drawBar(_ ctx: inout GraphicsContext, index i: Int, bar: FocusBar, blocks: [Block], barW: CGFloat, plotH: CGFloat, maxV: Double) {
        let cx = (CGFloat(i) + 0.5) * barW
        let w = max(3, min(barW * 0.66, 26))
        let isSelected = selected == i
        let tint = isSelected ? Color.holoPrimary : Color.holoToolText
        var cursor: Double = 0
        for b in blocks where b.value > 0 {
            let h = plotH * CGFloat(b.value / maxV)
            let y0 = topPad + plotH - plotH * CGFloat(cursor / maxV) - h
            let gap: CGFloat = h > 4 ? 1 : 0
            cursor += b.value
            let rect = CGRect(x: cx - w / 2, y: y0 + gap / 2, width: w, height: max(1, h - gap))
            let op = opacity(b.kind) * (bar.isFuture ? 0.3 : 1)
            if b.completed {
                ctx.fill(Path(roundedRect: rect, cornerRadius: min(2, h / 2)), with: .color(tint.opacity(op)))
            } else {
                ctx.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 1.5),
                           with: .color(tint.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            }
        }
        if blocks.isEmpty, !bar.isFuture {
            ctx.fill(Path(ellipseIn: CGRect(x: cx - 1.2, y: topPad + plotH - 2.2, width: 2.4, height: 2.4)), with: .color(Color.holoToolText.opacity(0.3)))
        }
        if let tick = tickLabel(i, bar) {
            ctx.draw(
                Text(tick).font(.system(size: 9, weight: bar.isCurrent ? .bold : .regular))
                    .foregroundColor(bar.isCurrent ? Color.holoToolText : Color.holoToolTextSecondary),
                at: CGPoint(x: i == 0 && period == .month ? 0 : cx, y: topPad + plotH + 12),
                anchor: i == 0 && period == .month ? .leading : .center
            )
        }
    }

    private func tickLabel(_ i: Int, _ bar: FocusBar) -> String? {
        let cal = Calendar.current
        switch period {
        case .week:
            return ["日", "一", "二", "三", "四", "五", "六"][cal.component(.weekday, from: bar.start) - 1]
        case .month:
            let d = cal.component(.day, from: bar.start)
            return (i == 0 || d % 9 == 0) ? "\(cal.component(.month, from: bar.start))/\(d)" : nil
        case .year:
            return "\(cal.component(.month, from: bar.start))"
        }
    }
}

// MARK: - 一天里的时段（点阵：点越大专注越多，沿用年鉴点阵语言）

struct FocusHourDots: View {
    let hourMinutes: [Int]
    let bestHour: Int?

    var body: some View {
        Canvas { ctx, size in
            let maxV = Double(max(hourMinutes.max() ?? 1, 1))
            let step = (size.width - 10) / 24
            var base = Path()
            base.move(to: CGPoint(x: 0, y: 40))
            base.addLine(to: CGPoint(x: size.width - 10, y: 40))
            ctx.stroke(base, with: .color(Color.holoToolText.opacity(0.12)), lineWidth: 0.7)
            for h in 0..<24 {
                let v = Double(hourMinutes[h])
                let r = v > 0 ? 2.4 + 8 * (v / maxV).squareRoot() : 1.3
                let alpha = v > 0 ? (h == bestHour ? 0.9 : 0.4) : 0.2
                ctx.fill(Path(ellipseIn: CGRect(x: CGFloat(h) * step + step / 2 - r, y: 26 - r, width: 2 * r, height: 2 * r)),
                         with: .color(Color.holoToolText.opacity(alpha)))
            }
            for h in [0, 6, 12, 18, 24] {
                ctx.draw(Text("\(h)").font(.system(size: 9)).foregroundColor(Color.holoToolTextSecondary),
                         at: CGPoint(x: CGFloat(h) * step, y: 54), anchor: h == 0 ? .leading : (h == 24 ? .trailing : .center))
            }
        }
        .accessibilityHidden(true)
    }
}
