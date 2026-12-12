//
//  FocusArtMoon.swift
//  Holo
//
//  月相：月影随进度由新月走向满月；月海与环形山、月晕与光环、眨眼的星、飘过的云、偶尔一颗流星。
//  休息态相反（渐亏）并换墨蓝月色。
//

import SwiftUI

extension FocusArtScene {

    func drawMoon(_ ctx: inout GraphicsContext) {
        let t = time
        let starCount = Int(Double(FocusArtData.stars.count) * detail)
        for star in FocusArtData.stars.prefix(starCount) {
            let a = 0.2 + 0.6 * (0.5 + 0.5 * sin(t * star.speed + star.phase))
            let c = FocusPalette.moonLit.opacity(a)
            ctx.fill(FocusArtMath.circle(CGPoint(x: star.x, y: star.y), star.size), with: .color(c))
            if star.isBig {
                var cross = Path()
                cross.move(to: CGPoint(x: star.x - 5, y: star.y)); cross.addLine(to: CGPoint(x: star.x + 5, y: star.y))
                cross.move(to: CGPoint(x: star.x, y: star.y - 5)); cross.addLine(to: CGPoint(x: star.x, y: star.y + 5))
                ctx.stroke(cross, with: .color(FocusPalette.moonLit.opacity(a * 0.5)), lineWidth: 0.6)
            }
        }

        let cx: CGFloat = 150
        let cy: CGFloat = 190 + CGFloat(sin(t * 0.45)) * 2
        let r: CGFloat = 74
        let center = CGPoint(x: cx, y: cy)
        let phase = FocusArtMath.clamp(isRest ? 1 - progress : progress)
        let lit = isRest ? FocusPalette.moonLitRest : FocusPalette.moonLit
        let breath = 0.5 + 0.5 * sin(t * 0.7)

        // 月晕：柔光 + 一圈极淡的光环
        ctx.fill(FocusArtMath.circle(center, r * 2.8), with: .radialGradient(
            Gradient(colors: [lit.opacity((0.05 + 0.17 * phase) * (0.78 + 0.22 * breath)), lit.opacity(0)]),
            center: center, startRadius: r * 0.8, endRadius: r * 2.8
        ))
        ctx.stroke(FocusArtMath.circle(center, r * 1.75), with: .color(lit.opacity(0.025 + 0.03 * phase)), lineWidth: 6)

        // 暗面（地球光）
        ctx.fill(FocusArtMath.circle(center, r), with: .radialGradient(
            Gradient(colors: [FocusArtMath.rgb(0x3A342C), FocusArtMath.rgb(0x2A2823)]),
            center: CGPoint(x: cx - 9, y: cy - 9), startRadius: 3, endRadius: r
        ))
        ctx.stroke(FocusArtMath.circle(center, r), with: .color(lit.opacity(0.12)), lineWidth: 1)

        // 亮面：渐变 + 月海 + 环形山
        let litPath = FocusArtGeometry.moonLitPath(center: center, radius: r, phase: phase, waning: isRest)
        var surface = ctx
        surface.clip(to: litPath)
        let rim: UInt32 = isRest ? 0x8D9DB3 : 0xCFC3A8
        let mid: UInt32 = isRest ? 0xB4C2D4 : 0xEADFC6
        let core: UInt32 = isRest ? 0xD6DFEA : 0xF6EEDA
        surface.fill(FocusArtMath.circle(center, r), with: .radialGradient(
            Gradient(stops: [
                .init(color: FocusArtMath.rgb(core), location: 0),
                .init(color: FocusArtMath.rgb(mid), location: 0.75),
                .init(color: FocusArtMath.rgb(rim), location: 1)
            ]),
            center: CGPoint(x: cx + 9, y: cy - 7), startRadius: 5, endRadius: r
        ))
        let maria: [(CGFloat, CGFloat, CGFloat, Double)] = [(-22, -14, 22, 0.17), (14, -27, 16, 0.15), (24, 7, 20, 0.14), (-7, 23, 18, 0.13), (-30, 18, 11, 0.12)]
        for (dx, dy, rr, a) in maria {
            let c = CGPoint(x: cx + dx, y: cy + dy)
            surface.fill(FocusArtMath.circle(c, rr), with: .radialGradient(
                Gradient(colors: [FocusArtMath.rgb(0x6E6048, a), FocusArtMath.rgb(0x6E6048, 0)]),
                center: c, startRadius: 0, endRadius: rr
            ))
        }
        let craters: [(CGFloat, CGFloat, CGFloat)] = [(-27, -36, 4.5), (31, -11, 3.6), (9, 31, 5.4), (-16, 2, 3.2), (36, 23, 2.7)]
        for (dx, dy, rr) in craters {
            let c = CGPoint(x: cx + dx, y: cy + dy)
            surface.stroke(FocusArtMath.circle(c, rr), with: .color(FocusArtMath.rgb(0x786850, 0.22)), lineWidth: 0.8)
            surface.fill(FocusArtMath.circle(CGPoint(x: c.x - rr * 0.25, y: c.y - rr * 0.25), rr * 0.6), with: .color(FocusArtMath.rgb(0xFFFAEB, 0.18)))
        }

        drawClouds(&ctx, cy: cy)
        drawMeteor(&ctx)
    }

    /// 云：由几团柔雾叠成，缓缓飘过月面
    private func drawClouds(_ ctx: inout GraphicsContext, cy: CGFloat) {
        let layers: [(Double, Double, CGFloat, CGFloat, Double)] = [(0, 6, cy - 6, 1, 0.24), (190, 9, cy + 44, 1.15, 0.18)]
        let blobs: [(CGFloat, CGFloat, CGFloat)] = [(-62, 9, 40), (-30, -16, 50), (7, 5, 56), (43, -12, 46), (79, 11, 36)]
        for (offset, speed, y, scale, alpha) in layers {
            let x0 = CGFloat((time * speed + offset).truncatingRemainder(dividingBy: 640)) - 170
            var c = ctx
            c.translateBy(x: x0, y: y)
            c.scaleBy(x: 1, y: 0.5)
            for (dx, dy, rr) in blobs {
                let p = CGPoint(x: dx * scale, y: dy * scale)
                c.fill(FocusArtMath.circle(p, rr * scale), with: .radialGradient(
                    Gradient(colors: [FocusArtMath.rgb(0x4A4238, alpha), FocusArtMath.rgb(0x4A4238, 0)]),
                    center: p, startRadius: 0, endRadius: rr * scale
                ))
            }
        }
    }

    /// 每 45 秒一颗流星
    private func drawMeteor(_ ctx: inout GraphicsContext) {
        let cycle = Int(time / 45)
        let local = time.truncatingRemainder(dividingBy: 45)
        guard local < 1.1 else { return }
        var g = FocusSeededGenerator(seed: UInt64(cycle &* 53 &+ 9))
        let sx = CGFloat.random(in: 20..<170, using: &g)
        let sy = CGFloat.random(in: 30..<130, using: &g)
        let q = CGFloat(local / 1.1)
        let head = CGPoint(x: sx + q * 130, y: sy + q * 60)
        let tail = CGPoint(x: head.x - 44, y: head.y - 20)
        var line = Path()
        line.move(to: tail)
        line.addLine(to: head)
        ctx.stroke(line, with: .linearGradient(
            Gradient(colors: [FocusPalette.moonLit.opacity(0), FocusPalette.moonLit.opacity(0.9 * Double(1 - q))]),
            startPoint: tail, endPoint: head
        ), lineWidth: 1.5)
    }
}
