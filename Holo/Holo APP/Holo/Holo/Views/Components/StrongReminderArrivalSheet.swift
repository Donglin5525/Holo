//
//  StrongReminderArrivalSheet.swift
//  Holo
//
//  点开 iOS 26 强提醒进入 Holo 后的直达闭环浮层：
//  一键完成打卡 / 标记任务已完成，或直接顺延 10 分钟再响。
//

import SwiftUI

struct StrongReminderArrivalSheet: View {

    let payload: StrongReminderArrivalPayload
    let onDismiss: () -> Void

    @State private var isCompleted = false

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            Text("\(payload.scheduledTimeText) 强提醒")
                .holoText(.metadata)
                .fontWeight(.semibold)
                .foregroundStyle(Color.holoToolAction)
                .monospacedDigit()

            Text(payload.title)
                .font(.custom("HoloNoteSerif-Bold", size: 22))
                .foregroundStyle(Color.holoToolText)
                .fixedSize(horizontal: false, vertical: true)

            if let detail = detailLine {
                Text(detail)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            HStack(spacing: HoloSpacing.sm) {
                Button {
                    performComplete()
                } label: {
                    Text(primaryButtonTitle)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(HoloPrimaryButtonStyle(isCapsule: false, fillsWidth: true))
                .disabled(isCompleted)

                Button("10 分钟后再响") {
                    Task {
                        await StrongReminderScheduler.shared.scheduleQuickSnooze(for: payload, minutes: 10)
                        onDismiss()
                    }
                }
                .buttonStyle(HoloSecondaryButtonStyle(isCapsule: false, fillsWidth: false))
            }
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, HoloSpacing.lg)
        .padding(.bottom, HoloSpacing.md)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents([.height(250)])
        .presentationDragIndicator(.visible)
    }

    private var primaryButtonTitle: String {
        if isCompleted {
            return payload.kind == .habit ? String(localized: "已打卡") : String(localized: "已完成")
        }
        return payload.kind == .habit ? String(localized: "完成打卡") : String(localized: "标记已完成")
    }

    private var detailLine: String? {
        switch payload.kind {
        case .habit:
            if let habit = HabitRepository.shared.getActiveHabits().first(where: { $0.id == payload.entityID }) {
                let streak = HabitRepository.shared.calculateStreakInfo(for: habit).value
                return streak >= 1 ? String(localized: "连续 \(streak) 天") : String(localized: "习惯")
            }
            return String(localized: "习惯")
        case .task:
            if let task = TodoRepository.shared.activeTasks.first(where: { $0.id == payload.entityID }),
               let dueDate = task.dueDate {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.dateFormat = "M月d日 HH:mm 截止"
                return formatter.string(from: dueDate)
            }
            return String(localized: "任务")
        }
    }

    private func performComplete() {
        switch payload.kind {
        case .habit:
            if let habit = HabitRepository.shared.getActiveHabits().first(where: { $0.id == payload.entityID }),
               !HabitRepository.shared.isTodayCompleted(for: habit) {
                _ = try? HabitRepository.shared.toggleCheckIn(for: habit, analyticsSource: "strong_reminder")
            }
        case .task:
            if let task = TodoRepository.shared.activeTasks.first(where: { $0.id == payload.entityID }),
               !task.completed {
                try? TodoRepository.shared.completeTask(task)
            }
        }
        isCompleted = true
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            onDismiss()
        }
    }
}
