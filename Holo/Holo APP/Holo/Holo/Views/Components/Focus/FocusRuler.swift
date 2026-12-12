//
//  FocusRuler.swift
//  Holo
//
//  专注时长刻度尺：左右拨动，每过 1 分钟「嗒」一下；整五稍重、整十更重、到头一记硬震。
//  iOS 用原生 UIScrollView（惯性、与外层纵向滚动的方向仲裁都由系统处理），松手吸附到整分钟。
//  macOS 无触觉硬件，退化为滑块。
//

import SwiftUI

/// 刻度尺的纯逻辑（可测）：数值与偏移互换、手感等级
enum FocusRulerMath {
    /// 每分钟的点数
    static let pointsPerUnit: CGFloat = 15

    /// 0 = 每分钟，1 = 整五，2 = 整十
    static func tickLevel(for value: Int) -> Int {
        value % 10 == 0 ? 2 : (value % 5 == 0 ? 1 : 0)
    }

    static func value(forOffset offset: CGFloat, range: ClosedRange<Int>) -> Int {
        let raw = Int((offset / pointsPerUnit).rounded()) + range.lowerBound
        return min(max(raw, range.lowerBound), range.upperBound)
    }

    static func offset(forValue value: Int, range: ClosedRange<Int>) -> CGFloat {
        CGFloat(value - range.lowerBound) * pointsPerUnit
    }

    /// 从 old 拨到 new 途中经过的最重的一格（不含起点、含终点）；没动返回 nil
    static func strongestLevel(from old: Int, to new: Int) -> Int? {
        guard old != new else { return nil }
        let step = new > old ? 1 : -1
        var best = 0
        var m = old + step
        while true {
            best = max(best, tickLevel(for: m))
            if m == new { break }
            m += step
        }
        return best
    }
}

#if os(iOS)
import UIKit

struct FocusRuler: View {
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        FocusRulerRepresentable(value: $value, range: range)
            .frame(height: 72)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.16),
                        .init(color: .black, location: 0.84),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .leading, endPoint: .trailing
                )
            )
            .overlay(alignment: .top) {
                // 正中的朱砂指针
                VStack(spacing: 0) {
                    Circle().fill(Color.holoPrimary).frame(width: 7, height: 7)
                    Capsule().fill(Color.holoPrimary).frame(width: 2.5, height: 38)
                }
                .allowsHitTesting(false)
            }
            .accessibilityElement()
            .accessibilityLabel(String(localized: "时长刻度尺"))
            .accessibilityValue(String(localized: "\(value) 分钟"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: value = min(range.upperBound, value + 1)
                case .decrement: value = max(range.lowerBound, value - 1)
                @unknown default: break
                }
            }
    }
}

private struct FocusRulerRepresentable: UIViewRepresentable {
    @Binding var value: Int
    let range: ClosedRange<Int>

    func makeCoordinator() -> FocusRulerCoordinator { FocusRulerCoordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = FocusRulerScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.bounces = false
        scroll.alwaysBounceVertical = false
        scroll.decelerationRate = .normal
        scroll.delegate = context.coordinator
        scroll.backgroundColor = .clear
        scroll.addSubview(context.coordinator.track)
        context.coordinator.scroll = scroll
        scroll.onWidthChange = { [weak coordinator = context.coordinator] in coordinator?.relayout() }
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        c.relayout()
        c.syncOffset(to: value)
    }

    @MainActor
    final class FocusRulerCoordinator: NSObject, UIScrollViewDelegate {
        var parent: FocusRulerRepresentable
        weak var scroll: UIScrollView?
        let track = RulerTrackView()

        private var current: Int
        private var userDriven = false
        private var lastLightTick: CFTimeInterval = 0
        private let selection = UISelectionFeedbackGenerator()
        private let light = UIImpactFeedbackGenerator(style: .light)
        private let medium = UIImpactFeedbackGenerator(style: .medium)
        private let rigid = UIImpactFeedbackGenerator(style: .rigid)

        init(_ parent: FocusRulerRepresentable) {
            self.parent = parent
            self.current = parent.value
        }

        private var laidOutWidth: CGFloat = -1
        /// 重排期间系统会回调 didScroll（contentSize 变化导致偏移被夹住），这些不是用户操作，必须忽略
        private var isRelayouting = false

        /// 宽度确定（或变化）后重排刻度轨道，并把偏移对回当前数值
        func relayout() {
            guard let scroll, scroll.bounds.width > 0 else { return }
            isRelayouting = true
            defer { isRelayouting = false }
            let width = scroll.bounds.width
            let inset = width / 2
            let trackWidth = CGFloat(parent.range.count - 1) * FocusRulerMath.pointsPerUnit
            track.range = parent.range
            track.frame = CGRect(x: inset - RulerTrackView.pad, y: 0, width: trackWidth + 1 + RulerTrackView.pad * 2, height: 72)
            scroll.contentSize = CGSize(width: trackWidth + inset * 2 + 1, height: 72)
            if laidOutWidth != width {
                laidOutWidth = width
                let target = FocusRulerMath.offset(forValue: parent.value, range: parent.range)
                scroll.setContentOffset(CGPoint(x: target, y: 0), animated: false)
                current = parent.value
            }
        }

        /// 外部改了数值（快捷键、预填）时把尺子滑过去；用户正在拨时不抢
        func syncOffset(to value: Int) {
            guard let scroll, !userDriven else { return }
            let target = FocusRulerMath.offset(forValue: value, range: parent.range)
            guard abs(scroll.contentOffset.x - target) > 0.5 else { current = value; return }
            let animate = scroll.window != nil && !UIAccessibility.isReduceMotionEnabled
            scroll.setContentOffset(CGPoint(x: target, y: 0), animated: animate)
            if !animate { current = value }
        }

        // MARK: UIScrollViewDelegate

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            userDriven = true
            selection.prepare(); light.prepare(); medium.prepare()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isRelayouting, laidOutWidth > 0 else { return }
            let new = FocusRulerMath.value(forOffset: scrollView.contentOffset.x, range: parent.range)
            guard new != current else { return }
            let old = current
            current = new
            fireHaptic(from: old, to: new)
            parent.value = new
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            let step = FocusRulerMath.pointsPerUnit
            // 减少动态效果：不甩，直接吸附当前位置
            let base = UIAccessibility.isReduceMotionEnabled ? scrollView.contentOffset.x : targetContentOffset.pointee.x
            targetContentOffset.pointee.x = (base / step).rounded() * step
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { userDriven = false }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { userDriven = false }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { userDriven = false }

        // MARK: 触感

        private func fireHaptic(from old: Int, to new: Int) {
            guard let level = FocusRulerMath.strongestLevel(from: old, to: new) else { return }
            let range = parent.range
            if new == range.lowerBound || new == range.upperBound {
                rigid.impactOccurred()
                return
            }
            switch level {
            case 2: medium.impactOccurred()
            case 1: light.impactOccurred()
            default:
                // 马达一秒跟不上十几下：普通格限速，整五整十永远放行
                let now = CACurrentMediaTime()
                guard now - lastLightTick > 0.055 else { return }
                lastLightTick = now
                selection.selectionChanged()
            }
        }
    }
}

/// 宽度一变就通知刻度尺重排（首次布局时 bounds 还是 0，不能只靠 updateUIView）
private final class FocusRulerScrollView: UIScrollView {
    var onWidthChange: (() -> Void)?
    private var lastWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != lastWidth {
            lastWidth = bounds.width
            onWidthChange?()
        }
    }
}

/// 刻度线（细线 = 1 分钟，稍长 = 5，最长带数字 = 10）；整条画一次，滚动由 UIScrollView 搬运
private final class RulerTrackView: UIView {
    /// 两端留白，让 0、180 处的数字不被裁掉
    static let pad: CGFloat = 20
    var range: ClosedRange<Int> = 1...180 { didSet { if oldValue != range { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: RulerTrackView, _) in
            view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let ink = UIColor(Color.holoToolText)
        let secondary = UIColor(Color.holoToolTextSecondary)
        let font = UIFont(name: "NewYork-Regular", size: 15) ?? UIFont.systemFont(ofSize: 14)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let step = FocusRulerMath.pointsPerUnit
        for m in range {
            let x = CGFloat(m - range.lowerBound) * step + Self.pad
            guard x >= rect.minX - 30, x <= rect.maxX + 30 else { continue }
            let level = FocusRulerMath.tickLevel(for: m)
            let (top, alpha, width): (CGFloat, CGFloat, CGFloat) = switch level {
            case 2: (10, 1, 1.5)
            case 1: (16, 0.7, 1.5)
            default: (26, 0.38, 1)
            }
            ctx.setStrokeColor(ink.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(width)
            ctx.move(to: CGPoint(x: x, y: top))
            ctx.addLine(to: CGPoint(x: x, y: 46))
            ctx.strokePath()
            if level == 2 {
                let text = "\(m)" as NSString
                text.draw(
                    in: CGRect(x: x - 20, y: 49, width: 40, height: 18),
                    withAttributes: [.font: font, .foregroundColor: secondary, .paragraphStyle: paragraph]
                )
            }
        }
    }
}

#else

/// macOS：无触觉硬件，用滑块
struct FocusRuler: View {
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        Slider(
            value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }),
            in: Double(range.lowerBound)...Double(range.upperBound),
            step: 1
        )
        .frame(height: 40)
    }
}

#endif

/// 时长拨轮整块：大数字 + 刻度尺 + 快捷键（开始页、弹层共用）
struct FocusDurationDial: View {
    @Binding var minutes: Int
    let range: ClosedRange<Int>
    let presets: [Int]
    /// 0 分钟显示什么（休息用「不休息」），nil 则照常显示数字
    var zeroTitle: String?
    /// 是否显示「预计 HH:mm 结束」
    var showsEndTime = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if minutes == 0, let zeroTitle {
                    Text(zeroTitle)
                        .font(.holoHeroNumber(size: 34))
                        .foregroundStyle(Color.holoToolText)
                } else {
                    Text("\(minutes)")
                        .font(.holoHeroNumber(size: 44))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                        .contentTransition(.numericText())
                    Text("分钟")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                Spacer(minLength: 0)
                if showsEndTime {
                    Text(endTimeText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
            }
            .padding(.horizontal, 4)

            FocusRuler(value: $minutes, range: range)

            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { m in
                    FocusChip(title: m == 0 ? String(localized: "不休息") : "\(m)", isOn: minutes == m) {
                        minutes = m
                    }
                }
            }
        }
    }

    private var endTimeText: String {
        let end = Date().addingTimeInterval(Double(minutes) * 60)
        return String(localized: "预计 \(FocusFormat.time(end)) 结束")
    }
}
