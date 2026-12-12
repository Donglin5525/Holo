//
//  FocusArtIncense.swift
//  Holo
//
//  线香：青瓷香插、香身随时间变短、香灰积长折断、余烬明灭，一缕细烟从笔直渐渐失稳、卷曲、散去。
//

import SwiftUI

extension FocusArtScene {

    func drawIncense(_ ctx: inout GraphicsContext) {
        let cx: CGFloat = 150
        let baseY: CGFloat = 420
        let length: CGFloat = 250
        let remain = isRest ? progress : 1 - progress
        let tipY = baseY - length * CGFloat(remain)

        drawIncenseBowl(&ctx, cx: cx, baseY: baseY)

        // 香身
        var stick = Path()
        stick.move(to: CGPoint(x: cx, y: baseY - 3))
        stick.addLine(to: CGPoint(x: cx, y: tipY))
        let stickShading: GraphicsContext.Shading = isRest
            ? .color(blue.opacity(0.75))
            : .linearGradient(
                Gradient(colors: [FocusArtMath.rgb(0x6E5238), FocusArtMath.rgb(0x9A7650)]),
                startPoint: CGPoint(x: cx - 2, y: 0), endPoint: CGPoint(x: cx + 2, y: 0)
            )
        ctx.stroke(stick, with: stickShading, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))

        // 香灰：每 40 秒积到一寸，折断落下（休息态不烧，无灰）
        let period = 40.0
        let phase = isRest ? 0 : elapsed.truncatingRemainder(dividingBy: period) / period
        let ashLen = CGFloat(phase) * 28
        let bend = CGFloat(sin(phase * 3) * 2 + phase * 3.2)
        if !isRest {
            var ash = Path()
            ash.move(to: CGPoint(x: cx, y: tipY))
            ash.addQuadCurve(
                to: CGPoint(x: cx + bend, y: tipY - ashLen),
                control: CGPoint(x: cx + bend * 0.5, y: tipY - ashLen * 0.5)
            )
            ctx.stroke(ash, with: .color(FocusArtMath.rgb(0xB8AFA1)), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
            let since = elapsed.truncatingRemainder(dividingBy: period)
            if since < 1.5, elapsed > period {
                drawFallingAsh(&ctx, cx: cx, tipY: tipY, progress: since / 1.5)
            }
        }
        let ex = cx + bend
        let ey = tipY - ashLen

        drawEmber(&ctx, at: CGPoint(x: ex, y: ey))
        drawSmoke(&ctx, from: CGPoint(x: ex, y: ey))
    }

    private func drawIncenseBowl(_ ctx: inout GraphicsContext, cx: CGFloat, baseY: CGFloat) {
        var bowl = Path()
        bowl.move(to: CGPoint(x: cx - 42, y: baseY - 2))
        bowl.addQuadCurve(to: CGPoint(x: cx, y: baseY + 22), control: CGPoint(x: cx - 38, y: baseY + 20))
        bowl.addQuadCurve(to: CGPoint(x: cx + 42, y: baseY - 2), control: CGPoint(x: cx + 38, y: baseY + 20))
        bowl.closeSubpath()
        ctx.fill(bowl, with: .linearGradient(
            Gradient(colors: [FocusArtMath.rgb(0xCBD3CC), FocusArtMath.rgb(0xE8ECE6), FocusArtMath.rgb(0xB9C3BC)]),
            startPoint: CGPoint(x: cx - 42, y: 0), endPoint: CGPoint(x: cx + 42, y: 0)
        ))
        ctx.stroke(bowl, with: .color(FocusArtMath.rgb(0x333C37, 0.35)), lineWidth: 1)
        let rim = Path(ellipseIn: CGRect(x: cx - 42, y: baseY - 10, width: 84, height: 15))
        ctx.fill(rim, with: .color(FocusArtMath.rgb(0xDAD4C8)))
        ctx.stroke(rim, with: .color(FocusArtMath.rgb(0x333C37, 0.3)), lineWidth: 1)
        ctx.fill(Path(ellipseIn: CGRect(x: cx - 34, y: baseY - 8, width: 68, height: 9)), with: .color(FocusArtMath.rgb(0xC9C2B4)))
    }

    private func drawFallingAsh(_ ctx: inout GraphicsContext, cx: CGFloat, tipY: CGFloat, progress q: Double) {
        let qq = CGFloat(q)
        for i in 0..<4 {
            let fi = CGFloat(i)
            let x = cx - 5 + fi * 3.5 + CGFloat(sin(Double(i) * 3)) * 7 * qq
            let y = tipY - 28 + qq * qq * 95 + fi * 3
            ctx.fill(Path(CGRect(x: x, y: y, width: 2.4, height: 5)), with: .color(FocusArtMath.rgb(0x968E82, 0.7 * (1 - q))))
        }
    }

    private func drawEmber(_ ctx: inout GraphicsContext, at p: CGPoint) {
        let flicker = isRest
            ? 0.85 + 0.1 * sin(time * 1.5)
            : 0.8 + 0.2 * sin(time * 5.1) * sin(time * 1.7 + 1) + 0.06 * sin(time * 13)
        let glow = FocusArtMath.circle(p, 18)
        ctx.fill(glow, with: .radialGradient(
            Gradient(stops: [
                .init(color: accent.opacity(0.8 * flicker), location: 0),
                .init(color: accent.opacity(0.22 * flicker), location: 0.4),
                .init(color: accent.opacity(0), location: 1)
            ]),
            center: p, startRadius: 0, endRadius: 18
        ))
        ctx.fill(FocusArtMath.circle(p, 1.7), with: .color(FocusArtMath.rgb(0xFFD696, 0.95 * flicker)))
    }

    // MARK: 一缕烟

    private func drawSmoke(_ ctx: inout GraphicsContext, from origin: CGPoint) {
        let maxS: CGFloat = 230
        let step: CGFloat = detail >= 0.85 ? 3 : 5
        let calm = isRest ? 1.4 : 1.0
        let alphaScale = isRest ? 0.6 : 1.0
        smokeStrand(&ctx, origin: origin, phase: 0, widthScale: 1, alphaScale: alphaScale, maxS: maxS, step: step, calm: calm)
        smokeStrand(&ctx, origin: origin, phase: 0.9, widthScale: 0.55, alphaScale: 0.28 * alphaScale, maxS: maxS, step: step, calm: calm)
    }

    private func smokeStrand(
        _ ctx: inout GraphicsContext, origin: CGPoint, phase: Double,
        widthScale: CGFloat, alphaScale: Double, maxS: CGFloat, step: CGFloat, calm: Double
    ) {
        var path = Path()
        var s: CGFloat = 0
        let t = time
        while s <= maxS {
            let sd = Double(s)
            let lam = FocusArtMath.smooth(45, 175, sd)
            let amp = 1.2 + 52 * pow(lam, 1.5)
            let a1 = sd * 0.031 - t * 1.05 / calm + phase
            let a2 = sd * 0.069 - t * 1.8 / calm + 1.3 + phase
            let a3 = sd * 0.14 - t * 2.6 / calm + 0.4 + phase
            let swing = 0.62 * sin(a1) + 0.3 * sin(a2) + 0.2 * lam * sin(a3)
            let drift = lam * lam * 26 * sin(t * 0.12 + 0.5)
            let early = 1.0 * sin(sd * 0.05 - t * 2) * (1 - lam)
            let x = origin.x + CGFloat(amp * swing + drift + early)
            let y = origin.y - 6 - s * CGFloat(1 + 0.1 * lam * sin(a2 * 0.7))
            let pt = CGPoint(x: x, y: y)
            if s == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            s += step
        }
        // 沿高度渐隐：起笔处从无到有，往上慢慢散尽
        func alpha(_ s: Double) -> Double {
            min(1, s / 10) * pow(1 - FocusArtMath.smooth(80, Double(maxS), s), 1.25)
        }
        let marks: [Double] = [0, 10, 40, 80, 120, 160, 200, Double(maxS)]
        let ink = self.ink
        func shading(_ k: Double) -> GraphicsContext.Shading {
            .linearGradient(
                Gradient(stops: marks.map { .init(color: ink.opacity(alpha($0) * k * alphaScale), location: CGFloat($0) / maxS) }),
                startPoint: CGPoint(x: origin.x, y: origin.y - 6),
                endPoint: CGPoint(x: origin.x, y: origin.y - 6 - maxS)
            )
        }
        let passes: [(CGFloat, Double)] = [(6, 0.05), (2.6, 0.10), (1.1, 0.62)]
        for (width, k) in passes {
            ctx.stroke(path, with: shading(k), style: StrokeStyle(lineWidth: width * widthScale, lineCap: .round, lineJoin: .round))
        }
    }
}
