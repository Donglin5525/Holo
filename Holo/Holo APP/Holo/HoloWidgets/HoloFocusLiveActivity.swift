//
//  HoloFocusLiveActivity.swift
//  HoloWidgets
//
//  专注的锁屏卡片与灵动岛（紧凑 / 展开 / 极简）。
//  系统只让「倒计时文字」与「时间区间进度条」自己走，所以图形部分只放静态小符号；
//  休息态统一墨蓝，一屏只有一处朱砂。方案：docs/habits/plans/2026-12-04-专注模块实施方案.md
//

#if os(iOS)
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

// MARK: - 固定色（锁屏卡片恒为暗底，不随系统明暗翻转）

private enum FocusActivityColor {
    static let card = Color(red: 0x26 / 255, green: 0x21 / 255, blue: 0x1C / 255)
    static let moon = Color(red: 0xF2 / 255, green: 0xE8 / 255, blue: 0xD2 / 255)
    static let rest = Color(red: 0xA9 / 255, green: 0xB8 / 255, blue: 0xCC / 255)
    static let focus = Color(red: 244 / 255, green: 109 / 255, blue: 56 / 255)
}

private extension FocusActivityAttributes.ContentState {
    var accent: Color { isRest ? FocusActivityColor.rest : FocusActivityColor.focus }
    var phaseTitle: LocalizedStringKey { isRest ? "休息" : "专注" }
    var range: ClosedRange<Date> { startDate...max(endDate, startDate.addingTimeInterval(1)) }

    var pausedClock: String {
        String(format: "%02d:%02d", pausedRemainingSeconds / 60, pausedRemainingSeconds % 60)
    }
}

// MARK: - 倒计时文字与进度线

private struct FocusCountdown: View {
    let state: FocusActivityAttributes.ContentState
    var size: CGFloat
    var color: Color = FocusActivityColor.moon

    var body: some View {
        Group {
            if state.isPaused {
                Text(state.pausedClock)
            } else {
                Text(timerInterval: state.range, pauseTime: nil, countsDown: true, showsHours: false)
            }
        }
        .font(.system(size: size, weight: .semibold, design: .serif))
        .monospacedDigit()
        .foregroundStyle(color)
        .multilineTextAlignment(.leading)
    }
}

private struct FocusProgressLine: View {
    let state: FocusActivityAttributes.ContentState

    var body: some View {
        Group {
            if state.isPaused {
                ProgressView(value: Double(state.totalSeconds - state.pausedRemainingSeconds), total: Double(max(state.totalSeconds, 1)))
            } else {
                ProgressView(timerInterval: state.range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            }
        }
        .progressViewStyle(.linear)
        .tint(state.accent)
    }
}

// MARK: - 静态小符号（五款意向各一个）

private struct FocusSymbol: View {
    let themeRaw: String
    let accent: Color
    var size: CGFloat = 20

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let ink = FocusActivityColor.moon
            switch themeRaw {
            case "incense":
                var stick = Path(); stick.move(to: CGPoint(x: w / 2, y: h * 0.28)); stick.addLine(to: CGPoint(x: w / 2, y: h * 0.95))
                ctx.stroke(stick, with: .color(ink), lineWidth: 1.6)
                ctx.fill(Path(ellipseIn: CGRect(x: w / 2 - 2.8, y: h * 0.28 - 2.8, width: 5.6, height: 5.6)), with: .color(accent))
            case "ink":
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.1, y: h * 0.1, width: w * 0.8, height: h * 0.8)), with: .color(ink.opacity(0.85)))
                ctx.fill(Path(ellipseIn: CGRect(x: w / 2 - 2.2, y: h / 2 - 2.2, width: 4.4, height: 4.4)), with: .color(accent))
            case "tide":
                for (i, op) in [(0.0, 1.0), (1.0, 0.5)] {
                    var wave = Path()
                    let y = h * (0.45 + 0.28 * i)
                    wave.move(to: CGPoint(x: 0, y: y))
                    wave.addQuadCurve(to: CGPoint(x: w / 2, y: y), control: CGPoint(x: w / 4, y: y - 5))
                    wave.addQuadCurve(to: CGPoint(x: w, y: y), control: CGPoint(x: w * 0.75, y: y + 5))
                    ctx.stroke(wave, with: .color(ink.opacity(op)), lineWidth: 1.3)
                }
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.68, y: h * 0.12, width: 4, height: 4)), with: .color(accent))
            case "ring":
                for (r, op) in [(0.16, 0.7), (0.32, 0.55)] {
                    ctx.stroke(Path(ellipseIn: CGRect(x: w * (0.5 - r), y: h * (0.5 - r), width: w * 2 * r, height: h * 2 * r)), with: .color(ink.opacity(op)), lineWidth: 1)
                }
                var arc = Path()
                arc.addArc(center: CGPoint(x: w / 2, y: h / 2), radius: w * 0.46, startAngle: .degrees(-90), endAngle: .degrees(160), clockwise: false)
                ctx.stroke(arc, with: .color(accent), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            default: // moon
                ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.06, y: h * 0.06, width: w * 0.88, height: h * 0.88)), with: .color(ink.opacity(0.5)), lineWidth: 1)
                var half = Path()
                half.addArc(center: CGPoint(x: w / 2, y: h / 2), radius: w * 0.44, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                half.closeSubpath()
                ctx.fill(half, with: .color(accent == FocusActivityColor.rest ? FocusActivityColor.rest : ink))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 按钮（暂停·继续 / 放下·跳过休息）

private struct FocusActivityButtons: View {
    let state: FocusActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 26) {
            Button(intent: FocusTogglePauseIntent()) {
                label(state.isPaused ? "继续" : "暂停", opacity: 0.7)
            }
            Button(intent: FocusGiveUpIntent()) {
                label(state.isRest ? "跳过休息" : "放下", opacity: 1)
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.plain)
    }

    private func label(_ key: LocalizedStringKey, opacity: Double) -> some View {
        Text(key)
            .font(.system(size: 14))
            .foregroundStyle(FocusActivityColor.moon.opacity(opacity))
            .padding(.bottom, 2)
            .overlay(alignment: .bottom) { Rectangle().fill(FocusActivityColor.moon.opacity(0.3)).frame(height: 1) }
    }
}

// MARK: - 锁屏卡片

private struct FocusLockScreenView: View {
    let state: FocusActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                FocusSymbol(themeRaw: state.themeRaw, accent: state.accent, size: 18)
                Text(state.phaseTitle)
                Spacer()
                Text(state.title).lineLimit(1)
            }
            .font(.system(size: 12))
            .foregroundStyle(FocusActivityColor.moon.opacity(0.7))

            HStack(alignment: .firstTextBaseline) {
                FocusCountdown(state: state, size: 40)
                Spacer()
                Text(state.isPaused ? String(localized: "已暂停") : (state.isRest ? String(localized: "休息后可再来一个") : String(localized: "专注中")))
                    .font(.system(size: 12))
                    .foregroundStyle(FocusActivityColor.moon.opacity(0.6))
            }
            FocusProgressLine(state: state)
            FocusActivityButtons(state: state)
        }
        .padding(16)
    }
}

// MARK: - Widget

struct HoloFocusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FocusActivityAttributes.self) { context in
            FocusLockScreenView(state: context.state)
                .activityBackgroundTint(FocusActivityColor.card.opacity(0.92))
                .activitySystemActionForegroundColor(FocusActivityColor.moon)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        FocusSymbol(themeRaw: s.themeRaw, accent: s.accent, size: 18)
                        Text(s.phaseTitle).font(.system(size: 12)).foregroundStyle(FocusActivityColor.moon.opacity(0.75))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(s.title).font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(FocusActivityColor.moon.opacity(0.75))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        FocusCountdown(state: s, size: 34, color: s.isRest ? FocusActivityColor.rest : FocusActivityColor.moon)
                        FocusProgressLine(state: s)
                        FocusActivityButtons(state: s)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                FocusSymbol(themeRaw: s.themeRaw, accent: s.accent, size: 18)
            } compactTrailing: {
                FocusCountdown(state: s, size: 14, color: s.accent)
                    .frame(maxWidth: 52)
            } minimal: {
                FocusSymbol(themeRaw: s.themeRaw, accent: s.accent, size: 18)
            }
            .keylineTint(s.accent)
        }
    }
}
#endif
