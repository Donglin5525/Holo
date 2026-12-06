//
//  FocusArtTide.swift
//  Holo
//
//  潮汐：水位随进度上涨（休息态回落），四层浪由远及近、由淡青灰渐变到深墨，
//  每层有一道浓淡起伏的浪线，白描水纹随浪漂，朱砂日轮从水里升起并拖碎金倒影，水底升起气泡。
//  铺满整屏：size 为「宽 334、高随画布」的设计空间。
//

import SwiftUI

extension FocusArtScene {

    func drawTide(_ ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        let t = time
        let waterFraction = isRest ? 0.62 - 0.52 * progress : 0.20 + 0.58 * progress
        let y0 = h * CGFloat(1 - waterFraction)

        func waveY(_ x: CGFloat, _ k: Int) -> CGFloat {
            let fk = Double(k)
            let xd = Double(x)
            let a = 8 * sin(xd * 0.021 + t * (0.9 + 0.3 * fk) + fk * 2)
            let b = 4 * sin(xd * 0.052 - t * 1.35 + fk)
            let c = 2 * sin(xd * 0.11 + t * 2.2 + fk * 3)
            return y0 + CGFloat(k) * 17 + CGFloat(a + b + c)
        }

        // 水面上方的薄雾
        let mist = CGRect(x: 0, y: y0 - 90, width: w, height: 100)
        ctx.fill(Path(mist), with: .linearGradient(
            Gradient(stops: [
                .init(color: FocusArtMath.rgb(0x78868E, 0), location: 0),
                .init(color: FocusArtMath.rgb(0x78868E, 0.10), location: 0.7),
                .init(color: FocusArtMath.rgb(0x78868E, 0), location: 1)
            ]),
            startPoint: CGPoint(x: 0, y: mist.minY), endPoint: CGPoint(x: 0, y: mist.maxY)
        ))

        // 朱砂日轮：先画，后面的浪会盖住它的下半——像日从水里升起
        let sun = CGPoint(x: w * 0.64, y: y0 - 26 + CGFloat(sin(t * 0.8)) * 4)
        if !isRest {
            ctx.stroke(FocusArtMath.circle(sun, 27 + CGFloat(1.6 * sin(t * 0.7))), with: .color(accent.opacity(0.22)), lineWidth: 1)
            ctx.fill(FocusArtMath.circle(sun, 16), with: .color(accent))
        }

        // 四层浪
        let tones: [(UInt32, Double)] = [(0x84929A, 0.22), (0x667680, 0.30), (0x4A5A66, 0.38), (0x303E4A, 0.46)]
        let step: CGFloat = detail >= 0.85 ? 4 : 7
        for k in 0..<4 {
            var line = Path()
            var x: CGFloat = 0
            while x <= w + step {
                let pt = CGPoint(x: x, y: waveY(x, k))
                if x == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                x += step
            }
            var fill = line
            fill.addLine(to: CGPoint(x: w + step, y: h))
            fill.addLine(to: CGPoint(x: 0, y: h))
            fill.closeSubpath()
            let (hex, alpha) = tones[k]
            ctx.fill(fill, with: .linearGradient(
                Gradient(colors: [FocusArtMath.rgb(hex, alpha), FocusArtMath.rgb(hex, min(0.62, alpha + 0.2))]),
                startPoint: CGPoint(x: 0, y: y0 + CGFloat(k) * 17 - 10), endPoint: CGPoint(x: 0, y: h)
            ))
            // 浪线：粗细随层起伏（毛笔的提按）
            ctx.stroke(line, with: .color(FocusArtMath.rgb(0x243240, 0.42 - 0.07 * Double(k))), lineWidth: 1.1 + 0.5 * CGFloat(sin(Double(k) * 2 + t * 0.3)))
            if k > 0 { drawWaterLines(&ctx, k: k, width: w, waveY: waveY) }
            if k < 2 { drawFoam(&ctx, k: k, width: w, waveY: waveY) }
        }

        // 日轮的碎金倒影
        if !isRest {
            for i in 0..<9 {
                let fi = CGFloat(i)
                let y = y0 + 40 + fi * 9
                let width = 30 - fi * 2.5 + CGFloat(sin(t * 3 + Double(i))) * 5
                let shift = CGFloat(sin(t * 2 + Double(i))) * 4
                var seg = Path()
                seg.move(to: CGPoint(x: sun.x - width / 2 + shift, y: y))
                seg.addLine(to: CGPoint(x: sun.x + width / 2 + shift, y: y))
                ctx.stroke(seg, with: .color(accent.opacity(0.46 - 0.045 * Double(i))), lineWidth: 1.5)
            }
        }
        drawBubbles(&ctx, width: w, height: h, y0: y0)
    }

    /// 白描水纹：几笔短曲线，随浪缓缓漂
    private func drawWaterLines(_ ctx: inout GraphicsContext, k: Int, width w: CGFloat, waveY: (CGFloat, Int) -> CGFloat) {
        let count = Int((7 * detail).rounded())
        var path = Path()
        for i in 0..<count {
            let raw = Double(i * 57 + k * 23) + time * Double(5 + 3 * k)
            let x = CGFloat(raw.truncatingRemainder(dividingBy: Double(w) + 60)) - 30
            let y = waveY(x, k) + 10 + CGFloat(i % 3) * 5
            path.move(to: CGPoint(x: x, y: y))
            path.addQuadCurve(to: CGPoint(x: x + 26, y: y), control: CGPoint(x: x + 12, y: y - 4))
            path.addQuadCurve(to: CGPoint(x: x + 42, y: y - 1), control: CGPoint(x: x + 34, y: y + 2))
        }
        ctx.stroke(path, with: .color(Color.white.opacity(0.30 - 0.04 * Double(k))), lineWidth: 0.9)
    }

    /// 浪尖飞沫
    private func drawFoam(_ ctx: inout GraphicsContext, k: Int, width w: CGFloat, waveY: (CGFloat, Int) -> CGFloat) {
        let count = Int((22 * detail).rounded())
        var path = Path()
        for i in 0..<count {
            let raw = Double(i * 41 + k * 17) + time * Double(12 + k * 4)
            let x = CGFloat(raw.truncatingRemainder(dividingBy: Double(w)))
            let y = waveY(x, k) - 1.2
            let r: CGFloat = 1.1 + 0.3 * CGFloat(i % 2)
            path.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        ctx.fill(path, with: .color(Color.white.opacity(k == 0 ? 0.45 : 0.28)))
    }

    /// 气泡自水底升起
    private func drawBubbles(_ ctx: inout GraphicsContext, width w: CGFloat, height h: CGFloat, y0: CGFloat) {
        let count = Int((14 * detail).rounded())
        for i in 0..<count {
            let life = Double(7 + i % 4)
            let age = (time + Double(i) * 1.7).truncatingRemainder(dividingBy: life)
            let u = age / life
            let bx = CGFloat((Double(i) * 53 + sin(age * 1.3 + Double(i)) * 10).truncatingRemainder(dividingBy: Double(w)))
            let by = h - CGFloat(u) * (h - y0 - 30)
            guard by > y0 + 36 else { continue }
            let r = 1.2 + CGFloat(i % 3)
            ctx.stroke(FocusArtMath.circle(CGPoint(x: bx, y: by), r), with: .color(Color.white.opacity(0.5 * (1 - u))), lineWidth: 1)
        }
    }
}
