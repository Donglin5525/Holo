//
//  HealthBodyLoadCard.swift
//  Holo
//
//  健康页平行主卡片：身体负荷（方向 A · 刻度留痕）。
//  紧随「今天」三环卡之后，支持点击进入详情页及日间高负荷轻校准。
//

import SwiftUI

struct HealthBodyLoadCard: View {
    let snapshot: BodyLoadDaySnapshot
    let calibration: BodyLoadCalibrationRecord?
    let onOpenDetail: () -> Void
    let onSelectCalibration: (BodyLoadCalibrationTag) -> Void

    private var rightBadgeText: String {
        switch snapshot.phase {
        case .buildingBaseline(let recorded, let required):
            return String(localized: "已积累 \(recorded) / \(required) 天")
        case .noWatchData:
            return String(localized: "需佩戴手表")
        case .ready:
            return snapshot.morningRecovery.badgeText
        }
    }

    private var calibrationPromptTitle: String {
        if calibration?.savedToThought == true {
            return String(localized: "已校准并存入「想法」")
        }
        if let selected = calibration?.tag {
            return String(localized: "已校准体感：\(selected.title)")
        }
        let peak = snapshot.peakWindowText ?? String(localized: "今日")
        return String(localized: "\(peak) 身体\(snapshot.phase.heroTitle)，当时体感更接近？")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.xs) {
                    Text("身体负荷")
                        .holoText(.body)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)

                    Text("较近 30 天常态")
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)

                    Spacer(minLength: HoloSpacing.sm)

                    HStack(spacing: 3) {
                        Text("详情")
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.55))
                    }
                }

                HStack(alignment: .lastTextBaseline, spacing: HoloSpacing.sm) {
                    Text(snapshot.phase.heroTitle)
                        .font(.holoEditorialSerif(size: 28, bold: true))
                        .foregroundStyle(snapshot.phase.semanticColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Spacer(minLength: HoloSpacing.sm)

                    Text(rightBadgeText)
                        .holoText(.metadata)
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.holoToolInset)
                        .clipShape(Capsule())
                        .lineLimit(1)
                }
                .padding(.top, 9)

                Text(snapshot.summaryText)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 7)

                HoloHairlineDivider()
                    .padding(.top, 12)
                    .padding(.bottom, 10)

                HealthBodyLoadRulerView(snapshot: snapshot, rulerHeight: 56, showsLegend: true)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onOpenDetail()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text("身体负荷"))
            .accessibilityValue(Text("\(snapshot.phase.heroTitle) \(rightBadgeText)"))
            .accessibilityIdentifier("health.bodyLoad.card")

            if snapshot.shouldPromptCalibration {
                calibrationStrip
                    .padding(.top, 12)
            }
        }
        .padding(HoloSpacing.md)
        .holoSurface()
    }

    private var calibrationStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(calibrationPromptTitle)
                .holoText(.metadata)
                .fontWeight(.medium)
                .foregroundStyle(Color.holoToolText)
                .fixedSize(horizontal: false, vertical: true)

            BodyLoadFlowChipsLayout(spacing: 6) {
                ForEach(BodyLoadCalibrationTag.allCases) { tag in
                    let isSelected = calibration?.tagRaw == tag.rawValue
                    Button {
                        HapticManager.light()
                        onSelectCalibration(tag)
                    } label: {
                        Text(tag.title)
                            .holoText(.metadata)
                            .fontWeight(isSelected ? .semibold : .medium)
                            .foregroundStyle(isSelected ? Color.holoToolOnAction : Color.holoToolText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isSelected ? Color.holoToolAction : Color.holoToolSurface)
                            .clipShape(Capsule())
                            .overlay {
                                if !isSelected {
                                    Capsule()
                                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("health.bodyLoad.calibration.\(tag.rawValue)")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
    }
}

/// 自动换行的胶囊流式布局（不截断、不挤爆小屏宽）
struct BodyLoadFlowChipsLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 300
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
