//
//  StrongReminderSettingsView.swift
//  Holo
//
//  通知设置 → 强提醒（iOS 26）全局配置页 + 可复用开关行与底锚定权限引导。
//  严格遵循纸本无卡规范（米白底 + 0.5pt 暖灰细线 + 一页一橙）。
//

import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

// MARK: - 强提醒全局配置页

struct StrongReminderSettingsView: View {

    @ObservedObject private var scheduler = StrongReminderScheduler.shared
    @ObservedObject private var store = StrongReminderStore.shared
    @ObservedObject private var todoRepo = TodoRepository.shared

    @State private var activeHabits: [Habit] = []

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                authorizationSection
                HoloHairlineDivider()
                ringtoneSection
                HoloHairlineDivider()
                snoozeSection
                HoloHairlineDivider()
                activeItemsSection
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.bottom, HoloSpacing.xl)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle("强提醒")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            scheduler.refreshAuthorizationStatus()
            reloadHabits()
        }
        .onReceive(NotificationCenter.default.publisher(for: .habitDataDidChange)) { _ in
            reloadHabits()
        }
        .onDisappear {
            scheduler.stopPreview()
        }
    }

    // MARK: - 1. 系统闹钟权限

    private var authorizationSection: some View {
        HStack(spacing: HoloSpacing.sm) {
            Text("系统闹钟权限")
                .holoText(.body)
                .foregroundStyle(Color.holoToolText)

            Spacer()

            switch scheduler.authorizationStatus {
            case .authorized:
                Text("已开启")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolSuccess)
            case .notDetermined:
                Button("开启") {
                    Task {
                        _ = await scheduler.requestAuthorization()
                    }
                }
                .buttonStyle(HoloGhostLinkButtonStyle(emphasis: .accent))
            case .denied:
                Button("去系统设置") {
                    openSystemSettings()
                }
                .buttonStyle(HoloGhostLinkButtonStyle(emphasis: .accent))
            case .unsupported:
                Text("需 iOS 26")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .frame(minHeight: 52)
    }

    // MARK: - 2. 提示铃声

    private var ringtoneSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            Text("提示铃声")
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
                .padding(.top, HoloSpacing.lg)
                .padding(.bottom, HoloSpacing.xs)

            ForEach(Array(StrongReminderRingtone.allCases.enumerated()), id: \.element.id) { index, option in
                Button {
                    selectRingtone(option)
                } label: {
                    HStack {
                        Text(option.displayName)
                            .holoText(.body)
                            .foregroundStyle(Color.holoToolText)

                        Spacer()

                        if store.ringtone == option {
                            Image(systemName: "checkmark")
                                .holoIconSize(.sm, weight: .semibold)
                                .foregroundStyle(Color.holoToolAction)
                        }
                    }
                    .frame(minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if index < StrongReminderRingtone.allCases.count - 1 {
                    HoloHairlineDivider()
                }
            }
        }
        .padding(.bottom, HoloSpacing.sm)
    }

    // MARK: - 3. 默认稍后提醒间隔

    private var snoozeSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("默认稍后提醒间隔")
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)

            HStack(spacing: HoloSpacing.sm) {
                ForEach(StrongReminderSnoozeOption.allCases) { option in
                    let isSelected = store.snoozeMinutes == option.rawValue
                    Button {
                        selectSnooze(option.rawValue)
                    } label: {
                        Text(option.displayTitle)
                            .holoText(.supporting)
                            .fontWeight(isSelected ? .semibold : .regular)
                            .foregroundStyle(isSelected ? Color.holoToolOnAction : Color.holoToolText)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color.holoToolAction : Color.holoToolInset)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(.vertical, HoloSpacing.lg)
    }

    // MARK: - 4. 已开启强提醒的事项

    private var strongTasks: [TodoTask] {
        todoRepo.activeTasks.filter {
            !$0.completed && $0.deletedAt == nil && store.isTaskEnabled($0.id)
        }
    }

    private var strongHabits: [Habit] {
        activeHabits.filter {
            $0.isCheckInType && $0.habitReminderMode == .solo && store.isHabitEnabled($0.id)
        }
    }

    private var activeItemsSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            Text("已开启强提醒的事项")
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
                .padding(.top, HoloSpacing.lg)
                .padding(.bottom, HoloSpacing.xs)

            if strongTasks.isEmpty && strongHabits.isEmpty {
                VStack(spacing: 6) {
                    Text("还没有开启强提醒的事项")
                        .font(.custom("HoloNoteSerif-Regular", size: 16))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Text("在具体任务或习惯的提醒设置里开启即可")
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else {
                ForEach(strongTasks.renderable, id: \.id) { task in
                    activeItemRow(
                        title: task.title,
                        subtitle: taskSubtitle(task),
                        kindLabel: StrongReminderKind.task.displayLabel
                    ) {
                        scheduler.disableTaskStrongReminder(taskID: task.id)
                        Task {
                            await TodoNotificationService.shared.cancelReminders(for: task)
                            try? await TodoNotificationService.shared.scheduleReminder(
                                for: task,
                                reminders: task.remindersArray
                            )
                        }
                    }
                    HoloHairlineDivider()
                }

                ForEach(Array(strongHabits.renderable.enumerated()), id: \.element.id) { index, habit in
                    activeItemRow(
                        title: habit.name,
                        subtitle: String(format: "每天 %02d:%02d", Int(habit.reminderHour), Int(habit.reminderMinute)),
                        kindLabel: StrongReminderKind.habit.displayLabel
                    ) {
                        scheduler.disableHabitStrongReminder(habitID: habit.id)
                        HabitReminderScheduler.shared.refresh()
                    }
                    if index < strongHabits.count - 1 {
                        HoloHairlineDivider()
                    }
                }
            }
        }
    }

    private func activeItemRow(
        title: String,
        subtitle: String,
        kindLabel: String,
        onDisable: @escaping () -> Void
    ) -> some View {
        HStack(spacing: HoloSpacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .holoText(.body)
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)

                Text("\(kindLabel) · \(subtitle)")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .monospacedDigit()
            }

            Spacer()

            Button("关闭", action: onDisable)
                .buttonStyle(HoloGhostLinkButtonStyle(emphasis: .ink))
        }
        .padding(.vertical, 8)
    }

    private func taskSubtitle(_ task: TodoTask) -> String {
        if let firstFire = StrongReminderStore.resolveTaskFireDates(
            reminders: task.remindersArray,
            dueDate: task.dueDate
        ).first {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "M月d日 HH:mm"
            return formatter.string(from: firstFire)
        }
        if let due = task.dueDate {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "M月d日"
            return formatter.string(from: due)
        }
        return String(localized: "已开启")
    }

    // MARK: - Actions

    private func selectRingtone(_ option: StrongReminderRingtone) {
        store.ringtone = option
        scheduler.previewRingtone(option)
        Task {
            await scheduler.rescheduleAllActiveAlarms()
        }
    }

    private func selectSnooze(_ minutes: Int) {
        store.snoozeMinutes = minutes
        Task {
            await scheduler.rescheduleAllActiveAlarms()
        }
    }

    private func reloadHabits() {
        activeHabits = HabitRepository.shared.getActiveHabits()
    }

    private func openSystemSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #endif
    }
}
