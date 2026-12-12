//
//  HoloWidgetChrome.swift
//  HoloWidgets
//
//  纸本高审美设计语言（对齐 2026-11-24 反 AI 味减法红线）：
//  米白纸底 / 炭黑深色、0.5pt 暖灰细线、一卡一橙、双轨排印（衬线 + 等宽无衬线）。
//

import SwiftUI
import WidgetKit

// MARK: - Brand Tokens（对齐 Holo Tool 纸本色板）

enum HoloWidgetBrand {
    // 壳层纸底
    static let backgroundLight = Color(red: 253 / 255, green: 252 / 255, blue: 248 / 255) // #FDFCF8
    static let backgroundDark = Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255)    // #0E0E10

    // 轻底色（仅用于可点击操作药丸/快捷按钮，不套常规列表卡）
    static let insetLight = Color(red: 247 / 255, green: 241 / 255, blue: 234 / 255)     // #F7F1EA
    static let insetDark = Color(red: 38 / 255, green: 38 / 255, blue: 41 / 255)         // #262629

    // 品牌朱砂橙（一卡一橙点睛）
    static let actionLight = Color(red: 234 / 255, green: 88 / 255, blue: 12 / 255)      // #EA580C
    static let actionDark = Color(red: 255 / 255, green: 138 / 255, blue: 92 / 255)      // #FF8A5C

    // 降饱和纸本语义色（2026-11-21 统一色板）
    static let successLight = Color(red: 58 / 255, green: 110 / 255, blue: 77 / 255)     // #3A6E4D
    static let successDark = Color(red: 134 / 255, green: 195 / 255, blue: 153 / 255)    // #86C399
    static let errorLight = Color(red: 168 / 255, green: 67 / 255, blue: 47 / 255)       // #A8432F
    static let errorDark = Color(red: 237 / 255, green: 164 / 255, blue: 155 / 255)      // #EDA49B
    static let infoLight = Color(red: 64 / 255, green: 84 / 255, blue: 107 / 255)        // #40546B
    static let infoDark = Color(red: 165 / 255, green: 185 / 255, blue: 207 / 255)       // #A5B9CF
    static let aiLight = Color(red: 90 / 255, green: 99 / 255, blue: 134 / 255)          // #5A6386
    static let aiDark = Color(red: 175 / 255, green: 182 / 255, blue: 207 / 255)         // #AFB6CF

    // 暖墨与暖灰文字
    static let textPrimaryLight = Color(red: 51 / 255, green: 51 / 255, blue: 51 / 255)  // #333333
    static let textPrimaryDark = Color(red: 245 / 255, green: 245 / 255, blue: 245 / 255) // #F5F5F5
    static let textSecondaryLight = Color(red: 110 / 255, green: 110 / 255, blue: 110 / 255) // #6E6E6E
    static let textSecondaryDark = Color(red: 168 / 255, green: 168 / 255, blue: 168 / 255)  // #A8A8A8
    static let textTertiaryLight = Color(red: 154 / 255, green: 149 / 255, blue: 142 / 255)  // #9A958E
    static let textTertiaryDark = Color(red: 118 / 255, green: 118 / 255, blue: 122 / 255)   // #76767A

    // 细线与轨道
    static let hairlineLight = Color(red: 233 / 255, green: 228 / 255, blue: 218 / 255)  // #E9E4DA
    static let hairlineDark = Color(red: 48 / 255, green: 48 / 255, blue: 52 / 255)      // #303034
    static let trackLight = Color(red: 236 / 255, green: 230 / 255, blue: 220 / 255)     // #ECE6DC
    static let trackDark = Color(red: 44 / 255, green: 44 / 255, blue: 48 / 255)         // #2C2C30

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
            HoloWidgetBrand.background(for: colorScheme)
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
