//
//  FocusThemeArt.swift
//  Holo
//
//  专注意向的绘制：线香 / 月相 / 墨晕 / 潮汐 / 年轮。
//  非潮汐的意向画在 300×480 的设计空间里再整体缩放（潮汐例外：按画布宽度铺满整屏），
//  专注中、开始页缩略图、预览共用同一份绘制，保证「预览所见即专注中所得」。
//  各款的具体绘制在 FocusArt*.swift；帧率与电量调度见 FocusMotion.swift / FocusPowerGovernor.swift。
//  原型：docs/design/2026-12-06-专注意向动效-原型.html
//

import SwiftUI

// MARK: - 固定色（夜纸与月色不随深浅色翻转：月相页本身就是夜景）

enum FocusPalette {
    static let night = Color(red: 0x26 / 255, green: 0x21 / 255, blue: 0x1C / 255)
    static let nightDeep = Color(red: 0x1B / 255, green: 0x18 / 255, blue: 0x15 / 255)
    static let moonLit = Color(red: 0xF2 / 255, green: 0xE8 / 255, blue: 0xD2 / 255)
    static let moonLitRest = Color(red: 0xA9 / 255, green: 0xB8 / 255, blue: 0xCC / 255)
}

extension FocusTheme {
    /// 专注页是否使用夜景（月相）
    var usesNightPage: Bool { self == .moon }
}

// MARK: - 几何工具

enum FocusArtGeometry {

    /// 月相受光区域（p：0 新月 → 1 满月；waning 为渐亏，左右镜像）
    static func moonLitPath(center: CGPoint, radius r: CGFloat, phase p: Double, waning: Bool) -> Path {
        var path = Path()
        guard p > 0.001 else { return path }
        if p >= 0.999 {
            path.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
            return path
        }
        let rx = r * CGFloat(abs(1 - 2 * p))
        let bulgeLeft = p >= 0.5
        // 按参数角直接采样，避免 SwiftUI addArc 的 clockwise 在翻转坐标系下的歧义
        let step = 3.0
        var angle = -90.0
        path.move(to: CGPoint(x: center.x, y: center.y - r))
        // 右半圆：上 → 下
        while angle <= 90 {
            let rad = angle * .pi / 180
            path.addLine(to: CGPoint(x: center.x + r * CGFloat(cos(rad)), y: center.y + r * CGFloat(sin(rad))))
            angle += step
        }
        // 晨昏线：下 → 上（新月侧经右、盈凸侧经左）
        angle = 90
        while angle >= -90 {
            let rad = angle * .pi / 180
            let dx = rx * CGFloat(cos(rad))
            path.addLine(to: CGPoint(x: center.x + (bulgeLeft ? -dx : dx), y: center.y + r * CGFloat(sin(rad))))
            angle -= step
        }
        path.closeSubpath()
        if waning {
            let mirror = CGAffineTransform(translationX: 2 * center.x, y: 0).scaledBy(x: -1, y: 1)
            return path.applying(mirror)
        }
        return path
    }

    /// 带手作感的不规则闭合曲线（年轮、墨晕边缘）
    static func wobblyPath(center: CGPoint, radius r: CGFloat, seed: Int, amplitude a: CGFloat) -> Path {
        var g = FocusSeededGenerator(seed: UInt64(truncatingIfNeeded: seed &* 7919 &+ 17))
        let p1 = Double.random(in: 0..<6, using: &g)
        let p2 = Double.random(in: 0..<6, using: &g)
        let p3 = Double.random(in: 0..<6, using: &g)
        var path = Path()
        let n = 72
        for i in 0...n {
            let ang = Double(i) / Double(n) * .pi * 2 - .pi / 2
            let w = a * CGFloat(sin(ang * 3 + p1) * 0.5 + sin(ang * 5 + p2) * 0.3 + sin(ang * 9 + p3) * 0.2)
            let rr = r + w
            let pt = CGPoint(x: center.x + rr * CGFloat(cos(ang)), y: center.y + rr * CGFloat(sin(ang)))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}

/// 固定种子的随机数发生器（同一意向每次画出同一个形状）
struct FocusSeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

// MARK: - 画面参数与取景

/// 一帧画面所需的全部输入（各款意向的绘制函数共用）
struct FocusArtScene {
    var progress: Double
    var isRest: Bool
    /// 视觉时钟（秒）：烟、浪、星光等环境动画用，已含休息态放慢
    var time: Double
    /// 本阶段已走过的秒数：香灰折断、墨滴、年轮圈数等「时间刻度」用
    var elapsed: Double
    var totalMinutes: Int
    /// 细节档位 0.5...1：帧率低时减少粒子与层数
    var detail: Double
    var ink: Color
    var accent: Color
    var blue: Color
}

/// 画面取景：整幅（按设计空间等比放入），或聚焦到设计空间里的某一处（开始页、预览、缩略图）
enum FocusArtViewport {
    case full
    case focus(center: CGPoint, height: CGFloat)
}

enum FocusArtSpace {
    /// 非潮汐意向的设计空间
    static let design = CGSize(width: 300, height: 480)
    /// 潮汐的设计宽度（高度随画布）
    static let tideWidth: CGFloat = 334
}

extension FocusTheme {
    /// 开始页顶部预览、弹层预览聚焦的位置（设计空间坐标）
    func previewViewport(progress: Double) -> FocusArtViewport {
        switch self {
        case .incense: return .focus(center: CGPoint(x: 150, y: 420 - 250 * (1 - progress) - 20), height: 170)
        case .moon: return .focus(center: CGPoint(x: 150, y: 190), height: 190)
        case .ink: return .focus(center: CGPoint(x: 150, y: 190), height: 200)
        case .tide: return .full
        case .ring: return .focus(center: CGPoint(x: 150, y: 190), height: 200)
        }
    }

    /// 缩略图聚焦（60×60 方块）
    var thumbViewport: FocusArtViewport {
        switch self {
        case .incense: return .focus(center: CGPoint(x: 150, y: 265), height: 230)
        case .moon: return .focus(center: CGPoint(x: 150, y: 190), height: 190)
        case .ink: return .focus(center: CGPoint(x: 150, y: 190), height: 220)
        case .tide: return .full
        case .ring: return .focus(center: CGPoint(x: 150, y: 190), height: 230)
        }
    }
}

// MARK: - 意向画面

/// 一款意向在某个进度下的画面。progress：0...1；isRest：休息阶段（墨蓝）。
struct FocusThemeArt: View {
    let theme: FocusTheme
    var progress: Double
    var isRest: Bool = false
    var time: TimeInterval = 0
    /// 本阶段已走过的秒数；nil 则按进度与总时长推算
    var elapsed: TimeInterval?
    var totalMinutes: Int = 25
    var viewport: FocusArtViewport = .full
    var detail: Double = 1

    private var scene: FocusArtScene {
        FocusArtScene(
            progress: progress,
            isRest: isRest,
            time: isRest ? time * 0.55 : time,
            elapsed: elapsed ?? progress * Double(totalMinutes) * 60,
            totalMinutes: max(totalMinutes, 1),
            detail: detail,
            ink: Color.holoAlmanacInk,
            accent: isRest ? Color.holoInfo : Color.holoPrimary,
            blue: Color.holoInfo
        )
    }

    var body: some View {
        let scene = scene
        // rendersAsynchronously：绘制放到后台线程，不占主线程，避免和界面更新抢时间造成掉帧
        Canvas(rendersAsynchronously: true) { ctx, size in
            if theme == .tide {
                // 潮汐：按宽度铺满画布，高度随画布
                let u = size.width / FocusArtSpace.tideWidth
                ctx.scaleBy(x: u, y: u)
                scene.drawTide(&ctx, size: CGSize(width: FocusArtSpace.tideWidth, height: size.height / u))
                return
            }
            let (s, origin) = Self.transform(viewport: viewport, size: size)
            ctx.translateBy(x: origin.x, y: origin.y)
            ctx.scaleBy(x: s, y: s)
            switch theme {
            case .incense: scene.drawIncense(&ctx)
            case .moon: scene.drawMoon(&ctx)
            case .ink: scene.drawInk(&ctx)
            case .ring: scene.drawRing(&ctx)
            case .tide: break
            }
        }
        .accessibilityHidden(true)
    }

    private static func transform(viewport: FocusArtViewport, size: CGSize) -> (CGFloat, CGPoint) {
        let d = FocusArtSpace.design
        switch viewport {
        case .full:
            let s = min(size.width / d.width, size.height / d.height)
            return (s, CGPoint(x: (size.width - d.width * s) / 2, y: (size.height - d.height * s) / 2))
        case .focus(let center, let height):
            let s = size.height / height
            return (s, CGPoint(x: size.width / 2 - center.x * s, y: size.height / 2 - center.y * s))
        }
    }
}

// MARK: - 缩略图（开始页 / 弹层里，让用户知道每款意向是什么；静态，不耗电）

struct FocusThemeThumb: View {
    let theme: FocusTheme
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                (theme.usesNightPage ? FocusPalette.night : Color.holoToolInset)
                FocusThemeArt(theme: theme, progress: thumbProgress, time: 3, elapsed: thumbProgress * 1500, viewport: theme.thumbViewport)
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(isSelected ? Color.holoToolText : Color.clear, lineWidth: 1.5)
            )
            Text(theme.displayName)
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoToolText : Color.holoToolTextSecondary)
        }
        .frame(width: 60)
    }

    /// 缩略图固定在一个最能认出这款意向的进度
    private var thumbProgress: Double {
        switch theme {
        case .incense: return 0.35
        case .moon: return 0.45
        case .ink: return 0.35
        case .tide: return 0.5
        case .ring: return 0.62
        }
    }
}

// MARK: - 动态预览（开始页顶部、弹层）：小画面，按电量调度，不可见即暂停

struct FocusLivePreview: View {
    let theme: FocusTheme
    var progress: Double
    var height: CGFloat
    var cornerRadius: CGFloat = 20

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var gate = FocusFrameGate()

    var body: some View {
        TimelineView(FocusFrameSchedule(kind: .preview, gate: gate)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                (theme.usesNightPage ? FocusPalette.night : Color.holoToolInset)
                FocusThemeArt(
                    theme: theme,
                    progress: progress,
                    time: t,
                    elapsed: progress * 1500 + t.truncatingRemainder(dividingBy: 600),
                    viewport: theme.previewViewport(progress: progress),
                    detail: FocusFrameSchedule.detail(kind: .preview, gate: gate)
                )
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onAppear {
            FocusMotion.start()
            FocusMotion.setReduceMotion(reduceMotion)
            FocusMotion.noteInteraction()
            gate.isVisible = true
        }
        .onDisappear { gate.isVisible = false }
        .onChange(of: reduceMotion) { _, on in FocusMotion.setReduceMotion(on) }
        .onChange(of: scenePhase) { _, phase in gate.isVisible = phase == .active }
        .onChange(of: theme) { _, _ in FocusMotion.noteInteraction() }
        #if os(iOS) || os(macOS)
        .onGeometryChange(for: Bool.self) { proxy in
            let frame = proxy.frame(in: .global)
            return frame.maxY > 0
        } action: { visible in
            gate.isVisible = visible
        }
        #endif
    }
}
