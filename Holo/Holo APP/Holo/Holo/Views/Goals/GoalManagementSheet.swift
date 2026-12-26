//
//  GoalManagementSheet.swift
//  Holo
//
//  目标管理弹窗（HoloSheetScaffold + HoloSettingsSection 家族）
//  承载：置顶「今天」、HoloAI 开关、编辑/高级规则入口、生命周期操作与删除。
//

import SwiftUI
import CoreData

struct GoalManagementSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var repository = GoalRepository.shared
    @ObservedObject var goal: Goal
    @AppStorage("holo.today.focusGoalID") private var focusGoalID = ""

    let workshopEnabled: Bool
    let onEditGoal: () -> Void
    let onOpenPlanEditor: () -> Void
    let onOpenWorkshopAdvice: () -> Void
    /// 删除确认（第二参 = 是否连带删除目标创建的习惯/任务）
    let onDeleteConfirmed: (UUID, Bool) -> Void

    @State private var showDeleteConfirm = false
    @State private var showEarlyClosure = false
    @State private var operationError: String?
    @State private var hintLevel: GoalProgressHintLevel = .keyMoments

    var body: some View {
        if goal.managedObjectContext == nil || goal.isDeleted || goal.deletedAt != nil {
            EmptyView()
        } else {
        HoloSheetScaffold(
            title: String(localized: "目标管理"),
            onClose: { dismiss() }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: HoloSpacing.lg) {
                    HoloSettingsSection(title: String(localized: "展示与协助")) {
                        if goal.goalStatus == .active {
                            HoloSettingsRow(
                                icon: "pin.fill",
                                iconColor: GoalJourneyStyle.action,
                                title: String(localized: "在「今天」置顶")
                            ) {
                                Toggle("", isOn: Binding(
                                    get: { goal.isRenderable && focusGoalID == goal.id.uuidString },
                                    set: { enabled in
                                        guard goal.isRenderable else { return }
                                        focusGoalID = enabled ? goal.id.uuidString : ""
                                        NotificationCenter.default.post(name: .goalDataDidChange, object: goal.id)
                                        HapticManager.light()
                                    }
                                ))
                                .labelsHidden()
                                .tint(GoalJourneyStyle.action)
                                .accessibilityIdentifier("goal-today-focus-toggle")
                            }
                            rowDivider
                        }

                        HoloSettingsRow(
                            icon: "smallcircle.filled.circle",
                            iconColor: .holoAI,
                            title: String(localized: "允许 HoloAI 参考")
                        ) {
                            Toggle("", isOn: Binding(
                                get: { goal.allowAIContext },
                                set: { newValue in
                                    perform { try repository.updateAIContext(goal, allow: newValue) }
                                }
                            ))
                            .labelsHidden()
                            .tint(GoalJourneyStyle.action)
                        }

                        rowDivider

                        HoloSettingsRow(
                            icon: "bell.badge.fill",
                            iconColor: GoalJourneyStyle.action,
                            title: String(localized: "主动进度提醒"),
                            subtitle: goal.allowAIContext ? nil : String(localized: "需先开启「允许 HoloAI 参考」")
                        ) {
                            Toggle("", isOn: Binding(
                                get: { goal.allowAIContext && goal.proactiveNudge },
                                set: { newValue in
                                    perform { try repository.updateProactiveNudge(goal, enabled: newValue) }
                                }
                            ))
                            .labelsHidden()
                            .tint(GoalJourneyStyle.action)
                            .disabled(!goal.allowAIContext)
                        }

                        if goal.isQuantitative {
                            rowDivider
                            progressHintRow
                        }
                    }

                    HoloSettingsSection(title: String(localized: "调整与状态")) {
                        Button(action: onEditGoal) {
                            HoloSettingsRow(
                                icon: "pencil",
                                iconColor: GoalJourneyStyle.action,
                                title: String(localized: "编辑目标内容、目标值与期限")
                            ) {
                                HoloSettingsChevron()
                            }
                        }
                        .buttonStyle(.plain)

                        rowDivider

                        Button(action: onOpenPlanEditor) {
                            HoloSettingsRow(
                                icon: "slider.horizontal.3",
                                iconColor: .holoToolTextSecondary,
                                title: String(localized: "周期与高级规则")
                            ) {
                                HoloSettingsChevron()
                            }
                        }
                        .buttonStyle(.plain)

                        if workshopEnabled {
                            rowDivider
                            Button(action: onOpenWorkshopAdvice) {
                                HoloSettingsRow(
                                    icon: "lightbulb.fill",
                                    iconColor: .holoAI,
                                    title: String(localized: "让 Holo 给调整建议")
                                ) {
                                    HoloSettingsChevron()
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        rowDivider

                        if goal.goalStatus == .active {
                            Button {
                                perform { try repository.updateStatus(goal, status: .paused) }
                            } label: {
                                HoloSettingsRow(
                                    icon: "pause.circle",
                                    iconColor: .holoToolTextSecondary,
                                    title: String(localized: "暂停目标")
                                )
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                perform { try repository.updateStatus(goal, status: .active) }
                            } label: {
                                HoloSettingsRow(
                                    icon: "play.circle.fill",
                                    iconColor: GoalJourneyStyle.action,
                                    title: String(localized: "恢复为进行中")
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        if goal.goalStatus != .completed {
                            rowDivider
                            Button {
                                showEarlyClosure = true
                            } label: {
                                HoloSettingsRow(
                                    icon: "flag.checkered",
                                    iconColor: GoalJourneyStyle.action,
                                    title: String(localized: "结束这个目标"),
                                    subtitle: String(localized: "生成回顾卡，存进记忆长廊")
                                ) {
                                    HoloSettingsChevron()
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("goal-manage-early-closure")

                            rowDivider
                            Button {
                                perform { try repository.updateStatus(goal, status: .completed) }
                                dismiss()
                            } label: {
                                HoloSettingsRow(
                                    icon: "checkmark.circle.fill",
                                    iconColor: .holoToolSuccess,
                                    title: String(localized: "标记为已完成"),
                                    titleColor: .holoToolSuccess
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HoloSettingsSection(title: nil) {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            HoloSettingsRow(
                                icon: "trash",
                                iconColor: .holoToolError,
                                title: String(localized: "删除目标"),
                                titleColor: .holoToolError
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, HoloSpacing.md)
                .padding(.bottom, HoloSpacing.xl)
            }
        }
        .holoBottomActionSheet(
            isPresented: $showDeleteConfirm,
            title: String(localized: "删除目标"),
            message: !ownedImpact.isEmpty
                ? String(localized: "这个目标创建了\(ownedImpact.summaryText)。选「删除目标及其创建的习惯和任务」时：目标、习惯及其全部记录、任务会一起进入最近删除，30 天内可整批恢复。只是手动关联的旧习惯和任务会保留，仅解除关联。")
                : String(localized: "删除目标后，任务和习惯会保留，仅解除关联。目标 30 天内可在「设置 → 最近删除」恢复。")
        ) {
            if !ownedImpact.isEmpty {
                return [
                    HoloBottomAction(String(localized: "删除目标及其创建的习惯和任务"), role: .destructive) {
                        confirmDelete(cascading: true)
                    },
                    HoloBottomAction(String(localized: "仅删除目标"), role: .destructive) {
                        confirmDelete(cascading: false)
                    }
                ]
            } else {
                return [
                    HoloBottomAction(String(localized: "删除目标"), role: .destructive) {
                        confirmDelete(cascading: false)
                    }
                ]
            }
        }
        .alert("操作失败", isPresented: Binding(
            get: { operationError != nil },
            set: { if !$0 { operationError = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(operationError ?? "")
        }
        .presentationDetents([.height(580), .large])
        .sheet(isPresented: $showEarlyClosure) {
            GoalClosureSheet(goal: goal, isEarlyStop: true) { _ in
                dismiss()
            }
            .presentationDetents([.large])
        }
        }
    }

    /// 记录时的进展提示强度（本机设置，按目标存）
    private var progressHintRow: some View {
        HoloSettingsRow(
            icon: "text.bubble.fill",
            iconColor: GoalJourneyStyle.action,
            title: String(localized: "记录时的进展提示"),
            subtitle: hintLevel.detail
        ) {
            Menu {
                Picker(selection: Binding(
                    get: { hintLevel },
                    set: { level in
                        guard goal.isRenderable else { return }
                        hintLevel = level
                        GoalProgressHintLevel.set(level, for: goal.id)
                        HapticManager.light()
                    }
                ), label: EmptyView()) {
                    ForEach(GoalProgressHintLevel.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(hintLevel.title)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
                }
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(minHeight: 44)
            }
            .accessibilityIdentifier("goal-progress-hint-level")
        }
        .onAppear { if goal.isRenderable { hintLevel = GoalProgressHintLevel.level(for: goal.id) } }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.holoToolBorder.opacity(0.6))
            .frame(height: 0.5)
            .padding(.leading, 48)
    }

    /// 弹确认框时现算：这个目标「创建」了哪些习惯/任务（复用挂进来的不算）
    private var ownedImpact: GoalRepository.OwnedEntityImpact {
        repository.ownedEntityImpact(of: goal)
    }

    /// 先收管理弹窗，转场落定后再执行删除（沿用原节拍，避免叠转场）
    private func confirmDelete(cascading: Bool) {
        guard goal.isRenderable else { dismiss(); return }
        let id = goal.id
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            onDeleteConfirmed(id, cascading)
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            GoalNotificationService.broadcastGoalDataChange()
        } catch {
            operationError = error.localizedDescription
        }
    }
}
