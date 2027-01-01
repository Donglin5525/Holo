//
//  TaskDetailPropertiesSection.swift
//  Holo
//
//  任务详情核心排期与归属区（纸感无卡重构）：
//  - 上移到标题正下方第一屏，精简为 3 个核心行：时间与提醒（含延期）、轻重缓急、清单（已关联目标时追加目标行）。
//  - 合并原「时间」+「时间段」双行，合并原「轻重缓急」+「移动到象限」重复行。
//  - 所有前缀标签、状态徽章与动作胶囊严格单行防折行。
//

import SwiftUI

struct TaskDetailPropertiesSection: View {

    let existingTask: TodoTask?
    var isCompletionPending: Bool = false
    let selectedListName: String
    var isStrongReminder: Bool = false
    @Binding var taskStatus: TaskStatus
    @Binding var showTimeSheet: Bool
    @Binding var showPostponeSheet: Bool
    @Binding var showPlannedRangeSheet: Bool
    @Binding var showListPicker: Bool
    @Binding var showClassificationSheet: Bool
    @Binding var showMoveToQuadrantSheet: Bool
    @Binding var showGoalPicker: Bool
    @Binding var dueDate: Date
    @Binding var hasDueDate: Bool
    @Binding var hasTime: Bool
    @Binding var hasRepeat: Bool
    @Binding var repeatType: RepeatType
    @Binding var selectedReminders: Set<TaskReminder>
    @Binding var hasPlannedRange: Bool
    @Binding var plannedStart: Date
    @Binding var plannedEnd: Date
    @Binding var classificationImportance: TaskImportance
    @Binding var classificationUrgencyMode: TaskUrgencyMode
    var conflictCandidateId: UUID = UUID()
    var conflictTitle: String = ""
    var conflictTimeWindow: TaskTimeWindow = .unspecified
    var conflictCheckEnabled: Bool = false
    var pendingConflictMove: Binding<PendingTaskConflictMove?> = .constant(nil)
    var onMoveSelfConflict: ((TaskRescheduleSuggestion) -> Void)? = nil

    @State private var showMoreProperties = false

    private var hasExplicitClassification: Bool {
        classificationImportance != .unknown || classificationUrgencyMode.isManual
    }

    private var morePropertiesSummary: String {
        var parts: [String] = []
        if let goal = existingTask?.goal {
            parts.append(goal.title)
        }
        if resolvedQuadrant != .unclassified {
            parts.append(resolvedQuadrant.displayTitle)
        } else if hasExplicitClassification {
            parts.append(classificationImportance.displayTitle)
        }
        if existingTask != nil && taskStatus == .inProgress {
            parts.append(String(localized: "进行中"))
        }
        return parts.isEmpty ? String(localized: "未设置") : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            HoloHairlineDivider()

            // 1. 时间与提醒（合并原「时间」与「时间段」）+ 延期快捷胶囊
            HStack(spacing: 8) {
                Button {
                    showTimeSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Text(String(localized: "时间与提醒"))
                            .font(.system(size: 14.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        Spacer(minLength: 8)

                        VStack(alignment: .trailing, spacing: 2) {
                            Text(primaryTimeText)
                                .font(.system(size: 14.5, weight: hasAnySchedule ? .medium : .regular))
                                .monospacedDigit()
                                .foregroundStyle(hasAnySchedule ? primaryTimeColor : Color.holoToolTextSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            if let sub = secondaryTimeSummary {
                                Text(sub)
                                    .font(.system(size: 11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(isStrongReminder ? Color.holoToolAction : Color.holoToolTextSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }

                        if !canPostponeExistingTask {
                            rowChevron
                        }
                    }
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if canPostponeExistingTask {
                    Button {
                        showPostponeSheet = true
                    } label: {
                        Text(String(localized: "延期"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 28)
                            .background(Capsule().fill(Color.clear))
                            .overlay(Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.75))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)

            if conflictCheckEnabled || pendingConflictMove.wrappedValue != nil {
                TaskFormConflictBanner(
                    candidateId: conflictCandidateId,
                    title: conflictTitle,
                    dueDate: hasDueDate ? dueDate : nil,
                    isAllDay: hasDueDate && !hasTime && !hasPlannedRange,
                    plannedStart: hasPlannedRange ? plannedStart : nil,
                    plannedEnd: hasPlannedRange ? plannedEnd : nil,
                    timeWindow: conflictTimeWindow,
                    hasRepeatRule: hasRepeat,
                    isEnabled: conflictCheckEnabled,
                    persistDismissal: existingTask != nil,
                    pendingMove: pendingConflictMove,
                    onMoveSelf: { suggestion in onMoveSelfConflict?(suggestion) }
                )
                .padding(.bottom, 8)
            }

            HoloHairlineDivider()

            // 2. 清单
            Button {
                showListPicker = true
            } label: {
                HStack(spacing: 12) {
                    Text(String(localized: "清单"))
                        .font(.system(size: 14.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 8)

                    Text(selectedListName)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    rowChevron
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HoloHairlineDivider()

            // 3. 象限与目标（默认收起轻重缓急、关联目标与状态；已有值时在摘要里清晰可见）
            Button {
                HapticManager.selection()
                withAnimation(HoloAnimation.quick) {
                    showMoreProperties.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Text(String(localized: "象限与目标"))
                        .font(.system(size: 14.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 8)

                    Text(morePropertiesSummary)
                        .font(.system(size: 14))
                        .foregroundStyle(
                            (existingTask?.goal != nil || resolvedQuadrant != .unclassified)
                                ? Color.holoToolText
                                : Color.holoToolTextSecondary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Image(systemName: showMoreProperties ? "chevron.up" : "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("taskDetail.moreProperties")

            if showMoreProperties {
                // 轻重缓急（保留完整高精度设置，不在普通任务首屏强贴数字紧急分）
                HoloHairlineDivider()
                Button {
                    showClassificationSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Text(String(localized: "轻重缓急"))
                            .font(.system(size: 14))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        Spacer(minLength: 8)

                        Text(resolvedQuadrant == .unclassified ? String(localized: "未设置") : resolvedQuadrant.displayTitle)
                            .font(.system(size: 14, weight: resolvedQuadrant == .unclassified ? .regular : .medium))
                            .foregroundStyle(resolvedQuadrant == .unclassified ? Color.holoToolTextSecondary : Color.holoToolText)
                            .lineLimit(1)

                        rowChevron
                    }
                    .frame(minHeight: 46)
                    .padding(.leading, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // 目标关联
                if existingTask != nil {
                    HoloHairlineDivider()
                    Button {
                        showGoalPicker = true
                    } label: {
                        HStack(spacing: 12) {
                            Text(String(localized: "关联目标"))
                                .font(.system(size: 14))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            Spacer(minLength: 8)

                            if let goal = existingTask?.goal {
                                Text(goal.title)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(goal.goalDomain.badgeColor)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            } else {
                                Text(String(localized: "未关联"))
                                    .font(.system(size: 14))
                                    .foregroundStyle(Color.holoToolTextSecondary)
                            }

                            rowChevron
                        }
                        .frame(minHeight: 46)
                        .padding(.leading, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    // 任务状态（待办 / 进行中）
                    if !(existingTask?.completed ?? false) && !isCompletionPending {
                        HoloHairlineDivider()
                        HStack(spacing: 12) {
                            Text(String(localized: "状态"))
                                .font(.system(size: 14))
                                .foregroundStyle(Color.holoToolTextSecondary)
                            Spacer(minLength: 8)
                            Picker(String(localized: "状态"), selection: $taskStatus) {
                                Text(String(localized: "待办")).tag(TaskStatus.todo)
                                Text(String(localized: "进行中")).tag(TaskStatus.inProgress)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 160)
                        }
                        .frame(minHeight: 46)
                        .padding(.leading, 12)
                    }
                }
            }

            HoloHairlineDivider()
        }
    }

    private var rowChevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
            .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - 摘要计算

    private var hasAnySchedule: Bool {
        hasDueDate || hasPlannedRange || !selectedReminders.isEmpty || hasRepeat
    }

    private var primaryTimeColor: Color {
        guard hasDueDate || hasPlannedRange else { return Color.holoToolTextSecondary }
        let targetDate = hasPlannedRange ? plannedStart : dueDate
        if let task = existingTask, targetDate < Date(), !task.completed,
           !Calendar.current.isDateInToday(targetDate) {
            return Color.holoToolError
        }
        return Color.holoToolText
    }

    private var primaryTimeText: String {
        if hasPlannedRange {
            let dayText = Self.dayLabel(plannedStart)
            return "\(dayText) \(Self.timeString(plannedStart))–\(Self.timeString(plannedEnd))"
        }
        if hasDueDate {
            let dayText = Self.dayLabel(dueDate)
            return hasTime ? "\(dayText) \(Self.timeString(dueDate))" : dayText
        }
        if let abs = selectedReminders.first(where: { $0.isAbsolute }) {
            return abs.displayTitle
        }
        return String(localized: "未设置")
    }

    private var secondaryTimeSummary: String? {
        var parts: [String] = []
        if !selectedReminders.isEmpty {
            if selectedReminders.count == 1, let only = selectedReminders.first {
                if hasDueDate || hasPlannedRange {
                    parts.append(only.displayTitle)
                }
            } else {
                parts.append(String(localized: "\(selectedReminders.count) 个提醒"))
            }
        }
        if isStrongReminder && !selectedReminders.isEmpty {
            parts.append(String(localized: "强提醒"))
        }
        if hasRepeat {
            parts.append(repeatType.displayTitle)
        }
        if let actual = existingTask?.actualDurationMinutes?.intValue {
            parts.append(String(localized: "实际 \(ActualDurationSheet.durationText(actual))"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var resolvedQuadrant: TaskQuadrant {
        let effectiveDue = TodoTaskDatePolicy.effectiveDueDate(
            dueDate: hasDueDate ? dueDate : nil,
            isAllDay: !hasTime && !hasPlannedRange
        )
        return TaskQuadrantResolver.quadrant(
            importance: classificationImportance,
            mode: classificationUrgencyMode,
            effectiveDue: effectiveDue,
            now: Date(),
            calendar: TaskAnalyticsPeriod.makeCalendar()
        )
    }

    private var classificationDetailText: String? {
        guard resolvedQuadrant != .unclassified else { return nil }
        let effectiveDue = TodoTaskDatePolicy.effectiveDueDate(
            dueDate: hasDueDate ? dueDate : nil,
            isAllDay: !hasTime && !hasPlannedRange
        )
        let score = TaskQuadrantResolver.urgencyScore(
            importance: classificationImportance,
            mode: classificationUrgencyMode,
            effectiveDue: effectiveDue,
            now: Date(),
            calendar: TaskAnalyticsPeriod.makeCalendar()
        ).map { "\($0)" } ?? "—"
        return "\(classificationImportance.displayTitle) · \(String(localized: "紧急分")) \(score)"
    }

    private var canPostponeExistingTask: Bool {
        guard let task = existingTask else { return false }
        return TaskPostponePolicy.canPostpone(
            dueDate: hasDueDate ? dueDate : nil,
            completed: task.completed || isCompletionPending,
            repeatRuleExists: hasRepeat
        )
    }

    private static func dayLabel(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return String(localized: "今天") }
        if cal.isDateInTomorrow(date) { return String(localized: "明天") }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.setLocalizedDateFormatFromTemplate("M月d日")
        return f.string(from: date)
    }

    private static func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
