//
//  KanbanHabitSection.swift
//  Holo
//
//  今日看板 — 每日习惯打卡列表
//  支持打卡型、计数类、测量类三种习惯
//

import SwiftUI
import os.log

struct KanbanHabitSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ObservedObject var habitRepo: HabitRepository
    @ObservedObject private var displaySettings = HabitStatsDisplaySettings.shared
    @State private var completedHabits: Set<UUID> = []
    @State private var todayValues: [UUID: Double] = [:]
    /// 待撤销的习惯（测量类长按撤销确认弹窗用）
    @State private var undoHabit: Habit? = nil

    @Binding var inputValue: String
    @Binding var editingHabit: Habit?

    private var activeHabits: [Habit] {
        // 今日看板展示所有可见习惯（含每日/每周/每月）：周月习惯每天打卡会推进本周/月目标，
        // 连续性统计已按周/月聚合去重（calculatePeriodicStreak），每天打卡不会破坏 streak。
        // 显式全部关闭（configured 标记）→ 真空列表，不回退成「显示全部」
        if let visibleIds = displaySettings.effectiveDashboardVisibleIds(), visibleIds.isEmpty {
            return []
        }
        let visibleIds = displaySettings.dashboardVisibleHabitIds
        if visibleIds.isEmpty { return habitRepo.activeHabits }
        let visibleSet = Set(visibleIds)
        let filtered = habitRepo.activeHabits.filter { visibleSet.contains($0.id) }
        // 过期白名单（重装恢复/迁移会重建习惯 UUID）一个都匹配不上时回退全部，防止看板莫名清空
        return filtered.isEmpty ? habitRepo.activeHabits : filtered
    }

    var body: some View {
        VStack(spacing: 8) {
            sectionHeader

            if activeHabits.isEmpty {
                emptyView
            } else {
                VStack(spacing: 0) {
                    ForEach(activeHabits.renderable, id: \.id) { habit in
                        habitRow(habit: habit)
                            .holoRecordArrival(habit.id, domain: .habit)
                        if habit.id != activeHabits.last?.id {
                            Divider().background(Color.holoDivider)
                        }
                    }
                }
                .background(Color.holoCardBackground)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
                .overlay(RoundedRectangle(cornerRadius: HoloRadius.lg).stroke(Color.holoBorder, lineWidth: 1))
                .shadow(color: HoloShadow.card, radius: 4, y: 1)
            }
        }
        .onAppear { loadStatus() }
        .onChange(of: habitRepo.activeHabits.count) {
            loadStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: .habitDataDidChange)) { _ in
            loadStatus()
        }
        .holoBottomConfirm(
            isPresented: Binding(
                get: { undoHabit != nil },
                set: { if !$0 { undoHabit = nil } }
            ),
            title: undoHabit.map { String(localized: "撤销「\($0.name)」今日最近一笔记录？") } ?? "",
            confirmTitle: String(localized: "撤销"),
            presentation: .sheet,
            onCancel: { undoHabit = nil }
        ) {
            if let habit = undoHabit { undoLatestRecord(habit) }
            undoHabit = nil
        }
    }

    private var emptyView: some View {
        Text("暂无习惯")
            .font(.holoCaption)
            .foregroundColor(.holoTextSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            .overlay(RoundedRectangle(cornerRadius: HoloRadius.lg).stroke(Color.holoBorder, lineWidth: 1))
    }

    private var sectionHeader: some View {
        HStack {
            Label {
                HStack(spacing: 4) {
                    Text("习惯打卡")
                    Text("\(completedHabits.count)/\(activeHabits.count)")
                        .font(.holoTinyLabel)
                        .contentTransition(.numericText())
                        .animation(HoloAnimation.quick, value: completedHabits.count)
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1)
                        .background(Color.holoSuccess)
                        .clipShape(Capsule())
                }
            } icon: {
                Image(systemName: "checkmark.circle")
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.holoTextPrimary)

            Spacer()
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Habit Row

    private func habitRow(habit: Habit) -> some View {
        HStack(spacing: 12) {
            habitIcon(habit: habit)

            VStack(alignment: .leading, spacing: 2) {
                Text(habit.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(rowTextColor(habit))
                    .strikethrough(habit.isCheckInType && completedHabits.contains(habit.id))

                HStack(spacing: 6) {
                    if let goal = habit.goal {
                        GoalBadge(goal: goal, compact: true)
                    }
                    streakText(habit: habit)
                }
            }

            Spacer()

            actionButton(habit: habit)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func rowTextColor(_ habit: Habit) -> Color {
        if habit.isCheckInType {
            return completedHabits.contains(habit.id) ? .holoTextSecondary : .holoTextPrimary
        }
        return .holoTextPrimary
    }

    @ViewBuilder
    private func streakText(habit: Habit) -> some View {
        if habit.isCheckInType {
            Text("连续 \(habitRepo.calculateStreakInfo(for: habit).displayText)")
                .font(.holoTinyLabel)
                .foregroundColor(.holoTextSecondary)
        } else if habit.isCountType {
            if let target = habit.targetCountValue {
                Text("目标 \(target)\(habit.unitText)")
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextSecondary)
            } else {
                Text(habit.unitText)
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextSecondary)
            }
        } else {
            if let target = habit.targetValueDouble {
                Text("目标 \(habit.formatValue(target))\(habit.unitText)")
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextSecondary)
            } else {
                Text(habit.unitText.isEmpty ? String(localized: "记录数值") : habit.unitText)
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextSecondary)
            }
        }
    }

    private func habitIcon(habit: Habit) -> some View {
        ZStack {
            Circle()
                .fill(habit.habitColor.opacity(0.1))
                .frame(width: 36, height: 36)

            habit.iconImage(size: 16)
                .foregroundColor(habit.habitColor)
        }
    }

    // MARK: - Action Buttons

    @ViewBuilder
    private func actionButton(habit: Habit) -> some View {
        if habit.isCheckInType {
            checkInButton(habit: habit)
        } else if habit.isCountType {
            countButton(habit: habit)
        } else {
            measureButton(habit: habit)
        }
    }

    private func checkInButton(habit: Habit) -> some View {
        let isCompleted = completedHabits.contains(habit.id)

        return Button {
            toggleCheckIn(habit)
        } label: {
            ZStack {
                Circle()
                    .fill(isCompleted ? habit.habitColor : Color.clear)
                    .frame(width: 28, height: 28)

                Circle()
                    .stroke(isCompleted ? habit.habitColor : habit.habitColor.opacity(0.3), lineWidth: 2.5)
                    .frame(width: 28, height: 28)

                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .opacity(isCompleted ? 1 : 0)
            }
            .animation(reduceMotion ? nil : HoloAnimation.snappy, value: isCompleted)
        }
        .buttonStyle(.plain)
    }

    private func countButton(habit: Habit) -> some View {
        HStack(spacing: 8) {
            if let value = todayValues[habit.id], value > 0 {
                Text(habit.formatValue(value))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoTextPrimary)

                // -1 撤销今日最近一笔（计数类误 +1 回退用）
                Button {
                    undoLatestRecord(habit)
                } label: {
                    Text("-1")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.holoTextSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.holoCardBackground)
                        .overlay(Capsule().stroke(Color.holoBorder, lineWidth: 1))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            Button {
                incrementCount(habit)
            } label: {
                Text("+1")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(habit.habitColor)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func measureButton(habit: Habit) -> some View {
        Button {
            inputValue = ""
            editingHabit = habit
        } label: {
            HStack(spacing: 4) {
                if let value = todayValues[habit.id] {
                    Text(habit.formatValue(value))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.holoTextPrimary)

                    Text(habit.unitText)
                        .font(.system(size: 12))
                        .foregroundColor(.holoTextSecondary)
                } else {
                    Text("记录")
                        .font(.system(size: 13))
                        .foregroundColor(.holoTextSecondary)
                }

                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(habit.habitColor)
            }
        }
        .buttonStyle(.plain)
        // 长按撤销今日最近一笔（仅有今日记录时可用）
        .onLongPressGesture(minimumDuration: 0.5) {
            if todayValues[habit.id] != nil {
                undoHabit = habit
            }
        }
        #if os(macOS)
        // Mac 没有长按：同一动作放进右键菜单
        .contextMenu {
            if todayValues[habit.id] != nil {
                Button(String(localized: "撤销今日打卡")) { undoHabit = habit }
            }
        }
        #endif
    }

    // MARK: - Actions

    private func loadStatus() {
        var completed: Set<UUID> = []
        var values: [UUID: Double] = [:]

        for habit in activeHabits {
            if habit.isCheckInType {
                if habitRepo.isTodayCompleted(for: habit) {
                    completed.insert(habit.id)
                }
            } else if habit.isNumericType {
                if let value = habitRepo.getTodayValue(for: habit) {
                    values[habit.id] = value
                    // 有记录即算完成（鼓励保持记录，与数值大小无关），使 header 口径与进度环一致
                    completed.insert(habit.id)
                }
            }
        }
        completedHabits = completed
        todayValues = values
    }

    private func toggleCheckIn(_ habit: Habit) {
        do {
            let wasCompleted = completedHabits.contains(habit.id)
            _ = try habitRepo.toggleCheckIn(for: habit)

            if wasCompleted {
                completedHabits.remove(habit.id)
                HoloMotionFeedbackCenter.shared.cancelHabitResponse(habit.id)
            } else {
                completedHabits.insert(habit.id)
                if !habit.isBadHabit { HoloMotionFeedbackCenter.shared.completedHabit(habit.id) }
                HapticManager.taskCompletion()
            }
        } catch {
            Logger(subsystem: "com.holo.app", category: "UI").error("打卡失败: \(error.localizedDescription)")
            HoloToastCenter.shared.show(String(localized: "打卡失败，请重试"), type: .error)
        }
    }

    private func incrementCount(_ habit: Habit) {
        do {
            let firstOfToday = (todayValues[habit.id] ?? 0) == 0
            _ = try habitRepo.incrementCount(for: habit)
            todayValues[habit.id] = habitRepo.getTodayValue(for: habit)
            if firstOfToday && !habit.isBadHabit { HoloMotionFeedbackCenter.shared.completedHabit(habit.id) }
            HapticManager.light()
        } catch {
            Logger(subsystem: "com.holo.app", category: "UI").error("计数失败: \(error.localizedDescription)")
            HoloToastCenter.shared.show(String(localized: "计数失败，请重试"), type: .error)
        }
    }

    /// 撤销今日最近一笔记录（计数类 -1、测量类长按撤销共用）
    /// 按「数值型有记录即完成」口径刷新：记录清空则该习惯回到未完成
    private func undoLatestRecord(_ habit: Habit) {
        do {
            let removed = try habitRepo.removeLatestTodayRecord(for: habit)
            guard removed else { return }
            if let value = habitRepo.getTodayValue(for: habit) {
                todayValues[habit.id] = value
                completedHabits.insert(habit.id)
            } else {
                todayValues.removeValue(forKey: habit.id)
                completedHabits.remove(habit.id)
                HoloMotionFeedbackCenter.shared.cancelHabitResponse(habit.id)
            }
            HapticManager.light()
        } catch {
            Logger(subsystem: "com.holo.app", category: "UI").error("撤销失败: \(error.localizedDescription)")
            HoloToastCenter.shared.show(String(localized: "撤销失败，请重试"), type: .error)
        }
    }
}
