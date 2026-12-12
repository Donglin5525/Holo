//
//  FocusArtInk.swift
//  Holo
//
//  墨晕：一团墨在水里洇开。层层半透明叠墨（外淡内浓）、外缘羽化、墨心浓淡渐变、
//  里面流动的留白水痕与墨粒、边缘沿纸纤维爬出的细须；每 6 秒一滴墨落入，漾开涟漪。
//  休息态墨团由大变小并换墨蓝。
//

import SwiftUI

extension FocusArtScene {

    func drawInk(_ ctx: inout GraphicsContext) {
        let center = CGPoint(x: 150, y: 190)
        let t = time
        let radius: CGFloat = isRest ? 130 - 104 * CGFloat(progress) : 26 + 104 * CGFloat(progress)
        let amp = radius * 0.07 + 2
        let tone = isRest ? blue : ink
        let segments = detail >= 0.85 ? 96 : 56

        // 一、外缘羽化：由外向内数圈极淡描边，让墨边像被水吃进纸里
        let outerEdge = FocusBlobEdge(seed: 11)
        let featherLayers = detail >= 0.85 ? 7 : 4
        for i in 0..<featherLayers {
            let path = outerEdge.path(center: center, base: radius * (1 + 0.028 * CGFloat(featherLayers - i)), amplitude: amp, time: t, speed: 0.35, segments: segments)
            ctx.stroke(path, with: .color(tone.opacity(0.012 + 0.006 * Double(i))), lineWidth: 5 - CGFloat(i) * 0.5)
        }

        // 二、层层叠墨：外淡内浓，每层边缘各有各的起伏
        let layers = Int((15 * detail).rounded())
        for i in 0..<layers {
            let k = 1 - CGFloat(i) * (0.84 / CGFloat(layers))
            let edge = FocusBlobEdge(seed: 11 + i)
            let path = edge.path(center: center, base: radius * k, amplitude: amp * (1 - CGFloat(i) * 0.04), time: t, speed: 0.3 + Double(i) * 0.03, segments: segments)
            let alpha = (0.03 + 0.02 * Double(i)) * (15 / Double(layers)) * (isRest ? 0.7 : 1)
            ctx.fill(path, with: .color(tone.opacity(alpha)))
        }

        // 三、四、五：裁进外层墨团的内部质感
        var inner = ctx
        inner.clip(to: outerEdge.path(center: center, base: radius * 0.92, amplitude: amp, time: t, speed: 0.35, segments: segments))
        let coreAlpha = isRest ? 0.32 : 0.55
        inner.fill(FocusArtMath.circle(center, radius), with: .radialGradient(
            Gradient(stops: [
                .init(color: tone.opacity(coreAlpha), location: 0),
                .init(color: tone.opacity(coreAlpha * 0.33), location: 0.55),
                .init(color: tone.opacity(0), location: 1)
            ]),
            center: CGPoint(x: center.x - radius * 0.12, y: center.y - radius * 0.1), startRadius: radius * 0.05, endRadius: radius
        ))
        // 流动的留白水痕
        let paper = Color.holoToolBackground
        for j in 0..<5 {
            let rr = radius * (0.3 + CGFloat(j) * 0.13)
            let start = t * 0.07 * (j % 2 == 0 ? -1 : 1) + Double(j) * 1.7
            var arc = Path()
            arc.addArc(center: center, radius: rr, startAngle: .radians(start), endAngle: .radians(start + 1.0 + 0.25 * Double(j)), clockwise: false)
            inner.stroke(arc, with: .color(paper.opacity(0.07 + 0.02 * Double(j))), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
        // 沉淀的墨粒：分三档合成一个路径，少画几次
        let speckCount = Int(Double(FocusArtData.specks.count) * detail)
        var buckets = [Path(), Path(), Path()]
        for (i, s) in FocusArtData.specks.prefix(speckCount).enumerated() {
            let a = s.angle + t * 0.01
            let rr = Double(radius) * 0.97 * s.radiusFraction
            let p = CGPoint(x: center.x + CGFloat(rr * cos(a)), y: center.y + CGFloat(rr * sin(a)))
            buckets[i % 3].addEllipse(in: CGRect(x: p.x - s.size, y: p.y - s.size, width: s.size * 2, height: s.size * 2))
        }
        for (i, path) in buckets.enumerated() {
            inner.fill(path, with: .color(tone.opacity(0.05 + 0.04 * Double(i))))
        }

        drawTendrils(&ctx, center: center, radius: radius, amp: amp, edge: outerEdge, tone: tone)

        if !isRest {
            ctx.fill(FocusArtMath.circle(CGPoint(x: center.x + radius * 0.18, y: center.y - radius * 0.12), 2.4), with: .color(accent))
        }
        drawDrop(&ctx, center: center, radius: radius, tone: tone)
    }

    /// 边缘细须：沿纸纤维爬出，带分叉，缓缓伸缩
    private func drawTendrils(_ ctx: inout GraphicsContext, center: CGPoint, radius: CGFloat, amp: CGFloat, edge: FocusBlobEdge, tone: Color) {
        let count = Int((20 * detail).rounded())
        let reach = min(1, radius / 70)
        for j in 0..<count {
            let fj = Double(j)
            let a = fj / Double(count) * 2 * .pi + sin(time * 0.2 + fj) * 0.05
            let e = edge.radius(at: a, base: radius, amplitude: amp, time: time, speed: 0.35)
            let len = (6 + 18 * (0.5 + 0.5 * sin(time * 0.42 + fj * 1.9))) * reach
            let bend = sin(fj * 2.3 + time * 0.3) * 0.3
            func point(_ r: CGFloat, _ ang: Double) -> CGPoint {
                CGPoint(x: center.x + r * CGFloat(cos(ang)), y: center.y + r * CGFloat(sin(ang)))
            }
            let start = point(e - 3, a)
            let mid = point(e + len * 0.5, a + bend * 0.3)
            let end = point(e + len, a + bend)
            var path = Path()
            path.move(to: start)
            path.addQuadCurve(to: end, control: mid)
            ctx.stroke(path, with: .color(tone.opacity(0.10)), lineWidth: 0.7)
            if len > 15 {
                let ba = a + bend * 0.3 + (j % 2 == 0 ? 0.55 : -0.55)
                var branch = Path()
                branch.move(to: mid)
                branch.addLine(to: CGPoint(x: mid.x + len * 0.38 * CGFloat(cos(ba)), y: mid.y + len * 0.38 * CGFloat(sin(ba))))
                ctx.stroke(branch, with: .color(tone.opacity(0.07)), lineWidth: 0.6)
            }
        }
    }

    /// 时间刻度：每 6 秒一滴墨落入，漾开两圈涟漪
    private func drawDrop(_ ctx: inout GraphicsContext, center: CGPoint, radius: CGFloat, tone: Color) {
        let local = elapsed.truncatingRemainder(dividingBy: 6)
        if local < 0.45 {
            let q = CGFloat(local / 0.45)
            let y = center.y - radius - 90 + q * q * 90
            ctx.fill(Path(ellipseIn: CGRect(x: center.x - 3, y: y - 4.6, width: 6, height: 9.2)), with: .color(tone.opacity(0.85)))
        } else if local < 3.4 {
            let q = (local - 0.45) / 2.95
            for k in 0..<2 {
                let qq = FocusArtMath.clamp(q - Double(k) * 0.16)
                guard qq > 0 else { continue }
                let edge = FocusBlobEdge(seed: 99)
                let path = edge.path(center: center, base: radius * 0.3 + CGFloat(qq) * radius * 0.95, amplitude: 2, time: time, speed: 0.8, segments: 64)
                ctx.stroke(path, with: .color(tone.opacity(0.30 * (1 - qq) * (k == 0 ? 1 : 0.6))), lineWidth: 1.3)
            }
        }
    }
}
