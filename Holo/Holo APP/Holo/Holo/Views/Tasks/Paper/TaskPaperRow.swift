//
//  TaskPaperRow.swift
//  Holo
//
//  R4 纸感任务行：22pt 勾选圈 + 17pt 标题（HoloInkStrikeText）+ 12pt 副标题
//  （过期印泥红、含清单与子任务步数）+ 行内展开步骤 + 完整 7 项长按菜单。
//  无卡片、无底色、无圆角，底部 0.5pt 发丝线。
//

import SwiftUI

/// 清单纸感配色解析：优先使用用户在清单里选的颜色 hex；未设置时按清单 ID
/// 稳定映射到 Holo 莫兰迪纸感色板，收件箱用暖石灰，避免列表寡淡又不破坏纸页克制感。
enum TaskPaperListColor {
    static func resolve(listID: UUID?, colorHex: String?) -> Color {
        guard let listID else { return .holoChartStone }
        if let hex = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty {
            return HoloEntityPalette.color(forHex: hex)
        }
        let palette = Color.holoChartCategoryPalette
        guard !palette.isEmpty else { return .holoChart1 }
        let bytes = listID.uuid
        let hash = Int(bytes.0) ^ Int(bytes.1) ^ Int(bytes.2) ^ Int(bytes.3)
        return palette[abs(hash) % palette.count]
    }
}

struct TaskPaperRow: View {
    let member: TaskRecordSnapshot
    let context: TaskPaperRowContext
    let calendar: Calendar
    let now: Date
    let isUrgent: Bool
    let isCompleting: Bool
    let isCompleted: Bool
    let isHistoryRow: Bool
    let isReadOnlyPreview: Bool
    let compactSingle: Bool
    let isInTodayPlan: Bool
    /// 按清单分组的列表里组头已标明清单与色点，行副标题可隐藏重复的清单名
    var hidesListNameInMeta: Bool = false
    let actions: TaskRowActionHandlers

    @State private var isExpanded = false
    @State private var newStepTitle = ""
    @State private var stepSaveFailed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var strongStore = StrongReminderStore.shared
    @ObservedObject private var strongScheduler = StrongReminderScheduler.shared

    private var hasSubtasks: Bool { !member.checkItems.isEmpty }
    private var showDoneVisual: Bool { isCompleted || isCompleting }

    private var circleState: TaskPaperCheckCircle.CircleState {
        if isReadOnlyPreview { return .preview }
        if showDoneVisual { return .done }
        if isUrgent { return .urgent }
        return .open
    }

    private var rowMeta: TaskPaperRowMeta? {
        TaskPaperRowMeta.make(
            for: member,
            context: context,
            compactSingle: compactSingle,
            isJustCompleted: isCompleting,
            now: now,
            calendar: calendar
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mainRow
            if isExpanded && !isReadOnlyPreview {
                expandedStepsSection
            }
        }
        .opacity(isCompleting ? 0.55 : 1)
        .contextMenu {
            if !isReadOnlyPreview {
                contextMenuItems
            }
        }
    }

    private var mainRow: some View {
        HStack(alignment: .top, spacing: 14) {
            // 视觉 22pt 勾选圈左对齐纸页边缘，通过外扩 contentShape 保证 44×44 触控热区且不越界裁切
            TaskPaperCheckCircle(
                state: circleState,
                size: 22,
                accessibilityLabelText: member.title,
                accessibilityValueText: completionAccessibilityValue,
                accessibilityID: isReadOnlyPreview ? nil : "task.completion.\(member.id.uuidString)",
                action: isReadOnlyPreview ? nil : { actions.onToggleCompletion(member) }
            )
            .frame(width: 22, height: 24, alignment: .center)
            .padding(.top, 1)
            .contentShape(Rectangle().inset(by: -11))

            VStack(alignment: .leading, spacing: 4) {
                Button {
                    if !isReadOnlyPreview && hasSubtasks {
                        withAnimation(reduceMotion ? nil : HoloAnimation.snappy) {
                            isExpanded.toggle()
                        }
                        HapticManager.selection()
                    } else {
                        actions.onOpenDetail(member)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        if isReadOnlyPreview {
                            Text(member.title)
                                .font(.system(size: 17))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        } else {
                            HoloInkStrikeText(
                                text: member.title,
                                isStruck: showDoneVisual,
                                font: .system(size: 17),
                                activeColor: .holoInkDeep,
                                doneColor: .holoInkSoft,
                                strikeColor: Color.holoAlmanacInk.opacity(0.75),
                                lineLimit: 2
                            )
                        }

                        if let meta = rowMeta {
                            metaSubtitleRow(meta)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("task.row.\(member.id.uuidString)")

                if !signalState.signals.isEmpty {
                    HoloStatusSignalStrip(
                        signals: signalState.signals,
                        actionTitle: signalState.needsAuth ? String(localized: "去授权") : nil,
                        onAction: signalState.needsAuth ? { requestStrongReminderAuthorization() } : nil
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isReadOnlyPreview && hasSubtasks {
                Button {
                    withAnimation(reduceMotion ? nil : HoloAnimation.snappy) {
                        isExpanded.toggle()
                    }
                    HapticManager.selection()
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.holoInkFaint)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle().inset(by: -10))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 13)
    }

    @ViewBuilder
    private func metaSubtitleRow(_ meta: TaskPaperRowMeta) -> some View {
        let shownList = hidesListNameInMeta ? nil : meta.listName
        let hasAny = meta.timeText != nil || shownList != nil || meta.stepsText != nil
        if hasAny {
            HStack(spacing: 5) {
                if let timeText = meta.timeText {
                    Text(timeText)
                        .monospacedDigit()
                        .foregroundStyle(meta.isOverdue ? Color.holoChart4 : Color.holoInkSoft)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let listName = shownList {
                    if meta.timeText != nil {
                        Text("·")
                            .foregroundStyle(Color.holoInkFaint)
                            .fixedSize()
                    }
                    Circle()
                        .fill(TaskPaperListColor.resolve(listID: member.listID, colorHex: member.listColorHex))
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(listName)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if let stepsText = meta.stepsText {
                    if meta.timeText != nil || shownList != nil {
                        Text("·")
                            .foregroundStyle(Color.holoInkFaint)
                            .fixedSize()
                    }
                    Text(stepsText)
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkSoft)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .font(.system(size: 12))
            .lineLimit(1)
        }
    }

    private var expandedStepsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(member.checkItems) { item in
                HStack(alignment: .center, spacing: 10) {
                    TaskPaperCheckCircle(
                        state: item.isChecked ? .done : .open,
                        size: 17,
                        accessibilityLabelText: item.title,
                        accessibilityValueText: item.isChecked ? String(localized: "已完成") : String(localized: "未完成"),
                        accessibilityID: "task.step.\(item.id.uuidString)"
                    ) {
                        actions.onToggleCheckItem(member, item)
                    }
                    .frame(width: 22, height: 32)

                    Text(item.title)
                        .font(.system(size: 15))
                        .foregroundStyle(item.isChecked ? Color.holoInkSoft : Color.holoInkDeep)
                        .strikethrough(item.isChecked, color: Color.holoInkSoft)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 4)
            }

            if !isHistoryRow {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.holoInkFaint)
                    TextField(String(localized: "加一步，回车保存"), text: $newStepTitle)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoInkDeep)
                        .tint(Color.holoToolAction)
                        .submitLabel(.done)
                        .onSubmit(submitNewStep)
                }
                .padding(.vertical, 8)

                if stepSaveFailed {
                    Text(String(localized: "这一步未保存，内容已保留，请重试。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoChart4)
                        .padding(.bottom, 6)
                }
            }

            Button {
                actions.onOpenDetail(member)
            } label: {
                HStack(spacing: 4) {
                    if member.listAvailable, let listName = member.listName {
                        Text(String(localized: "清单：\(listName) · "))
                    }
                    Text(String(localized: "详情 ›"))
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Color.holoInkSoft)
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 36)
        .padding(.bottom, 10)
    }

    private func submitNewStep() {
        let trimmed = newStepTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if actions.onAddCheckItem(member, trimmed) {
            newStepTitle = ""
            stepSaveFailed = false
            HapticManager.light()
        } else {
            stepSaveFailed = true
        }
    }

    private var signalState: (signals: [HoloStatusSignal], needsAuth: Bool) {
        guard !showDoneVisual, !isHistoryRow, !isReadOnlyPreview else { return ([], false) }
        var list: [HoloStatusSignal] = []
        var needsAuth = false

        if let strong = HoloStatusSignalFormatter.strongReminderSignal(
            enabled: strongStore.isTaskEnabled(member.id),
            authStatusIsAuthorized: strongScheduler.authorizationStatus == .authorized,
            isPlatformSupported: StrongReminderScheduler.isPlatformSupported
        ) {
            list.append(strong.signal)
            needsAuth = strong.needsAuthorizationAction
        }

        if member.hasValidPlannedRange, let planned = member.plannedRangeText, !planned.isEmpty {
            list.append(
                HoloStatusSignal(
                    id: "plannedRange",
                    priority: .p1Active,
                    tone: .info,
                    iconName: "clock",
                    text: planned
                )
            )
        }

        if let repeatLabel = member.repeatShortSummary, !repeatLabel.isEmpty {
            list.append(
                HoloStatusSignal(
                    id: "repeat",
                    priority: .p1Active,
                    tone: .neutral,
                    iconName: "repeat",
                    text: repeatLabel
                )
            )
        }

        return (list, needsAuth)
    }

    private func requestStrongReminderAuthorization() {
        HapticManager.selection()
        Task { @MainActor in
            let ok = await strongScheduler.requestAuthorization()
            if ok {
                await strongScheduler.rescheduleAllActiveAlarms()
            } else {
                #if canImport(UIKit)
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    await UIApplication.shared.open(url)
                }
                #endif
            }
        }
    }

    private var completionAccessibilityValue: String {
        if isCompleted { return String(localized: "已完成") }
        if isCompleting { return String(localized: "等待完成") }
        return String(localized: "未完成")
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        if !isHistoryRow, let onVoiceAction = actions.onVoiceAction {
            Button {
                onVoiceAction(member)
            } label: {
                Label(String(localized: "对 Holo 说"), systemImage: "mic")
            }
            Divider()
        }
        Button {
            actions.onOpenDetail(member)
        } label: {
            Label(String(localized: "打开详情"), systemImage: "doc.text")
        }
        if !isHistoryRow {
            Button {
                actions.onClassify(member)
            } label: {
                Label(String(localized: "调整轻重缓急"), systemImage: "square.grid.2x2")
            }
            Button {
                actions.onChangeDue(member)
            } label: {
                Label(String(localized: "修改截止日期"), systemImage: "calendar")
            }
            Button {
                actions.onPlanRange(member)
            } label: {
                Label(String(localized: "安排执行时段"), systemImage: "clock")
            }
            Button {
                actions.onToggleToday(member)
            } label: {
                Label(
                    isInTodayPlan ? String(localized: "放下今日安排") : String(localized: "加入今日安排"),
                    systemImage: isInTodayPlan ? "sun.min" : "sun.max"
                )
            }
            Button {
                actions.onArchive(member)
            } label: {
                Label(String(localized: "归档"), systemImage: "archivebox")
            }
        }
        Button(role: .destructive) {
            actions.onDelete(member)
        } label: {
            Label(String(localized: "删除"), systemImage: "trash")
        }
    }
}
