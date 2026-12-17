//
//  HoloStrongReminderLiveActivity.swift
//  HoloWidgets
//
//  iOS 26 强提醒（AlarmKit）贪睡倒计时的锁屏卡片与灵动岛。
//

#if os(iOS) && canImport(AlarmKit)
import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

private enum StrongReminderActivityColor {
    static let card = Color(red: 0x26 / 255, green: 0x21 / 255, blue: 0x1C / 255)
    static let title = Color(red: 0xF5 / 255, green: 0xF1 / 255, blue: 0xEA / 255)
    static let accent = Color(red: 244 / 255, green: 109 / 255, blue: 56 / 255)
}

@available(iOS 26.0, *)
struct HoloStrongReminderLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<StrongReminderAlarmMetadata>.self) { context in
            lockScreenView(context: context)
                .activityBackgroundTint(StrongReminderActivityColor.card)
                .activitySystemActionForegroundColor(StrongReminderActivityColor.accent)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(StrongReminderActivityColor.accent)
                            .frame(width: 8, height: 8)
                        Text("强提醒")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(StrongReminderActivityColor.accent)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    countdownLabel(state: context.state)
                        .font(.system(size: 16, weight: .semibold).monospacedDigit())
                        .foregroundStyle(StrongReminderActivityColor.accent)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.attributes.metadata?.title ?? "Holo 强提醒")
                        .font(.headline)
                        .foregroundStyle(StrongReminderActivityColor.title)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Circle()
                    .fill(StrongReminderActivityColor.accent)
                    .frame(width: 8, height: 8)
            } compactTrailing: {
                countdownLabel(state: context.state)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(StrongReminderActivityColor.accent)
            } minimal: {
                Circle()
                    .fill(StrongReminderActivityColor.accent)
                    .frame(width: 8, height: 8)
            }
            .keylineTint(StrongReminderActivityColor.accent)
        }
    }

    @ViewBuilder
    private func lockScreenView(
        context: ActivityViewContext<AlarmAttributes<StrongReminderAlarmMetadata>>
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("HOLO · 强提醒")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(StrongReminderActivityColor.accent)

                Text(context.attributes.metadata?.title ?? "强提醒")
                    .font(.headline)
                    .foregroundStyle(StrongReminderActivityColor.title)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            countdownLabel(state: context.state)
                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                .foregroundStyle(StrongReminderActivityColor.title)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func countdownLabel(state: AlarmPresentationState) -> some View {
        switch state.mode {
        case .countdown(let countdown):
            Text(timerInterval: countdown.startDate...max(countdown.fireDate, countdown.startDate.addingTimeInterval(1)), countsDown: true)
        case .alert(let alert):
            Text(String(format: "%02d:%02d", alert.time.hour, alert.time.minute))
        case .paused(let paused):
            let remaining = max(0, Int(paused.totalCountdownDuration - paused.previouslyElapsedDuration))
            Text(String(format: "%02d:%02d", remaining / 60, remaining % 60))
        @unknown default:
            Text("00:00")
        }
    }
}
#endif
