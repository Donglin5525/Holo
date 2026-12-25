//
//  HealthBodyLoadRulerView.swift
//  Holo
//
//  24 小时真实采样刻度轨（方向 A · 刻度留痕）：
//  夜间睡眠恢复底带 + 运动排除斜纹带 + 白天离散安静采样针；未测时段保持留白，不脑补假折线。
//

import SwiftUI

extension BodyLoadTier {
    var semanticColor: Color {
        switch self {
        case .relaxed: return .holoToolSuccess
        case .steady: return .holoToolInfo
        case .tense: return .holoToolWarning
        case .high: return .holoToolError
        }
    }
}

extension BodyLoadPhase {
    var semanticColor: Color {
        switch self {
        case .ready(let tier): return tier.semanticColor
        case .buildingBaseline: return .holoToolInfo
        case .noWatchData: return .holoToolTextSecondary
        }
    }
}

struct HealthBodyLoadRulerView: View {
    let snapshot: BodyLoadDaySnapshot
    var rulerHeight: CGFloat = 56
    var showsLegend: Bool = true
    var axisStartLabel: String = "00:00"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Canvas { context, size in
                let width = size.width
                let height = size.height
                guard width > 10, height > 20 else { return }

                let baseY = height - 8
                let usableHeight = max(baseY - 10, 14)

                func xPos(_ hour: Double) -> CGFloat {
                    CGFloat(min(max(hour / 24.0, 0), 1)) * width
                }

                // 1. 常态参考虚线
                let refY = baseY * 0.52
                var refPath = Path()
                refPath.move(to: CGPoint(x: 0, y: refY))
                refPath.addLine(to: CGPoint(x: width, y: refY))
                context.stroke(
                    refPath,
                    with: .color(Color.holoToolBorder),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                )

                // 2. 睡眠恢复底带（支持主睡眠、回笼觉、午睡及当晚已入睡段）
                let displaySleepBands: [BodyLoadSleepBand] = snapshot.sleepBands.isEmpty
                    ? (snapshot.sleepBand.map { [$0] } ?? [])
                    : snapshot.sleepBands
                for sleep in displaySleepBands {
                    let sx = xPos(sleep.startHour)
                    let ex = max(xPos(sleep.endHour), sx + 6)
                    let bandTop = max(baseY - 22, 8)
                    let rect = CGRect(x: sx, y: bandTop, width: ex - sx, height: baseY - bandTop)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 4),
                        with: .color(Color.holoChart10.opacity(0.16))
                    )
                    var topEdge = Path()
                    topEdge.move(to: CGPoint(x: sx, y: bandTop))
                    topEdge.addLine(to: CGPoint(x: ex, y: bandTop))
                    context.stroke(topEdge, with: .color(Color.holoChart10), lineWidth: 1.6)
                }

                // 3. 运动排除斜纹带
                for band in snapshot.excludedWorkouts {
                    let wx = xPos(band.startHour)
                    let ex = max(xPos(band.endHour), wx + 6)
                    let bandRect = CGRect(x: wx, y: 8, width: ex - wx, height: baseY - 8)
                    context.fill(
                        Path(roundedRect: bandRect, cornerRadius: 3),
                        with: .color(Color.holoToolInset)
                    )
                    context.drawLayer { layer in
                        layer.clip(to: Path(roundedRect: bandRect, cornerRadius: 3))
                        var hatch = Path()
                        var offset: CGFloat = -bandRect.height
                        while offset < bandRect.width + bandRect.height {
                            hatch.move(to: CGPoint(x: bandRect.minX + offset, y: bandRect.maxY))
                            hatch.addLine(to: CGPoint(x: bandRect.minX + offset + bandRect.height, y: bandRect.minY))
                            offset += 6
                        }
                        layer.stroke(hatch, with: .color(Color.holoToolTextSecondary.opacity(0.28)), lineWidth: 1.2)
                    }
                }

                // 4. 白天真实离散采样刻度针
                for sample in snapshot.daytimeSamples {
                    let x = xPos(sample.hourFraction)
                    let barHeight = max(12, CGFloat(sample.normalizedHeight) * usableHeight)
                    let topY = baseY - barHeight
                    let color = sample.tier.semanticColor

                    var needle = Path()
                    needle.move(to: CGPoint(x: x, y: baseY))
                    needle.addLine(to: CGPoint(x: x, y: topY))
                    context.stroke(
                        needle,
                        with: .color(color),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )

                    let dotRect = CGRect(x: x - 3.3, y: topY - 3.3, width: 6.6, height: 6.6)
                    context.fill(Path(ellipseIn: dotRect), with: .color(color))
                }

                // 5. 24 小时基线与主刻度
                var basePath = Path()
                basePath.move(to: CGPoint(x: 0, y: baseY))
                basePath.addLine(to: CGPoint(x: width, y: baseY))
                for markHour in [0.0, 6.0, 12.0, 18.0, 24.0] {
                    let mx = min(max(xPos(markHour), 0.5), width - 0.5)
                    basePath.move(to: CGPoint(x: mx, y: baseY))
                    basePath.addLine(to: CGPoint(x: mx, y: baseY + 4))
                }
                context.stroke(basePath, with: .color(Color.holoToolBorder), lineWidth: 1)
            }
            .frame(height: rulerHeight)
            .accessibilityHidden(true)

            HStack {
                Text(axisStartLabel)
                Spacer()
                Text("06:00")
                Spacer()
                Text("12:00")
                Spacer()
                Text("18:00")
                Spacer()
                Text("24:00")
            }
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(Color.holoToolTextSecondary)

            if showsLegend {
                HStack(spacing: HoloSpacing.md) {
                    legendItem(color: Color.holoChart10.opacity(0.65), text: String(localized: "睡眠恢复段"))
                    legendItem(
                        color: snapshot.phase.semanticColor,
                        text: String(localized: "安静采样 (\(snapshot.daytimeSamples.count))")
                    )
                    if !snapshot.excludedWorkouts.isEmpty {
                        legendItem(color: Color.holoToolBorder, text: String(localized: "运动排除"))
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func legendItem(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}
