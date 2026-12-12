//
//  AnniversaryRitualComponents.swift
//  Holo
//
//  纪念日「仪式感」组件库：彩带 / 点亮庆祝层（详情页的开场与年轮见 AnniversaryOpeningCeremony / AnniversaryRingViews）
//

import SwiftUI

// MARK: - 仪式节奏

/// 纪念日仪式专属节奏（一年一次的时刻，刻意比 `HoloAnimation` 的日常 0.2–0.42s 慢，让人看清「落定」）。
/// 只给纪念日的开场、点亮、年轮用；日常交互一律走 `HoloAnimation`。
/// 注意：开场仪式时间线（AnniversaryOpeningCeremony.play）的等待时长与这里咬合，改动需同步核对。
enum AnniversaryRitualMotion {
    /// 定妆卡从 0.6 缩放落定
    static let cardSettle: Animation = .spring(response: 0.55, dampingFraction: 0.75)
    /// 印章压下：保留一次可感知的回弹，传达「盖章」的物理感（开场仪式与点亮庆祝共用）
    static let stampDrop: Animation = .spring(response: 0.45, dampingFraction: 0.62)
    /// 点亮庆祝里，印章等定妆卡落定后再压下
    static let stampDelayAfterCard: TimeInterval = 0.6
    /// 开场仪式圆环画满（时间线随后等待 0.9s / 整年节点 1.15s）
    static let ringFill: Animation = .easeInOut(duration: 0.9)
    /// 详情页年轮当年一圈的描画
    static let ringDraw: Animation = .easeInOut(duration: 1.2)
    /// 开场仪式退场，纸页慢慢浮出
    static let openingExit: Animation = .easeInOut(duration: 1.3)
}

// MARK: - 彩带

/// 庆祝彩带：主题色系碎屑，只飘落一次。
struct AnniversaryConfetti: View {

    var tint: Color = .white
    var count: Int = 36

    private struct ConfettiPiece: Identifiable {
        let id: Int
        let xRatio: CGFloat        // 水平位置（0...1）
        let size: CGFloat
        let duration: Double
        let delay: Double
        let rotation: Double
        let colorIndex: Int
        let isCircle: Bool
    }

    var motion = HoloContinuousMotion()
    @AppStorage(HoloMotionRollout.completionKey) private var completionEnabled = true
    @State private var falling = false

    private var pieces: [ConfettiPiece] {
        var generator = SeededGenerator(seed: 42)
        return (0..<count).map { i in
            ConfettiPiece(
                id: i,
                xRatio: CGFloat.random(in: 0.05...0.95, using: &generator),
                size: CGFloat.random(in: 4.5...8.5, using: &generator),
                duration: Double.random(in: 2.6...5.2, using: &generator),
                delay: Double.random(in: 0...2.2, using: &generator),
                rotation: Double.random(in: 300...760, using: &generator),
                colorIndex: Int.random(in: 0..<6, using: &generator),
                isCircle: Bool.random(using: &generator)
            )
        }
    }

    var body: some View {
        GeometryReader { geo in
            ForEach(pieces) { piece in
                Group {
                    if piece.isCircle {
                        Circle()
                    } else {
                        RoundedRectangle(cornerRadius: 1.5)
                            .frame(width: piece.size * 0.66, height: piece.size)
                    }
                }
                .foregroundColor(palette[piece.colorIndex % palette.count])
                .frame(width: piece.size, height: piece.size)
                .position(
                    x: geo.size.width * piece.xRatio,
                    y: falling ? geo.size.height + 30 : -30)
                .rotationEffect(.degrees(falling ? piece.rotation : 0))
                .opacity(0.9)
                .animation(
                    motion.isActive && completionEnabled ? .linear(duration: piece.duration).delay(piece.delay) : nil,
                    value: falling)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .opacity(motion.isActive && completionEnabled ? 1 : 0)
        .onAppear { falling = true }
        .onChange(of: motion.isActive) { _, active in if !active { falling = true } }
    }

    private var palette: [Color] {
        [tint, tint.opacity(0.6), Color(red: 0.99, green: 0.90, blue: 0.54), .white.opacity(0.85), Color(red: 0.98, green: 0.65, blue: 0.75), Color(red: 0.65, green: 0.83, blue: 0.99)]
    }
}

/// 固定种子的随机源（彩带布局稳定，避免 SwiftUI 重渲染时碎屑跳变）
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

// MARK: - 点亮庆祝层

/// 「✨ 点亮这个日子」保存后的庆祝时刻：定妆卡 + 盖章 + 彩带
struct AnniversaryLitUpOverlay: View {

    let icon: String
    let title: String
    let dateText: String
    let daysText: String
    let tint: Color
    var onDone: () -> Void

    @State private var cardSettled = false
    @State private var stamped = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // 暮色渐变底 + 主题色光晕
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.10, green: 0.06, blue: 0.09),
                             tint.opacity(0.22),
                             Color(red: 0.14, green: 0.05, blue: 0.13)],
                    startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                RadialGradient(
                    colors: [tint.opacity(0.45), .clear],
                    center: .center, startRadius: 10, endRadius: 320)
                .ignoresSafeArea()
            }
            .ignoresSafeArea()

            AnniversaryConfetti(tint: tint)

            VStack(spacing: 0) {
                Spacer()

                // 定妆卡
                VStack(spacing: 10) {
                    Group {
                        if EmojiCatalog.isEmojiIcon(icon) {
                            Text(icon).font(.system(size: 38))
                        } else {
                            Image(systemName: icon).font(.system(size: 32, weight: .light)).foregroundColor(.white)
                        }
                    }
                    Text(title)
                        .font(.system(size: 19, weight: .heavy))
                        .foregroundColor(.white)
                    Text(daysText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.88))
                    Text(dateText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.66))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .padding(.horizontal, 18)
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(LinearGradient(
                            colors: [tint.opacity(0.85), tint.opacity(0.55)],
                            startPoint: .topLeading, endPoint: .bottomTrailing)))
                .shadow(color: tint.opacity(0.5), radius: 26, y: 12)
                .scaleEffect(cardSettled || reduceMotion ? 1 : 0.6)
                .opacity(cardSettled ? 1 : 0)

                // 印章
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.25))
                    Circle()
                        .strokeBorder(Color.white.opacity(0.92), lineWidth: 2.5)
                    VStack(spacing: 2) {
                        Text(String(localized: "已点亮"))
                            .font(.system(size: 14, weight: .heavy))
                            .foregroundColor(.white)
                        Text(String(localized: "LIT UP"))
                            .font(.system(size: 8, weight: .bold))
                            .kerning(1.5)
                            .foregroundColor(.white.opacity(0.75))
                    }
                }
                .frame(width: 92, height: 92)
                .offset(y: -18)
                .rotationEffect(.degrees(stamped || reduceMotion ? -12 : 6))
                .scaleEffect(stamped || reduceMotion ? 1 : 2.1)
                .opacity(stamped ? 1 : 0)

                Spacer().frame(height: 26)

                VStack(spacing: 6) {
                    Text(String(localized: "这一天已被收进你的纪念日"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                    Text(String(localized: "从今天起，Holo 会替你守着它"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                }
                .multilineTextAlignment(.center)
                .opacity(stamped ? 1 : 0)

                Spacer()

                Button(action: onDone) {
                    Text(String(localized: "去看看"))
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundColor(tint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 30)
                .opacity(stamped ? 1 : 0)
            }
        }
        .onAppear {
            // 减少动态效果：不缩放不旋转，卡片与印章依次淡入
            let card = reduceMotion ? HoloAnimation.standard : AnniversaryRitualMotion.cardSettle
            let stamp = reduceMotion ? HoloAnimation.standard : AnniversaryRitualMotion.stampDrop
            withAnimation(card) { cardSettled = true }
            withAnimation(stamp.delay(AnniversaryRitualMotion.stampDelayAfterCard)) { stamped = true }
            HapticManager.success()
        }
    }
}
