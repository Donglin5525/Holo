//
//  FocusArtRing.swift
//  Holo
//
//  年轮：一分钟长一圈（25 分钟 25 圈）；当前这圈由一枚朱砂小点沿圆周画出，60 秒绕一周，是一根看得见的秒针。
//  木质底色中心浅外缘深，三道裂纹，虚线圈标出最终大小。休息态：整段木头已长成，墨蓝小点在外圈走完休息。
//

import SwiftUI

extension FocusArtScene {

    func drawRing(_ ctx: inout GraphicsContext) {
        let center = CGPoint(x: 150, y: 190)
        let rMax: CGFloat = 120
        let total = totalMinutes
        let minutes = isRest ? Double(total) : elapsed / 60
        let done = min(Int(minutes.rounded(.down)), total)
        let fraction = isRest ? progress : minutes - Double(done)
        let grown = isRest ? rMax : CGFloat(min(done + 1, total)) / CGFloat(total) * rMax

        // 终点轮廓（虚线）：告诉用户最后会长到多大
        ctx.stroke(
            FocusArtMath.circle(center, rMax + 4), with: .color(ink.opacity(0.22)),
            style: StrokeStyle(lineWidth: 1, dash: [2, 5])
        )

        var body = ctx
        let breathe = 1 + 0.004 * CGFloat(sin(time * 0.8))
        body.translateBy(x: center.x, y: center.y)
        body.scaleBy(x: breathe, y: breathe)
        body.translateBy(x: -center.x, y: -center.y)

        // 木质底色：中心浅、外缘深
        let outline = FocusArtGeometry.wobblyPath(center: center, radius: grown, seed: done, amplitude: 1.6 + grown * 0.012)
        body.fill(outline, with: .radialGradient(
            Gradient(colors: [FocusArtMath.rgb(0xF3E6CB), FocusArtMath.rgb(0xE2CCA2)]),
            center: center, startRadius: 2, endRadius: max(grown, 10)
        ))
        // 裂纹
        let cracks: [(Double, CGFloat)] = [(0.6, 0.25), (2.7, 0.2), (4.4, 0.18)]
        for (angle, depth) in cracks {
            var crack = Path()
            crack.move(to: CGPoint(x: center.x + grown * CGFloat(cos(angle)), y: center.y + grown * CGFloat(sin(angle))))
            let inner = grown * (1 - depth * 1.2)
            crack.addLine(to: CGPoint(x: center.x + inner * CGFloat(cos(angle + 0.05)), y: center.y + inner * CGFloat(sin(angle + 0.05))))
            body.stroke(crack, with: .color(FocusArtMath.rgb(0x5A4026, 0.38)), lineWidth: 0.9)
        }
        // 年轮线：每分钟一圈；新圈出现时淡入
        let grainStep = detail >= 0.85 ? 1 : 2
        for i in stride(from: 0, to: min(done, total), by: 1) {
            if grainStep == 2, i % 2 == 1, i != done - 1 { continue }
            let r = CGFloat(i + 1) / CGFloat(total) * rMax
            let fade = isRest ? 1 : FocusArtMath.clamp((minutes - Double(i + 1)) * 3)
            let path = FocusArtGeometry.wobblyPath(center: center, radius: r, seed: i, amplitude: 1.6 + r * 0.012)
            let heavy = i % 5 == 4
            body.stroke(
                path,
                with: .color(FocusArtMath.rgb(0x70502E, (0.2 + (i % 3 == 0 ? 0.28 : 0)) * fade)),
                lineWidth: heavy ? 1.8 : 1.1
            )
        }
        body.fill(FocusArtMath.circle(center, 2.6), with: .color(FocusArtMath.rgb(0x5A4026, 0.75)))

        // 秒针
        if isRest {
            let r = rMax + 10
            let track = FocusArtGeometry.wobblyPath(center: center, radius: r, seed: 777, amplitude: 1.5)
            body.stroke(track, with: .color(blue.opacity(0.18)), lineWidth: 1)
            drawSecondHand(&body, path: track, fraction: fraction, color: blue, lineWidth: 2)
        } else if done < total {
            let r = CGFloat(done + 1) / CGFloat(total) * rMax
            let path = FocusArtGeometry.wobblyPath(center: center, radius: r, seed: done, amplitude: 1.6 + r * 0.012)
            drawSecondHand(&body, path: path, fraction: fraction, color: accent, lineWidth: 2.4)
        }
    }

    private func drawSecondHand(_ ctx: inout GraphicsContext, path: Path, fraction: Double, color: Color, lineWidth: CGFloat) {
        let f = CGFloat(FocusArtMath.clamp(fraction, 0.002, 1))
        let arc = path.trimmedPath(from: 0, to: f)
        ctx.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        guard let head = arc.currentPoint else { return }
        ctx.fill(FocusArtMath.circle(head, 16), with: .radialGradient(
            Gradient(colors: [color.opacity(0.55), color.opacity(0)]), center: head, startRadius: 0, endRadius: 16
        ))
        ctx.fill(FocusArtMath.circle(head, 3.4), with: .color(color))
    }
}
