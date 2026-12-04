//
//  AnniversaryOpeningCeremony.swift
//  Holo
//
//  纪念日当天「暗幕开场」：翻牌 0→N → 圆环画满成印章 → 一阵彩带（≤1.6 秒）→ 交还给纸页。
//  只在开场的几秒存在，不留常驻光晕；分量档位见 AnniversaryCeremonyTier。
//

import SwiftUI

// MARK: - 当天只开一次

/// 记录「某纪念日某天是否已放过开场」，避免每次点进来都放彩带
enum AnniversaryOpeningLedger {
    private static func key(_ id: UUID) -> String { "anniversary.opening.played.\(id.uuidString)" }

    private static func dayString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    static func hasPlayed(_ id: UUID, on date: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: key(id)) == dayString(date)
    }

    static func markPlayed(_ id: UUID, on date: Date = Date(), defaults: UserDefaults = .standard) {
        defaults.set(dayString(date), forKey: key(id))
    }
}

// MARK: - 开场视图

struct AnniversaryOpeningCeremony: View {

    /// 标题（纪念日名）
    let title: String
    /// 主标题：「3 周年」「31 岁」
    let headline: String
    /// 翻牌目标天数；≤0 不显示翻牌
    let targetDays: Int
    let tier: AnniversaryCeremonyTier
    /// 印章文字：上行「已走过」下行「3 YEARS」
    let stampTop: String
    let stampBottom: String
    var onFinished: () -> Void

    @State private var shownDays = 0
    @State private var ringProgress: CGFloat = 0
    @State private var stampOn = false
    @State private var burstStart: Date?
    @State private var finished = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HoloMotionRollout.completionKey) private var completionEnabled = true

    private var animated: Bool { completionEnabled && !reduceMotion }
    private var digitCount: Int { max(String(max(targetDays, 0)).count, 1) }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.075).ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: 0)

                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(3)
                    .foregroundColor(.white.opacity(0.55))
                    .lineLimit(1)
                    .padding(.horizontal, 32)

                Text(headline)
                    .font(.holoEditorialSerif(size: 28))
                    .tracking(3)
                    .foregroundColor(.white)
                    .padding(.top, 10)

                if targetDays > 0 {
                    HStack(spacing: 7) {
                        ForEach(0..<digitCount, id: \.self) { index in
                            digitCard(digit(at: index))
                        }
                    }
                    .padding(.top, 34)

                    Text("D A Y S")
                        .font(.system(size: 12))
                        .tracking(5)
                        .foregroundColor(.white.opacity(0.55))
                        .padding(.top, 16)
                }

                ZStack {
                    AnniversaryRingMark(progress: ringProgress, lineWidth: 3)
                    VStack(spacing: 4) {
                        Text(stampTop)
                            .font(.holoEditorialSerif(size: 21))
                            .tracking(3)
                        Text(stampBottom)
                            .font(.system(size: 8))
                            .tracking(2.5)
                            .opacity(0.75)
                    }
                    .foregroundColor(.white)
                    .opacity(stampOn ? 1 : 0)
                    .scaleEffect(stampOn ? 1 : 1.5)
                }
                .frame(width: 150, height: 150)
                .padding(.top, targetDays > 0 ? 34 : 60)

                Spacer(minLength: 0)
                Spacer(minLength: 0)
            }

            if let burstStart {
                AnniversaryBurst(start: burstStart, big: tier == .major)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .task { await play() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(headline)")
        .accessibilityAddTraits(.isButton)
    }

    // MARK: 翻牌

    private func digit(at index: Int) -> String {
        let padded = String(format: "%0\(digitCount)d", shownDays)
        let chars = Array(padded)
        return index < chars.count ? String(chars[index]) : "0"
    }

    private func digitCard(_ digit: String) -> some View {
        Text(digit)
            .font(.holoHeroNumber(size: 54))
            .monospacedDigit()
            .foregroundColor(.white)
            .frame(width: digitCount > 3 ? 54 : 62, height: 86)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [Color.white.opacity(0.15), Color.white.opacity(0.05)],
                                             startPoint: .top, endPoint: .bottom))
                    Rectangle()
                        .fill(Color.black.opacity(0.35))
                        .frame(height: 1)
                        .padding(.horizontal, 7)
                }
            )
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }

    // MARK: 时间线

    private func play() async {
        guard animated else {
            shownDays = max(targetDays, 0)
            ringProgress = 1
            stampOn = true
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            finish()
            return
        }

        // 1. 翻牌 0 → N（约 1.1 秒，缓出）
        if targetDays > 0 {
            let start = ContinuousClock.now
            let duration = 1.1
            while true {
                let elapsed = Double((ContinuousClock.now - start).components.seconds)
                    + Double((ContinuousClock.now - start).components.attoseconds) / 1e18
                let p = min(elapsed / duration, 1)
                shownDays = Int((1 - pow(1 - p, 3)) * Double(targetDays))
                if p >= 1 { break }
                try? await Task.sleep(nanoseconds: 16_000_000)
                if Task.isCancelled || finished { return }
            }
            shownDays = targetDays
        }

        // 2. 圆环画满（整年节点多停一拍）
        withAnimation(.easeInOut(duration: 0.9)) { ringProgress = 1 }
        try? await Task.sleep(nanoseconds: tier == .major ? 1_150_000_000 : 900_000_000)
        if Task.isCancelled || finished { return }

        // 3. 印章落下 + 触觉 + 彩带
        withAnimation(.spring(response: 0.45, dampingFraction: 0.62)) { stampOn = true }
        HapticManager.success()
        burstStart = Date()

        // 4. 留给彩带与印章的时间，再交还纸页
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        onFinished()
    }
}

// MARK: - 彩带（一次性，1.6 秒内散尽）

struct AnniversaryBurst: View {

    let start: Date
    var big: Bool = false

    private static let lifetime: Double = 1.6

    private struct BurstPiece {
        let vx: CGFloat, vy: CGFloat
        let width: CGFloat, height: CGFloat
        let spin: Double
        let colorIndex: Int
    }

    private let pieces: [BurstPiece]

    init(start: Date, big: Bool = false) {
        self.start = start
        self.big = big
        var generator = SeededBurstGenerator(seed: big ? 77 : 42)
        let count = big ? 96 : 64
        pieces = (0..<count).map { _ in
            BurstPiece(
                vx: CGFloat.random(in: -230...230, using: &generator),
                vy: CGFloat.random(in: -520 ... -160, using: &generator),
                width: CGFloat.random(in: 5...10, using: &generator),
                height: CGFloat.random(in: 3...6, using: &generator),
                spin: Double.random(in: -9...9, using: &generator),
                colorIndex: Int.random(in: 0..<4, using: &generator))
        }
    }

    private let palette: [Color] = [
        .holoPrimary,
        Color(red: 0.99, green: 0.99, blue: 0.97),
        Color(red: 0.91, green: 0.79, blue: 0.63),
        Color(red: 0.54, green: 0.48, blue: 0.42),
    ]

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSince(start)
                guard t >= 0, t < Self.lifetime else { return }
                let fade = t > 1.1 ? 1 - (t - 1.1) / (Self.lifetime - 1.1) : 1
                let origin = CGPoint(x: size.width / 2, y: size.height * 0.62)
                for piece in pieces {
                    let x = origin.x + piece.vx * CGFloat(t)
                    let y = origin.y + piece.vy * CGFloat(t) + 620 * CGFloat(t * t)
                    var layer = context
                    layer.opacity = fade
                    layer.translateBy(x: x, y: y)
                    layer.rotate(by: .radians(piece.spin * t))
                    layer.fill(
                        Path(CGRect(x: -piece.width / 2, y: -piece.height / 2, width: piece.width, height: piece.height)),
                        with: .color(palette[piece.colorIndex]))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// 固定种子的随机源：彩带轨迹稳定，重渲染时不跳变
private struct SeededBurstGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
