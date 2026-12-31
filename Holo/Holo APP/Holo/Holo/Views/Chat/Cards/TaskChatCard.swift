//
//  TaskChatCard.swift
//  Holo
//
//  任务卡片视图 —— 2026-12-20 A+C 融合三态自动伸缩：
//  - 待确认 / 失败：ChatFocusCardShell（聊天流去掉占 220pt 的 4 行表单，
//    仅留标题 + 1 行摘要 + 冲突/强提醒提示，点「调整」弹 ChatPendingTaskAdjustSheet）
//  - 已确认（未删）：ChatSlimReceiptRow（54pt 无卡发丝线回执，「补充条目」迁入轻详情浮层）
//  - 已取消 / 已删除：ChatFoldedStatusRow（34pt 无框灰字轻提示）
//

import SwiftUI

struct TaskChatCard: View {

    let data: TaskCardData
    var isDeleted: Bool = false
    var showsTopDivider: Bool = true
    var onTap: (() -> Void)?
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?
    var onFollowUp: (() -> Void)?
    var onEditDueDate: (() -> Void)?
    var onEditReminders: (() -> Void)?
    var onEditList: (() -> Void)?
    var onEditContent: (() -> Void)?
    var onConflictPatch: (([String: String]) -> Void)?
    var onReopen: (() -> Void)? = nil

    @State private var showAdjustSheet = false
    @State private var strongSuggestionDismissed = false
    @ObservedObject private var strongStore = StrongReminderStore.shared
    @ObservedObject private var strongScheduler = StrongReminderScheduler.shared

    var body: some View {
        Group {
            if isDeleted {
                ChatFoldedStatusRow(
                    text: String(localized: "已删除 · \(data.title)")
                )
            } else if data.isCancelled {
                ChatFoldedStatusRow(
                    text: String(localized: "已取消 · \(data.title)"),
                    onReopen: onReopen
                )
            } else if data.requiresConfirmation || data.isFailed {
                focusPendingCard
            } else {
                confirmedReceiptRow
            }
        }
        .accessibilityLabel(String(localized: "任务卡片：\(data.title)"))
        .sheet(isPresented: $showAdjustSheet) {
            ChatPendingTaskAdjustSheet(
                data: data,
                onEditDueDate: onEditDueDate,
                onEditReminders: onEditReminders,
                onEditList: onEditList,
                onEditContent: onEditContent,
                onConfirm: data.isConfirming ? nil : onConfirm
            )
        }
    }

    // MARK: - 1. 待确认 / 失败态（方向 C 焦点纸笺）

    private var focusPendingCard: some View {
        ChatFocusCardShell(
            headerTitle: focusHeaderTitle,
            headerTint: focusHeaderTint,
            borderColor: (isDeleteMode || data.isFailed) ? .holoToolError.opacity(0.65) : .holoToolBorder,
            headerBackground: (isDeleteMode || data.isFailed) ? .holoErrorLight : .holoToolInset,
            headerTrailing: {
                if let dueText = dueDateDisplay {
                    ChatFocusMetaLabel(text: dueText)
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(data.title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2)

                if let summary = compactMetaSummary {
                    Text(summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                }
            }

            if isModifyMode && (!data.addItems.isEmpty || !data.removeItems.isEmpty) {
                modifyDiffCompactBlock
            }

            if cardModeIsCreate && !data.isConfirming {
                TaskChatConflictSection(data: data) { patch in
                    onConflictPatch?(patch)
                }
            }

            if data.strongReminderPermissionNeeded {
                strongReminderPermissionNotice
            }

            if data.isFailed, let error = data.confirmationError, !error.isEmpty {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolError)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ChatFocusActionBar(
                cancelTitle: data.isFailed ? nil : String(localized: "取消"),
                adjustTitle: (cardModeIsCreate && !data.isConfirming && !data.isFailed) ? String(localized: "调整") : nil,
                confirmTitle: confirmButtonText,
                confirmBackground: isDeleteMode ? .holoToolError : .holoToolAction,
                confirmForeground: isDeleteMode ? .white : .holoToolOnAction,
                isDisabled: data.isConfirming,
                onCancel: onCancel,
                onAdjust: { showAdjustSheet = true },
                onConfirm: { onConfirm?() }
            )
        }
    }

    private var modifyDiffCompactBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !data.addItems.isEmpty {
                Text(String(localized: "+ 新增 \(data.addItems.prefix(2).joined(separator: "、"))\(data.addItems.count > 2 ? " 等\(data.addItems.count)项" : "")"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolSuccess)
                    .lineLimit(1)
            }
            if !data.removeItems.isEmpty {
                Text(String(localized: "− 移除 \(data.removeItems.prefix(2).joined(separator: "、"))\(data.removeItems.count > 2 ? " 等\(data.removeItems.count)项" : "")"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolError)
                    .strikethrough()
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var strongReminderPermissionNotice: some View {
        HStack(spacing: 8) {
            Text(String(localized: "闹钟权限未开启，强提醒暂不会响铃"))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.holoToolWarning)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                HapticManager.selection()
                Task { @MainActor in
                    let ok = await StrongReminderScheduler.shared.requestAuthorization()
                    if ok {
                        await StrongReminderScheduler.shared.rescheduleAllActiveAlarms()
                    } else {
                        #if canImport(UIKit)
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            await UIApplication.shared.open(url)
                        }
                        #endif
                    }
                }
            } label: {
                Text(String(localized: "去授权"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.holoToolWarning.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 2. 已确认态（方向 A：54pt 无卡发丝线回执 + 方向二外层轻标注）

    private var confirmedReceiptRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            receiptRow
            if showsStrongReminderSuggestion {
                strongReminderSuggestionRow
                    .padding(.bottom, 8)
            }
        }
    }

    private var receiptRow: some View {
        let signalState = confirmedSignals
        let listLabel = (data.listName?.isEmpty == false) ? data.listName! : String(localized: "收集箱")
        let rightHeroText: String = {
            if isDeleteMode { return String(localized: "已删除") }
            if let due = dueDateDisplay, !due.isEmpty { return due }
            return String(localized: "已创建")
        }()
        return ChatSlimReceiptRow(
            dotColor: signalState.needsAuth ? .holoToolWarning : .holoToolInfo,
            iconName: isDeleteMode ? "trash" : "checkmark.circle",
            iconTint: isDeleteMode ? .holoToolTextSecondary : (signalState.needsAuth ? .holoToolWarning : .holoToolInfo),
            title: data.title,
            badgeText: !data.subtasks.isEmpty ? String(localized: "\(data.subtasks.count)项") : nil,
            footerLeadingText: listLabel,
            footerTrailingText: isDeleteMode ? nil : String(localized: "待办"),
            signals: signalState.signals,
            signalActionTitle: signalState.needsAuth ? String(localized: "去授权") : nil,
            onSignalAction: signalState.needsAuth ? { requestStrongReminderAuthorization() } : nil,
            trailingText: rightHeroText,
            trailingColor: isDeleteMode ? .holoToolTextSecondary : .holoToolInfo,
            trailingIsMonospaced: dueDateDisplay != nil && !isDeleteMode,
            showsCheckmark: false,
            showsTopDivider: showsTopDivider,
            showsBottomDivider: true,
            onTap: isDeleteMode ? nil : onTap
        )
    }

    /// 原话说了「很重要」、没开强提醒、用户没点「不用」、任务还在 → 追问要不要开
    private var showsStrongReminderSuggestion: Bool {
        guard data.strongReminderSuggested, !strongSuggestionDismissed, !isDeleteMode else { return false }
        guard StrongReminderScheduler.isPlatformSupported, data.taskId != nil else { return false }
        if let taskId = data.taskId { return !strongStore.isTaskEnabled(taskId) }
        return !data.strongReminderEnabled
    }

    private var strongReminderSuggestionRow: some View {
        HStack(spacing: 8) {
            Text(String(localized: "这件事看起来很重要，要开强提醒吗？"))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                HapticManager.selection()
                strongSuggestionDismissed = true
            } label: {
                Text(String(localized: "不用"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .buttonStyle(.plain)
            Button {
                HapticManager.selection()
                guard let task = data.taskId.flatMap({ TodoRepository.shared.findTask(by: $0) }) else {
                    strongSuggestionDismissed = true
                    return
                }
                Task { @MainActor in
                    _ = await ChatAgentLocalWriteAdapter.enableStrongReminder(for: task)
                    strongSuggestionDismissed = true
                }
            } label: {
                Text(String(localized: "开启"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 6)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }

    private var confirmedSignals: (signals: [HoloStatusSignal], needsAuth: Bool) {
        guard !isDeleteMode else { return ([], false) }
        var list: [HoloStatusSignal] = []
        var needsAuth = false

        let liveTask = data.taskId.flatMap { TodoRepository.shared.findTask(by: $0) }
        let strongEnabled: Bool = {
            if let taskId = data.taskId {
                return strongStore.isTaskEnabled(taskId)
            }
            return data.strongReminderEnabled
        }()

        if let strong = HoloStatusSignalFormatter.strongReminderSignal(
            enabled: strongEnabled,
            authStatusIsAuthorized: strongScheduler.authorizationStatus == .authorized,
            isPlatformSupported: StrongReminderScheduler.isPlatformSupported
        ) {
            list.append(strong.signal)
            needsAuth = strong.needsAuthorizationAction
        }

        let plannedText: String? = {
            if let liveTask,
               let start = liveTask.plannedStart,
               let end = liveTask.plannedEnd,
               TodoTask.isValidPlannedRange(start, end) {
                return HoloStatusSignalFormatter.plannedRangeText(start: start, end: end)
            }
            return data.plannedTimeRangeText
        }()
        if let plannedText, !plannedText.isEmpty {
            list.append(
                HoloStatusSignal(
                    id: "plannedRange",
                    priority: .p1Active,
                    tone: .info,
                    iconName: "clock",
                    text: plannedText
                )
            )
        }

        let repeatRaw = liveTask?.repeatRule?.shortSignalLabel
            ?? (data.repeatEnabled ? (data.repeatSummary ?? data.repeatType) : nil)
        if let shortRepeat = HoloStatusSignalFormatter.shortRepeatLabel(from: repeatRaw) {
            list.append(
                HoloStatusSignal(
                    id: "repeat",
                    priority: .p1Active,
                    tone: .neutral,
                    iconName: "repeat",
                    text: shortRepeat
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

    // MARK: - 辅助

    private var cardModeIsCreate: Bool { data.cardMode == .create }
    private var isModifyMode: Bool { data.cardMode == .modify }
    private var isDeleteMode: Bool { data.cardMode == .delete }

    private var dueDateDisplay: String? {
        guard let raw = data.dueDate, !raw.isEmpty else { return nil }
        return TaskPendingDefaults.displayDueDate(raw)
    }

    private var compactMetaSummary: String? {
        var parts: [String] = []
        if let planned = data.plannedTimeRangeText, !planned.isEmpty {
            parts.append(planned)
        }
        if let firstReminder = data.reminderDates.first {
            parts.append(String(localized: "提醒 \(firstReminder)"))
        }
        if let list = data.listName, !list.isEmpty {
            parts.append(list)
        }
        if !data.subtasks.isEmpty {
            parts.append(String(localized: "含 \(data.subtasks.count) 项子任务"))
        }
        if data.isRecurring, let rep = data.repeatSummary, !rep.isEmpty {
            parts.append(rep)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var confirmedSubtitle: String {
        var parts: [String] = []
        if let due = dueDateDisplay { parts.append(due) }
        if let list = data.listName, !list.isEmpty { parts.append(list) }
        if !confirmedSignals.signals.isEmpty && !data.subtasks.isEmpty {
            parts.append(String(localized: "\(data.subtasks.count)项子任务"))
        }
        if parts.isEmpty { parts.append(String(localized: "收件箱")) }
        return parts.joined(separator: " · ")
    }

    private var focusHeaderTitle: String {
        if data.isFailed { return String(localized: "处理失败") }
        if isDeleteMode { return String(localized: "删除任务待确认") }
        if isModifyMode { return String(localized: "修改待办") }
        if data.strongReminderEnabled { return String(localized: "任务待确认 · 强提醒") }
        return String(localized: "任务待确认")
    }

    private var focusHeaderTint: Color {
        if data.isFailed || isDeleteMode { return .holoToolError }
        return .holoToolInfo
    }

    private var confirmButtonText: String {
        if data.isConfirming { return String(localized: "正在处理…") }
        if isDeleteMode { return String(localized: "确认删除") }
        if data.isFailed { return String(localized: "重试") }
        return isModifyMode ? String(localized: "确认修改") : String(localized: "确认创建")
    }
}
