//
//  HomeMoonPhaseCoachOverlay.swift
//  Holo
//
//  1.2.2 首页默认切换为「盈亏月相」时的聚光灯引导蒙版（1:1 落实确认原型）。
//  - iPhone：右上角设置按钮挖圆形亮孔，下方右对齐展示纸本说明卡
//  - iPad 横屏常驻/窄条侧栏：高亮侧栏「设置」行，右侧展示纸本说明卡
//  - iPad 竖屏抽屉态：高亮左上角侧栏抽屉按钮，下方左对齐展示纸本说明卡
//

import SwiftUI

struct HomeMoonPhaseCoachOverlay: View {

    let targetFrames: [String: CGRect]
    let isIPadSidebar: Bool
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private enum PlacementMode {
        case iphoneTopTrailing
        case ipadSidebarRow
        case ipadDrawerLeading
        case centeredFallback
    }

    private struct ResolvedSpotlight {
        let mode: PlacementMode
        let hole: CGRect?
        let cornerRadius: CGFloat
    }

    private var bodyMessage: String {
        switch resolvedMode {
        case .iphoneTopTrailing, .centeredFallback:
            return String(localized: "月相会随一天的时间缓缓盈满。如果你更习惯原来的经典光球，点右上角进入「设置 → 外观 → 首页风格」随时可以换回。")
        case .ipadSidebarRow:
            return String(localized: "月相会随一天的时间缓缓盈满。如果你更习惯原来的经典光球，可在左侧边栏进入「设置 → 外观 → 首页风格」随时换回。")
        case .ipadDrawerLeading:
            return String(localized: "月相会随一天的时间缓缓盈满。如果你更习惯原来的经典光球，点左上角打开侧边栏进入「设置 → 外观 → 首页风格」随时可以换回。")
        }
    }

    private var resolvedMode: PlacementMode {
        if !isIPadSidebar {
            if let frame = targetFrames[HomeMoonPhaseCoachTargetID.iphoneSettings], !frame.isEmpty {
                return .iphoneTopTrailing
            }
            return .centeredFallback
        }
        if let frame = targetFrames[HomeMoonPhaseCoachTargetID.ipadSidebarSettings], !frame.isEmpty {
            return .ipadSidebarRow
        }
        if let frame = targetFrames[HomeMoonPhaseCoachTargetID.ipadDrawerTrigger], !frame.isEmpty {
            return .ipadDrawerLeading
        }
        return .centeredFallback
    }

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let spotlight = resolveSpotlight(origin: origin)
            let cardWidth = min(max(geo.size.width - 40, 260), 306)

            ZStack(alignment: .topLeading) {
                scrimLayer(hole: spotlight.hole, cornerRadius: spotlight.cornerRadius)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onDismiss()
                    }

                if let hole = spotlight.hole {
                    holeHighlightRing(hole: hole, cornerRadius: spotlight.cornerRadius)

                    Button(action: onOpenSettings) {
                        Color.clear
                            .frame(width: max(hole.width, 44), height: max(hole.height, 44))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .position(x: hole.midX, y: hole.midY)
                    .accessibilityLabel(String(localized: "前往外观设置"))
                }

                coachCard(width: cardWidth)
                    .frame(width: cardWidth, alignment: .leading)
                    .position(cardCenterPosition(
                        spotlight: spotlight,
                        cardWidth: cardWidth,
                        containerSize: geo.size,
                        safeInsets: geo.safeAreaInsets
                    ))
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared || reduceMotion ? 0 : -6)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .preferredColorScheme(DarkModeManager.shared.colorScheme)
        .accessibilityIdentifier("home.moonPhaseCoach.overlay")
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(HoloAnimation.smooth) {
                    appeared = true
                }
            }
        }
    }

    // MARK: - 聚光灯坐标与卡片定位

    private func resolveSpotlight(origin: CGPoint) -> ResolvedSpotlight {
        if !isIPadSidebar,
           let raw = targetFrames[HomeMoonPhaseCoachTargetID.iphoneSettings],
           !raw.isEmpty {
            let local = raw.offsetBy(dx: -origin.x, dy: -origin.y)
            let hole = local.insetBy(dx: -6, dy: -6)
            return ResolvedSpotlight(
                mode: .iphoneTopTrailing,
                hole: hole,
                cornerRadius: hole.width / 2
            )
        }

        if isIPadSidebar,
           let raw = targetFrames[HomeMoonPhaseCoachTargetID.ipadSidebarSettings],
           !raw.isEmpty {
            let local = raw.offsetBy(dx: -origin.x, dy: -origin.y)
            let hole = local.insetBy(dx: -6, dy: -4)
            return ResolvedSpotlight(
                mode: .ipadSidebarRow,
                hole: hole,
                cornerRadius: 12
            )
        }

        if isIPadSidebar,
           let raw = targetFrames[HomeMoonPhaseCoachTargetID.ipadDrawerTrigger],
           !raw.isEmpty {
            let local = raw.offsetBy(dx: -origin.x, dy: -origin.y)
            let hole = local.insetBy(dx: -6, dy: -6)
            return ResolvedSpotlight(
                mode: .ipadDrawerLeading,
                hole: hole,
                cornerRadius: hole.width / 2
            )
        }

        return ResolvedSpotlight(mode: .centeredFallback, hole: nil, cornerRadius: 0)
    }

    private func cardCenterPosition(
        spotlight: ResolvedSpotlight,
        cardWidth: CGFloat,
        containerSize: CGSize,
        safeInsets: EdgeInsets
    ) -> CGPoint {
        // 卡片实测高度约 218pt（固定字号 + 4 行正文 + 分隔线 + 操作行），动态计算安全夹紧，避免贴近底边或顶边越界
        let estimatedHeight: CGFloat = 224
        let horizontalMargin: CGFloat = 20
        let minX = horizontalMargin + cardWidth / 2
        let maxX = max(minX, containerSize.width - horizontalMargin - cardWidth / 2)
        let minY = max(safeInsets.top, 44) + estimatedHeight / 2
        let maxY = max(minY, containerSize.height - max(safeInsets.bottom, 24) - estimatedHeight / 2)

        func clamped(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(
                x: min(max(x, minX), maxX),
                y: min(max(y, minY), maxY)
            )
        }

        guard let hole = spotlight.hole else {
            return CGPoint(x: containerSize.width / 2, y: containerSize.height / 2)
        }

        switch spotlight.mode {
        case .iphoneTopTrailing:
            let centerX = containerSize.width - horizontalMargin - cardWidth / 2
            let centerY = hole.maxY + 14 + estimatedHeight / 2
            return clamped(centerX, centerY)

        case .ipadSidebarRow:
            let centerX = hole.maxX + 18 + cardWidth / 2
            let centerY = containerSize.height - max(safeInsets.bottom, 24) - estimatedHeight / 2
            return clamped(centerX, centerY)

        case .ipadDrawerLeading:
            let centerX = horizontalMargin + cardWidth / 2
            let centerY = hole.maxY + 14 + estimatedHeight / 2
            return clamped(centerX, centerY)

        case .centeredFallback:
            return CGPoint(x: containerSize.width / 2, y: containerSize.height / 2)
        }
    }

    // MARK: - 遮罩与高亮框

    private func scrimLayer(hole: CGRect?, cornerRadius: CGFloat) -> some View {
        let scrimOpacity: Double = colorScheme == .dark ? 0.68 : 0.54
        return Color.black.opacity(scrimOpacity)
            .mask {
                ZStack {
                    Color.white
                    if let hole {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.black)
                            .frame(width: hole.width, height: hole.height)
                            .position(x: hole.midX, y: hole.midY)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
            }
            .ignoresSafeArea()
    }

    private func holeHighlightRing(hole: CGRect, cornerRadius: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius + 4, style: .continuous)
                .stroke(Color.holoPaper.opacity(0.16), lineWidth: 4)
                .frame(width: hole.width + 4, height: hole.height + 4)

            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.holoPaper.opacity(0.88), lineWidth: 1.2)
                .frame(width: hole.width, height: hole.height)
        }
        .position(x: hole.midX, y: hole.midY)
        .allowsHitTesting(false)
    }

    // MARK: - 纸本说明卡片（1:1 对齐原型）

    private func coachCard(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "1.2.2 · 首页新风貌"))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .tracking(1.2)
                .foregroundStyle(Color.holoInkSoft)

            Text(String(localized: "首页换上了「盈亏月相」"))
                .font(.holoEditorialSerifFixed(size: 18, bold: true))
                .foregroundStyle(Color.holoInkDeep)
                .padding(.top, 8)

            Text(bodyMessage)
                .font(.system(size: 14))
                .lineSpacing(5)
                .foregroundStyle(Color.holoInkSoft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)

            Rectangle()
                .fill(Color.holoRule)
                .frame(height: 0.5)
                .padding(.top, 16)

            HStack(spacing: 10) {
                Button(action: onOpenSettings) {
                    Text(String(localized: "去设置看看 →"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.holoInkDeep)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityIdentifier("home.moonPhaseCoach.goSettings")

                Spacer(minLength: 8)

                Button(action: onDismiss) {
                    Text(String(localized: "知道了"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoPaper)
                        .padding(.horizontal, 20)
                        .frame(height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.holoInkDeep)
                        )
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityIdentifier("home.moonPhaseCoach.dismiss")
            }
            .padding(.top, 10)
        }
        .padding(.top, 20)
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
        .holoSurface(.floating)
    }
}
