//
//  TodayDoSection.swift
//  Holo
//
//  「今天要推进」纯白纸面行动主舞台（2026-12-07 方向 A · 纸本主舞台）：
//  - 纯白容器 + 1pt 暖灰描边托起今日最重舞台，与暖纸底形成清晰主次；
//  - 置顶日程条（时间标记，不画圆圈）→ 核心要事（AI 建议或自动提拔前 3 条待办）→ 底部就地展开其余待办；
//  - 彻底合并掉旧版底部的「今天还有」；去掉行末重复的「...」菜单，改为长按上下文菜单；
//  - 事项进度改为轻暖沙行内角标「事项名 · x/y」，取消整行粗分段色条。
//

import SwiftUI

struct TodayDoSection: View {
    let items: [HoloTodayBriefActionItem]
    let snapshot: HoloTodaySnapshot
    let habitRowsByID: [String: HoloTodayHabitRow]
    let liveFacts: HoloTodayBriefFactBook
    var schedules: [HoloTodayAgendaItem] = []
    var backlogTasks: [HoloTodayAgendaItem] = []
    let onToggleHabit: (HoloTodayHabitRow) -> Void
    let onCompleteTask: (UUID) -> Void
    let onOpenTask: (UUID) -> Void
    let onOpenMatter: (HoloTodayAction) -> Void
    var onOpenSchedule: (HoloTodayAction) -> Void = { _ in }
    var onOpenAllTasks: () -> Void = {}
    let onSkipToday: (HoloTodayBriefActionItem) -> Void
    let onNotApplicable: (HoloTodayBriefActionItem) -> Void

    @ObservedObject private var completion = HoloTaskCompletionCoordinator.shared
    @State private var isBacklogExpanded = false
    @State private var sheetItem: HoloTodayBriefActionItem?

    private static let scheduleTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var visibleItems: [HoloTodayBriefActionItem] {
        items.filter { item in
            if item.id == "rest:pace" || (item.kind == .rest && item.taskID == nil && item.habitID == nil) {
                return false
            }
            if item.kind == .habit, let id = item.habitID?.lowercased() { return habitRowsByID[id] != nil }
            return true
        }
    }

    /// 无 AI 建议条目时自动提拔前 3 条今日/逾期未完成待办进主舞台，其余收入折叠区。
    private var promotedTasks: [HoloTodayAgendaItem] {
        guard visibleItems.isEmpty else { return [] }
        return Array(backlogTasks.prefix(3))
    }

    private var remainingBacklog: [HoloTodayAgendaItem] {
        guard visibleItems.isEmpty else { return backlogTasks }
        return Array(backlogTasks.dropFirst(3))
    }

    /// 只统计真正可勾选且未完成的任务/正向习惯，不把只读提示条或反向习惯计入件数。
    private var activeCount: Int {
        let briefPending = visibleItems.filter { item in
            if let habit = item.habitID.flatMap({ habitRowsByID[$0.lowercased()] }) {
                return !habit.isNegative && !habit.isDone
            }
            if let taskID = item.taskID.flatMap(UUID.init(uuidString:)) {
                return !isTaskDone(taskID)
            }
            return false
        }.count
        let promotedPending = promotedTasks.filter { item in
            if case .openTask(let id) = item.action { return !isTaskDone(id) }
            return false
        }.count
        let backlogPending = remainingBacklog.filter { item in
            if case .openTask(let id) = item.action { return !isTaskDone(id) }
            return false
        }.count
        return briefPending + promotedPending + backlogPending
    }

    private var isCompletelyEmpty: Bool {
        schedules.isEmpty && visibleItems.isEmpty && promotedTasks.isEmpty && remainingBacklog.isEmpty
    }

    @State private var voiceActionTaskID: UUID? = nil

    private struct IdentifiableTaskID: Identifiable {
        let id: UUID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            stageHeader
                .padding(.bottom, 10)

            if isCompletelyEmpty {
                Text("今天没有必须赶完的待办")
                    .font(.holoEditorialSerifFixed(size: 15))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.vertical, 14)
            } else {
                if !schedules.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(schedules) { schedule in
                            scheduleRow(schedule)
                        }
                    }
                    .padding(.bottom, (visibleItems.isEmpty && promotedTasks.isEmpty) ? 4 : 6)
                }

                if !visibleItems.isEmpty {
                    ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                        let hasMoreBelow = index < visibleItems.count - 1 || !remainingBacklog.isEmpty
                        briefRow(item, showsDivider: hasMoreBelow)
                    }
                } else if !promotedTasks.isEmpty {
                    ForEach(Array(promotedTasks.enumerated()), id: \.element.id) { index, taskItem in
                        let hasMoreBelow = index < promotedTasks.count - 1 || !remainingBacklog.isEmpty
                        agendaTaskRow(taskItem, showsDivider: hasMoreBelow)
                    }
                }

                if !remainingBacklog.isEmpty {
                    backlogSection
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.holoToolSurface)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 1)
        }
        .holoBottomActionSheet(
            isPresented: Binding(
                get: { sheetItem != nil },
                set: { if !$0 { sheetItem = nil } }
            ),
            title: sheetItem?.title,
            presentation: .sheet
        ) {
            guard let target = sheetItem else { return [] }
            return [
                HoloBottomAction(String(localized: "今天不做")) { onSkipToday(target) },
                HoloBottomAction(String(localized: "这条不适用我")) { onNotApplicable(target) }
            ]
        }
        .animation(HoloAnimation.quick, value: isBacklogExpanded)
        .onChange(of: remainingBacklog.isEmpty) { _, isEmpty in
            if isEmpty { isBacklogExpanded = false }
        }
        .sheet(item: Binding(
            get: { voiceActionTaskID.map(IdentifiableTaskID.init) },
            set: { voiceActionTaskID = $0?.id }
        )) { wrapper in
            TaskVoiceActionSheet(taskID: wrapper.id)
        }
        .taskVoiceUndoBanner()
    }

    // MARK: - 舞台顶栏

    private var stageHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("今天要推进")
                    .font(.system(size: 13, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(Color.holoToolText)
                if activeCount > 0 {
                    Text("\(activeCount) 件")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
            }
            Spacer()
            Button {
                onOpenAllTasks()
            } label: {
                Text("全部任务 ›")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 置顶日程条

    private func scheduleRow(_ item: HoloTodayAgendaItem) -> some View {
        Button {
            onOpenSchedule(item.action)
        } label: {
            HStack(spacing: 10) {
                Text(scheduleTimeLabel(item))
                    .font(.system(size: 12, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolAction)
                Text(item.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("日程")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func scheduleTimeLabel(_ item: HoloTodayAgendaItem) -> String {
        if item.kind == .scheduleOngoing { return "进行中" }
        if let date = item.timeAt { return Self.scheduleTimeFormatter.string(from: date) }
        return "全天"
    }

    // MARK: - 核心要事行（去三点菜单，事项改轻角标）

    private func briefRow(_ item: HoloTodayBriefActionItem, showsDivider: Bool) -> some View {
        let habit = item.habitID.flatMap { habitRowsByID[$0.lowercased()] }
        let taskID = item.taskID.flatMap(UUID.init(uuidString:))
        let done = isDone(habit: habit, taskID: taskID)
        let matterThread = taskID.flatMap { thread(for: $0) }

        return HoloCardlessRow(showsDivider: showsDivider, verticalPadding: 11) {
            HStack(alignment: .top, spacing: 11) {
                control(habit: habit, taskID: taskID, kind: item.kind)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .strikethrough(done, color: Color.holoToolTextSecondary)
                        .foregroundStyle(done ? Color.holoToolTextSecondary : Color.holoToolText)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !item.reason.isEmpty {
                        Text(item.reason)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(2)
                    }
                    if let matterThread {
                        matterChip(matterThread)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let taskID {
                        onOpenTask(taskID)
                    } else if let habit {
                        onToggleHabit(habit)
                    } else {
                        sheetItem = item
                    }
                }
            }
            .contextMenu {
                Button("今天不做") { onSkipToday(item) }
                Button("这条不适用我") { onNotApplicable(item) }
            }
        }
    }

    private func agendaTaskRow(_ item: HoloTodayAgendaItem, showsDivider: Bool) -> some View {
        let taskID: UUID? = {
            if case .openTask(let id) = item.action { return id }
            return nil
        }()
        let done = taskID.map(isTaskDone) ?? item.isCompleted
        let matterThread = taskID.flatMap { thread(for: $0) }

        return HoloCardlessRow(showsDivider: showsDivider, verticalPadding: 11) {
            HStack(alignment: .top, spacing: 11) {
                if let taskID {
                    Button { onCompleteTask(taskID) } label: {
                        circle(done: done, systemName: nil)
                    }
                    .buttonStyle(.plain)
                    .disabled(done)
                    .accessibilityLabel("完成任务")
                } else {
                    glyph("circle")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .strikethrough(done, color: Color.holoToolTextSecondary)
                        .foregroundStyle(done ? Color.holoToolTextSecondary : Color.holoToolText)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let matterThread {
                        matterChip(matterThread)
                    } else if let matterTitle = item.matterTitle, !matterTitle.isEmpty {
                        Text(matterTitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    } else if item.kind == .taskOverdue {
                        Text("已过截止日")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolError)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let taskID { onOpenTask(taskID) }
                }
            }
        }
        .contextMenu {
            if let taskID {
                Button {
                    HapticManager.light()
                    voiceActionTaskID = taskID
                } label: {
                    Label(String(localized: "对 Holo 说"), systemImage: "mic")
                }
                Divider()
                Button {
                    onOpenTask(taskID)
                } label: {
                    Label(String(localized: "打开详情"), systemImage: "doc.text")
                }
            }
        }
    }

    // MARK: - 底部可折叠其余待办（替代旧「今天还有」）

    private var backlogSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isBacklogExpanded.toggle()
            } label: {
                HStack {
                    Text(isBacklogExpanded ? "收起其余待办" : "还有 \(remainingBacklog.count) 件待办")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    Image(systemName: isBacklogExpanded ? "chevron.up" : "chevron.down")
                        .holoIconSize(.xs, weight: .semibold)
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isBacklogExpanded {
                HoloHairlineDivider()
                ForEach(Array(remainingBacklog.enumerated()), id: \.element.id) { index, item in
                    agendaTaskRow(item, showsDivider: index < remainingBacklog.count - 1)
                }
            }
        }
    }

    // MARK: - 控件（严守实体语义）

    @ViewBuilder
    private func control(habit: HoloTodayHabitRow?, taskID: UUID?, kind: HoloTodayBriefItemKind) -> some View {
        if let habit {
            if habit.isNegative {
                glyph("minus.circle")
            } else {
                Button { onToggleHabit(habit) } label: {
                    circle(done: habit.isDone, systemName: habit.isMeasurable ? "plus.circle" : nil)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(habit.isMeasurable ? "记录\(habit.name)" : (habit.isDone ? "取消打卡" : "打卡"))
            }
        } else if let taskID {
            Button { onCompleteTask(taskID) } label: {
                circle(done: isTaskDone(taskID), systemName: nil)
            }
            .buttonStyle(.plain)
            .disabled(isTaskDone(taskID))
            .accessibilityLabel("完成任务")
        } else {
            glyph(infoIcon(kind))
        }
    }

    private func circle(done: Bool, systemName: String?) -> some View {
        Image(systemName: done ? "checkmark.circle.fill" : (systemName ?? "circle"))
            .font(.system(size: 20, weight: .regular))
            .foregroundStyle(done ? Color.holoToolAction : Color.holoToolTextSecondary.opacity(0.65))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
    }

    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(Color.holoToolTextSecondary)
            .frame(width: 24, height: 24)
    }

    // MARK: - 状态与事项轻量角标

    private func isDone(habit: HoloTodayHabitRow?, taskID: UUID?) -> Bool {
        if let habit { return !habit.isNegative && habit.isDone }
        if let taskID { return isTaskDone(taskID) }
        return false
    }

    private func isTaskDone(_ id: UUID) -> Bool {
        completion.pending?.taskID == id || liveFacts.tasks[id.uuidString.lowercased()] == nil
    }

    private func infoIcon(_ kind: HoloTodayBriefItemKind) -> String {
        switch kind {
        case .event: return "text.quote"
        case .budget: return "yensign.circle"
        case .task: return "arrow.up.right.circle"
        case .rest, .habit: return "circle.dotted"
        }
    }

    private struct MatterThread {
        let title: String
        let done: Int
        let total: Int
        let action: HoloTodayAction
    }

    private func thread(for taskID: UUID) -> MatterThread? {
        guard let candidate = snapshot.focusInput.tasks.first(where: { $0.id == taskID }),
              let matterID = candidate.matterID,
              let matter = snapshot.matters.first(where: { $0.id == matterID }),
              matter.planTotalCount > 0 else { return nil }
        return MatterThread(title: matter.title, done: matter.planDoneCount, total: matter.planTotalCount, action: matter.cardAction)
    }

    private func matterChip(_ t: MatterThread) -> some View {
        Button { onOpenMatter(t.action) } label: {
            Text("\(t.title) · \(t.done)/\(t.total)")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(Color.holoToolText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(t.title)，进度 \(t.done) / \(t.total)")
    }
}
