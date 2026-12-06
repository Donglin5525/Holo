//
//  FocusArtMath.swift
//  Holo
//
//  专注意向绘制共用的小工具：平滑步进、圆路径、固定色、墨团边缘相位、星点数据。
//

import SwiftUI

enum FocusArtMath {
    static func clamp(_ x: Double, _ lo: Double = 0, _ hi: Double = 1) -> Double { min(max(x, lo), hi) }

    /// smoothstep：a 以下为 0，b 以上为 1，之间平滑过渡
    static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = clamp((x - a) / (b - a))
        return t * t * (3 - 2 * t)
    }

    static func circle(_ center: CGPoint, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
    }

    /// 0xRRGGBB 固定色（画里的瓷、木、月色等不随深浅色翻转）
    static func rgb(_ hex: UInt32, _ alpha: Double = 1) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }

    /// 给定种子的一组稳定相位（同一层墨每次画出同一个形状）
    static func phases(seed: Int) -> (Double, Double, Double) {
        var g = FocusSeededGenerator(seed: UInt64(truncatingIfNeeded: seed &* 7919 &+ 17))
        return (Double.random(in: 0..<6, using: &g), Double.random(in: 0..<6, using: &g), Double.random(in: 0..<6, using: &g))
    }
}

/// 墨团一层边缘的起伏（三个谐波叠加，随时间缓缓蠕动）
struct FocusBlobEdge {
    let p1: Double, p2: Double, p3: Double

    init(seed: Int) { (p1, p2, p3) = FocusArtMath.phases(seed: seed) }

    func radius(at angle: Double, base: CGFloat, amplitude: CGFloat, time: Double, speed: Double) -> CGFloat {
        let w = sin(angle * 3 + p1 + time * speed) * 0.5
            + sin(angle * 5 + p2 - time * speed * 1.3) * 0.3
            + sin(angle * 9 + p3 + time * speed * 0.7) * 0.2
        return base + amplitude * CGFloat(w)
    }

    func path(center: CGPoint, base: CGFloat, amplitude: CGFloat, time: Double, speed: Double, segments: Int) -> Path {
        var path = Path()
        for i in 0...segments {
            let a = Double(i) / Double(segments) * 2 * .pi
            let r = radius(at: a, base: base, amplitude: amplitude, time: time, speed: speed)
            let pt = CGPoint(x: center.x + r * CGFloat(cos(a)), y: center.y + r * CGFloat(sin(a)))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}

/// 固定的随机点（星、墨粒），按种子生成一次
enum FocusArtData {
    struct Star {
        let x: CGFloat, y: CGFloat, size: CGFloat, phase: Double, speed: Double, isBig: Bool
    }

    struct Speck {
        let angle: Double, radiusFraction: Double, size: CGFloat, alpha: Double
    }

    static let stars: [Star] = {
        var g = FocusSeededGenerator(seed: 7)
        return (0..<80).map { _ in
            Star(
                x: CGFloat.random(in: 0..<300, using: &g),
                y: CGFloat.random(in: 0..<420, using: &g),
                size: CGFloat.random(in: 0.35..<1.65, using: &g),
                phase: Double.random(in: 0..<6.28, using: &g),
                speed: Double.random(in: 0.5..<2.5, using: &g),
                isBig: Double.random(in: 0..<1, using: &g) < 0.07
            )
        }
    }()

    static let specks: [Speck] = {
        var g = FocusSeededGenerator(seed: 5)
        return (0..<280).map { _ in
            Speck(
                angle: Double.random(in: 0..<6.283, using: &g),
                radiusFraction: pow(Double.random(in: 0..<1, using: &g), 0.55),
                size: CGFloat.random(in: 0.4..<1.5, using: &g),
                alpha: Double.random(in: 0.05..<0.17, using: &g)
            )
        }
    }()
}
