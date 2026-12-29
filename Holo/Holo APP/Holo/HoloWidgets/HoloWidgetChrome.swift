//
//  HoloWidgetChrome.swift
//  HoloWidgets
//
//  纸匣仪轨设计语言（75% 物候纸匣 + 25% 暗曜仪轨，2026-12-22 东林拍板）：
//  严格跟随系统浅/深模式——浅色精装暖纸匣 / 深色暖暗曜磨砂表盘；
//  6pt 语义信号点、物理阻尼微立体按键、精密直线游标标尺、双轨排印（衬线主角 + 等宽无衬线）。
//

import SwiftUI
import WidgetKit

// MARK: - Brand Tokens（对齐 direction-approved.md 纸匣仪轨色板）

enum HoloWidgetBrand {
    // 壳层纸底 / 暖暗曜表盘
    static let backgroundLight = Color(red: 253 / 255, green: 252 / 255, blue: 248 / 255) // #FDFCF8
    static let backgroundDark = Color(red: 21 / 255, green: 21 / 255, blue: 23 / 255)     // #151517

    // 轻凹槽表面
    static let insetLight = Color(red: 243 / 255, green: 237 / 255, blue: 228 / 255)     // #F3EDE4
    static let insetDark = Color(red: 30 / 255, green: 31 / 255, blue: 35 / 255)         // #1E1F23

    // 朱砂行动色
    static let actionLight = Color(red: 217 / 255, green: 78 / 255, blue: 31 / 255)      // #D94E1F
    static let actionDark = Color(red: 242 / 255, green: 108 / 255, blue: 61 / 255)      // #F26C3D

    // 纸本语义色（苔绿 / 琥珀 / 印泥红 / 墨蓝 / 靛灰）
    static let successLight = Color(red: 53 / 255, green: 107 / 255, blue: 73 / 255)     // #356B49
    static let successDark = Color(red: 107 / 255, green: 193 / 255, blue: 141 / 255)    // #6BC18D
    static let warningLight = Color(red: 179 / 255, green: 112 / 255, blue: 20 / 255)    // #B37014
    static let warningDark = Color(red: 228 / 255, green: 168 / 255, blue: 78 / 255)     // #E4A84E
    static let errorLight = Color(red: 178 / 255, green: 62 / 255, blue: 51 / 255)       // #B23E33
    static let errorDark = Color(red: 229 / 255, green: 122 / 255, blue: 110 / 255)      // #E57A6E
    static let infoLight = Color(red: 65 / 255, green: 85 / 255, blue: 108 / 255)        // #41556C
    static let infoDark = Color(red: 152 / 255, green: 178 / 255, blue: 207 / 255)       // #98B2CF
    static let aiLight = Color(red: 90 / 255, green: 99 / 255, blue: 134 / 255)          // #5A6386
    static let aiDark = Color(red: 175 / 255, green: 182 / 255, blue: 207 / 255)         // #AFB6CF

    // 暖墨与暖灰文字
    static let textPrimaryLight = Color(red: 36 / 255, green: 33 / 255, blue: 29 / 255)  // #24211D
    static let textPrimaryDark = Color(red: 244 / 255, green: 241 / 255, blue: 236 / 255) // #F4F1EC
    static let textSecondaryLight = Color(red: 107 / 255, green: 101 / 255, blue: 93 / 255) // #6B655D
    static let textSecondaryDark = Color(red: 158 / 255, green: 153 / 255, blue: 144 / 255)  // #9E9990
    static let textTertiaryLight = Color(red: 154 / 255, green: 147 / 255, blue: 137 / 255)  // #9A9389
    static let textTertiaryDark = Color(red: 104 / 255, green: 100 / 255, blue: 94 / 255)    // #68645E

    // 细线与轨道
    static let hairlineLight = Color(red: 231 / 255, green: 224 / 255, blue: 212 / 255)  // #E7E0D4
    static let hairlineDark = Color.white.opacity(0.09)
    static let trackLight = Color(red: 234 / 255, green: 227 / 255, blue: 216 / 255)     // #EAE3D8
    static let trackDark = Color(red: 38 / 255, green: 40 / 255, blue: 46 / 255)         // #26282E

    // 睡眠分期双模校准色板（浅色暖纸底高对比，深色低刺眼夜光）
    static func sleepDeep(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 76 / 255, green: 117 / 255, blue: 196 / 255)   // #4C75C4
            : Color(red: 41 / 255, green: 74 / 255, blue: 138 / 255)    // #294A8A
    }

    static func sleepCore(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 125 / 255, green: 166 / 255, blue: 232 / 255)  // #7DA6E8
            : Color(red: 91 / 255, green: 136 / 255, blue: 201 / 255)   // #5B88C9
    }

    static func sleepREM(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 181 / 255, green: 211 / 255, blue: 240 / 255)  // #B5D3F0
            : Color(red: 153 / 255, green: 188 / 255, blue: 224 / 255)  // #99BCE0
    }

    static func sleepAwake(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 227 / 255, green: 138 / 255, blue: 110 / 255)  // #E38A6E
            : Color(red: 217 / 255, green: 120 / 255, blue: 91 / 255)   // #D9785B
    }

    static func sleepBar(for colorScheme: ColorScheme, isToday: Bool) -> Color {
        if colorScheme == .dark {
            return isToday
                ? Color(red: 141 / 255, green: 182 / 255, blue: 240 / 255)
                : Color(red: 83 / 255, green: 124 / 255, blue: 199 / 255)
        }
        return isToday
            ? Color(red: 34 / 255, green: 68 / 255, blue: 130 / 255)
            : Color(red: 58 / 255, green: 100 / 255, blue: 171 / 255)
    }

    static func heatmap(level: Int, colorScheme: ColorScheme) -> Color {
        let clamped = min(4, max(0, level))
        if colorScheme == .dark {
            switch clamped {
            case 0: return Color(red: 36 / 255, green: 38 / 255, blue: 43 / 255)
            case 1: return Color(red: 43 / 255, green: 66 / 255, blue: 91 / 255)
            case 2: return Color(red: 58 / 255, green: 99 / 255, blue: 138 / 255)
            case 3: return Color(red: 82 / 255, green: 134 / 255, blue: 181 / 255)
            default: return Color(red: 137 / 255, green: 184 / 255, blue: 227 / 255)
            }
        }
        switch clamped {
        case 0: return Color(red: 239 / 255, green: 236 / 255, blue: 230 / 255)
        case 1: return Color(red: 212 / 255, green: 226 / 255, blue: 240 / 255)
        case 2: return Color(red: 164 / 255, green: 194 / 255, blue: 220 / 255)
        case 3: return Color(red: 107 / 255, green: 152 / 255, blue: 189 / 255)
        default: return Color(red: 55 / 255, green: 97 / 255, blue: 132 / 255)
        }
    }

    static func bodyLoadColor(tierRaw: String, colorScheme: ColorScheme) -> Color {
        switch tierRaw {
        case "relax", "relaxed": return success(for: colorScheme)
        case "tense": return warning(for: colorScheme)
        case "high": return error(for: colorScheme)
        default:
            return colorScheme == .dark
                ? Color(red: 144 / 255, green: 164 / 255, blue: 184 / 255)
                : Color(red: 91 / 255, green: 112 / 255, blue: 135 / 255)
        }
    }

    static func warning(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? warningDark : warningLight
    }

    static func successSubtle(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? successDark.opacity(0.16) : successLight.opacity(0.11)
    }

    static func warningSubtle(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? warningDark.opacity(0.16) : warningLight.opacity(0.12)
    }

    static func innerHighlight(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.95)
    }

    static func keyBorder(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color(red: 36 / 255, green: 31 / 255, blue: 24 / 255).opacity(0.14)
    }

    static func tickColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : Color(red: 36 / 255, green: 31 / 255, blue: 24 / 255).opacity(0.15)
    }

    static func background(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? backgroundDark : backgroundLight
    }

    static func inset(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? insetDark : insetLight
    }

    static func hairline(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hairlineDark : hairlineLight
    }

    static func primary(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? actionDark : actionLight
    }

    static func primarySubtle(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? actionDark.opacity(0.16) : actionLight.opacity(0.10)
    }

    static func success(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? successDark : successLight
    }

    static func error(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? errorDark : errorLight
    }

    static func errorSubtle(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? errorDark.opacity(0.16) : errorLight.opacity(0.11)
    }

    static func info(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? infoDark : infoLight
    }

    static func infoSubtle(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? infoDark.opacity(0.15) : infoLight.opacity(0.11)
    }

    static func ai(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? aiDark : aiLight
    }

    static func textPrimary(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? textPrimaryDark : textPrimaryLight
    }

    static func textSecondary(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? textSecondaryDark : textSecondaryLight
    }

    static func textTertiary(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? textTertiaryDark : textTertiaryLight
    }

    static func progressTrack(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? trackDark : trackLight
    }

    /// #RRGGBB → Color（账本分类色与纪念日主题色；解析失败回退品牌橙）
    static func color(fromHex hex: String, colorScheme: ColorScheme) -> Color {
        var sanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if sanitized.hasPrefix("#") { sanitized.removeFirst() }
        guard sanitized.count == 6,
              let value = UInt64(sanitized, radix: 16) else {
            return primary(for: colorScheme)
        }
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        return Color(red: red, green: green, blue: blue)
    }
}

// MARK: - Typography

enum HoloWidgetTypography {
    static func serif(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

// MARK: - Timeline Entry

struct HoloWidgetEntry<T>: TimelineEntry {
    let date: Date
    let value: T
    let entitlement: HoloWidgetEntitlementSnapshot
}

func widgetEntitlement(for context: TimelineProviderContext) -> HoloWidgetEntitlementSnapshot {
    if context.isPreview { return .plusPreview() }
    return HoloWidgetSnapshotStore().readEntitlement() ?? .free()
}

/// 跨天刷新时间点：取常规间隔与次日 00:02 较早者
func nextWidgetRefreshDate(from now: Date = Date(), interval: TimeInterval) -> Date {
    var refreshAt = now.addingTimeInterval(interval)
    if let nextMidnight = Calendar.current.nextDate(
        after: now,
        matching: DateComponents(hour: 0, minute: 2),
        matchingPolicy: .nextTime
    ) {
        refreshAt = min(refreshAt, nextMidnight)
    }
    return refreshAt
}

// MARK: - 壳层（纯纸本底）

extension View {
    func holoWidgetBackground(colorScheme: ColorScheme) -> some View {
        containerBackground(for: .widget) {
            ZStack {
                HoloWidgetBrand.background(for: colorScheme)
                VStack {
                    LinearGradient(
                        colors: [HoloWidgetBrand.innerHighlight(for: colorScheme), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 1.5)
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    func holoLockedWidgetBackground(family: WidgetFamily, colorScheme: ColorScheme) -> some View {
        #if os(iOS)
        if family == .accessoryCircular || family == .accessoryRectangular || family == .accessoryInline {
            containerBackground(for: .widget) { Color.clear }
        } else {
            holoWidgetBackground(colorScheme: colorScheme)
        }
        #else
        holoWidgetBackground(colorScheme: colorScheme)
        #endif
    }
}

/// 0.5pt 暖灰细线分隔（无卡分层骨架）
struct HoloWidgetHairline: View {
    let colorScheme: ColorScheme
    var vertical: Bool = false

    var body: some View {
        Rectangle()
            .fill(HoloWidgetBrand.hairline(for: colorScheme))
            .frame(width: vertical ? 0.5 : nil, height: vertical ? nil : 0.5)
    }
}

// MARK: - 纸匣仪轨共享原语（信号点 / 物理按键 / 精密游标尺 / 睡眠分期色带）

/// 6pt 语义信号点（替代大面积铺底色块）
struct HoloWidgetSignalDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
    }
}

enum HoloWidgetKeyStyle {
    case secondary
    case primary
    case success
    case danger
}

/// 物理阻尼按键容器（来自方向 A 精密仪表点睛：微立体渐变 + 顶部 1pt 高光 + 细边框）
struct HoloWidgetTactileKey<Content: View>: View {
    let style: HoloWidgetKeyStyle
    let colorScheme: ColorScheme
    var cornerRadius: CGFloat = 9
    var isDisabled: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .foregroundStyle(foregroundColor)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundGradient)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.8)
            )
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(LinearGradient(colors: [topSheenColor, .clear], startPoint: .top, endPoint: .bottom))
                    .frame(height: 2)
                    .padding(.horizontal, 1.5)
                    .padding(.top, 0.5)
                    .allowsHitTesting(false)
            }
            .opacity(isDisabled ? 0.34 : 1.0)
    }

    private var foregroundColor: Color {
        switch style {
        case .secondary: return HoloWidgetBrand.textPrimary(for: colorScheme)
        case .primary, .success, .danger: return .white
        }
    }

    private var backgroundGradient: LinearGradient {
        switch style {
        case .secondary:
            let top = colorScheme == .dark ? Color(red: 42 / 255, green: 44 / 255, blue: 51 / 255) : Color.white
            let bottom = colorScheme == .dark ? Color(red: 31 / 255, green: 33 / 255, blue: 39 / 255) : Color(red: 239 / 255, green: 232 / 255, blue: 221 / 255)
            return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
        case .primary:
            let top = colorScheme == .dark ? Color(red: 245 / 255, green: 115 / 255, blue: 67 / 255) : Color(red: 232 / 255, green: 94 / 255, blue: 43 / 255)
            let bottom = colorScheme == .dark ? Color(red: 218 / 255, green: 82 / 255, blue: 32 / 255) : Color(red: 206 / 255, green: 70 / 255, blue: 24 / 255)
            return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
        case .success:
            let top = colorScheme == .dark ? Color(red: 77 / 255, green: 152 / 255, blue: 106 / 255) : Color(red: 63 / 255, green: 125 / 255, blue: 86 / 255)
            let bottom = colorScheme == .dark ? Color(red: 56 / 255, green: 117 / 255, blue: 80 / 255) : Color(red: 47 / 255, green: 98 / 255, blue: 66 / 255)
            return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
        case .danger:
            let top = colorScheme == .dark ? Color(red: 217 / 255, green: 95 / 255, blue: 83 / 255) : Color(red: 201 / 255, green: 77 / 255, blue: 65 / 255)
            let bottom = colorScheme == .dark ? Color(red: 183 / 255, green: 69 / 255, blue: 58 / 255) : Color(red: 169 / 255, green: 56 / 255, blue: 46 / 255)
            return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
        }
    }

    private var borderColor: Color {
        switch style {
        case .secondary: return HoloWidgetBrand.keyBorder(for: colorScheme)
        case .primary, .success, .danger: return Color.black.opacity(colorScheme == .dark ? 0.16 : 0.12)
        }
    }

    private var topSheenColor: Color {
        switch style {
        case .secondary: return colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.95)
        case .primary, .success, .danger: return Color.white.opacity(0.28)
        }
    }
}

/// 精密直线游标标尺（带细竖刻度与实体时间游标，替代占位大圆环）
struct HoloWidgetPrecisionRuler: View {
    let progress: Double
    let markerFraction: Double?
    let fillColor: Color
    let markerLabel: String?
    let colorScheme: ColorScheme
    var trackHeight: CGFloat = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let clampedProgress = min(1, max(0, progress))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: trackHeight / 2, style: .continuous)
                        .fill(HoloWidgetBrand.progressTrack(for: colorScheme))
                        .frame(height: trackHeight)

                    if clampedProgress > 0.005 {
                        RoundedRectangle(cornerRadius: trackHeight / 2, style: .continuous)
                            .fill(fillColor)
                            .frame(width: max(trackHeight, width * clampedProgress), height: trackHeight)
                    }

                    // 11 条精密等距竖刻度
                    HStack(spacing: 0) {
                        ForEach(0..<11, id: \.self) { idx in
                            Rectangle()
                                .fill(HoloWidgetBrand.tickColor(for: colorScheme))
                                .frame(width: 0.75, height: trackHeight)
                            if idx < 10 { Spacer(minLength: 0) }
                        }
                    }
                    .frame(height: trackHeight)

                    if let markerFraction {
                        let clampedMarker = min(0.98, max(0.02, markerFraction))
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(HoloWidgetBrand.textPrimary(for: colorScheme))
                            .frame(width: 2, height: trackHeight + 10)
                            .offset(x: width * clampedMarker - 1)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: trackHeight + 10)

            if let markerLabel, let markerFraction {
                GeometryReader { geo in
                    let width = max(1, geo.size.width)
                    let clamped = min(0.86, max(0.14, markerFraction))
                    Text(markerLabel)
                        .font(.system(size: 9, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(HoloWidgetBrand.textSecondary(for: colorScheme))
                        .lineLimit(1)
                        .position(x: width * clamped, y: 6)
                }
                .frame(height: 12)
            }
        }
    }
}

/// 方向 A：三段式汇总比例条（深睡 / 核心 / REM，最多 3 块平滑胶囊，零碎切）
struct HoloWidgetSleepStageSummaryBar: View {
    let deepPercent: Int
    let corePercent: Int
    let remPercent: Int
    let colorScheme: ColorScheme
    var height: CGFloat = 8
    var lockScreenStyle: Bool = false

    private var entries: [(stage: String, weight: Double)] {
        [
            ("deep", Double(max(0, deepPercent))),
            ("core", Double(max(0, corePercent))),
            ("rem", Double(max(0, remPercent)))
        ].filter { $0.weight > 0 }
    }

    var body: some View {
        let items = entries
        let total = max(1.0, items.reduce(0.0) { $0 + $1.weight })
        GeometryReader { geo in
            let spacing: CGFloat = 2
            let usableWidth = max(1, geo.size.width - CGFloat(max(0, items.count - 1)) * spacing)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(lockScreenStyle ? Color.white.opacity(0.20) : HoloWidgetBrand.progressTrack(for: colorScheme))
                HStack(spacing: spacing) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        Rectangle()
                            .fill(stageColor(item.stage))
                            .frame(width: max(4, usableWidth * CGFloat(item.weight / total)), height: height)
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: height)
    }

    private func stageColor(_ stage: String) -> Color {
        if lockScreenStyle {
            switch stage {
            case "deep": return Color.white
            case "rem": return Color.white.opacity(0.36)
            default: return Color.white.opacity(0.64)
            }
        }
        switch stage {
        case "deep": return HoloWidgetBrand.sleepDeep(for: colorScheme)
        case "rem": return HoloWidgetBrand.sleepREM(for: colorScheme)
        default: return HoloWidgetBrand.sleepCore(for: colorScheme)
        }
    }
}

/// 方向 B：三阶柔和睡眠阶梯（上 REM / 中核心 / 下深睡，滤除短毛刺，纵向透气）
struct HoloWidgetSleepHypnogramView: View {
    let segments: [HoloWidgetSleepStageSegment]
    let colorScheme: ColorScheme
    var height: CGFloat = 28

    private struct Block: Identifiable {
        let id: Int
        let lane: Int // 0 = REM, 1 = Core, 2 = Deep
        let start: Double
        let width: Double
    }

    private var blocks: [Block] {
        let total = segments.reduce(0.0) { $0 + max(0, $1.fraction) }
        guard total > 0 else { return [] }

        // 1. 映射到 3 条轨道（忽略短暂清醒，避免视觉杂乱）
        var raw: [(lane: Int, start: Double, end: Double)] = []
        var cursor = 0.0
        for seg in segments {
            let w = max(0, seg.fraction) / total
            let next = min(1.0, cursor + w)
            if let lane = laneIndex(for: seg.stage), next > cursor {
                raw.append((lane: lane, start: cursor, end: next))
            }
            cursor = next
        }

        // 2. 合并同轨且间隔极短（< 3.5%）的相邻段
        var merged: [(lane: Int, start: Double, end: Double)] = []
        for item in raw {
            if let last = merged.last, last.lane == item.lane, item.start - last.end <= 0.035 {
                merged[merged.count - 1] = (lane: last.lane, start: last.start, end: item.end)
            } else {
                merged.append(item)
            }
        }

        // 3. 滤除极短毛刺（< 4% 宽度），但保证每个出现过的轨道至少保留最长 1 块
        var filtered = merged.filter { ($0.end - $0.start) >= 0.04 }
        for lane in 0...2 {
            if !filtered.contains(where: { $0.lane == lane }),
               let longest = merged.filter({ $0.lane == lane }).max(by: { ($0.end - $0.start) < ($1.end - $1.start) }) {
                filtered.append(longest)
            }
        }

        // 4. 克制上限 9 块，保留最显著波段
        if filtered.count > 9 {
            filtered = Array(
                filtered
                    .sorted { ($0.end - $0.start) > ($1.end - $1.start) }
                    .prefix(9)
            )
        }
        filtered.sort { $0.start < $1.start }

        return filtered.enumerated().map { idx, item in
            Block(id: idx, lane: item.lane, start: item.start, width: max(0.06, item.end - item.start))
        }
    }

    var body: some View {
        let items = blocks
        let barHeight: CGFloat = 5
        let laneColors: [Color] = [
            HoloWidgetBrand.sleepREM(for: colorScheme),
            HoloWidgetBrand.sleepCore(for: colorScheme),
            HoloWidgetBrand.sleepDeep(for: colorScheme)
        ]

        GeometryReader { geo in
            let w = geo.size.width
            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { lane in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(HoloWidgetBrand.hairline(for: colorScheme).opacity(0.55))
                            .frame(height: 0.5)
                        ForEach(items.filter { $0.lane == lane }) { block in
                            let x = w * CGFloat(block.start)
                            let segW = min(w - x, max(8, w * CGFloat(block.width)))
                            Capsule()
                                .fill(laneColors[lane])
                                .frame(width: segW, height: barHeight)
                                .offset(x: x)
                        }
                    }
                    .frame(height: barHeight)
                    if lane < 2 {
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: height)
    }

    private func laneIndex(for stage: String) -> Int? {
        switch stage {
        case "rem": return 0
        case "core": return 1
        case "deep": return 2
        default: return nil
        }
    }
}

/// 语音光球的波浪圆环（品牌核心绘制，保留）
struct OrganicWaveShape: Shape {
    let phase: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let steps = 120

        for step in 0...steps {
            let t = Double(step) / Double(steps)
            let angle = t * 2 * .pi
            let wave = sin(angle * 4 + phase) * 0.08 + cos(angle * 3 - phase) * 0.055
            let radiusX = rect.width * 0.38 * (1 + wave)
            let radiusY = rect.height * 0.36 * (1 - wave * 0.65)
            let point = CGPoint(
                x: center.x + CGFloat(cos(angle) * radiusX),
                y: center.y + CGFloat(sin(angle) * radiusY)
            )

            if step == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }

        path.closeSubpath()
        return path
    }
}

// MARK: - 罗盘圆环

/// 进度圆环；可选「时间流逝」标记点（白点带描边，压在弧上）
struct HoloWidgetRingGauge: View {
    let progress: Double
    let lineWidth: CGFloat
    let trackColor: Color
    let progressColor: Color
    var markerFraction: Double?
    var markerFill: Color = .white

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let radius = (side - lineWidth) / 2
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let clamped = min(max(progress, 0), 1)

            ZStack {
                Circle()
                    .stroke(trackColor, lineWidth: lineWidth)

                if clamped > 0.004 {
                    Circle()
                        .trim(from: 0, to: clamped)
                        .stroke(
                            progressColor,
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                }

                if let fraction = markerFraction {
                    let angle = min(max(fraction, 0), 1) * 2 * .pi - .pi / 2
                    Circle()
                        .fill(markerFill)
                        .frame(width: lineWidth * 0.66, height: lineWidth * 0.66)
                        .overlay(
                            Circle().strokeBorder(trackColor, lineWidth: lineWidth * 0.18)
                        )
                        .position(
                            x: center.x + radius * CGFloat(cos(angle)),
                            y: center.y + radius * CGFloat(sin(angle))
                        )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// 270° 仪表弧（目标进度用）
struct HoloWidgetSpeedometerGauge: View {
    let progress: Double
    let lineWidth: CGFloat
    let trackColor: Color
    let progressColor: Color

    var body: some View {
        let clamped = min(max(progress, 0), 1)
        return ZStack {
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(trackColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(135))

            if clamped > 0.004 {
                Circle()
                    .trim(from: 0, to: 0.75 * clamped)
                    .stroke(progressColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(135))
            }
        }
    }
}

// MARK: - 锁定态（非 Plus，点击直达订阅页 holo://plus）

struct HoloLockedWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    private let plusURL = URL(string: "holo://plus")!

    var body: some View {
        switch family {
        #if os(iOS)
        case .accessoryCircular:
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.28), lineWidth: 2)
                    .padding(2)
                Image(systemName: "lock.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .widgetURL(plusURL)
            .widgetAccentable()
        case .accessoryRectangular:
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 12, weight: .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(localized: "Holo Plus"))
                        .font(.system(size: 11.5, weight: .bold))
                    Text(String(localized: "打开 Holo 升级使用"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(plusURL)
            .widgetAccentable()
        #endif
        default:
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("HOLO PLUS")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(HoloWidgetBrand.primary(for: colorScheme))
                    Spacer()
                    Image(systemName: "lock")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HoloWidgetBrand.textTertiary(for: colorScheme))
                }

                Spacer(minLength: 0)

                Text(family == .systemSmall ? "桌面与负一屏\n数据小组件" : "升级 Holo Plus，解锁全套桌面与负一屏数据小组件")
                    .font(HoloWidgetTypography.serif(family == .systemSmall ? 15 : 16, weight: .bold))
                    .foregroundStyle(HoloWidgetBrand.textPrimary(for: colorScheme))
                    .lineSpacing(3)

                Spacer(minLength: 0)

                Text("升级 Holo Plus →")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(HoloWidgetBrand.primary(for: colorScheme))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(family == .systemSmall ? 14 : 16)
            .widgetURL(plusURL)
        }
    }
}

// MARK: - 图标（emoji / SF Symbol 双轨）

enum HoloWidgetIconText {
    @ViewBuilder
    static func icon(_ name: String, size: CGFloat) -> some View {
        let isEmoji = name.unicodeScalars.contains { !$0.isASCII }
        if isEmoji {
            Text(name)
                .font(.system(size: size))
        } else {
            Image(systemName: name)
                .font(.system(size: size * 0.88, weight: .medium))
        }
    }
}

// MARK: - 待办优先级标签（新四象限 P1/P2/P3 + 逾期）

struct HoloWidgetTodoPriorityTag: View {
    let item: HoloWidgetTodoItem
    let colorScheme: ColorScheme

    var body: some View {
        if item.isOverdue {
            badge(text: String(localized: "逾期"), fg: HoloWidgetBrand.error(for: colorScheme), bg: HoloWidgetBrand.errorSubtle(for: colorScheme))
        } else if let tag = resolvedTag {
            switch tag {
            case "P1":
                badge(text: "P1", fg: HoloWidgetBrand.primary(for: colorScheme), bg: HoloWidgetBrand.primarySubtle(for: colorScheme))
            case "P2":
                badge(text: "P2", fg: HoloWidgetBrand.info(for: colorScheme), bg: HoloWidgetBrand.infoSubtle(for: colorScheme))
            default:
                badge(text: tag, fg: HoloWidgetBrand.textSecondary(for: colorScheme), bg: HoloWidgetBrand.inset(for: colorScheme))
            }
        }
    }

    private var resolvedTag: String? {
        if let tag = item.priorityTag, !tag.isEmpty { return tag }
        switch item.priority {
        case 3, 2: return "P1"
        case 1: return "P2"
        default: return nil
        }
    }

    private func badge(text: String, fg: Color, bg: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(bg))
    }
}

// MARK: - 文案格式化

extension Double {
    var currencyText: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencySymbol = "¥"
        formatter.maximumFractionDigits = self.rounded() == self ? 0 : 2
        return formatter.string(from: NSNumber(value: self)) ?? "¥0"
    }
}

extension Date {
    var widgetDateText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy.MM.dd"
        return formatter.string(from: self)
    }

    /// "12月2日"
    var widgetMonthDayCN: String {
        let comps = Calendar.current.dateComponents([.month, .day], from: self)
        guard let m = comps.month, let d = comps.day else { return "" }
        return "\(m)月\(d)日"
    }

    /// "周三"
    var widgetWeekdayCN: String {
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let idx = Calendar.current.component(.weekday, from: self) - 1
        return (0..<names.count).contains(idx) ? names[idx] : ""
    }
}
